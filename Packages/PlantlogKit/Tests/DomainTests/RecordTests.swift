import Testing
@testable import Domain

@Suite struct RecordTests {
    static let files = Fixtures.jsonFiles(in: "records")

    @Test func hasFixtures() throws {
        #expect(Self.files.count == 10)
        let kinds = try Set(Self.files.map { try Record.decode(path: $0, bytes: Fixtures.bytes("records/" + $0)).kind })
        #expect(kinds == Set(RecordKind.allCases))
    }

    /// Every file plantctl accepts is read and written back unchanged.
    @Test(arguments: files)
    func roundTripsByteForByte(_ path: String) throws {
        let original = try Fixtures.bytes("records/" + path)
        let record = try Record.decode(path: path, bytes: original)
        #expect(record.path == path)
        #expect(record.id.rawValue == String(path.split(separator: "/").last!.dropLast(5)))
        expectBytes(record.encoded(), original)
    }

    @Test func buildsPesticideEvent() throws {
        let event = Event(
            id: ulid("01M38FZXRRRS1D4KHQAT16JSQK"),
            type: .pesticide,
            date: day("2026-09-24"),
            plantIds: [ulid("01JT0PP4G05MPBXCF2XB0M392T")],
            applications: [Application(
                materialId: ulid("01KQHPV2F0Q7FC8RJ8BGNJX3HP"),
                dilution: 100,
                amount: Amount(value: JSONNumber(500), unit: .milliliter),
                method: .foliar
            )],
            targetPests: ["ハダニ"],
            note: "葉裏中心に散布"
        )
        let record = Record.event(event)
        #expect(record.path == "events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json")
        expectBytes(record.encoded(), try Fixtures.bytes("records/" + record.path))
    }

    @Test func buildsObserveEventWithPhoto() throws {
        let event = Event(
            id: ulid("01M38G84F0C2S7RD60HXE3YQ6Y"),
            type: .observe,
            date: day("2026-09-24"),
            plantIds: [ulid("01JT0PP4G05MPBXCF2XB0M392T")],
            photos: [PhotoRef(
                localId: "8E2D1B6A-3F4C-4D2E-9A71-5C0B7E9F1A23/L0/001",
                cloudId: "8E2D1B6A-3F4C-4D2E-9A71-5C0B7E9F1A23:001:AbCdEf",
                takenAt: try #require(Timestamp(rawValue: "2026-09-24T10:12:04+09:00")),
                filename: "IMG_4821.HEIC",
                width: 5712,
                height: 4284
            )],
            note: "新芽が2枚"
        )
        let record = Record.event(event)
        expectBytes(record.encoded(), try Fixtures.bytes("records/" + record.path))
    }

    @Test func buildsPlant() throws {
        let plant = Plant(
            id: ulid("01JT0PP4G05MPBXCF2XB0M392T"),
            name: "サンプルA",
            label: "P-001",
            scientificName: "Monstera adansonii",
            genus: "Monstera",
            acquisition: Acquisition(
                date: day("2025-04-29"),
                method: .purchase,
                form: .seedling,
                vendorId: ulid("01JT0K88W0EKPV9K80M65YA3B1"),
                price: Money(amount: 1000)
            ),
            tags: ["アロイド"],
            note: "テスト用のサンプル"
        )
        let record = Record.plant(plant)
        expectBytes(record.encoded(), try Fixtures.bytes("records/" + record.path))
    }

    /// Fields and enum values this version does not know are kept, so a newer
    /// app or a hand edit on the Mac never loses data through this app.
    @Test func keepsUnknownFields() throws {
        let path = "plants/01KR8N8N80W0T72VDHMKJT146H.json"
        guard case .object(var fields) = try JSONParser.parse(Fixtures.bytes("records/" + path)),
              case .object(var acquisition) = fields["acquisition"]
        else {
            Issue.record("the fixture is not a plant with an acquisition")
            return
        }
        acquisition["receipt"] = .object(["no": .string("R-1")])
        fields["acquisition"] = .object(acquisition)
        fields["watering"] = .object(["intervalDays": .number(JSONNumber(literal: "7.0")!), "memo": .null])
        fields["status"] = .string("dormant")
        let edited = CanonicalJSON.encode(.object(fields))

        guard case .plant(var plant) = try Record.decode(path: path, bytes: edited) else {
            Issue.record("not decoded as a plant")
            return
        }
        #expect(plant.status == PlantStatus(rawValue: "dormant"))
        #expect(!plant.status.isKnown)
        #expect(plant.extra.keys.sorted() == ["watering"])
        #expect(plant.acquisition?.extra.keys.sorted() == ["receipt"])
        expectBytes(Record.plant(plant).encoded(), edited)

        plant.name = "サンプルB 2"
        plant.note = "メモ"
        fields["name"] = .string("サンプルB 2")
        fields["note"] = .string("メモ")
        expectBytes(Record.plant(plant).encoded(), CanonicalJSON.encode(.object(fields)))
    }

