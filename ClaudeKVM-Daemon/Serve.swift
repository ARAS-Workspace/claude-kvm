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
            password_file. Without it the profiles are the user's. Passwords are
            kept in the passwords directory beside the profiles file, one file
            per profile that only its owner can read.

            The service connects to a profile's target when a session attaches,
            reconnects for as long as one is attached, and closes the connection
            when none has been for the profile's idle time. Coordinates, sizes and
            text boxes are in the target's own pixels.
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

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func run() throws {
        let socketPath = socket ?? ProfileStore.defaultDirectory().appendingPathComponent("daemon.sock").path
        let profilesURL = profiles.map { URL(fileURLWithPath: $0) } ?? ProfileStore.defaultURL()
        let testMode = profiles != nil
        let (logging, tracing) = (log || trace, trace)
        let log: (String) -> Void = { message in
            guard logging else { return }
            FileHandle.standardError.write(Data("[serve \(Self.clock.string(from: Date()))] \(message)\n".utf8))
        }

        // Fail now, not on the first attach, when the profiles cannot be read.
        _ = try ProfileStore(url: profilesURL, allowsPasswordFile: testMode)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: socketPath).deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )

        let core = ServiceCore(version: ClaudeKVMDaemon.daemonVersion) {
            try ProfileStore(url: profilesURL, allowsPasswordFile: testMode)
        }
        let server = try SocketServer(listener: UnixSocket.listen(path: socketPath), core: core, log: log)
        let passwords = PasswordDirectory(
            directory: PasswordDirectory.beside(profiles: profilesURL), allowsPasswordFile: testMode
        )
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

        log("listening on \(socketPath)\(testMode ? " (test mode, profiles: \(profilesURL.path))" : "")")
        server.run()
        runner.shutDown()
        unlink(socketPath)
        log("stopped")
    }
}
