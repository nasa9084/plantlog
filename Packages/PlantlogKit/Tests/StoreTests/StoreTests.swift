import Domain
import Foundation
import GRDB
import Testing

@testable import Store

func day(_ text: String) -> LocalDate { LocalDate(rawValue: text)! }

@Suite struct StoreTests {
    let store: Store

    init() throws { store = try Store.inMemory() }

    private func add(_ name: String) throws -> ULID {
        try store.addPlants(Plant(name: name), acquisition: Acquisition())[0].id
    }

    /// What iCloud sync through SQLiteData asks of every table.
    @Test func tablesAreReadyForSync() throws {
        try store.database.read { db in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '%grdb%'"
            )
            #expect(tables.count == 9)
            for table in tables {
                #expect(try db.primaryKey(table).columns.count == 1, "\(table)")
                for index in try db.indexes(on: table) where index.isUnique {
                    #expect(try index.columns == db.primaryKey(table).columns, "\(table)")
                }
            }
        }
    }

    @Test func severalPlantsFromOnePurchase() throws {
        let purchase = Acquisition(date: day("2026-07-04"), shop: "見本園芸", total: 1540, quantity: 5, bonus: 1)
        let plants = try store.addPlants(Plant(name: "見本"), acquisition: purchase, count: 6)
        #expect(plants.map(\.number) == ["1", "2", "3", "4", "5", "6"])
        #expect(Set(plants.map(\.acquisitionId)) == [purchase.id])
        let more = try store.addPlants(Plant(name: "見本"), acquisition: Acquisition(), count: 2)
        #expect(more.map(\.number) == ["7", "8"])
        #expect(more[0].acquisitionId == nil)
    }

    @Test func seedsSproutIntoPlants() throws {
        let mother = try add("親")
        let purchase = Acquisition(date: day("2026-10-01"), shop: "見本園芸", quantity: 5)
        let lot = try store.addPlants(
            Plant(name: "見本", parentId: mother, price: 100, sowedOn: day("2026-10-02"), seedCount: 5, place: .heated, note: "袋の色"),
            acquisition: purchase
        )[0]
        #expect(try store.summaries().first { $0.id == lot.id }?.seedCount == 5)

        let first = try store.sprout(2, from: lot.id, on: day("2026-10-10"))
        #expect(first.map(\.number) == ["1", "2"])
        let plant = try #require(try store.detail(first[0].id))
        #expect(!plant.plant.isSeedLot && plant.plant.form == .seed && plant.plant.place == .heated)
        #expect(plant.plant.sowedOn == day("2026-10-02") && plant.plant.price == 100 && plant.plant.note == nil)
        #expect(plant.acquisition == purchase && plant.parent?.id == mother && plant.lot?.id == lot.id)
        #expect(plant.events.map(\.event.type) == [.sprout])
        var detail = try #require(try store.detail(lot.id))
        #expect(detail.sprouts.map(\.id) == first.map(\.id))
        #expect(detail.events.map(\.plantCount) == [3])
        #expect(detail.plant.status == .alive)

        // One more than were counted: the lot is finished and its count follows
        #expect(try store.sprout(4, from: lot.id, on: day("2026-10-12")).map(\.number) == ["3", "4", "5", "6"])
        detail = try #require(try store.detail(lot.id))
        #expect(detail.plant.status == .finished && detail.plant.seedCount == 6)
        #expect(try store.summaries().first { $0.id == lot.id }?.sproutCount == 6)

        // The plants stay when the lot goes
        try store.deletePlant(lot.id)
        let left = try #require(try store.detail(first[0].id))
        #expect(left.lot == nil && left.acquisition == purchase && left.events.count == 1)
    }

    @Test func givingUpOnSeeds() throws {
        let lot = try store.addPlants(Plant(name: "見本", seedCount: 5), acquisition: Acquisition())[0].id
        let plant = try add("株")
        try store.setFinished(true, lot: lot)
        #expect(try store.detail(lot)?.plant.status == .finished)
        try store.setFinished(false, lot: lot)
        #expect(try store.detail(lot)?.plant.status == .alive)
        // Neither does anything to a plant
        try store.setFinished(true, lot: plant)
        #expect(try store.sprout(1, from: plant, on: day("2026-10-10")).isEmpty)
        #expect(try store.detail(plant)?.plant.status == .alive)
    }

    @Test func notionRowsAreNotSeedLots() throws {
        let lot = try store.addPlants(Plant(name: "見本", seedCount: 5), acquisition: Acquisition())[0].id
        let report = try store.importNotion(csv: Data("名前,状態\n見本,★".utf8))
        #expect(report.added == ["見本"])
        #expect(try store.detail(lot)?.plant.status == .alive)
    }

    @Test func anOlderDatabaseIsUpgraded() throws {
        let database = try DatabaseQueue()
        try Schema.migrator.migrate(database, upTo: "2")
        try database.write { try $0.execute(sql: "INSERT INTO plant (id, name, status) VALUES (?, '前から', 'alive')", arguments: [ULID.generate()]) }
        let store = try Store(database)
        let plant = try #require(try store.summaries().first)
        #expect(plant.name == "前から" && !plant.isSeedLot && plant.sproutCount == 0)
    }

    @Test func oneEventForSeveralPlants() throws {
        let a = try add("A"), b = try add("B"), c = try add("C")
        let feed = Material(kind: .liquid, name: "液肥見本")
        try store.save(feed)
        let event = Event(type: .fertilize, date: day("2026-10-01"), note: "薄め")
        try store.save(EventDraft(
            event: event, plantIds: [a, b], materials: [.init(materialId: feed.id, dilution: 1000)],
            newPhotos: [NewPhoto(assetId: "x/L0/001", takenOn: day("2026-10-01"), jpeg: Data([1]))]
        ))
        let detail = try #require(try store.detail(a))
        #expect(detail.events.map(\.plantCount) == [2])
        #expect(detail.events[0].materials == ["液肥見本 1000倍"])
        #expect(detail.photos.count == 1)
        #expect(try store.thumbnail(detail.photos[0].id) == Data([1]))
        #expect(try store.detail(c)?.events.isEmpty == true)

        // Move it from A to C, change the type and drop the photo
        var draft = try #require(try store.eventDraft(event.id))
        #expect(draft.plantIds == [a, b])
        draft.plantIds = [b, c]
        draft.event.type = .observe
        draft.photoIds = []
        try store.save(draft)
        #expect(try store.detail(a)?.events.isEmpty == true)
        let moved = try #require(try store.detail(c)?.events.first)
        #expect(moved.materials.isEmpty)
        #expect(moved.photoIds.isEmpty)
        #expect(try store.backup().thumbnails.isEmpty)
    }

    @Test func theUsualDilutionIsOnlyAStart() throws {
        let id = try add("A")
        var spray = Material(kind: .pesticide, name: "殺菌剤見本", dilution: 2000)
        try store.save(spray)
        let event = Event(type: .pesticide, date: day("2026-10-01"))
        try store.save(EventDraft(event: event, plantIds: [id], materials: [.init(spray)]))
        #expect(try store.detail(id)?.events[0].materials == ["殺菌剤見本 2000倍"])
        // A new usual dilution leaves what was recorded alone
        spray.dilution = 1000
        try store.save(spray)
        #expect(try store.materials().map(\.dilution) == [1000])
        #expect(try store.eventDraft(event.id)?.materials.map(\.dilution) == [2000])
    }

    @Test func materialsFromBeforeTheUsualDilution() throws {
        let database = try DatabaseQueue()
        try Schema.migrator.migrate(database, upTo: "1")
        try database.write {
            try $0.execute(sql: "INSERT INTO material (id, kind, name) VALUES (?, 'liquid', '液肥見本')", arguments: [ULID.generate()])
        }
        let materials = try Store(database).materials()
        #expect(materials.map(\.name) == ["液肥見本"])
        #expect(materials.map(\.dilution) == [nil])
    }

    @Test func eventsAreNewestFirst() throws {
        let id = try add("A")
        for (type, date) in [(EventType.repot, "2025-04-01"), (.water, "2026-10-02"), (.repot, "2026-04-01")] {
            try store.save(EventDraft(event: Event(type: type, date: day(date)), plantIds: [id]))
        }
        let detail = try #require(try store.detail(id))
        #expect(detail.events.map(\.event.date.rawValue) == ["2026-10-02", "2026-04-01", "2025-04-01"])
        #expect(detail.lastRepottedOn == day("2026-04-01"))
        #expect(try store.summaries()[0].lastRepottedOn == day("2026-04-01"))
    }

    @Test func diedEventDecidesTheStatus() throws {
        let id = try add("A")
        let event = Event(type: .died, date: day("2026-10-01"))
        try store.save(EventDraft(event: event, plantIds: [id]))
        #expect(try store.summaries()[0].status == .dead)
        try store.deleteEvent(event.id)
        #expect(try store.summaries()[0].status == .alive)
    }

    @Test func transferredForAPrice() throws {
        let a = try add("A"), b = try add("B")
        let event = Event(type: .transferred, date: day("2026-10-01"), price: 1500)
        try store.save(EventDraft(event: event, plantIds: [a, b]))
        let detail = try #require(try store.detail(a))
        #expect(detail.plant.status == .transferred)
        #expect(detail.events[0].event.price == 1500)

        // Only a transfer has a price
        var draft = try #require(try store.eventDraft(event.id))
        draft.event.type = .observe
        try store.save(draft)
        #expect(try store.detail(a)?.events[0].event.price == nil)
    }

    @Test func anOlderEventDoesNotOverrideTheState() throws {
        let id = try add("A")
        try store.save(EventDraft(event: Event(type: .bloomEnd, date: day("2026-10-20")), plantIds: [id]))
        try store.save(EventDraft(event: Event(type: .bloom, date: day("2026-10-01")), plantIds: [id]))
        #expect(try store.detail(id)?.plant.isBlooming == false)
    }

    @Test func stateChangesInOneTap() throws {
        let id = try add("A")
        let today = day("2026-12-26")
        // No flowers is the usual state, not a change
        try store.setBlooming(false, plant: id, today: today)
        #expect(try store.detail(id)?.events.isEmpty == true)
        // A change becomes an event
        try store.setBlooming(true, plant: id, today: today)
        #expect(try store.detail(id)?.events.map(\.event.type) == [.bloom])
        // A slip of the finger leaves nothing behind
        try store.setBlooming(false, plant: id, today: today)
        #expect(try store.detail(id)?.events.isEmpty == true)
        #expect(try store.detail(id)?.plant.isBlooming == false)
        // Another day it is a change again
        try store.setBlooming(true, plant: id, today: today)
        try store.setBlooming(false, plant: id, today: day("2027-01-10"))
        #expect(try store.detail(id)?.events.map(\.event.type) == [.bloomEnd, .bloom])
        try store.setHasLeaves(false, plant: id, today: today)
        // Losing the leaves is a change even when nothing was recorded before
        #expect(try store.detail(id)?.events.contains { $0.event.type == .leafDrop } == true)
        try store.setPlace(.unheated, plant: id)
        let plant = try #require(try store.detail(id)?.plant)
        #expect(plant.hasLeaves == false && plant.isBlooming == false && plant.place == .unheated)
    }

    @Test func deletingAPlant() throws {
        let a = try add("A")
        let b = try store.addPlants(Plant(name: "B", parentId: a), acquisition: Acquisition())[0].id
        #expect(try store.detail(a)?.children.map(\.id) == [b])
        try store.save(EventDraft(event: Event(type: .water, date: day("2026-10-01")), plantIds: [a, b]))
        try store.save(EventDraft(event: Event(type: .repot, date: day("2026-10-01")), plantIds: [a]))
        try store.deletePlant(a)
        #expect(try store.detail(b)?.plant.parentId == nil)
        #expect(try store.backup().events.map(\.type) == [.water])
    }

    @Test func editingAPlant() throws {
        let id = try add("A")
        var plant = try #require(try store.detail(id)?.plant)
        plant.cultivar = "見本錦"
        try store.updatePlant(plant, acquisition: Acquisition(shop: "見本園芸"))
        #expect(try store.detail(id)?.acquisition?.shop == "見本園芸")
        #expect(try store.suggestions().shops == ["見本園芸"])
        #expect(try store.summaries()[0].matches("見本錦 園芸"))
        try store.updatePlant(plant, acquisition: nil)
        #expect(try store.backup().acquisitions.isEmpty)
    }

    @Test func sorting() throws {
        try store.addPlants(Plant(name: "B"), acquisition: Acquisition(date: day("2026-01-01")))
        try store.addPlants(Plant(name: "A"), acquisition: Acquisition())
        try store.addPlants(Plant(name: "C"), acquisition: Acquisition(date: day("2026-05-01")), count: 11)
        let plants = try store.summaries()
        #expect(PlantSort.name.sorted(plants).map(\.name).prefix(3) == ["A", "B", "C"])
        #expect(PlantSort.name.sorted(plants).suffix(2).map(\.number) == ["10", "11"])
        #expect(PlantSort.newest.sorted(plants).first?.name == "C")
        #expect(PlantSort.newest.sorted(plants).last?.name == "A")
        #expect(PlantSort.oldest.sorted(plants).first?.name == "B")
        #expect(PlantSort.oldest.sorted(plants).last?.name == "A")
    }

    @Test func sortingByRepottingFallsBackToTheAcquisition() throws {
        try store.addPlants(Plant(name: "購入が新しい"), acquisition: Acquisition(date: day("2026-05-01")))
        try store.addPlants(Plant(name: "購入が古い"), acquisition: Acquisition(date: day("2025-01-01")))
        try store.addPlants(Plant(name: "日付なし"), acquisition: Acquisition())
        let repotted = try store.addPlants(Plant(name: "植え替え済み"), acquisition: Acquisition(date: day("2024-01-01")))
        try store.save(EventDraft(event: Event(type: .repot, date: day("2026-03-01")), plantIds: repotted.map(\.id)))
        #expect(try PlantSort.oldestRepot.sorted(store.summaries()).map(\.name)
            == ["日付なし", "購入が古い", "植え替え済み", "購入が新しい"])
    }

    @Test func updatesFollowChanges() async throws {
        var updates = store.summaryUpdates().makeAsyncIterator()
        #expect(try await updates.next()?.isEmpty == true)
        _ = try add("A")
        #expect(try await updates.next()?.map(\.name) == ["A"])
    }
}

