import Domain
import Foundation
import GRDB

/// The app's one SQLite database.
///
/// iCloud sync is planned on top of these tables, so every table has a
/// single-column primary key and no other column is UNIQUE.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1") { db in
            try db.execute(sql: """
                CREATE TABLE acquisition (
                  id TEXT PRIMARY KEY NOT NULL,
                  date TEXT,
                  shop TEXT,
                  fair TEXT,
                  total REAL,
                  quantity INTEGER,
                  bonus INTEGER
                );

                CREATE TABLE plant (
                  id TEXT PRIMARY KEY NOT NULL,
                  name TEXT NOT NULL,
                  cultivar TEXT,
                  number TEXT,
                  status TEXT NOT NULL,
                  kind TEXT,
                  parentId TEXT REFERENCES plant(id) ON DELETE SET NULL,
                  acquisitionId TEXT REFERENCES acquisition(id) ON DELETE SET NULL,
                  price REAL,
                  form TEXT,
                  sowedOn TEXT,
                  place TEXT,
                  hasLeaves BOOLEAN,
                  isBlooming BOOLEAN,
                  note TEXT,
                  careNote TEXT
                );
                CREATE INDEX plant_parentId ON plant(parentId);
                CREATE INDEX plant_acquisitionId ON plant(acquisitionId);

                CREATE TABLE event (
                  id TEXT PRIMARY KEY NOT NULL,
                  type TEXT NOT NULL,
                  date TEXT NOT NULL,
                  note TEXT
                );
                CREATE INDEX event_date ON event(date, id);

                CREATE TABLE eventPlant (
                  id TEXT PRIMARY KEY NOT NULL,
                  eventId TEXT NOT NULL REFERENCES event(id) ON DELETE CASCADE,
                  plantId TEXT NOT NULL REFERENCES plant(id) ON DELETE CASCADE
                );
                CREATE INDEX eventPlant_eventId ON eventPlant(eventId);
                CREATE INDEX eventPlant_plantId ON eventPlant(plantId);

                CREATE TABLE material (
                  id TEXT PRIMARY KEY NOT NULL,
                  kind TEXT NOT NULL,
                  name TEXT NOT NULL,
                  note TEXT
                );

                CREATE TABLE eventMaterial (
                  id TEXT PRIMARY KEY NOT NULL,
                  eventId TEXT NOT NULL REFERENCES event(id) ON DELETE CASCADE,
                  materialId TEXT NOT NULL REFERENCES material(id) ON DELETE CASCADE,
                  dilution INTEGER
                );
                CREATE INDEX eventMaterial_eventId ON eventMaterial(eventId);
                CREATE INDEX eventMaterial_materialId ON eventMaterial(materialId);

                CREATE TABLE photo (
                  id TEXT PRIMARY KEY NOT NULL,
                  plantId TEXT REFERENCES plant(id) ON DELETE CASCADE,
                  eventId TEXT REFERENCES event(id) ON DELETE CASCADE,
                  assetId TEXT,
                  takenOn TEXT
                );
                CREATE INDEX photo_plantId ON photo(plantId);
                CREATE INDEX photo_eventId ON photo(eventId);

                -- Apart from photo, so that listing photos does not read the images
                CREATE TABLE photoThumbnail (
                  photoId TEXT PRIMARY KEY NOT NULL REFERENCES photo(id) ON DELETE CASCADE,
                  jpeg BLOB NOT NULL
                );

                -- The Notion row (JSON) each imported plant last came from
                CREATE TABLE importSource (
                  plantId TEXT PRIMARY KEY NOT NULL REFERENCES plant(id) ON DELETE CASCADE,
                  "row" TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("2") { db in
            try db.execute(sql: "ALTER TABLE event ADD COLUMN price REAL")
        }
        migrator.registerMigration("material.dilution") { db in
            try db.execute(sql: "ALTER TABLE material ADD COLUMN dilution INTEGER")
        }
        migrator.registerMigration("plant.seedLot") { db in
            try db.execute(sql: """
                ALTER TABLE plant ADD COLUMN seedCount INTEGER;
                ALTER TABLE plant ADD COLUMN lotId TEXT REFERENCES plant(id) ON DELETE SET NULL;
                CREATE INDEX plant_lotId ON plant(lotId);
                """)
        }
        return migrator
    }
}

extension ULID: DatabaseValueConvertible {}
extension LocalDate: DatabaseValueConvertible {}
extension PlantStatus: DatabaseValueConvertible {}
extension Place: DatabaseValueConvertible {}
extension StartForm: DatabaseValueConvertible {}
extension EventType: DatabaseValueConvertible {}
extension MaterialKind: DatabaseValueConvertible {}

extension Acquisition: FetchableRecord, PersistableRecord {}
extension Plant: FetchableRecord, PersistableRecord {}
extension Event: FetchableRecord, PersistableRecord {}
extension EventPlant: FetchableRecord, PersistableRecord {}
extension Material: FetchableRecord, PersistableRecord {}
extension EventMaterial: FetchableRecord, PersistableRecord {}
extension Photo: FetchableRecord, PersistableRecord {}

/// The small copy of a photo that the app keeps.
public struct PhotoThumbnail: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var photoId: ULID
    public var jpeg: Data

    public init(photoId: ULID, jpeg: Data) {
        self.photoId = photoId
        self.jpeg = jpeg
    }
}

/// What a plant looked like in Notion when it was last imported. The next
/// import compares with it, so only what changed in Notion is written over.
struct ImportSource: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    var plantId: ULID
    var row: NotionRow
}
