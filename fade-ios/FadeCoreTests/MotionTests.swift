import XCTest
@testable import FadeCore

final class MotionTests: XCTestCase {
    let dt = 1.0 / 30

    func rotatingHead(_ degPerSec: Double, frames: Int, start: Double = 0, monitor: inout HeadMotionMonitor, t0: Double = 0) -> Int {
        var alerts = 0
        for i in 0...frames {
            let t = t0 + Double(i) * dt
            let angle = (start + degPerSec * Double(i) * dt) * .pi / 180
            let pose = Pose(rotation: Mat3.rotationY(angle), translation: Vec3(0, 0, 0.6))
            if monitor.update(t: t, headPose: pose) { alerts += 1 }
        }
        return alerts
    }

    func testStillHeadNeverAlerts() {
        var m = HeadMotionMonitor()
        XCTAssertEqual(rotatingHead(0, frames: 90, monitor: &m), 0)
    }

    func testSlowHeadMovementBelowThresholdDoesNotAlert() {
        var m = HeadMotionMonitor()
        XCTAssertEqual(rotatingHead(15, frames: 90, monitor: &m), 0)
        XCTAssertEqual(m.angularSpeed, 15, accuracy: 1.5)
    }

    func testFastSustainedTurnAlertsOncePerEpisode() {
        var m = HeadMotionMonitor()
        XCTAssertEqual(rotatingHead(80, frames: 45, monitor: &m), 1)
        // Calm down, then move again: a second episode alerts again.
        _ = rotatingHead(0, frames: 30, start: 80 * 45 * dt, monitor: &m, t0: 46 * dt)
        XCTAssertEqual(rotatingHead(80, frames: 30, start: 80 * 45 * dt, monitor: &m, t0: 77 * dt), 1)
    }

    func testThresholdIsConfigurable() {
        var th = MotionThresholds()
        th.headAngularSpeed = 100
        var m = HeadMotionMonitor(thresholds: th)
        XCTAssertEqual(rotatingHead(80, frames: 45, monitor: &m), 0)
    }

    func testSingleFrameJitterDoesNotAlert() {
        var m = HeadMotionMonitor()
        let still = Pose(rotation: .identity, translation: Vec3(0, 0, 0.6))
        let jump = Pose(rotation: Mat3.rotationY(0.15), translation: Vec3(0, 0, 0.6))
        var alerts = 0
        for i in 0..<60 {
            let p = (i == 30) ? jump : still
            if m.update(t: Double(i) * dt, headPose: p) { alerts += 1 }
        }
        XCTAssertEqual(alerts, 0, "a one-frame tracking glitch must not say hold still")
    }

    func testLinearHeadMotionAlerts() {
        var m = HeadMotionMonitor()
        var alerts = 0
        for i in 0..<30 {
            let p = Pose(rotation: .identity, translation: Vec3(0.2 * Double(i) * dt, 0, 0.6)) // 20 cm/s
            if m.update(t: Double(i) * dt, headPose: p) { alerts += 1 }
        }
        XCTAssertEqual(alerts, 1)
    }

    func testTrackingGapResetsHeadMonitor() {
        var m = HeadMotionMonitor()
        let a = Pose(rotation: .identity, translation: Vec3(0, 0, 0.6))
        let b = Pose(rotation: Mat3.rotationY(1.0), translation: Vec3(0, 0, 0.6))
        XCTAssertFalse(m.update(t: 0, headPose: a))
        XCTAssertFalse(m.update(t: 1.0, headPose: b), "a 1 s gap is not motion")
        XCTAssertEqual(m.angularSpeed, 0)
    }

    func testClipperSpeedMonitor() {
        var m = ClipperSpeedMonitor()
        var alerts = 0
        for i in 0..<30 { // 10 cm/s: fine
            if m.update(t: Double(i) * dt, position: Vec3(0.1 * Double(i) * dt, 0, 0.1)) { alerts += 1 }
        }
        XCTAssertEqual(alerts, 0)
        m.reset()
        for i in 0..<30 { // 40 cm/s: too fast
            if m.update(t: Double(i) * dt, position: Vec3(0.4 * Double(i) * dt, 0, 0.1)) { alerts += 1 }
        }
        XCTAssertEqual(alerts, 1)
        XCTAssertGreaterThan(m.speed, 0.3)
    }

