import Domain
import Foundation
import GRDB

/// Queries on the query tables. Each takes a `Database`, so screens can run
/// them once with `store.read` or keep them live with a GRDB ValueObservation.
/// They all show the records as they will be once the outbox is pushed.
public enum Queries {
    /// Plants for the list, by label and then name.
    /// - Parameters:
    ///   - status: only plants with this status.
    ///   - search: text found in the label, name, scientific name, genus,
    ///     note or a tag.
    public static func plantSummaries(
        _ db: Database, status: PlantStatus? = nil, search: String? = nil
    ) throws -> [PlantSummary] {
        var conditions: [String] = []
        var arguments = StatementArguments()
        if let status {
            conditions.append("p.status = ?")
            arguments += [status.rawValue]
        }
        if let search = search?.trimmingCharacters(in: .whitespaces), !search.isEmpty {
            let pattern = "%" + escapeLike(search) + "%"
            conditions.append("""
                (p.label LIKE ? ESCAPE '\\' OR p.name LIKE ? ESCAPE '\\' OR p.scientificName LIKE ? ESCAPE '\\'
                 OR p.genus LIKE ? ESCAPE '\\' OR p.note LIKE ? ESCAPE '\\'
                 OR EXISTS (SELECT 1 FROM plantTag t WHERE t.plantId = p.id AND t.tag LIKE ? ESCAPE '\\'))
                """)
            arguments += StatementArguments(Array(repeating: pattern, count: 6))
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql = """
            SELECT p.id, p.label, p.name, p.genus, p.status, p.pending,
              (SELECT MAX(e.date) FROM eventPlant ep JOIN event e ON e.id = ep.eventId WHERE ep.plantId = p.id)
                AS lastEventOn
            FROM plant p
            \(whereClause)
            ORDER BY p.label IS NULL, p.label, p.name, p.id
            """
        return try Row.fetchAll(db, sql: sql, arguments: arguments).compactMap { row in
            guard let id = ULID(rawValue: row["id"]) else { return nil }
            let lastEventOn: String? = row["lastEventOn"]
            return PlantSummary(
                id: id, label: row["label"], name: row["name"], genus: row["genus"],
                status: PlantStatus(rawValue: row["status"]), lastEventOn: lastEventOn.flatMap { LocalDate(rawValue: $0) },
                hasPendingChanges: row["pending"]
            )
        }
    }

    public static func plant(_ db: Database, id: ULID) throws -> Plant? {
        try String.fetchOne(db, sql: "SELECT json FROM plant WHERE id = ?", arguments: [id.rawValue]).map(decode)
    }

    public static func event(_ db: Database, id: ULID) throws -> Event? {
        try String.fetchOne(db, sql: "SELECT json FROM event WHERE id = ?", arguments: [id.rawValue]).map(decode)
    }

    /// A plant's events, newest first. Events on the same day come in the
    /// order they were recorded, latest first.
    public static func events(_ db: Database, plant: ULID) throws -> [Event] {
        try String.fetchAll(
            db,
            sql: """
                SELECT e.json FROM event e JOIN eventPlant ep ON ep.eventId = e.id
                WHERE ep.plantId = ? ORDER BY e.date DESC, e.id DESC
                """,
            arguments: [plant.rawValue]
        ).map(decode)
    }

    public static func materials(_ db: Database, kind: MaterialKind? = nil) throws -> [Material] {
        if let kind {
            return try String.fetchAll(
                db, sql: "SELECT json FROM material WHERE kind = ? ORDER BY name, id", arguments: [kind.rawValue]
            ).map(decode)
        }
        return try String.fetchAll(db, sql: "SELECT json FROM material ORDER BY kind, name, id").map(decode)
    }

    public static func vendors(_ db: Database) throws -> [Vendor] {
        try String.fetchAll(db, sql: "SELECT json FROM vendor ORDER BY name, id").map(decode)
    }

    public static func fairs(_ db: Database) throws -> [Fair] {
        try String.fetchAll(db, sql: "SELECT json FROM fair ORDER BY heldOn DESC, name, id").map(decode)
    }

    /// How often each material was used on a plant between two dates
    /// (inclusive), counting an event once however it lists the material.
    public static func materialUses(
        _ db: Database, plant: ULID, from start: LocalDate, through end: LocalDate
    ) throws -> [MaterialUse] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT a.materialId, m.name, m.kind, COUNT(DISTINCT e.id) AS uses, MAX(e.date) AS lastUsedOn
                FROM application a
                JOIN event e ON e.id = a.eventId
                JOIN eventPlant ep ON ep.eventId = e.id
                LEFT JOIN material m ON m.id = a.materialId
                WHERE ep.plantId = ? AND e.date BETWEEN ? AND ?
                GROUP BY a.materialId
                ORDER BY uses DESC, lastUsedOn DESC
                """,
            arguments: [plant.rawValue, start.rawValue, end.rawValue]
        )
        return rows.compactMap { row in
            guard let id = ULID(rawValue: row["materialId"]), let last = LocalDate(rawValue: row["lastUsedOn"])
            else { return nil }
            let kind: String? = row["kind"]
            return MaterialUse(
                materialId: id, name: row["name"], kind: kind.map { MaterialKind(rawValue: $0) }, uses: row["uses"], lastUsedOn: last
            )
        }
    }

    /// How often each active ingredient reached a plant between two dates
    /// (inclusive), for rotating pesticides by mode of action.
    public static func ingredientUses(
        _ db: Database, plant: ULID, from start: LocalDate, through end: LocalDate
    ) throws -> [IngredientUse] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT i.name, MAX(i.racCode) AS racCode, MIN(i.totalUseLimit) AS totalUseLimit,
                  COUNT(DISTINCT e.id) AS uses, MAX(e.date) AS lastUsedOn
                FROM application a
                JOIN ingredient i ON i.materialId = a.materialId
                JOIN event e ON e.id = a.eventId
                JOIN eventPlant ep ON ep.eventId = e.id
                WHERE ep.plantId = ? AND e.date BETWEEN ? AND ?
                GROUP BY i.name
                ORDER BY uses DESC, i.name
                """,
            arguments: [plant.rawValue, start.rawValue, end.rawValue]
        )
        return rows.compactMap { row in
            guard let last = LocalDate(rawValue: row["lastUsedOn"]) else { return nil }
            return IngredientUse(
                name: row["name"], racCode: row["racCode"], totalUseLimit: row["totalUseLimit"], uses: row["uses"],
                lastUsedOn: last
            )
        }
    }

    private static func decode<T: JSONObjectConvertible>(_ text: String) throws -> T {
        try T(json: JSONParser.parse(Array(text.utf8)))
    }

    private static func escapeLike(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if character == "%" || character == "_" || character == "\\" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }
}

/// One row of the plant list.
public struct PlantSummary: Sendable, Equatable, Identifiable {
    public let id: ULID
    public let label: String?
    public let name: String
    public let genus: String?
    public let status: PlantStatus
    /// The date of the plant's latest event of any type.
    public let lastEventOn: LocalDate?
    /// The plant has changes that are not on GitHub yet.
    public let hasPendingChanges: Bool
}

public struct MaterialUse: Sendable, Equatable {
    public let materialId: ULID
    /// Nil when the material record is missing.
    public let name: String?
    public let kind: MaterialKind?
    public let uses: Int
    public let lastUsedOn: LocalDate
}

public struct IngredientUse: Sendable, Equatable {
    public let name: String
    public let racCode: String?
    /// The label limit on uses per year, when any product states one.
    public let totalUseLimit: Int?
    public let uses: Int
    public let lastUsedOn: LocalDate
}
