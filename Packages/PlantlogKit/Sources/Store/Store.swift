import Domain
import Foundation
import GRDB
import Synchronization

/// The app's local data: a disposable copy of the data repository and an
/// outbox of changes that have not reached GitHub yet.
///
/// - `cache.sqlite` holds every record file of the last synced commit (path,
///   blob SHA, bytes) and query tables for the screens. The query tables show
///   the records as they will be once the outbox is pushed. Deleting the file
///   is always safe: the next pull fills it again.
/// - `outbox.sqlite` holds the pending changes and the conflict log, and is
///   never deleted.
public final class Store: Sendable {
    let cache: any DatabaseWriter
    let outbox: any DatabaseWriter
    private let state: Mutex<ViewState>

    struct ViewState {
        /// The records of the last synced commit.
        var remote: RecordSet
        /// `remote` with the outbox applied: what the query tables show.
        var effective: RecordSet
    }

    /// Opens (or creates) `cache.sqlite` and `outbox.sqlite` in `directory`.
    /// A cache written by another schema version is emptied and filled again
    /// by the next pull.
    public convenience init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = try DatabasePool(
            path: directory.appending(path: "cache.sqlite").path(percentEncoded: false),
            configuration: Self.configuration(label: "cache")
        )
        let outbox = try DatabaseQueue(
            path: directory.appending(path: "outbox.sqlite").path(percentEncoded: false),
            configuration: Self.configuration(label: "outbox")
        )
        try self.init(cache: cache, outbox: outbox)
    }

    /// Both databases in memory, for tests and previews.
    public static func inMemory() throws -> Store {
        try Store(
            cache: DatabaseQueue(configuration: configuration(label: "cache")),
            outbox: DatabaseQueue(configuration: configuration(label: "outbox"))
        )
    }

    init(cache: any DatabaseWriter, outbox: any DatabaseWriter) throws {
        try CacheSchema.prepare(cache)
        try OutboxSchema.migrator.migrate(outbox)
        let remote = try cache.read(CacheSchema.remoteRecords)
        let pending = try outbox.read(OutboxSchema.pendingChanges)
        let effective = remote.applying(pending.map(\.change)).records
        try cache.write { db in
            try ViewWriter.rebuild(db, remote: remote, effective: effective)
        }
        self.cache = cache
        self.outbox = outbox
        state = Mutex(ViewState(remote: remote, effective: effective))
    }

    private static func configuration(label: String) -> Configuration {
        var configuration = Configuration()
        configuration.label = label
        return configuration
    }

    /// Read access to the query tables, for screens to fetch and observe with
    /// the functions in ``Queries``.
    public var reader: any DatabaseReader { cache }

    public func read<T>(_ query: (Database) throws -> T) throws -> T {
        try cache.read(query)
    }

    // MARK: - Outbox

    /// Adds changes the user just made. The query tables show them at once.
    public func enqueue(_ changes: [Change], at date: Date = Date()) throws {
        guard !changes.isEmpty else { return }
        try state.withLock { view in
            try outbox.write { db in
                for change in changes {
                    try db.execute(
                        sql: "INSERT INTO operation (createdAt, body) VALUES (?, ?)",
                        arguments: [date.timeIntervalSince1970, OutboxSchema.text(change.json)]
                    )
                }
            }
            try refresh(&view, remote: view.remote)
        }
    }

    /// The changes not yet pushed, oldest first.
    public func pendingChanges() throws -> [PendingChange] {
        try outbox.read(OutboxSchema.pendingChanges)
    }

    /// Notes a push that is about to be sent, so that if its reply is lost the
    /// next sync can tell whether the commit landed.
    public func beginPush(_ push: InFlightPush, at date: Date = Date()) throws {
        try outbox.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO inFlightPush (id, pushID, throughSeq, conflicts, startedAt) VALUES (1, ?, ?, ?, ?)",
                arguments: [push.pushID, push.throughSeq, OutboxSchema.text(.array(push.conflicts.map(\.json))), date.timeIntervalSince1970]
            )
        }
    }

    /// The push whose outcome is unknown, if any.
    public func inFlightPush() throws -> InFlightPush? {
        try outbox.read(OutboxSchema.inFlightPush)
    }

    /// Forgets the in-flight push: it failed, or it is known not to have landed.
    public func abandonPush() throws {
        try outbox.write { db in
            try db.execute(sql: "DELETE FROM inFlightPush")
        }
    }

    /// Records a push that landed: the files its commit wrote and deleted, the
    /// changes it covered, and what it overwrote. `commit` is nil when the
    /// changes turned out to be in the repository already and nothing had to
    /// be committed.
    public func finishPush(
        commit: String?, written: [RemoteFile] = [], deleted: [String] = [], throughSeq: Int64,
        conflicts: [Conflict], at date: Date = Date()
    ) throws {
        let update = commit.map { CacheUpdate(commit: $0, written: written, deleted: deleted) }
        try settle(update, throughSeq: throughSeq, conflicts: conflicts, commit: commit, at: date)
    }

    /// Settles an in-flight push that turned out to have landed. Its commit
    /// has already come in with a pull, so only the outbox changes.
    public func confirmPush(_ push: InFlightPush, commit: String?, at date: Date = Date()) throws {
        try settle(nil, throughSeq: push.throughSeq, conflicts: push.conflicts, commit: commit, at: date)
    }

    private struct CacheUpdate {
        let commit: String
        let written: [RemoteFile]
        let deleted: [String]
    }

    private func settle(
        _ update: CacheUpdate?, throughSeq: Int64, conflicts: [Conflict], commit: String?, at date: Date
    ) throws {
        try state.withLock { view in
            var remote = view.remote
            if let update {
                let problems = Self.replace(in: &remote, removing: update.deleted, adding: update.written)
                try cache.write { db in
                    try CacheSchema.store(db, removing: update.deleted, adding: update.written, problems: problems)
                    try db.execute(sql: "UPDATE syncState SET headCommit = ? WHERE id = 1", arguments: [update.commit])
                }
            }
            try outbox.write { db in
                try db.execute(sql: "DELETE FROM operation WHERE seq <= ?", arguments: [throughSeq])
                try OutboxSchema.log(db, conflicts: conflicts, commit: commit, at: date)
                try db.execute(sql: "DELETE FROM inFlightPush")
            }
            try refresh(&view, remote: remote)
        }
    }

    /// Overwritten or dropped values, newest first.
    public func conflictLog() throws -> [ConflictEntry] {
        try outbox.read(OutboxSchema.conflictLog)
    }

    public func clearConflictLog() throws {
        try outbox.write { db in
            try db.execute(sql: "DELETE FROM conflict")
        }
    }

    // MARK: - Remote copy

    public func syncState() throws -> SyncState {
        try cache.read(CacheSchema.syncState)
    }

    /// Remembers the ref's ETag when the ref is unchanged but the ETag is new.
    public func setRefETag(_ etag: String?) throws {
        try cache.write { db in
            try db.execute(sql: "UPDATE syncState SET refETag = ? WHERE id = 1", arguments: [etag])
        }
    }

    /// Path to blob SHA of every record file in the last synced commit.
    public func remoteBlobSHAs() throws -> [String: String] {
        try cache.read { db in
            var shas: [String: String] = [:]
            let rows = try Row.fetchCursor(db, sql: "SELECT path, blobSHA FROM remoteFile")
            while let row = try rows.next() {
                shas[row["path"]] = row["blobSHA"]
            }
            return shas
        }
    }

    /// The records of the last synced commit, to replay the outbox on.
    public var remoteRecords: RecordSet {
        state.withLock { $0.remote }
    }

    /// The records as the screens show them: the last synced commit with the
    /// outbox applied.
    public var records: RecordSet {
        state.withLock { $0.effective }
    }

    /// Moves the copy to `head`: stores the changed record files and forgets
    /// the removed ones, in one transaction together with the query tables.
    /// Files that cannot be read are kept aside as sync problems.
    public func applyPull(
        head: String, etag: String?, changed: [RemoteFile], removed: [String], at date: Date = Date()
    ) throws {
        try state.withLock { view in
            var remote = view.remote
            let problems = Self.replace(in: &remote, removing: removed, adding: changed)
            try cache.write { db in
                try CacheSchema.store(db, removing: removed, adding: changed, problems: problems)
                try db.execute(
                    sql: "UPDATE syncState SET headCommit = ?, refETag = ?, syncedAt = ? WHERE id = 1",
                    arguments: [head, etag, date.timeIntervalSince1970]
                )
            }
            try refresh(&view, remote: remote)
        }
    }

    /// Record files of the last synced commit that could not be read.
    public func syncProblems() throws -> [SyncProblem] {
        try cache.read { db in
            try Row.fetchAll(db, sql: "SELECT path, problem FROM remoteFile WHERE problem IS NOT NULL ORDER BY path")
                .map { SyncProblem(path: $0["path"], message: $0["problem"]) }
        }
    }

    // MARK: - Internals

    /// Updates `records` for files removed and added at the given paths, and
    /// returns why each added file that could not be read was left out.
    private static func replace(
        in records: inout RecordSet, removing removed: [String], adding added: [RemoteFile]
    ) -> [String: String] {
        func forget(_ path: String) {
            if let location = RecordPath(path) {
                let ref = RecordRef(location.kind, location.id)
                if records[ref]?.path == path {
                    records.remove(ref)
                }
            }
        }
        // Removals first: an event whose date moved it to another month is
        // removed at the old path and added at the new one.
        removed.forEach(forget)
        var problems: [String: String] = [:]
        for file in added {
            forget(file.path)
            do {
                records.insert(try Domain.Record.decode(path: file.path, bytes: file.bytes))
            } catch {
                problems[file.path] = error.description
            }
        }
        return problems
    }

    /// Recomputes what the screens show from `remote` and the outbox, and
    /// writes the rows that changed.
    private func refresh(_ view: inout ViewState, remote: RecordSet) throws {
        let pending = try outbox.read(OutboxSchema.pendingChanges)
        let effective = remote.applying(pending.map(\.change)).records
        let old = view
        try cache.write { db in
            try ViewWriter.update(
                db, from: (old.remote, old.effective), to: (remote, effective)
            )
        }
        view = ViewState(remote: remote, effective: effective)
    }
}

