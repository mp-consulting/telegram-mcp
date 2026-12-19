import Foundation

/// Encodes and decodes `TLObject`s with the schema.
public struct TLCoder: Sendable {
    public let schema: TLSchema

    public init(schema: TLSchema = .shared) { self.schema = schema }

    static let vectorID: UInt32 = 0x1CB5_C415
    static let boolTrueID: UInt32 = 0x9972_75B5
    static let boolFalseID: UInt32 = 0xBC79_9737
    static let gzipPackedID: UInt32 = 0x3072_CFA1

    // MARK: Encoding

    /// A constructor or a function call, with its id.
    public func encode(_ object: TLObject) throws -> Data {
        var writer = TLWriter()
        try write(object, boxed: true, to: &writer)
        return writer.data
    }

    func combinator(named name: String) throws -> TLCombinator {
        if let found = schema.functions[name] ?? schema.constructors[name] { return found }
        throw TLError("TL: no constructor or function \(name) in layer \(TLSchema.layer)")
    }

    func write(_ object: TLObject, boxed: Bool, to writer: inout TLWriter) throws {
        let combinator = try combinator(named: object.name)
        if boxed { writer.uint32(combinator.id) }
        // Flags first: a bit for every conditional field that is present (a `true` flag counts when true).
        var flags: [String: UInt32] = [:]
        for param in combinator.params {
            guard case .conditional(let field, let bit, let inner) = param.type, let value = object.fields[param.name] else { continue }
            if inner == .trueFlag, value.bool != true { continue }
            flags[field, default: 0] |= 1 << UInt32(bit)
        }
        for param in combinator.params {
            switch param.type {
            case .nat:
                writer.uint32(flags[param.name] ?? 0)
            case .conditional(_, _, let inner):
                guard let value = object.fields[param.name] else { continue }
                if inner == .trueFlag { continue }
                try write(value, as: inner, field: "\(object.name).\(param.name)", to: &writer)
            default:
                guard let value = object.fields[param.name] else {
                    throw TLError("TL: \(object.name) needs \(param.name)")
                }
                try write(value, as: param.type, field: "\(object.name).\(param.name)", to: &writer)
            }
        }
    }

    func write(_ value: TLValue, as type: TLType, field: String, to writer: inout TLWriter) throws {
        func mismatch() -> TLError { TLError("TL: \(field) has the wrong type") }
        switch type {
        case .int:
            guard let int = value.int else { throw mismatch() }
            writer.int32(int)
        case .long:
            guard let long = value.long else { throw mismatch() }
            writer.int64(long)
        case .double:
            switch value {
            case .double(let double): writer.double(double)
            case .int(let int): writer.double(Double(int))
            default: throw mismatch()
            }
        case .string, .bytes:
            guard let bytes = value.bytes else { throw mismatch() }
            writer.bytes(bytes)
        case .int128, .int256:
            guard let bytes = value.bytes, bytes.count == (type == .int128 ? 16 : 32) else { throw mismatch() }
            writer.raw(bytes)
        case .bool:
            guard let bool = value.bool else { throw mismatch() }
            writer.uint32(bool ? Self.boolTrueID : Self.boolFalseID)
        case .vector(let element), .bareVector(let element):
            guard let items = value.vector else { throw mismatch() }
            if case .vector = type { writer.uint32(Self.vectorID) }
            writer.int32(Int32(items.count))
            for item in items { try write(item, as: element, field: field, to: &writer) }
        case .boxed, .query, .typeVariable:
            guard let object = value.object else { throw mismatch() }
            try write(object, boxed: true, to: &writer)
        case .bare:
            guard let object = value.object else { throw mismatch() }
            try write(object, boxed: false, to: &writer)
        case .nat, .trueFlag, .conditional:
            throw mismatch()
        }
    }

    // MARK: Decoding

    /// Any boxed object.
    public func decode(_ data: Data) throws -> TLValue {
        var reader = TLReader(data)
        return try read(.boxed("Object"), from: &reader)
    }

