/// Finds which plant each row of a new export is, as Notion gives rows no id.
public enum NotionMatching {
    /// A plant the app already has.
    public struct Known: Sendable {
        public var plantId: ULID
        /// The row it was last imported from, or one made from the plant itself.
        public var row: NotionRow
        public var wasImported: Bool

        public init(plantId: ULID, row: NotionRow, wasImported: Bool) {
            self.plantId = plantId
            self.row = row
            self.wasImported = wasImported
        }
    }

    /// For each row, the index in `known` of its plant, or nil for a new plant.
    ///
    /// Seedlings from one pack can be exactly alike. Those are paired in the
    /// order of the table, after the rows that did not change at all.
    public static func match(rows: [NotionRow], known: [Known]) -> [Int?] {
        var result = [Int?](repeating: nil, count: rows.count)
        var freeRows = Array(rows.indices)
        var freeKnown = Array(known.indices)

        /// Pairs what is left by `key`. With `onlyIfUnique`, a key that several
        /// rows or several plants share pairs nothing.
        func pair<Key: Hashable>(onlyIfUnique: Bool = false, _ key: (NotionRow) -> Key?) {
            var plants: [Key: [Int]] = [:]
            for index in freeKnown {
                if let key = key(known[index].row) { plants[key, default: []].append(index) }
            }
            var candidates: [Key: [Int]] = [:]
            for index in freeRows {
                if let key = key(rows[index]) { candidates[key, default: []].append(index) }
            }
            for (key, rowIndices) in candidates {
                guard let plantIndices = plants[key] else { continue }
                if onlyIfUnique, rowIndices.count > 1 || plantIndices.count > 1 { continue }
                for (row, plant) in zip(rowIndices, plantIndices) { result[row] = plant }
            }
            let used = Set(result.compactMap(\.self))
            freeRows.removeAll { result[$0] != nil }
            freeKnown.removeAll { used.contains($0) }
        }

        pair { $0.externalId }
        // A plant known under a different page id is a different plant
        let hasIds = rows.contains { $0.externalId != nil }
        if hasIds { freeKnown.removeAll { known[$0].row.externalId != nil } }

        pair { row in
            var row = row
            row.externalId = nil
            return row
        }
        pair { Purchase($0, name: $0.name) }
        pair(onlyIfUnique: true) { $0.name }
        // Renamed in Notion: the only row left of that purchase
        pair(onlyIfUnique: true) { $0.acquiredOn == nil ? nil : Purchase($0, name: nil) }
        return result
    }

    private struct Purchase: Hashable {
        var name: String?
        var date: LocalDate?
        var shop: String?
        var price: Double?

        init(_ row: NotionRow, name: String?) {
            self.name = name
            date = row.acquiredOn
            shop = row.shop
            price = row.price
        }
    }
}
