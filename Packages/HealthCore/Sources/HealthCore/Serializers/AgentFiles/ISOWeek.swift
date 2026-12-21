import Foundation

public struct ISOWeek: Hashable, Comparable, Sendable {
    public let year: Int
    public let week: Int

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        return calendar
    }()

    public init?(dayKey: String) {
        guard AgentDay.isDayKey(dayKey),
              let date = DateComponents(
                  calendar: Self.calendar,
                  year: Int(dayKey.prefix(4)),
                  month: Int(dayKey.dropFirst(5).prefix(2)),
                  day: Int(dayKey.suffix(2))
              ).date else { return nil }
        let parts = Self.calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        guard let year = parts.yearForWeekOfYear, let week = parts.weekOfYear else { return nil }
        self.year = year
        self.week = week
    }

    public init?(name: String) {
        let bytes = Array(name.utf8)
        guard bytes.count == 8, bytes[4] == UInt8(ascii: "-"), bytes[5] == UInt8(ascii: "W"),
              (bytes[0...3] + bytes[6...7]).allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
              let year = Int(name.prefix(4)), let week = Int(name.suffix(2)),
              let monday = Self.monday(year: year, week: week),
              let found = ISOWeek(dayKey: Self.dayKey(monday)), found.year == year, found.week == week else { return nil }
        self.year = year
        self.week = week
    }

    public var name: String {
        String(format: "%04d-W%02d", locale: Locale(identifier: "en_US_POSIX"), year, week)
    }

    public var days: [String] {
        guard let monday = Self.monday(year: year, week: week) else { return [] }
        return (0..<7).compactMap { offset in
            Self.calendar.date(byAdding: .day, value: offset, to: monday).map(Self.dayKey)
        }
    }

    public var previous: ISOWeek? {
        guard let monday = Self.monday(year: year, week: week),
              let before = Self.calendar.date(byAdding: .day, value: -7, to: monday) else { return nil }
        return ISOWeek(dayKey: Self.dayKey(before))
    }

    public static func < (lhs: ISOWeek, rhs: ISOWeek) -> Bool {
        (lhs.year, lhs.week) < (rhs.year, rhs.week)
    }

    private static func monday(year: Int, week: Int) -> Date? {
        DateComponents(calendar: calendar, weekday: 2, weekOfYear: week, yearForWeekOfYear: year).date
    }

    private static func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d", locale: Locale(identifier: "en_US_POSIX"),
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0
        )
    }
}
