import ClaudeKVMCore
import XCTest

final class ProfileTests: XCTestCase {
    private func field(_ profile: Profile) -> String? {
        if case .invalid(let field, _)? = profile.problem() { return field }
        return nil
    }

    func testDefaults() {
        let profile = Profile(host: "192.168.64.7")
        XCTAssertEqual(profile.port, 5900)
        XCTAssertEqual(profile.maxDimension, 1280)
        XCTAssertEqual(profile.idleTimeout, 60)
        XCTAssertNil(profile.problem())
    }

    func testTheTargetIsTheIdentityOfTheConnection() {
        XCTAssertEqual(Profile(host: "192.168.64.7", username: "emre").target, "emre@192.168.64.7:5900")
        XCTAssertEqual(Profile(host: "studio.local", port: 5901).target, "studio.local:5901")
        XCTAssertEqual(
            Profile(host: "10.0.0.1", username: "a", maxDimension: 800).target,
            Profile(host: "10.0.0.1", username: "a", idleTimeout: 0).target
        )
    }

    func testEachFieldHasItsLimits() {
        XCTAssertEqual(field(Profile(host: "")), "host")
        XCTAssertEqual(field(Profile(host: "my host")), "host")
        XCTAssertEqual(field(Profile(host: "h", port: 0)), "port")
        XCTAssertEqual(field(Profile(host: "h", port: 65536)), "port")
        XCTAssertEqual(field(Profile(host: "h", username: "")), "username")
        XCTAssertEqual(field(Profile(host: "h", maxDimension: 100)), "max_dimension")
        XCTAssertEqual(field(Profile(host: "h", idleTimeout: -1)), "idle_timeout")
        XCTAssertEqual(field(Profile(host: "h", connectTimeout: 0)), "connect_timeout")
        XCTAssertEqual(field(Profile(host: "h", bitsPerSample: 6)), "bits_per_sample")
        XCTAssertEqual(field(Profile(host: "h", controlIdle: 4)), "control_idle")
        XCTAssertEqual(field(Profile(host: "h", controlIdle: 3601)), "control_idle")
        XCTAssertEqual(Profile(host: "h").controlIdle, 30)
        XCTAssertNil(Profile(host: "h", idleTimeout: 0, bitsPerSample: 5).problem())
    }

    func testProfileNames() {
        for name in ["default", "dev-vm", "ci_mac.2", "A", String(repeating: "a", count: 64)] {
            XCTAssertTrue(Profile.isValidName(name), name)
        }
        for name in ["", "dev vm", "dev/vm", "-x", ".hidden", "şirket", "a;b", String(repeating: "a", count: 65)] {
            XCTAssertFalse(Profile.isValidName(name), name)
        }
    }

    func testAFileWrittenByHandMayHoldOnlyTheHost() throws {
        let profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"host":"10.0.0.5"}"#.utf8))
        XCTAssertEqual(profile, Profile(host: "10.0.0.5"))
    }

    func testFieldsAreWrittenInSnakeCase() throws {
        let data = try JSONEncoder().encode(Profile(host: "h", username: "u", maxDimension: 800))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["max_dimension"] as? Int, 800)
        XCTAssertEqual(object["idle_timeout"] as? Int, 60)
        XCTAssertNil(object["password"])
        XCTAssertNil(object["password_file"])
    }

    func testAProfileWithoutAHostDoesNotDecode() {
        XCTAssertThrowsError(try JSONDecoder().decode(Profile.self, from: Data(#"{"port":5900}"#.utf8)))
    }
}
