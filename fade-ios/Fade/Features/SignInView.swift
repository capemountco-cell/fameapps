import SwiftUI

struct SignInView: View {
    @EnvironmentObject var app: AppModel
    @State private var email = ""
    @State private var code = ""
    @State private var stage: Stage = .email
    @State private var busy = false
    @State private var error: String?
    @State private var resendIn = 0
    @State private var autoSubmitted = false
    @State private var showPrivacy = false
    @FocusState private var focus: Field?

    enum Stage { case email, code }
    enum Field { case email, code }

    private var emailValid: Bool {
        let e = email.trimmingCharacters(in: .whitespaces)
        return e.contains("@") && e.contains(".") && e.count >= 5
    }

    var body: some View {
        ZStack {
            ScreenBackground()
            HeroRings().opacity(0.9).ignoresSafeArea()
            LinearGradient(colors: [.clear, Theme.background.opacity(0.85), Theme.background], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Wordmark(size: 24)
                    Spacer()
                    StatusPill(text: "Field prototype", color: Theme.accent)
                }
                .padding(.top, 8)

                Spacer(minLength: 24)

                if stage == .email { emailStage } else { codeStage }

                if let error {
                    Text(error)
                        .font(FadeFont.caption)
                        .foregroundStyle(Theme.danger)
                        .padding(.top, 12)
                        .accessibilityIdentifier("auth-error")
                }

                HStack(spacing: 18) {
                    Spacer()
                    Button("Privacy") { showPrivacy = true }
                    Text("·").foregroundStyle(Theme.textTertiary)
                    Text("No video is ever stored")
                    Spacer()
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(minHeight: 44)
                .padding(.top, 8)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 8)
            .frame(maxWidth: 560)
        }
        .sheet(isPresented: $showPrivacy) { PrivacySheet() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if resendIn > 0 { resendIn -= 1 }
        }
    }

    private var emailStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow(text: "Live AI haircut coach")
            TwoToneTitle(bright: "Every pass,\n", dim: "coached.", size: 44)
            Text("Point your camera at the chair. FADE tracks the head and clippers, talks you through each pass and logs the cut.")
                .font(FadeFont.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            FadeTextField(title: "Email", text: $email, keyboard: .emailAddress, contentType: .emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(.send)
                .onSubmit { Task { await sendCode() } }
                .padding(.top, 8)
            Button {
                Task { await sendCode() }
            } label: {
                HStack {
                    if busy { ProgressView().tint(.white) }
                    Text(busy ? "Sending…" : "Send sign-in code")
                }
            }
            .buttonStyle(.fadePrimary)
            .disabled(!emailValid || busy)
            .accessibilityIdentifier("send-code")
        }
    }

    private var codeStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow(text: "Step 2 · verify")
            TwoToneTitle(bright: "Check your\n", dim: "email.", size: 44)
            Text("Enter the code we sent to \(email).")
                .font(FadeFont.body)
                .foregroundStyle(Theme.textSecondary)
            CodeBoxes(code: $code, focus: $focus)
                .onChange(of: code) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(8))
                    if digits != new { code = digits }
                    if digits.count == 6, !autoSubmitted {
                        autoSubmitted = true
                        Task { await verify() }
                    }
                }
            Button {
                Task { await verify() }
            } label: {
                HStack {
                    if busy { ProgressView().tint(.white) }
                    Text(busy ? "Checking…" : "Sign in")
                }
            }
            .buttonStyle(.fadePrimary)
            .disabled(code.count < 6 || busy)

            HStack(spacing: 12) {
                Button(resendIn > 0 ? "Resend in \(resendIn)s" : "Resend code") { Task { await sendCode() } }
                    .disabled(resendIn > 0 || busy)
                    .buttonStyle(FadeButtonStyle(kind: .glass, height: 52))
                Button("Change email") {
                    stage = .email
                    code = ""
                    error = nil
                    focus = .email
                }
                .buttonStyle(FadeButtonStyle(kind: .glass, height: 52))
            }
        }
    }

    private func sendCode() async {
        guard emailValid, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await app.sendCode(email: email)
            stage = .code
            code = ""
            autoSubmitted = false
            resendIn = 60
            focus = .code
        } catch {
            self.error = Self.friendly(error)
        }
    }

    private func verify() async {
        guard code.count >= 6, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await app.verify(email: email, code: code)
            Task { await app.prepareAudio() }
        } catch {
            self.error = Self.friendly(error)
            autoSubmitted = true
        }
    }

    static func friendly(_ error: Error) -> String {
        let msg = error.localizedDescription
        if msg.localizedCaseInsensitiveContains("rate limit") || msg.contains("429") {
            return "Too many emails sent. Wait a few minutes and try again."
        }
        if msg.localizedCaseInsensitiveContains("expired") || msg.localizedCaseInsensitiveContains("invalid") {
            return "That code didn't work. Check the latest email and try again."
        }
        if (error as? URLError) != nil { return "No connection. Check Wi-Fi and try again." }
        return msg
    }
}

