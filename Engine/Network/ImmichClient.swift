import Foundation

/// The complete set of Immich endpoints the app knows how to call.
///
/// Safety invariant 1 lives here: there is no method for delete, trash, archive, upload or albums,
/// so there is no code path that could reach one. `Scripts/check-forbidden-endpoints.sh` guards the
/// source against one being added.
struct ImmichClient: Sendable {
    enum ThumbnailSize: String, Sendable, CaseIterable {
        case preview
        case thumbnail
    }

    /// What a request learnt about the server being there at all, for `ServerHealth`.
    enum Outcome: Sendable, Equatable {
        /// The server answered, with whatever status: it is reachable.
        case answered
        /// The request never reached a server; the text is what the transport said.
        case unreachable(String)
    }

    let baseURL: URL
    let apiKey: String
    let session: URLSession
    /// "Wi-Fi only" in Settings. It holds back the previews, the one heavy thing the app
    /// fetches; hearts, pings, counts and re-checks are a few kilobytes and go over whatever
    /// network there is, so a push leaves the phone on the train.
    var previewsOverCellular: Bool
    /// Told after every request whether a server answered. A cancelled request says nothing.
    var observer: (@Sendable (Outcome) -> Void)?

    init(baseURL: URL, apiKey: String, session: URLSession = .shared, previewsOverCellular: Bool = true) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
        self.previewsOverCellular = previewsOverCellular
    }

    /// Dedicated live `URLSession` tuned for mobile networks and on-demand VPNs like Tailscale:
    /// waits briefly for connectivity/tunnel handshakes instead of failing instantaneously.
    static func makeLiveSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }

    /// True when the host looks like a Tailscale MagicDNS/CGNAT address or a local home LAN host,
    /// used to tailor offline/unreachable guidance (e.g. reminding the user to check Tailscale).
    static func isPrivateOrTailscaleHost(_ host: String?) -> Bool {
        guard let raw = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        if raw.hasSuffix(".ts.net") || raw.hasSuffix(".local") || raw.hasSuffix(".lan")
            || raw.hasSuffix(".home") || raw.hasSuffix(".internal") {
            return true
        }
        let parts = raw.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            // Tailscale CGNAT (100.64.0.0/10)
            if parts[0] == 100 && (64...127).contains(parts[1]) { return true }
            // RFC 1918 private LANs
            if parts[0] == 10 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        }
        return false
    }

    /// Accepts what a person would type: with or without a scheme, a trailing slash or `/api`.
    static func normalize(serverURL raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImmichError.badURL(raw) }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix("/api") { text.removeLast(4) }
        guard let url = URL(string: text), url.host != nil, url.scheme != nil else {
            throw ImmichError.badURL(raw)
        }
        return url
    }

    // MARK: - Endpoints

    /// `GET /api/server/ping` — answers `{"res":"pong"}` and needs no key. The cheapest way to
    /// ask whether the server is there at all, so it gives up after 5 seconds rather than
    /// waiting for a black-holed VPN/Tailscale route to time out.
    func ping(timeout: TimeInterval = 5) async throws {
        var request = try request(path: "/api/server/ping")
        request.timeoutInterval = timeout
        _ = try await json(PingResponse.self, request)
    }

    /// `GET /api/timeline/buckets` — every month that holds anything, with its count, in one
    /// answer. This is what the Immich web app draws its own timeline from. Immich marks it
    /// internal, so callers keep `searchStatistics` as the fallback. Two things to know: the
    /// months are cut by local wall-clock time, not UTC, and the counts include videos, so a
    /// month's number here can differ slightly from what an enumeration finds.
    func timelineBuckets(favouritesOnly: Bool = false) async throws -> [TimeBucket] {
        var query = [URLQueryItem(name: "visibility", value: SearchRequest.timelineVisibility)]
        if favouritesOnly { query.append(URLQueryItem(name: "isFavorite", value: "true")) }
        return try await json([TimeBucket].self, request(path: "/api/timeline/buckets", query: query))
    }

    /// `GET /api/server/version`
    func serverVersion() async throws -> ServerVersion {
        try await json(ServerVersion.self, request(path: "/api/server/version"))
    }

    /// `GET /api/users/me` — best effort: a narrowly scoped key may not be allowed to read it.
    func currentUser() async throws -> ImmichUser {
        try await json(ImmichUser.self, request(path: "/api/users/me"))
    }

    /// `POST /api/search/statistics`
    func searchStatistics(filter: SearchRequest.Filter) async throws -> Int {
        let body = SearchRequest(filter: filter, orderBy: nil, size: nil, cursor: nil, withExif: nil)
        let response = try await json(
            SearchStatisticsResponse.self,
            request(path: "/api/search/statistics", method: "POST", body: body)
        )
        return response.total
    }

    /// `POST /api/search/metadata` — one page. The caller pages with `nextCursor` and must not
    /// change the filter between pages: the cursor is an encoded offset.
    func searchMetadata(
        filter: SearchRequest.Filter,
        size: Int = 1000,
        cursor: String? = nil
    ) async throws -> SearchResponse.Bucket {
        let body = SearchRequest(
            filter: filter,
            orderBy: SearchRequest.OrderBy(field: "fileCreatedAt", direction: "asc"),
            size: size,
            cursor: cursor,
            withExif: false
        )
        let response = try await json(
            SearchResponse.self,
            request(path: "/api/search/metadata", method: "POST", body: body)
        )
        return response.assets
    }

    /// `POST /api/search/metadata` paged to completion for all favourited stills (whole library or
    /// one month). Falls back without `visibility` if a server rejects the visibility filter.
    func allFavoriteAssets(in month: MonthKey? = nil) async throws -> [ImmichAsset] {
        try await favoriteAssets(from: month?.startUTC, to: month?.endUTC)
    }

    /// Scoped favourite stills fetch with optional progress updates (count fetched so far).
    func favoriteAssets(
        from: Date? = nil,
        to: Date? = nil,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [ImmichAsset] {
        do {
            return try await fetchAllPages(
                filter: SearchRequest.dateRangeFilter(from: from, to: to, favoritesOnly: true, includeVisibility: true),
                favoritesOnly: true,
                onProgress: onProgress
            )
        } catch let error as ImmichError {
            if case .http(let status, _, _) = error, status == 400 {
                let all = try await fetchAllPages(
                    filter: SearchRequest.dateRangeFilter(from: from, to: to, favoritesOnly: true, includeVisibility: false),
                    favoritesOnly: true,
                    onProgress: onProgress
                )
                return all.filter { $0.isArchived != true }
            }
            throw error
        }
    }

    /// Scoped still assets fetch (both favourited and unfavourited) used by additive `Apple Photos ♥ → Immich ♥` matching.
    func stillAssets(
        from: Date? = nil,
        to: Date? = nil,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [ImmichAsset] {
        do {
            return try await fetchAllPages(
                filter: SearchRequest.dateRangeFilter(from: from, to: to, favoritesOnly: false, includeVisibility: true),
                favoritesOnly: false,
                onProgress: onProgress
            )
        } catch let error as ImmichError {
            if case .http(let status, _, _) = error, status == 400 {
                let all = try await fetchAllPages(
                    filter: SearchRequest.dateRangeFilter(from: from, to: to, favoritesOnly: false, includeVisibility: false),
                    favoritesOnly: false,
                    onProgress: onProgress
                )
                return all.filter { $0.isArchived != true }
            }
            throw error
        }
    }

    private func fetchAllPages(
        filter: SearchRequest.Filter,
        favoritesOnly: Bool,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [ImmichAsset] {
        var collected: [ImmichAsset] = []
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await searchMetadata(filter: filter, size: 1000, cursor: cursor)
            if favoritesOnly {
                collected.append(contentsOf: page.items.filter(\.isFavorite))
            } else {
                collected.append(contentsOf: page.items)
            }
            onProgress?(collected.count)
            guard let next = page.nextCursor, !next.isEmpty, !page.items.isEmpty else { break }
            cursor = next
        }
        return collected
    }

    /// `POST /api/search/metadata` with `size: 1`, oldest first: the first photo on the server.
    /// One row is all the ribbon needs to know how far back the months go.
    func oldestAsset(filter: SearchRequest.Filter) async throws -> ImmichAsset? {
        let body = SearchRequest(
            filter: filter,
            orderBy: SearchRequest.OrderBy(field: "fileCreatedAt", direction: "asc"),
            size: 1,
            cursor: nil,
            withExif: false
        )
        let response = try await json(
            SearchResponse.self,
            request(path: "/api/search/metadata", method: "POST", body: body)
        )
        return response.assets.items.first
    }

    /// `GET /api/assets/{id}/thumbnail?size=…`
    func thumbnail(assetId: String, size: ThumbnailSize) async throws -> Data {
        let path = "/api/assets/\(assetId)/thumbnail"
        var request = try request(path: path, query: [URLQueryItem(name: "size", value: size.rawValue)])
        request.allowsCellularAccess = previewsOverCellular
        return try await data(request)
    }

    /// `PUT /api/assets` — one favourite value for the whole batch, never mixed.
    func setFavorite(ids: [String], isFavorite: Bool) async throws {
        guard !ids.isEmpty else { return }
        _ = try await data(
            request(path: "/api/assets", method: "PUT", body: AssetBulkFavoriteUpdate(ids: ids, isFavorite: isFavorite))
        )
    }

    /// `GET /api/assets/{id}` — used to re-read what the server really stored after a push.
    func asset(id: String) async throws -> ImmichAsset {
        try await json(ImmichAsset.self, request(path: "/api/assets/\(id)"))
    }

    // MARK: - Plumbing

    private func request(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: (some Encodable)? = Optional<Never>.none
    ) throws -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        guard components != nil else { throw ImmichError.badURL(baseURL.absoluteString + path) }
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw ImmichError.badURL(baseURL.absoluteString + path) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    @discardableResult
    private func data(_ request: URLRequest) async throws -> Data {
        let path = request.url?.path ?? "?"
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            if (error as? URLError)?.code != .cancelled {
                observer?(.unreachable(error.localizedDescription))
            }
            throw ImmichError.transport(error.localizedDescription)
        }
        guard let http = result.1 as? HTTPURLResponse else {
            throw ImmichError.transport("no HTTP response for \(path)")
        }
        observer?(.answered)
        guard (200..<300).contains(http.statusCode) else {
            throw ImmichError.http(
                status: http.statusCode,
                path: path,
                body: String(data: result.0.prefix(512), encoding: .utf8) ?? ""
            )
        }
        return result.0
    }

    private func json<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let payload = try await data(request)
        do {
            return try Self.decoder.decode(T.self, from: payload)
        } catch {
            throw ImmichError.decoding("\(type): \(error)")
        }
    }

    // Immich speaks ISO 8601 with milliseconds; some fields come back without them.
    nonisolated(unsafe) static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, container in
            var container = container.singleValueContainer()
            try container.encode(ImmichDateFormat.write(date))
        }
        return encoder
    }()

    nonisolated(unsafe) static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let text = try container.singleValueContainer().decode(String.self)
            guard let date = ImmichDateFormat.read(text) else {
                throw ImmichError.decoding("not an ISO 8601 date: \(text)")
            }
            return date
        }
        return decoder
    }()
}

enum ImmichDateFormat {
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let withoutFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func write(_ date: Date) -> String {
        withFraction.string(from: date)
    }

    static func read(_ text: String) -> Date? {
        withFraction.date(from: text) ?? withoutFraction.date(from: text)
    }
}
