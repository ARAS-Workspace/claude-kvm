import Foundation

/// The log of the installed service: launchd appends the service's standard
/// error to one file and nothing else ever shortens it. The service trims it
/// when it starts and, since sessions can keep it running for days, every
/// hour while it runs. `service log --clear` empties it.
public enum ServiceLog {
    /// Size above which the log is trimmed, in bytes.
    public static let limit = 1_048_576
    /// Lines `service log` shows when not told how many.
    public static let defaultLines = 50

    /// What to keep of a log that has grown past `limit`: its newer half, from
    /// the start of a line. Nil when the log is within the limit.
    public static func kept(of data: Data, limit: Int = ServiceLog.limit) -> Data? {
        guard data.count > limit else { return nil }
        let tail = data.suffix(limit / 2)
        guard let newline = tail.firstIndex(of: UInt8(ascii: "\n")) else { return Data(tail) }
        return Data(tail[tail.index(after: newline)...])
    }

    /// Trims the file at `url` in place. launchd holds it open for appending,
    /// so the file itself must stay: its content is replaced, not the file.
    /// A log that is missing or cannot be written is left alone.
    @discardableResult
    public static func trim(at url: URL, limit: Int = ServiceLog.limit) -> Bool {
        guard let data = try? Data(contentsOf: url), let kept = kept(of: data, limit: limit),
              let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: kept)
            return true
        } catch {
            return false
        }
    }

    /// Trims the log every `interval` for as long as the timer returned is
    /// kept: a service its sessions keep running never starts again, and its
    /// log would otherwise grow without end. A line the service writes while
    /// the content is being replaced can be lost.
    public static func keepTrimmed(
        at url: URL, every interval: TimeInterval = 3600, limit: Int = ServiceLog.limit
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "claude-kvm.service-log"))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { trim(at: url, limit: limit) }
        timer.resume()
        return timer
    }

    /// Empties the file at `url` in place, for the reason `trim` keeps the
    /// file: the service goes on writing to it. False when there is no log,
    /// or it cannot be written.
    @discardableResult
    public static func clear(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.truncate(atOffset: 0)) != nil
    }

    /// The arguments `tail` is run with to show, and to follow, the log. -F
    /// keeps following a file that is trimmed or made again.
    public static func tailArguments(path: String, lines: Int, follow: Bool) -> [String] {
        ["-n", String(max(1, lines))] + (follow ? ["-F"] : []) + [path]
    }

    /// Makes this thread take every signal again, with the default action for
    /// the ones a terminal sends. A command runs on a thread of the runtime's
    /// pool, where signals are blocked, and a program started with `exec`
    /// inherits that mask: without this, the `tail` that takes this process's
    /// place could not be stopped with Ctrl-C.
    public static func unblockSignals() {
        var none = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, nil)
        for number in [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGPIPE] { signal(number, SIG_DFL) }
    }
}
