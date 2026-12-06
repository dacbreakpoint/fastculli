#if DEBUG
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// An Immich server that lives inside the process, reachable through `URLProtocol`.
///
/// This is the project's single test seam: every engine test runs the real client, the real
/// engines, real GRDB on a temporary database and real files in a temporary directory against
/// this. It implements exactly the endpoints `ImmichClient` can call, and fails loudly if a
/// request ever reaches a delete, trash, archive, upload or album path.
final class FakeImmichServer: @unchecked Sendable {

    // MARK: - Seed

    struct FakeAsset: Sendable {
        var id: String
        var fileCreatedAt: Date
        var localDateTime: Date
        var width: Int
        var height: Int
        var isFavorite: Bool
        var type: String
        var visibility: String
        var thumbhash: String?
        var checksum: String?
        var updatedAt: Date
        /// Pad the generated JPEG up to this many bytes so tests can control measured sizes.
        var previewByteTarget: Int?
        var thumbnailByteTarget: Int?
        /// What a single-asset read adds: the file name and the camera's record.
        var originalFileName: String?
        var deviceAssetId: String?
        var exif: FakeExif?

        init(
            id: String,
            fileCreatedAt: Date,
            localDateTime: Date? = nil,
            width: Int = 4032,
            height: Int = 3024,
            isFavorite: Bool = false,
            type: String = "IMAGE",
            visibility: String = SearchRequest.timelineVisibility,
            thumbhash: String? = nil,
            checksum: String? = nil,
            updatedAt: Date? = nil,
            previewByteTarget: Int? = nil,
            thumbnailByteTarget: Int? = nil,
            originalFileName: String? = nil,
            deviceAssetId: String? = nil
        ) {
            self.id = id
            self.fileCreatedAt = fileCreatedAt
            self.localDateTime = localDateTime ?? fileCreatedAt
            self.width = width
            self.height = height
            self.isFavorite = isFavorite
            self.type = type
            self.visibility = visibility
            self.thumbhash = thumbhash
            self.checksum = checksum
            self.updatedAt = updatedAt ?? fileCreatedAt
            self.previewByteTarget = previewByteTarget
            self.thumbnailByteTarget = thumbnailByteTarget
            self.originalFileName = originalFileName
            self.deviceAssetId = deviceAssetId
        }
    }

    /// The camera fields the details sheet reads, as the fake hands them back.
    struct FakeExif: Sendable, Equatable {
        var make: String? = "Apple"
        var model: String? = "iPhone 15 Pro"
        var lensModel: String? = "iPhone 15 Pro back triple camera 6.765mm f/1.78"
        var fNumber: Double? = 1.78
        var focalLength: Double? = 6.765
        var iso: Int? = 64
        var exposureTime: String? = "1/121"
        var fileSizeInByte: Int64? = 5_033_164
        var city: String? = nil
        var country: String? = nil
    }

    /// What the fake should do instead of answering normally.
    enum Behaviour: Sendable {
        /// Reply with an HTTP status instead of the real answer.
        case status(Int)
        /// Fail at the transport level, as a dropped connection would.
        case transportError
        /// Do what was asked, then drop the connection before the answer gets back: the push
        /// that landed in a tunnel.
        case applyThenDrop
        /// Answer normally, `seconds` later.
        case delay(Double)
    }

    struct Rule: Sendable {
        /// Substring of the path (plus query) the rule applies to.
        var pathContains: String
        /// Restrict the rule to one HTTP method — `/api/assets` is both a bulk PUT and a read prefix.
        var method: String?
        var behaviour: Behaviour
        /// How many more times to apply; nil means forever.
        var remaining: Int?
        /// How many more matching requests to let through before the rule starts to bite.
        var skip: Int = 0
    }

    struct RecordedRequest: Sendable {
        var method: String
        var path: String
        var query: String?
        var body: Data?
        /// What the Wi-Fi-only switch did to this request.
        var allowsCellularAccess: Bool = true

