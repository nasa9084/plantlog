/// One pot (`plants/<id>.json`).
public struct Plant: JSONObjectConvertible, Identifiable {
    public var schemaVersion: Int
    public var id: ULID
    /// Short number for the pot tag and QR code, e.g. P-042.
    public var label: String?
    public var name: String
    public var scientificName: String?
    public var genus: String?
    public var acquisition: Acquisition?
    /// The plant this one was divided or cut from.
    public var parentId: ULID?
    /// A copy of the latest status event, updated in the same commit.
    public var status: PlantStatus
    public var tags: [String]?
    public var note: String?
    /// Shown in lists; when nil the newest photo is used.
    public var coverPhoto: PhotoRef?
    public var extra: [String: JSONValue] = [:]

    public init(id: ULID = .generate(), name: String, status: PlantStatus = .alive, label: String? = nil,
                scientificName: String? = nil, genus: String? = nil, acquisition: Acquisition? = nil,
                parentId: ULID? = nil, tags: [String]? = nil, note: String? = nil, coverPhoto: PhotoRef? = nil) {
        schemaVersion = RecordSchema.currentVersion
        self.id = id
        self.label = label
        self.name = name
        self.scientificName = scientificName
        self.genus = genus
        self.acquisition = acquisition
        self.parentId = parentId
        self.status = status
        self.tags = tags
        self.note = note
        self.coverPhoto = coverPhoto
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        schemaVersion = try r.required("schemaVersion", Decode.int)
        id = try r.required("id", Decode.ulid)
        label = try r.optional("label", Decode.string)
        name = try r.required("name", Decode.string)
        scientificName = try r.optional("scientificName", Decode.string)
        genus = try r.optional("genus", Decode.string)
        acquisition = try r.optional("acquisition", Decode.object)
        parentId = try r.optional("parentId", Decode.ulid)
        status = try r.required("status", Decode.openEnum)
        tags = try r.optional("tags", Decode.array(Decode.string))
        note = try r.optional("note", Decode.string)
        coverPhoto = try r.optional("coverPhoto", Decode.object)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("schemaVersion", .int(schemaVersion))
        w.set("id", .string(id.rawValue))
        w.set("label", label.map { .string($0) })
        w.set("name", .string(name))
        w.set("scientificName", scientificName.map { .string($0) })
        w.set("genus", genus.map { .string($0) })
        w.set("acquisition", acquisition?.json)
        w.set("parentId", parentId.map { .string($0.rawValue) })
        w.set("status", .string(status.rawValue))
        w.set("tags", tags.map { .strings($0) })
        w.set("note", note.map { .string($0) })
        w.set("coverPhoto", coverPhoto?.json)
        return w.json
    }
}

/// purchase = 購入 / gift = 譲受 / propagation = 株分け・挿し木など
public struct AcquisitionMethod: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let purchase = Self(rawValue: "purchase")
    public static let gift = Self(rawValue: "gift")
    public static let propagation = Self(rawValue: "propagation")
    public static let known: [Self] = [.purchase, .gift, .propagation]
}

/// The form the plant came in (Notion の「開始時状態」).
public struct AcquisitionForm: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let seedling = Self(rawValue: "seedling") // 苗
    public static let bareRoot = Self(rawValue: "bare_root") // 抜き苗
    public static let seed = Self(rawValue: "seed") // タネ
    public static let bulb = Self(rawValue: "bulb") // 球根
    public static let offset = Self(rawValue: "offset") // 子株
    public static let rhizome = Self(rawValue: "rhizome") // 根茎
    public static let cutting = Self(rawValue: "cutting") // 茎（挿し穂）
    public static let known: [Self] = [.seedling, .bareRoot, .seed, .bulb, .offset, .rhizome, .cutting]
}

/// How and where a plant was obtained.
public struct Acquisition: JSONObjectConvertible {
    public var date: LocalDate?
    public var method: AcquisitionMethod?
    public var form: AcquisitionForm?
    public var vendorId: ULID?
    public var fairId: ULID?
    public var price: Money?
    public var sowedOn: LocalDate?
    public var extra: [String: JSONValue] = [:]

    public init(date: LocalDate? = nil, method: AcquisitionMethod? = nil, form: AcquisitionForm? = nil,
                vendorId: ULID? = nil, fairId: ULID? = nil, price: Money? = nil, sowedOn: LocalDate? = nil) {
        self.date = date
        self.method = method
        self.form = form
        self.vendorId = vendorId
        self.fairId = fairId
        self.price = price
        self.sowedOn = sowedOn
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        date = try r.optional("date", Decode.date)
        method = try r.optional("method", Decode.openEnum)
        form = try r.optional("form", Decode.openEnum)
        vendorId = try r.optional("vendorId", Decode.ulid)
        fairId = try r.optional("fairId", Decode.ulid)
        price = try r.optional("price", Decode.object)
        sowedOn = try r.optional("sowedOn", Decode.date)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("date", date.map { .string($0.rawValue) })
        w.set("method", method.map { .string($0.rawValue) })
        w.set("form", form.map { .string($0.rawValue) })
        w.set("vendorId", vendorId.map { .string($0.rawValue) })
        w.set("fairId", fairId.map { .string($0.rawValue) })
        w.set("price", price?.json)
        w.set("sowedOn", sowedOn.map { .string($0.rawValue) })
        return w.json
    }
}
