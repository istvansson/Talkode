import UIKit
import AVFoundation

/// Talkode billentyűzet-kiterjesztés.
///
/// Architektúra: a keyboard extension memóriakerete (~60-80 MB) KEVÉS a Whisper
/// futtatásához, ezért a billentyűzet vékony kliens:
///   1. felveszi a hangot (Teljes hozzáférés + mikrofonengedély kell hozzá),
///   2. Int16 PCM-ként átküldi a Macnek Multipeer-en (helyi hálózat, titkosítva),
///   3. a kész szöveget a kurzorhoz illeszti be.
/// Ha nincs Mac ÉS a felhasználó megadott OpenAI-kulcsot → opcionális felhő-fallback.
/// Ha nincs Mac és nincs kulcs → a fő Talkode app önálló diktálására irányítunk.
final class KeyboardViewController: UIInputViewController {

    private let multipeer = MultipeerClient()
    private let cloud = CloudFallbackManager()
    private let recorder = AudioRecorder()
    private var isRecording = false
    private var isProcessing = false

    // MARK: UI

    private let micButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let nextKeyboardButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()

        multipeer.onStatusChange = { [weak self] status in
            guard let self, !self.isRecording, !self.isProcessing else { return }
            self.statusLabel.text = status
        }
        multipeer.startBrowsing()

        // VAD: csendre automatikus küldés — kézmentes diktálás a telefonon is
        recorder.onSilenceAutoStop = { [weak self] in
            guard let self, self.isRecording else { return }
            self.stopAndSend()
        }
        recorder.onMaxDurationReached = { [weak self] in
            guard let self, self.isRecording else { return }
            self.stopAndSend()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isRecording { _ = recorder.stopRecording(); isRecording = false }
        multipeer.stopBrowsing()
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        micButton.setImage(UIImage(systemName: "mic.circle.fill",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 56)),
                           for: .normal)
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        micButton.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.text = "Mac keresése…"
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        nextKeyboardButton.setImage(UIImage(systemName: "globe"), for: .normal)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)),
                                     for: .allTouchEvents)
        nextKeyboardButton.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(micButton)
        view.addSubview(statusLabel)
        view.addSubview(nextKeyboardButton)

        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: 200),

            micButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            micButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            micButton.widthAnchor.constraint(equalToConstant: 72),
            micButton.heightAnchor.constraint(equalToConstant: 72),

            statusLabel.topAnchor.constraint(equalTo: micButton.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            nextKeyboardButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            nextKeyboardButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10)
        ])
    }

    // MARK: Felvétel

    @objc private func micTapped() {
        guard !isProcessing else { return }
        isRecording ? stopAndSend() : startRecording()
    }

    private func startRecording() {
        // Teljes hozzáférés nélkül se hálózat, se mikrofon nem elérhető
        guard hasFullAccess else {
            statusLabel.text = "Kapcsold be a Teljes hozzáférést:\nBeállítások → Billentyűzetek → Talkode"
            return
        }

        recorder.vadEnabled = TalkodeSettings.vadEnabled
        recorder.vadSilenceSeconds = TalkodeSettings.vadSilenceSeconds

        do {
            try recorder.startRecording()
            isRecording = true
            setMicIcon("stop.circle.fill", tint: .systemRed)
            statusLabel.text = "Hallgatom… (csendre magától küld)"
        } catch {
            statusLabel.text = "Mikrofonhiba — nyisd meg egyszer a Talkode appot az engedélyhez"
        }
    }

    private func stopAndSend() {
        isRecording = false
        isProcessing = true
        setMicIcon("waveform.circle.fill", tint: .systemOrange)
        statusLabel.text = "Feldolgozás…"

        let float32Audio = recorder.stopRecording()
        let payload = NetworkPayload(
            pcmInt16Audio: AudioSample.float32ToInt16(float32Audio),
            sampleRate: Int(AudioRecorder.targetSampleRate),
            textContext: textDocumentProxy.documentContextBeforeInput.map { String($0.suffix(500)) },
            languageHint: nil
        )

        if multipeer.isConnected {
            multipeer.send(payload: payload) { [weak self] result in
                DispatchQueue.main.async { self?.handleResult(result, payload: payload) }
            }
        } else {
            fallbackToCloudOrFail(payload: payload)
        }
    }

    private func handleResult(_ result: Result<String, TalkodeNetError>, payload: NetworkPayload) {
        switch result {
        case .success(let text):
            finish(with: text)
        case .failure(let error):
            // Mac-hiba után még megpróbálhatjuk a felhőt, ha be van állítva
            if case .macError = error {
                finish(error: error.localizedDescription)
            } else {
                fallbackToCloudOrFail(payload: payload, macError: error)
            }
        }
    }

    private func fallbackToCloudOrFail(payload: NetworkPayload, macError: TalkodeNetError? = nil) {
        guard CloudFallbackManager.isConfigured else {
            finish(error: macError?.localizedDescription
                   ?? "Nincs Mac a közelben — használd a Talkode app önálló diktálását")
            return
        }
        statusLabel.text = "Felhő-fallback…"
        Task {
            do {
                let text = try await cloud.transcribeAndClean(
                    pcmInt16: payload.pcmInt16Audio,
                    sampleRate: payload.sampleRate,
                    textContext: payload.textContext)
                await MainActor.run { self.finish(with: text) }
            } catch {
                await MainActor.run { self.finish(error: error.localizedDescription) }
            }
        }
    }

    // MARK: Befejezés

    private func finish(with text: String) {
        isProcessing = false
        setMicIcon("mic.circle.fill", tint: .systemBlue)
        let cleaned = OutputSanitizer.clean(text)
        if cleaned.isEmpty {
            statusLabel.text = "Nem észleltem beszédet"
        } else {
            textDocumentProxy.insertText(cleaned)
            statusLabel.text = "Beillesztve ✓"
        }
    }

    private func finish(error: String) {
        isProcessing = false
        setMicIcon("mic.circle.fill", tint: .systemBlue)
        statusLabel.text = error
    }

    private func setMicIcon(_ name: String, tint: UIColor) {
        micButton.setImage(UIImage(systemName: name,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 56)),
                           for: .normal)
        micButton.tintColor = tint
    }
}
