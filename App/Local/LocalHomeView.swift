import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The Local tab's Home screen: culls still photos directly from the user's on-device Apple
/// Photos library with the same ribbon, calm panel, and staged-batch workflow (apply hearts in
/// one transaction, review & delete flagged photos in one transaction).
struct LocalHomeView: View {
    let model: LocalHomeViewModel
    var openSettings: () -> Void
    var onNavigate: (LocalRoute) -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openMonth) private var openMonth

    @State private var showingImmichHeartSync = false
    private let barHeight: CGFloat = 170
    private var showsList: Bool { dynamicTypeSize.isAccessibilitySize && model.authorization.canReadPhotos }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LocalTopBar(model: model, openSettings: openSettings)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .id("local.top")

                    if model.authorization.canReadPhotos {
                        authorizedBody(proxy: proxy)
                    } else {
                        permissionCard
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                    }
                }
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Local")
        .refreshable { await model.refresh() }
        .task { await model.appear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.refresh() }
            }
        }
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
    private func authorizedBody(proxy: ScrollViewProxy) -> some View {
        if model.authorization == .limited {
            LimitedAccessBanner()
                .padding(.horizontal, 16)
                .padding(.top, 10)
        }

        if !showsList {
            ribbon
        }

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

        Group {
            if model.hasLoaded && model.snapshot.totalPhotos == 0 {
                emptyLibraryCard
            } else {
                LocalMonthPanel(
                    month: model.selectedMonth,
                    summary: model.summary(for: model.selectedMonth),
                    onCull: { openMonth(model.selectedMonth, source: .local, from: $0) },
                    onGrid: { onNavigate(.grid(model.selectedMonth)) },
                    onMarkDone: { Task { await model.markDone(model.selectedMonth) } },
                    onReopen: { Task { await model.reopen(model.selectedMonth) } },
                    onRefresh: { Task { await model.refresh() } }
                )
                .skeleton(!model.hasLoaded)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)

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
            .padding(.top, 18)
            .padding(.bottom, showsList ? 0 : 48)

        if showsList {
            MonthList(
                model: model.ribbon,
                selected: model.selectedMonth,
                isPicking: false,
                onSelect: { month in
                    model.select(month)
                    withAnimation { proxy.scrollTo("local.top", anchor: .top) }
                },
                onPick: { _ in },
                onTogglePick: { _ in }
            )
            .skeleton(!model.hasLoaded)
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
    }

    @ViewBuilder
    private var ribbon: some View {
        if !model.hasLoaded {
            tuned(MonthRibbon(onboardingCounts: MonthCount.placeholders(today: model.today), today: model.today))
                .padding(.top, 10)
                .skeleton(true)
        } else {
            tuned(MonthRibbon(
                model: model.ribbon,
                selected: model.selectedMonth,
                isPicking: false,
                identifierPrefix: "local.ribbon",
                onSelect: { model.select($0) }
            ))
            .padding(.top, 10)
        }
    }

    private func tuned(_ ribbon: MonthRibbon) -> MonthRibbon {
        var ribbon = ribbon
        ribbon.barHeight = barHeight
        ribbon.showsLocalGlyph = false
        return ribbon
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.authorization == .notDetermined ? "Cull your iPhone photos" : "Photos access is off")
                .scaledFont(28, design: .serif)
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("local.permission.title")

            Text(permissionSentence)
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .padding(.top, 8)
                .accessibilityIdentifier("local.permission.sentence")

            if model.authorization == .notDetermined {
                Button("Allow Photos access") {
                    Task { await model.requestAuthorization() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 16)
                .accessibilityIdentifier("local.requestAccess")
            } else {
                Button("Open iOS Settings") {
                    openSystemSettings()
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 16)
                .accessibilityIdentifier("local.openSystemSettings")
            }

            Text("Everything stays on this \(DeviceWord.current). Nothing is uploaded, and deletions always show a preview first.")
                .scaledFont(12.5)
                .foregroundStyle(Theme.muted)
                .padding(.top, 12)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("local.permissionCard")
    }

    private var permissionSentence: String {
        switch model.authorization {
        case .notDetermined:
            return "Browse your on-device library by month, heart keepers with one thumb and move on with the other, and flag unwanted shots to review and delete in one batch."
        case .denied, .restricted:
            return "Allow Photos access in iOS Settings so FastCulli can read your months, save favourites, and move flagged shots to Recently Deleted."
        default:
            return ""
        }
    }

    private var emptyLibraryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No still photos found")
                .scaledFont(24, design: .serif)
                .foregroundStyle(Theme.ink)
            Text("FastCulli culls still images from your Apple Photos library. Take a photo or grant access to more photos in Settings.")
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
        }
        .panel()
        .accessibilityIdentifier("local.emptyLibrary")
    }

    private func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }
}

