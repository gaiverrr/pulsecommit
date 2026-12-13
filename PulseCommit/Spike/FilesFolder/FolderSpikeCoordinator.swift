#if SPIKE_FILES_FOLDER
import Foundation

enum FolderSpikeCoordinationAccess: String, Sendable {
    case read
    case writeMerging
    case writeReplacing
}

struct FolderSpikeCoordinationTiming: Equatable, Sendable {
    var waitMs: Int
    var bodyMs: Int
}

enum FolderSpikeCoordinationError: Error, Equatable {
    case timedOut(waitedMs: Int, cancelEndedRequest: Bool)
}

extension FolderSpikeCoordinationError: CustomNSError {
    static var errorDomain: String { "FolderSpikeCoordination" }

    var errorCode: Int {
        switch self {
        case .timedOut(_, let cancelEndedRequest): return cancelEndedRequest ? 1 : 2
        }
    }
}

protocol FolderSpikeCoordinating {
    func coordinate(
        _ access: FolderSpikeCoordinationAccess,
        at url: URL,
        timeout: TimeInterval,
        body: @escaping (URL) throws -> Void
    ) throws -> FolderSpikeCoordinationTiming
}

func folderSpikeMilliseconds(since start: ContinuousClock.Instant) -> Int {
    let elapsed = ContinuousClock.now - start
    return Int(elapsed.components.seconds) * 1000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
}

final class SystemFolderSpikeCoordinator: FolderSpikeCoordinating {
    private let cancelGrace: TimeInterval

    init(cancelGrace: TimeInterval = 5) {
        self.cancelGrace = cancelGrace
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var granted = false
        private var result: Result<FolderSpikeCoordinationTiming, Error>?

        func markGranted() {
            lock.lock()
            granted = true
            lock.unlock()
        }

        var isGranted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return granted
        }

        func finish(_ value: Result<FolderSpikeCoordinationTiming, Error>) {
            lock.lock()
            result = value
            lock.unlock()
        }

        var finished: Result<FolderSpikeCoordinationTiming, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }

    func coordinate(
        _ access: FolderSpikeCoordinationAccess,
        at url: URL,
        timeout: TimeInterval,
        body: @escaping (URL) throws -> Void
    ) throws -> FolderSpikeCoordinationTiming {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let state = State()
        let done = DispatchSemaphore(value: 0)
        let start = ContinuousClock.now

        let thread = Thread {
            var coordinationError: NSError?
            var bodyError: Error?
            var waitMs = 0
            var bodyMs = 0
            let accessor: (URL) -> Void = { granted in
                state.markGranted()
                waitMs = folderSpikeMilliseconds(since: start)
                let bodyStart = ContinuousClock.now
                do {
                    try body(granted)
                } catch {
                    bodyError = error
                }
                bodyMs = folderSpikeMilliseconds(since: bodyStart)
            }
            switch access {
            case .read:
                coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError, byAccessor: accessor)
            case .writeMerging:
                coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError, byAccessor: accessor)
            case .writeReplacing:
                coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError, byAccessor: accessor)
            }
            if let failure = coordinationError ?? bodyError {
                state.finish(.failure(failure))
            } else {
                state.finish(.success(FolderSpikeCoordinationTiming(waitMs: waitMs, bodyMs: bodyMs)))
            }
            done.signal()
        }
        thread.qualityOfService = Thread.current.qualityOfService
        thread.start()

        if done.wait(timeout: .now() + timeout) == .timedOut {
            if state.isGranted {
                done.wait()
            } else {
                coordinator.cancel()
                let ended = done.wait(timeout: .now() + cancelGrace) == .success
                if ended, state.isGranted, let finished = state.finished {
                    return try finished.get()
                }
                throw FolderSpikeCoordinationError.timedOut(
                    waitedMs: folderSpikeMilliseconds(since: start),
                    cancelEndedRequest: ended
                )
            }
        }
        guard let finished = state.finished else {
            throw FolderSpikeCoordinationError.timedOut(waitedMs: folderSpikeMilliseconds(since: start), cancelEndedRequest: false)
        }
        return try finished.get()
    }
}
#endif
