import SwiftUI

/// Quick-clean view for iPhone/iPad screenshots in Apple Photos: lets the user sweep through
/// screenshots using the exact same thumb-culling viewer (swipe down to mark for deletion) and
/// jump straight into Delete Review to free space in one batch.
struct LocalScreenshotsView: View {
    let model: LocalHomeViewModel
    var onOpenDeleteReview: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var photos: [PhotoRow] = []
    @State private var loaded = false
    @State private var startAt: String?
    @State private var culling = false

    private var columns: Int { sizeClass == .regular ? 5 : 3 }
    private var flaggedCount: Int { photos.count(where: \.flaggedForDeletion) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if !loaded {
                    SkeletonGrid(columns: columns)
                        .padding(.top, 14)
                } else if photos.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(Theme.ok)
                        Text("No screenshots found")
                            .scaledFont(18, weight: .semibold)
                            .foregroundStyle(Theme.ink)
                        Text("Your Apple Photos library has no screenshots to clean up.")
                            .scaledFont(13.5)
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                    .padding(.horizontal, 32)
                } else {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns),
                        spacing: 6
                    ) {
                        ForEach(photos) { photo in
                            screenshotCell(photo)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                }
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle("Screenshots")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .fullScreenCover(isPresented: $culling) {
            CullView(
                order: photos,
                startAt: startAt ?? photos.first?.id,
                mode: .cull,
                source: .local,
                onOpenDeleteReview: onOpenDeleteReview
            )
            .environment(environment)
        }
        .onChange(of: culling) { _, open in
            if !open {
                Task {
                    await reload()
                    await model.refresh()
                }
            }
        }
        .task { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await reload() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("local.screenshots")
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Screenshots")
                    .scaledFont(28, design: .serif)
                    .foregroundStyle(Theme.ink)
                Text(loaded ? Plural.photos(photos.count) : "Loading…")
                    .scaledFont(13.5, weight: .semibold)
                    .foregroundStyle(Theme.muted)
            }
            Text("Swipe down while culling to mark old screenshots for deletion. Nothing is deleted until you confirm in Review & delete.")
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(photos.isEmpty ? "No screenshots" : "Cull \(Plural.photos(photos.count))") {
                    startAt = photos.first { !$0.isReviewed }?.id ?? photos.first?.id
                    culling = true
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(photos.isEmpty)
                .accessibilityIdentifier("local.screenshots.cull")

                if flaggedCount > 0 {
                    Button("Review (\(flaggedCount))", action: onOpenDeleteReview)
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("local.screenshots.reviewDelete")
                }
            }
            .padding(.top, 6)
        }
        .panel()
    }

    private func screenshotCell(_ photo: PhotoRow) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ThumbnailView(
                    assetId: photo.id,
                    month: photo.month,
                    size: .thumbnail,
                    maxPixel: 260,
                    source: .local,
                    contentMode: .fill
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if photo.flaggedForDeletion {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Theme.conflict, lineWidth: 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                FavouriteBadge(photo: photo).padding(4)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                startAt = photo.id
                culling = true
            }
            .contextMenu {
                Button(role: photo.flaggedForDeletion ? nil : .destructive) {
                    Task {
                        try? await environment.localStore.setFlaggedForDeletion(!photo.flaggedForDeletion, for: photo.id)
                        await reload()
                        await model.refresh()
                    }
                } label: {
                    Label(
                        photo.flaggedForDeletion ? "Keep screenshot" : "Mark for deletion",
                        systemImage: photo.flaggedForDeletion ? "arrow.uturn.backward" : "trash"
                    )
                }
            }
            .accessibilityIdentifier("local.screenshots.cell.\(photo.id)")
    }

    private func reload() async {
        photos = await environment.localStore.screenshots()
        loaded = true
    }
}
