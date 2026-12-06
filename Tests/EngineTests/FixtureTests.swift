import XCTest
@testable import FastCulli

/// The hand-written fixtures are the contract with real Immich servers. If a DTO drifts from the
/// Immich 3.2+ API shapes, this fails in tests rather than during a live sync.
final class FixtureTests: XCTestCase {

    private func fixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: FixtureTests.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: "json"),
            "fixture \(name).json is not in the test bundle"
        )
        return try Data(contentsOf: url)
    }

    func testServerVersion() throws {
        let version = try ImmichClient.decoder.decode(ServerVersion.self, from: fixture("server-version"))
        XCTAssertEqual(version.description, "3.2.2")
        XCTAssertTrue(version >= .minimumSupported)
    }

    func testCurrentUser() throws {
        let user = try ImmichClient.decoder.decode(ImmichUser.self, from: fixture("users-me"))
        XCTAssertEqual(user.name, "Alex")
    }

    func testSearchStatistics() throws {
        let statistics = try ImmichClient.decoder.decode(
            SearchStatisticsResponse.self, from: fixture("search-statistics")
        )
        XCTAssertEqual(statistics.total, 341)
    }

    func testSearchMetadataPage() throws {
        let response = try ImmichClient.decoder.decode(SearchResponse.self, from: fixture("search-metadata-page"))
        XCTAssertEqual(response.assets.items.count, 2)
        XCTAssertEqual(response.assets.nextCursor, "b2Zmc2V0OjI=")

        let first = response.assets.items[0]
        XCTAssertEqual(first.type, "IMAGE")
        XCTAssertEqual(first.isFavorite, false)
        XCTAssertEqual(first.width, 4032)
        XCTAssertEqual(first.height, 3024)
        XCTAssertEqual(first.thumbhash, "1QcSHQRnh493V4dIh4eXh1h4kJUI")
        XCTAssertEqual(ImmichDateFormat.write(first.fileCreatedAt), "2026-09-03T08:15:22.000Z")
        // localDateTime is wall clock: two hours ahead of the UTC instant for a German summer photo.
        XCTAssertEqual(ImmichDateFormat.write(first.localDateTime), "2026-09-03T10:15:22.000Z")
        XCTAssertEqual(first.visibility, SearchRequest.timelineVisibility)
        XCTAssertTrue(response.assets.items[1].isFavorite)
    }

    func testSingleAsset() throws {
        let asset = try ImmichClient.decoder.decode(ImmichAsset.self, from: fixture("asset"))
        XCTAssertTrue(asset.isFavorite)
        XCTAssertEqual(ImmichDateFormat.write(asset.updatedAt), "2026-09-19T07:30:00.000Z")
    }

    func testTheRequestBodyUsesTheStructuredV3_2Shape() throws {
        let filter = SearchRequest.monthFilter(MonthKey(year: 2026, month: 9))
        let body = SearchRequest(
            filter: filter,
            orderBy: SearchRequest.OrderBy(field: "fileCreatedAt", direction: "asc"),
            size: 1000,
            cursor: nil,
            withExif: false
        )
        let json = try JSONSerialization.jsonObject(
            with: try ImmichClient.encoder.encode(body)
        ) as? [String: Any]

        let filterJSON = try XCTUnwrap(json?["filter"] as? [String: Any])
        XCTAssertEqual((filterJSON["takenAt"] as? [String: Any])?["gte"] as? String, "2026-09-01T00:00:00.000Z")
        XCTAssertEqual((filterJSON["takenAt"] as? [String: Any])?["lt"] as? String, "2026-10-01T00:00:00.000Z")
        XCTAssertEqual((filterJSON["type"] as? [String: Any])?["eq"] as? String, "IMAGE")
        XCTAssertEqual((json?["size"] as? Int), 1000)
        XCTAssertEqual((json?["orderBy"] as? [String: Any])?["field"] as? String, "fileCreatedAt")

        // Deprecated flat fields are never sent: mixing them with the structured shape is rejected.
        for flat in ["takenAfter", "takenBefore", "page", "order", "isFavorite", "updatedAfter"] {
            XCTAssertNil(json?[flat], "request must not carry the deprecated flat field \(flat)")
        }
    }
}
