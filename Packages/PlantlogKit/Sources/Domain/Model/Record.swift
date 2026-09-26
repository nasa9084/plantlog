/// The five kinds of record, each in its own top-level directory.
public enum RecordKind: String, Sendable, CaseIterable {
    case plant, event, material, vendor, fair

    public var directory: String {
        switch self {
        case .plant: "plants"
        case .event: "events"
        case .material: "materials"
        case .vendor: "vendors"
        case .fair: "fairs"
        }
    }

    /// Nested objects whose fields are merged one by one, because they are
    /// edited independently (the purchase date and the price, say). Every
    /// other object and every array is replaced as a whole.
    public var mergeableObjects: Set<[String]> {
        switch self {
        case .plant: [["acquisition"]]
        default: []
        }
    }
}

/// A record's kind and id: enough to find it, wherever its file is.
public struct RecordRef: Hashable, Sendable, CustomStringConvertible {
    public let kind: RecordKind
    public let id: ULID

    public init(_ kind: RecordKind, _ id: ULID) {
        self.kind = kind
        self.id = id
    }

    public var description: String { "\(kind.rawValue)/\(id.rawValue)" }
}

/// A record file in the repository: what the sync engine reads and writes.
public enum Record: Sendable, Equatable {
    case plant(Plant)
    case event(Event)
    case material(Material)
    case vendor(Vendor)
    case fair(Fair)

    public var kind: RecordKind {
        switch self {
        case .plant: .plant
        case .event: .event
        case .material: .material
        case .vendor: .vendor
        case .fair: .fair
        }
    }

    public var id: ULID {
        switch self {
        case .plant(let r): r.id
        case .event(let r): r.id
        case .material(let r): r.id
        case .vendor(let r): r.id
        case .fair(let r): r.id
        }
    }

    public var ref: RecordRef { RecordRef(kind, id) }

    public var json: JSONValue {
        switch self {
        case .plant(let r): r.json
        case .event(let r): r.json
        case .material(let r): r.json
        case .vendor(let r): r.json
        case .fair(let r): r.json
        }
    }

    /// Reads `json` as a record of `kind`, wherever it came from. `path` is
    /// where the record sits inside a larger value, for error messages.
    public init(kind: RecordKind, json: JSONValue, path: String = "") throws(RecordDecodingError) {
        switch kind {
        case .plant: self = .plant(try Plant(json: json, path: path))
        case .event: self = .event(try Event(json: json, path: path))
        case .material: self = .material(try Material(json: json, path: path))
        case .vendor: self = .vendor(try Vendor(json: json, path: path))
        case .fair: self = .fair(try Fair(json: json, path: path))
        }
    }

    /// Where the record lives: `plants/<id>.json`, `events/YYYY/MM/<id>.json`, ...
    /// Changing an event's date to another month changes its path. The year and
    /// month are the first seven characters of the date, as plantctl checks them.
    public var path: String {
        switch self {
        case .event(let e):
            let date = e.date.rawValue
            return "events/\(date.prefix(4))/\(date.dropFirst(5).prefix(2))/\(e.id.rawValue).json"
        default:
            return "\(kind.directory)/\(id.rawValue).json"
        }
    }

    /// The file contents in canonical form.
    public func encoded() -> [UInt8] {
        CanonicalJSON.encode(json)
    }

    /// Reads a record file. The kind comes from the path, and the id and (for
    /// events) the year and month in the path must agree with the contents.
    public static func decode(path: String, bytes: some Collection<UInt8>) throws(RecordFileError) -> Record {
        guard let location = RecordPath(path) else {
            throw RecordFileError(path: path, reason: .unexpectedPath)
        }
        let json: JSONValue
        do {
            json = try JSONParser.parse(bytes)
        } catch {
            throw RecordFileError(path: path, reason: .invalidJSON(error))
        }
        let record: Record
        do {
            record = try Record(kind: location.kind, json: json)
        } catch {
            throw RecordFileError(path: path, reason: .invalidField(error))
        }
        guard record.path == path else {
            throw RecordFileError(path: path, reason: .pathMismatch(expected: record.path))
        }
        return record
    }
}

/// The parts of a record file path.
public struct RecordPath: Sendable, Equatable {
    public let kind: RecordKind
    public let id: ULID

    /// Whether a file belongs to the records: it is inside one of the record
    /// directories and is not a `.gitkeep` placeholder. Such a file that is
    /// not a valid record path is a problem to report, not something to skip.
    public static func isInRecordDirectory(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 1, let top = parts.first, RecordKind.allCases.contains(where: { $0.directory == top })
        else { return false }
        return parts.last != ".gitkeep"
    }

    /// Returns nil for paths outside the record layout (README.md, schema/, ...).
    public init?(_ path: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let file = parts.last, file.hasSuffix(".json"),
              let id = ULID(rawValue: String(file.dropLast(5)))
        else { return nil }
        switch parts.count {
        case 2:
            guard let kind = RecordKind.allCases.first(where: { $0 != .event && $0.directory == parts[0] }) else {
                return nil
            }
            self.kind = kind
        case 4:
            guard parts[0] == "events", parts[1].count == 4, parts[2].count == 2,
                  parts[1].allSatisfy(\.isASCIIDigit), parts[2].allSatisfy(\.isASCIIDigit)
            else { return nil }
            kind = .event
        default:
            return nil
        }
        self.id = id
    }
}

/// A record file that could not be read.
public struct RecordFileError: Error, Equatable, CustomStringConvertible {
    public enum Reason: Equatable, Sendable {
        case unexpectedPath
        case invalidJSON(JSONParseError)
        case invalidField(RecordDecodingError)
        /// The id or date inside the file does not match where the file is.
        case pathMismatch(expected: String)
    }

    public let path: String
    public let reason: Reason

    public var description: String {
        switch reason {
        case .unexpectedPath: "\(path): not a record path"
        case .invalidJSON(let e): "\(path): \(e)"
        case .invalidField(let e): "\(path): \(e)"
        case .pathMismatch(let expected): "\(path): contents belong at \(expected)"
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
