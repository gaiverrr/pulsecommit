import Foundation
import HealthCore

final class DeliveryRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func counting(_ authorize: @Sendable () async -> Bool) async -> Bool {
        guard await authorize() else { return false }
        increment()
        return true
    }

    private func increment() {
        lock.lock()
        defer { lock.unlock() }
        requests += 1
    }
}

enum DeliveryOutcomeClassifier {
    static func outcome(of error: any Error, requestsSent: Int?) -> DayLedgerOutcome {
        switch requestsSent {
        case 0: return .failed
        case 1: return isRefusedDelivery(error) ? .failed : .unknown
        default: return .unknown
        }
    }

    private static func isRefusedDelivery(_ error: any Error) -> Bool {
        switch error {
        case let error as TelegramSinkError:
            switch error {
            case .httpError(let status, _): return isRefusal(status)
            case .apiError(_, let code, _): return code.map(isRefusal) ?? false
            case .transportFailure(let code): return WebhookSinkError.transportFailure(code: code).isUnreachable
            case .invalidResponse, .decodingFailed, .emptyMessage: return false
            }
        case let error as WebhookDeliveryError:
            guard case .httpStatus(let status) = error.underlying else { return false }
            return isRefusal(status)
        default:
            return false
        }
    }

    private static func isRefusal(_ status: Int) -> Bool {
        (400..<500).contains(status) && status != 408
    }
}
