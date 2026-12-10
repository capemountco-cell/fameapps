import FadeCore
import SwiftUI

/// Top-down coverage map: face at the top, the client's left on screen left
/// (as seen by a cutter standing behind the chair).
struct HeadMapView: View {
    let coverage: [String: ZoneCoverage]
    var current: HeadZone?
    var showLabels = true

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2 + s * 0.02)
            let R = s * 0.34
            func cov(_ z: HeadZone) -> ZoneCoverage { coverage[z.rawValue] ?? ZoneCoverage() }
            func fill(_ z: HeadZone) -> Color {
                let c = cov(z)
                switch c.state {
                case .inProgress: return Theme.accent.opacity(0.22 + 0.6 * c.fraction)
                default: return Theme.zoneColor(c.state)
                }
            }
            func ringSegment(from a0: Double, to a1: Double, r0: CGFloat, r1: CGFloat) -> Path {
                var p = Path()
                p.addArc(center: c, radius: r1, startAngle: .degrees(a0), endAngle: .degrees(a1), clockwise: false)
                p.addArc(center: c, radius: r0, startAngle: .degrees(a1), endAngle: .degrees(a0), clockwise: true)
                p.closeSubpath()
                return p
            }
            let gap = 2.0
            // Screen angles: 0° = right, 90° = down (back of head), 180° = left, 270° = up (face).
            let shapes: [(HeadZone, Path)] = [
                (.rightSide, ringSegment(from: -40 + gap, to: 45 - gap, r0: R * 0.5, r1: R)),
                (.back, ringSegment(from: 45 + gap, to: 135 - gap, r0: R * 0.5, r1: R)),
                (.leftSide, ringSegment(from: 135 + gap, to: 220 - gap, r0: R * 0.5, r1: R)),
                (.neckline, ringSegment(from: 62, to: 118, r0: R + 4, r1: R * 1.2)),
                (.top, Path(ellipseIn: CGRect(x: c.x - R * 0.47, y: c.y - R * 0.5, width: R * 0.94, height: R * 0.94))),
                (.crown, Path(ellipseIn: CGRect(x: c.x - R * 0.2, y: c.y + R * 0.06, width: R * 0.4, height: R * 0.4))),
                (.leftEar, Path(ellipseIn: CGRect(x: c.x - R * 1.24, y: c.y - R * 0.2, width: R * 0.26, height: R * 0.42))),
                (.rightEar, Path(ellipseIn: CGRect(x: c.x + R * 0.98, y: c.y - R * 0.2, width: R * 0.26, height: R * 0.42))),
            ]
            // Face wedge (not a zone).
            ctx.fill(ringSegment(from: 220 + gap, to: 320 - gap, r0: R * 0.5, r1: R), with: .color(.white.opacity(0.04)))
            var nose = Path()
            nose.move(to: CGPoint(x: c.x - R * 0.1, y: c.y - R * 1.0))
            nose.addLine(to: CGPoint(x: c.x, y: c.y - R * 1.16))
            nose.addLine(to: CGPoint(x: c.x + R * 0.1, y: c.y - R * 1.0))
            ctx.stroke(nose, with: .color(.white.opacity(0.5)), lineWidth: 2)

            for (z, path) in shapes {
                ctx.fill(path, with: .color(Theme.background))
                ctx.fill(path, with: .color(fill(z)))
                ctx.stroke(path, with: .color(.white.opacity(0.12)), lineWidth: 1)
                if cov(z).state == .unverified {
                    let b = path.boundingRect
                    ctx.draw(Text("?").font(.system(size: max(10, s * 0.07), weight: .heavy)).foregroundColor(.black),
                             at: CGPoint(x: b.midX, y: b.midY))
                }
            }
            if let current, let p = shapes.first(where: { $0.0 == current })?.1 {
                ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: max(2, s * 0.018), lineJoin: .round))
            }
            if showLabels && s > 200 {
                let font = Font.system(size: s * 0.045, weight: .semibold)
                func label(_ t: String, _ p: CGPoint) {
                    ctx.draw(Text(t).font(font).foregroundColor(.white.opacity(0.85)), at: p)
                }
                label("TOP", CGPoint(x: c.x, y: c.y - R * 0.22))
                label("CROWN", CGPoint(x: c.x, y: c.y + R * 0.6))
                label("L", CGPoint(x: c.x - R * 0.76, y: c.y))
                label("R", CGPoint(x: c.x + R * 0.76, y: c.y))
                label("BACK", CGPoint(x: c.x, y: c.y + R * 0.8 + s * 0.03))
                label("NECK", CGPoint(x: c.x, y: c.y + R * 1.32))
                label("FACE", CGPoint(x: c.x, y: c.y - R * 0.75))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        HeadZone.allCases.map { z in
            let c = coverage[z.rawValue] ?? ZoneCoverage()
            return "\(z.title) \(c.state.rawValue.replacingOccurrences(of: "_", with: " ")) \(Int(c.fraction * 100)) percent"
        }.joined(separator: ", ")
    }
}

