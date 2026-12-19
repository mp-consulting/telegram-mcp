import Foundation

/// An unsigned integer of any size, enough for RSA, Diffie-Hellman and SRP on 2048-bit numbers.
/// Little-endian 32-bit limbs; modular powers use Montgomery multiplication (odd moduli).
public struct BigUInt: Sendable, Equatable, Comparable, CustomStringConvertible {
    var limbs: [UInt32]

    public init() { limbs = [] }

    public init(_ value: UInt64) {
        limbs = [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)]
        normalize()
    }

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    /// From big-endian bytes.
    public init(_ bytes: Data) {
        let array = [UInt8](bytes)
        var limbs = [UInt32](repeating: 0, count: (array.count + 3) / 4)
        for (index, byte) in array.reversed().enumerated() { limbs[index / 4] |= UInt32(byte) << (8 * UInt32(index % 4)) }
        self.init(limbs: limbs)
    }

    mutating func normalize() { while let last = limbs.last, last == 0 { limbs.removeLast() } }

    public var isZero: Bool { limbs.isEmpty }
    public var isOdd: Bool { (limbs.first ?? 0) & 1 == 1 }
    public var bitWidth: Int { limbs.isEmpty ? 0 : (limbs.count - 1) * 32 + (32 - limbs.last!.leadingZeroBitCount) }

    func bit(_ index: Int) -> Bool {
        let limb = index / 32
        return limb < limbs.count && limbs[limb] >> UInt32(index % 32) & 1 == 1
    }

    /// Big-endian bytes, left-padded with zeros to `length` (or as short as possible).
    public func bytes(length: Int? = nil) -> Data {
        var out = [UInt8]()
        for limb in limbs.reversed() {
            out.append(UInt8(limb >> 24))
            out.append(UInt8(limb >> 16 & 0xFF))
            out.append(UInt8(limb >> 8 & 0xFF))
            out.append(UInt8(limb & 0xFF))
        }
        while out.first == 0 { out.removeFirst() }
        if let length {
            if out.count < length { out.insert(contentsOf: [UInt8](repeating: 0, count: length - out.count), at: 0) }
            if out.count > length { out.removeFirst(out.count - length) }
        }
        return Data(out)
    }

    public var description: String { bytes().map { String(format: "%02x", $0) }.joined() }

    public static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count { return lhs.limbs.count < rhs.limbs.count }
        for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1) where lhs.limbs[index] != rhs.limbs[index] {
            return lhs.limbs[index] < rhs.limbs[index]
        }
        return false
    }

    public static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        var result = [UInt32](repeating: 0, count: max(lhs.limbs.count, rhs.limbs.count) + 1)
        var carry: UInt64 = 0
        for index in 0..<(result.count - 1) {
            let sum = UInt64(index < lhs.limbs.count ? lhs.limbs[index] : 0) + UInt64(index < rhs.limbs.count ? rhs.limbs[index] : 0) + carry
            result[index] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        result[result.count - 1] = UInt32(carry)
        return BigUInt(limbs: result)
    }

    /// `lhs - rhs`; `lhs` must not be smaller.
    public static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt subtraction below zero")
        var result = lhs.limbs
        var borrow: Int64 = 0
        for index in 0..<result.count {
            var value = Int64(result[index]) - borrow - Int64(index < rhs.limbs.count ? rhs.limbs[index] : 0)
            if value < 0 {
                value += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[index] = UInt32(value)
        }
        return BigUInt(limbs: result)
    }

    public static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return BigUInt() }
        var result = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            let a = UInt64(lhs.limbs[i])
            for j in 0..<rhs.limbs.count {
                let value = a * UInt64(rhs.limbs[j]) + UInt64(result[i + j]) + carry
                result[i + j] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            result[i + rhs.limbs.count] = UInt32(carry)
        }
        return BigUInt(limbs: result)
    }

    func shiftedLeft(by bits: Int) -> BigUInt {
        if isZero || bits == 0 { return self }
        let whole = bits / 32
        let part = UInt32(bits % 32)
        var result = [UInt32](repeating: 0, count: limbs.count + whole + 1)
        for (index, limb) in limbs.enumerated() {
            result[index + whole] |= limb << part
            if part > 0 { result[index + whole + 1] |= limb >> (32 - part) }
        }
        return BigUInt(limbs: result)
    }

    /// The remainder of `self / modulus` (bit by bit: for the few non-Montgomery reductions).
    public static func % (lhs: BigUInt, modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "BigUInt division by zero")
        if lhs < modulus { return lhs }
        var remainder = BigUInt()
        for index in stride(from: lhs.bitWidth - 1, through: 0, by: -1) {
            remainder = remainder.shiftedLeft(by: 1)
            if lhs.bit(index) {
                if remainder.limbs.isEmpty { remainder.limbs = [1] } else { remainder.limbs[0] |= 1 }
            }
            if remainder >= modulus { remainder = remainder - modulus }
        }
        return remainder
    }

    /// `self ^ exponent mod modulus`, for an odd modulus.
    public func power(_ exponent: BigUInt, modulus: BigUInt) -> BigUInt {
        precondition(modulus.isOdd, "Montgomery needs an odd modulus")
        let context = Montgomery(modulus)
        var result = context.one
        let base = context.enter(self % modulus)
        for index in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            result = context.multiply(result, result)
            if exponent.bit(index) { result = context.multiply(result, base) }
        }
        return context.leave(result)
    }
}

