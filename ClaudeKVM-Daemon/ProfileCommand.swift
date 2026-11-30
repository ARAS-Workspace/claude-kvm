import ArgumentParser
import ClaudeKVMCore
import Foundation

/// `claude-kvm-daemon profile`: the named targets sessions attach to.
struct ProfileCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "profile",
        abstract: "Create, change, list, test and remove profiles.",
        discussion: """
            A profile names a target: host, port, username and how to treat it.
            Its password is asked for at the terminal, or read from standard input
            with --password-stdin, and kept in your login keychain. It is
            never given on the command line, and never printed.
            """,
        subcommands: [Add.self, Set.self, List.self, Show.self, Remove.self, Test.self]
    )
}

/// Where the profiles and their passwords are.
struct ProfileLocation: ParsableArguments {
    @Option(name: .long, help: "Profiles file to use instead of the user's (the test mode).")
    var profiles: String?

    private var url: URL { profiles.map { URL(fileURLWithPath: $0) } ?? ProfileStore.defaultURL() }

    func store() throws -> ProfileStore {
        try ProfileStore(url: url, allowsPasswordFile: profiles != nil)
    }

    /// The user's profiles keep their passwords in the keychain; the test
    /// mode keeps them in files beside the profiles file it was given.
    var passwords: any PasswordStore {
        guard profiles != nil else { return KeychainPasswords() }
        return PasswordDirectory(directory: PasswordDirectory.beside(profiles: url), allowsPasswordFile: true)
    }
}

/// The fields of a profile, as options. All optional: `add` fills in the
/// defaults, `set` changes only what is given.
struct ProfileFields: ParsableArguments {
    @Option(name: .long, help: "Hostname or address of the VNC server.")
    var host: String?

    @Option(name: .long, help: "Port of the VNC server. Default: 5900.")
    var port: Int?

    @Option(name: .long, help: "Username, where the server asks for one (macOS does).")
    var username: String?

    @Option(name: .long, help: "Longest side of a screenshot, in pixels. Default: 1280.")
    var maxDimension: Int?

    @Option(name: .long, help: "Seconds the connection stays open after its last session. Default: 60.")
    var idleTimeout: Int?

    @Option(name: .long, help: "Seconds one connection attempt may take. Default: 10.")
    var connectTimeout: Int?

    @Option(name: .long, help: "Seconds a session keeps control without sending input. Default: 30.")
    var controlIdle: Int?

    func apply(to profile: inout Profile) {
        if let host { profile.host = host }
        if let port { profile.port = port }
        if let username { profile.username = username.isEmpty ? nil : username }
        if let maxDimension { profile.maxDimension = maxDimension }
        if let idleTimeout { profile.idleTimeout = idleTimeout }
        if let connectTimeout { profile.connectTimeout = connectTimeout }
        if let controlIdle { profile.controlIdle = controlIdle }
    }
}

/// A failure that is reported as it is. A ValidationError would be followed by
/// the usage of the whole program, which says nothing about a wrong password.
struct CommandFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// How a password reaches the command: typed without echo, or on standard input.
enum PasswordPrompt {
    static func read(for name: String, fromStandardInput: Bool) throws -> String {
        if fromStandardInput {
            guard let line = readLine(strippingNewline: true), !line.isEmpty else {
                throw CommandFailure("--password-stdin was given, but standard input held no password.")
            }
            return line
        }
        guard isatty(STDIN_FILENO) == 1 else {
            throw CommandFailure("There is no terminal to ask for the password at. Pass it with --password-stdin.")
        }
        var buffer = [CChar](repeating: 0, count: 1024)
        guard readpassphrase("Password for '\(name)': ", &buffer, buffer.count, RPP_ECHO_OFF) != nil else {
            throw CommandFailure("The password could not be read.")
        }
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let password = String(cString: buffer)
        guard !password.isEmpty else { throw CommandFailure("The password is empty. Use --no-password for none.") }
        return password
    }
}

