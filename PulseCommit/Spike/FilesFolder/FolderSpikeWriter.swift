#if SPIKE_FILES_FOLDER
import Foundation

struct FolderSpikeStep {
    var step: String
    var outcome: FolderSpikeLogEntry.Outcome
    var durationMs: Int?
    var error: Error?
    var detail: String?
}

struct FolderSpikeDayResult: Equatable, Sendable {
    var day: String
    var expectedFiles: Int
    var verifiedFiles: Int
    var failedSteps: [String]

    var succeeded: Bool { failedSteps.isEmpty && verifiedFiles == expectedFiles }
}

struct FolderSpikeWriter {
    var coordinator: FolderSpikeCoordinating
    var timeout: TimeInterval = 10
    var fileManager: FileManager = .default

    private enum WriterError: Error, CustomNSError {
        case foreignNote

        static var errorDomain: String { "FolderSpikeWriter" }
        var errorCode: Int { 1 }
    }

    func writeDay(
        root: URL,
        day: String,
        runID: String,
        strategy: FolderSpikeStrategy,
        log: @escaping (FolderSpikeStep) -> Void
    ) -> FolderSpikeDayResult {
        let base = root.appendingPathComponent(FolderSpikeFileSet.rootFolderName, isDirectory: true)
        let tree = FolderSpikeFileSet.tree(day: day, runID: runID)
        let note = FolderSpikeFileSet.note(day: day, runID: runID)
        var failed: [String] = []

        let dayDirectory = base.appendingPathComponent(day, isDirectory: true)
        var effective = strategy
        if strategy == .directorySwap, fileManager.fileExists(atPath: dayDirectory.path) {
            log(FolderSpikeStep(step: "swap_skipped", outcome: .info, detail: "day_exists=true fallback=per-day"))
            effective = .dayCoordinated
        }

        let treeStep: String
        switch effective {
        case .dayCoordinated:
            treeStep = "tree_write_per_day"
            if !writeTreePerDay(tree, base: base, dayDirectory: dayDirectory, step: treeStep, log: log) { failed.append(treeStep) }
        case .fileCoordinated:
            treeStep = "tree_write_per_file"
            if !writeTreePerFile(tree, base: base, step: treeStep, log: log) { failed.append(treeStep) }
        case .directorySwap:
            treeStep = "tree_write_dir_swap"
            if !writeTreeBySwap(tree, base: base, day: day, runID: runID, dayDirectory: dayDirectory, step: treeStep, log: log) {
                failed.append(treeStep)
            }
        }

        if !writeNote(note, base: base, log: log) { failed.append("note") }

        let all = tree + [note]
        let verified = verify(all, base: base, log: log)
        if verified != all.count { failed.append("verify") }
        reportLeftovers(expected: tree, base: base, dayDirectory: dayDirectory, log: log)

        return FolderSpikeDayResult(day: day, expectedFiles: all.count, verifiedFiles: verified, failedSteps: failed)
    }

