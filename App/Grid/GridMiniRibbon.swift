import SwiftUI

/// Compact month switcher above the Grid on iPhone: clean horizontal pills matching the 4×3
/// calendar tiles (month name, compact count, single progress hairline, `✓` when culled).
/// Tapping a pill switches the month in place without returning to Home.
struct GridMiniRibbon: View {
    let columns: [RibbonColumn]
    let selected: MonthKey
    var onSelect: (MonthKey) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(columns) { column in
                        Button {
                            onSelect(column.month)
                        } label: {
                            pill(column)
                        }
                        .buttonStyle(.plain)
                        .id(column.id)
                        .accessibilityLabel(label(for: column))
                        .accessibilityAddTraits(column.month == selected ? [.isSelected] : [])
                        .accessibilityIdentifier("grid.mini.month.\(column.month.string)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .onAppear { proxy.scrollTo(selected.string, anchor: .center) }
            .onChange(of: selected) { _, month in
                withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(month.string, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grid.mini")
    }

    private func pill(_ column: RibbonColumn) -> some View {
        let isSelected = column.month == selected
        let progress: Double = {
            guard let total = column.total, total > 0 else { return 0 }
            return min(1, Double(column.reviewed) / Double(total))
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                // Another year than the month on screen says which: "Dec 1998", not a bare "Dec".
                Text(column.month.year == selected.year
                     ? MonthText.short(column.month)
                     : MonthText.shortWithYear(column.month))
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(isSelected ? Theme.violetInk : Theme.ink)
                if column.isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.ok)
                } else if let total = column.total, total > 0 {
                    Text(MonthRibbon.shortCount(total))
                        .scaledFont(11, weight: .medium)
                        .foregroundStyle(Theme.muted)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.greyBar.opacity(0.45))
                    if progress > 0 {
                        Capsule()
                            .fill(column.isDone ? Theme.ok : Theme.violet)
                            .frame(width: max(3, geo.size.width * progress))
                    }
                }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minWidth: 58)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Theme.paleViolet.opacity(0.32) : Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isSelected ? Theme.violet : Theme.ink.opacity(0.08),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    private func label(for column: RibbonColumn) -> String {
        var parts = [MonthText.long(column.month)]
        if let total = column.total, total > 0 {
            parts.append(Plural.photos(total))
        }
        if column.isDone {
            parts.append("culled")
        }
        return parts.joined(separator: ", ")
    }
}
