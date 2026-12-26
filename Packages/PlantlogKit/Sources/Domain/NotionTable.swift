import Foundation

/// A page named in a relation column.
public struct NotionRelation: Codable, Hashable, Sendable {
    public var name: String
    public var pageId: String?

    public init(name: String, pageId: String? = nil) {
        self.name = name
        self.pageId = pageId
    }
}

/// One plant in the CSV that Notion exports from the 植物管理 table.
public struct NotionRow: Codable, Hashable, Sendable {
    /// The Notion page id, when the CSV has a `url` or `ID` column. Notion does
    /// not export it on its own.
    public var externalId: String?
    public var name: String
    public var isAlive: Bool?
    public var repottedOn: LocalDate?
    public var acquiredOn: LocalDate?
    public var shop: String?
    public var fair: String?
    public var price: Double?
    public var form: StartForm?
    public var sowedOn: LocalDate?
    /// The first plant in 親株. It can be a child: see `isParent(of:)`.
    public var parentName: String?
    public var parentExternalId: String?
    /// The other plants in 親株. Nil without a parent, and in rows stored by the
    /// version that read only the first; those are linked again.
    public var moreParents: [NotionRelation]?
    public var note: String?
    public var careNote: String?

    public init(name: String) {
        self.name = name
    }

    /// Everything in 親株.
    public var relatives: [NotionRelation] {
        parentName.map { [NotionRelation(name: $0, pageId: parentExternalId)] + (moreParents ?? []) } ?? []
    }

    /// Which of two plants that name each other in 親株 is the parent. Notion
    /// writes a two-way relation on both pages, so the column alone cannot
    /// tell. `X` is the parent of `X (1)`, then the one that did not start as a
    /// part of another plant, then the one acquired earlier. Nil when nothing decides.
    public func isParent(of other: NotionRow) -> Bool? {
        if other.isNumbered(after: self) { return true }
        if isNumbered(after: other) { return false }
        if startedAsPart != other.startedAsPart { return other.startedAsPart }
        guard let mine = acquiredOn, let theirs = other.acquiredOn, mine != theirs else { return nil }
        return mine < theirs
    }

    /// Whether the plant started as a piece of another one.
    public var startedAsPart: Bool {
        [StartForm.offset, .rhizome, .cutting].contains { $0 == form }
    }

    /// Whether this is `X (1)` to the other's `X`.
    private func isNumbered(after other: NotionRow) -> Bool {
        name.hasPrefix(other.name) && name.dropFirst(other.name.count).wholeMatch(of: #/ ?\(\d+\)/#) != nil
    }
}

/// The columns this version reads.
public enum NotionColumn: String, CaseIterable, Sendable {
    case name = "名前"
    case status = "状態"
    case repottedOn = "最終植替日"
    case acquiredOn = "購入日"
    case shop = "購入場所"
    case fair = "購入イベント"
    case price = "価格"
    case form = "開始時状態"
    case sowedOn = "播種日"
    case parent = "親株"
    case note = "memo"
    case careNote = "Claudeメモ"
}

public struct NotionTable: Sendable {
    public var rows: [NotionRow]
    public var columns: Set<NotionColumn>
    /// Values that could not be read; the rest of their row still is.
    public var problems: [String]

    public enum ReadError: Error, Equatable {
        case notUTF8
        case noNameColumn
    }

