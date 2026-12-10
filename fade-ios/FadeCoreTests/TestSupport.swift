import Foundation
import XCTest
@testable import FadeCore

enum Fixtures {
    /// Repository path of fade-ios/Fade/Resources, found relative to this file.
    static var resources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fade/Resources")
    }

    static func data(_ relative: String) throws -> Data {
        try Data(contentsOf: resources.appendingPathComponent(relative))
    }

    static func catalog() throws -> CueCatalog {
        try CueCatalog.decode(data("cues.json"))
    }

    static let templateIDs = ["buzz", "crew_cut", "low_taper", "low_fade", "neckline_cleanup"]

    static func template(_ id: String) throws -> CutTemplate {
        try TemplateValidator.decode(data("Templates/\(id).json"))
    }

    /// A small template for state-machine tests.
    static func simpleTemplate() -> CutTemplate {
        func step(_ id: String, _ zone: HeadZone, _ g: String, passes: Int = 2, cov: Double = 0.2) -> TemplateStep {
            TemplateStep(id: id, title: id, zone: zone, guardSize: g, direction: .up, passes: passes,
                         cues: ["zone_\(zone.rawValue)", GuardSize.cueID(g)], tip: "",
                         done: DoneCriteria(minCoverage: cov, minPasses: passes))
        }
        return CutTemplate(schemaVersion: 1, id: "test", name: "Test", summary: "s", difficulty: "beginner",
                           estimatedMinutes: 10, version: 1,
                           steps: [step("a", .leftSide, "2"), step("b", .rightSide, "3"), step("c", .neckline, "trimmer")])
    }
}

/// Point on a sphere around the head centre.
func headPoint(az: Double, el: Double, r: Double = 0.10) -> Vec3 {
    let a = az * .pi / 180, e = el * .pi / 180
    return Vec3(sin(a) * cos(e), sin(e), cos(a) * cos(e)) * r
}

/// Head facing the camera 60 cm away (head +z points at the camera).
let frontalHead = Pose(rotation: Mat3(columns: Vec3(1, 0, 0), Vec3(0, -1, 0), Vec3(0, 0, -1)),
                       translation: Vec3(0, 0, 0.6))

/// Same head turned so that its given azimuth faces the camera.
func headTurned(toShow az: Double) -> Pose {
    let r = frontalHead.rotation * Mat3.rotationY(-az * .pi / 180)
    return Pose(rotation: r, translation: frontalHead.translation)
}

func cues(_ effects: [CoachEffect]) -> [String] {
    effects.compactMap { if case let .cue(id, _, _) = $0 { return id } else { return nil } }
}

func logs(_ effects: [CoachEffect]) -> [SessionEvent] {
    effects.compactMap { if case let .log(e) = $0 { return e } else { return nil } }
}

func assertClose(_ a: Double, _ b: Double, _ tol: Double, _ msg: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), tol, "\(a) vs \(b) \(msg)", file: file, line: line)
}
