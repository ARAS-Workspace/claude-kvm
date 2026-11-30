import Foundation

/// When a service nobody needs may exit: it has had no session and no target
/// for `after` seconds. Time is a parameter, so the rule is tested without
/// waiting.
public struct IdleExit: Equatable, Sendable {
    public let after: TimeInterval
    private var idleSince: TimeInterval?

    public init(after: TimeInterval) {
        self.after = max(0, after)
    }

    /// True when the service has been idle long enough to exit.
    public mutating func check(busy: Bool, now: TimeInterval) -> Bool {
        guard !busy else {
            idleSince = nil
            return false
        }
        let since = idleSince ?? now
        idleSince = since
        return now - since >= after
    }

    /// How long until `check` can turn true; nil while the service is busy.
    public func remaining(now: TimeInterval) -> TimeInterval? {
        idleSince.map { max(0, after - (now - $0)) }
    }
}
