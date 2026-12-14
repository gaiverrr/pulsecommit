import Foundation

struct IntentDeadlineExceeded: Error, Equatable {}

final class IntentDeadline<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result<Value, Error>, Never>?
    private var outcome: Result<Value, Error>?

    static func run(
        timeoutNanoseconds: UInt64,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let race = IntentDeadline<Value>()
        let work = Task { try await operation() }
        let timer = Task {
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            work.cancel()
            race.finish(.failure(IntentDeadlineExceeded()))
        }
        Task {
            race.finish(await work.result)
            timer.cancel()
        }
        let outcome = await withTaskCancellationHandler {
            await race.wait()
        } onCancel: {
            work.cancel()
            timer.cancel()
            race.finish(.failure(CancellationError()))
        }
        return try outcome.get()
    }

    private func wait() async -> Result<Value, Error> {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(returning: outcome)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = result
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: result)
    }
}
