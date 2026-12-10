import Foundation
import FadeCore

struct ClientProfile: Codable, Equatable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var hairType: String
    var notes: String
    var createdAt: Date
    var updatedAt: Date

    static let hairTypes = ["Straight", "Wavy", "Curly", "Coily", "Thick", "Fine"]

    enum CodingKeys: String, CodingKey {
        case id, name, notes
        case hairType = "hair_type"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - Remote row shapes (Supabase tables)

struct SessionRow: Codable {
    var id: UUID
    var clientID: UUID?
    var clientName: String?
    var hairType: String?
    var templateID: String
    var templateVersion: Int
    var startedAt: Date
    var endedAt: Date?
    var status: String
    var stepDurations: [StepRecord]
    var coverage: [String: ZoneCoverage]
    var cueCount: Int
    var motionAlertCount: Int
    var speedAlertCount: Int
    var earAlertCount: Int
    var issueCount: Int
    var trackingMode: String?
    var deviceModel: String?
    var appVersion: String?

    enum CodingKeys: String, CodingKey {
        case id, status, coverage
        case clientID = "client_id"
        case clientName = "client_name"
        case hairType = "hair_type"
        case templateID = "template_id"
        case templateVersion = "template_version"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case stepDurations = "step_durations"
        case cueCount = "cue_count"
        case motionAlertCount = "motion_alert_count"
        case speedAlertCount = "speed_alert_count"
        case earAlertCount = "ear_alert_count"
        case issueCount = "issue_count"
        case trackingMode = "tracking_mode"
        case deviceModel = "device_model"
        case appVersion = "app_version"
    }

    init(_ s: SessionRecord) {
        id = s.id; clientID = s.clientID; clientName = s.clientName; hairType = s.hairType
        templateID = s.templateID; templateVersion = s.templateVersion
        startedAt = s.startedAt; endedAt = s.endedAt; status = s.status.rawValue
        stepDurations = s.steps; coverage = s.coverage
        cueCount = s.cueCount; motionAlertCount = s.motionAlertCount
        speedAlertCount = s.speedAlertCount; earAlertCount = s.earAlertCount; issueCount = s.issueCount
        trackingMode = s.trackingMode; deviceModel = s.deviceModel; appVersion = s.appVersion
    }
}

struct EventRow: Codable {
    var id: UUID
    var sessionID: UUID
    var at: Date
    var tMs: Int
    var kind: String
    var name: String
    var stepIndex: Int?
    var zone: String?
    var payload: [String: String]

    enum CodingKeys: String, CodingKey {
        case id, at, kind, name, zone, payload
        case sessionID = "session_id"
        case tMs = "t_ms"
        case stepIndex = "step_index"
    }
}

struct FeedbackRow: Codable {
    var sessionID: UUID
    var cutterRating: Int?
    var clientRating: Int?
    var notes: String

    enum CodingKeys: String, CodingKey {
        case notes
        case sessionID = "session_id"
        case cutterRating = "cutter_rating"
        case clientRating = "client_rating"
    }
}

struct ProfileRow: Codable {
    var id: String
    var displayName: String?
    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
    }
}

// MARK: - Local persistence

/// On-device JSON store. Everything is written here first so a session is
/// never lost to a dropped connection at the shop.
final class LocalStore: @unchecked Sendable {
    static let shared = LocalStore()
    private let root: URL
    private let queue = DispatchQueue(label: "fade.store")
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Fade", isDirectory: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    }

