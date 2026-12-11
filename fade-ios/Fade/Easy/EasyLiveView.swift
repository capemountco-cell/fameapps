import AVFoundation
import FadeCore
import SwiftUI

/// Cutting with the live guide. The phone stands in front of the person
/// being cut (front camera facing both of you); the guide talks, the screen
/// shows the step, your own video, and big Back / Next buttons.
struct EasyLiveView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var studio: VideoStudio
    @Environment(\.dismiss) private var dismiss
    let person: ClientProfile
    let style: EasyStyle
    var startAt = 0

    @State private var model: EasyLiveModel?
    @State private var denied = false
    @State private var confirmEnd = false
    @State private var bigVideo = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if denied {
                PermissionDeniedView { dismiss() }
            } else if let model {
                LiveContent(model: model, coach: model.coach, voice: model.voice, studio: studio,
                            bigVideo: $bigVideo, onEnd: { confirmEnd = true }, onClose: close)
            } else {
                ProgressView().tint(.white)
            }
        }
        .statusBarHidden()
        .task { await setUp() }
        .onDisappear { teardown() }
        .confirmationDialog("Stop the haircut?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Stop and close", role: .destructive) { close() }
            Button("Keep going", role: .cancel) {}
        }
    }

    private func setUp() async {
        guard model == nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        guard await AVCaptureDevice.requestAccess(for: .video) else { denied = true; return }
        _ = await AVAudioApplication.requestRecordPermission()
        if !AudioEngine.shared.hasBuffers { await app.prepareAudio() }
        let m = EasyLiveModel(person: person, style: style, settings: app.settings)
        for _ in 0..<startAt { m.skipForward() }
        model = m
        m.start()
    }

    private func close() {
        teardown()
        dismiss()
    }

    private func teardown() {
        UIApplication.shared.isIdleTimerDisabled = false
        model?.stop()
    }
}

private struct LiveContent: View {
    @ObservedObject var model: EasyLiveModel
    @ObservedObject var coach: EasyCoach
    @ObservedObject var voice: GuideVoice
    @ObservedObject var studio: VideoStudio
    @Binding var bigVideo: Bool
    let onEnd: () -> Void
    let onClose: () -> Void

    var body: some View {
        let step = model.step
        let video = studio.video(model.person.id, model.style.id, step.id)
        GeometryReader { geo in
            ZStack {
                CameraPreview(image: model.preview)
                    .ignoresSafeArea()
                LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.85)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    topBar
                    if let a = model.alert {
                        Label(a, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18).frame(minHeight: 52)
                            .background(Theme.warning, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    } else if !model.personSeen && !model.finished {
                        StatusPill(text: "Prop the phone up so it sees their head", color: Theme.warning)
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        Spacer()
                        if video.url != nil || video.isRendering {
                            StepVideoPanel(state: video, step: step, compact: true)
                                .frame(width: bigVideo ? geo.size.width * 0.62 : 118,
                                       height: (bigVideo ? geo.size.width * 0.62 : 118) * 16 / 9)
                                .onTapGesture { withAnimation(.spring(duration: 0.3)) { bigVideo.toggle() } }
                                .accessibilityLabel(bigVideo ? "Shrink video" : "Enlarge video")
                        }
                    }
                    if model.finished { doneCard } else { stepCard(step) }
                    controls
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .animation(.easeOut(duration: 0.2), value: model.alert)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onEnd) {
                Image(systemName: "xmark").font(.system(size: 18, weight: .bold))
                    .frame(width: 48, height: 48)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("Stop")
            Spacer()
            Button {
                if case .failed = coach.phase { coach.connect() }
                else if case .ended = coach.phase { coach.connect() }
                else if coach.phase == .off { coach.connect() }
            } label: {
                StatusPill(text: voice.isSpeaking ? "Guide is talking" : coach.phase.label, color: guideColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 6)
    }

    private var guideColor: Color {
        if voice.isSpeaking { return Theme.accent }
        switch coach.phase {
        case .listening, .thinking: return Theme.success
        case .connecting, .paused: return Theme.warning
        case .off: return Theme.textTertiary
        case .ended, .failed: return Theme.danger
        }
    }

    private func stepCard(_ step: EasyStep) -> some View {
        GlassPanel(padding: 16, radius: Theme.radiusM) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Eyebrow(text: "Step \(model.stepIndex + 1) of \(model.style.steps.count)")
                    Spacer()
                    if let g = step.guardTitle { GuardBadge(text: g) }
                }
                Text(step.title).font(FadeFont.poppins(24, .bold)).foregroundStyle(.white)
                Text(step.say).font(FadeFont.body).foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if !voice.lastLine.isEmpty, voice.lastLine != step.say {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "waveform").foregroundStyle(Theme.accent)
                        Text(voice.lastLine).font(FadeFont.caption).foregroundStyle(Theme.textSecondary).lineLimit(3)
                    }
                }
                if !coach.heard.isEmpty {
                    Text("You: “\(coach.heard)”").font(FadeFont.caption).foregroundStyle(Theme.textTertiary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var doneCard: some View {
        GlassPanel(padding: 18, radius: Theme.radiusM) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "All done")
                TwoToneTitle(bright: "Great job!\n", dim: "\(model.person.name) is looking sharp.", size: 28)
                Text("Brush off the loose hair and check it in the mirror.").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if model.finished {
                Button("Close", action: onClose).buttonStyle(FadeButtonStyle(kind: .primary, height: 66))
            } else {
                Button { model.back() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 24, weight: .bold))
                }
                .buttonStyle(FadeButtonStyle(kind: .glass, height: 66))
                .frame(width: 82)
                .disabled(model.stepIndex == 0)
                .accessibilityLabel("Back")

                Button { model.togglePause() } label: {
                    Image(systemName: model.paused ? "play.fill" : "pause.fill").font(.system(size: 22, weight: .bold))
                }
                .buttonStyle(FadeButtonStyle(kind: .glass, height: 66))
                .frame(width: 82)
                .accessibilityLabel(model.paused ? "Resume" : "Pause")

                Button { model.next() } label: {
                    Text(model.isLast ? "Finish" : "Next step").font(.system(size: 21, weight: .bold))
                }
                .buttonStyle(FadeButtonStyle(kind: .light, height: 66))
            }
        }
    }
}