        var bodyJSON: [String: Any]? {
            guard let body else { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        }
    }

    struct FavoriteCall: Sendable {
        var ids: [String]
        var isFavorite: Bool
    }

    // MARK: - State

    let host: String
    var baseURL: URL { URL(string: "https://\(host)")! }
    let apiKey = "fake-api-key"

    private let lock = NSLock()
    private var assets: [String: FakeAsset] = [:]
    private var order: [String] = []
    private var rules: [Rule] = []
    private var _requests: [RecordedRequest] = []
    private var _favoriteCalls: [FavoriteCall] = []
    private var _violations: [String] = []
    private var _version = ServerVersion(major: 3, minor: 2, patch: 2)
    private var _user = ImmichUser(id: "user-1", name: "Alex", email: "alex@example.invalid")
    private var _userReadable = true
    private var onFavoriteUpdate: (@Sendable ([String], Bool) -> Void)?

    init(assets: [FakeAsset] = []) {
        self.host = "fake-immich-\(UUID().uuidString.lowercased()).invalid"
        seed(assets)
        FakeImmichURLProtocol.register(self)
    }

    /// Stop answering; call from test teardown.
    func shutDown() {
        FakeImmichURLProtocol.unregister(host: host)
    }

    /// A `URLSession` wired to this fake and nothing else.
    func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeImmichURLProtocol.self]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    func makeClient(previewsOverCellular: Bool = true) -> ImmichClient {
        ImmichClient(
            baseURL: baseURL,
            apiKey: apiKey,
            session: makeSession(),
            previewsOverCellular: previewsOverCellular
        )
    }

    // MARK: - Test control

    func seed(_ newAssets: [FakeAsset]) {
        lock.withLock {
            for asset in newAssets {
                if assets[asset.id] == nil { order.append(asset.id) }
                assets[asset.id] = asset
            }
        }
    }

    func setVersion(_ version: ServerVersion) {
        lock.withLock { _version = version }
    }

    func setUser(_ user: ImmichUser, readable: Bool = true) {
        lock.withLock {
            _user = user
            _userReadable = readable
        }
    }

    /// Change a favourite flag the way the Immich app would, behind the app's back.
    func serverChange(id: String, isFavorite: Bool, at date: Date = Date()) {
        lock.withLock {
            assets[id]?.isFavorite = isFavorite
            assets[id]?.updatedAt = date
        }
    }

    func removeAsset(id: String) {
        lock.withLock {
            assets[id] = nil
            order.removeAll { $0 == id }
        }
    }

    func favorite(id: String) -> Bool? {
        lock.withLock { assets[id]?.isFavorite }
    }

    /// Make requests whose path contains `pathContains` behave differently.
    func inject(
        _ behaviour: Behaviour,
        forPathContaining pathContains: String,
        method: String? = nil,
        exactPath: Bool = false,
        times: Int? = nil,
        after: Int = 0
    ) {
        lock.withLock {
            rules.append(Rule(
                pathContains: exactPath ? "\u{0}" + pathContains : pathContains,
                method: method,
                behaviour: behaviour,
                remaining: times,
                skip: after
            ))
        }
    }

    func clearInjections() {
        lock.withLock { rules.removeAll() }
    }

    /// Called on every bulk favourite update, so a test can cross-check against its own database.
    func checkFavoriteUpdates(_ check: @escaping @Sendable ([String], Bool) -> Void) {
        lock.withLock { onFavoriteUpdate = check }
    }

    var requests: [RecordedRequest] { lock.withLock { _requests } }
    var favoriteCalls: [FavoriteCall] { lock.withLock { _favoriteCalls } }
    /// Requests that broke a safety invariant. Must always be empty.
    var violations: [String] { lock.withLock { _violations } }

    func requests(matching path: String) -> [RecordedRequest] {
        requests.filter { $0.path.contains(path) }
    }

    func resetRecording() {
        lock.withLock {
            _requests.removeAll()
            _favoriteCalls.removeAll()
        }
    }

