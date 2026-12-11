import XCTest
@testable import FadeCore

final class CoverageTests: XCTestCase {
    func testZoneBinning() {
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 0, el: 80)), .top)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 10, el: 40)), .top, "front hairline counts as top")
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 180, el: 40)), .crown)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: -160, el: 35)), .crown)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 90, el: 35, r: 0.11)), .leftSide)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: -90, el: 35, r: 0.11)), .rightSide)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 180, el: 0)), .back)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 170, el: 10)), .back)
        XCTAssertEqual(HeadModel.zone(for: headPoint(az: 180, el: -35)), .neckline)
        XCTAssertEqual(HeadModel.zone(for: Vec3(0.085, 0.0, 0.0)), .leftEar)
        XCTAssertEqual(HeadModel.zone(for: Vec3(-0.085, 0.01, -0.01)), .rightEar)
        XCTAssertNil(HeadModel.zone(for: headPoint(az: 0, el: 0)), "the face is not a zone")
        XCTAssertNil(HeadModel.zone(for: headPoint(az: 90, el: 30, r: 0.30)), "too far from the head")
        XCTAssertNil(HeadModel.zone(for: Vec3(0, 0, 0.01)), "inside the head")
    }

    func testClientLeftIsPositiveX() {
        XCTAssertEqual(HeadModel.azimuth(Vec3(1, 0, 0)), 90, accuracy: 1e-9)
        XCTAssertEqual(HeadModel.elevation(Vec3(0, 1, 0)), 90, accuracy: 1e-9)
    }

    func testEveryZoneHasCells() {
        for z in HeadZone.allCases {
            XCTAssertGreaterThan(CoverageMap.cellCounts[z] ?? 0, 0, z.rawValue)
        }
    }

    func testZoneCentresBinToThemselves() {
        for z in HeadZone.allCases {
            let r = (z == .leftEar || z == .rightEar) ? 0.085 : 0.11
            XCTAssertEqual(HeadModel.zone(for: z.centerDirection * r), z, z.rawValue)
        }
    }

    func testVisibleZonesFollowHeadPose() {
        let front = CoverageMap.visibleZones(headInCamera: frontalHead)
        XCTAssertTrue(front.contains(.top))
        XCTAssertFalse(front.contains(.back))
        XCTAssertFalse(front.contains(.neckline))
        let back = CoverageMap.visibleZones(headInCamera: headTurned(toShow: 180))
        XCTAssertTrue(back.contains(.back))
        XCTAssertTrue(back.contains(.crown))
        XCTAssertTrue(back.contains(.neckline))
        XCTAssertFalse(back.contains(.leftEar))
        let left = CoverageMap.visibleZones(headInCamera: headTurned(toShow: 90))
        XCTAssertTrue(left.contains(.leftSide))
        XCTAssertTrue(left.contains(.leftEar))
        XCTAssertFalse(left.contains(.rightSide))
    }

    func testRecordingFillsFractionAndStartsZone() {
        var map = CoverageMap()
        XCTAssertEqual(map[.back].state, .notStarted)
        let z = map.record(sample: headPoint(az: 180, el: 0))
        XCTAssertEqual(z, .back)
        XCTAssertEqual(map[.back].state, .inProgress)
        XCTAssertGreaterThan(map[.back].fraction, 0)
        let before = map[.back].fraction
        map.record(sample: headPoint(az: 180, el: 0))
        XCTAssertEqual(map[.back].fraction, before, "same cell does not add coverage twice")
        map.record(sample: headPoint(az: 160, el: 10))
        XCTAssertGreaterThan(map[.back].fraction, before)
    }

    func testFullSweepReachesFullCoverage() {
        var map = CoverageMap()
        for az in stride(from: -179.0, through: 179, by: 2) {
            for el in stride(from: -54.0, through: 89, by: 2) {
                map.record(sample: headPoint(az: az, el: el, r: 0.09))
            }
        }
        for z in HeadZone.allCases where z != .leftEar && z != .rightEar {
            XCTAssertGreaterThan(map[z].fraction, 0.95, z.rawValue)
        }
    }

    func testOutOfViewZoneIsNeverDone() {
        var map = CoverageMap()
        // Only the front is ever visible.
        map.markVisible(CoverageMap.visibleZones(headInCamera: frontalHead), dt: 5)
        XCTAssertEqual(map.evaluate(zone: .back, minCoverage: 0, minPasses: 0), .notStarted)
        XCTAssertEqual(map.closeManually(.back, minCoverage: 0.5, minPasses: 1), .unverified)
        XCTAssertNotEqual(map[.back].state, .done)
    }

    func testVisibleButUntouchedZoneClosedManuallyIsUnverified() {
        var map = CoverageMap()
        map.markVisible([.top], dt: 2)
        XCTAssertEqual(map.closeManually(.top, minCoverage: 0.5, minPasses: 0), .unverified)
    }

    func testVerifiedZoneMeetingCriteriaIsDone() {
        var map = CoverageMap()
        for az in stride(from: 140.0, through: 220, by: 4) {
            for el in stride(from: -10.0, through: 20, by: 4) {
                map.record(sample: headPoint(az: az > 180 ? az - 360 : az, el: el))
            }
        }
        map.setPasses(3, for: .back)
        XCTAssertEqual(map.evaluate(zone: .back, minCoverage: 0.5, minPasses: 3), .done)
    }

    func testPartialZoneStaysInProgress() {
        var map = CoverageMap()
        map.record(sample: headPoint(az: 180, el: 0))
        XCTAssertEqual(map.closeManually(.back, minCoverage: 0.8, minPasses: 0), .inProgress)
    }
}
