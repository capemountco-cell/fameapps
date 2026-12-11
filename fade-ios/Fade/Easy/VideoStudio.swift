import FadeCore
import Foundation
import UIKit

/// The likeness photos the beginner flow asks for. 3 required + 2 optional
/// = the "3-5 pictures": the head of the person being cut, and the cutter's
/// clippers in their hand.
enum PhotoSlot: String, CaseIterable, Identifiable, Codable {
    case top, back, left, right, clippers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: return "Top of head"
        case .back: return "Back of head"
        case .left: return "Left side"
        case .right: return "Right side"
        case .clippers: return "Clippers in your hand"
        }
    }

    var instruction: String {
        switch self {
        case .top: return "Stand behind them and hold the phone above their head, looking down. This is how you'll see it while cutting."
        case .back: return "From behind, at head height. Get the whole back of the head in."
        case .left: return "From their left side, ear in the middle."
        case .right: return "From their right side, ear in the middle."
        case .clippers: return "Hold your clippers the way you'll cut, and take the photo looking down at your hand."
        }
    }

    var symbol: String {
        switch self {
        case .top: return "arrow.down.circle"
        case .back: return "person.fill.turn.down"
        case .left: return "arrow.left.circle"
        case .right: return "arrow.right.circle"
        case .clippers: return "hand.raised.fill"
        }
    }

    var required: Bool { self == .top || self == .back || self == .clippers }
}

/// Local, per-person metadata for beginner mode (photos live next to it).
struct KitMeta: Codable, Equatable {
    var subject: String = "child"            // "child" | "adult"
    var consentAt: Date?
    var uploaded: [String: Date] = [:]        // slot -> upload time
    var photoTaken: [String: Date] = [:]      // slot -> capture time
    var videoVersions: [String: String] = [:] // "style/step" -> server job id of the local file
    var requested: [String: Date] = [:]       // style -> when videos were requested
}

enum StepVideo: Equatable {
    case idle
    case rendering
    case ready(URL)
    case failed(String)

    var isRendering: Bool { if case .rendering = self { return true }; return false }
    var url: URL? { if case .ready(let u) = self { return u }; return nil }
}

/// Photos -> Seedance (via the fade-video Edge Function) -> local mp4 files.
/// Everything is cached on the device so lessons replay offline.
@MainActor
final class VideoStudio: ObservableObject {
    /// Bumped whenever photos or metadata change (views observe it).
    @Published private(set) var revision = 0
    private var metas: [UUID: KitMeta] = [:]
    @Published private(set) var videos: [String: StepVideo] = [:]   // "person/style/step"
    @Published private(set) var busy: Set<String> = []               // "person/style"
    @Published var lastError: String?