extension ProfileCommand {
    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a profile and store its password.",
            discussion: """
                Asks for the password without echo and stores it in your login
                keychain. With --no-password none is asked for; with
                --password-stdin it is read from standard input.

                  claude-kvm-daemon profile add office-mac --host 192.168.1.20 --username me
                """
        )

        @Argument(help: "Name of the profile.")
        var name: String

        @OptionGroup var fields: ProfileFields
        @OptionGroup var location: ProfileLocation

        @Flag(name: .long, help: "Read the password from standard input instead of asking for it.")
        var passwordStdin = false

        @Flag(name: .long, help: "The server asks for no password.")
        var noPassword = false

        func run() throws {
            guard let host = fields.host else { throw CommandFailure("--host is required.") }
            var store = try location.store()
            var profile = Profile(host: host)
            fields.apply(to: &profile)
            try store.add(profile, named: name)
            // The password is asked for only once the profile is known to be valid.
            let password = noPassword ? nil : try PasswordPrompt.read(for: name, fromStandardInput: passwordStdin)
            try store.save()
            if let password {
                try location.passwords.set(password, for: name)
            } else {
                try location.passwords.remove(for: name)
            }
            print("Profile '\(name)' created: \(profile.target)")
            print("Check it with: claude-kvm-daemon profile test \(name)")
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change a profile, or its password.",
            discussion: """
                Changes the fields given and leaves the rest. A running service
                takes the change the next time a session connects: the idle time
                and the control time at once, the rest with the next connection
                to the target.

                  claude-kvm-daemon profile set office-mac --password
                  claude-kvm-daemon profile set office-mac --max-dimension 1600
                """
        )

        @Argument(help: "Name of the profile.")
        var name: String

        @OptionGroup var fields: ProfileFields
        @OptionGroup var location: ProfileLocation

        @Flag(name: .long, help: "Ask for a new password.")
        var password = false

        @Flag(name: .long, help: "Read a new password from standard input.")
        var passwordStdin = false

        @Flag(name: .long, help: "Forget the password: the server asks for none.")
        var noPassword = false

        func run() throws {
            var store = try location.store()
            var profile = try store.profile(named: name)
            let before = profile
            fields.apply(to: &profile)
            try store.set(profile, named: name)
            let changesPassword = password || passwordStdin
            guard profile != before || changesPassword || noPassword else {
                throw CommandFailure("Nothing to change: give a field, --password or --no-password.")
            }
            let newPassword = changesPassword
                ? try PasswordPrompt.read(for: name, fromStandardInput: passwordStdin) : nil
            try store.save()
            if let newPassword { try location.passwords.set(newPassword, for: name) }
            if noPassword { try location.passwords.remove(for: name) }
            print("Profile '\(name)' updated: \(profile.target)")
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the profiles.")

        @OptionGroup var location: ProfileLocation

        func run() throws {
            let store = try location.store()
            guard !store.names.isEmpty else {
                print("No profiles. Create one with: claude-kvm-daemon profile add <name> --host <host>")
                return
            }
            let width = store.names.map(\.count).max() ?? 0
            for name in store.names {
                let target = (try? store.profile(named: name).target) ?? ""
                print(name.padding(toLength: width + 2, withPad: " ", startingAt: 0) + target)
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show a profile. The password is never shown.")

        @Argument(help: "Name of the profile.")
        var name: String

        @OptionGroup var location: ProfileLocation

        func run() throws {
            let profile = try location.store().profile(named: name)
            let stored = profile.passwordFile != nil || location.passwords.hasPassword(for: name)
            let rows: [(String, String)] = [
                ("name", name), ("host", profile.host), ("port", String(profile.port)),
                ("username", profile.username ?? "-"), ("password", stored ? "stored" : "none"),
                ("max_dimension", String(profile.maxDimension)), ("idle_timeout", "\(profile.idleTimeout) s"),
                ("connect_timeout", "\(profile.connectTimeout) s"), ("control_idle", "\(profile.controlIdle) s")
            ]
            for (label, value) in rows {
                print(label.padding(toLength: 17, withPad: " ", startingAt: 0) + value)
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a profile and its password.")

        @Argument(help: "Name of the profile.")
        var name: String

        @OptionGroup var location: ProfileLocation

        func run() throws {
            var store = try location.store()
            try store.remove(named: name)
            try store.save()
            try location.passwords.remove(for: name)
            print("Profile '\(name)' removed.")
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Connect to a profile's target once and say what happened.",
            discussion: """
                Reports the size of the display, or why the target could not be
                reached. It connects from this terminal, so it uses the terminal's
                own Local Network permission, not the service's.
                """
        )

        @Argument(help: "Name of the profile.")
        var name: String

        @OptionGroup var location: ProfileLocation

        func run() async throws {
            let profile = try location.store().profile(named: name)
            let outcome = await TargetConnection.open(
                name: name, profile: profile, passwords: location.passwords, verbose: false
            )
            switch outcome {
            case .success(let bridge):
                print("Connected to \(profile.target): \(bridge.framebufferWidth)×\(bridge.framebufferHeight)")
                bridge.disconnect()
            case .failure(let failure):
                FileHandle.standardError.write(Data((Self.explain(failure, name: name, profile: profile) + "\n").utf8))
                throw ExitCode.failure
            }
        }

        static func explain(_ failure: ConnectFailure, name: String, profile: Profile) -> String {
            switch failure {
            case .authentication:
                """
                \(profile.target) refused the password. Set it again with:
                  claude-kvm-daemon profile set \(name) --password
                """
            case .localNetworkDenied:
                """
                \(profile.target) could not be reached, and it is on your local network. Most likely this \
                program is not allowed to use it: open System Settings → Privacy & Security → Local Network \
                and allow it, then try again.
                """
            case .unreachable:
                "\(profile.target) could not be reached. Is the machine on, and is screen sharing enabled on it?"
            case .timeout:
                "\(profile.target) did not answer within \(profile.connectTimeout) s."
            case .lost, .other:
                "\(profile.target): the connection failed (\(failure))."
            }
        }
    }
}
