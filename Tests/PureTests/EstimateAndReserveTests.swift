import XCTest
@testable import FastCulli

final class ReserveTests: XCTestCase {

    func testReserveIsTheLargerOfOneGigabyteAndFivePercent() {
        let small = StubSpaceProvider(freeBytes: 10_000_000_000, capacityBytes: 16_000_000_000)
        XCTAssertEqual(small.reserveBytes, 1_073_741_824)

        let large = StubSpaceProvider(freeBytes: 400_000_000_000, capacityBytes: 512_000_000_000)
        XCTAssertEqual(large.reserveBytes, 25_600_000_000)
    }

    func testUsableSpaceNeverGoesNegative() {
        let tight = StubSpaceProvider(freeBytes: 100_000_000, capacityBytes: 16_000_000_000)
        XCTAssertEqual(tight.usableBytes, 0)
    }
}
