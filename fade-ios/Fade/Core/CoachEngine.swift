import Foundation

public enum CoachPhase: String, Codable, Sendable {
    case ready, running, paused, finished
}

public enum CuePriority: Int, Codable, Sendable, Comparable {
    case progress = 0, step = 1, alert = 2, critical = 3
    public static func < (a: CuePriority, b: CuePriority) -> Bool { a.rawValue < b.rawValue }
}

/// One timeline entry of a session. Stored on the device and uploaded to
/// Supabase (fade_session_events).
public struct SessionEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var tMs: Int
    public var kind: String
    public var name: String
    public var stepIndex: Int?
    public var zone: String?
    public var payload: [String: String]

    public init(id: UUID = UUID(), tMs: Int, kind: String, name: String, stepIndex: Int? = nil, zone: String? = nil, payload: [String: String] = [:]) {
        self.id = id; self.tMs = tMs; self.kind = kind; self.name = name
        self.stepIndex = stepIndex; self.zone = zone; self.payload = payload
    }
}

public enum CoachEffect: Equatable, Sendable {
    /// Play a cue now. `interrupt` cuts off whatever is playing.
    case cue(id: String, priority: CuePriority, interrupt: Bool)
    case stepChanged(index: Int)
    case finished
    case log(SessionEvent)
}

public enum CoachCommand: Equatable, Sendable {
    case start
    case next
    case back
    case pause
    case resume
    case finish
    case markZoneDone(HeadZone)
    case flagIssue(note: String, zone: HeadZone?)
}

/// Where the clipper position came from.
public enum ClipperSource: String, Codable, Sendable {
    case tag, hand
}

/// One processed camera frame, already converted into head coordinates.
public struct TrackingObservation: Sendable {
    public var t: Double
    /// Head pose in camera coordinates, if the head was found.
    public var headPose: Pose?
    /// Clipper position in head coordinates, if seen.
    public var clipper: Vec3?
    public var clipperSource: ClipperSource?

    public init(t: Double, headPose: Pose?, clipper: Vec3?, clipperSource: ClipperSource? = nil) {
        self.t = t; self.headPose = headPose; self.clipper = clipper; self.clipperSource = clipperSource
    }
}

public enum StepOutcome: String, Codable, Sendable {
    case pending, done, unverified, partial
}

public struct StepRecord: Codable, Equatable, Sendable {
    public var stepID: String
    public var zone: HeadZone
    public var guardSize: String
    public var seconds: Double
    public var passes: Int
    public var outcome: StepOutcome
}

/// What the UI, the remote device and the voice coach see.
public struct CoachSnapshot: Codable, Equatable, Sendable {
    public var templateID: String
    public var templateName: String
    public var phase: CoachPhase
    public var stepIndex: Int
    public var stepCount: Int
    public var step: TemplateStep?
    public var passesDone: Int
    public var passesLeft: Int
    public var stepComplete: Bool
    public var coverage: [String: ZoneCoverage]
    public var elapsedSeconds: Double
    public var stepSeconds: Double
    public var headTracked: Bool
    public var clipperTracked: Bool
    public var lastAlert: String?
}

/// Deterministic coach: a pure state machine with no I/O and no LLM. The
/// vision pipeline feeds it observations and button presses; it returns
/// effects (cues to play, events to log) synchronously, so cues can be
/// scheduled within the same frame they were detected in.
public struct CoachEngine: Sendable {
    public let template: CutTemplate
    public var thresholds: MotionThresholds {
        didSet {
            headMonitor.thresholds = thresholds
            speedMonitor.thresholds = thresholds
        }
    }

    public private(set) var phase: CoachPhase = .ready
    public private(set) var stepIndex = 0
    public private(set) var coverage = CoverageMap()
    public private(set) var steps: [StepRecord]
    public private(set) var clock = 0.0
    public private(set) var activeSeconds = 0.0
    public private(set) var cueCount = 0
    public private(set) var motionAlertCount = 0
    public private(set) var speedAlertCount = 0
    public private(set) var earAlertCount = 0
    public private(set) var issueCount = 0
    public private(set) var lastAlert: String?
    public private(set) var headTracked = false
    public private(set) var clipperTracked = false

