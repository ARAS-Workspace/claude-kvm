import Foundation

/// The wait before each reconnect attempt: it doubles from `initial` and
/// stays at `maximum`. There is no last attempt.
public struct RetryBackoff: Equatable, Sendable {
    public let initial: TimeInterval
    public let multiplier: Double
    public let maximum: TimeInterval
    public private(set) var attempt = 0

    public init(initial: TimeInterval = 1, multiplier: Double = 2, maximum: TimeInterval = 30) {
        self.initial = max(0, initial)
        self.multiplier = max(1, multiplier)
        self.maximum = max(self.initial, maximum)
    }

    /// The delay before the next attempt; each call moves one step along.
    public mutating func next() -> TimeInterval {
        // Past 64 doublings the delay is at its maximum for any sane setting.
        let delay = min(maximum, initial * pow(multiplier, Double(min(attempt, 64))))
        attempt += 1
        return delay
    }

    public mutating func reset() {
        attempt = 0
    }
}
