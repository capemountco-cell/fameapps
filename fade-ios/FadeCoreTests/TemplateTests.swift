import XCTest
@testable import FadeCore

final class TemplateTests: XCTestCase {
    func testAllBundledTemplatesParseAndValidate() throws {
        let known = try Fixtures.catalog().ids
        for id in Fixtures.templateIDs {
            let t = try Fixtures.template(id)
            XCTAssertEqual(t.id, id)
            let errors = TemplateValidator.validate(t, knownCues: known)
            XCTAssertTrue(errors.isEmpty, "\(id): \(errors)")
            XCTAssertFalse(t.steps.isEmpty)
        }
    }

    func testTemplatesDirectoryHasExactlyTheFiveCuts() throws {
        let dir = Fixtures.resources.appendingPathComponent("Templates")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(Set(files.map { String($0.dropLast(5)) }), Set(Fixtures.templateIDs))
        XCTAssertEqual(try Fixtures.template("low_fade").name, "Low Fade")
        XCTAssertEqual(try Fixtures.template("neckline_cleanup").name, "Neckline Cleanup")
    }

    func testStepFieldsDecode() throws {
        let t = try Fixtures.template("buzz")
        let s = t.steps[0]
        XCTAssertEqual(s.zone, .top)
        XCTAssertEqual(s.guardSize, "3")
        XCTAssertEqual(s.direction, .frontToBack)
        XCTAssertEqual(s.passes, 4)
        XCTAssertEqual(s.done.minCoverage, 0.7, accuracy: 1e-9)
        XCTAssertEqual(t.guardRange, "#3")
    }

    func testUnknownZoneIsRejectedAtDecode() throws {
        var json = try JSONSerialization.jsonObject(with: Fixtures.data("Templates/buzz.json")) as! [String: Any]
        var steps = json["steps"] as! [[String: Any]]
        steps[0]["zone"] = "forehead"
        json["steps"] = steps
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try TemplateValidator.decode(data))
    }

    func testMissingFieldIsRejectedAtDecode() throws {
        var json = try JSONSerialization.jsonObject(with: Fixtures.data("Templates/buzz.json")) as! [String: Any]
        var steps = json["steps"] as! [[String: Any]]
        steps[1].removeValue(forKey: "passes")
        json["steps"] = steps
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try TemplateValidator.decode(data))
    }

    func testValidatorCatchesRuleViolations() throws {
        let known = try Fixtures.catalog().ids
        var t = try Fixtures.template("crew_cut")
        t.steps[1].id = t.steps[0].id
        t.steps[2].guardSize = "9"
        t.steps[3].cues = ["not_a_cue"]
        t.steps[4].done.minPasses = t.steps[4].passes + 1
        t.steps[5].done.minCoverage = 1.5
        t.steps[6].passes = 0
        t.schemaVersion = 2
        t.difficulty = "expert"
        let paths = Set(TemplateValidator.validate(t, knownCues: known).map(\.path))
        XCTAssertTrue(paths.contains("steps[1].id"))
        XCTAssertTrue(paths.contains("steps[2].guard"))
        XCTAssertTrue(paths.contains("steps[3].cues"))
        XCTAssertTrue(paths.contains("steps[4].done.min_passes"))
        XCTAssertTrue(paths.contains("steps[5].done.min_coverage"))
        XCTAssertTrue(paths.contains("steps[6].passes"))
        XCTAssertTrue(paths.contains("schema_version"))
        XCTAssertTrue(paths.contains("difficulty"))
    }

    func testEmptyStepsRejected() throws {
        var t = try Fixtures.template("buzz")
        t.steps = []
        XCTAssertTrue(TemplateValidator.validate(t, knownCues: []).contains { $0.path == "steps" })
    }

    func testJSONSchemaMatchesSwiftEnums() throws {
        let schema = try JSONSerialization.jsonObject(with: Fixtures.data("templates.schema.json")) as! [String: Any]
        let props = (((schema["properties"] as! [String: Any])["steps"] as! [String: Any])["items"] as! [String: Any])["properties"] as! [String: Any]
        let zones = (props["zone"] as! [String: Any])["enum"] as! [String]
        let guards = (props["guard"] as! [String: Any])["enum"] as! [String]
        let dirs = (props["direction"] as! [String: Any])["enum"] as! [String]
        XCTAssertEqual(Set(zones), Set(HeadZone.allCases.map(\.rawValue)))
        XCTAssertEqual(guards, GuardSize.allowed)
        XCTAssertEqual(Set(dirs), Set(StrokeDirection.allCases.map(\.rawValue)))
    }

    func testEveryGuardHasACue() throws {
        let known = try Fixtures.catalog().ids
        for g in GuardSize.allowed { XCTAssertTrue(known.contains(GuardSize.cueID(g)), g) }
        for z in HeadZone.allCases { XCTAssertTrue(known.contains("zone_\(z.rawValue)"), z.rawValue) }
        for c in ["slow_down", "ear_zone", "hold_still", "step_complete", "paused", "resumed", "session_complete"] {
            XCTAssertTrue(known.contains(c), c)
        }
    }
}
