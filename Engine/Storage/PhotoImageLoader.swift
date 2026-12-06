import CoreGraphics
import Foundation
import UIKit

/// Shared sizing & cache-key defaults so `CullView` and `CullSession.prefetchNeighbours()` always
/// hit the exact same decoded `NSCache` entries without double-decoding.
enum PhotoImageCachePolicy {
    /// Fixed crisp retina target for full-screen culling previews (shared by viewer + prefetcher).
    static let viewerPreviewMaxPixel: CGFloat = 1600

    static func bucket(for maxPixel: CGFloat) -> Int {
        max(64, Int((maxPixel / 64).rounded()) * 64)
    }

    static func key(assetId: String, size: ImmichClient.ThumbnailSize, maxPixel: CGFloat) -> String {
        "\(assetId)-\(size.rawValue)-\(bucket(for: maxPixel))"
    }
}

/// Thread-safe `NSCache` wrapper (`NSCache` is documented thread-safe by Apple) with explicit byte
/// cost accounting so UI views can perform instant synchronous cache hits without risking OOM.
final class SendableImageCache: @unchecked Sendable {
    private let storage = NSCache<NSString, UIImage>()

    init(countLimit: Int, totalCostLimit: Int = 0, clearOnMemoryWarning: Bool = true) {
        storage.countLimit = countLimit
        if totalCostLimit > 0 {
            storage.totalCostLimit = totalCostLimit
        }
        if clearOnMemoryWarning {
            NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.storage.removeAllObjects()
            }
        }
    }

    func object(forKey key: String) -> UIImage? {
        storage.object(forKey: key as NSString)
    }

    func setObject(_ image: UIImage, forKey key: String) {
        storage.setObject(image, forKey: key as NSString, cost: Self.decodedByteCost(of: image))
    }

    func removeAllObjects() {
        storage.removeAllObjects()
    }

    private static func decodedByteCost(of image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(1, cg.bytesPerRow * cg.height)
        }
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return max(1, w * h * 4)
    }
}

/// Separate memory-bounded caches for grid thumbnails (many small bitmaps) vs full-screen previews
/// (a dozen large bitmaps) so scrolling a 4-column grid never evicts culling previews and long
/// culling sessions stay within a predictable RAM budget.
final class SplitImageCache: Sendable {
    private let thumbnails: SendableImageCache
    private let previews: SendableImageCache

    init(
        thumbnailCountLimit: Int = 320,
        thumbnailBytesLimit: Int = 24 * 1024 * 1024,
        previewCountLimit: Int = 16,
        previewBytesLimit: Int = 80 * 1024 * 1024
    ) {
        self.thumbnails = SendableImageCache(countLimit: thumbnailCountLimit, totalCostLimit: thumbnailBytesLimit)
        self.previews = SendableImageCache(countLimit: previewCountLimit, totalCostLimit: previewBytesLimit)
    }

    private func bucket(for size: ImmichClient.ThumbnailSize) -> SendableImageCache {
        switch size {
        case .thumbnail: return thumbnails
        case .preview: return previews
        }
    }

    func object(forKey key: String, size: ImmichClient.ThumbnailSize) -> UIImage? {
        bucket(for: size).object(forKey: key)
    }

    func setObject(_ image: UIImage, forKey key: String, size: ImmichClient.ThumbnailSize) {
        bucket(for: size).setObject(image, forKey: key)
    }

    func removeAllObjects() {
        thumbnails.removeAllObjects()
        previews.removeAllObjects()
    }
}

/// Abstracts how thumbnails and full-screen previews are loaded and prefetched for both photo
/// sources: `ImageStore` (ImageIO downsampling from `FileStore`) for Immich, and
/// `LocalPhotoImageLoader` (`PHCachingImageManager`) for on-device Apple Photos.
protocol PhotoImageLoader: Sendable {
    /// Instant synchronous lookup for warm in-memory images so paging renders on frame 0 with zero flash.
    nonisolated func cachedImage(
        assetId: String,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) -> UIImage?

    func image(
        assetId: String,
        month: MonthKey,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) async -> UIImage?

    func prefetch(
        _ photos: [(assetId: String, month: MonthKey)],
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) async
}

extension PhotoImageLoader {
    nonisolated func cachedImage(
        assetId: String,
        size: ImmichClient.ThumbnailSize,
        maxPixel: CGFloat
    ) -> UIImage? {
        nil
    }
}
