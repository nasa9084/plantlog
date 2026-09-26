/// One change the user made, waiting in the outbox.
///
/// The outbox keeps changes rather than finished files, so a push that loses
/// the race against another commit (a hand edit on the Mac, say) can replay
/// them on top of that commit. Each change carries what it needs to notice a
/// concurrent edit: an update carries the value every field had when the user
/// started editing.
public enum Change: Sendable, Equatable {
    /// A new record. Its id is new, so it never collides with anything.
    case create(Record)
    /// Changed fields of an existing record.
    case update(RecordRef, [FieldEdit])
    /// Removes a record that was entered by mistake. `base` is the record as
    /// the user last saw it.
    case delete(RecordRef, base: JSONValue)
    /// Links photos to an event, keeping any linked elsewhere in the meantime.
    case attachPhotos(event: ULID, [PhotoRef])

    /// The update that turns `old` into `new`, two versions of one record, or
    /// nil when nothing changed.
    public static func edit(from old: Record, to new: Record) -> Change? {
        precondition(old.ref == new.ref, "edit(from:to:) needs two versions of the same record")
        guard case .object(let a) = old.json, case .object(let b) = new.json else { return nil }
        let edits = FieldEdit.differences(from: a, to: b, mergeable: old.kind.mergeableObjects)
        return edits.isEmpty ? nil : .update(old.ref, edits)
    }

    /// The record the change applies to.
    public var target: RecordRef {
        switch self {
        case .create(let record): record.ref
        case .update(let ref, _): ref
        case .delete(let ref, _): ref
        case .attachPhotos(let event, _): RecordRef(.event, event)
        }
    }
}

/// A change to one field. `old` is the value when the user started editing;
/// nil means the field was absent (and for `new`, that it is removed).
public struct FieldEdit: Sendable, Equatable {
    /// Keys from the top of the record, such as `["acquisition", "date"]`.
    public var path: [String]
    public var old: JSONValue?
    public var new: JSONValue?

    public init(path: [String], old: JSONValue?, new: JSONValue?) {
        self.path = path
        self.old = old
        self.new = new
    }

    /// The fields that differ, compared key by key at the top level and inside
    /// the `mergeable` objects. A missing mergeable object counts as empty, so
    /// filling in an acquisition adds its fields one by one.
    static func differences(
        from old: [String: JSONValue], to new: [String: JSONValue], mergeable: Set<[String]>, at path: [String] = []
    ) -> [FieldEdit] {
        var edits: [FieldEdit] = []
        let keys = Set(old.keys).union(new.keys).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        for key in keys where old[key] != new[key] {
            let field = path + [key]
            if mergeable.contains(field), let a = old[key].fieldsOrEmpty, let b = new[key].fieldsOrEmpty {
                edits += differences(from: a, to: b, mergeable: mergeable, at: field)
            } else {
                edits.append(FieldEdit(path: field, old: old[key], new: new[key]))
            }
        }
        return edits
    }
}

private extension Optional<JSONValue> {
    var fieldsOrEmpty: [String: JSONValue]? {
        switch self {
        case .none: [:]
        case .object(let fields)?: fields
        default: nil
        }
    }
}

extension JSONValue {
    /// The value at `path` through nested objects, or nil when a step is missing.
    func value(at path: [String]) -> JSONValue? {
        var current = self
        for key in path {
            guard case .object(let fields) = current, let next = fields[key] else { return nil }
            current = next
        }
        return current
    }

    /// Sets the value at `path`, creating objects on the way; nil removes it.
    /// A nested object left empty by a removal is removed too, so clearing
    /// every field of an acquisition leaves no `"acquisition": {}` behind.
    mutating func set(_ value: JSONValue?, at path: ArraySlice<String>) {
        guard let key = path.first else {
            if let value { self = value }
            return
        }
        var fields: [String: JSONValue] = [:]
        if case .object(let existing) = self { fields = existing }
        if path.count == 1 {
            fields[key] = value
        } else {
            var child = fields[key] ?? .object([:])
            child.set(value, at: path.dropFirst())
            if value == nil, child == .object([:]) {
                fields[key] = nil
            } else {
                fields[key] = child
            }
        }
        self = .object(fields)
    }
}

