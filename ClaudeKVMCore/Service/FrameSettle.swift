import Foundation

/// When a picture of the screen may be taken after input. The target draws
/// the effect of a click a moment after it receives it, and its updates
/// arrive later still; a frame read at once would show the screen as it was.
public struct FrameSettle: Equatable, Sendable {
    /// Input older than this needs no waiting for.
    public var window: TimeInterval = 1.5
    /// The target gets at least this long to react.
    public var reaction: TimeInterval = 0.15
    /// No update for this long means the screen has stopped changing.
    public var quiet: TimeInterval = 0.12
    /// Waiting ends this long after the input, whatever the screen does.
    public var limit: TimeInterval = 1.2

    public init() {}

    /// Whether to keep waiting, given the time of the last input and of the
    /// last framebuffer update. All times are on one clock.
    public func shouldWait(now: TimeInterval, lastInput: TimeInterval?, lastUpdate: TimeInterval?) -> Bool {
        guard let lastInput, now >= lastInput else { return false }
        let sinceInput = now - lastInput
        guard sinceInput < window, sinceInput < limit else { return false }
        if sinceInput < reaction { return true }
        // Only updates that came after the input say anything about its effect.
        let lastChange = max(lastInput, lastUpdate ?? lastInput)
        return now - lastChange < quiet
    }
}
