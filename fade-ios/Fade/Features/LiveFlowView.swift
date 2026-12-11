import AVFoundation
import FadeCore
import SwiftUI

/// Full-screen flow for one cut: calibration -> live cut -> summary.
struct LiveFlowView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let template: CutTemplate
    let client: ClientProfile?
    let twoDevice: Bool

    @State private var session: LiveSession?
    @State private var coach: RealtimeCoach?
    @State private var link: PeerLink?
    @State private var stage: Stage = .calibrating
    @State private var cameraDenied = false

    enum Stage { case calibrating, cutting, summary }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if cameraDenied {
                PermissionDeniedView { dismiss() }
            } else if let session, let coach {
                switch stage {
                case .calibrating:
                    CalibrationView(session: session, link: link, onCancel: close, onStart: {
                        session.start()
                        stage = .cutting
                    })
                case .cutting:
                    LiveCutView(session: session, coach: coach, link: link, onEnd: { abandon in
                        coach.disconnect()
                        if session.snapshot.phase != .finished { session.endEarly(abandon: abandon) }
                        session.stopCamera()
                        stage = .summary
                    })
                case .summary:
                    SummaryView(session: session, onDone: close)
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .statusBarHidden(stage != .summary)
        .task { await setUp() }
        .onDisappear { teardown() }
    }

    private func setUp() async {
        guard session == nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else { cameraDenied = true; return }
        if !AudioEngine.shared.hasBuffers { await app.prepareAudio() }
        let s = LiveSession(template: template, client: client, app: app)
        let c = RealtimeCoach(control: s)
        if twoDevice {
            let l = PeerLink(role: .camera)
            s.attach(l)
            l.start()
            link = l
        }
        session = s
        coach = c
        s.startCamera()
    }

    private func close() {
        teardown()
        dismiss()
    }

    private func teardown() {
        UIApplication.shared.isIdleTimerDisabled = false
        coach?.teardown()
        session?.shutdown()
    }
}

struct PermissionDeniedView: View {
    let onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TwoToneTitle(bright: "Camera access\n", dim: "is off.", size: 34)
            Text("FADE needs the camera to track the head and clippers. Video never leaves this device. Turn it on in Settings → Fade → Camera.")
                .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.fadePrimary)
            Button("Close", action: onClose).buttonStyle(.fadeGlass)
        }
        .padding(Theme.gutter)
    }
}

// MARK: - Calibration

struct CalibrationView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cues: CueLibrary
    @ObservedObject var session: LiveSession
    let link: PeerLink?
    let onCancel: () -> Void
    let onStart: () -> Void

    @State private var lastFace = Date.distantPast
    @State private var lastTag = Date.distantPast
    @State private var markerSeen: [String: Date] = [:]
    @State private var openedAt = Date()
    @State private var now = Date()

    private var faceOK: Bool { now.timeIntervalSince(lastFace) < 1.5 }
    private var tagOK: Bool { now.timeIntervalSince(lastTag) < 2.5 }
    private var markersRecent: Int { markerSeen.values.filter { now.timeIntervalSince($0) < 3 }.count }
    private var markersOK: Bool { markersRecent >= 1 }
    private var ready: Bool { faceOK && markersOK && tagOK }

    var body: some View {
        ZStack {
            CameraPreview(image: session.preview)
            TrackingOverlay(frame: session.frame, coverage: session.snapshot.coverage, current: nil, debug: true)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    CircleButton(icon: "xmark", label: "Cancel", action: onCancel)
                    Spacer()
                    StatusPill(text: session.tracker.mode == .arkit ? "TrueDepth tracking" : "Camera tracking", color: Theme.accent)
                }
                Spacer()
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Eyebrow(text: "Calibration")
                        Text(ready ? "Ready to cut." : "Get everything in view.")
                            .font(FadeFont.poppins(28, .bold))
                        CheckRow(ok: faceOK, title: "Face", detail: faceOK ? "Detected" : "Client looks at the camera")
                        CheckRow(ok: markersOK, title: "Headband", detail: "\(markersRecent) of 6 markers in view")
                        CheckRow(ok: tagOK, title: "Clipper tag", detail: tagOK ? "Detected" : "Hold the clipper near the head, tag facing the camera")
                        if let link { PeerCheckRow(link: link) }
                        CheckRow(ok: cues.isComplete, title: "Voice cues", detail: cues.isComplete ? "Studio voice ready" : "On-device voice", optional: true)
                        Button(action: onStart) { Label("Start cut", systemImage: "play.fill") }
                            .buttonStyle(FadeButtonStyle(kind: .primary, height: 64))
                            .disabled(!ready)
                            .accessibilityIdentifier("start-cut")
                        if !ready && now.timeIntervalSince(openedAt) > 4 {
                            Button("Start anyway (coverage will be unverified)", action: onStart)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }
                .frame(maxWidth: 620)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .onReceive(session.$frame) { f in
            guard let f else { return }
            let t = Date()
            if f.faceDetected || f.headSource == "arkit" || f.headSource == "face" { lastFace = t }
            if f.clipperTagSeen { lastTag = t }
            for id in f.headbandMarkers.keys { markerSeen[id] = t }
        }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { now = $0 }
    }
}

