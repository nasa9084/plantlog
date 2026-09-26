import Domain
import Foundation
import GRDB
import Store
import Testing

enum Sample {
    static let plantA = Plant(
        id: ulid("01JT0PP4G05MPBXCF2XB0M392T"), name: "モンステラ", label: "P-001", genus: "Monstera",
        acquisition: Acquisition(date: day("2025-04-29"), method: .purchase, price: Money(amount: 1000)),
        tags: ["アロイド"]
    )
    static let plantB = Plant(
        id: ulid("01KR8N8N80W0T72VDHMKJT146H"), name: "ステファニア", label: "P-002", genus: "Stephania",
        tags: ["塊根"]
    )
    static let fertilizer = Material(id: ulid("01KQHPHXG0V8C9XA0E5SS6X5RQ"), kind: .fertilizer, name: "液肥")
    static let pesticide = Material(
        id: ulid("01KQHPV2F0Q7FC8RJ8BGNJX3HP"), kind: .pesticide, name: "殺ダニ剤",
        ingredients: [Ingredient(name: "成分X", racCode: "UN", totalUseLimit: 5)]
    )
    static let fertilize = Event(
        id: ulid("01KT05YX60672V5YVA7AEFBATQ"), type: .fertilize, date: day("2026-06-01"),
        plantIds: [plantA.id, plantB.id], applications: [Application(materialId: fertilizer.id, dilution: 1000)]
    )
    static let spray = Event(
        id: ulid("01M38FZXRRRS1D4KHQAT16JSQK"), type: .pesticide, date: day("2026-09-24"), plantIds: [plantA.id],
        applications: [Application(materialId: pesticide.id, dilution: 1000)], targetPests: ["ハダニ"]
    )

    static let records: [Domain.Record] = [
        .plant(plantA), .plant(plantB), .material(fertilizer), .material(pesticide), .event(fertilize), .event(spray),
    ]

    static func file(_ record: Domain.Record) -> RemoteFile {
        RemoteFile(path: record.path, blobSHA: "sha-" + record.id.rawValue, bytes: record.encoded())
    }

    /// A store that has pulled the sample records as commit c1.
    static func pulledStore() throws -> Store {
        let store = try Store.inMemory()
        try store.applyPull(head: "c1", etag: "etag-1", changed: records.map(file), removed: [])
        return store
    }
}

func ulid(_ text: String) -> ULID {
    guard let id = ULID(rawValue: text) else { fatalError("bad ULID \(text)") }
    return id
}

func day(_ text: String) -> LocalDate {
    guard let date = LocalDate(rawValue: text) else { fatalError("bad date \(text)") }
    return date
}

@Suite struct StoreTests {
    @Test func startsEmpty() throws {
        let store = try Store.inMemory()
        #expect(try store.syncState().headCommit == nil)
        #expect(try store.read { try Queries.plantSummaries($0) }.isEmpty)
        #expect(try store.pendingChanges().isEmpty)
    }

    @Test func pullFillsTheQueryTables() throws {
        let store = try Sample.pulledStore()
        let state = try store.syncState()
        #expect(state.headCommit == "c1")
        #expect(state.refETag == "etag-1")
        #expect(state.syncedAt != nil)

        let plants = try store.read { try Queries.plantSummaries($0) }
        #expect(plants.map(\.label) == ["P-001", "P-002"])
        #expect(plants[0].lastEventOn == day("2026-09-24"))
        #expect(plants[1].lastEventOn == day("2026-06-01"))
        #expect(plants.allSatisfy { !$0.hasPendingChanges })

        #expect(try store.read { try Queries.plant($0, id: Sample.plantA.id) } == Sample.plantA)
        #expect(try store.read { try Queries.events($0, plant: Sample.plantA.id) } == [Sample.spray, Sample.fertilize])
        #expect(try store.read { try Queries.materials($0, kind: .pesticide) } == [Sample.pesticide])
        #expect(try store.remoteBlobSHAs().count == Sample.records.count)
        #expect(try store.syncProblems().isEmpty)
    }

    @Test func enqueuedChangesShowAtOnce() throws {
        let store = try Sample.pulledStore()
        let water = Event(type: .water, date: day("2026-09-25"), plantIds: [Sample.plantA.id])
        var renamed = Sample.plantA
        renamed.name = "モンステラ・アダンソニー"
        try store.enqueue([
            try #require(Change.edit(from: .plant(Sample.plantA), to: .plant(renamed))), .create(.event(water)),
        ])

        let plants = try store.read { try Queries.plantSummaries($0) }
        #expect(plants[0].name == "モンステラ・アダンソニー")
        #expect(plants[0].hasPendingChanges)
        #expect(plants[0].lastEventOn == day("2026-09-25"))
        #expect(!plants[1].hasPendingChanges)
        #expect(try store.read { try Queries.events($0, plant: Sample.plantA.id) }.first == water)

        let pending = try store.pendingChanges()
        #expect(pending.count == 2)
        #expect(pending[0].seq < pending[1].seq)
        #expect(pending[1].change == .create(.event(water)))
        #expect(store.remoteRecords[RecordRef(.plant, Sample.plantA.id)] == .plant(Sample.plantA))
    }