    public init(csv data: Data) throws(ReadError) {
        guard let text = String(data: data, encoding: .utf8) else { throw .notUTF8 }
        var lines = CSV.parse(text)
        guard !lines.isEmpty else { throw .noNameColumn }
        let header = lines.removeFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var positions: [NotionColumn: Int] = [:]
        for column in NotionColumn.allCases {
            positions[column] = header.firstIndex(of: column.rawValue)
        }
        guard positions[.name] != nil else { throw .noNameColumn }
        let idPosition = header.firstIndex { ["url", "id"].contains($0.lowercased()) }

        var rows: [NotionRow] = []
        var problems: [String] = []
        for (index, line) in lines.enumerated() {
            func value(_ position: Int?) -> String? {
                guard let position, position < line.count else { return nil }
                let text = line[position].trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            guard let name = value(positions[.name]) else {
                problems.append("\(index + 2)行目: 名前がないので飛ばします")
                continue
            }
            func read<T>(_ column: NotionColumn, _ convert: (String) -> T?) -> T? {
                guard let text = value(positions[column]) else { return nil }
                if let converted = convert(text) { return converted }
                problems.append("\(name): \(column.rawValue)の「\(text)」を読めません")
                return nil
            }
            var row = NotionRow(name: name)
            row.externalId = value(idPosition).map { NotionTable.pageId(in: $0) ?? $0 }
            row.isAlive = read(.status) { $0 == "☆" ? true : $0 == "★" ? false : nil }
            row.repottedOn = read(.repottedOn, NotionTable.date)
            row.acquiredOn = read(.acquiredOn, NotionTable.date)
            row.shop = value(positions[.shop])
            row.fair = value(positions[.fair])
            row.price = read(.price, NotionTable.number)
            row.form = value(positions[.form]).map { StartForm(title: $0) }
            row.sowedOn = read(.sowedOn, NotionTable.date)
            if let parent = value(positions[.parent]) {
                let relatives = NotionTable.relations(parent)
                (row.parentName, row.parentExternalId) = (relatives[0].name, relatives[0].pageId)
                row.moreParents = Array(relatives.dropFirst())
            }
            row.note = value(positions[.note])
            row.careNote = value(positions[.careNote])
            rows.append(row)
        }
        // Without page ids, `A, B` can be two plants or one name with a comma
        let names = Set(rows.map(\.name))
        for index in rows.indices {
            guard let text = rows[index].parentName, rows[index].parentExternalId == nil, !names.contains(text) else { continue }
            let parts = text.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count > 1, parts.allSatisfy(names.contains) else { continue }
            rows[index].parentName = parts[0]
            rows[index].moreParents = parts.dropFirst().map { NotionRelation(name: $0) }
        }
        self.rows = rows
        self.problems = problems
        columns = Set(positions.keys)
    }

    /// Notion writes a date in the format set on the column, or in its own
    /// default. Ranges give their first day, and times are dropped.
    static func date(_ text: String) -> LocalDate? {
        let start = text.components(separatedBy: "→")[0].trimmingCharacters(in: .whitespaces)
        // 2026/07/04, 2026-07-04, 2026年7月4日
        if let match = start.firstMatch(of: #/^(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})/#) {
            return LocalDate(year: Int(match.1)!, month: Int(match.2)!, day: Int(match.3)!)
        }
        // July 4, 2026
        if let match = start.firstMatch(of: #/^([A-Za-z]{3,9})\.? (\d{1,2}), (\d{4})/#) {
            let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            guard let month = months.firstIndex(of: String(match.1.lowercased().prefix(3))) else { return nil }
            return LocalDate(year: Int(match.3)!, month: month + 1, day: Int(match.2)!)
        }
        return nil
    }

    static func number(_ text: String) -> Double? {
        Double(text.filter { !"¥￥,円 ".contains($0) })
    }

    /// The 32 hexadecimal digits that end the path of a Notion page URL.
    static func pageId(in text: String) -> String? {
        let path = text.split(separator: "?", omittingEmptySubsequences: false)[0]
        if let match = path.firstMatch(of: #/([0-9a-fA-F]{32})(?:\.md)?\)?$/#) { return match.1.lowercased() }
        let compact = path.replacing("-", with: "")
        return compact.count == 32 && compact.allSatisfy(\.isHexDigit) ? compact.lowercased() : nil
    }

    /// The pages of a relation: `Name (https://www.notion.so/Name-<id>?pvs=21), Name (…)`,
    /// or only a name. The id can come right after `%20`, whose digits are not part of it.
    static func relations(_ text: String) -> [NotionRelation] {
        let pages = text.matches(of: #/(.*?) \([^()]*?([0-9a-fA-F]{32})(?![0-9a-fA-F])[^()]*\)(?:, |$)/#)
        guard !pages.isEmpty else { return [NotionRelation(name: text)] }
        return pages.map {
            NotionRelation(name: $0.1.trimmingCharacters(in: .whitespaces), pageId: $0.2.lowercased())
        }
    }
}
