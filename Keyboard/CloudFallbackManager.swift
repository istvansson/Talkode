import Foundation

/// OPCIONÁLIS, fizetős felhő-fallback (OpenAI Whisper API + gpt-4o-mini).
/// Csak akkor aktív, ha a felhasználó a fő appban megadta a SAJÁT API-kulcsát.
///
/// ŐSZINTE KORLÁT: a PII-maszkolás csak a szöveges LLM-lépést védi — a NYERS
/// HANGFELVÉTEL a transzkripcióhoz változatlanul kimegy az OpenAI-hoz.
/// Akinek ez nem fér bele, egyszerűen ne adjon meg kulcsot: akkor a billentyűzet
/// kizárólag a Mac-relét használja, és minden helyben marad.
final class CloudFallbackManager {

    static var isConfigured: Bool {
        !(KeychainHelper.load(key: "openAIKey") ?? "").isEmpty
    }

    enum CloudError: LocalizedError {
        case noKey, requestFailed(String)
        var errorDescription: String? {
            switch self {
            case .noKey: return "Nincs OpenAI API-kulcs beállítva."
            case .requestFailed(let message): return "Felhő-hiba: \(message)"
            }
        }
    }

    func transcribeAndClean(pcmInt16: Data, sampleRate: Int,
                            textContext: String?) async throws -> String {
        guard let key = KeychainHelper.load(key: "openAIKey"), !key.isEmpty else {
            throw CloudError.noKey
        }

        let wav = Self.makeWav(pcmInt16: pcmInt16, sampleRate: sampleRate)
        let rawText = try await transcribe(wav: wav, apiKey: key)
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }

        // PII-maszkolás a szöveges lépés előtt
        let masked = PIIMasker.mask(rawText)
        let prompt = PromptBuilder.build(rawText: masked.text,
                                         activeApp: nil,
                                         clipboardText: textContext)
        let cleaned = try await chat(prompt: prompt, apiKey: key)
        return PIIMasker.unmask(OutputSanitizer.clean(cleaned), tokens: masked.tokens)
    }

    // MARK: Whisper API (multipart)

    private func transcribe(wav: Data, apiKey: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let boundary = "TalkodeBoundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", "whisper-1")
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CloudError.requestFailed(String(data: data, encoding: .utf8) ?? "ismeretlen")
        }
        struct WhisperResponse: Decodable { let text: String }
        return try JSONDecoder().decode(WhisperResponse.self, from: data).text
    }

    // MARK: Chat API

    private func chat(prompt: LLMPrompt, apiKey: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "model": "gpt-4o-mini",
            "temperature": 0,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CloudError.requestFailed(String(data: data, encoding: .utf8) ?? "ismeretlen")
        }

        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
            }
            let choices: [Choice]
        }
        return try JSONDecoder().decode(ChatResponse.self, from: data).choices.first?.message.content ?? ""
    }

    // MARK: WAV fejléc (16 bit PCM, mono)

    static func makeWav(pcmInt16: Data, sampleRate: Int) -> Data {
        let byteRate = sampleRate * 2
        let dataSize = pcmInt16.count
        var header = Data()

        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }

        header.append("RIFF".data(using: .ascii)!)
        append(UInt32(36 + dataSize))
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        append(16)                       // PCM fejléc mérete
        append16(1)                      // PCM formátum
        append16(1)                      // mono
        append(UInt32(sampleRate))
        append(UInt32(byteRate))
        append16(2)                      // block align
        append16(16)                     // bits per sample
        header.append("data".data(using: .ascii)!)
        append(UInt32(dataSize))

        return header + pcmInt16
    }
}

// MARK: - PII-maszkolás (csak a szöveges LLM-lépéshez)

enum PIIMasker {
    struct Masked {
        let text: String
        let tokens: [String: String]  // placeholder → eredeti
    }

    static func mask(_ input: String) -> Masked {
        var text = input
        var tokens: [String: String] = [:]
        var counter = 0

        let patterns = [
            "[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}",   // e-mail
            "\\+?[0-9][0-9 ()/-]{7,}[0-9]"                        // telefonszám
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                counter += 1
                let placeholder = "[PII_\(counter)]"
                tokens[placeholder] = String(text[range])
                text.replaceSubrange(range, with: placeholder)
            }
        }
        return Masked(text: text, tokens: tokens)
    }

    static func unmask(_ input: String, tokens: [String: String]) -> String {
        var text = input
        for (placeholder, original) in tokens {
            text = text.replacingOccurrences(of: placeholder, with: original)
        }
        return text
    }
}
