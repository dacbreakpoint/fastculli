import SwiftUI

/// Top-level tabs: on-device Apple Photos vs remote Immich server.
enum AppTab: String, Hashable {
    case local
    case immich
}

/// Every screen that can be pushed onto the Immich tab's NavigationStack.
enum Route: Hashable {
    case grid(MonthKey)
    case storage
    case log
    case conflicts
}

/// Every screen that can be pushed onto the Local tab's NavigationStack.
enum LocalRoute: Hashable {
    case grid(MonthKey)
    case deleteReview
    case screenshots
}

/// How a screen pushes a route without holding the path itself: `@Environment(\.navigate)`
/// then `navigate(.grid(month))`.
struct NavigateAction {
    var push: (Route) -> Void

    func callAsFunction(_ route: Route) {
        push(route)
    }
}

extension EnvironmentValues {
    @Entry var navigate = NavigateAction { _ in }
    /// Back to Home from anywhere on the stack: the end card's Done. A no-op on the iPad split
    /// view, where Home is always on screen.
    @Entry var popToHome: () -> Void = {}
    /// Home's Continue: straight into the month's photos, full screen, with no card in between.
    @Entry var openMonth = OpenMonthAction { _, _, _ in }
}

struct OpenMonthAction {
    var open: (MonthKey, PhotoSource, MonthStart) -> Void

    func callAsFunction(_ month: MonthKey, source: PhotoSource, from start: MonthStart = .continuing) {
        open(month, source, start)
    }
}

/// One month opened from Home, for the full-screen viewer.
private struct MonthLaunch: Identifiable {
    let id = UUID()
    var month: MonthKey
    var source: PhotoSource
    var start: MonthStart
}

struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedTab: AppTab = .immich
    @State private var path: [Route] = []
    @State private var localPath: [LocalRoute] = []
    @State private var model: HomeViewModel?
    @State private var localModel: LocalHomeViewModel?
    /// Decided once, on the first appearance, and only ever set to false (unless reopened from Settings).
    @State private var onboardingPresentation: OnboardingPresentation?
    @State private var onboardingDismissed = false
    @State private var showingSettings = false
    /// What Settings could change that a sync cares about, taken when the sheet opens, so closing
    /// it forces a sync only when one of them differs.
    @State private var settingsSnapshot: SettingsSnapshot?
    @State private var monthLaunch: MonthLaunch?

    private struct OnboardingPresentation: Identifiable {
        let id = UUID()
        var initialStep: OnboardingFlow.Step
        var allowDismiss: Bool
    }

    private var showsImmichTab: Bool {
        environment.isConfigured || environment.settings.immichTabEnabled
    }

    private struct SettingsSnapshot: Equatable {
        var serverURLText: String
        var apiKey: String?
        var keepCurrentMonthFresh: Bool
        var wifiOnly: Bool
        var autoSync: Bool

        @MainActor
        init(_ settings: SettingsStore) {
            serverURLText = settings.serverURLText
            apiKey = settings.apiKey
            keepCurrentMonthFresh = settings.keepCurrentMonthFresh
            wifiOnly = settings.wifiOnly
            autoSync = settings.autoSync
        }
    }

    var body: some View {
        Group {
            if showsImmichTab {
                TabView(selection: $selectedTab) {
                    localTabContent
                        .tabItem {
                            Label("Local", systemImage: "photo.on.rectangle.angled")
                        }
                        .tag(AppTab.local)
                        .accessibilityIdentifier("tab.local")

                    immichTabContent
                        .tabItem {
                            Label("Immich", systemImage: "server.rack")
                        }
                        .tag(AppTab.immich)
                        .accessibilityIdentifier("tab.immich")
                }
                .tint(Theme.violet)
            } else {
                // Pure Local-only mode: no empty Immich tab bar cluttering the screen.
                localTabContent
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .environment(\.openMonth, OpenMonthAction { month, source, start in
            monthLaunch = MonthLaunch(month: month, source: source, start: start)
        })
        .fullScreenCover(item: $monthLaunch) { launch in
            CullView(
                order: [],
                source: launch.source,
                onOpenDeleteReview: launch.source == .local
                    ? { localPath.append(.deleteReview) }
                    : nil,
                month: (launch.month, launch.start)
            )
            .environment(environment)
            // The viewer paints its own black and thins it on a pull down, so Home shows through.
            .presentationBackground(.clear)
        }
        .onChange(of: monthLaunch?.id) { old, new in
            // Back from culling: the panel's counts moved.
            guard old != nil, new == nil else { return }
            Task {
                await localModel?.refresh()
                await model?.refresh()
            }
        }
        .task {
            if model == nil { model = HomeViewModel(environment: environment) }
            if localModel == nil { localModel = LocalHomeViewModel(environment: environment) }
            if environment.startsOnLocalTab {
                selectedTab = .local
                onboardingPresentation = nil
            } else if !onboardingDismissed && onboardingPresentation == nil {
                let needsWelcome = (!environment.isConfigured && !environment.settings.hasCompletedOnboarding)
                    || environment.forcesOnboarding
                if needsWelcome {
                    onboardingPresentation = OnboardingPresentation(
                        initialStep: environment.forcesOnboarding ? .server : .welcome,
                        allowDismiss: false
                    )
                } else if !showsImmichTab {
                    selectedTab = .local
                }
            }
        }
        // First-run welcome guide & setup flow (also reopenable from Settings).
        .fullScreenCover(item: $onboardingPresentation) { presentation in
            OnboardingFlow(
                model: model,
                initialStep: presentation.initialStep,
                allowDismiss: presentation.allowDismiss,
                onChooseLocal: {
                    selectedTab = .local
                    onboardingDismissed = true
                },
                onChooseImmich: {
                    selectedTab = .immich
                    onboardingDismissed = true
                }
            )
            .environment(environment)
            .preferredColorScheme(environment.settings.appearance.colorScheme)
        }
        .onChange(of: onboardingPresentation?.id) { old, new in
            if old != nil && new == nil {
                onboardingDismissed = true
                Task {
                    await localModel?.refresh()
                    if environment.isConfigured {
                        await model?.catchUp(forceSync: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                model: model,
                localModel: localModel,
                openWelcomeGuide: {
                    showingSettings = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        onboardingPresentation = OnboardingPresentation(initialStep: .welcome, allowDismiss: true)
                    }
                },
                openImmichSetup: {
                    showingSettings = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        onboardingPresentation = OnboardingPresentation(initialStep: .server, allowDismiss: true)
                    }
                }
            )
            .environment(environment)
            .preferredColorScheme(environment.settings.appearance.colorScheme)
            .formSheetSizing()
        }
        .onChange(of: showingSettings) { _, isShowing in
            if isShowing {
                settingsSnapshot = SettingsSnapshot(environment.settings)
                return
            }
            let changed = settingsSnapshot != SettingsSnapshot(environment.settings)
            settingsSnapshot = nil
            Task {
                if changed {
                    environment.serverHealth.reset()
                    await environment.serverHealth.check()
                }
                if environment.isConfigured {
                    await model?.catchUp(forceSync: changed)
                }
                await localModel?.refresh()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // Trigger: the app came to the front.
                if environment.isConfigured {
                    Task { await environment.serverHealth.check() }
                    Task { await environment.pushCoordinator.push(auto: true) }
                }
            case .background:
                // Trigger: the app went to the pocket. Hearts leave before it sleeps.
                if environment.isConfigured {
                    environment.backgroundPush.appDidEnterBackground()
                }
            default:
                break
            }
        }
    }

    // MARK: - Local Tab

    @ViewBuilder
    private var localTabContent: some View {
        if let localModel {
            if sizeClass == .regular {
                LocalHomeSplitView(model: localModel, path: $localPath, openSettings: { showingSettings = true }) { route in
                    localDestination(route, model: localModel)
                }
            } else {
                NavigationStack(path: $localPath) {
                    LocalHomeView(
                        model: localModel,
                        openSettings: { showingSettings = true },
                        onNavigate: { localPath.append($0) }
                    )
                    .navigationDestination(for: LocalRoute.self) { route in
                        localDestination(route, model: localModel)
                    }
                }
                .tint(Theme.violet)
                .environment(\.popToHome, { localPath.removeAll() })
                .onChange(of: localPath) { _, current in
                    if current.isEmpty {
                        Task { await localModel.refresh() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func localDestination(_ route: LocalRoute, model: LocalHomeViewModel) -> some View {
        switch route {
        case .grid(let month):
            GridScreen(
                month: month,
                source: .local,
                onOpenDeleteReview: { localPath.append(.deleteReview) }
            )
            .environment(environment)
        case .deleteReview:
            LocalDeleteReviewView(model: model)
                .environment(environment)
        case .screenshots:
            LocalScreenshotsView(model: model, onOpenDeleteReview: { localPath.append(.deleteReview) })
                .environment(environment)
        }
    }

    // MARK: - Immich Tab

    @ViewBuilder
    private var immichTabContent: some View {
        if sizeClass == .regular {
            regularWidthContent
        } else {
            compactContent
        }
    }

    /// iPhone and a narrow iPad column: the one NavigationStack with Home at its root.
    @ViewBuilder
    private var compactContent: some View {
        if let model {
            navigationStack(model)
        }
    }

    /// The iPad layout: ribbon and panel in the sidebar, the selected month's Grid beside them.
    /// Slide Over and a narrow split turn the size class compact and land in `compactContent`.
    @ViewBuilder
    var regularWidthContent: some View {
        if let model {
            HomeSplitView(model: model, path: $path, openSettings: { showingSettings = true }) { route in
                destination(route, model: model)
            }
        }
    }

    private func navigationStack(_ model: HomeViewModel) -> some View {
        NavigationStack(path: $path) {
            HomeView(model: model, openSettings: { showingSettings = true })
                .navigationDestination(for: Route.self) { route in
                    destination(route, model: model)
                }
        }
        .tint(Theme.violet)
        .environment(\.navigate, NavigateAction { path.append($0) })
        .environment(\.popToHome, { path.removeAll() })
    }

    /// The one table from a route to its screen; the iPad split view calls it too. The Grid gets
    /// the HomeViewModel so an empty month can offer its download in place.
    @ViewBuilder
    private func destination(_ route: Route, model: HomeViewModel) -> some View {
        switch route {
        case .grid(let month):
            GridScreen(month: month)
                .environment(model)
                .environment(environment)
        case .storage:
            // Home's own dialog belongs to the screen underneath, so the pushed screen raises
            // the blocked-discard question itself.
            StorageView(model: model, presentsBlockedDiscard: true)
                .environment(environment)
        case .log:
            LogView(model: model)
        case .conflicts:
            ConflictsView()
                .environment(environment)
        }
    }
}
