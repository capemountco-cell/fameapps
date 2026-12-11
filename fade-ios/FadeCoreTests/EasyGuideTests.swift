import XCTest
@testable import FadeCore

final class EasyGuideTests: XCTestCase {
    func testBundledEasyGuideParsesAndValidates() throws {
        let g = try EasyGuide.decode(Fixtures.data("easy_styles.json"))
        XCTAssertEqual(EasyGuideValidator.validate(g), [])
        XCTAssertEqual(g.styles.map(\.id), ["even_buzz", "short_sides", "tidy_up"])
        XCTAssertEqual(g.style("even_buzz")?.steps.first?.guardSize, nil)
        XCTAssertEqual(g.style("even_buzz")?.steps[1].guardTitle, "Guard #4")
    }

    func testEveryCuttingStepHasAGuard() throws {
        // Beginners never cut without a guard in these guides.
        let g = try EasyGuide.decode(Fixtures.data("easy_styles.json"))
        for s in g.styles {
            for st in s.steps where st.watchFor.localizedCaseInsensitiveContains("stroke") {
                XCTAssertNotNil(st.guardSize, "\(s.id)/\(st.id)")
                XCTAssertNotEqual(st.guardSize, "0", "\(s.id)/\(st.id)")
            }
        }
    }

    func testValidatorCatchesProblems() {
        let bad = EasyStep(id: "Bad ID", title: "", say: "x", tips: [], guardSize: "9", watchFor: "", video: "no")
        let style = EasyStyle(id: "s", name: "S", tagline: "t", difficulty: "Easy", minutes: 5, symbol: "star",
                              guards: ["2"], tools: [], steps: [bad, bad])
        let problems = EasyGuideValidator.validate(EasyGuide(version: 1, styles: [style]))
        XCTAssertTrue(problems.contains { $0.contains("bad id") })
        XCTAssertTrue(problems.contains { $0.contains("duplicate step id") })
        XCTAssertTrue(problems.contains { $0.contains("unknown guard 9") })
        XCTAssertTrue(problems.contains { $0.contains("video action") })
        XCTAssertTrue(problems.contains { $0.contains("missing title") })
    }
}
