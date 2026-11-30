import Foundation

// MARK: - Connection State

public enum VNCConnectionState: Sendable, CustomStringConvertible {
    case disconnected
    case connecting
    case connected(width: Int, height: Int)
    case error(String)

    public var description: String {
        switch self {
        case .disconnected: "disconnected"
        case .connecting: "connecting"
        case let .connected(width, height): "connected (\(width)×\(height))"
        case let .error(msg): "error: \(msg)"
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

// MARK: - Errors

public enum VNCError: LocalizedError {
    case notConnected
    case connectionFailed(String)
    case alreadyConnected
    case messageLoopFailed
    case framebufferAllocationFailed
    case sendFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected to VNC server."
        case .connectionFailed(let msg): "VNC connection failed: \(msg)"
        case .alreadyConnected: "Already connected to a VNC server."
        case .messageLoopFailed: "VNC message loop encountered an error."
        case .framebufferAllocationFailed: "Failed to allocate framebuffer."
        case .sendFailed(let msg): "Failed to send VNC event: \(msg)"
        }
    }
}

// MARK: - Configuration

public struct VNCConfiguration {
    public var host: String = "127.0.0.1"
    public var port: Int = 5900
    public var username: String?
    public var password: String?
    public var bitsPerSample: Int32 = 8
    public var samplesPerPixel: Int32 = 3
    public var bytesPerPixel: Int32 = 4
    public var connectTimeout: Int = 0
    public var autoReconnect: Bool = true
    public var reconnectDelay: TimeInterval = 2.0
    public var maxReconnectAttempts: Int = 10
    public var messageLoopInterval: UInt32 = 500

    public init(host: String = "127.0.0.1", port: Int = 5900, username: String? = nil, password: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }
}
