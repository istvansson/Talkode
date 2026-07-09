import Foundation
import Combine
import SwiftUI
import AVFoundation

/// Önálló, 100%-ban on-device diktálás az iPhone-on (whisper.cpp + Metal),
/// opcionális mini-LLM (Qwen2.5-Coder 1.5B) utómunkával a nyelvtani
/// tisztításhoz / e-mail / commit módhoz. Nem kell hozzá Mac, nem kell
/// internet (a modellek letöltése után), és nem kerül pénzbe.
@MainActor
final class IOSDictationManager: ObservableObject {

    enum Phase: Equatable {
        case needsModel
        case loadingEngine
        case idle
        case recording
        case transcribing
        case cleaning        // mini-LLM utómunka fut
        case failed(String)
    }

    @Published var phase: Phase = .needsModel
    @Published var resultText = ""
    @Published var rawText = ""      // nyers Whisper-átirat (összevethető a tisztítottal)

    private let recorder = AudioRecorder()
    private var transcriber: WhisperTranscriber?
    private var llm: LlamaEngine?    // lustán töltődik, csak ha a tisztítás be van kapcsolva

    var whisperSpec: ModelSpec? { ModelCatalog.spec(id: TalkodeSettings.selectedWhisperModelID) }
    var llmSpec: ModelSpec? { ModelCatalog.spec(id: TalkodeSettings.selectedLLMModelID) }

    init() {
        recorder.onSilenceAutoStop = { [weak self] in
            Task { @MainActor in
                guard let self, self.phase == .recording else { return }
                self.stopAndTranscribe()
            }
        }
        recorder.onMaxDurationReached = { [weak self] in
            Task { @MainActor in
                guard let self, self.phase == .recording else { return }
                self.stopAndTranscribe()
            }
        }
        refresh()
    }

    /// Modell-állapot újraellenőrzése (letöltés vagy modellváltás után)
    func refresh() {
        guard let spec = whisperSpec, ModelManager.isInstalled(spec) else {
            transcriber = nil
            phase = .needsModel
            return
        }
        if transcriber == nil {
            loadEngine(spec: spec)
        } else if phase == .needsModel || phase == .loadingEngine {
            phase = .idle
        }
    }

    /// Whisper-modellváltás a Beállításokból
    func applyModelChange() {
        transcriber = nil
        refresh()
    }

    /// LLM-modellváltásnál vagy a tisztítás kikapcsolásakor (memória felszabadítása)
    func resetLLM() {
        llm = nil
    }

    private func loadEngine(spec: ModelSpec) {
        phase = .loadingEngine
        let url = ModelManager.localURL(for: spec)
        Task {
            do {
                let engine = try await Task.detached(priority: .userInitiated) {
                    try WhisperTranscriber(modelURL: url)
                }.value
                self.transcriber = engine
                self.phase = .idle
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Felvétel

    func toggleRecording() {
        switch phase {
        case .idle:
            start()
        case .recording:
            stopAndTranscribe()
        case .failed:
            phase = transcriber == nil ? .needsModel : .idle
        default:
            break
        }
    }

    private func start() {
        Task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard granted else {
                phase = .failed("Nincs mikrofonengedély — engedélyezd a Beállítások → Adatvédelem alatt.")
                return
            }

            recorder.vadEnabled = TalkodeSettings.vadEnabled
            recorder.vadSilenceSeconds = TalkodeSettings.vadSilenceSeconds

            do {
                try recorder.startRecording()
                resultText = ""
                rawText = ""
                phase = .recording
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func stopAndTranscribe() {
        guard phase == .recording else { return }
        phase = .transcribing
        let audio = recorder.stopRecording()

        Task {
            guard let transcriber else { phase = .needsModel; return }
            do {
                let samples = AudioSample.float32DataToFloatArray(audio)
                let (text, language) = try await transcriber.transcribe(samples: samples)
                rawText = text
                var finalText = text

                // Opcionális mini-LLM utómunka
                if TalkodeSettings.iosCleanupEnabled,
                   !text.isEmpty,
                   let spec = llmSpec, ModelManager.isInstalled(spec) {
                    phase = .cleaning
                    if let cleaned = await runCleanup(on: text, language: language, spec: spec),
                       !cleaned.isEmpty {
                        finalText = cleaned
                    }
                }

                resultText = finalText
                if !finalText.isEmpty {
                    HistoryStore.shared.add(text: finalText, mode: effectiveCleanupMode.rawValue)
                }
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// iPhone-on az auto/kód mód nem értelmezhető → tiszta szövegre esik vissza
    private var effectiveCleanupMode: DictationMode {
        let mode = TalkodeSettings.dictationMode
        return (mode == .auto || mode == .code) ? .plain : mode
    }

    /// Mini-LLM utómunka. Hiba esetén nil → marad a nyers átirat (soha nem blokkol).
    private func runCleanup(on text: String, language: String, spec: ModelSpec) async -> String? {
        do {
            let engine: LlamaEngine
            if let llm {
                engine = llm
            } else {
                let url = ModelManager.localURL(for: spec)
                engine = try await Task.detached(priority: .userInitiated) {
                    // Kisebb kontextus — iPhone-on a memória drága
                    try LlamaEngine(modelURL: url, contextLength: 2048, maxNewTokens: 1024)
                }.value
                llm = engine
            }

            let prompt = PromptBuilder.build(rawText: text,
                                             activeApp: nil,
                                             clipboardText: nil,
                                             language: language,
                                             mode: effectiveCleanupMode)
            var output = ""
            for try await token in engine.generate(system: prompt.system, user: prompt.user) {
                output += token
            }
            return OutputSanitizer.clean(output)
        } catch {
            return nil
        }
    }

    func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
    }
}
