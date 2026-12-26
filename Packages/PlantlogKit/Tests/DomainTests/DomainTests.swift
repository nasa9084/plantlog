import Foundation
import Testing

@testable import Domain

func day(_ text: String) -> LocalDate { LocalDate(rawValue: text)! }

@Suite struct ValueTests {
    @Test func localDate() throws {
        #expect(LocalDate(rawValue: "2026-02-29") == nil)
        #expect(LocalDate(rawValue: "2028-02-29") != nil)
        #expect(day("2026-12-26") > day("2026-09-30"))
        #expect(day("2027-01-01").days(since: day("2026-12-26")) == 6)
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(LocalDate(Date(timeIntervalSince1970: 1_798_210_800), in: tokyo) == day("2026-12-26"))
        #expect(LocalDate(day("2026-12-26").date(in: tokyo), in: tokyo) == day("2026-12-26"))
    }

    @Test func ulidSortsByTime() {
        let a = ULID.generate(at: Date(timeIntervalSince1970: 1000))
        let b = ULID.generate(at: Date(timeIntervalSince1970: 2000))
        #expect(a < b)
        #expect(ULID(rawValue: a.rawValue) == a)
        #expect(ULID(rawValue: "not a ulid") == nil)
    }

    @Test(arguments: [
        ("はおるちあ", "ハオルチア 玉扇"), ("ﾊｵﾙﾁｱ", "ハオルチア"), ("AGAVE", "Agave mapisaga"), ("玉扇 ハオ", "ハオルチア 玉扇"),
        ("", "なんでも"),
    ])
    func searchMatches(query: String, text: String) {
        #expect(SearchText.matches(SearchText.normalize(text), query: query))
    }

    @Test func searchNeedsEveryWord() {
        #expect(!SearchText.matches(SearchText.normalize("ハオルチア"), query: "ハオルチア アガベ"))
    }

    @Test(arguments: [
        ("アロエ ベラ (1)", "ア|ロ|エ ベ|ラ (1)"), ("アガベ・チタノタ錦", "ア|ガ|ベ・チ|タ|ノ|タ錦"), ("ﾊﾞﾗ", "ﾊﾞ|ﾗ"),
        ("Agave 特巻き", "Agave 特巻き"), ("", ""),
    ])
    func keepsKatakanaWords(name: String, joined: String) {
        #expect(name.keepingKatakanaWords == joined.replacing("|", with: "\u{2060}"))
    }

    @Test(arguments: [
        ("モンステラ デリシオーサ ‘タウエリー’", "Monstera"), ("ヒメモンステラ", "Rhaphidophora"),
        ("フィロデンドロン セローム", "Thaumatophyllum"), ("フィロデンドロン", "Philodendron"),
        ("Aloe bloomii", "Aloe"), ("スイカぺぺ", "Peperomia"), ("黄金乙女ギボウシ", "Hosta"),
    ])
    func guessesKind(name: String, genus: String) {
        #expect(PlantKind.guess(from: name)?.genus == genus)
    }

    @Test func unknownKind() {
        #expect(PlantKind.guess(from: "知らない草") == nil)
    }
}

@Suite struct NotionTableTests {
    @Test func csvQuoting() {
        let rows = CSV.parse("\u{FEFF}a,b\r\n\"x, \"\"y\"\"\",\"1\r\n2\"\r\n\r\n,z")
        #expect(rows == [["a", "b"], ["x, \"y\"", "1\r\n2"], ["", "z"]])
    }

    @Test(arguments: [
        ("2026/07/04", "2026-07-04"), ("2026-07-04", "2026-07-04"), ("2026年7月4日", "2026-07-04"),
        ("July 4, 2026", "2026-07-04"), ("Sep 24, 2026 10:00 AM", "2026-09-24"),
        ("2026/07/04 → 2026/07/05", "2026-07-04"), ("2026/07/04 10:30 (JST)", "2026-07-04"),
    ])
    func dates(text: String, expected: String) {
        #expect(NotionTable.date(text) == day(expected))
    }

    @Test func unreadableDates() {
        #expect(NotionTable.date("04/07/2026") == nil)
        #expect(NotionTable.date("2026/13/01") == nil)
    }

    @Test func rows() throws {
        let csv = """
            名前,Claudeメモ,memo,価格,購入日,購入場所,状態,親株,開始時状態,最終植替日,知らない列
            見本の木,水は控えめ,"1540円/5個(+1)","¥1,540",2026/07/04,見本園芸,☆,,タネ,2026/09/17,x
            見本の木 (1),,,49.5,2026/07/04,見本園芸,★,見本の木 (https://www.notion.so/abc-0123456789abcdef0123456789abcdef?pvs=21),子株,きのう,
            ,,,,,,,,,,
            """
        let table = try NotionTable(csv: Data(csv.utf8))
        try #require(table.rows.count == 2)
        let first = table.rows[0]
        #expect(first.price == 1540)
        #expect(first.isAlive == true)
        #expect(first.form == .seed)
        #expect(first.repottedOn == day("2026-09-17"))
        #expect(first.careNote == "水は控えめ")
        let second = table.rows[1]
        #expect(second.price == 49.5)
        #expect(second.isAlive == false)
        #expect(second.parentName == "見本の木")
        #expect(second.parentExternalId == "0123456789abcdef0123456789abcdef")
        #expect(table.problems == ["見本の木 (1): 最終植替日の「きのう」を読めません", "4行目: 名前がないので飛ばします"])
        #expect(!table.columns.contains(.fair))
    }

    @Test func relationToAPageWithParentheses() {
        let pages = NotionTable.relations(
            "見本 (大) (%E6%A4%8D%E7%89%A9/%E8%A6%8B%E6%9C%AC%200123456789abcdef0123456789abcdef.md), 次  (https://www.notion.so/0123456789abcdef0123456789abcde1?pvs=21)"
        )
        #expect(pages == [
            NotionRelation(name: "見本 (大)", pageId: "0123456789abcdef0123456789abcdef"),
            NotionRelation(name: "次", pageId: "0123456789abcdef0123456789abcde1"),
        ])
        #expect(NotionTable.relations("見本 (大)") == [NotionRelation(name: "見本 (大)")])
    }

    @Test func otherFiles() {
        #expect(throws: NotionTable.ReadError.noNameColumn) { try NotionTable(csv: Data("a,b\n1,2".utf8)) }
        #expect(throws: NotionTable.ReadError.noNameColumn) { try NotionTable(csv: Data()) }
        #expect(throws: NotionTable.ReadError.notUTF8) { try NotionTable(csv: Data([0xFF, 0xFE, 0x00])) }
    }
}
