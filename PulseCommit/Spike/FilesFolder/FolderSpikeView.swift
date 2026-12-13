#if SPIKE_FILES_FOLDER
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FolderSpikeViewModel: ObservableObject {
    @Published private(set) var picks: [FolderSpikeLocation: FolderSpikePick] = [:]
    @Published private(set) var isRunning = false
    @Published private(set) var lastSummary: String?
    @Published var variant: FolderSpikeBookmarkVariant = .empty
    @Published var strategy: FolderSpikeStrategy = .dayCoordinated
    @Published var days: Int = 1

    private let store: FolderSpikeBookmarkStore
    private let log: FolderSpikeLogStore

    init(store: FolderSpikeBookmarkStore = FolderSpikeBookmarkStore(), log: FolderSpikeLogStore = .shared) {
        self.store = store
        self.log = log
        reload()
    }

    func reload() {
        var loaded: [FolderSpikeLocation: FolderSpikePick] = [:]
        for location in FolderSpikeLocation.allCases {
            loaded[location] = store.pick(for: location)
        }
        picks = loaded
    }

    func handlePick(_ result: Result<URL, Error>, for location: FolderSpikeLocation) {
        let recorder = FolderSpikePickRecorder(store: store, log: log)
        switch result {
        case .success(let url):
            recorder.recordPick(url: url, for: location)
        case .failure(let error):
            recorder.recordPickFailure(error, for: location)
        }
        reload()
    }

    func drop(_ location: FolderSpikeLocation) {
        FolderSpikePickRecorder(store: store, log: log).drop(location)
        reload()
    }

    func write(_ locations: [FolderSpikeLocation]) async {
        guard !isRunning else { return }
        isRunning = true
        let request = FolderSpikeRunRequest(
            trigger: .foreground,
            locations: locations,
            variant: variant,
            strategy: strategy,
            days: days
        )
        let summary = await FolderSpikeRunner(store: store, log: log).run(request)
        lastSummary = summary.text
        isRunning = false
    }
}

struct FolderSpikeView: View {
    @StateObject private var model: FolderSpikeViewModel
    @State private var pickingLocation: FolderSpikeLocation?
    @State private var showPicker = false
    private let log: FolderSpikeLogStore

    init(store: FolderSpikeBookmarkStore = FolderSpikeBookmarkStore(), log: FolderSpikeLogStore = .shared) {
        _model = StateObject(wrappedValue: FolderSpikeViewModel(store: store, log: log))
        self.log = log
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                intro
                locations
                run
                logLink
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Files folder spike")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            if let location = pickingLocation {
                model.handlePick(result, for: location)
            }
            pickingLocation = nil
        }
    }

    private var intro: some View {
        PCCodeBlock(
            content: "> spike build, issue #64\n> writes synthetic files only\n> reads no Health data, sends nothing",
            foreground: Theme.muted
        )
    }

    private var locations: some View {
        VStack(alignment: .leading, spacing: 8) {
            PCSectionHeader(title: "FOLDERS", hint: "\(model.picks.count)/\(FolderSpikeLocation.allCases.count)")
            PCCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(FolderSpikeLocation.allCases, id: \.self) { location in
                        locationRow(location)
                        if location != FolderSpikeLocation.allCases.last {
                            Divider().background(Theme.divider)
                        }
                    }
                }
            }
        }
    }

    private func locationRow(_ location: FolderSpikeLocation) -> some View {
        let pick = model.picks[location]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(location.label)
                    .font(.pcMonoDetail)
                    .foregroundStyle(Theme.accent)
                Text(location.hint)
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
            }
            Text(pick.map { "\($0.displayName)\($0.isUbiquitous ? " · iCloud" : "")" } ?? "Not chosen")
                .font(.pcMonoDetail)
                .foregroundStyle(pick == nil ? Theme.faint : Theme.text)
            HStack(spacing: 16) {
                Button(pick == nil ? "Choose folder" : "Choose again") {
                    pickingLocation = location
                    showPicker = true
                }
                .font(.pcBodySemibold)
                .foregroundStyle(Theme.accent)
                if pick != nil {
                    Button("Write now") {
                        Task { await model.write([location]) }
                    }
                    .font(.pcBodySemibold)
                    .foregroundStyle(Theme.accent)
                    .disabled(model.isRunning)
                    Button("Drop") {
                        model.drop(location)
                    }
                    .font(.pcBodySemibold)
                    .foregroundStyle(Theme.error)
                }
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
    }

    private var run: some View {
        VStack(alignment: .leading, spacing: 8) {
            PCSectionHeader(title: "FOREGROUND WRITE")
            PCCard {
                VStack(alignment: .leading, spacing: 12) {
                    optionRow("Bookmark") {
                        Picker("Bookmark", selection: $model.variant) {
                            ForEach(FolderSpikeBookmarkVariant.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    optionRow("Strategy") {
                        Picker("Strategy", selection: $model.strategy) {
                            ForEach(FolderSpikeStrategy.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    optionRow("Days") {
                        Picker("Days", selection: $model.days) {
                            Text("1").tag(1)
                            Text("30").tag(30)
                        }
                    }
                    Button(model.isRunning ? "Writing…" : "Write to all chosen folders") {
                        Task { await model.write(FolderSpikeLocation.allCases) }
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .disabled(model.isRunning || model.picks.isEmpty)
                    if let summary = model.lastSummary {
                        PCCodeBlock(content: summary)
                    }
                }
            }
        }
    }

    private func optionRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title)
                .font(.pcBody)
                .foregroundStyle(Theme.text)
            Spacer()
            control()
                .pickerStyle(.menu)
                .tint(Theme.accent)
        }
    }

    private var logLink: some View {
        PCCard(padding: 0) {
            NavigationLink {
                FolderSpikeLogView(log: log)
            } label: {
                HStack {
                    Text("Spike log")
                        .font(.pcBodyLarge)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct FolderSpikeLogView: View {
    private let log: FolderSpikeLogStore
    @State private var lines: [String] = []
    @State private var shareURL: URL?
    @State private var copied = false
    @State private var confirmClear = false

    static let visibleLineLimit = 400

    init(log: FolderSpikeLogStore = .shared) {
        self.log = log
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PCSectionHeader(title: "LOG", hint: "\(lines.count) LINES")
                HStack(spacing: 16) {
                    Button(copied ? "Copied" : "Copy all") {
                        UIPasteboard.general.string = lines.joined(separator: "\n")
                        copied = true
                    }
                    if let shareURL {
                        ShareLink("Share file", item: shareURL)
                    }
                    Button("Refresh") { reload() }
                    Spacer()
                    Button("Clear") { confirmClear = true }
                        .foregroundStyle(Theme.error)
                }
                .font(.pcBodySemibold)
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
                if lines.isEmpty {
                    PCCodeBlock(content: "> no entries yet", foreground: Theme.dim)
                } else {
                    if lines.count > Self.visibleLineLimit {
                        Text("Showing the last \(Self.visibleLineLimit) lines. Copy and Share include all \(lines.count).")
                            .font(.pcCaption)
                            .foregroundStyle(Theme.muted)
                    }
                    PCCodeBlock(content: lines.suffix(Self.visibleLineLimit).joined(separator: "\n\n"))
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Spike log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .confirmationDialog("Delete every spike log entry?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear log", role: .destructive) {
                log.clear()
                reload()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func reload() {
        lines = log.entries().map(\.line)
        shareURL = lines.isEmpty ? nil : try? log.exportTextFile()
        copied = false
    }
}
#endif
