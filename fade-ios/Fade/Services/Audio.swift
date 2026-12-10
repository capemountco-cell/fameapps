import AVFoundation
import Foundation
import FadeCore

/// Downloads ElevenLabs cue audio once (via the fade-cues Edge Function),
/// caches it on the device, and decodes every cue into memory so playback
/// can start within a few milliseconds. Cues without downloaded audio fall
/// back to on-device speech synthesis, so the coach always works offline.
@MainActor
final class CueLibrary: ObservableObject {
    struct ManifestEntry: Codable, Equatable { var id: String; var url: String; var hash: String; var file: String }

    @Published private(set) var downloaded = 0
    @Published private(set) var total = 0
    @Published private(set) var status = "Not downloaded"
    @Published private(set) var isSyncing = false

    let catalog: CueCatalog
    private let store = LocalStore.shared
    private var manifest: [String: ManifestEntry] = [:]
    private var manifestURL: URL { store.cueDirectory.appendingPathComponent("manifest.json") }

    init(catalog: CueCatalog) {
        self.catalog = catalog
        total = catalog.cues.count
        if let d = try? Data(contentsOf: manifestURL), let m = try? JSONDecoder().decode([String: ManifestEntry].self, from: d) {
            manifest = m
        }
        recount()
    }

    var isComplete: Bool { downloaded >= total && total > 0 }

    private func recount() {
        downloaded = catalog.cues.filter { localFile(for: $0.id) != nil }.count
        status = isComplete ? "Voice cues ready (offline)" : (downloaded == 0 ? "Using on-device voice" : "\(downloaded)/\(total) voice cues downloaded")
    }

    func localFile(for id: String) -> URL? {
        guard let e = manifest[id] else { return nil }
        let url = store.cueDirectory.appendingPathComponent(e.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Fetches the manifest and downloads any missing cue files.
    func syncFromServer() async {
        guard !isSyncing, SupabaseService.shared.session != nil else { return }
        isSyncing = true
        defer { isSyncing = false; recount() }
        status = "Downloading voice cues…"
        let body: [String: Any] = ["cues": catalog.cues.map { ["id": $0.id, "text": $0.text] }]
        for _ in 0..<8 {
            do {
                let data = try await SupabaseService.shared.invoke("fade-cues", body: body)
                guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let list = j["manifest"] as? [[String: Any]] else { break }
                for item in list {
                    guard let id = item["id"] as? String, let url = item["url"] as? String, let hash = item["hash"] as? String else { continue }
                    let file = "\(id)-\(hash).mp3"
                    let dest = store.cueDirectory.appendingPathComponent(file)
                    if !FileManager.default.fileExists(atPath: dest.path), let remote = URL(string: url) {
                        let (tmp, resp) = try await URLSession.shared.download(from: remote)
                        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tmp, to: dest)
                    }
                    if let old = manifest[id], old.file != file {
                        try? FileManager.default.removeItem(at: store.cueDirectory.appendingPathComponent(old.file))
                    }
                    manifest[id] = ManifestEntry(id: id, url: url, hash: hash, file: file)
                }
                if let d = try? JSONEncoder().encode(manifest) { try? d.write(to: manifestURL, options: .atomic) }
                recount()
                let pending = (j["pending"] as? [String]) ?? []
                if pending.isEmpty { break }
            } catch {
                status = "Voice cue download failed — using on-device voice"
                return
            }
        }
    }

    /// Decodes all cues into PCM buffers in `format` (mp3 from the cache,
    /// otherwise synthesized on device).
    func loadBuffers(format: AVAudioFormat) async -> [String: AVAudioPCMBuffer] {
        var out: [String: AVAudioPCMBuffer] = [:]
        var missing: [CueLine] = []
        for cue in catalog.cues {
            if let url = localFile(for: cue.id), let buf = AudioDecode.decode(url: url, to: format) {
                out[cue.id] = buf
            } else {
                missing.append(cue)
            }
        }
        if !missing.isEmpty {
            let synth = SpeechRenderer()
            for cue in missing {
                if let b = await synth.render(cue.text), let conv = AudioDecode.convert(b, to: format) {
                    out[cue.id] = conv
                }
            }
        }
        return out
    }
}

enum AudioDecode {
    static func decode(url: URL, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do { try file.read(into: buf) } catch { return nil }
        return convert(buf, to: format)
    }

