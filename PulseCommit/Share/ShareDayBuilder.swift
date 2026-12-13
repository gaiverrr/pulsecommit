import Foundation
import HealthCore

enum ShareDayTarget: Hashable, Sendable {
    case today
    case yesterday
    case day(String)
}

struct ShareDayPayload: Equatable, Sendable {
    let dayKey: String
    let files: [FileEntry]

    var zipFilename: String { "pulse-commit-\(dayKey).zip" }
    var summaryFilename: String { "pulse-commit-\(dayKey)-summary.md" }

    var summaryMarkdownData: Data? {
        files.first { $0.path == "\(dayKey)/summary.md" }?.data
    }

    func zipData() async throws -> Data {
        let files = self.files
        return try await Task.detached(priority: .userInitiated) {
            try SnapshotZipBuilder().build(files: files, inMemory: true)
        }.value
    }
}

enum ShareDayError: Error, Equatable, LocalizedError {
    case deviceLocked
    case noCategories
    case unknownCategories([String])
    case coverage(HealthHistoryCoverageError)
    case healthUnreadable
    case buildFailed
    case invalidDay
    case categoriesChanged
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .deviceLocked:
            return "iPhone is locked, so Health data is protected. Unlock it and try again."
        case .noCategories:
            return "No Health categories are enabled. Turn on at least one in Categories."
        case .unknownCategories(let ids):
            return "Unknown categories: \(ids.joined(separator: ", ")). Turn them off in Categories and try again."
        case .coverage(.limitedHistory):
            return "Health history does not cover this day for an enabled category. Nothing was shared. Allow Full History in Health settings or turn that category off."
        case .coverage(.checkFailed):
            return "Health history access couldn't be verified. Nothing was shared. Try again, or allow Full History in Health settings."
        case .healthUnreadable:
            return "HealthKit could not read any enabled category for this day. If you denied access, check Settings → Privacy & Security → Health → Pulse Commit; otherwise try again."
        case .buildFailed:
            return "This day could not be built from Health. Nothing was shared. Try again."
        case .invalidDay:
            return "This date is not a past or current day in this time zone. Nothing was shared."
        case .categoriesChanged:
            return "Categories changed since you tapped Share. Nothing was shared. Try again."
        case .writeFailed:
            return "The temporary file could not be written. Nothing was shared."
        }
    }
}

struct ShareDayBuilder: Sendable {
    let pipeline: SnapshotPipeline
    let historyValidator: Orchestrator.HistoryValidator
    let isProtectedDataAvailable: @Sendable () async -> Bool
    let clock: @Sendable () -> Date

    init(
        pipeline: SnapshotPipeline,
        historyValidator: @escaping Orchestrator.HistoryValidator = { _, _, _ in },
        isProtectedDataAvailable: @escaping @Sendable () async -> Bool = { true },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.pipeline = pipeline
        self.historyValidator = historyValidator
        self.isProtectedDataAvailable = isProtectedDataAvailable
        self.clock = clock
    }

    func window(for target: ShareDayTarget, now: Date) throws -> (from: Date, to: Date) {
        let resolver = ExportWindowResolver(timezone: pipeline.timezone)
        let mode: ExportRequest.Mode
        switch target {
        case .today:
            mode = .todayLive
        case .yesterday:
            mode = .lastDayOnly
        case .day(let key):
            let calendar = resolver.calendar
            let today = calendar.startOfDay(for: now)
            guard let start = Self.startOfDay(forKey: key, calendar: calendar),
                  start <= today,
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else {
                throw ShareDayError.invalidDay
            }
            if start == today {
                mode = .todayLive
            } else {
                return (start, end)
            }
        }
        guard case .proceed(let from, let to) = resolver.resolve(mode: mode, cursor: nil, now: now) else {
            throw ShareDayError.invalidDay
        }
        return (from, to)
    }

    func build(
        _ target: ShareDayTarget,
        enabledCategoryIds: Set<String>
    ) async throws -> ShareDayPayload {
        guard await isProtectedDataAvailable() else { throw ShareDayError.deviceLocked }
        guard !enabledCategoryIds.isEmpty else { throw ShareDayError.noCategories }
        let registered = Set(pipeline.registry.all.map(\.id))
        let unknown = enabledCategoryIds.subtracting(registered)
        guard unknown.isEmpty else { throw ShareDayError.unknownCategories(unknown.sorted()) }

        let (from, to) = try window(for: target, now: clock())
        try await validateHistory(from: from, to: to, enabledCategoryIds: enabledCategoryIds)
        try Task.checkCancellation()

        let days: [SnapshotPipelineDay]
        do {
            days = try await pipeline.run(from: from, to: to, enabledCategoryIds: enabledCategoryIds)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw ShareDayError.buildFailed
        }

        try Task.checkCancellation()
        guard await isProtectedDataAvailable() else { throw ShareDayError.deviceLocked }
        try await validateHistory(from: from, to: to, enabledCategoryIds: enabledCategoryIds)

        let dayKey = DateBucketing.dayKey(from, in: pipeline.timezone)
        guard let day = days.first(where: {
            DateBucketing.dayKey($0.snapshot.date, in: pipeline.timezone) == dayKey
        }) else {
            throw ShareDayError.buildFailed
        }
        if enabledCategoryIds.isSubset(of: Set(day.snapshot.unavailableCategories)) {
            throw ShareDayError.healthUnreadable
        }
        return ShareDayPayload(dayKey: dayKey, files: day.files)
    }

    private func validateHistory(
        from: Date,
        to: Date,
        enabledCategoryIds: Set<String>
    ) async throws {
        do {
            try await historyValidator(from, to, enabledCategoryIds)
        } catch {
            throw ShareDayError.coverage((error as? HealthHistoryCoverageError) ?? .checkFailed)
        }
    }

    private static func startOfDay(forKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else {
            return nil
        }
        return calendar.startOfDay(for: date)
    }
}
