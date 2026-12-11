import Foundation

public struct SessionFeedback: Codable, Equatable, Sendable {
    public var cutterRating: Int?
    public var clientRating: Int?
    public var notes: String

    public init(cutterRating: Int? = nil, clientRating: Int? = nil, notes: String = "") {
        self.cutterRating = cutterRating
        self.clientRating = clientRating
        self.notes = notes
    }
}

public enum SessionStatus: String, Codable, Sendable {
    case inProgress = "in_progress", completed, abandoned
}

/// Everything captured about one haircut. Persisted on the device first, then
/// uploaded to Supabase. Contains no images, video or landmarks.
public struct SessionRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var clientID: UUID?
    public var clientName: String
    public var hairType: String
    public var templateID: String
    public var templateName: String
    public var templateVersion: Int
    public var startedAt: Date
    public var endedAt: Date?
    public var status: SessionStatus
    public var steps: [StepRecord]
    public var coverage: [String: ZoneCoverage]
    public var cueCount: Int
    public var motionAlertCount: Int
    public var speedAlertCount: Int
    public var earAlertCount: Int
    public var issueCount: Int
    public var trackingMode: String
    public var deviceModel: String
    public var appVersion: String
    public var events: [SessionEvent]
    public var feedback: SessionFeedback?

    public init(id: UUID = UUID(), clientID: UUID?, clientName: String, hairType: String,
                template: CutTemplate, startedAt: Date, trackingMode: String,
                deviceModel: String, appVersion: String) {
        self.id = id
        self.clientID = clientID
        self.clientName = clientName
        self.hairType = hairType
        self.templateID = template.id
        self.templateName = template.name
        self.templateVersion = template.version
        self.startedAt = startedAt
        self.endedAt = nil
        self.status = .inProgress
        self.steps = []
        self.coverage = [:]
        self.cueCount = 0
        self.motionAlertCount = 0
        self.speedAlertCount = 0
        self.earAlertCount = 0
        self.issueCount = 0
        self.trackingMode = trackingMode
        self.deviceModel = deviceModel
        self.appVersion = appVersion
        self.events = []
        self.feedback = nil
    }

    public var durationSeconds: Double {
        (endedAt ?? startedAt).timeIntervalSince(startedAt)
    }

    /// Copies the engine's counters, steps and coverage into the record.
    public mutating func absorb(_ engine: CoachEngine) {
        steps = engine.steps
        coverage = Dictionary(uniqueKeysWithValues: engine.coverage.zones.map { ($0.key.rawValue, $0.value) })
        cueCount = engine.cueCount
        motionAlertCount = engine.motionAlertCount
        speedAlertCount = engine.speedAlertCount
        earAlertCount = engine.earAlertCount
        issueCount = engine.issueCount
    }
}

/// CSV export of all sessions (RFC 4180 quoting), one row per session.
public enum CSVExporter {
    public static let zoneColumns = HeadZone.allCases

    public static var header: [String] {
        var h = ["session_id", "started_at", "ended_at", "duration_s", "status", "client_name", "hair_type",
                 "template_id", "template_version", "steps_total", "steps_done", "steps_unverified", "steps_partial",
                 "step_durations"]
        for z in zoneColumns { h += ["cov_\(z.rawValue)", "state_\(z.rawValue)"] }
        h += ["cue_count", "motion_alerts", "speed_alerts", "ear_alerts", "issues",
              "cutter_rating", "client_rating", "notes", "tracking_mode", "device", "app_version"]
        return h
    }

    public static func escape(_ field: String) -> String {
        let needsQuotes = field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r")
        let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuotes ? "\"\(escaped)\"" : escaped
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    static func fmt(_ v: Double, _ digits: Int = 2) -> String {
        String(format: "%.\(digits)f", v)
    }

    public static func row(_ s: SessionRecord) -> [String] {
        let durations = s.steps.map { "\($0.stepID):\(fmt($0.seconds, 1))" }.joined(separator: ";")
        let ended: String = s.endedAt.map { iso.string(from: $0) } ?? ""
        let doneCount: Int = s.steps.filter { $0.outcome == .done }.count
        let unverifiedCount: Int = s.steps.filter { $0.outcome == .unverified }.count
        let partialCount: Int = s.steps.filter { $0.outcome == .partial }.count
        var r: [String] = []
        r.append(s.id.uuidString.lowercased())
        r.append(iso.string(from: s.startedAt))
        r.append(ended)
        r.append(fmt(s.durationSeconds, 1))
        r.append(s.status.rawValue)
        r.append(s.clientName)
        r.append(s.hairType)
        r.append(s.templateID)
        r.append(String(s.templateVersion))
        r.append(String(s.steps.count))
        r.append(String(doneCount))
        r.append(String(unverifiedCount))
        r.append(String(partialCount))
        r.append(durations)
        for z in zoneColumns {
            let c: ZoneCoverage? = s.coverage[z.rawValue]
            r.append(fmt(c?.fraction ?? 0))
            r.append(c?.state.rawValue ?? ZoneState.notStarted.rawValue)
        }
        let cutter: String = s.feedback?.cutterRating.map { String($0) } ?? ""
        let client: String = s.feedback?.clientRating.map { String($0) } ?? ""
        r.append(String(s.cueCount))
        r.append(String(s.motionAlertCount))
        r.append(String(s.speedAlertCount))
        r.append(String(s.earAlertCount))
        r.append(String(s.issueCount))
        r.append(cutter)
        r.append(client)
        r.append(s.feedback?.notes ?? "")
        r.append(s.trackingMode)
        r.append(s.deviceModel)
        r.append(s.appVersion)
        return r
    }

    public static func export(_ sessions: [SessionRecord]) -> String {
        var lines = [header.map(escape).joined(separator: ",")]
        for s in sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            lines.append(row(s).map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