/// Six large digit boxes over a hidden one-time-code field (accepts up to 8).
struct CodeBoxes: View {
    @Binding var code: String
    var focus: FocusState<SignInView.Field?>.Binding

    var body: some View {
        let count = max(6, code.count)
        ZStack {
            TextField("", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused(focus, equals: .code)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, minHeight: 72)
                .accessibilityLabel("Sign-in code")
                .accessibilityIdentifier("code-field")
            HStack(spacing: 8) {
                ForEach(0..<count, id: \.self) { i in
                    let chars = Array(code)
                    let ch = i < chars.count ? String(chars[i]) : ""
                    Text(ch)
                        .font(FadeFont.poppins(30, .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 68)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                                .stroke(i == code.count ? Theme.accent : Theme.stroke, lineWidth: i == code.count ? 2 : 1)
                        )
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = .code }
    }
}

/// Decorative hero: concentric head-zone rings, the FADE coverage motif.
struct HeroRings: View {
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width * 0.62, y: size.height * 0.3)
            for i in 0..<9 {
                let r = CGFloat(60 + i * 46)
                let rect = CGRect(x: c.x - r, y: c.y - r * 1.12, width: r * 2, height: r * 2.24)
                let alpha = 0.22 - Double(i) * 0.02
                ctx.stroke(Path(ellipseIn: rect), with: .color(i % 3 == 0 ? Theme.accent.opacity(alpha + 0.1) : .white.opacity(alpha * 0.6)),
                           style: StrokeStyle(lineWidth: i % 3 == 0 ? 2 : 1, dash: i % 2 == 0 ? [] : [6, 8]))
            }
            for k in 0..<8 {
                let a = Double(k) * .pi / 4 + 0.2
                var p = Path()
                p.move(to: CGPoint(x: c.x + cos(a) * 70, y: c.y + sin(a) * 78))
                p.addLine(to: CGPoint(x: c.x + cos(a) * 420, y: c.y + sin(a) * 470))
                ctx.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 1)
            }
            let dot = CGRect(x: c.x + 120, y: c.y - 160, width: 18, height: 18)
            ctx.fill(Path(ellipseIn: dot), with: .color(Theme.accent))
            ctx.stroke(Path(ellipseIn: dot.insetBy(dx: -6, dy: -6)), with: .color(Theme.accent.opacity(0.5)), lineWidth: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrivacySheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Eyebrow(text: "Privacy")
                Text("What FADE keeps").font(FadeFont.title)
                Group {
                    Text("• No video or photos are ever stored or uploaded. Camera frames are processed on this device and discarded.")
                    Text("• Face and hand landmarks exist only in memory for one frame.")
                    Text("• When you ask the voice coach for a visual check, one still frame is sent to the AI for that answer and is not saved.")
                    Text("• Saved: client name, hair type, notes, the cut template, step timings, coverage per zone, cue and alert events, and ratings. They sync to your private account.")
                }
                .font(FadeFont.body)
                .foregroundStyle(Theme.textSecondary)
                Button("Done") { dismiss() }.buttonStyle(.fadeLight).padding(.top, 12)
            }
            .padding(Theme.gutter)
        }
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}
