import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Where the space went, and one tap to get it back. The bars are the ribbon's shape read in
/// megabytes: filled for what is on the device, hollow for what a download would take.
///
/// The rows are a `List` rather than a card in a `ScrollView` because a month leaves this screen
/// by the gesture every iPhone owner already has: swipe the row, discard the previews. The card
/// look is drawn per row, so the list still reads as one white block.
struct StorageView: View {
    let model: HomeViewModel
    /// Home raises the blocked-discard dialog for its own panel. Inside the Settings sheet Home is
    /// covered, so the screen that holds the button raises it instead.
    var presentsBlockedDiscard = false

    @State private var rows: [Row] = []
    @State private var loaded = false

    struct Row: Identifiable, Equatable {
        var month: MonthKey
        var bytes: Int
        var pending: Int
        var id: String { month.string }

        /// A month with nothing left to push can go with one swipe; one that still holds
        /// verdicts has to be pushed first, and says so through the button instead.
        var canSwipeAway: Bool { bytes > 0 && pending == 0 }
    }

    private var total: Int { rows.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        List {
            OpsTitle("Storage", sentence: "What each month of previews takes on this \(deviceWord).")
                .storageRow()

            if !bars.isEmpty {
                StorageBars(bars: bars)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .storageRow()
                SettingsNote("Hollow months are not on this \(deviceWord).")
                    .storageRow()
            }

            if !loaded {
                SkeletonRows(count: 4)
                    .storageRow()
            } else if rows.isEmpty {
                OpsEmptyState(
                    title: "Nothing on this \(deviceWord)",
                    symbol: "internaldrive",
                    sentence: "Download a month from Home to see it here."
                )
                .padding(.top, 40)
                .storageRow()
            } else {
                monthRows
                totalRow
                SettingsNote(
                    "Removing a month's previews deletes only the previews. Your verdicts, the sync "
                        + "history and the log stay."
                )
                .padding(.top, 8)
                .storageRow()
            }

            Color.clear
                .frame(height: 28)
                .storageRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .opsScreen()
        .task { await reload() }
        .confirmationDialog(
            blockedTitle,
            isPresented: Binding(
                get: { presentsBlockedDiscard && model.blockedDiscard != nil },
                set: { if !$0 { model.blockedDiscard = nil } }
            ),
            titleVisibility: .visible,
            presenting: model.blockedDiscard
        ) { blocked in
            Button("Push \(Plural.changes(blocked.pending)), then remove previews") {
                Task {
                    await model.pushThenDiscard()
                    await reload()
                }
            }
            .accessibilityIdentifier("discard.pushThenDiscard")
            Button("Keep the previews", role: .cancel) {
                model.blockedDiscard = nil
            }
        } message: { blocked in
            Text(
                "\(MonthText.name(blocked.month)) still holds \(Plural.changes(blocked.pending)) that "
                    + "\(blocked.pending == 1 ? "has" : "have") not reached the server."
            )
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private var monthRows: some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            monthRow(row, isFirst: index == 0, isLast: index == rows.count - 1)
                .storageRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if row.canSwipeAway {
                        Button {
                            Task {
                                await model.discard(row.month)
                                await reload()
                            }
                        } label: {
                            Text("Remove · \(ByteText.short(row.bytes))")
                        }
                        .tint(Theme.ink)
                    }
                }
        }
    }

