import Foundation

public enum WebhookSinkError: Error, Equatable, Sendable {
    case httpStatus(Int)
    case redirectRefused(Int)
    case transportFailure(code: Int)
    case invalidResponse
    case missingSummary
    case invalidSummary
    case notSent

    static let unreachableTransportCodes: Set<Int> = [
        URLError.Code.notConnectedToInternet.rawValue,
        URLError.Code.cannotFindHost.rawValue,
        URLError.Code.cannotConnectToHost.rawValue,
        URLError.Code.dnsLookupFailed.rawValue,
        URLError.Code.dataNotAllowed.rawValue,
        URLError.Code.internationalRoamingOff.rawValue,
        URLError.Code.secureConnectionFailed.rawValue,
        URLError.Code.serverCertificateHasBadDate.rawValue,
        URLError.Code.serverCertificateUntrusted.rawValue,
        URLError.Code.serverCertificateHasUnknownRoot.rawValue,
        URLError.Code.serverCertificateNotYetValid.rawValue,
        URLError.Code.clientCertificateRejected.rawValue,
        URLError.Code.clientCertificateRequired.rawValue
    ]

    public var isUnreachable: Bool {
        guard case .transportFailure(let code) = self else { return false }
        return Self.unreachableTransportCodes.contains(code)
    }
}

extension WebhookSinkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            let base = "Endpoint returned HTTP \(status)"
            switch status {
            case 401, 403: return "\(base). Check the token."
            case 404: return "\(base). Check the URL."
            case 413: return "\(base). The export is too large for this endpoint."
            case 429: return "\(base). The endpoint is rate limiting requests."
            default: return base
            }
        case .redirectRefused(let status):
            return "Endpoint redirected (HTTP \(status)). Redirects are refused; enter the final URL."
        case .transportFailure(let code):
            switch code {
            case -1009: return "No internet connection (\(code))"
            case -1001: return "The endpoint did not respond in 30 seconds (\(code))"
            case -1200: return "The HTTPS connection to the endpoint failed (\(code))"
            case -1204 ... -1201: return "The endpoint's HTTPS certificate is not trusted (\(code))"
            case -1205: return "The endpoint rejected the client certificate (\(code))"
            case -1206: return "The endpoint requires a client certificate (\(code))"
            default: return "Network error (\(code))"
            }
        case .invalidResponse:
            return "Endpoint returned a non-HTTP response"
        case .missingSummary:
            return "This export has no summary.json to send"
        case .invalidSummary:
            return "This export's summary.json is not valid JSON"
        case .notSent:
            return "The request was not sent"
        }
    }
}

public struct WebhookDelivery: Equatable, Sendable {
    public let statusCode: Int
    public let idempotencyKey: String

    public init(statusCode: Int, idempotencyKey: String) {
        self.statusCode = statusCode
        self.idempotencyKey = idempotencyKey
    }
}

public final class WebhookSink: Sink {
    public let id: String

    private let configuration: WebhookConfiguration
    private let session: URLSession
    private let minimumInterval: TimeInterval
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let authorizePayload: @Sendable () async -> Bool
    private let pacer = RequestPacer()
    private let maxAttempts = 3
    private let maxRetryAfter: UInt64 = 5

    public convenience init(
        id: String = "webhook",
        configuration: WebhookConfiguration,
        session: URLSession,
        authorizePayload: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.init(
            id: id,
            configuration: configuration,
            session: session,
            minimumInterval: 2,
            sleep: { try await Task.sleep(nanoseconds: $0) },
            authorizePayload: authorizePayload
        )
    }

    init(
        id: String = "webhook",
        configuration: WebhookConfiguration,
        session: URLSession,
        minimumInterval: TimeInterval,
        sleep: @escaping @Sendable (UInt64) async throws -> Void,
        authorizePayload: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.id = id
        self.configuration = configuration
        self.session = session
        self.minimumInterval = minimumInterval
        self.sleep = sleep
        self.authorizePayload = authorizePayload
    }

