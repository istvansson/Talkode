import Foundation
import Combine
import MultipeerConnectivity
import OSLog

final class MultipeerManager: NSObject, ObservableObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate {
    private let logger = Logger(subsystem: "com.sajat.Talkode", category: "MultipeerManager")
    private let serviceType = "talkode-stt"
    private let myPeerId = MCPeerID(displayName: Host.current().localizedName ?? "Mac")
    private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?
    private let engine: InferenceEngine

    @Published var connectedPeers: [MCPeerID] = []
    private var didShutDown = false

    init(engine: InferenceEngine) {
        self.engine = engine
        self.session = MCSession(peer: myPeerId, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        self.session.delegate = self
    }

    func startAdvertising() {
        advertiser = MCNearbyServiceAdvertiser(peer: myPeerId, discoveryInfo: nil, serviceType: serviceType)
        advertiser?.delegate = self
        advertiser?.startAdvertisingPeer()
    }

    func stopAdvertising() {
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
    }

    func shutdown() {
        guard !didShutDown else { return }
        didShutDown = true
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil
        session.delegate = nil
        session.disconnect()
    }

    deinit {
        guard !didShutDown else { return }
        session.delegate = nil
        session.disconnect()
    }

    // Keychainben tárolt párosítási kód. ŐSZINTE KORLÁT: ez nem kriptográfiai
    // hitelesítés (securityIdentity nil) — a véletlen csatlakozások szűrője.
    // A session-forgalmat maga a .required (DTLS) titkosítja.
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                    didReceiveInvitationFromPeer peerID: MCPeerID,
                    withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        guard let expected = KeychainHelper.load(key: "pairingSecret"), !expected.isEmpty,
              let contextData = context,
              let received = String(data: contextData, encoding: .utf8),
              received == expected else {
            logger.warning("Csatlakozás elutasítva: \(peerID.displayName)")
            invitationHandler(false, nil)
            return
        }
        logger.info("Párosított Talkode kapcsolat elfogadva: \(peerID.displayName)")
        invitationHandler(true, self.session)
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if state == .connected && !self.connectedPeers.contains(peerID) {
                self.connectedPeers.append(peerID)
            } else if state == .notConnected {
                self.connectedPeers.removeAll { $0 == peerID }
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task {
            var response: NetworkResponse
            do {
                let payload = try JSONDecoder().decode(NetworkPayload.self, from: data)
                let samples = AudioSample.int16ToFloatArray(payload.pcmInt16Audio)
                let iosContext = DictationContext(activeApp: "iOS Billentyűzet",
                                                  activeAppPID: nil,
                                                  clipboardText: payload.textContext,
                                                  selectedCode: nil)

                let stream = try await engine.processAudioStream(samples: samples, context: iosContext)
                var finalString = ""
                for try await token in stream { finalString += token }

                let cleaned = OutputSanitizer.clean(finalString)
                response = NetworkResponse(text: cleaned,
                                           errorMessage: cleaned.isEmpty ? "Nem észlelhető beszéd" : nil)
            } catch {
                logger.error("Hiba az iOS adatok feldolgozásakor: \(error.localizedDescription)")
                response = NetworkResponse(text: "", errorMessage: "Feldolgozási hiba a Mac oldalon")
            }

            if let out = try? JSONEncoder().encode(response) {
                try? session.send(out, toPeers: [peerID], with: .reliable)
            }
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