/// A change waiting in the outbox. `seq` orders them.
public struct PendingChange: Sendable, Equatable {
    public let seq: Int64
    public let change: Change
    public let createdAt: Date
}

/// A push that was sent but whose outcome is not known yet.
public struct InFlightPush: Sendable, Equatable {
    /// Written as a trailer into the commit message, to find the commit later.
    public let pushID: String
    /// The last change the push covers.
    public let throughSeq: Int64
    /// What the push overwrites, to log once it is known to have landed.
    public let conflicts: [Conflict]

    public init(pushID: String, throughSeq: Int64, conflicts: [Conflict]) {
        self.pushID = pushID
        self.throughSeq = throughSeq
        self.conflicts = conflicts
    }
}

/// A record file as stored in the repository.
public struct RemoteFile: Sendable, Equatable {
    public let path: String
    public let blobSHA: String
    public let bytes: [UInt8]

    public init(path: String, blobSHA: String, bytes: [UInt8]) {
        self.path = path
        self.blobSHA = blobSHA
        self.bytes = bytes
    }
}

public struct SyncState: Sendable, Equatable {
    /// The commit the copy reflects; nil before the first pull.
    public var headCommit: String?
    public var refETag: String?
    public var syncedAt: Date?
}

/// A record file that could not be read, for the settings screen.
public struct SyncProblem: Sendable, Equatable {
    public let path: String
    public let message: String
}

public struct ConflictEntry: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let occurredAt: Date
    /// The commit that overwrote the value.
    public let commit: String?
    public let conflict: Conflict
}