    // MARK: - Serving

    struct Reply {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    /// Paths the app must never touch. Any hit is recorded as a violation.
    private static let forbiddenPathFragments = [
        "/trash", "/album", "/upload", "/archive", "/download/archive", "/asset-files",
    ]

    func handle(_ request: RecordedRequest) -> Result<Reply, Error> {
        lock.withLock { _requests.append(request) }

        if request.method == "DELETE" {
            return .failure(recordViolation("DELETE \(request.path)"))
        }
        for fragment in Self.forbiddenPathFragments where request.path.contains(fragment) {
            return .failure(recordViolation("\(request.method) \(request.path)"))
        }

        let target = request.path + (request.query.map { "?" + $0 } ?? "")
        if let behaviour = takeBehaviour(for: target, method: request.method, path: request.path) {
            switch behaviour {
            case .status(let code):
                return .success(Reply(status: code, headers: [:], body: Data("injected \(code)".utf8)))
            case .transportError:
                return .failure(URLError(.networkConnectionLost))
            case .applyThenDrop:
                _ = try? route(request)
                return .failure(URLError(.networkConnectionLost))
            case .delay:
                break // handled by the protocol before it calls back
            }
        }

        do {
            return .success(try route(request))
        } catch {
            return .failure(error)
        }
    }

    /// The delay a request should be answered after, consuming the rule.
    func delay(for recorded: RecordedRequest) -> Double {
        let target = recorded.path + (recorded.query.map { "?" + $0 } ?? "")
        return lock.withLock {
            for index in rules.indices where Self.matches(rules[index], target: target, method: recorded.method, path: recorded.path) {
                if case .delay(let seconds) = rules[index].behaviour {
                    if var remaining = rules[index].remaining {
                        remaining -= 1
                        rules[index].remaining = remaining
                        if remaining <= 0 { rules.remove(at: index) }
                    }
                    return seconds
                }
            }
            return 0
        }
    }

    static func matches(_ rule: Rule, target: String, method: String, path: String) -> Bool {
        if let wanted = rule.method, wanted != method { return false }
        if rule.pathContains.hasPrefix("\u{0}") {
            return path == String(rule.pathContains.dropFirst())
        }
        return target.contains(rule.pathContains)
    }

    private func takeBehaviour(for target: String, method: String, path: String) -> Behaviour? {
        lock.withLock {
            for index in rules.indices where Self.matches(rules[index], target: target, method: method, path: path) {
                if case .delay = rules[index].behaviour { continue }
                // `after:` lets the first few matching requests through, so a test can fail a run
                // halfway rather than at its first step.
                if rules[index].skip > 0 {
                    rules[index].skip -= 1
                    continue
                }
                let behaviour = rules[index].behaviour
                if var remaining = rules[index].remaining {
                    remaining -= 1
                    rules[index].remaining = remaining
                    if remaining <= 0 { rules.remove(at: index) }
                }
                return behaviour
            }
            return nil
        }
    }

    private func recordViolation(_ description: String) -> Error {
        lock.withLock { _violations.append(description) }
        return URLError(.badURL)
    }

