import Domain
import Foundation
import GRDB

/// cache.sqlite: the copy of the last synced commit and the query tables.
/// It is disposable, so a schema change empties it instead of migrating.
enum CacheSchema {
    static let version = 1

    static func prepare(_ writer: any DatabaseWriter) throws {
        let current = try writer.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0 }
        guard current != version else { return }
        if current != 0 {
            try writer.erase()
        }
        try writer.write { db in
            try db.execute(sql: definition)
            try db.execute(sql: "PRAGMA user_version = \(version)")
        }
    }

    static let definition = """
        CREATE TABLE syncState (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          headCommit TEXT,
          refETag TEXT,
          syncedAt DOUBLE
        );
        INSERT INTO syncState (id) VALUES (1);

        CREATE TABLE remoteFile (
          path TEXT PRIMARY KEY NOT NULL,
          blobSHA TEXT NOT NULL,
          content BLOB NOT NULL,
          problem TEXT
        );

        CREATE TABLE plant (
          id TEXT PRIMARY KEY NOT NULL,
          label TEXT,
          name TEXT NOT NULL,
          scientificName TEXT,
          genus TEXT,
          status TEXT NOT NULL,
          acquiredOn TEXT,
          acquisitionMethod TEXT,
          acquisitionForm TEXT,
          vendorId TEXT,
          fairId TEXT,
          price INTEGER,
          currency TEXT,
          parentId TEXT,
          note TEXT,
          json TEXT NOT NULL,
          pending BOOLEAN NOT NULL
        );
        CREATE TABLE plantTag (
          plantId TEXT NOT NULL REFERENCES plant(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          tag TEXT NOT NULL,
          PRIMARY KEY (plantId, position)
        );
        CREATE INDEX plantTag_tag ON plantTag(tag);

        CREATE TABLE event (
          id TEXT PRIMARY KEY NOT NULL,
          type TEXT NOT NULL,
          date TEXT NOT NULL,
          statusTo TEXT,
          note TEXT,
          json TEXT NOT NULL,
          pending BOOLEAN NOT NULL
        );
        CREATE INDEX event_date ON event(date, id);
        CREATE TABLE eventPlant (
          eventId TEXT NOT NULL REFERENCES event(id) ON DELETE CASCADE,
          plantId TEXT NOT NULL,
          PRIMARY KEY (eventId, plantId)
        );
        CREATE INDEX eventPlant_plant ON eventPlant(plantId);
        CREATE TABLE application (
          eventId TEXT NOT NULL REFERENCES event(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          materialId TEXT NOT NULL,
          dilution INTEGER,
          amount TEXT,
          unit TEXT,
          method TEXT,
          PRIMARY KEY (eventId, position)
        );
        CREATE INDEX application_material ON application(materialId);

        CREATE TABLE material (
          id TEXT PRIMARY KEY NOT NULL,
          kind TEXT NOT NULL,
          name TEXT NOT NULL,
          form TEXT,
          useLimit INTEGER,
          defaultDilution INTEGER,
          inStock BOOLEAN,
          note TEXT,
          json TEXT NOT NULL,
          pending BOOLEAN NOT NULL
        );
        CREATE TABLE ingredient (
          materialId TEXT NOT NULL REFERENCES material(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          name TEXT NOT NULL,
          racCode TEXT,
          totalUseLimit INTEGER,
          PRIMARY KEY (materialId, position)
        );

        CREATE TABLE vendor (
          id TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          kind TEXT,
          url TEXT,
          note TEXT,
          json TEXT NOT NULL,
          pending BOOLEAN NOT NULL
        );

        CREATE TABLE fair (
          id TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          heldOn TEXT,
          venue TEXT,
          note TEXT,
          json TEXT NOT NULL,
          pending BOOLEAN NOT NULL
        );
        """

    static func syncState(_ db: Database) throws -> SyncState {
        guard let row = try Row.fetchOne(db, sql: "SELECT headCommit, refETag, syncedAt FROM syncState WHERE id = 1") else {
            return SyncState()
        }
        let syncedAt: Double? = row["syncedAt"]
        return SyncState(
            headCommit: row["headCommit"], refETag: row["refETag"],
            syncedAt: syncedAt.map(Date.init(timeIntervalSince1970:))
        )
    }

    /// The readable record files of the last synced commit.
    static func remoteRecords(_ db: Database) throws -> RecordSet {
        var records = RecordSet()
        let rows = try Row.fetchCursor(db, sql: "SELECT path, content FROM remoteFile WHERE problem IS NULL")
        while let row = try rows.next() {
            let path: String = row["path"]
            let content: Data = row["content"]
            if let record = try? Domain.Record.decode(path: path, bytes: Array(content)) {
                records.insert(record)
            }
        }
        return records
    }

    static func store(
        _ db: Database, removing removed: [String], adding added: [RemoteFile], problems: [String: String]
    ) throws {
        for path in removed {
            try db.execute(sql: "DELETE FROM remoteFile WHERE path = ?", arguments: [path])
        }
        for file in added {
            try db.execute(
                sql: "INSERT OR REPLACE INTO remoteFile (path, blobSHA, content, problem) VALUES (?, ?, ?, ?)",
                arguments: [file.path, file.blobSHA, Data(file.bytes), problems[file.path]]
            )
        }
    }
}
