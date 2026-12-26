import XCTest
@testable import HealthCore

final class WebhookTestReplyTests: XCTestCase {
    private let frozenReply = """
    {
      "ok": true,
      "test": true,
      "receiver": "pulsecommit-relay",
      "subscriptions": {
        "daily_export": { "count": 1 },
        "workout": { "count": 1, "workout_types": ["outdoor_run"] }
      },
      "history_source": "github"
    }
    """

    private func outcome(_ body: String, status: Int = 200) -> WebhookTestReply.Outcome {
        WebhookTestReply(statusCode: status, body: Data(body.utf8)).outcome
    }

    private func subscriptions(_ json: String) -> WebhookTestReply.Outcome {
        outcome("{\"ok\":true,\"test\":true,\"receiver\":\"pulsecommit-relay\",\"subscriptions\":\(json)}")
    }

    private func check(_ response: WebhookMockTransport.Response) async throws -> WebhookTestReply {
        WebhookMockTransport.reset([.response(response)])
        return try await makeSink().checkConnection(appVersion: "1.2.0")
    }

    private func makeSink() throws -> WebhookSink {
        WebhookSink(
            configuration: try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: "https://hooks.example.com/ingest")), token: "s3cret-token"),
            session: WebhookMockTransport.makeSession(),
            minimumInterval: 0,
            sleep: { _ in },
            authorizePayload: { false }
        )
    }

    func test_frozenReplyIsAcceptedAndNamesTheFilter() async throws {
        let expected = WebhookTestReport(
            days: .subscribed(count: 1),
            workouts: .filtered(types: ["outdoor_run"], count: 1),
            history: .github
        )
        XCTAssertEqual(outcome(frozenReply), .relay(expected))
        let reply = try await check(.init(body: Data(frozenReply.utf8), headers: ["Content-Type": "application/json"]))
        XCTAssertEqual(reply, WebhookTestReply(statusCode: 200, outcome: .relay(expected)))
    }

    func test_404And405AreAWrongPathWithoutARelayHint() async throws {
        for status in [404, 405] {
            XCTAssertEqual(outcome("not found", status: status), .wrongPath(isRelay: false))
            let reply = try await check(.init(statusCode: status))
            XCTAssertEqual(reply, WebhookTestReply(statusCode: status, outcome: .wrongPath(isRelay: false)))
            XCTAssertEqual(WebhookMockTransport.captured.count, 1)
        }
    }

    func test_relayRefusalOnItsRootIsRecognised() async throws {
        let body = "{\"error\":\"method_not_allowed\",\"receiver\":\"pulsecommit-relay\"}"
        let reply = try await check(.init(statusCode: 405, body: Data(body.utf8), headers: ["Content-Type": "application/json"]))
        XCTAssertEqual(reply.outcome, .wrongPath(isRelay: true))
        XCTAssertEqual(outcome("{\"receiver\":\"someone-else\"}", status: 405), .wrongPath(isRelay: false))
    }

    func test_relayRootTextWith200IsAWrongPath() {
        XCTAssertEqual(outcome("pulsecommit-mcp remote, see /mcp\n"), .wrongPath(isRelay: true))
    }

    func test_markupIsAWrongPathForAny2xx() {
        for status in [200, 201, 202] {
            for page in ["\u{FEFF}\n <!DOCTYPE html><html></html>", "<HTML lang=\"en\">", "\n<!-- page --><html></html>"] {
                XCTAssertEqual(outcome(page, status: status), .wrongPath(isRelay: false), page)
            }
        }
    }

    func test_htmlContentTypeAloneIsJudgedByTheBody() async throws {
        func answer(_ body: String, status: Int = 200) async throws -> WebhookTestReply.Outcome {
            try await check(.init(
                statusCode: status, body: Data(body.utf8), headers: ["Content-Type": "text/html; charset=utf-8"]
            )).outcome
        }
        let plain = try await answer("ok")
        XCTAssertEqual(plain, .unverified)
        let empty = try await answer("", status: 204)
        XCTAssertEqual(empty, .unverified)
        let legacy = try await answer("{\"ok\":true,\"test\":true}")
        XCTAssertEqual(legacy, .acknowledged)
        let relay = try await answer(frozenReply)
        XCTAssertEqual(relay, outcome(frozenReply))
        guard case .relay = relay else { return XCTFail("a relay reply must be read from its body") }
        let page = try await answer("<!doctype html><title>Home</title>")
        XCTAssertEqual(page, .wrongPath(isRelay: false))
    }

    func test_zeroCountsAreNobody() {
        XCTAssertEqual(
            subscriptions("{\"daily_export\":{\"count\":0},\"workout\":{\"count\":0}}"),
            .relay(WebhookTestReport(days: .nobody, workouts: .nobody))
        )
    }

    func test_mixedKindsStayIndependent() {
        XCTAssertEqual(
            subscriptions("{\"daily_export\":{\"count\":2},\"workout\":{\"count\":0}}"),
            .relay(WebhookTestReport(days: .subscribed(count: 2), workouts: .nobody))
        )
        XCTAssertEqual(
            subscriptions("{\"daily_export\":{\"count\":0},\"workout\":{\"count\":3,\"workout_types\":null}}"),
            .relay(WebhookTestReport(days: .nobody, workouts: .everyType(count: 3)))
        )
        XCTAssertEqual(
            subscriptions("{\"daily_export\":\"x\",\"workout\":{\"count\":0}}"),
            .relay(WebhookTestReport(days: .unknown, workouts: .nobody))
        )
    }

    func test_missingIsUnknownAndNeverZero() {
        XCTAssertEqual(subscriptions("{}"), .relay(WebhookTestReport(days: .unknown, workouts: .unknown)))
        XCTAssertEqual(
            subscriptions("{\"daily_export\":{\"count\":0}}"),
            .relay(WebhookTestReport(days: .nobody, workouts: .unknown))
        )
    }

    func test_absentFilterDiffersFromNull() {
        XCTAssertEqual(
            subscriptions("{\"workout\":{\"count\":1}}"),
            .relay(WebhookTestReport(days: .unknown, workouts: .unknownFilter(count: 1)))
        )
        XCTAssertEqual(
            subscriptions("{\"workout\":{\"count\":1,\"workout_types\":null}}"),
            .relay(WebhookTestReport(days: .unknown, workouts: .everyType(count: 1)))
        )
    }

    func test_malformedFieldsAreUnknown() {
        for value in ["7", "null", "[]", "\"x\""] {
            XCTAssertEqual(subscriptions(value), .relay(WebhookTestReport(days: .unknown, workouts: .unknown)), value)
        }
        for count in ["-1", "\"1\"", "true", "1.5", "null", "{}"] {
            XCTAssertEqual(
                subscriptions("{\"daily_export\":{\"count\":\(count)},\"workout\":{\"count\":\(count)}}"),
                .relay(WebhookTestReport(days: .unknown, workouts: .unknown)),
                count
            )
        }
        for types in ["[]", "\"outdoor_run\"", "[1]", "[\"outdoor_run\",7]", "[\"<b>run</b>\"]", "[\"\"]", "[\"\(String(repeating: "a", count: 65))\"]"] {
            XCTAssertEqual(
                subscriptions("{\"workout\":{\"count\":1,\"workout_types\":\(types)}}"),
                .relay(WebhookTestReport(days: .unknown, workouts: .unknownFilter(count: 1))),
                types
            )
        }
    }

    func test_legacyReplyIsAcknowledgedOnly() {
        XCTAssertEqual(outcome("{\"ok\":true,\"test\":true}"), .acknowledged)
    }

    func test_fieldsFromAnUnknownReceiverAreNotTrusted() {
        for receiver in ["\"someone-else\"", "null", "1"] {
            let body = frozenReply.replacingOccurrences(of: "\"pulsecommit-relay\"", with: receiver)
            XCTAssertEqual(outcome(body), .acknowledged, receiver)
        }
    }

    func test_relayWithoutAffirmativeMarkersIsNotTrusted() {
        for marker in ["\"ok\": true,", "\"test\": true,"] {
            XCTAssertEqual(outcome(frozenReply.replacingOccurrences(of: marker, with: "")), .unverified, marker)
        }
        XCTAssertEqual(outcome(frozenReply.replacingOccurrences(of: "\"test\": true", with: "\"test\": \"true\"")), .unverified)
    }

    func test_negativeAndIgnoredRepliesAreDeclined() {
        for body in [
            "{\"ok\":false}",
            "{\"ok\":true,\"test\":false}",
            "{\"ok\":true,\"ignored\":true}",
            "{\"ok\":true,\"test\":true,\"ignored\":true}",
            frozenReply.replacingOccurrences(of: "\"ok\": true", with: "\"ok\": false")
        ] {
            XCTAssertEqual(outcome(body), .declined, body)
        }
    }

    func test_emptyAndUnrelatedRepliesAreUnverified() {
        for body in ["", "ok", "[]", "null", "{", "{}", "{\"ok\":true}", "{\"status\":\"queued\"}", "{\"history_source\":\"demo\"}"] {
            XCTAssertEqual(outcome(body), .unverified, body)
        }
    }

    func test_historyIsReadFromTheRelay() {
        func history(_ fields: String) -> WebhookTestReply.Outcome {
            outcome("{\"ok\":true,\"test\":true,\"receiver\":\"pulsecommit-relay\",\(fields)}")
        }
        func report(_ history: WebhookTestReport.History) -> WebhookTestReply.Outcome {
            .relay(WebhookTestReport(days: .unknown, workouts: .unknown, history: history))
        }
        XCTAssertEqual(history("\"history_source\":\"demo\""), report(.demo))
        XCTAssertEqual(history("\"history_source\":\"gitlab\""), report(.unknown))
        XCTAssertEqual(history("\"history_source\":1"), report(.unknown))
        XCTAssertEqual(history("\"history_configuration\":\"unavailable\""), report(.unavailable))
    }

    func test_exactlySixteenKilobytesIsReadAndOneMoreByteIsNotParsed() async throws {
        let limit = WebhookTestReply.maxBodyBytes
        XCTAssertEqual(limit, 16_384)
        let padded = frozenReply + String(repeating: " ", count: limit - frozenReply.utf8.count)
        let fitting = try await check(.init(body: Data(padded.utf8)))
        guard case .relay = fitting.outcome else { return XCTFail("a reply of exactly 16 KB must be read") }
        for extra in [" ", "x", String(repeating: " ", count: limit * 4)] {
            let oversized = try await check(.init(body: Data((padded + extra).utf8)))
            XCTAssertEqual(oversized.outcome, .unverified)
        }
        let page = "<!doctype html>" + String(repeating: "x", count: limit * 4)
        let html = try await check(.init(body: Data(page.utf8)))
        XCTAssertEqual(html.outcome, .wrongPath(isRelay: false))
    }

    func test_receiptStopsAtTheLimitOfAChunkedReplyThatNeverEnds() async throws {
        EndlessTransport.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EndlessTransport.self]
        let sink = WebhookSink(
            configuration: try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: "https://endless.example.com/ingest")), token: nil),
            session: URLSession(configuration: configuration),
            minimumInterval: 0,
            sleep: { _ in }
        )
        let stopped = expectation(description: "transfer cancelled")
        EndlessTransport.onStop = { stopped.fulfill() }
        let answered = expectation(description: "reply returned before the body ended")
        let task = Task {
            let reply = try await sink.checkConnection(appVersion: "1.2.0")
            answered.fulfill()
            return reply
        }
        await fulfillment(of: [answered, stopped], timeout: 20)
        task.cancel()
        let reply = try await task.value
        XCTAssertEqual(reply.outcome, .unverified)
    }

    private final class EndlessTransport: URLProtocol {
        nonisolated(unsafe) static var onStop: (() -> Void)?

        static func reset() { onStop = nil }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let headers = ["Content-Type": "application/json", "Transfer-Encoding": "chunked"]
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{\"ok\":true,\"test\":true}".utf8))
            for _ in 0..<64 {
                client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 1024))
            }
        }

        override func stopLoading() { Self.onStop?() }
    }

    func test_otherFailuresKeepTheirErrors() async throws {
        for status in [400, 401, 403, 413] {
            do {
                _ = try await check(.init(statusCode: status, body: Data(frozenReply.utf8)))
                XCTFail("expected an error for \(status)")
            } catch {
                XCTAssertEqual(error as? WebhookSinkError, .httpStatus(status))
            }
        }
        WebhookMockTransport.reset(Array(repeating: .failure(.notConnectedToInternet), count: 3))
        do {
            _ = try await makeSink().checkConnection(appVersion: "1.2.0")
            XCTFail("expected a network error")
        } catch {
            XCTAssertEqual(error as? WebhookSinkError, .transportFailure(code: -1009))
        }
        XCTAssertEqual(WebhookMockTransport.captured.count, 3)
    }

    func test_redirectIsRefused() async throws {
        do {
            _ = try await check(.init(statusCode: 302, headers: ["Location": "https://elsewhere.example.net/"]))
            XCTFail("expected a refused redirect")
        } catch {
            XCTAssertEqual(error as? WebhookSinkError, .redirectRefused(302))
        }
        XCTAssertEqual(WebhookMockTransport.captured.count, 1)
    }

    func test_sendTestStillThrowsForAWrongPath() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 404))])
        do {
            _ = try await makeSink().sendTest(appVersion: "1.2.0")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? WebhookSinkError, .httpStatus(404))
        }
    }
}
