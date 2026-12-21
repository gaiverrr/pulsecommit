import SwiftUI
import UIKit

struct ShareDayRow: Identifiable, Equatable {
    let label: String
    let target: ShareDayTarget
    var detail: String? = nil
    var monospaced: Bool = false

    var id: String { label }
}

struct ShareDaySection: View {
    let model: ShareDayModel
    let title: String
    let hint: String
    var caption: String? = nil
    let rows: [ShareDayRow]

    @State private var owner = UUID()
    @State private var showsAllRows = false
    @State private var presentedFileID: UUID?

    static let formatsHint = "zip · summary.md · clipboard"
    static let collapsedRowLimit = 7
    static let cancelAnnouncement = "Sharing cancelled. Nothing was shared."

    static func visibleRows(_ rows: [ShareDayRow], showsAll: Bool) -> [ShareDayRow] {
        guard !showsAll, rows.count > collapsedRowLimit else { return rows }
        return Array(rows.suffix(collapsedRowLimit))
    }

    static func showAllLabel(for rows: [ShareDayRow], showsAll: Bool) -> String? {
        guard !showsAll, rows.count > collapsedRowLimit else { return nil }
        return "Show \(rows.count - collapsedRowLimit) earlier days"
    }

    static func controlColor(isBusy: Bool) -> Color {
        isBusy ? Theme.faint : Theme.accent
    }

    private var visibleRows: [ShareDayRow] {
        Self.visibleRows(rows, showsAll: showsAllRows)
    }

    private var ownsModel: Bool { model.owns(owner) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PCSectionHeader(title: title, hint: hint)
            if let caption {
                Text(caption)
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(Self.formatsHint)
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.dim)
            PCCard {
                VStack(alignment: .leading, spacing: 12) {
                    if let label = Self.showAllLabel(for: rows, showsAll: showsAllRows) {
                        Button(label) { showsAllRows = true }
                            .font(.pcCaptionMono)
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("shareDay.showAll")
                        Divider().overlay(Theme.divider)
                    }
                    ForEach(visibleRows) { row in
                        rowView(row)
                        if row.id != visibleRows.last?.id {
                            Divider().overlay(Theme.divider)
                        }
                    }
                }
            }
        }
        .onAppear { model.sectionDidAppear(owner: owner) }
        .onDisappear { model.abandon(ifOwnedBy: owner) }
        .onChange(of: model.status) { _, status in
            guard ownsModel, let text = status.announcement(label: label(for:)) else { return }
            AccessibilityNotification.Announcement(text).post()
        }
        .sheet(
            item: Binding(
                get: { model.notice.flatMap { $0.owner == owner ? $0 : nil } },
                set: { newValue in
                    if newValue == nil, let id = model.notice?.id { model.declineNotice(id: id) }
                }
            ),
            onDismiss: { model.noticeSheetDidDismiss() }
        ) { notice in
            ShareDayConsentSheet(
                scope: notice.scope,
                onAllow: { model.allowNotice() },
                onDecline: { model.declineNotice(id: notice.id) }
            )
        }
        .sheet(
            item: Binding(
                get: { model.file.flatMap { $0.owner == owner ? $0 : nil } },
                set: { newValue in
                    if newValue == nil, let id = model.file?.id { model.finishFileShare(id: id) }
                }
            ),
            onDismiss: {
                if let id = presentedFileID { model.finishFileShare(id: id) }
                presentedFileID = nil
            }
        ) { file in
            ActivityShareSheet(url: file.url) { model.finishFileShare(id: file.id) }
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
                .onAppear {
                    presentedFileID = file.id
                    model.fileSheetDidAppear(id: file.id)
                }
        }
    }

    private func label(for target: ShareDayTarget) -> String {
        rows.first { $0.target == target }?.label ?? "this day"
    }

    private func isBuilding(_ row: ShareDayRow) -> Bool {
        ownsModel && model.status == .building(row.target)
    }

    private func rowView(_ row: ShareDayRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.label)
                        .font(row.monospaced ? .pcMonoDetail : .pcBody)
                        .foregroundStyle(Theme.text)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.pcCaptionMono)
                            .foregroundStyle(Theme.dim)
                    }
                }
                Spacer()
                if isBuilding(row) {
                    cancelButton(for: row)
                } else {
                    menu(for: row)
                }
            }
            if ownsModel {
                statusLine(for: row)
            }
        }
    }

    private func cancelButton(for row: ShareDayRow) -> some View {
        Button("Cancel") {
            model.abandon()
            AccessibilityNotification.Announcement(Self.cancelAnnouncement).post()
        }
            .font(.pcCaptionMono)
            .foregroundStyle(Theme.accent)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel sharing \(row.label)")
            .accessibilityIdentifier("shareDay.cancel")
    }

    private func menu(for row: ShareDayRow) -> some View {
        Menu {
            ForEach(ShareDayAction.allCases) { action in
                Button {
                    model.start(action, for: row.target, owner: owner)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .font(.pcCaptionMono)
                .foregroundStyle(Self.controlColor(isBusy: model.isBusy))
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .disabled(model.isBusy)
        .accessibilityLabel("Share \(row.label)")
        .accessibilityIdentifier("shareDay.menu")
    }

    @ViewBuilder
    private func statusLine(for row: ShareDayRow) -> some View {
        switch model.status {
        case .building(let target) where target == row.target:
            HStack(spacing: 8) {
                PCStatusDot(color: Theme.accent, pulsing: true)
                Text("> reading Health for \(row.label)…")
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.muted)
            }
        case .copied(let target) where target == row.target:
            Text("> copied · clipboard clears in 10 min")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.success)
                .task {
                    do {
                        try await Task.sleep(for: .seconds(2.5))
                        model.clearStatus(ifCopied: row.target)
                    } catch {}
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
