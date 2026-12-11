import Foundation

/// Guard sizes the app understands. "0" means no guard (bare blade).
public enum GuardSize {
    public static let allowed: [String] = ["0", "0.5", "1", "1.5", "2", "3", "4", "5", "6", "7", "8", "trimmer"]

    public static func cueID(_ guardSize: String) -> String {
        "guard_" + guardSize.replacingOccurrences(of: ".", with: "_")
    }

    public static func title(_ guardSize: String) -> String {
        switch guardSize {
        case "0": return "No guard"
        case "trimmer": return "Trimmer"
        default: return "#\(guardSize)"
        }
    }
}

public struct DoneCriteria: Codable, Equatable, Sendable {
    public var minCoverage: Double
    public var minPasses: Int

    enum CodingKeys: String, CodingKey {
        case minCoverage = "min_coverage"
        case minPasses = "min_passes"
    }

    public init(minCoverage: Double, minPasses: Int) {
        self.minCoverage = minCoverage
        self.minPasses = minPasses
    }
}

public struct TemplateStep: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var zone: HeadZone
    public var guardSize: String
    public var direction: StrokeDirection
    public var passes: Int
    public var cues: [String]
    public var tip: String
    public var done: DoneCriteria

    enum CodingKeys: String, CodingKey {
        case id, title, zone
        case guardSize = "guard"
        case direction, passes, cues, tip, done
    }
}

public struct CutTemplate: Codable, Equatable, Identifiable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var summary: String
    public var difficulty: String
    public var estimatedMinutes: Int
    public var version: Int
    public var steps: [TemplateStep]

    public init(schemaVersion: Int, id: String, name: String, summary: String, difficulty: String,
                estimatedMinutes: Int, version: Int, steps: [TemplateStep]) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.summary = summary
        self.difficulty = difficulty
        self.estimatedMinutes = estimatedMinutes
        self.version = version
        self.steps = steps
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id, name, summary, difficulty
        case estimatedMinutes = "estimated_minutes"
        case version, steps
    }

    public var guardRange: String {
        let nums = steps.compactMap { Double($0.guardSize) }
        guard let lo = nums.min(), let hi = nums.max() else { return "Trimmer" }
        func f(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        return lo == hi ? "#\(f(lo))" : "#\(f(lo))–#\(f(hi))"
    }
}

public struct TemplateValidationError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var message: String
    public var description: String { "\(path): \(message)" }
}

/// Validates templates against the rules in templates.schema.json. The JSON
/// Schema file documents the format; this validator enforces it at load time
/// and in unit tests (including rules a JSON Schema cannot express, such as
/// unique step ids and cue ids that exist in the cue catalog).
public enum TemplateValidator {
    public static let schemaVersion = 1
    public static let difficulties: Set<String> = ["beginner", "intermediate", "advanced"]

    public static func decode(_ data: Data) throws -> CutTemplate {
        try JSONDecoder().decode(CutTemplate.self, from: data)
    }

    public static func validate(_ t: CutTemplate, knownCues: Set<String>) -> [TemplateValidationError] {
        var errs: [TemplateValidationError] = []
        func err(_ p: String, _ m: String) { errs.append(TemplateValidationError(path: p, message: m)) }
        let idPattern = try! NSRegularExpression(pattern: "^[a-z0-9_]{1,40}$")
        func isID(_ s: String) -> Bool {
            idPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }

        if t.schemaVersion != schemaVersion { err("schema_version", "must be \(schemaVersion)") }
        if !isID(t.id) { err("id", "must match ^[a-z0-9_]{1,40}$") }
        if t.name.trimmingCharacters(in: .whitespaces).isEmpty { err("name", "must not be empty") }
        if t.summary.isEmpty { err("summary", "must not be empty") }
        if !difficulties.contains(t.difficulty) { err("difficulty", "must be one of \(difficulties.sorted())") }
        if !(5...180).contains(t.estimatedMinutes) { err("estimated_minutes", "must be 5...180") }
        if t.version < 1 { err("version", "must be >= 1") }
        if t.steps.isEmpty { err("steps", "must have at least one step") }
        if t.steps.count > 40 { err("steps", "must have at most 40 steps") }

        var seen = Set<String>()
        for (i, s) in t.steps.enumerated() {
            let p = "steps[\(i)]"
            if !isID(s.id) { err("\(p).id", "must match ^[a-z0-9_]{1,40}$") }
            if !seen.insert(s.id).inserted { err("\(p).id", "duplicate step id \(s.id)") }
            if s.title.isEmpty { err("\(p).title", "must not be empty") }
            if !GuardSize.allowed.contains(s.guardSize) { err("\(p).guard", "unknown guard \(s.guardSize)") }
            if !(1...20).contains(s.passes) { err("\(p).passes", "must be 1...20") }
            if s.cues.isEmpty { err("\(p).cues", "must list at least one cue") }
            for c in s.cues where !knownCues.contains(c) { err("\(p).cues", "unknown cue id \(c)") }
            if !(0...1).contains(s.done.minCoverage) { err("\(p).done.min_coverage", "must be 0...1") }
            if s.done.minPasses < 0 || s.done.minPasses > s.passes {
                err("\(p).done.min_passes", "must be 0...passes")
            }
        }
        return errs
    }
}
