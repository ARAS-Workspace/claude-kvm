// swiftlint:disable file_length type_body_length
// The v1 bridge owns the client, its framebuffer and the reconnect loop. The v2
// connection manager takes the loop out; these rules come back on with that.

import ClaudeKVMCore
import CLibVNCClient
import Foundation
import os

/// Swift bridge over LibVNCClient (C). Manages a persistent VNC connection
/// with a framebuffer accessible as a raw RGBA pointer (zero-copy).
final class VNCBridge: @unchecked Sendable {

    // MARK: Public Properties

    var verbose = false
    /// Whether the VNC server is macOS Apple VNC (detected from RFB version 003.889 or --macos flag)
    var isMacOS: Bool = false
    var onStateChange: ((VNCConnectionState) -> Void)?
    /// Called whenever LibVNC (re)allocates the framebuffer — initial connect,
    /// reconnect, or a server-side resolution change. Arguments: native width, height.
    var onFramebufferResize: ((Int, Int) -> Void)?
    /// Called once when the connection is lost for good (auto-reconnect disabled
    /// or all reconnect attempts exhausted).
    var onConnectionLost: (() -> Void)?
    /// Set when the server asked for a password or credentials during the
    /// handshake in progress. A handshake that fails after that is taken to be
    /// a refused password.
    var credentialsRequested = false

    // MARK: Internal Properties (accessed by VNCCallbacks)

    let config: VNCConfiguration
    var framebufferUpdateContinuation: AsyncStream<Void>.Continuation?

    // MARK: Private Properties

    /// Only touched on messageQueue once published by `establish()`. LibVNC writes
    /// into (and may reallocate) the framebuffer from the message loop, so every
    /// reader has to hop onto the same queue.
    private var client: UnsafeMutablePointer<rfbClient>?
    private let stateStorage = OSAllocatedUnfairLock(initialState: VNCConnectionState.disconnected)
    private let isRunning = OSAllocatedUnfairLock(initialState: false)
    /// Set by an explicit `disconnect()` — stops any reconnect loop in flight.
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private var messageLoopTask: Task<Void, Never>?
    private let messageQueue = DispatchQueue(label: "vnc.message-loop", qos: .userInteractive)
    /// Only touched on messageQueue (message loop).
    private var lastUpdateRequestNs: UInt64 = 0
    /// Only touched on messageQueue. Tells a target that is silent because
    /// nothing changes from one that has stopped answering.
    private var liveness = LivenessMonitor(now: 0)

    // First full frame. A fresh framebuffer is zero-filled, and Apple's server
    // answers incremental requests with changed regions only — it also drops
    // the full request LibVNC sends during the handshake. Until a complete
    // frame has arrived the framebuffer is mostly black, so the message loop
    // keeps asking for one and readers wait for it.
    private let hasFullFrame = OSAllocatedUnfairLock(initialState: false)
    /// When the last framebuffer update finished, on the system uptime clock.
    private let lastUpdate = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

    /// When the target last sent a finished update; nil before the first.
    var lastUpdateTime: TimeInterval? { lastUpdate.withLock { $0 } }
    /// Only touched on messageQueue, or before the message loop starts.
    private var lastFullRequestNs: UInt64 = 0
    private var fullRequestCount = 0
    private var updateArea = 0
    private static let fullRequestIntervalNs: UInt64 = 500_000_000
    private static let maxFullRequests = 10
    private var reconnectCount = 0
    private var stateStreamContinuation: AsyncStream<VNCConnectionState>.Continuation?

    // MARK: Init / Deinit

    init(config: VNCConfiguration = .init()) {
        self.config = config
    }

    deinit {
        // No other references exist here, so no queue hop (and no deadlock risk
        // if the last release happens on messageQueue).
        teardownClient()
    }

    // MARK: - Connection Lifecycle

    func connect() async throws {
        isStopped.withLock { $0 = false }
        try await establish()
    }

