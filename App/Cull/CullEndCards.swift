import SwiftUI

/// The card at the end of a month: the hearts as the big number, how the sitting went, where the
/// changes stand, and the next month as the thing to do. Done stays, as the quieter way out.
struct CullEndCard: View {
    let session: CullSession
    let next: NextMonth.Pick?
    var onContinue: (MonthKey) -> Void
    /// Local mode: open the Deletion Review screen from the end card.
    var onReviewDeletions: (() -> Void)? = nil
    /// Leave the viewer and the month card behind and land on Home.
    var onDone: () -> Void
    /// Close the viewer onto the month card.
    var onClose: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @State private var discarding = false
    @State private var showingSyncToPhotos = false

    var body: some View {
        let counts = session.monthCounts
        let pace = CullPace.sentence(
            reviewed: counts.reviewed,
            total: counts.total,
            lookedAtNow: session.lookedAt.count,
            elapsed: (session.endedAt ?? environment.dateSource.now()).timeIntervalSince(session.startedAt)
        )

        ClosingCard(session: session, identifier: "cull.endCard", onClose: onClose) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(counts.favourites)")
                    .font(Theme.monthTitle(84))
                    .foregroundStyle(Theme.viewerViolet)
                Text("\(counts.favourites == 1 ? "heart" : "hearts") out of \(counts.total)")
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.top, 18)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cull.endHearts")

            Text(pace)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .lineSpacing(3)
                .padding(.top, 12)
                .accessibilityIdentifier("cull.pace")