@Suite struct BackupTests {
    @Test func roundTrip() throws {
        let store = try Store.inMemory()
        let parent = try store.addPlants(Plant(name: "親"), acquisition: Acquisition(shop: "見本園芸"))[0]
        let child = try store.addPlants(Plant(name: "子", parentId: parent.id, place: .outdoor), acquisition: Acquisition())[0]
        let lot = try store.addPlants(Plant(name: "タネ", seedCount: 3), acquisition: Acquisition())[0]
        try store.sprout(1, from: lot.id, on: day("2026-10-01"))
        // A plant that points at one stored after it
        var first = parent
        first.parentId = child.id
        try store.updatePlant(first, acquisition: Acquisition(shop: "見本園芸"))
        let feed = Material(kind: .tonic, name: "活力剤見本", dilution: 500)
        try store.save(feed)
        try store.save(EventDraft(
            event: Event(type: .water, date: day("2026-10-01")), plantIds: [parent.id, child.id],
            materials: [.init(materialId: feed.id)],
            newPhotos: [NewPhoto(assetId: nil, takenOn: nil, jpeg: Data([1, 2, 3]))]
        ))
        _ = try store.importNotion(csv: Data("名前,状態\n取り込み,☆".utf8))

        let backup = try store.backup()
        let other = try Store.inMemory()
        try other.addPlants(Plant(name: "消える"), acquisition: Acquisition())
        try other.restore(Backup(json: backup.json()))
        #expect(try other.backup() == backup)
    }

