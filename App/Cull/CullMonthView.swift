import SwiftUI

/// The month start card: the step between picking a month on the ribbon and culling it.
///
/// It answers three questions before a single photo moves: how far through this month am I, what
/// is actually left, and where do I want to start. The three piles are shown as thumbnails, so
/// "what have I done to this month" is something you look at rather than something you count.
struct CullMonthView: View {
    let month: MonthKey
    var source: PhotoSource = .immich
    /// Local mode: open the Deletion Review screen (from the "To delete" pile or end card).
    var onOpenDeleteReview: (() -> Void)? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var overview = MonthOverview(photos: [])
    @State private var cursorIndex = 0
    @State private var group: MonthGroup = .toLookAt
    @State private var start: StartPoint?
    @State private var loaded = false

    struct StartPoint: Identifiable, Hashable {
        var id: String
        var order: [PhotoRow]
        var startAt: String?
        /// The whole month, rather than one pile of it: the Session grows as previews land.
        var wholeMonth: Bool

        static func == (lhs: StartPoint, rhs: StartPoint) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    private var columns: Int { sizeClass == .regular ? 6 : 3 }

    private var resumeIndex: Int {
        guard !overview.photos.isEmpty else { return 0 }
        return min(max(cursorIndex, 0), overview.photos.count - 1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                card
                    .skeleton(!loaded)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                chips
                    .padding(.top, 12)

                if !loaded {
                    SkeletonGrid(columns: columns)
                        .padding(.top, 8)
                } else {
                    pile
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }

                if overview.photos.isEmpty, loaded {
                    Text(source == .local
                         ? "No photos from \(MonthText.long(month)) in Apple Photos."
                         : "Nothing from \(MonthText.long(month)) is on this \(deviceWord). Download the month on Home first.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .accessibilityIdentifier("cullMonth.groupEmpty")
                }

                Text(methodBlurb)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 16)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // The viewer is edge to edge on black, so it covers the stack instead of joining it.
        .fullScreenCover(item: $start) { point in
            CullView(
                order: point.order,
                startAt: point.startAt,
                source: source,
                watching: (source == .immich && point.wholeMonth) ? month : nil,
                onOpenDeleteReview: onOpenDeleteReview
            )
            .environment(environment)
        }
        .task { await load() }
        .task {
            // Immich: a month still coming down fills in while this card is up.
            guard source == .immich else { return }
            let watch = environment.repository.watchArrivals(in: month)
            var last: MonthArrivals?
            do {
                for try await arrivals in watch {
                    if let last, last.here != arrivals.here {
                        await load()
                        try await Task.sleep(for: .seconds(1))
                    }
                    last = arrivals
                }
            } catch {}
        }
        .onChange(of: start) { _, value in
            // Back from a Session: the piles and the cursor moved.
            if value == nil { Task { await load() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && source == .local {
                Task { await load() }
            }
        }
        .accessibilityIdentifier("cullMonth")
    }

    // MARK: - The card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MonthText.name(month))
                    .font(Theme.monthTitle(30))
                    .foregroundStyle(Theme.ink)
                Text(String(month.year))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 12) {
                ProgressRing(progress: overview.progress, percent: overview.percent)
                sentence
            }
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(sentenceText)
            .accessibilityIdentifier("cullMonth.counts")

            Button(resumeIndex > 0 ? "Continue at photo \(resumeIndex + 1)" : "Start culling") {
                begin("resume", overview.photos, at: overview.photos[safe: resumeIndex]?.id)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(overview.photos.isEmpty)
            .padding(.top, 14)
            .accessibilityIdentifier("cullMonth.resume")

            if resumeIndex > 0 {
                Button {
                    begin("beginning", overview.photos, at: overview.photos.first?.id)
                } label: {
                    Text("Start from the beginning")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.top, 8)
                .accessibilityIdentifier("cullMonth.fromStart")
            }
        }
        .panel()
    }

    /// "120 of 340 looked at · 41 hearts · 220 still to look at", the hearts in violet.
    private var sentence: Text {
        let hearts = Text(Plural.hearts(overview.hearted))
            .foregroundStyle(Theme.violetInk)
            .fontWeight(.semibold)
        let base = Text("\(overview.reviewed) of \(overview.total) looked at · ")
        let tail: Text
        if overview.isFinished {
            tail = Text(" · all looked at")
        } else {
            tail = Text(" · \(overview.count(in: .toLookAt)) still to look at")
        }
        return (base + hearts + tail)
            .font(.system(size: 12))
            .foregroundStyle(Theme.muted)
    }

    private var sentenceText: String {
        let tail = overview.isFinished ? "all looked at" : "\(overview.count(in: .toLookAt)) still to look at"
        return "\(overview.reviewed) of \(overview.total) looked at · \(Plural.hearts(overview.hearted)) · \(tail)"
    }

    // MARK: - The piles

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MonthGroup.groups(for: source)) { candidate in
                    let activeColor = candidate == .toDelete ? Theme.conflict : Theme.violet
                    Button {
                        group = candidate
                    } label: {
                        Text("\(chipTitle(candidate)) · \(overview.count(in: candidate))")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(group == candidate ? activeColor : Theme.muted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                group == candidate ? activeColor.opacity(0.12) : Theme.panel,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(group == candidate ? .isSelected : [])
                    .accessibilityIdentifier("cullMonth.group.\(candidate.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cullMonth.groups")
    }

    private func chipTitle(_ group: MonthGroup) -> String {
        switch group {
        case .toLookAt: return "Still to look at"
        case .hearted: return "Hearted"
        case .passed: return "Passed"
        case .toDelete: return "To delete"
        }
    }

    @ViewBuilder
    private var pile: some View {
        let photos = overview.photos(in: group)

        if photos.isEmpty {
            if !overview.photos.isEmpty {
                Text(group.emptyText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("cullMonth.groupEmpty")
            }
        } else {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns),
                spacing: 5
            ) {
                ForEach(photos) { photo in
                    cell(photo, in: photos)
                }
            }

            if group == .toDelete, let onOpenDeleteReview {
                Button("Review & delete all marked photos", action: onOpenDeleteReview)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.conflict)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .accessibilityIdentifier("cullMonth.reviewDelete")
            } else {
                Button("Cull these \(photos.count)") {
                    begin(group.rawValue, photos, at: photos.first?.id)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.violetInk)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .accessibilityIdentifier("cullMonth.cullGroup")
            }
        }
    }

