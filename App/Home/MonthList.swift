import SwiftUI

/// The months as a list, for accessibility text sizes. A ribbon of 38 pt columns cannot carry
/// labels at those sizes, so each month gets a row of its own, newest first: the serif month,
/// its heart count, the bar laid flat and one sentence. Tapping a row selects the month for the
/// panel, as tapping a column does; a pick is put together the same way, with a long press.
struct MonthList: View {
    let model: RibbonModel
    var selected: MonthKey?
    var isPicking = false
    var onSelect: (MonthKey) -> Void
    var onPick: (MonthKey) -> Void
    var onTogglePick: (MonthKey) -> Void

    /// Newest first, as a person reads down a list, and only the months something is known
    /// about: the folded gaps of the ribbon have no row, since an empty month has nothing to cull.
    private var rows: [RibbonColumn] {
        model.columns.reversed().filter { ($0.total ?? 0) > 0 || $0.local > 0 || $0.month == model.today }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { column in
                row(column)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.monthList")
    }

    private func row(_ column: RibbonColumn) -> some View {
        Button {
            if isPicking {
                if canPick(column) { onTogglePick(column.month) }
            } else {
                onSelect(column.month)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(MonthText.long(column.month))
                        .scaledFont(22, design: .serif)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    if column.hearted > 0 {
                        hearts(column)
                    }
                }
                FlatBar(column: column)
                    .frame(height: 10)
                Text(column.listSentence)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(column), in: RoundedRectangle(cornerRadius: Theme.panelRadius))
            .overlay {
                if column.isPicked {
                    RoundedRectangle(cornerRadius: Theme.panelRadius)
                        .strokeBorder(Theme.violet, lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.panelRadius))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                if canPick(column) { onPick(column.month) }
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(MonthText.long(column.month)), \(column.listSentence)")
        .accessibilityValue(column.hearted > 0 ? Plural.hearts(column.hearted) : "")
        .accessibilityAddTraits(column.isPicked || isSelected(column) ? [.isSelected] : [])
        .accessibilityActions {
            if canPick(column) {
                Button(column.isPicked ? "Drop" : "Pick") { onTogglePick(column.month) }
            }
        }
        .accessibilityIdentifier("home.list.month.\(column.month.string)")
    }

    /// The hearts a month holds, quieter while they are only the ones Immich already had, as on
    /// the ribbon.
    private func hearts(_ column: RibbonColumn) -> some View {
        let immichs = column.heartsAreImmichs && !column.isDone
        return HStack(spacing: 4) {
            Image(systemName: "heart.fill")
            Text("\(column.hearted)")
        }
        .scaledFont(17, weight: .semibold)
        .foregroundStyle(immichs ? Theme.quiet : Theme.violetInk)
    }

    private func background(_ column: RibbonColumn) -> Color {
        isSelected(column) ? Theme.violet.opacity(0.16) : Theme.panel
    }

    private func isSelected(_ column: RibbonColumn) -> Bool {
        !isPicking && column.month == selected
    }

    /// The ribbon's rule: only a month that is not on this phone can join a pick.
    private func canPick(_ column: RibbonColumn) -> Bool {
        !column.isLocal && !column.isDownloading
    }
}

/// The ribbon's bar on its side: hearts from the left, then what is looked at, on a track the
/// width of the whole month. A month on its way shows what has arrived as a grey band behind.
private struct FlatBar: View {
    let column: RibbonColumn

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.greyBar.opacity(column.isLocal || column.isArriving ? 1 : 0.45))
                if column.isArriving {
                    Rectangle().fill(Theme.quiet.opacity(0.5))
                        .frame(width: width * column.localFraction)
                }
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.violet)
                        .frame(width: width * column.heartedFraction)
                    Rectangle().fill(Theme.paleViolet)
                        .frame(width: width * column.seenFraction)
                }
            }
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}

extension RibbonColumn {
    /// The one sentence a month's row says in the list: the answer the ribbon's glyph and
    /// outline give, written out.
    var listSentence: String {
        let total = self.total ?? local
        if isDownloading {
            return "Downloading, \(local) of \(total) here."
        }
        if isWaiting {
            return "Waits for the network, \(local) of \(total) here."
        }
        if isPartiallyLocal {
            return "Partially downloaded, \(local) of \(total) here."
        }
        if isGone {
            return "Culled. The previews have gone back."
        }
        if isDone {
            return "Culled. The previews are still on this phone."
        }
        if isLocal {
            if reviewed == 0 { return "\(Plural.photos(local)) on this phone, nothing looked at yet." }
            return "\(reviewed) of \(total) looked at."
        }
        if total == 0 { return "No photos yet." }
        return "\(Plural.photos(total)) on Immich, not on this phone."
    }
}
