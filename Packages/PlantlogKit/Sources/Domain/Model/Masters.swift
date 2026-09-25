/// A fertilizer, pesticide or supplement (`materials/<id>.json`).
public struct Material: JSONObjectConvertible, Identifiable {
    public var schemaVersion: Int
    public var id: ULID
    public var kind: MaterialKind
    public var name: String
    public var form: MaterialForm?
    public var ingredients: [Ingredient]?
    /// Label limit on uses of this product per year.
    public var useLimit: Int?
    public var defaultDilution: Int?
    public var inStock: Bool?
    public var note: String?
    public var extra: [String: JSONValue] = [:]

    public init(id: ULID = .generate(), kind: MaterialKind, name: String, form: MaterialForm? = nil,
                ingredients: [Ingredient]? = nil, useLimit: Int? = nil, defaultDilution: Int? = nil,
                inStock: Bool? = nil, note: String? = nil) {
        schemaVersion = RecordSchema.currentVersion
        self.id = id
        self.kind = kind
        self.name = name
        self.form = form
        self.ingredients = ingredients
        self.useLimit = useLimit
        self.defaultDilution = defaultDilution
        self.inStock = inStock
        self.note = note
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        schemaVersion = try r.required("schemaVersion", Decode.int)
        id = try r.required("id", Decode.ulid)
        kind = try r.required("kind", Decode.openEnum)
        name = try r.required("name", Decode.string)
        form = try r.optional("form", Decode.openEnum)
        ingredients = try r.optional("ingredients", Decode.array(Decode.object))
        useLimit = try r.optional("useLimit", Decode.int)
        defaultDilution = try r.optional("defaultDilution", Decode.int)
        inStock = try r.optional("inStock", Decode.bool)
        note = try r.optional("note", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("schemaVersion", .int(schemaVersion))
        w.set("id", .string(id.rawValue))
        w.set("kind", .string(kind.rawValue))
        w.set("name", .string(name))
        w.set("form", form.map { .string($0.rawValue) })
        w.set("ingredients", ingredients.map { .objects($0) })
        w.set("useLimit", useLimit.map { .int($0) })
        w.set("defaultDilution", defaultDilution.map { .int($0) })
        w.set("inStock", inStock.map { .bool($0) })
        w.set("note", note.map { .string($0) })
        return w.json
    }
}

/// fertilizer = 肥料 / pesticide = 薬剤 / supplement = 活力剤
public struct MaterialKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let fertilizer = Self(rawValue: "fertilizer")
    public static let pesticide = Self(rawValue: "pesticide")
    public static let supplement = Self(rawValue: "supplement")
    public static let known: [Self] = [.fertilizer, .pesticide, .supplement]
}

/// liquid = 液剤・液肥 / emulsion = 乳剤 / wettable_powder = 水和剤 / granule = 粒剤 /
/// spray = スプレー / powder = 粉剤 / tablet = 錠剤 / other = その他
public struct MaterialForm: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let liquid = Self(rawValue: "liquid")
    public static let emulsion = Self(rawValue: "emulsion")
    public static let wettablePowder = Self(rawValue: "wettable_powder")
    public static let granule = Self(rawValue: "granule")
    public static let spray = Self(rawValue: "spray")
    public static let powder = Self(rawValue: "powder")
    public static let tablet = Self(rawValue: "tablet")
    public static let other = Self(rawValue: "other")
    public static let known: [Self] = [.liquid, .emulsion, .wettablePowder, .granule, .spray, .powder, .tablet, .other]
}

/// An active ingredient of a material.
public struct Ingredient: JSONObjectConvertible {
    public var name: String
    /// Mode-of-action code such as IRAC 4A, used to rotate pesticides.
    public var racCode: String?
    /// Label limit on total uses per year of products containing this ingredient.
    public var totalUseLimit: Int?
    public var extra: [String: JSONValue] = [:]

    public init(name: String, racCode: String? = nil, totalUseLimit: Int? = nil) {
        self.name = name
        self.racCode = racCode
        self.totalUseLimit = totalUseLimit
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        name = try r.required("name", Decode.string)
        racCode = try r.optional("racCode", Decode.string)
        totalUseLimit = try r.optional("totalUseLimit", Decode.int)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("name", .string(name))
        w.set("racCode", racCode.map { .string($0) })
        w.set("totalUseLimit", totalUseLimit.map { .int($0) })
        return w.json
    }
}

/// Where plants are bought (`vendors/<id>.json`).
public struct Vendor: JSONObjectConvertible, Identifiable {
    public var schemaVersion: Int
    public var id: ULID
    public var name: String
    public var kind: VendorKind?
    /// Other spellings of the same vendor.
    public var aliases: [String]?
    public var url: String?
    public var note: String?
    public var extra: [String: JSONValue] = [:]

    public init(id: ULID = .generate(), name: String, kind: VendorKind? = nil, aliases: [String]? = nil,
                url: String? = nil, note: String? = nil) {
        schemaVersion = RecordSchema.currentVersion
        self.id = id
        self.name = name
        self.kind = kind
        self.aliases = aliases
        self.url = url
        self.note = note
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        schemaVersion = try r.required("schemaVersion", Decode.int)
        id = try r.required("id", Decode.ulid)
        name = try r.required("name", Decode.string)
        kind = try r.optional("kind", Decode.openEnum)
        aliases = try r.optional("aliases", Decode.array(Decode.string))
        url = try r.optional("url", Decode.string)
        note = try r.optional("note", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("schemaVersion", .int(schemaVersion))
        w.set("id", .string(id.rawValue))
        w.set("name", .string(name))
        w.set("kind", kind.map { .string($0.rawValue) })
        w.set("aliases", aliases.map { .strings($0) })
        w.set("url", url.map { .string($0) })
        w.set("note", note.map { .string($0) })
        return w.json
    }
}

/// store = 実店舗 / online = 通販 / individual = 個人 / other = その他
public struct VendorKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let store = Self(rawValue: "store")
    public static let online = Self(rawValue: "online")
    public static let individual = Self(rawValue: "individual")
    public static let other = Self(rawValue: "other")
    public static let known: [Self] = [.store, .online, .individual, .other]
}

/// A plant fair or sale event (`fairs/<id>.json`).
public struct Fair: JSONObjectConvertible, Identifiable {
    public var schemaVersion: Int
    public var id: ULID
    public var name: String
    /// First day of the fair.
    public var heldOn: LocalDate?
    public var venue: String?
    public var note: String?
    public var extra: [String: JSONValue] = [:]

    public init(id: ULID = .generate(), name: String, heldOn: LocalDate? = nil, venue: String? = nil,
                note: String? = nil) {
        schemaVersion = RecordSchema.currentVersion
        self.id = id
        self.name = name
        self.heldOn = heldOn
        self.venue = venue
        self.note = note
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        schemaVersion = try r.required("schemaVersion", Decode.int)
        id = try r.required("id", Decode.ulid)
        name = try r.required("name", Decode.string)
        heldOn = try r.optional("heldOn", Decode.date)
        venue = try r.optional("venue", Decode.string)
        note = try r.optional("note", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("schemaVersion", .int(schemaVersion))
        w.set("id", .string(id.rawValue))
        w.set("name", .string(name))
        w.set("heldOn", heldOn.map { .string($0.rawValue) })
        w.set("venue", venue.map { .string($0) })
        w.set("note", note.map { .string($0) })
        return w.json
    }
}
