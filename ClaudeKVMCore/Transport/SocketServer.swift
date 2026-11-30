import Darwin
import Foundation

/// Serves the protocol on a listening socket: one thread, one `poll`, every
/// request handled in arrival order by a `ServiceCore`.
public final class SocketServer {
    private struct Client {
        let session: ServiceCore.Session
        var buffer = LineBuffer()
    }

    private let listener: Int32
    private var core: ServiceCore
    private var clients: [Int32: Client] = [:]
    private var wake: [Int32] = [0, 0]
    private let inbox = NSLock()
    private var posted: [(inout ServiceCore) -> ServiceCore.Output] = []
    private var stopping = false
    private let log: (String) -> Void
    /// Called on the server's thread with the connection actions of each
    /// request or event, and the service as it stands after it.
    public var onActions: ([ServiceCore.TargetAction], ServiceCore) -> Void = { _, _ in }
    /// Called on the server's thread with the requests to carry out on a
    /// target. Each must be answered by posting `jobFinished`.
    public var onJobs: ([ServiceCore.Job]) -> Void = { _ in }
    /// Called on the server's thread when control is to move by force: the
    /// timers to start, and the jobs to stop at their next step.
    public var onControl: ([ServiceCore.Takeover], [UInt64]) -> Void = { _, _ in }
    /// How long one write to a session may make no progress before the session
    /// is dropped. Everything is served on one thread: without a limit, a
    /// client that stops reading its socket would stop the service for all.
    public var writeTimeout: TimeInterval = 5
    /// When set, `run` returns once the service has had no session and no
    /// target for that long. Set it before `run`.
    public var idleExit: IdleExit?
    /// True when `run` returned because the service was idle.
    public private(set) var exitedIdle = false

    public init(listener: Int32, core: ServiceCore, log: @escaping (String) -> Void = { _ in }) throws {
        self.listener = listener
        self.core = core
        self.log = log
        guard pipe(&wake) == 0 else { throw SocketError("pipe") }
    }

    deinit {
        wake.forEach { close($0) }
    }

    /// Makes `run` return; safe to call from another thread.
    public func stop() {
        inbox.withLock { stopping = true }
        wakeUp()
    }

    /// Runs `event` against the service on the server's thread and delivers
    /// what it produces. This is how the connection layer reports back; safe
    /// to call from any thread.
    public func post(_ event: @escaping (inout ServiceCore) -> ServiceCore.Output) {
        inbox.withLock { posted.append(event) }
        wakeUp()
    }

    private func wakeUp() {
        var byte: UInt8 = 0
        _ = write(wake[1], &byte, 1)
    }

    /// Runs what was posted. False when the server was asked to stop.
    private func drainInbox() -> Bool {
        var byte: UInt8 = 0
        _ = read(wake[0], &byte, 1)
        let (events, stop) = inbox.withLock { () -> ([(inout ServiceCore) -> ServiceCore.Output], Bool) in
            defer { posted = [] }
            return (posted, stopping)
        }
        for event in events { deliver(event(&core)) }
        return !stop
    }

    /// Serves until `stop`. Closes every client and the listener on the way out.
    public func run() {
        defer { shutDown() }
        while true {
            var polled = [pollfd(fd: wake[0], events: Int16(POLLIN), revents: 0),
                          pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
            polled += clients.keys.sorted().map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            guard let timeout = pollTimeout() else {
                exitedIdle = true
                return
            }
            let ready = poll(&polled, nfds_t(polled.count), timeout)
            if ready < 0, errno == EINTR { continue }
            guard ready >= 0 else { return }
            if ready == 0 { continue }
            if polled[0].revents != 0 {
                // What was posted may have closed clients: poll again before reading.
                guard drainInbox() else { return }
                continue
            }
            if polled[1].revents != 0 { acceptClient() }
            for entry in polled.dropFirst(2) where entry.revents != 0 {
                readFrom(entry.fd)
            }
        }
    }

    /// How long `poll` may wait, in ms; -1 for ever. Nil when it is time to exit.
    private func pollTimeout() -> Int32? {
        guard var idle = idleExit else { return -1 }
        let now = Self.now()
        let due = idle.check(busy: !clients.isEmpty || !core.targetNames.isEmpty, now: now)
        idleExit = idle
        guard !due else { return nil }
        return idle.remaining(now: now).map { Int32(($0 * 1000).rounded(.up)) + 1 } ?? -1
    }

    private func acceptClient() {
        let descriptor = accept(listener, nil, nil)
        guard descriptor >= 0 else { return }
        guard (try? UnixSocket.peerUser(descriptor)) == getuid() else {
            log("refused a connection from another user")
            close(descriptor)
            return
        }
        UnixSocket.ignoreBrokenPipe(descriptor)
        UnixSocket.limitWrites(descriptor, to: writeTimeout)
        clients[descriptor] = Client(session: core.sessionOpened())
    }

    private func readFrom(_ descriptor: Int32) {
        guard var client = clients[descriptor] else { return }
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = read(descriptor, &chunk, chunk.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0, let lines = client.buffer.append(chunk[..<count]) else {
            drop(descriptor)
            return
        }
        clients[descriptor] = client
        for line in lines where clients[descriptor] != nil {
            deliver(core.handle(line: line, from: client.session, now: Self.now()))
        }
    }

    private func drop(_ descriptor: Int32) {
        guard let client = clients.removeValue(forKey: descriptor) else { return }
        close(descriptor)
        deliver(core.sessionClosed(client.session, now: Self.now()))
    }

    private func deliver(_ output: ServiceCore.Output) {
        for line in output.lines {
            guard let descriptor = descriptor(of: line.session) else { continue }
            if !UnixSocket.writeLine(descriptor, line.text) { drop(descriptor) }
        }
        if !output.actions.isEmpty { onActions(output.actions, core) }
        if !output.jobs.isEmpty { onJobs(output.jobs) }
        if !output.takeovers.isEmpty || !output.cancels.isEmpty { onControl(output.takeovers, output.cancels) }
        for session in output.closes {
            if let descriptor = descriptor(of: session) { drop(descriptor) }
        }
    }

    private func descriptor(of session: ServiceCore.Session) -> Int32? {
        clients.first { $0.value.session == session }?.key
    }

    private func shutDown() {
        for descriptor in clients.keys.sorted() { drop(descriptor) }
        close(listener)
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
