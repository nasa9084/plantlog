import Domain
import Foundation
import GRDB

/// Everything in the app as one JSON file.
public struct Backup: Codable, Sendable, Equatable {
    /// 2 added the price of an event, 3 the usual dilution of a material, 4 the seed lots.
    static let currentVersion = 4

    var app = "plantlog"
    var version = currentVersion
    var plants: [Plant]
    var acquisitions: [Acquisition]
    var events: [Event]
    var eventPlants: [EventPlant]
    var materials: [Material]
    var eventMaterials: [EventMaterial]
    var photos: [Photo]
    var thumbnails: [PhotoThumbnail]
    var importSources: [ImportSource]

    public var plantCount: Int { plants.count }
    public var eventCount: Int { events.count }

    public enum ReadError: Error {
        case notABackup
        /// Written by a newer version of the app.
        case newer
    }

    public init(json: Data) throws {
        struct Header: Decodable {
            var app: String
            var version: Int
        }
        guard let header = try? JSONDecoder().decode(Header.self, from: json), header.app == "plantlog" else {
            throw ReadError.notABackup
        }
        guard header.version <= Backup.currentVersion else { throw ReadError.newer }
        self = try JSONDecoder().decode(Backup.self, from: json)
    }

    init(_ db: Database) throws {
        func all<Record: FetchableRecord & TableRecord>(_: Record.Type) throws -> [Record] {
            try Record.fetchAll(db, sql: "SELECT * FROM \(Record.databaseTableName) ORDER BY rowid")
        }
        plants = try all(Plant.self)
        acquisitions = try all(Acquisition.self)
        events = try all(Event.self)
        eventPlants = try all(EventPlant.self)
        materials = try all(Material.self)
        eventMaterials = try all(EventMaterial.self)
        photos = try all(Photo.self)
        thumbnails = try all(PhotoThumbnail.self)
        importSources = try all(ImportSource.self)
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

extension Store {
    public func backup() throws -> Backup { try database.read(Backup.init) }

    /// Replaces everything in the app with the backup, or changes nothing if
    /// the backup does not hold together.
    public func restore(_ backup: Backup) throws {
        try database.write { db in
            // Plants refer to plants, so check the references only at the end
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            for table in ["importSource", "photoThumbnail", "photo", "eventMaterial", "eventPlant", "event", "material",
                          "plant", "acquisition"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            func insert(_ records: [some PersistableRecord]) throws {
                for record in records { try record.insert(db) }
            }
            try insert(backup.acquisitions)
            try insert(backup.plants)
            try insert(backup.events)
            try insert(backup.eventPlants)
            try insert(backup.materials)
            try insert(backup.eventMaterials)
            try insert(backup.photos)
            try insert(backup.thumbnails)
            try insert(backup.importSources)
        }
    }
}
