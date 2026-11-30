import ClaudeKVMCore
import XCTest

final class DisplayScalingTests: XCTestCase {
    func testLargeDisplayIsScaledToTheLongestSide() {
        let scaling = DisplayScaling(nativeWidth: 3024, nativeHeight: 1964, maxDimension: 1280)
        XCTAssertEqual(scaling.scaledWidth, 1280)
        XCTAssertEqual(scaling.scaledHeight, 831)
    }

    func testSmallDisplayIsNeverScaledUp() {
        let scaling = DisplayScaling(nativeWidth: 800, nativeHeight: 600, maxDimension: 1280)
        XCTAssertEqual(scaling.scaledWidth, 800)
        XCTAssertEqual(scaling.scaledHeight, 600)
    }

    func testPortraitDisplayScalesByHeight() {
        let scaling = DisplayScaling(nativeWidth: 1000, nativeHeight: 2000, maxDimension: 1000)
        XCTAssertEqual(scaling.scaledWidth, 500)
        XCTAssertEqual(scaling.scaledHeight, 1000)
    }

    func testCoordinatesMakeTheRoundTrip() {
        let scaling = DisplayScaling(nativeWidth: 2560, nativeHeight: 1600, maxDimension: 1280)
        let native = scaling.toNative(x: 640, y: 400)
        XCTAssertEqual(native.x, 1280)
        XCTAssertEqual(native.y, 800)
        let scaled = scaling.toScaled(x: native.x, y: native.y)
        XCTAssertEqual(scaled.x, 640)
        XCTAssertEqual(scaled.y, 400)
    }

    func testUpdateNativeReportsOnlyRealChanges() {
        let scaling = DisplayScaling(nativeWidth: 2560, nativeHeight: 1600, maxDimension: 1280)
        XCTAssertFalse(scaling.updateNative(width: 2560, height: 1600))
        XCTAssertTrue(scaling.updateNative(width: 2560, height: 1280))
        XCTAssertEqual(scaling.scaledHeight, 640)
        XCTAssertEqual(scaling.toNative(x: 500, y: 250).x, 1000)
    }

    func testUpdateNativeIgnoresAnEmptyFramebuffer() {
        let scaling = DisplayScaling(nativeWidth: 2560, nativeHeight: 1600)
        XCTAssertFalse(scaling.updateNative(width: 0, height: 1600))
        XCTAssertFalse(scaling.updateNative(width: 2560, height: -1))
        XCTAssertEqual(scaling.nativeWidth, 2560)
    }

    func testReconfigureRecomputesTheScaledSize() {
        let scaling = DisplayScaling(nativeWidth: 2560, nativeHeight: 1600, maxDimension: 1280)
        scaling.reconfigure(maxDimension: 800)
        XCTAssertEqual(scaling.maxDimension, 800)
        XCTAssertEqual(scaling.scaledWidth, 800)
        XCTAssertEqual(scaling.scaledHeight, 500)
    }

    func testDegenerateSizeNeverCollapsesToZero() {
        let scaling = DisplayScaling(nativeWidth: 0, nativeHeight: 0)
        XCTAssertEqual(scaling.nativeWidth, 1)
        XCTAssertEqual(scaling.scaledHeight, 1)
    }

    func testConcurrentReadersAndAResizeDoNotRace() {
        let scaling = DisplayScaling(nativeWidth: 2560, nativeHeight: 1600, maxDimension: 1280)
        DispatchQueue.concurrentPerform(iterations: 2000) { index in
            if index.isMultiple(of: 2) {
                scaling.updateNative(width: 1920 + index % 7, height: 1080)
            } else {
                let point = scaling.toNative(x: 10, y: 10)
                XCTAssertGreaterThanOrEqual(point.x, 0)
            }
        }
        XCTAssertEqual(scaling.nativeHeight, 1080)
    }
}
