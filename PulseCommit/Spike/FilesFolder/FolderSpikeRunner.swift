#if SPIKE_FILES_FOLDER
import Foundation
import UIKit

struct FolderSpikeEnvironmentSnapshot: Equatable, Sendable {
    var protectedDataAvailable: Bool
    var appState: String
}

protocol FolderSpikeEnvironment {
    func snapshot() async -> FolderSpikeEnvironmentSnapshot
    var header: String { get }
}

struct SystemFolderSpikeEnvironment: FolderSpikeEnvironment {
    func snapshot() async -> FolderSpikeEnvironmentSnapshot {
        await MainActor.run {
            let state: String
            switch UIApplication.shared.applicationState {
            case .active: state = "active"
            case .inactive: state = "inactive"
            case .background: state = "background"
            @unknown default: state = "unknown"
            }
            return FolderSpikeEnvironmentSnapshot(
                protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
                appState: state
            )
        }
    }

    var header: String {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info?["CFBundleVersion"] as? String) ?? "?"
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        let processAge = Self.processAgeMs().map(String.init) ?? "unknown"
        return "ios=\(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: " ", with: "_")) "
            + "model=\(Self.modelIdentifier()) app=\(version)(\(build)) sha=\(BuildIdentity.gitSHA) "
            + "config=\(configuration) bundle=\(Bundle.main.bundleIdentifier ?? "?") process_age_ms=\(processAge)"
    }

    private static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    private static func processAgeMs() -> Int? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let started = info.kp_proc.p_starttime
        let startSeconds = Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000
        guard startSeconds > 0 else { return nil }
        return Int((Date().timeIntervalSince1970 - startSeconds) * 1000)
    }
}

struct FolderSpikeRunRequest: Sendable {
    enum Trigger: String, Sendable {
        case foreground
        case intent
    }

    var trigger: Trigger
    var locations: [FolderSpikeLocation]
    var variant: FolderSpikeBookmarkVariant
    var strategy: FolderSpikeStrategy
    var days: Int
}

struct FolderSpikeLocationResult: Equatable, Sendable {
    var location: FolderSpikeLocation
    var verifiedFiles: Int
    var expectedFiles: Int
    var failedStep: String?
    var durationMs: Int

    var succeeded: Bool { failedStep == nil && expectedFiles > 0 && verifiedFiles == expectedFiles }
}

struct FolderSpikeRunSummary: Equatable, Sendable {
    var runID: String
    var variant: FolderSpikeBookmarkVariant
    var results: [FolderSpikeLocationResult]
    var durationMs: Int

    var anySucceeded: Bool { results.contains(where: \.succeeded) }
    var allSucceeded: Bool { !results.isEmpty && results.allSatisfy(\.succeeded) }

    var text: String {
        guard !results.isEmpty else { return "run \(runID): no folder chosen" }
        let parts = results.map { result -> String in
            let status = result.succeeded ? "ok" : "FAIL(\(result.failedStep ?? "verify"))"
            return "\(result.location.label) \(status) \(result.verifiedFiles)/\(result.expectedFiles) \(result.durationMs)ms"
        }
        return "run \(runID) \(variant.label) \(durationMs)ms: " + parts.joined(separator: "; ")
    }
}

final class FolderSpikeRunner {
    private let store: FolderSpikeBookmarkStore
    private let log: FolderSpikeLogStore
    private let coordinator: FolderSpikeCoordinating
    private let environment: FolderSpikeEnvironment
    private let timeout: TimeInterval
    private let now: () -> Date
    private let calendar: Calendar

    private static let resolvedLock = NSLock()
    private static var resolvedInProcess: Set<String> = []

    init(
        store: FolderSpikeBookmarkStore = FolderSpikeBookmarkStore(),
        log: FolderSpikeLogStore = .shared,
        coordinator: FolderSpikeCoordinating = SystemFolderSpikeCoordinator(),
        environment: FolderSpikeEnvironment = SystemFolderSpikeEnvironment(),
        timeout: TimeInterval = 10,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.store = store
        self.log = log
        self.coordinator = coordinator
        self.environment = environment
        self.timeout = timeout
        self.now = now
        self.calendar = calendar
    }

