import Foundation

// MARK: - Server

struct ServerVersion: Codable, Sendable, Comparable, CustomStringConvertible {
    var major: Int
    var minor: Int
    var patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// The oldest Immich the app will talk to: the v3.2 structured search shape.
    static let minimumSupported = ServerVersion(major: 3, minor: 2, patch: 0)
}

struct ImmichUser: Codable, Sendable {
    var id: String
    var name: String?
    var email: String?
}

// MARK: - Search

/// `POST /api/search/metadata` and `/api/search/statistics` body — the v3.2 structured shape.
/// Flat legacy fields are never sent: mixing them with `filter`/`orderBy`/`cursor` is rejected.
struct SearchRequest: Encodable, Sendable {
    struct DateCondition: Encodable, Sendable {
        var gte: Date?
        var lt: Date?
        var gt: Date?
    }

    struct StringEq: Encodable, Sendable {
        var eq: String
    }

    struct BoolEq: Encodable, Sendable {
        var eq: Bool
    }

    struct Filter: Encodable, Sendable {
        var takenAt: DateCondition?
        var updatedAt: DateCondition?
        var type: StringEq?
        var visibility: StringEq?
        var isFavorite: BoolEq? = nil
    }

    struct OrderBy: Encodable, Sendable {
        var field: String
        var direction: String
    }

    var filter: Filter
    var orderBy: OrderBy?
    var size: Int?
    var cursor: String?
    var withExif: Bool?

    /// Immich's asset type value for a still. Uppercase in `AssetType` (`IMAGE|VIDEO|AUDIO|OTHER`).
    static let stillType = "IMAGE"

    /// Immich's `AssetVisibility` value for "on the timeline", i.e. not archived, hidden or locked.
    /// The v3 migration notes spell this lowercase; the spec's prose writes it uppercase. The
    /// enumerator retries without the visibility filter and excludes archived assets locally if the
    /// server rejects the value, so a wrong guess degrades instead of breaking.
    static let timelineVisibility = "timeline"

    /// Every still on the timeline, whenever it was taken — the filter behind "how far back do
    /// the months go?". A branch needs at least one condition, and the type is it.
    static var everyStill: Filter {
        Filter(takenAt: nil, updatedAt: nil, type: StringEq(eq: stillType), visibility: StringEq(eq: timelineVisibility))
    }

    /// The one filter the app ever enumerates with: stills on the timeline in a month.
    static func monthFilter(_ month: MonthKey, updatedAfter: Date? = nil) -> Filter {
        Filter(
            takenAt: DateCondition(gte: month.startUTC, lt: month.endUTC, gt: nil),
            updatedAt: updatedAfter.map { DateCondition(gte: nil, lt: nil, gt: $0) },
            type: StringEq(eq: stillType),
            visibility: StringEq(eq: timelineVisibility)
        )
    }

    /// Every favourited still on the timeline (whole library, or restricted to one month).
    static func favoritesFilter(month: MonthKey? = nil, includeVisibility: Bool = true) -> Filter {
        dateRangeFilter(
            from: month?.startUTC,
            to: month?.endUTC,
            favoritesOnly: true,
            includeVisibility: includeVisibility
        )
    }

    /// Stills on the timeline within an optional UTC `[from, to)` window, optionally restricted to favourites.
    static func dateRangeFilter(
        from: Date? = nil,
        to: Date? = nil,
        favoritesOnly: Bool = false,
        includeVisibility: Bool = true
    ) -> Filter {
        let takenAt: DateCondition? = (from != nil || to != nil)
            ? DateCondition(gte: from, lt: to, gt: nil)
            : nil
        return Filter(
            takenAt: takenAt,
            updatedAt: nil,
            type: StringEq(eq: stillType),
            visibility: includeVisibility ? StringEq(eq: timelineVisibility) : nil,
            isFavorite: favoritesOnly ? BoolEq(eq: true) : nil
        )
    }
}