    public func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        try await deliver(snapshot: snapshot, files: files, onAttempt: nil)
    }

    public func deliver(
        snapshot: DailySnapshot,
        files: [FileEntry],
        onAttempt: AttemptHandler?
    ) async throws -> SinkResult {
        let delivery = try await deliverDaily(snapshot: snapshot, files: files, onAttempt: onAttempt)
        return .success(reference: delivery.idempotencyKey, url: nil)
    }

    public var host: String { configuration.host }

    public func deliverDaily(
        snapshot: DailySnapshot,
        files: [FileEntry],
        onAttempt: AttemptHandler?
    ) async throws -> WebhookDelivery {
        let payload = try WebhookPayload.daily(snapshot: snapshot, files: files)
        let status = try await post(
            body: payload.body,
            requestID: payload.idempotencyKey,
            appVersion: snapshot.appVersion,
            requiresConsent: true,
            onAttempt: onAttempt
        )
        return WebhookDelivery(statusCode: status, idempotencyKey: payload.idempotencyKey)
    }

    public func deliverWorkout(
        _ workout: WorkoutDTO,
        timeZoneIdentifier: String,
        appVersion: String
    ) async throws -> WebhookDelivery {
        let payload = try WebhookPayload.workout(workout, timeZoneIdentifier: timeZoneIdentifier)
        let status = try await post(
            body: payload.body,
            requestID: payload.idempotencyKey,
            appVersion: appVersion,
            requiresConsent: true,
            timeout: 10,
            reportsDefiniteOutcome: true,
            onAttempt: nil
        )
        return WebhookDelivery(statusCode: status, idempotencyKey: payload.idempotencyKey)
    }

    public func sendTest(appVersion: String, now: Date = Date()) async throws -> Int {
        let status = try await checkConnection(appVersion: appVersion, now: now).statusCode
        guard !WebhookTestReply.isWrongPath(status) else { throw WebhookSinkError.httpStatus(status) }
        return status
    }

    public func checkConnection(appVersion: String, now: Date = Date()) async throws -> WebhookTestReply {
        let body = try WebhookPayload.test(appVersion: appVersion, sentAt: now)
        let requestID = "pc-test-" + UUID().uuidString.lowercased().prefix(12)
        return try await exchange(
            body: body,
            requestID: String(requestID),
            appVersion: appVersion,
            requiresConsent: false,
            onAttempt: nil,
            send: { [session] request in
                let (bytes, response) = try await session.bytes(for: request, delegate: RedirectBlocker())
                defer { bytes.task.cancel() }
                var received = Data()
                for try await byte in bytes {
                    received.append(byte)
                    if received.count > WebhookTestReply.maxBodyBytes { break }
                }
                return (received, response)
            },
            accept: { http, received in
                guard (200..<300).contains(http.statusCode) || WebhookTestReply.isWrongPath(http.statusCode) else { return nil }
                return WebhookTestReply(
                    statusCode: http.statusCode,
                    contentType: http.value(forHTTPHeaderField: "Content-Type"),
                    body: received
                )
            }
        )
    }

    private func makeRequest(body: Data, requestID: String, appVersion: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("PulseCommit/\(appVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(requestID, forHTTPHeaderField: "Idempotency-Key")
        request.setValue(requestID, forHTTPHeaderField: "X-Request-ID")
        if let auth = configuration.authorizationHeader {
            request.setValue(auth.value, forHTTPHeaderField: auth.name)
        }
        return request
    }

    private func post(
        body: Data,
        requestID: String,
        appVersion: String,
        requiresConsent: Bool,
        timeout: TimeInterval = 30,
        reportsDefiniteOutcome: Bool = false,
        onAttempt: AttemptHandler?
    ) async throws -> Int {
        try await exchange(
            body: body,
            requestID: requestID,
            appVersion: appVersion,
            requiresConsent: requiresConsent,
            timeout: timeout,
            reportsDefiniteOutcome: reportsDefiniteOutcome,
            onAttempt: onAttempt,
            send: { [session] in try await session.data(for: $0, delegate: RedirectBlocker()) },
            accept: { http, _ in (200..<300).contains(http.statusCode) ? http.statusCode : nil }
        )
    }

    private func exchange<Reply>(
        body: Data,
        requestID: String,
        appVersion: String,
        requiresConsent: Bool,
        timeout: TimeInterval = 30,
        reportsDefiniteOutcome: Bool = false,
        onAttempt: AttemptHandler?,
        send: (URLRequest) async throws -> (Data, URLResponse),
        accept: (HTTPURLResponse, Data) -> Reply?
    ) async throws -> Reply {
        let request = makeRequest(body: body, requestID: requestID, appVersion: appVersion, timeout: timeout)
        var lastError = WebhookSinkError.invalidResponse
        var ambiguous: WebhookSinkError?
        var answered = false
        var reason = "starting"

        func pause(_ operation: () async throws -> Void) async throws {
            do {
                try await operation()
            } catch is CancellationError where reportsDefiniteOutcome {
                throw ambiguous ?? (answered ? lastError : .notSent)
            }
        }

        for attempt in 1...maxAttempts {
            if attempt > 1 {
                await onAttempt?(attempt - 1, maxAttempts, reason)
            }
            try await pause { try await pacer.wait(minimumInterval: minimumInterval, sleep: sleep) }
            if requiresConsent, !(await authorizePayload()) {
                if let ambiguous { throw ambiguous }
                throw HealthExportAuthorizationError.consentRequired
            }

            let received: Data
            let response: URLResponse
            do {
                (received, response) = try await send(request)
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                lastError = .transportFailure(code: error.code.rawValue)
                answered = true
                reason = "network error"
                if reportsDefiniteOutcome {
                    if lastError.isUnreachable { throw ambiguous ?? lastError }
                    ambiguous = ambiguous ?? lastError
                }
                if attempt < maxAttempts { try await pause { try await sleep(backoff(attempt: attempt)) } }
                continue
            }

            guard let http = response as? HTTPURLResponse else { throw WebhookSinkError.invalidResponse }
            if let reply = accept(http, received) { return reply }
            let status = http.statusCode
            switch status {
            case 300..<400:
                throw WebhookSinkError.redirectRefused(status)
            case 408, 429, 500..<600:
                lastError = .httpStatus(status)
                answered = true
                reason = status == 429 ? "rate limited" : "HTTP \(status)"
                if attempt < maxAttempts {
                    let delay = retryAfter(http) ?? backoff(attempt: attempt)
                    try await pause { try await sleep(delay) }
                }
            default:
                throw WebhookSinkError.httpStatus(status)
            }
        }
        throw ambiguous ?? lastError
    }

    private func backoff(attempt: Int) -> UInt64 {
        UInt64(attempt) * 1_000_000_000
    }

    private func retryAfter(_ response: HTTPURLResponse) -> UInt64? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After"),
              let seconds = UInt64(raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        return min(seconds, maxRetryAfter) * 1_000_000_000
    }
}

actor RequestPacer {
    private let clock = ContinuousClock()
    private var nextSlot: ContinuousClock.Instant?

    func wait(minimumInterval: TimeInterval, sleep: @Sendable (UInt64) async throws -> Void) async throws {
        let now = clock.now
        let start = max(now, nextSlot ?? now)
        nextSlot = start + .milliseconds(Int64(max(0, minimumInterval) * 1000))
        let delay = start - now
        guard delay > .zero else { return }
        let nanos = UInt64(delay.components.seconds) * 1_000_000_000
            + UInt64(delay.components.attoseconds / 1_000_000_000)
        try await sleep(nanos)
    }
}

final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
