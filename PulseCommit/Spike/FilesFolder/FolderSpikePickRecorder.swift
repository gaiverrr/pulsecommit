#if SPIKE_FILES_FOLDER
import Foundation

struct FolderSpikePickRecorder {
    var store: FolderSpikeBookmarkStore = FolderSpikeBookmarkStore()
    var log: FolderSpikeLogStore = .shared

    @discardableResult
    func recordPick(url: URL, for location: FolderSpikeLocation) -> FolderSpikePick? {
        let recorder = FolderSpikeRecorder(log: log, runID: Self.newID(), trigger: "pick", variant: nil)
        let scoped = store.startAccessing(url)
        defer { if scoped { store.stopAccessing(url) } }
        recorder.record(location, FolderSpikeStep(step: "start_access", outcome: .info, detail: "returned=\(scoped)"))
        let start = ContinuousClock.now
        do {
            let outcome = try store.save(url: url, for: location)
            let sizes = FolderSpikeBookmarkVariant.allCases
                .map { "\($0.rawValue)_bytes=\(outcome.bookmarkSizes[$0].map(String.init) ?? "none")" }
                .joined(separator: " ")
            recorder.record(location, FolderSpikeStep(
                step: "bookmark_create",
                outcome: outcome.failures.isEmpty ? .ok : .fail,
                durationMs: folderSpikeMilliseconds(since: start),
                error: outcome.failures.values.first,
                detail: "\(sizes) name=\"\(outcome.pick.displayName)\" ubiquitous=\(outcome.pick.isUbiquitous) "
                    + "path_fp=\(outcome.pick.pathFingerprint) pick_id=\(outcome.pick.pickID.prefix(8))"
            ))
            return outcome.pick
        } catch {
            recorder.record(location, FolderSpikeStep(
                step: "bookmark_create",
                outcome: .fail,
                durationMs: folderSpikeMilliseconds(since: start),
                error: error
            ))
            return nil
        }
    }

    func recordPickFailure(_ error: Error, for location: FolderSpikeLocation) {
        FolderSpikeRecorder(log: log, runID: Self.newID(), trigger: "pick", variant: nil)
            .record(location, FolderSpikeStep(step: "picker", outcome: .fail, error: error))
    }

    func drop(_ location: FolderSpikeLocation) {
        store.remove(location)
        FolderSpikeRecorder(log: log, runID: Self.newID(), trigger: "reset", variant: nil)
            .record(location, FolderSpikeStep(step: "drop_bookmark", outcome: .ok, detail: "files_left_in_place=true"))
    }

    private static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
    }
}
#endif
