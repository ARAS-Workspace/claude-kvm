import Foundation

/// Whether the target still answers. A target that is paused, asleep or cut
/// off keeps its TCP connection open and simply says nothing, and a screen
/// that does not change says nothing either; only a question tells the two
/// apart. After `interval` of silence the owner asks for one pixel, and a
/// question unanswered for `patience` means the connection is lost.
public struct LivenessMonitor: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case alive
        /// Ask the target for something it must answer.
        case probe
        case lost
    }

    public let interval: TimeInterval
    public let patience: TimeInterval
    private var lastHeard: TimeInterval
    private var probeSent: TimeInterval?

    public init(now: TimeInterval, interval: TimeInterval = 5, patience: TimeInterval = 8) {
        self.interval = interval
        self.patience = patience
        self.lastHeard = now
    }

    /// True from the question until the target says anything. A server keeps one
    /// request and lets the newest take its place, so the owner asks for nothing
    /// else meanwhile: a request for changes sent after the question would
    /// displace it, and on a still screen that request is never answered.
    public var isAwaitingAnswer: Bool { probeSent != nil }

    /// The target sent something, whatever it was.
    public mutating func heard(now: TimeInterval) {
        lastHeard = now
        probeSent = nil
    }

    public mutating func check(now: TimeInterval) -> Verdict {
        if let probeSent {
            return now - probeSent >= patience ? .lost : .alive
        }
        guard now - lastHeard >= interval else { return .alive }
        probeSent = now
        return .probe
    }
}
