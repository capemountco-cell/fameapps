import AVFoundation
import FadeCore
import Foundation
import MediaPlayer

/// What the voice coach can read and do. Implemented by the live session
/// (camera device) and by the remote controller (two-device mode).
@MainActor
protocol CoachControl: AnyObject {
    func coachState() async -> CoachSnapshot?
    func coachCommand(_ c: CoachCommand)
    /// One still JPEG for a visual check, or nil when this device has no camera feed.
    func coachStill() async -> Data?
    func coachLog(_ name: String, payload: [String: String])
}

/// Push-to-talk voice coach on the OpenAI Realtime API. The app asks the
/// fade-realtime-token Edge Function for a short-lived client secret, then
/// talks to OpenAI directly over a WebSocket with 24 kHz PCM16 audio.
@MainActor
final class RealtimeCoach: ObservableObject {
    enum Phase: Equatable {
        case idle, connecting, ready, listening, thinking, speaking, ended(String), failed(String)

        var label: String {
            switch self {
            case .idle: return "Tap to talk"
            case .connecting: return "Connecting…"
            case .ready: return "Tap to talk"
            case .listening: return "Listening — tap to send"
            case .thinking: return "Thinking…"
            case .speaking: return "Speaking — tap to interrupt"
            case .ended(let s): return s
            case .failed(let s): return s
            }
        }
    }

    static let maxSessionSeconds: TimeInterval = 20 * 60

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var caption = ""
    @Published private(set) var heard = ""
    @Published private(set) var secondsLeft = Int(RealtimeCoach.maxSessionSeconds)

    weak var control: CoachControl?
    private let audio = AudioEngine.shared
    private var socket: URLSessionWebSocketTask?
    private var openedAt: Date?
    private var capTimer: Timer?
    private var micSamples = 0
    private var frameUsedThisTurn = false
    private var followUpNeeded = false
    private var responseActive = false
    private var listenTimer: Timer?

    init(control: CoachControl?) {
        self.control = control
        setupRemoteCommands()
    }

    var isAvailable: Bool {
        if case .ended = phase { return false }
        return true
    }

    // MARK: Push to talk

    func toggleTalk() {
        switch phase {
        case .listening: finishTalking()
        case .speaking, .thinking: interrupt(); beginTalking()
        case .ended: break
        default: beginTalking()
        }
    }

