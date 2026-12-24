import SwiftUI

/// Multi-year month selector: a calm Year Switcher pill bar above a 4×3 calendar grid (`Jan`–`Dec`).
/// Each populated tile shows the month name, photo count, and a single clean progress bar for how
/// much has been looked at — plus a subtle `✓` when culled or `↓` in Immich mode when previews are
/// on this device. No stacked multi-colour bars and no legend needed.
///
/// Tapping a month selects it for the panel (or toggles it while picking / onboarding). A long
/// press in Immich mode starts a multi-month pick.
struct MonthRibbon: View {
    let model: RibbonModel
    var selected: MonthKey?
    /// A pick is being put together: a tap toggles instead of selecting.
    var isPicking = false
    var columnWidth: CGFloat = 38
    var gap: CGFloat = 10
    var barHeight: CGFloat = 130
    /// Onboarding: every month hollow, tap toggles selection for download.
    var hollowOnly = false
    /// Immich shows a small `↓` badge on months with downloaded previews; Local mode omits it
    /// because every Apple Photos month is already on the device.
    var showsLocalGlyph = true
    var identifierPrefix = "home.ribbon"
    var onSelect: ((MonthKey) -> Void)?
    var onPick: ((MonthKey) -> Void)?
    var onTogglePick: ((MonthKey) -> Void)?

    @State private var displayedYear: Int
    /// A month that cannot be picked was tapped: subtle warning haptic.
    @State private var refusals = 0

    /// Home: live model, tap to select, long press to pick.
    init(
        model: RibbonModel,
        selected: MonthKey?,
        isPicking: Bool = false,
        identifierPrefix: String = "home.ribbon",
        onSelect: @escaping (MonthKey) -> Void,
        onPick: ((MonthKey) -> Void)? = nil,
        onTogglePick: ((MonthKey) -> Void)? = nil
    ) {
        self.model = model
        self.selected = selected
        self.isPicking = isPicking
        self.identifierPrefix = identifierPrefix
        self.onSelect = onSelect
        self.onPick = onPick
        self.onTogglePick = onTogglePick
        self._displayedYear = State(initialValue: selected?.year ?? model.today.year)
    }

    /// Onboarding: hollow calendar tiles from the server counts, tap to toggle download pick.
    init(
        onboardingCounts counts: [MonthCount],
        today: MonthKey,
        picked: [MonthKey] = [],
        onToggle: ((MonthKey) -> Void)? = nil
    ) {
        self.model = RibbonModel(today: today, summaries: [], counts: counts, picked: picked)
        self.selected = nil
        self.isPicking = onToggle != nil
        self.hollowOnly = true
        self.identifierPrefix = "onboarding.ribbon"
        self.onSelect = nil
        self.onTogglePick = onToggle
        self._displayedYear = State(initialValue: picked.last?.year ?? today.year)
    }

    /// Kept for source compatibility with any layout helper asking for an approximate height.
    static func height(barHeight: CGFloat, hollowOnly: Bool = false) -> CGFloat {
        248
    }

