import Testing
@testable import Domain

private let plantA = RecordRef(.plant, ulid("01JT0PP4G05MPBXCF2XB0M392T"))
private let plantB = RecordRef(.plant, ulid("01KR8N8N80W0T72VDHMKJT146H"))
private let pesticideEvent = RecordRef(.event, ulid("01M38FZXRRRS1D4KHQAT16JSQK"))
private let observeEvent = RecordRef(.event, ulid("01M38G84F0C2S7RD60HXE3YQ6Y"))

struct FixtureError: Error {
    let message: String
}

/// The records of plants-data's testdata/valid, as one commit.
func fixtureRecords() throws -> RecordSet {
    var files: [String: [UInt8]] = [:]
    for path in Fixtures.jsonFiles(in: "records") {
        files[path] = try Fixtures.bytes("records/" + path)
    }
    let (records, problems) = RecordSet.load(files)
    guard problems.isEmpty, records.count == 10 else {
        throw FixtureError(message: "fixtures did not load: \(problems)")
    }
    return records
}

extension RecordSet {
    func plant(_ ref: RecordRef) -> Plant? {
        switch self[ref] {
        case .plant(let plant)?: plant
        default: nil
        }
    }

    func event(_ ref: RecordRef) -> Event? {
        switch self[ref] {
        case .event(let event)?: event
        default: nil
        }
    }
}

