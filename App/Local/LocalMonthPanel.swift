import SwiftUI

/// The calm white card under the Local ribbon for the selected month: serif month name, heart
/// count, looked-at & deletion stats, progress track, and the one primary culling verb.
struct LocalMonthPanel: View {
    let month: MonthKey
    let summary: LocalMonthSummary?
    var showsGrid = true

    /// Straight into culling: where the month was left, or from its first photo.
    var onCull: (MonthStart) -> Void
    var onGrid: () -> Void
    var onMarkDone: () -> Void
    var onReopen: () -> Void
    var onRefresh: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("local.hasFlaggedDeletion") private var hasFlaggedDeletion = false
    @State private var confirmingMarkDone = false

    private var large: Bool { dynamicTypeSize.isAccessibilitySize }
    private var total: Int { summary?.photoCount ?? 0 }
    private var reviewed: Int { summary?.reviewedCount ?? 0 }
    private var left: Int { summary?.unreviewedCount ?? 0 }
    private var hearts: Int { summary?.favouriteCount ?? 0 }
    private var flagged: Int { summary?.flaggedForDeletionCount ?? 0 }
    private var pendingHearts: Int { summary?.pendingFavoriteCount ?? 0 }
    private var isDone: Bool { summary?.isDone ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                    Spacer(minLength: 4)
                    heartsView
                    moreMenu
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        heartsView
                        Spacer(minLength: 4)
                        moreMenu
                    }
                }
            }

            statsSection
                .padding(.top, 10)

            if total > 0, (reviewed > 0 || hearts > 0) {
                progressTrack
                    .padding(.top, 12)
            }

            buttonRow {
                Button(primaryTitle) {
                    onCull(left == 0 && reviewed > 0 ? .fromBeginning : .continuing)
                }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(total == 0)
                    .accessibilityIdentifier("local.primary")

                if showsGrid {
                    Button("Grid", action: onGrid)
                        .buttonStyle(SecondaryButtonStyle(fills: large))
                        .disabled(total == 0)
                        .accessibilityIdentifier("local.grid")
                }
            }
            .padding(.top, 16)

            if reviewed > 0, left > 0 {
                Button("Start from the beginning") { onCull(.fromBeginning) }
                    .buttonStyle(.plain)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.violetInk)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .padding(.top, 6)
                    .accessibilityIdentifier("local.fromStart")
            }

            if let note = footerNote {
                Text(note)
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 10)
            }
        }
        .panel()
        .confirmationDialog(
            "Mark \(MonthText.long(month)) as done?",
            isPresented: $confirmingMarkDone,
            titleVisibility: .visible
        ) {
            Button("Mark as done", action: onMarkDone)
                .accessibilityIdentifier("local.markDone.confirm")
        } message: {
            Text("Unreviewed photos in this month count as passed. Your favourites in Apple Photos stay unchanged. Reopen it from this menu any time.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("local.panel")
    }

    private var title: some View {
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(MonthText.name(month))
                .scaledFont(32, design: .serif)
                .foregroundStyle(Theme.ink)
            Text(String(month.year))
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("local.panel.title")
    }

    @ViewBuilder
    private var heartsView: some View {
        if hearts > 0 {
            let detail = reviewed == 0 ? "in Photos" : (hearts == 1 ? "heart" : "hearts")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "heart.fill")
                    .scaledFont(15, weight: .semibold)
                Text(hearts.formatted())
                    .scaledFont(24, design: .serif)
                Text(detail)
                    .scaledFont(12)
                    .foregroundStyle(Theme.muted)
            }
            .foregroundStyle(Theme.violetInk)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Plural.hearts(hearts)) \(detail)")
            .accessibilityIdentifier("local.panel.hearts")
        }
    }

    private var moreMenu: some View {
        Menu {
            if summary?.markedDoneAt != nil {
                Button("Reopen month", systemImage: "arrow.uturn.backward", action: onReopen)
            } else if total > 0 && left > 0 {
                Button("Mark as done", systemImage: "checkmark.circle") {
                    confirmingMarkDone = true
                }
            }
            Button("Refresh library", systemImage: "arrow.clockwise", action: onRefresh)
        } label: {
            Image(systemName: "ellipsis.circle")
                .scaledFont(20, weight: .regular)
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More actions for \(MonthText.name(month))")
        .accessibilityIdentifier("local.more")
    }

    private var statsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if total == 0 {
                Text("No still photos in \(MonthText.long(month)).")
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
            } else {
                HStack(spacing: 14) {
                    stat(symbol: "photo", value: total.formatted(), detail: total == 1 ? "photo" : "photos", tint: Theme.ink)
                    if isDone {
                        stat(symbol: "checkmark.circle.fill", value: "Culled", detail: nil, tint: Theme.violetInk)
                    } else if reviewed > 0 {
                        stat(symbol: "eye", value: reviewed.formatted(), detail: "of \(total.formatted()) looked at", tint: Theme.muted)
                    }
                    if flagged > 0 {
                        stat(symbol: "trash.fill", value: flagged.formatted(), detail: "to delete", tint: Theme.conflict)
                    }
                }
                if let tail = tailLine {
                    Text(tail)
                        .scaledFont(14)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySentence)
        .accessibilityIdentifier("local.panel.sentence")
    }

    private func stat(symbol: String, value: String, detail: String?, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(tint)
            Text(value)
                .scaledFont(13.5, weight: .semibold)
                .foregroundStyle(tint)
            if let detail {
                Text(detail)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
            }
        }
        .fixedSize()
    }

    private var progressTrack: some View {
        let denom = Double(max(total, 1))
        let heartedFrac = Double(min(hearts, total)) / denom
        let seenFrac = Double(max(0, min(reviewed, total) - min(hearts, total))) / denom
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.paper)
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.violet)
                        .frame(width: geo.size.width * heartedFrac)
                    Rectangle().fill(Theme.paleViolet)
                        .frame(width: geo.size.width * seenFrac)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var buttonRow: AnyLayout {
        large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    private var primaryTitle: String {
        guard total > 0 else { return "No photos" }
        if reviewed == 0 { return "Start culling" }
        if left > 0 { return "Continue · \(left) left" }
        return "Cull again"
    }

    private var tailLine: String? {
        if reviewed == 0 { return "Nothing looked at yet" }
        if left == 0, pendingHearts > 0 {
            return "\(Plural.changes(pendingHearts)) waiting to save to Photos"
        }
        if left == 0, flagged > 0 {
            return "\(Plural.photos(flagged)) marked for deletion"
        }
        if let last = summary?.lastReviewedAt, isDone {
            return "Culled on \(MonthText.day(last))"
        }
        return nil
    }

    private var footerNote: String? {
        guard total > 0, !hasFlaggedDeletion else { return nil }
        return "Swipe up while culling to mark a photo for deletion."
    }

    private var accessibilitySentence: String {
        guard total > 0 else { return "No photos in \(MonthText.long(month))" }
        var parts = [Plural.photos(total)]
        if reviewed == 0 {
            parts.append("nothing looked at yet")
        } else if left == 0 {
            parts.append("fully looked at")
        } else {
            parts.append("\(reviewed) of \(total) looked at")
        }
        if hearts > 0 { parts.append(Plural.hearts(hearts)) }
        if flagged > 0 { parts.append("\(flagged) marked for deletion") }
        return parts.joined(separator: " · ")
    }
}