    private func establish() async throws {
        guard !stateStorage.withLock({ $0.isConnected }) else {
            throw VNCError.alreadyConnected
        }

        credentialsRequested = false
        updateState(.connecting)
        log("Connecting to \(config.host):\(config.port)")

        guard let newClient = rfbGetClient(
            config.bitsPerSample, config.samplesPerPixel, config.bytesPerPixel
        ) else {
            updateState(.error("rfbGetClient failed"))
            throw VNCError.connectionFailed("rfbGetClient returned nil")
        }

        newClient.pointee.serverPort = Int32(config.port)
        newClient.pointee.serverHost = strdup(config.host)

        let unmanaged = Unmanaged.passUnretained(self)
        rfbClientSetClientData(newClient, &vncBridgeTag, unmanaged.toOpaque())

        newClient.pointee.MallocFrameBuffer = vncMallocFrameBuffer
        newClient.pointee.GotFrameBufferUpdate = vncGotFrameBufferUpdate
        newClient.pointee.FinishedFrameBufferUpdate = vncFinishedFrameBufferUpdate
        newClient.pointee.GetPassword = vncGetPassword
        newClient.pointee.GetCredential = vncGetCredential
        newClient.pointee.GotXCutText = vncGotXCutText

        if config.connectTimeout > 0 {
            newClient.pointee.connectTimeout = UInt32(config.connectTimeout)
        }

        // rfbInitClient calls rfbClientCleanup internally on failure — do NOT double-free.
        // The client is published only after the handshake succeeds, so commands
        // never see a half-initialised connection.
        var argc: Int32 = 0
        guard rfbInitClient(newClient, &argc, nil) != 0 else {
            updateState(.error("Connection refused or handshake failed"))
            throw VNCError.connectionFailed("\(config.host):\(config.port)")
        }
        messageQueue.sync { self.client = newClient }

        log("Connected: \(newClient.pointee.width)×\(newClient.pointee.height)")
        reconnectCount = 0

        // macOS detection happens in vncGetCredential (ARD auth type 30)
        log("macOS mode after connect: \(isMacOS)")

        startMessageLoop()

        // Callers are told the connection is up only once there is a picture to show.
        if !(await waitForFullFrame(timeout: 5)) {
            log("No full frame within 5s — continuing with a partial framebuffer")
        }
    }

    func disconnect() {
        log("Disconnecting")
        isStopped.withLock { $0 = true }
        isRunning.withLock { $0 = false }
        messageLoopTask?.cancel()
        messageLoopTask = nil

        messageQueue.sync { teardownClient() }

        updateState(.disconnected)
    }

    /// Free the LibVNC client and its framebuffer. Must run on messageQueue
    /// (or from deinit, when nothing else can reach the client).
    private func teardownClient() {
        guard let client else { return }
        if client.pointee.frameBuffer != nil {
            free(client.pointee.frameBuffer)
            client.pointee.frameBuffer = nil
        }
        if client.pointee.serverHost != nil {
            free(client.pointee.serverHost)
            client.pointee.serverHost = nil
        }
        rfbClientCleanup(client)
        self.client = nil
    }

    // MARK: - State

    var connectionState: VNCConnectionState {
        stateStorage.withLock { $0 }
    }

    func stateStream() -> AsyncStream<VNCConnectionState> {
        AsyncStream { continuation in
            self.stateStreamContinuation = continuation
            continuation.yield(self.connectionState)
            continuation.onTermination = { @Sendable _ in
                self.stateStreamContinuation = nil
            }
        }
    }

    func updateState(_ newState: VNCConnectionState) {
        stateStorage.withLock { $0 = newState }
        onStateChange?(newState)
        stateStreamContinuation?.yield(newState)
        log("State: \(newState)")
    }

    // MARK: - Framebuffer Access (Zero-Copy)

    var framebufferPointer: UnsafeRawPointer? {
        guard let client, client.pointee.frameBuffer != nil else { return nil }
        return UnsafeRawPointer(client.pointee.frameBuffer)
    }

    var framebufferWidth: Int {
        messageQueue.sync {
            guard let client else { return 0 }
            return Int(client.pointee.width)
        }
    }

    var framebufferHeight: Int {
        messageQueue.sync {
            guard let client else { return 0 }
            return Int(client.pointee.height)
        }
    }

    var framebufferBytesPerRow: Int {
        guard let client else { return 0 }
        let bpp = Int(client.pointee.format.bitsPerPixel) / 8
        return Int(client.pointee.width) * bpp
    }

    /// Runs `body` on messageQueue, so the message loop can neither write into
    /// nor reallocate/free the framebuffer while it is being read. The pointer
    /// must not escape `body`. Never call this from messageQueue itself.
    func withFramebuffer<T>(_ body: (UnsafeRawBufferPointer, Int, Int) -> T) -> T? {
        messageQueue.sync {
            guard let client, client.pointee.frameBuffer != nil else { return nil }
            let width = Int(client.pointee.width)
            let height = Int(client.pointee.height)
            let bpp = Int(client.pointee.format.bitsPerPixel) / 8
            let size = width * height * bpp
            let buffer = UnsafeRawBufferPointer(
                start: UnsafeRawPointer(client.pointee.frameBuffer),
                count: size
            )
            return body(buffer, width, height)
        }
    }

