import Foundation

/// How one session sees the display: scaled down so its longest side is
/// `maxDimension` at most. The service only ever hears native pixels; this
/// maps between the two at the session's edge.
public struct ViewScaling: Equatable, Sendable {
    public let native: DisplaySize
    public let maxDimension: Int

    public init(native: DisplaySize, maxDimension: Int) {
        self.native = native
        self.maxDimension = maxDimension
    }

    /// 1 when the display already fits; it is never scaled up.
    public var factor: Double {
        let longest = max(native.width, native.height)
        guard maxDimension > 0, longest > maxDimension else { return 1 }
        return Double(maxDimension) / Double(longest)
    }

    public var scaled: DisplaySize {
        DisplaySize(
            width: max(1, Int((Double(native.width) * factor).rounded())),
            height: max(1, Int((Double(native.height) * factor).rounded()))
        )
    }

    /// The native pixel under a point of the scaled view; nil outside it.
    public func toNative(x: Int, y: Int) -> (x: Int, y: Int)? {
        guard scaled.contains(x: x, y: y) else { return nil }
        return (
            min(native.width - 1, Int((Double(x) / factor).rounded())),
            min(native.height - 1, Int((Double(y) / factor).rounded()))
        )
    }

    public func toScaled(x: Int, y: Int) -> (x: Int, y: Int) {
        (
            min(scaled.width - 1, max(0, Int((Double(x) * factor).rounded()))),
            min(scaled.height - 1, max(0, Int((Double(y) * factor).rounded())))
        )
    }

    /// A distance of the scaled view, in native pixels. Keeps its sign, and a
    /// nudge of one scaled pixel moves at least one native pixel.
    public func lengthToNative(_ length: Int) -> Int {
        guard length != 0 else { return 0 }
        let value = Int((Double(length) / factor).rounded())
        return value == 0 ? (length > 0 ? 1 : -1) : value
    }

    public func lengthToScaled(_ length: Int) -> Int {
        Int((Double(length) * factor).rounded())
    }
}