    private var columnsByMonth: [MonthKey: RibbonColumn] {
        Dictionary(model.columns.map { ($0.month, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Distinct years that contain at least one photo (or `today.year` fallback), newest first.
    private var years: [Int] {
        var set = Set<Int>()
        for col in model.columns {
            if (col.total ?? 0) > 0 || col.isLocal || col.isPicked || col.isArriving {
                set.insert(col.month.year)
            }
        }
        if let selected { set.insert(selected.year) }
        if set.isEmpty { set.insert(model.today.year) }
        return set.sorted(by: >)
    }

    private var activeYear: Int {
        if years.contains(displayedYear) { return displayedYear }
        if let selected, years.contains(selected.year) { return selected.year }
        return years.first ?? model.today.year
    }

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            yearSwitcher
            calendarGrid
        }
        .padding(.horizontal, 16)
        .onChange(of: selected) { _, newSelected in
            if let year = newSelected?.year {
                displayedYear = year
            }
        }
        .sensoryFeedback(.warning, trigger: refusals)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifierPrefix)
    }

    // MARK: - Year Switcher

    private var yearSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(years, id: \.self) { year in
                    let isSelectedYear = year == activeYear
                    let allDone = isYearComplete(year)
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            displayedYear = year
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(String(year))
                                .scaledFont(13, weight: .semibold)
                            if allDone && !hollowOnly {
                                Circle()
                                    .fill(Theme.ok)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(isSelectedYear ? Theme.paper : Theme.muted)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(isSelectedYear ? Theme.ink : Theme.panel)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelectedYear ? Color.clear : Theme.ink.opacity(0.08),
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allDone && !hollowOnly ? "\(year), all months culled" : "\(year)")
                    .accessibilityAddTraits(isSelectedYear ? .isSelected : [])
                    .accessibilityIdentifier("\(identifierPrefix).year.\(year)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 4×3 Month Calendar Grid

    private var calendarGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 8) {
            ForEach(1...12, id: \.self) { monthNumber in
                let key = MonthKey(year: activeYear, month: monthNumber)
                let col = columnsByMonth[key]
                monthTile(month: key, column: col)
            }
        }
    }

    @ViewBuilder
    private func monthTile(month: MonthKey, column: RibbonColumn?) -> some View {
        let total = column?.total ?? 0
        let hasPhotos = total > 0
            || (column?.isLocal == true)
            || (column?.isPicked == true)
            || (column?.isArriving == true)
            || (column?.month == model.today && column?.total == nil && column != nil)
        let isSelected = !hollowOnly && selected == month
        let isPicked = column?.isPicked == true
        let isDone = !hollowOnly && column?.isDone == true
        let isPartiallyLocal = !hollowOnly && column?.isPartiallyLocal == true
        let isLocal = showsLocalGlyph && !hollowOnly && column?.isLocal == true && !isPartiallyLocal
        let isArriving = !hollowOnly && column?.isArriving == true
        let isIncomplete = isArriving || isPartiallyLocal

        let progress: Double = {
            guard let column, let t = column.total, t > 0 else { return 0 }
            if hollowOnly { return 0 }
            if column.isArriving || column.isPartiallyLocal {
                return min(1, Double(column.local) / Double(t))
            }
            return min(1, Double(column.reviewed) / Double(t))
        }()

        let tileContent = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                Text(MonthText.short(month))
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(isSelected || isPicked ? Theme.violetInk : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                statusGlyph(
                    isPicked: isPicked,
                    isDone: isDone,
                    isLocal: isLocal,
                    isDownloading: column?.isDownloading == true,
                    isWaiting: column?.isWaiting == true || isPartiallyLocal
                )
            }

            Text(countLabel(column: column, hasPhotos: hasPhotos))
                .scaledFont(11, weight: .medium)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)

            // Single clean progress track — zero dual fills, zero legend needed.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.greyBar.opacity(0.45))
                    if progress > 0 {
                        Capsule()
                            .fill(isDone ? Theme.ok : Theme.violet)
                            .frame(width: max(4, geo.size.width * progress))
                    }
                }
            }
            .frame(height: 4)
            .opacity(hollowOnly || !hasPhotos ? 0.35 : 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(tileFill(isSelected: isSelected, isPicked: isPicked, isDone: isDone))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    tileStrokeColor(
                        isSelected: isSelected,
                        isPicked: isPicked,
                        isArriving: isArriving,
                        isPartiallyLocal: isPartiallyLocal,
                        isDone: isDone
                    ),
                    style: StrokeStyle(
                        lineWidth: (isSelected || isPicked || isIncomplete) ? 1.8 : 1,
                        dash: isIncomplete ? [4, 3] : []
                    )
                )
        )
        .opacity(hasPhotos ? 1 : 0.35)

        if hasPhotos, let column {
            tileContent
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .onTapGesture { tap(column) }
                .onLongPressGesture(minimumDuration: 0.45) { longPress(column) }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(isSelected || isPicked ? .isSelected : [])
                .accessibilityLabel(accessibilityLabel(for: column))
                .accessibilityIdentifier("\(identifierPrefix).month.\(month.string)")
        } else {
            tileContent
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func statusGlyph(
        isPicked: Bool,
        isDone: Bool,
        isLocal: Bool,
        isDownloading: Bool,
        isWaiting: Bool
    ) -> some View {
        if isPicked {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.violet)
        } else if isDownloading {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.violet)
        } else if isWaiting {
            Image(systemName: "pause.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.quiet)
        } else if isDone {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.ok)
        } else if isLocal {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.violetInk.opacity(0.85))
        }
    }

    // MARK: - Styling & Actions

    private func tileFill(isSelected: Bool, isPicked: Bool, isDone: Bool) -> Color {
        if isSelected || isPicked {
            return Theme.paleViolet.opacity(0.32)
        }
        if isDone {
            return Theme.panel
        }
        return Theme.panel
    }

    private func tileStrokeColor(
        isSelected: Bool,
        isPicked: Bool,
        isArriving: Bool,
        isPartiallyLocal: Bool,
        isDone: Bool
    ) -> Color {
        if isSelected || isPicked || isArriving {
            return Theme.violet
        }
        if isPartiallyLocal {
            return Theme.quiet
        }
        if isDone {
            return Theme.ok.opacity(0.35)
        }
        return Theme.ink.opacity(0.07)
    }

    /// Compact count fitting inside a month tile (`999`, `1k`, `1.2k`, `12.4k`).
    nonisolated static func shortCount(_ n: Int) -> String {
        guard n >= 1000 else { return "\(n)" }
        let tenths = (n + 50) / 100
        if tenths % 10 == 0 {
            return "\(tenths / 10)k"
        }
        return "\(tenths / 10).\(tenths % 10)k"
    }

    private func countLabel(column: RibbonColumn?, hasPhotos: Bool) -> String {
        guard hasPhotos, let column else { return "—" }
        guard let total = column.total else { return "…" }
        if total == 0 { return "—" }
        return Self.shortCount(total)
    }

    private func isYearComplete(_ year: Int) -> Bool {
        let populated = model.columns.filter { $0.month.year == year && ($0.total ?? 0) > 0 }
        guard !populated.isEmpty else { return false }
        return populated.allSatisfy(\.isDone)
    }

    private func canPick(_ column: RibbonColumn) -> Bool {
        hollowOnly || (!column.isLocal && !column.isArriving)
    }

    private func tap(_ column: RibbonColumn) {
        if isPicking {
            if canPick(column) {
                onTogglePick?(column.month)
            } else {
                refusals += 1
            }
        } else {
            onSelect?(column.month)
        }
    }

    private func longPress(_ column: RibbonColumn) {
        guard !hollowOnly, let onPick else { return }
        if isPicking {
            tap(column)
        } else if canPick(column) {
            onPick(column.month)
        } else {
            refusals += 1
        }
    }

    private func accessibilityLabel(for column: RibbonColumn) -> String {
        var parts = [MonthText.long(column.month)]
        if let total = column.total {
            parts.append(Plural.photos(total))
        }
        if !hollowOnly {
            if column.isDone {
                parts.append("culled")
            } else if column.reviewed > 0 {
                parts.append("\(column.reviewed) looked at")
            }
            if column.hearted > 0 {
                parts.append(Plural.hearts(column.hearted))
            }
            if column.isDownloading {
                parts.append("downloading")
            } else if column.isWaiting {
                parts.append("waiting")
            } else if column.isPartiallyLocal {
                if let total = column.total {
                    parts.append("partially downloaded, \(column.local) of \(total) here")
                } else {
                    parts.append("partially downloaded")
                }
            } else if showsLocalGlyph && column.isLocal {
                parts.append("on this device")
            }
        }
        if column.isPicked {
            parts.append("picked")
        }
        return parts.joined(separator: ", ")
    }
}
