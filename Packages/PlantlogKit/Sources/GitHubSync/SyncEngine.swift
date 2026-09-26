import Domain
import Foundation
import Store

/// Keeps the local store and the data repository in step. One sync runs at a
/// time; callers that arrive meanwhile wait their turn.
///
/// Pull: read the ref with If-None-Match; when it moved, list the commit's
/// files, download only the blobs whose SHA changed, and apply them to the
/// store in one transaction.
///
/// Push: pull, replay the outbox on the pulled commit, and commit the result
/// with the pulled commit as the expected head. When the branch moved in the
/// meantime, pull again and replay, backing off between attempts. When the
/// reply is lost, the next sync looks for the push id in the recent commits
/// to tell whether the commit landed.
public actor SyncEngine {
    private let remote: any GitHubRemote
    private let store: Store
    private let device: String
    private let maxAttempts: Int
    private let sleep: @Sendable (Duration) async throws -> Void
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - device: names the device in the commit messages.
    ///   - maxAttempts: how often a push is replayed when the branch keeps moving.
    ///   - sleep: waits between attempts; tests pass one that returns at once.
    public init(
        remote: any GitHubRemote, store: Store, device: String, maxAttempts: Int = 5,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.remote = remote
        self.store = store
        self.device = device
        self.maxAttempts = maxAttempts
        self.sleep = sleep
    }

    /// Brings the store up to the branch head. For app launch and foreground.
    @discardableResult
    public func pull() async throws -> SyncReport {
        try await exclusively {
            var report = SyncReport()
            try await self.pull(into: &report)
            return report
        }
    }

    /// Pulls, then pushes the outbox if it has anything.
    @discardableResult
    public func sync() async throws -> SyncReport {
        try await exclusively {
            var report = SyncReport()
            try await self.settleInFlightPush(into: &report)
            try await self.push(into: &report)
            return report
        }
    }

    // MARK: - Steps

    private func pull(into report: inout SyncReport) async throws {
        let state = try store.syncState()
        let etag = state.headCommit == nil ? nil : state.refETag
        guard case .head(let head, let newETag) = try await remote.head(ifNoneMatch: etag) else {
            report.head = state.headCommit
            return
        }
        report.head = head
        if head == state.headCommit {
            if newETag != state.refETag {
                try store.setRefETag(newETag)
            }
            return
        }
        let entries = try await remote.files(commit: head).filter { RecordPath.isInRecordDirectory($0.path) }
        let known = try store.remoteBlobSHAs()
        let changed = entries.filter { known[$0.path] != $0.sha }
        let present = Set(entries.map(\.path))
        let removed = known.keys.filter { !present.contains($0) }.sorted()
        let contents = changed.isEmpty ? [:] : try await remote.blobs(changed.map(\.sha))
        let files = try changed.map { entry in
            guard let bytes = contents[entry.sha] else {
                throw GitHubError.unexpectedResponse("blob \(entry.sha) of \(entry.path) did not arrive")
            }
            return RemoteFile(path: entry.path, blobSHA: entry.sha, bytes: bytes)
        }
        try store.applyPull(head: head, etag: newETag, changed: files, removed: removed)
        report.pulledFiles += files.count + removed.count
    }

    /// Settles a push whose reply was lost: if its commit is on the branch,
    /// the changes it covered are done; otherwise they are pushed again.
    private func settleInFlightPush(into report: inout SyncReport) async throws {
        guard let push = try store.inFlightPush() else { return }
        try await pull(into: &report)
        let commits = try await remote.recentCommits(limit: 30)
        if let landed = commits.first(where: { CommitMessage.pushID(in: $0.message) == push.pushID }) {
            try store.confirmPush(push, commit: landed.oid)
            report.pushedCommit = landed.oid
            report.conflicts += push.conflicts
        } else {
            try store.abandonPush()
        }
    }

    private func push(into report: inout SyncReport) async throws {
        var delay = Duration.seconds(1)
        for attempt in 1 ... maxAttempts {
            try await pull(into: &report)
            guard let head = report.head else {
                throw GitHubError.emptyRepository
            }
            let pending = try store.pendingChanges()
            guard let last = pending.last else { return }
            let result = store.remoteRecords.applying(pending.map(\.change))
            if result.fileChanges.isEmpty {
                // Already in the repository, e.g. pushed by a reply that got lost.
                try store.finishPush(commit: nil, throughSeq: last.seq, conflicts: result.conflicts)
                report.pushedChanges += pending.count
                report.conflicts += result.conflicts
                return
            }
            let pushID = ULID.generate().rawValue
            let message = CommitMessage.summarizing(pending.map(\.change), device: device, pushID: pushID)
            try store.beginPush(InFlightPush(pushID: pushID, throughSeq: last.seq, conflicts: result.conflicts))
            do {
                let commit = try await remote.commit(result.fileChanges, message: message, expectedHead: head)
                var written: [RemoteFile] = []
                var deleted: [String] = []
                for (path, change) in result.fileChanges {
                    switch change {
                    case .write(let bytes): written.append(RemoteFile(path: path, blobSHA: GitBlob.id(of: bytes), bytes: bytes))
                    case .delete: deleted.append(path)
                    }
                }
                try store.finishPush(
                    commit: commit, written: written, deleted: deleted, throughSeq: last.seq, conflicts: result.conflicts
                )
                report.head = commit
                report.pushedCommit = commit
                report.pushedChanges += pending.count
                report.conflicts += result.conflicts
                return
            } catch GitHubError.staleHead {
                try store.abandonPush()
                if attempt < maxAttempts {
                    try await sleep(delay)
                    delay *= 2
                }
            } catch let error as GitHubError where error.mayHaveLanded {
                // Keep the in-flight mark: the next sync finds out.
                throw error
            } catch {
                try store.abandonPush()
                throw error
            }
        }
        throw SyncError.branchKeptMoving(attempts: maxAttempts)
    }

    // MARK: - One at a time

    private func exclusively<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        return try await work()
    }
}

/// What a pull or sync did.
public struct SyncReport: Sendable, Equatable {
    /// The commit the store now reflects.
    public var head: String?
    /// Record files that came in or went away.
    public var pulledFiles = 0
    /// The commit this sync made (or found landed), if any.
    public var pushedCommit: String?
    /// Outbox changes that are now in the repository.
    public var pushedChanges = 0
    /// Values the push overwrote or dropped; also in the store's conflict log.
    public var conflicts: [Conflict] = []

    public init() {}
}

public enum SyncError: Error, Equatable, Sendable {
    /// Every attempt found that someone else had committed first.
    case branchKeptMoving(attempts: Int)
}