struct PeerCheckRow: View {
    @ObservedObject var link: PeerLink
    var body: some View {
        CheckRow(ok: link.isConnected, title: "iPhone remote", detail: link.status, optional: true)
    }
}

struct CheckRow: View {
    let ok: Bool
    let title: String
    let detail: String
    var optional = false
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: ok ? "checkmark.circle.fill" : (optional ? "minus.circle" : "circle.dashed"))
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(ok ? Theme.success : (optional ? Theme.textTertiary : Theme.warning))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 19, weight: .semibold))
                Text(detail).font(.system(size: 15)).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer()
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

struct CircleButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Color.black.opacity(0.5), in: Circle())
                .overlay(Circle().stroke(Theme.stroke))
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Live cut

struct LiveCutView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var session: LiveSession
    @ObservedObject var coach: RealtimeCoach
    let link: PeerLink?
    let onEnd: (_ abandon: Bool) -> Void
    @State private var confirmEnd = false
    @State private var alertBanner: String?

    private var snap: CoachSnapshot { session.snapshot }

    var body: some View {
        ZStack {
            CameraPreview(image: session.preview)
            TrackingOverlay(frame: session.frame, coverage: snap.coverage, current: snap.step?.zone, debug: app.settings.showDebugOverlay)
                .ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 12) {
                topBar
                HStack(alignment: .top) {
                    if let a = alertBanner { AlertBanner(text: a).transition(.move(edge: .top).combined(with: .opacity)) }
                    Spacer()
                    HeadMapView(coverage: snap.coverage, current: snap.step?.zone, showLabels: false)
                        .frame(width: 124, height: 124)
                        .padding(6)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 12) {
                    Spacer()
                    TalkButton(coach: coach)
                }
                StepCard(snap: snap)
                controls
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 760)

            if snap.phase == .paused { pausedOverlay }
        }
        .onChange(of: session.lastCue) { _, cue in
            guard let cue, let text = Self.bannerText(cue) else { return }
            withAnimation(.spring(duration: 0.25)) { alertBanner = text }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                withAnimation(.easeOut) { if alertBanner == text { alertBanner = nil } }
            }
        }
        .onChange(of: snap.phase) { _, phase in
            if phase == .finished { onEnd(false) }
        }
        .confirmationDialog("End this cut?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Finish and rate") { onEnd(false) }
            Button("Abandon session", role: .destructive) { onEnd(true) }
        } message: {
            Text("The session log is saved either way.")
        }
    }

    static func bannerText(_ cue: String) -> String? {
        switch cue {
        case "slow_down": return "SLOW DOWN"
        case "hold_still": return "HOLD STILL"
        case "ear_zone": return "EAR ZONE"
        case "tracking_lost": return "TAG NOT VISIBLE"
        case "zone_not_visible": return "ZONE NOT VISIBLE"
        case "step_complete": return "ZONE DONE ✓"
        default: return nil
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            CircleButton(icon: "xmark", label: "End cut") { confirmEnd = true }
            VStack(alignment: .leading, spacing: 0) {
                Text("STEP \(snap.stepIndex + 1)/\(snap.stepCount)").font(FadeFont.eyebrow).tracking(2).foregroundStyle(Theme.textSecondary)
                Text(formatDuration(snap.elapsedSeconds)).font(FadeFont.poppins(22, .semibold)).monospacedDigit()
            }
            Spacer()
            TrackPill(ok: snap.headTracked, label: "Head")
            TrackPill(ok: snap.clipperTracked, label: "Clipper")
            if link != nil { TrackPill(ok: session.remoteConnected, label: "iPhone") }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            BigControl(icon: "chevron.left", title: "Back", kind: .glass) { session.send(.back) }
                .disabled(snap.stepIndex == 0)
            BigControl(icon: snap.phase == .paused ? "play.fill" : "pause.fill",
                       title: snap.phase == .paused ? "Resume" : "Pause", kind: .light) {
                session.send(snap.phase == .paused ? .resume : .pause)
            }
            BigControl(icon: "chevron.right", title: snap.stepIndex + 1 == snap.stepCount ? "Finish" : "Next", kind: .primary) {
                session.send(.next)
            }
            .accessibilityIdentifier("next-step")
        }
    }

    private var pausedOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 18) {
                Text("Paused").font(FadeFont.poppins(44, .bold))
                Text("Step \(snap.stepIndex + 1): \(snap.step?.title ?? "")").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                Button { session.send(.resume) } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(FadeButtonStyle(kind: .primary, height: Theme.controlHeight))
                    .frame(maxWidth: 420)
            }
            .padding(24)
        }
    }
}

