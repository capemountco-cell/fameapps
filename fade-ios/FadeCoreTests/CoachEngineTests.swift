import XCTest
@testable import FadeCore

final class CoachEngineTests: XCTestCase {
    var engine: CoachEngine!
    var t = 0.0
    let fps = 1.0 / 30

    override func setUp() {
        engine = CoachEngine(template: Fixtures.simpleTemplate())
        t = 0
    }

    @discardableResult
    func observe(head: Pose? = frontalHead, clipper: Vec3?) -> [CoachEffect] {
        t += fps
        return engine.process(TrackingObservation(t: t, headPose: head, clipper: clipper, clipperSource: .tag))
    }

    /// One upward stroke on the client's left side at a given azimuth, then the
    /// clipper leaves the zone for half a second (ending the pass).
    @discardableResult
    func strokeLeftSide(az: Double, head: Pose = headTurned(toShow: 90)) -> [CoachEffect] {
        var out: [CoachEffect] = []
        var el = 28.0
        while el <= 49 {
            out += observe(head: head, clipper: headPoint(az: az, el: el, r: 0.11))
            el += 1.5
        }
        for _ in 0..<15 { out += observe(head: head, clipper: nil) }
        return out
    }

    func testStartPlaysSessionAndFirstStepCues() {
        let fx = engine.handle(.start, at: 0)
        XCTAssertEqual(engine.phase, .running)
        XCTAssertEqual(engine.stepIndex, 0)
        XCTAssertEqual(cues(fx), ["session_start", "zone_left_side", "guard_2"])
        XCTAssertTrue(fx.contains(.stepChanged(index: 0)))
        XCTAssertEqual(logs(fx).first?.kind, "session")
    }

    func testCommandsBeforeStartAreIgnored() {
        XCTAssertTrue(engine.handle(.next, at: 1).isEmpty)
        XCTAssertTrue(engine.handle(.back, at: 1).isEmpty)
        XCTAssertTrue(engine.handle(.pause, at: 1).isEmpty)
        XCTAssertTrue(engine.handle(.resume, at: 1).isEmpty)
        XCTAssertTrue(engine.process(TrackingObservation(t: 1, headPose: frontalHead, clipper: nil)).isEmpty)
        XCTAssertEqual(engine.phase, .ready)
    }

    func testNextBackAndFinishTransitions() {
        engine.handle(.start, at: 0)
        let n1 = engine.handle(.next, at: 5)
        XCTAssertEqual(engine.stepIndex, 1)
        XCTAssertTrue(n1.contains(.stepChanged(index: 1)))
        XCTAssertEqual(cues(n1), ["step_unverified", "zone_right_side", "guard_3"])
        XCTAssertEqual(engine.steps[0].outcome, .unverified, "zone was never seen, so it cannot be done")

        let b = engine.handle(.back, at: 6)
        XCTAssertEqual(engine.stepIndex, 0)
        XCTAssertEqual(cues(b).first, "back_step")
        XCTAssertEqual(engine.steps[0].outcome, .pending)

        XCTAssertTrue(engine.handle(.back, at: 7).isEmpty, "cannot go back from the first step")

        engine.handle(.next, at: 8)
        engine.handle(.next, at: 9)
        XCTAssertEqual(engine.stepIndex, 2)
        let fin = engine.handle(.next, at: 10)
        XCTAssertEqual(engine.phase, .finished)
        XCTAssertTrue(fin.contains(.finished))
        XCTAssertTrue(cues(fin).contains("session_complete"))
        XCTAssertTrue(engine.handle(.next, at: 11).isEmpty)
    }