    static func convert(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if input.format == format { return input }
        guard let conv = AVAudioConverter(from: input.format, to: format) else { return nil }
        let ratio = format.sampleRate / input.format.sampleRate
        let cap = AVAudioFrameCount(Double(input.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        return err == nil ? out : nil
    }
}

/// Renders text to a PCM buffer with AVSpeechSynthesizer (offline fallback).
@MainActor
final class SpeechRenderer {
    private let synth = AVSpeechSynthesizer()

    func render(_ text: String) async -> AVAudioPCMBuffer? {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.52
        let collector = SpeechCollector()
        return await withCheckedContinuation { cont in
            collector.cont = cont
            synth.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { collector.finish() } else { collector.add(pcm) }
            }
            // Some iOS versions never send the final empty buffer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { collector.finish() }
        }
    }

    nonisolated static func concat(_ chunks: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? { concatPCM(chunks) }
}

private final class SpeechCollector: @unchecked Sendable {
    let lock = NSLock()
    var chunks: [AVAudioPCMBuffer] = []
    var cont: CheckedContinuation<AVAudioPCMBuffer?, Never>?
    func finish() {
        lock.lock()
        let c = cont
        cont = nil
        let all = chunks
        lock.unlock()
        c?.resume(returning: concatPCM(all))
    }
    func add(_ b: AVAudioPCMBuffer) {
        lock.lock(); chunks.append(b); lock.unlock()
    }
}

func concatPCM(_ chunks: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
    do {
        guard let first = chunks.first else { return nil }
        let total = chunks.reduce(0) { $0 + Int($1.frameLength) }
        guard let out = AVAudioPCMBuffer(pcmFormat: first.format, frameCapacity: AVAudioFrameCount(total)) else { return nil }
        for c in chunks {
            let n = Int(c.frameLength)
            let offset = Int(out.frameLength)
            if let src = c.floatChannelData, let dst = out.floatChannelData {
                for ch in 0..<Int(first.format.channelCount) { (dst[ch] + offset).update(from: src[ch], count: n) }
            } else if let src = c.int16ChannelData, let dst = out.int16ChannelData {
                for ch in 0..<Int(first.format.channelCount) { (dst[ch] + offset).update(from: src[ch], count: n) }
            }
            out.frameLength += c.frameLength
        }
        return out
    }
}

/// One AVAudioEngine for the whole live session: a low-latency player node
/// for cues, a second node for the voice coach, and the microphone tap.
/// The session is playAndRecord / voiceChat so the voice coach gets echo
/// cancellation and AirPods (Bluetooth HFP) work for both mic and speaker.
final class AudioEngine: @unchecked Sendable {
    static let shared = AudioEngine()

    let cueFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let voiceFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let engine = AVAudioEngine()
    private let cuePlayer = AVAudioPlayerNode()
    private let voicePlayer = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "fade.audio", qos: .userInteractive)
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var configured = false
    private var micHandler: ((Data) -> Void)?
    private var micConverter: AVAudioConverter?
    private let pcm16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!

    /// When true (camera device in two-device mode) cues are not played here.
    var muted = false
    var volume: Float = 1 { didSet { cuePlayer.volume = volume } }
    var onCuePlayed: ((String) -> Void)?

    func setBuffers(_ b: [String: AVAudioPCMBuffer]) {
        queue.async { self.buffers = b }
    }

    var hasBuffers: Bool { queue.sync { !buffers.isEmpty } }

    func start() throws {
        try queue.sync {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
            try? session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            if !configured {
                do { try engine.inputNode.setVoiceProcessingEnabled(true) } catch { /* echo cancellation unavailable */ }
                if #available(iOS 17.0, *) {
                    engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                        AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                }
                engine.attach(cuePlayer)
                engine.attach(voicePlayer)
                engine.connect(cuePlayer, to: engine.mainMixerNode, format: cueFormat)
                engine.connect(voicePlayer, to: engine.mainMixerNode, format: voiceFormat)
                NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                    self?.restart()
                }
                NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
                    guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                          AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                    self?.restart()
                }
                configured = true
            }
            cuePlayer.volume = volume
            engine.prepare()
            if !engine.isRunning { try engine.start() }
            cuePlayer.play()
            voicePlayer.play()
        }
    }

    private func restart() {
        queue.async {
            guard self.configured else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            if !self.engine.isRunning { try? self.engine.start() }
            self.cuePlayer.play()
            self.voicePlayer.play()
        }
    }

    func stop() {
        queue.sync {
            stopMicLocked()
            cuePlayer.stop()
            voicePlayer.stop()
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Plays a cue. With `interrupt` anything currently playing is cut off,
    /// otherwise it is queued after the current cue.
    func play(_ id: String, interrupt: Bool) {
        queue.async {
            guard !self.muted, let b = self.buffers[id] else { return }
            if !self.engine.isRunning { try? self.engine.start() }
            if interrupt { self.cuePlayer.stop() }
            self.cuePlayer.scheduleBuffer(b, at: nil, options: [], completionHandler: nil)
            if !self.cuePlayer.isPlaying { self.cuePlayer.play() }
            self.onCuePlayed?(id)
        }
    }

    func stopCues() { queue.async { self.cuePlayer.stop(); self.cuePlayer.play() } }

    // MARK: Voice coach audio

    /// Streams microphone audio as 24 kHz mono PCM16 chunks (~100 ms).
    func startMic(_ handler: @escaping (Data) -> Void) {
        queue.async {
            self.stopMicLocked()
            let input = self.engine.inputNode
            let inFormat = input.outputFormat(forBus: 0)
            guard inFormat.sampleRate > 0 else { return }
            self.micConverter = AVAudioConverter(from: inFormat, to: self.pcm16Format)
            self.micHandler = handler
            input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inFormat.sampleRate / 10), format: inFormat) { [weak self] buf, _ in
                self?.convertMic(buf)
            }
            if !self.engine.isRunning { try? self.engine.start() }
        }
    }

    private func convertMic(_ buf: AVAudioPCMBuffer) {
        guard let conv = micConverter, let handler = micHandler else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * pcm16Format.sampleRate / buf.format.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: pcm16Format, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        guard err == nil, out.frameLength > 0, let p = out.int16ChannelData else { return }
        handler(Data(bytes: p[0], count: Int(out.frameLength) * 2))
    }

    func stopMic() { queue.async { self.stopMicLocked() } }

    private func stopMicLocked() {
        if micHandler != nil { engine.inputNode.removeTap(onBus: 0) }
        micHandler = nil
        micConverter = nil
    }

    /// Queues 24 kHz mono PCM16 audio from the voice coach.
    func playVoice(pcm16 data: Data) {
        queue.async {
            let frames = data.count / 2
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: self.voiceFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let dst = buf.floatChannelData?[0] else { return }
            data.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: Int16.self)
                for i in 0..<frames { dst[i] = Float(Int16(littleEndian: src[i])) / 32768 }
            }
            buf.frameLength = AVAudioFrameCount(frames)
            if !self.engine.isRunning { try? self.engine.start() }
            self.voicePlayer.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
            if !self.voicePlayer.isPlaying { self.voicePlayer.play() }
        }
    }

    func stopVoice() { queue.async { self.voicePlayer.stop(); self.voicePlayer.play() } }
}
