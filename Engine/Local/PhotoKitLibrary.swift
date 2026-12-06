import CoreGraphics
import Foundation
import ImageIO
import os
import Photos
import UIKit

/// Real on-device Apple Photos backend powered by PhotoKit. Fetches still images only, caches
/// metadata and `PHAsset` handles in memory (invalidated automatically by `PHPhotoLibraryChangeObserver`
/// and after mutations), caches thumbnails via `PHCachingImageManager`, and batches both favourite
/// updates and deletions into single `performChanges` transactions so iOS asks at most once per batch.
final class PhotoKitLibrary: LocalPhotoLibrary, @unchecked Sendable {
    private let imageManager = PHCachingImageManager()

    private struct CacheState {
        var generation: UInt64 = 0
        var metadata: [LocalAssetMetadata]?
        var assetsById: [String: PHAsset] = [:]
        var internalObserverRegistered = false
    }

    private let cacheLock = OSAllocatedUnfairLock(initialState: CacheState())
    private var internalObserver: ChangeObserver?

    func authorizationStatus() -> LocalAuthorizationStatus {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> LocalAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        invalidateCache()
        return Self.map(status)
    }

    private func ensureInternalObserverRegistered() {
        let needsRegister = cacheLock.withLock { state -> Bool in
            guard !state.internalObserverRegistered else { return false }
            state.internalObserverRegistered = true
            return true
        }
        guard needsRegister else { return }
        let observer = ChangeObserver { [weak self] in
            self?.invalidateCache()
        }
        self.internalObserver = observer
        PHPhotoLibrary.shared().register(observer)
    }

    private func invalidateCache() {
        cacheLock.withLock { state in
            state.generation &+= 1
            state.metadata = nil
            state.assetsById.removeAll(keepingCapacity: true)
        }
    }

    private func asset(for id: String) -> PHAsset? {
        if let cached = cacheLock.withLock({ $0.assetsById[id] }) {
            return cached
        }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private func assets(for ids: [String]) -> [PHAsset] {
        var (found, missing) = cacheLock.withLock { state -> ([PHAsset], [String]) in
            var cached: [PHAsset] = []
            cached.reserveCapacity(ids.count)
            var uncached: [String] = []
            for id in ids {
                if let asset = state.assetsById[id] {
                    cached.append(asset)
                } else {
                    uncached.append(id)
                }
            }
            return (cached, uncached)
        }
        if !missing.isEmpty {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missing, options: nil)
            fetched.enumerateObjects { asset, _, _ in found.append(asset) }
        }
        return found
    }

    func fetchAllImages() async -> [LocalAssetMetadata] {
        guard authorizationStatus().canReadPhotos else {
            invalidateCache()
            return []
        }
        ensureInternalObserverRegistered()

        let (cached, startGeneration) = cacheLock.withLock { ($0.metadata, $0.generation) }
        if let cached {
            return cached
        }

        let (result, assetsById) = await Task.detached(priority: .userInitiated) { () -> ([LocalAssetMetadata], [String: PHAsset]) in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let fetched = PHAsset.fetchAssets(with: .image, options: options)
            var result: [LocalAssetMetadata] = []
            var byId: [String: PHAsset] = [:]
            result.reserveCapacity(fetched.count)
            byId.reserveCapacity(fetched.count)
            let calendar = Calendar.current
            let tz = calendar.timeZone
            fetched.enumerateObjects { asset, _, _ in
                let created = asset.creationDate ?? asset.modificationDate ?? Date(timeIntervalSince1970: 0)
                let month = MonthKey(localOf: created, calendar: calendar)
                // Fast wall-clock shift into UTC without allocating DateComponents per asset.
                let localDateTime = created.addingTimeInterval(TimeInterval(tz.secondsFromGMT(for: created)))
                let id = asset.localIdentifier
                byId[id] = asset
                result.append(
                    LocalAssetMetadata(
                        id: id,
                        month: month,
                        creationDate: created,
                        localDateTime: localDateTime,
                        width: asset.pixelWidth,
                        height: asset.pixelHeight,
                        isFavorite: asset.isFavorite,
                        fileBytes: nil,
                        isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot)
                    )
                )
            }
            return (result, byId)
        }.value

