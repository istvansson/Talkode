import Foundation

/// iPhone → Mac: Int16 PCM megy a dróton (fele akkora, mint a Float32)
struct NetworkPayload: Codable {
    let pcmInt16Audio: Data      // 16 kHz, mono, Int16 little-endian
    let sampleRate: Int
    let textContext: String?     // a kurzor előtti szöveg az iOS billentyűzetből
    let languageHint: String?    // nil → automatikus nyelvfelismerés
}

/// Mac → iPhone: strukturált válasz, hogy a hiba megkülönböztethető legyen
struct NetworkResponse: Codable {
    let text: String
    let errorMessage: String?
}
