#if SPIKE_FILES_FOLDER
import XCTest
@testable import PulseCommit

final class FolderSpikeLogTests: FolderSpikeTestCase {
    private func entry(
        step: String = "resolve",
        outcome: FolderSpikeLogEntry.Outcome = .ok,
        durationMs: Int? = 12,
        error: FolderSpikeErrorInfo? = nil,
        detail: String? = "stale=false"
    ) -> FolderSpikeLogEntry {
        FolderSpikeLogEntry(
            timestamp: Date(timeIntervalSince1970: 1_797_109_201.123),
            runID: "ab12cd",
            trigger: "intent",
            location: "L1",
            variant: "minimal",
            step: step,
            outcome: outcome,
            durationMs: durationMs,
            error: error,
            detail: detail
        )
    }

    func test_line_listsTimestampRunTriggerLocationVariantStepOutcomeTimingDetail() {
        XCTAssertEqual(
            entry().line,
            "2026-12-12T21:00:01.123Z run=ab12cd intent L1 minimal resolve ok 12ms stale=false"
        )
    }

    func test_line_carriesErrorDomainCodeAndUnderlyingChain() {
        let line = entry(
            step: "tree_write_per_day",
            outcome: .fail,
            durationMs: nil,
            error: FolderSpikeErrorInfo(domain: "NSCocoaErrorDomain", code: 513, underlying: "NSPOSIXErrorDomain 1"),
            detail: nil
        ).line
        XCTAssertEqual(
            line,
            "2026-12-12T21:00:01.123Z run=ab12cd intent L1 minimal tree_write_per_day fail err=NSCocoaErrorDomain:513 under=[NSPOSIXErrorDomain 1]"
        )
    }

    func test_line_omitsMissingLocationAndVariant() {
        var value = entry(step: "run_start", outcome: .info, durationMs: nil, detail: "days=1")
        value.location = nil
        value.variant = nil
        XCTAssertEqual(value.line, "2026-12-12T21:00:01.123Z run=ab12cd intent run_start info days=1")
    }

    func test_errorInfo_readsDomainCodeAndNestedUnderlyingErrors() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: 1)
        let middle = NSError(domain: "Provider", code: -1005, userInfo: [NSUnderlyingErrorKey: posix])
        let top = NSError(
            domain: NSCocoaErrorDomain,
            code: 513,
            userInfo: [NSUnderlyingErrorKey: middle, NSFilePathErrorKey: "/private/secret/path"]
        )

        let info = FolderSpikeErrorInfo(top)

        XCTAssertEqual(info.domain, NSCocoaErrorDomain)
        XCTAssertEqual(info.code, 513)
        XCTAssertEqual(info.underlying, "Provider -1005 <- NSPOSIXErrorDomain 1")
        XCTAssertFalse(entry(error: info).line.contains("secret"))
    }

    func test_errorInfo_mapsTheCoordinationTimeout() {
        let ended = FolderSpikeErrorInfo(FolderSpikeCoordinationError.timedOut(waitedMs: 10_000, cancelEndedRequest: true))
        let stuck = FolderSpikeErrorInfo(FolderSpikeCoordinationError.timedOut(waitedMs: 15_000, cancelEndedRequest: false))
        XCTAssertEqual(ended.domain, "FolderSpikeCoordination")
        XCTAssertEqual(ended.code, 1)
        XCTAssertEqual(stuck.code, 2)
    }

    func test_store_appendsInOrder_andReadsBack() {
        XCTAssertTrue(log.entries().isEmpty)
        let first = entry(step: "resolve")
        let second = entry(step: "start_access", outcome: .info, durationMs: 0, detail: "returned=true")

        log.append(first)
        log.append(second)

        XCTAssertEqual(log.entries(), [first, second])
        XCTAssertEqual(log.text(), [first.line, second.line].joined(separator: "\n"))
    }

    func test_store_isAFileThatASecondInstanceReads() {
        log.append(entry())
        let reopened = FolderSpikeLogStore(fileURL: log.fileURL)
        XCTAssertEqual(reopened.entries().count, 1)
        reopened.append(entry(step: "verify"))
        XCTAssertEqual(log.entries().map(\.step), ["resolve", "verify"])
    }

    func test_store_keepsEveryLine_underConcurrentAppends() {
        let value = entry()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            log.append(value)
        }
        XCTAssertEqual(log.entries().count, 200)
    }

    func test_exportTextFile_holdsTheSameTextAsTheScreen() throws {
        log.append(entry())
        log.append(entry(step: "verify", detail: "files=15/15"))
        let url = try log.exportTextFile()
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), log.text())
    }

    func test_clear_removesEverything_andAllowsNewEntries() {
        log.append(entry())
        log.clear()
        XCTAssertTrue(log.entries().isEmpty)
        log.append(entry(step: "verify"))
        XCTAssertEqual(log.entries().map(\.step), ["verify"])
    }

    func test_detailWithQuotesAndSlashes_survivesTheRoundTrip() {
        let value = entry(detail: "name=\"My Vault/Health\" path_fp=0a1b2c3d")
        log.append(value)
        XCTAssertEqual(log.entries().first, value)
    }
}
#endif
