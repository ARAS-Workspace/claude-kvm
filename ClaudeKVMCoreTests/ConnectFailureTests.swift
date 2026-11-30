import ClaudeKVMCore
import XCTest

final class ConnectFailureTests: XCTestCase {
    func testNoRouteToALocalTargetIsTheLocalNetworkPermission() {
        XCTAssertEqual(ConnectFailure.classify(errno: EHOSTUNREACH, host: "192.168.64.7"), .localNetworkDenied)
        XCTAssertEqual(ConnectFailure.classify(errno: ENETUNREACH, host: "10.0.0.12"), .localNetworkDenied)
        XCTAssertEqual(ConnectFailure.classify(errno: EHOSTUNREACH, host: "studio.local"), .localNetworkDenied)
    }

    func testNoRouteToAPublicTargetIsPlainlyUnreachable() {
        XCTAssertEqual(ConnectFailure.classify(errno: EHOSTUNREACH, host: "203.0.113.9"), .unreachable)
        XCTAssertEqual(ConnectFailure.classify(errno: EHOSTUNREACH, host: "vnc.example.com"), .unreachable)
    }

    func testRefusedAndTimedOut() {
        XCTAssertEqual(ConnectFailure.classify(errno: ECONNREFUSED, host: "192.168.64.7"), .unreachable)
        XCTAssertEqual(ConnectFailure.classify(errno: ETIMEDOUT, host: "192.168.64.7"), .timeout)
    }

    func testAnythingElseKeepsItsReason() {
        guard case .other(let reason) = ConnectFailure.classify(errno: EPIPE, host: "x") else {
            return XCTFail("expected .other")
        }
        XCTAssertFalse(reason.isEmpty)
    }

    func testLocalNetworkRanges() {
        for host in ["10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.10.10", "Mac-mini.local"] {
            XCTAssertTrue(ConnectFailure.isLocalNetworkHost(host), host)
        }
        for host in ["172.15.0.1", "172.32.0.1", "192.169.0.1", "8.8.8.8", "localhost", "10.0.0", "10.0.0.256", ""] {
            XCTAssertFalse(ConnectFailure.isLocalNetworkHost(host), host)
        }
    }

    func testOnlyARefusedPasswordIsNotRetried() {
        XCTAssertFalse(ConnectFailure.authentication.isRetryable)
        for failure in [ConnectFailure.localNetworkDenied, .unreachable, .timeout, .lost, .other("x")] {
            XCTAssertTrue(failure.isRetryable)
        }
    }

    func testCodesAreTheOnesOfTheProtocol() {
        XCTAssertEqual(ConnectFailure.authentication.code, "auth_failed")
        XCTAssertEqual(ConnectFailure.localNetworkDenied.code, "local_network_denied")
        XCTAssertEqual(ConnectFailure.unreachable.code, "unreachable")
        XCTAssertEqual(ConnectFailure.timeout.code, "timeout")
    }
}