    func beginTalking() {
        Task {
            if socket == nil {
                await connect()
                guard socket != nil else { return }
            }
            frameUsedThisTurn = false
            micSamples = 0
            send(["type": "input_audio_buffer.clear"])
            phase = .listening
            heard = ""
            audio.startMic { [weak self] chunk in
                onMain {
                    guard let self, self.phase == .listening else { return }
                    self.micSamples += chunk.count / 2
                    self.send(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()])
                }
            }
            listenTimer?.invalidate()
            listenTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { if self?.phase == .listening { self?.finishTalking() } }
            }
        }
    }

    func finishTalking() {
        listenTimer?.invalidate()
        audio.stopMic()
        guard phase == .listening else { return }
        if micSamples < 24_000 * 3 / 10 { // under 0.3 s: treat as an accidental tap
            send(["type": "input_audio_buffer.clear"])
            phase = .ready
            return
        }
        send(["type": "input_audio_buffer.commit"])
        phase = .thinking
        Task {
            if let snap = await control?.coachState() {
                send(["type": "conversation.item.create",
                      "item": ["type": "message", "role": "system",
                               "content": [["type": "input_text", "text": "Current coach state: " + Self.stateJSON(snap)]]] as [String: Any]])
            }
            createResponse()
        }
    }

    func interrupt() {
        if responseActive { send(["type": "response.cancel"]) }
        audio.stopVoice()
        responseActive = false
    }

    private func createResponse() {
        responseActive = true
        send(["type": "response.create"])
    }

    // MARK: Connection

    private func connect() async {
        phase = .connecting
        do {
            let data = try await SupabaseService.shared.invoke("fade-realtime-token", body: [:])
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let secret = j["value"] as? String else { throw SupabaseError.decoding("no client secret") }
            let model = (j["model"] as? String) ?? "gpt-realtime"
            var req = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?model=\(model)")!)
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            let task = URLSession.shared.webSocketTask(with: req)
            task.maximumMessageSize = 16 * 1024 * 1024
            socket = task
            task.resume()
            if openedAt == nil { openedAt = Date() }
            startCapTimer()
            receive()
            phase = .ready
            control?.coachLog("voice_connected", payload: [:])
        } catch {
            phase = .failed("Voice coach unavailable: \(error.localizedDescription)")
            socket = nil
        }
    }

    func disconnect(reason: String? = nil) {
        audio.stopMic()
        audio.stopVoice()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        capTimer?.invalidate()
        listenTimer?.invalidate()
        if let reason { phase = .ended(reason) } else if case .ended = phase {} else { phase = .idle }
    }

    private func startCapTimer() {
        capTimer?.invalidate()
        capTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let opened = self.openedAt else { return }
                let left = Self.maxSessionSeconds - Date().timeIntervalSince(opened)
                self.secondsLeft = max(0, Int(left))
                if left <= 0 {
                    self.control?.coachLog("voice_time_limit", payload: [:])
                    self.disconnect(reason: "Voice coach limit reached (20 min)")
                }
            }
        }
    }

    private func send(_ obj: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(s)) { [weak self] err in
            if let err { onMain { self?.handleSocketError(err) } }
        }
    }

    private func handleSocketError(_ err: Error) {
        guard socket != nil else { return }
        socket = nil
        audio.stopMic()
        phase = .failed("Voice connection dropped. Tap to reconnect.")
        NSLog("realtime socket error: \(err)")
    }

    private func receive() {
        socket?.receive { [weak self] result in
            onMain {
                guard let self else { return }
                switch result {
                case .failure(let e): self.handleSocketError(e)
                case .success(let msg):
                    if case .string(let s) = msg { self.handle(s) }
                    else if case .data(let d) = msg, let s = String(data: d, encoding: .utf8) { self.handle(s) }
                    self.receive()
                }
            }
        }
    }

    // MARK: Events

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = ev["type"] as? String else { return }
        switch type {
        case "response.output_audio.delta", "response.audio.delta":
            if let b64 = ev["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                if phase != .listening { phase = .speaking }
                audio.playVoice(pcm16: pcm)
            }
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            if let d = ev["delta"] as? String { caption += d }
        case "response.created":
            caption = ""
            responseActive = true
        case "conversation.item.input_audio_transcription.completed":
            if let t = ev["transcript"] as? String { heard = t.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "response.function_call_arguments.done":
            let name = ev["name"] as? String ?? ""
            let callID = ev["call_id"] as? String ?? ""
            let args = (ev["arguments"] as? String).flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            Task { await runTool(name: name, callID: callID, args: args) }
        case "response.done":
            responseActive = false
            if followUpNeeded {
                followUpNeeded = false
                createResponse()
            } else if phase == .thinking || phase == .speaking {
                phase = .ready
            }
        case "error":
            let msg = (ev["error"] as? [String: Any])?["message"] as? String ?? "Voice coach error"
            NSLog("realtime error: \(msg)")
            if msg.localizedCaseInsensitiveContains("buffer") { phase = .ready } else { phase = .failed(msg) }
        default:
            break
        }
    }

    private func runTool(name: String, callID: String, args: [String: Any]) async {
        var output: String
        switch name {
        case "get_state":
            output = (await control?.coachState()).map(Self.stateJSON) ?? "{\"error\":\"no session\"}"
        case "next_step":
            control?.coachCommand(.next)
            try? await Task.sleep(nanoseconds: 120_000_000)
            output = "Moved on. " + ((await control?.coachState()).map(Self.stateJSON) ?? "")
        case "previous_step":
            control?.coachCommand(.back)
            try? await Task.sleep(nanoseconds: 120_000_000)
            output = "Went back. " + ((await control?.coachState()).map(Self.stateJSON) ?? "")
        case "mark_zone_done":
            if let z = (args["zone"] as? String).flatMap(HeadZone.init(rawValue:)) {
                control?.coachCommand(.markZoneDone(z))
                try? await Task.sleep(nanoseconds: 120_000_000)
                let st = (await control?.coachState())?.coverage[z.rawValue]?.state.rawValue ?? "unknown"
                output = "Zone \(z.rawValue) is now recorded as \(st)."
            } else {
                output = "Unknown zone."
            }
        case "flag_issue":
            let note = args["note"] as? String ?? ""
            let zone = (args["zone"] as? String).flatMap(HeadZone.init(rawValue:))
            control?.coachCommand(.flagIssue(note: note, zone: zone))
            output = "Logged."
        case "request_frame":
            if frameUsedThisTurn {
                output = "Only one frame per question. Answer from the frame you already have."
            } else if let jpeg = await control?.coachStill() {
                frameUsedThisTurn = true
                control?.coachLog("frame_checked", payload: ["reason": String((args["reason"] as? String ?? "").prefix(200))])
                send(["type": "conversation.item.create",
                      "item": ["type": "function_call_output", "call_id": callID, "output": "Frame attached in the next message. It is not stored."]])
                send(["type": "conversation.item.create",
                      "item": ["type": "message", "role": "user",
                               "content": [["type": "input_image", "image_url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]] as [String: Any]])
                followUpNeeded = true
                if !responseActive { followUpNeeded = false; createResponse() }
                return
            } else {
                output = "No camera on this device. Ask the cutter to describe it."
            }
        default:
            output = "Unknown tool."
        }
        control?.coachLog("tool_\(name)", payload: [:])
        send(["type": "conversation.item.create",
              "item": ["type": "function_call_output", "call_id": callID, "output": output]])
        followUpNeeded = true
        if !responseActive { followUpNeeded = false; createResponse() }
    }

    static func stateJSON(_ s: CoachSnapshot) -> String {
        var obj: [String: Any] = [
            "template": s.templateName,
            "phase": s.phase.rawValue,
            "step": "\(s.stepIndex + 1) of \(s.stepCount)",
            "passes_done": s.passesDone,
            "passes_left": s.passesLeft,
            "step_complete": s.stepComplete,
            "elapsed_seconds": Int(s.elapsedSeconds),
            "head_tracked": s.headTracked,
            "clipper_tracked": s.clipperTracked,
        ]
        if let st = s.step {
            obj["step_title"] = st.title
            obj["zone"] = st.zone.rawValue
            obj["guard"] = GuardSize.title(st.guardSize)
            obj["direction"] = st.direction.title
            obj["tip"] = st.tip
        }
        obj["coverage"] = s.coverage.mapValues { ["percent": Int($0.fraction * 100), "state": $0.state.rawValue] as [String: Any] }
        if let a = s.lastAlert { obj["last_alert"] = a }
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    // MARK: AirPods / headset button = talk toggle

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            onMain { self?.toggleTalk() }
            return .success
        }
        center.playCommand.addTarget { [weak self] _ in
            onMain { self?.toggleTalk() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            onMain { self?.toggleTalk() }
            return .success
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "FADE coach"]
    }

    func teardown() {
        disconnect()
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.removeTarget(nil)
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