    private var stepComplete: [Bool]
    private var passCounter: PassCounter
    private var headMonitor: HeadMotionMonitor
    private var speedMonitor: ClipperSpeedMonitor
    private var lastCueAt: [String: Double] = [:]
    private var lastAlertAt = -100.0
    private var lastObservationT: Double?
    private var wasNearEar: HeadZone?
    private var lastClipperSeenAt: Double?
    private var trackingLostAnnounced = false
    private var startedAt = 0.0

    /// Minimum seconds between repeats of the same alert cue.
    public static let cooldowns: [String: Double] = [
        "slow_down": 4, "hold_still": 3, "ear_zone": 8, "tracking_lost": 15, "zone_not_visible": 12,
    ]
    /// Minimum seconds between any two alert cues.
    public static let alertGap = 1.0
    /// Seconds without seeing the clipper (while running) before "tracking lost".
    public static let trackingLostAfter = 8.0

    public init(template: CutTemplate, thresholds: MotionThresholds = MotionThresholds()) {
        self.template = template
        self.thresholds = thresholds
        steps = template.steps.map {
            StepRecord(stepID: $0.id, zone: $0.zone, guardSize: $0.guardSize, seconds: 0, passes: 0, outcome: .pending)
        }
        stepComplete = Array(repeating: false, count: template.steps.count)
        let first = template.steps[0]
        passCounter = PassCounter(zone: first.zone, direction: first.direction)
        headMonitor = HeadMotionMonitor(thresholds: thresholds)
        speedMonitor = ClipperSpeedMonitor(thresholds: thresholds)
    }

    public var currentStep: TemplateStep { template.steps[stepIndex] }
    public var passesDone: Int { steps[stepIndex].passes }
    public var passesLeft: Int { max(0, currentStep.passes - passesDone) }
    public var isStepComplete: Bool { stepComplete[stepIndex] }

    // MARK: Clock

    private mutating func advanceClock(to t: Double) {
        let dt = max(0, t - clock)
        if phase == .running {
            steps[stepIndex].seconds += dt
            activeSeconds += dt
        }
        clock = max(clock, t)
    }

    private func ms(_ t: Double) -> Int { Int((t * 1000).rounded()) }

    private func event(_ kind: String, _ name: String, zone: HeadZone? = nil, payload: [String: String] = [:]) -> CoachEffect {
        .log(SessionEvent(tMs: ms(clock), kind: kind, name: name, stepIndex: stepIndex, zone: zone?.rawValue, payload: payload))
    }

    private mutating func cue(_ id: String, _ priority: CuePriority, interrupt: Bool = false) -> [CoachEffect] {
        cueCount += 1
        lastCueAt[id] = clock
        return [.cue(id: id, priority: priority, interrupt: interrupt),
                event("cue", id, zone: currentStep.zone)]
    }

    /// Gated alert cue: respects per-cue cooldowns and the global alert gap.
    private mutating func alert(_ id: String, kind: String, zone: HeadZone? = nil) -> [CoachEffect] {
        let cd = Self.cooldowns[id] ?? 3
        if let last = lastCueAt[id], clock - last < cd { return [] }
        if clock - lastAlertAt < Self.alertGap { return [] }
        lastAlertAt = clock
        lastAlert = id
        var out = cue(id, .alert, interrupt: true)
        out.append(event(kind, id, zone: zone))
        return out
    }

    private mutating func stepCues() -> [CoachEffect] {
        var out: [CoachEffect] = []
        for (i, c) in currentStep.cues.enumerated() {
            out += cue(c, .step, interrupt: i == 0)
        }
        return out
    }