    private let api = SupabaseService.shared
    private let root: URL
    private var pollTasks: [String: Task<Void, Never>] = [:]

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Fade/kits", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        var r = root
        try? r.setResourceValues(noBackup)
    }

    // MARK: Paths

    private func dir(_ person: UUID) -> URL {
        let d = root.appendingPathComponent(person.uuidString.lowercased(), isDirectory: true)
        try? FileManager.default.createDirectory(at: d.appendingPathComponent("videos"), withIntermediateDirectories: true)
        return d
    }
    private func photoURL(_ person: UUID, _ slot: PhotoSlot) -> URL { dir(person).appendingPathComponent("photo-\(slot.rawValue).jpg") }
    private func videoURL(_ person: UUID, _ style: String, _ step: String) -> URL {
        dir(person).appendingPathComponent("videos/\(style)-\(step).mp4")
    }
    private func metaURL(_ person: UUID) -> URL { dir(person).appendingPathComponent("kit.json") }
    static func key(_ person: UUID, _ style: String, _ step: String) -> String { "\(person.uuidString)/\(style)/\(step)" }
    static func key(_ person: UUID, _ style: String) -> String { "\(person.uuidString)/\(style)" }

    // MARK: Meta

    func meta(_ person: UUID) -> KitMeta {
        if let m = metas[person] { return m }
        let m = (try? Data(contentsOf: metaURL(person))).flatMap { try? JSONDecoder().decode(KitMeta.self, from: $0) } ?? KitMeta()
        metas[person] = m
        return m
    }

    private func update(_ person: UUID, _ change: (inout KitMeta) -> Void) {
        var m = meta(person)
        change(&m)
        metas[person] = m
        revision += 1
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: metaURL(person), options: .atomic) }
    }

    func setSubject(_ person: UUID, adult: Bool) { update(person) { $0.subject = adult ? "adult" : "child" } }
    func setConsent(_ person: UUID, _ on: Bool) { update(person) { $0.consentAt = on ? Date() : nil } }

    // MARK: Photos

    func photo(_ person: UUID, _ slot: PhotoSlot) -> UIImage? {
        guard meta(person).photoTaken[slot.rawValue] != nil else { return nil }
        return UIImage(contentsOfFile: photoURL(person, slot).path)
    }

    func hasPhoto(_ person: UUID, _ slot: PhotoSlot) -> Bool { meta(person).photoTaken[slot.rawValue] != nil }

    func photosReady(_ person: UUID) -> Bool {
        PhotoSlot.allCases.filter(\.required).allSatisfy { hasPhoto(person, $0) }
    }

    func savePhoto(_ person: UUID, _ slot: PhotoSlot, _ image: UIImage) {
        guard let jpeg = Self.jpeg(image, maxSide: 1280) else { return }
        try? jpeg.write(to: photoURL(person, slot), options: [.atomic, .completeFileProtection])
        update(person) {
            $0.photoTaken[slot.rawValue] = Date()
            $0.uploaded[slot.rawValue] = nil
        }
    }

    func removePhoto(_ person: UUID, _ slot: PhotoSlot) {
        try? FileManager.default.removeItem(at: photoURL(person, slot))
        update(person) { $0.photoTaken[slot.rawValue] = nil; $0.uploaded[slot.rawValue] = nil }
    }

    static func jpeg(_ image: UIImage, maxSide: CGFloat) -> Data? {
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return img.jpegData(compressionQuality: 0.8)
    }

    /// Uploads photos taken since the last upload.
    func uploadPhotos(_ person: UUID) async throws {
        let m = meta(person)
        for slot in PhotoSlot.allCases {
            guard let taken = m.photoTaken[slot.rawValue] else { continue }
            if let up = m.uploaded[slot.rawValue], up >= taken { continue }
            let data = try Data(contentsOf: photoURL(person, slot))
            _ = try await api.invoke("fade-video", body: [
                "action": "upload_photo", "kit_id": person.uuidString.lowercased(),
                "slot": slot.rawValue, "image_base64": data.base64EncodedString(),
            ])
            update(person) { $0.uploaded[slot.rawValue] = Date() }
        }
    }

    // MARK: Videos

    func video(_ person: UUID, _ style: String, _ step: String) -> StepVideo {
        let k = Self.key(person, style, step)
        if let v = videos[k], v != .idle { return v }
        let local = videoURL(person, style, step)
        if meta(person).videoVersions["\(style)/\(step)"] != nil, FileManager.default.fileExists(atPath: local.path) {
            return .ready(local)
        }
        return videos[k] ?? .idle
    }

    func hasRequested(_ person: UUID, _ style: String) -> Bool { meta(person).requested[style] != nil }

    func readyCount(_ person: UUID, _ style: EasyStyle) -> Int {
        style.steps.filter { video(person, style.id, $0.id).url != nil }.count
    }

    /// Uploads photos, asks the server to make any missing step videos, then
    /// polls until they are done.
    func makeVideos(_ person: UUID, style: EasyStyle, force: Bool = false) async {
        let k = Self.key(person, style.id)
        guard !busy.contains(k) else { return }
        busy.insert(k)
        defer { busy.remove(k) }
        lastError = nil
        do {
            try await uploadPhotos(person)
            let steps = style.steps.filter { force || video(person, style.id, $0.id).url == nil }
            guard !steps.isEmpty else { return }
            let data = try await api.invoke("fade-video", body: [
                "action": "generate", "kit_id": person.uuidString.lowercased(), "style_id": style.id,
                "subject": meta(person).subject, "force": force,
                "steps": steps.map { ["id": $0.id, "action": $0.video] },
            ])
            let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let started = Set((j["started"] as? [String]) ?? []) .union((j["skipped"] as? [String]) ?? [])
            let errs = (j["errors"] as? [[String: Any]]) ?? []
            for s in steps where started.contains(s.id) { videos[Self.key(person, style.id, s.id)] = .rendering }
            for e in errs {
                guard let id = e["id"] as? String else { continue }
                let msg = Self.friendlyStartError(e["detail"] as? String)
                videos[Self.key(person, style.id, id)] = .failed(msg)
                lastError = msg
            }
            guard !started.isEmpty else { return }
            update(person) { $0.requested[style.id] = Date() }
            startPolling(person, style: style)
        } catch {
            lastError = Self.friendly(error)
        }
    }

    /// Retries only the failed steps.
    func retryFailed(_ person: UUID, style: EasyStyle) async {
        let failed = style.steps.filter { if case .failed = video(person, style.id, $0.id) { return true }; return false }
        guard !failed.isEmpty else { return }
        var only = style
        only.steps = failed
        for s in failed { videos[Self.key(person, style.id, s.id)] = .idle }
        await makeVideos(person, style: only, force: true)
        startPolling(person, style: style)
    }

    func startPolling(_ person: UUID, style: EasyStyle) {
        let k = Self.key(person, style.id)
        guard pollTasks[k] == nil, hasRequested(person, style.id) else { return }
        pollTasks[k] = Task { [weak self] in
            var delay: UInt64 = 4_000_000_000
            for _ in 0..<150 { // up to ~20 min
                guard let self, !Task.isCancelled else { return }
                let pending = await self.refresh(person, style: style)
                if !pending { break }
                try? await Task.sleep(nanoseconds: delay)
                delay = min(delay + 2_000_000_000, 10_000_000_000)
            }
            self?.pollTasks[k] = nil
        }
    }

    func stopPolling() {
        pollTasks.values.forEach { $0.cancel() }
        pollTasks = [:]
    }

    /// One status round. Returns true while any step is still rendering.
    @discardableResult
    func refresh(_ person: UUID, style: EasyStyle) async -> Bool {
        do {
            let data = try await api.invoke("fade-video", body: [
                "action": "status", "kit_id": person.uuidString.lowercased(), "style_id": style.id,
            ])
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let jobs = j["jobs"] as? [[String: Any]] else { return false }
            var pending = false
            for job in jobs {
                guard let step = job["step_id"] as? String, style.steps.contains(where: { $0.id == step }) else { continue }
                let k = Self.key(person, style.id, step)
                let status = job["status"] as? String ?? ""
                let version = job["version"] as? String ?? ""
                switch status {
                case "succeeded":
                    if meta(person).videoVersions["\(style.id)/\(step)"] == version,
                       FileManager.default.fileExists(atPath: videoURL(person, style.id, step).path) {
                        videos[k] = .ready(videoURL(person, style.id, step))
                    } else if let s = job["url"] as? String, let url = URL(string: s) {
                        do {
                            let (tmp, resp) = try await URLSession.shared.download(from: url)
                            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { pending = true; continue }
                            let dest = videoURL(person, style.id, step)
                            try? FileManager.default.removeItem(at: dest)
                            try FileManager.default.moveItem(at: tmp, to: dest)
                            update(person) { $0.videoVersions["\(style.id)/\(step)"] = version }
                            videos[k] = .ready(dest)
                        } catch {
                            pending = true
                        }
                    }
                case "failed", "canceled":
                    videos[k] = .failed(Self.friendlyJobError(job["error"] as? String))
                default:
                    videos[k] = .rendering
                    pending = true
                }
            }
            return pending
        } catch {
            return true
        }
    }

    /// Deletes this person's photos and videos here and on the server.
    func deleteAll(_ person: UUID) async {
        _ = try? await api.invoke("fade-video", body: ["action": "delete_kit", "kit_id": person.uuidString.lowercased()])
        try? FileManager.default.removeItem(at: root.appendingPathComponent(person.uuidString.lowercased()))
        metas[person] = nil
        revision += 1
        videos = videos.filter { !$0.key.hasPrefix(person.uuidString) }
    }

    static func friendly(_ error: Error) -> String {
        if let e = error as? SupabaseError, case .http(_, let body) = e {
            if body.contains("need_photos") { return "Add the top, back and clippers photos first." }
            if body.contains("not_configured") { return "Video making isn't set up on the server yet." }
            if body.contains("daily_limit") { return "Daily video limit reached. Try again tomorrow." }
        }
        if (error as? URLError) != nil { return "No internet connection. Videos need the internet to make." }
        return error.localizedDescription
    }

    static func friendlyStartError(_ raw: String?) -> String {
        let s = (raw ?? "").lowercased()
        if s.contains("daily_limit") { return "Daily video limit reached. Try again tomorrow." }
        if s.contains("402") || s.contains("insufficient credit") { return "The video service is out of credit. Videos will work once it's topped up." }
        if s.contains("429") { return "The video service is busy. Try again in a minute." }
        return "This video couldn't start. Tap retry."
    }

    static func friendlyJobError(_ raw: String?) -> String {
        let s = (raw ?? "").lowercased()
        if s.contains("sensitive") || s.contains("flag") || s.contains("safety") || s.contains("face") || s.contains("real person") {
            return "The video service wouldn't use these photos. Try photos without faces (top and back work best)."
        }
        return "This video didn't work. Tap retry."
    }
}
