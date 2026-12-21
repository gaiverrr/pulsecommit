import SwiftUI

struct HistoryRowView: View {
    let model: HistoryRowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            topRow
            summaryText
                .font(.pcBody)
                .foregroundStyle(model.outcome == .failed ? Theme.error : Theme.text)
                .lineLimit(2)
            sinkRow
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryText: Text {
        guard let day = model.summaryDay, let range = model.summary.range(of: day) else {
            return Text(model.summary)
        }
        return Text(model.summary[..<range.lowerBound])
            + Text(day).font(.pcMonoDetail)
            + Text(model.summary[range.upperBound...])
    }

    private var topRow: some View {
        HStack(spacing: 8) {
            PCStatusDot(color: model.outcome == .success ? Theme.success : Theme.error)
            if let hash = model.shortHash {
                Text(hash)
                    .font(.pcMonoDetail)
                    .foregroundStyle(Theme.text)
            }
            Text(model.dateLabel)
                .font(.pcMonoDetail)
                .foregroundStyle(Theme.dim)
            Spacer()
            Text(model.relativeTime)
                .font(.pcMonoDetail)
                .foregroundStyle(Theme.dim)
        }
    }

    private var sinkRow: some View {
        Group {
            if model.sinkBadges.count > 1 {
                ViewThatFits(in: .horizontal) {
                    badgeLine(model.sinkBadges)
                    VStack(alignment: .leading, spacing: 6) {
                        badgeLine(Array(model.sinkBadges.dropLast()))
                        badgeLine(Array(model.sinkBadges.suffix(1)))
                    }
                }
            } else {
                badgeLine(model.sinkBadges)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badgeLine(_ badges: [HistoryRowModel.SinkBadge]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                HStack(spacing: 6) {
                    sinkIcon(for: badge)
                    PCPill(
                        text: badge.label,
                        monospaced: true,
                        foreground: badge.ok ? Theme.success : Theme.error,
                        background: Theme.elevated
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }
        }
    }

    @ViewBuilder
    private func sinkIcon(for badge: HistoryRowModel.SinkBadge) -> some View {
        let tint = badge.ok ? Theme.success : Theme.error
        switch (badge.kind ?? badge.label).lowercased() {
        case "github":
            Image("github")
                .resizable()
                .renderingMode(.template)
                .frame(width: 14, height: 14)
                .foregroundStyle(tint)
        case "telegram":
            Image(systemName: "paperplane.fill")
                .font(.system(size: 12))
                .foregroundStyle(tint)
        case "webhook":
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 12))
                .foregroundStyle(tint)
        case "shortcuts":
            Image(systemName: "square.2.layers.3d")
                .font(.system(size: 12))
                .foregroundStyle(tint)
        default:
            EmptyView()
        }
    }
}
