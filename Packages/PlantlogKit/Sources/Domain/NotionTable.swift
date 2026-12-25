import Foundation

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
    public var parentName: String?
    public var parentExternalId: String?
    public var note: String?
    public var careNote: String?

    public init(name: String) {
        self.name = name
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
                (row.parentName, row.parentExternalId) = NotionTable.relation(parent)
            }
            row.note = value(positions[.note])
            row.careNote = value(positions[.careNote])
            rows.append(row)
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

    /// The first page of a relation: `Name (https://www.notion.so/Name-<id>?pvs=21)`,
    /// or only its name. The id can come right after `%20`, whose digits are not part of it.
    static func relation(_ text: String) -> (name: String, pageId: String?) {
        guard let match = text.firstMatch(of: #/^(.*?) \([^()]*?([0-9a-fA-F]{32})(?![0-9a-fA-F])[^()]*\)/#) else { return (text, nil) }
        return (String(match.1), match.2.lowercased())
    }
}
