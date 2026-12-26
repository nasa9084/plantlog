/// One pot, or a lot of seeds waiting to sprout (`seedCount`).
public struct Plant: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var name: String
    /// 品種
    public var cultivar: String?
    /// 個体番号: tells apart several plants of the same name.
    public var number: String?
    public var status: PlantStatus
    /// The catalogue entry, a genus such as `Monstera` (see `PlantKind`).
    public var kind: String?
    /// The plant this one was divided or cut from.
    public var parentId: ULID?
    public var acquisitionId: ULID?
    /// What this one plant cost in yen. Seeds sold in packs make fractions.
    public var price: Double?
    public var form: StartForm?
    public var sowedOn: LocalDate?
    /// How many seeds a lot holds, the sprouted ones included. Nil for a plant.
    public var seedCount: Int?
    /// The seed lot this plant sprouted from.
    public var lotId: ULID?
    /// The three things that change what a plant needs now. They are recorded
    /// only when they change; nil means not recorded yet.
    public var place: Place?
    public var hasLeaves: Bool?
    public var isBlooming: Bool?
    public var note: String?
    /// 管理メモ: the plant's present condition and what to watch for.
    public var careNote: String?

    public init(
        id: ULID = .generate(), name: String, cultivar: String? = nil, number: String? = nil,
        status: PlantStatus = .alive, kind: String? = nil, parentId: ULID? = nil, acquisitionId: ULID? = nil,
        price: Double? = nil, form: StartForm? = nil, sowedOn: LocalDate? = nil,
        seedCount: Int? = nil, lotId: ULID? = nil, place: Place? = nil, hasLeaves: Bool? = nil, isBlooming: Bool? = nil, note: String? = nil, careNote: String? = nil
    ) {
        self.id = id
        self.name = name
        self.cultivar = cultivar
        self.number = number
        self.status = status
        self.kind = kind
        self.parentId = parentId
        self.acquisitionId = acquisitionId
        self.price = price
        self.form = form
        self.sowedOn = sowedOn
        self.seedCount = seedCount
        self.lotId = lotId
        self.place = place
        self.hasLeaves = hasLeaves
        self.isBlooming = isBlooming
        self.note = note
        self.careNote = careNote
    }

    public var isSeedLot: Bool { seedCount != nil }
}

public struct PlantStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let alive = Self(rawValue: "alive")
    public static let dead = Self(rawValue: "dead")
    public static let transferred = Self(rawValue: "transferred")
    /// A seed lot that nothing more is expected from.
    public static let finished = Self(rawValue: "finished")
    public static let known: [Self] = [.alive, .dead, .transferred, .finished]
    public static let knownForPlants: [Self] = known.filter { $0 != .finished }

    public var title: String {
        switch self {
        case .alive: "育成中"
        case .dead: "枯れた"
        case .transferred: "譲った"
        case .finished: "終わったタネ"
        default: rawValue
        }
    }

    public var titleForSeedLot: String {
        self == .alive ? "発芽待ち" : title
    }
}

/// How cold the plant's place gets.
public struct Place: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let heated = Self(rawValue: "heated")
    public static let unheated = Self(rawValue: "unheated")
    public static let outdoor = Self(rawValue: "outdoor")
    public static let known: [Self] = [.heated, .unheated, .outdoor]

    public var title: String {
        switch self {
        case .heated: "暖房のある室内"
        case .unheated: "暖房のない室内"
        case .outdoor: "屋外"
        default: rawValue
        }
    }
}

/// The form the plant came in (開始時状態 in Notion).
public struct StartForm: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let seedling = Self(rawValue: "seedling")
    public static let bareRoot = Self(rawValue: "bare_root")
    public static let seed = Self(rawValue: "seed")
    public static let bulb = Self(rawValue: "bulb")
    public static let offset = Self(rawValue: "offset")
    public static let rhizome = Self(rawValue: "rhizome")
    public static let cutting = Self(rawValue: "cutting")
    public static let cutFlower = Self(rawValue: "cut_flower")
    public static let known: [Self] = [
        .seedling, .bareRoot, .seed, .bulb, .offset, .rhizome, .cutting, .cutFlower,
    ]

    public var title: String {
        switch self {
        case .seedling: "苗"
        case .bareRoot: "抜き苗"
        case .seed: "タネ"
        case .bulb: "球根"
        case .offset: "子株"
        case .rhizome: "根茎"
        case .cutting: "茎"
        case .cutFlower: "切り花"
        default: rawValue
        }
    }

    /// Finds the value for a title; a title this version does not know is kept as is.
    public init(title: String) {
        self = Self.known.first { $0.title == title } ?? Self(rawValue: title)
    }
}

/// One purchase or gift. Several plants can come from the same one.
public struct Acquisition: Codable, Hashable, Sendable, Identifiable {
    public var id: ULID
    public var date: LocalDate?
    public var shop: String?
    /// The plant fair or sale it was bought at.
    public var fair: String?
    /// What was paid for everything, in yen.
    public var total: Double?
    public var quantity: Int?
    /// How many came free on top of `quantity`.
    public var bonus: Int?

    public init(
        id: ULID = .generate(), date: LocalDate? = nil, shop: String? = nil, fair: String? = nil,
        total: Double? = nil, quantity: Int? = nil, bonus: Int? = nil
    ) {
        self.id = id
        self.date = date
        self.shop = shop
        self.fair = fair
        self.total = total
        self.quantity = quantity
        self.bonus = bonus
    }

    /// Nothing is filled in, so there is no need to store it.
    public var isEmpty: Bool {
        date == nil && shop == nil && fair == nil && total == nil && quantity == nil && bonus == nil
    }
}
