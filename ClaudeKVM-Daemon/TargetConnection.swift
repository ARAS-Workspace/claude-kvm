import ClaudeKVMCore
import CLibVNCClient
import Foundation

/// One attempt to connect to the target of a profile.
enum TargetConnection {
    /// A TCP connect comes first, so a target that cannot be reached is told
    /// apart from one that refuses the handshake. A handshake that fails after
    /// the server asked for credentials is taken to be a refused password.
    static func open(
        name: String, profile: Profile, passwords: PasswordSource, verbose: Bool
    ) async -> Result<VNCBridge, ConnectFailure> {
        let password: String?
        do {
            password = try passwords.password(for: name, profile: profile)
        } catch {
            // The wording is the store's own and names no secret: "the keychain
            // is locked…". It reaches status and the log as the reason.
            return .failure(.other("\(error)"))
        }
        if let failure = TCPProbe.failure(host: profile.host, port: profile.port, timeout: profile.connectTimeout) {
            return .failure(failure)
        }
        var configuration = VNCConfiguration(
            host: profile.host, port: profile.port, username: profile.username, password: password
        )
        configuration.connectTimeout = profile.connectTimeout
        configuration.readTimeout = max(1, profile.connectTimeout)
        // LibVNC narrates every handshake on stderr unless told not to.
        rfbEnableClientLogging = verbose ? -1 : 0
        let bridge = VNCBridge(config: configuration)
        bridge.verbose = verbose
        do {
            try await bridge.connect()
            return .success(bridge)
        } catch VNCError.messageLoopFailed {
            // The handshake went through and the target left before its first
            // frame: a lost connection, whatever was asked for on the way.
            return .failure(.lost)
        } catch {
            return .failure(bridge.credentialsRequested ? .authentication : .other("the VNC handshake failed"))
        }
    }
}
