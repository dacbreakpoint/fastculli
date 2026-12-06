import SwiftUI

/// One month of thumbnails, pushed from Home. The mini ribbon at the top hops months, the capsule
/// filters the month down to what is left to look at or to what has a heart, and a tap opens the
/// viewer to look rather than to decide.
struct GridScreen: View {
    /// The month to show.
    let month: MonthKey
    var source: PhotoSource = .immich
    /// On an iPad the Grid is the root of the detail column: there is nothing behind it to go
    /// back to, so the "Months" chevron is not drawn.
    var isDetailRoot = false
    /// Local mode: open the Deletion Review screen from the "To delete" filter or end card.
    var onOpenDeleteReview: (() -> Void)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Home owns the download engines. It is absent when the Grid is opened on its own, and then
    /// an empty month sends you back to the months instead of offering a download it cannot run.
    @Environment(HomeViewModel.self) private var home: HomeViewModel?

    @State private var model: GridViewModel?
    @State private var viewer: ViewerRequest?
    /// Where each visible thumbnail sits, for the long-press slide to find the one under the finger.
    @State private var cellFrames: [String: CGRect] = [:]
    @State private var holdingToSelect = false
    /// Counts holds, so the delayed reset of one hold cannot cut short the next.
    @State private var holdNumber = 0
    @State private var sharePayload: PhotoSharePayload?
    @State private var preparingShare = false