    // MARK: - First Full Frame

    /// LibVNC (re)allocated the framebuffer: it is blank until a full frame arrives.
    func framebufferDidReset() {
        hasFullFrame.withLock { $0 = false }
        lastFullRequestNs = 0
        fullRequestCount = 0
        updateArea = 0
    }

    /// One rectangle of the update in progress has been decoded.
    func framebufferRectReceived(width: Int, height: Int) {
        updateArea += width * height
    }

    /// The update in progress is complete. It counts as a full frame when its
    /// rectangles add up to the whole framebuffer.
    func framebufferUpdateFinished(framebufferWidth: Int, framebufferHeight: Int) {
        lastUpdate.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        let area = updateArea
        updateArea = 0
        guard area >= framebufferWidth * framebufferHeight else { return }
        let first = hasFullFrame.withLock { ready -> Bool in
            let wasReady = ready
            ready = true
            return !wasReady
        }
        if first { log("Full frame received (after \(fullRequestCount) request(s))") }
    }

    /// Asks the target for the whole screen again and waits for it. Apple's
    /// server does not always announce what changed; a frame asked for whole
    /// is the screen as it is now. False when none arrived in time.
    @discardableResult
    func refreshFullFrame(timeout: TimeInterval) async -> Bool {
        messageQueue.sync { framebufferDidReset() }
        return await waitForFullFrame(timeout: timeout)
    }

