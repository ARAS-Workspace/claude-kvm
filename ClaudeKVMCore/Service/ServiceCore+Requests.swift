import Foundation

/// What an attached session may ask of its target.
extension ServiceCore {
    // MARK: - Requests of an attached session

    mutating func forward(_ method: ProtocolMethod, _ call: Call, into output: inout Output) {
        let (request, session) = (call.request, call.session)
        guard let target = sessions[session]?.target, targets[target] != nil else { return }
        switch method {
        case .status:
            output.reply(session, Wire.result(id: request.id, status(of: target, for: session, now: call.now)))
        case .reconnect:
            run(targets[target]?.machine.reconnectRequested() ?? [], on: target, into: &output)
            output.reply(session, Wire.result(id: request.id, status(of: target, for: session, now: call.now)))
        case .takeControl, .releaseControl:
            control(method, call, on: target, into: &output)
        case .getTiming:
            let timing = targets[target]?.timing.json ?? .null
            output.reply(session, Wire.result(id: request.id, .object(["timing": timing])))
        default:
            act(method, call, on: target, into: &output)
        }
    }

    private mutating func control(
        _ method: ProtocolMethod, _ call: Call, on target: String, into output: inout Output
    ) {
        let (request, session, now) = (call.request, call.session, call.now)
        guard var state = targets[target] else { return }
        let before = state.arbiter.controller
        let failure: ProtocolError? = nil
        if method == .takeControl {
            if case .pending = state.arbiter.takeControl(by: session, now: now) {
                // Answered when the controller's gesture ends; see `jobFinished`.
                if let waiting = state.waitingTake, waiting.session != session {
                    let error = ProtocolError(.controlTimeout, "Another session asked for control after this one.")
                    output.reply(waiting.session, Wire.failure(id: waiting.request, error))
                }
                state.waitingTake = WaitingTake(session: session, request: request.id)
                targets[target] = state
                output.takeovers.append(Takeover(target: target, after: state.arbiter.takeoverWait))
                return
            }
        } else if state.arbiter.release(by: session, now: now), let taker = state.arbiter.controller {
            // A take_control was waiting for this: it is answered now.
            grant(&state, to: taker, into: &output)
        }
        targets[target] = state
        if let failure {
            output.reply(session, Wire.failure(id: request.id, failure))
        } else {
            let role = state.arbiter.role(of: session).rawValue
            output.reply(session, Wire.result(id: request.id, .object(["controller": .string(role)])))
        }
        if state.arbiter.controller != before { announceControl(of: target, except: session, into: &output) }
    }

    /// Everything that acts on the target itself. In order: the target must be
    /// connected, the request must be valid for its display, and for input the
    /// session must be, or become, the controller. Only then is it handed over
    /// as a job; an invalid request never takes control.
    private mutating func act(
        _ method: ProtocolMethod, _ call: Call, on target: String, into output: inout Output
    ) {
        let (request, session, now) = (call.request, call.session, call.now)
        guard var state = targets[target] else { return }
        if method != .configure {
            guard case .connected(let width, let height) = state.machine.state else {
                run(targets[target]?.machine.requestArrived() ?? [], on: target, into: &output)
                output.reply(session, Wire.failure(id: request.id, notConnected(target)))
                return
            }
            let display = DisplaySize(width: width, height: height)
            if let error = RequestValidation.check(method, params: request.params, display: display) {
                output.reply(session, Wire.failure(id: request.id, error))
                return
            }
        }
        if method == .configure {
            // Checked before control is asked for: an invalid request takes nothing.
            var trial = state.timing
            if case .failure(let error) = trial.apply(request.params) {
                output.reply(session, Wire.failure(id: request.id, error))
                return
            }
        }
        let needsControl = method.needsControl(params: request.params)
        if needsControl {
            let before = state.arbiter.controller
            if case .denied(let idle) = state.arbiter.beginInput(from: session, now: now) {
                let error = ProtocolError(
                    .notController, "Another session controls this target.",
                    data: ["idle_ms": .int(Int(idle * 1000)), "busy": .bool(state.arbiter.gestureInProgress)]
                )
                output.reply(session, Wire.failure(id: request.id, error))
                return
            }
            targets[target] = state
            if state.arbiter.controller != before { announceControl(of: target, except: session, into: &output) }
        }
        if method == .configure {
            configure(call, on: target, into: &output)
            return
        }
        let job = Job(
            id: nextJob, target: target, method: method, params: request.params, timing: state.timing.timing
        )
        nextJob += 1
        pendingJobs[job.id] = PendingJob(
            session: session, request: request.id, target: target, isInput: needsControl
        )
        output.jobs.append(job)
    }

