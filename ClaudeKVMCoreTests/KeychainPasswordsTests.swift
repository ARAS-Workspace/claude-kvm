import ClaudeKVMCore
import XCTest

/// Against the real login keychain, under a service name of its own that the
/// test removes again. Skipped where there is no keychain to use.
final class KeychainPasswordsTests: XCTestCase {
    private let passwords = KeychainPasswords(service: "claude-kvm-tests-\(UUID().uuidString)")
    private let profile = Profile(host: "h")

    override func setUpWithError() throws {
        do {
            try passwords.set("probe", for: "probe")
            try passwords.remove(for: "probe")
        } catch {
            throw XCTSkip("no usable keychain here: \(error)")
        }
    }

    override func tearDown() {
        for name in ["dev-vm", "other"] { try? passwords.remove(for: name) }
    }

    func testAStoredPasswordIsReadBack() throws {
        XCTAssertFalse(passwords.hasPassword(for: "dev-vm"))
        XCTAssertNil(try passwords.password(for: "dev-vm", profile: profile))
        try passwords.set("s3cret pass", for: "dev-vm")
        XCTAssertTrue(passwords.hasPassword(for: "dev-vm"))
        XCTAssertEqual(try passwords.password(for: "dev-vm", profile: profile), "s3cret pass")
    }

    func testSetReplacesAndRemoveForgets() throws {
        try passwords.set("first", for: "dev-vm")
        try passwords.set("second", for: "dev-vm")
        XCTAssertEqual(try passwords.password(for: "dev-vm", profile: profile), "second")
        try passwords.remove(for: "dev-vm")
        XCTAssertFalse(passwords.hasPassword(for: "dev-vm"))
        XCTAssertNoThrow(try passwords.remove(for: "dev-vm"), "nothing to forget is not an error")
    }

    func testProfilesDoNotShareAPassword() throws {
        try passwords.set("one", for: "dev-vm")
        XCTAssertNil(try passwords.password(for: "other", profile: profile))
        XCTAssertFalse(KeychainPasswords(service: passwords.service + "-x").hasPassword(for: "dev-vm"))
    }

    func testWhatCannotBeAPasswordOrANameIsRefused() {
        XCTAssertThrowsError(try passwords.set("", for: "dev-vm"))
        XCTAssertThrowsError(try passwords.set("two\nlines", for: "dev-vm"))
        XCTAssertThrowsError(try passwords.set("x", for: "bad name"))
        XCTAssertFalse(passwords.hasPassword(for: "dev-vm"))
    }

    func testARefusalSaysWhatToDo() {
        let locked = ProfileError.keychain(profile: "dev-vm", reason: "the keychain is locked")
        XCTAssertEqual(
            locked.description, "The password of profile 'dev-vm' could not be used: the keychain is locked."
        )
    }
}
