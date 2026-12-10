import Combine
import FadeCore
import Foundation
import MultipeerConnectivity
import UIKit

struct PeerCommand: Codable, Equatable {
    var kind: String // next | back | pause | resume | finish | zone_done | issue
    var zone: String?
    var note: String?

    init(_ c: CoachCommand) {
        switch c {
        case .start: kind = "start"
        case .next: kind = "next"
        case .back: kind = "back"
        case .pause: kind = "pause"
        case .resume: kind = "resume"
        case .finish: kind = "finish"
        case .markZoneDone(let z): kind = "zone_done"; zone = z.rawValue
        case .flagIssue(let n, let z): kind = "issue"; note = n; zone = z?.rawValue
        }
    }

    var command: CoachCommand? {
        switch kind {
        case "start": return .start
        case "next": return .next
        case "back": return .back
        case "pause": return .pause
        case "resume": return .resume
        case "finish": return .finish
        case "zone_done": return zone.flatMap(HeadZone.init(rawValue:)).map { .markZoneDone($0) }
        case "issue": return .flagIssue(note: note ?? "", zone: zone.flatMap(HeadZone.init(rawValue:)))
        default: return nil
        }
    }
}

enum PeerMessage: Codable {
    case state(CoachSnapshot)
    case cue(id: String, interrupt: Bool)
    case command(PeerCommand)
    case still(Data?)
    case stillRequest
    case ended
}

/// Two-device mode: the iPad (camera) advertises, the iPhone (remote) joins.
/// The camera sends coach state and cues; the remote sends button presses.
@MainActor
final class PeerLink: NSObject, ObservableObject {
    enum Role: String { case camera, remote }
    static let serviceType = "fade-coach"

    @Published private(set) var found: [MCPeerID] = []
    @Published private(set) var connected: [MCPeerID] = []
    @Published private(set) var status = "Not connected"

    let role: Role
    private let me = MCPeerID(displayName: UIDevice.current.name)
    private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var lastStateSent = 0.0

    var onMessage: ((PeerMessage) -> Void)?

    init(role: Role) {
        self.role = role
        session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    var isConnected: Bool { !connected.isEmpty }

    func start() {
        switch role {
        case .camera:
            let a = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["role": "camera"], serviceType: Self.serviceType)
            a.delegate = self
            a.startAdvertisingPeer()
            advertiser = a
            status = "Waiting for the iPhone…"
        case .remote:
            let b = MCNearbyServiceBrowser(peer: me, serviceType: Self.serviceType)
            b.delegate = self
            b.startBrowsingForPeers()
            browser = b
            status = "Looking for the camera device…"
        }
    }

    func stop() {
        send(.ended, reliable: true)
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session.disconnect()
        connected = []
        found = []
    }

    func join(_ peer: MCPeerID) {
        browser?.invitePeer(peer, to: session, withContext: nil, timeout: 15)
        status = "Connecting to \(peer.displayName)…"
    }

    func send(_ msg: PeerMessage, reliable: Bool) {
        guard !session.connectedPeers.isEmpty, let data = try? JSONEncoder().encode(msg) else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: reliable ? .reliable : .unreliable)
    }

    func sendState(_ s: CoachSnapshot) {
        guard role == .camera, isConnected else { return }
        let now = CACurrentMediaTime()
        guard now - lastStateSent > 0.1 else { return }
        lastStateSent = now
        send(.state(s), reliable: false)
    }

    func sendCue(_ id: String, interrupt: Bool) {
        guard role == .camera, isConnected else { return }
        send(.cue(id: id, interrupt: interrupt), reliable: true)
    }

    func sendCommand(_ c: CoachCommand) {
        send(.command(PeerCommand(c)), reliable: true)
    }
}

extension PeerLink: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        onMain { [weak self] in
            guard let self else { return }
            self.connected = session.connectedPeers
            switch state {
            case .connected: self.status = "Connected to \(peerID.displayName)"
            case .connecting: self.status = "Connecting to \(peerID.displayName)…"
            case .notConnected:
                self.status = self.connected.isEmpty ? (self.role == .camera ? "Waiting for the iPhone…" : "Disconnected") : self.status
            @unknown default: break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let msg = try? JSONDecoder().decode(PeerMessage.self, from: data) else { return }
        onMain { [weak self] in self?.onMessage?(msg) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension PeerLink: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        onMain { [weak self] in
            guard let self else { invitationHandler(false, nil); return }
            invitationHandler(true, self.session)
        }
    }
}

extension PeerLink: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        onMain { [weak self] in
            guard let self, !self.found.contains(peerID) else { return }
            self.found.append(peerID)
            self.status = "Found \(self.found.count) camera device\(self.found.count == 1 ? "" : "s")"
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        onMain { [weak self] in self?.found.removeAll { $0 == peerID } }
    }
}

/// iPhone side of two-device mode: mirrors the camera's coach state, plays
/// cues locally, and sends button presses back.
@MainActor
final class RemoteController: ObservableObject, CoachControl {
    @Published private(set) var snapshot: CoachSnapshot?
    @Published private(set) var lastCue: String?
    @Published private(set) var ended = false
    let link = PeerLink(role: .remote)
    private let audio = AudioEngine.shared
    private var stillWaiters: [CheckedContinuation<Data?, Never>] = []
    private var linkSink: AnyCancellable?

    init() {
        linkSink = link.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        link.onMessage = { [weak self] msg in
            MainActor.assumeIsolated { self?.receive(msg) }
        }
    }

    func start() {
        link.start()
        try? audio.start()
    }

    func stop() {
        link.stop()
        audio.stop()
    }

    private func receive(_ msg: PeerMessage) {
        switch msg {
        case .state(let s): snapshot = s
        case .cue(let id, let interrupt):
            lastCue = id
            audio.play(id, interrupt: interrupt)
        case .still(let d):
            let waiters = stillWaiters
            stillWaiters = []
            waiters.forEach { $0.resume(returning: d) }
        case .ended: ended = true
        case .command, .stillRequest: break
        }
    }

    func send(_ c: CoachCommand) { link.sendCommand(c) }

    // CoachControl
    func coachState() async -> CoachSnapshot? { snapshot }
    func coachCommand(_ c: CoachCommand) { send(c) }
    func coachStill() async -> Data? {
        guard link.isConnected else { return nil }
        return await withCheckedContinuation { cont in
            stillWaiters.append(cont)
            link.send(.stillRequest, reliable: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.stillWaiters.isEmpty else { return }
                    let w = self.stillWaiters
                    self.stillWaiters = []
                    w.forEach { $0.resume(returning: nil) }
                }
            }
        }
    }
    func coachLog(_ name: String, payload: [String: String]) {
        // The camera device keeps the session log; voice tool use is logged there via commands.
    }
}
