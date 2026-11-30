import ClaudeKVMCore
import Foundation

/// Carries out the requests of protocol v2 on one connected target. Every
/// request has been checked by the service: the parameters it needs are
/// there, and coordinates are inside the display and in its own pixels.
final class TargetExecutor: @unchecked Sendable {
    private let bridge: VNCBridge
    private let input: InputController
    /// The frame `diff_check` compares against; shared by the target's sessions.
    private var baseline: Data?
    private let settle = FrameSettle()
    /// When input was last sent, on the system uptime clock.
    private var lastInput: TimeInterval?
    /// When the whole screen was last asked for again.
    private var lastRefresh: TimeInterval = 0

    init(bridge: VNCBridge) {
        self.bridge = bridge
        self.input = InputController(vnc: bridge)
    }

    func run(_ job: ServiceCore.Job) async -> Result<JSONValue, ProtocolError> {
        input.timing = job.timing
        do {
            return .success(try await perform(job.method, job.params))
        } catch let error as ProtocolError {
            return .failure(error)
        } catch VNCError.notConnected {
            return .failure(ProtocolError(.notConnected, "The connection to the target was lost."))
        } catch is CancellationError {
            return .failure(Self.interrupted)
        } catch {
            return .failure(ProtocolError(.internal, error.localizedDescription))
        }
    }

    /// What a gesture is told when another session took control and it was
    /// stopped at a step, with nothing held down.
    private static let interrupted = ProtocolError(
        .notController, "Another session took control before this finished; it was stopped.",
        data: ["interrupted": .bool(true)]
    )

    private func perform(_ method: ProtocolMethod, _ params: JSONValue) async throws -> JSONValue {
        switch method {
        case .screenshot, .cursorCrop, .detectElements, .diffCheck, .setBaseline:
            return try await screen(method, params)
        case .mouseMove, .hover, .nudge, .mouseClick, .mouseDoubleClick, .mouseDrag, .scroll:
            return try await mouse(method, params)
        case .keyTap, .keyCombo, .keyType, .paste:
            return try await keyboard(method, params)
        case .wait:
            try await Task.sleep(nanoseconds: UInt64(params["ms"]?.intValue ?? 0) * 1_000_000)
            return .object([:])
        case .batch:
            return try await batch(params["steps"]?.arrayValue ?? [])
        default:
            throw ProtocolError(.internal, "\(method.rawValue) is not carried out on the target.")
        }
    }

    // MARK: - Screen

    /// A copy of the framebuffer, taken once it holds a whole frame and, after
    /// recent input, once the target has shown what that input did.
    private func frame() async throws -> Frame {
        await bridge.waitForFullFrame(timeout: 3)
        while settle.shouldWait(
            now: ProcessInfo.processInfo.systemUptime, lastInput: lastInput, lastUpdate: bridge.lastUpdateTime
        ) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // The first look after input does not trust the updates it was sent.
        if let lastInput, lastInput > lastRefresh {
            lastRefresh = ProcessInfo.processInfo.systemUptime
            guard await bridge.refreshFullFrame(timeout: 3) else {
                // Better no picture than the one from before the input.
                throw ProtocolError(.timeout, "The target did not send its screen; it may have stopped answering.")
            }
        }
        guard let frame = bridge.withFramebuffer({ Frame(pixels: Data($0), width: $1, height: $2) }) else {
            throw VNCError.notConnected
        }
        return frame
    }

    private func screen(_ method: ProtocolMethod, _ params: JSONValue) async throws -> JSONValue {
        let frame = try await frame()
        switch method {
        case .screenshot:
            guard let image = frame.image(),
                  let encoded = Frame.encode(image, maxDimension: params["max_dimension"]?.intValue) else {
                throw ProtocolError(.internal, "The frame could not be encoded.")
            }
            return .object([
                "image": .string(encoded.png.base64EncodedString()),
                "width": .int(encoded.width), "height": .int(encoded.height),
                "native_width": .int(frame.width), "native_height": .int(frame.height)
            ])
        case .cursorCrop:
            return try cursorCrop(frame, params)
        case .detectElements:
            return .object(["elements": .array(frame.textElements())])
        case .diffCheck:
            defer { baseline = frame.pixels }
            return .object(["changed": .bool(baseline.map { $0 != frame.pixels } ?? false)])
        default:
            baseline = frame.pixels
            return .object([:])
        }
    }