        cacheLock.withLock { state in
            if state.generation == startGeneration {
                state.metadata = result
                state.assetsById = assetsById
            }
        }
        return result
    }

    func image(for id: String, maxPixel: CGFloat) async -> UIImage? {
        guard authorizationStatus().canReadPhotos else { return nil }
        guard let asset = asset(for: id) else { return nil }

        let targetSize = CGSize(width: max(64, maxPixel), height: max(64, maxPixel))
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        let manager = imageManager
        return await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            manager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded && image != nil { return }
                let shouldResume = resumed.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: image)
                }
            }
        }
    }

    func progressiveImage(for id: String, maxPixel: CGFloat) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            guard self.authorizationStatus().canReadPhotos else {
                continuation.finish()
                return
            }
            guard let asset = self.asset(for: id) else {
                continuation.finish()
                return
            }

            let targetSize = CGSize(width: max(64, maxPixel), height: max(64, maxPixel))
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false

            let manager = self.imageManager
            let finished = OSAllocatedUnfairLock(initialState: false)
            let requestId = manager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if let image, !cancelled {
                    continuation.yield(image)
                }
                if !degraded || cancelled {
                    let shouldFinish = finished.withLock { already in
                        if already { return false }
                        already = true
                        return true
                    }
                    if shouldFinish {
                        continuation.finish()
                    }
                }
            }
            continuation.onTermination = { _ in
                manager.cancelImageRequest(requestId)
            }
        }
    }

    func prefetch(ids: [String], maxPixel: CGFloat) async {
        guard authorizationStatus().canReadPhotos, !ids.isEmpty else { return }
        let assets = assets(for: ids)
        guard !assets.isEmpty else { return }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let targetSize = CGSize(width: max(64, maxPixel), height: max(64, maxPixel))
        imageManager.startCachingImages(for: assets, targetSize: targetSize, contentMode: .aspectFit, options: options)
    }

    func originalFilename(for id: String) async -> String? {
        guard authorizationStatus().canReadPhotos else { return nil }
        guard let asset = asset(for: id) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { $0.type == .photo || $0.type == .fullSizePhoto } ?? resources.first
        return primary?.originalFilename
    }

    func details(for id: String) async -> PhotoDetails? {
        guard authorizationStatus().canReadPhotos else { return nil }
        guard let asset = asset(for: id) else { return nil }

        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { $0.type == .photo || $0.type == .fullSizePhoto } ?? resources.first
        let fileName = primary?.originalFilename
        let fileSize = primary.flatMap(Self.resourceByteSize)

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        options.version = .current

        let exif = await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any]?, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                let props: [String: Any]? = data.flatMap { bytes in
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
                }
                let shouldResume = resumed.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: props)
                }
            }
        }

        let tiff = exif?[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let exifDict = exif?[kCGImagePropertyExifDictionary as String] as? [String: Any]

        let exposure: String? = (exifDict?[kCGImagePropertyExifExposureTime as String] as? Double).map { seconds in
            if seconds > 0, seconds < 1 {
                let denom = Int((1.0 / seconds).rounded())
                return "1/\(max(1, denom))"
            }
            return String(format: "%.2g", seconds)
        }
        let iso = (exifDict?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first
        let fNumber = exifDict?[kCGImagePropertyExifFNumber as String] as? Double
        let focalLength = exifDict?[kCGImagePropertyExifFocalLength as String] as? Double
        let lensModel = exifDict?[kCGImagePropertyExifLensModel as String] as? String

        return PhotoDetails(
            fileName: fileName,
            fileSizeInBytes: fileSize,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            cameraMake: tiff?[kCGImagePropertyTIFFMake as String] as? String,
            cameraModel: tiff?[kCGImagePropertyTIFFModel as String] as? String,
            exposureTime: exposure,
            iso: iso,
            lensModel: lensModel,
            fNumber: fNumber,
            focalLength: focalLength
        )
    }

    func applyFavorites(setTrue: [String], setFalse: [String]) async throws {
        let allIds = Array(Set(setTrue + setFalse))
        guard !allIds.isEmpty else { return }
        let trueSet = Set(setTrue)
        let falseSet = Set(setFalse)
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: allIds, options: nil)
        var assets: [PHAsset] = []
        fetched.enumerateObjects { asset, _, _ in assets.append(asset) }
        guard !assets.isEmpty else { return }

        try await PHPhotoLibrary.shared().performChanges {
            for asset in assets {
                let request = PHAssetChangeRequest(for: asset)
                if trueSet.contains(asset.localIdentifier) {
                    request.isFavorite = true
                } else if falseSet.contains(asset.localIdentifier) {
                    request.isFavorite = false
                }
            }
        }
        invalidateCache()
    }

    func deleteAssets(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard fetched.count > 0 else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(fetched)
        }
        invalidateCache()
    }

    func estimateBytes(for ids: [String]) async -> Int {
        guard authorizationStatus().canReadPhotos, !ids.isEmpty else { return 0 }
        return await Task.detached(priority: .utility) {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var total: Int64 = 0
            fetched.enumerateObjects { asset, _, _ in
                let resources = PHAssetResource.assetResources(for: asset)
                let primary = resources.first { $0.type == .photo || $0.type == .fullSizePhoto } ?? resources.first
                if let size = primary.flatMap(Self.resourceByteSize) {
                    total += size
                }
            }
            return Int(total)
        }.value
    }

    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
        let observer = ChangeObserver { [weak self] in
            self?.invalidateCache()
            handler()
        }
        PHPhotoLibrary.shared().register(observer)
        return observer
    }

    private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
        let handler: @Sendable () -> Void

        init(handler: @escaping @Sendable () -> Void) {
            self.handler = handler
        }

        deinit {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }

        func photoLibraryDidChange(_ changeInstance: PHChange) {
            handler()
        }
    }

    private static func resourceByteSize(_ resource: PHAssetResource) -> Int64? {
        guard let unsigned = resource.value(forKey: "fileSize") as? CLong else { return nil }
        return Int64(unsigned)
    }

    private static func map(_ status: PHAuthorizationStatus) -> LocalAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
