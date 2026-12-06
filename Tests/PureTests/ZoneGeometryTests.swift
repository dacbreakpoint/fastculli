import XCTest
@testable import FastCulli

final class ZoneGeometryTests: XCTestCase {

    private let phone = CGSize(width: 400, height: 800)

    /// Three zones: the whole right half moves on, the left half hearts at the top and steps back
    /// at the bottom.
    func testTheThreeZonesAreToggleBackAndNext() {
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 100, y: 100), in: phone, mirrored: false), .toggle)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 100, y: 700), in: phone, mirrored: false), .back)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 300, y: 100), in: phone, mirrored: false), .next)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 300, y: 700), in: phone, mirrored: false), .next)
    }

    func testTheBoundariesBelongToTheRightHalfAndTheLowerQuarter() {
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 200, y: 400), in: phone, mirrored: false), .next)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 200, y: 399), in: phone, mirrored: false), .next)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 199, y: 400), in: phone, mirrored: false), .back)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 199, y: 399), in: phone, mirrored: false), .toggle)
    }

    func testMirroringSwapsLeftAndRightForALeftHandedGrip() {
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 300, y: 100), in: phone, mirrored: true), .toggle)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 300, y: 700), in: phone, mirrored: true), .back)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 100, y: 100), in: phone, mirrored: true), .next)
        XCTAssertEqual(ZoneGeometry.zone(at: CGPoint(x: 100, y: 700), in: phone, mirrored: true), .next)
    }

    func testZonesAreProportionalSoTheyScaleToAnyScreen() {
        for size in [CGSize(width: 400, height: 800), CGSize(width: 1_366, height: 1_024), CGSize(width: 320, height: 568)] {
            let topLeft = CGPoint(x: size.width * 0.25, y: size.height * 0.25)
            XCTAssertEqual(ZoneGeometry.zone(at: topLeft, in: size, mirrored: false), .toggle, "\(size)")
            let bottomLeft = CGPoint(x: size.width * 0.25, y: size.height * 0.9)
            XCTAssertEqual(ZoneGeometry.zone(at: bottomLeft, in: size, mirrored: false), .back, "\(size)")
            let topRight = CGPoint(x: size.width * 0.75, y: size.height * 0.1)
            XCTAssertEqual(ZoneGeometry.zone(at: topRight, in: size, mirrored: false), .next, "\(size)")
            let bottomRight = CGPoint(x: size.width * 0.75, y: size.height * 0.9)
            XCTAssertEqual(ZoneGeometry.zone(at: bottomRight, in: size, mirrored: false), .next, "\(size)")
        }
    }

    /// Comparing two photos is the reason the layout is what it is: back, look, heart, taps in
    /// fixed places, none of which depends on what you did before. Nothing on the zones hearts
    /// and moves in one tap: a keeper is heart, then next.
    func testComparingTwoPhotosNeverNeedsTheSameZoneTwiceInARow() {
        XCTAssertEqual(ZoneGeometry.action(for: .next), .next)
        XCTAssertEqual(ZoneGeometry.action(for: .back), .back)
        XCTAssertEqual(ZoneGeometry.action(for: .toggle), .toggleFavourite)
        XCTAssertFalse(CullZone.allCases.map(ZoneGeometry.action(for:)).contains(.favouriteAndNext))
    }

    func testZoneRectsTileTheScreenAndMirrorCleanly() {
        for mirrored in [false, true] {
            let rects = CullZone.allCases.map { ZoneGeometry.rect(for: $0, in: phone, mirrored: mirrored) }
            let area = rects.reduce(0) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, phone.width * phone.height, accuracy: 0.01, "mirrored: \(mirrored)")

            for rect in rects {
                let centre = CGPoint(x: rect.midX, y: rect.midY)
                let zone = ZoneGeometry.zone(at: centre, in: phone, mirrored: mirrored)
                XCTAssertEqual(ZoneGeometry.rect(for: zone, in: phone, mirrored: mirrored), rect)
            }
        }
        let next = ZoneGeometry.rect(for: .next, in: phone, mirrored: false)
        XCTAssertEqual(next.height, phone.height, "the next zone is the whole right half")
    }

    func testAZeroSizedViewDoesNotCrash() {
        XCTAssertEqual(ZoneGeometry.zone(at: .zero, in: .zero, mirrored: false), .next)
    }
}

