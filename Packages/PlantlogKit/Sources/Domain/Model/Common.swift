/// The file format version this code writes (`schemaVersion` in every record).
public enum RecordSchema {
    public static let currentVersion = 1
}

/// alive = 生育中 / dead = 枯死 / transferred = 譲渡・売却
public struct PlantStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let alive = Self(rawValue: "alive")
    public static let dead = Self(rawValue: "dead")
    public static let transferred = Self(rawValue: "transferred")
    public static let known: [Self] = [.alive, .dead, .transferred]
}

/// An amount of money in integer units (JPY has no minor unit), tax included.
public struct Money: JSONObjectConvertible {
    public var amount: Int
    public var currency: String
    public var extra: [String: JSONValue] = [:]

    public init(amount: Int, currency: String = "JPY") {
        self.amount = amount
        self.currency = currency
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        amount = try r.required("amount", Decode.int)
        currency = try r.required("currency", Decode.string)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("amount", .int(amount))
        w.set("currency", .string(currency))
        return w.json
    }
}

/// A reference to a photo in the iPhone photo library. The image itself is
/// never stored in the repository.
public struct PhotoRef: JSONObjectConvertible {
    /// PHAsset.localIdentifier on the device that linked the photo.
    public var localId: String
    /// PHCloudIdentifier string, used to find the photo again on a new device.
    public var cloudId: String?
    public var takenAt: Timestamp
    public var filename: String?
    public var width: Int
    public var height: Int
    public var extra: [String: JSONValue] = [:]

    public init(localId: String, cloudId: String? = nil, takenAt: Timestamp, filename: String? = nil,
                width: Int, height: Int) {
        self.localId = localId
        self.cloudId = cloudId
        self.takenAt = takenAt
        self.filename = filename
        self.width = width
        self.height = height
    }

    public init(json: JSONValue, path: String) throws(RecordDecodingError) {
        var r = try FieldReader(json, path: path)
        localId = try r.required("localId", Decode.string)
        cloudId = try r.optional("cloudId", Decode.string)
        takenAt = try r.required("takenAt", Decode.timestamp)
        filename = try r.optional("filename", Decode.string)
        width = try r.required("width", Decode.int)
        height = try r.required("height", Decode.int)
        extra = r.remaining
    }

    public var json: JSONValue {
        var w = FieldWriter(extra)
        w.set("localId", .string(localId))
        w.set("cloudId", cloudId.map { .string($0) })
        w.set("takenAt", .string(takenAt.rawValue))
        w.set("filename", filename.map { .string($0) })
        w.set("width", .int(width))
        w.set("height", .int(height))
        return w.json
    }
}