    private func writeFiles(_ files: [FolderSpikeFile], into base: URL) throws {
        for file in files {
            let target = base.appendingPathComponent(file.relativePath)
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: target, options: .atomic)
        }
    }

    private func writeTreePerDay(
        _ tree: [FolderSpikeFile],
        base: URL,
        dayDirectory: URL,
        step: String,
        log: (FolderSpikeStep) -> Void
    ) -> Bool {
        do {
            let timing = try coordinator.coordinate(.writeMerging, at: dayDirectory, timeout: timeout) { _ in
                try writeFiles(tree, into: base)
            }
            log(FolderSpikeStep(
                step: step,
                outcome: .ok,
                durationMs: timing.waitMs + timing.bodyMs,
                detail: "coordination_wait_ms=\(timing.waitMs) write_ms=\(timing.bodyMs) files=\(tree.count) coordinations=1"
            ))
            return true
        } catch {
            log(FolderSpikeStep(step: step, outcome: .fail, error: error, detail: Self.timeoutDetail(error)))
            return false
        }
    }

    private func writeTreePerFile(_ tree: [FolderSpikeFile], base: URL, step: String, log: (FolderSpikeStep) -> Void) -> Bool {
        var waitTotal = 0
        var waitMax = 0
        var writeTotal = 0
        var written = 0
        do {
            for file in tree {
                let target = base.appendingPathComponent(file.relativePath)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let access: FolderSpikeCoordinationAccess = fileManager.fileExists(atPath: target.path) ? .writeReplacing : .writeMerging
                let timing = try coordinator.coordinate(access, at: target, timeout: timeout) { granted in
                    try file.data.write(to: granted, options: .atomic)
                }
                waitTotal += timing.waitMs
                waitMax = max(waitMax, timing.waitMs)
                writeTotal += timing.bodyMs
                written += 1
            }
            log(FolderSpikeStep(
                step: step,
                outcome: .ok,
                durationMs: waitTotal + writeTotal,
                detail: "coordination_wait_ms=\(waitTotal) coordination_wait_max_ms=\(waitMax) write_ms=\(writeTotal) files=\(written) coordinations=\(written)"
            ))
            return true
        } catch {
            let detail = ["files_before_failure=\(written)", Self.timeoutDetail(error)].compactMap { $0 }.joined(separator: " ")
            log(FolderSpikeStep(step: step, outcome: .fail, error: error, detail: detail))
            return false
        }
    }

    private func writeTreeBySwap(
        _ tree: [FolderSpikeFile],
        base: URL,
        day: String,
        runID: String,
        dayDirectory: URL,
        step: String,
        log: (FolderSpikeStep) -> Void
    ) -> Bool {
        let staging = base.appendingPathComponent(".spike-staging-\(runID)-\(day)", isDirectory: true)
        do {
            let stageStart = ContinuousClock.now
            try writeFiles(tree, into: staging)
            let stageMs = folderSpikeMilliseconds(since: stageStart)
            let stagedDay = staging.appendingPathComponent(day, isDirectory: true)
            let timing = try coordinator.coordinate(.writeMerging, at: dayDirectory, timeout: timeout) { granted in
                try fileManager.moveItem(at: stagedDay, to: granted)
            }
            try? fileManager.removeItem(at: staging)
            log(FolderSpikeStep(
                step: step,
                outcome: .ok,
                durationMs: stageMs + timing.waitMs + timing.bodyMs,
                detail: "stage_ms=\(stageMs) coordination_wait_ms=\(timing.waitMs) move_ms=\(timing.bodyMs) files=\(tree.count)"
            ))
            return true
        } catch {
            try? fileManager.removeItem(at: staging)
            log(FolderSpikeStep(step: step, outcome: .fail, error: error, detail: Self.timeoutDetail(error)))
            return false
        }
    }

    private func writeNote(_ note: FolderSpikeFile, base: URL, log: (FolderSpikeStep) -> Void) -> Bool {
        let target = base.appendingPathComponent(note.relativePath)
        let exists = fileManager.fileExists(atPath: target.path)
        if exists {
            let status = (try? target.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
                .ubiquitousItemDownloadingStatus?.rawValue ?? "none"
            do {
                var head = Data()
                let timing = try coordinator.coordinate(.read, at: target, timeout: timeout) { granted in
                    let handle = try FileHandle(forReadingFrom: granted)
                    defer { try? handle.close() }
                    head = try handle.read(upToCount: FolderSpikeFileSet.noteHeadLength) ?? Data()
                }
                guard FolderSpikeFileSet.isSpikeNote(head) else {
                    log(FolderSpikeStep(
                        step: "note_read_head",
                        outcome: .fail,
                        durationMs: timing.waitMs + timing.bodyMs,
                        error: WriterError.foreignNote,
                        detail: "marker=false download_status=\(status)"
                    ))
                    return false
                }
                log(FolderSpikeStep(
                    step: "note_read_head",
                    outcome: .ok,
                    durationMs: timing.waitMs + timing.bodyMs,
                    detail: "marker=true download_status=\(status) coordination_wait_ms=\(timing.waitMs) read_ms=\(timing.bodyMs)"
                ))
            } catch {
                let detail = ["download_status=\(status)", Self.timeoutDetail(error)].compactMap { $0 }.joined(separator: " ")
                log(FolderSpikeStep(step: "note_read_head", outcome: .fail, error: error, detail: detail))
                return false
            }
        }
        do {
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let timing = try coordinator.coordinate(exists ? .writeReplacing : .writeMerging, at: target, timeout: timeout) { granted in
                try note.data.write(to: granted, options: .atomic)
            }
            log(FolderSpikeStep(
                step: "note_write",
                outcome: .ok,
                durationMs: timing.waitMs + timing.bodyMs,
                detail: "replaced=\(exists) coordination_wait_ms=\(timing.waitMs) write_ms=\(timing.bodyMs)"
            ))
            return true
        } catch {
            log(FolderSpikeStep(step: "note_write", outcome: .fail, error: error, detail: Self.timeoutDetail(error)))
            return false
        }
    }

    private func verify(_ files: [FolderSpikeFile], base: URL, log: (FolderSpikeStep) -> Void) -> Int {
        let start = ContinuousClock.now
        var matching = 0
        var missing = 0
        var zeroByte = 0
        var wrongSize = 0
        var bytes = 0
        for file in files {
            let path = base.appendingPathComponent(file.relativePath).path
            guard let size = (try? fileManager.attributesOfItem(atPath: path))?[.size] as? NSNumber else {
                missing += 1
                continue
            }
            if size.intValue == file.data.count {
                matching += 1
                bytes += size.intValue
            } else if size.intValue == 0 {
                zeroByte += 1
            } else {
                wrongSize += 1
            }
        }
        log(FolderSpikeStep(
            step: "verify",
            outcome: matching == files.count ? .ok : .fail,
            durationMs: folderSpikeMilliseconds(since: start),
            detail: "files=\(matching)/\(files.count) bytes=\(bytes) missing=\(missing) zero_byte=\(zeroByte) wrong_size=\(wrongSize)"
        ))
        return matching
    }

    private func reportLeftovers(expected: [FolderSpikeFile], base: URL, dayDirectory: URL, log: (FolderSpikeStep) -> Void) {
        let start = ContinuousClock.now
        let prefix = dayDirectory.lastPathComponent + "/"
        let expectedPaths = Set(expected.map { String($0.relativePath.dropFirst(prefix.count)) })
        var listed = 0
        var unexpected: [String] = []
        for subpath in (try? fileManager.subpathsOfDirectory(atPath: dayDirectory.path)) ?? [] {
            var isDirectory: ObjCBool = false
            fileManager.fileExists(atPath: dayDirectory.appendingPathComponent(subpath).path, isDirectory: &isDirectory)
            if isDirectory.boolValue { continue }
            listed += 1
            if !expectedPaths.contains(subpath) { unexpected.append((subpath as NSString).lastPathComponent) }
        }
        let staging = ((try? fileManager.contentsOfDirectory(atPath: base.path)) ?? []).filter { $0.hasPrefix(".spike-staging-") }
        let names = (unexpected + staging).prefix(5).joined(separator: ",")
        log(FolderSpikeStep(
            step: "leftover_scan",
            outcome: .info,
            durationMs: folderSpikeMilliseconds(since: start),
            detail: "listed=\(listed) expected=\(expected.count) unexpected=\(unexpected.count + staging.count)" + (names.isEmpty ? "" : " names=\(names)")
        ))
    }

    private static func timeoutDetail(_ error: Error) -> String? {
        guard case let FolderSpikeCoordinationError.timedOut(waitedMs, cancelEnded) = error else { return nil }
        return "coordination_timed_out=true waited_ms=\(waitedMs) cancel_ended_request=\(cancelEnded)"
    }
}
#endif
