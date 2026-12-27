import SwiftUI
import UIKit
import XCTest
@testable import HealthCore
@testable import PulseCommit

@MainActor
final class DayLedgerTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let github = HealthExportDestinationIdentity.github(owner: "octocat", repo: "health-fixture", branch: "main", subdir: "exports")
    private let telegram = HealthExportDestinationIdentity.telegram(chatID: "-1001234567890", messageThreadID: 42)
    private let webhook = HealthExportDestinationIdentity.webhook(scheme: "https", host: "agent.example.net", port: nil, pathSHA256: "abc")
    private var directory: URL!
    private var markerDefaults: UserDefaults!
    private var markerSuite = ""
    private var clock: LedgerClock!
    private var history: HistoryStore!
    private var gate: ExportRunGate!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DayLedgerTests-\(UUID().uuidString)")
        markerSuite = "DayLedgerTests-marker-\(UUID().uuidString)"
        markerDefaults = UserDefaults(suiteName: markerSuite)
        clock = LedgerClock(iso("2026-04-10T21:00:00Z"))
        history = try HistoryStore.inMemory()
        gate = ExportRunGate()
    }

    override func tearDown() async throws {
        setLedgerWritable(true)
        markerDefaults.removePersistentDomain(forName: markerSuite)
        try? FileManager.default.removeItem(at: directory)
    }

    private func setLedgerWritable(_ writable: Bool) {
        setLedgerPermissions(writable ? 0o755 : 0o555)
    }

    private func setLedgerPermissions(_ permissions: Int) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: fileURL.deletingLastPathComponent().path
        )
    }

    private var fileURL: URL { directory.appendingPathComponent("DayLedger/ledger-v1.json") }

    private func iso(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func makeStore() -> DayLedgerStore {
        let clock = clock!
        return DayLedgerStore(url: fileURL, defaults: markerDefaults, clock: { clock.now })
    }

    private func identity(_ sinkID: String) -> HealthExportDestinationIdentity {
        switch sinkID {
        case "telegram": return telegram
        case "webhook": return webhook
        default: return github
        }
    }

    private func address(_ sinkID: String) -> DayLedgerAddress {
        DayLedgerAddress(sinkID: sinkID, destination: identity(sinkID))
    }

    private func key(_ day: String, _ sinkID: String) -> DayLedgerKey {
        DayLedgerKey(day: day, address: address(sinkID))
    }

    private func makeOrchestrator(
        _ sinks: [any Sink],
        ledger: DayLedgerStore?,
        counters: [String: DeliveryRequestCounter] = [:],
        destinations: [String: HealthExportDestinationIdentity] = [:],
        onFetch: @escaping @Sendable () async -> Void = {},
        consent: @escaping Orchestrator.ConsentVerifier = { _, _ in true }
    ) -> Orchestrator {
        let now = clock.now
        let requirements = Dictionary(uniqueKeysWithValues: sinks.map { sink in
            (sink.id, ConsentRequirement(sinkID: sink.id, destination: destinations[sink.id] ?? identity(sink.id)))
        })
        return Orchestrator(
            windowResolver: ExportWindowResolver(timezone: utc),
            pipeline: SnapshotPipeline(
                registry: CategoryRegistry(categories: [LedgerDataCategory(onFetch: onFetch)]),
                timezone: utc,
                deviceName: "Fixture iPhone",
                appVersion: "1.0.0",
                clock: { now }
            ),
            sinks: sinks,
            historyStore: history,
            clock: { now },
            runGate: gate,
            consentRequirements: requirements,
            consentVerifier: consent,
            dayLedger: ledger,
            requestCounters: counters
        )
    }

    private func request(_ mode: ExportRequest.Mode, _ sinks: Set<String>) -> ExportRequest {
        ExportRequest(mode: mode, enabledCategoryIds: ["steps"], enabledSinkIds: sinks)
    }

    private func gaps(_ ledger: DayLedgerStore, _ sinkIDs: [String]) async -> [DayLedgerGap] {
        await ledger.gaps(for: sinkIDs.map(address), now: clock.now, timezone: utc)
    }

    private func record(_ ledger: DayLedgerStore, _ key: DayLedgerKey, _ outcome: DayLedgerOutcome, at date: String) async {
        let previous = clock.now
        clock.now = iso(date)
        await ledger.begin(key)
        await ledger.settle(key, outcome: outcome)
        clock.now = previous
    }

    func test_gitHubFailedTelegramConfirmedYesterday_bothConfirmedToday_offersOnlyYesterdayGitHub() async throws {
        let ledger = makeStore()
        let githubSink = LedgerSink("github")
        let telegramSink = LedgerSink("telegram")
        await githubSink.fail("2026-04-10", with: LedgerStubFailure())
        let first = await makeOrchestrator([githubSink, telegramSink], ledger: ledger)
            .run(request(.todayLive, ["github", "telegram"]))
        XCTAssertEqual(first, .failed)

        clock.now = iso("2026-04-11T21:00:00Z")
        let second = await makeOrchestrator([githubSink, telegramSink], ledger: ledger)
            .run(request(.todayLive, ["github", "telegram"]))
        XCTAssertEqual(second, .success)

        let offered = await gaps(ledger, ["github", "telegram"])
        XCTAssertEqual(offered, [DayLedgerGap(key: key("2026-04-10", "github"), reason: .unknown)])
    }

    func test_noRunYesterday_offersYesterdayForTrackedAddress() async {
        let ledger = makeStore()
        let status = await makeOrchestrator([LedgerSink("telegram")], ledger: ledger).run(request(.todayLive, ["telegram"]))
        XCTAssertEqual(status, .success)
        clock.now = iso("2026-04-12T08:00:00Z")
        let offered = await gaps(ledger, ["telegram"])
        XCTAssertEqual(offered, [DayLedgerGap(key: key("2026-04-11", "telegram"), reason: .notRecorded)])
    }

    func test_firstEverFailure_isOfferedWithoutAnyEarlierConfirmation() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-09", "github"), .failed, at: "2026-04-09T21:00:00Z")
        let offered = await gaps(ledger, ["github"])
        XCTAssertEqual(offered.map(\.reason), [.failed])
    }

    func test_weekLongAbsence_offersOnlyExplicitRecords() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-01", "github"), .confirmed(partial: true), at: "2026-04-01T21:00:00Z")
        let absent = await gaps(ledger, ["github"])
        XCTAssertEqual(absent, [])
        await record(ledger, key("2026-04-02", "github"), .confirmed(partial: true), at: "2026-04-02T21:00:00Z")
        let present = await gaps(ledger, ["github"])
        XCTAssertEqual(present.map(\.reason), [.notRecorded])
    }

    func test_newDestinationWithBackfillToday_offersNothing() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-08", "telegram"), .confirmed(partial: false), at: "2026-04-10T09:00:00Z")
        let offered = await gaps(ledger, ["telegram"])
        XCTAssertEqual(offered, [])
    }

    func test_reexportTodayKeepsTheFirstConfirmationTime() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-08", "telegram"), .confirmed(partial: true), at: "2026-04-08T21:00:00Z")
        await record(ledger, key("2026-04-08", "telegram"), .confirmed(partial: false), at: "2026-04-10T09:00:00Z")
        let offered = await gaps(ledger, ["telegram"])
        XCTAssertEqual(offered.map(\.reason), [.notRecorded])
    }

    func test_changedAddress_offersNothing() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-08", "github"), .confirmed(partial: true), at: "2026-04-08T21:00:00Z")
        await record(ledger, key("2026-04-09", "github"), .failed, at: "2026-04-09T21:00:00Z")
        let changed = DayLedgerAddress(
            sinkID: "github",
            destination: .github(owner: "octocat", repo: "health-fixture", branch: "main", subdir: "other")
        )
        let offered = await ledger.gaps(for: [changed], now: clock.now, timezone: utc)
        XCTAssertEqual(offered, [])
        let original = await gaps(ledger, ["github"])
        XCTAssertEqual(original.count, 1)
    }

    func test_partialDayCountsAsDelivered() async {
        let ledger = makeStore()
        _ = await makeOrchestrator([LedgerSink("github")], ledger: ledger).run(request(.todayLive, ["github"]))
        let outcome = await ledger.outcome(for: key("2026-04-10", "github"))
        XCTAssertEqual(outcome, .confirmed(partial: true))
        clock.now = iso("2026-04-11T08:00:00Z")
        let offered = await gaps(ledger, ["github"])
        XCTAssertEqual(offered, [])
        _ = await makeOrchestrator([LedgerSink("github")], ledger: ledger).run(request(.lastDayOnly, ["github"]))
        let full = await ledger.outcome(for: key("2026-04-10", "github"))
        XCTAssertEqual(full, .confirmed(partial: false))
    }

    func test_dismissedDayStaysHiddenAfterRelaunch() async {
        let ledger = makeStore()
        await record(ledger, key("2026-04-09", "github"), .failed, at: "2026-04-09T21:00:00Z")
        await ledger.dismiss(key("2026-04-09", "github"))
        let now = await gaps(ledger, ["github"])
        let later = await gaps(makeStore(), ["github"])
        XCTAssertEqual(now, [])
        XCTAssertEqual(later, [])
    }

    func test_leftoverSendingReadsAsUnknownAndSurvivesALaterFailure() async {
        let day = key("2026-04-09", "github")
        await makeStore().begin(day)
        let relaunched = makeStore()
        let afterCrash = await relaunched.outcome(for: day)
        XCTAssertEqual(afterCrash, .unknown)
        await relaunched.begin(day)
        await relaunched.settle(day, outcome: .failed)
        let afterFailure = await relaunched.outcome(for: day)
        XCTAssertEqual(afterFailure, .unknown)
        await relaunched.begin(day)
        await relaunched.settle(day, outcome: .confirmed(partial: false))
        let afterSuccess = await relaunched.outcome(for: day)
        XCTAssertEqual(afterSuccess, .confirmed(partial: false))
    }

    func test_confirmedIsNotOverwrittenByWeakerResults() async {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        await record(ledger, day, .confirmed(partial: false), at: "2026-04-10T01:00:00Z")
        for weaker in [DayLedgerOutcome.failed, .unknown, .confirmed(partial: true)] {
            await ledger.begin(day)
            let duringCrash = await makeStore().outcome(for: day)
            XCTAssertEqual(duringCrash, .confirmed(partial: false))
            await ledger.settle(day, outcome: weaker)
            let kept = await ledger.outcome(for: day)
            XCTAssertEqual(kept, .confirmed(partial: false))
        }
    }

    func test_recordsOlderThanSixtyDaysArePruned() async {
        let ledger = makeStore()
        let old = key("2026-04-09", "github")
        await record(ledger, old, .confirmed(partial: false), at: "2026-04-10T01:00:00Z")
        clock.now = iso("2026-07-01T12:00:00Z")
        await record(ledger, key("2026-06-30", "github"), .failed, at: "2026-07-01T12:00:00Z")
        let relaunched = makeStore()
        let pruned = await relaunched.outcome(for: old)
        let kept = await relaunched.outcome(for: key("2026-06-30", "github"))
        XCTAssertNil(pruned)
        XCTAssertEqual(kept, .failed)
    }

    func test_readingRemovesRecordsOlderThanSixtyDaysFromTheFile() async throws {
        let ledger = makeStore()
        await record(ledger, key("2026-04-09", "github"), .failed, at: "2026-04-09T21:00:00Z")
        await ledger.dismiss(key("2026-04-08", "github"))
        clock.now = iso("2026-06-08T12:00:00Z")
        _ = await gaps(makeStore(), ["github"])
        let kept = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(kept.contains("2026-04-09"))

        clock.now = iso("2026-07-09T12:00:00Z")
        setLedgerWritable(false)
        let blocked = makeStore()
        let hidden = await gaps(blocked, ["github"])
        XCTAssertEqual(hidden, [])
        let expired = await blocked.outcome(for: key("2026-04-09", "github"))
        XCTAssertNil(expired)

        setLedgerWritable(true)
        _ = await gaps(makeStore(), ["github"])
        let pruned = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(pruned.contains("2026-04-0"))
        XCTAssertTrue(pruned.contains("\"version\":1"))

        let longRunning = makeStore()
        await record(longRunning, key("2026-07-08", "github"), .failed, at: "2026-07-09T12:00:00Z")
        clock.now = iso("2026-10-07T12:00:00Z")
        _ = await gaps(longRunning, ["github"])
        let later = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(later.contains("2026-07-08"))
    }

    func test_fileContainsNoAddressOrHealthData() async throws {
        let sinks = [LedgerSink("github"), LedgerSink("telegram"), LedgerSink("webhook")]
        await sinks[0].fail("2026-04-10", with: LedgerStubFailure())
        _ = await makeOrchestrator(sinks, ledger: makeStore()).run(request(.todayLive, ["github", "telegram", "webhook"]))
        let text = String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
        XCTAssertTrue(text.contains("2026-04-10"))
        for secret in [
            "octocat", "health-fixture", "exports", "1001234567890", "agent.example.net", "abc\"",
            "steps", "777123", "Fixture", "count", "refused", "fixture-secret", "ref-"
        ] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(root.keys), ["version", "records", "dismissed"])
        for item in try XCTUnwrap(root["records"] as? [[String: Any]]) {
            XCTAssertTrue(Set(item.keys).isSubset(of: ["key", "state", "partial", "firstConfirmedAt"]))
        }
        XCTAssertEqual(try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func test_fingerprintIsStableAndSeparatesFields() {
        XCTAssertEqual(
            HealthExportDestinationIdentity.telegram(chatID: "1", messageThreadID: nil).ledgerFingerprint,
            HealthExportDestinationIdentity.telegram(chatID: "1", messageThreadID: nil).ledgerFingerprint
        )
        let distinct: [HealthExportDestinationIdentity] = [
            .github(owner: "a", repo: "bc", branch: "m", subdir: ""),
            .github(owner: "ab", repo: "c", branch: "m", subdir: ""),
            .telegram(chatID: "1", messageThreadID: nil),
            .telegram(chatID: "1", messageThreadID: 1),
            .webhook(scheme: "https", host: "h", port: nil, pathSHA256: "p"),
            .webhook(scheme: "https", host: "h", port: 443, pathSHA256: "p")
        ]
        XCTAssertEqual(Set(distinct.map(\.ledgerFingerprint)).count, distinct.count)
        XCTAssertEqual(
            github.ledgerFingerprint,
            "de7d2ca1f6978de429a7d521c8a2621440291b289d4c50998ec110df1f22147e"
        )
    }

    func test_unreadableFileDoesNotAffectTheRun() async throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("not a ledger".utf8)
        try damaged.write(to: fileURL)
        let ledger = makeStore()
        let status = await makeOrchestrator([LedgerSink("github")], ledger: ledger).run(request(.todayLive, ["github"]))
        XCTAssertEqual(status, .success)
        XCTAssertNotNil(try history.cursor())
        clock.now = iso("2026-04-12T08:00:00Z")
        let offered = await gaps(ledger, ["github"])
        XCTAssertEqual(offered, [])
        XCTAssertEqual(try Data(contentsOf: fileURL), damaged)
        await ledger.reset()
        await record(ledger, key("2026-04-11", "github"), .failed, at: "2026-04-11T21:00:00Z")
        let recovered = await gaps(ledger, ["github"])
        XCTAssertEqual(recovered.count, 1)
    }

    func test_unwritableFileHidesTheRowAndKeepsTheRun() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent("DayLedger"))
        let ledger = makeStore()
        let sink = LedgerSink("github")
        await sink.fail("2026-04-09", with: LedgerStubFailure())
        let failed = await makeOrchestrator([sink], ledger: ledger).run(request(.lastDayOnly, ["github"]))
        let succeeded = await makeOrchestrator([sink], ledger: ledger).run(request(.todayLive, ["github"]))
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(succeeded, .success)
        let offered = await gaps(ledger, ["github"])
        XCTAssertEqual(offered, [])
    }

    func test_resetClearsLedgerWithHistory() async throws {
        let ledger = makeStore()
        let container = makeContainer(ledger: ledger) { _ in self.makeOrchestrator([], ledger: ledger) }
        await record(ledger, key("2026-04-09", "github"), .failed, at: "2026-04-09T21:00:00Z")
        try history.append(HistoryEntry(startedAt: clock.now, finishedAt: clock.now, status: .success, sinks: ["github"], daysCovered: []))
        await ledger.begin(key("2026-04-10", "github"))

        await container.clearHistoryAndDayLedger()
        await ledger.settle(key("2026-04-10", "github"), outcome: .failed)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try history.recentEntries(limit: 5).count, 0)
        let cleared = await ledger.outcome(for: key("2026-04-09", "github"))
        let late = await ledger.outcome(for: key("2026-04-10", "github"))
        XCTAssertNil(cleared)
        XCTAssertNil(late)
    }

    func test_oneFailingSinkDoesNotCancelTheOther_andStopsBeforeTheNextDay() async throws {
        let ledger = makeStore()
        let failing = LedgerSink("github")
        let slow = LedgerSink("telegram")
        await failing.fail("2026-04-08", with: LedgerStubFailure())
        await slow.hold()
        let cursor = iso("2026-04-08T00:00:00Z")
        try history.setCursor(cursor)
        let orchestrator = makeOrchestrator([failing, slow], ledger: ledger)
        let run = Task { await orchestrator.runResult(self.request(.incremental, ["github", "telegram"])) }
        await slow.waitUntilStarted()
        while await ledger.outcome(for: key("2026-04-08", "github")) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        await slow.release()
        let result = await run.value

        XCTAssertEqual(result.status, .failed)
        let failingDays = await failing.deliveredDays()
        let slowDays = await slow.deliveredDays()
        XCTAssertEqual(failingDays, ["2026-04-08"])
        XCTAssertEqual(slowDays, ["2026-04-08"])
        let confirmed = await ledger.outcome(for: key("2026-04-08", "telegram"))
        XCTAssertEqual(confirmed, .confirmed(partial: false))
        let untouched = await ledger.outcome(for: key("2026-04-09", "telegram"))
        XCTAssertNil(untouched)
        let entry = try XCTUnwrap(history.recentEntries(limit: 1).first)
        XCTAssertEqual(entry.daysCovered, ["2026-04-08"])
        XCTAssertEqual(entry.errorMessage, "sink failed: stub refused token fixture-secret")
        XCTAssertEqual(try history.cursor(), cursor)
        let failed = await ledger.outcome(for: key("2026-04-08", "github"))
        XCTAssertEqual(failed, .unknown)
    }

    func test_revocationDuringDelivery_letsTheAuthorizedSiblingFinishTheDay() async throws {
        let ledger = makeStore()
        let revoked = LedgerSink("github")
        let slow = LedgerSink("telegram")
        await revoked.fail("2026-04-08", with: HealthExportAuthorizationError.consentRequired)
        await slow.hold()
        let cursor = iso("2026-04-08T00:00:00Z")
        try history.setCursor(cursor)
        let orchestrator = makeOrchestrator([revoked, slow], ledger: ledger)
        let run = Task { await orchestrator.runResult(self.request(.incremental, ["github", "telegram"])) }
        await slow.waitUntilStarted()
        while await ledger.outcome(for: key("2026-04-08", "github")) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await slow.release()
        let result = await run.value

        XCTAssertEqual(result.status, .failed)
        let revokedDays = await revoked.deliveredDays()
        let slowDays = await slow.deliveredDays()
        XCTAssertEqual(revokedDays, ["2026-04-08"])
        XCTAssertEqual(slowDays, ["2026-04-08"])
        let confirmed = await ledger.outcome(for: key("2026-04-08", "telegram"))
        let interrupted = await ledger.outcome(for: key("2026-04-08", "github"))
        XCTAssertEqual(confirmed, .confirmed(partial: false))
        XCTAssertEqual(interrupted, .unknown)
        let entry = try XCTUnwrap(history.recentEntries(limit: 1).first)
        XCTAssertEqual(entry.errorKind, HistoryErrorKind.consentRequired)
        XCTAssertEqual(entry.daysCovered, ["2026-04-08"])
        XCTAssertEqual(try history.cursor(), cursor)
    }

    func test_simultaneousErrors_followThePrecedence() async throws {
        let telegramSink = LedgerSink("telegram")
        let githubSink = LedgerSink("github")
        await telegramSink.fail("2026-04-09", with: LedgerStubFailure())
        await githubSink.fail("2026-04-09", with: GitHubAuthError.sessionExpired)
        _ = await makeOrchestrator([telegramSink, githubSink], ledger: makeStore())
            .run(request(.lastDayOnly, ["github", "telegram"]))
        let expired = try XCTUnwrap(history.recentEntries(limit: 1).first)
        XCTAssertEqual(expired.errorKind, HistoryErrorKind.sessionExpired)
        XCTAssertEqual(
            expired.errorMessage,
            "sink failed: Your GitHub session expired. Reconnect to continue.\nsink failed: stub refused token fixture-secret"
        )

        clock.now = clock.now.addingTimeInterval(60)
        await telegramSink.fail("2026-04-09", with: HealthExportAuthorizationError.consentRequired)
        _ = await makeOrchestrator([telegramSink, githubSink], ledger: makeStore())
            .run(request(.lastDayOnly, ["github", "telegram"]))
        let revoked = try XCTUnwrap(history.recentEntries(limit: 1).first)
        XCTAssertEqual(revoked.errorKind, HistoryErrorKind.consentRequired)
        XCTAssertEqual(revoked.daysCovered, ["2026-04-09"])
        XCTAssertNil(try history.cursor())
    }

    private func deliver(
        _ sink: any Sink,
        counter: DeliveryRequestCounter
    ) async -> DayLedgerOutcome? {
        let ledger = DayLedgerStore(url: nil, clock: { [clock] in clock!.now })
        let status = await makeOrchestrator([sink], ledger: ledger, counters: [sink.id: counter])
            .run(request(.lastDayOnly, [sink.id]))
        XCTAssertEqual(status, .failed)
        return await ledger.outcome(for: key("2026-04-09", sink.id))
    }

    private func telegramOutcome(
        authorized: Int = .max,
        _ handler: @escaping LedgerURLProtocol.Handler
    ) async -> DayLedgerOutcome? {
        let counter = DeliveryRequestCounter()
        let sink = TelegramSink(
            credentials: TelegramCredentials(botToken: "fixture", chatID: "-1001234567890", verbosity: .standard),
            session: LedgerURLProtocol.session(handler),
            authorizePayload: { await counter.counting { counter.count < authorized } }
        )
        return await deliver(sink, counter: counter)
    }

    func test_telegramOutcomes() async {
        let accepted = #"{"ok":true,"result":{"message_id":1}}"#
        let refused = #"{"ok":false,"error_code":400,"description":"Bad Request: chat not found"}"#
        let isMessage: (URLRequest) -> Bool = { $0.url?.path.hasSuffix("/sendMessage") == true }

        let refusedFirst = await telegramOutcome { _ in .success((400, refused)) }
        XCTAssertEqual(refusedFirst, .failed)
        let offline = await telegramOutcome { _ in .failure(URLError(.notConnectedToInternet)) }
        XCTAssertEqual(offline, .failed)
        let notAuthorized = await telegramOutcome(authorized: 0) { _ in .success((200, accepted)) }
        XCTAssertEqual(notAuthorized, .failed)

        let timeout = await telegramOutcome { _ in .failure(URLError(.timedOut)) }
        XCTAssertEqual(timeout, .unknown)
        let serverError = await telegramOutcome { _ in .success((502, "")) }
        XCTAssertEqual(serverError, .unknown)
        let unreadable = await telegramOutcome { _ in .success((200, "garbage")) }
        XCTAssertEqual(unreadable, .unknown)
        let zipRefused = await telegramOutcome { isMessage($0) ? .success((200, accepted)) : .success((413, refused)) }
        XCTAssertEqual(zipRefused, .unknown)
        let zipOffline = await telegramOutcome { isMessage($0) ? .success((200, accepted)) : .failure(URLError(.notConnectedToInternet)) }
        XCTAssertEqual(zipOffline, .unknown)
        let revokedAfterMessage = await telegramOutcome(authorized: 1) { _ in .success((200, accepted)) }
        XCTAssertEqual(revokedAfterMessage, .unknown)
        XCTAssertEqual(LedgerURLProtocol.requests.count, 1)
    }

    func test_localFailureAfterAnAcceptedChunkIsUnknown() {
        let zipFailure = CocoaError(.fileWriteUnknown)
        XCTAssertEqual(DeliveryOutcomeClassifier.outcome(of: zipFailure, requestsSent: 1), .unknown)
        XCTAssertEqual(DeliveryOutcomeClassifier.outcome(of: zipFailure, requestsSent: 0), .failed)
        XCTAssertEqual(DeliveryOutcomeClassifier.outcome(of: TelegramSinkError.httpError(statusCode: 400, body: nil), requestsSent: nil), .unknown)
    }

    private func gitHubOutcome(
        authorized: Int = .max,
        _ handler: @escaping LedgerURLProtocol.Handler
    ) async -> DayLedgerOutcome? {
        let counter = DeliveryRequestCounter()
        let sink = GitHubSink(
            credentialProvider: StaticCredentialProvider(token: "fixture", owner: "octocat", repo: "health-fixture", branch: "main"),
            session: LedgerURLProtocol.session(handler),
            authorizePayload: { await counter.counting { counter.count < authorized } }
        )
        return await deliver(sink, counter: counter)
    }

    private nonisolated static func gitHubReply(_ request: URLRequest) -> (Int, String) {
        let path = request.url?.path ?? ""
        switch request.httpMethod {
        case "GET" where path.hasSuffix("/git/ref/heads/main"):
            return (200, #"{"ref":"refs/heads/main","object":{"sha":"parent","type":"commit","url":"u"}}"#)
        case "GET":
            return (200, #"{"sha":"parent","tree":{"sha":"base","url":"u"}}"#)
        case "PATCH":
            return (200, #"{"ref":"refs/heads/main","object":{"sha":"commit","type":"commit","url":"u"}}"#)
        default:
            return (201, #"{"sha":"object","url":"u","html_url":"https://github.com/o/r/commit/object"}"#)
        }
    }

    func test_gitHubOutcomes() async {
        let offline = await gitHubOutcome { _ in .failure(URLError(.notConnectedToInternet)) }
        XCTAssertEqual(offline, .failed)
        let expired = await gitHubOutcome { _ in .success((401, "")) }
        XCTAssertEqual(expired, .failed)
        let revoked = await gitHubOutcome(authorized: 0) { .success(Self.gitHubReply($0)) }
        XCTAssertEqual(revoked, .failed)

        let patchTimeout = await gitHubOutcome {
            $0.httpMethod == "PATCH" ? .failure(URLError(.timedOut)) : .success(Self.gitHubReply($0))
        }
        XCTAssertEqual(patchTimeout, .unknown)
        let patchUnreadable = await gitHubOutcome {
            $0.httpMethod == "PATCH" ? .success((200, "garbage")) : .success(Self.gitHubReply($0))
        }
        XCTAssertEqual(patchUnreadable, .unknown)
    }

    func test_gitHubFailureAfterTheBootstrapWriteIsUnknown() async {
        let outcome = await gitHubOutcome { request in
            if request.httpMethod == "PUT" {
                return .success((201, #"{"content":{"sha":"seed"},"commit":{"sha":"seed"}}"#))
            }
            return .success((409, #"{"message":"Git Repository is empty."}"#))
        }
        XCTAssertTrue(LedgerURLProtocol.requests.contains { $0.hasPrefix("PUT ") })
        XCTAssertEqual(outcome, .unknown)
    }

    private func webhookOutcome(
        authorized: Int = .max,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { _ in },
        _ handler: @escaping LedgerURLProtocol.Handler
    ) async throws -> DayLedgerOutcome? {
        let counter = DeliveryRequestCounter()
        let sink = WebhookDestinationSink(sink: WebhookSink(
            configuration: try WebhookConfiguration(endpoint: URL(string: "https://agent.example.net/hook")!, token: nil),
            session: LedgerURLProtocol.session(handler),
            minimumInterval: 0,
            sleep: sleep,
            authorizePayload: { await counter.counting { counter.count < authorized } }
        ))
        return await deliver(sink, counter: counter)
    }

    func test_webhookOutcomes() async throws {
        let refused = try await webhookOutcome { _ in .success((401, "")) }
        XCTAssertEqual(refused, .failed)
        let notSent = try await webhookOutcome(authorized: 0) { _ in .success((200, "")) }
        XCTAssertEqual(notSent, .failed)

        let redirect = try await webhookOutcome { _ in .success((302, "")) }
        XCTAssertEqual(redirect, .unknown)
        let serverError = try await webhookOutcome { _ in .success((500, "")) }
        XCTAssertEqual(serverError, .unknown)
        let timeoutThenRefused = try await webhookOutcome { _ in
            LedgerURLProtocol.requests.count == 1 ? .failure(URLError(.timedOut)) : .success((401, ""))
        }
        XCTAssertEqual(LedgerURLProtocol.requests.count, 2)
        XCTAssertEqual(timeoutThenRefused, .unknown)
        let timeoutThenRevoked = try await webhookOutcome(authorized: 1) { _ in .failure(URLError(.timedOut)) }
        XCTAssertEqual(timeoutThenRevoked, .unknown)
        let timeoutThenCancelled = try await webhookOutcome(sleep: { _ in throw CancellationError() }) { _ in
            .failure(URLError(.timedOut))
        }
        XCTAssertEqual(LedgerURLProtocol.requests.count, 1)
        XCTAssertEqual(timeoutThenCancelled, .unknown)
    }

    private func makeContainer(
        ledger: DayLedgerStore,
        factory: @escaping @MainActor (AppContainer) async -> Orchestrator
    ) -> AppContainer {
        let defaults = UserDefaults(suiteName: "DayLedgerTests-\(UUID().uuidString)")!
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = ["steps"]
        preferences.telegramExportEnabled = true
        preferences.telegramThreadId = 42
        preferences.githubExportEnabled = true
        preferences.githubOwner = "octocat"
        preferences.githubRepo = "health-fixture"
        preferences.githubBranch = "main"
        preferences.githubSubdir = "exports"
        return AppContainer(
            secrets: InMemorySecretsStore(credentials),
            preferences: preferences,
            history: history,
            healthStore: HealthStoreClient(),
            registry: CategoryRegistry(categories: []),
            consentStore: HealthExportConsentStore(defaults: defaults),
            dayLedger: ledger,
            automaticWorkoutConsentStore: AutomaticWorkoutConsentStore(defaults: defaults),
            automaticWorkoutWebhookConsentStore: AutomaticWorkoutWebhookConsentStore(defaults: defaults),
            orchestratorFactory: factory
        )
    }

    private var credentials: [String: String] {
        let expiry = Date(timeIntervalSinceNow: 86_400)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let tokens = StoredTokens(accessToken: "fixture", refreshToken: nil, accessExpiresAt: expiry, refreshExpiresAt: expiry)
        return [
            "tg_bot_token": "fixture",
            "tg_chat_id": "-1001234567890",
            KeychainTokenVault.storageKey: String(decoding: (try? encoder.encode(tokens)) ?? Data(), as: UTF8.self)
        ]
    }

    private final class RequestLog {
        var requests: [ExportRequest] = []
    }

    private final class FixtureHooks {
        var onFetch: @MainActor () async -> Void = {}
        var onLoad: @MainActor () async -> Void = {}
    }

    private struct SendFixture {
        let hooks: FixtureHooks
        let log: RequestLog
        let container: AppContainer
        let viewModel: HomeViewModel
        let model: DayGapModel
        let ledger: DayLedgerStore
        let telegram: LedgerSink
        let github: LedgerSink
    }

    private func makeSendFixture(consentGiven: Bool = true) async -> SendFixture {
        let ledger = makeStore()
        let telegramSink = LedgerSink("telegram")
        let githubSink = LedgerSink("github")
        let hooks = FixtureHooks()
        let container = makeContainer(ledger: ledger) { container in
            let current = await container.currentConsentScope(for: .telegram)?.destination ?? self.telegram
            let consentStore = container.consentStore
            return self.makeOrchestrator(
                [telegramSink, githubSink],
                ledger: ledger,
                destinations: ["telegram": current],
                onFetch: { await hooks.onFetch() },
                consent: { requirement, categories in
                    let enabled = await MainActor.run { container.preferences.enabledCategoryIds }
                    return enabled == categories && consentStore.hasCurrentConsent(for: requirement.scope(for: categories))
                }
            )
        }
        for kind in [HealthExportDestinationKind.github, .telegram] where consentGiven || kind == .github {
            if let scope = await container.currentConsentScope(for: kind) { container.consentStore.accept(scope) }
        }
        let configured = await IntentRunner.configuredSinkIds(container)
        XCTAssertEqual(configured, ["github", "telegram"])
        let log = RequestLog()
        let viewModel = HomeViewModel(
            runRequest: { request, progress in
                log.requests.append(request)
                return await container.orchestratorFactory().runResult(request, progress: progress)
            },
            enabledCategoryIds: { container.preferences.enabledCategoryIds },
            enabledSinkIds: { await IntentRunner.configuredSinkIds(container) },
            recentHistory: {
                ((try? container.history.recentExportEntries(limit: 20)) ?? []).map {
                    HomeHistorySnapshot(status: $0.status, errorMessage: $0.errorMessage, errorKind: $0.errorKind)
                }
            },
            consentPreflight: { await container.orchestratorFactory().missingConsentScopes(for: $0) },
            acceptConsent: { await container.acceptConsentIfCurrent($0) }
        )
        let clock = clock!
        let utc = utc
        let model = DayGapModel(
            generation: { await ledger.generation },
            load: {
                await hooks.onLoad()
                return await container.dayGaps(retaining: $0, now: clock.now, timezone: utc)
            },
            send: { await viewModel.sendGap($0, timezone: utc) },
            dismiss: { await ledger.dismiss($0) }
        )
        viewModel.gapSendFinished = { await model.finished($0, $1) }
        viewModel.consentRestored = { await model.refresh() }
        return SendFixture(
            hooks: hooks,
            log: log,
            container: container, viewModel: viewModel, model: model,
            ledger: ledger, telegram: telegramSink, github: githubSink
        )
    }

    func test_sendDeliversTheDisplayedDayAfterMidnightAndKeepsTheCursor() async throws {
        let fixture = await makeSendFixture()
        let cursor = iso("2026-04-07T00:00:00Z")
        try history.setCursor(cursor)
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)

        clock.now = iso("2026-04-11T00:05:00Z")
        await fixture.model.send(gap)

        let days = await fixture.telegram.deliveredDays()
        let others = await fixture.github.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09"])
        XCTAssertEqual(others, [])
        assertPinned(fixture, count: 1)
        XCTAssertEqual(try history.cursor(), cursor)
        let outcome = await fixture.ledger.outcome(for: gap.key)
        XCTAssertEqual(outcome, .confirmed(partial: false))
    }

    func test_failedSendReturnsToTheRowAndRetriesTheSameDayAfterMidnight() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.telegram.fail("2026-04-09", with: LedgerStubFailure())
        await fixture.model.refresh()
        clock.now = iso("2026-04-11T00:05:00Z")
        await fixture.model.send(try XCTUnwrap(fixture.model.gaps.first))

        XCTAssertEqual(fixture.viewModel.phase, .idle)
        XCTAssertEqual(fixture.model.failedKey, key("2026-04-09", "telegram"))
        let row = try XCTUnwrap(fixture.model.gaps.first)
        XCTAssertEqual(row, DayLedgerGap(key: key("2026-04-09", "telegram"), reason: .unknown))

        await fixture.telegram.fail("2026-04-09", with: nil)
        await fixture.model.send(row)
        XCTAssertEqual(fixture.model.awaitingConfirmation, row)
        let before = await fixture.telegram.deliveredDays()
        XCTAssertEqual(before.count, 1)
        await fixture.model.sendAgain(row)
        let after = await fixture.telegram.deliveredDays()
        let others = await fixture.github.deliveredDays()
        XCTAssertEqual(after, ["2026-04-09", "2026-04-09"])
        XCTAssertEqual(others, [])
        assertPinned(fixture, count: 2)
        XCTAssertNil(fixture.model.failedKey)
        XCTAssertFalse(fixture.model.gaps.contains { $0.key == row.key })
    }

    func test_changedDestinationBetweenRenderingAndTapping_sendsNothing() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        fixture.container.preferences.telegramThreadId = 7

        await fixture.model.send(gap)
        XCTAssertNil(fixture.viewModel.pendingConsentScope)
        XCTAssertEqual(fixture.model.gaps, [])

        let scope = await fixture.container.currentConsentScope(for: .telegram)
        fixture.container.consentStore.accept(try XCTUnwrap(scope))
        await fixture.model.send(gap)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, [])
        XCTAssertEqual(try history.recentEntries(limit: 5).count, 0)
    }

    func test_shortcutCompletedBetweenRenderingAndTapping_sendsNothing() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        let shortcut = await fixture.container.orchestratorFactory().run(request(.lastDayOnly, ["telegram"]))
        XCTAssertEqual(shortcut, .success)

        await fixture.model.send(gap)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09"])
        XCTAssertEqual(fixture.model.gaps, [])
        XCTAssertEqual(fixture.viewModel.phase, .idle)
        XCTAssertEqual(fixture.model.notSentKey, gap.key)
        await fixture.model.refresh()
        XCTAssertEqual(fixture.model.notSentKey, gap.key)
        fixture.model.dismissNotSent()
        XCTAssertNil(fixture.model.notSentKey)
    }

    func test_dayThatBecameUnknownOrDismissedOrBusyIsNotSentWithoutAsking() async throws {
        let fixture = await makeSendFixture()
        let day = key("2026-04-09", "telegram")
        await record(fixture.ledger, day, .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        await record(fixture.ledger, day, .unknown, at: "2026-04-10T10:00:00Z")
        await fixture.model.send(gap)
        XCTAssertEqual(fixture.model.awaitingConfirmation?.key, day)

        let begun = await gate.tryBegin()
        XCTAssertTrue(begun)
        await fixture.model.sendAgain(gap)
        await gate.end()
        await fixture.ledger.dismiss(day)
        await fixture.model.sendAgain(gap)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, [])
        XCTAssertEqual(try history.recentEntries(limit: 5).count, 0)
    }

    func test_consentSheetKeepsTheGapRequest() async throws {
        let fixture = await makeSendFixture(consentGiven: false)
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        await fixture.model.send(try XCTUnwrap(fixture.model.gaps.first))
        XCTAssertNotNil(fixture.viewModel.pendingConsentScope)
        clock.now = iso("2026-04-11T00:05:00Z")
        await fixture.viewModel.allowPendingConsent()
        let days = await fixture.telegram.deliveredDays()
        let others = await fixture.github.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09"])
        XCTAssertEqual(others, [])
        assertPinned(fixture, count: 1)
    }

    func test_consentInterruptedMidDelivery_asksAgainAndNeverTouchesTheConfirmedDestination() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await record(fixture.ledger, key("2026-04-09", "github"), .confirmed(partial: true), at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        let consentStore = fixture.container.consentStore
        await fixture.telegram.onDeliver { consentStore.invalidate(.telegram) }
        await fixture.telegram.fail("2026-04-09", with: HealthExportAuthorizationError.consentRequired)

        await fixture.model.send(gap)
        XCTAssertNotNil(fixture.viewModel.pendingConsentScope)
        await fixture.telegram.onDeliver {}
        await fixture.telegram.fail("2026-04-09", with: nil)

        await fixture.viewModel.allowPendingConsent()
        let afterConsent = await fixture.telegram.deliveredDays()
        XCTAssertEqual(afterConsent.count, 1)
        XCTAssertEqual(fixture.viewModel.phase, .idle)
        XCTAssertNil(fixture.model.awaitingConfirmation)
        let row = try XCTUnwrap(fixture.model.gaps.first)
        XCTAssertEqual(row, DayLedgerGap(key: gap.key, reason: .unknown))
        await fixture.model.send(row)
        XCTAssertEqual(fixture.model.awaitingConfirmation?.key, gap.key)
        let beforeAnswer = await fixture.telegram.deliveredDays()
        XCTAssertEqual(beforeAnswer.count, 1)

        await fixture.model.sendAgain(gap)
        let days = await fixture.telegram.deliveredDays()
        let others = await fixture.github.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09", "2026-04-09"])
        XCTAssertEqual(others, [])
    }

    private func assertPinned(_ fixture: SendFixture, count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let day = iso("2026-04-09T00:00:00Z")
        XCTAssertEqual(fixture.log.requests.count, count, file: file, line: line)
        for request in fixture.log.requests {
            XCTAssertEqual(request.enabledSinkIds, ["telegram"], file: file, line: line)
            XCTAssertEqual(request.mode, .range(from: day, to: day), file: file, line: line)
        }
    }

    func test_duplicateAcknowledgementIsSpentByOneInterruptedSend() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .unknown, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        let consentStore = fixture.container.consentStore
        await fixture.telegram.onDeliver { consentStore.invalidate(.telegram) }
        await fixture.telegram.fail("2026-04-09", with: HealthExportAuthorizationError.consentRequired)
        await fixture.model.sendAgain(gap)
        XCTAssertNotNil(fixture.viewModel.pendingConsentScope)
        await fixture.telegram.onDeliver {}
        await fixture.telegram.fail("2026-04-09", with: nil)

        await fixture.viewModel.allowPendingConsent()

        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09"])
        assertPinned(fixture, count: 1)
        await fixture.model.send(try XCTUnwrap(fixture.model.gaps.first))
        XCTAssertEqual(fixture.model.awaitingConfirmation?.key, gap.key)
        let stillOne = await fixture.telegram.deliveredDays()
        XCTAssertEqual(stillOne.count, 1)
    }

    func test_restoringConsentAfterAnInterruptedExportDoesNotReplayTheSibling() async throws {
        let fixture = await makeSendFixture()
        let consentStore = fixture.container.consentStore
        await fixture.telegram.hold()
        await fixture.github.onDeliver { consentStore.invalidate(.github) }
        await fixture.github.fail("2026-04-09", with: HealthExportAuthorizationError.consentRequired)
        let run = Task { await fixture.viewModel.runExport(modeOverride: .lastDayOnly) }
        await fixture.telegram.waitUntilStarted()
        while await fixture.ledger.outcome(for: key("2026-04-09", "github")) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await fixture.telegram.release()
        await run.value
        let scope = try XCTUnwrap(fixture.viewModel.pendingConsentScope)
        XCTAssertEqual(scope.destination, github)
        await fixture.github.onDeliver {}
        await fixture.github.fail("2026-04-09", with: nil)

        await fixture.viewModel.allowPendingConsent()

        let telegramDays = await fixture.telegram.deliveredDays()
        let githubDays = await fixture.github.deliveredDays()
        XCTAssertEqual(telegramDays, ["2026-04-09"])
        XCTAssertEqual(githubDays, ["2026-04-09"])
        XCTAssertTrue(consentStore.hasCurrentConsent(for: scope))
        XCTAssertNil(fixture.viewModel.pendingConsentScope)
        XCTAssertEqual(fixture.model.gaps, [DayLedgerGap(key: key("2026-04-09", "github"), reason: .unknown)])
    }

    func test_gapSendDoesNotStartWhenTheMarkerCannotBeSaved() async throws {
        let fixture = await makeSendFixture()
        await record(fixture.ledger, key("2026-04-09", "telegram"), .failed, at: "2026-04-09T21:00:00Z")
        await fixture.model.refresh()
        let gap = try XCTUnwrap(fixture.model.gaps.first)
        setLedgerWritable(false)

        await fixture.model.send(gap)

        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, [])
        let retained = await fixture.ledger.gap(for: gap.key)
        XCTAssertNil(retained)
        let entry = try XCTUnwrap(history.recentEntries(limit: 1).first)
        XCTAssertEqual(entry.daysCovered, [])
        XCTAssertTrue(entry.errorMessage?.contains("Nothing was sent") == true)
        setLedgerWritable(true)
        await fixture.model.refresh()
        XCTAssertEqual(fixture.model.gaps.map(\.key), [gap.key])
    }

    func test_exportWithoutASavedMarkerNeverLeavesAnUnwarnedRetry() async throws {
        for hadRecord in [true, false] {
            let day = key("2026-04-09", "telegram")
            let fixture = await makeSendFixture()
            await fixture.ledger.reset()
            await record(fixture.ledger, key("2026-04-08", "telegram"), .confirmed(partial: true), at: "2026-04-08T21:00:00Z")
            if hadRecord { await record(fixture.ledger, day, .failed, at: "2026-04-09T21:00:00Z") }
            let original = try Data(contentsOf: fileURL)
            setLedgerWritable(false)
            let counter = DeliveryRequestCounter()
            let sink = TelegramSink(
                credentials: TelegramCredentials(botToken: "fixture", chatID: "-1001234567890", verbosity: .standard),
                session: LedgerURLProtocol.session {
                    $0.url?.path.hasSuffix("/sendMessage") == true
                        ? .success((200, #"{"ok":true,"result":{"message_id":1}}"#))
                        : .success((413, #"{"ok":false,"error_code":413,"description":"too large"}"#))
                },
                authorizePayload: { await counter.counting { true } }
            )
            let status = await makeOrchestrator([sink], ledger: fixture.ledger, counters: ["telegram": counter])
                .run(request(.lastDayOnly, ["telegram"]))
            XCTAssertEqual(status, .failed)
            XCTAssertEqual(LedgerURLProtocol.requests.count, 2)
            let direct = await fixture.ledger.gap(for: day)
            XCTAssertNil(direct)
            let shown = await fixture.container.dayGaps(retaining: DayLedgerGap(key: day, reason: .failed, generation: await fixture.ledger.generation), now: clock.now, timezone: utc)
            XCTAssertEqual(shown, [])

            let marker = String(decoding: try XCTUnwrap(markerDefaults.data(forKey: DayLedgerStore.unsavedKey)), as: UTF8.self)
            XCTAssertFalse(marker.contains("1001234567890"))
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
            setLedgerWritable(true)
            let relaunched = await gaps(makeStore(), ["telegram"])
            XCTAssertEqual(relaunched, [DayLedgerGap(key: day, reason: .unknown)], "\(hadRecord)")
        }
    }

    func test_revocationRightBeforeASinkStarts_recordsItsDayAsFailed() async throws {
        let ledger = makeStore()
        let refused = LedgerSink("github")
        let sibling = LedgerSink("telegram")
        let revocation = LedgerClock(.distantPast)
        let result = await makeOrchestrator([refused, sibling], ledger: ledger, consent: { requirement, _ in
            requirement.sinkID != "github" || revocation.now == .distantPast
        }).runResult(request(.lastDayOnly, ["github", "telegram"])) { progress in
            if case .delivering = progress { revocation.now = .distantFuture }
        }
        XCTAssertEqual(result.status, .failed)
        let refusedDays = await refused.deliveredDays()
        XCTAssertEqual(refusedDays, [])
        let outcome = await ledger.outcome(for: key("2026-04-09", "github"))
        let confirmed = await ledger.outcome(for: key("2026-04-09", "telegram"))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(confirmed, .confirmed(partial: false))
        let offered = await gaps(ledger, ["github", "telegram"])
        XCTAssertEqual(offered, [DayLedgerGap(key: key("2026-04-09", "github"), reason: .failed)])
    }

    func test_resetForgetsRetainedRowsAndPendingConfirmations() async throws {
        let fixture = await makeSendFixture()
        let day = key("2026-04-09", "telegram")
        await record(fixture.ledger, day, .failed, at: "2026-04-09T21:00:00Z")
        await fixture.telegram.fail("2026-04-09", with: LedgerStubFailure())
        await fixture.model.refresh()
        await fixture.model.send(try XCTUnwrap(fixture.model.gaps.first))
        let stale = try XCTUnwrap(fixture.model.gaps.first)
        XCTAssertEqual(fixture.model.failedKey, day)
        await fixture.model.send(stale)
        XCTAssertNotNil(fixture.model.awaitingConfirmation)

        await fixture.container.clearHistoryAndDayLedger()
        await fixture.telegram.fail("2026-04-09", with: nil)
        await fixture.model.refresh()

        XCTAssertEqual(fixture.model.gaps, [])
        XCTAssertNil(fixture.model.failedKey)
        XCTAssertNil(fixture.model.awaitingConfirmation)
        await fixture.model.sendAgain(stale)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(fixture.model.gaps, [])
    }

    func test_resetThatCannotTouchTheFileNeverOffersTheOldDay() async throws {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        await record(ledger, day, .failed, at: "2026-04-09T21:00:00Z")
        setLedgerWritable(false)
        await record(ledger, day, .unknown, at: "2026-04-10T09:00:00Z")
        await ledger.reset()
        let blocked = await gaps(makeStore(), ["telegram"])
        XCTAssertEqual(blocked, [])

        setLedgerWritable(true)
        let relaunched = makeStore()
        let offered = await gaps(relaunched, ["telegram"])
        XCTAssertEqual(offered, [])
        let old = await relaunched.outcome(for: day)
        XCTAssertNil(old)
        await record(relaunched, day, .failed, at: "2026-04-10T10:00:00Z")
        let later = await gaps(makeStore(), ["telegram"])
        XCTAssertEqual(later.map(\.reason), [.failed])
    }

    func test_resetWithAnInaccessibleFolderNeverOffersTheOldDay() async throws {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        await record(ledger, day, .failed, at: "2026-04-09T21:00:00Z")
        setLedgerWritable(false)
        await record(ledger, day, .unknown, at: "2026-04-10T09:00:00Z")
        setLedgerPermissions(0o000)
        await ledger.reset()
        XCTAssertTrue(markerDefaults.bool(forKey: DayLedgerStore.ignoreFileKey))

        setLedgerWritable(true)
        let relaunched = makeStore()
        let offered = await gaps(relaunched, ["telegram"])
        XCTAssertEqual(offered, [])
        let old = await relaunched.outcome(for: day)
        XCTAssertNil(old)
        XCTAssertFalse(markerDefaults.bool(forKey: DayLedgerStore.ignoreFileKey))
        let next = await makeStore().outcome(for: day)
        XCTAssertNil(next)
    }

    func test_recoveryWithAnInaccessibleFolderKeepsTheOtherDays() async throws {
        clock.now = iso("2026-04-09T21:00:00Z")
        let wednesday = key("2026-04-08", "telegram")
        let thursday = key("2026-04-09", "telegram")
        let ledger = makeStore()
        await record(ledger, key("2026-04-07", "telegram"), .confirmed(partial: true), at: "2026-04-07T21:00:00Z")
        await record(ledger, thursday, .unknown, at: "2026-04-09T20:00:00Z")
        setLedgerWritable(false)
        await record(ledger, wednesday, .unknown, at: "2026-04-09T20:30:00Z")

        setLedgerPermissions(0o000)
        let relaunched = makeStore()
        let hidden = await gaps(relaunched, ["telegram"])
        XCTAssertEqual(hidden, [])
        XCTAssertNotNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))

        setLedgerWritable(true)
        let offered = await gaps(relaunched, ["telegram"])
        XCTAssertEqual(offered, [DayLedgerGap(key: wednesday, reason: .unknown)])
        XCTAssertNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))
        let next = makeStore()
        let first = await next.outcome(for: wednesday)
        let second = await next.outcome(for: thursday)
        XCTAssertEqual(first, .unknown)
        XCTAssertEqual(second, .unknown)

        await record(next, wednesday, .confirmed(partial: false), at: "2026-04-09T22:00:00Z")
        clock.now = iso("2026-04-10T08:00:00Z")
        let friday = await gaps(next, ["telegram"])
        XCTAssertEqual(friday, [DayLedgerGap(key: thursday, reason: .unknown)])
    }

    func test_noConsentSheetAfterAnInterruptedRunWhenEveryCategoryIsOff() async throws {
        let fixture = await makeSendFixture()
        let preferences = fixture.container.preferences
        fixture.hooks.onFetch = { preferences.enabledCategoryIds = [] }
        await fixture.viewModel.runExport(sinkOverride: ["telegram"], modeOverride: .lastDayOnly)
        XCTAssertNil(fixture.viewModel.pendingConsentScope)

        preferences.enabledCategoryIds = ["steps"]
        let scope = await fixture.container.currentConsentScope(for: .telegram)
        fixture.container.consentStore.accept(try XCTUnwrap(scope))
        fixture.hooks.onFetch = { preferences.enabledCategoryIds = ["steps", "sleep"] }
        await fixture.viewModel.runExport(sinkOverride: ["telegram"], modeOverride: .lastDayOnly)
        XCTAssertEqual(fixture.log.requests.count, 2)
        XCTAssertEqual(fixture.viewModel.pendingConsentScope?.enabledCategoryIds.count, 2)
        preferences.enabledCategoryIds = []
        await fixture.viewModel.allowPendingConsent()
        XCTAssertNil(fixture.viewModel.pendingConsentScope)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, [])
    }

    func test_gapSendThatMeetsAResetSendsAndRecordsNothing() async throws {
        for authorized in [false, true] {
            let ledger = makeStore()
            await ledger.reset()
            let day = key("2026-04-09", "telegram")
            await record(ledger, day, .unknown, at: "2026-04-09T21:00:00Z")
            let sink = LedgerSink("telegram")
            let barrier = LedgerBarrier()
            let orchestrator = makeOrchestrator([sink], ledger: ledger, consent: { _, _ in
                await barrier.pass() ? authorized : true
            })
            var gapRequest = request(try XCTUnwrap(day.exportMode(in: utc)), ["telegram"])
            gapRequest.gap = DayGapSend(key: day, acknowledgedUnknown: true, generation: await ledger.generation)
            let sent = gapRequest
            let run = Task {
                await orchestrator.runResult(sent) { if case .delivering = $0 { await barrier.arm() } }
            }
            await barrier.waitUntilReached()
            await ledger.reset()
            await barrier.open()
            let result = await run.value

            XCTAssertEqual(result.status, .failed)
            let days = await sink.deliveredDays()
            XCTAssertEqual(days, [], "\(authorized)")
            let outcome = await ledger.outcome(for: day)
            XCTAssertNil(outcome, "\(authorized)")
            let offered = await gaps(ledger, ["telegram"])
            XCTAssertEqual(offered, [])
        }
    }

    func test_resultFromBeforeAResetDoesNotSettleALaterRun() async {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        let before = await ledger.generation
        await ledger.begin(day, generation: before)
        await ledger.reset()
        let after = await ledger.generation
        await ledger.begin(day, generation: after)
        await ledger.settle(day, generation: before, outcome: .confirmed(partial: false))
        let ignored = await ledger.outcome(for: day)
        XCTAssertNil(ignored)
        await ledger.settle(day, generation: after, outcome: .failed)
        let recorded = await ledger.outcome(for: day)
        XCTAssertEqual(recorded, .failed)
    }

    func test_exportThatOutlivesAResetFinishesAndRecordsNothing() async throws {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        let sink = LedgerSink("telegram")
        let barrier = LedgerBarrier()
        let orchestrator = makeOrchestrator([sink], ledger: ledger, consent: { _, _ in
            _ = await barrier.pass()
            return true
        })
        let run = Task {
            await orchestrator.runResult(self.request(.lastDayOnly, ["telegram"])) {
                if case .delivering = $0 { await barrier.arm() }
            }
        }
        await barrier.waitUntilReached()
        await ledger.reset()
        await barrier.open()
        let result = await run.value
        XCTAssertEqual(result.status, .success)
        let days = await sink.deliveredDays()
        XCTAssertEqual(days, ["2026-04-09"])
        let outcome = await ledger.outcome(for: day)
        XCTAssertNil(outcome)
        XCTAssertNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))
    }

    func test_oldRowTappedWhileRowsReloadAfterAResetDoesNothing() async throws {
        for dismisses in [false, true] {
            let fixture = await makeSendFixture()
            let day = key("2026-04-09", "telegram")
            await fixture.ledger.reset()
            await record(fixture.ledger, day, .failed, at: "2026-04-09T21:00:00Z")
            await fixture.model.refresh()
            let row = try XCTUnwrap(fixture.model.gaps.first)
            await fixture.container.clearHistoryAndDayLedger()
            let barrier = LedgerBarrier()
            await barrier.arm()
            fixture.hooks.onLoad = { _ = await barrier.pass() }
            let refresh = Task { await fixture.model.refresh() }
            await barrier.waitUntilReached()
            XCTAssertEqual(fixture.model.gaps, [])

            if dismisses {
                await fixture.model.dismiss(row)
            } else {
                await fixture.model.send(row)
            }
            await barrier.open()
            await refresh.value

            let days = await fixture.telegram.deliveredDays()
            XCTAssertEqual(days, [])
            XCTAssertEqual(fixture.model.gaps, [])
            XCTAssertEqual(fixture.model.notSentKey, dismisses ? nil : day)
            await record(fixture.ledger, day, .failed, at: "2026-04-10T10:00:00Z")
            await fixture.model.refresh()
            XCTAssertEqual(fixture.model.gaps.map(\.key), [day], "\(dismisses)")
        }
    }

    func test_duplicateQuestionSurvivesMidnightAndSendsTheAskedDay() async throws {
        for turnsUnknownLater in [false, true] {
            let fixture = await makeSendFixture()
            let cursor = iso("2026-04-07T00:00:00Z")
            try history.setCursor(cursor)
            clock.now = iso("2026-04-10T23:55:00Z")
            await fixture.ledger.reset()
            let day = key("2026-04-09", "telegram")
            await record(fixture.ledger, day, turnsUnknownLater ? .failed : .unknown, at: "2026-04-09T21:00:00Z")
            await fixture.model.refresh()
            let row = try XCTUnwrap(fixture.model.gaps.first)
            if turnsUnknownLater {
                await record(fixture.ledger, day, .unknown, at: "2026-04-10T23:56:00Z")
                clock.now = iso("2026-04-11T00:05:00Z")
            }
            await fixture.model.send(row)
            clock.now = iso("2026-04-11T00:05:00Z")
            await fixture.model.refresh()
            XCTAssertEqual(fixture.model.gaps.filter { $0.key == day }, [])
            let question = try XCTUnwrap(fixture.model.awaitingConfirmation)

            await fixture.model.sendAgain(question)

            let days = await fixture.telegram.deliveredDays()
            let others = await fixture.github.deliveredDays()
            XCTAssertEqual(days, ["2026-04-09"], "\(turnsUnknownLater)")
            XCTAssertEqual(others, [])
            XCTAssertEqual(try history.cursor(), cursor)
            let outcome = await fixture.ledger.outcome(for: day)
            XCTAssertEqual(outcome, .confirmed(partial: false))
        }
    }

    func test_consentSheetAfterAnInterruptedRunUsesTheCurrentCategories() async throws {
        let fixture = await makeSendFixture()
        let container = fixture.container
        fixture.hooks.onFetch = { container.preferences.enabledCategoryIds = ["steps", "sleep"] }
        await fixture.viewModel.runExport(sinkOverride: ["telegram"], modeOverride: .lastDayOnly)
        let first = try XCTUnwrap(fixture.viewModel.pendingConsentScope)
        XCTAssertEqual(Set(first.enabledCategoryIds), ["steps", "sleep"])
        XCTAssertEqual(first.destination, telegram)

        container.preferences.enabledCategoryIds = ["steps", "workouts"]
        await fixture.viewModel.allowPendingConsent()
        let second = try XCTUnwrap(fixture.viewModel.pendingConsentScope)
        XCTAssertEqual(Set(second.enabledCategoryIds), ["steps", "workouts"])
        XCTAssertFalse(container.consentStore.hasCurrentConsent(for: first))

        await fixture.viewModel.allowPendingConsent()
        XCTAssertNil(fixture.viewModel.pendingConsentScope)
        XCTAssertTrue(container.consentStore.hasCurrentConsent(for: second))
        XCTAssertEqual(fixture.log.requests.count, 1)
        let days = await fixture.telegram.deliveredDays()
        XCTAssertEqual(days, [])
    }

    func test_recoveredMarkerIsSavedByTheNextQueryAndExpires() async throws {
        let ledger = makeStore()
        let day = key("2026-04-09", "telegram")
        await record(ledger, key("2026-04-08", "telegram"), .confirmed(partial: true), at: "2026-04-08T21:00:00Z")
        setLedgerWritable(false)
        await record(ledger, day, .unknown, at: "2026-04-10T10:00:00Z")
        XCTAssertNotNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))

        let blocked = makeStore()
        let hidden = await gaps(blocked, ["telegram"])
        XCTAssertEqual(hidden, [])
        let single = await blocked.gap(for: day)
        XCTAssertNil(single)
        XCTAssertNotNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))

        setLedgerWritable(true)
        let offered = await gaps(makeStore(), ["telegram"])
        XCTAssertEqual(offered.map(\.reason), [.unknown])
        XCTAssertNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))
        let saved = await gaps(makeStore(), ["telegram"])
        XCTAssertEqual(saved.map(\.reason), [.unknown])

        setLedgerWritable(false)
        let writer = makeStore()
        await record(writer, day, .unknown, at: "2026-04-10T11:00:00Z")
        XCTAssertNotNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))
        clock.now = iso("2026-07-01T12:00:00Z")
        _ = await gaps(makeStore(), ["telegram"])
        XCTAssertNil(markerDefaults.data(forKey: DayLedgerStore.unsavedKey))
    }

    func test_rowTextNamesTheStateAndTheRepeat() {
        let telegramGap = DayLedgerGap(key: key("2026-04-09", "telegram"), reason: .unknown)
        let githubGap = DayLedgerGap(key: key("2026-04-09", "github"), reason: .failed)
        XCTAssertEqual(DayGapCard.title(for: githubGap, yesterday: "2026-04-09"), "Yesterday · GitHub · not confirmed")
        XCTAssertEqual(DayGapCard.title(for: githubGap, yesterday: "2026-04-10"), "2026-04-09 · GitHub · not confirmed")
        XCTAssertEqual(DayGapCard.detail(for: githubGap), "2026-04-09 · last export failed")
        XCTAssertEqual(
            DayGapCard.detail(for: DayLedgerGap(key: telegramGap.key, reason: .notRecorded)),
            "2026-04-09 · no delivery recorded"
        )
        XCTAssertEqual(DayGapCard.detail(for: telegramGap), "2026-04-09 · may have arrived")
        XCTAssertTrue(DayGapCard.confirmationMessage(for: telegramGap, attachesZIP: true).contains("message and ZIP, so"))
        XCTAssertTrue(DayGapCard.confirmationMessage(for: telegramGap, attachesZIP: true).contains("twice"))
        XCTAssertTrue(DayGapCard.confirmationMessage(for: telegramGap, attachesZIP: false).contains("message, so"))
        XCTAssertTrue(DayGapCard.confirmationMessage(for: telegramGap, attachesZIP: false).contains("twice"))
        XCTAssertFalse(DayGapCard.confirmationMessage(for: telegramGap, attachesZIP: false).contains("ZIP"))
        XCTAssertTrue(DayGapCard.confirmationMessage(for: githubGap, attachesZIP: true).contains("one more commit"))
        XCTAssertEqual(DayGapCard.notSentTitle(for: telegramGap.key), "2026-04-09 · Telegram · not sent")
    }

    func test_homeRowRendersForFailedUnknownAndNone() throws {
        let yesterday = DayLedgerCalendar.dayKey(daysBefore: 1, now: Date(), timezone: .current)
        let failed = DayLedgerGap(key: key(yesterday, "github"), reason: .failed)
        let unknown = DayLedgerGap(key: key(yesterday, "telegram"), reason: .unknown)
        for (sizeName, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility3)] {
            var heights: [CGFloat] = []
            for (name, gaps) in [("none", []), ("failed", [failed]), ("unknown", [unknown]), ("notsent", [])] {
                let notSent = name == "notsent" ? unknown.key : nil
                let card = DayGapCard(gaps: gaps, failedKey: unknown.key, notSentKey: notSent, yesterday: yesterday)
                    .environment(\.dynamicTypeSize, size)
                let fitted = UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: 335, height: CGFloat.greatestFiniteMagnitude))
                XCTAssertLessThanOrEqual(fitted.width, 335, "\(name) \(sizeName)")
                heights.append(fitted.height)

                var home = HomeView(
                    viewModel: HomeViewModelTests.makeViewModel(),
                    deviceName: "iPhone",
                    appVersion: "1.2.0",
                    timezoneAbbreviation: "UTC",
                    healthPermissionNoticeDismissed: true,
                    githubConfigured: true,
                    telegramConfigured: true
                )
                home.dayGaps = gaps
                home.failedDayGap = unknown.key
                home.notSentDayGap = notSent
                let host = UIHostingController(rootView: home.environment(\.dynamicTypeSize, size))
                let frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                let window = UIWindow(frame: frame)
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.frame = frame
                host.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(size: frame.size).image { _ in
                    host.view.drawHierarchy(in: frame, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "day-gap-\(name)-\(sizeName)-375"
                attachment.lifetime = .keepAlways
                add(attachment)
                window.isHidden = true
            }
            XCTAssertGreaterThan(heights[3], 60)
            XCTAssertEqual(heights[0], 0)
            XCTAssertGreaterThan(heights[1], 60)
            XCTAssertGreaterThan(heights[2], heights[1])
        }
    }
}