    private var regularWidth: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                // The model is made on the first appearance; the squares hold its place.
                SkeletonGrid(columns: regularWidth ? 6 : 4)
                    .padding(.top, 60)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationBarBackButtonHidden(!isDetailRoot)
        .keepsSwipeBack()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { toolbar }
        .fullScreenCover(item: $viewer) { request in
            PhotoViewer(request: request, source: source, onOpenDeleteReview: onOpenDeleteReview)
                .environment(environment)
                // The viewer paints its own black, and thins it as a pull-down closes it, so the
                // Grid shows through on the way back.
                .presentationBackground(.clear)
        }
        .sheet(item: $sharePayload) { payload in
            PhotoShareSheet(items: payload.items)
                .preferredColorScheme(environment.settings.appearance.colorScheme)
                .ignoresSafeArea()
        }
        .onChange(of: model?.order.map(\.id)) { _, order in
            // Photos that left the grid (a filter, Keep, another month) must not be found under a
            // finger where they used to be; cells still on screen report their new frames.
            let shown = Set(order ?? [])
            cellFrames = cellFrames.filter { shown.contains($0.key) }
        }
        .onChange(of: viewer) { _, request in
            // Coming back from the viewer: pick up the verdicts and the looked-at marks it made.
            if request == nil { Task { await model?.reload() } }
        }
        .onChange(of: scenePhase) { _, phase in
            // Pick up external deletions/changes made in Apple Photos while FastCulli was backgrounded.
            if phase == .active && source == .local {
                Task { await model?.reload() }
            }
        }
        .onChange(of: environment.pushCoordinator.pendingCount) { _, _ in
            guard source == .immich else { return }
            // A push just turned pending hearts into server ones.
            Task { await model?.reload() }
        }
        .task {
            if model == nil { model = GridViewModel(environment: environment, month: month, source: source) }
            await model?.reload()
        }
        .task(id: model?.month) {
            // Immich: while the month comes down, dashed squares turn into thumbnails as they land.
            guard source == .immich, let model else { return }
            var last: MonthArrivals?
            do {
                for try await arrivals in environment.repository.watchArrivals(in: model.month) {
                    if let last, last != arrivals {
                        await model.reload()
                        try await Task.sleep(for: .seconds(1))
                    }
                    last = arrivals
                }
            } catch {}
        }
    }

    // MARK: - Chrome

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let model, model.isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(model.allVisibleSelected ? "Deselect All" : "Select All") {
                    model.toggleSelectAllVisible()
                }
                .disabled(model.order.isEmpty)
                .accessibilityIdentifier("grid.selectAll")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    model.exitSelectionMode()
                }
                .fontWeight(.semibold)
                .accessibilityIdentifier("grid.selectDone")
            }
        } else {
            if !isDetailRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .fontWeight(.semibold)
                            Text("Months")
                        }
                    }
                    .accessibilityLabel("Back to the months")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let model, !model.order.isEmpty {
                    Button("Select") {
                        model.enterSelectionMode()
                    }
                    .accessibilityIdentifier("grid.select")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let model {
                    layoutMenu(model)
                }
            }
        }
    }

    private func filterStrip(_ model: GridViewModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.availableFilters) { filter in
                    let active = model.filter == filter
                    let count = model.count(filter)
                    let label: String = {
                        if filter == .all { return filter.screenTitle }
                        return count > 0 ? "\(filter.screenTitle) · \(count)" : filter.screenTitle
                    }()
                    let activeFill = filter == .toDelete ? Theme.conflict : Theme.primaryFill
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            // Tapping the filter that is on turns it off again.
                            model.filter = active ? .all : filter
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if let icon = filter.pillSymbol {
                                Image(systemName: icon)
                                    .scaledFont(11, weight: .semibold)
                            }
                            Text(label)
                                .scaledFont(12.5, weight: .semibold)
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? .white : Theme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(active ? activeFill : Theme.panel, in: Capsule())
                        .overlay {
                            if !active {
                                Capsule().strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("grid.filter.\(filter.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grid.filter")
    }

    /// Columns change with a pinch, as in Photos; the one layout choice left is the cell shape.
    private func layoutMenu(_ model: GridViewModel) -> some View {
        let square = environment.settings.squareCells
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                environment.settings.squareCells.toggle()
            }
        } label: {
            Image(systemName: square ? "square.grid.3x3" : "rectangle.grid.3x2")
                .scaledFont(15, weight: .regular)
                .foregroundStyle(Theme.violet)
        }
        .accessibilityLabel(square ? "Show whole photos" : "Show square photos")
        .accessibilityIdentifier("grid.layout")
    }

    // MARK: - Content

    private func content(_ model: GridViewModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // On iPad Split View the full Year Switcher + 4×3 Calendar Grid is already beside this
            // column, so the mini switcher is shown only on pushed phone screens.
            if !isDetailRoot {
                GridMiniRibbon(columns: model.ribbon, selected: model.month) { month in
                    model.show(month)
                }
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(MonthText.name(model.month))
                        .scaledFont(26, design: .serif)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    if model.isSelecting {
                        Text(model.selectedCount == 0 ? "Tap photos to select" : "\(model.selectedCount) selected")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(model.selectedCount == 0 ? Theme.muted : Theme.violetInk)
                            .accessibilityIdentifier("grid.selectedCount")
                    } else {
                        cullArrived(model)
                    }
                }
                Text(model.sentence)
                    .scaledFont(12)
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 16)
            .padding(.top, isDetailRoot ? 10 : 6)

            if model.hasLoaded, !model.isEmpty {
                filterStrip(model)
            }

            if !model.hasLoaded {
                // "No previews on this phone" must not flash for the moment before the read lands.
                SkeletonGrid(columns: model.columns(regularWidth: regularWidth))
                    .padding(.top, 8)
            } else if model.isEmpty {
                emptyMonth(model)
            } else if model.days.isEmpty {
                emptyFilter(model)
            } else {
                photoGrid(model)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grid")
    }

    /// A month still coming down can be culled on what is already here, without waiting for the
    /// last preview: the verb sits on the month's header, next to the name it belongs to.
    @ViewBuilder
    private func cullArrived(_ model: GridViewModel) -> some View {
        let order = model.arrivedToCull
        if let first = order.first {
            Button("Cull the \(order.count) here") {
                viewer = ViewerRequest(order: order, startAt: first.id, mode: .cull)
            }
            .buttonStyle(.plain)
            .scaledFont(13, weight: .semibold)
            .foregroundStyle(Theme.violetInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Theme.violet.opacity(0.12), in: Capsule())
            .accessibilityIdentifier("grid.cullArrived")
        }
    }

    private func photoGrid(_ model: GridViewModel) -> some View {
        let count = model.columns(regularWidth: regularWidth)
        let square = environment.settings.squareCells
        let spacing: CGFloat = 5

        return GeometryReader { geometry in
            let cellWidth = max(40, (geometry.size.width - 32 - spacing * CGFloat(count - 1)) / CGFloat(count))

            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: count),
                    spacing: spacing
                ) {
                    ForEach(model.days) { day in
                        Section {
                            ForEach(day.photos) { photo in
                                if !photo.isLocal {
                                    ArrivingCell(photo: photo, square: square)
                                } else {
                                    let isSelected = model.isSelecting && model.selectedIds.contains(photo.id)
                                    GridCell(
                                        photo: photo,
                                        square: square,
                                        pixels: cellWidth * 2,
                                        selectionState: model.isSelecting ? (isSelected ? .selected : .unselected) : .none
                                    )
                                    .selectionFrame(photo.id, in: Self.gridSpace, into: $cellFrames)
                                    .onTapGesture {
                                        // The end of a hold is not a tap.
                                        guard !holdingToSelect else { return }
                                        if model.isSelecting {
                                            model.toggleSelection(photo.id)
                                        } else {
                                            // A culling app: the photo you tap is where culling
                                            // picks up, with the zones shown for a moment.
                                            viewer = ViewerRequest(
                                                order: model.order, startAt: photo.id, mode: .cull, hint: .pickedPhoto
                                            )
                                        }
                                    }
                                }
                            }
                        } header: {
                            DayHeader(day: day.day, count: day.photos.count, filter: model.filter)
                        }
                    }
                }
                .background {
                    HoldToSelect(
                        onBegan: { location in
                            guard let id = photoId(at: location) else { return }
                            holdNumber += 1
                            holdingToSelect = true
                            model.beginDragSelection(at: id)
                        },
                        onChanged: { location in
                            guard holdingToSelect else { return }
                            model.extendDragSelection(over: photoId(at: location))
                        },
                        onEnded: {
                            model.endDragSelection()
                            // Keep the flag a moment, so the lift that ends the hold is not
                            // also taken as a tap on the photo under the finger.
                            let ended = holdNumber
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(300))
                                if holdNumber == ended { holdingToSelect = false }
                            }
                        },
                        onPinchStep: { step in
                            // Spread for bigger photos (fewer columns), pinch for more of them.
                            withAnimation(.spring(duration: 0.3)) {
                                model.setColumns(count - step, regularWidth: regularWidth)
                            }
                        }
                    )
                }
                .coordinateSpace(.named(Self.gridSpace))
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 92)
            }
            .scrollIndicators(.hidden)
            .sensoryFeedback(.selection, trigger: model.selectedCount) { _, _ in model.isSelecting }
            .refreshable { await model.reload() }
        }
        .overlay(alignment: .bottom) { bottomBar(model) }
    }

    private static let gridSpace = "gridCells"

    /// The thumbnail under a point of the grid, if it is on one.
    private func photoId(at location: CGPoint) -> String? {
        guard let model else { return nil }
        return PhotoHit.id(at: location, frames: cellFrames, order: model.order.map(\.id))
    }

    /// The filtered count is the promise the button makes, so it starts the Session on exactly the
    /// list the Grid is drawing: the ones left to look at. The hearts view is for reading the two
    /// heart colours, so it explains them instead of offering a verb.
    @ViewBuilder
    private func bottomBar(_ model: GridViewModel) -> some View {
        VStack(spacing: 0) {
            if model.isSelecting {
                selectionActionBar(model)
            } else {
                switch model.filter {
                case .all, .passed:
                    hint(source.allowsDeletion
                         ? "Tap a photo to cull from it. Long-press to select, then heart, share or mark for deletion."
                         : "Tap a photo to cull from it. Long-press to select, then heart or share.")
                case .favourites:
                    hint(source == .local
                         ? "Gold = already in Photos. Violet = waits to be saved."
                         : "Gold = already on Immich. Violet = waits for the next push.")
                case .unreviewed:
                    Button("Cull these \(model.order.count)") {
                        guard let first = model.order.first else { return }
                        viewer = ViewerRequest(order: model.order, startAt: first.id, mode: .cull)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.order.isEmpty)
                    .accessibilityIdentifier("grid.cullThese")
                case .toDelete:
                    if let onOpenDeleteReview {
                        Button("Review & delete all marked photos", action: onOpenDeleteReview)
                            .buttonStyle(PrimaryButtonStyle())
                            .accessibilityIdentifier("grid.reviewDelete")
                    } else {
                        hint("Marked for deletion. Nothing is deleted until you confirm in Review & delete.")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 44)
        .padding(.bottom, 10)
        .background {
            LinearGradient(
                colors: [Theme.paper.opacity(0), Theme.paper, Theme.paper],
                startPoint: .top,
                endPoint: .bottom
            )
            // The fade only softens the thumbnails under it; the grid keeps every tap.
            .allowsHitTesting(false)
        }
    }

    private func selectionActionBar(_ model: GridViewModel) -> some View {
        let count = model.selectedCount
        let disabled = count == 0 || model.applyingBulkAction || preparingShare
        let allFaved = model.allSelectedAreFavourites
        let allFlagged = model.allSelectedAreFlaggedForDeletion

        return HStack(spacing: 0) {
            Button {
                Task { await sharePhotos(model.selectedPhotos, using: model) }
            } label: {
                VStack(spacing: 3) {
                    if preparingShare {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.violetInk)
                            .frame(height: 20)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .scaledFont(17, weight: .semibold)
                            .frame(height: 20)
                    }
                    Text(preparingShare ? "Preparing…" : "Share")
                        .scaledFont(11, weight: .semibold)
                }
                .foregroundStyle(disabled ? Theme.faint : Theme.violetInk)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityIdentifier("grid.bulkShare")

            Divider().frame(height: 28)

            Button {
                Task { await model.bulkSetFavourite(!allFaved) }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: allFaved ? "heart.slash" : "heart.fill")
                        .scaledFont(17, weight: .semibold)
                        .frame(height: 20)
                    Text(allFaved ? "Un-heart" : "Heart")
                        .scaledFont(11, weight: .semibold)
                }
                .foregroundStyle(disabled ? Theme.faint : Theme.violetInk)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityIdentifier("grid.bulkFavourite")

            if source.allowsDeletion {
                Divider().frame(height: 28)

                Button {
                    Task { await model.bulkSetFlaggedForDeletion(!allFlagged) }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: allFlagged ? "arrow.uturn.backward" : "trash")
                            .scaledFont(17, weight: .semibold)
                            .frame(height: 20)
                        Text(allFlagged ? "Keep" : "Delete")
                            .scaledFont(11, weight: .semibold)
                    }
                    .foregroundStyle(disabled ? Theme.faint : (allFlagged ? Theme.ink : Theme.conflict))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityIdentifier("grid.bulkDelete")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: 420)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grid.selectionBar")
    }

    private func sharePhotos(_ targets: [PhotoRow], using model: GridViewModel) async {
        guard !preparingShare, !targets.isEmpty else { return }
        preparingShare = true
        defer { preparingShare = false }
        let images = await model.loadShareImages(for: targets)
        guard !images.isEmpty else { return }
        sharePayload = PhotoSharePayload(items: images)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .scaledFont(10.5)
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Nothing to show

    /// What keeps a download from starting now: the button then queues the month instead.
    private var offlineWait: ResumePolicy.Wait? {
        ResumePolicy.wait(network: environment.network.status, wifiOnly: environment.settings.wifiOnly)
    }

    private func emptyMonth(_ model: GridViewModel) -> some View {
        ContentUnavailableView {
            Label {
                Text(source == .local ? "No photos in this month" : "No previews on this phone")
                    .foregroundStyle(Theme.ink)
            } icon: {
                Image(systemName: "square.grid.2x2")
                    .foregroundStyle(Theme.violet)
            }
        } description: {
            Text(source == .local
                 ? "Apple Photos has no still images in \(MonthText.long(model.month))."
                 : "\(MonthText.long(model.month)) is on the server only. Download it and its thumbnails appear here.")
                .foregroundStyle(Theme.muted)
        } actions: {
            if source == .immich {
                Button(home == nil ? "Back to the months" : (offlineWait.needsNetwork ? "Download when online" : "Download this month")) {
                    if home != nil {
                        Task { await environment.syncCoordinator.download([model.month]) }
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 260)
                .accessibilityIdentifier("grid.download")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyFilter(_ model: GridViewModel) -> some View {
        let heading: String = {
            switch model.filter {
            case .favourites: return "No hearts in this month yet"
            case .toDelete: return "Nothing marked for deletion in this month"
            case .passed: return "Nothing passed in this month yet"
            default: return "Every photo here has been looked at"
            }
        }()
        return VStack(spacing: 8) {
            Text(heading)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.ink)
            Text("Switch the filter back to All to see the whole month.")
                .scaledFont(12)
                .foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The viewer

/// What the Grid hands the viewer: the list it is drawing, where to start, and whether this is a
/// look or a Session.
private struct ViewerRequest: Identifiable, Equatable {
    var order: [PhotoRow]
    var startAt: String
    var mode: ViewerMode
    var hint: CullStartHint = .none

    var id: String { "\(mode)-\(startAt)" }
}

/// One viewer with two modes rather than two viewers. Browsing decides nothing and offers "Cull
/// from here", which turns the same list into a Session at the photo on screen without going back
/// to the Grid first.
private struct PhotoViewer: View {
    let request: ViewerRequest
    let source: PhotoSource
    var onOpenDeleteReview: (() -> Void)?

    @State private var mode: ViewerMode
    /// The photo on screen right now. Browsing pages freely, so "Cull from here" means this one,
    /// not the one that was tapped in the Grid.
    @State private var currentId: String?

    init(request: ViewerRequest, source: PhotoSource, onOpenDeleteReview: (() -> Void)? = nil) {
        self.request = request
        self.source = source
        self.onOpenDeleteReview = onOpenDeleteReview
        _mode = State(initialValue: request.mode)
    }

    var body: some View {
        CullView(
            order: request.order,
            startAt: currentId ?? request.startAt,
            mode: mode,
            source: source,
            onCurrentChange: { currentId = $0 },
            onOpenDeleteReview: onOpenDeleteReview,
            startHint: request.hint
        )
            // The mode decides what a tap means, so flipping it starts the viewer over as a Session.
            .id(mode)
            .overlay(alignment: .bottom) {
                if mode == .browse {
                    Button("Cull from here") {
                        mode = .cull
                    }
                    .buttonStyle(.plain)
                    .scaledFont(11.5, weight: .semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.bottom, 40)
                    .accessibilityIdentifier("grid.cullFromHere")
                }
            }
    }
}

// MARK: - Pieces

/// The day a run of thumbnails belongs to, with how many of them the filter left.
private struct DayHeader: View {
    let day: Date
    let count: Int
    let filter: GridFilter

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(day, format: .dateTime.weekday(.wide).day().month(.wide))
                .scaledFont(11, weight: .semibold)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Text(filter == .favourites ? Plural.hearts(count) : Plural.photos(count))
                .scaledFont(11)
                .foregroundStyle(Theme.muted)
        }
        .padding(.top, 12)
        .padding(.bottom, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper)
    }
}

private enum CellSelectionState {
    case none
    case unselected
    case selected
}

private struct GridCell: View {
    let photo: PhotoRow
    let square: Bool
    let pixels: CGFloat
    var selectionState: CellSelectionState = .none

    var body: some View {
        Color.clear
            .aspectRatio(square ? 1 : photo.aspectRatio, contentMode: .fit)
            .overlay {
                ThumbnailView(
                    assetId: photo.id,
                    month: photo.month,
                    size: .thumbnail,
                    maxPixel: pixels,
                    source: photo.source,
                    contentMode: square ? .fill : .fit
                )
            }
            .overlay {
                if selectionState == .selected {
                    Theme.violet.opacity(0.18)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                if selectionState == .selected {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Theme.violet, lineWidth: 2.5)
                }
            }
            .overlay(alignment: .bottomTrailing) { FavouriteBadge(photo: photo).padding(3) }
            .overlay(alignment: .topTrailing) {
                if selectionState != .none {
                    Image(systemName: selectionState == .selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(selectionState == .selected ? Theme.violet : .white.opacity(0.9))
                        .background(
                            Circle()
                                .fill(selectionState == .selected ? Color.white : Color.black.opacity(0.32))
                                .padding(2)
                        )
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .padding(4)
                        .accessibilityIdentifier("grid.selected.\(photo.id)")
                }
            }
            .overlay(alignment: .topLeading) {
                if photo.isReviewed {
                    Circle()
                        .fill(.white.opacity(0.95))
                        .frame(width: 5, height: 5)
                        .shadow(color: .black.opacity(0.45), radius: 1)
                        .padding(4)
                        .accessibilityIdentifier("grid.reviewed.\(photo.id)")
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("grid.cell.\(photo.id)")
    }
}

/// A photo of the month still on its way: a dashed square in its place, the shape it will have
/// once it lands.
private struct ArrivingCell: View {
    let photo: PhotoRow
    let square: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(Theme.greyBar, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .aspectRatio(square ? 1 : photo.aspectRatio, contentMode: .fit)
            .accessibilityElement()
            .accessibilityLabel("Not here yet")
            .accessibilityIdentifier("grid.arriving.\(photo.id)")
    }
}

/// Gold for "already on the server", violet for "pending push", red for a conflict, and a
/// different shape entirely for a heart that was taken away.
struct FavouriteBadge: View {
    let photo: PhotoRow
    var large = false

    var body: some View {
        if let look = FavouriteLook(photo: photo) {
            Image(systemName: look.symbol)
                .font(large ? .title3 : .caption)
                .foregroundStyle(look.colour)
                .padding(2)
                .background(.black.opacity(0.35), in: Circle())
                .accessibilityLabel(look.title)
                .accessibilityIdentifier("badge.\(look.state).\(photo.id)")
        }
    }
}