    @Test func dropsClearedOptionalFields() throws {
        let path = "plants/01JT0PP4G05MPBXCF2XB0M392T.json"
        guard case .plant(var plant) = try Record.decode(path: path, bytes: Fixtures.bytes("records/" + path)) else {
            Issue.record("not decoded as a plant")
            return
        }
        plant.note = nil
        plant.tags = nil
        guard case .object(let fields) = plant.json else {
            Issue.record("a plant is not written as an object")
            return
        }
        #expect(fields["note"] == nil)
        #expect(fields["tags"] == nil)
        #expect(fields["name"] == .string("サンプルA"))
    }

    @Test func eventPathFollowsDate() {
        var event = Event(id: ulid("01M38FZXRRRS1D4KHQAT16JSQK"), type: .water, date: day("2026-09-24"), plantIds: [])
        #expect(Record.event(event).path == "events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json")
        event.date = day("2027-01-05")
        #expect(Record.event(event).path == "events/2027/01/01M38FZXRRRS1D4KHQAT16JSQK.json")
        event.date = day("0999-12-31")
        #expect(Record.event(event).path == "events/0999/12/01M38FZXRRRS1D4KHQAT16JSQK.json")
    }

    @Test func newRecordsUseCurrentSchemaVersion() {
        let vendor = Vendor(name: "x")
        #expect(vendor.schemaVersion == RecordSchema.currentVersion)
        #expect(Record.vendor(vendor).path == "vendors/\(vendor.id.rawValue).json")
    }

    struct FieldErrorCase: Sendable, CustomTestStringConvertible {
        let json: String
        let path: String
        let message: String
        var testDescription: String { path.isEmpty ? "(root)" : path }
    }

    static let plantPrefix = #"{"id":"01JT0PP4G05MPBXCF2XB0M392T","schemaVersion":1,"status":"alive""#

