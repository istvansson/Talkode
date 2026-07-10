import Foundation

/// A teljes helyi pipeline: hang → Whisper → PromptBuilder → LlamaEngine → token-stream.
/// Nulla hálózat, nulla külső folyamat.
@MainActor
final class InferenceEngine: @unchecked Sendable {
    private let transcriber: any TranscriberEngine
    private let liveTranscriber: (any TranscriberEngine)?
    private let llm: LlamaEngine

    init(transcriber: any TranscriberEngine,
         liveTranscriber: (any TranscriberEngine)? = nil,
         llm: LlamaEngine) {
        self.transcriber = transcriber
        self.liveTranscriber = liveTranscriber
        self.llm = llm
    }

    func processAudioStream(pcmFloat32: Data,
                            context: DictationContext,
                            mode: DictationMode = .auto) async throws -> AsyncThrowingStream<String, Error> {
        try await processAudioStream(samples: AudioSample.float32DataToFloatArray(pcmFloat32),
                                     context: context,
                                     mode: mode)
    }

    func processAudioStream(samples: [Float],
                            context: DictationContext,
                            mode: DictationMode = .auto) async throws -> AsyncThrowingStream<String, Error> {
        let (rawText, detectedLanguage) = try await transcriber.transcribe(samples: samples,
                                                                           languageHint: nil)
        guard !rawText.isEmpty else {
            return AsyncThrowingStream { $0.finish() }
        }

        let prompt = PromptBuilder.build(rawText: rawText,
                                         activeApp: context.activeApp,
                                         clipboardText: context.clipboardText,
                                         language: detectedLanguage,
                                         selectedCode: context.selectedCode,
                                         mode: mode)

        // Ollama HTTP helyett: in-process llama.cpp
        return llm.generate(system: prompt.system, user: prompt.user)
    }

    /// Élő előnézet — a hívó már csúszóablakot ad át. Külön kis modellel
    /// (Base/Tiny — Beállításokban választható) fut, ha telepítve van;
    /// anélkül a fő modellt használja.
    func processLiveAudio(pcmFloat32: Data) async throws -> String {
        let samples = AudioSample.float32DataToFloatArray(pcmFloat32)
        let engine = liveTranscriber ?? transcriber
        let (raw, _) = try await engine.transcribe(samples: samples, languageHint: nil)
        return raw
    }
}
