import SwiftUI

/// Home on a wide iPad: the ribbon and the month panel in the sidebar, the selected month's Grid
/// in the detail column. Nothing here is a separate iPad screen; the pieces
/// are the phone's, laid side by side because both fit at once. Culling, storage, log and
/// conflicts push into the detail column so the ribbon stays in view while they are open.
struct HomeSplitView<Destination: View>: View {
    let model: HomeViewModel
    @Binding var path: [Route]
    var openSettings: () -> Void
    /// The same route table the phone uses; RootView hands it in so there is one place that
    /// maps a Route to a screen.
    @ViewBuilder var destination: (Route) -> Destination

    @Environment(AppEnvironment.self) private var environment
    @State private var columns: NavigationSplitViewVisibility = .doubleColumn

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            HomeSidebar(model: model, openSettings: openSettings)
                .navigationSplitViewColumnWidth(min: 340, ideal: 380, max: 440)
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            NavigationStack(path: $path) {
                detailRoot
                    .navigationDestination(for: Route.self) { route in
                        destination(route)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(Theme.violet)
        .environment(\.navigate, NavigateAction { route in
            // The Grid is the detail column here, so "open the Grid" means "show this month".
            if case .grid(let month) = route {
                model.select(month)
                path = []
            } else {
                path.append(route)
            }
        })
        .onChange(of: path) { _, path in
            // The sidebar stays mounted, so its .task does not re-run when culling ends the way
            // the phone's Home does on pop. Refresh when the detail comes back to the Grid.
            if path.isEmpty { Task { await model.refresh() } }
        }
    }

    @ViewBuilder
    private var detailRoot: some View {
        if environment.isConfigured {
            GridScreen(month: model.selectedMonth, isDetailRoot: true)
                // A different month is a different Grid; do not let one model outlive the switch.
                .id(model.selectedMonth)
                .environment(model)
                .environment(environment)
        } else {
            ContentUnavailableView(
                "Nothing to show yet",
                systemImage: "photo.on.rectangle.angled",
                description: Text("Connect your Immich in the sidebar and the Grid appears here.")
            )
            .background(Theme.paper.ignoresSafeArea())
        }
    }
}

/// The phone's Home, trimmed to a column: a tighter ribbon and the same chip, strips, panel and
/// alerts. The pieces live in HomeLines.swift so the two layouts never say different things.
private struct HomeSidebar: View {
    let model: HomeViewModel
    var openSettings: () -> Void

    @Environment(AppEnvironment.self) private var environment

    /// Narrower columns than the phone so twelve months fit the sidebar without scrolling.
    private let columnWidth: CGFloat = 28
    private let gap: CGFloat = 8
    private let barHeight: CGFloat = 140

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeTopBar(model: model, openSettings: openSettings)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                ribbon
                    .padding(.top, 8)

                if environment.isConfigured {
                    HomeHint(model: model)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)

                    QueueStrip(model: model)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }

                HomeStatusStrip(model: model)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                HomeActivityLine()
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                Group {
                    if environment.isConfigured {
                        HomeMonthPanel(model: model)
                            .skeleton(!model.hasLoaded)
                    } else {
                        HomeConnectPanel(openSettings: openSettings)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                HomeStorageLine(model: model)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
            }
            .animation(.easeInOut(duration: 0.25), value: model.connection)
        }
        .background(Theme.paper.ignoresSafeArea())
        .modifier(HomeLifecycle(model: model))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home")
    }

    // MARK: - Ribbon

    @ViewBuilder
    private var ribbon: some View {
        if environment.isConfigured, !model.hasLoaded {
            tuned(MonthRibbon(onboardingCounts: MonthCount.placeholders(today: model.today), today: model.today))
                .skeleton(true)
        } else if environment.isConfigured {
            tuned(MonthRibbon(
                model: model.ribbon,
                selected: model.selectedMonth,
                isPicking: model.isPicking,
                onSelect: { model.select($0) },
                onPick: { model.pick($0) },
                onTogglePick: { model.togglePick($0) }
            ))
        } else {
            tuned(MonthRibbon(onboardingCounts: [], today: model.today))
            .allowsHitTesting(false)
        }
    }

    private func tuned(_ ribbon: MonthRibbon) -> MonthRibbon {
        var ribbon = ribbon
        ribbon.columnWidth = columnWidth
        ribbon.gap = gap
        ribbon.barHeight = barHeight
        return ribbon
    }
}

extension View {
    /// iPadOS draws a sheet as a centred form sheet when asked. iOS 17 has no way to ask and
    /// centres a plain sheet on its own, so the modifier is skipped there.
    @ViewBuilder
    func formSheetSizing() -> some View {
        if #available(iOS 18, *) {
            presentationSizing(.form)
        } else {
            self
        }
    }
}
