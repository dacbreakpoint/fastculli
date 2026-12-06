import SwiftUI

/// Where the photo came from, and therefore what a tap means.
enum ViewerMode: Sendable, Equatable {
    /// A culling Session: the zones are live and decisions are written.
    case cull
    /// Opened from the Grid to look at: pages and zooms, decides nothing. Marking and un-marking
    /// belong to culling, so they are not reachable from here.
    case browse
}

/// What the viewer says as it opens, so you know where you are without reading a sentence.
enum CullStartHint: Sendable, Equatable {
    case none
    /// Culling from a photo picked in the Grid: a note at the top says which photo of how many,
    /// the same way Continue does.
    case pickedPhoto
}

/// Which part of a month to open straight from Home.
enum MonthStart: Sendable, Equatable {
    /// Where the month was left (see `ContinuePoint`).
    case continuing
    case fromBeginning
}

/// The culling viewer: the photo edge to edge on black, a small HUD, and whatever culling method
/// this device uses laid over the top.
struct CullView: View {
    let order: [PhotoRow]
    var startAt: String?
    var mode: ViewerMode = .cull
    var source: PhotoSource = .immich
    /// Told the id of every photo that comes on screen, so whoever presents the viewer knows where
    /// it is when a browse turns into a Session.
    var onCurrentChange: ((String) -> Void)?
    /// The month this Session walks as a whole, opened from Home. Its previews may still be
    /// coming down: the Session grows as they land, and at the last one that has arrived the
    /// catch-up card says so instead of the end card.
    var watching: MonthKey?
    /// Local mode: jump from the end card straight to the Deletion Review screen.
    var onOpenDeleteReview: (() -> Void)? = nil
    var startHint: CullStartHint = .none
    /// Opened from Home's Continue: the viewer reads the month itself and starts where it was
    /// left, so there is no card in between. `order` is ignored.
    var month: (key: MonthKey, start: MonthStart)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss
    @Environment(\.popToHome) private var popToHome

    @State private var session: CullSession?
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    /// How far the current photo has been dragged sideways. The neighbours ride along at a page's
    /// distance, so a swipe slides the next photo in the way Photos does.
    @State private var dragOffset: CGFloat = 0
    /// Which way the finger is going, decided on its first movement and held until it lifts, so
    /// a swipe that wanders cannot page and pull at once.
    @State private var panAxis: Axis?
    /// True while a drag is down; it goes false even when iOS cancels the drag without onEnded.
    @GestureState private var panning = false
    /// How far a pull-down has travelled: the photo follows and shrinks, the black thins, and past
    /// the threshold the viewer closes, the way a full-screen photo closes everywhere on iOS.
    @State private var pullOffset: CGFloat = 0
    /// Local culling only: how far an upward swipe has travelled toward flagging for deletion,
    /// as a positive distance.
    @State private var deletePullOffset: CGFloat = 0
    /// The photo just marked by a swipe, for the "Marked for deletion · Undo" line under it.
    @State private var markedNote: UUID?
    /// The undo history right after that mark: any other action changes it, and from then on
    /// the note's Undo would take back that action instead, so the note goes.
    @State private var markedUndoDepth = 0
    /// A tossed photo is flying out and not marked yet: taps and keys wait, so they cannot move
    /// on to the next photo and have the mark land on that one.
    @State private var tossInFlight = false
    /// How far up a swipe has to travel before letting go marks the photo.
    private static let deleteThreshold: CGFloat = 85
    private var deleteReady: Bool { deletePullOffset >= Self.deleteThreshold }
    /// Browsing hides the chrome on a tap, the way Photos does.
    @State private var chromeHidden = false
    /// "Hold the heart to remove it" is said once per Session, the first time a favourite the
    /// server already holds comes up, because a plain tap does nothing to it.
    @State private var holdHintSaid = false
    @State private var holdHintVisible = false
    @State private var holdHintTask: Task<Void, Never>?
    /// The month the closing cards offer next, read when the Session reaches its end.
    @State private var next: NextMonth.Pick?
    /// "Back undoes. Or tap a dot." is said once, ever: the first time the trail has a heart in it.
    @AppStorage("cull.trailHintSaid") private var trailHintSaid = false
    @State private var trailHintVisible = false
    /// The details sheet, from the info button.
    @State private var showingDetails = false
    /// Native iOS Share sheet payload (Local high-res image or Immich on-device preview).
    @State private var sharePayload: PhotoSharePayload?
    @State private var preparingShare = false
    /// The vertical drag started upwards: tossing the photo away to mark it for deletion.
    @State private var tossing = false
    /// "Continuing at photo 41 of 90", for a moment after Continue opens a month part way in.
    @State private var continuingNote: String?

