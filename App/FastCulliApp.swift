import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct FastCulliApp: App {
    @State private var environment: AppEnvironment

    init() {
        let environment = AppEnvironment.live()
        _environment = State(initialValue: environment)
        // Before the app finishes launching, or iOS will not hand the refresh task over. The
        // UI tests run against the in-process fake and never go to the background.
        if !ProcessInfo.processInfo.arguments.contains("-FastCulliUITest") {
            environment.backgroundPush.register()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
                // On the window, so sheets and covers follow the pinned appearance too. The
                // viewer draws its own black and does not care.
                .preferredColorScheme(environment.settings.appearance.colorScheme)
                .onAppear {
                    AppearanceApplier.apply(environment.settings.appearance)
                }
                .onChange(of: environment.settings.appearance) { _, appearance in
                    AppearanceApplier.apply(appearance)
                }
        }
    }
}

extension AppearancePreference {
    /// nil hands the choice back to the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    #if canImport(UIKit)
    var uiUserInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
    #endif
}

/// Applies the selected appearance at the `UIWindow` level so already-presented modal sheets
/// (such as Settings) and UIKit-backed controls switch Light / Dark / System instantaneously in
/// lockstep with the background screen.
@MainActor
enum AppearanceApplier {
    static func apply(_ appearance: AppearancePreference) {
        #if canImport(UIKit)
        let style = appearance.uiUserInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
        #endif
    }
}
