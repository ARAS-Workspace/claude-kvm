import ClaudeKVMCore
import XCTest

final class TCPProbeTests: XCTestCase {
    /// A TCP listener on a port the system picks.
    private func listener() throws -> (descriptor: Int32, port: Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(descriptor, 4), 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(descriptor, $0, &length)
            }
        }
        return (descriptor, Int(UInt16(bigEndian: address.sin_port)))
    }

    func testAListeningPortIsReachable() throws {
        let server = try listener()
        defer { close(server.descriptor) }
        XCTAssertNil(TCPProbe.failure(host: "127.0.0.1", port: server.port, timeout: 2))
        XCTAssertNil(TCPProbe.failure(host: "localhost", port: server.port, timeout: 2))
    }

    func testAClosedPortIsUnreachable() throws {
        let server = try listener()
        close(server.descriptor)
        XCTAssertEqual(TCPProbe.failure(host: "127.0.0.1", port: server.port, timeout: 2), .unreachable)
    }

    func testANameThatDoesNotResolveIsUnreachable() {
        XCTAssertEqual(TCPProbe.failure(host: "no-such-host.invalid", port: 5900, timeout: 2), .unreachable)
    }
}
