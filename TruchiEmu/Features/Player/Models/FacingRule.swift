import Foundation

/// One declarative rule that decides whether a player faces left.
///
/// The addresses are CPU addresses taken from the FBNeo training-mode Lua
/// scripts (`scripts/extract_fbneo_facing.py`). There is no generic facing
/// signal in libretro, so every game needs its own small rule.
///
/// The runtime maps a CPU address onto the RAM block that the core exposes:
/// `offset = address & (ramSize - 1)`. That works because emulated work RAM
/// starts at a base aligned to its own size (CPS1/CPS2 `0xFF0000`, NeoGeo
/// `0x100000`, CPS3 `0x02000000`, SNES `0x7E0000`, Genesis `0xFF0000`).
/// Blocks that are not a power of two (Midway Wolf Unit "All RAM") set an
/// explicit `ramMask`, and CPS3 sets `byteMode = .byte3`.
///
/// The FBNeo 68K cores store work RAM as 16-bit words in host order. A CPU
/// byte read therefore returns the other byte of the word: for an even
/// address the value is `(dword >> 8) & 0xFF`, for an odd address it is
/// `dword & 0xFF`. The training-mode `rw` reads the two CPU bytes as a
/// big-endian pair, which is the low 16 bits of the native dword. Its `rdw`
/// reads a 68K long, which is the native dword with the two 16-bit halves
/// swapped. The reader aligns the load for the game's byte mode: 2 bytes for
/// `word16`, 4 bytes for `byte3`.
struct FacingRule: Codable, Equatable {
    /// Byte address. Read one byte and test it.
    var addr: UInt32?
    /// Dword address of a pointer. Read the dword, add `delta`, then read the byte.
    var deref: UInt32?
    var delta: Int32?
    /// Bit test: `(value & mask) == (eq ?? mask)`.
    var mask: UInt8?
    var eq: UInt8?
    /// Value test: the player faces left when the byte is one of these.
    var left: [UInt8]?
    /// Two-byte test: `((a ^ b) & mask) == eq`.
    var xor: [UInt32]?
    /// Character-indexed table: `table[byte(charAddr) - charBase]`.
    var table: [UInt32]?
    var charAddr: UInt32?
    var charBase: Int?
    /// Position test: compare two words.
    var p1x: UInt32?
    var p2x: UInt32?
    /// Position test through object pointers. Read the dword at `p1ptr`/`p2ptr`,
    /// shift it right by `ptrShift`, add `xoffset`, then compare the two words.
    var p1ptr: UInt32?
    var p2ptr: UInt32?
    var xoffset: Int32?
    var ptrShift: Int?
    var width: Int?
    var cmp: String?

    /// Every CPU address this rule needs for one evaluation. `derefTargets`
    /// holds the targets resolved on the previous pass; it is empty on the
    /// first pass.
    func addresses(derefTargets: [UInt32: UInt32]) -> [UInt32] {
        if let p1ptr, let p2ptr {
            let offset = UInt32(bitPattern: xoffset ?? 0)
            var result = [p1ptr, p2ptr]
            if let a = derefTargets[p1ptr], let b = derefTargets[p2ptr] {
                result.append(a &+ offset)
                result.append(b &+ offset)
            }
            return result
        }
        if let xor, xor.count == 2 { return xor }
        if let table, let charAddr { return [charAddr] + table }
        if let p1x, let p2x { return [p1x, p2x] }
        if let deref {
            return derefTargets[deref].map { [deref, $0] } ?? [deref]
        }
        if let addr { return [addr] }
        return []
    }

