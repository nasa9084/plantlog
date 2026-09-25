/// An error found while parsing JSON text.
public struct JSONParseError: Error, Equatable, CustomStringConvertible {
    /// Byte offset in the input where the problem was found.
    public let offset: Int
    public let message: String

    public var description: String { "JSON parse error at byte \(offset): \(message)" }
}

/// Parses JSON text into `JSONValue`.
///
/// It mirrors how plantctl (Go's encoding/json) reads files: number literals are
/// kept verbatim and unpaired surrogate escapes become U+FFFD. It is stricter in
/// two places: duplicate object keys and invalid UTF-8 are errors, so a value is
/// never dropped or altered silently.
public enum JSONParser {
    static let maxDepth = 512

    public static func parse(_ bytes: some Collection<UInt8>) throws(JSONParseError) -> JSONValue {
        var p = Parser(bytes: Array(bytes))
        p.skipWhitespace()
        let value = try p.parseValue(depth: 0)
        p.skipWhitespace()
        guard p.i == p.b.count else { throw p.error("unexpected data after the JSON value") }
        return value
    }
}

private struct Parser {
    let b: [UInt8]
    var i = 0

    init(bytes: [UInt8]) {
        b = bytes
    }

    func error(_ message: String) -> JSONParseError {
        JSONParseError(offset: i, message: message)
    }

    mutating func skipWhitespace() {
        while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 }
    }

    mutating func parseValue(depth: Int) throws(JSONParseError) -> JSONValue {
        guard depth < JSONParser.maxDepth else { throw error("nesting too deep") }
        guard i < b.count else { throw error("unexpected end of input") }
        switch b[i] {
        case UInt8(ascii: "{"): return try parseObject(depth: depth)
        case UInt8(ascii: "["): return try parseArray(depth: depth)
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try expectLiteral("true"); return .bool(true)
        case UInt8(ascii: "f"): try expectLiteral("false"); return .bool(false)
        case UInt8(ascii: "n"): try expectLiteral("null"); return .null
        default: return .number(try parseNumber())
        }
    }

    mutating func expectLiteral(_ word: String) throws(JSONParseError) {
        let w = Array(word.utf8)
        guard i + w.count <= b.count, b[i ..< i + w.count].elementsEqual(w) else {
            throw error("invalid literal")
        }
        i += w.count
    }

    mutating func parseObject(depth: Int) throws(JSONParseError) -> JSONValue {
        i += 1
        var fields: [String: JSONValue] = [:]
        skipWhitespace()
        if i < b.count, b[i] == UInt8(ascii: "}") {
            i += 1
            return .object(fields)
        }
        while true {
            skipWhitespace()
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw error("expected an object key") }
            let keyOffset = i
            let key = try parseString()
            guard fields[key] == nil else {
                throw JSONParseError(offset: keyOffset, message: "duplicate key \"\(key)\"")
            }
            skipWhitespace()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { throw error("expected ':'") }
            i += 1
            skipWhitespace()
            fields[key] = try parseValue(depth: depth + 1)
            skipWhitespace()
            guard i < b.count else { throw error("unexpected end of input") }
            if b[i] == UInt8(ascii: ",") {
                i += 1
                continue
            }
            guard b[i] == UInt8(ascii: "}") else { throw error("expected ',' or '}'") }
            i += 1
            return .object(fields)
        }
    }

    mutating func parseArray(depth: Int) throws(JSONParseError) -> JSONValue {
        i += 1
        var items: [JSONValue] = []
        skipWhitespace()
        if i < b.count, b[i] == UInt8(ascii: "]") {
            i += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            items.append(try parseValue(depth: depth + 1))
            skipWhitespace()
            guard i < b.count else { throw error("unexpected end of input") }
            if b[i] == UInt8(ascii: ",") {
                i += 1
                continue
            }
            guard b[i] == UInt8(ascii: "]") else { throw error("expected ',' or ']'") }
            i += 1
            return .array(items)
        }
    }

    mutating func parseNumber() throws(JSONParseError) -> JSONNumber {
        let start = i
        while i < b.count, Parser.isNumberByte(b[i]) { i += 1 }
        let text = Array(b[start ..< i])
        guard !text.isEmpty, JSONNumber.isValid(text) else {
            i = start
            throw error("invalid value")
        }
        return JSONNumber(literal: String(decoding: text, as: UTF8.self))!
    }

    static func isNumberByte(_ c: UInt8) -> Bool {
        (c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")) || c == UInt8(ascii: "-") || c == UInt8(ascii: "+")
            || c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E")
    }

    mutating func parseString() throws(JSONParseError) -> String {
        let start = i
        i += 1 // opening quote
        var out: [UInt8] = []
        while true {
            guard i < b.count else { throw error("unterminated string") }
            let c = b[i]
            if c == UInt8(ascii: "\"") {
                i += 1
                // encoding/json would silently replace invalid UTF-8; reject it so
                // a damaged file surfaces as a sync problem instead.
                guard let s = String(validating: out, as: UTF8.self) else {
                    throw JSONParseError(offset: start, message: "invalid UTF-8 in string")
                }
                return s
            }
            if c < 0x20 {
                throw error("control character in string")
            }
            if c != UInt8(ascii: "\\") {
                out.append(c)
                i += 1
                continue
            }
            i += 1
            guard i < b.count else { throw error("unterminated escape") }
            let e = b[i]
            i += 1
            switch e {
            case UInt8(ascii: "\""): out.append(UInt8(ascii: "\""))
            case UInt8(ascii: "\\"): out.append(UInt8(ascii: "\\"))
            case UInt8(ascii: "/"): out.append(UInt8(ascii: "/"))
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "u"):
                let scalar = try parseUnicodeEscape()
                UTF8.encode(scalar) { out.append($0) }
            default:
                i -= 1
                throw error("invalid escape")
            }
        }
    }

    /// Reads the hex digits after `\u` (and a following low surrogate escape).
    /// Unpaired surrogates become U+FFFD, matching encoding/json.
    mutating func parseUnicodeEscape() throws(JSONParseError) -> Unicode.Scalar {
        let hi = try hex4()
        if (0xD800 ... 0xDBFF).contains(hi) {
            if i + 6 <= b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                let save = i
                i += 2
                let lo = try hex4()
                if (0xDC00 ... 0xDFFF).contains(lo) {
                    let v = 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00)
                    return Unicode.Scalar(v)!
                }
                i = save
            }
            return "\u{FFFD}"
        }
        if (0xDC00 ... 0xDFFF).contains(hi) {
            return "\u{FFFD}"
        }
        return Unicode.Scalar(hi)!
    }

    mutating func hex4() throws(JSONParseError) -> UInt32 {
        guard i + 4 <= b.count else { throw error("invalid \\u escape") }
        var v: UInt32 = 0
        for _ in 0 ..< 4 {
            let c = b[i]
            let d: UInt32
            switch c {
            case UInt8(ascii: "0") ... UInt8(ascii: "9"): d = UInt32(c - UInt8(ascii: "0"))
            case UInt8(ascii: "a") ... UInt8(ascii: "f"): d = UInt32(c - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A") ... UInt8(ascii: "F"): d = UInt32(c - UInt8(ascii: "A") + 10)
            default: throw error("invalid \\u escape")
            }
            v = v << 4 | d
            i += 1
        }
        return v
    }
}