    @Test(arguments: [
        FieldErrorCase(json: "[]", path: "", message: "expected an object"),
        FieldErrorCase(json: plantPrefix + "}", path: "name", message: "missing required field"),
        FieldErrorCase(json: plantPrefix + #","name":1}"#, path: "name", message: "expected a string"),
        FieldErrorCase(json: plantPrefix + #","name":null}"#, path: "name", message: "expected a string"),
        FieldErrorCase(
            json: #"{"id":"01JT0PP4G05MPBXCF2XB0M392T","schemaVersion":1.5,"status":"alive","name":"x"}"#,
            path: "schemaVersion", message: "expected an integer"
        ),
        FieldErrorCase(
            json: #"{"id":"01jt0pp4g05mpbxcf2xb0m392t","schemaVersion":1,"status":"alive","name":"x"}"#,
            path: "id", message: "expected a ULID"
        ),
        FieldErrorCase(
            json: plantPrefix + #","name":"x","acquisition":{"price":{"amount":"1000","currency":"JPY"}}}"#,
            path: "acquisition.price.amount", message: "expected a number"
        ),
        FieldErrorCase(
            json: plantPrefix + #","name":"x","acquisition":{"date":"2025-02-29"}}"#,
            path: "acquisition.date", message: "expected a date (YYYY-MM-DD)"
        ),
        FieldErrorCase(json: plantPrefix + #","name":"x","tags":["a",2]}"#, path: "tags[1]", message: "expected a string"),
        FieldErrorCase(json: plantPrefix + #","name":"x","tags":"a"}"#, path: "tags", message: "expected an array"),
        FieldErrorCase(
            json: plantPrefix + #","name":"x","coverPhoto":{"localId":"a","takenAt":"2026-09-24 10:12:04","width":1,"height":1}}"#,
            path: "coverPhoto.takenAt", message: "expected an RFC 3339 date-time"
        ),
        FieldErrorCase(
            json: plantPrefix + #","name":"x","coverPhoto":{"localId":"a","takenAt":"2026-09-24T10:12:04Z","width":1}}"#,
            path: "coverPhoto.height", message: "missing required field"
        ),
    ])
    func reportsWhereAFieldIsWrong(_ c: FieldErrorCase) {
        let error = #expect(throws: RecordFileError.self) {
            try Record.decode(path: "plants/01JT0PP4G05MPBXCF2XB0M392T.json", bytes: bytes(c.json))
        }
        #expect(error?.reason == .invalidField(RecordDecodingError(path: c.path, message: c.message)))
    }

    @Test func reportsPathsInsideArraysOfObjects() {
        let json = #"{"date":"2026-09-24","id":"01M38G84F0C2S7RD60HXE3YQ6Y","plantIds":[],"schemaVersion":1,"type":"observe","#
            + #""photos":[{"localId":"a","takenAt":"2026-09-24T10:12:04Z","width":1,"height":1},{"localId":"b","takenAt":"x","width":1,"height":1}]}"#
        let error = #expect(throws: RecordFileError.self) {
            try Record.decode(path: "events/2026/09/01M38G84F0C2S7RD60HXE3YQ6Y.json", bytes: bytes(json))
        }
        #expect(error?.reason == .invalidField(RecordDecodingError(
            path: "photos[1].takenAt", message: "expected an RFC 3339 date-time"
        )))
    }

    @Test func rejectsRecordUnderAnotherId() throws {
        let bytes = try Fixtures.bytes("records/plants/01JT0PP4G05MPBXCF2XB0M392T.json")
        let error = #expect(throws: RecordFileError.self) {
            try Record.decode(path: "plants/01KR8N8N80W0T72VDHMKJT146H.json", bytes: bytes)
        }
        #expect(error?.reason == .pathMismatch(expected: "plants/01JT0PP4G05MPBXCF2XB0M392T.json"))
    }

    @Test func rejectsEventInAnotherMonth() throws {
        let bytes = try Fixtures.bytes("records/events/2026/08/01M02R3Z40W89VQMREG1J8V5R3.json")
        let error = #expect(throws: RecordFileError.self) {
            try Record.decode(path: "events/2026/09/01M02R3Z40W89VQMREG1J8V5R3.json", bytes: bytes)
        }
        #expect(error?.reason == .pathMismatch(expected: "events/2026/08/01M02R3Z40W89VQMREG1J8V5R3.json"))
    }

    @Test func rejectsPathsOutsideTheLayout() {
        let error = #expect(throws: RecordFileError.self) { try Record.decode(path: "README.md", bytes: bytes("{}")) }
        #expect(error?.reason == .unexpectedPath)
    }

    @Test func rejectsBrokenJSON() {
        let error = #expect(throws: RecordFileError.self) {
            try Record.decode(path: "plants/01JT0PP4G05MPBXCF2XB0M392T.json", bytes: bytes("{"))
        }
        guard case .invalidJSON(let parseError) = error?.reason else {
            Issue.record("expected invalidJSON, got \(String(describing: error))")
            return
        }
        #expect(parseError.offset == 1)
    }
}

@Suite struct RecordPathTests {
    @Test(arguments: [
        ("plants/01JT0PP4G05MPBXCF2XB0M392T.json", RecordKind.plant),
        ("materials/01KQHPHXG0V8C9XA0E5SS6X5RQ.json", .material),
        ("vendors/01JT0K88W0EKPV9K80M65YA3B1.json", .vendor),
        ("fairs/01KR7JY1004E25EGRQVPZJV1JN.json", .fair),
        ("events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json", .event),
    ] as [(String, RecordKind)])
    func parsesRecordPaths(_ path: String, _ kind: RecordKind) throws {
        let parsed = try #require(RecordPath(path))
        #expect(parsed.kind == kind)
        #expect(parsed.id.rawValue + ".json" == path.split(separator: "/").last.map(String.init))
    }

    @Test(arguments: [
        "README.md",
        "schema/plant.schema.json",
        "plants/.gitkeep",
        "plants/P-001.json",
        "plants/01jt0pp4g05mpbxcf2xb0m392t.json",
        "plants/01JT0PP4G05MPBXCF2XB0M392T.JSON",
        "plants/sub/01JT0PP4G05MPBXCF2XB0M392T.json",
        "/plants/01JT0PP4G05MPBXCF2XB0M392T.json",
        "plant/01JT0PP4G05MPBXCF2XB0M392T.json",
        "events/01M38FZXRRRS1D4KHQAT16JSQK.json",
        "events/26/09/01M38FZXRRRS1D4KHQAT16JSQK.json",
        "events/2026/9/01M38FZXRRRS1D4KHQAT16JSQK.json",
        "events/2026/09/10/01M38FZXRRRS1D4KHQAT16JSQK.json",
        "plants/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json",
    ])
    func ignoresOtherPaths(_ path: String) {
        #expect(RecordPath(path) == nil)
    }
}
