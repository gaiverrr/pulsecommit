import AppIntents
import Foundation
import HealthCore
import UIKit

enum ShortcutsOutputKind: String, CaseIterable, Sendable {
    case summaryJSON = "summary.json"
    case summaryMarkdown = "summary.md"
    case zip

    static let historySinkPrefix = "shortcuts:"
    static let historyDestination = "Shortcuts"

    var historySinkID: String { Self.historySinkPrefix + rawValue }

    var historyLabel: String {
        switch self {
        case .summaryJSON, .summaryMarkdown: return rawValue
        case .zip: return "ZIP"
        }
    }

    init?(historySinkID: String) {
        guard historySinkID.hasPrefix(Self.historySinkPrefix) else { return nil }
        self.init(rawValue: String(historySinkID.dropFirst(Self.historySinkPrefix.count)))
    }

    static func isHistorySinkID(_ id: String) -> Bool {
        id.hasPrefix(historySinkPrefix)
    }
}

enum ShortcutsOutputValue: Equatable, Sendable {
    case text(String)
    case file(Data, filename: String)
}

enum ShortcutsOutputError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case consentRequired
    case noCategoriesEnabled
    case unknownCategories([String])
    case deviceLocked
    case limitedHealthHistory
    case healthHistoryCheckFailed
    case healthUnreadable
    case invalidDay
    case categoriesChanged
    case deadlineExceeded(seconds: Int)
    case cancelled
    case buildFailed

    static let consentRequiredMessage = "Shortcuts output is not allowed for your current categories. Open Pulse Commit → \(ShortcutsOutputDisclosure.sectionPath), and allow it. Nothing was returned."

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .consentRequired:
            return "\(Self.consentRequiredMessage)"
        case .noCategoriesEnabled:
            return IntentError.noCategoriesEnabled.localizedStringResource
        case .unknownCategories(let ids):
            return "Unknown categories: \(ids.joined(separator: ", ")). Turn them off in Categories and try again."
        case .deviceLocked:
            return "iPhone is locked, so Health data is protected. Unlock it and run the shortcut again. Nothing was returned."
        case .limitedHealthHistory:
            return "\(HealthHistoryCoverageError.limitedHistory.userMessage)"
        case .healthHistoryCheckFailed:
            return "\(HealthHistoryCoverageError.checkFailed.userMessage)"
        case .healthUnreadable:
            return "HealthKit could not read any enabled category for this day. If you denied access, check Settings → Privacy & Security → Health → Pulse Commit; otherwise try again."
        case .invalidDay:
            return "Day must be today or an earlier date. Nothing was returned."
        case .categoriesChanged:
            return "Categories changed while this day was being built. Nothing was returned. Run the shortcut again."
        case .deadlineExceeded(let seconds):
            return "Reading this day from Health took longer than \(seconds) seconds, the limit Pulse Commit sets so the action finishes before iOS stops it. Nothing was returned. Run it again, or turn off categories with many samples and allow Shortcuts output again."
        case .cancelled:
            return "The shortcut stopped this action. Nothing was returned."
        case .buildFailed:
            return "This day could not be built from Health. Nothing was returned. Try again."
        }
    }

    var historyMessage: String {
        switch self {
        case .consentRequired:
            return "Shortcuts output not allowed for the current categories. Allow it in \(ShortcutsOutputDisclosure.sectionPath)."
        case .noCategoriesEnabled:
            return "no enabled categories"
        case .unknownCategories(let ids):
            return "unknown categories: \(ids.joined(separator: ","))"
        case .deviceLocked:
            return "device locked: HealthKit data is protected and unavailable"
        case .limitedHealthHistory:
            return HealthHistoryCoverageError.limitedHistory.userMessage
        case .healthHistoryCheckFailed:
            return HealthHistoryCoverageError.checkFailed.userMessage
        case .healthUnreadable:
            return "HealthKit could not read any enabled category for this day. If you denied access, check Settings → Privacy & Security → Health → Pulse Commit; otherwise try again."
        case .invalidDay:
            return "day is not today or an earlier date"
        case .categoriesChanged:
            return "categories changed while the day was being built; nothing was returned"
        case .deadlineExceeded(let seconds):
            return "reading Health took longer than \(seconds) s, the Pulse Commit limit for this action; nothing was returned"
        case .cancelled:
            return "cancelled by Shortcuts; nothing was returned"
        case .buildFailed:
            return "pipeline failed; nothing was returned"
        }
    }

    var historyKind: String? {
        switch self {
        case .consentRequired: return HistoryErrorKind.consentRequired
        case .deviceLocked: return HistoryErrorKind.deviceLocked
        case .limitedHealthHistory: return HistoryErrorKind.limitedHealthHistory
        case .healthHistoryCheckFailed: return HistoryErrorKind.healthHistoryCheckFailed
        case .healthUnreadable: return HistoryErrorKind.healthDataUnreadable
        case .noCategoriesEnabled, .unknownCategories, .invalidDay, .categoriesChanged, .deadlineExceeded, .cancelled, .buildFailed:
            return nil
        }
    }

    init(_ error: Error) {
        if let own = error as? ShortcutsOutputError {
            self = own
            return
        }
        guard let share = error as? ShareDayError else {
            self = .buildFailed
            return
        }
        switch share {
        case .deviceLocked: self = .deviceLocked
        case .noCategories: self = .noCategoriesEnabled
        case .unknownCategories(let ids): self = .unknownCategories(ids)
        case .coverage(.limitedHistory): self = .limitedHealthHistory
        case .coverage(.checkFailed): self = .healthHistoryCheckFailed
        case .healthUnreadable: self = .healthUnreadable
        case .invalidDay: self = .invalidDay
        case .categoriesChanged: self = .categoriesChanged
        case .buildFailed, .writeFailed: self = .buildFailed
        }
    }
}

