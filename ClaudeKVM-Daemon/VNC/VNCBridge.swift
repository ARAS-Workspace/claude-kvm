import ClaudeKVMCore
import CLibVNCClient
import Foundation
import os

/// Swift bridge over LibVNCClient (C). Manages a persistent VNC connection
/// with a framebuffer accessible as a raw RGBA pointer (zero-copy).
final class VNCBridge: @unchecked Sendable {

    // MARK: Public Properties

    var verbose = false
    /// Whether the VNC server is macOS Apple VNC (detected when it asks for ARD credentials)
    var isMacOS: Bool = false
    /// Called whenever LibVNC (re)allocates the framebuffer: on connect, or
    /// when the server changes its resolution. Arguments: native width, height.
    var onFramebufferResize: ((Int, Int) -> Void)?
    /// Called once when the connection is lost. The bridge does not connect
    /// again by itself; the service decides whether and when to.
    var onConnectionLost: (() -> Void)?
    /// Set when the server asked for a password or credentials during the
    /// handshake in progress. A handshake that fails after that is taken to be
    /// a refused password.
    var credentialsRequested = false

    // MARK: Internal Properties (accessed by VNCCallbacks)

    let config: VNCConfiguration

    // MARK: Private Properties

    /// Only touched on messageQueue once published by `establish()`. LibVNC writes
    /// into (and may reallocate) the framebuffer from the message loop, so every
    /// reader has to hop onto the same queue.
    /// Touched on `messageQueue` only.
    var client: UnsafeMutablePointer<rfbClient>?
    private let stateStorage = OSAllocatedUnfairLock(initialState: VNCConnectionState.disconnected)
    private let isRunning = OSAllocatedUnfairLock(initialState: false)
    /// Set by an explicit `disconnect()`.
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private var messageLoopTask: Task<Void, Never>?
    let messageQueue = DispatchQueue(label: "vnc.message-loop", qos: .userInteractive)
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
        // LibVNC waits for ever on a read unless told otherwise. A target that
        // accepts the connection and then says nothing, or stops in the middle
        // of a message, must fail the read instead: the handshake, the message
        // queue and everything that waits on it would hang with it.
        newClient.pointee.readTimeout = UInt32(config.readTimeout)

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

        // macOS detection happens in vncGetCredential (ARD auth type 30)
        log("macOS mode after connect: \(isMacOS)")

        startMessageLoop()

        // Callers are told the connection is up only once there is a picture to show.
        if !(await waitForFullFrame(timeout: 5)) {
            log("No full frame within 5s — continuing with a partial framebuffer")
        }
        // The target may have gone while the first frame was awaited. Nobody
        // listens for the loss yet, so it is reported here, as a failed attempt.
        guard isRunning.withLock({ $0 }) else {
            throw VNCError.messageLoopFailed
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

    func updateState(_ newState: VNCConnectionState) {
        stateStorage.withLock { $0 = newState }
        log("State: \(newState)")
    }

    // MARK: - Framebuffer Access (Zero-Copy)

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
        // The question stands alone until it is answered: see LivenessMonitor.isAwaitingAnswer
        if !liveness.isAwaitingAnswer { requestUpdates(client) }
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

        // The service decides whether and when to connect again.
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
