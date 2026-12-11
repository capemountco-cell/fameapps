import AVFoundation
import FadeCore
import SwiftUI
import UIKit

// MARK: - Looping muted video

final class LoopingPlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var looper: AVPlayerLooper?
    private var player: AVQueuePlayer?
    private(set) var url: URL?

    func load(_ url: URL?) {
        guard url != self.url else { return }
        self.url = url
        player?.pause()
        looper = nil
        player = nil
        guard let url else { playerLayer.player = nil; return }
        let item = AVPlayerItem(url: url)
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = true
        looper = AVPlayerLooper(player: p, templateItem: item)
        player = p
        playerLayer.player = p
        playerLayer.videoGravity = .resizeAspectFill
        p.play()
    }

    func setPlaying(_ on: Bool) { if on { player?.play() } else { player?.pause() } }
}

struct LoopingVideo: UIViewRepresentable {
    let url: URL?
    var playing = true

    func makeUIView(context: Context) -> LoopingPlayerUIView {
        let v = LoopingPlayerUIView()
        v.backgroundColor = .black
        v.load(url)
        return v
    }

    func updateUIView(_ v: LoopingPlayerUIView, context: Context) {
        v.load(url)
        v.setPlaying(playing)
    }
}

/// The personalised step video, or a clear placeholder while it renders.
struct StepVideoPanel: View {
    let state: StepVideo
    let step: EasyStep
    var compact = false
    var playing = true
    var onRetry: (() -> Void)?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x2A1A12), Color(hex: 0x141414)], startPoint: .top, endPoint: .bottom)
            switch state {
            case .ready(let url):
                LoopingVideo(url: url, playing: playing)
            case .rendering:
                placeholder(icon: nil, text: compact ? "Making…" : "Making your video for this step…\nUsually 1–3 minutes.")
            case .failed(let msg):
                VStack(spacing: 12) {
                    placeholder(icon: "exclamationmark.triangle.fill", text: compact ? "Video failed" : msg)
                    if let onRetry, !compact {
                        Button("Retry", action: onRetry).buttonStyle(FadeButtonStyle(kind: .light, height: 48)).frame(width: 160)
                    }
                }
            case .idle:
                placeholder(icon: "figure.stand", text: compact ? "" : step.title)
            }
            if let g = step.guardTitle, !compact {
                VStack {
                    HStack {
                        Spacer()
                        GuardBadge(text: g)
                    }
                    Spacer()
                }
                .padding(14)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 16 : Theme.radiusL, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: compact ? 16 : Theme.radiusL, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }

    @ViewBuilder
    private func placeholder(icon: String?, text: String) -> some View {
        VStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: compact ? 22 : 40, weight: .semibold)).foregroundStyle(Theme.accent)
            } else {
                ProgressView().tint(.white).scaleEffect(compact ? 1 : 1.4)
            }
            if !text.isEmpty {
                Text(text)
                    .font(compact ? FadeFont.caption : FadeFont.bodyStrong)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 20)
            }
        }
    }
}

struct GuardBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color.white, in: Capsule())
            .accessibilityLabel("Use \(text)")
    }
}

// MARK: - Lesson

/// Step-by-step lesson for one person and one style: their own video on top,
/// one big instruction, Back / Next, and the way into the live guide.
struct LessonView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var studio: VideoStudio
    let person: ClientProfile
    let style: EasyStyle

    @State private var index = 0
    @State private var showLive = false
    @State private var showPhotos = false

    private var step: EasyStep { style.steps[index] }

    var body: some View {
        VStack(spacing: 14) {
            header
            StepVideoPanel(state: studio.video(person.id, style.id, step.id), step: step) {
                Task { await studio.retryFailed(person.id, style: style) }
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity)
            .layoutPriority(1)
            .id(step.id)

            if !studio.hasRequested(person.id, style.id) { makeVideosCard }
            if let e = studio.lastError {
                Text(e).font(FadeFont.caption).foregroundStyle(Theme.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            stepText
            controls
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 8)
        .fadeScreen()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(style.name).font(FadeFont.poppins(17, .semibold)).foregroundStyle(.white)
            }
        }
        .onAppear { studio.startPolling(person.id, style: style) }
        .onDisappear { studio.stopPolling() }
        .fullScreenCover(isPresented: $showLive) {
            EasyLiveView(person: person, style: style, startAt: index)
        }
        .sheet(isPresented: $showPhotos) {
            NavigationStack { PhotoSetupView(person: person, onDone: { showPhotos = false }) }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ForEach(Array(style.steps.enumerated()), id: \.element.id) { i, s in
                Capsule()
                    .fill(i < index ? Theme.accent : (i == index ? Color.white : Color.white.opacity(0.16)))
                    .frame(height: 5)
                    .overlay(alignment: .center) {
                        if studio.video(person.id, style.id, s.id).isRendering {
                            Capsule().fill(Theme.accent.opacity(0.5)).frame(height: 5)
                        }
                    }
                    .onTapGesture { withAnimation { index = i } }
                    .accessibilityLabel("Step \(i + 1)")
            }
        }
        .padding(.top, 6)
    }

    private var makeVideosCard: some View {
        GlassPanel(padding: 14, radius: Theme.radiusM) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles.rectangle.stack.fill").font(.system(size: 26)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Make \(person.name)'s videos").font(FadeFont.bodyStrong)
                    Text("Your clippers, their head, seen from above.").font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if studio.photosReady(person.id) {
                    Button {
                        Task { await studio.makeVideos(person.id, style: style) }
                    } label: {
                        if studio.busy.contains(VideoStudio.key(person.id, style.id)) { ProgressView().tint(.black) } else { Text("Make") }
                    }
                    .buttonStyle(FadeButtonStyle(kind: .light, height: 48))
                    .frame(width: 96)
                } else {
                    Button("Photos") { showPhotos = true }
                        .buttonStyle(FadeButtonStyle(kind: .light, height: 48))
                        .frame(width: 110)
                }
            }
        }
    }

    private var stepText: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(text: "Step \(index + 1) of \(style.steps.count)")
            Text(step.title).font(FadeFont.poppins(26, .bold)).foregroundStyle(.white)
            Text(step.say).font(FadeFont.body).foregroundStyle(Theme.textPrimary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            if let tip = step.tips.first {
                Label(tip, systemImage: "lightbulb.fill")
                    .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                    .labelStyle(TipLabelStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    withAnimation { index = max(0, index - 1) }
                } label: { Label("Back", systemImage: "chevron.left") }
                    .buttonStyle(FadeButtonStyle(kind: .glass, height: 58))
                    .disabled(index == 0)
                Button {
                    withAnimation { index = min(style.steps.count - 1, index + 1) }
                } label: { Label("Next", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle()) }
                    .buttonStyle(FadeButtonStyle(kind: .light, height: 58))
                    .disabled(index == style.steps.count - 1)
            }
            Button { showLive = true } label: { Label("Start cutting with the live guide", systemImage: "mic.and.signal.meter.fill") }
                .buttonStyle(.fadePrimary)
        }
    }
}

struct TipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.foregroundStyle(Theme.warning)
            configuration.title
        }
    }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.title; configuration.icon }
    }
}
