import Foundation
import Testing
@testable import Domain

@Suite struct ULIDTests {
    /// 2026-09-24T10:20:31.123+09:00
    static let moment = Date(timeIntervalSince1970: 1_790_212_831.123)

    @Test func startsWithTheTime() {
        var rng = SeededGenerator(state: 1)
        let id = ULID.generate(at: Self.moment, using: &rng)
        #expect(id.rawValue.hasPrefix("01M38FZXWK"))
        #expect(id.rawValue.count == 26)
        #expect(ULID(rawValue: id.rawValue) == id)
    }

    @Test func timestampRoundTrips() {
        let id = ULID.generate(at: Self.moment)
        #expect(abs(id.timestamp.timeIntervalSince(Self.moment)) < 0.001)
        let again = ULID.generate(at: id.timestamp)
        #expect(again.rawValue.prefix(10) == id.rawValue.prefix(10))
    }

    @Test func usesAllEightyRandomBits() {
        var ones = ConstantGenerator(value: .max)
        #expect(ULID.generate(at: Self.moment, using: &ones).rawValue.suffix(16) == "ZZZZZZZZZZZZZZZZ")
        var zeros = ConstantGenerator(value: 0)
        #expect(ULID.generate(at: Self.moment, using: &zeros).rawValue.suffix(16) == "0000000000000000")
    }

    @Test func isDeterministicForAGenerator() {
        var a = SeededGenerator(state: 42)
        var b = SeededGenerator(state: 42)
        let first = ULID.generate(at: Self.moment, using: &a)
        let same = ULID.generate(at: Self.moment, using: &b)
        let next = ULID.generate(at: Self.moment, using: &a)
        #expect(first == same)
        #expect(first != next)
    }

    @Test func sortsByTime() {
        var rng = SeededGenerator(state: 7)
        let ids = (0 ..< 50).map { ULID.generate(at: Self.moment.addingTimeInterval(Double($0) * 0.997), using: &rng) }
        #expect(ids.sorted() == ids)
        #expect(ids.map(\.rawValue).sorted() == ids.map(\.rawValue))
    }

    @Test(arguments: ["01JT0PP4G05MPBXCF2XB0M392T", "00000000000000000000000000", "7ZZZZZZZZZZZZZZZZZZZZZZZZZ"])
    func acceptsCanonicalText(_ text: String) {
        #expect(ULID(rawValue: text)?.rawValue == text)
    }

    @Test(arguments: [
        "",
        "01JT0PP4G05MPBXCF2XB0M392",
        "01JT0PP4G05MPBXCF2XB0M392TX",
        "01jt0pp4g05mpbxcf2xb0m392t",
        "81JT0PP4G05MPBXCF2XB0M392T",
        "01JT0PP4G05MPBXCF2XB0M392I",
        "01JT0PP4G05MPBXCF2XB0M392L",
        "01JT0PP4G05MPBXCF2XB0M392O",
        "01JT0PP4G05MPBXCF2XB0M392U",
        "01JT0PP4G05MPBXCF2XB0M392-",
    ])
    func rejectsOtherText(_ text: String) {
        #expect(ULID(rawValue: text) == nil)
    }
}

@Suite struct LocalDateTests {
    @Test(arguments: ["2026-09-24", "2024-02-29", "2000-02-29", "0001-01-01", "9999-12-31"])
    func parses(_ text: String) {
        #expect(LocalDate(rawValue: text)?.rawValue == text)
    }

    @Test(arguments: [
        "2026-02-29", "1900-02-29", "2026-13-01", "2026-00-10", "2026-04-31", "2026-01-00", "0000-01-01",
        "2026-1-01", "2026-01-1", "2026/01/01", "20260101", "2026-01-01T00:00:00Z", " 2026-01-01",
        "２０２６-01-01", "+026-01-01", "-026-01-01",
    ])
    func rejects(_ text: String) {
        #expect(LocalDate(rawValue: text) == nil)
    }

    @Test func takesTheDayInTheGivenTimeZone() throws {
        let instant = Date(timeIntervalSince1970: 1_790_263_800) // 2026-09-24T15:30:00Z
        #expect(LocalDate(instant, in: try #require(TimeZone(identifier: "Asia/Tokyo"))) == day("2026-09-25"))
        #expect(LocalDate(instant, in: try #require(TimeZone(identifier: "UTC"))) == day("2026-09-24"))
    }

    @Test func orders() {
        #expect(day("2026-09-24") < day("2026-09-25"))
        #expect(day("2025-12-31") < day("2026-01-01"))
        #expect(day("2026-01-31") < day("2026-02-01"))
    }

    @Test func padsFields() {
        #expect(LocalDate(year: 5, month: 1, day: 2)?.rawValue == "0005-01-02")
    }
}

@Suite struct TimestampTests {
    static let instant = Date(timeIntervalSince1970: 1_790_212_324) // 2026-09-24T01:12:04Z

    @Test(arguments: [
        "2026-09-24T10:12:04+09:00",
        "2026-09-24T01:12:04Z",
        "2026-09-24t01:12:04z",
        "2026-09-23T22:42:04-02:30",
        "2026-09-24T01:12:04.000Z",
    ])
    func keepsTextAndReadsTheInstant(_ text: String) throws {
        let t = try #require(Timestamp(rawValue: text))
        #expect(t.rawValue == text)
        #expect(t.date == Self.instant)
    }

    @Test func readsFractions() throws {
        let t = try #require(Timestamp(rawValue: "2026-09-24T10:12:04.5+09:00"))
        #expect(t.date == Self.instant.addingTimeInterval(0.5))
    }

    @Test(arguments: [
        "",
        "2026-09-24",
        "2026-09-24T10:12:04",
        "2026-09-24T10:12:4Z",
        "2026-09-24 10:12:04+09:00",
        "2026-09-24T10:12:04+0900",
        "2026-09-24T10:12:04+09",
        "2026-09-24T10:12:04+24:00",
        "2026-09-24T24:00:00Z",
        "2026-09-24T10:60:00Z",
        "2026-09-24T10:12:60Z",
        "2026-02-30T00:00:00Z",
        "2026-09-24T10:12:04.Z",
        "2026-09-24T10:12:04Zx",
    ])
    func rejects(_ text: String) {
        #expect(Timestamp(rawValue: text) == nil)
    }

    @Test(arguments: [
        ("Asia/Tokyo", "2026-09-24T10:12:04+09:00"),
        ("UTC", "2026-09-24T01:12:04Z"),
        ("America/St_Johns", "2026-09-23T22:42:04-02:30"),
        ("Asia/Kolkata", "2026-09-24T06:42:04+05:30"),
    ])
    func formatsWithTheOffset(_ zone: String, _ expected: String) throws {
        let t = Timestamp(Self.instant.addingTimeInterval(0.789), in: try #require(TimeZone(identifier: zone)))
        #expect(t.rawValue == expected)
        #expect(t.date == Self.instant)
    }
}
