import SwiftUI

/// Step 2: the API key, and the four permissions it may have. The key is proved against the
/// server before onboarding will move on, so a fresh install never reaches Home with something
/// that does not work.
struct KeyStep: View {
    @Binding var draft: OnboardingDraft
    @Binding var connection: OnboardingFlow.ConnectionOutcome?
    var onContinue: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @FocusState private var editing: Bool
    @State private var testing = false
    @State private var testIsSlow = false

    /// In the words of Immich's key dialog, in the order it lists them.
    private static let allowed = [
        "Read photos and their details",
        "View previews",
        "Change the favourite flag",
        "Read counts",
    ]

    private var connected: Bool {
        if case .ok = connection { return true }
        return false
    }

    private var failed: Bool {
        if case .failed = connection { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Paste a key that cannot delete")
                    .font(Theme.monthTitle(26))
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 6)

                Text("In Immich: Account · API keys · New API key. Tick only these four:")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .padding(.top, 6)

                permissions
                    .padding(.top, 8)

                Text("Immich calls them \(Self.permissionNames).")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
                    .padding(.top, 8)

                SecureField("API key", text: $draft.apiKey)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                    .tint(Theme.violet)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($editing)
                    .onSubmit { Task { await test() } }
                    .padding(.vertical, 11)
                    .padding(.horizontal, 14)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Theme.violet, lineWidth: editing ? 2 : 0)
                    }
                    .padding(.top, 12)
                    .accessibilityIdentifier("onboarding.apiKey")

                testButton
                    .padding(.top, 10)

                if testing && testIsSlow {
                    Text(
                        environment.network.status.usesVPN
                            ? "Taking longer than usual — waiting for your server to respond…"
                            : "Taking longer than usual — no VPN is active. Is Tailscale or your VPN connected?"
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                }

                result
                    .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { footer }
        // A key that changed is a key nobody has tested.
        .onChange(of: draft.apiKey) { _, _ in connection = nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.step.2")
    }

    // MARK: - Pieces

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.allowed, id: \.self) { title in
                row(title, ticked: true)
            }
            row("Delete or trash (leave unticked)", ticked: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ title: String, ticked: Bool) -> some View {
        HStack(spacing: 8) {
            // The one row to leave alone is drawn as an empty box, not a grey tick: a tick of any
            // colour reads as "do this too".
            Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(ticked ? Theme.violet : Theme.faint)
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(ticked ? Theme.ink : Theme.muted)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var testButton: some View {
        Button {
            Task { await test() }
        } label: {
            HStack(spacing: 8) {
                Text("Test connection")
                if testing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.ink)
                }
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(testing || draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("onboarding.testConnection")
    }

    @ViewBuilder
    private var result: some View {
        switch connection {
        case .ok(let headline, let note):
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ok)
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.testResult.success")
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 2) {
                Text(reason)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.conflict)
                Text("Check the address and that this device is on the same network or VPN. Nothing was saved.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.testResult.failure")
        case nil:
            EmptyView()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(failed ? "Fix the connection to continue" : "Continue", action: onContinue)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!connected)
                .accessibilityIdentifier("onboarding.continue")

            Text("The key goes into this device's Keychain when you finish, and nowhere else.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Theme.paper)
    }

    // MARK: - Testing the connection

    private func test() async {
        guard !testing else { return }
        testing = true
        testIsSlow = false
        let slowTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, testing else { return }
            testIsSlow = true
        }
        defer {
            slowTask.cancel()
            testIsSlow = false
            testing = false
        }
        editing = false
        do {
            let report = try await ConnectionTester.run(client: try draft.makeClient(environment))
            connection = .ok(headline: headline(for: report), note: note(for: report))
        } catch {
            connection = .failed(reason: describe(error))
        }
    }

    private func headline(for report: ConnectionReport) -> String {
        if let name = report.userName {
            return "Immich \(report.version.description) · signed in as \(name)"
        }
        return "Immich \(report.version.description) · the key works"
    }

    private func note(for report: ConnectionReport) -> String {
        report.note ?? "Stored in this device's Keychain, never shown again in full."
    }

    private func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// "asset.read, asset.view, asset.update and asset.statistics", from the one list the
    /// settings screen shows too.
    private static var permissionNames: String {
        let names = SettingsStore.requiredPermissions
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
