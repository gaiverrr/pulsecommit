import Foundation
import HealthCore
import Observation
import UIKit
import UniformTypeIdentifiers

enum ShareDayAction: String, CaseIterable, Identifiable, Sendable {
    case zip
    case summaryFile
    case copyMarkdown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zip: return "Share ZIP"
        case .summaryFile: return "Share summary.md"
        case .copyMarkdown: return "Copy as Markdown"
        }
    }

    var systemImage: String {
        switch self {
        case .zip: return "doc.zipper"
        case .summaryFile: return "doc.text"
        case .copyMarkdown: return "doc.on.doc"
        }
    }
}

struct ShareDayPendingNotice: Identifiable, Equatable {
    let scope: ShareDayConsentScope
    let action: ShareDayAction
    let target: ShareDayTarget

    var id: String { scope.id }
}

struct ShareDayFile: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

enum ShareDayPresentation: Identifiable, Equatable {
    case notice(ShareDayPendingNotice)
    case file(ShareDayFile)

    var id: String {
        switch self {
        case .notice(let notice): return "notice:\(notice.id)"
        case .file(let file): return "file:\(file.id.uuidString)"
        }
    }
}

enum ShareDayPasteboard {
    static func options(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [
            .localOnly: true,
            .expirationDate: now.addingTimeInterval(ShareDayDisclosure.clipboardLifetime)
        ]
    }

    @MainActor static func copy(_ markdown: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: markdown]],
            options: options(now: Date())
        )
    }
}

@MainActor
@Observable
final class ShareDayModel {
    enum Status: Equatable {
        case idle
        case building(ShareDayTarget)
        case copied(ShareDayTarget)
        case failed(ShareDayTarget, String)
    }

    var status: Status = .idle
    var presentation: ShareDayPresentation?

    private let enabledCategoryIds: @MainActor () -> Set<String>
    private let hasNotice: @MainActor (ShareDayConsentScope) -> Bool
    private let acceptNotice: @MainActor (ShareDayConsentScope) -> Void
    private let build: @MainActor (ShareDayTarget, Set<String>) async throws -> ShareDayPayload
    private let isProtectedDataAvailable: @MainActor () -> Bool
    private let files: ShareTemporaryFiles
    private let copy: @MainActor (String) -> Void
    private var activeFile: ShareDayFile?

    init(
        enabledCategoryIds: @escaping @MainActor () -> Set<String>,
        hasNotice: @escaping @MainActor (ShareDayConsentScope) -> Bool,
        acceptNotice: @escaping @MainActor (ShareDayConsentScope) -> Void,
        build: @escaping @MainActor (ShareDayTarget, Set<String>) async throws -> ShareDayPayload,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { true },
        files: ShareTemporaryFiles = ShareTemporaryFiles(),
        copy: @escaping @MainActor (String) -> Void = { ShareDayPasteboard.copy($0) }
    ) {
        self.enabledCategoryIds = enabledCategoryIds
        self.hasNotice = hasNotice
        self.acceptNotice = acceptNotice
        self.build = build
        self.isProtectedDataAvailable = isProtectedDataAvailable
        self.files = files
        self.copy = copy
    }

    convenience init(container: AppContainer) {
        self.init(
            enabledCategoryIds: { container.preferences.enabledCategoryIds },
            hasNotice: { container.consentStore.hasCurrentShareDayConsent(for: $0) },
            acceptNotice: { container.consentStore.acceptShareDay($0) },
            build: { target, categoryIDs in
                try await container.shareDayBuilder().build(target, enabledCategoryIds: categoryIDs)
            },
            isProtectedDataAvailable: { UIApplication.shared.isProtectedDataAvailable }
        )
    }

    static func purgeLeftoverFiles() {
        ShareTemporaryFiles().purge()
    }

    var isBuilding: Bool {
        if case .building = status { return true }
        return false
    }

    func perform(_ action: ShareDayAction, for target: ShareDayTarget) async {
        guard !isBuilding, presentation == nil else { return }
        let categoryIDs = enabledCategoryIds()
        guard !categoryIDs.isEmpty else {
            fail(.noCategories, target: target)
            return
        }
        let scope = ShareDayConsentScope(enabledCategoryIds: categoryIDs)
        guard hasNotice(scope) else {
            status = .idle
            presentation = .notice(ShareDayPendingNotice(scope: scope, action: action, target: target))
            return
        }

        status = .building(target)
        do {
            let payload = try await build(target, categoryIDs)
            switch action {
            case .zip:
                let data = try await payload.zipData()
                try recheck(scope: scope, categoryIDs: categoryIDs)
                try present(data, named: payload.zipFilename)
            case .summaryFile:
                guard let data = payload.summaryMarkdownData else { throw ShareDayError.buildFailed }
                try recheck(scope: scope, categoryIDs: categoryIDs)
                try present(data, named: payload.summaryFilename)
            case .copyMarkdown:
                guard let data = payload.summaryMarkdownData else { throw ShareDayError.buildFailed }
                try recheck(scope: scope, categoryIDs: categoryIDs)
                copy(String(decoding: data, as: UTF8.self))
                status = .copied(target)
            }
        } catch let error as ShareDayError {
            fail(error, target: target)
        } catch {
            fail(.buildFailed, target: target)
        }
    }

    func allowNotice() async {
        guard case .notice(let notice) = presentation else { return }
        presentation = nil
        guard enabledCategoryIds() == Set(notice.scope.enabledCategoryIds) else {
            fail(.categoriesChanged, target: notice.target)
            return
        }
        acceptNotice(notice.scope)
        await perform(notice.action, for: notice.target)
    }

    func declineNotice() {
        guard case .notice = presentation else { return }
        presentation = nil
    }

    func finishFileShare() {
        if case .file = presentation { presentation = nil }
        guard let file = activeFile else { return }
        activeFile = nil
        files.remove(file.url)
    }

    func clearStatus(ifCopied target: ShareDayTarget) {
        if status == .copied(target) { status = .idle }
    }

    private func recheck(scope: ShareDayConsentScope, categoryIDs: Set<String>) throws {
        guard enabledCategoryIds() == categoryIDs, hasNotice(scope) else {
            throw ShareDayError.categoriesChanged
        }
        guard isProtectedDataAvailable() else { throw ShareDayError.deviceLocked }
    }

    private func present(_ data: Data, named filename: String) throws {
        let url: URL
        do {
            url = try files.write(data, named: filename)
        } catch {
            throw ShareDayError.writeFailed
        }
        let file = ShareDayFile(url: url)
        activeFile = file
        status = .idle
        presentation = .file(file)
    }

    private func fail(_ error: ShareDayError, target: ShareDayTarget) {
        status = .failed(target, error.errorDescription ?? "Nothing was shared.")
    }
}