final class CullingMethodTests: XCTestCase {

    private let size = CGSize(width: 400, height: 800)

    func testZonesMapTapsToActions() {
        let method = ZonesMethod()
        let context = CullingContext()

        XCTAssertEqual(method.action(for: .tap(point: CGPoint(x: 100, y: 100), size: size), context: context), .toggleFavourite)
        XCTAssertEqual(method.action(for: .tap(point: CGPoint(x: 100, y: 700), size: size), context: context), .back)
        XCTAssertEqual(method.action(for: .tap(point: CGPoint(x: 300, y: 100), size: size), context: context), .next)
        XCTAssertEqual(method.action(for: .tap(point: CGPoint(x: 300, y: 700), size: size), context: context), .next)
    }

    func testZoomedInTheZonesAreDeadSoCheckingSharpnessCannotAdvance() {
        let method = ZonesMethod()
        let zoomed = CullingContext(zoomed: true)

        for point in [CGPoint(x: 300, y: 400), CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 700), CGPoint(x: 300, y: 100)] {
            XCTAssertNil(method.action(for: .tap(point: point, size: size), context: zoomed), "\(point)")
        }
        XCTAssertNil(method.action(for: .swipeRight, context: zoomed))
        XCTAssertNil(method.action(for: .swipeLeft, context: zoomed), "zoomed in, a drag pans the photo")
        XCTAssertEqual(method.action(for: .doubleTap, context: zoomed), .setZoom(false))
    }

    /// Rails offer everything the Zones do, plus Keep (heart and move on) as a button of its own,
    /// so a device that switches between them loses nothing.
    func testRailsCoverEveryZoneActionAndAddKeep() {
        let context = CullingContext()
        let wanted: [CullingAction] = [.toggleFavourite, .back, .next]
        let zones = CullZone.allCases.map(ZoneGeometry.action(for:))
        let rails = RailButton.allCases.compactMap { RailsMethod().action(for: .rail($0), context: context) }

        for action in wanted {
            XCTAssertTrue(zones.contains(action), "no zone does \(action)")
            XCTAssertTrue(rails.contains(action), "no rail button does \(action)")
        }
        XCTAssertEqual(zones.count, wanted.count)
        XCTAssertTrue(rails.contains(.favouriteAndNext))
        XCTAssertEqual(rails.count, wanted.count + 1)
    }

    func testEveryMethodSharesTheDeliberateUnFavouriteAndTheKeyboard() {
        for method in [ZonesMethod() as any CullingMethod, RailsMethod()] {
            let context = CullingContext()
            XCTAssertEqual(method.action(for: .longPressBadge, context: context), .toggleFavourite, "\(method.kind)")
            XCTAssertEqual(method.action(for: .swipeRight, context: context), .back, "\(method.kind)")
            XCTAssertEqual(method.action(for: .swipeLeft, context: context), .next, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.space), context: context), .next, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.rightArrow), context: context), .next, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.leftArrow), context: context), .back, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.f), context: context), .favouriteAndNext, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.z), context: context), .undo, "\(method.kind)")
            XCTAssertEqual(method.action(for: .key(.zero), context: context), .setZoom(false), "\(method.kind)")
        }
    }

    func testRailsButtonsMapToTheSameActions() {
        let method = RailsMethod()
        let context = CullingContext()

        XCTAssertEqual(method.action(for: .rail(.favouriteAndNext), context: context), .favouriteAndNext)
        XCTAssertEqual(method.action(for: .rail(.toggleFavourite), context: context), .toggleFavourite)
        XCTAssertEqual(method.action(for: .rail(.next), context: context), .next)
        XCTAssertEqual(method.action(for: .rail(.back), context: context), .back)
        XCTAssertEqual(method.action(for: .tap(point: .zero, size: size), context: context), .favouriteAndNext)
    }

    func testTheDefaultMethodFollowsTheSizeClass() {
        XCTAssertEqual(CullingMethodFactory.defaultKind(regularWidth: false, landscape: false), .zones)
        XCTAssertEqual(CullingMethodFactory.defaultKind(regularWidth: false, landscape: true), .zones)
        XCTAssertEqual(CullingMethodFactory.defaultKind(regularWidth: true, landscape: false), .zones)
        XCTAssertEqual(CullingMethodFactory.defaultKind(regularWidth: true, landscape: true), .rails)
    }
}
