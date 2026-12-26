import Domain
import Foundation
import GRDB

/// One row of the plant list.
public struct PlantSummary: Sendable, Hashable, Identifiable {
    public let id: ULID
    public let name: String
    public let cultivar: String?
    public let number: String?
    public let status: PlantStatus
    public let isBlooming: Bool
    public let acquiredOn: LocalDate?
    /// 最終植替日, from the events.
    public let lastRepottedOn: LocalDate?
    /// The newest photo of the plant.
    public let photoId: ULID?
    public let sowedOn: LocalDate?
    /// Nil for a plant, see `Plant.seedCount`.
    public let seedCount: Int?
    /// How many plants came from this seed lot.
    public let sproutCount: Int
    /// Everything the search field looks in, normalized.
    let searchKey: String

    public var isSeedLot: Bool { seedCount != nil }

    public func matches(_ query: String) -> Bool { SearchText.matches(searchKey, query: query) }
}

public struct PlantDetail: Sendable, Equatable {
    public struct Relative: Sendable, Hashable, Identifiable {
        public let id: ULID
        public let name: String
    }

    public let plant: Plant
    public let acquisition: Acquisition?
    public let parent: Relative?
    public let children: [Relative]
    /// The seed lot the plant sprouted from.
    public let lot: Relative?
    /// The plants that sprouted from this seed lot.
    public let sprouts: [Relative]
    /// Newest first.
    public let events: [EventDetail]
    /// Photos linked to the plant or to its events, newest first.
    public let photos: [Photo]
    public let lastRepottedOn: LocalDate?
}

public struct EventDetail: Sendable, Equatable, Identifiable {
    public let event: Event
    /// How many plants the event is about, this one included.
    public let plantCount: Int
    /// For example `ハイポネックス 1000倍`.
    public let materials: [String]
    public let photoIds: [ULID]

    public var id: ULID { event.id }
}

/// An event as the recording screen edits it.
public struct EventDraft: Sendable, Equatable {
    public struct MaterialUse: Sendable, Hashable {
        public var materialId: ULID
        public var dilution: Int?

        public init(materialId: ULID, dilution: Int? = nil) {
            self.materialId = materialId
            self.dilution = dilution
        }

        /// A use of `material` at its usual dilution.
        public init(_ material: Material) {
            self.init(materialId: material.id, dilution: material.dilution)
        }
    }

    public var event: Event
    public var plantIds: [ULID]
    public var materials: [MaterialUse]
    /// The stored photos to keep.
    public var photoIds: [ULID]
    public var newPhotos: [NewPhoto]

    public init(
        event: Event, plantIds: [ULID], materials: [MaterialUse] = [], photoIds: [ULID] = [], newPhotos: [NewPhoto] = []
    ) {
        self.event = event
        self.plantIds = plantIds
        self.materials = materials
        self.photoIds = photoIds
        self.newPhotos = newPhotos
    }
}

/// A photo just picked, not stored yet.
public struct NewPhoto: Sendable, Hashable, Identifiable {
    public let id: ULID
    public let assetId: String?
    public let takenOn: LocalDate?
    public let jpeg: Data

    public init(id: ULID = .generate(), assetId: String?, takenOn: LocalDate?, jpeg: Data) {
        self.id = id
        self.assetId = assetId
        self.takenOn = takenOn
        self.jpeg = jpeg
    }
}

/// Values used before, the most used first, so that a shop is always spelled the same.
public struct Suggestions: Sendable, Equatable {
    public let shops: [String]
    public let fairs: [String]
    public let names: [String]
}

