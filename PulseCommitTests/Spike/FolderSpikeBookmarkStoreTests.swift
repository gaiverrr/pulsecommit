#if SPIKE_FILES_FOLDER
import XCTest
@testable import PulseCommit

final class FolderSpikeBookmarkStoreTests: FolderSpikeTestCase {
    func test_variants_mapToTheSpecCreationOptions() {
        XCTAssertEqual(FolderSpikeBookmarkVariant.empty.creationOptions, [])
        XCTAssertEqual(FolderSpikeBookmarkVariant.minimal.creationOptions, .minimalBookmark)
        XCTAssertEqual(FolderSpikeBookmarkVariant.allCases.map(\.label), ["[]", ".minimalBookmark"])
    }

    func test_alternating_switchesVariantOnConsecutiveDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 21)))
        let second = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        let third = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: first))
        let a = FolderSpikeBookmarkVariant.alternating(on: first, calendar: calendar)
        let b = FolderSpikeBookmarkVariant.alternating(on: second, calendar: calendar)
        let c = FolderSpikeBookmarkVariant.alternating(on: third, calendar: calendar)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, c)
    }

    func test_save_createsBothSystemVariants_andEachResolvesToTheFolder() throws {
        let folder = try makeFolder()
        let store = FolderSpikeBookmarkStore(defaults: defaults)

        let outcome = try store.save(url: folder, for: .l1)

        XCTAssertTrue(outcome.failures.isEmpty)
        XCTAssertEqual(Set(outcome.bookmarkSizes.keys), Set(FolderSpikeBookmarkVariant.allCases))
        for variant in FolderSpikeBookmarkVariant.allCases {
            let resolution = try store.resolve(.l1, variant: variant)
            XCTAssertEqual(
                resolution.url.resolvingSymlinksInPath().path,
                folder.resolvingSymlinksInPath().path,
                variant.label
            )
        }
    }

    func test_save_recordsPickFacts() throws {
        let folder = try makeFolder("Health")
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let outcome = try store.save(url: folder, for: .l2, pickID: "pick-1", now: now)

        let pick = try XCTUnwrap(store.pick(for: .l2))
        XCTAssertEqual(pick, outcome.pick)
        XCTAssertEqual(pick.pickID, "pick-1")
        XCTAssertEqual(pick.displayName, "Health")
        XCTAssertFalse(pick.isUbiquitous)
        XCTAssertEqual(pick.pathFingerprint, FolderSpikeFolderFacts.fingerprint(of: folder))
        XCTAssertEqual(pick.pickedAt, now)
    }

    func test_fingerprint_isShortHex_andNeverThePath() throws {
        let folder = try makeFolder("Private Vault")
        let fingerprint = FolderSpikeFolderFacts.fingerprint(of: folder)
        XCTAssertEqual(fingerprint.count, 8)
        XCTAssertTrue(fingerprint.allSatisfy(\.isHexDigit))
        XCTAssertNotEqual(fingerprint, FolderSpikeFolderFacts.fingerprint(of: root))
    }

    func test_locations_areStoredIndependently() throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        let first = try makeFolder("A")
        let second = try makeFolder("B")

        _ = try store.save(url: first, for: .l1)
        _ = try store.save(url: second, for: .l3)

        XCTAssertEqual(store.configuredLocations, [.l1, .l3])
        XCTAssertEqual(try store.resolve(.l1, variant: .empty).url.lastPathComponent, "A")
        XCTAssertEqual(try store.resolve(.l3, variant: .minimal).url.lastPathComponent, "B")
        XCTAssertNotEqual(
            store.bookmarkData(for: .l1, variant: .empty),
            store.bookmarkData(for: .l1, variant: .minimal)
        )
    }

    func test_pickingAgain_createsANewPickID() throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        let folder = try makeFolder()

        let first = try store.save(url: folder, for: .l1).pick
        let second = try store.save(url: folder, for: .l1).pick

        XCTAssertNotEqual(first.pickID, second.pickID)
    }

    func test_refresh_replacesOneVariant_andKeepsThePickID() throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        let folder = try makeFolder()
        let pick = try store.save(url: folder, for: .l1).pick
        let emptyBefore = store.bookmarkData(for: .l1, variant: .empty)
        let minimalBefore = store.bookmarkData(for: .l1, variant: .minimal)

        try store.refresh(.l1, variant: .minimal, from: folder)

        XCTAssertEqual(store.bookmarkData(for: .l1, variant: .empty), emptyBefore)
        XCTAssertNotEqual(store.bookmarkData(for: .l1, variant: .minimal), minimalBefore)
        XCTAssertEqual(store.pick(for: .l1)?.pickID, pick.pickID)
    }

    func test_resolve_passesTheStaleFlagThrough() throws {
        let bookmarking = FolderSpikeFakeBookmarking()
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: bookmarking)
        _ = try store.save(url: try makeFolder(), for: .l1)

        XCTAssertFalse(try store.resolve(.l1, variant: .empty).isStale)
        bookmarking.staleOnResolve = true
        XCTAssertTrue(try store.resolve(.l1, variant: .empty).isStale)
    }

    func test_save_keepsTheVariantThatWorked_andReportsTheOther() throws {
        let bookmarking = FolderSpikeFakeBookmarking()
        bookmarking.failingOptions = [.minimalBookmark]
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: bookmarking)

        let outcome = try store.save(url: try makeFolder(), for: .l1)

        XCTAssertEqual(Array(outcome.failures.keys), [.minimal])
        XCTAssertNotNil(store.bookmarkData(for: .l1, variant: .empty))
        XCTAssertNil(store.bookmarkData(for: .l1, variant: .minimal))
        XCTAssertThrowsError(try store.resolve(.l1, variant: .minimal)) { error in
            XCTAssertEqual(error as? FolderSpikeBookmarkStoreError, .noBookmark)
        }
    }

    func test_save_throws_andKeepsThePreviousPick_whenNoVariantCanBeCreated() throws {
        let bookmarking = FolderSpikeFakeBookmarking()
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: bookmarking)
        let previous = try store.save(url: try makeFolder("Old"), for: .l1).pick
        bookmarking.failingOptions = [[], .minimalBookmark]

        XCTAssertThrowsError(try store.save(url: try makeFolder("New"), for: .l1))
        XCTAssertEqual(store.pick(for: .l1), previous)
    }

    func test_remove_dropsBookmarksAndPick_forThatLocationOnly() throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        _ = try store.save(url: try makeFolder("A"), for: .l1)
        _ = try store.save(url: try makeFolder("B"), for: .l2)

        store.remove(.l1)

        XCTAssertNil(store.pick(for: .l1))
        XCTAssertNil(store.bookmarkData(for: .l1, variant: .empty))
        XCTAssertNil(store.bookmarkData(for: .l1, variant: .minimal))
        XCTAssertNotNil(store.pick(for: .l2))
        store.removeAll()
        XCTAssertTrue(store.configuredLocations.isEmpty)
    }

    func test_store_persistsAcrossInstances() throws {
        let folder = try makeFolder()
        _ = try FolderSpikeBookmarkStore(defaults: defaults).save(url: folder, for: .l4)

        let reopened = FolderSpikeBookmarkStore(defaults: defaults)

        XCTAssertEqual(reopened.pick(for: .l4)?.displayName, "Picked")
        XCTAssertNoThrow(try reopened.resolve(.l4, variant: .minimal))
    }
}
#endif