@MainActor
enum ShortcutsOutputRunner {
    nonisolated static let deadlineSeconds = 25

    static func target(
        day: HealthDataDayOption,
        date: Date?,
        timezone: TimeZone = .current
    ) throws -> ShareDayTarget {
        switch day {
        case .today:
            return .today
        case .yesterday:
            return .yesterday
        case .date:
            guard let date else { throw ShortcutsOutputError.invalidDay }
            return .day(DateBucketing.dayKey(date, in: timezone))
        }
    }

    static func run(
        _ target: ShareDayTarget,
        output: ShortcutsOutputKind,
        container: AppContainer? = nil,
        builder: ShareDayBuilder? = nil,
        deadlineNanoseconds: UInt64 = UInt64(deadlineSeconds) * 1_000_000_000,
        isProtectedDataAvailable: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        clock: () -> Date = { Date() }
    ) async throws -> ShortcutsOutputValue {
        let container = container ?? AppContainer.shared
        let builder = builder ?? container.shareDayBuilder()
        let startedAt = clock()
        var dayKey = (try? builder.window(for: target, now: builder.clock()))
            .map { DateBucketing.dayKey($0.from, in: builder.pipeline.timezone) }

        func record(_ status: HistoryEntry.Status, _ error: ShortcutsOutputError? = nil) {
            try? container.history.append(HistoryEntry(
                startedAt: startedAt,
                finishedAt: clock(),
                status: status,
                sinks: [output.historySinkID],
                daysCovered: dayKey.map { [$0] } ?? [],
                errorMessage: error?.historyMessage,
                errorKind: error?.historyKind
            ))
        }

        func fail(_ error: ShortcutsOutputError) -> ShortcutsOutputError {
            record(.failed, error)
            return error
        }

        let categories = container.preferences.enabledCategoryIds
        guard !categories.isEmpty else { throw fail(.noCategoriesEnabled) }
        let scope = ShortcutsOutputConsentScope(enabledCategoryIds: categories)
        guard container.consentStore.hasCurrentShortcutsOutputConsent(for: scope) else {
            throw fail(.consentRequired)
        }

        let built: Built
        do {
            built = try await IntentDeadline.run(timeoutNanoseconds: deadlineNanoseconds) {
                let payload = try await builder.build(target, enabledCategoryIds: categories)
                return Built(dayKey: payload.dayKey, value: try await Self.value(for: output, from: payload))
            }
        } catch is CancellationError {
            record(.failed, .cancelled)
            throw CancellationError()
        } catch is IntentDeadlineExceeded {
            let seconds = Int((Double(deadlineNanoseconds) / 1_000_000_000).rounded(.up))
            throw fail(.deadlineExceeded(seconds: max(1, seconds)))
        } catch {
            throw fail(ShortcutsOutputError(error))
        }
        dayKey = built.dayKey

        guard container.preferences.enabledCategoryIds == categories else { throw fail(.categoriesChanged) }
        guard container.consentStore.hasCurrentShortcutsOutputConsent(for: scope) else {
            throw fail(.consentRequired)
        }
        guard isProtectedDataAvailable() else { throw fail(.deviceLocked) }

        record(.success)
        return built.value
    }

    private struct Built: Sendable {
        let dayKey: String
        let value: ShortcutsOutputValue
    }

    nonisolated static func value(
        for output: ShortcutsOutputKind,
        from payload: ShareDayPayload
    ) async throws -> ShortcutsOutputValue {
        switch output {
        case .summaryJSON, .summaryMarkdown:
            guard let data = payload.files.first(where: { $0.path == "\(payload.dayKey)/\(output.rawValue)" })?.data else {
                throw ShortcutsOutputError.buildFailed
            }
            return .text(String(decoding: data, as: UTF8.self))
        case .zip:
            try Task.checkCancellation()
            return .file(try await payload.zipData(), filename: payload.zipFilename)
        }
    }
}
