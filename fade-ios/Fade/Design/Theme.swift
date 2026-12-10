import SwiftUI
import FadeCore

/// FADE design tokens. Dark, high-contrast, built to be read at arm's length
/// with clippers in hand. Layout language follows the reference: full-bleed
/// dark canvas, small tracked eyebrow, big two-tone heading, pill CTA pinned
/// to the bottom, glass panels over camera.
enum Theme {
    static let background = Color(hex: 0x141414)
    static let surface = Color(hex: 0x1E1E1E)
    static let surfaceRaised = Color(hex: 0x272727)
    static let stroke = Color.white.opacity(0.09)
    static let accent = Color(hex: 0xFF5A1F)
    static let accentSoft = Color(hex: 0xFF5A1F).opacity(0.16)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.64)
    static let textTertiary = Color.white.opacity(0.42)
    static let success = Color(hex: 0x34D399)
    static let warning = Color(hex: 0xFFC53D)
    static let danger = Color(hex: 0xFF453A)

    static let radiusS: CGFloat = 14
    static let radiusM: CGFloat = 20
    static let radiusL: CGFloat = 28
    static let gutter: CGFloat = 20
    static let minTap: CGFloat = 44
    static let buttonHeight: CGFloat = 60
    static let controlHeight: CGFloat = 88

    static func zoneColor(_ state: ZoneState) -> Color {
        switch state {
        case .notStarted: return Color.white.opacity(0.10)
        case .inProgress: return accent.opacity(0.55)
        case .done: return accent
        case .unverified: return warning
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Poppins for headings, SF Pro (system) for body text.
enum FadeFont {
    static func poppins(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        let name: String
        switch weight {
        case .heavy, .black: name = "Poppins-ExtraBold"
        case .bold: name = "Poppins-Bold"
        case .semibold: name = "Poppins-SemiBold"
        case .medium: name = "Poppins-Medium"
        default: name = "Poppins-Regular"
        }
        return .custom(name, size: size, relativeTo: size >= 28 ? .largeTitle : .title2)
    }

    static let display = poppins(40, .bold)
    static let title = poppins(30, .bold)
    static let headline = poppins(21, .semibold)
    static let body = Font.system(size: 18, weight: .regular)
    static let bodyStrong = Font.system(size: 18, weight: .semibold)
    static let caption = Font.system(size: 15, weight: .medium)
    static let eyebrow = Font.system(size: 13, weight: .semibold)
}

// MARK: - Reusable pieces

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(FadeFont.eyebrow)
            .tracking(2.4)
            .foregroundStyle(Theme.textSecondary)
    }
}

/// Big heading whose second line is dimmed, like the reference hero.
struct TwoToneTitle: View {
    let bright: String
    let dim: String
    var size: CGFloat = 40
    var body: some View {
        (Text(bright).foregroundColor(Theme.textPrimary) + Text(dim).foregroundColor(Theme.textPrimary.opacity(0.55)))
            .font(FadeFont.poppins(size, .bold))
            .lineSpacing(-4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Wordmark: View {
    var size: CGFloat = 22
    var body: some View {
        Text("FADE")
            .font(FadeFont.poppins(size, .heavy))
            .tracking(-0.5)
            .foregroundStyle(Color.black)
            .padding(.horizontal, size * 0.3)
            .padding(.vertical, size * 0.06)
            .background(Color.white)
            .overlay(alignment: .bottomTrailing) {
                Rectangle().fill(Theme.accent).frame(width: size * 0.32, height: size * 0.32)
                    .offset(x: size * 0.16, y: size * 0.16)
            }
            .accessibilityLabel("Fade")
    }
}

enum FadeButtonStyleKind { case primary, light, glass, danger }

struct FadeButtonStyle: ButtonStyle {
    var kind: FadeButtonStyleKind = .primary
    var height: CGFloat = Theme.buttonHeight
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 19, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay(Capsule().stroke(kind == .glass ? Theme.stroke : .clear, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .primary, .danger: return .white
        case .light: return .black
        case .glass: return .white
        }
    }

    private var background: AnyShapeStyle {
        switch kind {
        case .primary: return AnyShapeStyle(Theme.accent)
        case .light: return AnyShapeStyle(Color.white)
        case .glass: return AnyShapeStyle(Color.white.opacity(0.08))
        case .danger: return AnyShapeStyle(Theme.danger)
        }
    }
}

extension ButtonStyle where Self == FadeButtonStyle {
    static var fadePrimary: FadeButtonStyle { FadeButtonStyle(kind: .primary) }
    static var fadeLight: FadeButtonStyle { FadeButtonStyle(kind: .light) }
    static var fadeGlass: FadeButtonStyle { FadeButtonStyle(kind: .glass) }
}

struct GlassPanel<Content: View>: View {
    var padding: CGFloat = 18
    var radius: CGFloat = Theme.radiusL
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial.opacity(0.9), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

/// Selectable capsule chip with a 48 pt touch target.
struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 18)
                .frame(minHeight: 48)
                .foregroundStyle(selected ? Color.black : Theme.textPrimary)
                .background(selected ? Color.white : Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(selected ? .clear : Theme.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small status pill (sync state, tracking state).
struct StatusPill: View {
    let text: String
    var color: Color = Theme.success
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .background(Color.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
    }
}

struct FadeTextField: View {
    let title: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?
    var axis: Axis = .horizontal

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(text: title)
            TextField("", text: $text, axis: axis)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .keyboardType(keyboard)
                .textContentType(contentType)
                .tint(Theme.accent)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(minHeight: 60)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
        }
    }
}

struct ScreenBackground: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Theme.accent.opacity(0.18), .clear], center: .topTrailing, startRadius: 10, endRadius: 520)
            LinearGradient(colors: [.clear, Color.black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Standard full-bleed screen chrome.
    func fadeScreen() -> some View {
        self.background(ScreenBackground())
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

func formatDuration(_ s: Double) -> String {
    let total = Int(s.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}