    func testClipperBriefBurstBelowSustainDoesNotAlert() {
        var m = ClipperSpeedMonitor()
        var alerts = 0
        var x = 0.0
        for i in 0..<60 {
            x += (i >= 20 && i < 24) ? 0.4 * dt : 0.05 * dt
            if m.update(t: Double(i) * dt, position: Vec3(x, 0, 0.1)) { alerts += 1 }
        }
        XCTAssertEqual(alerts, 0)
    }

    // MARK: Pass counting

    func feed(_ c: inout PassCounter, from: Vec3, to: Vec3, frames: Int, t0: Double, zone: HeadZone = .back) -> (passes: Int, t: Double) {
        var done = 0
        var t = t0
        for i in 0...frames {
            let f = Double(i) / Double(frames)
            if c.update(t: t, position: from + (to - from) * f, zone: zone) { done += 1 }
            t += dt
        }
        for _ in 0..<10 { if c.update(t: t, position: nil, zone: nil) { done += 1 }; t += dt }
        return (done, t)
    }

    func testUpwardStrokesCountAsPasses() {
        var c = PassCounter(zone: .back, direction: .up)
        var r = feed(&c, from: Vec3(0, -0.03, -0.1), to: Vec3(0, 0.02, -0.1), frames: 15, t0: 0)
        XCTAssertEqual(r.passes, 1)
        r = feed(&c, from: Vec3(0.02, -0.03, -0.1), to: Vec3(0.02, 0.02, -0.1), frames: 15, t0: r.t)
        XCTAssertEqual(c.passes, 2)
    }

    func testWrongDirectionAndShortStrokesDoNotCount() {
        var c = PassCounter(zone: .back, direction: .up)
        _ = feed(&c, from: Vec3(0, 0.02, -0.1), to: Vec3(0, -0.03, -0.1), frames: 15, t0: 0)
        XCTAssertEqual(c.passes, 0, "downward stroke on an upward step")
        _ = feed(&c, from: Vec3(0, 0, -0.1), to: Vec3(0, 0.01, -0.1), frames: 10, t0: 2)
        XCTAssertEqual(c.passes, 0, "1 cm is not a pass")
    }

    func testSamplesInOtherZonesAreIgnored() {
        var c = PassCounter(zone: .back, direction: .up)
        _ = feed(&c, from: Vec3(0, -0.03, -0.1), to: Vec3(0, 0.02, -0.1), frames: 15, t0: 0, zone: .leftSide)
        XCTAssertEqual(c.passes, 0)
    }

    func testReversalSplitsIntoTwoPasses() {
        var c = PassCounter(zone: .back, direction: .any)
        var t = 0.0
        var passes = 0
        for i in 0...15 { if c.update(t: t, position: Vec3(0.004 * Double(i), 0, -0.1), zone: .back) { passes += 1 }; t += dt }
        for _ in 0..<10 { if c.update(t: t, position: nil, zone: nil) { passes += 1 }; t += dt }
        XCTAssertEqual(passes, 1)
        var up = PassCounter(zone: .back, direction: .up)
        t = 0
        passes = 0
        for i in 0...10 { if up.update(t: t, position: Vec3(0, 0.003 * Double(i), -0.1), zone: .back) { passes += 1 }; t += dt }
        for i in 0...10 { if up.update(t: t, position: Vec3(0, 0.03 - 0.003 * Double(i), -0.1), zone: .back) { passes += 1 }; t += dt }
        for i in 0...10 { if up.update(t: t, position: Vec3(0, 0.003 * Double(i), -0.1), zone: .back) { passes += 1 }; t += dt }
        for _ in 0..<10 { if up.update(t: t, position: nil, zone: nil) { passes += 1 }; t += dt }
        XCTAssertEqual(passes, 2, "up, down (not counted), up")
    }
}
