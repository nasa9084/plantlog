import Domain
import Foundation
import GRDB

/// What an import does, or would do.
public struct ImportReport: Sendable, Equatable {
    public struct Change: Sendable, Equatable {
        public let name: String
        /// The columns that changed in Notion since the last import.
        public let columns: [String]
    }

    public var added: [String] = []
    public var updated: [Change] = []
    public var unchanged = 0
    /// Imported before but no longer in the table. They stay in the app.
    public var missing: [String] = []
    /// Values that could not be read or linked.
    public var problems: [String] = []
    /// Values that were read but contradict each other.
    public var notices: [String] = []

    public init() {}
}

extension Store {
    /// Imports the CSV that Notion exports. It can run any number of times:
    /// plants already here are found again, and only what changed in Notion
    /// since the last import is written over, so edits made in the app stay.
    /// - Parameter dryRun: report what would happen and change nothing.
    public func importNotion(csv: Data, dryRun: Bool = false) throws -> ImportReport {
        let table = try NotionTable(csv: csv)
        var report = ImportReport()
        try database.writeWithoutTransaction { db in
            try db.inTransaction {
                report = try Store.importTable(table, db)
                return dryRun ? .rollback : .commit
            }
        }
        return report
    }

    private static func importTable(_ table: NotionTable, _ db: Database) throws -> ImportReport {
        var report = ImportReport()
        report.problems = table.problems

        let known = try knownPlants(db)
        let matches = NotionMatching.match(rows: table.rows, known: known)
        var plantIds: [ULID] = []
        var needsParent: [Int] = []
        var changes: [[NotionColumn]] = Array(repeating: [], count: table.rows.count)

        for (index, row) in table.rows.enumerated() {
            guard let match = matches[index] else {
                let plant = try insert(row, db)
                plantIds.append(plant.id)
                report.added.append(row.name)
                if row.parentName != nil { needsParent.append(index) }
                try ImportSource(plantId: plant.id, row: row).insert(db)
                continue
            }
            let before = known[match]
            plantIds.append(before.plantId)
            let after = row.completed(from: before.row, columns: table.columns, keepingEmpty: !before.wasImported)
            let changed = after.changes(from: before.row)
            changes[index] = changed
            if changed.isEmpty {
                report.unchanged += 1
            } else {
                try update(before.plantId, from: before.row, to: after, changed: changed, db)
                if changed.contains(.parent) { needsParent.append(index) }
                report.updated.append(.init(name: after.name, columns: changed.map(\.rawValue)))
            }
            // What Notion has, without what only the app knows, or the next import would take that for removed
            let source = row.completed(from: before.row, columns: table.columns, keepingEmpty: false)
            try ImportSource(plantId: before.plantId, row: source).save(db)
        }

        // These decide which of two plants is the parent, so a change can turn the link around
        let deciding: Set<NotionColumn> = [.name, .form, .acquiredOn]
        for index in table.rows.indices where !deciding.isDisjoint(with: changes[index]) {
            for other in table.rows[index].relatives.flatMap({ table.indices(of: $0, from: index) }) + [index]
            where !table.rows[other].relatives.isEmpty && !needsParent.contains(other) {
                needsParent.append(other)
            }
        }

        // Parents last: they can come after their children in the table
        for index in needsParent {
            let row = table.rows[index]
            guard var plant = try Plant.fetchOne(db, key: plantIds[index]) else { continue }
            plant.parentId = nil
            for relative in row.relatives where plant.parentId == nil {
                let candidates = table.indices(of: relative, from: index)
                guard candidates.count == 1 else {
                    report.problems.append(
                        candidates.isEmpty
                            ? "\(row.name): 親株「\(relative.name)」がCSVの中に見つかりません"
                            : "\(row.name): 親株「\(relative.name)」が\(candidates.count)株あり、どれか決められません"
                    )
                    continue
                }
                let other = candidates[0]
                let isMutual = table.rows[other].relatives.contains { table.indices(of: $0, from: other).contains(index) }
                if isMutual {
                    switch table.rows[other].isParent(of: row) {
                    case true?:
                        if table.rows[other].startedAsPart, !row.startedAsPart, let form = row.form {
                            report.notices.append(
                                "\(row.name): 「\(relative.name)」の子株として取り込みます。開始時状態は「\(form.title)」で、親株の「\(table.rows[other].form?.title ?? "")」と逆かもしれません"
                            )
                        }
                    case false?: continue
                    case nil:
                        // Both rows come here; one line is enough
                        if index < other || !needsParent.contains(other) {
                            report.problems.append("\(row.name)と\(relative.name): どちらが親株か決められません")
                        }
                        continue
                    }
                }
                plant.parentId = plantIds[other]
            }
            try plant.update(db)
        }

        let matched = Set(matches.compactMap(\.self))
        report.missing = known.indices.filter { known[$0].wasImported && !matched.contains($0) }.map { known[$0].row.name }
        try deleteOrphans(db)
        return report
    }

