import Foundation

/// The launchd agent that starts the service on demand: launchd holds the
/// socket, and the first session to connect makes it start the service. This
/// type only says where things are and what the agent's plist holds; it
/// installs nothing.
public struct ServiceAgent: Equatable, Sendable {
    public static let label = "com.claude-kvm.daemon"
    /// The name of the socket in the plist, which `launch_activate_socket` asks for.
    public static let socketName = "Listeners"
    /// Seconds without a session or a target after which the service exits.
    public static let idleExit: TimeInterval = 10

    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public var plistURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    /// The copy of the daemon the agent runs, so that rebuilding or moving the
    /// one it was installed from does not change the running service.
    public var programURL: URL {
        ProfileStore.defaultDirectory(home: home).appendingPathComponent("bin/claude-kvm-daemon")
    }

    public var socketURL: URL {
        ProfileStore.defaultDirectory(home: home).appendingPathComponent("daemon.sock")
    }

    public var logURL: URL {
        home.appendingPathComponent("Library/Logs/claude-kvm/daemon.log")
    }

    /// What the plist holds. The socket is the owner's alone (0600), and the
    /// service is not kept alive: it runs only while it is needed.
    public var propertyList: [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": [programURL.path, "serve", "--launchd", "--log"],
            "Sockets": [
                Self.socketName: ["SockPathName": socketURL.path, "SockPathMode": 0o600]
            ],
            "StandardErrorPath": logURL.path,
            "ProcessType": "Interactive"
        ]
    }

    public func plist() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
    }

    /// The process id of the running service in what `launchctl print` says
    /// of the agent; nil while the service is not running.
    public static func processID(inLaunchdDescription description: String) -> Int? {
        for line in description.split(separator: "\n") {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.count == 3, words[0] == "pid", words[1] == "=" { return Int(words[2]) }
        }
        return nil
    }
}
