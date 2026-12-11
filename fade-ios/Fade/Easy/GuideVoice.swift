import AVFoundation
import Foundation

/// Speaks the beginner guide's lines with ElevenLabs (fade-tts Edge Function),
/// streaming raw 24 kHz PCM16 into the voice player as it arrives. Falls back
/// to the on-device voice when offline.
@MainActor
final class GuideVoice: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var lastLine = ""

    private let audio = AudioEngine.shared
    private var task: Task<Void, Never>?
    private var speakingUntil = Date.distantPast
    private var endTimer: Timer?
    private let synth = AVSpeechSynthesizer()

    /// True while audio is (probably) still coming out of the speaker.
    var busy: Bool { isSpeaking || Date() < speakingUntil }

    func say(_ text: String, interrupt: Bool = true) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if interrupt { stop() } else if busy { return }
        lastLine = line
        isSpeaking = true
        task = Task { [weak self] in
            guard let self else { return }
            let ok = await self.stream(line)
            if Task.isCancelled { return }
            if !ok { self.speakLocally(line) }
            self.scheduleEnd()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        audio.stopVoice()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speakingUntil = .distantPast
        isSpeaking = false
    }

    private func stream(_ text: String) async -> Bool {
        var req = SupabaseService.shared.request(path: "functions/v1/fade-tts", method: "POST")
        req.timeoutInterval = 12
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": String(text.prefix(600))])
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            var chunk = Data()
            chunk.reserveCapacity(9_600)
            var total = 0
            let started = Date()
            for try await b in bytes {
                if Task.isCancelled { return true }
                chunk.append(b)
                if chunk.count >= 4_800 { // 100 ms of audio
                    audio.playVoice(pcm16: chunk)
                    total += chunk.count
                    chunk.removeAll(keepingCapacity: true)
                    speakingUntil = started.addingTimeInterval(Double(total) / 48_000 + 0.3)
                }
            }
            if chunk.count >= 2 {
                let even = chunk.count - chunk.count % 2
                audio.playVoice(pcm16: chunk.prefix(even))
                total += even
            }
            speakingUntil = max(speakingUntil, started.addingTimeInterval(Double(total) / 48_000 + 0.3))
            return total > 0
        } catch {
            return false
        }
    }

    private func speakLocally(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.5
        synth.speak(u)
        speakingUntil = Date().addingTimeInterval(Double(text.count) / 14 + 0.5)
    }

    private func scheduleEnd() {
        endTimer?.invalidate()
        let wait = max(0.1, speakingUntil.timeIntervalSinceNow)
        endTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Date() >= self.speakingUntil, !self.synth.isSpeaking { self.isSpeaking = false } else { self.scheduleEnd() }
            }
        }
    }
}
