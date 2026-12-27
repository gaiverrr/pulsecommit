import Foundation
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
    let owner: UUID

    var id: String { "\(owner.uuidString):\(scope.id)" }
}

struct ShareDayFile: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let owner: UUID
}

enum ShareDayStatus: Equatable {
    case idle
    case building(ShareDayTarget)
    case copied(ShareDayTarget)
    case failed(ShareDayTarget, String)

    func announcement(label: (ShareDayTarget) -> String) -> String? {
        switch self {
        case .idle:
            return nil
        case .building(let target):
            return "Reading Health for \(label(target))."
        case .copied:
            return "Copied. Clipboard clears in 10 minutes."
        case .failed(_, let message):
            return message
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

    @MainActor static func copy(_ markdown: String, to pasteboard: UIPasteboard = .general, now: Date = Date()) {
        pasteboard.setItems(
            [[UTType.utf8PlainText.identifier: markdown]],
            options: options(now: now)
        )
    }
}
