import XCTest
@testable import FastCulli

/// The one table behind every heart in the app. The Grid and the viewer both read it, so removing
/// a favourite means the same thing in both places.
final class FavouriteToggleTests: XCTestCase {

    func testAPhotoWithNoDecisionTurnsTheServersFlagOver() {
        XCTAssertEqual(
            FavouriteToggle.outcome(verdict: nil, serverFavourite: false),
            .set(.favourite)
        )
        XCTAssertEqual(
            FavouriteToggle.outcome(verdict: nil, serverFavourite: true),
            .set(.notFavourite)
        )
    }

    /// The accidental heart. Pressing it again drops the Verdict rather than writing the opposite
    /// one, so nothing is ever pushed to a server that never had it.
    func testADecisionYouAlreadyMadeIsTakenBack() {
        for server in [true, false] {
            XCTAssertEqual(
                FavouriteToggle.outcome(verdict: .favourite, serverFavourite: server),
                .clear,
                "server flag \(server)"
            )
            XCTAssertEqual(
                FavouriteToggle.outcome(verdict: .notFavourite, serverFavourite: server),
                .clear,
                "server flag \(server)"
            )
        }
    }

    /// The safety rule, read off the table: the only way to `notFavourite` is a photo the server
    /// holds as a favourite and the user has not decided about yet.
    func testTheOnlyRouteToANotFavouriteVerdictIsAServerFavourite() {
        for verdict in [nil, VerdictValue.favourite, VerdictValue.notFavourite] {
            for server in [true, false] {
                if FavouriteToggle.outcome(verdict: verdict, serverFavourite: server) == .set(.notFavourite) {
                    XCTAssertNil(verdict)
                    XCTAssertTrue(server)
                }
            }
        }
    }
}