    private func cell(_ photo: PhotoRow, in photos: [PhotoRow]) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ThumbnailView(
                    assetId: photo.id,
                    month: photo.month,
                    size: .thumbnail,
                    maxPixel: 200,
                    source: source
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topLeading) {
                // The looked-at mark, the same tiny white dot the Grid uses.
                if photo.isReviewed {
                    Circle()
                        .fill(.white.opacity(0.9))
                        .frame(width: 6, height: 6)
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let look = FavouriteLook(photo: photo) {
                    HeartGlyph(look: look, size: 10)
                        .padding(3)
                        .background(.black.opacity(0.35), in: Circle())
                        .padding(4)
                        .accessibilityIdentifier("badge.\(look.state).\(photo.id)")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { begin(group.rawValue, photos, at: photo.id) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("cullMonth.cell.\(photo.id)")
    }

    // MARK: - Plumbing

    private func begin(_ id: String, _ order: [PhotoRow], at photoId: String?) {
        guard !order.isEmpty else { return }
        start = StartPoint(id: id, order: order, startAt: photoId, wholeMonth: order == overview.photos)
    }

    private var methodKind: CullingMethodKind {
        environment.settings.cullingMethodOverride
            ?? CullingMethodFactory.defaultKind(regularWidth: sizeClass == .regular, landscape: false)
    }

    /// "Zones on this iPhone. Tap a quarter of the screen: …"
    private var methodBlurb: String {
        "\(methodKind.title) on this \(deviceWord). \(methodKind.blurb)"
    }

    private var deviceWord: String {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "device"
        #endif
    }

    private func load() async {
        let backend = environment.backend(for: source)
        let photos = await backend.photos(in: month)
        overview = MonthOverview(photos: photos)
        cursorIndex = await backend.cursorIndex(for: month)
        if !loaded { group = overview.suggestedGroup }
        loaded = true
    }
}

/// How far through the month you are, as a violet arc with the percent inside. A ring rather than
/// a bar, because a bar on this screen reads as a download.
private struct ProgressRing: View {
    let progress: Double
    let percent: Int

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.paper, lineWidth: 7)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(Theme.violet, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(percent)%")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
        }
        .frame(width: 64, height: 64)
        .accessibilityHidden(true)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
