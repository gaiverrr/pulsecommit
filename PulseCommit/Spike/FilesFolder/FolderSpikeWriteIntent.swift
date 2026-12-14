#if SPIKE_FILES_FOLDER
import AppIntents
import Foundation

enum FolderSpikeLocationOption: String, AppEnum {
    case all, l1, l2, l3, l4, l5, l6

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Spike Location"
    static let caseDisplayRepresentations: [FolderSpikeLocationOption: DisplayRepresentation] = [
        .all: "All chosen folders",
        .l1: "L1",
        .l2: "L2",
        .l3: "L3",
        .l4: "L4",
        .l5: "L5",
        .l6: "L6",
    ]

    var locations: [FolderSpikeLocation] {
        switch self {
        case .all: return FolderSpikeLocation.allCases
        case .l1: return [.l1]
        case .l2: return [.l2]
        case .l3: return [.l3]
        case .l4: return [.l4]
        case .l5: return [.l5]
        case .l6: return [.l6]
        }
    }
}

enum FolderSpikeBookmarkOption: String, AppEnum {
    case alternateDaily, empty, minimal

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Spike Bookmark"
    static let caseDisplayRepresentations: [FolderSpikeBookmarkOption: DisplayRepresentation] = [
        .alternateDaily: "Alternate by day",
        .empty: "Empty options []",
        .minimal: "minimalBookmark",
    ]

    func variant(on date: Date, calendar: Calendar) -> FolderSpikeBookmarkVariant {
        switch self {
        case .alternateDaily: return .alternating(on: date, calendar: calendar)
        case .empty: return .empty
        case .minimal: return .minimal
        }
    }
}

enum FolderSpikeStrategyOption: String, AppEnum {
    case dayCoordinated, fileCoordinated, directorySwap

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Spike Strategy"
    static let caseDisplayRepresentations: [FolderSpikeStrategyOption: DisplayRepresentation] = [
        .dayCoordinated: "One coordination per day",
        .fileCoordinated: "One coordination per file",
        .directorySwap: "Directory swap",
    ]

    var strategy: FolderSpikeStrategy {
        switch self {
        case .dayCoordinated: return .dayCoordinated
        case .fileCoordinated: return .fileCoordinated
        case .directorySwap: return .directorySwap
        }
    }
}

enum FolderSpikeIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noFolderChosen
    case nothingWritten(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noFolderChosen:
            return "No spike folder chosen. Open Pulse Commit, Settings, Files folder spike, and choose one."
        case .nothingWritten(let summary):
            return "Folder spike wrote nothing: \(summary)"
        }
    }
}

struct FolderSpikeWriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Folder Spike Write"
    static let description = IntentDescription(
        "Writes synthetic test files into the folders chosen on the spike screen and logs each step. Reads no Health data."
    )

    static let openAppWhenRun: Bool = false

    @Parameter(title: "Location", default: .all)
    var location: FolderSpikeLocationOption

    @Parameter(title: "Bookmark", default: .alternateDaily)
    var bookmark: FolderSpikeBookmarkOption

    @Parameter(title: "Strategy", default: .dayCoordinated)
    var strategy: FolderSpikeStrategyOption

    @Parameter(title: "Days", default: 1, inclusiveRange: (1, 60))
    var days: Int

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let request = FolderSpikeRunRequest(
            trigger: .intent,
            locations: location.locations,
            variant: bookmark.variant(on: Date(), calendar: .current),
            strategy: strategy.strategy,
            days: days
        )
        let summary = await FolderSpikeRunner().run(request)
        if summary.results.isEmpty { throw FolderSpikeIntentError.noFolderChosen }
        if !summary.anySucceeded { throw FolderSpikeIntentError.nothingWritten(summary.text) }
        return .result(value: summary.text)
    }
}
#endif