struct SearchStatisticsResponse: Codable, Sendable {
    var total: Int
}

/// `GET /api/server/ping`
struct PingResponse: Codable, Sendable {
    var res: String
}

/// One month of `GET /api/timeline/buckets`: how many assets it holds. `timeBucket` is the
/// first of the month, written as a date ("2024-01-01") or a full timestamp depending on the
/// server version; only the year and month are read.
struct TimeBucket: Decodable, Sendable, Equatable {
    var timeBucket: String
    var count: Int

    var month: MonthKey? {
        guard timeBucket.count >= 7 else { return nil }
        return MonthKey(String(timeBucket.prefix(7)))
    }
}

struct SearchResponse: Decodable, Sendable {
    struct Bucket: Decodable, Sendable {
        var items: [ImmichAsset]
        var nextCursor: String?
    }

    var assets: Bucket
}

/// The slice of `AssetResponseDto` the app reads. Everything else is ignored.
struct ImmichAsset: Decodable, Sendable {
    var id: String
    var type: String
    var fileCreatedAt: Date
    var localDateTime: Date
    var updatedAt: Date
    var isFavorite: Bool
    var visibility: String?
    var isArchived: Bool?
    var width: Int?
    var height: Int?
    var thumbhash: String?
    var checksum: String?
    /// Identifier the uploading mobile client wrote (for Immich iOS, `PHAsset.localIdentifier`).
    var deviceAssetId: String?
    /// File name on the server (present on search rows and single-asset reads).
    var originalFileName: String?
    var exifInfo: ExifInfo?
}

/// The camera's own record of a photo, as `GET /api/assets/{id}` hands it back: what the
/// details sheet shows in its three groups (file, camera, lens). Every field is optional, a
/// scan or a screenshot has none of them.
struct ExifInfo: Decodable, Sendable, Equatable {
    var make: String?
    var model: String?
    var exifImageWidth: Int?
    var exifImageHeight: Int?
    /// The original file's size, not the preview's.
    var fileSizeInByte: Int64?
    var lensModel: String?
    var fNumber: Double?
    var focalLength: Double?
    var iso: Int?
    var exposureTime: String?
    var city: String?
    var state: String?
    var country: String?
}

// MARK: - Update

/// `PUT /api/assets` body. One `isFavorite` value for the whole batch: the app never mixes
/// true and false in one call.
struct AssetBulkFavoriteUpdate: Encodable, Sendable {
    var ids: [String]
    var isFavorite: Bool
}

// MARK: - Errors

enum ImmichError: Error, Sendable, Equatable, LocalizedError {
    case badURL(String)
    case transport(String)
    case http(status: Int, path: String, body: String)
    case decoding(String)
    case unsupportedServerVersion(ServerVersion)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .badURL(let s):
            return "That does not look like a server URL: \(s)"
        case .transport(let s):
            return "Could not reach the server: \(s)"
        case .http(let status, let path, let body):
            let trimmed = body.count > 200 ? String(body.prefix(200)) + "…" : body
            return "Server replied \(status) to \(path)\(trimmed.isEmpty ? "" : ": \(trimmed)")"
        case .decoding(let s):
            return "Could not read the server's answer: \(s)"
        case .unsupportedServerVersion(let v):
            return "This app needs Immich 3.2 or newer for the structured search API. Your server reports \(v)."
        case .notConfigured:
            return "Set the server URL and API key in Settings first."
        }
    }

    /// The key is missing a permission rather than being wrong — used to degrade gracefully.
    var isPermissionProblem: Bool {
        if case .http(let status, _, _) = self { return status == 401 || status == 403 }
        return false
    }

    /// The request never reached a server: the connection banner's case, not the error strip's.
    var isTransport: Bool {
        if case .transport = self { return true }
        return false
    }

    /// The server says there is no such asset: not a failure to retry, a photo that has gone.
    var isGone: Bool {
        if case .http(let status, _, _) = self { return status == 404 }
        return false
    }
}
