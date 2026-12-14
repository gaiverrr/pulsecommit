#if SPIKE_FILES_FOLDER
import CryptoKit
import Foundation

enum FolderSpikeLocation: String, CaseIterable, Codable, Sendable {
    case l1, l2, l3, l4, l5, l6

    var label: String { rawValue.uppercased() }

    var hint: String {
        switch self {
        case .l1: return "On My iPhone/<new folder>"
        case .l2: return "On My iPhone/Obsidian/<vault>/Health"
        case .l3: return "iCloud Drive/<new folder>"
        case .l4: return "iCloud Drive/Obsidian/<vault>/Health"
        case .l5: return "Third-party provider (Dropbox or Google Drive)"
        case .l6: return "Optional: Nextcloud or Working Copy"
        }
    }
}

enum FolderSpikeBookmarkVariant: String, CaseIterable, Codable, Sendable {
    case empty
    case minimal

    var creationOptions: URL.BookmarkCreationOptions {
        switch self {
        case .empty: return []
        case .minimal: return .minimalBookmark
        }
    }

    var label: String {
        switch self {
        case .empty: return "[]"
        case .minimal: return ".minimalBookmark"
        }
    }

    static func alternating(on date: Date, calendar: Calendar) -> FolderSpikeBookmarkVariant {
        let ordinal = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
        return ordinal.isMultiple(of: 2) ? .empty : .minimal
    }
}

enum FolderSpikeStrategy: String, CaseIterable, Codable, Sendable {
    case dayCoordinated
    case fileCoordinated
    case directorySwap

    var label: String {
        switch self {
        case .dayCoordinated: return "per-day"
        case .fileCoordinated: return "per-file"
        case .directorySwap: return "dir-swap"
        }
    }
}

struct FolderSpikeFolderFacts: Equatable, Sendable {
    var displayName: String
    var isUbiquitous: Bool
    var pathFingerprint: String

    static func read(_ url: URL) -> FolderSpikeFolderFacts {
        let values = try? url.resourceValues(forKeys: [.localizedNameKey, .isUbiquitousItemKey])
        return FolderSpikeFolderFacts(
            displayName: values?.localizedName ?? url.lastPathComponent,
            isUbiquitous: values?.isUbiquitousItem ?? false,
            pathFingerprint: fingerprint(of: url)
        )
    }

    static func fingerprint(of url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        return digest.prefix(4).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }
}
#endif