    /// Every plant, with the Notion row it stands for. The order is the order
    /// of adding, which for imported plants is the order of the table.
    private static func knownPlants(_ db: Database) throws -> [NotionMatching.Known] {
        let sources = try Dictionary(uniqueKeysWithValues: ImportSource.fetchAll(db).map { ($0.plantId, $0.row) })
        return try Plant.fetchAll(db, sql: "SELECT * FROM plant ORDER BY rowid").map { plant in
            if let row = sources[plant.id] {
                return NotionMatching.Known(plantId: plant.id, row: row, wasImported: true)
            }
            var row = NotionRow(name: plant.name)
            row.isAlive = plant.status == .alive
            row.price = plant.price
            row.form = plant.form
            row.sowedOn = plant.sowedOn
            row.note = plant.note
            row.careNote = plant.careNote
            if let id = plant.acquisitionId, let acquisition = try Acquisition.fetchOne(db, key: id) {
                row.acquiredOn = acquisition.date
                row.shop = acquisition.shop
                row.fair = acquisition.fair
            }
            return NotionMatching.Known(plantId: plant.id, row: row, wasImported: false)
        }
    }

    private static func insert(_ row: NotionRow, _ db: Database) throws -> Plant {
        var plant = Plant(
            name: row.name, status: row.isAlive == false ? .dead : .alive, kind: PlantKind.guess(from: row.name)?.genus,
            price: row.price, form: row.form, sowedOn: row.sowedOn, note: row.note, careNote: row.careNote
        )
        let acquisition = Acquisition(date: row.acquiredOn, shop: row.shop, fair: row.fair)
        if !acquisition.isEmpty {
            try acquisition.insert(db)
            plant.acquisitionId = acquisition.id
        }
        try plant.insert(db)
        if let date = row.repottedOn { try addRepotting(of: plant.id, on: date, db) }
        return plant
    }

    private static func update(
        _ id: ULID, from old: NotionRow, to new: NotionRow, changed: [NotionColumn], _ db: Database
    ) throws {
        guard var plant = try Plant.fetchOne(db, key: id) else { return }
        for column in changed {
            switch column {
            case .name:
                if plant.kind == nil || plant.kind == PlantKind.guess(from: old.name)?.genus {
                    plant.kind = PlantKind.guess(from: new.name)?.genus
                }
                plant.name = new.name
            case .status:
                // ★ says only that the plant is gone: keep 譲った
                if new.isAlive == false, plant.status == .alive { plant.status = .dead }
                if new.isAlive == true { plant.status = .alive }
            case .repottedOn:
                // The earlier date was a repotting too, so it stays in the history
                if let date = new.repottedOn { try addRepotting(of: id, on: date, db) }
            case .price: plant.price = new.price
            case .form: plant.form = new.form
            case .sowedOn: plant.sowedOn = new.sowedOn
            case .note: plant.note = new.note
            case .careNote: plant.careNote = new.careNote
            case .acquiredOn, .shop, .fair, .parent: break
            }
        }
        if !Set(changed).isDisjoint(with: [.acquiredOn, .shop, .fair]) {
            var acquisition = try plant.acquisitionId.flatMap { try Acquisition.fetchOne(db, key: $0) } ?? Acquisition()
            let sharing = try Plant.filter(sql: "acquisitionId = ?", arguments: [acquisition.id]).fetchCount(db)
            if sharing > 1 { acquisition.id = .generate() }
            if changed.contains(.acquiredOn) { acquisition.date = new.acquiredOn }
            if changed.contains(.shop) { acquisition.shop = new.shop }
            if changed.contains(.fair) { acquisition.fair = new.fair }
            try acquisition.save(db)
            plant.acquisitionId = acquisition.id
        }
        try plant.update(db)
    }

