import Foundation

public struct TLError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Writes TL's wire format: little-endian integers, length-prefixed byte strings padded to 4 bytes.
public struct TLWriter: Sendable {
    public private(set) var data = Data()

    public init() {}

    public mutating func int32(_ value: Int32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func uint32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func int64(_ value: Int64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func double(_ value: Double) { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func raw(_ bytes: Data) { data.append(bytes) }

    /// A `bytes` or `string`: one length byte (or 254 and three), the bytes, zeros to a multiple of 4.
    public mutating func bytes(_ value: Data) {
        let count = value.count
        if count < 254 {
            data.append(UInt8(count))
            data.append(value)
            pad(1 + count)
        } else {
            data.append(254)
            data.append(UInt8(count & 0xFF))
            data.append(UInt8((count >> 8) & 0xFF))
            data.append(UInt8((count >> 16) & 0xFF))
            data.append(value)
            pad(4 + count)
        }
    }

    public mutating func string(_ value: String) { bytes(Data(value.utf8)) }

    private mutating func pad(_ written: Int) {
        let rest = (4 - written % 4) % 4
        if rest > 0 { data.append(contentsOf: [UInt8](repeating: 0, count: rest)) }
    }
}

/// Reads TL's wire format.
public struct TLReader: Sendable {
    public let data: Data
    public private(set) var offset: Int

    public init(_ data: Data) {
        // Index from zero whatever slice was passed.
        self.data = Data(data)
        offset = 0
    }

    public var remaining: Int { data.count - offset }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else { throw TLError("TL: read past the end (\(count) bytes at \(offset) of \(data.count))") }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    public mutating func int32() throws -> Int32 {
        let bytes = try take(4)
        return bytes.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
    }

    public mutating func uint32() throws -> UInt32 { UInt32(bitPattern: try int32()) }

    public mutating func int64() throws -> Int64 {
        let bytes = try take(8)
        return bytes.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(as: Int64.self)) }
    }

    public mutating func double() throws -> Double { Double(bitPattern: UInt64(bitPattern: try int64())) }

    public mutating func raw(_ count: Int) throws -> Data { try take(count) }

    public mutating func bytes() throws -> Data {
        let first = Int(try take(1)[0])
        let count: Int
        let header: Int
        if first < 254 {
            count = first
            header = 1
        } else {
            let length = try take(3)
            count = Int(length[0]) | Int(length[1]) << 8 | Int(length[2]) << 16
            header = 4
        }
        let value = try take(count)
        let rest = (4 - (header + count) % 4) % 4
        _ = try take(rest)
        return value
    }

    public mutating func string() throws -> String { String(decoding: try bytes(), as: UTF8.self) }

    /// Looks at the next constructor id without consuming it.
    public func peekUInt32() throws -> UInt32 {
        var copy = self
        return try copy.uint32()
    }
}
