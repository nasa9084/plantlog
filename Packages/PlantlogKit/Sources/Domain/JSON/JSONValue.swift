/// A JSON value that keeps number literals exactly as written, so records read
/// from the repository can be written back byte-for-byte.
public enum JSONValue: Sendable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(JSONNumber)
    case bool(Bool)
    case null
}

/// A JSON number stored as its literal text (for example `1.50` stays `1.50`).
public struct JSONNumber: Sendable, Hashable, CustomStringConvertible {
    public let literal: String

    /// Returns nil unless `literal` follows the JSON number grammar.
    public init?(literal: String) {
        guard JSONNumber.isValid(Array(literal.utf8)) else { return nil }
        self.literal = literal
    }

    public init(_ value: Int) {
        literal = String(value)
    }

    /// Integral values are written without a fractional part (500, not 500.0).
    public init(_ value: Double) {
        precondition(value.isFinite, "JSON cannot represent \(value)")
        if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
            literal = String(Int(value))
        } else {
            literal = String(value)
        }
    }

    /// The value as an Int when it is integral and in range (1e3 and 1.0 count).
    public var intValue: Int? {
        if let i = Int(literal) { return i }
        guard let d = Double(literal), d == d.rounded(), abs(d) < 9_007_199_254_740_992 else { return nil }
        return Int(d)
    }

    public var doubleValue: Double {
        Double(literal) ?? .nan
    }

    public var description: String { literal }

    // -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
    static func isValid(_ b: [UInt8]) -> Bool {
        var i = 0
        func digits() -> Int {
            let start = i
            while i < b.count, b[i] >= UInt8(ascii: "0"), b[i] <= UInt8(ascii: "9") { i += 1 }
            return i - start
        }
        if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
        guard i < b.count else { return false }
        if b[i] == UInt8(ascii: "0") {
            i += 1
        } else if b[i] >= UInt8(ascii: "1"), b[i] <= UInt8(ascii: "9") {
            _ = digits()
        } else {
            return false
        }
        if i < b.count, b[i] == UInt8(ascii: ".") {
            i += 1
            guard digits() > 0 else { return false }
        }
        if i < b.count, b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") {
            i += 1
            if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
            guard digits() > 0 else { return false }
        }
        return i == b.count
    }
}
