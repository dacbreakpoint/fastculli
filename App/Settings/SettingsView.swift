import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Where a row inside the Settings sheet pushes to. The sheet carries its own NavigationStack, so
/// Method, Storage, Log, Conflicts and Permissions get a "Settings" back button while "Done"
/// still closes the lot.
enum SettingsRoute: Hashable {
    case method
    case permissions
    case storage
    case log
    case conflicts
    case acknowledgements
}

/// Everything the app was told, in one sheet: the server, the sync rules, how culling reads your
/// taps, the Grid, and what is on this device.
struct SettingsView: View {
    /// Home's view model, so Storage and the Log read the numbers Home already has. Nil until
    /// RootView hands it over; Settings then makes its own rather than showing blanks.
    var model: HomeViewModel?
    var localModel: LocalHomeViewModel? = nil
    var openWelcomeGuide: (() -> Void)? = nil
    var openImmichSetup: (() -> Void)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var path: [SettingsRoute] = []
    @State private var ownModel: HomeViewModel?
    @State private var keyDraft = ""
    @State private var replacingKey = false
    @State private var testing = false
    @State private var testIsSlow = false
    @State private var result: Result<ConnectionReport, any Error>?
    @State private var showingImmichHeartSync = false

    private var active: HomeViewModel? { model ?? ownModel }

