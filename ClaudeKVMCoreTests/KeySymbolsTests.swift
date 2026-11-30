import ClaudeKVMCore
import XCTest

final class KeySymbolsTests: XCTestCase {
    func testNamedKeysAndTheirAliasesResolve() {
        XCTAssertEqual(namedKeyToKeysym("return"), KeySym.returnKey)
        XCTAssertEqual(namedKeyToKeysym("Enter"), KeySym.returnKey)
        XCTAssertEqual(namedKeyToKeysym("cmd"), KeySym.metaLeft)
        XCTAssertEqual(namedKeyToKeysym("option"), KeySym.altLeft)
        XCTAssertEqual(namedKeyToKeysym("ESC"), KeySym.escape)
        XCTAssertEqual(namedKeyToKeysym("f12"), KeySym.f12)
        XCTAssertEqual(namedKeyToKeysym("pgdn"), KeySym.pageDown)
    }

    func testASingleCharacterIsItsOwnKey() {
        XCTAssertEqual(namedKeyToKeysym("a"), 0x61)
        XCTAssertEqual(namedKeyToKeysym("7"), 0x37)
    }

    func testAnUnknownNameIsRejected() {
        XCTAssertNil(namedKeyToKeysym("hyper"))
        XCTAssertNil(namedKeyToKeysym(""))
    }

    func testLowercaseAndDigitsNeedNoShift() {
        XCTAssertEqual(charToKeysym("a").keysym, 0x61)
        XCTAssertFalse(charToKeysym("a").shift)
        XCTAssertFalse(charToKeysym("5").shift)
        XCTAssertFalse(charToKeysym(" ").shift)
        XCTAssertFalse(charToKeysym("-").shift)
    }

    func testUppercaseAndShiftedSymbolsNeedShift() {
        XCTAssertEqual(charToKeysym("A").keysym, 0x41)
        XCTAssertTrue(charToKeysym("A").shift)
        XCTAssertTrue(charToKeysym("!").shift)
        XCTAssertTrue(charToKeysym("?").shift)
        XCTAssertEqual(charToKeysym("@").keysym, 0x40)
    }

    func testCharactersBeyondAsciiUseTheUnicodeRange() {
        XCTAssertEqual(charToKeysym("ş").keysym, 0x0100_0000 + 0x015F)
        XCTAssertEqual(charToKeysym("İ").keysym, 0x0100_0000 + 0x0130)
    }

    func testControlCharactersHaveNoKey() {
        XCTAssertEqual(charToKeysym("\n").keysym, 0)
        XCTAssertEqual(charToKeysym("\t").keysym, 0)
    }

    func testScrollDirectionsMapToTheirButtons() {
        XCTAssertEqual(ScrollDirection(rawValue: "up")?.buttonMask, 8)
        XCTAssertEqual(ScrollDirection(rawValue: "right")?.buttonMask, 64)
        XCTAssertNil(ScrollDirection(rawValue: "sideways"))
    }

    func testButtonMasksAreDistinctBits() {
        let masks = [MouseButton.left, .middle, .right, .scrollUp, .scrollDown, .scrollLeft, .scrollRight]
            .map(\.rawValue)
        XCTAssertEqual(masks.reduce(0, |), 127)
    }
}
