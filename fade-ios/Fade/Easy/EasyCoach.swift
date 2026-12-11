import Foundation

/// Hands-free beginner guide on the OpenAI Realtime API.
///
/// - Listens all the time (server voice-activity detection), because the
///   cutter's hands are busy with the clippers.
/// - Replies in text; `GuideVoice` speaks them with ElevenLabs.
/// - Every few seconds sends one camera frame plus the current step ("WATCH")
///   so it can warn before a mistake and encourage now and then. It answers
///   exactly "OK" when there is nothing to say; those are not spoken.
///   Watch frames are deleted from the conversation once answered and are
///   never stored.
@MainActor
final class EasyCoach: ObservableObject {
    enum Phase: Equatable {
        case off, connecting, listening, thinking, paused, ended(String), failed(String)

        var label: String {
            switch self {
            case .off: return "Guide off"
            case .connecting: return "Connecting guide…"
            case .listening: return "Guide is listening"
            case .thinking: return "Guide is thinking"
            case .paused: return "Guide paused"
            case .ended(let s), .failed(let s): return s
            }
        }

        var live: Bool { self == .listening || self == .thinking }
    }

    static let maxSessionSeconds: TimeInterval = 20 * 60
    static let watchEvery: TimeInterval = 5
    static let encourageEvery: TimeInterval = 45

    @Published private(set) var phase: Phase = .off
    @Published private(set) var heard = ""

    private weak var model: EasyLiveModel?
    private let audio = AudioEngine.shared
    private var socket: URLSessionWebSocketTask?
    private var openedAt: Date?
    private var tick: Timer?
    private var responseActive = false
    private var pendingCall = false
    private var text = ""
    private var lastWatchAt = Date.distantPast
    private var lastSpokenAt = Date()
    private var watchItemID: String?
    private var watchSerial = 0
    private var userSpeaking = false

    init(model: EasyLiveModel) {
        self.model = model
    }

    // MARK: Lifecycle

    func connect() {
        guard socket == nil else { return }
        phase = .connecting
        Task {
            do {
                let data = try await SupabaseService.shared.invoke("fade-realtime-token", body: ["mode": "easy"])
                guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let secret = j["value"] as? String else { throw SupabaseError.decoding("no client secret") }
                let modelName = (j["model"] as? String) ?? "gpt-realtime"
                var req = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?model=\(modelName)")!)
                req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
                let task = URLSession.shared.webSocketTask(with: req)
                task.maximumMessageSize = 16 * 1024 * 1024
                socket = task
                task.resume()
                openedAt = Date()
                receive()
                phase = model?.paused == true ? .paused : .listening
                if let m = model {
                    note("You are guiding \(m.person.name)'s \(m.style.name) haircut. Current step: \(m.stepJSON())")
                }
                startMic()
                startTicking()
            } catch {
                phase = .failed("Live guide unavailable. Steps and warnings still work.")
            }
        }
    }

    func teardown(reason: String? = nil) {
        tick?.invalidate()
        tick = nil
        audio.stopMic()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        responseActive = false
        if let reason { phase = .ended(reason) } else { phase = .off }
    }

    func setPaused(_ paused: Bool) {
        guard socket != nil else { return }
        phase = paused ? .paused : .listening
        if paused { cancelResponse() }
    }

    // MARK: Inputs from the live screen

    /// Adds context to the conversation without asking for a reply, unless the
    /// line asks the guide to say something (used at the end of the cut).
    func note(_ text: String) {
        send(["type": "conversation.item.create",
              "item": ["type": "message", "role": "user",
                       "content": [["type": "input_text", "text": "APP NOTE: " + text]]] as [String: Any]])
        if text.contains("Congratulate") { requestResponse() }
    }

    func stepChanged() {
        guard socket != nil, let m = model else { return }
        cancelResponse()
        lastWatchAt = Date() // give them a moment before the next frame
        lastSpokenAt = Date()
        note("They moved to step \(m.stepIndex + 1): \(m.stepJSON()). The app already read the step out loud; don't repeat it.")
    }

    func localWarning(_ text: String) {
        lastSpokenAt = Date()
        guard socket != nil else { return }
        note("The app just warned them: \"\(text)\". Don't repeat it.")
    }

    // MARK: Audio in

