import Darwin
import Foundation

/// A plain TCP connect, made before the VNC handshake so that a target that
/// cannot be reached is told apart from one that refuses the handshake.
public enum TCPProbe {
    /// Nil when `host:port` accepts a connection, the reason otherwise.
    public static func failure(host: String, port: Int, timeout: Int) -> ConnectFailure? {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else {
            return .unreachable
        }
        defer { freeaddrinfo(list) }
        var last: Int32 = EHOSTUNREACH
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            last = connectError(entry.pointee, timeout: timeout)
            if last == 0 { return nil }
        }
        return ConnectFailure.classify(errno: last, host: host)
    }

    /// 0 when the connection was made, the errno otherwise.
    private static func connectError(_ address: addrinfo, timeout: Int) -> Int32 {
        let descriptor = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        guard descriptor >= 0 else { return errno }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        if connect(descriptor, address.ai_addr, address.ai_addrlen) == 0 { return 0 }
        guard errno == EINPROGRESS else { return errno }
        var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, Int32(timeout * 1000)) > 0 else { return ETIMEDOUT }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length)
        return failure
    }
}
