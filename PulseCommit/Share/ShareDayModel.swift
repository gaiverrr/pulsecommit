import Foundation
import HealthCore
import Observation
import UIKit

@MainActor
@Observable
final class ShareDayModel {
    typealias Status = ShareDayStatus

    private(set) var status: Status = .idle
    private(set) var notice: ShareDayPendingNotice?
    private(set) var file: ShareDayFile?

    private let enabledCategoryIds: @MainActor () -> Set<String>
    private let hasNotice: @MainActor (ShareDayConsentScope) -> Bool
    private let acceptNotice: @MainActor (ShareDayConsentScope) -> Void
    private let build: @MainActor (ShareDayTarget, Set<String>) async throws -> ShareDayPayload
    private let makeZip: @MainActor (ShareDayPayload) async throws -> Data
    private let isProtectedDataAvailable: @MainActor () -> Bool
    private let files: ShareTemporaryFiles
    private let copy: @MainActor (String) -> Void

    private var buildTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var activeOwner: UUID?
    private var noticeSheetVisible = false
    private var fileAwaitingNoticeDismissal: ShareDayFile?
    private var writtenFile: ShareDayFile?
    private var checked: (scope: ShareDayConsentScope, categoryIDs: Set<String>)?
    private var failureTarget: ShareDayTarget?

    init(
        enabledCategoryIds: @escaping @MainActor () -> Set<String>,
        hasNotice: @escaping @MainActor (ShareDayConsentScope) -> Bool,
        acceptNotice: @escaping @MainActor (ShareDayConsentScope) -> Void,
        build: @escaping @MainActor (ShareDayTarget, Set<String>) async throws -> ShareDayPayload,
        makeZip: @escaping @MainActor (ShareDayPayload) async throws -> Data = { try await $0.zipData() },
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { true },
        files: ShareTemporaryFiles = ShareTemporaryFiles(),
        copy: @escaping @MainActor (String) -> Void = { ShareDayPasteboard.copy($0) }
    ) {
        self.enabledCategoryIds = enabledCategoryIds
        self.hasNotice = hasNotice
        self.acceptNotice = acceptNotice
        self.build = build
        self.makeZip = makeZip
        self.isProtectedDataAvailable = isProtectedDataAvailable
        self.files = files
        self.copy = copy
    }

    var isBuilding: Bool {
        if case .building = status { return true }
        return false
    }

    var isBusy: Bool {
        isBuilding || notice != nil || file != nil || fileAwaitingNoticeDismissal != nil
    }

    func owns(_ owner: UUID) -> Bool {
        activeOwner == owner
    }

    func start(_ action: ShareDayAction, for target: ShareDayTarget, owner: UUID) {
        guard !isBusy else { return }
        let categoryIDs = enabledCategoryIds()
        activeOwner = owner
        guard !categoryIDs.isEmpty else {
            fail(.noCategories, target: target)
            return
        }
        let scope = ShareDayConsentScope(enabledCategoryIds: categoryIDs)
        guard hasNotice(scope) else {
            status = .idle
            noticeSheetVisible = true
            notice = ShareDayPendingNotice(scope: scope, action: action, target: target, owner: owner)
            return
        }

        generation &+= 1
        let runGeneration = generation
        status = .building(target)
        buildTask = Task { [weak self] in
            await self?.run(action, target: target, owner: owner, scope: scope, categoryIDs: categoryIDs, generation: runGeneration)
        }
    }

    func perform(_ action: ShareDayAction, for target: ShareDayTarget, owner: UUID) async {
        start(action, for: target, owner: owner)
        await buildTask?.value
    }

    func allowNotice() {
        guard let pending = notice else { return }
        notice = nil
        guard enabledCategoryIds() == Set(pending.scope.enabledCategoryIds) else {
            fail(.categoriesChanged, target: pending.target)
            return
        }
        acceptNotice(pending.scope)
        start(pending.action, for: pending.target, owner: pending.owner)
    }

    func allowNoticeAndWait() async {
        allowNotice()
        await buildTask?.value
    }

    func declineNotice(id: String) {
        guard notice?.id == id else { return }
        notice = nil
        if !isBuilding { activeOwner = nil }
    }

    func noticeSheetDidDismiss() {
        noticeSheetVisible = false
        guard let pending = fileAwaitingNoticeDismissal else { return }
        fileAwaitingNoticeDismissal = nil
        show(pending)
    }

    func fileSheetDidAppear(id: UUID) {
        guard file?.id == id else { return }
        do {
            try recheckBeforeHandOff()
        } catch {
            failAfterAbandon(error)
        }
    }

    func finishFileShare(id: UUID) {
        guard file?.id == id || writtenFile?.id == id else { return }
        file = nil
        fileAwaitingNoticeDismissal = nil
        removeWrittenFile()
        activeOwner = nil
        checked = nil
    }

    func abandon() {
        generation &+= 1
        buildTask?.cancel()
        buildTask = nil
        notice = nil
        noticeSheetVisible = false
        file = nil
        fileAwaitingNoticeDismissal = nil
        removeWrittenFile()
        files.purge()
        status = .idle
        activeOwner = nil
        checked = nil
        failureTarget = nil
    }

    func abandon(ifOwnedBy owner: UUID) {
        guard activeOwner == owner else { return }
        abandon()
    }

