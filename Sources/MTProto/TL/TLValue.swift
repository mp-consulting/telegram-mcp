import Foundation

/// A decoded TL value. Objects keep their constructor's name and fields by name, as the schema calls them.
public indirect enum TLValue: Sendable, Equatable {
    case int(Int32)
    case long(Int64)
    case double(Double)
    case string(String)
    case bytes(Data)
    case bool(Bool)
    case int128(Data)
    case int256(Data)
    case vector([TLValue])
    case object(TLObject)

    public var int: Int32? {
        switch self {
        case .int(let value): return value
        case .long(let value): return Int32(exactly: value)
        default: return nil
        }
    }

    public var long: Int64? {
        switch self {
        case .long(let value): return value
        case .int(let value): return Int64(value)
        default: return nil
        }
    }

    public var double: Double? { if case .double(let value) = self { return value } else { return nil } }

    public var string: String? {
        switch self {
        case .string(let value): return value
        case .bytes(let value): return String(decoding: value, as: UTF8.self)
        default: return nil
        }
    }

    public var bytes: Data? {
        switch self {
        case .bytes(let value), .int128(let value), .int256(let value): return value
        case .string(let value): return Data(value.utf8)
        default: return nil
        }
    }

    public var bool: Bool? { if case .bool(let value) = self { return value } else { return nil } }
    public var vector: [TLValue]? { if case .vector(let value) = self { return value } else { return nil } }
    public var object: TLObject? { if case .object(let value) = self { return value } else { return nil } }
}

/// One constructor (or function call) with its fields.
public struct TLObject: Sendable, Equatable, CustomStringConvertible {
    /// The constructor's name, as in the schema: `message`, `peerUser`, `messages.sendMessage`.
    public var name: String
    public var fields: [String: TLValue]

    public init(_ name: String, _ fields: [String: TLValue] = [:]) {
        self.name = name
        self.fields = fields
    }

    public subscript(_ key: String) -> TLValue? {
        get { fields[key] }
        set { fields[key] = newValue }
    }

    public func int(_ key: String) -> Int32? { fields[key]?.int }
    public func long(_ key: String) -> Int64? { fields[key]?.long }
    public func string(_ key: String) -> String? { fields[key]?.string }
    public func bytes(_ key: String) -> Data? { fields[key]?.bytes }
    public func bool(_ key: String) -> Bool? { fields[key]?.bool }
    public func double(_ key: String) -> Double? { fields[key]?.double }
    /// A `true` flag, or a `Bool`: false when absent.
    public func flag(_ key: String) -> Bool { fields[key]?.bool ?? false }
    public func object(_ key: String) -> TLObject? { fields[key]?.object }
    public func objects(_ key: String) -> [TLObject] { fields[key]?.vector?.compactMap(\.object) ?? [] }
    public func vector(_ key: String) -> [TLValue] { fields[key]?.vector ?? [] }

    /// `name` without its namespace (`messages.messagesSlice` → `messagesSlice`).
    public var shortName: String { name.split(separator: ".").last.map(String.init) ?? name }

    public var description: String {
        // Field names only: values can be message text.
        "\(name)(\(fields.keys.sorted().joined(separator: ", ")))"
    }
}

extension TLValue: ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    public init(integerLiteral value: Int32) { self = .int(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: TLValue...) { self = .vector(elements) }
}

extension TLObject {
    /// A value for a field.
    public var value: TLValue { .object(self) }
}