struct ZoneLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            item(Theme.zoneColor(.notStarted), "Not started")
            item(Theme.accent.opacity(0.5), "In progress")
            item(Theme.accent, "Done")
            item(Theme.warning, "Unverified")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Theme.textSecondary)
    }
    private func item(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 6) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 14, height: 14); Text(t) }
    }
}

/// Camera-space overlay: head outline, zone markers that follow the head
/// pose, headband markers and the clipper.
struct TrackingOverlay: View {
    let frame: TrackingFrame?
    let coverage: [String: ZoneCoverage]
    let current: HeadZone?
    var debug = false

    var body: some View {
        Canvas { ctx, size in
            guard let f = frame else { return }
            let swap = OrientationMap.swapsAxes(CameraTracker.displayEXIF)
            let imgW = swap ? f.rawHeight : f.rawWidth
            let imgH = swap ? f.rawWidth : f.rawHeight
            func toView(_ raw: Point2) -> CGPoint {
                let n = OrientationMap.orientedPoint(fromRaw: Point2(raw.x / f.rawWidth, raw.y / f.rawHeight), exif: CameraTracker.displayEXIF)
                let v = OrientationMap.aspectFill(n, imageWidth: imgW, imageHeight: imgH, viewWidth: size.width, viewHeight: size.height)
                return CGPoint(x: v.x, y: v.y)
            }
            let scale = max(size.width / imgW, size.height / imgH)

            if let head = f.headPose, let hc = f.intrinsics.project(head.translation) {
                let center = toView(hc)
                let r = CGFloat(f.intrinsics.fx * 0.12 / max(0.05, head.translation.z) * scale)
                ctx.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r * 1.15, width: r * 2, height: r * 2.3)),
                           with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                let toCam = (head.rotation.transposed * (-head.translation)).normalized
                for z in HeadZone.allCases {
                    let dir = z.centerDirection
                    let facing = dir.dot(toCam)
                    guard facing > 0.05, let px = f.intrinsics.project(head.apply(dir * 0.115)) else { continue }
                    let p = toView(px)
                    let cv = coverage[z.rawValue] ?? ZoneCoverage()
                    let isCurrent = z == current
                    let d: CGFloat = isCurrent ? 34 : 22
                    let color: Color = cv.state == .inProgress ? Theme.accent.opacity(0.35 + 0.6 * cv.fraction) : Theme.zoneColor(cv.state)
                    let rect = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
                    ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity(cv.state == .notStarted ? 0.6 : 1)))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(isCurrent ? .white : .black.opacity(0.5)), lineWidth: isCurrent ? 3 : 1.5)
                    if isCurrent {
                        ctx.draw(Text(z.title.uppercased()).font(.system(size: 15, weight: .heavy)).foregroundColor(.white),
                                 at: CGPoint(x: p.x, y: p.y - d / 2 - 14))
                    }
                }
            }
            if debug {
                for (_, m) in f.headbandMarkers {
                    let p = toView(m)
                    ctx.stroke(Path(CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)), with: .color(.green), lineWidth: 2)
                }
            }
            if let tag = f.clipperTagPx {
                let p = toView(tag)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24)), with: .color(Theme.accent))
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 18, y: p.y - 18, width: 36, height: 36)), with: .color(.white), lineWidth: 3)
            } else if let hand = f.handPx {
                let p = toView(hand)
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)), with: .color(Theme.accent), style: StrokeStyle(lineWidth: 3, dash: [5, 4]))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Full-bleed camera preview (frames are already oriented upright and mirrored).
struct CameraPreview: View {
    let image: CGImage?
    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else {
                ZStack {
                    Color.black
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Starting camera…").font(FadeFont.body).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}
