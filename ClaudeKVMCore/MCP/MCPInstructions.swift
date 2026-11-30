import Foundation

/// What the server tells an agent when a session starts: only what the tool
/// descriptions cannot say, because it is about how the tools go together.
/// It is sent with every session, so it is kept short.
public enum MCPInstructions {
    public static let text = """
        claude-kvm operates one remote desktop over VNC: the target of the profile this session was started \
        with. The target cannot be changed from here, and no tool takes a password.

        Looking and acting
        - Take a screenshot before you act and after. Coordinates are in the pixels of that screenshot, a scaled \
        view of the display; status and configure say its size.
        - detect_elements returns the text on screen with its boxes. Use it to find where to click instead of \
        estimating.
        - action_queue is for a sequence you are sure of. It returns no picture and stops at the first action \
        that fails.

        When the target is not connected
        - The service reconnects by itself. status says why it is not connected and when it tries next; do not \
        call reconnect in a loop.
        - A refused password and a missing Local Network permission can only be put right by the user. Say so \
        and stop.

        Sharing the target
        - Several sessions can look at one target; one at a time sends input. When another session controls it, \
        looking still works. Use take_control only when the user wants this session to take over: it cuts short \
        what the other session is doing.

        macOS targets
        - paste types the text, so the target's autocorrection may change it. Check what arrived.
        - A screen saver ends with a key press, not with the mouse. The first click on a window in the \
        background may only bring it forward.
        - Leave lock screens and password prompts to the user.
        """
}