struct TrackPill: View {
    let ok: Bool
    let label: String
    var body: some View {
        StatusPill(text: label, color: ok ? Theme.success : Theme.danger)
            .accessibilityLabel("\(label) \(ok ? "tracked" : "not tracked")")
    }
}

struct AlertBanner: View {
    let text: String
    var body: some View {
        Text(text)
            .font(FadeFont.poppins(24, .heavy))
            .foregroundStyle(.black)
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            .background(text.contains("✓") ? Theme.success : Theme.warning, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Current step at arm's-length size.
struct StepCard: View {
    let snap: CoachSnapshot
    var body: some View {
        GlassPanel(padding: 16) {
            if let step = snap.step {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Eyebrow(text: step.title)
                        Spacer()
                        if snap.stepComplete {
                            Label("Done", systemImage: "checkmark.seal.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.success)
                        }
                    }
                    Text(step.zone.title)
                        .font(FadeFont.poppins(40, .bold))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        StatBlock(value: GuardSize.title(step.guardSize), label: "Guard", accent: true)
                        StatBlock(value: arrow(step.direction), label: step.direction.title)
                        StatBlock(value: "\(snap.passesLeft)", label: snap.passesLeft == 1 ? "Pass left" : "Passes left")
                    }
                    if !step.tip.isEmpty {
                        Text(step.tip).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.textSecondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("Ready").font(FadeFont.title)
            }
        }
    }

    private func arrow(_ d: StrokeDirection) -> String {
        switch d {
        case .up: return "↑"
        case .down: return "↓"
        case .frontToBack: return "→"
        case .backToFront: return "←"
        case .any: return "✱"
        }
    }
}

struct StatBlock: View {
    let value: String
    let label: String
    var accent = false
    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(FadeFont.poppins(34, .bold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(accent ? .black : .white)
            Text(label.uppercased())
                .font(.system(size: 12, weight: .bold)).tracking(1)
                .foregroundStyle(accent ? .black.opacity(0.7) : Theme.textSecondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 82)
        .background(accent ? Theme.accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct BigControl: View {
    let icon: String
    let title: String
    let kind: FadeButtonStyleKind
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 26, weight: .bold))
                Text(title).font(.system(size: 17, weight: .bold))
            }
            .frame(maxWidth: .infinity, minHeight: Theme.controlHeight)
            .foregroundStyle(kind == .light ? Color.black : Color.white)
            .background(bg, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(kind == .glass ? Theme.stroke : .clear))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(PressScale())
        .sensoryFeedback(.impact(weight: .medium), trigger: title)
    }

    private var bg: Color {
        switch kind {
        case .primary: return Theme.accent
        case .light: return .white
        case .danger: return Theme.danger
        case .glass: return Color.black.opacity(0.55)
        }
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Push-to-talk (tap to start, tap to send). AirPods stem press does the same.
struct TalkButton: View {
    @ObservedObject var coach: RealtimeCoach

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !coach.caption.isEmpty && (coach.phase == .speaking || coach.phase == .ready) {
                Text(coach.caption)
                    .font(.system(size: 16, weight: .medium))
                    .padding(12)
                    .frame(maxWidth: 300, alignment: .leading)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                    .lineLimit(4)
            }
            HStack(spacing: 10) {
                Text(coach.phase.label)
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .lineLimit(2)
                    .frame(maxWidth: 230, alignment: .trailing)
                Button { coach.toggleTalk() } label: {
                    ZStack {
                        Circle().fill(coach.phase == .listening ? Theme.accent : Color.white)
                        if coach.phase == .connecting || coach.phase == .thinking {
                            ProgressView().tint(coach.phase == .listening ? .white : .black)
                        } else {
                            Image(systemName: coach.phase == .listening ? "waveform" : "mic.fill")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(coach.phase == .listening ? .white : .black)
                                .symbolEffect(.variableColor.iterative, isActive: coach.phase == .listening)
                        }
                    }
                    .frame(width: 84, height: 84)
                    .overlay(Circle().stroke(Theme.accent.opacity(coach.phase == .listening ? 0.6 : 0), lineWidth: 6).scaleEffect(1.12))
                }
                .buttonStyle(PressScale())
                .disabled(!coach.isAvailable)
                .accessibilityLabel(coach.phase == .listening ? "Send question" : "Ask the coach")
            }
            if coach.secondsLeft < 300 {
                Text("Voice: \(coach.secondsLeft / 60):\(String(format: "%02d", coach.secondsLeft % 60)) left")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.warning)
            }
        }
    }
}
