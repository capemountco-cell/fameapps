import AVFoundation
import FadeCore
import Foundation
import UIKit

/// One beginner haircut with the live guide: front camera, quick on-device
/// warnings, ElevenLabs voice and the hands-free realtime guide.
/// Camera frames are processed in memory only; the one-frame checks sent to
/// the guide are not stored anywhere.
@MainActor
final class EasyLiveModel: ObservableObject {
    @Published private(set) var stepIndex = 0
    @Published private(set) var preview: CGImage?
    @Published private(set) var personSeen = false
    @Published private(set) var alert: String?
    @Published var paused = false
    @Published private(set) var finished = false

    let person: ClientProfile
    let style: EasyStyle
    let voice = GuideVoice()
    private(set) var coach: EasyCoach!
    let tracker: CameraTracker
    private let queue = DispatchQueue(label: "fade.easy", qos: .userInteractive)
    private let audio = AudioEngine.shared
    private let settings: AppSettings
    private var alertClear: Task<Void, Never>?
    private let startedAt = Date()

    // Owned by `queue`.
    private nonisolated(unsafe) var headMonitor: HeadMotionMonitor
    private nonisolated(unsafe) var speedMonitor: ClipperSpeedMonitor
    private nonisolated(unsafe) var lastAlertAt: [String: Double] = [:]
    private nonisolated(unsafe) var nearEarSince: Double?
    private nonisolated(unsafe) var lastSeen: Double = 0
    private nonisolated(unsafe) var cutting = false
    private nonisolated(unsafe) var lastPublish = 0.0

    init(person: ClientProfile, style: EasyStyle, settings: AppSettings) {
        self.person = person
        self.style = style
        self.settings = settings
        var t = settings.thresholds
        t.headAngularSpeed = max(t.headAngularSpeed, 45) // beginners' clients move; only warn on real jerks
        headMonitor = HeadMotionMonitor(thresholds: t)
        speedMonitor = ClipperSpeedMonitor(thresholds: t)
        tracker = CameraTracker(queue: queue)
        tracker.handFallback = true
        coach = EasyCoach(model: self)
        tracker.onFrame = { [weak self] frame, obs in self?.handleFrame(frame, obs) }
        tracker.onPreview = { [weak self] img in MainActor.assumeIsolated { self?.preview = img } }
        updateCutting()
    }

    var step: EasyStep { style.steps[stepIndex] }
    var watchCamera: Bool { settings.easyWatchCamera }
    var isLast: Bool { stepIndex == style.steps.count - 1 }
    var minutes: Int { Int(Date().timeIntervalSince(startedAt) / 60) }

    // MARK: Lifecycle

    func start() {
        tracker.start()
        do { try audio.start() } catch { NSLog("audio start failed: \(error)") }
        audio.volume = Float(settings.cueVolume)
        announceStep(intro: true)
        if settings.easyLiveGuide { coach.connect() }
    }

    func stop() {
        coach.teardown()
        voice.stop()
        tracker.stop()
        audio.stop()
        alertClear?.cancel()
    }

    // MARK: Steps

    /// Moves forward silently (used to open the live guide on a later step).
    func skipForward() {
        guard !isLast else { return }
        stepIndex += 1
        updateCutting()
    }

    func next() {
        if isLast {
            finished = true
            voice.stop()
            audio.play("easy_done", interrupt: true)
            coach.note("The haircut is finished. Congratulate them warmly in one sentence.")
            return
        }
        stepIndex += 1
        updateCutting()
        announceStep()
    }

    func back() {
        guard stepIndex > 0 else { return }
        stepIndex -= 1
        updateCutting()
        announceStep()
    }

    func togglePause() {
        paused.toggle()
        voice.stop()
        if paused { audio.play("paused", interrupt: true) } else { audio.play("resumed", interrupt: true) }
        updateCutting()
        coach.setPaused(paused)
    }

    private func updateCutting() {
        let on = step.guardSize != nil && !paused && !finished
        queue.async { [weak self] in
            self?.cutting = on
            self?.speedMonitor.reset()
            self?.headMonitor.reset()
        }
    }

    private func announceStep(intro: Bool = false) {
        let s = step
        var line = intro ? "Let's do \(person.name)'s \(style.name.lowercased()). " : ""
        line += "Step \(stepIndex + 1). \(s.say)"
        voice.say(line)
        coach.stepChanged()
    }

    /// JSON the guide's get_step tool returns.
    func stepJSON() -> String {
        let s = step
        var obj: [String: Any] = [
            "style": style.name,
            "person": person.name,
            "step": "\(stepIndex + 1) of \(style.steps.count)",
            "step_title": s.title,
            "what_to_do": s.say,
            "tips": s.tips,
            "watch_for": s.watchFor,
            "paused": paused,
            "minutes_in": minutes,
        ]
        obj["guard"] = s.guardTitle ?? "none (not cutting in this step)"
        if !isLast { obj["next_step"] = style.steps[stepIndex + 1].title }
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    func still() async -> Data? {
        await withCheckedContinuation { (c: CheckedContinuation<Data?, Never>) in
            tracker.captureStill { data in c.resume(returning: data) }
        }
    }

    // MARK: Quick on-device warnings (on `queue`)

    private nonisolated func handleFrame(_ frame: TrackingFrame, _ obs: TrackingObservation) {
        let t = obs.t
        if obs.headPose != nil { lastSeen = t }
        let seen = t - lastSeen < 2
        var warn: (id: String, text: String)?
        if cutting {
            if let head = obs.headPose, headMonitor.update(t: t, headPose: head), cool("hold", t, 8) {
                warn = ("easy_hold_still", "Ask them to hold still")
            }
            if let p = obs.clipper {
                if HeadModel.nearEar(p) != nil {
                    if nearEarSince == nil { nearEarSince = t }
                    if let s = nearEarSince, t - s > 0.35, warn == nil, cool("ear", t, 10) {
                        warn = ("easy_ear", "Careful near the ear")
                    }
                } else {
                    nearEarSince = nil
                }
                if speedMonitor.update(t: t, position: p), warn == nil, cool("slow", t, 8) {
                    warn = ("easy_slow", "Nice and slow")
                }
            } else {
                nearEarSince = nil
            }
        }
        let publish = t - lastPublish > 0.5 || warn != nil
        if publish { lastPublish = t }
        onMain { [weak self] in
            guard let self else { return }
            if publish, self.personSeen != seen { self.personSeen = seen }
            if let w = warn { self.raise(w.id, w.text) }
        }
    }

    private nonisolated func cool(_ key: String, _ t: Double, _ gap: Double) -> Bool {
        if let last = lastAlertAt[key], t - last < gap { return false }
        lastAlertAt[key] = t
        return true
    }

    private func raise(_ cue: String, _ text: String) {
        guard !paused, !finished else { return }
        alert = text
        if settings.easySpokenWarnings {
            voice.stop()
            audio.play(cue, interrupt: true)
        }
        coach.localWarning(text)
        alertClear?.cancel()
        alertClear = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { self?.alert = nil }
        }
    }
}
