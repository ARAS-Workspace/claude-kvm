import ClaudeKVMCore
import Foundation

/// Carries out what the service decides about its targets: connects and
/// disconnects VNC, keeps the retry and idle timers, and reports every
/// outcome back to the service on the server's thread.
final class ConnectionRunner: @unchecked Sendable {
    private struct Target {
        var bridge: VNCBridge?
        var executor: TargetExecutor?
        /// The last request handed to this target; the next one runs after it.
        var tail: Task<Void, Never>?
        /// The attempt this target waits for or was connected by, so the
        /// result of one that was overtaken is dropped.
        var attempt = 0
        var retryTimer: DispatchSourceTimer?
        var idleTimer: DispatchSourceTimer?
    }

    private let server: SocketServer
    private let passwords: PasswordSource
    private let log: (String) -> Void
    private let verbose: Bool
    private let lock = NSLock()
    private var targets: [String: Target] = [:]
    /// Numbers every attempt of the runner. A target that is closed and opened
    /// again starts no count of its own, so an attempt of its earlier life can
    /// never be taken for the current one.
    private var lastAttempt = 0
    /// The requests that are running or waiting their turn, by job.
    private var running: [UInt64: Task<Void, Never>] = [:]

    init(server: SocketServer, passwords: PasswordSource, verbose: Bool, log: @escaping (String) -> Void) {
        self.server = server
        self.passwords = passwords
        self.verbose = verbose
        self.log = log
    }

    /// Called on the server's thread with the actions of one request or event
    /// and the service as it stands, which knows the profile of each target.
    func run(_ actions: [ServiceCore.TargetAction], service: ServiceCore) {
        for item in actions {
            log("\(item.target): \(item.action)")
            switch item.action {
            case .connect:
                if let opened = service.profile(of: item.target) {
                    connect(item.target, name: opened.name, profile: opened.profile)
                }
            case .disconnect:
                disconnect(item.target)
            case .scheduleRetry(let delay):
                schedule(item.target, \.retryTimer, after: delay) { $0.retryTimerFired(target: item.target) }
            case .cancelRetry:
                cancel(item.target, \.retryTimer)
            case .scheduleIdleClose(let delay):
                schedule(item.target, \.idleTimer, after: delay) { $0.idleTimerFired(target: item.target) }
            case .cancelIdleClose:
                cancel(item.target, \.idleTimer)
            }
        }
    }

    /// Called on the server's thread with requests to carry out. The requests
    /// of one target run one after another, in the order they arrived.
    func execute(_ jobs: [ServiceCore.Job]) {
        for job in jobs {
            lock.withLock {
                let executor = targets[job.target]?.executor
                let previous = targets[job.target]?.tail
                let task = Task.detached { [self] in
                    await previous?.value
                    let lost = ProtocolError(.notConnected, "The target is not connected.")
                    let result = await executor?.run(job) ?? .failure(lost)
                    let now = ProcessInfo.processInfo.systemUptime
                    lock.withLock { running[job.id] = nil }
                    server.post { $0.jobFinished(job.id, result, now: now) }
                }
                targets[job.target]?.tail = task
                running[job.id] = task
            }
        }
    }

    /// Called on the server's thread when control moves by force or a session leaves. Each
    /// takeover gets its timer; each cancelled job stops at its next step.
    func control(takeovers: [ServiceCore.Takeover], cancels: [UInt64]) {
        for takeover in takeovers {
            DispatchQueue.global().asyncAfter(deadline: .now() + takeover.after) { [server] in
                let now = ProcessInfo.processInfo.systemUptime
                server.post { $0.takeoverTimerFired(target: takeover.target, now: now) }
            }
        }
        let tasks = lock.withLock { cancels.compactMap { running[$0] } }
        for task in tasks {
            log("a gesture is cut short")
            task.cancel()
        }
    }

    /// Disconnects everything; the service is stopping.
    func shutDown() {
        let all = lock.withLock { () -> [Target] in
            defer { targets = [:] }
            return Array(targets.values)
        }
        for target in all {
            target.retryTimer?.cancel()
            target.idleTimer?.cancel()
            target.bridge?.disconnect()
        }
    }

