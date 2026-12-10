import XCTest
@testable import FadeCore

final class CSVExportTests: XCTestCase {
    func makeSession(name: String, start: TimeInterval, notes: String = "") throws -> SessionRecord {
        let tpl = Fixtures.simpleTemplate()
        var s = SessionRecord(clientID: UUID(), clientName: name, hairType: "curly", template: tpl,
                              startedAt: Date(timeIntervalSince1970: start), trackingMode: "arkit",
                              deviceModel: "iPhone15,2", appVersion: "1.0 (1)")
        var e = CoachEngine(template: tpl)
        _ = e.handle(.start, at: 0)
        _ = e.handle(.next, at: 30)
        _ = e.handle(.finish, at: 50)
        s.absorb(e)
        s.endedAt = Date(timeIntervalSince1970: start + 50)
        s.status = .completed
        s.feedback = SessionFeedback(cutterRating: 4, clientRating: 5, notes: notes)
        return s
    }

    func parse(_ csv: String) -> [[String]] {
        // Minimal RFC 4180 parser for verification.
        var rows: [[String]] = [], row: [String] = [], field = ""
        var inQuotes = false
        var chars = Array(csv)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" { inQuotes = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\r\n" || c == "\r" || c == "\n" {
                row.append(field); rows.append(row); row = []; field = ""
            } else { field.append(c) }
            i += 1
        }
        chars.removeAll()
        return rows
    }

    func testHeaderAndRowShapesMatch() throws {
        let csv = CSVExporter.export([try makeSession(name: "Sam", start: 1_800_000_000)])
        let rows = parse(csv)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0], CSVExporter.header)
        XCTAssertEqual(rows[1].count, CSVExporter.header.count)
    }

    func testValuesAreExported() throws {
        let s = try makeSession(name: "Sam", start: 1_800_000_000)
        let rows = parse(CSVExporter.export([s]))
        let h = rows[0], r = rows[1]
        func col(_ n: String) -> String { r[h.firstIndex(of: n)!] }
        XCTAssertEqual(col("session_id"), s.id.uuidString.lowercased())
        XCTAssertEqual(col("started_at"), "2027-01-15T08:00:00Z")
        XCTAssertEqual(col("duration_s"), "50.0")
        XCTAssertEqual(col("status"), "completed")
        XCTAssertEqual(col("template_id"), "test")
        XCTAssertEqual(col("steps_total"), "3")
        XCTAssertEqual(col("step_durations"), "a:30.0;b:20.0;c:0.0")
        XCTAssertEqual(col("cutter_rating"), "4")
        XCTAssertEqual(col("client_rating"), "5")
        XCTAssertEqual(col("state_left_side"), "unverified")
        XCTAssertEqual(col("cov_back"), "0.00")
        XCTAssertEqual(col("tracking_mode"), "arkit")
        XCTAssertEqual(Int(col("cue_count")), s.cueCount)
    }

    func testEscapingOfCommasQuotesAndNewlines() throws {
        let notes = "Nice fade, \"tight\" line\nnext time #1"
        let s = try makeSession(name: "O'Neil, Jr.", start: 1_800_000_000, notes: notes)
        let csv = CSVExporter.export([s])
        XCTAssertTrue(csv.contains("\"O'Neil, Jr.\""))
        XCTAssertTrue(csv.contains("\"Nice fade, \"\"tight\"\" line\nnext time #1\""))
        let rows = parse(csv)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1][CSVExporter.header.firstIndex(of: "notes")!], notes)
        XCTAssertEqual(rows[1][CSVExporter.header.firstIndex(of: "client_name")!], "O'Neil, Jr.")
    }

    func testEscapeHelper() {
        XCTAssertEqual(CSVExporter.escape("plain"), "plain")
        XCTAssertEqual(CSVExporter.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(CSVExporter.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(CSVExporter.escape(""), "")
    }

    func testSessionsSortedByStartAndMissingFeedbackIsBlank() throws {
        var late = try makeSession(name: "Late", start: 1_800_100_000)
        late.feedback = nil
        let early = try makeSession(name: "Early", start: 1_800_000_000)
        let rows = parse(CSVExporter.export([late, early]))
        let nameCol = CSVExporter.header.firstIndex(of: "client_name")!
        XCTAssertEqual(rows[1][nameCol], "Early")
        XCTAssertEqual(rows[2][nameCol], "Late")
        XCTAssertEqual(rows[2][CSVExporter.header.firstIndex(of: "cutter_rating")!], "")
    }

    func testEmptyExportIsJustTheHeader() {
        let rows = parse(CSVExporter.export([]))
        XCTAssertEqual(rows.count, 1)
    }

    func testSessionRecordRoundTripsThroughJSON() throws {
        let s = try makeSession(name: "Sam", start: 1_800_000_000)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(SessionRecord.self, from: data), s)
    }
}