    /// Returns true when the player faces left. Returns nil when the value
    /// cannot be read, so the caller can keep its default.
    func evaluate(_ memory: [UInt32: UInt32], derefTargets: [UInt32: UInt32],
                  byteSwap: Bool = true, byteMode: FacingByteMode = .word16) -> Bool? {
        if let p1ptr, let p2ptr {
            guard let t1 = derefTargets[p1ptr], let t2 = derefTargets[p2ptr] else { return nil }
            let offset = UInt32(bitPattern: xoffset ?? 0)
            guard let a = memory[t1 &+ offset], let b = memory[t2 &+ offset] else { return nil }
            let left = word(a, mode: byteMode)
            let right = word(b, mode: byteMode)
            switch cmp ?? "gt" {
            case "gt": return left > right
            case "lt": return left < right
            case "le": return left <= right
            default:   return left >= right
            }
        }

        if let p1x, let p2x {
            guard let a = memory[p1x], let b = memory[p2x] else { return nil }
            let left = word(a, mode: byteMode)
            let right = word(b, mode: byteMode)
            switch cmp ?? "ge" {
            case "gt": return left > right
            case "lt": return left < right
            case "le": return left <= right
            default:   return left >= right
            }
        }

        if let table, let charAddr {
            guard let raw = memory[charAddr] else { return nil }
            let index = Int(byte(raw, at: charAddr, swap: byteSwap, mode: byteMode)) - (charBase ?? 0)
            guard index >= 0, index < table.count else { return nil }
            guard let value = memory[table[index]] else { return nil }
            return test(byte(value, at: table[index], swap: byteSwap, mode: byteMode))
        }

        if let xor, xor.count == 2 {
            guard let a = memory[xor[0]], let b = memory[xor[1]] else { return nil }
            let value = byte(a, at: xor[0], swap: byteSwap, mode: byteMode)
                ^ byte(b, at: xor[1], swap: byteSwap, mode: byteMode)
            guard let mask else { return value != 0 }
            return value & mask == (eq ?? mask)
        }

        let address: UInt32?
        if let deref { address = derefTargets[deref] } else { address = addr }
        guard let address, let raw = memory[address] else { return nil }
        return test(byte(raw, at: address, swap: byteSwap, mode: byteMode))
    }

    /// The CPU byte at `address` inside a word-aligned dword load. On a 68K
    /// (`swap`) the CPU byte is the other byte of the word; on a byte-addressable
    /// CPU it is the byte at the aligned offset.
    private func byte(_ raw: UInt32, at address: UInt32, swap: Bool,
                      mode: FacingByteMode) -> UInt8 {
        let shift: UInt32
        switch mode {
        case .byte3:
            // FBNeo reads CPS3 main RAM as `RamMain[address ^ 3]`.
            shift = 8 * ((address & 3) ^ 3)
        case .word16:
            let even = (address & 1) == 0
            shift = (swap ? even : !even) ? 8 : 0
        }
        return UInt8(truncatingIfNeeded: raw >> shift)
    }

    /// The CPU word at an even address inside a dword load. The 68K word is
    /// the low half of the native dword; the CPS3 SH-2 word is the high half.
    private func word(_ raw: UInt32, mode: FacingByteMode) -> UInt16 {
        switch mode {
        case .byte3:  return UInt16(truncatingIfNeeded: raw >> 16)
        case .word16: return UInt16(truncatingIfNeeded: raw)
        }
    }

    /// A 68K long read (`rdw` in the training-mode Lua) from the native dword
    /// load. The two 16-bit words arrive in host order, so swap the halves.
    static func long(_ raw: UInt32, byteSwap: Bool,
                     byteMode: FacingByteMode = .word16) -> UInt32 {
        if byteMode == .byte3 { return raw }
        return byteSwap ? (raw >> 16) | (raw << 16) : raw
    }

    private func test(_ value: UInt8) -> Bool {
        if let mask { return value & mask == (eq ?? mask) }
        if let left { return left.contains(value) }
        return false
    }
}

/// How the CPU byte is taken from a dword load.
enum FacingByteMode: String, Codable {
    /// 16-bit 68K/34010 work RAM stored as host-order words.
    case word16
    /// CPS3 byte array; FBNeo reads `RamMain[address ^ 3]`.
    case byte3
}

struct FacingGameRules: Codable, Equatable {
    var p1: FacingRule
    var p2: FacingRule
    /// True for the 16-bit 68K arcade cores, whose work RAM stores each word
    /// in host byte order. Console rules that use a byte-addressable CPU set
    /// this to false. Defaults to true because the arcade table is 68K only.
    var byteSwap: Bool?
    /// Byte order inside a dword load. Defaults to `word16`.
    var byteMode: FacingByteMode?
    /// Mask that maps a CPU address onto the exposed block when the block is
    /// not a power of two (Midway Wolf Unit "All RAM").
    var ramMask: UInt32?
    /// Offset inside the exposed block where the driver's work RAM starts.
    /// The runtime adds it after masking the CPU address. Needed when the
    /// block holds other RAM before the work RAM (Fuuki FG-3 puts 0x1410
    /// bytes of video and Z80 RAM before the 68K RAM).
    var ramBase: UInt32?
    /// Core ID that the rule was verified against. Console rules set this
    /// because their RAM layout differs per core; the byte offsets only
    /// match the core that was verified. Arcade rules leave it unset and
    /// require FBNeo.
    var verifiedCore: String?
}

struct FacingIndex: Codable {
    var schemaVersion: Int
    var arcade: [String: FacingGameRules]
    var console: [String: FacingGameRules]?
}
