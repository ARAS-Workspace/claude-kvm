@testable import ClaudeKVMCore
import XCTest

final class ServiceAgentTests: XCTestCase {
    private let agent = ServiceAgent(home: URL(fileURLWithPath: "/Users/someone"))

    func testEverythingLivesUnderTheUsersLibrary() {
        XCTAssertEqual(agent.plistURL.path, "/Users/someone/Library/LaunchAgents/com.claude-kvm.daemon.plist")
        XCTAssertEqual(
            agent.programURL.path, "/Users/someone/Library/Application Support/claude-kvm/bin/claude-kvm-daemon"
        )
        XCTAssertEqual(agent.socketURL.path, "/Users/someone/Library/Application Support/claude-kvm/daemon.sock")
        XCTAssertEqual(agent.logURL.path, "/Users/someone/Library/Logs/claude-kvm/daemon.log")
    }

    func testThePlistStartsTheServiceOnItsSocket() throws {
        let read = try PropertyListSerialization.propertyList(from: agent.plist(), format: nil)
        let plist = try XCTUnwrap(read as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "com.claude-kvm.daemon")
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String], [agent.programURL.path, "serve", "--launchd", "--log"]
        )
        let sockets = try XCTUnwrap(plist["Sockets"] as? [String: [String: Any]])
        let listener = try XCTUnwrap(sockets[ServiceAgent.socketName])
        XCTAssertEqual(listener["SockPathName"] as? String, agent.socketURL.path)
        XCTAssertEqual(listener["SockPathMode"] as? Int, 0o600, "the socket is its owner's alone")
        XCTAssertEqual(plist["StandardErrorPath"] as? String, agent.logURL.path)
    }

    func testTheServiceIsNotKeptAliveAndCarriesNoSecrets() throws {
        let text = try XCTUnwrap(String(bytes: agent.plist(), encoding: .utf8))
        XCTAssertFalse(text.contains("KeepAlive"))
        XCTAssertFalse(text.contains("RunAtLoad"))
        XCTAssertFalse(text.lowercased().contains("password"))
        XCTAssertFalse(text.contains("EnvironmentVariables"))
    }

    func testTheProcessIDIsReadFromWhatLaunchdSays() {
        let running = "gui/502/com.claude-kvm.daemon = {\n\tstate = running\n\truns = 1\n\tpid = 1408\n}"
        XCTAssertEqual(ServiceAgent.processID(inLaunchdDescription: running), 1408)
        let idle = "gui/502/com.claude-kvm.daemon = {\n\tstate = not running\n\truns = 3\n}"
        XCTAssertNil(ServiceAgent.processID(inLaunchdDescription: idle))
    }
}