    private mutating func enterStep(_ index: Int) -> [CoachEffect] {
        stepIndex = index
        let s = currentStep
        passCounter = PassCounter(zone: s.zone, direction: s.direction, passes: steps[index].passes)
        speedMonitor.reset()
        var out: [CoachEffect] = [.stepChanged(index: index),
                                  event("step", s.id, zone: s.zone, payload: ["guard": s.guardSize, "direction": s.direction.rawValue])]
        out += stepCues()
        return out
    }

    /// Closes the current step when the cutter moves on.
    private mutating func closeCurrentStep() -> [CoachEffect] {
        let s = currentStep
        if stepComplete[stepIndex] {
            steps[stepIndex].outcome = .done
            return []
        }
        let state = coverage.closeManually(s.zone, minCoverage: s.done.minCoverage, minPasses: s.done.minPasses)
        switch state {
        case .done:
            steps[stepIndex].outcome = .done
            return []
        case .unverified:
            steps[stepIndex].outcome = .unverified
            return [event("zone", "unverified", zone: s.zone)]
        default:
            steps[stepIndex].outcome = .partial
            return [event("zone", "partial", zone: s.zone)]
        }
    }

    // MARK: Commands

    public mutating func handle(_ command: CoachCommand, at t: Double) -> [CoachEffect] {
        advanceClock(to: t)
        switch command {
        case .start:
            guard phase == .ready else { return [] }
            phase = .running
            startedAt = t
            var out = [event("session", "start")]
            out += cue("session_start", .step, interrupt: true)
            out += enterStep(0)
            return out

        case .next:
            guard phase == .running || phase == .paused else { return [] }
            if phase == .paused { phase = .running }
            var out = closeCurrentStep()
            if steps[stepIndex].outcome == .unverified {
                out += cue("step_unverified", .progress, interrupt: true)
            }
            if stepIndex + 1 < template.steps.count {
                out += enterStep(stepIndex + 1)
            } else {
                out += finishSession()
            }
            return out

        case .back:
            guard phase == .running || phase == .paused, stepIndex > 0 else { return [] }
            if phase == .paused { phase = .running }
            var out = cue("back_step", .step, interrupt: true)
            out += enterStep(stepIndex - 1)
            stepComplete[stepIndex] = false
            steps[stepIndex].outcome = .pending
            return out

        case .pause:
            guard phase == .running else { return [] }
            phase = .paused
            lastObservationT = nil
            headMonitor.reset()
            speedMonitor.reset()
            var out = [event("pause", "pause")]
            out += cue("paused", .critical, interrupt: true)
            return out

        case .resume:
            guard phase == .paused else { return [] }
            phase = .running
            var out = [event("resume", "resume")]
            out += cue("resumed", .critical, interrupt: true)
            return out

        case .finish:
            guard phase != .finished, phase != .ready else { return [] }
            return closeCurrentStep() + finishSession()

        case .markZoneDone(let zone):
            guard phase == .running || phase == .paused else { return [] }
            let s = template.steps.first { $0.zone == zone } ?? currentStep
            let state = coverage.closeManually(zone, minCoverage: s.done.minCoverage, minPasses: 0)
            var out = [event("zone", state == .done ? "marked_done" : "marked_unverified", zone: zone)]
            if zone == currentStep.zone, state == .done, !stepComplete[stepIndex] {
                stepComplete[stepIndex] = true
            }
            if state != .done { out += cue("zone_not_visible", .progress, interrupt: false) }
            return out

        case .flagIssue(let note, let zone):
            issueCount += 1
            return [event("issue", "flag", zone: zone, payload: ["note": String(note.prefix(500))])]
        }
    }

