/// One piece of work on one or more pots (`events/YYYY/MM/<id>.json`).
public struct Event: JSONObjectConvertible, Identifiable {
    public var schemaVersion: Int
    public var id: ULID
    public var type: EventType
    /// The day the work was done. Events on the same day are ordered by id.
    public var date: LocalDate
    public var plantIds: [ULID]
    /// Fertilizer and pesticide events only.
    public var applications: [Application]?
    /// Pesticide events only.
    public var targetPests: [String]?
    /// Status events only.
    public var statusChange: StatusChange?
    public var photos: [PhotoRef]?
    public var note: String?
    public var extra: [String: JSONValue] = [:]

    public init(id: ULID = .generate(), type: EventType, date: LocalDate, plantIds: [ULID],
                applications: [Application]? = nil, targetPests: [String]? = nil,
                statusChange: StatusChange? = nil, photos: [PhotoRef]? = nil, note: String? = nil) {
        schemaVersion = RecordSchema.currentVersion
        self.id = id
        self.type = type
        self.date = date
        self.plantIds = plantIds
        self.applications = applications
        self.targetPests = targetPests
        self.statusChange = statusChange
        self.photos = photos
        self.note = note
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        schemaVersion = try r.required("schemaVersion", Decode.int)
        id = try r.required("id", Decode.ulid)
        type = try r.required("type", Decode.openEnum)
        date = try r.required("date", Decode.date)
        plantIds = try r.required("plantIds", Decode.array(Decode.ulid))
        applications = try r.optional("applications", Decode.array(Decode.object))
        targetPests = try r.optional("targetPests", Decode.array(Decode.string))
        statusChange = try r.optional("statusChange", Decode.object)
        photos = try r.optional("photos", Decode.array(Decode.object))
        note = try r.optional("note", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("schemaVersion", .int(schemaVersion))
        w.set("id", .string(id.rawValue))
        w.set("type", .string(type.rawValue))
        w.set("date", .string(date.rawValue))
        w.set("plantIds", .ulids(plantIds))
        w.set("applications", applications.map { .objects($0) })
        w.set("targetPests", targetPests.map { .strings($0) })
        w.set("statusChange", statusChange?.json)
        w.set("photos", photos.map { .objects($0) })
        w.set("note", note.map { .string($0) })
        return w.json
    }
}

/// fertilize = 施肥 / pesticide = 薬剤 / repot = 植替え / status = 状態変化 /
/// observe = 観察・写真 / water = 水やり / note = メモ
public struct EventType: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let fertilize = Self(rawValue: "fertilize")
    public static let pesticide = Self(rawValue: "pesticide")
    public static let repot = Self(rawValue: "repot")
    public static let status = Self(rawValue: "status")
    public static let observe = Self(rawValue: "observe")
    public static let water = Self(rawValue: "water")
    public static let note = Self(rawValue: "note")
    public static let known: [Self] = [.fertilize, .pesticide, .repot, .status, .observe, .water, .note]
}

/// One material used in a fertilizer or pesticide event.
public struct Application: JSONObjectConvertible {
    public var materialId: ULID
    /// Dilution ratio: 1000 means 1000倍.
    public var dilution: Int?
    public var amount: Amount?
    public var method: ApplicationMethod?
    public var extra: [String: JSONValue] = [:]

    public init(materialId: ULID, dilution: Int? = nil, amount: Amount? = nil, method: ApplicationMethod? = nil) {
        self.materialId = materialId
        self.dilution = dilution
        self.amount = amount
        self.method = method
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        materialId = try r.required("materialId", Decode.ulid)
        dilution = try r.optional("dilution", Decode.int)
        amount = try r.optional("amount", Decode.object)
        method = try r.optional("method", Decode.openEnum)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("materialId", .string(materialId.rawValue))
        w.set("dilution", dilution.map { .int($0) })
        w.set("amount", amount?.json)
        w.set("method", method.map { .string($0.rawValue) })
        return w.json
    }
}

/// foliar = 葉面散布 / drench = 灌注 / soil = 株元
public struct ApplicationMethod: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let foliar = Self(rawValue: "foliar")
    public static let drench = Self(rawValue: "drench")
    public static let soil = Self(rawValue: "soil")
    public static let known: [Self] = [.foliar, .drench, .soil]
}

/// How much was used. The number keeps its literal text (1.50 stays 1.50).
public struct Amount: JSONObjectConvertible {
    public var value: JSONNumber
    public var unit: AmountUnit
    public var extra: [String: JSONValue] = [:]

    public init(value: JSONNumber, unit: AmountUnit) {
        self.value = value
        self.unit = unit
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        value = try r.required("value", Decode.number)
        unit = try r.required("unit", Decode.openEnum)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("value", .number(value))
        w.set("unit", .string(unit.rawValue))
        return w.json
    }
}

public struct AmountUnit: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let milliliter = Self(rawValue: "mL")
    public static let liter = Self(rawValue: "L")
    public static let gram = Self(rawValue: "g")
    public static let known: [Self] = [.milliliter, .liter, .gram]
}

/// The new status of the plants in a status event.
public struct StatusChange: JSONObjectConvertible {
    public var to: PlantStatus
    /// For example 根腐れ.
    public var reason: String?
    public var extra: [String: JSONValue] = [:]

    public init(to: PlantStatus, reason: String? = nil) {
        self.to = to
        self.reason = reason
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        to = try r.required("to", Decode.openEnum)
        reason = try r.optional("reason", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("to", .string(to.rawValue))
        w.set("reason", reason.map { .string($0) })
        return w.json
    }
}
