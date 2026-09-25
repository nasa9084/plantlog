import Foundation

/// A calendar date without a time (`YYYY-MM-DD`). Event dates and acquisition
/// dates use it; the plant log never needs the time of day.
public struct LocalDate: RawRepresentable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        guard (1 ... 9999).contains(year), (1 ... 12).contains(month),
              (1 ... LocalDate.daysIn(month: month, year: year)).contains(day)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(rawValue: String) {
        let b = Array(rawValue.utf8)
        guard b.count == 10, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
              let y = digits(b[0 ..< 4]), let m = digits(b[5 ..< 7]), let d = digits(b[8 ..< 10])
        else { return nil }
        self.init(year: y, month: m, day: d)
    }

    /// The date of `date` as seen in `timeZone`.
    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!)!
    }

    public var rawValue: String {
        "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    public var description: String { rawValue }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}

/// An RFC 3339 date-time with its UTC offset, such as the time a photo was
/// taken (`2026-09-24T10:12:04+09:00`). The original text is kept as is.
public struct Timestamp: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public let date: Date

    public init?(rawValue: String) {
        guard let date = Timestamp.parse(Array(rawValue.utf8)) else { return nil }
        self.rawValue = rawValue
        self.date = date
    }

    /// Formats `date` (to the second) with the offset of `timeZone` at that moment.
    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let zone = offset == 0
            ? "Z"
            : "\(offset < 0 ? "-" : "+")\(pad(abs(offset) / 3600, 2)):\(pad(abs(offset) % 3600 / 60, 2))"
        let text = "\(pad(c.year!, 4))-\(pad(c.month!, 2))-\(pad(c.day!, 2))T"
            + "\(pad(c.hour!, 2)):\(pad(c.minute!, 2)):\(pad(c.second!, 2))\(zone)"
        self.init(rawValue: text)!
    }

    public var description: String { rawValue }

    // YYYY-MM-DD[Tt]HH:MM:SS(.fraction)?([Zz]|[+-]HH:MM)
    private static func parse(_ b: [UInt8]) -> Date? {
        guard b.count >= 20, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
              b[10] == UInt8(ascii: "T") || b[10] == UInt8(ascii: "t"),
              b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":"),
              let year = digits(b[0 ..< 4]), let month = digits(b[5 ..< 7]), let day = digits(b[8 ..< 10]),
              let hour = digits(b[11 ..< 13]), let minute = digits(b[14 ..< 16]), let second = digits(b[17 ..< 19]),
              LocalDate(year: year, month: month, day: day) != nil,
              hour < 24, minute < 60, second < 60
        else { return nil }
        var i = 19
        var fraction = 0.0
        if b[i] == UInt8(ascii: ".") {
            let start = i + 1
            i = start
            while i < b.count, b[i] >= UInt8(ascii: "0"), b[i] <= UInt8(ascii: "9") { i += 1 }
            guard i > start, let f = Double("0." + String(decoding: b[start ..< i], as: UTF8.self)) else { return nil }
            fraction = f
        }
        guard i < b.count else { return nil }
        var offset = 0
        if b[i] == UInt8(ascii: "Z") || b[i] == UInt8(ascii: "z") {
            i += 1
        } else if b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") {
            guard i + 6 == b.count, b[i + 3] == UInt8(ascii: ":"),
                  let oh = digits(b[i + 1 ..< i + 3]), let om = digits(b[i + 4 ..< i + 6]), oh < 24, om < 60
            else { return nil }
            offset = (oh * 3600 + om * 60) * (b[i] == UInt8(ascii: "-") ? -1 : 1)
            i += 6
        } else {
            return nil
        }
        guard i == b.count else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let local = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let wallClock = utc.date(from: local) else { return nil }
        return wallClock.addingTimeInterval(fraction - TimeInterval(offset))
    }
}

private func digits(_ bytes: ArraySlice<UInt8>) -> Int? {
    var v = 0
    for c in bytes {
        guard c >= UInt8(ascii: "0"), c <= UInt8(ascii: "9") else { return nil }
        v = v * 10 + Int(c - UInt8(ascii: "0"))
    }
    return v
}

private func pad(_ value: Int, _ width: Int) -> String {
    let s = String(value)
    return String(repeating: "0", count: max(0, width - s.count)) + s
}
