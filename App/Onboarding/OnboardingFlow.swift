import SwiftUI

/// What has been typed so far, and the one way the steps reach the server with it.
///
/// Nothing is written to settings until onboarding finishes. `AppEnvironment.makeClient` reads
/// the address and the key out of settings, and a configured settings store is exactly what
/// RootView watches to decide whether onboarding is still needed: leaving them there would pull
/// the cover away in the middle of step 2. So the two values are put in place, the client is
/// built, and they are taken straight back out, with nothing awaited in between, so no screen
/// update ever sees a half-finished setup.
struct OnboardingDraft: Equatable {
    var serverURL = ""
    var apiKey = ""

    var parsedURL: URL? {
        try? ImmichClient.normalize(serverURL: serverURL)
    }

    @MainActor
    func makeClient(_ environment: AppEnvironment) throws -> ImmichClient {
        let settings = environment.settings
        let previousURL = settings.serverURLText
        let previousKey = settings.apiKey
        settings.serverURLText = serverURL
        settings.setAPIKey(apiKey)
        defer {
            settings.serverURLText = previousURL
            settings.setAPIKey(previousKey)
        }
        return try environment.makeClient()
    }

    /// The end of onboarding: keep the address and put the key in the Keychain.
    @MainActor
    func save(to environment: AppEnvironment) {
        environment.settings.serverURLText = serverURL
        environment.settings.setAPIKey(apiKey)
        environment.settings.immichTabEnabled = true
        environment.settings.hasCompletedOnboarding = true
    }

    /// Skipping keeps the address, because it is worth nothing to anybody but takes typing back.
    @MainActor
    func saveServerURL(to environment: AppEnvironment) {
        environment.settings.serverURLText = serverURL
    }
}

/// First-run welcome guide & setup flow: opens on `WelcomeStep` so new users can choose pure
/// on-device Apple Photos culling (`LocalSetupStep`) with no Immich server required, OR walk the
/// three-step Immich setup (`ServerStep` → `KeyStep` → `MonthsStep`).
struct OnboardingFlow: View {
    /// Home's view model. The last Immich step picks months and starts the first download through it.
    var model: HomeViewModel?
    /// Where to open the flow: `.welcome` on first launch or "Show welcome guide", `.server` when
    /// opened from Settings -> "Connect an Immich server".
    var initialStep: Step = .welcome
    /// True when reopened from Settings after onboarding was already finished, so Close is shown.
    var allowDismiss = false
    /// Called when the user completes the Local Photos path.
    var onChooseLocal: (() -> Void)? = nil
    /// Called when the user finishes or skips into the Immich path.
    var onChooseImmich: (() -> Void)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step
    @State private var draft = OnboardingDraft()
    @State private var connection: ConnectionOutcome?

    init(
        model: HomeViewModel? = nil,
        initialStep: Step = .welcome,
        allowDismiss: Bool = false,
        onChooseLocal: (() -> Void)? = nil,
        onChooseImmich: (() -> Void)? = nil
    ) {
        self.model = model
        self.initialStep = initialStep
        self.allowDismiss = allowDismiss
        self.onChooseLocal = onChooseLocal
        self.onChooseImmich = onChooseImmich
        _step = State(initialValue: initialStep)
    }

    enum Step: Equatable {
        case welcome
        case localSetup
        case server
        case key
        case months

        var immichStepNumber: Int? {
            switch self {
            case .server: return 1
            case .key: return 2
            case .months: return 3
            case .welcome, .localSetup: return nil
            }
        }

        var name: String {
            switch self {
            case .welcome: return "Welcome"
            case .localSetup: return "Local Photos"
            case .server: return "Server"
            case .key: return "Key"
            case .months: return "Months"
            }
        }
    }

    enum ConnectionOutcome: Equatable {
        case ok(headline: String, note: String)
        case failed(reason: String)
    }

    static let stepCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 8)

            steps
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Theme.paper.ignoresSafeArea())
        .task {
            if draft.serverURL.isEmpty { draft.serverURL = environment.settings.serverURLText }
            if draft.apiKey.isEmpty { draft.apiKey = environment.settings.apiKey ?? "" }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding")
    }

    // MARK: - Chrome

    private var header: some View {
        HStack {
            if let number = step.immichStepNumber {
                (Text("Step \(number) of \(Self.stepCount) · ")
                    + Text(step.name).foregroundStyle(Theme.violet))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .kerning(0.2)
            } else {
                Text(step.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.violet)
                    .kerning(0.2)
            }

            Spacer()

            if canGoBack {
                Button("Back", action: back)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.violet)
            } else if allowDismiss {
                Button("Close") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.violet)
            }
        }
        .frame(height: 30)
    }

    private var canGoBack: Bool {
        switch step {
        case .welcome: return false
        case .localSetup: return true
        case .server: return initialStep == .welcome
        case .key, .months: return true
        }
    }

    @ViewBuilder
    private var steps: some View {
        switch step {
        case .welcome:
            WelcomeStep(
                onUseLocal: { go(to: .localSetup) },
                onUseImmich: { go(to: .server) }
            )
            .transition(.opacity)
        case .localSetup:
            LocalSetupStep(
                onFinish: {
                    environment.settings.hasCompletedOnboarding = true
                    if !environment.isConfigured {
                        environment.settings.immichTabEnabled = false
                    }
                    onChooseLocal?()
                    dismiss()
                }
            )
            .transition(.opacity)
        case .server:
            ServerStep(
                serverURL: $draft.serverURL,
                onContinue: { go(to: .key) },
                onUseLocal: { go(to: .localSetup) },
                onSkip: {
                    draft.saveServerURL(to: environment)
                    environment.settings.hasCompletedOnboarding = true
                    environment.settings.immichTabEnabled = true
                    onChooseImmich?()
                    dismiss()
                }
            )
            .transition(.opacity)
        case .key:
            KeyStep(
                draft: $draft,
                connection: $connection,
                onContinue: { go(to: .months) }
            )
            .transition(.opacity)
        case .months:
            MonthsStep(
                model: model,
                draft: draft,
                onFinish: {
                    environment.settings.hasCompletedOnboarding = true
                    environment.settings.immichTabEnabled = true
                    onChooseImmich?()
                    dismiss()
                }
            )
            .transition(.opacity)
        }
    }

    // MARK: - Moving between steps

    private func go(to next: Step) {
        withAnimation(.snappy(duration: 0.2)) { step = next }
    }

    private func back() {
        switch step {
        case .welcome:
            break
        case .localSetup, .server:
            go(to: .welcome)
        case .key:
            go(to: .server)
        case .months:
            go(to: .key)
        }
    }
}
