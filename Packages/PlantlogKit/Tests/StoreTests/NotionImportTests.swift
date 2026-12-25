import Domain
import Foundation
import Testing

@testable import Store

@Suite struct NotionImportTests {
    static let header = "名前,状態,購入日,購入場所,価格,最終植替日,親株,memo"
    let store: Store

    init() throws { store = try Store.inMemory() }

    @discardableResult
    private func load(_ lines: String..., header: String = header, dryRun: Bool = false) throws -> ImportReport {
        try store.importNotion(csv: Data(([header] + lines).joined(separator: "\n").utf8), dryRun: dryRun)
    }

    private func plant(_ name: String) throws -> PlantDetail {
        let id = try #require(try store.summaries().first { $0.name == name }?.id)
        return try #require(try store.detail(id))
    }

    @Test func firstImport() throws {
        let report = try load(
            "アガベ 見本,☆,2026/07/04,見本園芸,49.5,2026/09/17,,おまけ", "子,★,,,,,アガベ 見本 (x-0123456789abcdef0123456789abcdef),"
        )
        #expect(report.added == ["アガベ 見本", "子"])
        let agave = try plant("アガベ 見本")
        #expect(agave.plant.kind == "Agave")
        #expect(agave.plant.price == 49.5)
        #expect(agave.acquisition?.shop == "見本園芸")
        #expect(agave.lastRepottedOn == day("2026-09-17"))
        #expect(agave.children.map(\.name) == ["子"])
        #expect(try plant("子").plant.status == .dead)
    }

    @Test func importingAgainChangesNothing() throws {
        let lines = ("A,☆,2026/07/04,店,100,2026/09/17,,", "A,☆,2026/07/04,店,100,2026/09/17,,", "B,★,,,,,A,")
        try load(lines.0, lines.1, lines.2)
        let before = try store.backup()
        let report = try load(lines.0, lines.1, lines.2)
        #expect(report.unchanged == 3)
        #expect(report.added.isEmpty && report.updated.isEmpty && report.missing.isEmpty)
        #expect(try store.backup() == before)
    }

    @Test func dryRunChangesNothing() throws {
        #expect(try load("A,☆,,,,,,", dryRun: true).added == ["A"])
        #expect(try store.summaries().isEmpty)
    }

    @Test func onlyWhatChangedInNotionIsWritten() throws {
        try load("A,☆,2026/07/04,店,100,2026/09/17,,メモ")
        var edited = try plant("A").plant
        edited.note = "アプリで直した"
        edited.cultivar = "錦"
        try store.updatePlant(edited, acquisition: try plant("A").acquisition)

        let report = try load("A,☆,2026/07/04,店,120,2026/12/01,,メモ")
        #expect(report.updated == [.init(name: "A", columns: ["最終植替日", "価格"])])
        let after = try plant("A")
        #expect(after.plant.note == "アプリで直した")
        #expect(after.plant.cultivar == "錦")
        #expect(after.plant.price == 120)
        // The earlier repotting stays in the history
        #expect(after.events.map(\.event.date) == [day("2026-12-01"), day("2026-09-17")])
    }

    @Test func aRepottingRecordedInTheAppIsNotDoubled() throws {
        try load("A,☆,,,,,,")
        let id = try plant("A").plant.id
        try store.save(EventDraft(event: Event(type: .repot, date: day("2026-12-01")), plantIds: [id]))
        try load("A,☆,,,,2026/12/01,,")
        #expect(try plant("A").events.count == 1)
    }

    /// Seedlings from one pack have equal rows; one of them dies.
    @Test func plantsThatLookTheSame() throws {
        let row = "苗,☆,2026/07/04,店,100,,,"
        try load(row, row, row)
        let ids = try store.backup().plants.map(\.id)
        // The app knows more about the first one
        try store.setPlace(.outdoor, plant: ids[0])
        let report = try load(row, "苗,★,2026/07/04,店,100,,,", row)
        #expect(report.added.isEmpty && report.missing.isEmpty)
        #expect(report.updated.map(\.columns) == [["状態"]])
        #expect(try store.backup().plants.map(\.status).filter { $0 == .dead }.count == 1)
        #expect(try store.backup().plants[0].status == .alive)
    }

    @Test func renamedOrCorrectedRowsAreFound() throws {
        try load("旧名,☆,2026/07/04,店,100,,,", "B,☆,,,,,,", "C,☆,2026/01/01,,,,,")
        let ids = try store.backup().plants.map(\.id)
        let report = try load("新名,☆,2026/07/04,店,100,,,", "B,☆,2025/01/01,店,5,,,", "D,☆,2026/02/02,,,,,")
        #expect(report.updated.map(\.name) == ["新名", "B"])
        #expect(report.added == ["D"])
        #expect(report.missing == ["C"])
        #expect(try store.backup().plants.map(\.name) == ["新名", "B", "C", "D"])
        #expect(try store.backup().plants.prefix(3).map(\.id) == ids)
    }

    @Test func plantsTypedInTheAppAreNotDoubled() throws {
        try store.addPlants(Plant(name: "A", note: "先に書いた"), acquisition: Acquisition(shop: "店"))
        let report = try load("A,☆,2026/07/04,店,100,,,")
        #expect(report.updated == [.init(name: "A", columns: ["購入日", "価格"])])
        #expect(try plant("A").plant.note == "先に書いた")
        #expect(try load("A,☆,2026/07/04,店,100,,,").unchanged == 1)
    }

    @Test func columnsMissingFromTheFileKeepTheirValues() throws {
        try load("A,☆,2026/07/04,店,100,,,メモ")
        #expect(try load("A", header: "名前").unchanged == 1)
        #expect(try plant("A").plant.note == "メモ")
        // And they are still known at the next full import
        #expect(try load("A,☆,2026/07/04,店,100,,,メモ").unchanged == 1)
    }

    @Test func aTransferredPlantStaysTransferred() throws {
        try load("A,☆,,,,,,")
        let id = try plant("A").plant.id
        try store.save(EventDraft(event: Event(type: .transferred, date: day("2026-12-01")), plantIds: [id]))
        try load("A,★,,,,,,")
        #expect(try plant("A").plant.status == .transferred)
    }

    @Test func pageIdsDecideWhenThereAreAny() throws {
        let one = "https://app.notion.com/p/0123456789abcdef0123456789abcde1"
        let two = "https://app.notion.com/p/0123456789abcdef0123456789abcde2"
        try load("A,\(one)", "A,\(two)", header: "名前,url")
        let ids = try store.backup().plants.map(\.id)
        try load("B,\(two)", "A,\(one)", header: "名前,url")
        #expect(try store.backup().plants.map(\.id) == ids)
        #expect(try store.backup().plants.map(\.name) == ["A", "B"])
    }

    @Test func ambiguousParentsAreReported() throws {
        let report = try load("A,☆,,,,,,", "A,☆,,,,,,", "子,☆,,,,,A,", "孫,☆,,,,,いない,")
        #expect(report.problems == ["子: 親株「A」が2株あり、どれか決められません", "孫: 親株「いない」が見つかりません"])
    }
}
