import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Sheet that lets the user choose direction (`Immich → Phone`, `Both ways`, or `Phone → Immich`)
/// and time range (defaulting to Last 3 months for ~1–2 s scans), then previews matched thumbnails
/// and applies only additive hearts (`isFavorite = true`) with zero deletions or downloads.
struct ImmichFavoriteSyncSheet: View {
    var month: MonthKey? = nil
    var cachedLocalAssets: [LocalAssetMetadata]? = nil
    var onSynced: (() -> Void)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var authorization: LocalAuthorizationStatus = .notDetermined
    @State private var phase: Phase = .preflight
    @State private var direction: HeartSyncDirection = .immichToPhotos
    @State private var scope: HeartSyncScope = .lastThreeMonths
    @State private var selectedPhotoIds: Set<String> = []
    @State private var selectedImmichIds: Set<String> = []
    @State private var applying = false
    @State private var scanTask: Task<Void, Never>?
    @State private var scanIsSlow = false
    @State private var slowHintTask: Task<Void, Never>?

    private enum Phase: Equatable {
        case needsPermission
        case preflight
        case scanning(String)
        case ready(HeartSyncPlan)
        case done(HeartSyncEngine.ApplyResult, HeartSyncPlan)
        case failed(String)
    }

    private var columns: Int { sizeClass == .regular ? 5 : 3 }

