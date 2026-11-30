import ClaudeKVMCore
import XCTest

final class ProfileSelectionTests: XCTestCase {
    func testTheVariableNamesTheProfile() {
        XCTAssertEqual(ProfileSelection.name(in: ["CLAUDE_KVM_PROFILE": "dev-vm"]), "dev-vm")
    }

    func testWithoutItTheProfileIsDefault() {
        XCTAssertEqual(ProfileSelection.name(in: [:]), "default")
        XCTAssertEqual(ProfileSelection.name(in: ["CLAUDE_KVM_PROFILE": ""]), "default")
    }

    func testAMissingProfileNamesTheCommandThatCreatesIt() {
        let message = ProfileSelection.missingProfileMessage(name: "dev-vm", environment: [:])
        XCTAssertTrue(message.contains("claude-kvm-daemon profile add dev-vm --host <host>"))
        XCTAssertFalse(message.contains("VNC_"))
    }

    func testLegacyVariablesBecomeTheExactCommand() {
        let environment = [
            "VNC_HOST": "192.168.64.7", "VNC_PORT": "5901", "VNC_USERNAME": "emre", "VNC_PASSWORD": "hunter2"
        ]
        let message = ProfileSelection.missingProfileMessage(name: "default", environment: environment)
        XCTAssertTrue(
            message.contains("claude-kvm-daemon profile add default --host 192.168.64.7 --port 5901 --username emre")
        )
        XCTAssertTrue(message.contains("no longer reads"))
        XCTAssertTrue(message.contains("Then remove the VNC_* variables."))
    }

    func testThePasswordNeverAppearsInTheMessage() {
        let environment = ["VNC_HOST": "h", "VNC_PASSWORD": "hunter2"]
        let message = ProfileSelection.missingProfileMessage(name: "default", environment: environment)
        XCTAssertFalse(message.contains("hunter2"))
    }

    func testTheDefaultPortIsLeftOut() {
        let message = ProfileSelection.missingProfileMessage(
            name: "default", environment: ["VNC_HOST": "h", "VNC_PORT": "5900"]
        )
        XCTAssertFalse(message.contains("--port"))
    }

    func testANamedProfileAlsoAsksForTheVariable() {
        let message = ProfileSelection.missingProfileMessage(name: "dev-vm", environment: ["VNC_HOST": "h"])
        XCTAssertTrue(message.contains("set CLAUDE_KVM_PROFILE=dev-vm"))
    }

    func testValuesThatAShellWouldSplitAreQuoted() {
        let environment = ["VNC_HOST": "h", "VNC_USERNAME": "Rıza Emre; rm -rf '/'"]
        let message = ProfileSelection.missingProfileMessage(name: "default", environment: environment)
        XCTAssertTrue(message.contains(#"--username 'Rıza Emre; rm -rf '\''/'\'''"#))
    }

    func testOnlyAPasswordStillCountsAsLegacy() {
        let message = ProfileSelection.missingProfileMessage(name: "default", environment: ["VNC_PASSWORD": "x"])
        XCTAssertTrue(message.contains("--host <host>"))
        XCTAssertTrue(message.contains("no longer reads"))
    }
}