// MARK: - Shared Local Home Pieces

struct LocalTopBar: View {
    let model: LocalHomeViewModel
    var openSettings: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        badge
                        Spacer(minLength: 4)
                        settingsButton
                    }
                    eyebrow
                }
            } else {
                HStack(spacing: 8) {
                    eyebrow
                    Spacer(minLength: 4)
                    badge
                    settingsButton
                }
            }
        }
        .frame(minHeight: 36)
    }

    private var eyebrow: some View {
        eyebrowText
            .scaledFont(13, weight: .semibold)
            .foregroundStyle(Theme.muted)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
            .accessibilityLabel(model.eyebrow)
            .accessibilityIdentifier("local.eyebrow")
    }

    private var eyebrowText: Text {
        let parts = model.eyebrowParts
        var text = Text(parts.lead)
        if let accent = parts.accent { text = text + Text(accent).foregroundStyle(Theme.violetInk) }
        return text
    }

    private var badge: some View {
        HStack(spacing: 5) {
            Image(systemName: "photo.on.rectangle.angled")
                .scaledFont(12, weight: .medium)
            Text(model.authorization == .limited ? "Limited" : "On device")
                .scaledFont(12.5, weight: .medium)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.panel, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1))
        .fixedSize()
        .accessibilityIdentifier("local.sourceChip")
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "gearshape")
                .scaledFont(18, weight: .medium)
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("local.settings")
    }
}

/// Strips for pending deletions and pending heart changes, shown only when there is work waiting.
/// When both are non-empty they share one compact card so the Month Panel stays above the fold.
struct LocalActionStrips: View {
    let model: LocalHomeViewModel
    var onOpenDeleteReview: () -> Void