    /// A value of a known type (a function's result).
    public func decode(_ data: Data, as type: TLType) throws -> TLValue {
        var reader = TLReader(data)
        return try read(type, from: &reader)
    }

    public func read(_ type: TLType, from reader: inout TLReader) throws -> TLValue {
        switch type {
        case .int: return .int(try reader.int32())
        case .long: return .long(try reader.int64())
        case .double: return .double(try reader.double())
        // Kept as bytes: MTProto itself puts binary data in `string` fields.
        case .string: return .bytes(try reader.bytes())
        case .bytes: return .bytes(try reader.bytes())
        case .int128: return .int128(try reader.raw(16))
        case .int256: return .int256(try reader.raw(32))
        case .bool, .boxed, .query, .typeVariable:
            return try readBoxed(expecting: type, from: &reader)
        case .vector(let element):
            let id = try reader.uint32()
            if id == Self.gzipPackedID {
                var inner = TLReader(try Gzip.inflate(try reader.bytes()))
                return try read(type, from: &inner)
            }
            guard id == Self.vectorID else { throw TLError(String(format: "TL: expected a vector, got %08x", id)) }
            return try readItems(element, from: &reader)
        case .bareVector(let element):
            return try readItems(element, from: &reader)
        case .bare(let name):
            guard let combinator = schema.constructors[name] else { throw TLError("TL: no constructor \(name)") }
            return .object(try readFields(of: combinator, from: &reader))
        case .nat: return .int(try reader.int32())
        case .trueFlag: return .bool(true)
        case .conditional(_, _, let inner): return try read(inner, from: &reader)
        }
    }

    func readItems(_ element: TLType, from reader: inout TLReader) throws -> TLValue {
        let count = Int(try reader.int32())
        guard count >= 0, count <= reader.remaining else { throw TLError("TL: bad vector length \(count)") }
        var items: [TLValue] = []
        items.reserveCapacity(count)
        for _ in 0..<count { items.append(try read(element, from: &reader)) }
        return .vector(items)
    }

    func readBoxed(expecting type: TLType, from reader: inout TLReader) throws -> TLValue {
        let id = try reader.uint32()
        switch id {
        case Self.boolTrueID: return .bool(true)
        case Self.boolFalseID: return .bool(false)
        case Self.gzipPackedID:
            var inner = TLReader(try Gzip.inflate(try reader.bytes()))
            return try read(type, from: &inner)
        case Self.vectorID:
            // A vector where any object may stand (an unknown element type): only objects can be read.
            let count = Int(try reader.int32())
            guard count >= 0, count <= reader.remaining else { throw TLError("TL: bad vector length \(count)") }
            var items: [TLValue] = []
            for _ in 0..<count { items.append(try readBoxed(expecting: .boxed("Object"), from: &reader)) }
            return .vector(items)
        default:
            // Functions too: a call can be a field (`invokeWithLayer`'s query), and a server reads them.
            guard let combinator = schema.constructorsByID[id] ?? schema.functionsByID[id] else {
                throw TLError(String(format: "TL: unknown constructor %08x (layer %d)", id, TLSchema.layer))
            }
            return .object(try readFields(of: combinator, from: &reader))
        }
    }

    func readFields(of combinator: TLCombinator, from reader: inout TLReader) throws -> TLObject {
        var object = TLObject(combinator.name)
        var flags: [String: UInt32] = [:]
        for param in combinator.params {
            switch param.type {
            case .nat:
                let value = try reader.uint32()
                flags[param.name] = value
            case .conditional(let field, let bit, let inner):
                guard (flags[field] ?? 0) & (1 << UInt32(bit)) != 0 else { continue }
                object.fields[param.name] = inner == .trueFlag ? .bool(true) : try read(inner, from: &reader)
            default:
                object.fields[param.name] = try read(param.type, from: &reader)
            }
        }
        return object
    }
}
