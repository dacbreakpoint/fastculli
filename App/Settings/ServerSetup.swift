import SwiftUI

/// The server URL, the API key and the connection test, as Form sections.
///
/// Settings uses it to change a connection that already exists; onboarding asks the same two
/// questions its own way. Both say the same thing about them, because the words live here.
struct ServerSetupSections: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var keyDraft = ""
    @State private var testing = false
    @State private var result: Result<ConnectionReport, any Error>?

    var body: some View {
        @Bindable var settings = environment.settings

        Section {
            TextField("https://photos.example.com", text: $settings.serverURLText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
                .foregroundStyle(Theme.ink)
                .tint(Theme.violet)
                .accessibilityIdentifier("settings.serverURL")
        } header: {
            Text("Server")
        } footer: {
            Text("The address you open Immich at, including https://.")
        }

        Section {
            if let masked = settings.maskedAPIKey, keyDraft.isEmpty {
                LabeledContent("Saved key", value: masked)
                Button("Replace key", role: .destructive) {
                    settings.setAPIKey(nil)
                    result = nil
                }
                .foregroundStyle(Theme.conflict)
            } else {
                SecureField("API key", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Theme.ink)
                    .tint(Theme.violet)
                    .accessibilityIdentifier("settings.apiKey")
                Button("Save key") {
                    settings.setAPIKey(keyDraft)
                    keyDraft = ""
                    result = nil
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                .foregroundStyle(Theme.violet)
                .accessibilityIdentifier("settings.saveKey")
            }
        } header: {
            Text("API key")
        } footer: {
            Text("In Immich: Account · API keys · New API key. Stored in this device's Keychain and never shown again in full.")
        }

        Section {
            Button {
                Task { await test() }
            } label: {
                HStack {
                    Text("Test connection")
                    Spacer()
                    if testing {
                        ProgressView().tint(Theme.muted)
                    }
                }
            }
            .disabled(testing)
            .foregroundStyle(Theme.violet)
            .accessibilityIdentifier("settings.testConnection")

            if let result {
                switch result {
                case .success(let report):
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Immich \(report.version.description)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.ok)
                        if let name = report.userName {
                            Text("Signed in as \(name)")
                                .font(.footnote)
                                .foregroundStyle(Theme.muted)
                        }
                        if let note = report.note {
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .accessibilityIdentifier("settings.testResult.success")
                case .failure(let error):
                    Label(message(for: error), systemImage: "xmark.octagon.fill")
                        .foregroundStyle(Theme.conflict)
                        .accessibilityIdentifier("settings.testResult.failure")
                }
            }
        } header: {
            Text("Connection")
        }

        Section {
            ForEach(SettingsStore.requiredPermissions, id: \.self) { permission in
                Label(permission, systemImage: "checkmark")
                    .font(.callout)
                    .foregroundStyle(Theme.ink)
            }
        } header: {
            Text("Permissions this key needs")
        } footer: {
            Text("""
                Create the key without asset.delete. FastCulli only reads previews and writes the \
                favourite flag: it never deletes, trashes, archives, uploads or touches albums.
                """)
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            let client = try environment.makeClient()
            result = .success(try await ConnectionTester.run(client: client))
        } catch {
            result = .failure(error)
        }
    }

    private func message(for error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
