import SwiftUI

/// Preview and batch-confirmation screen for photos flagged for deletion in Local mode.
///
/// Users inspect every flagged thumbnail, tap to view full-screen or unflag individual keepers,
/// and tap "Delete all N photos" once to run a single batched `PHAssetChangeRequest.deleteAssets`
/// transaction (which moves them to Apple Photos' Recently Deleted album for 30 days after one
/// system confirmation prompt).
struct LocalDeleteReviewView: View {
    let model: LocalHomeViewModel

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    @State private var inspectPhoto: PhotoRow?
    @State private var deletedCount: Int?
    @State private var confirmingKeepAll = false
    @State private var selection = PhotoSelection()
    @State private var cellFrames: [String: CGRect] = [:]

    private var columns: Int { sizeClass == .regular ? 5 : 3 }
    private var photos: [PhotoRow] { model.snapshot.flaggedForDeletion }
    private var bytes: Int { model.snapshot.flaggedForDeletionBytes }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if photos.isEmpty {
                emptyState
            } else {
                header
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                grid
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle(selection.isSelecting ? "\(selection.count) selected" : "To delete")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if selection.isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { selection.clear() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("local.deleteReview.selectDone")
                }
            }
        }
        .onChange(of: photos.map(\.id)) { _, order in selection.keep(only: order) }
        .toolbarBackground(Theme.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if !photos.isEmpty {
                bottomActions
            }
        }
        .fullScreenCover(item: $inspectPhoto) { photo in
            InspectDeletionPhotoSheet(
                photos: photos,
                startAt: photo.id,
                onKeep: { id in
                    Task { await model.unflagForDeletion(id) }
                }
            )
            .environment(environment)
            .presentationBackground(.clear)
        }
        .confirmationDialog(
            "Keep all \(Plural.photos(photos.count))?",
            isPresented: $confirmingKeepAll,
            titleVisibility: .visible
        ) {
            Button("Keep all photos") {
                Task { await model.clearAllDeletionFlags() }
            }
            .accessibilityIdentifier("local.deleteReview.keepAll.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every photo from the deletion queue without deleting anything.")
        }
        .task { await model.refresh() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("local.deleteReview")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("To delete")
                    .scaledFont(28, design: .serif)
                    .foregroundStyle(Theme.ink)
                Text(Plural.photos(photos.count))
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.conflict)
            }
            Text(subtitle)
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("local.deleteReview.summary")

            if let error = model.errorMessage {
                Text(error)
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Theme.conflict)
                    .padding(.top, 4)
            }
        }
        .padding(.bottom, 12)
    }

    private var subtitle: String {
        let sizeNote = bytes > 0 ? "About \(ByteText.short(bytes)) · " : ""
        return "\(sizeNote)Tap a photo to look at it, or hold to select several. Deleted photos move to Recently Deleted for 30 days."
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                spacing: 8
            ) {
                ForEach(photos) { photo in
                    DeletionPreviewCell(
                        photo: photo,
                        selecting: selection.isSelecting,
                        selected: selection.contains(photo.id),
                        onInspect: {
                            guard !selection.holding else { return }
                            if selection.isSelecting {
                                selection.toggle(photo.id)
                            } else {
                                inspectPhoto = photo
                            }
                        },
                        onKeep: { Task { await model.unflagForDeletion(photo.id) } }
                    )
                    .selectionFrame(photo.id, in: "deleteReview", into: $cellFrames)
                }
            }
            .holdToSelect(selection, order: photos.map(\.id), frames: cellFrames, space: "deleteReview")
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder
    private var bottomActions: some View {
        if selection.isSelecting {
            selectionActions
        } else {
            allActions
        }
    }

    /// With photos selected: delete just those, or keep just those.
    private var selectionActions: some View {
        HStack(spacing: 10) {
            Button {
                let ids = Array(selection.ids)
                Task {
                    await model.setFlaggedForDeletion(false, ids: ids)
                    selection.clear()
                }
            } label: {
                Label("Keep \(selection.count)", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("local.deleteReview.keepSelected")

            Button {
                let ids = Array(selection.ids)
                Task {
                    let count = await model.deleteAllFlagged(ids: ids)
                    selection.clear()
                    if count > 0, photos.isEmpty { deletedCount = count }
                }
            } label: {
                Label("Delete \(selection.count)", systemImage: "trash.fill")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight)
                    .background(Theme.conflict, in: RoundedRectangle(cornerRadius: Theme.buttonRadius))
            }
            .buttonStyle(.plain)
            .disabled(model.deletingPhotos)
            .accessibilityIdentifier("local.deleteReview.deleteSelected")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.paper.shadow(color: Theme.ink.opacity(0.06), radius: 6, y: -2))
    }

    private var allActions: some View {
        VStack(spacing: 8) {
            Button {
                Task {
                    let count = await model.deleteAllFlagged()
                    if count > 0 {
                        deletedCount = count
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if model.deletingPhotos {
                        ProgressView().tint(.white).controlSize(.small)
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text(deleteButtonTitle)
                }
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight)
                .padding(.horizontal, 14)
                .background(Theme.conflict, in: RoundedRectangle(cornerRadius: Theme.buttonRadius))
                .opacity(model.deletingPhotos ? 0.6 : 1)
            }
            .buttonStyle(.plain)
            .disabled(model.deletingPhotos)
            .accessibilityIdentifier("local.deleteReview.confirm")

            Button("Keep all") {
                confirmingKeepAll = true
            }
            .buttonStyle(.plain)
            .scaledFont(13.5, weight: .semibold)
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 34)
            .accessibilityIdentifier("local.deleteReview.keepAll")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(Theme.paper.shadow(color: Theme.ink.opacity(0.06), radius: 6, y: -2))
    }

    private var deleteButtonTitle: String {
        if model.deletingPhotos { return "Deleting…" }
        if bytes > 0 {
            return "Delete all \(Plural.photos(photos.count)) · \(ByteText.short(bytes))"
        }
        return "Delete all \(Plural.photos(photos.count))"
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: deletedCount != nil ? "checkmark.circle.fill" : "trash")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(deletedCount != nil ? Theme.ok : Theme.muted)

            Text(deletedCount != nil ? "Moved to Recently Deleted" : "Nothing marked for deletion")
                .scaledFont(20, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("local.deleteReview.empty")

            if let deletedCount {
                let pronoun = deletedCount == 1 ? "it" : "them"
                Text("\(Plural.photos(deletedCount)) moved to Apple Photos' Recently Deleted album. You can recover \(pronoun) there for 30 days.")
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            } else {
                Text("Swipe up on any photo while culling in the Local tab to stage it here for review.")
                    .scaledFont(14)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }

            Button("Back to Local") { dismiss() }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 240)
                .padding(.top, 6)
                .accessibilityIdentifier("local.deleteReview.done")
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One flagged photo in the deletion preview grid: thumbnail, subtle red border, and a one-tap
/// "Keep" button in the corner so you can rescue keepers without leaving the review grid.
private struct DeletionPreviewCell: View {
    let photo: PhotoRow
    var selecting = false
    var selected = false
    var onInspect: () -> Void
    var onKeep: () -> Void

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ThumbnailView(
                    assetId: photo.id,
                    month: photo.month,
                    size: .thumbnail,
                    maxPixel: 300,
                    source: .local,
                    contentMode: .fill
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.conflict.opacity(0.7), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onInspect)
            .overlay(alignment: .topTrailing) {
                if selecting {
                    SelectionMark(selected: selected)
                } else {
                    Button(action: onKeep) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.72), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .accessibilityLabel("Keep photo")
                    .accessibilityIdentifier("local.deleteReview.keep.\(photo.id)")
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(MonthText.short(photo.month))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(5)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("local.deleteReview.cell.\(photo.id)")
    }
}

/// Full-screen inspection of a photo in the deletion queue, with a bottom button to unflag/keep it.
private struct InspectDeletionPhotoSheet: View {
    let photos: [PhotoRow]
    let startAt: String
    var onKeep: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentId: String?

    var body: some View {
        let activeId = currentId ?? startAt
        CullView(
            order: photos,
            startAt: startAt,
            mode: .browse,
            source: .local,
            onCurrentChange: { currentId = $0 }
        )
        .overlay(alignment: .bottom) {
            Button {
                onKeep(activeId)
                dismiss()
            } label: {
                Label("Keep this photo", systemImage: "arrow.uturn.backward")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.primaryFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 58)
            .accessibilityIdentifier("local.deleteReview.inspectKeep")
        }
    }
}
