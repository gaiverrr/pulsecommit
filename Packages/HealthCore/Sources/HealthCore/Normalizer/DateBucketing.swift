import Foundation

public enum DateBucketing {
    public static func dayKey(_ date: Date, in timezone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func startOfDay(_ date: Date, in timezone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        return calendar.startOfDay(for: date)
    }

    public static func daysCovered(from: Date, to: Date, in timezone: TimeZone) -> [String] {
        days(from: from, to: to, in: timezone).map { $0.key }
    }

    public static func days(from: Date, to: Date, in timezone: TimeZone) -> [(key: String, dayStart: Date)] {
        guard from < to else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone

        var current = calendar.startOfDay(for: from)
        var out: [(key: String, dayStart: Date)] = []
        while current < to {
            out.append((dayKey(current, in: timezone), current))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return out
    }

    public static func calendarDays(from start: Date, to end: Date, in timezone: TimeZone) -> Int {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timezone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func noon(_ date: Date) -> Date? {
            var components = local.dateComponents([.year, .month, .day], from: date)
            components.hour = 12
            return utc.date(from: components)
        }
        guard let a = noon(start), let b = noon(end) else { return 0 }
        return utc.dateComponents([.day], from: a, to: b).day ?? 0
    }

    public static func startOfDay(byAdding days: Int, to date: Date, in timezone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let shifted = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: date)) ?? date
        return calendar.startOfDay(for: shifted)
    }
}