    private var culling: Bool { mode == .cull }

    var body: some View {
        GeometryReader { geometry in
            let pageWidth = geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
            let pull = pullProgress(height: geometry.size.height)

            ZStack {
                Color.black.opacity(1 - pull * 0.7).ignoresSafeArea()

                if let session {
                    photo(session, size: geometry.size, pageWidth: pageWidth, pull: pull)

                    if culling {
                        CullingOverlay(session: session, size: geometry.size, zoomed: isZoomed)
                    } else {
                        browseTapLayer
                    }

                    if let asking = session.removalAsk, session.current?.id == asking {
                        RemovalAsk(session: session, size: geometry.size)
                    }

                    // The closing cards are a screen of their own; the HUD would show through them.
                    if !chromeHidden, !session.state.atEnd {
                        hud(session)
                            .opacity(1 - min(pull * 3, 1))
                    }

                    if session.coachVisible, !session.state.atEnd {
                        CullCoach(session: session, size: geometry.size)
                    }
                    if let continuingNote, !session.state.atEnd {
                        ContinuingNote(text: continuingNote)
                            .task {
                                try? await Task.sleep(for: .seconds(3.5))
                                self.continuingNote = nil
                            }
                    }
                    if let markedNote, culling, !session.state.atEnd, session.state.undo.count == markedUndoDepth {
                        MarkedForDeletionNote {
                            session.send(.undo)
                            self.markedNote = nil
                        }
                        .id(markedNote)
                        .task(id: markedNote) {
                            try? await Task.sleep(for: .seconds(4))
                            if self.markedNote == markedNote { self.markedNote = nil }
                        }
                    }
                    if let confirmed = session.confirmation, !session.state.atEnd {
                        // Where the thumb is: the decision is seen at the place it was made.
                        HeartBloom(
                            confirmed: confirmed,
                            fallback: CGPoint(x: geometry.size.width / 2, y: geometry.size.height - 40)
                        )
                        .id(confirmed.id)
                    }
                    if session.state.atEnd {
                        closingCard(session)
                    }
                }
            }
            .animation(.easeOut(duration: 0.18), value: session?.coachVisible)
            .animation(.easeOut(duration: 0.25), value: continuingNote)
            .animation(.easeOut(duration: 0.2), value: markedNote)
            // A tick the moment letting go would mark the photo, and one back if you change your mind.
            .sensoryFeedback(.impact(weight: .medium), trigger: deleteReady)
            .animation(.easeOut(duration: 0.2), value: holdHintVisible)
            .animation(.easeOut(duration: 0.25), value: trailHintVisible)
            .animation(.easeOut(duration: 0.2), value: session?.state.atEnd)
            .contentShape(Rectangle())
            .gesture(zoomGesture)
            .gesture(pan(size: geometry.size, pageWidth: pageWidth))
            .allowsHitTesting(!tossInFlight)
            .onChange(of: panning) { _, active in
                guard !active else { return }
                // A drag iOS cancelled (a call, a notification) never reaches onEnded. Once this
                // event is over, put back anything it left half done.
                Task { @MainActor in
                    await Task.yield()
                    if panAxis != nil || tossing { settleAfterCancelledDrag() }
                }
            }
            .onChange(of: isZoomed) { _, zoomed in
                session?.send(.setZoom(zoomed))
            }
            .onChange(of: geometry.size.width > geometry.size.height) { _, _ in
                // Rotating, or being dragged into Slide Over, changes which method suits the shape.
                applyDefaultMethod(landscape: geometry.size.width > geometry.size.height)
            }
            .onChange(of: sizeClass) { _, _ in
                applyDefaultMethod(landscape: geometry.size.width > geometry.size.height)
            }
        }
        .statusBarHidden()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .modifier(CullingKeyboardShortcuts(session: culling ? session : nil, paused: tossInFlight))
        .sheet(isPresented: $showingDetails) {
            if let session, let photo = session.current {
                PhotoDetailsSheet(photo: photo, session: session)
            }
        }
        .sheet(item: $sharePayload) { payload in
            PhotoShareSheet(items: payload.items)
                .ignoresSafeArea()
        }
        .onAppear {
            start()
            if source == .immich {
                Task { await environment.pushCoordinator.refresh() }
            }
        }
        .onChange(of: session?.current?.id, initial: true) { _, id in
            if let id { onCurrentChange?(id) }
            offerHoldHintIfNeeded()
            offerTrailHintIfNeeded()
        }
        .task(id: session?.state.atEnd == true) {
            // The closing cards offer the next month; it is read once the Session gets there.
            guard let session, session.state.atEnd else { return }
            next = await session.backend.nextMonth(after: session.currentMonth)
        }
        .onDisappear {
            guard culling else { return }
            Task {
                await session?.finish()
            }
        }
    }

