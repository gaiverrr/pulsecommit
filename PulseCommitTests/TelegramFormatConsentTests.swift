import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class TelegramFormatConsentTests: XCTestCase {
    private let archiveKey = PreferencesStore.Key.telegramAttachesZIP
    private let ok = #"{"ok":true,"result":{"message_id":7}}"#

    private func approvedFixture(
        telegramSession: @escaping @Sendable () -> URLSession = { URLSession(configuration: .ephemeral) }
    ) async throws -> ScopeFixture {
        let fixture = try ScopeFixture.make(telegramSession: telegramSession)
        try await fixture.configureTelegram()
        fixture.store(LegacyReceipt.telegram, for: .telegram)
        return fixture
    }

    private func deliver(_ fixture: ScopeFixture) async throws {
        let orchestrator = await fixture.container.orchestratorFactory()
        let found = await orchestrator.configuredSink("telegram")
        let sink = try XCTUnwrap(found)
        var snapshot = DailySnapshot(
            date: Date(timeIntervalSince1970: 1_778_716_800), timezone: "UTC",
            generatedAt: Date(timeIntervalSince1970: 1_778_800_000), deviceName: "iPhone", appVersion: "1.3.0"
        )
        snapshot.summaries["steps"] = SummaryFragment(metrics: ["count": .int(1)], unit: "count")
        _ = try await sink.deliver(snapshot: snapshot, files: [FileEntry(path: "2026-05-14/summary.json", data: Data("{}".utf8))])
    }

    private func assertConsentRequired(_ fixture: ScopeFixture, line: UInt = #line) async {
        do {
            try await deliver(fixture)
            XCTFail("expected consentRequired", line: line)
        } catch HealthExportAuthorizationError.consentRequired {
        } catch {
            XCTFail("unexpected \(error)", line: line)
        }
    }

    func test_legacyReceiptBytesDecodeAsZIPAndStayCurrent() async throws {
        let fixture = try await approvedFixture()
        let record = try XCTUnwrap(fixture.container.consentStore.record(for: .telegram))
        XCTAssertEqual(record.scope.telegramFormat, .textAndZIP)
        XCTAssertEqual(record.acceptedAt, LegacyReceipt.acceptedAt)
        XCTAssertTrue(fixture.container.preferences.telegramAttachesZIP)
        let current = await fixture.container.currentConsentScope(for: .telegram)
        XCTAssertTrue(fixture.container.consentStore.hasCurrentConsent(for: try XCTUnwrap(current)))
        XCTAssertFalse(fixture.hasTelegramConsent(.textOnly))
    }

    func test_missingFormatMeansNothingForOtherDestinations() throws {
        for receipt in [LegacyReceipt.github, LegacyReceipt.webhookV2] {
            let record = try JSONDecoder().decode(HealthExportConsentRecord.self, from: Data(receipt.utf8))
            XCTAssertNil(record.scope.telegramFormat)
            let encoded = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
            XCTAssertFalse(encoded.contains("telegramFormat"))
        }
    }

    func test_unknownFormatIsNotApproval() async throws {
        let fixture = try await approvedFixture()
        fixture.store(
            LegacyReceipt.telegram.replacingOccurrences(of: #""disclosureVersion""#, with: #""telegramFormat":"pdf","disclosureVersion""#),
            for: .telegram
        )
        XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
    }

    func test_turningZIPOffNarrowsTheCurrentReceiptAndKeepsItsDate() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()

        let record = try XCTUnwrap(fixture.container.consentStore.record(for: .telegram))
        XCTAssertEqual(record.scope.telegramFormat, .textOnly)
        XCTAssertEqual(record.acceptedAt, LegacyReceipt.acceptedAt)
        XCTAssertTrue(fixture.hasTelegramConsent(.textOnly))
        XCTAssertFalse(fixture.hasTelegramConsent(.textAndZIP))

        await fixture.container.turnOffTelegramZIP()
        XCTAssertTrue(fixture.hasTelegramConsent(.textOnly))
    }

    func test_turningZIPOffNeverApprovesAMissingOrMismatchedReceipt() async throws {
        let staleVersion = LegacyReceipt.telegram.replacingOccurrences(of: #""disclosureVersion":"1""#, with: #""disclosureVersion":"0""#)
        let otherChat = LegacyReceipt.telegram.replacingOccurrences(of: "-1001234567890", with: "-1009876543210")
        let otherCategories = LegacyReceipt.telegram.replacingOccurrences(of: #""steps","#, with: "")
        for receipt in [nil, staleVersion, otherChat, otherCategories] {
            let fixture = try await approvedFixture()
            fixture.container.consentStore.invalidate(.telegram)
            if let receipt { fixture.store(receipt, for: .telegram) }
            await fixture.container.turnOffTelegramZIP()
            XCTAssertNil(fixture.container.consentStore.record(for: .telegram), receipt ?? "missing")
        }
    }

    func test_unreadableKeychainWhileTurningOffLeavesNoApproval() async throws {
        let fixture = try await approvedFixture()
        fixture.secrets.setLocked(true)
        await fixture.container.turnOffTelegramZIP()
        fixture.secrets.setLocked(false)
        XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
        await fixture.container.turnOffTelegramZIP()
        XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
    }

    func test_turningZIPOnAsksAndNeverRestoresTheOldApproval() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()

        let requested = await fixture.container.requestTelegramZIP()
        guard case .needsConsent(let scope) = requested else { return XCTFail("unexpected \(requested)") }
        XCTAssertEqual(scope.telegramFormat, .textAndZIP)
        XCTAssertFalse(fixture.container.preferences.telegramAttachesZIP)
        XCTAssertTrue(fixture.hasTelegramConsent(.textOnly))

        fixture.container.preferences.telegramAttachesZIP = true
        XCTAssertFalse(fixture.hasTelegramConsent(.textAndZIP))
        fixture.container.preferences.telegramAttachesZIP = false

        let accepted = await fixture.container.acceptTelegramConsent(scope)
        XCTAssertTrue(accepted)
        XCTAssertTrue(fixture.container.preferences.telegramAttachesZIP)
        XCTAssertTrue(fixture.hasTelegramConsent(.textAndZIP))
        XCTAssertGreaterThan(try XCTUnwrap(fixture.container.consentStore.record(for: .telegram)).acceptedAt, LegacyReceipt.acceptedAt)
    }

    func test_unreadableKeychainWhileTurningOnKeepsTextOnlyApproved() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()
        fixture.secrets.setLocked(true)
        let locked = await fixture.container.requestTelegramZIP()
        XCTAssertEqual(locked, .unavailable)
        fixture.secrets.setLocked(false)
        XCTAssertFalse(fixture.container.preferences.telegramAttachesZIP)
        XCTAssertTrue(fixture.hasTelegramConsent(.textOnly))
        let current = await fixture.container.currentConsentScope(for: .telegram)
        XCTAssertTrue(fixture.container.consentStore.hasCurrentConsent(for: try XCTUnwrap(current)))
    }

    func test_turningZIPOnWithNothingToConsentToOnlyChangesTheSetting() async throws {
        let notSetUp = try ScopeFixture.make()
        notSetUp.container.preferences.enabledCategoryIds = ["steps"]
        let off = try await approvedFixture()
        off.container.preferences.telegramExportEnabled = false
        for fixture in [notSetUp, off] {
            fixture.container.preferences.telegramAttachesZIP = false
            let requested = await fixture.container.requestTelegramZIP()
            XCTAssertEqual(requested, .turnedOn)
            XCTAssertTrue(fixture.container.preferences.telegramAttachesZIP)
            XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
        }
    }

    func test_acceptingAStaleZIPRequestChangesNothing() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()
        let requested = await fixture.container.requestTelegramZIP()
        guard case .needsConsent(let scope) = requested else { return XCTFail("unexpected \(requested)") }
        fixture.container.preferences.telegramThreadId = 7

        let accepted = await fixture.container.acceptTelegramConsent(scope)
        XCTAssertFalse(accepted)
        XCTAssertFalse(fixture.container.preferences.telegramAttachesZIP)
        XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
    }

    func test_categoryChangeAfterNarrowingAsksAgain() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()
        fixture.container.preferences.enabledCategoryIds = ["steps"]
        XCTAssertFalse(fixture.hasTelegramConsent(.textOnly))
    }

    func test_resetRestoresTheDefaultFormat() async throws {
        let fixture = try await approvedFixture()
        await fixture.container.turnOffTelegramZIP()
        fixture.container.preferences.reset()
        XCTAssertTrue(fixture.container.preferences.telegramAttachesZIP)
        XCTAssertNil(fixture.container.consentStore.record(for: .telegram))
    }

    func test_formatDecidesWhetherADocumentIsSent() async throws {
        let ok = ok
        let fixture = try await approvedFixture(telegramSession: { ScopeURLProtocol.session { _, _ in (200, ok) } })
        try await deliver(fixture)
        XCTAssertEqual(ScopeURLProtocol.sent.map(\.path), ["sendMessage", "sendDocument"])

        await fixture.container.turnOffTelegramZIP()
        try await deliver(fixture)
        XCTAssertEqual(ScopeURLProtocol.sent.map(\.path), ["sendMessage"])
    }

    func test_switchingZIPOffAfterTheTextStopsTheDocument() async throws {
        let ok = ok
        let key = archiveKey
        nonisolated(unsafe) var shared: UserDefaults?
        let fixture = try await approvedFixture(telegramSession: {
            ScopeURLProtocol.session { _, _ in
                shared?.set(false, forKey: key)
                return (200, ok)
            }
        })
        shared = fixture.defaults
        await assertConsentRequired(fixture)
        XCTAssertEqual(ScopeURLProtocol.sent.map(\.path), ["sendMessage"])
        XCTAssertTrue(fixture.hasTelegramConsent(.textAndZIP), "the live setting alone must stop the document")
    }

    func test_aChangedFormatStopsTheRetryInBothDirections() async throws {
        let key = archiveKey
        for startsWithZIP in [true, false] {
            nonisolated(unsafe) var shared: UserDefaults?
            let fixture = try await approvedFixture(telegramSession: {
                ScopeURLProtocol.session { _, _ in
                    shared?.set(!startsWithZIP, forKey: key)
                    return (429, #"{"ok":false,"error_code":429,"parameters":{"retry_after":0}}"#)
                }
            })
            if !startsWithZIP { await fixture.container.turnOffTelegramZIP() }
            shared = fixture.defaults
            await assertConsentRequired(fixture)
            XCTAssertEqual(ScopeURLProtocol.sent.map(\.path), ["sendMessage"])
        }
    }

    func test_disclosuresMatchTheFormatAndVersionOneTextIsUnchanged() {
        let destination = HealthExportDestinationIdentity.telegram(chatID: "-1001", messageThreadID: nil)
        let zip = HealthExportConsentScope(destination: destination, enabledCategoryIds: ["steps"])
        let text = zip.replacingTelegramFormat(.textOnly)
        XCTAssertEqual(
            HealthExportDisclosure(scope: zip).formats,
            "A Markdown summary and ZIP attachment containing the selected Health data"
        )
        XCTAssertEqual(
            HealthExportDisclosure(scope: text).formats,
            "A Markdown summary of the selected Health data, sent as text messages. No file is attached."
        )
        let disclosure = HealthExportDisclosure(scope: text)
        for copy in [disclosure.title, disclosure.formats, disclosure.readers, disclosure.retention, disclosure.deletion] {
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("zip"), copy)
        }
        XCTAssertNotEqual(zip.id, text.id)
        XCTAssertEqual(zip.id, "telegram:chat -1001:steps:1")
    }
}
