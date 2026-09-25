import Foundation

/// A ULID: 26 Crockford Base32 characters, a 48-bit millisecond timestamp
/// followed by 80 random bits. Record ids and file names use it, and because
/// the string sorts by time, ordering by id is ordering by recording time.
public struct ULID: RawRepresentable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String

    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    /// Accepts only the canonical upper-case form.
    public init?(rawValue: String) {
        let b = Array(rawValue.utf8)
        guard b.count == 26, b[0] >= UInt8(ascii: "0"), b[0] <= UInt8(ascii: "7"),
              b.allSatisfy({ ULID.value(of: $0) != nil })
        else { return nil }
        self.rawValue = rawValue
    }

    private init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    public static func generate(at date: Date = Date()) -> ULID {
        var rng = SystemRandomNumberGenerator()
        return generate(at: date, using: &rng)
    }

    /// The time is rounded to the nearest millisecond, so that
    /// `generate(at: id.timestamp)` has the same time part as `id` despite
    /// floating-point error in `Date`.
    public static func generate(at date: Date, using rng: inout some RandomNumberGenerator) -> ULID {
        let ms = UInt64(max(0, (date.timeIntervalSince1970 * 1000).rounded()))
        precondition(ms < 1 << 48, "timestamp out of ULID range")
        var chars = [UInt8](repeating: 0, count: 26)
        for i in 0 ..< 10 {
            chars[i] = alphabet[Int((ms >> (45 - 5 * i)) & 31)]
        }
        let random = UInt128(UInt16(truncatingIfNeeded: rng.next())) << 64 | UInt128(rng.next() as UInt64)
        for j in 0 ..< 16 {
            chars[10 + j] = alphabet[Int((random >> (75 - 5 * j)) & 31)]
        }
        return ULID(unchecked: String(decoding: chars, as: UTF8.self))
    }

    /// The time the id was generated, to the millisecond.
    public var timestamp: Date {
        var ms: UInt64 = 0
        for c in rawValue.utf8.prefix(10) {
            ms = ms << 5 | UInt64(ULID.value(of: c)!)
        }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    public var description: String { rawValue }

    public static func < (lhs: ULID, rhs: ULID) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    static func value(of c: UInt8) -> UInt8? {
        guard let index = alphabet.firstIndex(of: c) else { return nil }
        return UInt8(index)
    }
}
