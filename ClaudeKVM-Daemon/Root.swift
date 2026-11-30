import ArgumentParser
import Foundation

/// `claude-kvm-daemon`: a service that holds the VNC connections, and what
/// sessions and their owner need to use it.
@main
struct Root: AsyncParsableCommand {
    /// The version project.yml names, read from the Info.plist section the
    /// build puts in the binary.
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"

    static let configuration = CommandConfiguration(
        commandName: "claude-kvm-daemon",
        abstract: "Native VNC client daemon for Claude KVM (Apple Silicon)",
        discussion: """
            serve     the service sessions attach to (protocol v2)
            mcp       an MCP server on stdin and stdout, one per session
            profile   the named targets and their passwords
            service   the launchd agent that starts the service on demand

            Licensed under GPL-3.0-or-later - see LICENSE file for details.
            """,
        version: version,
        subcommands: [Serve.self, MCPCommand.self, ProfileCommand.self, ServiceCommand.self]
    )
}
