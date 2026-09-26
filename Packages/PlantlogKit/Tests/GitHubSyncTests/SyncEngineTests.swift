import Domain
import Foundation
@testable import GitHubSync
import Store
import Synchronization
import Testing

@Suite struct SyncEngineTests {
    let github = FakeGitHub()
    let store: Store
    let engine: SyncEngine
    let sleeps = SleepLog()

    init() throws {
        store = try Store.inMemory()
        let sleeps = self.sleeps
        engine = SyncEngine(remote: github, store: store, device: "iPhone", sleep: { sleeps.record($0) })
    }

    func plant(_ id: ULID, in files: [String: [UInt8]]) throws -> Plant {
        let bytes = try #require(files["plants/\(id.rawValue).json"])
        guard case .plant(let plant) = try Domain.Record.decode(path: "plants/\(id.rawValue).json", bytes: bytes) else {
            throw FakeError.notAPlant
        }
        return plant
    }

    enum FakeError: Error { case notAPlant }

    func renamed(_ plant: Plant, _ name: String) -> Change {
        var edited = plant
        edited.name = name
        return Change.edit(from: .plant(plant), to: .plant(edited))!
    }

    // MARK: - Pull

    @Test func firstPullBringsEveryRecord() async throws {
        let report = try await engine.pull()
        #expect(report.head == github.head)
        #expect(report.pulledFiles == Sample.records.count)
        #expect(try store.read { try Queries.plantSummaries($0) }.map(\.label) == ["P-001", "P-002"])
        #expect(github.state.withLock { $0.blobRequests } == 1)
    }

    @Test func unchangedBranchCostsOneConditionalRequest() async throws {
        try await engine.pull()
        let report = try await engine.pull()
        #expect(report.pulledFiles == 0)
        #expect(report.head == github.head)
        let (heads, listings) = github.state.withLock { ($0.headRequests, $0.fileListings) }
        #expect(heads == 2)
        #expect(listings == 1)
    }

    @Test func pullDownloadsOnlyWhatChanged() async throws {
        try await engine.pull()
        var edited = Sample.plantB
        edited.note = "Macで追記"
        github.macCommit { $0[Domain.Record.plant(edited).path] = Domain.Record.plant(edited).encoded() }
        let report = try await engine.pull()
        #expect(report.pulledFiles == 1)
        #expect(try store.read { try Queries.plant($0, id: Sample.plantB.id) }?.note == "Macで追記")
    }

    // MARK: - Push

    @Test func recordsOfflineAndPushesEverythingInOneCommit() async throws {
        try await engine.pull()
        github.update { $0.offline = true }
        let feeding = Event(
            type: .fertilize, date: day("2026-09-25"), plantIds: [Sample.plantA.id],
            applications: [Application(materialId: Sample.fertilizer.id, dilution: 1000)]
        )
        let shop = Vendor(name: "即売会で知った店")
        try store.enqueue([.create(.event(feeding))])
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー"), .create(.vendor(shop))])
        await #expect(throws: GitHubError.network("offline")) { try await engine.sync() }
        #expect(try store.pendingChanges().count == 3)
        #expect(try store.inFlightPush() == nil)

        github.update { $0.offline = false }
        let commitsBefore = github.history.count
        let report = try await engine.sync()
        #expect(github.history.count == commitsBefore + 1)
        #expect(report.pushedCommit == github.head)
        #expect(report.pushedChanges == 3)
        #expect(github.history[0].message.hasPrefix("施肥 1件、植物の編集 1件、購入場所の追加 1件\n\nPlantlog-Device: iPhone"))

        let files = github.files
        #expect(files[Domain.Record.event(feeding).path] == Domain.Record.event(feeding).encoded())
        #expect(files[Domain.Record.vendor(shop).path] == Domain.Record.vendor(shop).encoded())
        #expect(try plant(Sample.plantA.id, in: files).name == "モンステラ・アダンソニー")
        #expect(try store.pendingChanges().isEmpty)
        #expect(try store.syncState().headCommit == github.head)
        #expect(try store.read { try Queries.plantSummaries($0) }.allSatisfy { !$0.hasPendingChanges })

        // The copy knows the blob SHAs of what it pushed: nothing to download.
        let blobRequests = github.state.withLock { $0.blobRequests }
        try await engine.pull()
        #expect(github.state.withLock { $0.blobRequests } == blobRequests)
    }