enum Queries {
    @Sendable static func summaries(_ db: Database) throws -> [PlantSummary] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT p.id, p.name, p.cultivar, p.number, p.status, p.isBlooming, p.kind, p.note, p.careNote,
              p.sowedOn, p.seedCount, (SELECT COUNT(*) FROM plant s WHERE s.lotId = p.id) AS sproutCount,
              a.date AS acquiredOn, a.shop, a.fair,
              (SELECT MAX(e.date) FROM eventPlant ep JOIN event e ON e.id = ep.eventId
               WHERE ep.plantId = p.id AND e.type = 'repot') AS lastRepottedOn,
              (SELECT ph.id FROM photo ph
               WHERE ph.plantId = p.id OR ph.eventId IN (SELECT eventId FROM eventPlant WHERE plantId = p.id)
               ORDER BY ph.takenOn DESC, ph.id DESC LIMIT 1) AS photoId
            FROM plant p LEFT JOIN acquisition a ON a.id = p.acquisitionId
            """)
        return rows.map { row in
            let kind: String? = row["kind"]
            let words: [String?] = [
                row["name"], row["cultivar"], row["number"], kind, kind.flatMap { PlantKind.named($0)?.title },
                row["shop"], row["fair"], row["note"], row["careNote"],
            ]
            return PlantSummary(
                id: row["id"], name: row["name"], cultivar: row["cultivar"], number: row["number"],
                status: row["status"], isBlooming: row["isBlooming"] ?? false, acquiredOn: row["acquiredOn"],
                lastRepottedOn: row["lastRepottedOn"], photoId: row["photoId"],
                sowedOn: row["sowedOn"], seedCount: row["seedCount"], sproutCount: row["sproutCount"],
                searchKey: SearchText.normalize(words.compactMap(\.self).joined(separator: "\n"))
            )
        }
    }

    static func detail(_ db: Database, id: ULID) throws -> PlantDetail? {
        guard let plant = try Plant.fetchOne(db, key: id) else { return nil }
        let events = try Event.fetchAll(
            db,
            sql: """
                SELECT e.* FROM event e WHERE e.id IN (SELECT eventId FROM eventPlant WHERE plantId = ?)
                ORDER BY e.date DESC, e.id DESC
                """,
            arguments: [id]
        )
        return try PlantDetail(
            plant: plant,
            acquisition: plant.acquisitionId.flatMap { try Acquisition.fetchOne(db, key: $0) },
            parent: plant.parentId.flatMap { try relatives(db, "id = ?", $0).first },
            children: relatives(db, "parentId = ?", id),
            lot: plant.lotId.flatMap { try relatives(db, "id = ?", $0).first },
            sprouts: relatives(db, "lotId = ?", id),
            events: events.map { try eventDetail(db, $0) },
            photos: Photo.fetchAll(
                db,
                sql: """
                    SELECT * FROM photo
                    WHERE plantId = ? OR eventId IN (SELECT eventId FROM eventPlant WHERE plantId = ?)
                    ORDER BY takenOn DESC, id DESC
                    """,
                arguments: [id, id]
            ),
            lastRepottedOn: events.first { $0.type == .repot }?.date
        )
    }

    private static func relatives(_ db: Database, _ condition: String, _ id: ULID) throws -> [PlantDetail.Relative] {
        try Row.fetchAll(db, sql: "SELECT id, name, number FROM plant WHERE \(condition) ORDER BY rowid", arguments: [id])
            .map { row in
                let number: String? = row["number"]
                let name: String = row["name"]
                return PlantDetail.Relative(id: row["id"], name: number.map { "\(name) \($0)" } ?? name)
            }
    }

    private static func eventDetail(_ db: Database, _ event: Event) throws -> EventDetail {
        try EventDetail(
            event: event,
            plantCount: Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM eventPlant WHERE eventId = ?", arguments: [event.id]
            ) ?? 0,
            materials: Row.fetchAll(
                db,
                sql: """
                    SELECT m.name, em.dilution FROM eventMaterial em JOIN material m ON m.id = em.materialId
                    WHERE em.eventId = ? ORDER BY em.rowid
                    """,
                arguments: [event.id]
            ).map { row in
                let dilution: Int? = row["dilution"]
                let name: String = row["name"]
                return dilution.map { "\(name) \($0)倍" } ?? name
            },
            photoIds: ULID.fetchAll(db, sql: "SELECT id FROM photo WHERE eventId = ? ORDER BY rowid", arguments: [event.id])
        )
    }

    static func draft(_ db: Database, event id: ULID) throws -> EventDraft? {
        guard let event = try Event.fetchOne(db, key: id) else { return nil }
        return try EventDraft(
            event: event,
            plantIds: ULID.fetchAll(
                db, sql: "SELECT plantId FROM eventPlant WHERE eventId = ? ORDER BY rowid", arguments: [id]
            ),
            materials: EventMaterial.fetchAll(
                db, sql: "SELECT * FROM eventMaterial WHERE eventId = ? ORDER BY rowid", arguments: [id]
            ).map { EventDraft.MaterialUse(materialId: $0.materialId, dilution: $0.dilution) },
            photoIds: ULID.fetchAll(db, sql: "SELECT id FROM photo WHERE eventId = ? ORDER BY rowid", arguments: [id])
        )
    }

    @Sendable static func materials(_ db: Database) throws -> [Material] {
        try Material.fetchAll(db, sql: "SELECT * FROM material ORDER BY kind, name, id")
    }

    @Sendable static func suggestions(_ db: Database) throws -> Suggestions {
        func values(_ column: String, of table: String) throws -> [String] {
            try String.fetchAll(db, sql: """
                SELECT \(column) FROM \(table) WHERE \(column) IS NOT NULL
                GROUP BY \(column) ORDER BY COUNT(*) DESC, \(column)
                """)
        }
        return try Suggestions(
            shops: values("shop", of: "acquisition"), fairs: values("fair", of: "acquisition"),
            names: values("name", of: "plant")
        )
    }
}

/// How the list is ordered.
public enum PlantSort: String, CaseIterable, Sendable, Identifiable {
    case name
    case newest
    case oldest
    case oldestRepot

    public var id: Self { self }

    public var title: String {
        switch self {
        case .name: "名前"
        case .newest: "入手日が新しい順"
        case .oldest: "入手日が古い順"
        case .oldestRepot: "植え替えが古い順"
        }
    }

    /// Whether the list is ordered by when the plants were acquired.
    public var isByAcquisition: Bool { self == .newest || self == .oldest }

    /// By acquisition, plants with no date come last. By repotting, a plant never
    /// repotted counts from when it was acquired, and one with neither date comes first.
    public func sorted(_ plants: [PlantSummary]) -> [PlantSummary] {
        plants.sorted { a, b in
            switch self {
            case .name: break
            case .newest, .oldest:
                if a.acquiredOn != b.acquiredOn {
                    guard let x = a.acquiredOn else { return false }
                    guard let y = b.acquiredOn else { return true }
                    return self == .newest ? x > y : x < y
                }
            case .oldestRepot:
                let first = a.lastRepottedOn ?? a.acquiredOn, second = b.lastRepottedOn ?? b.acquiredOn
                if first != second {
                    guard let x = first else { return true }
                    guard let y = second else { return false }
                    return x < y
                }
            }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            let numbers = (a.number ?? "").localizedStandardCompare(b.number ?? "")
            return numbers == .orderedSame ? a.id < b.id : numbers == .orderedAscending
        }
    }
}
