import SwiftUI

/// Local tab on a wide iPad: Local ribbon and panel in the sidebar, selected month's Local Grid
/// in the detail column (pushing LocalDeleteReviewView into the detail stack; culling opens full screen).
struct LocalHomeSplitView<Destination: View>: View {
    let model: LocalHomeViewModel
    @Binding var path: [LocalRoute]
    var openSettings: () -> Void
    @ViewBuilder var destination: (LocalRoute) -> Destination

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @State private var columns: NavigationSplitViewVisibility = .doubleColumn

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LocalHomeSidebar(
                model: model,
                openSettings: openSettings,
                onNavigate: navigate
            )
            .navigationSplitViewColumnWidth(min: 340, ideal: 380, max: 440)
            .toolbar(.hidden, for: .navigationBar)
        } detail: {
            NavigationStack(path: $path) {
                detailRoot
                    .navigationDestination(for: LocalRoute.self) { route in
                        destination(route)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(Theme.violet)
        .environment(\.popToHome, { path.removeAll() })
        .onChange(of: path) { _, current in
            if current.isEmpty { Task { await model.refresh() } }
        }
        .task { await model.appear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.refresh() } }
        }
    }

    private func navigate(_ route: LocalRoute) {
        if case .grid(let month) = route {
            model.select(month)
            path = []
        } else {
            path.append(route)
        }
    }

    @ViewBuilder
    private var detailRoot: some View {
        if model.authorization.canReadPhotos {
            GridScreen(
                month: model.selectedMonth,
                source: .local,
                isDetailRoot: true,
                onOpenDeleteReview: { path.append(.deleteReview) }
            )
            .id(model.selectedMonth)
            .environment(environment)
        } else {
            ContentUnavailableView(
                "Apple Photos",
                systemImage: "photo.on.rectangle.angled",
                description: Text("Allow Photos access in the sidebar to browse and cull your library here.")
            )
            .background(Theme.paper.ignoresSafeArea())
        }
    }
}

private struct LocalHomeSidebar: View {
    let model: LocalHomeViewModel
    var openSettings: () -> Void
    var onNavigate: (LocalRoute) -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openMonth) private var openMonth
    @State private var showingImmichHeartSync = false
    private let columnWidth: CGFloat = 28
    private let gap: CGFloat = 8
    private let barHeight: CGFloat = 140

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LocalTopBar(model: model, openSettings: openSettings)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                if model.authorization.canReadPhotos {
                    if model.authorization == .limited {
                        LimitedAccessBanner()
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }

                    ribbon
                        .padding(.top, 8)

                    LocalActionStrips(model: model, onOpenDeleteReview: { onNavigate(.deleteReview) })
                        .padding(.horizontal, 16)

                    if let notice = model.notice {
                        LocalNoticeStrip(text: notice, isError: false)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }
                    if let error = model.errorMessage {
                        LocalNoticeStrip(text: error, isError: true)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }

                    LocalMonthPanel(
                        month: model.selectedMonth,
                        summary: model.summary(for: model.selectedMonth),
                        showsGrid: false,
                        onCull: { openMonth(model.selectedMonth, source: .local, from: $0) },
                        onGrid: { onNavigate(.grid(model.selectedMonth)) },
                        onMarkDone: { Task { await model.markDone(model.selectedMonth) } },
                        onReopen: { Task { await model.reopen(model.selectedMonth) } },
                        onRefresh: { Task { await model.refresh() } }
                    )
                    .skeleton(!model.hasLoaded)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    if model.snapshot.screenshotCount > 0 {
                        LocalScreenshotsQuickCard(count: model.snapshot.screenshotCount) {
                            onNavigate(.screenshots)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    }

                    if environment.isConfigured {
                        LocalImmichSyncCard {
                            showingImmichHeartSync = true
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    }

                    LocalFooterLine(model: model, onOpenDeleteReview: { onNavigate(.deleteReview) })
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 24)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(model.authorization == .notDetermined ? "Cull your iPad photos" : "Photos access is off")
                            .scaledFont(24, design: .serif)
                            .foregroundStyle(Theme.ink)
                        Text("Allow Photos access to browse by month, save favourites, and review photos marked for deletion.")
                            .scaledFont(13.5)
                            .foregroundStyle(Theme.muted)
                        if model.authorization == .notDetermined {
                            Button("Allow Photos access") {
                                Task { await model.requestAuthorization() }
                            }
                            .buttonStyle(PrimaryButtonStyle())
                            .accessibilityIdentifier("local.requestAccess")
                        }
                    }
                    .panel()
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                }
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .sheet(isPresented: $showingImmichHeartSync) {
            ImmichFavoriteSyncSheet(
                cachedLocalAssets: model.snapshot.assets,
                onSynced: {
                    Task { await model.refresh() }
                }
            )
            .environment(environment)
            .formSheetSizing()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("localHome")
    }

    @ViewBuilder
    private var ribbon: some View {
        if !model.hasLoaded {
            tuned(MonthRibbon(onboardingCounts: MonthCount.placeholders(today: model.today), today: model.today))
                .skeleton(true)
        } else {
            tuned(MonthRibbon(
                model: model.ribbon,
                selected: model.selectedMonth,
                isPicking: false,
                identifierPrefix: "local.ribbon",
                onSelect: { model.select($0) }
            ))
        }
    }

    private func tuned(_ ribbon: MonthRibbon) -> MonthRibbon {
        var ribbon = ribbon
        ribbon.columnWidth = columnWidth
        ribbon.gap = gap
        ribbon.barHeight = barHeight
        ribbon.showsLocalGlyph = false
        return ribbon
    }
}