    private func cursorCrop(_ frame: Frame, _ params: JSONValue) throws -> JSONValue {
        let cursor = input.cursorPosition
        let radius = params["radius"]?.intValue ?? input.timing.cursorCropRadius
        guard let crop = frame.crop(aroundX: cursor.x, y: cursor.y, radius: radius),
              let encoded = Frame.encode(crop.image, maxDimension: params["max_dimension"]?.intValue) else {
            throw ProtocolError(.internal, "The frame could not be cropped.")
        }
        return .object([
            "image": .string(encoded.png.base64EncodedString()),
            "image_width": .int(encoded.width), "image_height": .int(encoded.height),
            "x": .int(cursor.x), "y": .int(cursor.y),
            "left": .int(Int(crop.box.minX)), "top": .int(Int(crop.box.minY)),
            "width": .int(Int(crop.box.width)), "height": .int(Int(crop.box.height))
        ])
    }

    // MARK: - Mouse

    private func mouse(_ method: ProtocolMethod, _ params: JSONValue) async throws -> JSONValue {
        defer { lastInput = ProcessInfo.processInfo.systemUptime }
        let x = params["x"]?.intValue ?? 0
        let y = params["y"]?.intValue ?? 0
        switch method {
        case .mouseMove:
            try await input.mouseMove(x: x, y: y)
        case .hover:
            try await input.mouseHover(x: x, y: y)
        case .mouseClick:
            let button: MouseButton = ["right": .right, "middle": .middle][params["button"]?.stringValue ?? ""] ?? .left
            try await input.mouseClick(x: x, y: y, button: button)
        case .mouseDoubleClick:
            try await input.mouseDoubleClick(x: x, y: y)
        case .mouseDrag:
            try await input.mouseDrag(
                fromX: x, fromY: y, toX: params["toX"]?.intValue ?? x, toY: params["toY"]?.intValue ?? y
            )
        case .scroll:
            let direction = ScrollDirection(rawValue: params["direction"]?.stringValue ?? "") ?? .down
            try await input.scroll(x: x, y: y, direction: direction, amount: params["amount"]?.intValue ?? 3)
        default:
            try await input.mouseNudge(dx: params["dx"]?.intValue ?? 0, dy: params["dy"]?.intValue ?? 0)
            return .object(["x": .int(input.cursorPosition.x), "y": .int(input.cursorPosition.y)])
        }
        return .object([:])
    }

    // MARK: - Keyboard

    private func keyboard(_ method: ProtocolMethod, _ params: JSONValue) async throws -> JSONValue {
        defer { lastInput = ProcessInfo.processInfo.systemUptime }
        let text = params["text"]?.stringValue ?? ""
        switch method {
        case .keyTap:
            try await input.keyTap(namedKeyToKeysym(params["key"]?.stringValue ?? "") ?? 0)
        case .keyCombo:
            if let combo = params["key"]?.stringValue {
                try await input.keyCombo(combo)
            } else {
                let names = (params["keys"]?.arrayValue ?? []).compactMap(\.stringValue)
                try await input.keyCombo(names.compactMap(namedKeyToKeysym))
            }
        case .keyType:
            try await type(text)
        default:
            // Apple's server takes the handshake of a standard VNC client but
            // not its clipboard: the text never arrives and the paste that
            // follows inserts nothing. There the text is typed instead.
            guard bridge.isMacOS else {
                try await input.pasteText(text)
                break
            }
            try await type(text)
            return ["note": "typed: this target does not accept a pasted clipboard"]
        }
        return .object([:])
    }

    /// Types `text`. A line break is the Return key and a tab the Tab key;
    /// they have no key symbol of their own and used to be dropped.
    private func type(_ text: String) async throws {
        for character in text.replacingOccurrences(of: "\r\n", with: "\n") {
            try Task.checkCancellation()
            switch character {
            case "\n", "\r": try await input.keyTap(KeySym.returnKey)
            case "\t": try await input.keyTap(KeySym.tab)
            default: try await input.typeText(String(character))
            }
        }
    }

    // MARK: - Batch

    /// Runs the steps in order as one gesture and stops at the first that
    /// fails. Each step's outcome is in `steps`; `completed` counts successes.
    private func batch(_ steps: [JSONValue]) async throws -> JSONValue {
        var outcomes: [JSONValue] = []
        var completed = 0
        for step in steps {
            guard let method = ProtocolMethod(rawValue: step["method"]?.stringValue ?? "") else { break }
            do {
                try Task.checkCancellation()
                outcomes.append(.object(["result": try await perform(method, step["params"] ?? .object([:]))]))
                completed += 1
            } catch let error as ProtocolError {
                outcomes.append(.object(["error": error.json]))
                break
            } catch VNCError.notConnected {
                let error = ProtocolError(.notConnected, "The connection to the target was lost.")
                outcomes.append(.object(["error": error.json]))
                break
            } catch is CancellationError {
                outcomes.append(.object(["error": Self.interrupted.json]))
                break
            }
        }
        return .object(["steps": .array(outcomes), "completed": .int(completed)])
    }
}
