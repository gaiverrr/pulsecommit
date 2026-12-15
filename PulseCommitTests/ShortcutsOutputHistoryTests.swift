import XCTest
@testable import PulseCommit

@MainActor
final class ShortcutsOutputHistoryTests: XCTestCase {
    private func entry(
        sinks: [String],
        status: HistoryEntry.Status = .success,
        offset: TimeInterval,
        errorMessage: String? = nil,
        errorKind: String? = nil
    ) -> HistoryEntry {
        HistoryEntry(
            startedAt: Date(timeIntervalSince1970: 1_770_000_000 + offset),
            finishedAt: Date(timeIntervalSince1970: 1_770_000_001 + offset),
            status: status,
            sinks: sinks,
            daysCovered: ["2026-03-09"],
            errorMessage: errorMessage,
            errorKind: errorKind
        )
    }

    func test_recentExportEntriesSkipShortcutsRowsAndStillFillTheLimit() throws {
        let store = try HistoryStore.inMemory()
        try store.append(entry(sinks: ["github", "telegram"], offset: 0))
        try store.append(entry(sinks: ["webhook"], offset: 10))
        try store.append(entry(sinks: [], status: .failed, offset: 20, errorMessage: "no active sinks configured"))
        for (index, kind) in ShortcutsOutputKind.allCases.enumerated() {
            try store.append(entry(sinks: [kind.historySinkID], offset: 30 + TimeInterval(index)))
        }
        try store.append(entry(
            sinks: [ShortcutsOutputKind.zip.historySinkID],
            status: .failed,
            offset: 40,
            errorMessage: "x",
            errorKind: HistoryErrorKind.consentRequired
        ))

        XCTAssertEqual(try store.recentEntries(limit: 10).count, 7)
        let exports = try store.recentExportEntries(limit: 3)
        XCTAssertEqual(exports.map(\.sinks), [[], ["webhook"], ["github", "telegram"]])
        XCTAssertEqual(try store.recentExportEntries(limit: 1).first?.errorMessage, "no active sinks configured")
    }

    func test_exportConsumersReadOnlyExportRows() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in [
            "PulseCommit/UI/Home/HomeViewModel.swift",
            "PulseCommit/UI/Home/HomeContainerView.swift",
            "PulseCommit/Intents/IntentSupport.swift"
        ] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(source.contains("history.recentExportEntries(limit:"), path)
            XCTAssertFalse(source.contains("history.recentEntries(limit:"), path)
        }
        let history = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/UI/History/HistoryView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(history.contains("history.recentEntries(limit: 50)"), "History lists every row")
    }

    func test_rowAndDetailDescribeAShortcutsRun() throws {
        let success = HistoryEntrySnapshot(entry: entry(sinks: ["shortcuts:zip"], offset: 0))
        let row = HistoryRowModel.from(snapshot: success)
        XCTAssertEqual(row.summary, "returned ZIP for 2026-03-09 to Shortcuts")
        XCTAssertEqual(row.summaryDay, "2026-03-09")
        XCTAssertEqual(HistoryDetailView.daysMeta(for: success).label, "day")
        XCTAssertEqual(HistoryDetailView.daysMeta(for: success).value, "2026-03-09")
        XCTAssertEqual(
            HistoryDetailView.shareDayCaption(for: success),
            "Read from Health now with your current categories. It can differ from what this run returned."
        )
        XCTAssertEqual(row.sinkBadges, [.init(label: "Shortcuts · ZIP", ok: true, kind: "shortcuts")])
        XCTAssertNil(row.shortHash)
        XCTAssertEqual(HistoryDetailView.title(for: success), "Shortcuts output")
        XCTAssertEqual(
            HistoryDetailView.shortcutsArtifactNote,
            "> returned to the shortcut that ran the action; nothing was sent by Pulse Commit"
        )

        let failed = HistoryEntrySnapshot(entry: entry(
            sinks: ["shortcuts:summary.md"],
            status: .failed,
            offset: 0,
            errorMessage: "device locked: HealthKit data is protected and unavailable",
            errorKind: HistoryErrorKind.deviceLocked
        ))
        let failedRow = HistoryRowModel.from(snapshot: failed)
        XCTAssertEqual(failedRow.summary, "device locked: HealthKit data is protected and unavailable")
        XCTAssertEqual(failedRow.sinkBadges, [.init(label: "Shortcuts · summary.md", ok: false, kind: "shortcuts")])
        XCTAssertEqual(HistoryDetailView.title(for: failed), "Failure detail")

        let export = HistoryEntrySnapshot(entry: entry(sinks: ["github", "webhook"], offset: 0))
        XCTAssertEqual(HistoryRowModel.from(snapshot: export).summary, "exported 1 day")
        XCTAssertEqual(export.sinkDisplayNames, ["github", "webhook"])
        XCTAssertFalse(export.isShortcutsOutput)
        XCTAssertEqual(HistoryDetailView.title(for: export), "Commit detail")
        XCTAssertEqual(HistoryDetailView.daysMeta(for: export).label, "days")
        XCTAssertEqual(HistoryDetailView.daysMeta(for: export).value, "1")
        XCTAssertEqual(HistoryDetailView.shareDayCaption(for: export), HistoryDetailView.shareDayCaption)

        _ = HistoryDetailView(entry: success).body
        _ = HistoryRowView(model: row).body
    }
}
