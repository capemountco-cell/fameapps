import AVFoundation
import Combine
import FadeCore
import Foundation
import UIKit

/// Glue for one haircut: camera tracker -> coach engine -> audio cues ->
/// session log. The engine lives on the tracker's serial queue so a detected
/// event and its cue are handled in the same frame (well under 100 ms).
@MainActor
final class LiveSession: ObservableObject {
    @Published private(set) var snapshot: CoachSnapshot
    @Published private(set) var frame: TrackingFrame?
    @Published private(set) var preview: CGImage?
    @Published private(set) var fps: Double = 0
    @Published private(set) var lastCue: String?
    @Published private(set) var record: SessionRecord
    @Published var remoteConnected = false

    let template: CutTemplate
    let tracker: CameraTracker
    let client: ClientProfile?
    private let queue: DispatchQueue
    private let audio = AudioEngine.shared
    private weak var app: AppModel?

    // Owned by `queue`.
    private nonisolated(unsafe) var engine: CoachEngine
    private nonisolated(unsafe) var events: [SessionEvent] = []
    private nonisolated(unsafe) var frameTimes: [Double] = []
    private nonisolated(unsafe) var lastPublish = 0.0
    private nonisolated(unsafe) var sessionClock0: Double?

    /// Peer link for two-device mode (camera side forwards state and cues).
    var peer: PeerLink?
    var peerObserver: AnyCancellable?
    private var autosaveTimer: Timer?

    init(template: CutTemplate, client: ClientProfile?, app: AppModel) {
        let q = DispatchQueue(label: "fade.coach", qos: .userInteractive)
        let tr = CameraTracker(queue: q)
        tr.headbandMarkerSize = app.settings.headbandMarkerMM / 1000
        tr.clipperTagSize = app.settings.clipperTagMM / 1000
        tr.handFallback = app.settings.handFallback
        let e = CoachEngine(template: template, thresholds: app.settings.thresholds)
        self.queue = q
        self.tracker = tr
        self.template = template
        self.client = client
        self.app = app
        self.engine = e
        self.snapshot = e.snapshot()
        self.record = SessionRecord(clientID: client?.id, clientName: client?.name ?? "Walk-in", hairType: client?.hairType ?? "",
                                    template: template, startedAt: Date(), trackingMode: tr.mode.rawValue,
                                    deviceModel: Self.deviceModel(), appVersion: AppConfig.appVersion)
        audio.volume = Float(app.settings.cueVolume)
        tr.onFrame = { [weak self] frame, obs in self?.handleFrame(frame, obs) }
        tr.onPreview = { [weak self] img in MainActor.assumeIsolated { self?.preview = img } }
    }

    var phase: CoachPhase { snapshot.phase }

    // MARK: Camera / audio lifecycle

    func startCamera() {
        tracker.start()
        do { try audio.start() } catch { NSLog("audio start failed: \(error)") }
    }

    func stopCamera() {
        tracker.stop()
    }

    func shutdown() {
        autosaveTimer?.invalidate()
        peer?.stop()
        peerObserver = nil
        AudioEngine.shared.muted = false
        tracker.stop()
        audio.stop()
    }

    // MARK: Commands

    func send(_ command: CoachCommand) {
        queue.async { [self] in
            let t = clockNow()
            let fx = engine.handle(command, at: t)
            apply(fx)
            publish(force: true)
        }
    }

