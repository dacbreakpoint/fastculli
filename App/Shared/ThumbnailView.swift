import SwiftUI

/// One decoded photo from the active photo source (`ImageStore` for Immich, `LocalPhotoImageLoader`
/// for Apple Photos). Checks the thread-safe in-memory `NSCache` synchronously on frame 0 so
/// prefetched neighbours draw instantly with zero flash; otherwise decodes off the main thread
/// (and streams progressive iCloud frames for Local previews with a delayed spinner after 250 ms).
struct ThumbnailView: View {
    let assetId: String
    let month: MonthKey
    let size: ImmichClient.ThumbnailSize
    let maxPixel: CGFloat
    var source: PhotoSource = .immich
    var contentMode: ContentMode = .fill
    /// The grid wants a neutral placeholder; the viewer wants pure black behind a letterboxed photo.
    var background: Color = Color(white: 0.12)

    @Environment(AppEnvironment.self) private var environment
    @State private var image: UIImage?
    @State private var showSlowSpinner = false

    private var displayedImage: UIImage? {
        image ?? environment.imageLoader(for: source).cachedImage(
            assetId: assetId, size: size, maxPixel: maxPixel
        )
    }

    var body: some View {
        ZStack {
            background
            if let img = displayedImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if showSlowSpinner {
                ProgressView()
                    .tint(.white.opacity(0.65))
                    .controlSize(.regular)
            }
        }
        .clipped()
        .task(id: "\(source.rawValue)-\(assetId)-\(size.rawValue)") {
            let loader = environment.imageLoader(for: source)
            if let cached = loader.cachedImage(assetId: assetId, size: size, maxPixel: maxPixel) {
                image = cached
                showSlowSpinner = false
                return
            }

            image = nil
            showSlowSpinner = false

            let spinnerTask: Task<Void, Never>? = size == .preview ? Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled && image == nil {
                    showSlowSpinner = true
                }
            } : nil
            defer { spinnerTask?.cancel() }

            if source == .local, size == .preview {
                let stream = await environment.localImageLoader.progressiveImage(
                    assetId: assetId, size: size, maxPixel: maxPixel
                )
                for await frame in stream {
                    guard !Task.isCancelled else { break }
                    image = frame
                    showSlowSpinner = false
                }
            } else {
                let loaded = await loader.image(
                    assetId: assetId, month: month, size: size, maxPixel: maxPixel
                )
                if !Task.isCancelled {
                    image = loaded
                    showSlowSpinner = false
                }
            }
        }
    }
}