    func testPauseStopsTheStepClockAndIgnoresTracking() {
        engine.handle(.start, at: 0)
        let p = engine.handle(.pause, at: 10)
        XCTAssertEqual(cues(p), ["paused"])
        XCTAssertEqual(engine.phase, .paused)
        XCTAssertTrue(engine.handle(.pause, at: 11).isEmpty, "pause twice is a no-op")
        // Wild head motion while paused must not fire anything.
        for i in 0..<30 {
            let pose = Pose(rotation: Mat3.rotationY(Double(i) * 0.3), translation: Vec3(0, 0, 0.6))
            XCTAssertTrue(engine.process(TrackingObservation(t: 12 + Double(i) * fps, headPose: pose, clipper: nil)).isEmpty)
        }
        let r = engine.handle(.resume, at: 30)
        XCTAssertEqual(cues(r), ["resumed"])
        XCTAssertEqual(engine.phase, .running)
        engine.handle(.next, at: 35)
        XCTAssertEqual(engine.steps[0].seconds, 15, accuracy: 1e-6, "10 s before pause + 5 s after resume")
        XCTAssertEqual(engine.activeSeconds, 15, accuracy: 1e-6)
    }

    func testNextWhilePausedResumesOnNextStep() {
        engine.handle(.start, at: 0)
        engine.handle(.pause, at: 2)
        engine.handle(.next, at: 4)
        XCTAssertEqual(engine.phase, .running)
        XCTAssertEqual(engine.stepIndex, 1)
    }

    func testVerifiedCoverageCompletesStepAndMarksZoneDone() {
        engine.handle(.start, at: 0)
        t = 0
        var all: [CoachEffect] = []
        for az in stride(from: 50.0, through: 130.0, by: 10) { all += strokeLeftSide(az: az) }
        XCTAssertGreaterThanOrEqual(engine.steps[0].passes, 2)
        XCTAssertTrue(engine.isStepComplete)
        XCTAssertTrue(cues(all).contains("step_complete"))
        XCTAssertEqual(cues(all).filter { $0 == "step_complete" }.count, 1, "announced once")
        XCTAssertGreaterThan(engine.coverage[.leftSide].fraction, 0.2)
        engine.handle(.next, at: t + 1)
        XCTAssertEqual(engine.steps[0].outcome, .done)
        XCTAssertEqual(engine.coverage[.leftSide].state, .done)
        XCTAssertFalse(cues(all).contains("slow_down"))
        XCTAssertFalse(cues(all).contains("hold_still"))
    }

    func testPassesLeftCues() {
        var tpl = Fixtures.simpleTemplate()
        tpl.steps[0].passes = 3
        tpl.steps[0].done.minPasses = 3
        tpl.steps[0].done.minCoverage = 0.99
        engine = CoachEngine(template: tpl)
        engine.handle(.start, at: 0)
        let first = strokeLeftSide(az: 80)
        XCTAssertEqual(engine.passesDone, 1)
        XCTAssertEqual(engine.passesLeft, 2)
        XCTAssertTrue(cues(first).contains("two_passes_left"))
        let second = strokeLeftSide(az: 90)
        XCTAssertTrue(cues(second).contains("one_pass_left"))
    }

    func testUnseenZoneMarkedDoneByVoiceIsUnverified() {
        engine.handle(.start, at: 0)
        let fx = engine.handle(.markZoneDone(.back), at: 1)
        XCTAssertEqual(engine.coverage[.back].state, .unverified)
        XCTAssertTrue(cues(fx).contains("zone_not_visible"))
        XCTAssertEqual(logs(fx).first?.name, "marked_unverified")
    }

    func testHoldStillFiresOnFastHeadTurnOnlyOnce() {
        engine.handle(.start, at: 0)
        var fx: [CoachEffect] = []
        // Steady first.
        for _ in 0..<15 { fx += observe(head: frontalHead, clipper: nil) }
        XCTAssertFalse(cues(fx).contains("hold_still"))
        // Turn at ~90 deg/s for 0.6 s.
        for i in 0..<18 {
            fx += observe(head: headTurned(toShow: Double(i) * 3), clipper: nil)
        }
        XCTAssertEqual(cues(fx).filter { $0 == "hold_still" }.count, 1)
        XCTAssertEqual(engine.motionAlertCount, 1)
        XCTAssertTrue(logs(fx).contains { $0.kind == "motion_alert" })
    }

