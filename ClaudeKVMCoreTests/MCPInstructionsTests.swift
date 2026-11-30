import ClaudeKVMCore
import XCTest

final class MCPInstructionsTests: XCTestCase {
    private let text = MCPInstructions.text

    func testItCoversWhatTheToolsCannotSayOfThemselves() {
        for phrase in [
            "Coordinates are in the pixels of that screenshot", "detect_elements", "stops at the first action",
            "do not call reconnect in a loop", "can only be put right by the user",
            "take_control only when the user wants", "paste types the text", "Leave lock screens"
        ] {
            XCTAssertTrue(text.contains(phrase), "missing: \(phrase)")
        }
    }

    func testItNamesOnlyToolsAndActionsThatExist() {
        let known: Set = [
            "vnc_command", "action_queue", "status", "reconnect", "take_control", "configure",
            "detect_elements", "paste", "screenshot"
        ]
        let words = text.split { !($0.isLetter || $0 == "_") }.map(String.init)
        for word in words where word.contains("_") {
            XCTAssertTrue(known.contains(word), "'\(word)' is not a tool or an action")
        }
    }

    func testItIsShortAndCarriesNothingOfAnInstallation() {
        XCTAssertLessThan(text.count, 2500, "it is read at the start of every session")
        for foreign in ["192.168", "dev-vm", "/Users/", "Library/"] {
            XCTAssertFalse(text.contains(foreign))
        }
    }

    func testInitializeCarriesIt() throws {
        var session = MCPSession(version: "2.0.0", environment: ["CLAUDE_KVM_PROFILE": "p"])
        let effects = session.client(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        guard case .toClient(let line)? = effects.first else { return XCTFail("no answer") }
        let result = try XCTUnwrap(JSONValue.parse(line))["result"]
        XCTAssertEqual(result?["instructions"]?.stringValue, MCPInstructions.text)
        XCTAssertEqual(result?["serverInfo"]?["name"], "claude-kvm")
    }
}
