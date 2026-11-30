import ClaudeKVMCore
import XCTest

final class ServiceLogTests: XCTestCase {
    private func lines(_ count: Int) -> Data {
        Data((1...count).map { "line \($0)\n" }.joined().utf8)
    }

    func testALogWithinTheLimitIsLeftAlone() {
        XCTAssertNil(ServiceLog.kept(of: lines(10), limit: 1000))
        XCTAssertNil(ServiceLog.kept(of: Data(), limit: 0))
    }

    func testALogPastTheLimitKeepsItsNewerHalfFromALineStart() throws {
        let log = lines(100)
        let kept = try XCTUnwrap(ServiceLog.kept(of: log, limit: 200))
        let text = try XCTUnwrap(String(data: kept, encoding: .utf8))
        XCTAssertLessThanOrEqual(kept.count, 100)
        XCTAssertTrue(text.hasPrefix("line "), "it starts at the start of a line")
        XCTAssertTrue(text.hasSuffix("line 100\n"), "the newest line is kept")
        XCTAssertFalse(text.contains("line 1\n"))
    }

    func testALogOfOneEndlessLineKeepsItsTail() throws {
        let kept = try XCTUnwrap(ServiceLog.kept(of: Data(repeating: 120, count: 500), limit: 100))
        XCTAssertEqual(kept.count, 50)
    }

    func testTrimReplacesTheContentAndKeepsTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try lines(1000).write(to: url)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        // A writer that appends, as launchd's does, opened before the trim.
        let appender = try XCTUnwrap(FileHandle(forWritingAtPath: url.path))
        defer { try? appender.close() }

        XCTAssertTrue(ServiceLog.trim(at: url, limit: 2000))
        try appender.seekToEnd()
        try appender.write(contentsOf: Data("after\n".utf8))

        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        XCTAssertEqual(before, after, "the file launchd holds open is still the file")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertLessThan(text.utf8.count, 1100)
        XCTAssertTrue(text.hasSuffix("line 1000\nafter\n"))
        XCTAssertFalse(ServiceLog.trim(at: url, limit: 2000), "within the limit now")
    }

    func testClearEmptiesTheLogAndKeepsTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try lines(100).write(to: url)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        // The running service, writing as launchd has it write: appending to the file it opened.
        let descriptor = open(url.path, O_WRONLY | O_APPEND)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }

        XCTAssertTrue(ServiceLog.clear(at: url))
        XCTAssertEqual(try Data(contentsOf: url).count, 0)
        XCTAssertEqual(write(descriptor, "after\n", 6), 6)

        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        XCTAssertEqual(before, after, "the file the service holds open is still the file")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, "after\n", "and what it writes next is all there is")
    }

    func testClearingALogThatIsNotThereSaysSo() {
        XCTAssertFalse(ServiceLog.clear(at: URL(fileURLWithPath: "/nonexistent/claude-kvm/daemon.log")))
    }

    func testARunningServiceTrimsItsLogAgainAndAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try lines(1000).write(to: url)
        let size = { (try? Data(contentsOf: url).count) ?? -1 }
        let wait = { (done: () -> Bool) in
            let deadline = Date().addingTimeInterval(3)
            while !done(), Date() < deadline { usleep(20000) }
        }

        let timer = ServiceLog.keepTrimmed(at: url, every: 0.1, limit: 2000)
        defer { timer.cancel() }
        XCTAssertGreaterThan(size(), 2000, "nothing is trimmed before the first interval")
        wait { size() <= 2000 }
        XCTAssertLessThanOrEqual(size(), 2000, "trimmed after one interval")

        // The log grows past the limit a second time, as it does in a service that never restarts.
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: url.path))
        try handle.seekToEnd()
        try handle.write(contentsOf: lines(1000))
        try handle.close()
        wait { size() <= 2000 }
        XCTAssertLessThanOrEqual(size(), 2000, "and again when it has grown again")
    }

    func testAMissingLogIsNotAnError() {
        XCTAssertFalse(ServiceLog.trim(at: URL(fileURLWithPath: "/nonexistent/ckvm.log")))
    }

    func testTailIsToldHowManyLinesAndWhetherToFollow() {
        XCTAssertEqual(ServiceLog.tailArguments(path: "/x/y.log", lines: 50, follow: false), ["-n", "50", "/x/y.log"])
        XCTAssertEqual(
            ServiceLog.tailArguments(path: "/x/y.log", lines: 200, follow: true), ["-n", "200", "-F", "/x/y.log"]
        )
        XCTAssertEqual(ServiceLog.tailArguments(path: "p", lines: 0, follow: false).prefix(2), ["-n", "1"])
    }

    func testSignalsAreUnblockedBeforeAnotherProgramTakesOver() {
        // On a thread of its own, so the mask of the test runner's thread is left as it is.
        let done = expectation(description: "checked")
        var blockedBefore = false
        var blockedAfter = true
        let thread = Thread {
            var blocked = sigset_t()
            sigemptyset(&blocked)
            sigaddset(&blocked, SIGINT)
            sigaddset(&blocked, SIGTERM)
            pthread_sigmask(SIG_BLOCK, &blocked, nil)
            var current = sigset_t()
            pthread_sigmask(SIG_BLOCK, nil, &current)
            blockedBefore = sigismember(&current, SIGINT) == 1 && sigismember(&current, SIGTERM) == 1

            ServiceLog.unblockSignals()
            pthread_sigmask(SIG_BLOCK, nil, &current)
            blockedAfter = sigismember(&current, SIGINT) == 1 || sigismember(&current, SIGTERM) == 1
            done.fulfill()
        }
        thread.start()
        wait(for: [done], timeout: 5)
        XCTAssertTrue(blockedBefore, "the trial did block them first")
        XCTAssertFalse(blockedAfter, "a program started after this can be stopped with Ctrl-C")
    }
}
