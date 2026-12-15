import Foundation
import Combine

/// Tracks which way each player faces by polling a game-specific RAM rule.
///
/// There is no generic facing signal in libretro. The rule for each game comes
/// from `facing_index.json`. Polling runs at 20 Hz: a cross-up changes facing
/// once, so a per-frame read is not necessary and would block the core lock on
/// every frame in XPC mode.
///
/// When the value cannot be read the defaults apply: P1 is on the left of the
/// screen and faces right; P2 is on the right and faces left.
@MainActor
final class GameFacingTracker: ObservableObject {
    @Published private(set) var p1FacesLeft = false
    @Published private(set) var p2FacesLeft = true

    private let poller = FacingPoller()

    func start(rom: ROM) {
        guard let rules = FacingRuleStore.shared.rules(for: rom) else {
            LoggerService.info(category: "Facing", "no rule for \(rom.shortNameForMAME)")
            stop()
            return
        }
        LoggerService.info(category: "Facing", "polling \(rom.shortNameForMAME)")
        poller.onChange = { [weak self] p1, p2 in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.p1FacesLeft != p1 { self.p1FacesLeft = p1 }
                if self.p2FacesLeft != p2 { self.p2FacesLeft = p2 }
            }
        }
        poller.start(rules: rules)
    }

    func stop() {
        poller.stop()
        if p1FacesLeft { p1FacesLeft = false }
        if !p2FacesLeft { p2FacesLeft = true }
    }
}

/// Owns the polling timer. All mutable state is guarded by `lock` because the
/// timer fires on a background queue while `start`/`stop` run on the main actor.
final class FacingPoller: @unchecked Sendable {
    private let lock = NSLock()
    private var rules: FacingGameRules?
    private var timer: DispatchSourceTimer?
    private var derefTargets: [UInt32: UInt32] = [:]
    private var lastP1: Bool?
    private var lastP2: Bool?

    var onChange: ((Bool, Bool) -> Void)?

    deinit {
        timer?.cancel()
    }

    func start(rules: FacingGameRules) {
        stop()
        lock.lock()
        self.rules = rules
        derefTargets.removeAll()
        lastP1 = nil
        lastP2 = nil
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "truchiemu.facingpoll", qos: .utility)
        )
        timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()

        lock.lock()
        self.timer = timer
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let timer = self.timer
        self.timer = nil
        rules = nil
        derefTargets.removeAll()
        lastP1 = nil
        lastP2 = nil
        lock.unlock()
        timer?.cancel()
    }

    private func tick() {
        lock.lock()
        guard let rules else { lock.unlock(); return }
        var addresses = Set<UInt32>()
        addresses.formUnion(rules.p1.addresses(derefTargets: derefTargets))
        addresses.formUnion(rules.p2.addresses(derefTargets: derefTargets))
        lock.unlock()

        let memory = FacingMemory.read(Array(addresses),
                                       ramMask: rules.ramMask,
                                       ramBase: rules.ramBase,
                                       alignment: rules.byteMode == .byte3 ? 4 : 2)

        lock.lock()
        guard self.rules != nil else { lock.unlock(); return }
        let byteSwap = rules.byteSwap ?? true
        let byteMode = rules.byteMode ?? .word16
        for rule in [rules.p1, rules.p2] {
            if let pointer = rule.deref, let raw = memory[pointer] {
                // `rdw` is a 68K long read: the native dword halves are swapped.
                let value = FacingRule.long(raw, byteSwap: byteSwap, byteMode: byteMode)
                derefTargets[pointer] = value &+ UInt32(bitPattern: rule.delta ?? 0)
            }
            if let shift = rule.ptrShift {
                for pointer in [rule.p1ptr, rule.p2ptr].compactMap({ $0 }) {
                    guard let raw = memory[pointer] else { continue }
                    // The pointer is a TMS34010 bit address. Shifting it gives a
                    // byte offset in the 2 MB work RAM; keep the low 21 bits so
                    // the object address is not offset by the CPU base. The
                    // game's `ramMask` still applies to the final read address.
                    let value = FacingRule.long(raw, byteSwap: byteSwap, byteMode: byteMode)
                    derefTargets[pointer] = (value >> UInt32(max(shift, 0))) & 0x1F_FFFF
                }
            }
        }
        let p1 = rules.p1.evaluate(memory,
                                   derefTargets: derefTargets,
                                   byteSwap: byteSwap,
                                   byteMode: byteMode) ?? false
        let p2 = rules.p2.evaluate(memory,
                                   derefTargets: derefTargets,
                                   byteSwap: byteSwap,
                                   byteMode: byteMode) ?? true
        let changed = p1 != lastP1 || p2 != lastP2
        lastP1 = p1
        lastP2 = p2
        lock.unlock()

        if changed {
            LoggerService.info(category: "Facing", "p1FacesLeft=\(p1) p2FacesLeft=\(p2)")
            #if LOG_DEBUG
            LoggerService.debug(category: "Facing", "memory=\(memory)")
            #endif
            onChange?(p1, p2)
        }
    }
}

/// Reads CPU addresses from the core's system RAM.
enum FacingMemory {
    static func read(_ addresses: [UInt32], ramMask: UInt32?, ramBase: UInt32? = nil,
                     alignment: Int) -> [UInt32: UInt32] {
        guard !addresses.isEmpty else { return [:] }
        if XPCBridgeAdapter.shared.isActive {
            return XPCBridgeAdapter.shared.readMemoryDwords(addresses, ramMask: ramMask,
                                                            ramBase: ramBase,
                                                            alignment: alignment)
        }
        return readInProcess(addresses, ramMask: ramMask, ramBase: ramBase, alignment: alignment)
    }

    /// In-process fallback. The core maps its work RAM at a base aligned to the
    /// block size, so masking the CPU address by `size - 1` yields the offset.
    /// `ramBase` covers drivers that put other RAM in front of the work RAM.
    /// The load alignment depends on the byte mode (2 for 68K words, 4 for CPS3).
    private static func readInProcess(_ addresses: [UInt32], ramMask: UInt32?,
                                      ramBase: UInt32?, alignment: Int) -> [UInt32: UInt32] {
        // RETRO_MEMORY_SYSTEM_RAM.
        let systemRAMType: UInt32 = 2
        var memSize: size_t = 0
        guard let ptr = LibretroBridge.getMemoryDataUnsafe(systemRAMType, size: &memSize),
              memSize > 0 else {
            return [:]
        }
        let size = Int(memSize)
        let mask = ramMask.map(Int.init) ?? (size.nonzeroBitCount == 1 ? size - 1 : 0)
        let base = Int(ramBase ?? 0)
        let alignMask = ~(max(alignment, 1) - 1)
        var result: [UInt32: UInt32] = [:]
        for address in addresses {
            let offset = ((mask != 0 ? Int(address) & mask : Int(address)) + base) & alignMask
            guard offset + 4 <= size else { continue }
            result[address] = ptr.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
        return result
    }
}