    func testSlowDownFiresWhenClipperTooFast() {
        engine.handle(.start, at: 0)
        var fx: [CoachEffect] = []
        let head = headTurned(toShow: 90)
        // 0.11 m radius, 3 deg per frame at 30 fps ≈ 0.17 m/s... use 6 deg/frame ≈ 0.35 m/s.
        var az = 50.0
        for _ in 0..<15 {
            fx += observe(head: head, clipper: headPoint(az: az, el: 35, r: 0.11))
            az += 6
        }
        XCTAssertTrue(cues(fx).contains("slow_down"))
        XCTAssertEqual(engine.speedAlertCount, 1)
    }

    func testEarZoneFiresNearEarWithCooldown() {
        engine.handle(.start, at: 0)
        var fx: [CoachEffect] = []
        let head = headTurned(toShow: 90)
        fx += observe(head: head, clipper: Vec3(0.085, 0.0, 0.0))
        XCTAssertTrue(cues(fx).contains("ear_zone"))
        // Leave and come back quickly: suppressed by the cooldown.
        fx = observe(head: head, clipper: headPoint(az: 90, el: 45, r: 0.11))
        fx += observe(head: head, clipper: Vec3(0.085, 0.0, 0.0))
        XCTAssertFalse(cues(fx).contains("ear_zone"))
        // After the cooldown it fires again.
        t += 9
        fx = observe(head: head, clipper: headPoint(az: 90, el: 45, r: 0.11))
        fx += observe(head: head, clipper: Vec3(0.085, 0.0, 0.0))
        XCTAssertTrue(cues(fx).contains("ear_zone"))
    }

    func testTrackingLostAnnouncedOnce() {
        engine.handle(.start, at: 0)
        var fx: [CoachEffect] = []
        for _ in 0..<(30 * 10) { fx += observe(head: frontalHead, clipper: nil) }
        XCTAssertEqual(cues(fx).filter { $0 == "tracking_lost" }.count, 1)
    }

    func testFinishFromMiddleRecordsStepsAndSnapshot() {
        engine.handle(.start, at: 0)
        engine.handle(.next, at: 3)
        let fx = engine.handle(.finish, at: 4)
        XCTAssertTrue(fx.contains(.finished))
        XCTAssertEqual(engine.phase, .finished)
        let snap = engine.snapshot()
        XCTAssertEqual(snap.phase, .finished)
        XCTAssertEqual(snap.stepCount, 3)
        XCTAssertEqual(snap.coverage.count, HeadZone.allCases.count)
        XCTAssertEqual(engine.steps[0].seconds, 3, accuracy: 1e-6)
        XCTAssertEqual(engine.steps[1].seconds, 1, accuracy: 1e-6)
    }

    func testCueCountMatchesLoggedCueEvents() {
        var fx = engine.handle(.start, at: 0)
        fx += engine.handle(.next, at: 1)
        fx += engine.handle(.pause, at: 2)
        fx += engine.handle(.resume, at: 3)
        XCTAssertEqual(engine.cueCount, logs(fx).filter { $0.kind == "cue" }.count)
        XCTAssertEqual(engine.cueCount, cues(fx).count)
    }

    func testRealTemplatesRunEndToEnd() throws {
        for id in Fixtures.templateIDs {
            var e = CoachEngine(template: try Fixtures.template(id))
            _ = e.handle(.start, at: 0)
            var tt = 0.0
            while e.phase != .finished {
                tt += 1
                _ = e.handle(.next, at: tt)
                XCTAssertLessThan(tt, 100)
            }
            XCTAssertEqual(e.steps.count, try Fixtures.template(id).steps.count)
        }
    }
}
