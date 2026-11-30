import ClaudeKVMCore
import Foundation

extension InputController {

    /// Teleport. Single pointerEvent, no wait.
    func mouseMove(x: Int, y: Int) async throws {
        try await vnc.sendMouseEvent(x: x, y: y, buttonMask: 0)
        cursorX = x
        cursorY = y
    }

    /// Move + settle wait for hover recognition.
    func mouseHover(x: Int, y: Int) async throws {
        try await mouseMove(x: x, y: y)
        usleep(timing.hoverSettleUs)
    }

    /// Relative cursor nudge from current position.
    func mouseNudge(dx: Int, dy: Int) async throws {
        // Kept on the display: a cursor recorded beyond its edge would be
        // where the next crop is taken, and no pointer event can name it.
        let newX = min(max(0, cursorX + dx), max(0, vnc.framebufferWidth - 1))
        let newY = min(max(0, cursorY + dy), max(0, vnc.framebufferHeight - 1))
        try await mouseMove(x: newX, y: newY)
    }
}
