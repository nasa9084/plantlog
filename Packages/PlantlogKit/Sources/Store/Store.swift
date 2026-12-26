import Domain
import Foundation
import GRDB

/// Reads and writes the plant log. Screens follow it with the `...Updates`
/// streams, which send the current value and then every change.
public final class Store: Sendable {
    let database: any DatabaseWriter

    init(_ database: any DatabaseWriter) throws {
        self.database = database
        try Schema.migrator.migrate(database)
    }

    public convenience init(path: String) throws {
        try self.init(DatabasePool(path: path))
    }

    /// A store that is gone when the app quits, for tests and previews.
    public static func inMemory() throws -> Store {
        try Store(DatabaseQueue())
    }

    // MARK: Reading

    public func summaries() throws -> [PlantSummary] { try database.read(Queries.summaries) }
    public func detail(_ id: ULID) throws -> PlantDetail? { try database.read { try Queries.detail($0, id: id) } }
    public func materials() throws -> [Material] { try database.read(Queries.materials) }
    public func suggestions() throws -> Suggestions { try database.read(Queries.suggestions) }
    public func eventDraft(_ id: ULID) throws -> EventDraft? { try database.read { try Queries.draft($0, event: id) } }

    public func acquisition(_ id: ULID) throws -> Acquisition? {
        try database.read { try Acquisition.fetchOne($0, key: id) }
    }

    public func thumbnail(_ photoId: ULID) throws -> Data? {
        try database.read { try PhotoThumbnail.fetchOne($0, key: photoId)?.jpeg }
    }

    public func summaryUpdates() -> AsyncThrowingStream<[PlantSummary], any Error> { updates(Queries.summaries) }
    public func detailUpdates(_ id: ULID) -> AsyncThrowingStream<PlantDetail?, any Error> {
        updates { try Queries.detail($0, id: id) }
    }
    public func materialUpdates() -> AsyncThrowingStream<[Material], any Error> { updates(Queries.materials) }

