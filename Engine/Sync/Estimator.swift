import Foundation

/// Predicted download bytes for a Scope: asset count × average Preview bytes, refined from
/// measured downloads.
struct Estimate: Sendable, Equatable {
    var assetCount: Int
    var bytes: Int
    /// False while the numbers are still the default constants.
    var measured: Bool

    static let zero = Estimate(assetCount: 0, bytes: 0, measured: false)

    static func + (lhs: Estimate, rhs: Estimate) -> Estimate {
        Estimate(
            assetCount: lhs.assetCount + rhs.assetCount,
            bytes: lhs.bytes + rhs.bytes,
            measured: lhs.measured && rhs.measured
        )
    }
}

enum Estimator {
    /// Default byte estimates before enough real downloads have been measured:
    /// a 1440 px JPEG preview and a 250 px WebP thumbnail.
    static let defaultPreviewBytes = 250 * 1024
    static let defaultThumbnailBytes = 30 * 1024

    /// Trust the running mean only once enough files have actually come down.
    static let minimumSamples = 20

    static func perPhotoBytes(_ samples: SizeSamples) -> (bytes: Int, measured: Bool) {
        let previewMeasured = samples.previewCount >= minimumSamples ? samples.measuredPreviewBytes : nil
        let thumbnailMeasured = samples.thumbnailCount >= minimumSamples ? samples.measuredThumbnailBytes : nil
        let preview = previewMeasured ?? defaultPreviewBytes
        let thumbnail = thumbnailMeasured ?? defaultThumbnailBytes
        return (preview + thumbnail, previewMeasured != nil && thumbnailMeasured != nil)
    }

    static func estimate(assetCount: Int, samples: SizeSamples) -> Estimate {
        let perPhoto = perPhotoBytes(samples)
        return Estimate(assetCount: assetCount, bytes: assetCount * perPhoto.bytes, measured: perPhoto.measured)
    }
}

/// "Uses X of Y GB free" plus the reserve the app refuses to eat into.
struct StorageAssessment: Sendable, Equatable {
    var estimateBytes: Int
    var freeBytes: Int64
    var reserveBytes: Int64

    /// The download fits without touching the reserve.
    var fits: Bool { Int64(estimateBytes) <= max(0, freeBytes - reserveBytes) }

    var usableBytes: Int64 { max(0, freeBytes - reserveBytes) }

    var shortfallBytes: Int64 { max(0, Int64(estimateBytes) - usableBytes) }

    init(estimateBytes: Int, space: some SpaceProvider) {
        self.estimateBytes = estimateBytes
        self.freeBytes = space.freeBytes
        self.reserveBytes = space.reserveBytes
    }

    init(estimateBytes: Int, freeBytes: Int64, reserveBytes: Int64) {
        self.estimateBytes = estimateBytes
        self.freeBytes = freeBytes
        self.reserveBytes = reserveBytes
    }
}

enum ByteText {
    static func short(_ bytes: Int) -> String {
        short(Int64(bytes))
    }

    static func short(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }
}
