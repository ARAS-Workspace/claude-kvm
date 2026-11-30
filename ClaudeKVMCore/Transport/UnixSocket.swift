import Darwin
import Foundation
import launch

public struct SocketError: Error, Equatable, CustomStringConvertible {
    public let operation: String
    public let code: Int32

    public init(_ operation: String, code: Int32 = errno) {
        self.operation = operation
        self.code = code
    }

    public var description: String { "\(operation): \(String(cString: strerror(code)))" }
}

/// The Unix stream socket the service listens on and sessions connect to.
public enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SocketError("socket path too long", code: ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    /// A listening socket at `path`, readable and writable by its owner only.
    /// A socket file left behind by an earlier run is replaced.
    public static func listen(path: String) throws -> Int32 {
        var address = try address(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError("socket") }
        unlink(path)
        let previousMask = umask(0o177)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0, Darwin.listen(descriptor, 16) == 0 else {
            let failure = SocketError(bound == 0 ? "listen" : "bind")
            close(descriptor)
            throw failure
        }
        return descriptor
    }

    public static func connect(path: String) throws -> Int32 {
        var address = try address(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError("socket") }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let failure = SocketError("connect")
            close(descriptor)
            throw failure
        }
        ignoreBrokenPipe(descriptor)
        return descriptor
    }

    /// The sockets launchd holds for this job under `name` in its plist.
    public static func activated(name: String) throws -> [Int32] {
        var descriptors: UnsafeMutablePointer<Int32>?
        var count = 0
        // The C signature takes a non-optional out-pointer; launchd fills it in.
        let status = withUnsafeMutablePointer(to: &descriptors) { pointer in
            pointer.withMemoryRebound(to: UnsafeMutablePointer<Int32>.self, capacity: 1) {
                launch_activate_socket(name, $0, &count)
            }
        }
        guard status == 0, let descriptors else { throw SocketError("launch_activate_socket", code: status) }
        defer { free(descriptors) }
        return Array(UnsafeBufferPointer(start: descriptors, count: count))
    }

    /// The user on the other end, as the kernel reports it.
    public static func peerUser(_ descriptor: Int32) throws -> uid_t {
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(descriptor, &user, &group) == 0 else { throw SocketError("getpeereid") }
        return user
    }

    /// A write to a peer that went away fails with EPIPE instead of killing the process.
    public static func ignoreBrokenPipe(_ descriptor: Int32) {
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Makes writes to `descriptor` block, and give up when the peer has taken
    /// nothing for `seconds`. A socket accepted from a non-blocking listener,
    /// as launchd's may be, would otherwise fail a large write half-way; one
    /// that blocks without a limit would wait on a peer that never reads.
    public static func limitWrites(_ descriptor: Int32, to seconds: TimeInterval) {
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) }
        let whole = max(0, seconds.rounded(.down))
        var timeout = timeval(tv_sec: Int(whole), tv_usec: Int32((max(0, seconds) - whole) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    /// The time `limitWrites` set on `descriptor`, nil when its writes wait without a limit.
    static func writeLimit(of descriptor: Int32) -> TimeInterval? {
        var timeout = timeval()
        var size = socklen_t(MemoryLayout<timeval>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, &size) == 0 else { return nil }
        let seconds = TimeInterval(timeout.tv_sec) + TimeInterval(timeout.tv_usec) / 1_000_000
        return seconds > 0 ? seconds : nil
    }

    /// Writes all of `text` and a newline. False when the peer is gone, or has
    /// taken nothing for as long as `limitWrites` allows.
    @discardableResult
    public static func writeLine(_ descriptor: Int32, _ text: String) -> Bool {
        let bytes = Array((text + "\n").utf8)
        let limit = writeLimit(of: descriptor)
        var sent = 0
        while sent < bytes.count {
            let asked = bytes.count - sent
            let began = ProcessInfo.processInfo.systemUptime
            let count = bytes[sent...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return false }
            sent += count
            // A write whose time ran out hands back what the peer took before it stopped, not an error:
            // writing the rest would wait the whole time once more on a peer already known to take nothing.
            if let limit, count < asked, ProcessInfo.processInfo.systemUptime - began >= limit * 0.9 { return false }
        }
        return true
    }
}