    private var title: String {
        if let month {
            return "Sync \(MonthText.name(month)) hearts"
        }
        return "Sync Hearts"
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .needsPermission:
                    permissionBody
                case .preflight:
                    preflightBody
                case .scanning(let status):
                    scanningBody(status)
                case .ready(let plan):
                    if plan.totalToApply == 0 {
                        upToDateBody(plan)
                    } else {
                        previewBody(plan)
                    }
                case .done(let result, let plan):
                    doneBody(result: result, plan: plan)
                case .failed(let message):
                    errorBody(message)
                }
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        scanTask?.cancel()
                        dismiss()
                    }
                    .foregroundStyle(Theme.violetInk)
                    .accessibilityIdentifier("syncHearts.close")
                }
            }
        }
        .tint(Theme.violet)
        .onAppear { configureInitialState() }
        .onDisappear {
            scanTask?.cancel()
            slowHintTask?.cancel()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("syncHearts.sheet")
    }

    // MARK: - Phases

    private var permissionBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(authorization == .notDetermined ? "Allow Photos access first" : "Photos access is off")
                .scaledFont(26, design: .serif)
                .foregroundStyle(Theme.ink)
            Text("FastCulli needs access to Apple Photos to match your favourites against photos already on this \(DeviceWord.current). Nothing is downloaded or deleted.")
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)

            if authorization == .notDetermined {
                Button("Allow Photos access") {
                    Task {
                        authorization = await environment.localLibrary.requestAuthorization()
                        if authorization.canReadPhotos {
                            phase = .preflight
                        }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 6)
                .accessibilityIdentifier("syncHearts.requestAccess")
            } else {
                Button("Open iOS Settings") {
                    #if canImport(UIKit)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    #endif
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 6)
            }
            Spacer()
        }
        .padding(20)
    }

    private var preflightBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Match hearts between Apple Photos and Immich")
                        .scaledFont(22, design: .serif)
                        .foregroundStyle(Theme.ink)
                    Text("Always additive: existing hearts are never removed, and photos only on Immich are never downloaded to this \(DeviceWord.current).")
                        .scaledFont(13.5)
                        .foregroundStyle(Theme.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Direction picker
                VStack(alignment: .leading, spacing: 10) {
                    Text("Direction")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.muted)
                        .textCase(.uppercase)

                    Picker("Direction", selection: $direction) {
                        ForEach(HeartSyncDirection.activeCases) { item in
                            Text(item.shortTitle).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("syncHearts.direction")

                    Text(directionExplanation)
                        .scaledFont(12.5)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .panel()

                // Scope picker
                VStack(alignment: .leading, spacing: 10) {
                    Text("Time range")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.muted)
                        .textCase(.uppercase)

                    if let month {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar")
                                .foregroundStyle(Theme.violetInk)
                            Text(MonthText.long(month))
                                .scaledFont(15, weight: .semibold)
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            Text("Selected month")
                                .scaledFont(12)
                                .foregroundStyle(Theme.muted)
                        }
                    } else {
                        Picker("Time range", selection: $scope) {
                            ForEach(HeartSyncScope.allCases) { item in
                                Text(item.shortTitle).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("syncHearts.scope")

                        Text(scope == .allTime
                             ? "Clamped to the dates of photos on this \(DeviceWord.current) and matched in small time clusters — never downloads full libraries."
                             : "Clamped to photos on this \(DeviceWord.current) and matched in small time clusters — usually finishes in 1–2 seconds.")
                            .scaledFont(12.5)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .panel()

                Button {
                    startScan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                        Text("Scan for matching hearts")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("syncHearts.scan")
            }
            .padding(20)
        }
    }

    private func scanningBody(_ status: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(Theme.violet)
            Text(status)
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("syncHearts.progress")
            Text("Metadata only — no photos are downloaded.")
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
            if scanIsSlow {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "clock")
                        .scaledFont(13, weight: .medium)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 1)
                    Text(
                        environment.network.status.usesVPN
                            ? "Taking longer than usual — waiting for your Immich server to respond."
                            : "Taking longer than usual — no VPN is active. If your Immich domain routes through Tailscale or a VPN, turn it on."
                    )
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1))
                .padding(.top, 4)
                .accessibilityIdentifier("syncHearts.slowHint")
                .transition(.opacity)
            }
            Button("Cancel") {
                scanTask?.cancel()
                slowHintTask?.cancel()
                scanIsSlow = false
                phase = .preflight
            }
            .buttonStyle(.plain)
            .scaledFont(13, weight: .semibold)
            .foregroundStyle(Theme.violetInk)
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewBody(_ plan: HeartSyncPlan) -> some View {
        let totalSelected = selectedPhotoIds.count + selectedImmichIds.count
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(totalSelected)")
                                .scaledFont(40, design: .serif)
                                .foregroundStyle(Theme.violetInk)
                            Text(totalSelected == 1 ? "heart ready to sync" : "hearts ready to sync")
                                .scaledFont(16, weight: .semibold)
                                .foregroundStyle(Theme.ink)
                        }
                        Text(summaryLine(for: plan))
                            .scaledFont(13)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("syncHearts.summary")
                        Text("Additive only — tap any thumbnail to exclude it.")
                            .scaledFont(12.5)
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 2)
                    }
                    .panel()

                    if !plan.toHeartInPhotos.isEmpty {
                        sectionHeader(
                            title: "To heart in Apple Photos",
                            count: selectedPhotoIds.count,
                            total: plan.toHeartInPhotos.count
                        )
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                            spacing: 8
                        ) {
                            ForEach(plan.toHeartInPhotos) { item in
                                let selected = selectedPhotoIds.contains(item.id)
                                SyncPreviewCell(
                                    assetId: item.localAsset.id,
                                    month: item.localAsset.month,
                                    selected: selected
                                ) {
                                    if selected {
                                        selectedPhotoIds.remove(item.id)
                                    } else {
                                        selectedPhotoIds.insert(item.id)
                                    }
                                }
                                .accessibilityIdentifier("syncHearts.cell.\(item.id)")
                            }
                        }
                    }

                    if !plan.toHeartOnImmich.isEmpty {
                        sectionHeader(
                            title: "To heart on Immich",
                            count: selectedImmichIds.count,
                            total: plan.toHeartOnImmich.count
                        )
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                            spacing: 8
                        ) {
                            ForEach(plan.toHeartOnImmich) { item in
                                let selected = selectedImmichIds.contains(item.id)
                                SyncPreviewCell(
                                    assetId: item.localAsset.id,
                                    month: item.localAsset.month,
                                    selected: selected
                                ) {
                                    if selected {
                                        selectedImmichIds.remove(item.id)
                                    } else {
                                        selectedImmichIds.insert(item.id)
                                    }
                                }
                                .accessibilityIdentifier("syncHearts.immichCell.\(item.id)")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        Task { await apply(plan) }
                    } label: {
                        HStack(spacing: 8) {
                            if applying {
                                ProgressView().tint(.white).controlSize(.small)
                            } else {
                                Image(systemName: "heart.fill")
                            }
                            Text(applyButtonTitle)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(applying || totalSelected == 0)
                    .accessibilityIdentifier("syncHearts.apply")

                    if !selectedPhotoIds.isEmpty {
                        Text("Apple Photos will ask once to confirm the batch.")
                            .scaledFont(12)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .background(Theme.paper.shadow(color: Theme.ink.opacity(0.06), radius: 6, y: -2))
            }
        }
    }

    private func sectionHeader(title: String, count: Int, total: Int) -> some View {
        HStack {
            Text(title)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.ink)
            Spacer()
            Text("\(count) of \(total)")
                .scaledFont(12, weight: .medium)
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 2)
    }

    private func upToDateBody(_ plan: HeartSyncPlan) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Theme.ok)
            Text("Already up to date")
                .scaledFont(22, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("syncHearts.upToDate")
            Text(upToDateDetail(plan))
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                if month == nil && scope != .allTime {
                    Button("Scan all time") {
                        scope = .allTime
                        startScan()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .frame(maxWidth: 280)
            .padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func doneBody(result: HeartSyncEngine.ApplyResult, plan: HeartSyncPlan) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "heart.circle.fill")
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(Theme.violet)
            Text(doneHeadline(result))
                .scaledFont(22, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("syncHearts.done")
            if plan.notOnDeviceCount > 0 {
                Text("\(Plural.photos(plan.notOnDeviceCount)) on Immich aren't in this \(DeviceWord.current)'s gallery and were skipped.")
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            Button("Done") { dismiss() }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 220)
                .padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBody(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(Theme.conflict)
            Text("Could not reach Immich")
                .scaledFont(20, weight: .semibold)
                .foregroundStyle(Theme.ink)
            Text(message)
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            if !environment.network.status.usesVPN {
                Text("No VPN is active — if your Immich domain routes through Tailscale or a home VPN, turn it on and try again.")
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button("Change scope") {
                    phase = .preflight
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("Try again") {
                    startScan()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .frame(maxWidth: 280)
            .padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func configureInitialState() {
        let saved = environment.settings.heartSyncDirection
        direction = saved == .off ? .immichToPhotos : saved
        scope = environment.settings.heartSyncScope
        authorization = environment.localLibrary.authorizationStatus()
        phase = authorization.canReadPhotos ? .preflight : .needsPermission
    }

    private func startScan() {
        environment.settings.heartSyncDirection = direction
        if month == nil {
            environment.settings.heartSyncScope = scope
        }
        scanTask?.cancel()
        slowHintTask?.cancel()
        scanIsSlow = false
        phase = .scanning("Starting scan…")
        slowHintTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            if case .scanning = self.phase {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.scanIsSlow = true
                }
            }
        }
        let chosenDirection = direction
        let chosenScope = scope
        let chosenMonth = month
        let cached = cachedLocalAssets
        let today = environment.dateSource.currentMonth

        scanTask = Task {
            defer {
                slowHintTask?.cancel()
                scanIsSlow = false
            }
            do {
                let client = try environment.makeClient()
                let engine = HeartSyncEngine(
                    client: client,
                    library: environment.localLibrary,
                    database: environment.database
                )
                let plan = try await engine.scan(
                    direction: chosenDirection,
                    scope: chosenScope,
                    explicitMonth: chosenMonth,
                    today: today,
                    cachedLocalAssets: cached
                ) { status in
                    Task { @MainActor in
                        if case .scanning = self.phase {
                            self.phase = .scanning(status)
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                selectedPhotoIds = Set(plan.toHeartInPhotos.map(\.id))
                selectedImmichIds = Set(plan.toHeartOnImmich.map(\.id))
                phase = .ready(plan)
            } catch is CancellationError {
                phase = .preflight
            } catch {
                let text = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
                phase = .failed(text)
            }
        }
    }

    private func apply(_ plan: HeartSyncPlan) async {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        do {
            let client = try environment.makeClient()
            let engine = HeartSyncEngine(
                client: client,
                library: environment.localLibrary,
                database: environment.database
            )
            let result = try await engine.apply(
                plan,
                selectedPhotoIds: selectedPhotoIds,
                selectedImmichIds: selectedImmichIds
            )
            onSynced?()
            phase = .done(result, plan)
        } catch {
            let text = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
            phase = .failed(text)
        }
    }

    // MARK: - Copy Helpers

    private var directionExplanation: String {
        switch direction {
        case .immichToPhotos, .off:
            return "Hearts matching photos already on this \(DeviceWord.current) that you hearted on Immich."
        case .bothWays:
            return "Any photo hearted on either Immich or this \(DeviceWord.current) gets hearted on the other side."
        case .photosToImmich:
            return "Hearts matching photos on Immich that you hearted in Apple Photos on this \(DeviceWord.current)."
        }
    }

    private var applyButtonTitle: String {
        if applying { return "Saving hearts…" }
        let p = selectedPhotoIds.count
        let i = selectedImmichIds.count
        if p > 0 && i > 0 {
            return "Heart \(p) in Photos & \(i) on Immich"
        }
        if p > 0 {
            return "Heart \(Plural.photos(p)) in Photos"
        }
        return "Heart \(Plural.photos(i)) on Immich"
    }

    private func doneHeadline(_ result: HeartSyncEngine.ApplyResult) -> String {
        if result.heartedInPhotos > 0 && result.heartedOnImmich > 0 {
            return "Hearted \(result.heartedInPhotos) in Photos and \(result.heartedOnImmich) on Immich"
        }
        if result.heartedInPhotos > 0 {
            return "Hearted \(Plural.photos(result.heartedInPhotos)) in Photos"
        }
        return "Hearted \(Plural.photos(result.heartedOnImmich)) on Immich"
    }

    private func summaryLine(for plan: HeartSyncPlan) -> String {
        var parts: [String] = [plan.scopeLabel]
        let already = plan.alreadyHeartedInPhotosCount + plan.alreadyHeartedOnImmichCount
        if already > 0 {
            parts.append("\(already) already matched")
        }
        if plan.notOnDeviceCount > 0 {
            parts.append("\(plan.notOnDeviceCount) only on Immich")
        }
        if plan.notOnImmichCount > 0 {
            parts.append("\(plan.notOnImmichCount) only on device")
        }
        if plan.ambiguousCount > 0 {
            parts.append("\(plan.ambiguousCount) burst ties skipped")
        }
        return parts.joined(separator: " · ")
    }

    private func upToDateDetail(_ plan: HeartSyncPlan) -> String {
        var parts: [String] = []
        if plan.alreadyHeartedInPhotosCount > 0 {
            parts.append("\(Plural.photos(plan.alreadyHeartedInPhotosCount)) matched on this \(DeviceWord.current) already hearted.")
        }
        if plan.alreadyHeartedOnImmichCount > 0 {
            parts.append("\(Plural.photos(plan.alreadyHeartedOnImmichCount)) already hearted on Immich.")
        }
        if plan.notOnDeviceCount > 0 {
            parts.append("\(Plural.photos(plan.notOnDeviceCount)) on Immich aren't on this \(DeviceWord.current).")
        }
        return parts.isEmpty ? "Nothing new to sync in \(plan.scopeLabel.lowercased())." : parts.joined(separator: " ")
    }
}

private struct SyncPreviewCell: View {
    let assetId: String
    let month: MonthKey
    let selected: Bool
    var onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ThumbnailView(
                        assetId: assetId,
                        month: month,
                        size: .thumbnail,
                        maxPixel: 260,
                        source: .local,
                        contentMode: .fill
                    )
                    .opacity(selected ? 1 : 0.4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? Theme.violet : Theme.greyBar, lineWidth: selected ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: selected ? "heart.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(selected ? Theme.violet : .white.opacity(0.85))
                        .background(Circle().fill(.black.opacity(0.45)))
                        .padding(5)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(MonthText.short(month))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(5)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(MonthText.long(month)), \(selected ? "selected" : "excluded")")
    }
}