    func start() {
        record.startedAt = Date()
        queue.async { [self] in sessionClock0 = CACurrentMediaTime() }
        send(.start)
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.persist(upload: false) }
        }
    }

    /// Session-relative clock used for commands (frames carry their own).
    private nonisolated func clockNow() -> Double {
        guard let c0 = sessionClock0 else { return 0 }
        return CACurrentMediaTime() - c0
    }

    // MARK: Frame handling (on queue)

    private nonisolated func handleFrame(_ frame: TrackingFrame, _ obs: TrackingObservation) {
        var o = obs
        o.t = clockNow()
        let fx = engine.process(o)
        apply(fx)
        frameTimes.append(CACurrentMediaTime())
        if frameTimes.count > 30 { frameTimes.removeFirst(frameTimes.count - 30) }
        let fpsNow: Double = frameTimes.count > 1 ? Double(frameTimes.count - 1) / max(0.001, frameTimes.last! - frameTimes.first!) : 0
        let now = CACurrentMediaTime()
        if now - lastPublish > 1.0 / 15 || !fx.isEmpty {
            lastPublish = now
            let snap = engine.snapshot()
            onMain { [weak self] in
                guard let self else { return }
                self.frame = frame
                self.fps = fpsNow
                self.snapshot = snap
                self.peer?.sendState(snap)
            }
        }
    }

    private nonisolated func apply(_ effects: [CoachEffect]) {
        for e in effects {
            switch e {
            case .cue(let id, _, let interrupt):
                audio.play(id, interrupt: interrupt)
                onMain { [weak self] in
                    self?.lastCue = id
                    self?.peer?.sendCue(id, interrupt: interrupt)
                }
            case .log(let ev):
                events.append(ev)
            case .stepChanged:
                break
            case .finished:
                let snapEngine = engine
                let evs = events
                onMain { [weak self] in self?.finalize(engine: snapEngine, events: evs, status: .completed) }
            }
        }
    }

    private nonisolated func publish(force: Bool) {
        let snap = engine.snapshot()
        onMain { [weak self] in
            self?.snapshot = snap
            self?.peer?.sendState(snap)
        }
    }

    // MARK: Persistence

    private func finalize(engine e: CoachEngine, events evs: [SessionEvent], status: SessionStatus) {
        autosaveTimer?.invalidate()
        record.absorb(e)
        record.events = evs
        record.endedAt = Date()
        record.status = status
        app?.saveSession(record)
    }

    /// Saves progress locally (and optionally uploads) without ending the session.
    func persist(upload: Bool) {
        queue.async { [self] in
            let e = engine
            let evs = events
            onMain { [weak self] in
                guard let self else { return }
                self.record.absorb(e)
                self.record.events = evs
                self.app?.saveSession(self.record, upload: upload)
            }
        }
    }

    /// Ends the cut early (or abandons it before the last step).
    func endEarly(abandon: Bool) {
        queue.async { [self] in
            let fx = engine.handle(.finish, at: clockNow())
            apply(fx.filter { if case .finished = $0 { return false } else { return true } })
            let e = engine
            let evs = events
            onMain { [weak self] in
                self?.finalize(engine: e, events: evs, status: abandon ? .abandoned : .completed)
                self?.snapshot = e.snapshot()
            }
        }
    }

    func saveFeedback(_ f: SessionFeedback) {
        record.feedback = f
        app?.saveSession(record)
    }

    func updateThresholds(_ th: MotionThresholds) {
        queue.async { [self] in engine.thresholds = th }
    }

    /// Logs something from the voice coach into the session timeline.
    func logCoach(_ name: String, payload: [String: String] = [:]) {
        queue.async { [self] in
            events.append(SessionEvent(tMs: Int(clockNow() * 1000), kind: "coach", name: name,
                                       stepIndex: engine.stepIndex, zone: engine.currentStep.zone.rawValue, payload: payload))
        }
    }

    /// Thread-safe snapshot for the voice coach's get_state tool.
    func currentSnapshot() async -> CoachSnapshot {
        await withCheckedContinuation { cont in
            queue.async { [self] in cont.resume(returning: engine.snapshot()) }
        }
    }

    static func deviceModel() -> String {
        var sys = utsname()
        uname(&sys)
        let id = withUnsafePointer(to: &sys.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
        return id.isEmpty ? UIDevice.current.model : id
    }
}

/// Runs `f` on the main thread, in order, with main-actor isolation.
func onMain(_ f: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { f() } }
}

// MARK: - Voice coach + two-device glue (camera side)

extension LiveSession: CoachControl {
    func coachState() async -> CoachSnapshot? { await currentSnapshot() }
    func coachCommand(_ c: CoachCommand) { send(c) }
    func coachStill() async -> Data? {
        await withCheckedContinuation { cont in
            tracker.captureStill { data in cont.resume(returning: data) }
        }
    }
    func coachLog(_ name: String, payload: [String: String]) { logCoach(name, payload: payload) }

    /// Camera device in two-device mode: cues play on the iPhone once it joins.
    func attach(_ link: PeerLink) {
        peer = link
        link.onMessage = { [weak self] msg in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch msg {
                case .command(let pc):
                    if let c = pc.command {
                        if c == .start, self.snapshot.phase != .ready { return }
                        self.send(c)
                    }
                case .stillRequest:
                    self.tracker.captureStill { data in
                        onMain { link.send(.still(data), reliable: true) }
                    }
                default: break
                }
            }
        }
        peerObserver = link.$connected.receive(on: DispatchQueue.main).sink { [weak self] peers in
            MainActor.assumeIsolated {
                AudioEngine.shared.muted = !peers.isEmpty
                self?.remoteConnected = !peers.isEmpty
                if !peers.isEmpty, let snap = self?.snapshot { link.send(.state(snap), reliable: true) }
            }
        }
    }
}
