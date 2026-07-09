import Foundation
import MultipeerConnectivity
import UIKit

enum TalkodeNetError: LocalizedError {
    case notConnected
    case timeout
    case macError(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Nincs Mac a közelben"
        case .timeout: return "A Mac nem válaszolt időben"
        case .macError(let message): return message
        }
    }
}

/// iPhone-oldali Multipeer kliens: megtalálja a hirdetett Talkode Macet,
/// a Keychainben tárolt párosítási kóddal csatlakozik, hangot küld,
/// szöveget kap vissza.
final class MultipeerClient: NSObject, MCSessionDelegate, MCNearbyServiceBrowserDelegate {

    private let serviceType = "talkode-stt"
    private let myPeerId = MCPeerID(displayName: UIDevice.current.name)
    private lazy var session: MCSession = {
        let s = MCSession(peer: myPeerId, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        return s
    }()
    private var browser: MCNearbyServiceBrowser?

    private var pendingResult: ((Result<String, TalkodeNetError>) -> Void)?
    private var timeoutTimer: Timer?

    var onStatusChange: ((String) -> Void)?
    var isConnected: Bool { !session.connectedPeers.isEmpty }

    func startBrowsing() {
        browser = MCNearbyServiceBrowser(peer: myPeerId, serviceType: serviceType)
        browser?.delegate = self
        browser?.startBrowsingForPeers()
        onStatusChange?("Mac keresése…")
    }

    func stopBrowsing() {
        browser?.stopBrowsingForPeers()
        browser = nil
    }

    // MARK: Küldés

    func send(payload: NetworkPayload,
              timeout: TimeInterval = 25,
              completion: @escaping (Result<String, TalkodeNetError>) -> Void) {
        guard isConnected, let peer = session.connectedPeers.first else {
            completion(.failure(.notConnected))
            return
        }
        guard let data = try? JSONEncoder().encode(payload) else {
            completion(.failure(.macError("Kódolási hiba")))
            return
        }

        pendingResult = completion
        do {
            try session.send(data, toPeers: [peer], with: .reliable)
        } catch {
            pendingResult = nil
            completion(.failure(.notConnected))
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.timeoutTimer?.invalidate()
            self?.timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                guard let self, let pending = self.pendingResult else { return }
                self.pendingResult = nil
                pending(.failure(.timeout))
            }
        }
    }

    // MARK: MCNearbyServiceBrowserDelegate

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                 withDiscoveryInfo info: [String: String]?) {
        // A párosítási kód a meghívás kontextusában megy — a Mac ezt ellenőrzi
        let secret = KeychainHelper.load(key: "pairingSecret") ?? ""
        browser.invitePeer(peerID, to: session,
                           withContext: secret.data(using: .utf8), timeout: 10)
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    // MARK: MCSessionDelegate

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            switch state {
            case .connected: self?.onStatusChange?("Mac: \(peerID.displayName) ✓")
            case .connecting: self?.onStatusChange?("Kapcsolódás…")
            case .notConnected: self?.onStatusChange?("Nincs Mac a közelben")
            @unknown default: break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.timeoutTimer?.invalidate()
            guard let completion = self.pendingResult else { return }
            self.pendingResult = nil

            guard let response = try? JSONDecoder().decode(NetworkResponse.self, from: data) else {
                completion(.failure(.macError("Érvénytelen válasz a Mactől")))
                return
            }
            if let errorMessage = response.errorMessage, response.text.isEmpty {
                completion(.failure(.macError(errorMessage)))
            } else {
                completion(.success(response.text))
            }
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
