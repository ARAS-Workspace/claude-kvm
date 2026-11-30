import Foundation

/// Which profile a session uses, read from its environment.
public enum ProfileSelection: Equatable, Sendable {
    public static let variable = "CLAUDE_KVM_PROFILE"
    public static let defaultName = "default"
    private static let legacyVariables = ["VNC_HOST", "VNC_PORT", "VNC_USERNAME", "VNC_PASSWORD"]

    /// The profile CLAUDE_KVM_PROFILE names, or `default`.
    public static func name(in environment: [String: String]) -> String {
        guard let name = environment[variable], !name.isEmpty else { return defaultName }
        return name
    }

    /// What to tell someone whose profile does not exist. When the environment
    /// still carries the VNC_* variables of the first generation, the message
    /// spells out the command that turns them into the profile. The password is
    /// never part of that command.
    public static func missingProfileMessage(name: String, environment: [String: String]) -> String {
        guard legacyVariables.contains(where: { environment[$0]?.isEmpty == false }) else {
            return """
                There is no profile named '\(name)'. Create it with:
                  claude-kvm-daemon profile add \(name) --host <host>
                """
        }
        var command = "claude-kvm-daemon profile add \(name) --host \(quoted(environment["VNC_HOST"] ?? "<host>"))"
        if let port = environment["VNC_PORT"], !port.isEmpty, port != "5900" { command += " --port \(quoted(port))" }
        if let username = environment["VNC_USERNAME"], !username.isEmpty {
            command += " --username \(quoted(username))"
        }
        return """
            This configuration sets VNC_* variables, which claude-kvm no longer reads: \
            connections are named profiles, and the service keeps the password in a file only you can read.
            Create the profile once (it asks for the password):
              \(command)
            Then remove the VNC_* variables\(name == defaultName ? "." : " and set \(variable)=\(name).")
            """
    }

    /// A shell word: left alone when plain, single-quoted otherwise.
    static func quoted(_ word: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:/@<>")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
