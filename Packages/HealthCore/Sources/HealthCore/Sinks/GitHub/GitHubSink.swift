import Foundation

public enum GitHubSinkError: Error, Equatable, Sendable {
    case httpError(statusCode: Int, body: String?)
    case invalidResponse
    case decodingFailed
    case nonFastForwardExhausted(lastBody: String?)
}

extension GitHubSinkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .httpError(let status, let body):
            if let body, !body.isEmpty { return "GitHub HTTP \(status): \(body)" }
            return "GitHub HTTP \(status)"
        case .invalidResponse:
            return "GitHub returned a non-HTTP response"
        case .decodingFailed:
            return "GitHub response could not be decoded"
        case .nonFastForwardExhausted(let lastBody):
            if let lastBody, !lastBody.isEmpty {
                return "GitHub kept rejecting the commit after 4 attempts. Last response: \(lastBody)"
            }
            return "GitHub kept rejecting the commit after 4 attempts (422). Please retry."
        }
    }
}

public actor GitHubSink: GitRepoSink, SinkNoticeReporting, RunAwareSink {
    public nonisolated let id: String
    public nonisolated var repositoryPath: String { credentialProvider.repositoryPath }
    public nonisolated var branch: String { credentialProvider.branch }

    private let credentialProvider: GitHubCredentialProvider
    private let session: URLSession
    private let decoder: JSONDecoder
    private let authorizePayload: @Sendable () async -> Bool

    // In-memory carry-forward of the SHA produced by the most recent successful
    // `updateRef`. The next `deliver` call uses this as the parent commit
    // instead of asking `getRef` again — `getRef` hits GitHub's edge cache and
    // can return a stale tip for many seconds after a write, which causes
    // multi-day exports to fail with 422 "Update is not a fast forward" even
    // after the 1s/3s/9s retry backoff. Cleared on 422 (some other writer
    // advanced the ref) and never persisted across process launches.
    private var lastPushedSha: String?

    public nonisolated var writesAgentFiles: Bool { agentFiles != nil }
    public nonisolated var remembersPendingAgentDays: Bool { pendingStore != nil }

    private let agentFiles: AgentFilesBuilder?
    // Merged index.json / daily.csv state as of the commit this sink pushed
    // last. Valid only while the next parent is that same commit, so days
    // 2..N of a run add no read requests and a 422 forces a fresh read.
    private var agentFilesCarry: (commitSha: String, carry: AgentCarry)?
    private var notices: [String] = []

    // In a multi-day run the four agent files are uploaded with the last day
    // and every `agentFilesUploadInterval` days, not with each day, because
    // index.json and daily.csv are uploaded whole. Days committed in between
    // wait in `pendingRecords`; their dates are also saved in `pendingStore`
    // before the commit, so a run that stops early is completed by the next
    // run from the committed summary.json files. Saved dates are looked up on
    // every fresh read of the repository, and the store is emptied only by a
    // commit that uploaded the files: a date is then either merged in that
    // commit or was absent from the tree the commit was built on.
    public static let agentFilesUploadInterval = 30
    private let pendingStore: (any AgentFilesPendingStore)?
    private var runDayCount: Int?
    private var runDays: [String]?
    private var runDelivered = 0
    private var pendingRecords: [AgentDayRecord] = []
    private var reportedWeekDays: Set<String> = []

    private struct PendingRecovery {
        var savedDays: [String] = []
        var records: [AgentDayRecord] = []
        var unreadable: [String] = []
    }
    private static let maxRecoveryReads = 4

    private struct AgentCarry {
        var state: AgentFilesState
        var unreported: [String]
        var recovery: PendingRecovery
        var dayTrees: [String: String]
        var weekly: [GitHubGetTreeItem]
        var checkedWeeks: Set<String> = []
    }

    public init(
        id: String = "github",
        credentialProvider: GitHubCredentialProvider,
        // No default: forces every call site to choose a session; production
        // must pass EphemeralAPISession so tokens never touch the shared URLCache.
        session: URLSession,
        agentFiles: Bool = false,
        agentFilesPending: (any AgentFilesPendingStore)? = nil,
        authorizePayload: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.id = id
        self.credentialProvider = credentialProvider
        self.session = session
        self.decoder = JSONDecoder()
        self.authorizePayload = authorizePayload
        self.agentFiles = agentFiles ? AgentFilesBuilder() : nil
        self.pendingStore = agentFiles ? agentFilesPending : nil
    }

    func beginRun(dayCount: Int) {
        guard agentFiles != nil else { return }
        runDayCount = dayCount
        runDays = nil
        runDelivered = 0
        reportedWeekDays = []
    }

    public func beginRun(days: [String]) {
        guard agentFiles != nil else { return }
        runDayCount = days.count
        runDays = days
        runDelivered = 0
        reportedWeekDays = []
    }

    public func drainNotices() -> [String] {
        defer {
            notices = []
            reportedWeekDays = []
        }
        return notices
    }

    // Initial attempt + up to 3 retries on 422 "Update is not a fast forward."
    // Each retry refreshes the ref from scratch and rebuilds the entire tree +
    // commit against the latest parent — never reuses state from a failed
    // attempt. Backoff grows exponentially (100ms, 300ms, 900ms) so the ref
    // has a chance to settle on GitHub's side between attempts. Previously the
    // sink retried only once; that's not enough when the branch tip moves
    // twice in quick succession (observed in the field after the Contents API
    // bootstrap commit warmed the ref cache, where the next two PATCH calls
    // both raced GitHub's eventual consistency).
    private static let maxNonFastForwardRetries = 3
    // Bumped from 100/300/900ms after a real-device test where 422 persisted
    // for ~24 seconds (longer than the original 1.3s total window). Eventual-
    // consistency on GitHub refs is sometimes that slow right after a
    // bootstrap commit. 1s/3s/9s totals 13s + HTTP latencies ≈ 18-20s worst
    // case, which is acceptable for a manually-triggered export.
    private static let nonFastForwardBackoffsNanos: [UInt64] = [
        1_000_000_000,
        3_000_000_000,
        9_000_000_000
    ]

    public func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        try await deliver(snapshot: snapshot, files: files, onAttempt: nil)
    }

    // Reentrancy invariant: `deliver` assumes a single concurrent caller per
    // GitHubSink instance. The Orchestrator guarantees this today — its outer
    // day loop is sequential and there is exactly one GitHubSink in the active
    // sinks array, so the actor's `lastPushedSha` cache is never read+written
    // by two in-flight `deliver` calls. If a future caller fans out per-day
    // sink calls in parallel on the same instance, the cache may be overwritten
    // between an `await` in `commitAndPush` and its `updateRef` write, producing
    // stale-parent 422s — the exact bug this cache is meant to prevent.
    public func deliver(
        snapshot: DailySnapshot,
        files: [FileEntry],
        onAttempt: AttemptHandler?
    ) async throws -> SinkResult {
        let token = try await credentialProvider.accessToken()
        let owner = credentialProvider.owner
        let repo = credentialProvider.repo
        let branch = credentialProvider.branch

        let prefixed = applySubdir(files)
        let message = makeMessage(for: snapshot)

        let totalAttempts = Self.maxNonFastForwardRetries + 1
        var lastBody: String?
        for attempt in 0...Self.maxNonFastForwardRetries {
            if attempt > 0 {
                await onAttempt?(attempt, totalAttempts, "non-fast-forward")
            }
            do {
                return try await commitAndPush(
                    owner: owner,
                    repo: repo,
                    branch: branch,
                    token: token,
                    files: prefixed,
                    snapshot: snapshot,
                    message: message,
                    bootstrapIfEmpty: attempt == 0,
                    cachedParentSha: lastPushedSha
                )
            } catch let GitHubSinkError.httpError(statusCode: 422, body) {
                lastBody = body
                // Cached SHA is stale (or the ref moved under us). Drop it so
                // the next attempt — and any future deliver call on this sink —
                // round-trips through getRef to re-discover the real tip.
                lastPushedSha = nil
                if attempt == Self.maxNonFastForwardRetries {
                    throw GitHubSinkError.nonFastForwardExhausted(lastBody: lastBody)
                }
                try? await Task.sleep(nanoseconds: Self.nonFastForwardBackoffsNanos[attempt])
            }
        }
        throw GitHubSinkError.nonFastForwardExhausted(lastBody: lastBody)
    }

    // Single end-to-end commit cycle: getRef → getCommit → blobs → tree →
    // commit → PATCH. Throws GitHubSinkError.httpError(422, _) if the PATCH is
    // rejected as non-fast-forward; the caller decides whether to retry.
    // Bootstrap-via-Contents-API only runs on the very first attempt — once a
    // ref exists, an empty-repo signal would mean something else entirely.
    private func commitAndPush(
        owner: String,
        repo: String,
        branch: String,
        token: String,
        files: [FileEntry],
        snapshot: DailySnapshot,
        message: String,
        bootstrapIfEmpty: Bool,
        cachedParentSha: String?
    ) async throws -> SinkResult {
        let parentSha: String
        if let cachedParentSha {
            // Trust the SHA we just wrote; skip getRef to avoid the stale-edge-
            // cache window that causes 422 on rapid back-to-back commits (the
            // 7-day backfill case).
            parentSha = cachedParentSha
        } else {
            let ref: GitHubRefResponse
            do {
                ref = try await getRef(owner: owner, repo: repo, branch: branch, token: token)
            } catch let GitHubSinkError.httpError(statusCode, body) where bootstrapIfEmpty && isEmptyRepository(statusCode: statusCode, body: body) {
                // Empty repo: the Git Data API (blobs/trees/commits) returns 409
                // "Git Repository is empty." until the repo has a first commit, so
                // we bootstrap via the Contents API (the only endpoint that can
                // create a commit on an empty repository), then continue with the
                // normal multi-file commit path. This produces TWO commits on the
                // very-first export (seed + daily snapshot) — accepted because the
                // alternative (one Contents API call per file) produces N commits.
                try await bootstrapEmptyRepository(
                    owner: owner, repo: repo, branch: branch, token: token, files: files
                )
                ref = try await getRef(owner: owner, repo: repo, branch: branch, token: token)
            }
            parentSha = ref.object.sha
        }
        let parent = try await getCommit(owner: owner, repo: repo, token: token, sha: parentSha)
        var allFiles = files
        var deletions: [String] = []
        var agent: (record: AgentDayRecord, carry: AgentCarry, output: AgentFilesBuilder.Output?, unread: [String], noFolder: [String])?
        if let agentFiles {
            let record = try AgentDayRecord(snapshot: snapshot)
            var carry: AgentCarry
            if let cached = agentFilesCarry, cached.commitSha == parentSha {
                carry = cached.carry
            } else {
                let read = try await readAgentFiles(owner: owner, repo: repo, token: token, treeSha: parent.tree.sha)
                let loaded = try AgentFilesState.load(read.existing)
                let recovery = try await recoverPendingDays(owner: owner, repo: repo, token: token, dayTrees: read.dayTrees)
                carry = AgentCarry(state: loaded.state, unreported: loaded.notices, recovery: recovery, dayTrees: read.dayTrees, weekly: read.weekly)
            }
            let own = pendingRecords.filter { $0.date != record.date } + [record]
            let ownDays = Set(own.map(\.date))
            let recovered = carry.recovery.records.filter { !ownDays.contains($0.date) }
            try await loadWeeks(
                of: (runDays ?? []) + recovered.map(\.date) + own.map(\.date),
                into: &carry, owner: owner, repo: repo, token: token
            )
            let waiting = recovered.count + own.count
            let uploads = runDayCount.map { runDelivered + 1 >= $0 || waiting >= Self.agentFilesUploadInterval } ?? true
            if uploads {
                let records = recovered + own
                let needed = agentFiles.weekDaysToRead(records: records, state: carry.state)
                let supplement = try await readDayRecords(
                    owner: owner, repo: repo, token: token,
                    days: needed.compactMap { day in carry.dayTrees[day].map { (day, $0) } }
                ).records
                let output = agentFiles.build(records: records, state: carry.state, supplement: supplement)
                allFiles += applySubdir(output.files)
                deletions = applySubdir(output.deletions.map { FileEntry(path: $0, data: Data()) }).map(\.path)
                let read = Set(supplement.map(\.date))
                agent = (
                    record, carry, output,
                    needed.filter { carry.dayTrees[$0] != nil && !read.contains($0) },
                    needed.filter { carry.dayTrees[$0] == nil }
                )
            } else {
                await pendingStore?.setPendingDays(Self.uniqueDays(carry.recovery.savedDays + own.map(\.date)))
                agent = (record, carry, nil, [], [])
            }
        }
        let commit = try await attemptCommit(
            owner: owner,
            repo: repo,
            token: token,
            parentSha: parentSha,
            baseTreeSha: parent.tree.sha,
            files: allFiles,
            deletions: deletions,
            message: message
        )
        _ = try await updateRef(owner: owner, repo: repo, branch: branch, token: token, sha: commit.sha)
        lastPushedSha = commit.sha
        if let agent {
            runDelivered += 1
            if let output = agent.output {
                var carry = agent.carry
                carry.state = output.state
                carry.unreported = []
                carry.recovery = PendingRecovery()
                agentFilesCarry = (commit.sha, carry)
                notices += agent.carry.unreported
                let unreadable = agent.carry.recovery.unreadable.filter { $0 != agent.record.date && !pendingRecords.map(\.date).contains($0) }
                if !unreadable.isEmpty {
                    let one = unreadable.count == 1
                    notices.append("\(unreadable.joined(separator: ", ")): summary.json in the repository could not be read as a Pulse Commit summary, so index.json and daily.csv do not list \(one ? "this day" : "these days"). Export \(one ? "it" : "them") again to add \(one ? "it" : "them").")
                }
                let unread = agent.unread.filter { !reportedWeekDays.contains($0) }
                if !unread.isEmpty {
                    let one = unread.count == 1
                    notices.append("\(unread.joined(separator: ", ")): summary.json in the repository could not be read as a Pulse Commit summary, so the weekly digest does not list the workouts of \(one ? "this day" : "these days"). Export \(one ? "it" : "them") again to add them.")
                }
                let noFolder = agent.noFolder.filter { !reportedWeekDays.contains($0) }
                if !noFolder.isEmpty {
                    let one = noFolder.count == 1
                    notices.append("\(noFolder.joined(separator: ", ")): the repository has no day folder for \(one ? "this day" : "these days"), so the weekly digest does not list \(one ? "its" : "their") workouts. Export \(one ? "it" : "them") again to add them.")
                }
                reportedWeekDays.formUnion(unread + noFolder)
                if !pendingRecords.isEmpty || !agent.carry.recovery.savedDays.isEmpty { await pendingStore?.setPendingDays([]) }
                pendingRecords = []
            } else {
                agentFilesCarry = (commit.sha, agent.carry)
                pendingRecords.removeAll { $0.date == agent.record.date }
                pendingRecords.append(agent.record)
            }
        }
        return .success(reference: commit.sha, url: commit.htmlURL.flatMap(URL.init(string:)))
    }

    private static let maxMergedFileBytes = 32 * 1024 * 1024
    private static let maxReadmeBytes = 1024 * 1024

    private func readAgentFiles(owner: String, repo: String, token: String, treeSha: String) async throws -> (existing: AgentFilesExisting, dayTrees: [String: String], weekly: [GitHubGetTreeItem]) {
        do {
            var items = try await listTree(owner: owner, repo: repo, token: token, sha: treeSha)
            for part in subdirParts {
                guard let next = items.first(where: { $0.path == part && $0.type == "tree" }) else {
                    return (AgentFilesExisting(), [:], [])
                }
                items = try await listTree(owner: owner, repo: repo, token: token, sha: next.sha)
            }
            var existing = AgentFilesExisting(dayFolders: items.filter { $0.type == "tree" }.map(\.path))
            var wanted: [(name: String, sha: String)] = []
            var weekly: [GitHubGetTreeItem] = []
            for item in items {
                let lower = item.path.lowercased()
                if lower == WeeklyDigestFile.folder {
                    guard item.path == lower, item.type == "tree" else {
                        throw AgentFilesError.foreignFile(name: item.path)
                    }
                    weekly = try await listTree(owner: owner, repo: repo, token: token, sha: item.sha)
                } else if AgentFileName.merged.contains(lower) {
                    guard item.path == lower, item.type == "blob", (item.size ?? 0) <= Self.maxMergedFileBytes else {
                        throw AgentFilesError.foreignFile(name: item.path)
                    }
                    wanted.append((item.path, item.sha))
                } else if item.type == "blob", AgentFileName.isReadme(item.path) {
                    if item.path == AgentFileName.readme, (item.size ?? 0) <= Self.maxReadmeBytes {
                        wanted.append((item.path, item.sha))
                    } else {
                        existing.hasOtherReadme = true
                    }
                }
            }
            let contents = try await withThrowingTaskGroup(of: (String, Data).self) { group in
                for file in wanted {
                    group.addTask {
                        (file.name, try await self.readBlob(owner: owner, repo: repo, token: token, sha: file.sha))
                    }
                }
                var result: [String: Data] = [:]
                for try await (name, data) in group { result[name] = data }
                return result
            }
            existing.index = contents[AgentFileName.index]
            existing.dailyCSV = contents[AgentFileName.dailyCSV]
            existing.latest = contents[AgentFileName.latest]
            existing.readme = contents[AgentFileName.readme]
            let dayTrees = Dictionary(items.filter { $0.type == "tree" }.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
            return (existing, dayTrees, weekly)
        } catch let GitHubSinkError.httpError(statusCode, _) {
            throw AgentFilesError.readFailed(statusCode: statusCode)
        }
    }

    private func loadWeeks(of days: [String], into carry: inout AgentCarry, owner: String, repo: String, token: String) async throws {
        let weeks = Set(days.compactMap(ISOWeek.init(dayKey:))).filter { !carry.checkedWeeks.contains($0.name) }.sorted()
        guard !weeks.isEmpty else { return }
        var wanted: [(path: String, sha: String)] = []
        for week in weeks {
            for path in [WeeklyDigestFile.jsonPath(week), WeeklyDigestFile.markdownPath(week)] {
                let name = String(path.dropFirst(WeeklyDigestFile.folder.count + 1))
                for item in carry.weekly where item.path.lowercased() == name.lowercased() {
                    guard item.path == name, item.type == "blob", (item.size ?? 0) <= Self.maxReadmeBytes else {
                        throw AgentFilesError.foreignFile(name: "\(WeeklyDigestFile.folder)/\(item.path)")
                    }
                    wanted.append((path, item.sha))
                }
            }
        }
        var contents: [String: Data] = [:]
        do {
            try await withThrowingTaskGroup(of: (String, Data).self) { group in
                var next = 0
                func add() {
                    guard next < wanted.count else { return }
                    let file = wanted[next]
                    next += 1
                    group.addTask {
                        (file.path, try await self.readBlob(owner: owner, repo: repo, token: token, sha: file.sha))
                    }
                }
                for _ in 0..<Self.maxRecoveryReads { add() }
                while let (path, data) = try await group.next() {
                    contents[path] = data
                    add()
                }
            }
        } catch let GitHubSinkError.httpError(statusCode, _) {
            throw AgentFilesError.readFailed(statusCode: statusCode)
        }
        for week in weeks {
            try carry.state.loadWeek(
                week,
                json: contents[WeeklyDigestFile.jsonPath(week)],
                markdown: contents[WeeklyDigestFile.markdownPath(week)]
            )
            carry.checkedWeeks.insert(week.name)
        }
    }

    private enum RecoveredDay {
        case record(AgentDayRecord)
        case unreadable(String)
    }

    private func recoverPendingDays(owner: String, repo: String, token: String, dayTrees: [String: String]) async throws -> PendingRecovery {
        guard let pendingStore else { return PendingRecovery() }
        let saved = await pendingStore.pendingDays()
        guard !saved.isEmpty else { return PendingRecovery() }
        var recovery = PendingRecovery(savedDays: saved)
        let held = Set(pendingRecords.map(\.date))
        let wanted = Self.uniqueDays(saved).filter { !held.contains($0) }.compactMap { day in dayTrees[day].map { (day, $0) } }
        let read = try await readDayRecords(owner: owner, repo: repo, token: token, days: wanted)
        recovery.records = read.records
        recovery.unreadable = read.unreadable
        return recovery
    }

    private func readDayRecords(owner: String, repo: String, token: String, days wanted: [(String, String)]) async throws -> (records: [AgentDayRecord], unreadable: [String]) {
        guard !wanted.isEmpty else { return ([], []) }
        var records: [AgentDayRecord] = []
        var unreadable: [String] = []
        do {
            try await withThrowingTaskGroup(of: RecoveredDay.self) { group in
                var next = 0
                func add() {
                    guard next < wanted.count else { return }
                    let (day, treeSha) = wanted[next]
                    next += 1
                    group.addTask {
                        let items = try await self.listTree(owner: owner, repo: repo, token: token, sha: treeSha)
                        guard let summary = items.first(where: { $0.path == "summary.json" && $0.type == "blob" }),
                              (summary.size ?? 0) <= Self.maxMergedFileBytes else { return .unreadable(day) }
                        let data = try await self.readBlob(owner: owner, repo: repo, token: token, sha: summary.sha)
                        guard let record = try? AgentDayRecord(summaryJSON: data), record.date == day else { return .unreadable(day) }
                        return .record(record)
                    }
                }
                for _ in 0..<Self.maxRecoveryReads { add() }
                while let result = try await group.next() {
                    switch result {
                    case .record(let record): records.append(record)
                    case .unreadable(let day): unreadable.append(day)
                    }
                    add()
                }
            }
        } catch let GitHubSinkError.httpError(statusCode, _) {
            throw AgentFilesError.readFailed(statusCode: statusCode)
        }
        return (records.sorted { $0.date < $1.date }, unreadable.sorted())
    }

    private static func uniqueDays(_ days: [String]) -> [String] {
        Array(Set(days.filter(AgentDay.isDayKey))).sorted()
    }

    private func listTree(owner: String, repo: String, token: String, sha: String) async throws -> [GitHubGetTreeItem] {
        let request = GitHubAPI.getTreeRequest(owner: owner, repo: repo, token: token, sha: sha)
        let response = try await send(request, expecting: GitHubGetTreeResponse.self)
        if response.truncated == true { throw AgentFilesError.listingTruncated }
        return response.tree
    }

    private static let blobReadRetryDelays: [UInt64] = [200_000_000, 600_000_000]

    private func readBlob(owner: String, repo: String, token: String, sha: String) async throws -> Data {
        let request = GitHubAPI.getBlobRequest(owner: owner, repo: repo, token: token, sha: sha)
        var delays = Self.blobReadRetryDelays[...]
        let response: GitHubGetBlobResponse
        while true {
            do {
                response = try await send(request, expecting: GitHubGetBlobResponse.self)
                break
            } catch GitHubSinkError.httpError(let statusCode, let body) where (500..<600).contains(statusCode) {
                guard let delay = delays.popFirst() else { throw GitHubSinkError.httpError(statusCode: statusCode, body: body) }
                try await Task.sleep(nanoseconds: delay)
            }
        }
        switch response.encoding {
        case "base64":
            guard let data = Data(base64Encoded: response.content, options: .ignoreUnknownCharacters) else {
                throw AgentFilesError.undecodableBlob
            }
            return data
        case "utf-8":
            return Data(response.content.utf8)
        default:
            throw AgentFilesError.undecodableBlob
        }
    }

    private var subdirParts: [String] {
        credentialProvider.subdir.split(separator: "/").map(String.init)
    }

    private func attemptCommit(
        owner: String,
        repo: String,
        token: String,
        parentSha: String,
        baseTreeSha: String,
        files: [FileEntry],
        deletions: [String] = [],
        message: String
    ) async throws -> GitHubCommitResponse {
        // Blob creation is independent per file and dominated by RTT, so push
        // them through a bounded task group instead of awaiting one-at-a-time.
        // A typical daily snapshot has ~13 files (summary.json/md + samples/* +
        // workouts/* + routes/*) and per-blob RTT is ~150ms on LTE, so a serial
        // loop costs ~2s just for blobs. Concurrency 4 brings that closer to
        // ~500ms while staying far below GitHub's 5000 req/h rate-limit ceiling.
        let blobShas = try await uploadBlobsConcurrently(
            owner: owner,
            repo: repo,
            token: token,
            files: files,
            maxConcurrency: 4
        )
        let entries = zip(files, blobShas).map { GitHubTreeEntry(path: $0.0.path, sha: $0.1) }
        let tree = try await createTree(owner: owner, repo: repo, token: token, baseTree: baseTreeSha, entries: entries, deletions: deletions)
        return try await createCommit(owner: owner, repo: repo, token: token, message: message, tree: tree.sha, parents: [parentSha])
    }

    private func uploadBlobsConcurrently(
        owner: String,
        repo: String,
        token: String,
        files: [FileEntry],
        maxConcurrency: Int
    ) async throws -> [String] {
        guard !files.isEmpty else { return [] }
        let cap = max(1, min(maxConcurrency, files.count))
        var shas = [String?](repeating: nil, count: files.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var nextIndex = 0
            while nextIndex < cap {
                let i = nextIndex
                let data = files[i].data
                group.addTask {
                    let blob = try await self.createBlob(owner: owner, repo: repo, token: token, content: data)
                    return (i, blob.sha)
                }
                nextIndex += 1
            }
            while let (i, sha) = try await group.next() {
                shas[i] = sha
                if nextIndex < files.count {
                    let j = nextIndex
                    let data = files[j].data
                    group.addTask {
                        let blob = try await self.createBlob(owner: owner, repo: repo, token: token, content: data)
                        return (j, blob.sha)
                    }
                    nextIndex += 1
                }
            }
        }
        return shas.compactMap { $0 }
    }

    // Bootstrap a brand-new empty repository via the Contents API. This is the
    // only GitHub endpoint that can create the first commit on an empty repo;
    // the Git Data API rejects every blob/tree/commit call with 409
    // "Git Repository is empty." until at least one commit exists.
    // https://docs.github.com/en/rest/repos/contents#create-or-update-file-contents
    private func bootstrapEmptyRepository(
        owner: String,
        repo: String,
        branch: String,
        token: String,
        files: [FileEntry]
    ) async throws {
        // Prefer summary.md as the seed file because it is small (~1 KB) and
        // human-readable on the repo landing page. Fall back to the first file
        // if no summary.md is present in this snapshot.
        let seed = files.first(where: { $0.path.hasSuffix("summary.md") }) ?? files.first
        guard let seed else { return }
        let request = try GitHubAPI.createContentsRequest(
            owner: owner,
            repo: repo,
            token: token,
            branch: branch,
            path: seed.path,
            contentBase64: seed.data.base64EncodedString(),
            message: "Pulse Commit · initial commit"
        )
        _ = try await send(request, expecting: GitHubCreateContentsResponse.self)
    }

    private func isEmptyRepository(statusCode: Int, body: String?) -> Bool {
        if statusCode == 404 { return true }
        if statusCode == 409, let body, body.contains("Git Repository is empty") { return true }
        return false
    }

    private func applySubdir(_ files: [FileEntry]) -> [FileEntry] {
        let subdir = credentialProvider.subdir
        guard !subdir.isEmpty else { return files }
        let trimmed = subdir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return files }
        return files.map { FileEntry(path: "\(trimmed)/\($0.path)", data: $0.data) }
    }

    private func makeMessage(for snapshot: DailySnapshot) -> String {
        let dayKey = SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone)
        var parts: [String] = []
        if let steps = stepsTotal(snapshot) {
            parts.append("\(steps) steps")
        }
        let count = snapshot.workouts.count
        parts.append("\(count) workout\(count == 1 ? "" : "s")")
        if let sleep = sleepMinutes(snapshot) {
            let h = sleep / 60
            let m = sleep % 60
            parts.append("sleep \(h)h\(String(format: "%02d", m))m")
        }
        let suffix = parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
        return "chore: pulse \(dayKey)\(suffix)"
    }

    private func stepsTotal(_ snapshot: DailySnapshot) -> Int? {
        guard let m = snapshot.summaries["steps"]?.metrics["total"] else { return nil }
        switch m {
        case .int(let i): return i
        case .double(let d): return Int(d.rounded())
        case .string: return nil
        }
    }

    private func sleepMinutes(_ snapshot: DailySnapshot) -> Int? {
        guard let m = snapshot.summaries["sleep"]?.metrics["duration_minutes"] else { return nil }
        switch m {
        case .int(let i): return i
        case .double(let d): return Int(d.rounded())
        case .string: return nil
        }
    }

    // MARK: - HTTP

    private func getRef(owner: String, repo: String, branch: String, token: String) async throws -> GitHubRefResponse {
        let request = GitHubAPI.getRefRequest(owner: owner, repo: repo, branch: branch, token: token)
        return try await send(request, expecting: GitHubRefResponse.self)
    }

    private func getCommit(owner: String, repo: String, token: String, sha: String) async throws -> GitHubGetCommitResponse {
        let request = GitHubAPI.getCommitRequest(owner: owner, repo: repo, token: token, sha: sha)
        return try await send(request, expecting: GitHubGetCommitResponse.self)
    }

    private func createBlob(owner: String, repo: String, token: String, content: Data) async throws -> GitHubBlobResponse {
        let request = try GitHubAPI.createBlobRequest(owner: owner, repo: repo, token: token, content: content)
        return try await send(request, expecting: GitHubBlobResponse.self)
    }

    private func createTree(owner: String, repo: String, token: String, baseTree: String?, entries: [GitHubTreeEntry], deletions: [String]) async throws -> GitHubTreeResponse {
        let request = deletions.isEmpty
            ? try GitHubAPI.createTreeRequest(owner: owner, repo: repo, token: token, baseTree: baseTree, entries: entries)
            : try GitHubAPI.createTreeRequest(owner: owner, repo: repo, token: token, baseTree: baseTree, entries: entries, deletions: deletions)
        return try await send(request, expecting: GitHubTreeResponse.self)
    }

    private func createCommit(owner: String, repo: String, token: String, message: String, tree: String, parents: [String]) async throws -> GitHubCommitResponse {
        let request = try GitHubAPI.createCommitRequest(owner: owner, repo: repo, token: token, message: message, tree: tree, parents: parents)
        return try await send(request, expecting: GitHubCommitResponse.self)
    }

    private func updateRef(owner: String, repo: String, branch: String, token: String, sha: String) async throws -> GitHubRefResponse {
        let request = try GitHubAPI.updateRefRequest(owner: owner, repo: repo, branch: branch, token: token, sha: sha)
        return try await send(request, expecting: GitHubRefResponse.self)
    }

    private func send<T: Decodable>(_ request: URLRequest, expecting: T.Type) async throws -> T {
        if request.httpMethod != "GET" {
            guard await authorizePayload() else { throw HealthExportAuthorizationError.consentRequired }
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubSinkError.invalidResponse
        }
        if http.statusCode == 401 {
            await credentialProvider.invalidateSession()
            throw GitHubAuthError.sessionExpired
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)
            throw GitHubSinkError.httpError(statusCode: http.statusCode, body: body)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw GitHubSinkError.decodingFailed
        }
    }
}
