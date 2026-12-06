import Foundation

/// Where a photo library comes from: the user's on-device Apple Photos library, or a remote
/// Immich server. Both share the ribbon, the Grid and the culling viewer; only Local ever stages
/// photos for deletion (moving them to iOS Recently Deleted via PhotoKit).
enum PhotoSource: String, Codable, Sendable, Hashable, CaseIterable {
    case local
    case immich

    var title: String {
        switch self {
        case .local: return "Local"
        case .immich: return "Immich"
        }
    }

    /// How the photo's origin library is named in calm prose ("Favourite in Photos" vs "Favourite on Immich").
    var originName: String {
        switch self {
        case .local: return "Photos"
        case .immich: return "Immich"
        }
    }

    var originPreposition: String {
        switch self {
        case .local: return "in Photos"
        case .immich: return "on Immich"
        }
    }

    /// Safety invariant: Immich never deletes anything; only the Local iOS Photos library allows
    /// flagging photos for deletion into iOS Recently Deleted.
    var allowsDeletion: Bool {
        self == .local
    }
}

/// Source-neutral camera and file metadata for `PhotoDetailsSheet`.
struct PhotoDetails: Sendable, Equatable {
    var fileName: String?
    var fileSizeInBytes: Int64?
    var width: Int?
    var height: Int?
    var cameraMake: String?
    var cameraModel: String?
    var exposureTime: String?
    var iso: Int?
    var lensModel: String?
    var fNumber: Double?
    var focalLength: Double?

    init(
        fileName: String? = nil,
        fileSizeInBytes: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        exposureTime: String? = nil,
        iso: Int? = nil,
        lensModel: String? = nil,
        fNumber: Double? = nil,
        focalLength: Double? = nil
    ) {
        self.fileName = fileName
        self.fileSizeInBytes = fileSizeInBytes
        self.width = width
        self.height = height
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.exposureTime = exposureTime
        self.iso = iso
        self.lensModel = lensModel
        self.fNumber = fNumber
        self.focalLength = focalLength
    }

    init(immich asset: ImmichAsset) {
        self.fileName = asset.originalFileName
        self.fileSizeInBytes = asset.exifInfo?.fileSizeInByte
        self.width = asset.exifInfo?.exifImageWidth
        self.height = asset.exifInfo?.exifImageHeight
        self.cameraMake = asset.exifInfo?.make
        self.cameraModel = asset.exifInfo?.model
        self.exposureTime = asset.exifInfo?.exposureTime
        self.iso = asset.exifInfo?.iso
        self.lensModel = asset.exifInfo?.lensModel
        self.fNumber = asset.exifInfo?.fNumber
        self.focalLength = asset.exifInfo?.focalLength
    }
}