    private func updates<Value: Sendable & Equatable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, any Error> {
        let values = ValueObservation.tracking(fetch).removeDuplicates().values(in: database)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in values { continuation.yield(value) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Plants

    /// Adds `count` plants that came together. When there are several, each
    /// gets a 個体番号, counted on from the plants already there.
    /// - Returns: the new plants, in order.
    @discardableResult
    public func addPlants(_ template: Plant, acquisition: Acquisition, count: Int = 1) throws -> [Plant] {
        try database.write { db in
            var template = template
            template.acquisitionId = nil
            if !acquisition.isEmpty {
                try acquisition.insert(db)
                template.acquisitionId = acquisition.id
            }
            guard count > 1 else {
                try template.insert(db)
                return [template]
            }
            return try Store.insertNumbered(template, count: count, db)
        }
    }

    /// Adds `count` copies of `template`, with a 個体番号 counted on from the
    /// plants of the same name.
    private static func insertNumbered(_ template: Plant, count: Int, _ db: Database) throws -> [Plant] {
        let numbers = try String.fetchAll(
            db, sql: "SELECT number FROM plant WHERE name = ? AND number IS NOT NULL", arguments: [template.name]
        ).compactMap { Int($0) }
        let first = (numbers.max() ?? 0) + 1
        return try (0 ..< count).map { offset in
            var plant = template
            plant.id = .generate()
            plant.number = String(first + offset)
            try plant.insert(db)
            return plant
        }
    }

    /// Makes `count` seeds of a lot into plants of their own, which take over
    /// what is known about the seeds. The lot is finished with its last seed.
    /// - Returns: the new plants, in order; none when `id` is not a seed lot.
    @discardableResult
    public func sprout(_ count: Int, from id: ULID, on date: LocalDate) throws -> [Plant] {
        try database.write { db in
            guard count > 0, var lot = try Plant.fetchOne(db, key: id), let seedCount = lot.seedCount else { return [] }
            let plants = try Store.insertNumbered(
                Plant(
                    name: lot.name, cultivar: lot.cultivar, kind: lot.kind, parentId: lot.parentId,
                    acquisitionId: lot.acquisitionId, price: lot.price, form: .seed, sowedOn: lot.sowedOn, lotId: id,
                    place: lot.place
                ),
                count: count, db
            )
            let event = Event(type: .sprout, date: date)
            try event.insert(db)
            for plant in [id] + plants.map(\.id) { try EventPlant(eventId: event.id, plantId: plant).insert(db) }

            let sprouted = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM plant WHERE lotId = ?", arguments: [id]) ?? 0
            if sprouted >= seedCount {
                // There can be more than were counted when sowing
                lot.seedCount = sprouted
                lot.status = .finished
                try lot.update(db)
            }
            return plants
        }
    }

    /// Ends the wait for the seeds of a lot that are left, or takes it up again.
    public func setFinished(_ isFinished: Bool, lot id: ULID) throws {
        try database.write { db in
            guard var lot = try Plant.fetchOne(db, key: id), lot.isSeedLot else { return }
            lot.status = isFinished ? .finished : .alive
            try lot.update(db)
        }
    }

    /// Saves an edited plant and how it was acquired. An acquisition that other
    /// plants share changes for all of them.
    public func updatePlant(_ plant: Plant, acquisition: Acquisition?) throws {
        try database.write { db in
            var plant = plant
            if let acquisition, !acquisition.isEmpty {
                try acquisition.save(db)
                plant.acquisitionId = acquisition.id
            } else {
                plant.acquisitionId = nil
            }
            try plant.update(db)
            try Store.deleteOrphans(db)
        }
    }

    public func deletePlant(_ id: ULID) throws {
        try database.write { db in
            _ = try Plant.deleteOne(db, key: id)
            try Store.deleteOrphans(db)
        }
    }

    public func setPlace(_ place: Place?, plant id: ULID) throws {
        try database.write { db in
            guard var plant = try Plant.fetchOne(db, key: id) else { return }
            plant.place = place
            try plant.update(db)
        }
    }

    public func setBlooming(_ isBlooming: Bool, plant: ULID, today: LocalDate) throws {
        try setState(isBlooming ? .bloom : .bloomEnd, isUsual: { $0.isBlooming == nil && !isBlooming }, plant: plant, today: today)
    }

    public func setHasLeaves(_ hasLeaves: Bool, plant: ULID, today: LocalDate) throws {
        try setState(hasLeaves ? .leafOut : .leafDrop, isUsual: { $0.hasLeaves == nil && hasLeaves }, plant: plant, today: today)
    }

    /// Records a change seen today. A first record of the usual state (leaves,
    /// no flowers) is no change, so it makes no event. Tapping back on the same day takes the
    /// event away again instead of adding the opposite one.
    private func setState(
        _ type: EventType, isUsual: @Sendable (Plant) -> Bool, plant id: ULID, today: LocalDate
    ) throws {
        try database.write { db in
            guard var plant = try Plant.fetchOne(db, key: id) else { return }
            if isUsual(plant) {
                plant.apply(type)
                try plant.update(db)
                return
            }
            if let latest = try Store.latestEvent(db, plant: id, types: type.stateGroup) {
                if latest.type == type {
                    plant.apply(type)
                    try plant.update(db)
                    return
                }
                let plants = try EventPlant.filter(sql: "eventId = ?", arguments: [latest.id]).fetchCount(db)
                if latest.date == today, latest.note == nil, plants == 1 {
                    try latest.delete(db)
                    plant.revert(latest.type)
                    try plant.update(db)
                    return
                }
            }
            let event = Event(type: type, date: today)
            try event.insert(db)
            try EventPlant(eventId: event.id, plantId: id).insert(db)
            plant.apply(type)
            try plant.update(db)
        }
    }

    // MARK: Events

    /// Adds the event, or replaces the one with the same id.
    public func save(_ draft: EventDraft) throws {
        try database.write { db in
            let old = try Event.fetchOne(db, key: draft.event.id)
            let oldPlants = try ULID.fetchAll(
                db, sql: "SELECT plantId FROM eventPlant WHERE eventId = ?", arguments: [draft.event.id]
            )
            var event = draft.event
            if !event.type.usesPrice { event.price = nil }
            try event.save(db)

            for id in oldPlants where !draft.plantIds.contains(id) {
                try db.execute(
                    sql: "DELETE FROM eventPlant WHERE eventId = ? AND plantId = ?", arguments: [draft.event.id, id]
                )
            }
            var linked = Set(oldPlants)
            for id in draft.plantIds where linked.insert(id).inserted {
                try EventPlant(eventId: draft.event.id, plantId: id).insert(db)
            }

            try db.execute(sql: "DELETE FROM eventMaterial WHERE eventId = ?", arguments: [draft.event.id])
            for use in draft.materials where draft.event.type.usesMaterials {
                try EventMaterial(eventId: draft.event.id, materialId: use.materialId, dilution: use.dilution).insert(db)
            }

            let kept = Set(draft.photoIds)
            for photo in try Photo.filter(sql: "eventId = ?", arguments: [draft.event.id]).fetchAll(db)
            where !kept.contains(photo.id) {
                try photo.delete(db)
            }
            for photo in draft.newPhotos {
                try Store.insert(photo, plantId: nil, eventId: draft.event.id, db)
            }

            let types = old.map { $0.type == draft.event.type ? [$0.type] : [$0.type, draft.event.type] } ?? [draft.event.type]
            for type in types {
                try Store.updateState(db, plants: linked, after: type)
            }
        }
    }

    public func deleteEvent(_ id: ULID) throws {
        try database.write { db in
            guard let event = try Event.fetchOne(db, key: id) else { return }
            let plants = try ULID.fetchSet(db, sql: "SELECT plantId FROM eventPlant WHERE eventId = ?", arguments: [id])
            try event.delete(db)
            try Store.updateState(db, plants: plants, after: event.type)
        }
    }

    /// Brings the state that `type` decides in line with the events there are now.
    private static func updateState(_ db: Database, plants: Set<ULID>, after type: EventType) throws {
        guard !type.stateGroup.isEmpty else { return }
        for id in plants {
            guard var plant = try Plant.fetchOne(db, key: id) else { continue }
            if let latest = try latestEvent(db, plant: id, types: type.stateGroup) {
                plant.apply(latest.type)
            } else {
                plant.revert(type)
            }
            try plant.update(db)
        }
    }

    private static func latestEvent(_ db: Database, plant: ULID, types: [EventType]) throws -> Event? {
        guard !types.isEmpty else { return nil }
        return try Event.fetchOne(
            db,
            sql: """
                SELECT e.* FROM event e JOIN eventPlant ep ON ep.eventId = e.id
                WHERE ep.plantId = ? AND e.type IN (\(databaseQuestionMarks(count: types.count)))
                ORDER BY e.date DESC, e.id DESC LIMIT 1
                """,
            arguments: [plant] + StatementArguments(types)
        )
    }

    // MARK: Photos and materials

    public func addPhotos(_ photos: [NewPhoto], plant: ULID) throws {
        try database.write { db in
            for photo in photos { try Store.insert(photo, plantId: plant, eventId: nil, db) }
        }
    }

    public func deletePhoto(_ id: ULID) throws {
        _ = try database.write { try Photo.deleteOne($0, key: id) }
    }

    private static func insert(_ new: NewPhoto, plantId: ULID?, eventId: ULID?, _ db: Database) throws {
        let photo = Photo(id: new.id, plantId: plantId, eventId: eventId, assetId: new.assetId, takenOn: new.takenOn)
        try photo.insert(db)
        try PhotoThumbnail(photoId: photo.id, jpeg: new.jpeg).insert(db)
    }

    public func save(_ material: Material) throws {
        try database.write { try material.save($0) }
    }

    public func deleteMaterial(_ id: ULID) throws {
        _ = try database.write { try Material.deleteOne($0, key: id) }
    }

    /// Removes events that no longer concern any plant, and acquisitions of no plant.
    static func deleteOrphans(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM event WHERE id NOT IN (SELECT eventId FROM eventPlant)")
        try db.execute(sql: """
            DELETE FROM acquisition WHERE id NOT IN (SELECT acquisitionId FROM plant WHERE acquisitionId IS NOT NULL)
            """)
    }
}
