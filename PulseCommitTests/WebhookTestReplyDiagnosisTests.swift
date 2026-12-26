import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class WebhookTestReplyDiagnosisTests: XCTestCase {
    private final class Transport: URLProtocol {
        struct Reply {
            var status = 200
            var headers = ["Content-Type": "application/json"]
            var chunks: [Data] = []
            var failure: URLError.Code?
        }

        nonisolated(unsafe) static var reply = Reply()
        nonisolated(unsafe) static var requests: [URLRequest] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.requests.append(request)
            if let failure = Self.reply.failure {
                client?.urlProtocol(self, didFailWithError: URLError(failure))
                return
            }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url, statusCode: Self.reply.status, httpVersion: "HTTP/1.1", headerFields: Self.reply.headers
                  ) else { return }
            if let location = Self.reply.headers["Location"], let target = URL(string: location) {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in Self.reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private actor Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var isOpen = false
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    private let answer = "hooks.example.com · HTTP "
    private let notForwarded = "Tests are not forwarded to the agent, so this does not show that the agent replies."
    private let unverified = "Server responded. Test handling and subscriptions could not be verified."
    private let draft = WebhookSettingsDraft(
        endpoint: "https://hooks.example.com/ingest", token: "tok_synthetic", tokenHeader: "Authorization"
    )

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Transport.self]
        return URLSession(configuration: configuration)
    }

    private func diagnose(_ reply: Transport.Reply) async throws -> WebhookDestinationDiagnosis {
        Transport.requests = []
        Transport.reply = reply
        let model = WebhookDestinationModel(
            initialDraft: draft, checkConnection: WebhookDestinationModel.liveCheck(session: session())
        )
        await model.sendTest()
        return try XCTUnwrap(WebhookDestinationDiagnosis(status: model.testStatus))
    }

    private func diagnose(_ body: String, status: Int = 200, contentType: String = "application/json") async throws -> WebhookDestinationDiagnosis {
        try await diagnose(.init(status: status, headers: ["Content-Type": contentType], chunks: [Data(body.utf8)]))
    }

    private func relay(_ fields: String) -> String {
        "{\"ok\":true,\"test\":true,\"receiver\":\"pulsecommit-relay\",\(fields)}"
    }

    func test_wrongPathNamesIngestOnlyForTheRelay() async throws {
        for (body, status, type) in [("", 404, "text/plain"), ("nope", 405, "text/plain"), ("<html></html>", 200, "text/plain"), ("<!-- page --><html></html>", 202, "text/html")] {
            let diagnosis = try await diagnose(body, status: status, contentType: type)
            XCTAssertEqual(diagnosis.tone, .failure)
            XCTAssertEqual(diagnosis.headline, answer + "\(status)")
            XCTAssertEqual(diagnosis.details, ["The path in the URL looks wrong."])
        }
        let refusal = "{\"error\":\"method_not_allowed\",\"receiver\":\"pulsecommit-relay\"}"
        for (body, status, type) in [("pulsecommit-mcp remote, see /mcp\n", 200, "text/plain"), (refusal, 405, "application/json")] {
            let diagnosis = try await diagnose(body, status: status, contentType: type)
            XCTAssertEqual(diagnosis.details, [
                "The path in the URL looks wrong.",
                "This is a Pulse Commit relay. Its webhook path is /ingest."
            ])
        }
    }

    func test_relayWithoutSubscriptionsNamesDaysAndWorkoutsApart() async throws {
        let diagnosis = try await diagnose(relay(
            "\"subscriptions\":{\"daily_export\":{\"count\":0},\"workout\":{\"count\":0}},\"history_source\":\"github\""
        ))
        XCTAssertEqual(diagnosis.tone, .warning)
        XCTAssertEqual(diagnosis.details, [
            "The address is right. Nobody is subscribed.",
            "Days: no subscription",
            "Workouts: no subscription",
            notForwarded
        ])
    }

    func test_relayWithSubscriptionsNamesTheTypesAndDemoHistory() async throws {
        let diagnosis = try await diagnose(relay(
            "\"subscriptions\":{\"daily_export\":{\"count\":2},\"workout\":{\"count\":1,\"workout_types\":[\"outdoor_run\",\"yoga\"]}},\"history_source\":\"demo\""
        ))
        XCTAssertEqual(diagnosis.tone, .success)
        XCTAssertEqual(diagnosis.headline, answer + "200")
        XCTAssertEqual(diagnosis.details, [
            "The relay accepted the test.",
            "Days: 2 subscriptions",
            "Workouts: 1 subscription, only these types: outdoor run, yoga",
            notForwarded,
            "The relay's history tools show demo data."
        ])
    }

    func test_mixedAndUnknownKindsStayIndependent() async throws {
        let mixed = try await diagnose(relay(
            "\"subscriptions\":{\"daily_export\":{\"count\":0},\"workout\":{\"count\":1,\"workout_types\":null}}"
        ))
        XCTAssertEqual(mixed.tone, .success)
        XCTAssertEqual(mixed.details, [
            "The relay accepted the test.", "Days: no subscription", "Workouts: 1 subscription, every type", notForwarded
        ])
        let partial = try await diagnose(relay("\"subscriptions\":{\"daily_export\":{\"count\":\"0\"},\"workout\":{\"count\":1}}"))
        XCTAssertEqual(partial.details, [
            "The relay accepted the test.", "Days: subscription status unknown", "Workouts: 1 subscription, type filter unknown", notForwarded
        ])
        let broken = try await diagnose(relay("\"history_configuration\":\"unavailable\""))
        XCTAssertEqual(broken.tone, .neutral)
        XCTAssertEqual(broken.details, [
            "The relay accepted the test.",
            "Days: subscription status unknown",
            "Workouts: subscription status unknown",
            notForwarded,
            "The relay's history settings are not valid. Its history tools do not work."
        ])
    }

    func test_legacyAcknowledgementLeavesSubscriptionsUnavailable() async throws {
        let diagnosis = try await diagnose("{\"ok\":true,\"test\":true}")
        XCTAssertEqual(diagnosis.tone, .success)
        XCTAssertEqual(diagnosis.details, ["Test acknowledged. Subscription status unavailable."])
    }

    func test_negativeAndIgnoredRepliesNeverShowAcceptance() async throws {
        for body in ["{\"ok\":false}", "{\"ok\":true,\"test\":false}", "{\"ok\":true,\"ignored\":true}", relay("\"ignored\":true")] {
            let diagnosis = try await diagnose(body)
            XCTAssertEqual(diagnosis.tone, .warning, body)
            XCTAssertEqual(diagnosis.details, ["Server responded but did not accept the test."], body)
        }
    }

    func test_emptyAndUnrelatedRepliesAreNotVerified() async throws {
        for body in ["", "ok", "{\"status\":\"queued\"}", "{"] {
            let diagnosis = try await diagnose(body, status: 202)
            XCTAssertEqual(diagnosis.tone, .neutral, body)
            XCTAssertEqual(diagnosis.headline, answer + "202")
            XCTAssertEqual(diagnosis.details, [unverified], body)
        }
    }

    func test_plainAndRelayRepliesSentAsHTMLAreJudgedByTheirBody() async throws {
        let plain = try await diagnose("ok", contentType: "text/html")
        XCTAssertEqual(plain.details, [unverified])
        let relayed = try await diagnose(relay("\"subscriptions\":{\"daily_export\":{\"count\":1}}"), contentType: "text/html")
        XCTAssertEqual(relayed.tone, .success)
        XCTAssertEqual(relayed.details.first, "The relay accepted the test.")
    }

    func test_oversizedChunkedAcknowledgementIsNotVerified() async throws {
        let acknowledgement = Data("{\"ok\":true,\"test\":true}".utf8)
        let chunks = [acknowledgement] + Array(repeating: Data(repeating: 0x20, count: 1024), count: 16)
        let diagnosis = try await diagnose(.init(
            headers: ["Content-Type": "application/json", "Transfer-Encoding": "chunked"], chunks: chunks
        ))
        XCTAssertEqual(diagnosis.details, [unverified])
        let fitting = try await diagnose(.init(chunks: Array(chunks.dropLast())))
        XCTAssertEqual(fitting.details, ["Test acknowledged. Subscription status unavailable."])
    }

    func test_otherErrorsKeepTheirText() async throws {
        let unauthorized = try await diagnose("{\"error\":\"unauthorized\"}", status: 401)
        XCTAssertEqual(unauthorized.headline, "Endpoint returned HTTP 401. Check the token.")
        XCTAssertEqual(unauthorized.tone, .failure)
        XCTAssertEqual(unauthorized.details, [])

        let redirected = try await diagnose(.init(status: 302, headers: ["Location": "https://elsewhere.example.net/"]))
        XCTAssertEqual(redirected.headline, "Endpoint redirected (HTTP 302). Redirects are refused; enter the final URL.")
        XCTAssertEqual(Transport.requests.map(\.url?.host), ["hooks.example.com"])

        let cancelled = try await diagnose(.init(failure: .cancelled))
        XCTAssertEqual(cancelled.tone, .failure)
    }

    func test_editingWhileTheReplyIsOnItsWayDropsTheDiagnosis() async throws {
        Transport.reply = .init(chunks: [Data("{\"ok\":true,\"test\":true}".utf8)])
        let live = WebhookDestinationModel.liveCheck(session: session())
        let gate = Gate()
        let received = expectation(description: "reply received")
        let model = WebhookDestinationModel(initialDraft: draft, checkConnection: { configuration, version in
            let reply = try await live(configuration, version)
            received.fulfill()
            await gate.wait()
            return reply
        })
        let running = Task { await model.sendTest() }
        await fulfillment(of: [received], timeout: 20)
        XCTAssertEqual(model.testStatus, .sending)
        model.endpoint = "https://hooks.example.com/other"
        await gate.open()
        await running.value
        XCTAssertEqual(model.testStatus, .idle)
        XCTAssertNil(WebhookDestinationDiagnosis(status: model.testStatus))
    }
}
