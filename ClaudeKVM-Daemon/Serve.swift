import ArgumentParser
import ClaudeKVMCore
import Foundation

/// `claude-kvm-daemon serve`: the service sessions attach to.
struct Serve: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Run the service that sessions attach to (protocol v2).",
        discussion: """
            Listens on a Unix socket only its owner can open and speaks protocol v2:
            one JSON object per line; hello, then attach with a profile name.

            With --profiles the service runs in the foreground test mode: it reads
            that file instead of the user's profiles, and its profiles may name a
            password_file, or keep its password in a file beside it. Without it
            the profiles are the user's, and their passwords are in the login
            keychain, where profile add stored them.

            The service connects to a profile's target when a session attaches,
            reconnects for as long as one is attached, and closes the connection
            when none has been for the profile's idle time. Coordinates, sizes and
            text boxes are in the target's own pixels.

            Started by launchd (--launchd; see the service subcommand) it takes
            its socket from launchd and exits when nothing has needed it for a
            while; launchd starts it again for the next session.
            """
    )

    @Option(name: .long, help: "Socket to listen on. Default: daemon.sock beside the user's profiles.")
    var socket: String?

    @Option(name: .long, help: "Profiles file of the foreground test mode.")
    var profiles: String?

    @Flag(name: .long, help: "Log what the service does to stderr.")
    var log = false

    @Flag(name: .long, help: "Also log every VNC handshake and state change. Implies --log.")
    var trace = false

    @Flag(name: .long, help: "Take the socket from launchd, which started this service, and exit when idle.")
    var launchd = false

    @Option(
        name: .long,
        help: "Exit after this many seconds without a session or a target. Default: never; 10 with --launchd."
    )
    var idleExit: Double?

    func validate() throws {
        if launchd, socket != nil || profiles != nil {
            throw ValidationError("--launchd takes its socket from launchd and reads the user's profiles.")
        }
        if let idleExit, idleExit < 0 { throw ValidationError("--idle-exit must not be negative.") }
    }

    /// The stamp of a log line: the time of day in a terminal, where the day
    /// is today; the date as well in the installed service's log, which is
    /// read days later.
    private static func clock(dated: Bool) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = dated ? "yyyy-MM-dd HH:mm:ss.SSS" : "HH:mm:ss.SSS"
        return formatter
    }

    func run() throws {
        let socketPath = socket ?? ProfileStore.defaultDirectory().appendingPathComponent("daemon.sock").path
        let profilesURL = profiles.map { URL(fileURLWithPath: $0) } ?? ProfileStore.defaultURL()
        let testMode = profiles != nil
        let (logging, tracing) = (log || trace, trace)
        // Started by launchd, standard error is the service's log file.
        if launchd { ServiceLog.trim(at: ServiceAgent().logURL) }
        let logUpkeep = launchd ? ServiceLog.keepTrimmed(at: ServiceAgent().logURL) : nil
        defer { logUpkeep?.cancel() }
        let clock = Self.clock(dated: launchd)
        let log: (String) -> Void = { message in
            guard logging else { return }
            FileHandle.standardError.write(Data("[serve \(clock.string(from: Date()))] \(message)\n".utf8))
        }

        // Fail now, not on the first attach, when the profiles cannot be read.
        _ = try ProfileStore(url: profilesURL, allowsPasswordFile: testMode)
        let listener: Int32
        do { listener = try self.listener(at: socketPath) } catch let failure as CommandFailure {
            FileHandle.standardError.write(Data("Error: \(failure)\n".utf8))
            throw ExitCode.failure
        }

        let core = ServiceCore(version: Root.version) {
            try ProfileStore(url: profilesURL, allowsPasswordFile: testMode)
        }
        let server = try SocketServer(listener: listener, core: core, log: log)
        server.idleExit = (idleExit ?? (launchd ? ServiceAgent.idleExit : nil)).map { IdleExit(after: $0) }
        let passwords: any PasswordSource = testMode
            ? PasswordDirectory(directory: PasswordDirectory.beside(profiles: profilesURL), allowsPasswordFile: true)
            : KeychainPasswords()
        let runner = ConnectionRunner(server: server, passwords: passwords, verbose: tracing, log: log)
        server.onActions = { actions, service in runner.run(actions, service: service) }
        server.onJobs = { jobs in runner.execute(jobs) }
        server.onControl = { takeovers, cancels in runner.control(takeovers: takeovers, cancels: cancels) }

        let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { server.stop() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }

        let mode = launchd ? " (started by launchd)" : testMode ? " (test mode, profiles: \(profilesURL.path))" : ""
        log("listening on \(socketPath)\(mode)")
        server.run()
        runner.shutDown()
        // launchd keeps its socket for the next session; ours goes with us.
        if !launchd { unlink(socketPath) }
        log(server.exitedIdle ? "stopped: nothing has needed the service" : "stopped")
    }

    /// The socket to serve on: launchd's, or one made at `path`.
    private func listener(at path: String) throws -> Int32 {
        if launchd {
            guard let descriptor = try UnixSocket.activated(name: ServiceAgent.socketName).first else {
                throw CommandFailure("launchd holds no socket for this service.")
            }
            return descriptor
        }
        let agent = ServiceAgent()
        if path == agent.socketURL.path, FileManager.default.fileExists(atPath: agent.plistURL.path) {
            throw CommandFailure("""
                The service is installed and launchd holds \(path). \
                It starts on its own; remove it with 'service uninstall', or name another --socket.
                """)
        }
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        return try UnixSocket.listen(path: path)
    }
}
