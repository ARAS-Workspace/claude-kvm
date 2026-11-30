import ClaudeKVMCore
import XCTest

final class VNCTypesTests: XCTestCase {
    func testOnlyConnectedCountsAsConnected() {
        XCTAssertTrue(VNCConnectionState.connected(width: 1, height: 1).isConnected)
        XCTAssertFalse(VNCConnectionState.connecting.isConnected)
        XCTAssertFalse(VNCConnectionState.disconnected.isConnected)
        XCTAssertFalse(VNCConnectionState.error("x").isConnected)
    }

    func testStateDescribesItself() {
        XCTAssertEqual(VNCConnectionState.connected(width: 1869, height: 1168).description, "connected (1869×1168)")
        XCTAssertEqual(VNCConnectionState.error("refused").description, "error: refused")
    }

    func testErrorsCarryTheirReason() {
        XCTAssertEqual(
            VNCError.sendFailed("No framebuffer").errorDescription,
            "Failed to send VNC event: No framebuffer"
        )
        XCTAssertEqual(VNCError.connectionFailed("auth").errorDescription, "VNC connection failed: auth")
    }

    func testConfigurationDefaults() {
        let configuration = VNCConfiguration(host: "10.0.0.1", port: 5901)
        XCTAssertEqual(configuration.host, "10.0.0.1")
        XCTAssertEqual(configuration.port, 5901)
        XCTAssertNil(configuration.password)
        XCTAssertTrue(configuration.autoReconnect)
        XCTAssertEqual(configuration.maxReconnectAttempts, 10)
    }

    func testTimingDefaultsAreDeterministic() {
        let timing = InputTiming()
        XCTAssertEqual(timing.clickHoldUs, 50_000)
        XCTAssertEqual(timing.cursorCropRadius, 150)
    }
}
