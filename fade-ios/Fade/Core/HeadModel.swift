import Foundation

/// The eight head zones a cut is planned and verified in.
public enum HeadZone: String, CaseIterable, Codable, Sendable, Identifiable {
    case top
    case crown
    case leftSide = "left_side"
    case rightSide = "right_side"
    case back
    case leftEar = "left_ear"
    case rightEar = "right_ear"
    case neckline

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .top: return "Top"
        case .crown: return "Crown"
        case .leftSide: return "Left side"
        case .rightSide: return "Right side"
        case .back: return "Back"
        case .leftEar: return "Left ear"
        case .rightEar: return "Right ear"
        case .neckline: return "Neckline"
        }
    }

    /// Outward unit direction of the zone's centre in head coordinates.
    public var centerDirection: Vec3 {
        func dir(az: Double, el: Double) -> Vec3 {
            let a = az * .pi / 180, e = el * .pi / 180
            return Vec3(sin(a) * cos(e), sin(e), cos(a) * cos(e))
        }
        switch self {
        case .top: return dir(az: 0, el: 75)
        case .crown: return dir(az: 180, el: 45)
        case .leftSide: return dir(az: 90, el: 30)
        case .rightSide: return dir(az: -90, el: 30)
        case .back: return dir(az: 180, el: 5)
        case .leftEar: return dir(az: 95, el: -5)
        case .rightEar: return dir(az: -95, el: -5)
        case .neckline: return dir(az: 180, el: -30)
        }
    }
}

/// Head coordinate frame used everywhere in the tracker:
/// origin at the centre of the head (roughly between the ears),
/// +x towards the client's LEFT, +y up, +z forward out of the face.
public enum HeadModel {
    /// Clipper samples farther than this from the head centre are ignored.
    public static let maxSampleRadius = 0.20
    public static let minSampleRadius = 0.03
    public static let leftEar = Vec3(0.075, 0.0, -0.005)
    public static let rightEar = Vec3(-0.075, 0.0, -0.005)
    public static let earRadius = 0.045
    /// Distance from an ear at which the "ear zone" warning fires.
    public static let earWarningRadius = 0.055

    /// Azimuth in degrees: 0 = front, +90 = client's left, ±180 = back.
    public static func azimuth(_ p: Vec3) -> Double { atan2(p.x, p.z) * 180 / .pi }
    /// Elevation in degrees above the ear plane.
    public static func elevation(_ p: Vec3) -> Double {
        atan2(p.y, sqrt(p.x * p.x + p.z * p.z)) * 180 / .pi
    }

    /// Bins a clipper position (head coordinates, metres) into a zone.
    /// Returns nil for the face, for points off the head, or far from it.
    public static func zone(for p: Vec3) -> HeadZone? {
        let r = p.length
        guard r >= minSampleRadius, r <= maxSampleRadius else { return nil }
        if p.distance(to: leftEar) <= earRadius { return .leftEar }
        if p.distance(to: rightEar) <= earRadius { return .rightEar }
        return zone(azimuth: azimuth(p), elevation: elevation(p))
    }

    /// Angular binning shared by sample classification and coverage cells.
    public static func zone(azimuth az: Double, elevation el: Double) -> HeadZone? {
        let absAz = abs(az)
        if absAz > 120 && el >= 25 && el < 60 { return .crown }
        if el >= 50 { return .top }
        if absAz > 100 && el < -15 && el >= -55 { return .neckline }
        if absAz > 135 && el >= -15 { return .back }
        if az >= 45 && az <= 135 && el >= -35 { return .leftSide }
        if az <= -45 && az >= -135 && el >= -35 { return .rightSide }
        if absAz < 45 && el >= 25 { return .top }
        return nil
    }

    /// Ear the point is close to, if any (for the "ear zone" cue).
    public static func nearEar(_ p: Vec3) -> HeadZone? {
        if p.distance(to: leftEar) <= earWarningRadius { return .leftEar }
        if p.distance(to: rightEar) <= earWarningRadius { return .rightEar }
        return nil
    }
}

/// Where each printed headband marker sits on the head.
/// The elastic band is worn level, just above the eyebrows and ears.
public enum HeadbandLayout {
    public static let bandHeight = 0.055     // metres above the head centre
    public static let bandRadius = 0.095     // metres from the vertical axis

    /// Marker ids H1...H6 and their azimuths (degrees, + = client's left).
    public static let markers: [(id: String, azimuth: Double, label: String)] = [
        ("H1", 0, "Front, centre of forehead"),
        ("H2", 60, "Front-left, above left temple"),
        ("H3", 120, "Back-left, behind left ear"),
        ("H4", 180, "Back, centre"),
        ("H5", -120, "Back-right, behind right ear"),
        ("H6", -60, "Front-right, above right temple"),
    ]

    public static let clipperTagID = "C"
    public static let payloadPrefix = "FADE:"

    public static func payload(for id: String) -> String { payloadPrefix + id }

    /// Parses a QR payload such as "FADE:H3" into its marker id.
    public static func markerID(fromPayload s: String) -> String? {
        guard s.hasPrefix(payloadPrefix) else { return nil }
        let id = String(s.dropFirst(payloadPrefix.count))
        if id == clipperTagID || markers.contains(where: { $0.id == id }) { return id }
        return nil
    }

    /// Pose of a headband marker's frame (X right as seen from outside, Y down,
    /// Z into the head) expressed in head coordinates.
    public static func markerPoseInHead(_ id: String) -> Pose? {
        guard let m = markers.first(where: { $0.id == id }) else { return nil }
        let a = m.azimuth * .pi / 180
        let n = Vec3(sin(a), 0, cos(a))            // outward normal
        let xm = Vec3(cos(a), 0, -sin(a))          // viewer's right
        let ym = Vec3(0, -1, 0)                    // down
        let zm = -n                                // into the head
        let t = n * bandRadius + Vec3(0, bandHeight, 0)
        return Pose(rotation: Mat3(columns: xm, ym, zm), translation: t)
    }

    /// Head pose in camera coordinates implied by one observed marker pose.
    public static func headPose(fromMarker id: String, markerInCamera: Pose) -> Pose? {
        guard let mh = markerPoseInHead(id) else { return nil }
        return markerInCamera * mh.inverse
    }

    /// Averages several head-pose estimates (translation mean, rotation chordal mean).
    public static func average(_ poses: [Pose]) -> Pose? {
        guard !poses.isEmpty else { return nil }
        if poses.count == 1 { return poses[0] }
        var t = Vec3.zero
        var sum = [Double](repeating: 0, count: 9)
        for p in poses {
            t = t + p.translation
            for i in 0..<9 { sum[i] += p.rotation.m[i] }
        }
        let rot = Mat3(sum.map { $0 / Double(poses.count) }).orthonormalized
        return Pose(rotation: rot, translation: t / Double(poses.count))
    }
}
