import Foundation

/// Maps between the scaled coordinate space Claude works in and the native
/// framebuffer. Native dimensions follow the VNC server (reconnect, resolution
/// change), so they are updated from the message loop while the command loop
/// reads them — all state is guarded by a lock.
public final class DisplayScaling: @unchecked Sendable {
    private let lock = NSLock()
    private var native: (width: Int, height: Int)
    private var scaled: (width: Int, height: Int)
    private var maxDim: Int

    public var nativeWidth: Int { lock.withLock { native.width } }
    public var nativeHeight: Int { lock.withLock { native.height } }
    public var scaledWidth: Int { lock.withLock { scaled.width } }
    public var scaledHeight: Int { lock.withLock { scaled.height } }
    public var maxDimension: Int { lock.withLock { maxDim } }

    public init(nativeWidth: Int, nativeHeight: Int, maxDimension: Int = 1280) {
        self.native = (max(1, nativeWidth), max(1, nativeHeight))
        self.maxDim = maxDimension
        self.scaled = Self.scale(native: self.native, maxDimension: maxDimension)
    }

    public func reconfigure(maxDimension: Int) {
        lock.withLock {
            maxDim = maxDimension
            scaled = Self.scale(native: native, maxDimension: maxDim)
        }
    }

    /// Adopt a new native framebuffer size. Returns true if the scaled size changed
    /// or the native size differs from what was known.
    @discardableResult
    public func updateNative(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        return lock.withLock {
            guard native.width != width || native.height != height else { return false }
            native = (width, height)
            scaled = Self.scale(native: native, maxDimension: maxDim)
            return true
        }
    }

    public func toNative(x: Int, y: Int) -> (x: Int, y: Int) {
        let (from, target) = lock.withLock { (scaled, native) }
        let sx = Double(target.width) / Double(from.width)
        let sy = Double(target.height) / Double(from.height)
        return (x: Int((Double(x) * sx).rounded()), y: Int((Double(y) * sy).rounded()))
    }

    public func toScaled(x: Int, y: Int) -> (x: Int, y: Int) {
        let (from, target) = lock.withLock { (native, scaled) }
        let sx = Double(target.width) / Double(from.width)
        let sy = Double(target.height) / Double(from.height)
        return (x: Int((Double(x) * sx).rounded()), y: Int((Double(y) * sy).rounded()))
    }

    private static func scale(
        native: (width: Int, height: Int), maxDimension: Int
    ) -> (width: Int, height: Int) {
        let ratio = min(
            Double(maxDimension) / Double(native.width),
            Double(maxDimension) / Double(native.height),
            1.0
        )
        return (
            max(1, Int((Double(native.width) * ratio).rounded())),
            max(1, Int((Double(native.height) * ratio).rounded()))
        )
    }
}