    @Test func keepsBothWhenTheMacEditsTheSamePlant() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー")])
        var noted = Sample.plantA
        noted.note = "Macで追記"
        let macFile = (Domain.Record.plant(noted).path, Domain.Record.plant(noted).encoded())
        github.update {
            $0.macCommitsBeforeCommits.append((message: "Macで編集", edit: { $0[macFile.0] = macFile.1 }))
        }

        let report = try await engine.sync()
        let merged = try plant(Sample.plantA.id, in: github.files)
        #expect(merged.name == "モンステラ・アダンソニー")
        #expect(merged.note == "Macで追記")
        #expect(report.conflicts.isEmpty)
        #expect(sleeps.durations == [.seconds(1)])
        #expect(try store.read { try Queries.plant($0, id: Sample.plantA.id) } == merged)
    }

    @Test func laterPushWinsAndTheConflictIsLogged() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "iPhoneでの名前")])
        var macNamed = Sample.plantA
        macNamed.name = "Macでの名前"
        let macFile = (Domain.Record.plant(macNamed).path, Domain.Record.plant(macNamed).encoded())
        github.update {
            $0.macCommitsBeforeCommits.append((message: "Macで編集", edit: { $0[macFile.0] = macFile.1 }))
        }

        let report = try await engine.sync()
        #expect(try plant(Sample.plantA.id, in: github.files).name == "iPhoneでの名前")
        let conflict = Conflict(
            record: RecordRef(.plant, Sample.plantA.id), field: ["name"],
            lost: .string("Macでの名前"), kept: .string("iPhoneでの名前")
        )
        #expect(report.conflicts == [conflict])
        let log = try store.conflictLog()
        #expect(log.map(\.conflict) == [conflict])
        #expect(log[0].commit == github.head)
    }

    @Test func lostReplyIsNotCommittedTwice() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー")])
        github.update { $0.loseNextReply = true }
        await #expect(throws: GitHubError.network("The network connection was lost.")) { try await engine.sync() }
        let landed = github.head
        #expect(try store.inFlightPush() != nil)
        #expect(try store.pendingChanges().count == 1)

        let report = try await engine.sync()
        #expect(github.head == landed)
        #expect(report.pushedCommit == landed)
        #expect(try store.inFlightPush() == nil)
        #expect(try store.pendingChanges().isEmpty)
        #expect(try store.read { try Queries.plant($0, id: Sample.plantA.id) }?.name == "モンステラ・アダンソニー")
    }

    @Test func pushThatFailedOnTheServerIsSentAgain() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー")])
        github.update { $0.failNextCommit = .server(status: 502) }
        await #expect(throws: GitHubError.server(status: 502)) { try await engine.sync() }
        #expect(try store.inFlightPush() != nil)

        let commitsBefore = github.history.count
        let report = try await engine.sync()
        #expect(github.history.count == commitsBefore + 1)
        #expect(report.pushedCommit == github.head)
        #expect(try store.pendingChanges().isEmpty)
    }

    @Test func refusedPushKeepsTheChanges() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー")])
        let refusal = GitHubError.forbidden("Resource not accessible by personal access token")
        github.update { $0.failNextCommit = refusal }
        await #expect(throws: refusal) { try await engine.sync() }
        #expect(try store.inFlightPush() == nil)
        #expect(try store.pendingChanges().count == 1)
    }

    @Test func givesUpWhenTheBranchKeepsMoving() async throws {
        try await engine.pull()
        try store.enqueue([.create(.vendor(Vendor(name: "園芸店")))])
        github.update {
            $0.macCommitBeforeEveryCommit = { files in files["README.md"] = Array("\(files.count)".utf8) }
        }
        await #expect(throws: SyncError.branchKeptMoving(attempts: 5)) { try await engine.sync() }
        #expect(sleeps.durations == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(try store.pendingChanges().count == 1)
        #expect(try store.inFlightPush() == nil)
    }

    @Test func statusEventUpdatesThePlantInTheSameCommit() async throws {
        try await engine.pull()
        let died = Event(
            type: .status, date: day("2026-09-25"), plantIds: [Sample.plantA.id],
            statusChange: StatusChange(to: .dead, reason: "根腐れ")
        )
        try store.enqueue([.create(.event(died))])
        try await engine.sync()
        let files = github.files
        #expect(files[Domain.Record.event(died).path] != nil)
        #expect(try plant(Sample.plantA.id, in: files).status == .dead)
        #expect(github.history[0].message.hasPrefix("状態変化 1件"))
    }

    @Test func changingAnEventDateMovesItsFile() async throws {
        try await engine.pull()
        let old = Domain.Record.event(Sample.fertilize).path
        try store.enqueue([.update(RecordRef(.event, Sample.fertilize.id), [
            FieldEdit(path: ["date"], old: .string("2026-06-01"), new: .string("2026-07-01")),
        ])])
        try await engine.sync()
        let files = github.files
        #expect(files[old] == nil)
        #expect(files["events/2026/07/\(Sample.fertilize.id.rawValue).json"] != nil)
        #expect(try store.remoteBlobSHAs()[old] == nil)
    }

    @Test func brokenFileOnTheMacDoesNotStopSyncing() async throws {
        try await engine.pull()
        github.macCommit { $0["plants/01M3B00000000000000000BAD1.json"] = Array("{".utf8) }
        try store.enqueue([.create(.vendor(Vendor(name: "園芸店")))])
        let report = try await engine.sync()
        #expect(report.pushedCommit == github.head)
        #expect(try store.syncProblems().map(\.path) == ["plants/01M3B00000000000000000BAD1.json"])
    }

    @Test func concurrentSyncsRunOneAtATime() async throws {
        try await engine.pull()
        try store.enqueue([renamed(Sample.plantA, "モンステラ・アダンソニー")])
        let commitsBefore = github.history.count
        async let first = engine.sync()
        async let second = engine.sync()
        let reports = try await [first, second]
        #expect(github.history.count == commitsBefore + 1)
        #expect(reports.map(\.pushedChanges).sorted() == [0, 1])
    }

    /// Everything the app writes has to pass plantctl in the repository's CI.
    /// Set PLANTLOG_EXPORT_DIR to write the resulting files there and run
    /// `plantctl validate` on them.
    @Test func writesCanonicalRecords() async throws {
        try await engine.pull()
        let fair = Fair(name: "サンプル即売会", heldOn: day("2026-10-12"), venue: "札幌")
        let newPlant = Plant(
            name: "ハオルチア", label: "P-003", genus: "Haworthia",
            acquisition: Acquisition(date: day("2026-10-12"), method: .purchase, form: .seedling, fairId: fair.id,
                                     price: Money(amount: 1500))
        )
        let spray = Event(
            type: .pesticide, date: day("2026-10-13"), plantIds: [Sample.plantA.id, newPlant.id],
            applications: [Application(
                materialId: Sample.pesticide.id, dilution: 1000,
                amount: Amount(value: JSONNumber(literal: "1.5")!, unit: .liter), method: .foliar
            )],
            targetPests: ["ハダニ"], note: "葉裏中心に散布"
        )
        let observed = Event(type: .observe, date: day("2026-10-14"), plantIds: [newPlant.id], note: "新芽")
        let photo = PhotoRef(
            localId: "ABC/L0/001", takenAt: Timestamp(Date(timeIntervalSince1970: 1_791_000_000), in: TimeZone(identifier: "Asia/Tokyo")!),
            filename: "IMG_0001.HEIC", width: 4032, height: 3024
        )
        let died = Event(
            type: .status, date: day("2026-10-20"), plantIds: [Sample.plantB.id], statusChange: StatusChange(to: .dead)
        )
        try store.enqueue([
            .create(.fair(fair)), .create(.plant(newPlant)), .create(.event(spray)), .create(.event(observed)),
            .attachPhotos(event: observed.id, [photo]), .create(.event(died)),
            renamed(Sample.plantA, "モンステラ・アダンソニー"),
        ])
        try await engine.sync()

        for (path, bytes) in github.files where RecordPath.isInRecordDirectory(path) {
            #expect(try CanonicalJSON.canonicalize(bytes) == bytes, "\(path) is not canonical")
            #expect(throws: Never.self) { try Domain.Record.decode(path: path, bytes: bytes) }
        }
        if let directory = ProcessInfo.processInfo.environment["PLANTLOG_EXPORT_DIR"] {
            let root = URL(fileURLWithPath: directory)
            for (path, bytes) in github.files where RecordPath.isInRecordDirectory(path) {
                let url = root.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(bytes).write(to: url)
            }
        }
    }
}

/// Waits nothing, but remembers how long the engine wanted to wait.
final class SleepLog: Sendable {
    private let log = Mutex<[Duration]>([])

    var durations: [Duration] { log.withLock { $0 } }

    func record(_ duration: Duration) {
        log.withLock { $0.append(duration) }
    }
}
