import Foundation

/// Beginner ("barbering for dummies") haircut guides. Plain-language steps
/// for someone cutting a kid's, friend's or family member's hair with
/// clippers at home. Each step also carries the action used to generate the
/// personalised first-person video for that step.
public struct EasyGuide: Codable, Equatable, Sendable {
    public var version: Int
    public var styles: [EasyStyle]

    public init(version: Int, styles: [EasyStyle]) {
        self.version = version
        self.styles = styles
    }

    public static func decode(_ data: Data) throws -> EasyGuide {
        try JSONDecoder().decode(EasyGuide.self, from: data)
    }

    public func style(_ id: String) -> EasyStyle? { styles.first { $0.id == id } }
}

public struct EasyStyle: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var tagline: String
    public var difficulty: String
    public var minutes: Int
    public var symbol: String
    public var guards: [String]
    public var tools: [String]
    public var steps: [EasyStep]

    public init(id: String, name: String, tagline: String, difficulty: String, minutes: Int,
                symbol: String, guards: [String], tools: [String], steps: [EasyStep]) {
        self.id = id; self.name = name; self.tagline = tagline; self.difficulty = difficulty
        self.minutes = minutes; self.symbol = symbol; self.guards = guards; self.tools = tools; self.steps = steps
    }
}

public struct EasyStep: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    /// One or two sentences shown big on screen and spoken by the guide.
    public var say: String
    public var tips: [String]
    /// Guard that should be on the clippers, if any ("4", "trimmer"...).
    public var guardSize: String?
    /// What the live guide should keep an eye on during this step.
    public var watchFor: String
    /// What happens in the generated first-person video.
    public var video: String

    enum CodingKeys: String, CodingKey {
        case id, title, say, tips, video
        case guardSize = "guard"
        case watchFor = "watch_for"
    }

    public init(id: String, title: String, say: String, tips: [String], guardSize: String?, watchFor: String, video: String) {
        self.id = id; self.title = title; self.say = say; self.tips = tips
        self.guardSize = guardSize; self.watchFor = watchFor; self.video = video
    }

    public var guardTitle: String? {
        guard let g = guardSize else { return nil }
        switch g {
        case "trimmer": return "Trimmer"
        case "0": return "No guard"
        default: return "Guard #\(g)"
        }
    }
}

public enum EasyGuideValidator {
    public static let idPattern = try! NSRegularExpression(pattern: "^[a-z0-9_]{1,60}$")
    public static let maxSteps = 10
    public static let maxVideoAction = 400

    static func validID(_ s: String) -> Bool {
        idPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Human-readable problems; empty when the guide is usable.
    public static func validate(_ g: EasyGuide) -> [String] {
        var out: [String] = []
        if g.styles.isEmpty { out.append("no styles") }
        var styleIDs = Set<String>()
        for s in g.styles {
            if !validID(s.id) { out.append("\(s.id): bad id") }
            if !styleIDs.insert(s.id).inserted { out.append("\(s.id): duplicate style id") }
            if s.name.isEmpty || s.tagline.isEmpty { out.append("\(s.id): missing name or tagline") }
            if s.steps.isEmpty || s.steps.count > maxSteps { out.append("\(s.id): needs 1-\(maxSteps) steps") }
            if s.minutes <= 0 { out.append("\(s.id): minutes must be positive") }
            for gs in s.guards where !GuardSize.allowed.contains(gs) { out.append("\(s.id): unknown guard \(gs)") }
            var stepIDs = Set<String>()
            for st in s.steps {
                let tag = "\(s.id)/\(st.id)"
                if !validID(st.id) { out.append("\(tag): bad id") }
                if !stepIDs.insert(st.id).inserted { out.append("\(tag): duplicate step id") }
                if st.title.isEmpty || st.say.isEmpty { out.append("\(tag): missing title or say") }
                if st.say.count > 220 { out.append("\(tag): say is too long for a beginner (\(st.say.count) chars)") }
                if st.video.count < 4 || st.video.count > maxVideoAction { out.append("\(tag): video action must be 4-\(maxVideoAction) chars") }
                if let gs = st.guardSize {
                    if !GuardSize.allowed.contains(gs) { out.append("\(tag): unknown guard \(gs)") }
                    if !s.guards.contains(gs) { out.append("\(tag): guard \(gs) not listed in the style's guards") }
                }
            }
        }
        return out
    }
}