    var body: some View {
        let deletions = model.snapshot.flaggedForDeletion.count
        let deletionBytes = model.snapshot.flaggedForDeletionBytes
        let pendingHearts = model.snapshot.pendingFavoriteCount

        if deletions > 0 && pendingHearts > 0 {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "trash.fill")
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(Theme.conflict)
                        .frame(width: 24, height: 24)
                        .background(Theme.conflict.opacity(0.12), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Plural.photos(deletions)) to delete")
                            .scaledFont(13.5, weight: .semibold)
                            .foregroundStyle(Theme.ink)
                        if deletionBytes > 0 {
                            Text("About \(ByteText.short(deletionBytes)) · Recently Deleted")
                                .scaledFont(12)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Review", action: onOpenDeleteReview)
                        .buttonStyle(.plain)
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(Theme.conflict)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.conflict.opacity(0.12), in: Capsule())
                        .accessibilityIdentifier("local.reviewDelete")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("local.deleteStrip")

                Rectangle()
                    .fill(Theme.ink.opacity(0.07))
                    .frame(height: 1)
                    .padding(.leading, 46)

                HStack(spacing: 10) {
                    Image(systemName: "heart.fill")
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(Theme.violetInk)
                        .frame(width: 24, height: 24)
                        .background(Theme.violet.opacity(0.12), in: Circle())
                        .accessibilityHidden(true)
                    Text("\(Plural.changes(pendingHearts)) not saved yet")
                        .scaledFont(13.5, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 4)
                    Button(model.applyingHearts ? "Saving…" : "Save") {
                        Task { await model.applyPendingFavorites() }
                    }
                    .buttonStyle(.plain)
                    .disabled(model.applyingHearts)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.violetInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.violet.opacity(0.12), in: Capsule())
                    .accessibilityIdentifier("local.applyHearts")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("local.heartsStrip")
            }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1))
            .padding(.top, 12)
        } else if deletions > 0 {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.conflict)
                    .frame(width: 26, height: 26)
                    .background(Theme.panel, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Plural.photos(deletions)) marked for deletion")
                        .scaledFont(13.5, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    Text(deletionBytes > 0
                         ? "About \(ByteText.short(deletionBytes)) · moves to Recently Deleted"
                         : "Moves to Recently Deleted after you confirm")
                        .scaledFont(12)
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                Button("Review", action: onOpenDeleteReview)
                    .buttonStyle(.plain)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.conflict)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.panel, in: Capsule())
                    .accessibilityIdentifier("local.reviewDelete")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.conflict.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.conflict.opacity(0.22), lineWidth: 1))
            .padding(.top, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("local.deleteStrip")
        } else if pendingHearts > 0 {
            HStack(spacing: 10) {
                Image(systemName: "heart.fill")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.violetInk)
                    .frame(width: 26, height: 26)
                    .background(Theme.panel, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Plural.changes(pendingHearts)) not saved to Photos yet")
                        .scaledFont(13.5, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    Text("Saves in one batch so iOS only asks once")
                        .scaledFont(12)
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                Button(model.applyingHearts ? "Saving…" : "Save") {
                    Task { await model.applyPendingFavorites() }
                }
                .buttonStyle(.plain)
                .disabled(model.applyingHearts)
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.violetInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.panel, in: Capsule())
                .accessibilityIdentifier("local.applyHearts")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.queueStrip, in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("local.heartsStrip")
        }
    }
}

struct LocalNoticeStrip: View {
    let text: String
    let isError: Bool

    var body: some View {
        Text(text)
            .scaledFont(13)
            .foregroundStyle(isError ? Theme.conflict : Theme.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.strip, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1))
            .accessibilityIdentifier("local.status")
    }
}

struct LimitedAccessBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("Limited Photos access")
                .scaledFont(12.5, weight: .medium)
                .foregroundStyle(Theme.muted)
            Spacer(minLength: 4)
            Button("Choose more photos") {
                presentPicker()
            }
            .buttonStyle(.plain)
            .scaledFont(12.5, weight: .semibold)
            .foregroundStyle(Theme.violetInk)
            .accessibilityIdentifier("local.chooseMorePhotos")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.strip, in: RoundedRectangle(cornerRadius: 12))
    }

    private func presentPicker() {
        #if canImport(UIKit)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
        #endif
    }
}

struct LocalRibbonLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            swatch(Theme.violet, "hearts")
            swatch(Theme.paleViolet, "looked at")
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.violet)
                Text("culled")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.muted)
    }

    private func swatch(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 10, height: 10)
            Text(title)
        }
    }
}

struct LocalScreenshotsQuickCard: View {
    let count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Theme.violetInk)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean up screenshots · \(count)")
                        .scaledFont(14, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    Text("Quick-cull screenshots and batch-delete the clutter")
                        .scaledFont(12.5)
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: Theme.ink.opacity(0.04), radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("local.screenshotsCard")
    }
}

struct LocalImmichSyncCard: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.violetInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync hearts with Immich")
                        .scaledFont(14, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    Text("Choose direction & time range · additive only")
                        .scaledFont(12.5)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: Theme.ink.opacity(0.04), radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("local.syncImmichHearts")
    }
}

struct LocalFooterLine: View {
    let model: LocalHomeViewModel
    var onOpenDeleteReview: () -> Void

    var body: some View {
        let flagged = model.snapshot.flaggedForDeletion.count
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Still images from Apple Photos · no previews copied")
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if flagged > 0 {
                Text("·").foregroundStyle(Theme.muted).accessibilityHidden(true)
                Button("Review \(flagged) to delete", action: onOpenDeleteReview)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.conflict)
                    .fontWeight(.semibold)
            }
            Spacer(minLength: 0)
        }
        .scaledFont(13)
    }
}
