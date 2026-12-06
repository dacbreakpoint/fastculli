import SwiftUI

/// Step 1: where Immich lives. One field, because nothing else can be answered before it.
struct ServerStep: View {
    @Binding var serverURL: String
    var onContinue: () -> Void
    var onUseLocal: (() -> Void)? = nil
    var onSkip: () -> Void

    @FocusState private var editing: Bool

    /// Continue stays dead until the text is something the client can build a URL from, so the
    /// key step never tests against a typo.
    private var parses: Bool {
        (try? ImmichClient.normalize(serverURL: serverURL)) != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Where is your Immich?")
                    .font(Theme.monthTitle(26))
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 6)

                Text("FastCulli downloads previews of the months you pick, lets you heart them with your thumbs, and sends only the favourite flags back. It never deletes anything.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .padding(.top, 6)

                TextField("https://photos.example.com", text: $serverURL)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                    .tint(Theme.violet)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.continue)
                    .focused($editing)
                    .onSubmit { if parses { onContinue() } }
                    .padding(.vertical, 11)
                    .padding(.horizontal, 14)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Theme.violet, lineWidth: editing ? 2 : 0)
                    }
                    .padding(.top, 12)
                    .accessibilityIdentifier("onboarding.serverURL")

                Text("The address you open Immich at, including https://")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { footer }
        .task {
            // There is one field and nothing to read first, so the keyboard comes up by itself.
            // The short wait lets the cover finish presenting: focus set during the transition
            // is dropped.
            try? await Task.sleep(for: .milliseconds(400))
            editing = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.step.1")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Continue", action: onContinue)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!parses)
                .accessibilityIdentifier("onboarding.continue")

            if let onUseLocal {
                Button("Use Local Photos instead", action: onUseLocal)
                    .buttonStyle(SecondaryButtonStyle(fills: true))
                    .accessibilityIdentifier("onboarding.useLocal")
            }

            Button("Skip for now", action: onSkip)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("onboarding.skip")

            Text("Previews only. Originals never leave the server.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Theme.paper)
    }
}
