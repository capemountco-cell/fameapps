import FadeCore
import MultipeerConnectivity
import SwiftUI

struct SetupHubView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cues: CueLibrary
    @State private var showSheet = false
    @State private var remote = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Wordmark(); Spacer(); SyncPill() }
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Equipment & settings")
                    TwoToneTitle(bright: "Shop\n", dim: "setup.")
                }
                .padding(.top, 10)

                Card {
                    Toggle(isOn: $app.settings.proMode) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pro mode").font(FadeFont.headline)
                            Text("Barber toolkit with markers and zone tracking. Turn off for the simple step-by-step home haircut guide.")
                                .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .tint(Theme.accent)
                    .frame(minHeight: 48)
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Marker sheet", systemImage: "qrcode").font(FadeFont.headline)
                        Text("6 headband markers + 1 clipper tag. Print at 100%.").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                        Button { showSheet = true } label: { Label("Open printable PDF", systemImage: "printer") }
                            .buttonStyle(FadeButtonStyle(kind: .light, height: 54))
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Two-device mode", systemImage: "ipad.and.iphone").font(FadeFont.headline)
                        Text("Use this iPhone in your hand as the remote. Start a cut on the iPad with “Two devices” selected, then join here.")
                            .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                        Button { remote = true } label: { Label("Join as remote", systemImage: "antenna.radiowaves.left.and.right") }
                            .buttonStyle(.fadePrimary)
                            .accessibilityIdentifier("join-remote")
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Voice cues", systemImage: "speaker.wave.3").font(FadeFont.headline)
                        Text(cues.status).font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                        ProgressView(value: Double(cues.downloaded), total: Double(max(1, cues.total))).tint(Theme.accent)
                        Button {
                            Task { await app.prepareAudio() }
                        } label: {
                            Label(cues.isSyncing ? "Downloading…" : "Download / refresh cues", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(FadeButtonStyle(kind: .glass, height: 54))
                        .disabled(cues.isSyncing)
                        SliderRow(title: "Cue volume", value: $app.settings.cueVolume, range: 0.2...1, format: { "\(Int($0 * 100))%" })
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 16) {
                        Label("Tracking", systemImage: "scope").font(FadeFont.headline)
                        StepperRow(title: "Headband marker size", value: $app.settings.headbandMarkerMM, range: 15...60, unit: "mm")
                        StepperRow(title: "Clipper tag size", value: $app.settings.clipperTagMM, range: 15...60, unit: "mm")
                        SliderRow(title: "“Hold still” head turn", value: $app.settings.thresholds.headAngularSpeed, range: 15...90, format: { "\(Int($0))°/s" })
                        SliderRow(title: "“Hold still” head shift", value: $app.settings.thresholds.headLinearSpeed, range: 0.04...0.3, format: { "\(Int($0 * 100)) cm/s" })
                        SliderRow(title: "“Slow down” clipper speed", value: $app.settings.thresholds.clipperSpeed, range: 0.06...0.5, format: { "\(Int($0 * 100)) cm/s" })
                        Toggle(isOn: $app.settings.handFallback) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use hand when tag is hidden").font(.system(size: 17, weight: .semibold))
                                Text("Less precise; the tag is preferred.").font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .frame(minHeight: 48)
                        Toggle(isOn: $app.settings.showDebugOverlay) {
                            Text("Show marker debug overlay").font(.system(size: 17, weight: .semibold))
                        }
                        .frame(minHeight: 48)
                        Text(CameraTracker.supportsARKit ? "This device has TrueDepth: ARKit face tracking." : "No TrueDepth camera: Vision face landmarks are used.")
                            .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath").font(FadeFont.headline)
                        Text("No sign-in: everyone using FADE shares the same clients and sessions.")
                            .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                        if let e = app.syncError { Text("Last sync problem: \(e)").font(FadeFont.caption).foregroundStyle(Theme.warning) }
                        if let d = app.lastSync { Text("Last synced \(d.formatted(.relative(presentation: .named)))").font(FadeFont.caption).foregroundStyle(Theme.textSecondary) }
                        Button("Sync now") { Task { await app.refreshFromServer() } }
                            .buttonStyle(FadeButtonStyle(kind: .glass, height: 54))
                    }
                }
                Text("FADE \(AppConfig.appVersion) · No video is ever stored or uploaded.")
                    .font(FadeFont.caption).foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 20)
            }
            .padding(.horizontal, Theme.gutter)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .fadeScreen()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSheet) { MarkerSheetView() }
        .fullScreenCover(isPresented: $remote) { RemoteCutView() }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(format(value)).font(.system(size: 17, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.accent)
            }
            Slider(value: $value, in: range).frame(minHeight: 44)
        }
    }
}