    /// Wait until the framebuffer holds a complete frame. Returns at once when
    /// it already does or when there is no connection to wait for.
    @discardableResult
    func waitForFullFrame(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if hasFullFrame.withLock({ $0 }) { return true }
            if !stateStorage.withLock({ $0.isConnected }) || Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func frameUpdates() -> AsyncStream<Void> {
        AsyncStream { continuation in
            self.framebufferUpdateContinuation = continuation
            continuation.onTermination = { @Sendable _ in
                self.framebufferUpdateContinuation = nil
            }
        }
    }

    // MARK: - Input

    func sendMouseEvent(x: Int, y: Int, buttonMask: Int = 0) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            messageQueue.async { [self] in
                guard let client else {
                    continuation.resume(throwing: VNCError.notConnected)
                    return
                }
                if SendPointerEvent(client, Int32(x), Int32(y), Int32(buttonMask)) != 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: VNCError.sendFailed("pointer event"))
                }
            }
        }
    }

    func sendKeyEvent(key: UInt32, down: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            messageQueue.async { [self] in
                guard let client else {
                    continuation.resume(throwing: VNCError.notConnected)
                    return
                }
                // macOS Apple VNC expects Super_L/R for Command, not Meta_L/R
                var remappedKey = key
                if isMacOS {
                    if key == 0xFFE7 { remappedKey = 0xFFEB }
                    if key == 0xFFE8 { remappedKey = 0xFFEC }
                }
                let rfbDown: rfbBool = down ? -1 : 0
                if SendKeyEvent(client, remappedKey, rfbDown) != 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: VNCError.sendFailed("key event"))
                }
            }
        }
    }

    func sendKeyTap(key: UInt32) async throws {
        try await sendKeyEvent(key: key, down: true)
        try await sendKeyEvent(key: key, down: false)
    }

    func sendClipboardText(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            messageQueue.async { [self] in
                guard let client else {
                    continuation.resume(throwing: VNCError.notConnected)
                    return
                }
                var cStr = Array(text.utf8CString)
                let len = Int32(cStr.count - 1)
                if SendClientCutText(client, &cStr, len) != 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: VNCError.sendFailed("clipboard text"))
                }
            }
        }
    }

    func requestFullUpdate() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            messageQueue.async { [self] in
                guard let client else {
                    continuation.resume(throwing: VNCError.notConnected)
                    return
                }
                if SendFramebufferUpdateRequest(
                    client, 0, 0,
                    Int32(client.pointee.width),
                    Int32(client.pointee.height),
                    0
                ) != 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: VNCError.sendFailed("framebuffer update request"))
                }
            }
        }
    }

    // MARK: - Message Loop

    private func startMessageLoop() {
        isRunning.withLock { $0 = true }
        messageQueue.sync { liveness = LivenessMonitor(now: ProcessInfo.processInfo.systemUptime) }

        messageLoopTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled && self.isRunning.withLock({ $0 }) {
                let shouldContinue = await withCheckedContinuation { continuation in
                    self.messageQueue.async {
                        continuation.resume(returning: self.pump())
                    }
                }
                if !shouldContinue { break }
            }

            self.handleDisconnection()
        }
    }

    /// One turn of the message loop, on messageQueue: read what the target
    /// sent, then ask for what is needed next. False when the connection is over.
    private func pump() -> Bool {
        guard let client else { return false }
        let result = WaitForMessage(client, config.messageLoopInterval)
        if result < 0 { return false }
        if result > 0 {
            guard HandleRFBServerMessage(client) != 0 else { return false }
            liveness.heard(now: ProcessInfo.processInfo.systemUptime)
        }
        guard stillAnswering(client) else { return false }
        requestUpdates(client)
        return true
    }

    /// A paused or unreachable target keeps the socket open and says nothing.
    /// One pixel, asked for whole, is a question every live server answers.
    private func stillAnswering(_ client: UnsafeMutablePointer<rfbClient>) -> Bool {
        switch liveness.check(now: ProcessInfo.processInfo.systemUptime) {
        case .alive:
            return true
        case .probe:
            _ = SendFramebufferUpdateRequest(client, 0, 0, 1, 1, 0)
            return true
        case .lost:
            log("The target stopped answering")
            return false
        }
    }

    private func requestUpdates(_ client: UnsafeMutablePointer<rfbClient>) {
        let now = DispatchTime.now().uptimeNanoseconds

        // Ask for a full frame until one arrives. The server may drop requests
        // made right after the handshake, so one request is not enough; the cap
        // keeps a server that never sends a whole frame from being asked forever.
        if !hasFullFrame.withLock({ $0 }), now &- lastFullRequestNs > Self.fullRequestIntervalNs {
            if fullRequestCount >= Self.maxFullRequests {
                log("No full frame after \(fullRequestCount) requests — giving up")
                hasFullFrame.withLock { $0 = true }
            } else {
                _ = SendFramebufferUpdateRequest(client, 0, 0, client.pointee.width, client.pointee.height, 0)
                fullRequestCount += 1
                lastFullRequestNs = now
            }
        }

        // Pace incremental update requests to ~20/s. One per iteration floods
        // the server (~440/s measured) and amplifies its response stream beyond
        // what we drain; screenshots read the local framebuffer, so ≤50ms
        // staleness is invisible to callers.
        if now &- lastUpdateRequestNs > 50_000_000 {
            _ = SendIncrementalFramebufferUpdateRequest(client)
            lastUpdateRequestNs = now
        }
    }

    private func handleDisconnection() {
        // Atomic test-and-clear: only the first caller after a live message loop
        // proceeds. An explicit disconnect() clears the flag first, so it wins.
        let wasRunning = isRunning.withLock { running -> Bool in
            let previous = running
            running = false
            return previous
        }
        guard wasRunning else { return }

        log("Connection lost")
        messageQueue.sync { teardownClient() }
        updateState(.error("Connection lost"))

        guard config.autoReconnect else {
            giveUp()
            return
        }

        Task { await self.reconnectLoop() }
    }

    /// Retry until connected, stopped, or out of attempts. A failed attempt
    /// never started a message loop, so the retry has to be driven from here
    /// rather than from handleDisconnection().
    private func reconnectLoop() async {
        while reconnectCount < config.maxReconnectAttempts {
            reconnectCount += 1
            let delay = config.reconnectDelay * Double(min(reconnectCount, 5))
            log("Reconnecting (\(reconnectCount)/\(config.maxReconnectAttempts)) in \(delay)s...")

            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if isStopped.withLock({ $0 }) { return }

            do {
                try await establish()
                if isStopped.withLock({ $0 }) { disconnect() }
                return
            } catch {
                log("Reconnect failed: \(error.localizedDescription)")
            }
        }

        log("Max reconnect attempts reached (\(config.maxReconnectAttempts))")
        giveUp()
    }

    private func giveUp() {
        guard !isStopped.withLock({ $0 }) else { return }
        updateState(.disconnected)
        onConnectionLost?()
    }

    // MARK: - Logging

    func log(_ message: String) {
        guard verbose else { return }
        FileHandle.standardError.write(Data("[VNC \(timestamp())] \(message)\n".utf8))
    }

    private func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}
// swiftlint:enable type_body_length
