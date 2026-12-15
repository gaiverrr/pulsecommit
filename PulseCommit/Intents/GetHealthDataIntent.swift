import AppIntents
import Foundation
import UniformTypeIdentifiers

enum HealthDataDayOption: String, AppEnum {
    case today
    case yesterday
    case date

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Day")
    }

    static let caseDisplayRepresentations: [HealthDataDayOption: DisplayRepresentation] = [
        .today: "Today (in progress)",
        .yesterday: "Yesterday",
        .date: "Date"
    ]
}

enum HealthDataTextOutput: String, AppEnum {
    case summaryJSON
    case summaryMarkdown

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Output")
    }

    static let caseDisplayRepresentations: [HealthDataTextOutput: DisplayRepresentation] = [
        .summaryJSON: "Summary JSON",
        .summaryMarkdown: "Summary Markdown"
    ]

    var kind: ShortcutsOutputKind {
        switch self {
        case .summaryJSON: return .summaryJSON
        case .summaryMarkdown: return .summaryMarkdown
        }
    }
}

struct GetHealthDataIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Health Data"
    static let description = IntentDescription(
        "Returns one day of your selected Health categories as text for the next action. Pulse Commit sends nothing. Allow it first in Pulse Commit → Settings → Schedule via Shortcuts.",
        resultValueName: "Health Data"
    )

    static let openAppWhenRun: Bool = false

    @Parameter(title: "Day", default: .yesterday)
    var day: HealthDataDayOption

    @Parameter(title: "Date")
    var date: Date?

    @Parameter(title: "Output", default: .summaryJSON)
    var output: HealthDataTextOutput

    static var parameterSummary: some ParameterSummary {
        When(\.$day, .equalTo, HealthDataDayOption.date) {
            Summary("Get \(\.$output) for \(\.$day): \(\.$date)")
        } otherwise: {
            Summary("Get \(\.$output) for \(\.$day)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if day == .date, date == nil {
            throw $date.needsValueError("Which date?")
        }
        let target = try ShortcutsOutputRunner.target(day: day, date: date)
        guard case .text(let text) = try await ShortcutsOutputRunner.run(target, output: output.kind) else {
            throw ShortcutsOutputError.buildFailed
        }
        return .result(value: text)
    }
}

struct GetHealthDataZIPIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Health Data ZIP"
    static let description = IntentDescription(
        "Returns one day of your selected Health categories as a ZIP file for the next action. Pulse Commit sends nothing. Allow it first in Pulse Commit → Settings → Schedule via Shortcuts.",
        resultValueName: "Health Data ZIP"
    )

    static let openAppWhenRun: Bool = false

    @Parameter(title: "Day", default: .yesterday)
    var day: HealthDataDayOption

    @Parameter(title: "Date")
    var date: Date?

    static var parameterSummary: some ParameterSummary {
        When(\.$day, .equalTo, HealthDataDayOption.date) {
            Summary("Get ZIP for \(\.$day): \(\.$date)")
        } otherwise: {
            Summary("Get ZIP for \(\.$day)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        if day == .date, date == nil {
            throw $date.needsValueError("Which date?")
        }
        let target = try ShortcutsOutputRunner.target(day: day, date: date)
        guard case .file(let data, let filename) = try await ShortcutsOutputRunner.run(target, output: .zip) else {
            throw ShortcutsOutputError.buildFailed
        }
        return .result(value: IntentFile(data: data, filename: filename, type: .zip))
    }
}
