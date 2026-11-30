import Foundation

/// Which profile a session uses, read from its environment.
public enum ProfileSelection: Equatable, Sendable {
    public static let variable = "CLAUDE_KVM_PROFILE"
    private static let legacyVariables = ["VNC_HOST", "VNC_PORT", "VNC_USERNAME", "VNC_PASSWORD"]

    /// The profile CLAUDE_KVM_PROFILE names. There is no default: a session
    /// that names none is told so, it is not given some profile.
    public static func name(in environment: [String: String]) -> String? {
        guard let name = environment[variable], !name.isEmpty else { return nil }
        return name
    }

    /// What to tell someone whose profile does not exist, or who named none
    /// (`name` nil). When the environment still carries the VNC_* variables of
    /// the first generation, the message spells out the command that turns
    /// them into a profile. The password is never part of that command.
    public static func missingProfileMessage(name: String?, environment: [String: String]) -> String {
        let shown = name ?? "<name>"
        guard legacyVariables.contains(where: { environment[$0]?.isEmpty == false }) else {
            guard name != nil else {
                return """
                    This server names no profile. Set \(variable) in its configuration to one of your profiles:
                      claude-kvm-daemon profile list
                    or create one first:
                      claude-kvm-daemon profile add <name> --host <host>
                    """
            }
            return """
                There is no profile named '\(shown)'. Create it with:
                  claude-kvm-daemon profile add \(shown) --host <host>
                """
        }
        var command = "claude-kvm-daemon profile add \(shown) --host \(quoted(environment["VNC_HOST"] ?? "<host>"))"
        if let port = environment["VNC_PORT"], !port.isEmpty, port != "5900" { command += " --port \(quoted(port))" }
        if let username = environment["VNC_USERNAME"], !username.isEmpty {
            command += " --username \(quoted(username))"
        }
        return """
            This configuration sets VNC_* variables, which claude-kvm no longer reads: \
            connections are named profiles, and the service keeps the password in a file only you can read.
            Create the profile once (it asks for the password):
              \(command)
            Then remove the VNC_* variables and set \(variable)=\(shown).
            """
    }

    /// A shell word: left alone when plain, single-quoted otherwise.
    static func quoted(_ word: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:/@<>")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
