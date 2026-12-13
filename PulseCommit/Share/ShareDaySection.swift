import SwiftUI
import UIKit

struct ShareDayRow: Identifiable, Equatable {
    let label: String
    let target: ShareDayTarget
    var monospaced: Bool = false

    var id: String { label }
}

struct ShareDaySection: View {
    @Bindable var model: ShareDayModel
    let title: String
    let hint: String
    let rows: [ShareDayRow]

    static let formatsHint = "zip · summary.md · clipboard"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PCSectionHeader(title: title, hint: hint)
            PCCard {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        rowView(row)
                        if index < rows.count - 1 {
                            Divider().overlay(Theme.divider)
                        }
                    }
                }
            }
        }
        .sheet(item: Binding(
            get: { model.presentation },
            set: { newValue in
                guard newValue == nil else { return }
                switch model.presentation {
                case .notice: model.declineNotice()
                case .file: model.finishFileShare()
                case nil: break
                }
            }
        )) { presentation in
            switch presentation {
            case .notice(let notice):
                ShareDayConsentSheet(
                    scope: notice.scope,
                    onAllow: { Task { await model.allowNotice() } },
                    onDecline: { model.declineNotice() }
                )
                .presentationDetents([.large])
            case .file(let file):
                ActivityShareSheet(url: file.url) { model.finishFileShare() }
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
        }
    }

    private func rowView(_ row: ShareDayRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.label)
                        .font(row.monospaced ? .pcMonoDetail : .pcBody)
                        .foregroundStyle(Theme.text)
                    Text(Self.formatsHint)
                        .font(.pcCaptionMono)
                        .foregroundStyle(Theme.dim)
                }
                Spacer()
                menu(for: row)
            }
            statusLine(for: row)
        }
    }

    private func menu(for row: ShareDayRow) -> some View {
        Menu {
            ForEach(ShareDayAction.allCases) { action in
                Button {
                    Task { await model.perform(action, for: row.target) }
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11))
                Text("Share")
                    .font(.pcCaptionMono)
            }
            .foregroundStyle(Theme.accent)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .disabled(model.isBuilding)
        .accessibilityLabel("Share \(row.label)")
        .accessibilityIdentifier("shareDay.menu")
    }

    @ViewBuilder
    private func statusLine(for row: ShareDayRow) -> some View {
        switch model.status {
        case .building(let target) where target == row.target:
            Text("> reading Health for \(row.label)…")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.muted)
        case .copied(let target) where target == row.target:
            Text("> copied · clipboard clears in 10 min")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.success)
                .task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    model.clearStatus(ifCopied: row.target)
                }
        case .failed(let target, let message) where target == row.target:
            Text(message)
                .font(.pcCaption)
                .foregroundStyle(Theme.error)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("shareDay.error")
        default:
            EmptyView()
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { activityType, completed, _, _ in
            if completed || activityType == nil { onComplete() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
