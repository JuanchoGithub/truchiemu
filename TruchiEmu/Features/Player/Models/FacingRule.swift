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
/// `0x100000`, SNES `0x7E0000`, Genesis `0xFF0000`).
///
/// The FBNeo 68K cores store work RAM as 16-bit words in host order. A CPU
/// byte read therefore returns the other byte of the word: for an even
/// address the value is `(dword >> 8) & 0xFF`, for an odd address it is
/// `dword & 0xFF`. The training-mode `rw` reads the two CPU bytes as a
/// big-endian pair, which is the low 16 bits of the native dword. Its `rdw`
/// reads a 68K long, which is the native dword with the two 16-bit halves
/// swapped. The reader aligns every load to an even offset.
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
    var width: Int?
    var cmp: String?

    /// Every CPU address this rule needs for one evaluation. `derefTarget` is
    /// the target resolved on the previous pass; it is nil on the first pass.
    func addresses(derefTarget: UInt32?) -> [UInt32] {
        if let xor, xor.count == 2 { return xor }
        if let table, let charAddr { return [charAddr] + table }
        if let p1x, let p2x { return [p1x, p2x] }
        if let deref {
            return derefTarget.map { [deref, $0] } ?? [deref]
        }
        if let addr { return [addr] }
        return []
    }

    /// Returns true when the player faces left. Returns nil when the value
    /// cannot be read, so the caller can keep its default.
    func evaluate(_ memory: [UInt32: UInt32], derefTarget: UInt32?, byteSwap: Bool = true) -> Bool? {
        if let p1x, let p2x {
            guard let a = memory[p1x], let b = memory[p2x] else { return nil }
            let left = UInt16(truncatingIfNeeded: a)
            let right = UInt16(truncatingIfNeeded: b)
            switch cmp ?? "ge" {
            case "gt": return left > right
            case "lt": return left < right
            case "le": return left <= right
            default:   return left >= right
            }
        }

        if let table, let charAddr {
            guard let raw = memory[charAddr] else { return nil }
            let index = Int(byte(raw, at: charAddr, swap: byteSwap)) - (charBase ?? 0)
            guard index >= 0, index < table.count else { return nil }
            guard let value = memory[table[index]] else { return nil }
            return test(byte(value, at: table[index], swap: byteSwap))
        }

        if let xor, xor.count == 2 {
            guard let a = memory[xor[0]], let b = memory[xor[1]] else { return nil }
            let value = byte(a, at: xor[0], swap: byteSwap)
                ^ byte(b, at: xor[1], swap: byteSwap)
            guard let mask else { return value != 0 }
            return value & mask == (eq ?? mask)
        }

        let address = deref != nil ? derefTarget : addr
        guard let address, let raw = memory[address] else { return nil }
        return test(byte(raw, at: address, swap: byteSwap))
    }

    /// The CPU byte at `address` inside a word-aligned dword load. On a 68K
    /// (`swap`) the CPU byte is the other byte of the word; on a byte-addressable
    /// CPU it is the byte at the aligned offset.
    private func byte(_ raw: UInt32, at address: UInt32, swap: Bool) -> UInt8 {
        let even = (address & 1) == 0
        let shift: UInt32 = (swap ? even : !even) ? 8 : 0
        return UInt8(truncatingIfNeeded: raw >> shift)
    }

    /// A 68K long read (`rdw` in the training-mode Lua) from the native dword
    /// load. The two 16-bit words arrive in host order, so swap the halves.
    static func long(_ raw: UInt32, byteSwap: Bool) -> UInt32 {
        byteSwap ? (raw >> 16) | (raw << 16) : raw
    }

    private func test(_ value: UInt8) -> Bool {
        if let mask { return value & mask == (eq ?? mask) }
        if let left { return left.contains(value) }
        return false
    }
}

struct FacingGameRules: Codable, Equatable {
    var p1: FacingRule
    var p2: FacingRule
    /// True for the 16-bit 68K arcade cores, whose work RAM stores each word
    /// in host byte order. Console rules that use a byte-addressable CPU set
    /// this to false. Defaults to true because the arcade table is 68K only.
    var byteSwap: Bool?
}

struct FacingIndex: Codable {
    var schemaVersion: Int
    var arcade: [String: FacingGameRules]
    var console: [String: FacingGameRules]?
}