    @Test func statusEventChangesTheListBeforePush() throws {
        let store = try Sample.pulledStore()
        let died = Event(
            type: .status, date: day("2026-09-25"), plantIds: [Sample.plantB.id], statusChange: StatusChange(to: .dead)
        )
        try store.enqueue([.create(.event(died))])
        let dead = try store.read { try Queries.plantSummaries($0, status: .dead) }
        #expect(dead.map(\.id) == [Sample.plantB.id])
        #expect(dead[0].hasPendingChanges)
    }

    @Test func deletedRecordLeavesTheListAtOnce() throws {
        let store = try Sample.pulledStore()
        try store.enqueue([.delete(RecordRef(.event, Sample.spray.id), base: Domain.Record.event(Sample.spray).json)])
        #expect(try store.read { try Queries.events($0, plant: Sample.plantA.id) } == [Sample.fertilize])
        #expect(try store.read { try Queries.event($0, id: Sample.spray.id) } == nil)
    }

    @Test func finishedPushMovesTheCopyForward() throws {
        let store = try Sample.pulledStore()
        var renamed = Sample.plantA
        renamed.name = "モンステラ・アダンソニー"
        try store.enqueue([try #require(Change.edit(from: .plant(Sample.plantA), to: .plant(renamed)))])
        let pending = try store.pendingChanges()
        let result = store.remoteRecords.applying(pending.map(\.change))
        let written = result.fileChanges.compactMap { path, change -> RemoteFile? in
            guard case .write(let bytes) = change else { return nil }
            return RemoteFile(path: path, blobSHA: "sha-new", bytes: bytes)
        }

        try store.finishPush(
            commit: "c2", written: written, throughSeq: try #require(pending.last).seq, conflicts: result.conflicts
        )
        #expect(try store.pendingChanges().isEmpty)
        #expect(try store.syncState().headCommit == "c2")
        #expect(try store.remoteBlobSHAs()["plants/01JT0PP4G05MPBXCF2XB0M392T.json"] == "sha-new")
        #expect(store.remoteRecords[RecordRef(.plant, Sample.plantA.id)] == .plant(renamed))
        let plants = try store.read { try Queries.plantSummaries($0) }
        #expect(plants[0].name == "モンステラ・アダンソニー")
        #expect(!plants[0].hasPendingChanges)
    }

    @Test func keepsTheConflictLog() throws {
        let store = try Sample.pulledStore()
        let conflict = Conflict(
            record: RecordRef(.plant, Sample.plantA.id), field: ["name"], lost: .string("Mac"), kept: .string("iPhone")
        )
        try store.finishPush(commit: nil, throughSeq: 0, conflicts: [conflict], at: Date(timeIntervalSince1970: 100))
        let log = try store.conflictLog()
        #expect(log.map(\.conflict) == [conflict])
        #expect(log[0].commit == nil)
        #expect(log[0].occurredAt == Date(timeIntervalSince1970: 100))
        try store.clearConflictLog()
        #expect(try store.conflictLog().isEmpty)
    }

    @Test func remembersThePushInFlight() throws {
        let store = try Sample.pulledStore()
        try store.enqueue([.create(.vendor(Vendor(name: "園芸店")))])
        try store.enqueue([.create(.vendor(Vendor(name: "別の店")))])
        let first = try #require(try store.pendingChanges().first)
        let conflict = Conflict(record: RecordRef(.plant, Sample.plantA.id), field: [], lost: .null, kept: nil)
        let push = InFlightPush(pushID: "01M3C0000000000000000PUSH1", throughSeq: first.seq, conflicts: [conflict])

        try store.beginPush(push)
        #expect(try store.inFlightPush() == push)

        try store.confirmPush(push, commit: "c2")
        #expect(try store.inFlightPush() == nil)
        #expect(try store.pendingChanges().count == 1)
        #expect(try store.conflictLog().map(\.commit) == ["c2"])

        try store.beginPush(push)
        try store.abandonPush()
        #expect(try store.inFlightPush() == nil)
        #expect(try store.pendingChanges().count == 1)
    }

    @Test func unreadableFilesBecomeSyncProblems() throws {
        let store = try Sample.pulledStore()
        let broken = RemoteFile(path: "plants/01M3B00000000000000000BAD1.json", blobSHA: "bad", bytes: Array("{".utf8))
        let stray = RemoteFile(path: "plants/notes.txt", blobSHA: "txt", bytes: Array("memo".utf8))
        try store.applyPull(head: "c2", etag: nil, changed: [broken, stray], removed: [])
        #expect(try store.syncProblems().map(\.path) == [broken.path, stray.path])
        #expect(try store.read { try Queries.plantSummaries($0) }.count == 2)

        // Fixed on the Mac: the next pull brings a readable file.
        let fixed = Plant(id: ulid("01M3B00000000000000000BAD1"), name: "直した鉢")
        try store.applyPull(
            head: "c3", etag: nil, changed: [Sample.file(.plant(fixed))], removed: [stray.path]
        )
        #expect(try store.syncProblems().isEmpty)
        #expect(try store.read { try Queries.plantSummaries($0) }.count == 3)
    }

    @Test func pullFollowsAnEventToAnotherMonth() throws {
        let store = try Sample.pulledStore()
        var moved = Sample.spray
        moved.date = day("2026-10-01")
        try store.applyPull(
            head: "c2", etag: nil, changed: [Sample.file(.event(moved))], removed: [Domain.Record.event(Sample.spray).path]
        )
        #expect(try store.read { try Queries.event($0, id: Sample.spray.id) }?.date == day("2026-10-01"))
        let shas = try store.remoteBlobSHAs()
        #expect(shas["events/2026/10/01M38FZXRRRS1D4KHQAT16JSQK.json"] != nil)
        #expect(shas["events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json"] == nil)
    }

    @Test func pullRemovesDeletedRecords() throws {
        let store = try Sample.pulledStore()
        try store.applyPull(head: "c2", etag: nil, changed: [], removed: [Domain.Record.plant(Sample.plantB).path])
        #expect(try store.read { try Queries.plantSummaries($0) }.map(\.id) == [Sample.plantA.id])
    }

    @Test func searchesNamesLabelsAndTags() throws {
        let store = try Sample.pulledStore()
        func search(_ text: String) throws -> [String?] {
            try store.read { try Queries.plantSummaries($0, search: text) }.map(\.label)
        }
        #expect(try search("塊根") == ["P-002"])
        #expect(try search("mon") == ["P-001"])
        #expect(try search("P-00") == ["P-001", "P-002"])
        #expect(try search("%").isEmpty)
        #expect(try search("  ") == ["P-001", "P-002"])
    }

    @Test func countsMaterialAndIngredientUses() throws {
        let store = try Sample.pulledStore()
        let second = Event(
            type: .pesticide, date: day("2026-09-30"), plantIds: [Sample.plantA.id],
            applications: [Application(materialId: Sample.pesticide.id, dilution: 1000)]
        )
        try store.enqueue([.create(.event(second))])
        let uses = try store.read {
            try Queries.materialUses($0, plant: Sample.plantA.id, from: day("2026-01-01"), through: day("2026-12-31"))
        }
        #expect(uses.map(\.name) == ["殺ダニ剤", "液肥"])
        #expect(uses.map(\.uses) == [2, 1])
        #expect(uses[0].lastUsedOn == day("2026-09-30"))

        let ingredients = try store.read {
            try Queries.ingredientUses($0, plant: Sample.plantA.id, from: day("2026-09-01"), through: day("2026-09-30"))
        }
        #expect(ingredients.map(\.name) == ["成分X"])
        #expect(ingredients.map(\.uses) == [2])
        #expect(ingredients[0].totalUseLimit == 5)
    }
}

@Suite struct StoreFileTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "plantlog-store-\(UUID().uuidString)")