    // MARK: - Connecting

    private func connect(_ target: String, name: String, profile: Profile) {
        let attempt = lock.withLock { () -> Int in
            lastAttempt += 1
            targets[target, default: Target()].attempt = lastAttempt
            return lastAttempt
        }
        Task.detached { [self] in
            let outcome = await TargetConnection.open(
                name: name, profile: profile, passwords: passwords, verbose: verbose
            )
            switch outcome {
            case .success(let bridge):
                let (width, height) = (bridge.framebufferWidth, bridge.framebufferHeight)
                // Kept only if this attempt is still the one the target waits for.
                guard adopt(bridge, for: target, attempt: attempt) else {
                    bridge.disconnect()
                    return
                }
                // The target may have gone between the handshake and now, before
                // anyone listened for the loss: that is a failed attempt.
                guard bridge.connectionState.isConnected, width > 0, height > 0 else {
                    guard forget(bridgeOf: target, attempt: attempt) else { return }
                    bridge.disconnect()
                    log("\(target): connect failed (\(ConnectFailure.lost.code))")
                    server.post { $0.connectFailed(target: target, .lost) }
                    return
                }
                log("\(target): connected (\(width)×\(height))")
                server.post { $0.connectSucceeded(target: target, width: width, height: height) }
                // A loss reported while the success was on its way arrived first
                // and was ignored; said again, it arrives after.
                if !bridge.connectionState.isConnected {
                    _ = forget(bridgeOf: target, attempt: attempt)
                    server.post { $0.connectionLost(target: target) }
                }
            case .failure(let failure):
                guard lock.withLock({ targets[target]?.attempt == attempt }) else { return }
                log("\(target): connect failed (\(failure.code)\(failure.detail.map { ": \($0)" } ?? ""))")
                server.post { $0.connectFailed(target: target, failure) }
            }
        }
    }

    /// Keeps the bridge and listens for what it reports from now on. False,
    /// and nothing is kept, when the attempt has been overtaken or the target
    /// closed: the check and the keeping are one step.
    private func adopt(_ bridge: VNCBridge, for target: String, attempt: Int) -> Bool {
        bridge.onConnectionLost = { [weak self] in
            guard let self else { return }
            if forget(bridgeOf: target, attempt: attempt) {
                log("\(target): connection lost")
                server.post { $0.connectionLost(target: target) }
            }
        }
        bridge.onFramebufferResize = { [weak self] width, height in
            self?.server.post { $0.displayChanged(target: target, width: width, height: height) }
        }
        return lock.withLock {
            guard targets[target]?.attempt == attempt else { return false }
            targets[target]?.bridge = bridge
            targets[target]?.executor = TargetExecutor(bridge: bridge)
            return true
        }
    }

    /// The connection of `attempt` is gone. False when it had been overtaken.
    private func forget(bridgeOf target: String, attempt: Int) -> Bool {
        lock.withLock {
            guard targets[target]?.attempt == attempt else { return false }
            targets[target]?.bridge = nil
            targets[target]?.executor = nil
            return true
        }
    }

    private func disconnect(_ target: String) {
        let removed = lock.withLock { targets.removeValue(forKey: target) }
        removed?.retryTimer?.cancel()
        removed?.idleTimer?.cancel()
        removed?.bridge?.disconnect()
    }

    // MARK: - Timers

    private func schedule(
        _ target: String, _ slot: WritableKeyPath<Target, DispatchSourceTimer?>, after delay: TimeInterval,
        _ event: @escaping (inout ServiceCore) -> ServiceCore.Output
    ) {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [server] in server.post(event) }
        lock.withLock {
            targets[target, default: Target()][keyPath: slot]?.cancel()
            targets[target]?[keyPath: slot] = timer
        }
        timer.resume()
    }

    private func cancel(_ target: String, _ slot: WritableKeyPath<Target, DispatchSourceTimer?>) {
        lock.withLock {
            targets[target]?[keyPath: slot]?.cancel()
            targets[target]?[keyPath: slot] = nil
        }
    }
}