    static func noteResolve(_ key: String) -> Bool {
        resolvedLock.lock()
        defer { resolvedLock.unlock() }
        return !resolvedInProcess.insert(key).inserted
    }

    func run(_ request: FolderSpikeRunRequest) async -> FolderSpikeRunSummary {
        let runID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
        let runStart = ContinuousClock.now
        let days = FolderSpikeFileSet.days(count: request.days, endingAt: now(), calendar: calendar)
        let recorder = Recorder(log: log, runID: runID, trigger: request.trigger.rawValue, variant: request.variant.rawValue, now: now)

        let startState = await environment.snapshot()
        recorder.record(nil, FolderSpikeStep(
            step: "run_start",
            outcome: .info,
            detail: "\(environment.header) protected_data=\(startState.protectedDataAvailable) app_state=\(startState.appState) "
                + "strategy=\(request.strategy.label) days=\(days.count) locations=\(request.locations.map(\.label).joined(separator: ","))"
        ))

        var results: [FolderSpikeLocationResult] = []
        for location in request.locations {
            guard store.pick(for: location) != nil else {
                recorder.record(location, FolderSpikeStep(step: "no_bookmark", outcome: .info))
                continue
            }
            results.append(await runLocation(location, request: request, days: days, runID: runID, recorder: recorder))
        }

        let endState = await environment.snapshot()
        let summary = FolderSpikeRunSummary(
            runID: runID,
            variant: request.variant,
            results: results,
            durationMs: folderSpikeMilliseconds(since: runStart)
        )
        recorder.record(nil, FolderSpikeStep(
            step: "run_end",
            outcome: summary.allSucceeded ? .ok : .fail,
            durationMs: summary.durationMs,
            detail: "protected_data=\(endState.protectedDataAvailable) app_state=\(endState.appState) "
                + "locations_ok=\(results.filter(\.succeeded).count)/\(results.count)"
        ))
        return summary
    }

    private func runLocation(
        _ location: FolderSpikeLocation,
        request: FolderSpikeRunRequest,
        days: [String],
        runID: String,
        recorder: Recorder
    ) async -> FolderSpikeLocationResult {
        let start = ContinuousClock.now
        let store = self.store
        let variant = request.variant
        let emit: (FolderSpikeStep) -> Void = { recorder.record(location, $0) }

        let opened: (url: URL, scoped: Bool)? = await Self.offMain {
            Self.open(location, variant: variant, store: store, emit: emit)
        }
        guard let opened else {
            let result = FolderSpikeLocationResult(
                location: location,
                verifiedFiles: 0,
                expectedFiles: 0,
                failedStep: "resolve",
                durationMs: folderSpikeMilliseconds(since: start)
            )
            emit(FolderSpikeStep(step: "location_done", outcome: .fail, durationMs: result.durationMs, detail: "failed_step=resolve"))
            return result
        }

        let writer = FolderSpikeWriter(coordinator: coordinator, timeout: timeout)
        var verified = 0
        var expected = 0
        var failedStep: String?
        for day in days {
            let state = await environment.snapshot()
            let dayEmit: (FolderSpikeStep) -> Void = { step in
                var step = step
                step.detail = ["day=\(day)", step.detail].compactMap { $0 }.joined(separator: " ")
                emit(step)
            }
            dayEmit(FolderSpikeStep(
                step: "day_start",
                outcome: .info,
                detail: "protected_data=\(state.protectedDataAvailable) app_state=\(state.appState)"
            ))
            let strategy = request.strategy
            let result = await Self.offMain {
                writer.writeDay(root: opened.url, day: day, runID: runID, strategy: strategy, log: dayEmit)
            }
            verified += result.verifiedFiles
            expected += result.expectedFiles
            if failedStep == nil { failedStep = result.failedSteps.first }
        }

        if opened.scoped {
            store.stopAccessing(opened.url)
        }
        let result = FolderSpikeLocationResult(
            location: location,
            verifiedFiles: verified,
            expectedFiles: expected,
            failedStep: failedStep,
            durationMs: folderSpikeMilliseconds(since: start)
        )
        emit(FolderSpikeStep(
            step: "location_done",
            outcome: result.succeeded ? .ok : .fail,
            durationMs: result.durationMs,
            detail: "files=\(verified)/\(expected) days=\(days.count)" + (failedStep.map { " failed_step=\($0)" } ?? "")
        ))
        return result
    }

