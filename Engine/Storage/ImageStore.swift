import Foundation
import ImageIO
import UIKit

/// Decodes preview and thumbnail files off the main thread with ImageIO downsampling, keeping
/// thumbnails and full-screen previews in separate memory-bounded caches.
actor ImageStore: PhotoImageLoader {
    private let fileStore: FileStore
    private let cache: SplitImageCache
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init(fileStore: FileStore) {
        self.fileStore = fileStore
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

    func image(
        assetId: String,
        month: MonthKey,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) async -> UIImage? {
        let key = PhotoImageCachePolicy.key(assetId: assetId, size: size, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key, size: size) { return cached }
        if let running = inFlight[key] { return await running.value }

        let url = fileStore.url(assetId: assetId, month: month, size: size)
        let target = CGFloat(PhotoImageCachePolicy.bucket(for: maxPixel))
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            Self.downsample(at: url, maxPixel: target)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { cache.setObject(image, forKey: key, size: size) }
        return image
    }

    /// Warm the neighbours (n−2…n+2) so the next swipe or tap draws on frame 0.
    func prefetch(
        _ photos: [(assetId: String, month: MonthKey)],
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) {
        for photo in photos {
            let key = PhotoImageCachePolicy.key(assetId: photo.assetId, size: size, maxPixel: maxPixel)
            guard cache.object(forKey: key, size: size) == nil, inFlight[key] == nil else { continue }
            Task { _ = await image(assetId: photo.assetId, month: photo.month, size: size, maxPixel: maxPixel) }
        }
    }

    func empty() {
        cache.removeAllObjects()
    }

    nonisolated static func downsample(at url: URL, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }
}
