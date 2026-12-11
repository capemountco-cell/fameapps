import FadeCore
import SwiftUI

struct TemplatePickerView: View {
    @EnvironmentObject var app: AppModel
    let client: ClientProfile?
    @Binding var path: [ClientsHomeView.Route]
    @State private var selected: String?
    @State private var detail: CutTemplate?

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Step 2 of 3 · \(client?.name ?? "walk-in")")
                        TwoToneTitle(bright: "Pick the\n", dim: "cut.")
                    }
                    .padding(.top, 8)
                    ForEach(app.templates) { t in
                        TemplateCard(template: t, selected: selected == t.id,
                                     onSelect: { selected = t.id },
                                     onSteps: { detail = t })
                    }
                    if !app.templateErrors.isEmpty {
                        Card {
                            Text("Some templates failed validation:\n" + app.templateErrors.joined(separator: "\n"))
                                .font(FadeFont.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    Color.clear.frame(height: 100)
                }
                .padding(.horizontal, Theme.gutter)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            Button {
                if let s = selected { path.append(.setup(client, s)) }
            } label: {
                Text(selected.flatMap { id in app.templates.first { $0.id == id }?.name }.map { "Continue · \($0)" } ?? "Choose a cut")
            }
            .buttonStyle(.fadePrimary)
            .disabled(selected == nil)
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 10)
            .padding(.top, 14)
            .frame(maxWidth: 700)
            .background(LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .center).ignoresSafeArea())
            .accessibilityIdentifier("continue-template")
        }
        .fadeScreen()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detail) { t in TemplateStepsSheet(template: t) }
    }
}

struct TemplateCard: View {
    let template: CutTemplate
    let selected: Bool
    let onSelect: () -> Void
    let onSteps: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(template.name).font(FadeFont.poppins(26, .bold)).foregroundStyle(.white)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 28))
                        .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                }
                Text(template.summary).font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Tag(text: "~\(template.estimatedMinutes) min")
                    Tag(text: "\(template.steps.count) steps")
                    Tag(text: template.guardRange)
                    Tag(text: template.difficulty.capitalized)
                }
                Button(action: onSteps) {
                    Text("View steps").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.accentSoft : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                .stroke(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("template-\(template.id)")
    }
}

struct Tag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(Color.white.opacity(0.08), in: Capsule())
    }
}

struct TemplateStepsSheet: View {
    let template: CutTemplate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(template.name).font(FadeFont.title)
                    ForEach(Array(template.steps.enumerated()), id: \.element.id) { i, s in
                        Card(padding: 14) {
                            HStack(alignment: .top, spacing: 14) {
                                Text("\(i + 1)").font(FadeFont.poppins(20, .bold)).foregroundStyle(Theme.accent).frame(width: 30)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(s.title).font(.system(size: 19, weight: .semibold))
                                    Text("\(s.zone.title) · \(GuardSize.title(s.guardSize)) · \(s.direction.title) · \(s.passes) passes")
                                        .font(FadeFont.caption).foregroundStyle(Theme.textSecondary)
                                    Text(s.tip).font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
                                }
                            }
                        }
                    }
                }
                .padding(Theme.gutter)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44) } }
        }
    }
}

// MARK: - Setup (step 3)

struct SetupView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var cues: CueLibrary
    let client: ClientProfile?
    let template: CutTemplate
    @State private var twoDevice = false
    @State private var showSheet = false
    @State private var live = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Step 3 of 3 · \(template.name)")
                        TwoToneTitle(bright: "Set up\n", dim: "the camera.")
                    }
                    .padding(.top, 8)

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Devices")
                        HStack(spacing: 10) {
                            ModeCard(icon: "iphone", title: "One device", subtitle: "Screen and camera face the chair", selected: !twoDevice) { twoDevice = false }
                            ModeCard(icon: "ipad.and.iphone", title: "Two devices", subtitle: "iPad films, iPhone in your hand", selected: twoDevice) { twoDevice = true }
                        }
                    }

                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Markers", systemImage: "qrcode").font(FadeFont.headline)
                            Text("Six QR markers on an elastic headband and one tag on the clipper. Print them once.")
                                .font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                            Button { showSheet = true } label: { Label("Open marker sheet", systemImage: "printer") }
                                .buttonStyle(FadeButtonStyle(kind: .light, height: 54))
                        }
                    }

                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Placement", systemImage: "camera.viewfinder").font(FadeFont.headline)
                            Bullet("Front camera faces the client at head height, 60–90 cm away, upright.")
                            Bullet("Tripod or counter, like a mirror. Even light, no window behind them.")
                            Bullet("Turn the chair when you work the back so the camera can verify it.")
                            if twoDevice {
                                Bullet("On the iPhone: Setup tab → Join as remote.")
                            }
                        }
                    }

                    Card {
                        HStack(spacing: 12) {
                            Image(systemName: cues.isComplete ? "speaker.wave.3.fill" : "speaker.wave.1")
                                .font(.system(size: 22)).foregroundStyle(cues.isComplete ? Theme.success : Theme.warning)
                            Text(cues.status).font(FadeFont.body)
                        }
                    }
                    Color.clear.frame(height: 100)
                }
                .padding(.horizontal, Theme.gutter)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            Button { live = true } label: { Label("Start calibration", systemImage: "scope") }
                .buttonStyle(.fadePrimary)
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, 10)
                .padding(.top, 14)
                .frame(maxWidth: 700)
                .background(LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .center).ignoresSafeArea())
                .accessibilityIdentifier("start-calibration")
        }
        .fadeScreen()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSheet) { MarkerSheetView() }
        .fullScreenCover(isPresented: $live) {
            LiveFlowView(template: template, client: client, twoDevice: twoDevice)
        }
    }
}

struct Bullet: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(y: -3)
            Text(text).font(FadeFont.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ModeCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 26)).foregroundStyle(selected ? Theme.accent : .white)
                Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .background(selected ? Theme.accentSoft : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).stroke(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