struct StepperRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold))
            Spacer()
            Button { value = max(range.lowerBound, value - 1) } label: { Image(systemName: "minus").frame(width: 48, height: 48) }
                .buttonStyle(.plain).background(Color.white.opacity(0.08), in: Circle())
                .accessibilityLabel("Decrease \(title)")
            Text("\(Int(value)) \(unit)").font(.system(size: 17, weight: .semibold)).monospacedDigit().frame(minWidth: 64)
            Button { value = min(range.upperBound, value + 1) } label: { Image(systemName: "plus").frame(width: 48, height: 48) }
                .buttonStyle(.plain).background(Color.white.opacity(0.08), in: Circle())
                .accessibilityLabel("Increase \(title)")
        }
    }
}

// MARK: - Remote (iPhone in the cutter's hand)

struct RemoteCutView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var remote = RemoteController()
    @State private var coach: RealtimeCoach?

    var body: some View {
        ZStack {
            ScreenBackground()
            VStack(spacing: 12) {
                HStack {
                    CircleButton(icon: "xmark", label: "Leave") { leave() }
                    Spacer()
                    StatusPill(text: remote.link.status, color: remote.link.isConnected ? Theme.success : Theme.warning)
                }
                if !remote.link.isConnected {
                    connectList
                } else if let snap = remote.snapshot {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("STEP \(snap.stepIndex + 1)/\(snap.stepCount)").font(FadeFont.eyebrow).tracking(2).foregroundStyle(Theme.textSecondary)
                            Text(formatDuration(snap.elapsedSeconds)).font(FadeFont.poppins(24, .semibold)).monospacedDigit()
                            Text(snap.templateName).font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                            HStack { TrackPill(ok: snap.headTracked, label: "Head"); TrackPill(ok: snap.clipperTracked, label: "Clipper") }
                        }
                        Spacer()
                        HeadMapView(coverage: snap.coverage, current: snap.step?.zone, showLabels: false).frame(width: 130, height: 130)
                    }
                    Spacer()
                    if let coach { HStack { Spacer(); TalkButton(coach: coach) } }
                    StepCard(snap: snap)
                    if snap.phase == .ready {
                        Text("Calibrating. Tap “Start cut” on the camera device.").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                            .frame(minHeight: 60)
                    } else if snap.phase == .finished {
                        Text("Cut finished. Rate it on the camera device.").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    } else {
                        HStack(spacing: 10) {
                            BigControl(icon: "chevron.left", title: "Back", kind: .glass) { remote.send(.back) }
                                .disabled(snap.stepIndex == 0)
                            BigControl(icon: snap.phase == .paused ? "play.fill" : "pause.fill", title: snap.phase == .paused ? "Resume" : "Pause", kind: .light) {
                                remote.send(snap.phase == .paused ? .resume : .pause)
                            }
                            BigControl(icon: "chevron.right", title: snap.stepIndex + 1 == snap.stepCount ? "Finish" : "Next", kind: .primary) {
                                remote.send(.next)
                            }
                        }
                    }
                } else {
                    Spacer()
                    ProgressView("Waiting for the camera…").tint(.white)
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 700)
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            if !AudioEngine.shared.hasBuffers { await app.prepareAudio() }
            remote.start()
            coach = RealtimeCoach(control: remote)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            coach?.teardown()
            remote.stop()
        }
    }

    private var connectList: some View {
        VStack(alignment: .leading, spacing: 14) {
            TwoToneTitle(bright: "Join the\n", dim: "camera.", size: 36)
            Text("On the iPad, start a cut with “Two devices”. It appears here.").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
            if remote.link.found.isEmpty {
                HStack(spacing: 12) { ProgressView().tint(.white); Text("Searching nearby…").font(FadeFont.body) }
                    .frame(minHeight: 60)
            }
            ForEach(remote.link.found, id: \.self) { peer in
                Button { remote.link.join(peer) } label: { Label(peer.displayName, systemImage: "ipad.landscape") }
                    .buttonStyle(.fadeLight)
            }
            Spacer()
        }
    }

    private func leave() {
        coach?.teardown()
        remote.stop()
        dismiss()
    }
}
