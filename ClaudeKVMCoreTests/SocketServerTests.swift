import ClaudeKVMCore
import XCTest

/// The service over a real Unix socket, in this process: what `serve` runs.
final class SocketServerTests: XCTestCase {
    private var path = ""
    private var server: SocketServer?
    private var thread: Thread?

    override func setUpWithError() throws {
        path = "/tmp/ckvm-test-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
        let directory = FileManager.default.temporaryDirectory
        var store = try ProfileStore(url: directory.appendingPathComponent("ckvm-\(UUID().uuidString).json"))
        try store.add(Profile(host: "192.168.64.7"), named: "dev-vm")
        let core = ServiceCore(version: "2.0.0") { store }
        let server = try SocketServer(listener: UnixSocket.listen(path: path), core: core)
        server.writeTimeout = 0.3
        let thread = Thread { server.run() }
        thread.start()
        self.server = server
        self.thread = thread
    }

    override func tearDown() {
        server?.stop()
        while thread?.isFinished == false { usleep(1000) }
        unlink(path)
    }

    /// A client that sends one request and reads lines until its reply.
    private final class Client {
        let descriptor: Int32
        private var buffer = LineBuffer()
        private var pending: [JSONValue] = []
        private var nextID = 1

        init(path: String) throws {
            descriptor = try UnixSocket.connect(path: path)
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }

        deinit { close(descriptor) }

        /// The next message, or nil when the service closed the connection.
        func next() -> JSONValue? {
            while pending.isEmpty {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(descriptor, &chunk, chunk.count)
                guard count > 0, let lines = buffer.append(chunk[..<count]) else { return nil }
                pending += lines.compactMap(JSONValue.parse)
            }
            return pending.removeFirst()
        }

        func call(_ method: String, _ params: [String: JSONValue] = [:]) -> JSONValue {
            defer { nextID += 1 }
            let request: JSONValue = ["id": .int(nextID), "method": .string(method), "params": .object(params)]
            UnixSocket.writeLine(descriptor, request.line())
            while let message = next() {
                if message["id"] == .int(nextID) { return message }
            }
            return .null
        }
    }

    func testASessionOverTheSocket() throws {
        let client = try Client(path: path)
        XCTAssertEqual(client.call("hello", ["protocol": .int(2)])["result"]?["version"], "2.0.0")
        let status = client.call("attach", ["profile": "dev-vm"])["result"]
        XCTAssertEqual(status?["target"], "192.168.64.7:5900")
        XCTAssertEqual(status?["state"], "connecting")
        XCTAssertEqual(client.call("screenshot")["error"]?["code"], "not_connected")
        XCTAssertEqual(client.call("detach")["result"], .object([:]))
    }