    private func startMic() {
        audio.startMic { [weak self] chunk in
            onMain {
                guard let self, self.socket != nil, self.phase != .paused else { return }
                // Half duplex: don't stream the guide's own voice back to it.
                if self.model?.voice.busy == true { return }
                self.send(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()])
            }
        }
    }

    // MARK: Watching

    private func startTicking() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
    }

    private func onTick() {
        guard let opened = openedAt else { return }
        if Date().timeIntervalSince(opened) > Self.maxSessionSeconds {
            teardown(reason: "Live guide stopped after 20 minutes. Tap to restart.")
            return
        }
        guard let m = model, socket != nil, phase == .listening, !responseActive, !userSpeaking,
              !m.paused, !m.finished, !m.voice.busy,
              Date().timeIntervalSince(lastWatchAt) >= Self.watchEvery,
              m.watchCamera else { return }
        lastWatchAt = Date()
        Task { await watch(m) }
    }

    private func watch(_ m: EasyLiveModel) async {
        guard let jpeg = await m.still() else { return }
        guard socket != nil, !responseActive, !m.voice.busy else { return }
        let s = m.step
        let due = Date().timeIntervalSince(lastSpokenAt) > Self.encourageEvery
        watchSerial += 1
        let id = "watch_\(watchSerial)"
        watchItemID = id
        let prompt = "WATCH. Step \(m.stepIndex + 1) of \(m.style.steps.count): \(s.title). Guard: \(s.guardTitle ?? "none"). Watch for: \(s.watchFor). Encouragement due: \(due ? "yes" : "no")."
        send(["type": "conversation.item.create",
              "item": ["id": id, "type": "message", "role": "user",
                       "content": [["type": "input_text", "text": prompt],
                                   ["type": "input_image", "image_url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]] as [String: Any]])
        requestResponse()
    }

    // MARK: Responses

    private func requestResponse() {
        guard socket != nil, !responseActive else { return }
        responseActive = true
        send(["type": "response.create"])
    }

    private func cancelResponse() {
        if responseActive { send(["type": "response.cancel"]) }
        responseActive = false
    }

    private func speak(_ line: String) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = clean.uppercased().trimmingCharacters(in: CharacterSet.letters.inverted)
        guard !clean.isEmpty, bare != "OK" else { return }
        guard model?.paused != true else { return }
        lastSpokenAt = Date()
        model?.voice.say(clean, interrupt: true)
    }

    // MARK: Socket

    private func send(_ obj: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(s)) { [weak self] err in
            if let err { onMain { self?.dropped(err) } }
        }
    }

    private func dropped(_ err: Error) {
        guard socket != nil else { return }
        NSLog("easy guide socket error: \(err)")
        teardown()
        phase = .failed("Live guide disconnected. Tap to reconnect.")
    }

    private func receive() {
        socket?.receive { [weak self] result in
            onMain {
                guard let self else { return }
                switch result {
                case .failure(let e): self.dropped(e)
                case .success(let msg):
                    if case .string(let s) = msg { self.handle(s) }
                    else if case .data(let d) = msg, let s = String(data: d, encoding: .utf8) { self.handle(s) }
                    self.receive()
                }
            }
        }
    }

    private func handle(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = ev["type"] as? String else { return }
        switch type {
        case "input_audio_buffer.speech_started":
            userSpeaking = true
            model?.voice.stop()
        case "input_audio_buffer.speech_stopped":
            userSpeaking = false
            phase = phase == .paused ? .paused : .thinking
        case "conversation.item.input_audio_transcription.completed":
            if let t = ev["transcript"] as? String { heard = t.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "response.created":
            responseActive = true
            text = ""
        case "response.output_text.delta", "response.text.delta":
            if let d = ev["delta"] as? String { text += d }
        case "response.output_text.done", "response.text.done":
            let t = (ev["text"] as? String) ?? text
            text = ""
            speak(t)
        case "response.function_call_arguments.done":
            runTool(name: ev["name"] as? String ?? "", callID: ev["call_id"] as? String ?? "")
        case "response.done":
            responseActive = false
            if let id = watchItemID {
                send(["type": "conversation.item.delete", "item_id": id])
                watchItemID = nil
            }
            if pendingCall {
                pendingCall = false
                requestResponse()
            }
            if phase == .thinking { phase = .listening }
        case "error":
            let err = ev["error"] as? [String: Any]
            let msg = err?["message"] as? String ?? "Guide error"
            let code = err?["code"] as? String ?? ""
            NSLog("easy guide error: \(code) \(msg)")
            // Races such as cancelling a finished response or deleting a gone
            // item are harmless; anything about the session ends it.
            if code.contains("session") || msg.localizedCaseInsensitiveContains("expired") {
                teardown()
                phase = .failed("Live guide disconnected. Tap to reconnect.")
            }
        default:
            break
        }
    }

    private func runTool(name: String, callID: String) {
        guard let m = model else { return }
        let output: String
        switch name {
        case "get_step":
            output = m.stepJSON()
        case "next_step":
            m.next()
            output = m.finished ? "That was the last step; the haircut is done." : "Moved on. The app read the new step aloud. \(m.stepJSON())"
        case "previous_step":
            m.back()
            output = "Went back. The app read the step aloud. \(m.stepJSON())"
        default:
            output = "Unknown tool."
        }
        send(["type": "conversation.item.create",
              "item": ["type": "function_call_output", "call_id": callID, "output": output]])
        // next/back already speak the new step; only ask for a follow-up when
        // the guide needs the data to answer a question.
        if name == "get_step" { pendingCall = true }
    }
}
