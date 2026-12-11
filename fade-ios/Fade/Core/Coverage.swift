import Foundation

public enum ZoneState: String, Codable, Sendable {
    /// Not touched yet.
    case notStarted = "not_started"
    /// The clipper has been seen in the zone but the done criteria are not met.
    case inProgress = "in_progress"
    /// Verified by tracking: coverage and passes met the step's criteria.
    case done
    /// Claimed finished (Next / voice) but the camera could not verify it.
    case unverified
}

public struct ZoneCoverage: Codable, Equatable, Sendable {
    public var fraction: Double
    public var state: ZoneState
    public var passes: Int
    public var visibleSeconds: Double

    public init(fraction: Double = 0, state: ZoneState = .notStarted, passes: Int = 0, visibleSeconds: Double = 0) {
        self.fraction = fraction
        self.state = state
        self.passes = passes
        self.visibleSeconds = visibleSeconds
    }
}

/// Bins clipper positions into head zones and tracks how much of each zone
/// the clipper has passed through. A zone can only become `.done` after the
/// camera has actually seen it; otherwise it is `.unverified`.
public struct CoverageMap: Codable, Equatable, Sendable {
    public static let cellDegrees = 10.0
    public static let minElevation = -55.0
    public static let maxElevation = 90.0
    /// A zone must have been in view at least this long to be verifiable.
    public static let minVisibleSeconds = 0.5

    public private(set) var zones: [HeadZone: ZoneCoverage]
    private var hits: [HeadZone: Set<Int>]

    public init() {
        zones = Dictionary(uniqueKeysWithValues: HeadZone.allCases.map { ($0, ZoneCoverage()) })
        hits = [:]
    }

    public subscript(zone: HeadZone) -> ZoneCoverage { zones[zone] ?? ZoneCoverage() }

    /// Number of angular cells belonging to each zone (computed once).
    public static let cellCounts: [HeadZone: Int] = {
        var counts: [HeadZone: Int] = [:]
        var az = -180.0 + cellDegrees / 2
        while az < 180 {
            var el = minElevation + cellDegrees / 2
            while el < maxElevation {
                let a = az * .pi / 180, e = el * .pi / 180
                let p = Vec3(sin(a) * cos(e), sin(e), cos(a) * cos(e)) * 0.09
                if let z = HeadModel.zone(for: p) { counts[z, default: 0] += 1 }
                el += cellDegrees
            }
            az += cellDegrees
        }
        return counts
    }()

    static func cellIndex(for p: Vec3) -> Int {
        let az = HeadModel.azimuth(p), el = HeadModel.elevation(p)
        let ai = min(35, max(0, Int(floor((az + 180) / cellDegrees))))
        let ei = min(Int((maxElevation - minElevation) / cellDegrees) - 1,
                     max(0, Int(floor((el - minElevation) / cellDegrees))))
        return ei * 36 + ai
    }

    /// Records one clipper sample in head coordinates. Returns the zone it fell in.
    @discardableResult
    public mutating func record(sample p: Vec3) -> HeadZone? {
        guard let z = HeadModel.zone(for: p) else { return nil }
        hits[z, default: []].insert(Self.cellIndex(for: p))
        var c = self[z]
        let total = Double(Self.cellCounts[z] ?? 1)
        c.fraction = min(1, Double(hits[z]?.count ?? 0) / max(1, total))
        // Seeing the clipper in a zone proves it is in view.
        c.visibleSeconds = max(c.visibleSeconds, Self.minVisibleSeconds)
        if c.state == .notStarted || c.state == .unverified { c.state = .inProgress }
        zones[z] = c
        return z
    }

    /// Accumulates visibility for zones currently facing the camera.
    public mutating func markVisible(_ visible: Set<HeadZone>, dt: Double) {
        guard dt > 0 else { return }
        for z in visible {
            var c = self[z]
            c.visibleSeconds += dt
            zones[z] = c
        }
    }

    public mutating func setPasses(_ n: Int, for zone: HeadZone) {
        var c = self[zone]
        c.passes = n
        zones[zone] = c
    }

    public func isVerifiable(_ zone: HeadZone) -> Bool {
        self[zone].visibleSeconds >= Self.minVisibleSeconds
    }

    /// Applies a step's done criteria. Only a zone the camera saw can be done.
    @discardableResult
    public mutating func evaluate(zone: HeadZone, minCoverage: Double, minPasses: Int) -> ZoneState {
        var c = self[zone]
        if c.state != .done, isVerifiable(zone), c.fraction >= minCoverage, c.passes >= minPasses {
            c.state = .done
        }
        zones[zone] = c
        return c.state
    }

    /// Called when the cutter finishes a zone manually (Next button or voice).
    /// If tracking never saw it, it is recorded as unverified, never done.
    @discardableResult
    public mutating func closeManually(_ zone: HeadZone, minCoverage: Double, minPasses: Int) -> ZoneState {
        let state = evaluate(zone: zone, minCoverage: minCoverage, minPasses: minPasses)
        if state == .done { return .done }
        var c = self[zone]
        if !isVerifiable(zone) || c.fraction == 0 {
            c.state = .unverified
        } else {
            c.state = .inProgress
        }
        zones[zone] = c
        return c.state
    }

    /// Zones whose centre faces the camera, given the head pose in camera
    /// coordinates (camera at the origin).
    public static func visibleZones(headInCamera head: Pose, threshold: Double = 0.2) -> Set<HeadZone> {
        let toCameraInHead = (head.rotation.transposed * (-head.translation)).normalized
        return Set(HeadZone.allCases.filter { $0.centerDirection.dot(toCameraInHead) > threshold })
    }
}