    private var isZoomed: Bool { zoom > 1.02 }

    private func start() {
        guard session == nil else { return }
        if let month {
            open(month.key, from: month.start)
            return
        }
        begin(order: order, startAt: startAt, watching: watching)
        if startHint == .pickedPhoto, let at = order.firstIndex(where: { $0.id == startAt }) {
            continuingNote = "Culling from photo \(at + 1) of \(order.count)"
        }
    }

    /// Home's Continue / Start from the beginning, straight into the photo.
    private func open(_ key: MonthKey, from start: MonthStart) {
        Task {
            let backend = environment.backend(for: source)
            let photos = await backend.photos(in: key)
            guard !photos.isEmpty else {
                dismiss()
                return
            }
            let index: Int
            switch start {
            case .continuing:
                index = ContinuePoint.index(in: photos, saved: await backend.savedCursor(for: key))
            case .fromBeginning:
                index = 0
            }
            begin(order: photos, startAt: photos[index].id, watching: source == .immich ? key : nil)
            if index > 0 {
                continuingNote = "Continuing at photo \(index + 1) of \(photos.count)"
            }
        }
    }

    private func begin(order: [PhotoRow], startAt: String?, watching: MonthKey?) {
        let session = CullSession(
            environment: environment, source: source, order: order, startAt: startAt, readOnly: !culling
        )
        if let watching, source == .immich { session.watchArrivals(of: watching) }
        session.methodKind = environment.settings.cullingMethodOverride
            ?? CullingMethodFactory.defaultKind(
                regularWidth: sizeClass == .regular,
                landscape: isLandscape
            )
        session.prefetchNeighbours()
        self.session = session
        next = nil
        offerHoldHintIfNeeded()
    }

    /// "Continue with June": the Session that just ended is finished the way leaving the viewer
    /// finishes it, and the next month starts where it was left, in the same viewer.
    private func continueWith(_ month: MonthKey) {
        Task {
            let backend = environment.backend(for: source)
            let photos = await backend.photos(in: month)
            guard !photos.isEmpty else { return }
            let saved = await backend.savedCursor(for: month)
            let resume = ContinuePoint.index(in: photos, saved: saved)
            if let ended = session {
                Task {
                    await ended.finish()
                }
            }
            zoom = 1
            committedZoom = 1
            begin(order: photos, startAt: photos[resume].id, watching: source == .immich ? month : nil)
        }
    }

    /// An explicit per-device choice always wins; otherwise the shape of the screen decides.
    private func applyDefaultMethod(landscape: Bool) {
        guard let session else { return }
        if let override = environment.settings.cullingMethodOverride {
            session.methodKind = override
        } else {
            session.methodKind = CullingMethodFactory.defaultKind(
                regularWidth: sizeClass == .regular,
                landscape: landscape
            )
        }
    }

    private var isLandscape: Bool {
        #if canImport(UIKit)
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        return scene?.interfaceOrientation.isLandscape ?? false
        #else
        return false
        #endif
    }

    /// A server favourite with no decision of yours on it yet.
    private var currentIsServerFavourite: Bool {
        guard let photo = session?.state.current else { return false }
        return photo.serverFavourite && photo.verdict == nil
    }

