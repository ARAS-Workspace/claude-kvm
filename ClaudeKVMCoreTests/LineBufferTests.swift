import ClaudeKVMCore
import XCTest

final class LineBufferTests: XCTestCase {
    func testWholeLinesComeOutAndTheRestWaits() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Array("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(buffer.pendingBytes, 4)
        XCTAssertEqual(buffer.append(Array(":2}\n".utf8)), ["{\"b\":2}"])
        XCTAssertEqual(buffer.pendingBytes, 0)
    }

    func testSeveralLinesInOneChunk() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Array("a\nb\nc\n".utf8)), ["a", "b", "c"])
    }

    func testEmptyLinesAreSkipped() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Array("\n\na\n\n".utf8)), ["a"])
    }

    func testALineSplitInsideACharacterIsPutBackTogether() {
        var buffer = LineBuffer()
        let bytes = Array("şifre\n".utf8)
        XCTAssertEqual(buffer.append(bytes[..<1]), [])
        XCTAssertEqual(buffer.append(bytes[1...]), ["şifre"])
    }

    func testALineLongerThanTheLimitEndsTheConnection() {
        var buffer = LineBuffer(limit: 8)
        XCTAssertEqual(buffer.append(Array("12345678".utf8)), [])
        XCTAssertNil(buffer.append(Array("9".utf8)))
    }

    func testALongLineThatEndsInTimeIsFine() {
        var buffer = LineBuffer(limit: 8)
        XCTAssertEqual(buffer.append(Array("123456789012\nab".utf8)), ["123456789012"])
    }
}
