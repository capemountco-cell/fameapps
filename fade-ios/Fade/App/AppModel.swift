import Foundation
import SwiftUI
import FadeCore

struct AppSettings: Codable, Equatable {
    /// Printed side length of a headband QR code (the black square), millimetres.
    var headbandMarkerMM: Double = 30
    /// Printed side length of the clipper tag QR code, millimetres.
    var clipperTagMM: Double = 25
    var thresholds = MotionThresholds()
    /// Use the cutter's hand as the clipper position when the tag is hidden.
    var handFallback = true
    var cueVolume: Double = 1.0
    var showDebugOverlay = false
    /// Off (default): the beginner experience. On: the full barber toolkit.
    var proMode = false
    /// Beginner mode: hands-free AI guide that listens and talks.
    var easyLiveGuide = true
    /// Beginner mode: the guide looks at a camera frame every few seconds.
    var easyWatchCamera = true
    /// Beginner mode: quick spoken warnings (hold still, ear, slow down).
    var easySpokenWarnings = true

    static let key = "fade.settings.v1"

    init() {}

    /// Tolerant decoding: settings saved by older builds keep their values and
    /// new fields get their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        headbandMarkerMM = try c.decodeIfPresent(Double.self, forKey: .headbandMarkerMM) ?? d.headbandMarkerMM
        clipperTagMM = try c.decodeIfPresent(Double.self, forKey: .clipperTagMM) ?? d.clipperTagMM
        thresholds = (try? c.decodeIfPresent(MotionThresholds.self, forKey: .thresholds)) ?? d.thresholds
        handFallback = try c.decodeIfPresent(Bool.self, forKey: .handFallback) ?? d.handFallback
        cueVolume = try c.decodeIfPresent(Double.self, forKey: .cueVolume) ?? d.cueVolume
        showDebugOverlay = try c.decodeIfPresent(Bool.self, forKey: .showDebugOverlay) ?? d.showDebugOverlay
        proMode = try c.decodeIfPresent(Bool.self, forKey: .proMode) ?? d.proMode
        easyLiveGuide = try c.decodeIfPresent(Bool.self, forKey: .easyLiveGuide) ?? d.easyLiveGuide
        easyWatchCamera = try c.decodeIfPresent(Bool.self, forKey: .easyWatchCamera) ?? d.easyWatchCamera
        easySpokenWarnings = try c.decodeIfPresent(Bool.self, forKey: .easySpokenWarnings) ?? d.easySpokenWarnings
    }

    static func load() -> AppSettings {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: d) else { return AppSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var clients: [ClientProfile] = []
    @Published var sessions: [SessionRecord] = []
    @Published var templates: [CutTemplate] = []
    @Published var templateErrors: [String] = []
    @Published var settings = AppSettings.load() { didSet { settings.save() } }
    @Published var pendingUploads = 0
    @Published var syncError: String?
    @Published var lastSync: Date?

    let catalog: CueCatalog
    let cueLibrary: CueLibrary
    /// Beginner-mode haircut guides (bundled easy_styles.json).
    let easyGuide: EasyGuide
    /// Likeness photos and personalised step videos (beginner mode).
    let videos = VideoStudio()
    private let api = SupabaseService.shared
    private let store = LocalStore.shared

    init() {
        let catalogData = Bundle.main.url(forResource: "cues", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        catalog = (catalogData.flatMap { try? CueCatalog.decode($0) }) ?? CueCatalog(version: 1, cues: [])
        cueLibrary = CueLibrary(catalog: catalog)
        let guideData = Bundle.main.url(forResource: "easy_styles", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        easyGuide = (guideData.flatMap { try? EasyGuide.decode($0) }) ?? EasyGuide(version: 1, styles: [])
        loadTemplates()
        clients = store.loadClients().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sessions = store.loadSessions()
    }

    // MARK: Templates

    private func loadTemplates() {
        let order = ["buzz", "crew_cut", "low_taper", "low_fade", "neckline_cleanup"]
        var out: [CutTemplate] = []
        var errs: [String] = []
        let urls = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: "Templates")
            ?? Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil)?.filter { order.contains($0.deletingPathExtension().lastPathComponent) }
            ?? []
        for url in urls {
            do {
                let t = try TemplateValidator.decode(Data(contentsOf: url))
                let problems = TemplateValidator.validate(t, knownCues: catalog.ids)
                if problems.isEmpty { out.append(t) } else { errs.append("\(t.id): \(problems.map(\.description).joined(separator: "; "))") }
            } catch {
                errs.append("\(url.lastPathComponent): \(error)")
            }
        }
        templates = out.sorted { (order.firstIndex(of: $0.id) ?? 99) < (order.firstIndex(of: $1.id) ?? 99) }
        templateErrors = errs
    }

    // MARK: Sync

    func sync() async {
        pendingUploads = await SyncEngine.shared.flush()
        syncError = await SyncEngine.shared.lastError
        if pendingUploads == 0 { lastSync = Date() }
    }

    /// Uploads anything pending, then merges server data into the local cache.
    func refreshFromServer() async {
        await sync()
        do {
            let remoteClients: [ClientProfile] = try await api.select("fade_clients", query: [
                URLQueryItem(name: "select", value: "id,name,hair_type,notes,created_at,updated_at"),
                URLQueryItem(name: "order", value: "name.asc"),
            ])
            var byID = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
            for c in remoteClients where (byID[c.id]?.updatedAt ?? .distantPast) <= c.updatedAt { byID[c.id] = c }
            clients = byID.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            store.saveClients(clients)

            let rows: [SessionRow] = try await api.select("fade_sessions", query: [
                URLQueryItem(name: "select", value: "*"),
                URLQueryItem(name: "order", value: "started_at.desc"),
                URLQueryItem(name: "limit", value: "1000"),
            ])
            let feedback: [FeedbackRow] = try await api.select("fade_feedback", query: [URLQueryItem(name: "select", value: "*")])
            let fb = Dictionary(feedback.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
            var local = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
            for r in rows where local[r.id] == nil {
                local[r.id] = Self.record(from: r, feedback: fb[r.id], templates: templates)
            }
            sessions = local.values.sorted { $0.startedAt > $1.startedAt }
            syncError = nil
            lastSync = Date()
        } catch {
            syncError = error.localizedDescription
        }
    }

    static func record(from r: SessionRow, feedback: FeedbackRow?, templates: [CutTemplate]) -> SessionRecord {
        let tpl = templates.first { $0.id == r.templateID }
            ?? CutTemplate(schemaVersion: 1, id: r.templateID, name: r.templateID, summary: "", difficulty: "beginner",
                           estimatedMinutes: 10, version: r.templateVersion, steps: [])
        var s = SessionRecord(id: r.id, clientID: r.clientID, clientName: r.clientName ?? "", hairType: r.hairType ?? "",
                              template: tpl, startedAt: r.startedAt, trackingMode: r.trackingMode ?? "",
                              deviceModel: r.deviceModel ?? "", appVersion: r.appVersion ?? "")
        s.templateVersion = r.templateVersion
        s.endedAt = r.endedAt
        s.status = SessionStatus(rawValue: r.status) ?? .completed
        s.steps = r.stepDurations
        s.coverage = r.coverage
        s.cueCount = r.cueCount
        s.motionAlertCount = r.motionAlertCount
        s.speedAlertCount = r.speedAlertCount
        s.earAlertCount = r.earAlertCount
        s.issueCount = r.issueCount
        if let f = feedback { s.feedback = SessionFeedback(cutterRating: f.cutterRating, clientRating: f.clientRating, notes: f.notes) }
        return s
    }

    // MARK: Clients

    func saveClient(_ c: ClientProfile) {
        var c = c
        c.updatedAt = Date()
        if let i = clients.firstIndex(where: { $0.id == c.id }) { clients[i] = c } else { clients.append(c) }
        clients.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        store.saveClients(clients)
        Task {
            await SyncEngine.shared.enqueue(.upsertClient(c.id))
            await sync()
        }
    }

    func deleteClient(_ c: ClientProfile) {
        clients.removeAll { $0.id == c.id }
        store.saveClients(clients)
        Task {
            await SyncEngine.shared.enqueue(.deleteClient(c.id))
            await sync()
        }
    }

    // MARK: Sessions

    /// Persists a session locally right away and queues it for upload.
    func saveSession(_ s: SessionRecord, upload: Bool = true) {
        store.saveSession(s)
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
        guard upload else { return }
        Task {
            await SyncEngine.shared.enqueue(.upsertSession(s.id))
            await sync()
        }
    }

    func exportCSV() throws -> URL {
        let csv = CSVExporter.export(sessions)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HHmm"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fade-sessions-\(f.string(from: Date())).csv")
        try csv.data(using: .utf8)!.write(to: url, options: .atomic)
        return url
    }
}
