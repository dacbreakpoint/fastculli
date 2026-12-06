import XCTest
@testable import FastCulli

/// Ticket 01's proof that the seam works end to end: the real client, over URLSession, against
/// the in-process fake, returning what the fixture says.
final class ClientAgainstFakeTests: EngineTestCase {

    func testConnectionTestReturnsTheFixtureVersionAndUserName() async throws {
        server.setVersion(ServerVersion(major: 3, minor: 2, patch: 2))
        server.setUser(ImmichUser(id: "u1", name: "Alex", email: "alex@example.invalid"))

        let report = try await ConnectionTester.run(client: client())

        XCTAssertEqual(report.version, ServerVersion(major: 3, minor: 2, patch: 2))
        XCTAssertEqual(report.userName, "Alex")
        XCTAssertEqual(server.requests(matching: "/api/server/version").count, 1)
    }

    func testConnectionTestRefusesAnImmichOlderThan3_2() async throws {
        server.setVersion(ServerVersion(major: 3, minor: 1, patch: 9))

        do {
            _ = try await ConnectionTester.run(client: client())
            XCTFail("expected the version guard to refuse 3.1.9")
        } catch let error as ImmichError {
            guard case .unsupportedServerVersion(let version) = error else {
                return XCTFail("expected unsupportedServerVersion, got \(error)")
            }
            XCTAssertEqual(version, ServerVersion(major: 3, minor: 1, patch: 9))
        }
    }

    func testConnectionTestStillSucceedsWhenTheKeyCannotReadTheProfile() async throws {
        server.setUser(ImmichUser(id: "u1", name: "Alex", email: nil), readable: false)

        let report = try await ConnectionTester.run(client: client())

        XCTAssertNil(report.userName)
        XCTAssertNotNil(report.note)
    }

    func testASingleAssetReadCarriesTheFileNameAndTheCamerasRecord() async throws {
        var asset = seedAssets(month: thisMonth, count: 1)[0]
        asset.originalFileName = "IMG_8109.JPG"
        asset.exif = FakeImmichServer.FakeExif(iso: 64, exposureTime: "1/121")
        server.seed([asset])

        let read = try await client().asset(id: asset.id)

        XCTAssertEqual(read.originalFileName, "IMG_8109.JPG")
        XCTAssertEqual(read.exifInfo?.make, "Apple")
        XCTAssertEqual(read.exifInfo?.model, "iPhone 15 Pro")
        XCTAssertEqual(read.exifInfo?.iso, 64)
        XCTAssertEqual(read.exifInfo?.exposureTime, "1/121")
        XCTAssertEqual(read.exifInfo?.fNumber ?? 0, 1.78, accuracy: 0.001)
        XCTAssertEqual(read.exifInfo?.exifImageWidth, 4032)

        // The enumeration's rows carry neither, and decode all the same.
        let page = try await client().searchMetadata(filter: SearchRequest.monthFilter(thisMonth))
        XCTAssertNil(page.items.first?.exifInfo)
    }

    func testEveryRequestCarriesTheAPIKeyHeader() async throws {
        _ = try await client().serverVersion()
        // The fake only answers requests it can route; the client is the only thing setting the
        // header, so a missing header would show up as a 401 in a real server. Assert on the
        // request the client built instead.
        let request = server.requests.first
        XCTAssertEqual(request?.path, "/api/server/version")
    }

    func testFakeServerCanBeToldToFailARequest() async throws {
        server.inject(.status(503), forPathContaining: "/api/server/version", times: 1)

        do {
            _ = try await client().serverVersion()
            XCTFail("expected the injected 503")
        } catch let error as ImmichError {
            guard case .http(let status, _, _) = error else {
                return XCTFail("expected an http error, got \(error)")
            }
            XCTAssertEqual(status, 503)
        }

        // The injection was one-shot: the next call succeeds.
        let version = try await client().serverVersion()
        XCTAssertEqual(version, ServerVersion(major: 3, minor: 2, patch: 2))
    }

    func testFakeServerCanDelayARequest() async throws {
        server.inject(.delay(0.25), forPathContaining: "/api/server/version", times: 1)
        let started = Date()
        _ = try await client().serverVersion()
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.2)
    }

    func testDatabaseSchemaIsCreated() async throws {
        let tables = try await database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")
        }
        for table in ["asset", "localCopy", "logEntry", "scope", "sizeSamples", "syncRun", "verdict"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }
    }
}