    private mutating func passCompleted(_ s: TemplateStep) -> [CoachEffect] {
        steps[stepIndex].passes = passCounter.passes
        coverage.setPasses(coverage[s.zone].passes + 1, for: s.zone)
        var out = [event("pass", "pass", zone: s.zone, payload: ["count": String(passCounter.passes)])]
        if !stepComplete[stepIndex] {
            let left = s.passes - passCounter.passes
            if left == 2 { out += cue("two_passes_left", .progress) }
            if left == 1 { out += cue("one_pass_left", .progress) }
        }
        return out
    }

    private mutating func finishSession() -> [CoachEffect] {
        phase = .finished
        var out = cue("session_complete", .critical, interrupt: true)
        out.append(event("session", "finish"))
        out.append(.finished)
        return out
    }

    // MARK: Observations

    public mutating func process(_ o: TrackingObservation) -> [CoachEffect] {
        advanceClock(to: o.t)
        headTracked = o.headPose != nil
        clipperTracked = o.clipper != nil
        guard phase == .running else { return [] }
        let dtVis = lastObservationT.map { min(0.2, max(0, o.t - $0)) } ?? 0
        lastObservationT = o.t
        var out: [CoachEffect] = []

        // 1. Head motion -> "hold still"
        if let head = o.headPose {
            coverage.markVisible(CoverageMap.visibleZones(headInCamera: head), dt: dtVis)
            if headMonitor.update(t: o.t, headPose: head) {
                motionAlertCount += 1
                out += alert("hold_still", kind: "motion_alert")
            }
        }

        let s = currentStep
        if let p = o.clipper {
            lastClipperSeenAt = o.t
            trackingLostAnnounced = false
            let zone = coverage.record(sample: p)

            // 2. Ear proximity -> "ear zone" (rising edge)
            let ear = HeadModel.nearEar(p)
            if let ear, ear != wasNearEar {
                earAlertCount += 1
                out += alert("ear_zone", kind: "ear_alert", zone: ear)
            }
            wasNearEar = ear

            // 3. Clipper speed -> "slow down" (only on the head)
            if zone != nil, speedMonitor.update(t: o.t, position: p) {
                speedAlertCount += 1
                out += alert("slow_down", kind: "speed_alert", zone: zone)
            }

            // 4. Pass counting for the current step
            if passCounter.update(t: o.t, position: p, zone: zone) { out += passCompleted(s) }
        } else {
            // A stroke usually ends when the clipper leaves view: count it here too.
            if passCounter.update(t: o.t, position: nil, zone: nil) { out += passCompleted(s) }
            wasNearEar = nil
            let seen = lastClipperSeenAt ?? startedAt
            if o.t - seen > Self.trackingLostAfter, !trackingLostAnnounced, o.headPose != nil {
                trackingLostAnnounced = true
                out += alert("tracking_lost", kind: "tracking")
            }
        }

        // 5. Step done criteria
        if !stepComplete[stepIndex] {
            let fractionOK = coverage[s.zone].fraction >= s.done.minCoverage
            let passesOK = steps[stepIndex].passes >= s.done.minPasses
            if fractionOK && passesOK && coverage.isVerifiable(s.zone) {
                stepComplete[stepIndex] = true
                coverage.evaluate(zone: s.zone, minCoverage: s.done.minCoverage, minPasses: 0)
                out.append(event("step_complete", s.id, zone: s.zone))
                out += cue("step_complete", .progress)
            }
        }
        return out
    }

    // MARK: Snapshot

    public func snapshot() -> CoachSnapshot {
        CoachSnapshot(
            templateID: template.id,
            templateName: template.name,
            phase: phase,
            stepIndex: stepIndex,
            stepCount: template.steps.count,
            step: currentStep,
            passesDone: passesDone,
            passesLeft: passesLeft,
            stepComplete: isStepComplete,
            coverage: Dictionary(uniqueKeysWithValues: coverage.zones.map { ($0.key.rawValue, $0.value) }),
            elapsedSeconds: activeSeconds,
            stepSeconds: steps[stepIndex].seconds,
            headTracked: headTracked,
            clipperTracked: clipperTracked,
            lastAlert: lastAlert
        )
    }
}
