import SwiftUI
import UIKit

/// Step 3: which months to start with. The ribbon Home draws, in picking mode over the counter's
/// hollow bars: every month from the first photo on the server to today, tap one to pick it, tap
/// it again to drop it.
///
/// Nothing is written until the download is asked for, so "Later" leaves the app with no picked
/// month at all. The current month is picked to start with when "Keep this month fresh" is on,
/// which is the default.
struct MonthsStep: View {
    var model: HomeViewModel?
    var draft: OnboardingDraft
    /// The months are picked and the first download has been asked for: the cover goes away and
    /// Home takes over.
    var onFinish: () -> Void

    @Environment(AppEnvironment.self) private var environment

    /// The months tapped so far, in tap order. Home's view model only hears about them when the
    /// download starts.
    @State private var picked: [MonthKey] = []
    @State private var counts: [MonthCount] = []
    @State private var counting = true
    @State private var starting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Which months first?")
                    .font(Theme.monthTitle(26))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                Text("Your Immich server has photos in these months. Nothing is on this \(deviceWord) yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                MonthRibbon(onboardingCounts: counts, today: today, picked: picked, onToggle: toggle)
                    .padding(.top, 12)

                caption
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                estimate
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                wifiRow
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                heartSyncRow
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { footer }
        .task { await prepare() }
        .sensoryFeedback(.selection, trigger: picked)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.step.3")
    }

    // MARK: - Pieces