    private static func open(
        _ location: FolderSpikeLocation,
        variant: FolderSpikeBookmarkVariant,
        store: FolderSpikeBookmarkStore,
        emit: (FolderSpikeStep) -> Void
    ) -> (url: URL, scoped: Bool)? {
        let seenBefore = noteResolve("\(location.rawValue).\(variant.rawValue)")
        let otherVariantSeen = FolderSpikeBookmarkVariant.allCases
            .filter { $0 != variant }
            .contains { variantSeen("\(location.rawValue).\($0.rawValue)") }
        let resolveStart = ContinuousClock.now
        let resolution: FolderSpikeResolution
        do {
            resolution = try store.resolve(location, variant: variant)
        } catch {
            emit(FolderSpikeStep(
                step: "resolve",
                outcome: .fail,
                durationMs: folderSpikeMilliseconds(since: resolveStart),
                error: error,
                detail: "prior_resolve_in_process=\(seenBefore) other_variant_resolved_in_process=\(otherVariantSeen)"
            ))
            return nil
        }
        emit(FolderSpikeStep(
            step: "resolve",
            outcome: .ok,
            durationMs: folderSpikeMilliseconds(since: resolveStart),
            detail: "stale=\(resolution.isStale) prior_resolve_in_process=\(seenBefore) other_variant_resolved_in_process=\(otherVariantSeen)"
        ))

        let accessStart = ContinuousClock.now
        let scoped = store.startAccessing(resolution.url)
        emit(FolderSpikeStep(
            step: "start_access",
            outcome: .info,
            durationMs: folderSpikeMilliseconds(since: accessStart),
            detail: "returned=\(scoped)"
        ))

        let facts = FolderSpikeFolderFacts.read(resolution.url)
        let pick = store.pick(for: location)
        emit(FolderSpikeStep(
            step: "folder_facts",
            outcome: .info,
            detail: "name=\"\(facts.displayName)\" name_matches_pick=\(facts.displayName == pick?.displayName) "
                + "ubiquitous=\(facts.isUbiquitous) path_fp=\(facts.pathFingerprint) "
                + "path_matches_pick=\(facts.pathFingerprint == pick?.pathFingerprint)"
        ))

        if resolution.isStale {
            let refreshStart = ContinuousClock.now
            do {
                try store.refresh(location, variant: variant, from: resolution.url)
                emit(FolderSpikeStep(step: "refresh_stale", outcome: .ok, durationMs: folderSpikeMilliseconds(since: refreshStart)))
            } catch {
                emit(FolderSpikeStep(
                    step: "refresh_stale",
                    outcome: .fail,
                    durationMs: folderSpikeMilliseconds(since: refreshStart),
                    error: error
                ))
            }
        }
        return (resolution.url, scoped)
    }

    private static func variantSeen(_ key: String) -> Bool {
        resolvedLock.lock()
        defer { resolvedLock.unlock() }
        return resolvedInProcess.contains(key)
    }

    private static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }
}

final class FolderSpikeRecorder: @unchecked Sendable {
    private let log: FolderSpikeLogStore
    private let runID: String
    private let trigger: String
    private let variant: String?
    private let now: () -> Date

    init(log: FolderSpikeLogStore, runID: String, trigger: String, variant: String?, now: @escaping () -> Date = Date.init) {
        self.log = log
        self.runID = runID
        self.trigger = trigger
        self.variant = variant
        self.now = now
    }

    func record(_ location: FolderSpikeLocation?, _ step: FolderSpikeStep) {
        log.append(FolderSpikeLogEntry(
            timestamp: now(),
            runID: runID,
            trigger: trigger,
            location: location?.label,
            variant: variant,
            step: step.step,
            outcome: step.outcome,
            durationMs: step.durationMs,
            error: step.error.map(FolderSpikeErrorInfo.init),
            detail: step.detail
        ))
    }
}

private typealias Recorder = FolderSpikeRecorder
#endif