    /// The trail can take you back; say so once, the first time there is a heart on it to go
    /// back to.
    private func offerTrailHintIfNeeded() {
        guard culling, !trailHintSaid, environment.settings.showVerdictTrail,
              session?.trail.contains(where: { $0.verdict != nil }) == true else { return }
        trailHintSaid = true
        trailHintVisible = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            trailHintVisible = false
        }
    }

    private func offerHoldHintIfNeeded() {
        guard culling, !holdHintSaid, currentIsServerFavourite else { return }
        holdHintSaid = true
        holdHintVisible = true
        holdHintTask?.cancel()
        holdHintTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            holdHintVisible = false
        }
    }

    // MARK: - Photo

    /// The photo before, the current one and the one after, a page apart, all riding on the drag.
    /// Keyed by id: when the cursor moves, the page that was dragged into the middle simply is the
    /// current one, no new view, no reload, no flash.
    private func photo(_ session: CullSession, size: CGSize, pageWidth: CGFloat, pull: CGFloat) -> some View {
        let pages = [-1, 0, 1].compactMap { offset in session.row(offset: offset).map { (offset: offset, row: $0) } }

        return ZStack {
            ForEach(pages, id: \.row.id) { page in
                let current = page.offset == 0
                ThumbnailView(
                    assetId: page.row.id,
                    month: page.row.month,
                    size: .preview,
                    maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel,
                    source: source,
                    contentMode: .fit,
                    background: .black
                )
                .overlay {
                    if current, deletePullOffset > 0 {
                        DeleteVeil(progress: min(deletePullOffset / Self.deleteThreshold, 1))
                    }
                }
                .scaleEffect(current ? zoom * (1 - pull * 0.25) * (1 - min(deletePullOffset / 900, 0.12)) : 1)
                .animation(.interactiveSpring, value: zoom)
                .offset(
                    x: CGFloat(page.offset) * pageWidth + dragOffset + (current && session.bumping ? -8 : 0),
                    y: current ? (pullOffset - deletePullOffset) : 0
                )
                .animation(.spring(duration: 0.12), value: session.bumping)
                .ignoresSafeArea()
                .zIndex(current ? 1 : 0)
                .accessibilityHidden(!current)
                .accessibilityIdentifier(current ? "cull.photo.\(page.row.id)" : "cull.page.\(page.row.id)")
            }
        }
    }

    private func pullProgress(height: CGFloat) -> CGFloat {
        guard height > 0 else { return 0 }
        return min(max(pullOffset / height, 0), 1)
    }

    /// Browsing: a tap only gets the chrome out of the way. Nothing here changes a photo.
    private var browseTapLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { chromeHidden.toggle() }
            .allowsHitTesting(!isZoomed)
            .accessibilityHidden(true)
    }

    // MARK: - HUD

    @ViewBuilder
    private func hud(_ session: CullSession) -> some View {
        VStack(spacing: 0) {
            if culling {
                SessionProgressLine(progress: session.progress)
            }
            topRow(session)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                // Zoomed in, the photo is the point; the HUD steps back.
                .opacity(isZoomed ? 0.35 : 1)
                .animation(.easeOut(duration: 0.2), value: isZoomed)

            if culling {
                HeartTally(count: session.heartCount)
                    .padding(.top, 8)
                    .opacity(isZoomed ? 0.35 : 1)
            }

            HStack {
                Spacer()
                if isZoomed {
                    zoomedLabel
                } else if let row = session.currentDecorated {
                    StatePill(photo: row)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()

            if trailHintVisible {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Back undoes. Or tap a dot.")
                        .font(.system(size: 13))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.5), in: Capsule())
                // Over the lower-left zone it names, mirrored with it.
                .frame(maxWidth: .infinity, alignment: session.context.mirrored ? .trailing : .leading)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityIdentifier("cull.trailHint")
            }

            if holdHintVisible {
                Text("Hold the heart to remove it")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.bottom, 10)
                    .transition(.opacity)
                    .accessibilityIdentifier("cull.holdHint")
            }

            if culling, environment.settings.showVerdictTrail, !isZoomed {
                VerdictTrail(session: session)
                    .padding(.bottom, 6)
            }

            controls(session)
                .padding(.bottom, 10)
        }
    }

    /// Month on the left, the counter in the middle with the taken-at line under it, close on the
    /// right. The counter is the one place in the app that uses a monospaced font.
    private func topRow(_ session: CullSession) -> some View {
        ZStack(alignment: .center) {
            HStack(alignment: .center) {
                Text(session.currentMonth.map(MonthText.name) ?? "")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                // The usual iOS close for a full-screen photo; a pull down does the same.
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.5), in: Circle())
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("cull.done")
            }

            VStack(spacing: 4) {
                Text(session.state.position)
                    .font(Theme.hudCounter)
                    .foregroundStyle(.white)
                if let row = session.current {
                    Text(row.localDateTime, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                        + Text(" · ")
                        + Text(row.localDateTime, format: .dateTime.hour().minute())
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.65))
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cull.hud")
        }
    }

    private var zoomedLabel: some View {
        Text("Zoomed · zones off")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityIdentifier("cull.zoomed")
    }

    /// The controls live in a pill in the middle of the bottom edge, on the seam between the two
    /// lower zones, so no zone loses a corner to a button.
    @ViewBuilder
    private func controls(_ session: CullSession) -> some View {
        HStack(spacing: 24) {
            // No zoom button: pinch and double-tap zoom, as everywhere on iOS.
            Button {
                showingDetails = true
            } label: {
                Image(systemName: "info.circle")
            }
            .accessibilityLabel("Photo details")
            .accessibilityIdentifier("cull.details")

            Button {
                Task { await shareCurrentPhoto(session) }
            } label: {
                if preparingShare {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.small)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            .disabled(preparingShare || session.current == nil)
            .accessibilityLabel("Share photo")
            .accessibilityIdentifier("cull.share")

            if culling, !isZoomed {
                Button {
                    session.send(.toggleFavourite)
                } label: {
                    Image(systemName: session.currentIsFavourite ? "minus.circle" : "heart")
                }
                .accessibilityLabel(session.currentIsFavourite ? "Remove the heart" : "Heart this photo")
                .accessibilityIdentifier("cull.toggleFavourite")

                if session.allowsDeletion {
                    Button {
                        session.send(.toggleFlagForDeletion)
                    } label: {
                        Image(systemName: session.currentIsFlaggedForDeletion ? "trash.fill" : "trash")
                            .foregroundStyle(session.currentIsFlaggedForDeletion ? Theme.conflict : .white)
                    }
                    .accessibilityLabel(session.currentIsFlaggedForDeletion ? "Remove deletion flag" : "Mark for deletion")
                    .accessibilityIdentifier("cull.toggleDelete")
                }

                if !session.coachVisible {
                    Button {
                        session.showCoach()
                    } label: {
                        Image(systemName: "hand.tap")
                    }
                    .accessibilityLabel("Show the zone guide")
                    .accessibilityIdentifier("cull.showGuide")
                }
            }
        }
        .font(.system(size: 20, weight: .regular))
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(.black.opacity(0.6), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.controls")
    }

    // MARK: - Closing cards

    /// The end of the month, or, for a month still coming down, the last photo that has arrived.
    @ViewBuilder
    private func closingCard(_ session: CullSession) -> some View {
        if session.isCaughtUp {
            CullCatchUpCard(
                session: session,
                next: next,
                onContinue: continueWith,
                onDone: leaveForHome,
                onClose: { dismiss() }
            )
        } else {
            CullEndCard(
                session: session,
                next: next,
                onContinue: continueWith,
                onReviewDeletions: onOpenDeleteReview.map { open in
                    {
                        dismiss()
                        open()
                    }
                },
                onDone: leaveForHome,
                onClose: { dismiss() }
            )
        }
    }

    /// Done leaves the viewer and lands on Home, where the months are.
    /// Close, top right, goes back to where the viewer was opened from.
    private func leaveForHome() {
        dismiss()
        popToHome()
    }

    /// Prepares the current photo for the native iOS Share sheet (high-res on-device image for
    /// Local Apple Photos, or cached preview for Immich — never calls Immich's `/original`).
    private func shareCurrentPhoto(_ session: CullSession) async {
        guard !preparingShare, let row = session.current else { return }
        preparingShare = true
        defer { preparingShare = false }
        let image: UIImage?
        if source == .local {
            image = await environment.localLibrary.image(for: row.id, maxPixel: 2400)
                ?? environment.localImageLoader.cachedImage(
                    assetId: row.id, size: .preview, maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel
                )
        } else {
            let url = environment.fileStore.url(assetId: row.id, month: row.month, size: .preview)
            let fromDisk = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)
            }.value
            if let fromDisk {
                image = fromDisk
            } else {
                image = await environment.imageStore.image(
                    assetId: row.id,
                    month: row.month,
                    size: .preview,
                    maxPixel: PhotoImageCachePolicy.viewerPreviewMaxPixel
                )
            }
        }
        if let image {
            sharePayload = PhotoSharePayload(items: [image])
        }
    }

    // MARK: - Gestures

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(max(committedZoom * value.magnification, 1), 6)
            }
            .onEnded { _ in
                committedZoom = zoom
            }
    }

    /// Flick through the month like Photos: the next photo slides in from the right, the one before
    /// from the left, and neither decides anything. A pull straight down closes the viewer; while
    /// culling Apple Photos a swipe straight up marks the photo for deletion. The tap zones are untouched: a tap never travels 24 points,
    /// so the drag cannot start, and the drag never ends in a tap.
    private func pan(size: CGSize, pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($panning) { _, active, _ in active = true }
            .onChanged { value in
                guard !isZoomed else { return }
                if panAxis == nil {
                    if isHorizontal(value.translation) {
                        panAxis = .horizontal
                    } else if value.translation.height > 0, isVertical(value.translation) {
                        // Down, in either mode: close, like any full-screen photo on iOS.
                        panAxis = .vertical
                        tossing = false
                    } else if culling, source.allowsDeletion, value.translation.height < 0,
                              isVertical(value.translation), session?.state.atEnd != true {
                        // Up while culling Apple Photos: toss it away, marked for deletion.
                        panAxis = .vertical
                        tossing = true
                    } else {
                        return
                    }
                }
                switch panAxis {
                case .horizontal:
                    let travelled = value.translation.width
                    let nothingThere = (travelled < 0 && session?.row(offset: 1) == nil)
                        || (travelled > 0 && session?.row(offset: -1) == nil)
                    // Past either end there is nothing to slide in, so the photo only gives a little.
                    dragOffset = nothingThere ? travelled / 4 : travelled
                case .vertical:
                    if tossing {
                        deletePullOffset = max(0, -value.translation.height)
                    } else {
                        pullOffset = max(0, value.translation.height)
                    }
                case nil:
                    break
                }
            }
            .onEnded { value in
                let axis = panAxis
                panAxis = nil
                guard !isZoomed else {
                    // Zoomed in mid-drag: nothing pages or marks, and nothing is left offset.
                    settleAfterCancelledDrag()
                    return
                }
                switch axis {
                case .horizontal:
                    endPaging(
                        travelled: value.translation.width,
                        predicted: value.predictedEndTranslation.width,
                        pageWidth: pageWidth
                    )
                case .vertical:
                    if tossing {
                        tossing = false
                        endDeletePull(
                            travelled: -value.translation.height,
                            predicted: -value.predictedEndTranslation.height
                        )
                    } else {
                        endPull(
                            travelled: value.translation.height,
                            predicted: value.predictedEndTranslation.height,
                            height: size.height
                        )
                    }
                case nil:
                    break
                }
            }
    }

    /// Finish the slide to the page the finger was heading for, then move the cursor with
    /// animations off: the page is already in the middle, so nothing visible changes.
    private func endPaging(travelled: CGFloat, predicted: CGFloat, pageWidth: CGFloat) {
        guard let session else {
            dragOffset = 0
            return
        }
        let forward = travelled < -44 || predicted < -pageWidth * 0.35
        let backward = travelled > 44 || predicted > pageWidth * 0.35

        let target: CGFloat
        let input: CullingInput
        if forward, session.row(offset: 1) != nil {
            target = -pageWidth
            input = .swipeLeft
        } else if backward, session.row(offset: -1) != nil {
            target = pageWidth
            input = .swipeRight
        } else {
            // Nothing to slide to. Past the last photo a flick still closes the Session with the
            // end card; before the first one it still bumps.
            withAnimation(.spring(duration: 0.22, bounce: 0.1)) { dragOffset = 0 }
            if forward, travelled < -44 {
                session.handle(.swipeLeft)
            } else if backward, travelled > 44 {
                session.handle(.swipeRight)
            }
            return
        }

        withAnimation(.spring(duration: 0.20, bounce: 0), completionCriteria: .logicallyComplete) {
            dragOffset = target
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                session.handle(input)
                dragOffset = 0
            }
        }
    }

    /// Let go far enough, or fast enough, and the viewer closes; otherwise the photo springs back.
    private func endPull(travelled: CGFloat, predicted: CGFloat, height: CGFloat) {
        if travelled > 110 || predicted > height * 0.45 {
            dismiss()
        } else {
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) { pullOffset = 0 }
        }
    }

    /// Local culling swipe up: past the threshold, flag the photo for deletion and advance.
    /// Marked: the photo keeps going and flies out at the top, then the next one is there.
    /// Not far enough: it springs back down, unmarked.
    private func endDeletePull(travelled: CGFloat, predicted: CGFloat) {
        let shouldFlag = source.allowsDeletion && (travelled > Self.deleteThreshold || predicted > 280)
        guard shouldFlag else {
            withAnimation(.spring(duration: 0.25, bounce: 0.15)) {
                deletePullOffset = 0
            }
            return
        }
        let tossed = session?.current?.id
        tossInFlight = true
        withAnimation(.easeIn(duration: 0.18)) {
            deletePullOffset = 1200
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            defer { tossInFlight = false }
            // Mark the photo that was tossed, never whichever one is showing now.
            if let session, session.current?.id == tossed {
                session.handle(.swipeUp)
                markedUndoDepth = session.state.undo.count
                markedNote = UUID()
            }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { deletePullOffset = 0 }
            continuingNote = nil
        }
    }

    /// Back to rest after a drag that was cancelled half way: nothing moves, nothing is marked.
    private func settleAfterCancelledDrag() {
        panAxis = nil
        tossing = false
        withAnimation(.spring(duration: 0.25, bounce: 0.15)) {
            dragOffset = 0
            pullOffset = 0
            if !tossInFlight { deletePullOffset = 0 }
        }
    }

    private func isHorizontal(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height) * 1.4
    }

    private func isVertical(_ translation: CGSize) -> Bool {
        abs(translation.height) > abs(translation.width) * 1.4
    }
}