    private func route(_ request: RecordedRequest) throws -> Reply {
        switch (request.method, request.path) {
        case ("GET", "/api/server/ping"):
            return try jsonReply(PingResponse(res: "pong"))

        case ("GET", "/api/server/version"):
            return try jsonReply(lock.withLock { _version })

        case ("GET", "/api/timeline/buckets"):
            // As Immich does it: every type, cut by local wall-clock month, newest first.
            let items = URLComponents(string: "?" + (request.query ?? ""))?.queryItems ?? []
            let visibility = items.first { $0.name == "visibility" }?.value
            let favouritesOnly = items.first { $0.name == "isFavorite" }?.value == "true"
            let snapshot = lock.withLock { order.compactMap { assets[$0] } }
            var counts: [MonthKey: Int] = [:]
            for asset in snapshot {
                if let visibility, asset.visibility.caseInsensitiveCompare(visibility) != .orderedSame { continue }
                if favouritesOnly, !asset.isFavorite { continue }
                counts[MonthKey(utcOf: asset.localDateTime), default: 0] += 1
            }
            let payload = counts.keys.sorted(by: >).map { month -> [String: Any] in
                ["timeBucket": ImmichDateFormat.write(month.startUTC), "count": counts[month] ?? 0]
            }
            return Reply(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: try JSONSerialization.data(withJSONObject: payload)
            )

        case ("GET", "/api/users/me"):
            let (user, readable) = lock.withLock { (_user, _userReadable) }
            guard readable else {
                return Reply(status: 403, headers: [:], body: Data(#"{"message":"Forbidden"}"#.utf8))
            }
            return try jsonReply(user)

        case ("POST", "/api/search/statistics"):
            let matches = try matching(request)
            return try jsonReply(SearchStatisticsResponse(total: matches.count))

        case ("POST", "/api/search/metadata"):
            let matches = try matching(request)
            let body = request.bodyJSON ?? [:]
            let size = body["size"] as? Int ?? 250
            let offset = Self.decodeCursor(body["cursor"] as? String)
            let page = Array(matches.dropFirst(offset).prefix(size))
            let nextOffset = offset + page.count
            let nextCursor = nextOffset < matches.count ? Self.encodeCursor(nextOffset) : nil
            let payload: [String: Any] = [
                "assets": [
                    "count": page.count,
                    "items": page.map { assetJSON($0) },
                    "nextCursor": nextCursor as Any,
                ] as [String: Any],
            ]
            return Reply(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: try JSONSerialization.data(withJSONObject: payload)
            )

        case ("PUT", "/api/assets"):
            guard let body = request.bodyJSON,
                  let ids = body["ids"] as? [String],
                  let isFavorite = body["isFavorite"] as? Bool
            else {
                return Reply(status: 400, headers: [:], body: Data())
            }
            if body.keys.contains(where: { !["ids", "isFavorite"].contains($0) }) {
                _ = recordViolation("PUT /api/assets carried unexpected fields: \(body.keys.sorted())")
            }
            // Immich access-checks every id and answers 400 for one it cannot find, so a bulk
            // call carrying a deleted photo fails as a whole. The fake says the same, otherwise
            // a dead id would look harmless here and wedge the real server.
            let unknown = lock.withLock { ids.filter { assets[$0] == nil } }
            if !unknown.isEmpty {
                return Reply(
                    status: 400,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"message":"Not found or no asset.update access","statusCode":400}"#.utf8)
                )
            }
            let hook = lock.withLock { () -> (@Sendable ([String], Bool) -> Void)? in
                _favoriteCalls.append(FavoriteCall(ids: ids, isFavorite: isFavorite))
                for id in ids { assets[id]?.isFavorite = isFavorite }
                return onFavoriteUpdate
            }
            hook?(ids, isFavorite)
            return Reply(status: 204, headers: [:], body: Data())

        default:
            break
        }

        if request.method == "GET", request.path.hasSuffix("/thumbnail") {
            let id = String(request.path.dropFirst("/api/assets/".count).dropLast("/thumbnail".count))
            guard let asset = lock.withLock({ assets[id] }) else {
                return Reply(status: 404, headers: [:], body: Data())
            }
            let wantsPreview = (request.query ?? "").contains("size=preview")
            let data = FakeImageBytes.jpeg(
                seed: id + (wantsPreview ? "-p" : "-t"),
                pixels: wantsPreview ? 96 : 32,
                paddedTo: wantsPreview ? asset.previewByteTarget : asset.thumbnailByteTarget
            )
            return Reply(
                status: 200,
                headers: ["Content-Type": "image/jpeg", "Content-Length": "\(data.count)"],
                body: data
            )
        }

        if request.method == "GET", request.path.hasPrefix("/api/assets/") {
            let id = String(request.path.dropFirst("/api/assets/".count))
            guard let asset = lock.withLock({ assets[id] }) else {
                return Reply(status: 404, headers: [:], body: Data())
            }
            return Reply(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: try JSONSerialization.data(withJSONObject: assetJSON(asset, detailed: true))
            )
        }

        return Reply(status: 404, headers: [:], body: Data("no fake route for \(request.method) \(request.path)".utf8))
    }

    // MARK: - Filtering

    private func matching(_ request: RecordedRequest) throws -> [FakeAsset] {
        let body = request.bodyJSON ?? [:]
        guard let filter = body["filter"] as? [String: Any] else { return [] }
        if body.keys.contains(where: { ["takenAfter", "takenBefore", "page", "order", "isFavorite"].contains($0) }) {
            _ = recordViolation("search mixed deprecated flat fields with the structured shape")
        }

        let takenAt = filter["takenAt"] as? [String: Any]
        let gte = (takenAt?["gte"] as? String).flatMap(ImmichDateFormat.read)
        let lt = (takenAt?["lt"] as? String).flatMap(ImmichDateFormat.read)
        let updatedGt = ((filter["updatedAt"] as? [String: Any])?["gt"] as? String).flatMap(ImmichDateFormat.read)
        let type = (filter["type"] as? [String: Any])?["eq"] as? String
        let visibility = (filter["visibility"] as? [String: Any])?["eq"] as? String
        let isFavorite = (filter["isFavorite"] as? [String: Any])?["eq"] as? Bool

        // `orderBy` is the structured shape's field; the deprecated flat `order` is a violation
        // and is caught above. Only the direction matters here: the oldest-photo query asks for
        // ascending with `size: 1`.
        let descending = ((body["orderBy"] as? [String: Any])?["direction"] as? String)
            .map { $0.caseInsensitiveCompare("desc") == .orderedSame } ?? false

        let snapshot = lock.withLock { order.compactMap { assets[$0] } }
        let matches = snapshot
            .filter { asset in
                if let gte, asset.fileCreatedAt < gte { return false }
                if let lt, asset.fileCreatedAt >= lt { return false }
                if let updatedGt, asset.updatedAt <= updatedGt { return false }
                if let type, asset.type != type { return false }
                if let visibility, asset.visibility.caseInsensitiveCompare(visibility) != .orderedSame { return false }
                if let isFavorite, asset.isFavorite != isFavorite { return false }
                return true
            }
            .sorted { ($0.fileCreatedAt, $0.id) < ($1.fileCreatedAt, $1.id) }
        return descending ? matches.reversed() : matches
    }

    /// `detailed` is the single-asset read: only there does Immich add the file name and the
    /// camera's record; the enumeration's pages carry neither.
    private func assetJSON(_ asset: FakeAsset, detailed: Bool = false) -> [String: Any] {
        var json: [String: Any] = [
            "id": asset.id,
            "type": asset.type,
            "fileCreatedAt": ImmichDateFormat.write(asset.fileCreatedAt),
            "localDateTime": ImmichDateFormat.write(asset.localDateTime),
            "updatedAt": ImmichDateFormat.write(asset.updatedAt),
            "isFavorite": asset.isFavorite,
            "visibility": asset.visibility,
            "width": asset.width,
            "height": asset.height,
        ]
        if let thumbhash = asset.thumbhash { json["thumbhash"] = thumbhash }
        if let checksum = asset.checksum { json["checksum"] = checksum }
        if let deviceAssetId = asset.deviceAssetId { json["deviceAssetId"] = deviceAssetId }
        if let name = asset.originalFileName { json["originalFileName"] = name }
        guard detailed else { return json }
        if let exif = asset.exif {
            var info: [String: Any] = ["exifImageWidth": asset.width, "exifImageHeight": asset.height]
            if let v = exif.make { info["make"] = v }
            if let v = exif.model { info["model"] = v }
            if let v = exif.lensModel { info["lensModel"] = v }
            if let v = exif.fNumber { info["fNumber"] = v }
            if let v = exif.focalLength { info["focalLength"] = v }
            if let v = exif.iso { info["iso"] = v }
            if let v = exif.exposureTime { info["exposureTime"] = v }
            if let v = exif.fileSizeInByte { info["fileSizeInByte"] = v }
            if let v = exif.city { info["city"] = v }
            if let v = exif.country { info["country"] = v }
            json["exifInfo"] = info
        }
        return json
    }

    private func jsonReply(_ value: some Encodable) throws -> Reply {
        Reply(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: try JSONEncoder().encode(value)
        )
    }

    static func encodeCursor(_ offset: Int) -> String {
        Data("offset:\(offset)".utf8).base64EncodedString()
    }

    static func decodeCursor(_ cursor: String?) -> Int {
        guard let cursor,
              let data = Data(base64Encoded: cursor),
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("offset:"),
              let offset = Int(text.dropFirst("offset:".count))
        else { return 0 }
        return offset
    }
}

// MARK: - URLProtocol

final class FakeImmichURLProtocol: URLProtocol {
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var servers: [String: FakeImmichServer] = [:]

