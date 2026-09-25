/// Writes JSON in the repository's canonical form.
///
/// The bytes must match plantctl's `Canonical` (Go's encoding/json with
/// `SetEscapeHTML(false)` and a two-space indent) exactly, or every write from
/// the app would show up as a formatting diff. The golden files in the tests
/// were produced by plantctl; regenerate them there if the format ever changes.
public enum CanonicalJSON {
    /// Encodes `value`: object keys sorted by UTF-8 bytes, two-space indent,
    /// `"key": value`, and a trailing newline.
    public static func encode(_ value: JSONValue) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(256)
        write(value, level: 0, into: &out)
        out.append(0x0A)
        return out
    }

    /// Parses `bytes` and re-encodes them in canonical form.
    public static func canonicalize(_ bytes: some Collection<UInt8>) throws(JSONParseError) -> [UInt8] {
        encode(try JSONParser.parse(bytes))
    }

    private static func write(_ value: JSONValue, level: Int, into out: inout [UInt8]) {
        switch value {
        case .object(let fields):
            guard !fields.isEmpty else {
                out.append(contentsOf: [UInt8(ascii: "{"), UInt8(ascii: "}")])
                return
            }
            out.append(contentsOf: [UInt8(ascii: "{"), 0x0A])
            let keys = fields.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            for (n, key) in keys.enumerated() {
                indent(level + 1, into: &out)
                writeString(key, into: &out)
                out.append(contentsOf: [UInt8(ascii: ":"), UInt8(ascii: " ")])
                write(fields[key]!, level: level + 1, into: &out)
                if n < keys.count - 1 { out.append(UInt8(ascii: ",")) }
                out.append(0x0A)
            }
            indent(level, into: &out)
            out.append(UInt8(ascii: "}"))
        case .array(let items):
            guard !items.isEmpty else {
                out.append(contentsOf: [UInt8(ascii: "["), UInt8(ascii: "]")])
                return
            }
            out.append(contentsOf: [UInt8(ascii: "["), 0x0A])
            for (n, item) in items.enumerated() {
                indent(level + 1, into: &out)
                write(item, level: level + 1, into: &out)
                if n < items.count - 1 { out.append(UInt8(ascii: ",")) }
                out.append(0x0A)
            }
            indent(level, into: &out)
            out.append(UInt8(ascii: "]"))
        case .string(let s):
            writeString(s, into: &out)
        case .number(let n):
            out.append(contentsOf: n.literal.utf8)
        case .bool(let v):
            out.append(contentsOf: (v ? "true" : "false").utf8)
        case .null:
            out.append(contentsOf: "null".utf8)
        }
    }

    private static func indent(_ level: Int, into out: inout [UInt8]) {
        out.append(contentsOf: repeatElement(UInt8(ascii: " "), count: level * 2))
    }

    private static let hex = Array("0123456789abcdef".utf8)

    /// Escapes like encoding/json with HTML escaping off: `"` and backslash, the
    /// short forms for backspace, form feed, newline, carriage return and tab,
    /// other control characters as a six-character escape with lower-case hex,
    /// and U+2028 / U+2029 (line and paragraph separator) as six-character
    /// escapes too. Everything else, including `<`, `>`, `&` and DEL, is written
    /// as UTF-8.
    private static func writeString(_ s: String, into out: inout [UInt8]) {
        let backslash = UInt8(ascii: "\\")
        out.append(UInt8(ascii: "\""))
        for scalar in s.unicodeScalars {
            let v = Int(scalar.value)
            switch v {
            case 0x22: out.append(contentsOf: [backslash, UInt8(ascii: "\"")])
            case 0x5C: out.append(contentsOf: [backslash, backslash])
            case 0x08: out.append(contentsOf: [backslash, UInt8(ascii: "b")])
            case 0x0C: out.append(contentsOf: [backslash, UInt8(ascii: "f")])
            case 0x0A: out.append(contentsOf: [backslash, UInt8(ascii: "n")])
            case 0x0D: out.append(contentsOf: [backslash, UInt8(ascii: "r")])
            case 0x09: out.append(contentsOf: [backslash, UInt8(ascii: "t")])
            case 0x00 ..< 0x20, 0x2028, 0x2029:
                out.append(contentsOf: [backslash, UInt8(ascii: "u"),
                                        hex[(v >> 12) & 0xF], hex[(v >> 8) & 0xF], hex[(v >> 4) & 0xF], hex[v & 0xF]])
            default:
                UTF8.encode(scalar) { out.append($0) }
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}
