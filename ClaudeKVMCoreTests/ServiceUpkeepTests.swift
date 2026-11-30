import ClaudeKVMCore
import XCTest

/// What the service keeps in order as sessions come and go: the work of a
/// session that left, and the profile of a target that is already open.
final class ServiceUpkeepTests: XCTestCase {
    private final class Profiles {
        var store: ProfileStore

        init(_ store: ProfileStore) {
            self.store = store
        }
    }

    private let target = "192.168.64.7:5900"
    private var profiles: Profiles?
    private var core = ServiceCore(version: "0") { throw ProfileError.notFound("") }

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7"), named: "dev-vm")
        let profiles = Profiles(store)
        self.profiles = profiles
        core = ServiceCore(version: "2.0.0") { profiles.store }
    }

    private func send(
        _ session: ServiceCore.Session, _ method: String, _ params: [String: JSONValue] = [:], now: TimeInterval = 0
    ) -> ServiceCore.Output {
        let line = JSONValue.object(["id": .int(1), "method": .string(method), "params": .object(params)]).line()
        return core.handle(line: line, from: session, now: now)
    }

    private func result(_ output: ServiceCore.Output, to session: ServiceCore.Session) -> JSONValue? {
        output.lines.filter { $0.session == session }.compactMap { JSONValue.parse($0.text) }.first
    }

    private func connectedSession() -> ServiceCore.Session {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        _ = core.connectSucceeded(target: target, width: 1920, height: 1080)
        return session
    }

    func testInputOfASessionThatLeftIsStopped() {
        let session = connectedSession()
        let queue = send(session, "key_type", ["text": "a long text"]).jobs[0]
        XCTAssertEqual(core.sessionClosed(session, now: 1).cancels, [queue.id])
    }

    func testDetachStopsItToo() {
        let session = connectedSession()
        let queue = send(session, "key_type", ["text": "a long text"]).jobs[0]
        XCTAssertEqual(send(session, "detach", now: 1).cancels, [queue.id])
    }

    func testALookOfASessionThatLeftIsLeftToFinish() {
        let session = connectedSession()
        _ = send(session, "screenshot")
        XCTAssertEqual(core.sessionClosed(session, now: 1).cancels, [])
    }

    func testTheInputOfOthersIsNotTouched() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "key_type", ["text": "mine"])
        XCTAssertEqual(core.sessionClosed(second, now: 1).cancels, [])
    }

    func testAnEditedProfileAppliesFromTheNextAttach() throws {
        let first = connectedSession()
        XCTAssertEqual(result(send(first, "status"), to: first)?["result"]?["control_idle"], .int(30))

        var edited = try XCTUnwrap(profiles).store
        try edited.set(Profile(host: "192.168.64.7", idleTimeout: 5, controlIdle: 120), named: "dev-vm")
        profiles?.store = edited
        XCTAssertEqual(
            result(send(first, "status"), to: first)?["result"]?["control_idle"], .int(30),
            "nothing changes until a session attaches"
        )

        let second = connectedSession()
        XCTAssertEqual(result(send(second, "status"), to: second)?["result"]?["control_idle"], .int(120))
        let gesture = send(first, "key_tap", ["key": "a"], now: 0).jobs[0]
        _ = core.jobFinished(gesture.id, .success(.object([:])), now: 1)
        let denied = result(send(second, "key_tap", ["key": "a"], now: 100), to: second)?["error"]
        XCTAssertEqual(denied?["code"], "not_controller", "the first session keeps control for the new 120 s")

        _ = core.sessionClosed(first, now: 101)
        let closing = core.sessionClosed(second, now: 102)
        XCTAssertEqual(closing.actions, [.init(target: target, action: .scheduleIdleClose(after: 5))])
    }
}
