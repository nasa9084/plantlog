/// One piece of work on, or one change seen in, one or more plants.
public struct Event: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var type: EventType
    /// Events on the same day are ordered by id, which is the order of recording.
    public var date: LocalDate
    public var note: String?
    /// What was received in yen, for all plants of the event together. 0 means
    /// given for free; nil means not recorded.
    public var price: Double?

    public init(
        id: ULID = .generate(), type: EventType, date: LocalDate, note: String? = nil, price: Double? = nil
    ) {
        self.id = id
        self.type = type
        self.date = date
        self.note = note
        self.price = price
    }
}

/// Links an event to a plant. It has its own id because iCloud sync needs a
/// single-column primary key in every table.
public struct EventPlant: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var eventId: ULID
    public var plantId: ULID

    public init(id: ULID = .generate(), eventId: ULID, plantId: ULID) {
        self.id = id
        self.eventId = eventId
        self.plantId = plantId
    }
}

/// A material used in an event.
public struct EventMaterial: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var eventId: ULID
    public var materialId: ULID
    /// 1000 means diluted 1:1000 (1000倍).
    public var dilution: Int?

    public init(id: ULID = .generate(), eventId: ULID, materialId: ULID, dilution: Int? = nil) {
        self.id = id
        self.eventId = eventId
        self.materialId = materialId
        self.dilution = dilution
    }
}

public struct EventType: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let repot = Self(rawValue: "repot")
    public static let divide = Self(rawValue: "divide")
    public static let fertilize = Self(rawValue: "fertilize")
    public static let pesticide = Self(rawValue: "pesticide")
    public static let water = Self(rawValue: "water")
    public static let bloom = Self(rawValue: "bloom")
    public static let bloomEnd = Self(rawValue: "bloom_end")
    public static let sprout = Self(rawValue: "sprout")
    public static let leafOut = Self(rawValue: "leaf_out")
    public static let leafDrop = Self(rawValue: "leaf_drop")
    public static let observe = Self(rawValue: "observe")
    public static let died = Self(rawValue: "died")
    public static let transferred = Self(rawValue: "transferred")
    public static let known: [Self] = [
        .repot, .divide, .fertilize, .pesticide, .water, .sprout, .bloom, .bloomEnd, .leafOut, .leafDrop,
        .observe, .died, .transferred,
    ]

    public var title: String {
        switch self {
        case .repot: "植え替え"
        case .divide: "株分け"
        case .fertilize: "施肥"
        case .pesticide: "薬剤"
        case .water: "水やり"
        case .bloom: "開花"
        case .bloomEnd: "花が終わった"
        case .sprout: "発芽"
        case .leafOut: "芽吹き"
        case .leafDrop: "落葉"
        case .observe: "観察"
        case .died: "枯れた"
        case .transferred: "譲った"
        default: rawValue
        }
    }

    /// Whether the event can list materials.
    public var usesMaterials: Bool { [.fertilize, .pesticide, .repot, .water].contains(self) }

    /// Whether the event can have a price.
    public var usesPrice: Bool { self == .transferred }

    /// The events that decide the same part of a plant's state as this one.
    /// The newest of them wins.
    public var stateGroup: [EventType] {
        switch self {
        case .died, .transferred: [.died, .transferred]
        case .bloom, .bloomEnd: [.bloom, .bloomEnd]
        case .leafOut, .leafDrop: [.leafOut, .leafDrop]
        default: []
        }
    }
}

extension Plant {
    /// Updates the state that `type` decides.
    public mutating func apply(_ type: EventType) {
        switch type {
        case .died: status = .dead
        case .transferred: status = .transferred
        case .bloom: isBlooming = true
        case .bloomEnd: isBlooming = false
        case .leafOut: hasLeaves = true
        case .leafDrop: hasLeaves = false
        default: break
        }
    }

    /// Takes back what `type` did, for when its event is removed.
    public mutating func revert(_ type: EventType) {
        switch type {
        case .died, .transferred: status = .alive
        case .bloom: isBlooming = false
        case .bloomEnd: isBlooming = true
        case .leafOut: hasLeaves = false
        case .leafDrop: hasLeaves = true
        default: break
        }
    }
}

/// A fertilizer, tonic or pesticide.
public struct Material: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var kind: MaterialKind
    public var name: String
    /// How it is usually diluted (1000 means 1000倍). An event starts from this and keeps its own value.
    public var dilution: Int?
    public var note: String?

    public init(id: ULID = .generate(), kind: MaterialKind, name: String, dilution: Int? = nil, note: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.dilution = dilution
        self.note = note
    }
}

public struct MaterialKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let base = Self(rawValue: "base")
    public static let slowRelease = Self(rawValue: "slow_release")
    public static let liquid = Self(rawValue: "liquid")
    public static let tonic = Self(rawValue: "tonic")
    public static let pesticide = Self(rawValue: "pesticide")
    public static let known: [Self] = [.base, .slowRelease, .liquid, .tonic, .pesticide]

    public var title: String {
        switch self {
        case .base: "元肥"
        case .slowRelease: "置き肥"
        case .liquid: "液肥"
        case .tonic: "活力剤"
        case .pesticide: "薬剤"
        default: rawValue
        }
    }

    /// Whether it can be thinned with water. The solid fertilizers cannot.
    public var isDiluted: Bool { ![.base, .slowRelease].contains(self) }
}

extension EventType {
    /// What a material added while recording this event most likely is.
    public var usualMaterialKind: MaterialKind {
        switch self {
        case .pesticide: .pesticide
        case .repot: .base
        default: .liquid
        }
    }
}

/// A photo in the photo library, linked to an event or directly to a plant.
/// The app keeps only a small copy (`PhotoThumbnail`).
public struct Photo: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var plantId: ULID?
    public var eventId: ULID?
    /// PHAsset.localIdentifier; nil when the picker did not give one.
    public var assetId: String?
    public var takenOn: LocalDate?

    public init(
        id: ULID = .generate(), plantId: ULID? = nil, eventId: ULID? = nil, assetId: String? = nil,
        takenOn: LocalDate? = nil
    ) {
        self.id = id
        self.plantId = plantId
        self.eventId = eventId
        self.assetId = assetId
        self.takenOn = takenOn
    }
}
