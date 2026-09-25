/// A record field that could not be read.
public struct RecordDecodingError: Error, Equatable, CustomStringConvertible {
    /// Where in the record, e.g. `acquisition.price.amount` or `plantIds[1]`.
    public let path: String
    public let message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }

    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

/// A value stored as a JSON object in the repository.
///
/// Every type keeps the keys it does not know in `extra` and writes them back,
/// so fields added by a newer app version or by hand on the Mac survive a
/// round trip through an older app.
public protocol JSONObjectConvertible: Sendable, Equatable {
    init(json: JSONValue, path: String) throws(RecordDecodingError)
    var json: JSONValue { get }
}

extension JSONObjectConvertible {
    public init(json: JSONValue) throws(RecordDecodingError) {
        try self.init(json: json, path: "")
    }
}

/// A string-backed enum that also keeps values this version does not know.
public protocol OpenEnum: RawRepresentable, Hashable, Sendable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
    static var known: [Self] { get }
}

extension OpenEnum {
    public var description: String { rawValue }
    public var isKnown: Bool { Self.known.contains(self) }
}

/// Takes fields out of a JSON object one by one; what is left over is `extra`.
struct FieldReader {
    private(set) var remaining: [String: JSONValue]
    let path: String

    init(_ value: JSONValue, path: String) throws(RecordDecodingError) {
        guard case .object(let fields) = value else {
            throw RecordDecodingError(path: path, message: "expected an object")
        }
        remaining = fields
        self.path = path
    }

    func child(_ key: String) -> String {
        path.isEmpty ? key : "\(path).\(key)"
    }

    mutating func required<T>(
        _ key: String, _ convert: (JSONValue, String) throws(RecordDecodingError) -> T
    ) throws(RecordDecodingError) -> T {
        guard let value = remaining.removeValue(forKey: key) else {
            throw RecordDecodingError(path: child(key), message: "missing required field")
        }
        return try convert(value, child(key))
    }

    mutating func optional<T>(
        _ key: String, _ convert: (JSONValue, String) throws(RecordDecodingError) -> T
    ) throws(RecordDecodingError) -> T? {
        guard let value = remaining.removeValue(forKey: key) else { return nil }
        return try convert(value, child(key))
    }
}

/// Builds a JSON object, starting from the unknown fields to keep.
struct FieldWriter {
    private var fields: [String: JSONValue]

    init(_ extra: [String: JSONValue]) {
        fields = extra
    }

    mutating func set(_ key: String, _ value: JSONValue?) {
        fields[key] = value
    }

    var json: JSONValue { .object(fields) }
}

/// Converters from JSON values to field types, reporting the field path on error.
enum Decode {
    static func string(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> String {
        guard case .string(let s) = v else { throw RecordDecodingError(path: path, message: "expected a string") }
        return s
    }

    static func number(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> JSONNumber {
        guard case .number(let n) = v else { throw RecordDecodingError(path: path, message: "expected a number") }
        return n
    }

    static func int(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> Int {
        guard let i = try number(v, path).intValue else {
            throw RecordDecodingError(path: path, message: "expected an integer")
        }
        return i
    }

    static func bool(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> Bool {
        guard case .bool(let b) = v else { throw RecordDecodingError(path: path, message: "expected a boolean") }
        return b
    }

    static func ulid(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> ULID {
        guard let id = ULID(rawValue: try string(v, path)) else {
            throw RecordDecodingError(path: path, message: "expected a ULID")
        }
        return id
    }

    static func date(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> LocalDate {
        guard let d = LocalDate(rawValue: try string(v, path)) else {
            throw RecordDecodingError(path: path, message: "expected a date (YYYY-MM-DD)")
        }
        return d
    }

    static func timestamp(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> Timestamp {
        guard let t = Timestamp(rawValue: try string(v, path)) else {
            throw RecordDecodingError(path: path, message: "expected an RFC 3339 date-time")
        }
        return t
    }

    static func openEnum<E: OpenEnum>(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> E {
        E(rawValue: try string(v, path))
    }

    static func object<T: JSONObjectConvertible>(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> T {
        try T(json: v, path: path)
    }

    static func array<T>(
        _ element: @escaping (JSONValue, String) throws(RecordDecodingError) -> T
    ) -> (JSONValue, String) throws(RecordDecodingError) -> [T] {
        { (v: JSONValue, path: String) throws(RecordDecodingError) -> [T] in
            guard case .array(let items) = v else {
                throw RecordDecodingError(path: path, message: "expected an array")
            }
            var out: [T] = []
            out.reserveCapacity(items.count)
            for (i, item) in items.enumerated() {
                out.append(try element(item, "\(path)[\(i)]"))
            }
            return out
        }
    }
}

extension JSONValue {
    static func int(_ i: Int) -> JSONValue { .number(JSONNumber(i)) }
    static func strings(_ values: [String]) -> JSONValue { .array(values.map { .string($0) }) }
    static func ulids(_ values: [ULID]) -> JSONValue { .array(values.map { .string($0.rawValue) }) }
    static func objects(_ values: [some JSONObjectConvertible]) -> JSONValue { .array(values.map(\.json)) }
}
