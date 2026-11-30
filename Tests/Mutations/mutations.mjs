// Each mutation takes one fix back and names the tests that must then fail. A fix whose mutation survives is
// not held by any test. `edits` are exact texts in the source; a text that is gone means the mutation is stale
// and has to be written again, which the runner reports as an error rather than a pass.
//
//   unit: XCTest methods, as Class/method
//   suite: an end-to-end suite of Tests/EndToEnd, run against a Release build of the mutated source
export const mutations = [
  {
    id: 'read-timeout',
    guards: 'a target that accepts the connection and says nothing fails the handshake instead of hanging',
    edits: [{ file: 'ClaudeKVM-Daemon/VNC/VNCBridge.swift',
      find: 'newClient.pointee.readTimeout = UInt32(config.readTimeout)', replace: 'newClient.pointee.readTimeout = 0' }],
    suite: 'outage-check',
  },
  {
    id: 'lost-before-first-frame',
    guards: 'a connection that goes before its first frame is a failed attempt, not a connected target',
    edits: [
      { file: 'ClaudeKVM-Daemon/VNC/VNCBridge.swift',
        find: 'guard isRunning.withLock({ $0 }) else {\n            throw VNCError.messageLoopFailed', replace: 'guard true else {\n            throw VNCError.messageLoopFailed' },
      { file: 'ClaudeKVM-Daemon/ConnectionRunner.swift',
        find: 'guard bridge.connectionState.isConnected, width > 0, height > 0 else {', replace: 'guard true else {' },
      { file: 'ClaudeKVM-Daemon/ConnectionRunner.swift',
        find: 'if !bridge.connectionState.isConnected {\n                    _ = forget', replace: 'if false {\n                    _ = forget' },
    ],
    suite: 'outage-check',
  },
  {
    id: 'lost-is-not-a-refused-password',
    guards: 'a target that leaves after the handshake is retried, not reported as a refused password',
    edits: [{ file: 'ClaudeKVM-Daemon/TargetConnection.swift', find: 'return .failure(.lost)', replace: 'return .failure(.authentication)' }],
    suite: 'outage-check',
  },
  {
    id: 'attempt-numbering',
    guards: 'an attempt of a target\'s earlier life is not taken for the current one',
    edits: [{ file: 'ClaudeKVM-Daemon/ConnectionRunner.swift',
      find: 'lastAttempt += 1\n            targets[target, default: Target()].attempt = lastAttempt\n            return lastAttempt',
      replace: 'targets[target, default: Target()].attempt += 1\n            return targets[target]?.attempt ?? 0' }],
    suite: 'outage-check',
  },
  {
    id: 'clipboard-in-trace',
    guards: 'the trace never holds what was copied on the target',
    edits: [{ file: 'ClaudeKVM-Daemon/VNC/VNCCallbacks.swift',
      find: 'owner.log("Clipboard: \\(len) byte(s) from the target")',
      replace: 'owner.log("Clipboard: \\(len) byte(s) from the target \\(text.map { String(cString: $0) } ?? "")")' }],
    suite: 'outage-check',
  },
  {
    id: 'write-limit',
    guards: 'a client that stops reading its socket does not stop the service for the others',
    edits: [{ file: 'ClaudeKVMCore/Transport/SocketServer.swift', find: 'UnixSocket.limitWrites(descriptor, to: writeTimeout)', replace: '_ = writeTimeout' }],
    unit: ['SocketServerTests/testAClientThatStopsReadingIsDroppedAndTheOthersAreServed'],
  },
  {
    id: 'write-limit-once',
    guards: 'a session that takes nothing is given up on after the write limit, not after twice the limit',
    edits: [{ file: 'ClaudeKVMCore/Transport/UnixSocket.swift', find: 'if let limit, count < asked, ProcessInfo.processInfo.systemUptime - began >= limit * 0.9 { return false }', replace: '_ = (limit, asked, began)' }],
    unit: ['SocketServerTests/testAPeerThatTakesNothingIsGivenUpOnAfterTheLimitNotTwiceTheLimit'],
  },
  {
    id: 'probe-stands-alone',
    guards: 'the question that asks whether a still target is alive is not displaced by a request for changes',
    edits: [{ file: 'ClaudeKVM-Daemon/VNC/VNCBridge.swift', find: 'if !liveness.isAwaitingAnswer { requestUpdates(client) }', replace: 'requestUpdates(client)' }],
    suite: 'serve-vnc-check',
  },
  {
    id: 'log-trimmed-while-running',
    guards: 'a service that never restarts keeps trimming its log',
    edits: [{ file: 'ClaudeKVMCore/Agent/ServiceLog.swift', find: 'timer.schedule(deadline: .now() + interval, repeating: interval)', replace: 'timer.schedule(deadline: .now() + interval, repeating: .never)' }],
    unit: ['ServiceLogTests/testARunningServiceTrimsItsLogAgainAndAgain'],
  },
  {
    id: 'clear-keeps-the-file',
    guards: 'emptying the log keeps the file the running service writes to',
    edits: [{ file: 'ClaudeKVMCore/Agent/ServiceLog.swift', find: 'return (try? handle.truncate(atOffset: 0)) != nil', replace: 'return (try? FileManager.default.removeItem(at: url)) != nil' }],
    unit: ['ServiceLogTests/testClearEmptiesTheLogAndKeepsTheFile'],
  },
  {
    id: 'gesture-of-several-inputs',
    guards: 'control moves when the last of a session\'s inputs has finished, not the first',
    edits: [{ file: 'ClaudeKVMCore/Connection/ControlArbiter.swift',
      find: 'return inputsRunning == 0 ? handOver(now: now) : nil', replace: 'inputsRunning = 0\n        return handOver(now: now)' }],
    unit: ['ControlArbiterTests/testAGestureOfSeveralInputsEndsWithTheLastOfThem', 'ServiceReviewTests/testControlMovesOnlyWhenTheLastOfSeveralInputsHasFinished'],
  },
  {
    id: 'read-only-queue',
    guards: 'a queue that only waits and looks neither needs nor takes control',
    edits: [{ file: 'ClaudeKVMCore/Wire/ProtocolMethod.swift',
      find: 'guard self == .batch else { return kind == .input }', replace: 'if kind == .input { return true }' }],
    unit: ['ServiceReviewTests/testAQueueThatOnlyWaitsNeedsNoControl', 'ServiceReviewTests/testWaitingDoesNotMakeASessionTheController'],
  },
  {
    id: 'queue-steps',
    guards: 'a queue is refused whole when a step is not carried out on the target',
    edits: [{ file: 'ClaudeKVMCore/Wire/ProtocolMethod.swift',
      find: 'case .status, .reconnect, .getTiming, .configure, .batch:\n            false', replace: 'case .batch:\n            false' }],
    unit: ['ServiceReviewTests/testAQueueIsRefusedWholeWhenAStepIsNotAnAction'],
  },
  {
    id: 'nudge-bound-service',
    guards: 'the service refuses a nudge longer than the display',
    edits: [{ file: 'ClaudeKVMCore/Wire/RequestValidation.swift', find: '(-limit...limit).contains(value) else {', replace: 'value > Int.min, limit > 0 else {' }],
    unit: ['ServiceReviewTests/testANudgeLongerThanTheDisplayIsRefused'],
  },
  {
    id: 'nudge-bound-mcp',
    guards: 'the MCP server refuses a nudge too large to scale before it scales it',
    edits: [{ file: 'ClaudeKVMCore/MCP/MCPSession+Tools.swift', find: 'guard abs(dx) <= limit, abs(dy) <= limit else {', replace: 'guard limit > 0 else {' }],
    unit: ['MCPSessionToolTests/testANudgeTooLargeToScaleIsRefusedBeforeItIsScaled'],
  },
  {
    id: 'failure-wording-service',
    guards: 'a failure without a code of its own reaches sessions with its wording',
    edits: [
      { file: 'ClaudeKVMCore/Service/ServiceCore+Connection.swift',
        find: '"reason_detail": machine.lastFailure?.detail.map(JSONValue.string) ?? .null', replace: '"reason_detail": .null' },
      { file: 'ClaudeKVMCore/Service/ServiceCore.swift',
        find: '"reason_detail": state.machine.lastFailure?.detail.map(JSONValue.string) ?? .null', replace: '"reason_detail": .null' },
    ],
    unit: ['ServiceReviewTests/testAFailureWithoutACodeOfItsOwnSaysWhatHappened'],
  },
  {
    id: 'failure-wording-status',
    guards: 'status shows the wording of a failure rather than "internal"',
    edits: [{ file: 'ClaudeKVMCore/MCP/MCPSession+Results.swift',
      find: 'status["reason_detail"]?.stringValue ?? Self.reasons[reason] ?? reason', replace: 'Self.reasons[reason] ?? reason' }],
    unit: ['MCPSessionToolTests/testStatusSaysInWordsWhatHasNoCode'],
  },
  {
    id: 'release-answers-the-waiter',
    guards: 'release_control answers the take_control that waited for it',
    edits: [{ file: 'ClaudeKVMCore/Service/ServiceCore+Requests.swift',
      find: '// A take_control was waiting for this: it is answered now.\n            grant(&state, to: taker, into: &output)',
      replace: '_ = taker' }],
    unit: ['ServiceReviewTests/testReleasingControlAnswersTheSessionThatWaitedForIt'],
  },
  {
    id: 'invalid-configure',
    guards: 'an invalid configure takes no control',
    edits: [{ file: 'ClaudeKVMCore/Service/ServiceCore+Requests.swift',
      find: 'if case .failure(let error) = trial.apply(request.params) {', replace: 'if false, case .failure(let error) = trial.apply(request.params) {' }],
    unit: ['ServiceReviewTests/testAnInvalidConfigureTakesNoControl'],
  },
];