    private var showsImmichSettings: Bool {
        environment.isConfigured || environment.settings.immichTabEnabled
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header

                    // 1. On This Device (Apple Photos)
                    SettingsSectionHeader(
                        title: "On this \(deviceWord)",
                        subtitle: "Apple Photos library — direct access, no extra preview copies",
                        symbol: "photo.on.rectangle.angled"
                    )
                    localPhotosCard

                    // 2. Immich Server & Sync
                    SettingsSectionHeader(
                        title: "Immich Server",
                        subtitle: showsImmichSettings
                            ? "Offline preview culling & heart sync — strictly non-destructive"
                            : "Optional self-hosted photo archive",
                        symbol: "server.rack"
                    )
                    if showsImmichSettings {
                        serverCard
                        if environment.isConfigured {
                            heartSyncCard
                        }
                        downloadsCard
                        lettingGoCard
                        SettingsNote(
                            "Removing previews deletes only the previews. Your hearts, the sync history and the "
                                + "log stay, and the month keeps its progress."
                        )
                        deviceCard
                    } else {
                        immichOptionalCard
                    }

                    // 3. Culling & App (Shared)
                    SettingsSectionHeader(
                        title: "Culling & App",
                        subtitle: showsImmichSettings
                            ? "Shared across Local and Immich"
                            : "How culling, the grid, and the app look",
                        symbol: "sparkles"
                    )
                    cullingCard
                    gridCard
                    appearanceCard
                    aboutCard

                    SettingsNote(
                        showsImmichSettings
                            ? "For Immich, FastCulli reads previews and writes only the favourite flag — it never deletes, trashes, archives, uploads or touches albums. In the Local tab, flagged photos move to Apple Photos' Recently Deleted only after you review and confirm."
                            : "FastCulli reads your Apple Photos library directly on this \(deviceWord). Nothing is uploaded, and photos marked for deletion move to Recently Deleted only after you review and confirm."
                    )
                    .padding(.top, 18)
                }
                .padding(.bottom, 36)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Settings")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SettingsRoute.self) { destination($0) }
        }
        .tint(Theme.violet)
        .task {
            guard model == nil, ownModel == nil else { return }
            let own = HomeViewModel(environment: environment)
            ownModel = own
            await own.refresh()
        }
        .sheet(isPresented: $showingImmichHeartSync) {
            ImmichFavoriteSyncSheet(
                cachedLocalAssets: localModel?.snapshot.assets,
                onSynced: {
                    Task { await localModel?.refresh() }
                }
            )
            .environment(environment)
            .preferredColorScheme(environment.settings.appearance.colorScheme)
            .formSheetSizing()
        }
        .accessibilityIdentifier("settings")
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Settings")
                .scaledFont(26, design: .serif)
                .foregroundStyle(Theme.ink)
            Spacer()
            Button {
                dismiss()
            } label: {
                Text("Done")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(Theme.violet)
                    .frame(minWidth: 56, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.done")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    // MARK: - Local Photos

    private var localPhotosCard: some View {
        let status = localModel?.authorization ?? environment.localLibrary.authorizationStatus()
        return SettingsCard("Apple Photos") {
            SettingsRow {
                SettingsLabel("Photos access")
                Text(localAccessLabel(status))
                    .foregroundStyle(status.canReadPhotos ? Theme.ok : Theme.muted)
            }
            if status == .denied || status == .restricted {
                SettingsSeparator()
                Button {
                    #if canImport(UIKit)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    #endif
                } label: {
                    SettingsRow {
                        Text("Open iOS Settings")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.violet)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var heartSyncCard: some View {
        SettingsCard("Heart & Review Sync") {
            SettingsRow {
                SettingsLabel(
                    "Default heart direction",
                    note: "Always additive — never removes hearts on either side"
                )
                Picker("", selection: bind(\.heartSyncDirection)) {
                    ForEach(HeartSyncDirection.allCases) { item in
                        Text(item.shortTitle).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.violet)
                .accessibilityIdentifier("settings.heartSyncDirection")
            }
            SettingsSeparator()
            Button {
                showingImmichHeartSync = true
            } label: {
                SettingsRow {
                    SettingsLabel(
                        "Sync hearts now",
                        note: "Choose direction and time range before scanning"
                    )
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.syncImmichHearts")
            SettingsSeparator()
            SettingsRow {
                SettingsLabel(
                    "Mark Immich-culled photos as looked at",
                    note: "Includes past & future photos reviewed or marked done in Immich (offline, reversible — leave off if you still want to review them for deletion)"
                )
                toggle(
                    bind(\.syncImmichReviewedToLocal),
                    label: "Mark Immich-culled photos as looked at",
                    identifier: "settings.syncImmichReviewed"
                )
            }
        }
    }

    private func localAccessLabel(_ status: LocalAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "Full access"
        case .limited: return "Limited"
        case .notDetermined: return "Not requested"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        }
    }

    // MARK: - Immich (Optional for Local-only users)

    private var immichOptionalCard: some View {
        SettingsCard {
            Button {
                if let openImmichSetup {
                    openImmichSetup()
                } else {
                    environment.settings.immichTabEnabled = true
                }
            } label: {
                SettingsRow {
                    SettingsLabel(
                        "Connect an Immich server",
                        note: "Cull remote Immich months offline and sync favourites back to Photos"
                    )
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.setupImmich")
        }
    }

    // MARK: - Server

    private var serverCard: some View {
        SettingsCard("Server") {
            SettingsRow {
                TextField("https://photos.example.com", text: bind(\.serverURLText))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .scaledFont(13)
                    .foregroundStyle(Theme.ink)
                    .tint(Theme.violet)
                    .accessibilityIdentifier("settings.serverURL")
            }
            SettingsSeparator()
            apiKeyRow
            SettingsSeparator()
            testRow
        }
    }

    private var apiKeyRow: some View {
        SettingsRow {
            if let masked = environment.settings.maskedAPIKey, !replacingKey {
                SettingsLabel("API key")
                Text(masked)
                    .foregroundStyle(Theme.muted)
                Button("Replace") {
                    keyDraft = ""
                    replacingKey = true
                }
                .buttonStyle(.plain)
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(Theme.violet)
            } else {
                SecureField("API key", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scaledFont(13)
                    .tint(Theme.violet)
                    .accessibilityIdentifier("settings.apiKey")
                Button(keyIsBlank ? "Cancel" : "Save") {
                    if keyIsBlank {
                        replacingKey = false
                    } else {
                        environment.settings.setAPIKey(keyDraft)
                        keyDraft = ""
                        replacingKey = false
                        result = nil
                    }
                }
                .buttonStyle(.plain)
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(keyIsBlank && environment.settings.apiKey == nil ? Theme.faint : Theme.violet)
                .disabled(keyIsBlank && environment.settings.apiKey == nil)
                .accessibilityIdentifier("settings.saveKey")
            }
        }
    }

    private var keyIsBlank: Bool {
        keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var testRow: some View {
        Button {
            Task { await test() }
        } label: {
            SettingsRow {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Test connection")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.violet)
                        if testing {
                            ProgressView().controlSize(.mini).tint(Theme.violet)
                        }
                        Spacer(minLength: 0)
                    }
                    if testing && testIsSlow {
                        Text(
                            environment.network.status.usesVPN
                                ? "Taking longer than usual — waiting for your server to respond…"
                                : "Taking longer than usual — no VPN is active. Is Tailscale or your VPN connected?"
                        )
                        .scaledFont(11.5)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.testSlowHint")
                    }
                    resultLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .disabled(testing)
        .accessibilityIdentifier("settings.testConnection")
    }

    @ViewBuilder
    private var resultLine: some View {
        switch result {
        case .none:
            EmptyView()
        case .success(let report):
            VStack(alignment: .leading, spacing: 2) {
                Text(successLine(report))
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.ok)
                if let note = report.note {
                    Text(note)
                        .scaledFont(11)
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("settings.testResult.success")
        case .failure(let error):
            VStack(alignment: .leading, spacing: 2) {
                Text(message(for: error))
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.conflict)
                if (error as? ImmichError)?.isTransport == true, !environment.network.status.usesVPN {
                    Text("No VPN is active. If your domain routes through Tailscale or a VPN, turn it on and try again.")
                        .scaledFont(11)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("settings.testResult.failure")
        }
    }

    private func successLine(_ report: ConnectionReport) -> String {
        var line = "Immich \(report.version.description)"
        if let name = report.userName { line += " · signed in as \(name)" }
        return line
    }

    private func test() async {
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
        do {
            result = .success(try await ConnectionTester.run(client: environment.makeClient()))
        } catch {
            result = .failure(error)
        }
    }

    private func message(for error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Downloads

    /// What comes onto this device on its own. The current month is the only month FastCulli ever
    /// picks by itself; every other month is picked on Home.
    private var downloadsCard: some View {
        SettingsCard("Downloads") {
            SettingsRow {
                SettingsLabel(
                    "Keep this month fresh",
                    note: "New photos of the current month download on their own"
                )
                toggle(
                    bind(\.keepCurrentMonthFresh),
                    label: "Keep this month fresh",
                    identifier: "settings.keepFresh"
                )
            }
            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Look for new photos when the app opens", note: autoSyncNote)
                toggle(
                    bind(\.autoSync),
                    label: "Look for new photos when the app opens",
                    identifier: "settings.autoSync"
                )
            }
            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Previews over Wi-Fi only", note: "Hearts push on cellular too")
                toggle(bind(\.wifiOnly), label: "Previews over Wi-Fi only", identifier: "settings.wifiOnly")
                    // Off on cellular is a way to the server that was not there a moment ago.
                    .onChange(of: environment.settings.wifiOnly) { _, _ in
                        environment.syncCoordinator.wifiOnlyChanged()
                    }
            }
        }
    }

    // MARK: - Letting go

    private var lettingGoCard: some View {
        SettingsCard("Letting go") {
            SettingsRow {
                SettingsLabel(
                    "Tidy up on its own",
                    note: "A month's previews are removed on their own once it is fully looked "
                        + "at and every verdict is on Immich"
                )
                toggle(
                    bind(\.autoDiscard),
                    label: "Tidy up on its own",
                    identifier: "settings.autoDiscard"
                )
            }
        }
    }

    private var autoSyncNote: String {
        environment.settings.autoSync
            ? "At most every \(Int(AutoSyncPolicy.minimumInterval / 60)) minutes"
            : "Nothing comes down until you ask for it on Home"
    }

    // MARK: - Culling

    private var cullingCard: some View {
        SettingsCard("Culling") {
            NavigationLink(value: SettingsRoute.method) {
                SettingsRow {
                    SettingsLabel("Method")
                    Text(methodTitle).foregroundStyle(Theme.muted)
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.cullingMethod")

            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Mirror zones for the left hand")
                toggle(
                    bind(\.mirrorZones),
                    label: "Mirror zones for the left hand",
                    identifier: "settings.mirrorZones"
                )
            }
            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Zone guide at the start of a session")
                toggle(
                    bind(\.showZoneGuide),
                    label: "Zone guide at the start of a session",
                    identifier: "settings.zoneGuide"
                )
            }
            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Verdict trail")
                toggle(bind(\.showVerdictTrail), label: "Verdict trail", identifier: "settings.verdictTrail")
            }
        }
    }

    private var methodTitle: String {
        environment.settings.cullingMethodOverride?.title ?? "Follow this device"
    }

    // MARK: - Grid

    private var gridCard: some View {
        SettingsCard("Grid") {
            SettingsRow {
                SettingsLabel("Columns on this \(deviceWord)")
                Picker("", selection: columnBinding) {
                    ForEach(Array(GridGrouping.columnRange(regularWidth: regularWidth)), id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.violet)
                .accessibilityLabel("Columns on this \(deviceWord)")
                .accessibilityIdentifier("settings.columns")
            }
            SettingsSeparator()
            SettingsRow {
                SettingsLabel("Square cells")
                toggle(bind(\.squareCells), label: "Square cells", identifier: "settings.squareCells")
            }
        }
    }

    private var regularWidth: Bool { sizeClass == .regular }

    private var columnBinding: Binding<Int> {
        regularWidth ? bind(\.gridColumnsRegular) : bind(\.gridColumnsCompact)
    }

    // MARK: - Appearance

    private var appearanceCard: some View {
        SettingsCard("Look") {
            SettingsRow {
                SettingsLabel("Appearance")
                Picker("", selection: bind(\.appearance)) {
                    ForEach(AppearancePreference.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.violet)
                .accessibilityLabel("Appearance")
                .accessibilityIdentifier("settings.appearance")
            }
        }
    }

    // MARK: - On this device

    private var deviceCard: some View {
        SettingsCard("On this device") {
            NavigationLink(value: SettingsRoute.storage) {
                SettingsRow {
                    SettingsLabel("Storage")
                    Text(ByteText.short(active?.previewBytesOnDevice ?? 0))
                        .foregroundStyle(Theme.muted)
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.openStorage")

            SettingsSeparator()
            NavigationLink(value: SettingsRoute.log) {
                SettingsRow {
                    SettingsLabel("Log")
                    Text(entriesText)
                        .foregroundStyle(Theme.muted)
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.openLog")

            SettingsSeparator()
            NavigationLink(value: SettingsRoute.conflicts) {
                SettingsRow {
                    SettingsLabel("Conflicts")
                    Text(conflictCount > 0 ? "\(conflictCount)" : "None")
                        .scaledFont(13, weight: conflictCount > 0 ? .semibold : .regular)
                        .foregroundStyle(conflictCount > 0 ? Theme.conflict : Theme.muted)
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.openConflicts")
        }
    }

    private var entriesText: String {
        let count = active?.log.count ?? 0
        return "\(count) entr\(count == 1 ? "y" : "ies")"
    }

    private var conflictCount: Int { active?.totals.conflicts ?? 0 }

    // MARK: - About

    private var aboutCard: some View {
        SettingsCard("About") {
            SettingsRow {
                SettingsLabel(versionText)
            }
            if let openWelcomeGuide {
                SettingsSeparator()
                Button(action: openWelcomeGuide) {
                    SettingsRow {
                        SettingsLabel("Welcome guide")
                        SettingsChevron()
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.welcomeGuide")
            }
            if showsImmichSettings {
                SettingsSeparator()
                NavigationLink(value: SettingsRoute.permissions) {
                    SettingsRow {
                        SettingsLabel("Permissions this key needs")
                        SettingsChevron()
                    }
                }
                .buttonStyle(.plain)
            }
            SettingsSeparator()
            NavigationLink(value: SettingsRoute.acknowledgements) {
                SettingsRow {
                    SettingsLabel("Acknowledgements")
                    SettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.acknowledgements")
            if showsImmichSettings, !environment.isConfigured {
                SettingsSeparator()
                Button {
                    environment.settings.immichTabEnabled = false
                } label: {
                    SettingsRow {
                        Text("Hide Immich tab (Local only)")
                            .scaledFont(13, weight: .medium)
                            .foregroundStyle(Theme.muted)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.hideImmichTab")
            }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destination(_ route: SettingsRoute) -> some View {
        switch route {
        case .method:
            MethodPicker()
                .environment(environment)
        case .permissions:
            PermissionsView()
        case .storage:
            if let active {
                // Home raises the blocked-discard dialog for its own panel, but it is behind this
                // sheet, so the screen inside the sheet raises its own.
                StorageView(model: active, presentsBlockedDiscard: true)
                    .environment(environment)
            }
        case .log:
            if let active {
                LogView(model: active)
            }
        case .conflicts:
            ConflictsView()
                .environment(environment)
        case .acknowledgements:
            AcknowledgementsView()
        }
    }

    // MARK: - Plumbing

    /// A binding straight onto the settings store, so a row does not have to carry state of its own.
    private func bind<Value>(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Value>) -> Binding<Value> {
        Binding(
            get: { environment.settings[keyPath: keyPath] },
            set: { environment.settings[keyPath: keyPath] = $0 }
        )
    }

    private func toggle(_ isOn: Binding<Bool>, label: String, identifier: String) -> some View {
        Toggle("", isOn: isOn)
            .labelsHidden()
            .tint(Theme.violet)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    private var deviceWord: String {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "device"
        #endif
    }
}

/// The open-source code FastCulli ships with, and the licence text each one asks to be shown.
struct AcknowledgementsView: View {
    private struct Package: Identifiable {
        let name: String
        let url: String
        let license: String
        var id: String { name }
    }

    private static let packages = [
        Package(
            name: "GRDB.swift",
            url: "https://github.com/groue/GRDB.swift",
            license: """
            Copyright (C) 2015-2025 Gwendal Roué
            
            Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
            
            The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
            
            THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            """
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OpsTitle("Acknowledgements", sentence: "FastCulli is built with this open-source code.")
                ForEach(Self.packages) { package in
                    SettingsCard(package.name) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(package.url)
                                .scaledFont(12)
                                .foregroundStyle(Theme.violetInk)
                                .textSelection(.enabled)
                            Text(package.license)
                                .scaledFont(11.5)
                                .foregroundStyle(Theme.muted)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.bottom, 28)
        }
        .opsScreen()
    }
}

/// The four permissions the API key needs, and the one it must not have.
struct PermissionsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OpsTitle("Permissions", sentence: "What the API key has to be allowed to do.")
                SettingsCard {
                    ForEach(Array(SettingsStore.requiredPermissions.enumerated()), id: \.element) { index, permission in
                        if index > 0 { SettingsSeparator() }
                        SettingsRow {
                            Text(permission)
                                .scaledFont(13, design: .monospaced)
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "checkmark")
                                .scaledFont(12, weight: .semibold)
                                .foregroundStyle(Theme.violet)
                        }
                    }
                }
                SettingsNote(
                    "Create the key without asset.delete. FastCulli only reads previews and writes "
                        + "the favourite flag."
                )
                .padding(.top, 10)
            }
            .padding(.bottom, 28)
        }
        .opsScreen()
    }
}
