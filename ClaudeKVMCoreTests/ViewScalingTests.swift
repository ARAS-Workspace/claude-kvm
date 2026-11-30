import ClaudeKVMCore
import XCTest

final class ViewScalingTests: XCTestCase {
    private let retina = ViewScaling(native: DisplaySize(width: 3024, height: 1964), maxDimension: 1280)

    func testALargeDisplayIsScaledToItsLongestSide() {
        XCTAssertEqual(retina.scaled, DisplaySize(width: 1280, height: 831))
    }

    func testASmallDisplayIsNeverScaledUp() {
        let view = ViewScaling(native: DisplaySize(width: 800, height: 600), maxDimension: 1280)
        XCTAssertEqual(view.factor, 1)
        XCTAssertEqual(view.scaled, DisplaySize(width: 800, height: 600))
        XCTAssertEqual(view.toNative(x: 799, y: 599)?.x, 799)
    }

    func testAPortraitDisplayScalesByItsHeight() {
        let view = ViewScaling(native: DisplaySize(width: 1000, height: 2000), maxDimension: 1000)
        XCTAssertEqual(view.scaled, DisplaySize(width: 500, height: 1000))
    }

    func testEveryPointOfTheViewLandsInsideTheDisplay() throws {
        let origin = try XCTUnwrap(retina.toNative(x: 0, y: 0))
        XCTAssertEqual(origin.x, 0)
        XCTAssertEqual(origin.y, 0)
        let corner = try XCTUnwrap(retina.toNative(x: 1279, y: 830))
        XCTAssertTrue(retina.native.contains(x: corner.x, y: corner.y))
        XCTAssertGreaterThan(corner.x, 3015)
    }

    func testPointsOutsideTheViewAreRefused() {
        XCTAssertNil(retina.toNative(x: 1280, y: 10))
        XCTAssertNil(retina.toNative(x: 10, y: 831))
        XCTAssertNil(retina.toNative(x: -1, y: 10))
    }

    func testAPointMakesTheRoundTrip() throws {
        for point in [(0, 0), (640, 415), (1279, 830), (17, 803)] {
            let native = try XCTUnwrap(retina.toNative(x: point.0, y: point.1))
            let back = retina.toScaled(x: native.x, y: native.y)
            XCTAssertEqual(back.x, point.0)
            XCTAssertEqual(back.y, point.1)
        }
    }

    func testNativePointsOutsideAreClampedIntoTheView() {
        XCTAssertEqual(retina.toScaled(x: 99_999, y: -5).x, 1279)
        XCTAssertEqual(retina.toScaled(x: 99_999, y: -5).y, 0)
    }

    func testLengthsKeepTheirSignAndNeverVanish() {
        XCTAssertEqual(retina.lengthToNative(10), 24)
        XCTAssertEqual(retina.lengthToNative(-10), -24)
        XCTAssertEqual(retina.lengthToNative(0), 0)
        let tiny = ViewScaling(native: DisplaySize(width: 100, height: 100), maxDimension: 1000)
        XCTAssertEqual(tiny.lengthToNative(1), 1)
        XCTAssertEqual(retina.lengthToScaled(236), 100)
    }
}