    @Test func reopeningKeepsTheCopyAndTheOutbox() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let store = try Store(directory: directory)
            try store.applyPull(head: "c1", etag: "e1", changed: Sample.records.map(Sample.file), removed: [])
            try store.enqueue([.create(.vendor(Vendor(name: "園芸店")))])
        }
        let store = try Store(directory: directory)
        #expect(try store.syncState().headCommit == "c1")
        #expect(try store.pendingChanges().count == 1)
        #expect(try store.read { try Queries.vendors($0) }.map(\.name) == ["園芸店"])
        #expect(try store.read { try Queries.plantSummaries($0) }.count == 2)
    }

    @Test func cacheFromAnotherVersionIsEmptiedButTheOutboxStays() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let store = try Store(directory: directory)
            try store.applyPull(head: "c1", etag: "e1", changed: Sample.records.map(Sample.file), removed: [])
            try store.enqueue([.create(.vendor(Vendor(name: "園芸店")))])
        }
        do {
            let cache = try DatabaseQueue(path: directory.appending(path: "cache.sqlite").path(percentEncoded: false))
            try cache.write { try $0.execute(sql: "PRAGMA user_version = 99") }
        }
        let store = try Store(directory: directory)
        #expect(try store.syncState().headCommit == nil)
        #expect(try store.remoteBlobSHAs().isEmpty)
        #expect(try store.pendingChanges().count == 1)
        // The new vendor needs no commit to show.
        #expect(try store.read { try Queries.vendors($0) }.map(\.name) == ["園芸店"])
    }
}
