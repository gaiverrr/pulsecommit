import Foundation
import HealthCore

actor DayLedgerStore {
    static let retentionDays = 60
    static let trackingDays = 7
    static let unsavedKey = "day_ledger.unsaved"
    static let ignoreFileKey = "day_ledger.ignore_file"

    private enum State: String, Codable {
        case sending
        case confirmed
        case failed
        case unknown
    }

    private struct Entry {
        var state: State
        var partial: Bool
        var firstConfirmedAt: Date?

        var rank: Int {
            switch state {
            case .sending: return 0
            case .failed: return 1
            case .unknown: return 2
            case .confirmed: return partial ? 3 : 4
            }
        }
    }

    private struct Record: Codable {
        let key: DayLedgerKey
        let state: State
        let partial: Bool
        let firstConfirmedAt: Date?
    }

    private struct Envelope: Codable {
        let version: Int
        let records: [Record]
        let dismissed: [DayLedgerKey]
    }

    private let url: URL?
    private let fileManager: FileManager
    private let defaults: UserDefaults?
    private let clock: @Sendable () -> Date
    private(set) var generation: UInt64 = 0
    private var entries: [DayLedgerKey: Entry] = [:]
    private var dismissed: Set<DayLedgerKey> = []
    private var active: Set<DayLedgerKey> = []
    private var loaded = false
    private var corrupt = false
    private var needsSave = false

    init(
        url: URL?,
        fileManager: FileManager = .default,
        defaults: UserDefaults? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.url = url
        self.fileManager = fileManager
        self.defaults = defaults
        self.clock = clock
    }

    static func applicationSupport(fileManager: FileManager = .default) -> DayLedgerStore {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return DayLedgerStore(
            url: base?.appendingPathComponent("DayLedger", isDirectory: true)
                .appendingPathComponent("ledger-v1.json"),
            fileManager: fileManager,
            defaults: .standard
        )
    }

    @discardableResult
    func begin(_ key: DayLedgerKey, generation: UInt64, requiresMarker: Bool = false) -> DayLedgerBegin {
        guard generation == self.generation else { return .stale }
        guard key.day >= cutoff else { return .notSaved }
        let isLoaded = loadIfNeeded()
        let previous = entries[key]
        if isLoaded, previous?.rank ?? 0 <= 1 {
            entries[key] = Entry(state: .sending, partial: false)
        }
        if isLoaded, persist() {
            active.insert(key)
            return .saved
        }
        if requiresMarker {
            entries[key] = previous
        } else {
            active.insert(key)
            if !corrupt { unsaved.insert(key) }
        }
        return .notSaved
    }

    func refuse(_ key: DayLedgerKey, generation: UInt64) {
        guard generation == self.generation, loadIfNeeded(), key.day >= cutoff, entries[key] == nil, !active.contains(key) else { return }
        entries[key] = Entry(state: .failed, partial: false)
        persist()
    }

    func settle(_ key: DayLedgerKey, generation: UInt64, outcome: DayLedgerOutcome) {
        guard generation == self.generation, active.remove(key) != nil, loadIfNeeded(), key.day >= cutoff else { return }
        let existing = entries[key]
        let entry: Entry
        switch outcome {
        case .confirmed(let partial):
            entry = Entry(state: .confirmed, partial: partial, firstConfirmedAt: existing?.firstConfirmedAt ?? clock())
        case .failed: entry = Entry(state: .failed, partial: false)
        case .unknown: entry = Entry(state: .unknown, partial: false)
        }
        if let existing, existing.rank >= entry.rank { return }
        entries[key] = entry
        persist()
    }

    func outcome(for key: DayLedgerKey) -> DayLedgerOutcome? {
        guard loadIfNeeded(), let entry = entries[key] else { return nil }
        switch entry.state {
        case .confirmed: return .confirmed(partial: entry.partial)
        case .failed: return .failed
        case .unknown: return .unknown
        case .sending: return nil
        }
    }

    func gaps(for addresses: [DayLedgerAddress], now: Date, timezone: TimeZone) -> [DayLedgerGap] {
        guard isAvailable() else { return [] }
        let yesterday = DayLedgerCalendar.dayKey(daysBefore: 1, now: now, timezone: timezone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let yesterdayEnd = calendar.startOfDay(for: now)
        let earlier = (2...(Self.trackingDays + 1)).map {
            DayLedgerCalendar.dayKey(daysBefore: $0, now: now, timezone: timezone)
        }
        return addresses.compactMap { address in
            let key = DayLedgerKey(day: yesterday, address: address)
            guard let gap = gap(for: key) else { return nil }
            guard gap.reason == .notRecorded else { return gap }
            let inUse = earlier.contains {
                guard let first = entries[DayLedgerKey(day: $0, address: address)]?.firstConfirmedAt else { return false }
                return first < yesterdayEnd
            }
            return inUse ? gap : nil
        }
    }

    func gap(for key: DayLedgerKey) -> DayLedgerGap? {
        guard isAvailable(), !active.contains(key), !dismissed.contains(key) else { return nil }
        switch outcome(for: key) {
        case .confirmed: return nil
        case .failed: return DayLedgerGap(key: key, reason: .failed, generation: generation)
        case .unknown: return DayLedgerGap(key: key, reason: .unknown, generation: generation)
        case nil: return DayLedgerGap(key: key, reason: .notRecorded, generation: generation)
        }
    }

    func dismiss(_ gap: DayLedgerGap) {
        guard gap.generation == generation, loadIfNeeded() else { return }
        dismissed.insert(gap.key)
        persist()
    }

    func reset() {
        generation &+= 1
        ignoresFile = true
        unsaved = []
        entries = [:]
        dismissed = []
        active = []
        loaded = true
        corrupt = false
        needsSave = false
        guard let url else {
            ignoresFile = false
            return
        }
        do {
            try fileManager.removeItem(at: url)
            ignoresFile = false
        } catch where Self.isMissingFile(error) {
            ignoresFile = false
        } catch {
            persist()
        }
    }

    private static func isMissingFile(_ error: any Error) -> Bool {
        let code = (error as? CocoaError)?.code
        return code == .fileNoSuchFile || code == .fileReadNoSuchFile
    }

    private var unsaved: Set<DayLedgerKey> {
        get {
            guard let data = defaults?.data(forKey: Self.unsavedKey) else { return [] }
            return (try? JSONDecoder().decode(Set<DayLedgerKey>.self, from: data)) ?? []
        }
        set {
            guard let defaults else { return }
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.unsavedKey)
            } else {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.unsavedKey)
            }
        }
    }

    private var ignoresFile: Bool {
        get { defaults?.bool(forKey: Self.ignoreFileKey) ?? false }
        set {
            if newValue {
                defaults?.set(true, forKey: Self.ignoreFileKey)
            } else {
                defaults?.removeObject(forKey: Self.ignoreFileKey)
            }
        }
    }

    private func isAvailable() -> Bool {
        guard loadIfNeeded() else { return false }
        removeExpired()
        return !needsSave || persist()
    }

    private func removeExpired() {
        let oldest = cutoff
        let recentEntries = entries.filter { $0.key.day >= oldest }
        let recentDismissed = dismissed.filter { $0.day >= oldest }
        guard recentEntries.count != entries.count || recentDismissed.count != dismissed.count else { return }
        entries = recentEntries
        dismissed = recentDismissed
        needsSave = true
    }

    private func recoverUnsaved() {
        let marked = unsaved
        guard !marked.isEmpty else { return }
        let oldest = cutoff
        let recent = marked.filter { $0.day >= oldest }
        if recent.count != marked.count { unsaved = recent }
        for key in recent where entries[key]?.rank ?? 0 <= 1 {
            entries[key] = Entry(state: .unknown, partial: false)
        }
        needsSave = needsSave || !recent.isEmpty
    }

    private var cutoff: String {
        DayLedgerCalendar.dayKey(daysBefore: Self.retentionDays, now: clock(), timezone: .current)
    }

    private func loadIfNeeded() -> Bool {
        if corrupt { return false }
        if loaded { return true }
        let ignoresFile = ignoresFile
        var stored: Data?
        if let url, !ignoresFile {
            do {
                stored = try Data(contentsOf: url)
            } catch {
                guard Self.isMissingFile(error) else { return false }
            }
        }
        guard let data = stored else {
            needsSave = needsSave || ignoresFile
            recoverUnsaved()
            loaded = true
            return true
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.version == 1 else {
            corrupt = true
            return false
        }
        entries = Dictionary(
            envelope.records.map {
                ($0.key, Entry(
                    state: $0.state == .sending ? .unknown : $0.state,
                    partial: $0.partial,
                    firstConfirmedAt: $0.firstConfirmedAt
                ))
            },
            uniquingKeysWith: { $0.rank >= $1.rank ? $0 : $1 }
        )
        dismissed = Set(envelope.dismissed)
        removeExpired()
        recoverUnsaved()
        loaded = true
        return true
    }

    @discardableResult
    private func persist() -> Bool {
        removeExpired()
        guard let url else { return true }
        do {
            var directory = url.deletingLastPathComponent()
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let envelope = Envelope(
                version: 1,
                records: entries.map {
                    Record(
                        key: $0.key,
                        state: $0.value.state,
                        partial: $0.value.partial,
                        firstConfirmedAt: $0.value.firstConfirmedAt
                    )
                },
                dismissed: Array(dismissed)
            )
            try JSONEncoder().encode(envelope)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var file = url
            try file.setResourceValues(values)
            needsSave = false
            if ignoresFile { ignoresFile = false }
            if !unsaved.isEmpty { unsaved = [] }
        } catch {
            needsSave = true
        }
        return !needsSave
    }
}
