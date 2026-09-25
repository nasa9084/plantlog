/// The records of one commit of the data repository, by kind and id.
public struct RecordSet: Sendable, Equatable {
    private var records: [RecordRef: Record] = [:]

    public init() {}

    public init(_ records: some Sequence<Record>) {
        for record in records {
            self.records[record.ref] = record
        }
    }

    /// Reads the files of a commit, keyed by path. Files outside the record
    /// directories (README.md, schema/, ...) are ignored. A record file that
    /// cannot be read is left out and reported, so one broken hand edit does
    /// not stop syncing.
    public static func load(_ files: [String: [UInt8]]) -> (records: RecordSet, problems: [RecordFileError]) {
        var set = RecordSet()
        var problems: [RecordFileError] = []
        for (path, bytes) in files {
            let parts = path.split(separator: "/")
            guard let top = parts.first, RecordKind.allCases.contains(where: { $0.directory == top }),
                  parts.last != ".gitkeep"
            else { continue }
            do {
                set.insert(try Record.decode(path: path, bytes: bytes))
            } catch {
                problems.append(error)
            }
        }
        return (set, problems.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) })
    }

    public subscript(ref: RecordRef) -> Record? {
        records[ref]
    }

    public var count: Int { records.count }

    /// Every record, in no particular order.
    public var all: some Collection<Record> { records.values }

    /// Adds the record, replacing the one with the same kind and id.
    public mutating func insert(_ record: Record) {
        records[record.ref] = record
    }

    @discardableResult
    public mutating func remove(_ ref: RecordRef) -> Record? {
        records.removeValue(forKey: ref)
    }

    /// The status event that decides a plant's status: the latest by date and,
    /// on the same day, by id (the order they were recorded), as plantctl checks.
    public func latestStatusEvent(for plant: ULID) -> Event? {
        var latest: Event?
        for case .event(let event) in records.values
        where event.type == .status && event.statusChange != nil && event.plantIds.contains(plant) {
            if let current = latest, (current.date, current.id) > (event.date, event.id) { continue }
            latest = event
        }
        return latest
    }
}

/// A field (or a whole record) whose value from one side did not survive a
/// merge. The app lists these so nothing disappears without a trace.
public struct Conflict: Sendable, Equatable, CustomStringConvertible {
    public let record: RecordRef
    /// The field, such as `["acquisition", "date"]`; empty for the whole record.
    public let field: [String]
    /// The value that is gone; nil when the field was absent.
    public let lost: JSONValue?
    /// The value that is in the commit instead; nil when there is none.
    public let kept: JSONValue?

    public init(record: RecordRef, field: [String], lost: JSONValue?, kept: JSONValue?) {
        self.record = record
        self.field = field
        self.lost = lost
        self.kept = kept
    }

    public var description: String {
        let place = field.isEmpty ? "\(record)" : "\(record) \(field.joined(separator: "."))"
        return "\(place): lost \(Self.text(lost)), kept \(Self.text(kept))"
    }