    private static func addRepotting(of plant: ULID, on date: LocalDate, _ db: Database) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (SELECT 1 FROM event e JOIN eventPlant ep ON ep.eventId = e.id
                WHERE ep.plantId = ? AND e.type = ? AND e.date = ?)
                """,
            arguments: [plant, EventType.repot, date]
        ) ?? false
        guard !exists else { return }
        let event = Event(type: .repot, date: date)
        try event.insert(db)
        try EventPlant(eventId: event.id, plantId: plant).insert(db)
    }
}

extension NotionTable {
    /// The rows a relation of row `index` can mean.
    fileprivate func indices(of relative: NotionRelation, from index: Int) -> [Int] {
        let found = rows.indices.filter { other in
            other != index && (relative.pageId != nil && rows[other].externalId != nil
                ? rows[other].externalId == relative.pageId : rows[other].name == relative.name)
        }
        guard found.count > 1 else { return found }
        // Of several plants with the name, take those whose own relation names this row
        let mutual = found.filter { rows[$0].relatives.contains { $0.name == rows[index].name } }
        let left = mutual.isEmpty ? found : mutual
        guard left.count > 1, let date = rows[index].acquiredOn else { return left }
        // Then those that were here first
        let earlier = left.filter { other in rows[other].acquiredOn.map { $0 <= date } ?? true }
        return earlier.isEmpty ? left : earlier
    }
}

extension NotionRow {
    /// Takes the columns the CSV lacks from `old`. With `keepingEmpty`, empty
    /// values too, for a plant that was typed in the app.
    func completed(from old: NotionRow, columns: Set<NotionColumn>, keepingEmpty: Bool) -> NotionRow {
        var row = self
        func fill<Value>(_ column: NotionColumn, _ path: WritableKeyPath<NotionRow, Value?>) {
            if !columns.contains(column) || (keepingEmpty && row[keyPath: path] == nil) {
                row[keyPath: path] = old[keyPath: path]
            }
        }
        fill(.status, \.isAlive)
        fill(.repottedOn, \.repottedOn)
        fill(.acquiredOn, \.acquiredOn)
        fill(.shop, \.shop)
        fill(.fair, \.fair)
        fill(.price, \.price)
        fill(.form, \.form)
        fill(.sowedOn, \.sowedOn)
        fill(.parent, \.parentName)
        fill(.parent, \.parentExternalId)
        fill(.parent, \.moreParents)
        fill(.note, \.note)
        fill(.careNote, \.careNote)
        if row.externalId == nil { row.externalId = old.externalId }
        return row
    }

    func changes(from old: NotionRow) -> [NotionColumn] {
        NotionColumn.allCases.filter { column in
            switch column {
            case .name: name != old.name
            case .status: isAlive != old.isAlive
            case .repottedOn: repottedOn != old.repottedOn
            case .acquiredOn: acquiredOn != old.acquiredOn
            case .shop: shop != old.shop
            case .fair: fair != old.fair
            case .price: price != old.price
            case .form: form != old.form
            case .sowedOn: sowedOn != old.sowedOn
            case .parent: relatives != old.relatives || (moreParents == nil) != (old.moreParents == nil)
            case .note: note != old.note
            case .careNote: careNote != old.careNote
            }
        }
    }
}
