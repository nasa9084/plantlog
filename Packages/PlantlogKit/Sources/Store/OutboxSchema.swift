import Domain
import Foundation
import GRDB

/// outbox.sqlite: changes not pushed yet, the push in flight, and the
/// conflict log. It is never thrown away, so it changes only by migrations.
enum OutboxSchema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE operation (
                  seq INTEGER PRIMARY KEY AUTOINCREMENT,
                  createdAt DOUBLE NOT NULL,
                  body TEXT NOT NULL
                );
                CREATE TABLE inFlightPush (
                  id INTEGER PRIMARY KEY CHECK (id = 1),
                  pushID TEXT NOT NULL,
                  throughSeq INTEGER NOT NULL,
                  conflicts TEXT NOT NULL,
                  startedAt DOUBLE NOT NULL
                );
                CREATE TABLE conflict (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  occurredAt DOUBLE NOT NULL,
                  commitOID TEXT,
                  body TEXT NOT NULL
                );
                """)
        }
        return migrator
    }

    static func text(_ value: JSONValue) -> String {
        String(decoding: CanonicalJSON.encode(value), as: UTF8.self)
    }

    static func parse(_ text: String) throws -> JSONValue {
        try JSONParser.parse(Array(text.utf8))
    }

    static func pendingChanges(_ db: Database) throws -> [PendingChange] {
        try Row.fetchAll(db, sql: "SELECT seq, createdAt, body FROM operation ORDER BY seq").map { row in
            PendingChange(
                seq: row["seq"],
                change: try Change(json: parse(row["body"])),
                createdAt: Date(timeIntervalSince1970: row["createdAt"])
            )
        }
    }

    static func inFlightPush(_ db: Database) throws -> InFlightPush? {
        guard let row = try Row.fetchOne(db, sql: "SELECT pushID, throughSeq, conflicts FROM inFlightPush WHERE id = 1")
        else { return nil }
        guard case .array(let items) = try parse(row["conflicts"]) else {
            throw RecordDecodingError(path: "conflicts", message: "expected an array")
        }
        return InFlightPush(
            pushID: row["pushID"], throughSeq: row["throughSeq"], conflicts: try items.map { try Conflict(json: $0) }
        )
    }

    static func log(_ db: Database, conflicts: [Conflict], commit: String?, at date: Date) throws {
        for conflict in conflicts {
            try db.execute(
                sql: "INSERT INTO conflict (occurredAt, commitOID, body) VALUES (?, ?, ?)",
                arguments: [date.timeIntervalSince1970, commit, text(conflict.json)]
            )
        }
    }

    static func conflictLog(_ db: Database) throws -> [ConflictEntry] {
        try Row.fetchAll(db, sql: "SELECT id, occurredAt, commitOID, body FROM conflict ORDER BY id DESC").map { row in
            ConflictEntry(
                id: row["id"],
                occurredAt: Date(timeIntervalSince1970: row["occurredAt"]),
                commit: row["commitOID"],
                conflict: try Conflict(json: parse(row["body"]))
            )
        }
    }
}
