import ClaudeKVMCore
import XCTest

final class ProfileStoreTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")
    private var url: URL { directory.appendingPathComponent("kvm/profiles.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func write(_ text: String, mode: Int = 0o600) throws -> String {
        let path = directory.appendingPathComponent(UUID().uuidString).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        return path
    }

    func testAMissingFileIsAnEmptyStore() throws {
        XCTAssertEqual(try ProfileStore(url: url).names, [])
    }

    func testProfilesSurviveASaveAndAReload() throws {
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7", username: "emre"), named: "dev-vm")
        try store.add(Profile(host: "10.0.0.12", maxDimension: 800), named: "ci-mac")
        try store.save()
        let reloaded = try ProfileStore(url: url)
        XCTAssertEqual(reloaded.names, ["ci-mac", "dev-vm"])
        XCTAssertEqual(try reloaded.profile(named: "dev-vm").username, "emre")
        XCTAssertEqual(reloaded.profiles, store.profiles)
    }

    func testTheFileIsPrivateAndHoldsNoPassword() throws {
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7"), named: "dev-vm")
        try store.save()
        XCTAssertEqual(try mode(url.path), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent().path), 0o700)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("password"))
    }

    func testAddSetAndRemoveKeepTheirContracts() throws {
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "a"), named: "one")
        XCTAssertThrowsError(try store.add(Profile(host: "b"), named: "one")) {
            XCTAssertEqual($0 as? ProfileError, .alreadyExists("one"))
        }
        XCTAssertThrowsError(try store.set(Profile(host: "b"), named: "two")) {
            XCTAssertEqual($0 as? ProfileError, .notFound("two"))
        }
        try store.set(Profile(host: "b"), named: "one")
        XCTAssertEqual(try store.profile(named: "one").host, "b")
        try store.remove(named: "one")
        XCTAssertThrowsError(try store.remove(named: "one"))
        XCTAssertThrowsError(try store.profile(named: "one"))
    }

    func testAnInvalidProfileIsNotStored() throws {
        var store = try ProfileStore(url: url)
        XCTAssertThrowsError(try store.add(Profile(host: "h", port: 0), named: "bad"))
        XCTAssertThrowsError(try store.add(Profile(host: "h"), named: "bad name")) {
            XCTAssertEqual($0 as? ProfileError, .invalidName("bad name"))
        }
        XCTAssertEqual(store.names, [])
        try store.add(Profile(host: "h"), named: "good")
        XCTAssertThrowsError(try store.set(Profile(host: ""), named: "good"))
        XCTAssertEqual(try store.profile(named: "good").host, "h")
    }

    func testOnlyTheTestModeAcceptsAPasswordFile() throws {
        let profile = Profile(host: "127.0.0.1", passwordFile: "/tmp/secret")
        var service = try ProfileStore(url: url)
        XCTAssertThrowsError(try service.add(profile, named: "t")) {
            XCTAssertEqual($0 as? ProfileError, .passwordFileNotAllowed("t"))
        }
        var testMode = try ProfileStore(url: url, allowsPasswordFile: true)
        try testMode.add(profile, named: "t")
        try testMode.save()
        XCTAssertThrowsError(try ProfileStore(url: url)) {
            XCTAssertEqual($0 as? ProfileError, .passwordFileNotAllowed("t"))
        }
        XCTAssertEqual(try ProfileStore(url: url, allowsPasswordFile: true).names, ["t"])
    }

    func testABrokenOrFutureFileIsRefusedNotOverwritten() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["not json", #"{"version":2,"profiles":{}}"#, #"{"version":1,"profiles":{"x":{"port":1}}}"#] {
            try Data(text.utf8).write(to: url)
            XCTAssertThrowsError(try ProfileStore(url: url), text) { error in
                guard case .unreadable? = error as? ProfileError else { return XCTFail("\(error)") }
            }
        }
    }

    func testAFileEditedIntoAnInvalidStateIsRefused() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"profiles":{"x":{"host":"h","port":99999}}}"#.utf8).write(to: url)
        XCTAssertThrowsError(try ProfileStore(url: url)) {
            XCTAssertEqual($0 as? ProfileError, .invalid(field: "port", reason: "from 1 to 65535"))
        }
    }

    func testTheDefaultPlaceIsUnderApplicationSupport() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(
            ProfileStore.defaultURL(home: home).path,
            "/Users/someone/Library/Application Support/claude-kvm/profiles.json"
        )
    }

    // MARK: - The password directory

    private var passwords: PasswordDirectory {
        PasswordDirectory(directory: PasswordDirectory.beside(profiles: url))
    }

    func testThePasswordDirectoryIsBesideTheProfiles() {
        XCTAssertEqual(passwords.directory.path, directory.appendingPathComponent("kvm/passwords").path)
    }

    func testAStoredPasswordComesBackAndIsPrivate() throws {
        try passwords.set("s3cret pass", for: "dev-vm")
        XCTAssertEqual(try passwords.password(for: "dev-vm", profile: Profile(host: "h")), "s3cret pass")
        XCTAssertTrue(passwords.hasPassword(for: "dev-vm"))
        XCTAssertEqual(try mode(passwords.directory.appendingPathComponent("dev-vm").path), 0o600)
        XCTAssertEqual(try mode(passwords.directory.path), 0o700)
    }

    func testAProfileWithoutAStoredPasswordHasNone() throws {
        XCTAssertNil(try passwords.password(for: "dev-vm", profile: Profile(host: "h")))
        XCTAssertFalse(passwords.hasPassword(for: "dev-vm"))
    }

    func testSettingAgainReplacesAndLeavesNothingBehind() throws {
        try passwords.set("first", for: "dev-vm")
        try passwords.set("second", for: "dev-vm")
        XCTAssertEqual(try passwords.password(for: "dev-vm", profile: Profile(host: "h")), "second")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: passwords.directory.path), ["dev-vm"])
    }

    func testRemovingForgetsThePassword() throws {
        try passwords.set("secret", for: "dev-vm")
        try passwords.remove(for: "dev-vm")
        XCTAssertFalse(passwords.hasPassword(for: "dev-vm"))
        try passwords.remove(for: "dev-vm")
    }

    func testAPasswordIsOneLineAndNotEmpty() {
        XCTAssertThrowsError(try passwords.set("", for: "dev-vm"))
        XCTAssertThrowsError(try passwords.set("two\nlines", for: "dev-vm"))
    }

    func testANameCannotLeaveTheDirectory() {
        for name in ["../escape", "a/b", ".hidden", ""] {
            XCTAssertThrowsError(try passwords.set("secret", for: name), name) {
                XCTAssertEqual($0 as? ProfileError, .invalidName(name))
            }
            XCTAssertFalse(passwords.hasPassword(for: name))
        }
    }

    func testAStoredPasswordOthersCanReadIsRefused() throws {
        try passwords.set("secret", for: "dev-vm")
        let path = passwords.directory.appendingPathComponent("dev-vm").path
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertThrowsError(try passwords.password(for: "dev-vm", profile: Profile(host: "h")))
    }

    func testAPasswordFileOfTheProfileCountsOnlyInTheTestMode() throws {
        let path = try write("from-file\n")
        let profile = Profile(host: "127.0.0.1", passwordFile: path)
        try passwords.set("from-directory", for: "t")
        XCTAssertEqual(try passwords.password(for: "t", profile: profile), "from-directory")
        let testMode = PasswordDirectory(directory: passwords.directory, allowsPasswordFile: true)
        XCTAssertEqual(try testMode.password(for: "t", profile: profile), "from-file")
    }

    func testThePasswordFileGivesItsFirstLine() throws {
        let path = try write("s3cret\nignored\n")
        let profile = Profile(host: "127.0.0.1", passwordFile: path)
        XCTAssertEqual(try FilePasswordSource().password(for: "t", profile: profile), "s3cret")
    }

    func testAProfileWithoutAPasswordFileHasNoPassword() throws {
        XCTAssertNil(try FilePasswordSource().password(for: "t", profile: Profile(host: "127.0.0.1")))
    }

    func testAPasswordFileOthersCanReadIsRefused() throws {
        let path = try write("s3cret\n", mode: 0o644)
        let profile = Profile(host: "127.0.0.1", passwordFile: path)
        XCTAssertThrowsError(try FilePasswordSource().password(for: "t", profile: profile)) { error in
            guard case .unreadable(_, let reason)? = error as? ProfileError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("600"))
        }
    }

    func testAnEmptyOrMissingPasswordFileIsAnError() throws {
        let empty = Profile(host: "127.0.0.1", passwordFile: try write(""))
        XCTAssertThrowsError(try FilePasswordSource().password(for: "t", profile: empty)) {
            XCTAssertEqual($0 as? ProfileError, .noPassword("t"))
        }
        let missing = Profile(host: "127.0.0.1", passwordFile: directory.appendingPathComponent("nope").path)
        XCTAssertThrowsError(try FilePasswordSource().password(for: "t", profile: missing))
    }
}
