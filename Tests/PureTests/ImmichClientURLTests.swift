import XCTest
@testable import FastCulli

final class ImmichClientURLTests: XCTestCase {

    func testNormalizesWhatSomeoneWouldType() throws {
        let expected = "https://photos.example.com"
        for input in [
            "https://photos.example.com",
            "https://photos.example.com/",
            "https://photos.example.com/api",
            "https://photos.example.com/api/",
            "photos.example.com",
            "  photos.example.com  ",
        ] {
            XCTAssertEqual(try ImmichClient.normalize(serverURL: input).absoluteString, expected, "input: \(input)")
        }
    }

    func testKeepsAPortAndASubPath() throws {
        XCTAssertEqual(
            try ImmichClient.normalize(serverURL: "http://192.168.1.4:2283").absoluteString,
            "http://192.168.1.4:2283"
        )
        XCTAssertEqual(
            try ImmichClient.normalize(serverURL: "https://example.com/immich/api").absoluteString,
            "https://example.com/immich"
        )
    }

    func testRejectsNonsense() {
        XCTAssertThrowsError(try ImmichClient.normalize(serverURL: ""))
        XCTAssertThrowsError(try ImmichClient.normalize(serverURL: "   "))
    }

    func testMasksTheAPIKey() {
        XCTAssertEqual(Keychain.mask("abcdefghijklmnop"), "••••••••mnop")
        XCTAssertFalse(Keychain.mask("abcdefghijklmnop").contains("abcdefgh"))
        XCTAssertEqual(Keychain.mask("ab"), "••••")
    }
}
