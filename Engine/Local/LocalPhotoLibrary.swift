import CoreGraphics
import Foundation
import UIKit

/// Authorization state for the user's on-device Apple Photos library.
enum LocalAuthorizationStatus: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted

    var canReadPhotos: Bool {
        self == .authorized || self == .limited
    }
}

/// Lightweight metadata for one still image in the user's on-device Apple Photos library.
struct LocalAssetMetadata: Sendable, Equatable, Identifiable {
    var id: String
    var month: MonthKey
    var creationDate: Date
    var localDateTime: Date
    var width: Int
    var height: Int
    var isFavorite: Bool
    var fileBytes: Int?
    /// True when Apple Photos tagged this image with `.photoScreenshot`.
    var isScreenshot: Bool = false
}

/// Testable seam for iOS PhotoKit (`PhotoKitLibrary` on device, `FakeLocalPhotoLibrary` in tests
/// and UI-test mode). Only still images (`PHAssetMediaType.image`) are surfaced.
protocol LocalPhotoLibrary: Sendable {
    func authorizationStatus() -> LocalAuthorizationStatus
    func requestAuthorization() async -> LocalAuthorizationStatus
    func fetchAllImages() async -> [LocalAssetMetadata]
    func image(for id: String, maxPixel: CGFloat) async -> UIImage?
    /// Streams an opportunistic fast thumbnail first (if available locally) followed by the full
    /// high-quality image once ready (including iCloud downloads).
    func progressiveImage(for id: String, maxPixel: CGFloat) -> AsyncStream<UIImage>
    func prefetch(ids: [String], maxPixel: CGFloat) async
    func details(for id: String) async -> PhotoDetails?
    /// Lightweight original filename lookup used only to tie-break burst-photo metadata matches.
    func originalFilename(for id: String) async -> String?
    /// Batched `PHAssetChangeRequest.isFavorite` mutation in one `performChanges` transaction.
    func applyFavorites(setTrue: [String], setFalse: [String]) async throws
    /// Batched `PHAssetChangeRequest.deleteAssets` mutation in one `performChanges` transaction
    /// (iOS moves deleted assets into Recently Deleted after a single system confirmation).
    func deleteAssets(ids: [String]) async throws
    func estimateBytes(for ids: [String]) async -> Int
    /// Registers a change observer for external Apple Photos edits; caller retains the token.
    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject?
}

extension LocalPhotoLibrary {
    func progressiveImage(for id: String, maxPixel: CGFloat) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            let task = Task {
                if let img = await self.image(for: id, maxPixel: maxPixel) {
                    continuation.yield(img)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// `PhotoImageLoader` backed by `LocalPhotoLibrary`, keeping grid thumbnails and full-screen
/// previews in separate memory-bounded caches so paging draws synchronously on frame 0.
actor LocalPhotoImageLoader: PhotoImageLoader {
    private let library: any LocalPhotoLibrary
    private let cache: SplitImageCache
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init(library: any LocalPhotoLibrary) {
        self.library = library
        self.cache = SplitImageCache()
    }

    nonisolated func cachedImage(
        assetId: String,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) -> UIImage? {
        let key = PhotoImageCachePolicy.key(assetId: assetId, size: size, maxPixel: maxPixel)
        return cache.object(forKey: key, size: size)
    }

    /// Streams cached high-res immediately when warm, otherwise yields fast degraded thumbnail
    /// first and caches the final full-res delivery from PhotoKit / iCloud.
    func progressiveImage(
        assetId: String,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) -> AsyncStream<UIImage> {
        let key = PhotoImageCachePolicy.key(assetId: assetId, size: size, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key, size: size) {
            return AsyncStream { continuation in
                continuation.yield(cached)
                continuation.finish()
            }
        }
        let library = self.library
        let cache = self.cache
        let target = CGFloat(PhotoImageCachePolicy.bucket(for: maxPixel))
        return AsyncStream { continuation in
            let task = Task {
                var latest: UIImage?
                for await frame in library.progressiveImage(for: assetId, maxPixel: target) {
                    guard !Task.isCancelled else { break }
                    latest = frame
                    continuation.yield(frame)
                }
                if let latest {
                    cache.setObject(latest, forKey: key, size: size)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func image(
        assetId: String,
        month: MonthKey,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) async -> UIImage? {
        let key = PhotoImageCachePolicy.key(assetId: assetId, size: size, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key, size: size) { return cached }
        if let running = inFlight[key] { return await running.value }

        let library = self.library
        let target = CGFloat(PhotoImageCachePolicy.bucket(for: maxPixel))
        let task = Task { () -> UIImage? in
            await library.image(for: assetId, maxPixel: target)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { cache.setObject(image, forKey: key, size: size) }
        return image
    }

    func prefetch(
        _ photos: [(assetId: String, month: MonthKey)],
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) async {
        let target = CGFloat(PhotoImageCachePolicy.bucket(for: maxPixel))
        await library.prefetch(ids: photos.map(\.assetId), maxPixel: target)
        for photo in photos {
            let key = PhotoImageCachePolicy.key(assetId: photo.assetId, size: size, maxPixel: maxPixel)
            guard cache.object(forKey: key, size: size) == nil, inFlight[key] == nil else { continue }
            Task { _ = await image(assetId: photo.assetId, month: photo.month, size: size, maxPixel: maxPixel) }
        }
    }

    func empty() {
        cache.removeAllObjects()
    }
}
