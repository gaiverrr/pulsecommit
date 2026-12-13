#if SPIKE_FILES_FOLDER
import Foundation

protocol FolderSpikeBookmarking {
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) throws -> Data
    func resolve(_ data: Data) throws -> FolderSpikeResolution
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

struct FolderSpikeResolution {
    var url: URL
    var isStale: Bool
}

struct SystemFolderSpikeBookmarking: FolderSpikeBookmarking {
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) throws -> Data {
        try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve(_ data: Data) throws -> FolderSpikeResolution {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return FolderSpikeResolution(url: url, isStale: isStale)
    }

    func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

struct FolderSpikePick: Codable, Equatable, Sendable {
    var pickID: String
    var displayName: String
    var isUbiquitous: Bool
    var pathFingerprint: String
    var pickedAt: Date
}

struct FolderSpikeSaveOutcome {
    var pick: FolderSpikePick
    var bookmarkSizes: [FolderSpikeBookmarkVariant: Int]
    var failures: [FolderSpikeBookmarkVariant: Error]
}

enum FolderSpikeBookmarkStoreError: Error, Equatable {
    case noBookmark
    case noVariantCreated
}

final class FolderSpikeBookmarkStore {
    private let defaults: UserDefaults
    private let bookmarking: FolderSpikeBookmarking
    private static let prefix = "pulse_commit.spike.folder."

    init(defaults: UserDefaults = .standard, bookmarking: FolderSpikeBookmarking = SystemFolderSpikeBookmarking()) {
        self.defaults = defaults
        self.bookmarking = bookmarking
    }

    func save(
        url: URL,
        for location: FolderSpikeLocation,
        pickID: String = UUID().uuidString,
        now: Date = Date()
    ) throws -> FolderSpikeSaveOutcome {
        var created: [FolderSpikeBookmarkVariant: Data] = [:]
        var failures: [FolderSpikeBookmarkVariant: Error] = [:]
        for variant in FolderSpikeBookmarkVariant.allCases {
            do {
                created[variant] = try bookmarking.makeBookmark(for: url, options: variant.creationOptions)
            } catch {
                failures[variant] = error
            }
        }
        guard !created.isEmpty else { throw failures.values.first ?? FolderSpikeBookmarkStoreError.noVariantCreated }
        let facts = FolderSpikeFolderFacts.read(url)
        let pick = FolderSpikePick(
            pickID: pickID,
            displayName: facts.displayName,
            isUbiquitous: facts.isUbiquitous,
            pathFingerprint: facts.pathFingerprint,
            pickedAt: now
        )
        remove(location)
        for (variant, data) in created {
            defaults.set(data, forKey: bookmarkKey(location, variant))
        }
        defaults.set(try JSONEncoder().encode(pick), forKey: pickKey(location))
        return FolderSpikeSaveOutcome(pick: pick, bookmarkSizes: created.mapValues(\.count), failures: failures)
    }

    func pick(for location: FolderSpikeLocation) -> FolderSpikePick? {
        guard let data = defaults.data(forKey: pickKey(location)) else { return nil }
        return try? JSONDecoder().decode(FolderSpikePick.self, from: data)
    }

    var configuredLocations: [FolderSpikeLocation] {
        FolderSpikeLocation.allCases.filter { pick(for: $0) != nil }
    }

    func bookmarkData(for location: FolderSpikeLocation, variant: FolderSpikeBookmarkVariant) -> Data? {
        defaults.data(forKey: bookmarkKey(location, variant))
    }

    func resolve(_ location: FolderSpikeLocation, variant: FolderSpikeBookmarkVariant) throws -> FolderSpikeResolution {
        guard let data = bookmarkData(for: location, variant: variant) else {
            throw FolderSpikeBookmarkStoreError.noBookmark
        }
        return try bookmarking.resolve(data)
    }

    func refresh(_ location: FolderSpikeLocation, variant: FolderSpikeBookmarkVariant, from url: URL) throws {
        let data = try bookmarking.makeBookmark(for: url, options: variant.creationOptions)
        defaults.set(data, forKey: bookmarkKey(location, variant))
    }

    func startAccessing(_ url: URL) -> Bool {
        bookmarking.startAccessing(url)
    }

    func stopAccessing(_ url: URL) {
        bookmarking.stopAccessing(url)
    }

    func remove(_ location: FolderSpikeLocation) {
        for variant in FolderSpikeBookmarkVariant.allCases {
            defaults.removeObject(forKey: bookmarkKey(location, variant))
        }
        defaults.removeObject(forKey: pickKey(location))
    }

    func removeAll() {
        FolderSpikeLocation.allCases.forEach(remove)
    }

    private func bookmarkKey(_ location: FolderSpikeLocation, _ variant: FolderSpikeBookmarkVariant) -> String {
        "\(Self.prefix)\(location.rawValue).bookmark.\(variant.rawValue)"
    }

    private func pickKey(_ location: FolderSpikeLocation) -> String {
        "\(Self.prefix)\(location.rawValue).pick"
    }
}
#endif
