import ArgumentParser

/// `claude-kvm-daemon`. The options of the first generation belong to its
/// own subcommand, the default one, so they cannot shadow the options of the
/// others: `profile add --host` is the profile's host.
@main
struct Root: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "claude-kvm-daemon",
        abstract: "Native VNC client daemon for Claude KVM (Apple Silicon)",
        discussion: """
            serve     the service sessions attach to (protocol v2)
            mcp       an MCP server on stdin and stdout, one per session
            profile   the named targets and their passwords
            service   the launchd agent that starts the service on demand
            v1        the first generation, over stdin and stdout; runs when no
                      subcommand is named

            Licensed under GPL-3.0-or-later - see LICENSE file for details.
            """,
        version: ClaudeKVMDaemon.daemonVersion,
        subcommands: [Serve.self, MCPCommand.self, ProfileCommand.self, ServiceCommand.self, ClaudeKVMDaemon.self],
        defaultSubcommand: ClaudeKVMDaemon.self
    )
}