            if session.source == .immich {
                immichEndSection
            } else {
                localEndSection
            }
        } actions: {
            if let next {
                let nextLead = session.source == .local ? "Next in Photos" : "Next on this phone"
                Text("\(nextLead): \(MonthText.name(next.month)), \(next.left) left")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, 8)
                Button("Continue with \(MonthText.name(next.month))") { onContinue(next.month) }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("cull.continue")
            }
            DoneButton(prominent: next == nil, action: onDone)
        }
    }

    @ViewBuilder
    private var immichEndSection: some View {
        let coordinator: PushCoordinator = environment.pushCoordinator
        let line = PushLine.make(
            pending: coordinator.pendingCount,
            pushing: coordinator.busy,
            network: environment.network.status
        )
        pushStrip(line, pending: coordinator.pendingCount)
            .padding(.top, 20)

        if coordinator.pendingCount == 0, session.monthCounts.favourites > 0 {
            Button {
                showingSyncToPhotos = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Also heart these in Apple Photos")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(Theme.viewerViolet)
                .padding(.top, 12)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cull.syncToPhotos")
            .sheet(isPresented: $showingSyncToPhotos) {
                ImmichFavoriteSyncSheet(month: session.currentMonth)
                    .environment(environment)
                    .formSheetSizing()
            }
        }

        removeSwitch(pending: coordinator.pendingCount, pushing: coordinator.busy)
    }

    /// Local mode end-card summary: pending hearts to save to Apple Photos, and photos marked
    /// for deletion ready to inspect & remove in one batch.
    @ViewBuilder
    private var localEndSection: some View {
        let pendingHearts = session.pendingVerdictCount
        let deletions = session.flaggedForDeletionCount

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: pendingHearts == 0 ? "checkmark.circle" : "heart.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.viewerViolet)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    if pendingHearts == 0 {
                        Text(session.localEndNote ?? "All hearts saved in Photos.")
                            .font(.system(size: 14.5))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(Plural.changes(pendingHearts)) not saved to Photos yet.")
                            .font(.system(size: 14.5))
                            .foregroundStyle(.white)
                        Text("Apple Photos will ask once to apply them together.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.6))
                        Button(session.applyingLocalChanges ? "Saving…" : "Save \(Plural.changes(pendingHearts)) to Photos") {
                            Task { await session.applyLocalFavorites() }
                        }
                        .buttonStyle(.plain)
                        .disabled(session.applyingLocalChanges)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.viewerViolet)
                        .padding(.top, 6)
                        .accessibilityIdentifier("cull.localApplyHearts")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("cull.localHeartsCard")

            if deletions > 0 {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.conflict)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Plural.photos(deletions)) marked for deletion.")
                            .font(.system(size: 14.5))
                            .foregroundStyle(.white)
                        Text("Nothing is deleted yet. Review the thumbnails before moving them to Recently Deleted.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.6))
                        if let onReviewDeletions {
                            Button("Review & delete \(Plural.photos(deletions))", action: onReviewDeletions)
                                .buttonStyle(.plain)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.conflict)
                                .padding(.top, 6)
                                .accessibilityIdentifier("cull.localReviewDelete")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.conflict.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("cull.localDeleteCard")
            }
        }
        .padding(.top, 20)
    }

    /// Where the changes stand: what waits and for what, never in a warning colour. Online with
    /// changes waiting, the push itself is offered; everywhere else the sentence says it happens
    /// on its own.
    private func pushStrip(_ line: PushLine, pending: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(line, pending: pending))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.viewerViolet)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title)
                    .font(.system(size: 14.5))
                    .foregroundStyle(.white)
                if let detail = line.detail {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
                if line.offersPush {
                    Button("Push \(Plural.changes(pending)) to Immich") {
                        Task { await environment.pushCoordinator.push() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.viewerViolet)
                    .padding(.top, 6)
                    .accessibilityIdentifier("cull.pushNow")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .overlay {
            // The sentence on its own, for VoiceOver and for the tests that read where the
            // changes stand.
            Color.clear
                .accessibilityElement()
                .accessibilityLabel(line.title)
                .accessibilityIdentifier("cull.pushState")
                .allowsHitTesting(false)
        }
    }

    private func symbol(_ line: PushLine, pending: Int) -> String {
        if pending == 0 { return "checkmark.icloud" }
        let status = environment.network.status
        if environment.pushCoordinator.busy { return "arrow.up.circle" }
        if !status.online { return "icloud.slash" }
        if status.serverUnreachable { return "server.rack" }
        return "icloud.and.arrow.up"
    }

    /// What happens to the previews is a decision in plain sight, not a surprise: the switch is
    /// Settings' "Tidy up on its own", and it reads here as what it does.
    @ViewBuilder
    private func removeSwitch(pending: Int, pushing: Bool) -> some View {
        let bytes = session.currentMonth.map { environment.fileStore.bytes(inMonth: $0) } ?? 0

        Toggle(isOn: Binding(
            get: { environment.settings.autoDiscard },
            set: { environment.settings.autoDiscard = $0 }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Remove the previews once the changes are on Immich")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Text(bytes > 0 ? "\(ByteText.short(bytes)) come back · your hearts and the log stay" : "Your hearts and the log stay")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .tint(Theme.violet)
        .padding(.top, 14)
        .accessibilityIdentifier("cull.autoRemove")

        if !environment.settings.autoDiscard {
            // Removing waits for the push: a preview with an unpushed change on it stays.
            Button {
                guard let month = session.currentMonth else { return }
                discarding = true
                Task {
                    _ = try? await DiscardEngine(
                        database: environment.database,
                        repository: environment.repository,
                        fileStore: environment.fileStore,
                        dateSource: environment.dateSource
                    ).discard(month)
                    discarding = false
                    onClose()
                }
            } label: {
                Text(pending > 0 ? "Remove previews after the push · \(ByteText.short(bytes))" : "Remove previews · \(ByteText.short(bytes))")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(pending > 0 || pushing ? 0.4 : 0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(pending > 0 || pushing || discarding || bytes == 0)
            .padding(.top, 12)
            .accessibilityIdentifier("cull.discard")
        }
    }
}

/// The card at the last photo that has arrived of a month still coming down: what is here,
/// that the rest comes on its own, and another month to cull meanwhile. Online it steps aside
/// by itself when the next previews land.
struct CullCatchUpCard: View {
    let session: CullSession
    let next: NextMonth.Pick?
    var onContinue: (MonthKey) -> Void
    var onDone: () -> Void
    var onClose: () -> Void

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let arrivals = session.arrivals ?? .none
        let month = session.currentMonth
        let hold = ArrivalLine.hold(
            downloading: month.map { environment.syncCoordinator.state.downloadingMonths.contains($0) } ?? false,
            network: environment.network.status,
            wifiOnly: environment.settings.wifiOnly
        )
        let line = ArrivalLine.make(
            month: month.map(MonthText.name) ?? "the month",
            here: arrivals.here,
            total: arrivals.total,
            hold: hold
        )

        ClosingCard(session: session, identifier: "cull.catchUp", onClose: onClose) {
            Text(line.position)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .lineSpacing(3)
                .padding(.top, 14)
                .accessibilityIdentifier("cull.catchUp.position")

            HStack(alignment: .top, spacing: 10) {
                Group {
                    if line.waiting {
                        Image(systemName: "pause.circle")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                    } else {
                        ArrivalRing(progress: arrivals.total > 0 ? Double(arrivals.here) / Double(arrivals.total) : 0)
                    }
                }
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.title)
                        .font(.system(size: 14.5))
                        .foregroundStyle(.white)
                    Text("Your \(Plural.hearts(session.heartCount)) \(session.heartCount == 1 ? "is" : "are") saved on this phone.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, 22)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cull.catchUp.arrivals")
        } actions: {
            Text(line.next)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.bottom, 8)
            if let next {
                Button(line.waiting
                       ? "Cull \(MonthText.name(next.month)) · \(next.left) left"
                       : "Cull \(MonthText.name(next.month)) meanwhile") {
                    onContinue(next.month)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("cull.continue")
            }
            DoneButton(prominent: next == nil, action: onDone)
        }
    }
}

/// What both closing cards share: the dark scrim, the month name in serif, Close top right, and
/// the actions held to the bottom where the thumb is.
private struct ClosingCard<Content: View, Actions: View>: View {
    let session: CullSession
    let identifier: String
    var onClose: () -> Void
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.viewerScrim.opacity(0.92).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                Text(session.currentMonth.map(MonthText.name) ?? "Done")
                    .font(Theme.monthTitle(44))
                    .foregroundStyle(.white)
                    .padding(.top, 64)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)

                VStack(alignment: .leading, spacing: 8) { actions }
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 26)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button("Close", action: onClose)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)
                .padding(.trailing, 18)
                .padding(.top, 10)
                .accessibilityIdentifier("cull.endDone")
        }
        .transition(.opacity)
        // Without `.contain` the card's identifier is stamped onto every button inside it and
        // hides cull.pushNow and cull.endDone from the UI tests.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// Done on the dark cards: the primary when there is no next month, otherwise the quiet one.
private struct DoneButton: View {
    let prominent: Bool
    var action: () -> Void

    var body: some View {
        Group {
            if prominent {
                Button("Done", action: action)
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button(action: action) {
                    Text("Done")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.buttonRadius))
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("cull.endHome")
    }
}

/// How much of the month has come down, as a small ring beside the sentence that says it.
private struct ArrivalRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(Theme.viewerViolet, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 17, height: 17)
        .padding(.top, 1)
        .accessibilityHidden(true)
    }
}
