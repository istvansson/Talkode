import Foundation
import whisper

/// Cserélhető STT-motor absztrakció. A Whisper az alapértelmezés; ide
/// csatlakoztatható később pl. egy Parakeet/Moonshine adapter az élő
/// előnézet még kisebb késleltetéséhez (lásd PROJEKT_LEIRAS → roadmap).
protocol TranscriberEngine: AnyObject {
    func transcribe(samples: [Float], languageHint: String?) async throws -> (text: String, language: String)
}

/// whisper.cpp wrapper (Mac + iOS fő app — a Keyboard Extension NEM linkeli,
/// mert a memóriakerete kevés hozzá).
///
/// A whisper.xcframework a whisper.cpp GitHub release-ekből tölthető le
/// előre lefordítva — részletek a TELEPITES.md-ben.
final class WhisperTranscriber: TranscriberEngine, @unchecked Sendable {

    enum TranscriberError: LocalizedError {
        case modelLoadFailed
        case inferenceFailed
        var errorDescription: String? {
            switch self {
            case .modelLoadFailed: return "Nem sikerült betölteni a Whisper modellt."
            case .inferenceFailed: return "A Whisper transzkripció meghiúsult."
            }
        }
    }

    nonisolated(unsafe) private var context: OpaquePointer?

    /// A whisper_full NEM reentráns: minden hívás ezen a soros queue-n fut
    private let queue = DispatchQueue(label: "com.sajat.Talkode.whisper", qos: .userInitiated)

    nonisolated init(modelURL: URL) throws {
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true // Metal (Mac + újabb iPhone-ok)
        context = whisper_init_from_file_with_params(modelURL.path, cparams)
        guard context != nil else { throw TranscriberError.modelLoadFailed }
    }

    deinit {
        if let context { whisper_free(context) }
    }

    /// Aszinkron wrapper — nem blokkolja a hívó actor cooperative threadjét
    func transcribe(samples: [Float], languageHint: String? = nil) async throws -> (text: String, language: String) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: TranscriberError.modelLoadFailed)
                    return
                }
                do {
                    continuation.resume(returning: try self.transcribeSync(samples: samples,
                                                                           languageHint: languageHint))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func transcribeSync(samples: [Float], languageHint: String?) throws -> (text: String, language: String) {
        guard let context else { throw TranscriberError.modelLoadFailed }

        // A Whisper 30 mp-es ablakokkal dolgozik; nagyon rövid inputnál
        // minimum ~1,1 mp-re padolunk, különben szemetet ad vissza
        var input = samples
        let minSamples = Int(AudioRecorder.targetSampleRate * 1.1)
        if input.count < minSamples {
            input.append(contentsOf: [Float](repeating: 0, count: minSamples - input.count))
        }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.suppress_blank = true
        params.n_threads = Int32(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))

        // A felhasználó által szerkeszthető szakszótár (Beállítások fül) —
        // az initial_prompt a felismerést az IT-szleng felé tereli
        let vocabulary = TalkodeSettings.customVocabulary
        let language = languageHint ?? "auto"

        let status: Int32 = vocabulary.withCString { promptPtr in
            language.withCString { langPtr in
                params.initial_prompt = promptPtr
                params.language = langPtr
                return input.withUnsafeBufferPointer { buffer in
                    whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
                }
            }
        }
        guard status == 0 else { throw TranscriberError.inferenceFailed }

        var text = ""
        for i in 0..<whisper_full_n_segments(context) {
            if let cText = whisper_full_get_segment_text(context, i) {
                text += String(cString: cText)
            }
        }

        let langId = whisper_full_lang_id(context)
        let detected: String
        if langId >= 0, let cLang = whisper_lang_str(langId) {
            detected = String(cString: cLang)
        } else {
            detected = "hu"
        }

        return (text.trimmingCharacters(in: .whitespacesAndNewlines), detected)
    }
}