    func testTheSocketIsPrivate() throws {
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testTwoSessionsSeeEachOther() throws {
        let first = try Client(path: path)
        let second = try Client(path: path)
        for client in [first, second] {
            _ = client.call("hello", ["protocol": .int(2)])
            _ = client.call("attach", ["profile": "dev-vm"])
        }
        XCTAssertEqual(first.call("status")["result"]?["sessions"], .int(2))
        let server = try XCTUnwrap(server)
        server.onJobs = { jobs in
            let now = ProcessInfo.processInfo.systemUptime
            for job in jobs { server.post { $0.jobFinished(job.id, .success(.object([:])), now: now) } }
        }
        server.post { $0.connectSucceeded(target: "192.168.64.7:5900", width: 1920, height: 1080) }
        XCTAssertEqual(first.next()?["method"], "state_changed")
        XCTAssertEqual(second.next()?["method"], "state_changed")
        XCTAssertEqual(first.call("key_tap", ["key": "a"])["result"], .object([:]))
        XCTAssertEqual(second.next()?["method"], "control_changed")
        XCTAssertEqual(second.call("key_tap", ["key": "a"])["error"]?["code"], "not_controller")
    }

    func testAReloadIsANewConnectionToTheSameTarget() throws {
        var client: Client? = try Client(path: path)
        _ = client?.call("hello", ["protocol": .int(2)])
        _ = client?.call("attach", ["profile": "dev-vm"])
        _ = client?.call("key_tap", ["key": "a"])
        client = nil
        let reloaded = try Client(path: path)
        _ = reloaded.call("hello", ["protocol": .int(2)])
        let status = reloaded.call("attach", ["profile": "dev-vm"])["result"]
        XCTAssertEqual(status?["sessions"], .int(1))
        XCTAssertEqual(status?["controller"], "none")
    }

    func testAMismatchedProtocolIsAnsweredThenClosed() throws {
        let client = try Client(path: path)
        XCTAssertEqual(client.call("hello", ["protocol": .int(1)])["error"]?["code"], "protocol_mismatch")
        XCTAssertNil(client.next())
    }

    func testRequestsSentTogetherAreAnsweredInOrder() throws {
        let client = try Client(path: path)
        let lines = [
            #"{"id":1,"method":"hello","params":{"protocol":2}}"#,
            #"{"id":2,"method":"attach","params":{"profile":"dev-vm"}}"#,
            #"{"id":3,"method":"status"}"#
        ]
        UnixSocket.writeLine(client.descriptor, lines.joined(separator: "\n"))
        XCTAssertEqual([client.next(), client.next(), client.next()].map { $0?["id"] }, [.int(1), .int(2), .int(3)])
    }

    func testEventsPostedFromAnotherThreadReachTheSessions() throws {
        let client = try Client(path: path)
        _ = client.call("hello", ["protocol": .int(2)])
        _ = client.call("attach", ["profile": "dev-vm"])
        let server = try XCTUnwrap(server)
        DispatchQueue.global().async {
            server.post { $0.connectSucceeded(target: "192.168.64.7:5900", width: 1280, height: 800) }
        }
        let note = client.next()
        XCTAssertEqual(note?["method"], "state_changed")
        XCTAssertEqual(note?["params"]?["state"], "connected")
        XCTAssertEqual(client.call("status")["result"]?["display"]?["width"], .int(1280))
    }

    func testActionsAreHandedOverWithTheService() throws {
        let seen = expectation(description: "actions")
        server?.onActions = { actions, service in
            if actions.map(\.action) == [.connect], service.profile(of: "192.168.64.7:5900")?.name == "dev-vm" {
                seen.fulfill()
            }
        }
        let client = try Client(path: path)
        _ = client.call("hello", ["protocol": .int(2)])
        _ = client.call("attach", ["profile": "dev-vm"])
        wait(for: [seen], timeout: 2)
    }

    func testStoppingTheServerClosesItsClients() throws {
        let client = try Client(path: path)
        _ = client.call("hello", ["protocol": .int(2)])
        server?.stop()
        XCTAssertNil(client.next())
    }

    func testAClientThatStopsReadingIsDroppedAndTheOthersAreServed() throws {
        // It asks for far more than a socket buffer holds and reads none of it.
        let silent = try UnixSocket.connect(path: path)
        defer { close(silent) }
        _ = fcntl(silent, F_SETFL, fcntl(silent, F_GETFL) | O_NONBLOCK)
        let line = Array((#"{"id":1,"method":"nonsense","params":{"filler":""#
            + String(repeating: "x", count: 400) + #""}}"# + "\n").utf8)
        var sent = 0
        let deadline = Date().addingTimeInterval(3)
        while sent < 4000, Date() < deadline {
            let count = line.withUnsafeBytes { write(silent, $0.baseAddress, $0.count) }
            if count > 0 { sent += 1 } else { usleep(2000) }
            if sent > 200, count <= 0 { break }
        }
        XCTAssertGreaterThan(sent, 50, "enough was asked for to fill the buffer")

        let started = Date()
        let other = try Client(path: path)
        XCTAssertEqual(other.call("hello", ["protocol": .int(2)])["result"]?["version"], "2.0.0")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "one client that does not read holds nobody up")
    }

    // MARK: - The write limit itself

    private func pair() throws -> (near: Int32, far: Int32) {
        var ends: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw POSIXError(.EIO) }
        return (ends[0], ends[1])
    }

    func testAPeerThatTakesNothingIsGivenUpOnAfterTheLimitNotTwiceTheLimit() throws {
        let (near, far) = try pair()
        defer { close(near); close(far) }
        UnixSocket.ignoreBrokenPipe(near)
        UnixSocket.limitWrites(near, to: 1)
        // Far more than the socket holds: the first write fills the buffer, then waits on a peer that never reads.
        let started = Date()
        XCTAssertFalse(UnixSocket.writeLine(near, String(repeating: "x", count: 4_000_000)))
        let took = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(took, 0.8, "the limit was waited for")
        XCTAssertLessThan(took, 1.6, "and waited for once")
    }

    func testAPeerThatReadsSlowlyIsNotGivenUpOn() throws {
        let (near, far) = try pair()
        defer { close(near) }
        UnixSocket.ignoreBrokenPipe(near)
        UnixSocket.limitWrites(near, to: 0.5)
        // It takes a little every 20 ms: the whole line needs longer than the limit, no single wait does.
        let reader = Thread {
            var chunk = [UInt8](repeating: 0, count: 65536)
            while read(far, &chunk, chunk.count) > 0 { usleep(20000) }
            close(far)
        }
        reader.start()
        let started = Date()
        XCTAssertTrue(UnixSocket.writeLine(near, String(repeating: "x", count: 400_000)))
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.5, "the line took longer than the limit to pass")
    }
}