// MARK: - Storage in the outbox

extension Change {
    /// The change as JSON, for the outbox table.
    public var json: JSONValue {
        switch self {
        case .create(let record):
            .object(["op": .string("create"), "kind": .string(record.kind.rawValue), "record": record.json])
        case .update(let ref, let edits):
            .object([
                "op": .string("update"), "kind": .string(ref.kind.rawValue), "id": .string(ref.id.rawValue),
                "edits": .array(edits.map(\.json)),
            ])
        case .delete(let ref, let base):
            .object([
                "op": .string("delete"), "kind": .string(ref.kind.rawValue), "id": .string(ref.id.rawValue),
                "base": base,
            ])
        case .attachPhotos(let event, let photos):
            .object(["op": .string("attachPhotos"), "id": .string(event.rawValue), "photos": .objects(photos)])
        }
    }

    public init(json: JSONValue) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: "")
        switch try r.required("op", Decode.string) {
        case "create":
            let kind = try r.required("kind", Decode.recordKind)
            self = .create(try r.required("record") { (v: JSONValue, path: String) throws(RecordDecodingError) in
                try Record(kind: kind, json: v, path: path)
            })
        case "update":
            let ref = RecordRef(try r.required("kind", Decode.recordKind), try r.required("id", Decode.ulid))
            self = .update(ref, try r.required("edits", Decode.array(Decode.fieldEdit)))
        case "delete":
            let ref = RecordRef(try r.required("kind", Decode.recordKind), try r.required("id", Decode.ulid))
            self = .delete(ref, base: try r.required("base", Decode.any))
        case "attachPhotos":
            self = .attachPhotos(
                event: try r.required("id", Decode.ulid), try r.required("photos", Decode.array(Decode.object))
            )
        case let other:
            throw RecordDecodingError(path: "op", message: "unknown operation \"\(other)\"")
        }
    }
}

extension Conflict {
    /// The conflict as JSON, for the conflict log.
    public var json: JSONValue {
        var fields: [String: JSONValue] = [
            "kind": .string(record.kind.rawValue), "id": .string(record.id.rawValue), "field": .strings(field),
        ]
        fields["lost"] = lost
        fields["kept"] = kept
        return .object(fields)
    }

    public init(json: JSONValue) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: "")
        let ref = RecordRef(try r.required("kind", Decode.recordKind), try r.required("id", Decode.ulid))
        self.init(
            record: ref,
            field: try r.required("field", Decode.array(Decode.string)),
            lost: try r.optional("lost", Decode.any),
            kept: try r.optional("kept", Decode.any)
        )
    }
}

extension FieldEdit {
    /// `old` and `new` are left out when absent, so an absent field and a
    /// JSON null stay distinct.
    var json: JSONValue {
        var fields: [String: JSONValue] = ["path": .strings(path)]
        fields["old"] = old
        fields["new"] = new
        return .object(fields)
    }
}

extension Decode {
    static func any(_ v: JSONValue, _ path: String) -> JSONValue { v }

    static func recordKind(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> RecordKind {
        guard let kind = RecordKind(rawValue: try string(v, path)) else {
            throw RecordDecodingError(path: path, message: "unknown record kind")
        }
        return kind
    }

    static func fieldEdit(_ v: JSONValue, _ path: String) throws(RecordDecodingError) -> FieldEdit {
        var r = try FieldReader(v, path: path)
        let keys = try r.required("path", array(string))
        guard !keys.isEmpty else { throw RecordDecodingError(path: r.child("path"), message: "empty field path") }
        return FieldEdit(path: keys, old: try r.optional("old", any), new: try r.optional("new", any))
    }
}
