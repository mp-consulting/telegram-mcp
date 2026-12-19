import Foundation

/// A parameter's type, as the schema writes it.
public indirect enum TLType: Sendable, Equatable {
    /// `#`: a bit field that says which conditional parameters are present.
    case nat
    /// `flags.3?T`
    case conditional(flags: String, bit: Int, TLType)
    /// `true` (only behind a flag: its presence is the value).
    case trueFlag
    case int, long, double, string, bytes, int128, int256
    /// `Bool`: `boolTrue` or `boolFalse`.
    case bool
    /// `Vector<T>`: with its constructor id.
    case vector(TLType)
    /// `vector<T>`: the count and the elements, no constructor id.
    case bareVector(TLType)
    /// A boxed type (`Message`, `messages.Messages`): a constructor id and its fields.
    case boxed(String)
    /// A bare constructor (`%Message`, lower-case names): its fields only.
    case bare(String)
    /// `!X`: a whole function call (invokeWithLayer, initConnection).
    case query
    /// `X`: the type a generic function returns.
    case typeVariable

    static func parse(_ text: String) -> TLType {
        if let question = text.firstIndex(of: "?"), text.hasPrefix("flags") || text.contains(".") {
            let condition = text[..<question]
            let parts = condition.split(separator: ".")
            if parts.count == 2, let bit = Int(parts[1]) {
                return .conditional(flags: String(parts[0]), bit: bit, parse(String(text[text.index(after: question)...])))
            }
        }
        switch text {
        case "#": return .nat
        case "true": return .trueFlag
        case "int": return .int
        case "long": return .long
        case "double": return .double
        case "string": return .string
        case "bytes": return .bytes
        case "int128": return .int128
        case "int256": return .int256
        case "Bool": return .bool
        case "!X": return .query
        case "X": return .typeVariable
        default: break
        }
        if text.hasPrefix("Vector<"), text.hasSuffix(">") { return .vector(parse(String(text.dropFirst(7).dropLast()))) }
        if text.hasPrefix("vector<"), text.hasSuffix(">") { return .bareVector(parse(String(text.dropFirst(7).dropLast()))) }
        if text.hasPrefix("%") { return .bare(String(text.dropFirst())) }
        let last = text.split(separator: ".").last.map(String.init) ?? text
        if let first = last.first, first.isLowercase { return .bare(text) }
        return .boxed(text)
    }
}

public struct TLParam: Sendable {
    public var name: String
    public var type: TLType
}

/// A constructor or a function.
public struct TLCombinator: Sendable {
    public var name: String
    public var id: UInt32
    public var params: [TLParam]
    /// The type it builds, or the type a function returns.
    public var result: String
    public var isFunction: Bool

    /// What a function's answer decodes as.
    public var resultType: TLType {
        if result == "X" { return .typeVariable }
        return TLType.parse(result)
    }
}

/// The schema, read from the `.tl` text at first use.
public final class TLSchema: Sendable {
    public let constructorsByID: [UInt32: TLCombinator]
    public let constructors: [String: TLCombinator]
    public let functions: [String: TLCombinator]
    public let functionsByID: [UInt32: TLCombinator]

    public init(sources: [String]) {
        var constructorsByID: [UInt32: TLCombinator] = [:]
        var constructors: [String: TLCombinator] = [:]
        var functions: [String: TLCombinator] = [:]
        var functionsByID: [UInt32: TLCombinator] = [:]
        for source in sources {
            var inFunctions = false
            for rawLine in source.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line == "---functions---" { inFunctions = true; continue }
                if line == "---types---" { inFunctions = false; continue }
                guard !line.isEmpty, !line.hasPrefix("//"), let combinator = TLSchema.parseLine(line, isFunction: inFunctions) else { continue }
                if inFunctions {
                    functions[combinator.name] = combinator
                    functionsByID[combinator.id] = combinator
                } else {
                    constructors[combinator.name] = combinator
                    constructorsByID[combinator.id] = combinator
                }
            }
        }
        self.constructorsByID = constructorsByID
        self.constructors = constructors
        self.functions = functions
        self.functionsByID = functionsByID
    }

    /// `name#id {X:Type} a:int b:flags.0?string = Type;` → a combinator. Built-in lines (`int ? = Int`, vector) give nil.
    static func parseLine(_ line: String, isFunction: Bool) -> TLCombinator? {
        guard let equals = line.range(of: " = ", options: .backwards) else { return nil }
        let left = line[..<equals.lowerBound]
        var result = String(line[equals.upperBound...])
        if result.hasSuffix(";") { result.removeLast() }
        result = result.trimmingCharacters(in: .whitespaces)
        var words = left.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        let head = words.removeFirst()
        guard let hash = head.firstIndex(of: "#") else { return nil }
        let name = String(head[..<hash])
        guard name != "vector", let id = UInt32(head[head.index(after: hash)...], radix: 16) else { return nil }
        var params: [TLParam] = []
        for word in words {
            if word.hasPrefix("{") { continue }  // {X:Type}
            guard let colon = word.firstIndex(of: ":") else { return nil }  // `# [ t ]` and the like
            params.append(TLParam(name: String(word[..<colon]), type: TLType.parse(String(word[word.index(after: colon)...]))))
        }
        return TLCombinator(name: name, id: id, params: params, result: result, isFunction: isFunction)
    }

    /// The schema this client speaks: MTProto's service messages and Telegram's API at `layer`.
    public static let shared = TLSchema(sources: [TLSchemaText.mtproto, TLSchemaText.api])
    public static var layer: Int32 { TLSchemaText.layer }
}
