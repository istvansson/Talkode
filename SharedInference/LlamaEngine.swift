import Foundation
import llama

/// Beágyazott llama.cpp motor — az Ollamát váltja ki, így a felhasználónak
/// SEMMILYEN külső szoftvert nem kell telepítenie. A GGUF modell in-process
/// fut, teljes Metal-gyorsítással.
///
/// Targetek: Mac app + iOS fő app (a billentyűzet-kiterjesztés NEM — kevés a
/// memóriakerete). iPhone-on a kisebb (1.5B) modellt használjuk.
///
/// MEGJEGYZÉS: a llama.cpp C API-ja gyorsan változik. Ez a kód a 2025 utáni,
/// xcframework-es API-ra épül (llama_model_load_from_file, llama_model_get_vocab,
/// llama_init_from_model, llama_sampler_chain_*). Ha a te llama.xcframework-
/// verziód átnevezett pár függvényt, a fordító pontosan megmutatja, mit igazíts.
final class LlamaEngine: @unchecked Sendable {

    enum LlamaError: LocalizedError {
        case modelLoadFailed(String)
        case contextCreationFailed
        case tokenizationFailed
        case decodeFailed

        var errorDescription: String? {
            switch self {
            case .modelLoadFailed(let name): return "Nem sikerült betölteni az LLM modellt: \(name)"
            case .contextCreationFailed: return "Nem sikerült létrehozni a llama kontextust."
            case .tokenizationFailed: return "A prompt tokenizálása meghiúsult."
            case .decodeFailed: return "A llama dekódolás meghiúsult."
            }
        }
    }