    func sectionDidAppear(owner: UUID) {
        if let activeOwner, activeOwner != owner {
            guard file == nil else { return }
            abandon()
            return
        }
        if case .failed = status { status = .idle }
    }

    func clearStatus(ifCopied target: ShareDayTarget) {
        if status == .copied(target) { status = .idle }
    }

    private func run(
        _ action: ShareDayAction,
        target: ShareDayTarget,
        owner: UUID,
        scope: ShareDayConsentScope,
        categoryIDs: Set<String>,
        generation runGeneration: UInt64
    ) async {
        do {
            let payload = try await build(target, categoryIDs)
            try ensureCurrent(runGeneration)
            switch action {
            case .zip:
                let data = try await makeZip(payload)
                try ensureCurrent(runGeneration)
                try await handOver(data, named: payload.zipFilename, target: target, owner: owner, scope: scope, categoryIDs: categoryIDs, generation: runGeneration)
            case .summaryFile:
                guard let data = payload.summaryMarkdownData else { throw ShareDayError.buildFailed }
                try await handOver(data, named: payload.summaryFilename, target: target, owner: owner, scope: scope, categoryIDs: categoryIDs, generation: runGeneration)
            case .copyMarkdown:
                guard let data = payload.summaryMarkdownData else { throw ShareDayError.buildFailed }
                checked = (scope, categoryIDs)
                try recheckBeforeHandOff()
                copy(String(decoding: data, as: UTF8.self))
                status = .copied(target)
                checked = nil
            }
        } catch is CancellationError {
            guard generation == runGeneration else { return }
            fail(.buildFailed, target: target)
        } catch {
            guard generation == runGeneration else { return }
            fail((error as? ShareDayError) ?? .buildFailed, target: target)
        }
        if generation == runGeneration { buildTask = nil }
    }

    private func handOver(
        _ data: Data,
        named filename: String,
        target: ShareDayTarget,
        owner: UUID,
        scope: ShareDayConsentScope,
        categoryIDs: Set<String>,
        generation runGeneration: UInt64
    ) async throws {
        let files = self.files
        files.purge()
        let url: URL
        do {
            url = try await Task.detached(priority: .userInitiated) {
                try files.write(data, named: filename)
            }.value
        } catch {
            try ensureCurrent(runGeneration)
            throw ShareDayError.writeFailed
        }
        guard generation == runGeneration, !Task.isCancelled else {
            files.remove(url)
            throw CancellationError()
        }
        let written = ShareDayFile(url: url, owner: owner)
        writtenFile = written
        checked = (scope, categoryIDs)
        failureTarget = target
        do {
            try recheckBeforeHandOff()
        } catch {
            removeWrittenFile()
            throw error
        }
        status = .idle
        if noticeSheetVisible {
            fileAwaitingNoticeDismissal = written
        } else {
            show(written)
        }
    }

    private func show(_ pending: ShareDayFile) {
        do {
            try recheckBeforeHandOff()
            file = pending
        } catch {
            failAfterAbandon(error)
        }
    }

    private func failAfterAbandon(_ error: Error) {
        let target = failureTarget
        let owner = activeOwner
        abandon()
        guard let target else { return }
        activeOwner = owner
        fail((error as? ShareDayError) ?? .buildFailed, target: target)
    }

    private func ensureCurrent(_ runGeneration: UInt64) throws {
        guard generation == runGeneration, !Task.isCancelled else { throw CancellationError() }
    }

    private func recheckBeforeHandOff() throws {
        guard let checked,
              enabledCategoryIds() == checked.categoryIDs,
              hasNotice(checked.scope) else {
            throw ShareDayError.categoriesChanged
        }
        guard isProtectedDataAvailable() else { throw ShareDayError.deviceLocked }
    }

    private func removeWrittenFile() {
        guard let written = writtenFile else { return }
        writtenFile = nil
        files.remove(written.url)
    }

    private func fail(_ error: ShareDayError, target: ShareDayTarget) {
        status = .failed(target, error.errorDescription ?? "Nothing was shared.")
    }
}

extension ShareDayModel {
    static func make(
        container: AppContainer,
        builder: (@MainActor (AppContainer) -> ShareDayBuilder)? = nil,
        files: ShareTemporaryFiles = ShareTemporaryFiles(),
        copy: @escaping @MainActor (String) -> Void = { ShareDayPasteboard.copy($0) }
    ) -> ShareDayModel {
        let model = ShareDayModel(
            enabledCategoryIds: { [weak container] in container?.preferences.enabledCategoryIds ?? [] },
            hasNotice: { [weak container] in container?.consentStore.hasCurrentShareDayConsent(for: $0) ?? false },
            acceptNotice: { [weak container] in container?.consentStore.acceptShareDay($0) },
            build: { [weak container] target, categoryIDs in
                guard let container else { throw ShareDayError.buildFailed }
                let dayBuilder = builder?(container) ?? container.shareDayBuilder()
                return try await dayBuilder.build(target, enabledCategoryIds: categoryIDs)
            },
            isProtectedDataAvailable: { UIApplication.shared.isProtectedDataAvailable },
            files: files,
            copy: copy
        )
        container.consentStore.bindShareDayInvalidation { [weak model] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { model?.abandon() }
            } else {
                Task { @MainActor in model?.abandon() }
            }
        }
        return model
    }
}
