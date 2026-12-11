import Foundation

/// Thresholds for the instant safety and quality cues. Tunable from Settings.
public struct MotionThresholds: Codable, Equatable, Sendable {
    /// Head rotation speed (degrees/second) that counts as "moving".
    public var headAngularSpeed: Double = 35
    /// Head translation speed (metres/second) that counts as "moving".
    public var headLinearSpeed: Double = 0.10
    /// How long the head must keep moving before "hold still" fires.
    public var headSustain: Double = 0.2
    /// Clipper speed relative to the head (metres/second) that is "too fast".
    public var clipperSpeed: Double = 0.18
    /// How long the clipper must stay too fast before "slow down" fires.
    public var clipperSustain: Double = 0.25
    /// Samples further apart than this restart speed estimation.
    public var maxGap: Double = 0.25

    public init() {}
}

/// Detects head motion beyond a threshold. Feed it head poses with timestamps;
/// it returns true on the frame where an alert should fire (rising edge).
public struct HeadMotionMonitor: Sendable {
    public var thresholds: MotionThresholds
    private var last: (t: Double, pose: Pose)?
    private var smoothedAngular = 0.0
    private var smoothedLinear = 0.0
    private var aboveSince: Double?
    private var alerting = false
    public private(set) var angularSpeed = 0.0
    public private(set) var linearSpeed = 0.0

    public init(thresholds: MotionThresholds = MotionThresholds()) {
        self.thresholds = thresholds
    }

    public mutating func reset() {
        last = nil; smoothedAngular = 0; smoothedLinear = 0; aboveSince = nil; alerting = false
    }

    /// Returns true when the head has moved too much for long enough (once per episode).
    public mutating func update(t: Double, headPose: Pose) -> Bool {
        defer { last = (t, headPose) }
        guard let prev = last else { return false }
        let dt = t - prev.t
        if dt <= 0 { return false }
        if dt > thresholds.maxGap {
            smoothedAngular = 0; smoothedLinear = 0; aboveSince = nil
            return false
        }
        let ang = Mat3.angleBetween(prev.pose.rotation, headPose.rotation) * 180 / .pi / dt
        let lin = headPose.translation.distance(to: prev.pose.translation) / dt
        let alpha = min(1, dt / 0.1) // ~100 ms smoothing
        smoothedAngular += (ang - smoothedAngular) * alpha
        smoothedLinear += (lin - smoothedLinear) * alpha
        angularSpeed = smoothedAngular
        linearSpeed = smoothedLinear

        let moving = smoothedAngular > thresholds.headAngularSpeed || smoothedLinear > thresholds.headLinearSpeed
        let calm = smoothedAngular < thresholds.headAngularSpeed * 0.6 && smoothedLinear < thresholds.headLinearSpeed * 0.6
        if moving {
            if aboveSince == nil { aboveSince = t }
            if !alerting, let s = aboveSince, t - s >= thresholds.headSustain {
                alerting = true
                return true
            }
        } else {
            aboveSince = nil
            if calm { alerting = false }
        }
        return false
    }
}

/// Detects the clipper moving too fast relative to the head.
public struct ClipperSpeedMonitor: Sendable {
    public var thresholds: MotionThresholds
    private var last: (t: Double, p: Vec3)?
    private var smoothed = 0.0
    private var aboveSince: Double?
    private var alerting = false
    public private(set) var speed = 0.0

    public init(thresholds: MotionThresholds = MotionThresholds()) {
        self.thresholds = thresholds
    }

    public mutating func reset() {
        last = nil; smoothed = 0; aboveSince = nil; alerting = false
    }

    /// `p` is the clipper position in head coordinates. Returns true on the
    /// frame where "slow down" should fire.
    public mutating func update(t: Double, position p: Vec3) -> Bool {
        defer { last = (t, p) }
        guard let prev = last else { return false }
        let dt = t - prev.t
        if dt <= 0 { return false }
        if dt > thresholds.maxGap {
            smoothed = 0; aboveSince = nil
            return false
        }
        let v = p.distance(to: prev.p) / dt
        let alpha = min(1, dt / 0.12)
        smoothed += (v - smoothed) * alpha
        speed = smoothed
        if smoothed > thresholds.clipperSpeed {
            if aboveSince == nil { aboveSince = t }
            if !alerting, let s = aboveSince, t - s >= thresholds.clipperSustain {
                alerting = true
                return true
            }
        } else {
            aboveSince = nil
            if smoothed < thresholds.clipperSpeed * 0.7 { alerting = false }
        }
        return false
    }
}

/// Stroke direction for a step, in head coordinates.
public enum StrokeDirection: String, Codable, CaseIterable, Sendable {
    case up
    case down
    case frontToBack = "front_to_back"
    case backToFront = "back_to_front"
    case any

    public var title: String {
        switch self {
        case .up: return "Upward"
        case .down: return "Downward"
        case .frontToBack: return "Front → back"
        case .backToFront: return "Back → front"
        case .any: return "Any direction"
        }
    }

    public var axis: Vec3? {
        switch self {
        case .up: return Vec3(0, 1, 0)
        case .down: return Vec3(0, -1, 0)
        case .frontToBack: return Vec3(0, 0, -1)
        case .backToFront: return Vec3(0, 0, 1)
        case .any: return nil
        }
    }
}

/// Counts clipper passes through a zone. A pass is a continuous stroke inside
/// the zone that travels at least `minTravel` metres along the step direction.
public struct PassCounter: Sendable {
    public let zone: HeadZone
    public let direction: StrokeDirection
    public var minTravel = 0.025
    public var maxGap = 0.4
    public private(set) var passes = 0

    private var strokeStart: Vec3?
    private var lastPoint: Vec3?
    private var lastT: Double?
    private var bestTravel = 0.0

    public init(zone: HeadZone, direction: StrokeDirection, passes: Int = 0) {
        self.zone = zone
        self.direction = direction
        self.passes = passes
    }

    /// Feeds one sample (nil zone = clipper not on this zone / not seen).
    /// Returns true when a pass was just completed.
    public mutating func update(t: Double, position p: Vec3?, zone sampleZone: HeadZone?) -> Bool {
        defer { if p != nil && sampleZone == zone { lastT = t } }
        guard let p, sampleZone == zone else {
            // Leaving the zone or losing the tag ends the stroke after a grace gap.
            if let lt = lastT, t - lt > maxGap / 2 { return endStroke() }
            return false
        }
        if let lt = lastT, t - lt > maxGap {
            let done = endStroke()
            begin(at: p)
            return done
        }
        guard let start = strokeStart, lastPoint != nil else {
            begin(at: p)
            return false
        }
        if let axis = direction.axis {
            let travel = (p - start).dot(axis)
            bestTravel = max(bestTravel, travel)
            // Retreating more than 1.2 cm from the furthest point is a reversal:
            // it ends the stroke and starts a new one.
            if bestTravel - travel > 0.012 {
                let done = endStroke()
                begin(at: p)
                return done
            }
        } else {
            bestTravel = max(bestTravel, p.distance(to: start))
        }
        lastPoint = p
        return false
    }

    private mutating func begin(at p: Vec3) {
        strokeStart = p
        lastPoint = p
        bestTravel = 0
    }

    private mutating func endStroke() -> Bool {
        defer { strokeStart = nil; lastPoint = nil; bestTravel = 0 }
        if strokeStart != nil && bestTravel >= minTravel {
            passes += 1
            return true
        }
        return false
    }
}