    /// Version 1 had no price in events.
    @Test func versionOne() throws {
        let json = """
            {"app":"plantlog","version":1,"acquisitions":[],"eventMaterials":[],"importSources":[],"materials":[],
            "photos":[],"thumbnails":[],
            "plants":[{"id":"01KDCH0000000000000000000A","name":"A","status":"transferred"}],
            "events":[{"id":"01KDCH0000000000000000000B","type":"transferred","date":"2026-10-01"}],
            "eventPlants":[{"id":"01KDCH0000000000000000000C","eventId":"01KDCH0000000000000000000B",
            "plantId":"01KDCH0000000000000000000A"}]}
            """
        let store = try Store.inMemory()
        try store.restore(Backup(json: Data(json.utf8)))
        let id = try #require(try store.summaries().first?.id)
        #expect(try store.detail(id)?.events.map(\.event) == store.backup().events)
        #expect(try store.backup().events.map(\.price) == [nil])
    }

    /// Files written before seed lots have neither of their fields.
    @Test func anOlderFile() throws {
        let store = try Store.inMemory()
        try store.addPlants(Plant(name: "前から"), acquisition: Acquisition())
        var backup = try store.backup()
        backup.version = 2
        let json = try backup.json()
        #expect(!String(decoding: json, as: UTF8.self).contains("seedCount"))
        try store.restore(Backup(json: json))
        #expect(try store.summaries().map(\.isSeedLot) == [false])
    }

    @Test func otherFiles() throws {
        #expect(throws: Backup.ReadError.notABackup) { try Backup(json: Data("{}".utf8)) }
        #expect(throws: Backup.ReadError.newer) { try Backup(json: Data(#"{"app":"plantlog","version":99}"#.utf8)) }
    }

    @Test func aBrokenBackupChangesNothing() throws {
        let store = try Store.inMemory()
        try store.addPlants(Plant(name: "残る"), acquisition: Acquisition())
        var backup = try store.backup()
        backup.eventPlants = [EventPlant(eventId: .generate(), plantId: .generate())]
        #expect(throws: (any Error).self) { try store.restore(backup) }
        #expect(try store.summaries().map(\.name) == ["残る"])
    }
}
