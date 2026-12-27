import AppIntents
import XCTest
@testable import PulseCommit

private actor LateGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { await withCheckedContinuation { waiters.append($0) } }
    func open() {
        waiters.forEach { $0.resume() }
        waiters = []
    }
    var count: Int { waiters.count }
}

final class ShortcutsOutputIntentTests: XCTestCase {
    func test_existingIntentIdentifiersTitlesAndOptionValuesAreUnchanged() {
        XCTAssertEqual(ExportLastDayIntent.persistentIdentifier, "ExportLastDayIntent")
        XCTAssertEqual(ExportHealthDataIntent.persistentIdentifier, "ExportHealthDataIntent")
        XCTAssertEqual(BackfillRangeIntent.persistentIdentifier, "BackfillRangeIntent")
        XCTAssertEqual(String(describing: PulseCommitShortcuts.self), "PulseCommitShortcuts")
        XCTAssertEqual(String(localized: ExportLastDayIntent.title), "Export Last Day")
        XCTAssertEqual(String(localized: ExportHealthDataIntent.title), "Export Health Data")
        XCTAssertEqual(String(localized: BackfillRangeIntent.title), "Backfill Range")

        XCTAssertEqual(
            [WindowOption.today, .last1d, .last7d, .last30d].map(\.rawValue),
            ["today", "last1d", "last7d", "last30d"]
        )
        XCTAssertEqual(
            [DestinationOption.both, .githubOnly, .telegramOnly, .webhookOnly, .allEnabled].map(\.rawValue),
            ["both", "githubOnly", "telegramOnly", "webhookOnly", "allEnabled"]
        )
        XCTAssertEqual(String(describing: WindowOption.self), "WindowOption")
        XCTAssertEqual(String(describing: DestinationOption.self), "DestinationOption")
    }

    func test_getActionsSayTheyMustBeAllowedFirstAndKeepDayTappable() throws {
        XCTAssertEqual(
            String(localized: GetHealthDataIntent.description.descriptionText),
            "Returns one day of your selected Health categories as text for the next action. Pulse Commit sends nothing. Allow it first in Pulse Commit → Settings → Schedule via Shortcuts."
        )
        XCTAssertEqual(
            String(localized: GetHealthDataZIPIntent.description.descriptionText),
            "Returns one day of your selected Health categories as a ZIP file for the next action. Pulse Commit sends nothing. Allow it first in Pulse Commit → Settings → Schedule via Shortcuts."
        )
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/Intents/GetHealthDataIntent.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("Summary(\"Get \\(\\.$output) for \\(\\.$day): \\(\\.$date)\")"))
        XCTAssertTrue(source.contains("Summary(\"Get ZIP for \\(\\.$day): \\(\\.$date)\")"))
    }

    func test_appShortcutsKeepTheirPhrasesAndOrder() throws {
        XCTAssertEqual(PulseCommitShortcuts.appShortcuts.count, 3)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/Intents/BackfillRangeIntent.swift"),
            encoding: .utf8
        )
        let provider = try XCTUnwrap(source.range(of: "struct PulseCommitShortcuts: AppShortcutsProvider")).lowerBound
        let ordered = [
            "intent: ExportLastDayIntent()",
            "\"Export last day with \\(.applicationName)\"",
            "\"\\(.applicationName) export yesterday\"",
            "intent: ExportHealthDataIntent()",
            "\"Export health data with \\(.applicationName)\"",
            "\"\\(.applicationName) export window\"",
            "intent: BackfillRangeIntent()",
            "\"Backfill range with \\(.applicationName)\"",
            "\"\\(.applicationName) backfill\""
        ]
        var cursor = provider
        for needle in ordered {
            let found = try XCTUnwrap(source.range(of: needle, range: cursor..<source.endIndex), needle)
            cursor = found.upperBound
        }
        XCTAssertFalse(source[provider...].contains("GetHealthData"))
    }

    func test_newIntentsRunInTheBackgroundWithStableIdentifiersAndValues() {
        XCTAssertFalse(GetHealthDataIntent.openAppWhenRun)
        XCTAssertFalse(GetHealthDataZIPIntent.openAppWhenRun)
        XCTAssertEqual(GetHealthDataIntent.persistentIdentifier, "GetHealthDataIntent")
        XCTAssertEqual(GetHealthDataZIPIntent.persistentIdentifier, "GetHealthDataZIPIntent")
        XCTAssertEqual(String(localized: GetHealthDataIntent.title), "Get Health Data")
        XCTAssertEqual(String(localized: GetHealthDataZIPIntent.title), "Get Health Data ZIP")
        XCTAssertEqual(
            [HealthDataDayOption.today, .yesterday, .date].map(\.rawValue),
            ["today", "yesterday", "date"]
        )
        XCTAssertEqual(
            [HealthDataTextOutput.summaryJSON, .summaryMarkdown].map(\.rawValue),
            ["summaryJSON", "summaryMarkdown"]
        )
        XCTAssertEqual(HealthDataTextOutput.summaryJSON.kind, .summaryJSON)
        XCTAssertEqual(HealthDataTextOutput.summaryMarkdown.kind, .summaryMarkdown)
        XCTAssertEqual(GetHealthDataIntent().day, .yesterday)
        XCTAssertEqual(GetHealthDataIntent().output, .summaryJSON)
        XCTAssertNil(GetHealthDataIntent().date)
        XCTAssertEqual(GetHealthDataZIPIntent().day, .yesterday)
    }

    func test_historySinkIdsRoundTripAndStayStable() {
        XCTAssertEqual(
            ShortcutsOutputKind.allCases.map(\.historySinkID),
            ["shortcuts:summary.json", "shortcuts:summary.md", "shortcuts:zip"]
        )
        for kind in ShortcutsOutputKind.allCases {
            XCTAssertEqual(ShortcutsOutputKind(historySinkID: kind.historySinkID), kind)
            XCTAssertFalse(kind.historySinkID.contains(","), "sinks are stored comma-joined")
        }
        XCTAssertNil(ShortcutsOutputKind(historySinkID: "github"))
        XCTAssertNil(ShortcutsOutputKind(historySinkID: "shortcuts:other"))
        XCTAssertTrue(ShortcutsOutputKind.isHistorySinkID("shortcuts:other"))
        XCTAssertFalse(ShortcutsOutputKind.isHistorySinkID("webhook"))
    }

    func test_deadlineReturnsAValueThatArrivesInTime() async throws {
        let value = try await IntentDeadline.run(timeoutNanoseconds: 10_000_000_000) { 7 }
        XCTAssertEqual(value, 7)
    }

    func test_deadlineRethrowsTheOperationError() async {
        do {
            _ = try await IntentDeadline<Int>.run(timeoutNanoseconds: 10_000_000_000) {
                throw ShortcutsOutputError.deviceLocked
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ShortcutsOutputError, .deviceLocked)
        }
    }

    func test_deadlineDoesNotWaitForWorkThatIgnoresCancellation() async {
        let gate = LateGate()
        let started = Date()
        do {
            _ = try await IntentDeadline<Int>.run(timeoutNanoseconds: 100_000_000) {
                await gate.wait()
                return 1
            }
            XCTFail("expected the deadline")
        } catch {
            XCTAssertTrue(error is IntentDeadlineExceeded, String(describing: error))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        await gate.open()
    }

    func test_deadlineCancelsTheWork() async {
        do {
            _ = try await IntentDeadline<Int>.run(timeoutNanoseconds: 100_000_000) {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return 1
            }
            XCTFail("expected the deadline")
        } catch {
            XCTAssertTrue(error is IntentDeadlineExceeded, String(describing: error))
        }
    }
}