    /// `configure` changes the timing of the target for every session.
    private mutating func configure(_ call: Call, on target: String, into output: inout Output) {
        guard var state = targets[target] else { return }
        let outcome = state.timing.apply(call.request.params)
        targets[target] = state
        switch outcome {
        case .failure(let error):
            output.reply(call.session, Wire.failure(id: call.request.id, error))
        case .success(let names):
            let timing = state.timing.json
            let result: JSONValue = .object(["changed": .array(names.map(JSONValue.string)), "timing": timing])
            output.reply(call.session, Wire.result(id: call.request.id, result))
            for other in state.sessions.sorted() where other != call.session {
                output.reply(other, Wire.notification("timing_changed", .object(["timing": timing])))
            }
        }
        endInput(of: call.session, on: target, now: call.now, into: &output)
    }

    /// The job `id` is done: its session gets the answer, and for input the
    /// gesture ends, which is when a waiting `take_control` is granted.
    public mutating func jobFinished(
        _ id: UInt64, _ result: Result<JSONValue, ProtocolError>, now: TimeInterval
    ) -> Output {
        var output = Output()
        guard let job = pendingJobs.removeValue(forKey: id) else { return output }
        if sessions[job.session] != nil {
            switch result {
            case .success(let value): output.reply(job.session, Wire.result(id: job.request, value))
            case .failure(let error): output.reply(job.session, Wire.failure(id: job.request, error))
            }
        }
        if job.isInput { endInput(of: job.session, on: job.target, now: now, into: &output) }
        return output
    }

    private mutating func endInput(
        of session: Session, on target: String, now: TimeInterval, into output: inout Output
    ) {
        guard var state = targets[target] else { return }
        let taker = state.arbiter.endInput(from: session, now: now)
        if let taker { grant(&state, to: taker, into: &output) }
        targets[target] = state
        if let taker { announceControl(of: target, except: taker, into: &output) }
    }

    /// A `take_control` has waited its ten seconds for a gesture to end. Control
    /// moves now; the gesture is cut at its next step, where nothing is held down.
    public mutating func takeoverTimerFired(target: String, now: TimeInterval) -> Output {
        var output = Output()
        guard var state = targets[target], let previous = state.arbiter.controller,
              let taker = state.arbiter.forceTakeover(now: now) else { return output }
        grant(&state, to: taker, into: &output)
        targets[target] = state
        announceControl(of: target, except: taker, into: &output)
        output.cancels = pendingJobs.filter { $0.value.target == target && $0.value.session == previous }
            .filter(\.value.isInput).map(\.key).sorted()
        return output
    }

    /// Answers the `take_control` that was waiting, now that control has moved.
    func grant(_ state: inout TargetState, to taker: Session, into output: inout Output) {
        guard let waiting = state.waitingTake, waiting.session == taker else { return }
        state.waitingTake = nil
        output.reply(taker, Wire.result(id: waiting.request, .object(["controller": "self"])))
    }

    mutating func run(_ actions: [ConnectionMachine.Action], on target: String, into output: inout Output) {
        output.actions += actions.map { TargetAction(target: target, action: $0) }
    }
}