/// "Take Immich's heart off this photo?" drawn inside the toggle zone, where the thumb already
/// is, so answering it is the next tap and not a trip across the screen. Two answers, no alert.
private struct RemovalAsk: View {
    let session: CullSession
    let size: CGSize

    var body: some View {
        let zone = ZoneGeometry.rect(for: .toggle, in: size, mirrored: session.context.mirrored)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "heart.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.gold)
                Text("\(session.source.originName) holds this heart")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text("Take it away?")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 8) {
                Button("Remove heart") { session.confirmRemoval() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Theme.removed, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cull.removeAsk.confirm")
                Button("Keep") { session.cancelRemoval() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.15), in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cull.removeAsk.cancel")
            }
        }
        .padding(12)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .frame(maxWidth: max(160, zone.width - 24), alignment: .leading)
        // Inside the zone, towards its lower edge: under the HUD and right beside the thumb.
        .position(x: zone.midX, y: min(zone.maxY - 60, size.height - 80))
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.removeAsk")
    }
}

/// What this photo's heart says, big enough to read at arm's length. A decision you just made
/// fills the pill in its colour; the server's own favourite is a black capsule
/// with a gold heart, and the only way to take it away is to hold the heart.
private struct StatePill: View {
    let photo: PhotoRow

    var body: some View {
        if let look = FavouriteLook(photo: photo) {
            let server = look.state == "server"
            HStack(spacing: 5) {
                Image(systemName: look.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(server ? Theme.gold : .white)
                Text(title(look))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.leading, 7)
            .padding(.trailing, 9)
            .padding(.vertical, 5)
            .background(server ? Color.black.opacity(0.5) : look.colour, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(look.title)
            .accessibilityIdentifier("badge.\(look.state).\(photo.id)")
        }
    }

    private func title(_ look: FavouriteLook) -> String {
        if look.state == "delete" { return "Marked for deletion" }
        let removed = photo.verdictValue == .notFavourite
        switch look.state {
        case "server": return "Favourite \(photo.source.originPreposition)"
        case "conflict": return removed ? "Heart removed · conflict" : "Hearted · conflict"
        default: return removed ? "Heart removed" : "Hearted"
        }
    }
}

/// The last six photos you passed, oldest on the left, and the current one ringed on the right.
/// Uses clear mini-glyphs instead of ambiguous colours: a violet heart for any favourite (whether
/// new or already hearted), a red trash icon for deletion-flagged, a quiet slashed heart if
/// removed, and a small neutral dot for passed. Tap any past marker to jump straight back.
private struct VerdictTrail: View {
    let session: CullSession

    var body: some View {
        HStack(spacing: 6) {
            ForEach(session.trail.reversed()) { photo in
                Button {
                    session.jump(to: photo.id)
                } label: {
                    marker(for: photo, isCurrent: false)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to photo \(number(photo)), \(label(photo))")
                .accessibilityIdentifier("cull.trail.\(photo.id)")
            }
            if let current = session.state.current {
                marker(for: current, isCurrent: true)
                    .frame(width: 24, height: 24)
                    .accessibilityLabel("This photo, \(label(current))")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.45), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.trail")
    }

    @ViewBuilder
    private func marker(for photo: CullPhoto, isCurrent: Bool) -> some View {
        let content = Group {
            if photo.flaggedForDeletion {
                Image(systemName: "trash.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.conflict)
            } else if photo.verdict == .notFavourite {
                Image(systemName: "heart.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
            } else if photo.verdict == .favourite || photo.serverFavourite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.viewerViolet)
            } else {
                Circle()
                    .fill(.white.opacity(isCurrent ? 0.85 : 0.35))
                    .frame(width: 7, height: 7)
            }
        }

        if isCurrent {
            content
                .frame(width: 20, height: 20)
                .background(.white.opacity(0.16), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
        } else {
            content
        }
    }

    private func number(_ photo: CullPhoto) -> Int {
        (session.state.photos.firstIndex { $0.id == photo.id } ?? 0) + 1
    }

    private func label(_ photo: CullPhoto) -> String {
        if photo.flaggedForDeletion { return "marked for deletion" }
        switch photo.verdict {
        case .favourite: return "hearted, pending"
        case .notFavourite: return "heart removed, pending"
        case nil: return photo.serverFavourite ? "favourite" : "passed"
        }
    }
}

/// Native iOS share sheet (`UIActivityViewController`) for sharing a photo directly from the viewer.
/// Keyboard shortcuts (iPad). Ignored while a text field has focus, which SwiftUI handles by
/// routing key equivalents to the responder chain.
private struct CullingKeyboardShortcuts: ViewModifier {
    let session: CullSession?
    /// A tossed photo is still flying out: keys wait until it is marked.
    var paused = false

    func body(content: Content) -> some View {
        content.background {
            if let session {
                VStack {
                    keyButton("Next", .space, .space, session)
                    keyButton("Next", .rightArrow, .rightArrow, session)
                    keyButton("Back", .leftArrow, .leftArrow, session)
                    // iPadOS keeps the plain left arrow for itself inside a NavigationStack, so
                    // stepping back has a letter as well.
                    keyButton("Back", KeyEquivalent("b"), .leftArrow, session)
                    keyButton("Favourite", KeyEquivalent("f"), .f, session)
                    if session.allowsDeletion {
                        keyButton("Mark for deletion", KeyEquivalent("d"), .d, session)
                        keyButton("Mark for deletion", .delete, .delete, session)
                    }
                    keyButton("Undo", KeyEquivalent("z"), .z, session)
                    keyButton("Reset zoom", KeyEquivalent("0"), .zero, session)
                    // H is the Rails "Heart on/off" hint; it goes straight to the action because
                    // the Engine's key table is frozen.
                    Button("Heart on or off") { session.send(.toggleFavourite) }
                        .keyboardShortcut(KeyEquivalent("h"), modifiers: [])
                }
                .disabled(paused)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
    }

    private func keyButton(
        _ title: String,
        _ equivalent: KeyEquivalent,
        _ key: CullingKey,
        _ session: CullSession
    ) -> some View {
        Button(title) { session.handle(.key(key)) }
            .keyboardShortcut(equivalent, modifiers: [])
    }
}

/// A quiet line at the top of the photo that says Continue picked up part way in, so the first
/// photo is not mistaken for the start of the month.
private struct ContinuingNote: View {
    let text: String

    var body: some View {
        VStack {
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(.top, 56)
            Spacer()
        }
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityIdentifier("cull.continuingNote")
    }
}

/// Red over the photo while it is pulled down to be marked, with a trash can that grows to full
/// size at the point where letting go marks it.
private struct DeleteVeil: View {
    let progress: CGFloat

    var body: some View {
        ZStack {
            Theme.conflict.opacity(0.12 + 0.28 * progress)
            VStack(spacing: 14) {
                Image(systemName: progress >= 1 ? "trash.fill" : "trash")
                    .font(.system(size: 54, weight: .semibold))
                    .scaleEffect(0.6 + 0.4 * progress)
                // On the photo itself, which moves with the finger: the top and bottom of the
                // screen are where nobody is looking during the swipe.
                Text(progress >= 1 ? "Let go to mark for deletion" : "Swipe further up to mark for deletion")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(.white)
            .opacity(0.4 + 0.6 * progress)
            .shadow(color: .black.opacity(0.45), radius: 8)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// "Marked for deletion · Undo" at the top of the next photo for a few seconds, so a swipe that
/// went further than meant is one tap from taken back.
private struct MarkedForDeletionNote: View {
    var onUndo: () -> Void

    var body: some View {
        VStack {
            HStack(spacing: 12) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.conflict)
                Text("Marked for deletion")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Button("Undo", action: onUndo)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.viewerViolet)
                    .accessibilityIdentifier("cull.markedUndo")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.75), in: Capsule())
            .padding(.top, 56)
            Spacer()
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cull.markedNote")
    }
}
