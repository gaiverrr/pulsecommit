import CryptoKit
import XCTest
import ZIPFoundation
@testable import HealthCore

final class TelegramTextOnlyTests: XCTestCase {
    private let files = [
        FileEntry(path: "2026-05-14/summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8)),
        FileEntry(path: "2026-05-14/summary.md", data: Data("# synthetic".utf8))
    ]

    private let recordedRequests: [(verbosity: SummaryVerbosity, limit: Int, digests: [String])] = [
        (.compact, 4096, [
            "38ac99ea0174e76ba59278dba89e4d30223062ce6885ff262fca9515cfb2180b",
            "459b1fed3303173db005b90c186c75c74d0fc7e3838d0e5bbae9ddb457ae919f"
        ]),
        (.standard, 2500, [
            "c5d0f3dd6e426fafddb980e1a382f069f3e5dc8272f9cda13af19208742c9eab",
            "19cc281380edbaf9a3931d6235706370c7f44e07aa47a004bea68d74a9502139",
            "32e519d7826b38111e5233f5acdc275a3dfff25e712626b0a196e0096703562e",
            "857c43a8c47f3cd21133fde6a0dedef5acd43df8114913855d411989af36fc02",
            "fabe83608888835ded67001980085c6eff7e91bc0479cb9385eba0df0e500320",
            "459b1fed3303173db005b90c186c75c74d0fc7e3838d0e5bbae9ddb457ae919f"
        ]),
        (.verbose, 4096, [
            "c5d0f3dd6e426fafddb980e1a382f069f3e5dc8272f9cda13af19208742c9eab",
            "0e8757d679d902ca60c79be67da6388020269aed45c36d135fcffc96653779b0",
            "bc9ed8c73b126263a9cd892669c3aa4b789ca8074b8cc5c36892ec7eff8a1367",
            "385f9a4bf69401d30efa48c137e0f2a56ac49f4035744761bdab6aab7b8e195f",
            "459b1fed3303173db005b90c186c75c74d0fc7e3838d0e5bbae9ddb457ae919f"
        ])
    ]

    override func setUp() {
        super.setUp()
        TelegramMockTransport.register()
    }

    override func tearDown() {
        TelegramMockTransport.unregister()
        super.tearDown()
    }

    func testDefaultRequestsMatchTheOnesRecordedBeforeTheOption() async throws {
        for scenario in recordedRequests {
            TelegramMockTransport.register()
            addRoutes()
            let sink = TelegramSink(
                credentials: credentials(scenario.verbosity),
                commitURL: URL(string: "https://github.com/u/r/commit/abc1234"),
                session: .shared,
                messageChunkLimit: scenario.limit
            )

            let result = try await sink.deliver(snapshot: makeSnapshot(), files: files)

            XCTAssertEqual(result, .success(reference: "900", url: URL(string: "https://t.me/c/1234567890/900")))
            let requests = try TelegramMockTransport.captured.map(recordable)
            XCTAssertEqual(
                requests.map(digest), scenario.digests,
                "\(scenario.verbosity)\n" + requests.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n====\n")
            )
            let document = try XCTUnwrap(TelegramMockTransport.captured.last)
            XCTAssertEqual(
                document.value(forHTTPHeaderField: "Content-Type"),
                "multipart/form-data; boundary=\(try boundary(of: document))"
            )
            XCTAssertTrue(try boundary(of: document).hasPrefix("PulseCommitBoundary-"))
            XCTAssertEqual(try archivedFiles(in: document), files)
        }
    }

    func testControlledRequestsMatchTheOnesRecordedBeforeTheOption() async throws {
        for scenario in recordedRequests {
            TelegramMockTransport.register()
            addRoutes()
            let builder = ArchiveBuilderSpy(outcome: .success(Data("<ZIP>".utf8)))
            let sink = controlledSink(scenario.verbosity, limit: scenario.limit, includesArchive: true, builder: builder)

            _ = try await sink.deliver(snapshot: makeSnapshot(), files: files)

            let captured = TelegramMockTransport.captured
            var requests = try captured.dropLast().map(serialized)
            let document = try XCTUnwrap(captured.last)
            let documentBody = try XCTUnwrap(document.httpBody)
            if let length = document.value(forHTTPHeaderField: "Content-Length") {
                XCTAssertEqual(length, String(documentBody.count))
            }
            var documentWithoutLength = document
            documentWithoutLength.setValue(nil, forHTTPHeaderField: "Content-Length")
            requests.append(try serialized(documentWithoutLength))
            XCTAssertEqual(
                requests.map(digest), scenario.digests,
                "\(scenario.verbosity)\n" + requests.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n====\n")
            )
            XCTAssertEqual(builder.received, [files])
        }
    }

    func testArchiveBuilderFailureStopsTheDocumentWhenTheArchiveIsOn() async throws {
        addRoutes()
        let builder = ArchiveBuilderSpy(outcome: .failure(ArchiveBuilderFailure()))
        let sink = controlledSink(.compact, includesArchive: true, builder: builder)

        do {
            _ = try await sink.deliver(snapshot: makeSnapshot(), files: files)
            XCTFail("expected ArchiveBuilderFailure")
        } catch {
            XCTAssertTrue(error is ArchiveBuilderFailure, "\(error)")
        }
        XCTAssertEqual(builder.received, [files])
        XCTAssertEqual(TelegramMockTransport.captured.compactMap { $0.url?.lastPathComponent }, ["sendMessage"])
    }

    func testTextOnlyNeverInvokesTheArchiveBuilder() async throws {
        for verbosity in SummaryVerbosity.allCases {
            TelegramMockTransport.register()
            addRoutes()
            let builder = ArchiveBuilderSpy(outcome: .failure(ArchiveBuilderFailure()))
            let sink = controlledSink(verbosity, limit: 700, includesArchive: false, builder: builder)

            let result = try await sink.deliver(snapshot: makeSnapshot(), files: files)

            let texts = try sentTexts()
            XCTAssertEqual(builder.received, [], "\(verbosity)")
            XCTAssertTrue(TelegramMockTransport.captured.allSatisfy { $0.url?.lastPathComponent == "sendMessage" })
            let lastID = 9 + texts.count
            XCTAssertEqual(result, .success(reference: "\(lastID)", url: URL(string: "https://t.me/c/1234567890/\(lastID)")))
        }
    }

    func testTextOnlyDiffersFromTheArchiveTextOnlyInOmittedCounts() async throws {
        for verbosity in SummaryVerbosity.allCases {
            TelegramMockTransport.register()
            addRoutes()
            let builder = ArchiveBuilderSpy(outcome: .success(Data("<ZIP>".utf8)))
            _ = try await controlledSink(verbosity, limit: 100_000, includesArchive: true, builder: builder)
                .deliver(snapshot: makeSnapshot(), files: files)
            let withArchive = try sentTexts(TelegramMockTransport.captured.dropLast())
            XCTAssertEqual(withArchive.count, 1)
            let expected = try XCTUnwrap(withArchive.first)
                .replacingOccurrences(of: "+2 more laps in JSON", with: "2 more laps omitted")
                .replacingOccurrences(of: "+6 more segments in JSON", with: "6 more segments omitted")
                .replacingOccurrences(of: "+6 segments from an overlapping series in JSON", with: "6 segments from an overlapping series omitted")

            for limit in [700, 4096, 100_000] {
                TelegramMockTransport.register()
                addRoutes()
                _ = try await textOnlySink(verbosity, limit: limit).deliver(snapshot: makeSnapshot(), files: files)

                XCTAssertEqual(try sentTexts(), MarkdownV2Escaper.chunk(expected, limit: limit), "\(verbosity) \(limit)")
            }
        }
    }

    func testRepositoryAndWebhookSummaryMatchesTheOneRecordedBeforeTheOption() {
        let recorded: [(verbosity: SummaryVerbosity, digest: String)] = [
            (.compact, "5f065a95a3c826dd58141dc11abec967f01bfc5564018f64d3aa7e26e8f7bc7c"),
            (.standard, "e3ef8e7e73a1aeab6a6052a5f5341334b3d337b94c0c998372faa87e8948c851"),
            (.verbose, "b5c4ac367627959b79824de08e7d8dfe66aa3af3679aca6b3a070837db639d1a")
        ]
        for scenario in recorded {
            let markdown = SummaryMarkdownSerializer().serialize(makeSnapshot(), verbosity: scenario.verbosity)
            XCTAssertEqual(digest(Data(markdown.utf8)), scenario.digest, markdown)
        }
    }

    func testTextOnlySendsTheTextAndNoDocument() async throws {
        for verbosity in SummaryVerbosity.allCases {
            TelegramMockTransport.register()
            addRoutes()

            _ = try await textOnlySink(verbosity).deliver(snapshot: makeSnapshot(), files: files)

            let methods = Set(TelegramMockTransport.captured.compactMap { $0.url?.lastPathComponent })
            XCTAssertEqual(methods, ["sendMessage"], "\(verbosity)")
        }
    }

    func testTextOnlyNeverMentionsAnAttachment() async throws {
        for verbosity in SummaryVerbosity.allCases {
            TelegramMockTransport.register()
            addRoutes()

            _ = try await textOnlySink(verbosity).deliver(snapshot: makeSnapshot(), files: files)

            let text = try sentTexts().joined(separator: "\n")
            let workoutCount = verbosity == .compact ? 0 : 12
            XCTAssertEqual(text.components(separatedBy: "Time (UTC): ").count - 1, workoutCount, text)
            for word in ["json", "zip", "archive", "attach", "file"] {
                XCTAssertNil(text.range(of: word, options: .caseInsensitive), "\(word) in \(verbosity)\n\(text)")
            }
        }
    }

    func testTextOnlySaysHowManyLapsAndSegmentsAreLeftOut() async throws {
        addRoutes()

        _ = try await textOnlySink(.standard).deliver(snapshot: makeSnapshot(), files: files)

        let text = try sentTexts().joined(separator: "\n")
        XCTAssertEqual(text.components(separatedBy: "\n      2 more laps omitted\n").count - 1, 12, text)
        XCTAssertEqual(text.components(separatedBy: "\n      6 more segments omitted\n").count - 1, 12, text)
        XCTAssertEqual(text.components(separatedBy: "\n      6 segments from an overlapping series omitted\n").count - 1, 12, text)
        XCTAssertEqual(text.components(separatedBy: "Outdoor Run").count - 1, 12, text)
    }

    func testTextOnlySplitsLongTextAndReturnsTheLastTextMessage() async throws {
        addRoutes()

        let result = try await textOnlySink(.standard, limit: 700).deliver(snapshot: makeSnapshot(), files: files)

        let texts = try sentTexts()
        XCTAssertGreaterThan(texts.count, 2)
        XCTAssertTrue(texts.allSatisfy { $0.count <= 700 })
        XCTAssertTrue(texts.allSatisfy { ($0.components(separatedBy: "```").count - 1).isMultiple(of: 2) })
        let lastID = 9 + texts.count
        XCTAssertEqual(result, .success(reference: "\(lastID)", url: URL(string: "https://t.me/c/1234567890/\(lastID)")))
    }

    func testTextOnlyReturnsTheSingleTextMessage() async throws {
        addRoutes()

        let result = try await textOnlySink(.compact).deliver(snapshot: makeSnapshot(), files: files)

        XCTAssertEqual(try sentTexts().count, 1)
        XCTAssertEqual(result, .success(reference: "10", url: URL(string: "https://t.me/c/1234567890/10")))
    }

    func testTextOnlyRechecksAuthorizationBeforeEveryText() async throws {
        for allowed in [0, 1] {
            TelegramMockTransport.register()
            addRoutes()
            let gate = AuthorizationGate(allowed: allowed)
            let sink = textOnlySink(.standard, limit: 700, authorizePayload: { await gate.authorize() })

            do {
                _ = try await sink.deliver(snapshot: makeSnapshot(), files: files)
                XCTFail("expected consentRequired")
            } catch {
                XCTAssertEqual(error as? HealthExportAuthorizationError, .consentRequired)
            }
            XCTAssertEqual(TelegramMockTransport.captured.count, allowed)
        }
    }

    private struct ArchiveBuilderFailure: Error {}

    private final class ArchiveBuilderSpy: @unchecked Sendable {
        private let lock = NSLock()
        private let outcome: Result<Data, Error>
        private var calls: [[FileEntry]] = []

        init(outcome: Result<Data, Error>) {
            self.outcome = outcome
        }

        var received: [[FileEntry]] {
            lock.withLock { calls }
        }

        func build(_ files: [FileEntry]) throws -> Data {
            lock.withLock { calls.append(files) }
            return try outcome.get()
        }
    }

    private func controlledSink(
        _ verbosity: SummaryVerbosity,
        limit: Int = 4096,
        includesArchive: Bool,
        builder: ArchiveBuilderSpy
    ) -> TelegramSink {
        TelegramSink(
            credentials: credentials(verbosity),
            commitURL: URL(string: "https://github.com/u/r/commit/abc1234"),
            session: .shared,
            messageChunkLimit: limit,
            includesArchive: includesArchive,
            sleep: { _ in },
            buildArchive: { try builder.build($0) },
            makeBoundary: { "<BOUNDARY>" }
        )
    }

    private actor AuthorizationGate {
        private var remaining: Int

        init(allowed: Int) {
            remaining = allowed
        }

        func authorize() -> Bool {
            remaining -= 1
            return remaining >= 0
        }
    }

    private func textOnlySink(
        _ verbosity: SummaryVerbosity,
        limit: Int = 4096,
        authorizePayload: @escaping @Sendable () async -> Bool = { true }
    ) -> TelegramSink {
        TelegramSink(
            credentials: credentials(verbosity),
            commitURL: URL(string: "https://github.com/u/r/commit/abc1234"),
            session: .shared,
            messageChunkLimit: limit,
            includesArchive: false,
            authorizePayload: authorizePayload
        )
    }

    private func sentTexts(_ requests: [URLRequest] = TelegramMockTransport.captured) throws -> [String] {
        try requests.map { request in
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try XCTUnwrap(json["text"] as? String)
        }
    }

    private func credentials(_ verbosity: SummaryVerbosity) -> TelegramCredentials {
        TelegramCredentials(
            botToken: "111:AAA",
            chatID: "-1001234567890",
            verbosity: verbosity,
            includeGitHubLink: true,
            messageThreadID: 42
        )
    }

    private func addRoutes() {
        TelegramMockTransport.addRouteSequence(
            method: "POST",
            pathSuffix: "/sendMessage",
            responses: (10..<100).map { .json(["ok": true, "result": ["message_id": $0]]) }
        )
        TelegramMockTransport.addRoute(
            method: "POST",
            pathSuffix: "/sendDocument",
            response: .json(["ok": true, "result": ["message_id": 900]])
        )
    }

    private func recordable(_ request: URLRequest) throws -> Data {
        guard let range = try zipRange(in: request) else { return try serialized(request) }
        let boundary = try boundary(of: request)
        var body = try XCTUnwrap(request.httpBody)
        body.replaceSubrange(range, with: Data("<ZIP>".utf8))
        var normalized = request
        normalized.httpBody = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: boundary, with: "<BOUNDARY>").utf8)
        normalized.setValue("multipart/form-data; boundary=<BOUNDARY>", forHTTPHeaderField: "Content-Type")
        normalized.setValue(nil, forHTTPHeaderField: "Content-Length")
        return try serialized(normalized)
    }

    private func serialized(_ request: URLRequest) throws -> Data {
        let headers = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        let head = ["\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")"] + headers
        return Data((head.joined(separator: "\n") + "\n\n").utf8) + (try XCTUnwrap(request.httpBody))
    }

    private func boundary(of request: URLRequest) throws -> String {
        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        return try XCTUnwrap(contentType.components(separatedBy: "boundary=").last)
    }

    private func zipRange(in request: URLRequest) throws -> Range<Data.Index>? {
        guard request.url?.lastPathComponent == "sendDocument" else { return nil }
        let body = try XCTUnwrap(request.httpBody)
        let start = try XCTUnwrap(body.range(of: Data("Content-Type: application/zip\r\n\r\n".utf8))).upperBound
        let closing = Data("\r\n--\(try boundary(of: request))--\r\n".utf8)
        let end = try XCTUnwrap(body.range(of: closing, options: .backwards)).lowerBound
        return start..<end
    }

    private func archivedFiles(in request: URLRequest) throws -> [FileEntry] {
        let range = try XCTUnwrap(zipRange(in: request))
        let archive = try Archive(data: Data(try XCTUnwrap(request.httpBody)[range]), accessMode: .read)
        return try archive.map { entry in
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            return FileEntry(path: entry.path, data: data)
        }
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSnapshot() -> DailySnapshot {
        var snapshot = DailySnapshot(
            date: SampleFixtures.iso("2026-05-14T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-05-14T22:30:12Z"),
            deviceName: "Synthetic Phone",
            appVersion: "1.0.0"
        )
        snapshot.summaries = [
            "steps": SummaryFragment(metrics: ["total": .int(12_000), "sample_count": .int(3)], unit: "count"),
            "sleep": SummaryFragment(metrics: ["duration_minutes": .int(420)])
        ]
        snapshot.workouts = (0..<12).map(makeWorkout)
        return snapshot
    }

    private func makeWorkout(_ number: Int) -> WorkoutDTO {
        let start = SampleFixtures.iso("2026-05-14T00:00:00Z").addingTimeInterval(Double(number) * 7_200)
        func series(_ kind: WorkoutRecordedIntervalDTO.Kind, count: Int, seconds: Double) -> [WorkoutRecordedIntervalDTO] {
            (0..<count).map { index in
                WorkoutRecordedIntervalDTO(
                    kind: kind,
                    startDate: start.addingTimeInterval(Double(index) * seconds),
                    endDate: start.addingTimeInterval(Double(index + 1) * seconds),
                    durationSeconds: seconds
                )
            }
        }
        return WorkoutDTO(
            id: "synthetic-\(number)", type: .outdoorRun, startDate: start,
            endDate: start.addingTimeInterval(3_000), durationMinutes: 50,
            distanceKm: 10, activeEnergyKcal: 600, avgHeartRate: 150,
            maxHeartRate: 170, route: [], durationSeconds: 3_000, distanceMeters: 10_000,
            recordedIntervals: series(.lap, count: 6, seconds: 500)
                + series(.segment, count: 10, seconds: 300)
                + series(.segment, count: 6, seconds: 483)
        )
    }
}