    static func register(_ server: FakeImmichServer) {
        registryLock.withLock { servers[server.host] = server }
    }

    static func unregister(host: String) {
        _ = registryLock.withLock { servers.removeValue(forKey: host) }
    }

    static func server(forHost host: String?) -> FakeImmichServer? {
        guard let host else { return nil }
        return registryLock.withLock { servers[host] }
    }

    private var cancelled = false

    override class func canInit(with request: URLRequest) -> Bool {
        server(forHost: request.url?.host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let server = Self.server(forHost: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let recorded = FakeImmichServer.RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: url.path,
            query: url.query,
            body: request.bodyData,
            allowsCellularAccess: request.allowsCellularAccess
        )

        let delay = server.delay(for: recorded)
        let outcome = server.handle(recorded)

        let deliver = { [weak self] in
            guard let self, !self.cancelled else { return }
            switch outcome {
            case .failure(let error):
                self.client?.urlProtocol(self, didFailWithError: error)
            case .success(let reply):
                var headers = reply.headers
                headers["Content-Length"] = "\(reply.body.count)"
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: reply.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !reply.body.isEmpty {
                    self.client?.urlProtocol(self, didLoad: reply.body)
                }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }

        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: deliver)
        } else if case .failure = outcome {
            // A real connection never fails inside `startLoading`. Failing there while other
            // requests of the same session were in flight left URLSession's own retry of a lost
            // GET waiting out the minute-long timeout.
            DispatchQueue.global().async(execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        cancelled = true
    }
}

extension URLRequest {
    /// `URLSession` moves a request body into a stream before a `URLProtocol` sees it.
    var bodyData: Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data.isEmpty ? nil : data
    }
}

// MARK: - Image bytes

/// Real, decodable JPEG bytes so the download engine and the ImageIO decode path are exercised
/// for real. Padding after the end-of-image marker lets a test ask for an exact byte size.
enum FakeImageBytes {
    static func jpeg(seed: String, pixels: Int, paddedTo target: Int?) -> Data {
        var data = render(seed: seed, pixels: pixels)
        if let target, target > data.count {
            data.append(Data(repeating: 0, count: target - data.count))
        }
        return data
    }

    private static func render(seed: String, pixels: Int) -> Data {
        let hash = abs(seed.hashValue)
        let width = pixels
        let height = max(1, pixels * 3 / 4)
        let colourSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colourSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return Data() }

        context.setFillColor(
            red: CGFloat(hash % 255) / 255,
            green: CGFloat((hash / 255) % 255) / 255,
            blue: CGFloat((hash / 65_025) % 255) / 255,
            alpha: 1
        )
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 3))

        guard let image = context.makeImage() else { return Data() }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return Data() }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}
#endif
