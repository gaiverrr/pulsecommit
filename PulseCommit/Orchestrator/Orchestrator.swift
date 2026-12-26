import Foundation
import HealthCore
import os

private let orchestratorLogger = Logger(subsystem: "app.pulsecommit", category: "orchestrator")

actor Orchestrator {
    struct RunResult: Equatable, Sendable {
        let status: HistoryEntry.Status
        let coverageError: HealthHistoryCoverageError?
        let entryId: UUID?
        let gapAbort: DayGapAbort?

        init(
            status: HistoryEntry.Status,
            coverageError: HealthHistoryCoverageError? = nil,
            entryId: UUID? = nil,
            gapAbort: DayGapAbort? = nil
        ) {
            self.status = status
            self.coverageError = coverageError
            self.entryId = entryId
            self.gapAbort = gapAbort
        }

        static let success = RunResult(status: .success)
        static let failed = RunResult(status: .failed)
    }

    typealias PipelineDaysOverride = @Sendable (
        _ from: Date,
        _ to: Date,
        _ enabledCategoryIds: Set<String>,
        _ progress: RunProgressHandler?
    ) async throws -> [SnapshotPipelineDay]
    typealias ConsentVerifier = @Sendable (
        _ requirement: ConsentRequirement,
        _ enabledCategoryIds: Set<String>
    ) async -> Bool
    typealias HistoryValidator = @Sendable (
        _ from: Date,
        _ to: Date,
        _ enabledCategoryIds: Set<String>
    ) async throws -> Void

    private let windowResolver: ExportWindowResolver
    private let pipeline: SnapshotPipeline
    private let sinks: [any Sink]
    private let historyStore: HistoryStore
    private var lastRecordedEntryId: UUID?
    private let clock: @Sendable () -> Date
    private let isProtectedDataAvailable: @Sendable () async -> Bool
    private let runGate: ExportRunGate
    private let consentRequirements: [String: ConsentRequirement]
    private let consentVerifier: ConsentVerifier
    private let historyValidator: HistoryValidator
    private let dayLedger: DayLedgerStore?
    private let requestCounters: [String: DeliveryRequestCounter]
    // The real HealthKit pipeline marks a category unavailable for the whole
    // window in one shot, so it can never yield a window where only SOME days
    // are fully unreadable. Tests inject days with per-day
    // `unavailableCategories` here to exercise the partial-window partition.
    private let pipelineDaysOverride: PipelineDaysOverride?

    init(
        windowResolver: ExportWindowResolver,
        pipeline: SnapshotPipeline,
        sinks: [any Sink],
        historyStore: HistoryStore,
        clock: @escaping @Sendable () -> Date = { Date() },
        isProtectedDataAvailable: @escaping @Sendable () async -> Bool = { true },
        runGate: ExportRunGate = ExportRunGate(),
        consentRequirements: [String: ConsentRequirement],
        consentVerifier: @escaping ConsentVerifier,
        historyValidator: @escaping HistoryValidator = { _, _, _ in },
        dayLedger: DayLedgerStore? = nil,
        requestCounters: [String: DeliveryRequestCounter] = [:],
        pipelineDaysOverride: PipelineDaysOverride? = nil
    ) {
        self.windowResolver = windowResolver
        self.pipeline = pipeline
        self.sinks = sinks
        self.historyStore = historyStore
        self.clock = clock
        self.isProtectedDataAvailable = isProtectedDataAvailable
        self.runGate = runGate
        self.consentRequirements = consentRequirements
        self.consentVerifier = consentVerifier
        self.historyValidator = historyValidator
        self.dayLedger = dayLedger
        self.requestCounters = requestCounters
        self.pipelineDaysOverride = pipelineDaysOverride
    }

    var configuredSinkIds: [String] {
        sinks.map(\.id)
    }

    func configuredSink(_ id: String) -> (any Sink)? {
        sinks.first { $0.id == id }
    }

    func missingConsentScopes(for request: ExportRequest) async -> [HealthExportConsentScope] {
        var missing: [HealthExportConsentScope] = []
        for sinkID in request.enabledSinkIds.sorted() {
            guard let requirement = consentRequirements[sinkID] else { continue }
            if await !consentVerifier(requirement, request.enabledCategoryIds) {
                missing.append(requirement.scope(for: request.enabledCategoryIds))
            }
        }
        return missing
    }

    func hasCurrentConsent(for request: ExportRequest) async -> Bool {
        await consentIsValid(for: request)
    }

    @discardableResult
    func run(
        _ request: ExportRequest,
        progress: RunProgressHandler? = nil
    ) async -> HistoryEntry.Status {
        await runResult(request, progress: progress).status
    }

    func runResult(
        _ request: ExportRequest,
        progress: RunProgressHandler? = nil
    ) async -> RunResult {
        // An export suspends at every `await`, so actor isolation alone does not
        // prevent two runs from interleaving — and the composition root builds
        // a fresh Orchestrator per run anyway. The shared gate is the only
        // mutual exclusion across Home and App Intents entry points.
        guard await runGate.tryBegin() else {
            if request.gap != nil {
                return RunResult(status: .failed, gapAbort: .superseded)
            }
            let appended = await append(
                startedAt: clock(),
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: ExportAlreadyRunningError().errorDescription,
                errorKind: HistoryErrorKind.exportAlreadyRunning
            )
            return RunResult(status: appended.status, entryId: appended.entryId)
        }
        let ledgerGeneration = await dayLedger?.generation ?? 0
        if let gap = request.gap,
           let abort = await gapAbort(gap, request: request, ledgerGeneration: ledgerGeneration) {
            await runGate.end()
            return RunResult(status: .failed, gapAbort: abort)
        }
        var coverageError: HealthHistoryCoverageError?
        lastRecordedEntryId = nil
        let status = await execute(
            request,
            ledgerGeneration: ledgerGeneration,
            progress: progress,
            onCoverageFailure: { coverageError = $0 }
        )
        await runGate.end()
        let entryId = status == .success ? nil : lastRecordedEntryId
        return RunResult(status: status, coverageError: coverageError, entryId: entryId)
    }

    private func gapAbort(
        _ gap: DayGapSend,
        request: ExportRequest,
        ledgerGeneration: UInt64
    ) async -> DayGapAbort? {
        let address = gap.key.address
        guard request.enabledSinkIds == [address.sinkID],
              request.mode == gap.key.exportMode(in: windowResolver.timezone),
              let requirement = consentRequirements[address.sinkID],
              DayLedgerAddress(sinkID: address.sinkID, destination: requirement.destination) == address,
              ledgerGeneration == gap.generation,
              let current = await dayLedger?.gap(for: gap.key),
              current.generation == gap.generation else { return .superseded }
        return current.reason == .unknown && !gap.acknowledgedUnknown ? .needsAcknowledgement : nil
    }

    private func execute(
        _ request: ExportRequest,
        ledgerGeneration: UInt64,
        progress: RunProgressHandler?,
        onCoverageFailure: (HealthHistoryCoverageError) -> Void
    ) async -> HistoryEntry.Status {
        let startedAt = clock()
        if await consentIsValid(for: request) == false {
            return await recordConsentRequired(request: request, startedAt: startedAt)
        }
        // HealthKit is unreadable while the device is locked (Data Protection):
        // queries return empty without an error. Proceeding would publish an
        // empty commit / Telegram message and advance the cursor, silently
        // skipping the day. Fail fast instead — deliver nothing, leave the
        // cursor untouched. The next run with the device unlocked
        // re-covers the day.
        if await isProtectedDataAvailable() == false {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: "device locked: HealthKit data is protected and unavailable",
                errorKind: HistoryErrorKind.deviceLocked
            )
        }

        if await consentIsValid(for: request) == false {
            return await recordConsentRequired(request: request, startedAt: startedAt)
        }

        let cursorDate: Date?
        do {
            let store = historyStore
            cursorDate = try await MainActor.run {
                try store.cursor()
            }
        } catch {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: "cursor read failed: \(error)"
            )
        }

        let resolution = windowResolver.resolve(
            mode: request.mode,
            cursor: cursorDate,
            now: startedAt
        )

        var from: Date
        let to: Date
        switch resolution {
        case .empty(let reason):
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: reason,
                errorKind: HistoryErrorKind.emptyRange
            )
        case .proceed(let f, let t):
            from = f
            to = t
        }

        let activeSinks = sinks.filter { request.enabledSinkIds.contains($0.id) }
        let missingSinkIds = request.enabledSinkIds.subtracting(activeSinks.map(\.id))

        if activeSinks.isEmpty {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: "no active sinks configured"
            )
        }

        if !missingSinkIds.isEmpty {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: Array(request.enabledSinkIds),
                daysCovered: [],
                errorMessage: "missing sinks: \(missingSinkIds.sorted().joined(separator: ","))"
            )
        }

        if request.enabledCategoryIds.isEmpty {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: [],
                errorMessage: "no enabled categories"
            )
        }

        let registeredCategoryIds = Set(pipeline.registry.all.map(\.id))
        let missingCategoryIds = request.enabledCategoryIds.subtracting(registeredCategoryIds)
        if !missingCategoryIds.isEmpty {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: [],
                errorMessage: "unknown categories: \(missingCategoryIds.sorted().joined(separator: ","))"
            )
        }

        let historyWindowNote: HistoryWindowNote?
        do {
            let covered = try await coveredWindowStart(for: request, from: from, to: to, now: startedAt)
            from = covered.from
            historyWindowNote = covered.note
        } catch {
            let coverageError = (error as? HealthHistoryCoverageError) ?? .checkFailed
            onCoverageFailure(coverageError)
            return await recordHistoryCoverageFailure(
                coverageError,
                startedAt: startedAt,
                sinkIds: activeSinks.map(\.id)
            )
        }

        let days: [SnapshotPipelineDay]
        await progress?(.fetching(day: 0, totalDays: 0))
        do {
            if let pipelineDaysOverride {
                days = try await pipelineDaysOverride(from, to, request.enabledCategoryIds, progress)
            } else {
                days = try await pipeline.run(
                    from: from,
                    to: to,
                    enabledCategoryIds: request.enabledCategoryIds,
                    progress: progress
                )
            }
        } catch {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: [],
                errorMessage: "pipeline failed: \(error)"
            )
        }

        // If the device locked while HealthKit was being read, queries return
        // empty (or error) without a reliable signal in the data itself. The
        // start-of-run check above only covers the moment before fetching; a
        // long multi-day backfill can outlive auto-lock. Re-check now, before
        // delivering anything, so a mid-run lock fails cleanly instead of
        // publishing partially-empty days and advancing the cursor.
        if await isProtectedDataAvailable() == false {
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: [],
                errorMessage: "device locked mid-run: HealthKit data became protected before delivery",
                errorKind: HistoryErrorKind.deviceLocked
            )
        }

        do {
            try await historyValidator(from, to, request.enabledCategoryIds)
        } catch {
            let coverageError = (error as? HealthHistoryCoverageError) ?? .checkFailed
            onCoverageFailure(coverageError)
            return await recordHistoryCoverageFailure(
                coverageError,
                startedAt: startedAt,
                sinkIds: activeSinks.map(\.id)
            )
        }

        // Distinguish "readable but quiet" from "could not read". HealthKit
        // returns empty WITHOUT an error when read access is denied, so output
        // emptiness alone cannot prove a problem — a genuinely quiet day, a
        // fresh device, a backfill, or the current day right after
        // midnight all look identical to denial. Only treat a day as failed when
        // there is POSITIVE evidence of an error: every enabled category actually
        // threw (recorded in `unavailableCategories`) on that day. A readable but
        // empty day is exported honestly (an empty commit is a truthful record).
        //
        // If EVERY day is unreadable, fail the whole run and leave the cursor
        // untouched. If only SOME days are unreadable (a transient HealthKit
        // error over part of a multi-day backfill), drop those days rather than
        // publishing them as empty commits/messages — an unreadable day is a
        // failure to read, not a quiet day — and deliver only the readable ones.
        let enabled = request.enabledCategoryIds
        let isFullyUnreadable: (SnapshotPipelineDay) -> Bool = { day in
            enabled.isSubset(of: Set(day.snapshot.unavailableCategories))
        }
        let everythingUnreadable = !days.isEmpty && days.allSatisfy(isFullyUnreadable)
        if everythingUnreadable {
            let names = enabled.sorted().joined(separator: ", ")
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: [],
                errorMessage: "HealthKit could not read any enabled category (\(names)). If you denied access, check Settings → Privacy & Security → Health → Pulse Commit; otherwise this is likely a transient HealthKit error — retry.",
                errorKind: HistoryErrorKind.healthDataUnreadable
            )
        }

        // `everythingUnreadable` already returned when NO day is readable, so a
        // non-empty `days` here always leaves at least one deliverable day.
        let deliverableDays = days.filter { !isFullyUnreadable($0) }

        if await consentIsValid(for: request) == false {
            return await recordConsentRequired(
                request: request, startedAt: startedAt, windowNote: historyWindowNote
            )
        }

        let dayKeys = deliverableDays.map { DateBucketing.dayKey($0.snapshot.date, in: pipeline.timezone) }
        let totalDays = deliverableDays.count
        await progress?(.serializing(day: 0, totalDays: totalDays))

        for sink in activeSinks {
            await (sink as? any RunAwareSink)?.beginRun(days: dayKeys)
        }

        var sinkResults: [String: SinkResult] = [:]
        for (dayIndex, day) in deliverableDays.enumerated() {
            if await consentIsValid(for: request) == false {
                return await recordInterruptedByConsent(
                    request: request, startedAt: startedAt,
                    attemptedDays: Array(dayKeys.prefix(dayIndex)),
                    notices: await drainNotices(from: activeSinks),
                    windowNote: historyWindowNote
                )
            }
            let partial = !DayLedgerCalendar.dayHasEnded(
                day.snapshot.date, at: startedAt, timezone: pipeline.timezone
            )
            var failures: [String: any Error] = [:]
            var dayAttempted = false
            await withTaskGroup(of: (String, Bool, Result<SinkResult, any Error>).self) { group in
                for sink in activeSinks {
                    let sinkID = sink.id
                    await progress?(.delivering(sinkID: sinkID, day: dayIndex, totalDays: totalDays))
                    let onAttempt: AttemptHandler? = progress.map { handler in
                        { @Sendable attempt, total, reason in
                            await handler(.retrying(
                                sinkID: sinkID,
                                attempt: attempt,
                                totalAttempts: total,
                                reason: reason
                            ))
                        }
                    }
                    group.addTask {
                        let (attempted, result) = await self.deliver(
                            day,
                            dayKey: dayKeys[dayIndex],
                            partial: partial,
                            to: sink,
                            enabledCategoryIds: request.enabledCategoryIds,
                            requiresMarker: request.gap != nil,
                            ledgerGeneration: ledgerGeneration,
                            onAttempt: onAttempt
                        )
                        return (sinkID, attempted, result)
                    }
                }
                for await (sinkID, attempted, result) in group {
                    dayAttempted = dayAttempted || attempted
                    switch result {
                    case .success(let value): sinkResults[sinkID] = value
                    case .failure(let error): failures[sinkID] = error
                    }
                }
            }
            let errors = activeSinks.compactMap { failures[$0.id] }
            guard errors.isEmpty else {
                let attemptedDays = Array(dayKeys.prefix(dayAttempted ? dayIndex + 1 : dayIndex))
                if errors.contains(where: { $0 is HealthExportAuthorizationError }) {
                    return await recordInterruptedByConsent(
                        request: request, startedAt: startedAt,
                        attemptedDays: attemptedDays,
                        notices: await drainNotices(from: activeSinks),
                        windowNote: historyWindowNote
                    )
                }
                let isSessionExpiry: (any Error) -> Bool = { ($0 as? GitHubAuthError) == .sessionExpired }
                let ordered = errors.filter(isSessionExpiry) + errors.filter { !isSessionExpiry($0) }
                let committedNotices = await drainNotices(from: activeSinks)
                let message = (ordered.map { "sink failed: \($0.localizedDescription)" } + committedNotices
                    + [historyWindowNote?.notAttemptedMessage].compactMap { $0 }).joined(separator: "\n")
                return await record(
                    startedAt: startedAt,
                    finishedAt: clock(),
                    status: .failed,
                    sinkIds: activeSinks.map(\.id),
                    daysCovered: attemptedDays,
                    errorMessage: message,
                    errorKind: errors.contains(where: isSessionExpiry) ? HistoryErrorKind.sessionExpired : nil
                )
            }
        }

        let githubSha: String?
        let githubURL: String?
        let githubBranch: String?
        let telegramRef: String?
        if case .success(let ref, let url) = sinkResults["github"] {
            githubSha = ref
            githubURL = url?.absoluteString
            githubBranch = (activeSinks.first(where: { $0.id == "github" }) as? GitRepoSink)?.branch
        } else {
            githubSha = nil
            githubURL = nil
            githubBranch = nil
        }
        if case .success(let ref, _) = sinkResults["telegram"] {
            telegramRef = ref
        } else {
            telegramRef = nil
        }
        let webhookRef: String?
        if case .success(let ref, _) = sinkResults[WebhookDestinationSink.sinkID] {
            webhookRef = ref
        } else {
            webhookRef = nil
        }

        let advancesCursor: Bool
        switch request.mode {
        case .incremental, .lastDayOnly, .todayLive:
            advancesCursor = true
        case .lastNDays, .range:
            advancesCursor = false
        }

        let notices = await drainNotices(from: activeSinks)
        let windowNotice = historyWindowNote?.message(exportedDays: dayKeys.count)
        let allNotices = [windowNotice].compactMap { $0 } + notices
        let notice = allNotices.isEmpty ? nil : allNotices.joined(separator: "\n")
        let noticeKind: String?
        if let historyWindowNote {
            noticeKind = HistoryErrorKind.shortenedHistoryWindow(requestedDays: historyWindowNote.requestedDays)
        } else {
            noticeKind = notice == nil ? nil : HistoryErrorKind.destinationNotice
        }

        let finishedAt = clock()
        let sinkIds = activeSinks.map(\.id)

        let store = historyStore
        do {
            if advancesCursor {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = pipeline.timezone
                let nextCursor = cal.startOfDay(for: startedAt)
                try await MainActor.run {
                    let entry = HistoryEntry(
                        startedAt: startedAt,
                        finishedAt: finishedAt,
                        status: .success,
                        sinks: sinkIds,
                        daysCovered: dayKeys,
                        errorMessage: notice,
                        errorKind: noticeKind,
                        githubCommitSha: githubSha,
                        githubCommitURLString: githubURL,
                        githubBranch: githubBranch,
                        telegramMessageReference: telegramRef,
                        webhookReference: webhookRef
                    )
                    try store.appendAndAdvanceCursor(entry, cursor: nextCursor)
                }
            } else {
                try await MainActor.run {
                    let entry = HistoryEntry(
                        startedAt: startedAt,
                        finishedAt: finishedAt,
                        status: .success,
                        sinks: sinkIds,
                        daysCovered: dayKeys,
                        errorMessage: notice,
                        errorKind: noticeKind,
                        githubCommitSha: githubSha,
                        githubCommitURLString: githubURL,
                        githubBranch: githubBranch,
                        telegramMessageReference: telegramRef,
                        webhookReference: webhookRef
                    )
                    try store.append(entry)
                }
            }
        } catch {
            // Error description may include sink names (public) but never tokens.
            orchestratorLogger.error("failed to persist successful run: \(error.localizedDescription, privacy: .public)")
            return await record(
                startedAt: startedAt,
                finishedAt: clock(),
                status: .failed,
                sinkIds: activeSinks.map(\.id),
                daysCovered: dayKeys,
                errorMessage: "persistence failed: \(error)"
            )
        }

        await progress?(.finished)
        return .success
    }

    private nonisolated func deliver(
        _ day: SnapshotPipelineDay,
        dayKey: String,
        partial: Bool,
        to sink: any Sink,
        enabledCategoryIds: Set<String>,
        requiresMarker: Bool,
        ledgerGeneration: UInt64,
        onAttempt: AttemptHandler?
    ) async -> (attempted: Bool, result: Result<SinkResult, any Error>) {
        guard let requirement = consentRequirements[sink.id] else {
            return (false, .failure(HealthExportAuthorizationError.consentRequired))
        }
        let key = DayLedgerKey(
            day: dayKey,
            address: DayLedgerAddress(sinkID: sink.id, destination: requirement.destination)
        )
        guard await consentVerifier(requirement, enabledCategoryIds) else {
            await dayLedger?.refuse(key, generation: ledgerGeneration)
            return (false, .failure(HealthExportAuthorizationError.consentRequired))
        }
        let counter = requestCounters[sink.id]
        let sentBefore = counter?.count ?? 0
        let marker = await dayLedger?.begin(key, generation: ledgerGeneration, requiresMarker: requiresMarker)
        if requiresMarker, marker != .saved {
            return (false, .failure(DayLedgerMarkerError(isStale: marker == .stale)))
        }
        do {
            let result = try await sink.deliver(snapshot: day.snapshot, files: day.files, onAttempt: onAttempt)
            await dayLedger?.settle(key, generation: ledgerGeneration, outcome: .confirmed(partial: partial))
            return (true, .success(result))
        } catch {
            let outcome = DeliveryOutcomeClassifier.outcome(
                of: error,
                requestsSent: counter.map { $0.count - sentBefore }
            )
            await dayLedger?.settle(key, generation: ledgerGeneration, outcome: outcome)
            return (true, .failure(error))
        }
    }

    private struct HistoryWindowNote {
        let requestedDays: Int
        let omittedDays: Int

        func message(exportedDays: Int) -> String {
            let omitted = omittedDays == 1
                ? "The oldest day was left out because Health history does not fully cover it"
                : "The oldest \(omittedDays) days were left out because Health history does not fully cover them"
            return "Exported \(exportedDays) of \(requestedDays) days. \(omitted) for every enabled category. To export all \(requestedDays) days, allow Full History in Health settings."
        }

        var notAttemptedMessage: String {
            let days = omittedDays == 1 ? "The oldest day was" : "The oldest \(omittedDays) days were"
            return "\(days) not attempted because Health history is limited for an enabled category."
        }
    }

    private static let maxOmittedHistoryDays = 2

    private func coveredWindowStart(
        for request: ExportRequest,
        from: Date,
        to: Date,
        now: Date
    ) async throws -> (from: Date, note: HistoryWindowNote?) {
        do {
            try await historyValidator(from, to, request.enabledCategoryIds)
            return (from, nil)
        } catch HealthHistoryCoverageError.limitedHistory {
            guard case .lastNDays(let requestedDays) = request.mode else {
                throw HealthHistoryCoverageError.limitedHistory
            }
            for omittedDays in 1...Self.maxOmittedHistoryDays where requestedDays - omittedDays >= 1 {
                guard case .proceed(let laterFrom, _) = windowResolver.resolve(
                    mode: .lastNDays(requestedDays - omittedDays),
                    cursor: nil,
                    now: now
                ) else { continue }
                do {
                    try await historyValidator(laterFrom, to, request.enabledCategoryIds)
                    return (laterFrom, HistoryWindowNote(requestedDays: requestedDays, omittedDays: omittedDays))
                } catch HealthHistoryCoverageError.limitedHistory {
                    continue
                }
            }
            throw HealthHistoryCoverageError.limitedHistory
        }
    }

    private func drainNotices(from sinks: [any Sink]) async -> [String] {
        var notices: [String] = []
        for sink in sinks {
            if let reporting = sink as? any SinkNoticeReporting {
                notices += await reporting.drainNotices()
            }
        }
        return notices
    }

    private func record(
        startedAt: Date,
        finishedAt: Date,
        status: HistoryEntry.Status,
        sinkIds: [String],
        daysCovered: [String],
        errorMessage: String? = nil,
        errorKind: String? = nil,
        githubCommitSha: String? = nil,
        githubCommitURLString: String? = nil,
        telegramMessageReference: String? = nil
    ) async -> HistoryEntry.Status {
        let appended = await append(
            startedAt: startedAt,
            finishedAt: finishedAt,
            status: status,
            sinkIds: sinkIds,
            daysCovered: daysCovered,
            errorMessage: errorMessage,
            errorKind: errorKind,
            githubCommitSha: githubCommitSha,
            githubCommitURLString: githubCommitURLString,
            telegramMessageReference: telegramMessageReference
        )
        lastRecordedEntryId = appended.entryId
        return appended.status
    }

    private func append(
        startedAt: Date,
        finishedAt: Date,
        status: HistoryEntry.Status,
        sinkIds: [String],
        daysCovered: [String],
        errorMessage: String? = nil,
        errorKind: String? = nil,
        githubCommitSha: String? = nil,
        githubCommitURLString: String? = nil,
        telegramMessageReference: String? = nil
    ) async -> (status: HistoryEntry.Status, entryId: UUID?) {
        let store = historyStore
        do {
            let entryId = try await MainActor.run { () -> UUID? in
                let id = UUID()
                let entry = HistoryEntry(
                    id: id,
                    startedAt: startedAt,
                    finishedAt: finishedAt,
                    status: status,
                    sinks: sinkIds,
                    daysCovered: daysCovered,
                    errorMessage: errorMessage,
                    errorKind: errorKind,
                    githubCommitSha: githubCommitSha,
                    githubCommitURLString: githubCommitURLString,
                    telegramMessageReference: telegramMessageReference
                )
                try store.append(entry)
                return store.isNoOp ? nil : id
            }
            return (status, entryId)
        } catch {
            orchestratorLogger.error("failed to append history entry (status=\(String(describing: status), privacy: .public)): \(error.localizedDescription, privacy: .public)")
            return (status, nil)
        }
    }

    private func consentIsValid(for request: ExportRequest) async -> Bool {
        for sinkID in request.enabledSinkIds {
            guard let requirement = consentRequirements[sinkID] else { return false }
            guard await consentVerifier(requirement, request.enabledCategoryIds) else { return false }
        }
        return true
    }

    private func recordHistoryCoverageFailure(
        _ coverageError: HealthHistoryCoverageError,
        startedAt: Date,
        sinkIds: [String]
    ) async -> HistoryEntry.Status {
        let kind = coverageError == .limitedHistory
            ? HistoryErrorKind.limitedHealthHistory
            : HistoryErrorKind.healthHistoryCheckFailed
        return await record(
            startedAt: startedAt,
            finishedAt: clock(),
            status: .failed,
            sinkIds: sinkIds,
            daysCovered: [],
            errorMessage: coverageError.userMessage,
            errorKind: kind
        )
    }

    private func recordConsentRequired(
        request: ExportRequest,
        startedAt: Date,
        windowNote: HistoryWindowNote? = nil
    ) async -> HistoryEntry.Status {
        let text = "Health export consent is required. Open Pulse Commit to review the selected destination."
        return await record(
            startedAt: startedAt,
            finishedAt: clock(),
            status: .failed,
            sinkIds: Array(request.enabledSinkIds),
            daysCovered: [],
            errorMessage: ([text] + [windowNote?.notAttemptedMessage].compactMap { $0 }).joined(separator: "\n"),
            errorKind: HistoryErrorKind.consentRequired
        )
    }

    private func recordInterruptedByConsent(
        request: ExportRequest,
        startedAt: Date,
        attemptedDays: [String],
        notices: [String],
        windowNote: HistoryWindowNote?
    ) async -> HistoryEntry.Status {
        let text = "Health export consent was revoked during this run. Earlier or in-flight payload requests may have reached the destination."
        return await record(
            startedAt: startedAt,
            finishedAt: clock(),
            status: .failed,
            sinkIds: Array(request.enabledSinkIds),
            daysCovered: attemptedDays,
            errorMessage: ([text] + notices + [windowNote?.notAttemptedMessage].compactMap { $0 }).joined(separator: "\n"),
            errorKind: HistoryErrorKind.consentRequired
        )
    }
}