    @ViewBuilder
    private var caption: some View {
        if counting {
            Text("Counting the months on your server…")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
        } else if picked.isEmpty {
            Text("Tap a month to pick it. Recent ones first works well.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
        } else {
            Text("Tap more months to add them, tap again to drop one.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.violet)
        }
    }

    private var estimate: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let photos = pickedPhotos {
                Text("\(Plural.photos(photos)) · about \(ByteText.short(estimateBytes))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.violet)
                Text(storageLine)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                if !assessment.fits {
                    Text("That is \(ByteText.short(assessment.shortfallBytes)) more than there is room for. Pick fewer months.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.conflict)
                        .lineSpacing(1)
                }
            } else if picked.isEmpty {
                Text("No month picked yet.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("Pick the months you want to cull first. You can pick more on Home at any time.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            } else {
                Text("Starting with \(pickedTitle).")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("FastCulli counts the months as soon as it can reach the server, then says how much this comes to.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var wifiRow: some View {
        @Bindable var settings = environment.settings

        return Toggle(isOn: $settings.wifiOnly) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Previews over Wi-Fi only")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                Text("Previews wait for Wi-Fi; hearts push on any network.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            }
        }
        .tint(Theme.violet)
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        .accessibilityIdentifier("onboarding.wifiOnly")
    }

    private var heartSyncRow: some View {
        @Bindable var settings = environment.settings

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Keep hearts in sync with Apple Photos")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text("Additive only — never removes hearts or downloads photos.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
            }
            Picker("Heart sync", selection: $settings.heartSyncDirection) {
                Text("Off").tag(HeartSyncDirection.off)
                Text("Immich → Phone").tag(HeartSyncDirection.immichToPhotos)
                Text("Both ways").tag(HeartSyncDirection.bothWays)
            }
            .pickerStyle(.segmented)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        .accessibilityIdentifier("onboarding.heartSync")
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(downloadTitle, action: start)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(starting || picked.isEmpty || !assessment.fits)
                .accessibilityIdentifier("onboarding.download")

            Button("Later", action: later)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .disabled(starting)
                .accessibilityIdentifier("onboarding.later")

            Text(environment.settings.wifiOnly
                 ? "Over Wi-Fi only. Previews, never originals."
                 : "Previews, never originals.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Theme.paper)
    }

    // MARK: - The months, and what the pick comes to

    private var today: MonthKey { environment.dateSource.currentMonth }

    private func toggle(_ month: MonthKey) {
        if let index = picked.firstIndex(of: month) {
            picked.remove(at: index)
        } else {
            picked.append(month)
        }
    }

    /// The photos in the picked months, as far as the counts reach; nil while none is known.
    private var pickedPhotos: Int? {
        let known = picked.compactMap { month in
            counts.first { $0.key == month }?.serverCount
        }
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    private var estimateBytes: Int {
        guard let photos = pickedPhotos else { return 0 }
        if let model { return model.estimateBytes(forPhotos: photos) }
        return Estimator.estimate(assetCount: photos, samples: Self.noSamples).bytes
    }

    private var assessment: StorageAssessment {
        StorageAssessment(
            estimateBytes: estimateBytes,
            freeBytes: environment.space.freeBytes,
            reserveBytes: environment.space.reserveBytes
        )
    }

    /// "Uses 319 MB of 41.2 GB free · 2 GB stays in reserve"
    private var storageLine: String {
        "Uses \(ByteText.short(estimateBytes)) of \(ByteText.short(assessment.freeBytes)) free · \(ByteText.short(assessment.reserveBytes)) stays in reserve"
    }

    /// "3 months", or the month's own name when there is only one.
    private var pickedTitle: String {
        if picked.count == 1, let month = picked.first { return MonthText.long(month) }
        return "\(picked.count) months"
    }

    private var downloadTitle: String {
        guard !picked.isEmpty else { return "Pick a month first" }
        if picked.count == 1, let photos = pickedPhotos, photos > 0 {
            return "Download \(Plural.photos(photos))"
        }
        return "Download \(pickedTitle)"
    }

    private var deviceWord: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
    }

    /// Before a single preview has come down there is nothing to measure, so the estimate falls
    /// back to the spec's constants.
    private static let noSamples = SizeSamples(
        id: SizeSamples.singletonId,
        previewCount: 0,
        previewBytes: 0,
        thumbnailCount: 0,
        thumbnailBytes: 0
    )

    // MARK: - Counting the months

    private func prepare() async {
        // "Keep this month fresh" is on by default, and then the current month is the one the
        // app would download on its own anyway: it starts picked.
        if picked.isEmpty, environment.settings.keepCurrentMonthFresh {
            picked = [today]
        }
        defer { counting = false }
        do {
            let client = try draft.makeClient(environment)
            // The current month's Scope has to exist first: the counter writes a picked month's
            // count into its Scope, and today's column is drawn from it.
            await model?.ensureCurrentMonth()

            let repository = environment.repository
            let counter = MonthCounter(
                client: client,
                repository: repository,
                dateSource: environment.dateSource
            )
            try await counter.run(online: environment.network.status.online)
            counts = try await countedMonths(repository: repository)
        } catch {
            // A server that cannot be counted leaves the columns hollow. The months can still be
            // picked, and Home counts again on its own.
            await environment.repository.log(
                .warn,
                "Counting the months for the first pick failed: \(describe(error))"
            )
        }
    }

    /// Every month whose size is known, from both places a count can land: the cache the counter
    /// fills, and the Scope of a picked month.
    private func countedMonths(repository: Repository) async throws -> [MonthCount] {
        let now = environment.dateSource.now()
        var byMonth: [MonthKey: MonthCount] = [:]
        for row in try await repository.monthCounts() {
            byMonth[row.key] = row
        }
        for summary in try await repository.scopeSummaries() {
            guard let total = summary.serverCount ?? (summary.assetCount > 0 ? summary.assetCount : nil) else {
                continue
            }
            byMonth[summary.key] = MonthCount(month: summary.key, serverCount: total, countedAt: now)
        }
        return Array(byMonth.values)
    }

    // MARK: - The first download

    private func start() {
        guard !starting, !picked.isEmpty else { return }
        starting = true
        let chosen = picked
        Task {
            // Now the app is configured: the address and the key are kept, and the picked months
            // get their Scopes.
            draft.save(to: environment)
            for month in chosen { model?.pick(month) }
            onFinish()
            // Walk the picked months and bring their previews down, under one summary line in
            // the log; every later sync takes the same pass.
            await model?.downloadPicked()
        }
    }

    /// "Later": Home, with nothing picked and nothing downloading. The server and the key are
    /// kept, so the app is configured and a month can be picked on Home whenever.
    private func later() {
        guard !starting else { return }
        draft.save(to: environment)
        onFinish()
    }

    private func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