    /// Szálbiztos megszakítás-jelző a stream lezárásához
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private nonisolated(unsafe) var cancelled = false
        nonisolated func cancel() { lock.withLock { cancelled = true } }
        nonisolated var isCancelled: Bool { lock.withLock { cancelled } }
    }

    nonisolated(unsafe) private var model: OpaquePointer?
    nonisolated(unsafe) private var vocab: OpaquePointer?

    /// A generálás nem reentráns — soros queue-n fut
    private let queue = DispatchQueue(label: "com.sajat.Talkode.llama", qos: .userInitiated)

    private let contextLength: Int32
    private let maxNewTokens: Int32
    private let batchSize: Int32 = 512

    nonisolated init(modelURL: URL, contextLength: Int32 = 4096, maxNewTokens: Int32 = 2048) throws {
        llama_backend_init()

        var mparams = llama_model_default_params()
        mparams.n_gpu_layers = 99 // teljes Metal offload

        guard let model = llama_model_load_from_file(modelURL.path, mparams) else {
            throw LlamaError.modelLoadFailed(modelURL.lastPathComponent)
        }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            throw LlamaError.modelLoadFailed(modelURL.lastPathComponent)
        }
        self.model = model
        self.vocab = vocab
        self.contextLength = contextLength
        self.maxNewTokens = maxNewTokens
    }

    deinit {
        if let model { llama_model_free(model) }
        llama_backend_free()
    }

    /// Token-streamelő generálás. A Qwen ChatML-sablonját használja.
    func generate(system: String, user: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let cancelFlag = CancellationFlag()
            continuation.onTermination = { _ in cancelFlag.cancel() }

            queue.async { [weak self] in
                guard let self else { continuation.finish(); return }
                do {
                    try self.runGeneration(system: system, user: user, cancelFlag: cancelFlag) { piece in
                        continuation.yield(piece)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    // MARK: Belső generálási ciklus

    private func runGeneration(system: String,
                               user: String,
                               cancelFlag: CancellationFlag,
                               yield: (String) -> Void) throws {
        guard let model, let vocab else { throw LlamaError.modelLoadFailed("nincs modell") }

        // Qwen2.5 / ChatML sablon
        let prompt = "<|im_start|>system\n\(system)<|im_end|>\n"
                   + "<|im_start|>user\n\(user)<|im_end|>\n"
                   + "<|im_start|>assistant\n"

        // Tokenizálás (parse_special: true, hogy az <|im_start|> speciális tokenné váljon)
        let utf8Len = Int32(prompt.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Len) + 32)
        let nTokens = prompt.withCString { cstr in
            llama_tokenize(vocab, cstr, utf8Len, &tokens, Int32(tokens.count), true, true)
        }
        guard nTokens > 0 else { throw LlamaError.tokenizationFailed }
        tokens.removeSubrange(Int(nTokens)...)

        // Kontextus KÉRÉSENKÉNT — a KV-cache-törlő API verziónként változik,
        // az újralétrehozás viszont stabil és a modellbetöltéshez képest olcsó
        var cparams = llama_context_default_params()
        cparams.n_ctx = UInt32(contextLength)
        cparams.n_batch = UInt32(batchSize)
        let threads = Int32(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        cparams.n_threads = threads
        cparams.n_threads_batch = threads

        guard let ctx = llama_init_from_model(model, cparams) else {
            throw LlamaError.contextCreationFailed
        }
        defer { llama_free(ctx) }

        // Determinisztikus (greedy) mintavételezés — kódhoz ez kell
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaError.contextCreationFailed
        }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        // Prompt betáplálása batch-enként
        var position = 0
        while position < tokens.count {
            if cancelFlag.isCancelled { return }
            let chunk = min(Int(batchSize), tokens.count - position)
            let rc = tokens.withUnsafeMutableBufferPointer { buf -> Int32 in
                let batch = llama_batch_get_one(buf.baseAddress! + position, Int32(chunk))
                return llama_decode(ctx, batch)
            }
            guard rc == 0 else { throw LlamaError.decodeFailed }
            position += chunk
        }

        // Token-streamelés — a darabok lehetnek fél-UTF8 bájtok, ezért pufferelünk
        var utf8Buffer = [UInt8]()
        var generated: Int32 = 0
        var newToken = llama_sampler_sample(sampler, ctx, -1)

        while generated < maxNewTokens {
            if cancelFlag.isCancelled { break }
            if llama_vocab_is_eog(vocab, newToken) { break }

            appendPiece(of: newToken, vocab: vocab, to: &utf8Buffer)
            if let out = drainValidUTF8(&utf8Buffer), !out.isEmpty {
                yield(out)
            }

            var token = newToken
            let rc = withUnsafeMutablePointer(to: &token) { ptr in
                llama_decode(ctx, llama_batch_get_one(ptr, 1))
            }
            guard rc == 0 else { throw LlamaError.decodeFailed }

            newToken = llama_sampler_sample(sampler, ctx, -1)
            generated += 1
        }

        // Maradék (teljes) bájtok kiürítése
        if !utf8Buffer.isEmpty, let rest = String(bytes: utf8Buffer, encoding: .utf8) {
            yield(rest)
        }
    }

    private func appendPiece(of token: llama_token, vocab: OpaquePointer, to buffer: inout [UInt8]) {
        var pieceBuf = [CChar](repeating: 0, count: 256)
        let n = llama_token_to_piece(vocab, token, &pieceBuf, Int32(pieceBuf.count), 0, false)
        guard n > 0 else { return }
        for i in 0..<Int(n) {
            buffer.append(UInt8(bitPattern: pieceBuf[i]))
        }
    }

    /// A puffer leghosszabb TELJES UTF-8 prefixét adja vissza; a csonka
    /// többbájtos szekvencia végét visszatartja a következő tokenig.
    private func drainValidUTF8(_ buffer: inout [UInt8]) -> String? {
        guard !buffer.isEmpty else { return nil }

        var validEnd = buffer.count
        var index = buffer.count - 1
        var trailingSeen = 0

        while index >= 0 && trailingSeen < 4 {
            let byte = buffer[index]
            if byte & 0b1000_0000 == 0 { break }              // ASCII → minden teljes
            if byte & 0b1100_0000 == 0b1100_0000 {            // kezdőbájt
                let expected: Int
                if byte & 0b1111_1000 == 0b1111_0000 { expected = 4 }
                else if byte & 0b1111_0000 == 0b1110_0000 { expected = 3 }
                else { expected = 2 }
                if buffer.count - index < expected { validEnd = index } // csonka → visszatartjuk
                break
            }
            trailingSeen += 1                                  // folytatóbájt
            index -= 1
        }

        guard validEnd > 0 else { return nil }
        let out = String(bytes: buffer[0..<validEnd], encoding: .utf8)
        buffer.removeFirst(validEnd)
        return out
    }
}