/// Multiplication modulo an odd n in Montgomery form (R = 2^(32·k)).
struct Montgomery {
    let modulus: [UInt32]
    let k: Int
    /// −n⁻¹ mod 2³²
    let inverse: UInt32
    let rSquared: BigUInt
    let one: [UInt32]
    let n: BigUInt

    init(_ n: BigUInt) {
        self.n = n
        modulus = n.limbs
        k = n.limbs.count
        // Newton's iteration for n⁻¹ mod 2³².
        var x: UInt32 = 1
        for _ in 0..<5 { x = x &* (2 &- modulus[0] &* x) }
        inverse = 0 &- x
        rSquared = BigUInt(1).shiftedLeft(by: 64 * k) % n
        let r = BigUInt(1).shiftedLeft(by: 32 * k) % n
        one = Montgomery.padded(r, k)
    }

    static func padded(_ value: BigUInt, _ k: Int) -> [UInt32] {
        var limbs = value.limbs
        if limbs.count < k { limbs += [UInt32](repeating: 0, count: k - limbs.count) }
        return limbs
    }

    func enter(_ value: BigUInt) -> [UInt32] { multiply(Montgomery.padded(value, k), Montgomery.padded(rSquared, k)) }

    func leave(_ value: [UInt32]) -> BigUInt {
        var unit = [UInt32](repeating: 0, count: k)
        unit[0] = 1
        return BigUInt(limbs: multiply(value, unit))
    }

    /// a·b·R⁻¹ mod n (CIOS).
    func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var t = [UInt32](repeating: 0, count: k + 2)
        for i in 0..<k {
            var carry: UInt64 = 0
            let ai = UInt64(a[i])
            for j in 0..<k {
                let value = UInt64(t[j]) + ai * UInt64(b[j]) + carry
                t[j] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            var value = UInt64(t[k]) + carry
            t[k] = UInt32(truncatingIfNeeded: value)
            t[k + 1] = UInt32(value >> 32)
            let m = UInt64(t[0] &* inverse)
            value = UInt64(t[0]) + m * UInt64(modulus[0])
            carry = value >> 32
            for j in 1..<k {
                value = UInt64(t[j]) + m * UInt64(modulus[j]) + carry
                t[j - 1] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            value = UInt64(t[k]) + carry
            t[k - 1] = UInt32(truncatingIfNeeded: value)
            t[k] = t[k + 1] + UInt32(value >> 32)
            t[k + 1] = 0
        }
        // Below 2n: one subtraction at most.
        var result = Array(t[0...k])
        if !lessThanModulus(result) {
            var borrow: Int64 = 0
            for j in 0...k {
                var value = Int64(result[j]) - borrow - Int64(j < k ? modulus[j] : 0)
                if value < 0 {
                    value += 1 << 32
                    borrow = 1
                } else {
                    borrow = 0
                }
                result[j] = UInt32(value)
            }
        }
        return Array(result[0..<k])
    }

    private func lessThanModulus(_ value: [UInt32]) -> Bool {
        if value[k] != 0 { return false }
        for index in stride(from: k - 1, through: 0, by: -1) where value[index] != modulus[index] { return value[index] < modulus[index] }
        return false
    }
}