@Suite struct OperationTests {
    @Test func editListsChangedFields() throws {
        let original = try #require(fixtureRecords().plant(plantA))
        var edited = original
        edited.name = "モンステラ"
        edited.note = nil
        edited.acquisition?.price = Money(amount: 1200)
        edited.tags = ["アロイド", "つる性"]
        let op = Operation.edit(from: .plant(original), to: .plant(edited))
        #expect(op == .update(plantA, [
            FieldEdit(
                path: ["acquisition", "price"],
                old: .object(["amount": .int(1000), "currency": .string("JPY")]),
                new: .object(["amount": .int(1200), "currency": .string("JPY")])
            ),
            FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ")),
            FieldEdit(path: ["note"], old: .string("テスト用のサンプル"), new: nil),
            FieldEdit(path: ["tags"], old: .strings(["アロイド"]), new: .strings(["アロイド", "つる性"])),
        ]))
    }

    @Test func editOfUnchangedRecordIsNil() throws {
        let plant = try #require(fixtureRecords().plant(plantA))
        #expect(Operation.edit(from: .plant(plant), to: .plant(plant)) == nil)
    }

    @Test func fillingInAnAcquisitionAddsItsFields() {
        let bare = Plant(id: plantA.id, name: "x")
        var filled = bare
        filled.acquisition = Acquisition(date: day("2026-09-01"), method: .gift)
        #expect(Operation.edit(from: .plant(bare), to: .plant(filled)) == .update(plantA, [
            FieldEdit(path: ["acquisition", "date"], old: nil, new: .string("2026-09-01")),
            FieldEdit(path: ["acquisition", "method"], old: nil, new: .string("gift")),
        ]))
    }

    static let samples: [Operation] = [
        .create(.vendor(Vendor(id: ulid("01M3A00000000000000000VEN1"), name: "園芸店", kind: .store))),
        .update(plantA, [
            FieldEdit(path: ["name"], old: .string("a"), new: .string("b")),
            FieldEdit(path: ["acquisition", "date"], old: nil, new: .string("2026-09-01")),
            FieldEdit(path: ["futureField"], old: .null, new: nil),
        ]),
        .delete(pesticideEvent, base: .object(["id": .string(pesticideEvent.id.rawValue), "n": .number(JSONNumber(literal: "1.50")!)])),
        .attachPhotos(event: observeEvent.id, [
            PhotoRef(localId: "L1", takenAt: Timestamp(rawValue: "2026-09-25T08:00:00+09:00")!, width: 10, height: 20),
        ]),
    ]

    @Test(arguments: samples)
    func storesAsJSON(_ op: Operation) throws {
        let text = CanonicalJSON.encode(op.json)
        #expect(try Operation(json: JSONParser.parse(text)) == op)
    }

    @Test func rejectsUnknownOperations() {
        let error = #expect(throws: RecordDecodingError.self) {
            try Operation(json: JSONParser.parse(bytes(#"{"op":"rename"}"#)))
        }
        #expect(error == RecordDecodingError(path: "op", message: #"unknown operation "rename""#))
    }

    @Test func rejectsEmptyFieldPaths() {
        let json = #"{"op":"update","kind":"plant","id":"01JT0PP4G05MPBXCF2XB0M392T","edits":[{"path":[],"new":1}]}"#
        let error = #expect(throws: RecordDecodingError.self) { try Operation(json: JSONParser.parse(bytes(json))) }
        #expect(error == RecordDecodingError(path: "edits[0].path", message: "empty field path"))
    }
}

@Suite struct MergeTests {
    let commit: RecordSet

    init() throws {
        commit = try fixtureRecords()
    }

    /// The commit after someone edited plant A on the Mac.
    func commitWithMacEdit(_ change: (inout Plant) -> Void) throws -> RecordSet {
        var records = commit
        var plant = try #require(records.plant(plantA))
        change(&plant)
        records.insert(.plant(plant))
        return records
    }

    @Test func takesEditsToDifferentFieldsFromBothSides() throws {
        let remote = try commitWithMacEdit { $0.note = "Macで編集" }
        let rename = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ"))])
        let result = remote.applying([rename])
        let merged = try #require(result.records.plant(plantA))
        #expect(merged.name == "モンステラ")
        #expect(merged.note == "Macで編集")
        #expect(result.conflicts.isEmpty)
        #expect(result.fileChanges == ["plants/01JT0PP4G05MPBXCF2XB0M392T.json": .write(Record.plant(merged).encoded())])
    }

    @Test func laterPushWinsOnTheSameField() throws {
        let remote = try commitWithMacEdit { $0.name = "Macの名前" }
        let rename = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("アプリの名前"))])
        let result = remote.applying([rename])
        #expect(result.records.plant(plantA)?.name == "アプリの名前")
        #expect(result.conflicts == [
            Conflict(record: plantA, field: ["name"], lost: .string("Macの名前"), kept: .string("アプリの名前")),
        ])
    }

    @Test func sameChangeOnBothSidesIsNoConflict() throws {
        let remote = try commitWithMacEdit { $0.name = "モンステラ" }
        let rename = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ"))])
        let result = remote.applying([rename])
        #expect(result.conflicts.isEmpty)
        #expect(result.fileChanges.isEmpty)
    }

    @Test func mergesAcquisitionFieldByField() throws {
        let remote = try commitWithMacEdit { $0.acquisition?.price = Money(amount: 1500) }
        let redate = Operation.update(plantA, [
            FieldEdit(path: ["acquisition", "date"], old: .string("2025-04-29"), new: .string("2025-05-03")),
        ])
        let result = remote.applying([redate])
        let merged = try #require(result.records.plant(plantA)?.acquisition)
        #expect(merged.date == day("2025-05-03"))
        #expect(merged.price == Money(amount: 1500))
        #expect(result.conflicts.isEmpty)
    }

    @Test func clearingAnAcquisitionRemovesTheObject() throws {
        let original = try #require(commit.plant(plantA))
        var cleared = original
        cleared.acquisition = nil
        let op = try #require(Operation.edit(from: .plant(original), to: .plant(cleared)))
        let result = commit.applying([op])
        let merged = try #require(result.records[plantA])
        #expect(merged.json.value(at: ["acquisition"]) == nil)

        // A field added on the Mac in the meantime survives the clearing.
        let remote = try commitWithMacEdit { $0.acquisition?.sowedOn = day("2025-03-01") }
        let kept = try #require(remote.applying([op]).records.plant(plantA)?.acquisition)
        #expect(kept == Acquisition(sowedOn: day("2025-03-01")))
    }

    @Test func keepsFieldsAddedByANewerVersion() throws {
        var remote = commit
        guard case .object(var fields) = try #require(commit[plantA]).json else {
            Issue.record("a plant is not an object")
            return
        }
        fields["watering"] = .object(["intervalDays": .int(7)])
        remote.insert(try Record(kind: .plant, json: .object(fields)))

        let rename = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ"))])
        let merged = try #require(remote.applying([rename]).records[plantA])
        #expect(merged.json.value(at: ["watering", "intervalDays"]) == .int(7))
        #expect(merged.json.value(at: ["name"]) == .string("モンステラ"))
    }

    @Test func editOfADeletedRecordIsDropped() throws {
        var remote = commit
        remote.remove(plantA)
        let rename = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ"))])
        let result = remote.applying([rename])
        #expect(result.records[plantA] == nil)
        #expect(result.fileChanges.isEmpty)
        #expect(result.conflicts == [Conflict(record: plantA, field: ["name"], lost: .string("モンステラ"), kept: nil)])
    }

    @Test func deleteWinsOverAnEdit() throws {
        let original = try #require(commit[pesticideEvent])
        var remote = commit
        var edited = try #require(commit.event(pesticideEvent))
        edited.note = "Macで追記"
        remote.insert(.event(edited))

        let result = remote.applying([.delete(pesticideEvent, base: original.json)])
        #expect(result.records[pesticideEvent] == nil)
        #expect(result.fileChanges == ["events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json": .delete])
        #expect(result.conflicts == [Conflict(record: pesticideEvent, field: [], lost: Record.event(edited).json, kept: nil)])
    }

    @Test func replayingCommittedOperationsChangesNothing() throws {
        let original = try #require(commit[pesticideEvent])
        let newVendor = Record.vendor(Vendor(name: "園芸店"))
        let ops: [Operation] = [
            .create(newVendor),
            .update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("モンステラ"))]),
            .delete(pesticideEvent, base: original.json),
        ]
        let first = commit.applying(ops)
        #expect(first.fileChanges.count == 3)
        #expect(first.conflicts.isEmpty)

        // The push went through but its reply was lost: the operations are
        // replayed on the commit that already contains them.
        let replay = first.records.applying(ops)
        #expect(replay.fileChanges.isEmpty)
        #expect(replay.conflicts.isEmpty)
        #expect(replay.records == first.records)
    }

    @Test func createOfAnEditedRecordKeepsTheCommit() throws {
        let vendor = Vendor(name: "園芸店")
        var edited = vendor
        edited.note = "Macで追記"
        let remote = RecordSet([.vendor(edited)])
        let result = remote.applying([.create(.vendor(vendor))])
        #expect(result.fileChanges.isEmpty)
        #expect(result.records[RecordRef(.vendor, vendor.id)] == .vendor(edited))
        #expect(result.conflicts == [
            Conflict(record: RecordRef(.vendor, vendor.id), field: [], lost: vendor.json, kept: edited.json),
        ])
    }

    @Test func undoingAnEditInTheSameBatchLeavesTheFileAlone() {
        let ops: [Operation] = [
            .update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .string("x"))]),
            .update(plantA, [FieldEdit(path: ["name"], old: .string("x"), new: .string("サンプルA"))]),
        ]
        let result = commit.applying(ops)
        #expect(result.fileChanges.isEmpty)
        #expect(result.conflicts.isEmpty)
    }

    @Test func invalidMergeKeepsTheCommittedRecord() {
        let broken = Operation.update(plantA, [FieldEdit(path: ["name"], old: .string("サンプルA"), new: .int(1))])
        let result = commit.applying([broken])
        #expect(result.fileChanges.isEmpty)
        #expect(result.records == commit)
        #expect(result.conflicts == [Conflict(record: plantA, field: ["name"], lost: .int(1), kept: .string("サンプルA"))])
    }

    @Test func changingAnEventDateMovesItsFile() throws {
        let move = Operation.update(pesticideEvent, [
            FieldEdit(path: ["date"], old: .string("2026-09-24"), new: .string("2026-10-01")),
        ])
        let result = commit.applying([move])
        let moved = try #require(result.records[pesticideEvent])
        #expect(moved.path == "events/2026/10/01M38FZXRRRS1D4KHQAT16JSQK.json")
        #expect(result.fileChanges == [
            "events/2026/09/01M38FZXRRRS1D4KHQAT16JSQK.json": .delete,
            "events/2026/10/01M38FZXRRRS1D4KHQAT16JSQK.json": .write(moved.encoded()),
        ])
    }

    @Test func statusEventUpdatesThePlantInTheSameCommit() throws {
        let died = Event(
            type: .status, date: day("2026-09-25"), plantIds: [plantA.id],
            statusChange: StatusChange(to: .dead, reason: "根腐れ")
        )
        let result = commit.applying([.create(.event(died))])
        let plant = try #require(result.records.plant(plantA))
        #expect(plant.status == .dead)
        #expect(Set(result.fileChanges.keys) == [Record.event(died).path, "plants/01JT0PP4G05MPBXCF2XB0M392T.json"])
        #expect(result.conflicts.isEmpty)
    }

    @Test func backdatedStatusEventDoesNotOverrideALaterOne() throws {
        // Plant B died on 2026-08-15; a status event dated earlier leaves it dead.
        let earlier = Event(
            type: .status, date: day("2026-08-01"), plantIds: [plantB.id], statusChange: StatusChange(to: .alive)
        )
        let result = commit.applying([.create(.event(earlier))])
        #expect(result.records.plant(plantB)?.status == .dead)
        #expect(Array(result.fileChanges.keys) == [Record.event(earlier).path])
    }

    @Test func sameDayStatusEventsGoInRecordingOrder() throws {
        let revived = Event(
            type: .status, date: day("2026-08-15"), plantIds: [plantB.id], statusChange: StatusChange(to: .alive)
        )
        let created = commit.applying([.create(.event(revived))])
        #expect(created.records.plant(plantB)?.status == .alive)

        // Deleting it again brings back the status of the remaining latest event.
        let deleted = created.records.applying([.delete(RecordRef(.event, revived.id), base: Record.event(revived).json)])
        #expect(deleted.records.plant(plantB)?.status == .dead)
    }

    @Test func attachingPhotosKeepsOnesLinkedElsewhere() throws {
        let existing = try #require(commit.event(observeEvent)?.photos?.first)
        let new = PhotoRef(
            localId: "NEW-PHOTO/L0/001", takenAt: try #require(Timestamp(rawValue: "2026-09-25T09:00:00+09:00")),
            width: 4032, height: 3024
        )
        let attach = Operation.attachPhotos(event: observeEvent.id, [existing, new])
        let result = commit.applying([attach])
        #expect(result.records.event(observeEvent)?.photos == [existing, new])
        #expect(result.fileChanges.count == 1)

        let again = result.records.applying([attach])
        #expect(again.fileChanges.isEmpty)
    }

    @Test func replaysTheOutboxOnANewerCommit() throws {
        // Operations recorded on the phone against the fixture commit.
        let original = try #require(commit.plant(plantA))
        var renamed = original
        renamed.name = "モンステラ・アダンソニー"
        let watering = Event(type: .water, date: day("2026-09-25"), plantIds: [plantA.id, plantB.id])
        let outbox = [try #require(Operation.edit(from: .plant(original), to: .plant(renamed))), .create(.event(watering))]

        // Meanwhile the Mac pushed: a note on plant A and a new vendor.
        var remote = try commitWithMacEdit { $0.note = "Macで編集" }
        let vendor = Vendor(name: "新しい店")
        remote.insert(.vendor(vendor))

        let result = remote.applying(outbox)
        #expect(result.conflicts.isEmpty)
        let plant = try #require(result.records.plant(plantA))
        #expect(plant.name == "モンステラ・アダンソニー")
        #expect(plant.note == "Macで編集")
        #expect(result.records[RecordRef(.vendor, vendor.id)] != nil)
        #expect(Set(result.fileChanges.keys) == ["plants/01JT0PP4G05MPBXCF2XB0M392T.json", Record.event(watering).path])
    }
}

@Suite struct RecordSetTests {
    @Test func loadSkipsFilesItCannotRead() throws {
        var files: [String: [UInt8]] = [:]
        for path in Fixtures.jsonFiles(in: "records") {
            files[path] = try Fixtures.bytes("records/" + path)
        }
        files["README.md"] = bytes("# plants-data")
        files["schema/plant.schema.json"] = bytes("{}")
        files["plants/.gitkeep"] = []
        files["events/2026/09/.gitkeep"] = []
        files["plants/01M3B00000000000000000BAD1.json"] = bytes("{")
        files["plants/notes.txt"] = bytes("memo")
        let (records, problems) = RecordSet.load(files)
        #expect(records.count == 10)
        #expect(problems.map(\.path) == ["plants/01M3B00000000000000000BAD1.json", "plants/notes.txt"])
    }

    @Test func latestStatusEvent() throws {
        let records = try fixtureRecords()
        #expect(records.latestStatusEvent(for: plantB.id)?.id == ulid("01M02R3Z40W89VQMREG1J8V5R3"))
        #expect(records.latestStatusEvent(for: plantA.id) == nil)
    }
}
