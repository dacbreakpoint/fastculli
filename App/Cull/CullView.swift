import SwiftUI

/// Where the photo came from, and therefore what a tap means.
enum ViewerMode: Sendable, Equatable {
    /// A culling Session: the zones are live and decisions are written.
    case cull
    /// Opened from the Grid to look at: pages and zooms, decides nothing. Marking and un-marking
    /// belong to culling, so they are not reachable from here.
    case browse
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
    /// The month this Session walks as a whole, from the month card. Its previews may still be
    /// coming down: the Session grows as they land, and at the last one that has arrived the
    /// catch-up card says so instead of the end card.
    var watching: MonthKey?
    /// Local mode: jump from the end card straight to the Deletion Review screen.
    var onOpenDeleteReview: (() -> Void)? = nil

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
    /// a swipe that wanders cannot page and pull down at once.
    @State private var panAxis: Axis?
    /// How far a pull-down has travelled while browsing: the photo follows and shrinks, the black
    /// thins, and past the threshold the viewer closes onto the Grid.
    @State private var pullOffset: CGFloat = 0
    /// Local culling only: how far a downward drag has travelled toward flagging for deletion.
    @State private var deletePullOffset: CGFloat = 0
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
    /// The details sheet: a swipe up or the info button.
    @State private var showingDetails = false
    /// Native iOS Share sheet payload (Local high-res image or Immich on-device preview).
    @State private var sharePayload: PhotoSharePayload?
    @State private var preparingShare = false
    /// A drag that started upwards: it opens the details when it ends, and moves nothing.
    @State private var lifting = false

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
                    if deletePullOffset > 12, culling, source.allowsDeletion, !session.state.atEnd {
                        deleteSwipeIndicator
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
            .animation(.easeOut(duration: 0.2), value: holdHintVisible)
            .animation(.easeOut(duration: 0.25), value: trailHintVisible)
            .animation(.easeOut(duration: 0.2), value: session?.state.atEnd)
            .contentShape(Rectangle())
            .gesture(zoomGesture)
            .gesture(pan(size: geometry.size, pageWidth: pageWidth))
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
        .modifier(CullingKeyboardShortcuts(session: culling ? session : nil))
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
        begin(order: order, startAt: startAt, watching: watching)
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
            let savedCursor = await backend.cursorIndex(for: month)
            let resume = min(max(savedCursor, 0), photos.count - 1)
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
                .scaleEffect(current ? zoom * (1 - pull * 0.25) * (1 - min(deletePullOffset / 1200, 0.08)) : 1)
                .animation(.interactiveSpring, value: zoom)
                .offset(
                    x: CGFloat(page.offset) * pageWidth + dragOffset + (current && session.bumping ? -8 : 0),
                    y: current ? (pullOffset + deletePullOffset * 0.55) : 0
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

    /// Month on the left, the counter in the middle with the taken-at line under it, Done on the
    /// right. The counter is the one place in the app that uses a monospaced font.
    private func topRow(_ session: CullSession) -> some View {
        ZStack(alignment: .center) {
            HStack(alignment: .center) {
                Text(session.currentMonth.map(MonthText.name) ?? "")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.5), in: Capsule())
                        .frame(minWidth: 56, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            Button {
                if isZoomed {
                    zoom = 1
                    committedZoom = 1
                } else {
                    zoom = 2.5
                    committedZoom = 2.5
                }
            } label: {
                Image(systemName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
            }
            .accessibilityLabel(isZoomed ? "Reset zoom" : "Zoom in")
            .accessibilityIdentifier(isZoomed ? "cull.resetZoom" : "cull.zoomIn")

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
                        Image(systemName: "questionmark.circle")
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

    /// Floating indicator while swiping down in Local culling to flag a photo for deletion.
    private var deleteSwipeIndicator: some View {
        let ready = deletePullOffset >= 85
        return VStack {
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: ready ? "trash.fill" : "trash")
                    .font(.system(size: 14, weight: .semibold))
                Text(ready ? "Release to mark for deletion" : "Swipe down to mark for deletion")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(ready ? Theme.conflict : Color.black.opacity(0.75), in: Capsule())
            .padding(.bottom, 96)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// Done leaves the viewer and the month card behind and lands on Home, where the months are.
    /// Close, top right, stays on the month card.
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
    /// from the left, and neither decides anything. Browsing from the Grid, a pull straight down
    /// closes the viewer onto the Grid. The tap zones are untouched: a tap never travels 24 points,
    /// so the drag cannot start, and the drag never ends in a tap.
    private func pan(size: CGSize, pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !isZoomed else { return }
                if panAxis == nil {
                    if isHorizontal(value.translation) {
                        panAxis = .horizontal
                    } else if !culling, value.translation.height > 0, isVertical(value.translation) {
                        panAxis = .vertical
                    } else if culling, source.allowsDeletion, value.translation.height > 0,
                              isVertical(value.translation), session?.state.atEnd != true {
                        panAxis = .vertical
                    } else if value.translation.height < 0, isVertical(value.translation), session?.state.atEnd != true {
                        // Up, in either mode: the details. Nothing moves until the finger lifts.
                        // Not on the end card, which has no photo to be about.
                        lifting = true
                        return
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
                    if culling {
                        deletePullOffset = max(0, value.translation.height)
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
                if lifting {
                    lifting = false
                    if value.translation.height < -80 || value.predictedEndTranslation.height < -250 {
                        showingDetails = true
                    }
                    return
                }
                guard !isZoomed else { return }
                switch axis {
                case .horizontal:
                    endPaging(
                        travelled: value.translation.width,
                        predicted: value.predictedEndTranslation.width,
                        pageWidth: pageWidth
                    )
                case .vertical:
                    if culling {
                        endDeletePull(
                            travelled: value.translation.height,
                            predicted: value.predictedEndTranslation.height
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

    /// Local culling swipe down: past the threshold, flag the photo for deletion and advance.
    private func endDeletePull(travelled: CGFloat, predicted: CGFloat) {
        let shouldFlag = source.allowsDeletion && (travelled > 85 || predicted > 280)
        withAnimation(.spring(duration: 0.25, bounce: 0.15)) {
            deletePullOffset = 0
        }
        if shouldFlag {
            session?.handle(.swipeDown)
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
