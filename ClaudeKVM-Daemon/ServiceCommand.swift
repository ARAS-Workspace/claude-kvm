import ArgumentParser
import ClaudeKVMCore
import Foundation

/// `claude-kvm-daemon service`: the launchd agent that starts the service on demand.
struct ServiceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "service",
        abstract: "Install, remove and inspect the launchd agent that runs the service.",
        discussion: """
            Installed, the service needs no terminal: launchd holds its socket and
            starts it when a session connects; it exits when no session and no
            target is left. install copies this program to a place of its own, so
            the service keeps running the copy until install is run again.

            The first time the service reaches a target on your local network,
            macOS asks whether to allow it, or lists it switched off under
            System Settings > Privacy & Security > Local Network.
            """,
        subcommands: [Install.self, Uninstall.self, Status.self, Log.self, Print.self]
    )

    /// Runs launchctl and returns its exit status and what it printed.
    static func launchctl(_ arguments: String...) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
    }

    static var domain: String { "gui/\(getuid())" }
    static var target: String { "\(domain)/\(ServiceAgent.label)" }

    /// What launchd says of the agent; nil when it is not loaded.
    static func loaded() -> String? {
        let result = launchctl("print", target)
        return result.status == 0 ? result.output : nil
    }

    static func unload() throws {
        guard loaded() != nil else { return }
        let result = launchctl("bootout", target)
        guard result.status == 0 else {
            let said = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandFailure("launchd did not unload the agent: \(said)")
        }
        // bootout returns before the job is gone; a bootstrap right after it fails.
        for _ in 0..<50 where loaded() != nil { usleep(100_000) }
    }
}

extension ServiceCommand {
    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install the agent, or install it again with this program.",
            discussion: """
                Copies this program to bin beside your profiles, writes the launchd
                agent and loads it. From then on the service starts when a session
                connects and exits when nothing needs it. Run it again after an
                update, so that the service runs the new version.
                """
        )

        func run() throws {
            do { try install() } catch let failure as CommandFailure {
                FileHandle.standardError.write(Data("Error: \(failure)\n".utf8))
                throw ExitCode.failure
            }
        }

        private func install() throws {
            let agent = ServiceAgent()
            let files = FileManager.default
            guard let source = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
                throw CommandFailure("This program could not find its own file.")
            }
            if ServiceCommand.loaded() == nil, let descriptor = try? UnixSocket.connect(path: agent.socketURL.path) {
                close(descriptor)
                throw CommandFailure("A service is running in a terminal on \(agent.socketURL.path). Stop it first.")
            }
            try ServiceCommand.unload()

            if source.path != agent.programURL.path {
                let directory = agent.programURL.deletingLastPathComponent()
                try files.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                try? files.removeItem(at: agent.programURL)
                try files.copyItem(at: source, to: agent.programURL)
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.programURL.path)
            }
            for directory in [agent.plistURL, agent.logURL].map({ $0.deletingLastPathComponent() }) {
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try agent.plist().write(to: agent.plistURL, options: .atomic)
            unlink(agent.socketURL.path)

            let result = ServiceCommand.launchctl("bootstrap", ServiceCommand.domain, agent.plistURL.path)
            guard result.status == 0 else {
                let said = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CommandFailure("launchd did not load the agent: \(said)")
            }
            print("""
                The service is installed and starts when a session connects.
                  agent    \(agent.plistURL.path)
                  program  \(agent.programURL.path)
                  socket   \(agent.socketURL.path)
                  log      \(agent.logURL.path)
                The first time it reaches a target on your local network, macOS may ask
                to allow it: System Settings > Privacy & Security > Local Network.
                """)
        }
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stop the service and remove the agent. Profiles and passwords stay.",
            discussion: """
                Removes the agent and the copy of the program it ran. Profiles do
                not depend on the service: they and their passwords stay, for the
                next install or for serve. Remove those with profile remove.
                """
        )

        func run() throws {
            let agent = ServiceAgent()
            do { try ServiceCommand.unload() } catch let failure as CommandFailure {
                FileHandle.standardError.write(Data("Error: \(failure)\n".utf8))
                throw ExitCode.failure
            }
            let files = FileManager.default
            let installed = files.fileExists(atPath: agent.plistURL.path)
            try? files.removeItem(at: agent.plistURL)
            try? files.removeItem(at: agent.programURL)
            unlink(agent.socketURL.path)
            print(installed ? "The service is removed." : "The service was not installed.")
            print("Profiles and their passwords are kept; remove them with: claude-kvm-daemon profile remove <name>")
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Say whether the agent is installed and running.")

        func run() {
            let agent = ServiceAgent()
            let installed = FileManager.default.fileExists(atPath: agent.plistURL.path)
            guard let description = ServiceCommand.loaded() else {
                print(installed ? "installed, but not loaded: run service install again" : "not installed")
                return
            }
            if let process = ServiceAgent.processID(inLaunchdDescription: description) {
                print("installed; running (pid \(process))")
            } else {
                print("installed; idle, starts when a session connects")
            }
            print("  program  \(agent.programURL.path)")
            print("  log      \(agent.logURL.path)  (service log)")
        }
    }

    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the log of the installed service, or follow it.",
            discussion: """
                The installed service writes what it does to a file: each
                connection, failure, retry and refused password, with its date
                and time. This shows the end of that file; with --follow it
                stays and shows what is added, until Ctrl-C.

                The service keeps the file from growing: past one megabyte it
                keeps the newer half, when it starts and every hour while it
                runs. --clear empties it now; the service may be running, and
                goes on writing to it.

                A password is never written to the log. For every VNC handshake,
                run the service in a terminal instead: serve --trace.
                """
        )

        @Flag(name: [.short, .long], help: "Keep showing what the service writes, until Ctrl-C.")
        var follow = false

        @Option(name: [.customShort("n"), .long], help: "How many of the last lines to show.")
        var lines = ServiceLog.defaultLines

        @Flag(name: .long, help: "Empty the log. With --follow, then show what is written from now on.")
        var clear = false

        func validate() throws {
            if lines < 1 { throw ValidationError("--lines must be at least 1.") }
        }

        func run() throws {
            let agent = ServiceAgent()
            let path = agent.logURL.path
            guard FileManager.default.fileExists(atPath: path) else {
                let installed = FileManager.default.fileExists(atPath: agent.plistURL.path)
                let reason = installed
                    ? "The service has written no log yet; it starts when a session connects."
                    : "The service is not installed, and has left no log."
                FileHandle.standardError.write(Data("\(reason)\n  \(path)\n".utf8))
                throw ExitCode.failure
            }
            if clear {
                guard ServiceLog.clear(at: agent.logURL) else {
                    throw CommandFailure("The log could not be emptied: \(path)")
                }
                guard follow else {
                    print("The log is empty.")
                    return
                }
            }
            // tail takes this process's place, so Ctrl-C ends it as it would any tail.
            let tail = "/usr/bin/tail"
            let arguments = [tail] + ServiceLog.tailArguments(path: path, lines: lines, follow: follow)
            var pointers: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
            pointers.append(nil)
            ServiceLog.unblockSignals()
            execv(tail, &pointers)
            throw CommandFailure("tail could not be started: \(String(cString: strerror(errno)))")
        }
    }

    struct Print: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the agent's plist as install would write it. Changes nothing."
        )

        func run() throws {
            let agent = ServiceAgent()
            FileHandle.standardError.write(Data("# \(agent.plistURL.path)\n".utf8))
            FileHandle.standardOutput.write(try agent.plist())
        }
    }
}