    private func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    private func write<T: Encodable>(_ value: T, to name: String) {
        queue.sync {
            guard let data = try? encoder.encode(value) else { return }
            try? data.write(to: url(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        queue.sync {
            guard let data = try? Data(contentsOf: url(name)) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }
    }

    // Clients
    func loadClients() -> [ClientProfile] { read([ClientProfile].self, from: "clients.json") ?? [] }
    func saveClients(_ c: [ClientProfile]) { write(c, to: "clients.json") }

    // Sessions
    func saveSession(_ s: SessionRecord) { write(s, to: "sessions/\(s.id.uuidString).json") }
    func loadSession(_ id: UUID) -> SessionRecord? { read(SessionRecord.self, from: "sessions/\(id.uuidString).json") }
    func loadSessions() -> [SessionRecord] {
        let dir = url("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { f in
            queue.sync { (try? Data(contentsOf: f)).flatMap { try? decoder.decode(SessionRecord.self, from: $0) } }
        }.sorted { $0.startedAt > $1.startedAt }
    }

    // Outbox
    func loadOutbox() -> [SyncOp] { read([SyncOp].self, from: "outbox.json") ?? [] }
    func saveOutbox(_ ops: [SyncOp]) { write(ops, to: "outbox.json") }

    // Cue manifest cache
    var cueDirectory: URL {
        let d = root.appendingPathComponent("cues", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func wipe() {
        queue.sync {
            try? FileManager.default.removeItem(at: url("clients.json"))
            try? FileManager.default.removeItem(at: url("outbox.json"))
            try? FileManager.default.removeItem(at: url("sessions"))
            try? FileManager.default.createDirectory(at: url("sessions"), withIntermediateDirectories: true)
        }
    }
}

enum SyncOp: Codable, Equatable {
    case upsertClient(UUID)
    case deleteClient(UUID)
    case upsertSession(UUID)
    case upsertProfile(String)

    var key: String {
        switch self {
        case .upsertClient(let id): return "c:\(id)"
        case .deleteClient(let id): return "d:\(id)"
        case .upsertSession(let id): return "s:\(id)"
        case .upsertProfile(let id): return "p:\(id)"
        }
    }
}

/// Uploads queued changes to Supabase. Safe to call repeatedly; every write
/// is an idempotent upsert keyed by a device-generated id.
actor SyncEngine {
    static let shared = SyncEngine()
    private let api = SupabaseService.shared
    private let store = LocalStore.shared
    private var ops: [SyncOp] = LocalStore.shared.loadOutbox()
    private var flushing = false
    private(set) var lastError: String?

    var pendingCount: Int { ops.count }

    func enqueue(_ op: SyncOp) {
        ops.removeAll { $0.key == op.key }
        if case .deleteClient(let id) = op { ops.removeAll { $0 == .upsertClient(id) } }
        ops.append(op)
        store.saveOutbox(ops)
    }

    /// Returns the number of operations still pending.
    @discardableResult
    func flush() async -> Int {
        guard !flushing, api.session != nil else { return ops.count }
        flushing = true
        defer { flushing = false }
        while let op = ops.first {
            do {
                try await perform(op)
                ops.removeFirst()
                store.saveOutbox(ops)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                break
            }
        }
        return ops.count
    }

    private func perform(_ op: SyncOp) async throws {
        switch op {
        case .upsertProfile(let id):
            try await api.upsert("fade_profiles", [ProfileRow(id: id, displayName: nil)], onConflict: "id", ignoreDuplicates: true)
        case .upsertClient(let id):
            guard let c = store.loadClients().first(where: { $0.id == id }) else { return }
            try await api.upsert("fade_clients", [c], onConflict: "id")
        case .deleteClient(let id):
            try await api.delete("fade_clients", query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString)")])
        case .upsertSession(let id):
            guard let s = store.loadSession(id) else { return }
            if let cid = s.clientID, store.loadClients().contains(where: { $0.id == cid }) {
                // Make sure the client row exists first (FK).
                if let c = store.loadClients().first(where: { $0.id == cid }) {
                    try await api.upsert("fade_clients", [c], onConflict: "id")
                }
            }
            var row = SessionRow(s)
            if let cid = row.clientID, !store.loadClients().contains(where: { $0.id == cid }) { row.clientID = nil }
            try await api.upsert("fade_sessions", [row], onConflict: "id")
            let events = s.events.map { e in
                EventRow(id: e.id, sessionID: s.id, at: s.startedAt.addingTimeInterval(Double(e.tMs) / 1000),
                         tMs: e.tMs, kind: e.kind, name: e.name, stepIndex: e.stepIndex, zone: e.zone, payload: e.payload)
            }
            for chunk in stride(from: 0, to: events.count, by: 500) {
                try await api.upsert("fade_session_events", Array(events[chunk..<min(chunk + 500, events.count)]),
                                     onConflict: "id", ignoreDuplicates: true)
            }
            if let f = s.feedback {
                try await api.upsert("fade_feedback", [FeedbackRow(sessionID: s.id, cutterRating: f.cutterRating,
                                                                   clientRating: f.clientRating, notes: f.notes)],
                                     onConflict: "session_id")
            }
        }
    }

    func clear() {
        ops = []
        store.saveOutbox(ops)
    }
}
