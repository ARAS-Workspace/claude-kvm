import ArgumentParser
import ClaudeKVMCore
import Foundation

/// `claude-kvm-daemon mcp`: the MCP server of one session. It talks MCP on
/// stdin and stdout and protocol v2 on the service's socket, and holds no
/// connection to the target itself.
struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server of one session (stdin and stdout).",
        discussion: """
            Your MCP client starts this, one for each session; you do not run it
            yourself. It speaks MCP on standard input and output, connects to the
            service's socket and never to the network, and holds no password.

            The profile is named by CLAUDE_KVM_PROFILE. There is no default: a
            session that names none is told how to name one. The service is the
            installed one (service install) or one running in a terminal (serve);
            when there is none, the session keeps looking for it.

            In an MCP configuration:
              { "command": "claude-kvm-daemon", "args": ["mcp"],
                "env": { "CLAUDE_KVM_PROFILE": "office-mac" } }
            """
    )

    @Option(
        name: .long,
        help: "Socket of the service, when serve was given another. Default: daemon.sock beside the user's profiles."
    )
    var socket: String?

    func run() throws {
        let path = socket ?? ProfileStore.defaultDirectory().appendingPathComponent("daemon.sock").path
        let session = MCPSession(
            version: Root.version, environment: ProcessInfo.processInfo.environment
        )
        MCPBridge(session: session, socketPath: path).run()
    }
}

/// The I/O around an `MCPSession`: one thread reads the client, one reads the
/// service, and everything the session decides is carried out under one lock.
final class MCPBridge: @unchecked Sendable {
    private var session: MCPSession
    private let socketPath: String
    private let lock = NSLock()
    private var service: Int32 = -1

    init(session: MCPSession, socketPath: String) {
        self.session = session
        self.socketPath = socketPath
    }

    /// Serves the client until it closes stdin.
    func run() {
        signal(SIGPIPE, SIG_IGN)
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            step { $0.client(line: line) }
        }
        lock.withLock {
            if service >= 0 { close(service) }
            service = -1
        }
    }

    /// Feeds one event to the session and carries out what it answers.
    private func step(_ event: (inout MCPSession) -> [MCPSession.Effect]) {
        lock.withLock {
            for effect in event(&session) {
                switch effect {
                case .toClient(let line):
                    FileHandle.standardOutput.write(Data((line + "\n").utf8))
                case .toService(let line):
                    if service >= 0 { UnixSocket.writeLine(service, line) }
                case .connect:
                    Thread.detachNewThread { [self] in connect() }
                case .retry(let delay):
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
                        step { $0.retryTimerFired() }
                    }
                }
            }
        }
    }

    private func connect() {
        guard let descriptor = try? UnixSocket.connect(path: socketPath) else {
            step { $0.serviceUnavailable() }
            return
        }
        lock.withLock { service = descriptor }
        step { $0.serviceConnected() }
        var buffer = LineBuffer()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0, let lines = buffer.append(chunk[..<count]) else { break }
            for line in lines { step { $0.service(line: line) } }
        }
        lock.withLock {
            if service == descriptor {
                close(descriptor)
                service = -1
            }
        }
        step { $0.serviceClosed() }
    }
}