    private static func text(_ value: JSONValue?) -> String {
        guard let value else { return "(none)" }
        var bytes = CanonicalJSON.encode(value)
        bytes.removeLast()
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// How the commit changes one file.
public enum FileChange: Sendable, Equatable {
    case write([UInt8])
    case delete
}

/// The result of replaying the outbox on a commit.
public struct ApplyResult: Sendable, Equatable {
    /// The records as they will be after the commit.
    public var records: RecordSet
    /// What the commit overwrites or drops, for the conflict log.
    public var conflicts: [Conflict]
    /// The files to change, by path. Empty when there is nothing to commit.
    public var fileChanges: [String: FileChange]
}

extension RecordSet {
    /// Replays operations on these records, merging field by field:
    ///
    /// - a field nobody else changed takes the new value;
    /// - a field changed elsewhere to another value still takes the new value
    ///   (the later push wins), and the overwritten value becomes a conflict;
    /// - a deletion wins over edits; the dropped content becomes a conflict;
    /// - replaying an operation that is already in the commit changes nothing.
    ///
    /// Plants touched by status events get the status of their latest status
    /// event, so the commit keeps plantctl's rule. A plant left with no status
    /// event keeps the status it has.
    ///
    /// References between records are not checked: deleting a plant that
    /// events still point to is the caller's to prevent.
    public func applying(_ operations: [Operation]) -> ApplyResult {
        var state = self
        var conflicts: [Conflict] = []
        var touched: Set<RecordRef> = []
        var statusPlants: Set<ULID> = []

        func noteStatusEvent(_ record: Record?) {
            if case .event(let event)? = record, event.type == .status {
                statusPlants.formUnion(event.plantIds)
            }
        }

        for operation in operations {
            switch operation {
            case .create(let record):
                if let existing = state[record.ref] {
                    // Already committed (a push whose reply was lost) and maybe
                    // edited since: the commit is newer than this operation.
                    if existing != record {
                        conflicts.append(Conflict(record: record.ref, field: [], lost: record.json, kept: existing.json))
                    }
                    continue
                }
                state.insert(record)
                touched.insert(record.ref)
                noteStatusEvent(record)

            case .update(let ref, let edits):
                guard let current = state[ref] else {
                    conflicts += edits.map { Conflict(record: ref, field: $0.path, lost: $0.new, kept: nil) }
                    continue
                }
                var json = current.json
                var overwritten: [Conflict] = []
                for edit in edits {
                    let now = json.value(at: edit.path)
                    if now == edit.new { continue }
                    if now != edit.old {
                        overwritten.append(Conflict(record: ref, field: edit.path, lost: now, kept: edit.new))
                    }
                    json.set(edit.new, at: edit.path[...])
                }
                guard let updated = try? Record(kind: ref.kind, json: json), updated.id == ref.id else {
                    // The merged record would not be valid; keep the commit's version.
                    conflicts += edits.map {
                        Conflict(record: ref, field: $0.path, lost: $0.new, kept: current.json.value(at: $0.path))
                    }
                    continue
                }
                conflicts += overwritten
                state.insert(updated)
                touched.insert(ref)
                noteStatusEvent(current)
                noteStatusEvent(updated)

            case .delete(let ref, let base):
                guard let current = state.remove(ref) else { continue }
                if current.json != base {
                    conflicts.append(Conflict(record: ref, field: [], lost: current.json, kept: nil))
                }
                touched.insert(ref)
                noteStatusEvent(current)

            case .attachPhotos(let id, let photos):
                let ref = RecordRef(.event, id)
                guard case .event(var event)? = state[ref] else {
                    conflicts.append(Conflict(record: ref, field: ["photos"], lost: .objects(photos), kept: nil))
                    continue
                }
                var linked = event.photos ?? []
                var seen = Set(linked.map(\.localId))
                for photo in photos where seen.insert(photo.localId).inserted {
                    linked.append(photo)
                }
                guard linked.count != (event.photos ?? []).count else { continue }
                event.photos = linked
                state.insert(.event(event))
                touched.insert(ref)
            }
        }

        for plantId in statusPlants {
            let ref = RecordRef(.plant, plantId)
            guard case .plant(var plant)? = state[ref],
                  let status = state.latestStatusEvent(for: plantId)?.statusChange?.to, plant.status != status
            else { continue }
            plant.status = status
            state.insert(.plant(plant))
            touched.insert(ref)
        }

        var changes: [String: FileChange] = [:]
        for ref in touched {
            let before = self[ref]
            let after = state[ref]
            if let before, before.path != after?.path {
                changes[before.path] = .delete
            }
            if let after {
                let bytes = after.encoded()
                if before?.path != after.path || before?.encoded() != bytes {
                    changes[after.path] = .write(bytes)
                }
            }
        }
        return ApplyResult(records: state, conflicts: conflicts, fileChanges: changes)
    }
}
