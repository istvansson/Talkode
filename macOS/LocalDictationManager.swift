import Foundation
import Combine
import AppKit
import OSLog

@MainActor
final class LocalDictationManager: ObservableObject {
    private let logger = Logger(subsystem: "com.sajat.Talkode", category: "LocalDictationManager")
    private let recorder = AudioRecorder()
    private let contextTracker = MacContextTracker()
    private let inserter = TextInserter()
    private let engine: InferenceEngine

    @Published var isRecording = false
    @Published var statusMessage = "Készen áll"
    @Published var liveText = ""

    /// Auto-Enter csak chat-appokban, TERMINÁLBAN SOHA — egy félrehallott parancs
    /// automatikus futtatása visszafordíthatatlan kárt okozhat.
    let autoSendChatApps: Set<String> = ["Slack", "Discord"]

    private var isInferencingLive = false
    private var generationTask: Task<Void, Never>?
    private var capturedContext: DictationContext?

    // Push-to-talk vs. toggle megkülönböztetés
    private var pressStartedAt: Date?
    private var startedByCurrentPress = false
    private let pushToTalkThreshold: TimeInterval = 0.35
    private var isHotkeyHeld = false

    init(engine: InferenceEngine) {
        self.engine = engine

        recorder.onMaxDurationReached = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.statusMessage = "Elérted az időlimitet"
                self.stopAndProcess()
            }
        }

        // VAD: beszéd utáni csendre automatikus stop — de nyomva tartott
        // gomb (push-to-talk) alatt a felhasználóé az irányítás
        recorder.onSilenceAutoStop = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRecording, !self.isHotkeyHeld else { return }
                self.stopAndProcess()
            }
        }
    }

    // MARK: Hotkey: rövid tap = toggle, nyomva tartás = push-to-talk

    func hotkeyDown() {
        pressStartedAt = Date()
        isHotkeyHeld = true

        if isRecording {
            startedByCurrentPress = false // ez a leállító tap lesz (felengedéskor)
        } else if let task = generationTask, !task.isCancelled {
            startedByCurrentPress = false
            cancelGeneration()
        } else {
            startedByCurrentPress = true
            startRecording()
        }
    }

    func hotkeyUp() {
        isHotkeyHeld = false
        let held = pressStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        pressStartedAt = nil

        guard isRecording else { return }

        if startedByCurrentPress {
            // Nyomva tartás → push-to-talk: felengedésre feldolgozunk.
            // Rövid tap → toggle mód: a felvétel megy tovább.
            if held >= pushToTalkThreshold { stopAndProcess() }
        } else {
            // Második tap (bármilyen hosszú) leállít
            stopAndProcess()
        }
    }

    /// Menüből hívható egyszerű toggle
    func toggleDictation() {
        if isRecording {
            stopAndProcess()
        } else if let task = generationTask, !task.isCancelled {
            cancelGeneration()
        } else {
            startRecording()
        }
    }

    private func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        statusMessage = "Megszakítva"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { HUDWindowManager.shared.hideHUD() }
    }

    // MARK: Felvétel

    private func startRecording() {
        Task {
            guard PermissionsManager.requestAccessibilityIfNeeded() else {
                showTransientStatus("Adj Kisegítő lehetőségek jogot a Talkode-nak", hideAfter: 3.0)
                PermissionsManager.openAccessibilitySettings()
                return
            }
            guard await PermissionsManager.requestMicrophoneAccess() else {
                showTransientStatus("Nincs mikrofonengedély", hideAfter: 2.5)
                return
            }

            generationTask?.cancel()
            generationTask = nil
            liveText = ""
            statusMessage = "Kontextus olvasása..."

            capturedContext = await contextTracker.getCurrentContext()

            // Aktuális beállítások alkalmazása
            recorder.vadEnabled = TalkodeSettings.vadEnabled
            recorder.vadSilenceSeconds = TalkodeSettings.vadSilenceSeconds
            recorder.onLiveBufferUpdate = TalkodeSettings.livePreviewEnabled
                ? { [weak self] windowData in
                    Task { @MainActor in self?.processLiveChunk(windowData) }
                  }
                : nil

            do {
                try recorder.startRecording()
                isRecording = true
                let mode = TalkodeSettings.dictationMode
                statusMessage = mode == .auto ? "Hallgatom..." : "Hallgatom... (\(mode.displayName))"
                HUDWindowManager.shared.showHUD(manager: self)
            } catch {
                showTransientStatus("Mikrofonhiba: \(error.localizedDescription)", hideAfter: 2.5)
            }
        }
    }

    private func processLiveChunk(_ windowData: Data) {
        guard isRecording, !isInferencingLive else { return }
        isInferencingLive = true
        Task {
            defer { isInferencingLive = false }
            do {
                let text = try await engine.processLiveAudio(pcmFloat32: windowData)
                if isRecording, !text.isEmpty { liveText = text }
            } catch {
                // Az élő előnézet hibája nem kritikus
            }
        }
    }

    // MARK: Feldolgozás + beillesztés

    private func stopAndProcess() {
        isRecording = false
        statusMessage = "Feldolgozás..."
        liveText = ""

        let audioData = recorder.stopRecording()
        let activeContext = capturedContext ?? DictationContext()
        let mode = TalkodeSettings.dictationMode

        // Kódnál marad az atomikus paste (auto-indent!), szövegnél élő gépelés
        let isCode = PromptBuilder.isCodeContext(activeApp: activeContext.activeApp, mode: mode)
        let useStreamingInsert = TalkodeSettings.streamingInsertEnabled && !isCode

        generationTask = Task {
            do {
                let stream = try await engine.processAudioStream(pcmFloat32: audioData,
                                                                 context: activeContext,
                                                                 mode: mode)
                var fullText = ""

                if useStreamingInsert {
                    // ÉLŐ GÉPELÉS: a tokenek azonnal a cél-appba íródnak
                    await inserter.prepareForStreaming(targetPID: activeContext.activeAppPID)
                    statusMessage = "Élő beillesztés..."
                    let sanitizer = StreamingSanitizer()
                    for try await token in stream {
                        if Task.isCancelled { break }
                        fullText += token
                        let emit = sanitizer.feed(token)
                        if !emit.isEmpty { inserter.typeText(emit) }
                        liveText = fullText
                    }
                    if !Task.isCancelled {
                        let tail = sanitizer.finish()
                        if !tail.isEmpty { inserter.typeText(tail) }
                    }
                } else {
                    for try await token in stream {
                        if Task.isCancelled { break }
                        fullText += token
                        liveText = fullText // a stream a HUD-on követhető
                    }
                }
                guard !Task.isCancelled else { return }

                let cleaned = OutputSanitizer.clean(fullText)
                if cleaned.isEmpty {
                    statusMessage = "Nem észleltem beszédet"
                } else {
                    if !useStreamingInsert {
                        statusMessage = "Beillesztés..."
                        await inserter.insert(cleaned, targetPID: activeContext.activeAppPID)
                    }
                    statusMessage = "Kész!"
                    HistoryStore.shared.add(text: cleaned, mode: mode.rawValue)

                    if TalkodeSettings.autoSendEnabled,
                       let app = activeContext.activeApp,
                       autoSendChatApps.contains(app) {
                        inserter.pressEnter()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { HUDWindowManager.shared.hideHUD() }
            } catch {
                if !Task.isCancelled {
                    statusMessage = "Hiba: \(error.localizedDescription)"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { HUDWindowManager.shared.hideHUD() }
                }
            }
            generationTask = nil
            capturedContext = nil
        }
    }

    private func showTransientStatus(_ message: String, hideAfter seconds: Double) {
        statusMessage = message
        HUDWindowManager.shared.showHUD(manager: self)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { HUDWindowManager.shared.hideHUD() }
    }
}