    private func monthRow(_ row: Row, isFirst: Bool, isLast: Bool) -> some View {
        SettingsRow {
            SettingsLabel(
                MonthText.long(row.month),
                note: row.bytes == 0 && row.pending > 0 ? "Kept for \(Plural.changes(row.pending))" : nil
            )
            Text(ByteText.short(row.bytes))
                .foregroundStyle(Theme.muted)
                .monospacedDigit()
            if row.bytes > 0 {
                Button("Remove previews") {
                    Task {
                        await model.discard(row.month)
                        await reload()
                    }
                }
                .buttonStyle(.plain)
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(Theme.violet)
                .disabled(!model.sync.mayRemovePreviews(of: row.month))
                .accessibilityIdentifier("storage.discard.\(row.month.string)")
            }
        }
        .background(Theme.panel)
        .clipShape(
            .rect(
                topLeadingRadius: isFirst ? Theme.panelRadius : 0,
                bottomLeadingRadius: isLast ? Theme.panelRadius : 0,
                bottomTrailingRadius: isLast ? Theme.panelRadius : 0,
                topTrailingRadius: isFirst ? Theme.panelRadius : 0
            )
        )
        .overlay(alignment: .top) {
            if !isFirst { SettingsSeparator() }
        }
        .padding(.horizontal, 16)
        .padding(.top, isFirst ? 16 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storage.month.\(row.month.string)")
    }

    private var totalRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(ByteText.short(total)) of previews")
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.ink)
            Text(spaceLine)
                .scaledFont(11)
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storage.total")
        .storageRow()
    }

    private var spaceLine: String {
        "\(ByteText.short(model.storage.freeBytes)) free · "
            + "\(ByteText.short(model.storage.reserveBytes)) stays in reserve"
    }

    private var blockedTitle: String {
        model.blockedDiscard.map { "Push before removing \(MonthText.name($0.month))'s previews?" } ?? ""
    }

    private var deviceWord: String {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
        #else
        "device"
        #endif
    }

    // MARK: - Bars

    /// The months worth drawing: everything with previews on the device, plus every picked
    /// month, so a month that is not here shows what downloading it would cost.
    private var bars: [StorageBars.Bar] {
        var months = Set(rows.map(\.month))
        months.formUnion(model.summaries.map(\.key))
        let ordered = months.sorted().suffix(6)
        return ordered.map { month in
            let bytes = rows.first { $0.month == month }?.bytes ?? 0
            return StorageBars.Bar(month: month, bytes: bytes, outline: bytes == 0 ? estimate(for: month) : 0)
        }
    }

    /// What a month would take if it came down: the server's count run through the same size
    /// samples a pick's estimate uses.
    private func estimate(for month: MonthKey) -> Int {
        let counted = model.summary(for: month)?.countForEstimate
            ?? model.monthCounts.first { $0.key == month }?.serverCount
        guard let counted, counted > 0 else { return 0 }
        return model.estimateBytes(forPhotos: counted)
    }

    private func reload() async {
        let report = await model.sync.storageReport()
        var fresh = report.map { entry in
            Row(
                month: entry.month,
                bytes: entry.bytes,
                pending: model.summary(for: entry.month)?.pendingCount ?? 0
            )
        }
        // A month whose previews are gone but whose verdicts have not been pushed still belongs
        // on this screen: it is the one thing still holding the month here.
        for summary in model.summaries where summary.bytes == 0 && summary.pendingCount > 0 {
            guard !fresh.contains(where: { $0.month == summary.key }) else { continue }
            fresh.append(Row(month: summary.key, bytes: 0, pending: summary.pendingCount))
        }
        rows = fresh.sorted { $0.month > $1.month }
        loaded = true
    }
}

private extension View {
    /// A row of this screen's list: no inset, no separator, paper behind it. Everything the row
    /// looks like it is drawn by the row itself.
    func storageRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// The storage chart: one column per month, read in bytes rather than photos, so it lines up with
/// the ribbon on Home without pretending to be it.
struct StorageBars: View {
    struct Bar: Identifiable, Equatable {
        var month: MonthKey
        var bytes: Int
        /// What a download would take, for a month that is not on the device.
        var outline: Int
        var id: String { month.string }

        var value: Int { bytes > 0 ? bytes : outline }
        var onDevice: Bool { bytes > 0 }
    }

    var bars: [Bar]

    private let columnWidth: CGFloat = 30
    private let gap: CGFloat = 8
    private let barHeight: CGFloat = 70

    private var peak: Int { max(bars.map(\.value).max() ?? 0, 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(bars) { bar in
                    VStack(spacing: 3) {
                        // A month that is not on this phone has no size to print: "0 KB" reads
                        // as an empty month rather than an absent one, and the estimate does not
                        // fit a 30 pt column. The hollow outline says it.
                        Text(bar.onDevice ? ByteText.short(bar.bytes) : "")
                            .scaledFont(9)
                            .foregroundStyle(Theme.muted)
                            // "539 KB" is wider than a 30 pt column; let it spill rather than
                            // read "539…".
                            .fixedSize()
                        shape(for: bar)
                            .frame(width: columnWidth, height: height(for: bar))
                    }
                    .frame(width: columnWidth, alignment: .bottom)
                }
            }
            .frame(height: barHeight + 14, alignment: .bottom)

            HStack(spacing: gap) {
                ForEach(bars) { bar in
                    VStack(spacing: 3) {
                        Text(MonthText.short(bar.month))
                            .scaledFont(10, weight: bar.onDevice ? .semibold : .regular)
                            .foregroundStyle(bar.onDevice ? Theme.ink : Theme.muted)
                        Circle()
                            .fill(Theme.violet)
                            .frame(width: 4, height: 4)
                            .opacity(bar.onDevice ? 1 : 0)
                    }
                    .frame(width: columnWidth)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func shape(for bar: Bar) -> some View {
        let corners = UnevenRoundedRectangle(
            topLeadingRadius: 6, bottomLeadingRadius: 3, bottomTrailingRadius: 3, topTrailingRadius: 6
        )
        if bar.onDevice {
            corners.fill(Theme.greyBar)
        } else {
            corners.strokeBorder(Theme.greyBar, lineWidth: 1.5)
        }
    }

    private func height(for bar: Bar) -> CGFloat {
        max(barHeight * CGFloat(bar.value) / CGFloat(peak), 8)
    }
}
