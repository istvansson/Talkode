import Foundation

/// Központi, App Group-os beállítások — a Mac app, az iOS app és a billentyűzet
/// (a saját eszközén belül) egységesen innen olvas.
enum TalkodeSettings {

    /// FIGYELEM: cseréld a saját azonosítódra (itt + KeychainHelper + entitlements)
    static let appGroup = "group.com.istvan.Talkode"

    static var defaults: UserDefaults {
        #if os(macOS)
        // macOS-en nincs sandbox, az App Group container nem jön létre → standard defaults
        return .standard
        #else
        return UserDefaults(suiteName: appGroup) ?? .standard
        #endif
    }

    // MARK: Szakszótár (Whisper initial_prompt)

    static let defaultVocabulary = "backend, webdev, Rust, cargo, deployoljuk, aszinkron, API, token, Docker, konténer, Kubernetes, hálózat, Cisco, router, switch, refaktoráljuk, struct, trait, implementáció, SwiftUI, actor, endpoint, commit, merge, CloudKit, StoreKit, Xcode"

    static var customVocabulary: String {
        get { defaults.string(forKey: "customVocabulary") ?? defaultVocabulary }
        set { defaults.set(newValue, forKey: "customVocabulary") }
    }

    // MARK: Diktálási mód (profilok)

    static var dictationMode: DictationMode {
        get { DictationMode(rawValue: defaults.string(forKey: "dictationMode") ?? "") ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: "dictationMode") }
    }

    // MARK: Gyorsbillentyű (szerkeszthető — Carbon kódok)

    /// Alap: kVK_ANSI_D (2)
    static var hotkeyKeyCode: UInt32 {
        get { UInt32(defaults.object(forKey: "hotkeyKeyCode") as? Int ?? 2) }
        set { defaults.set(Int(newValue), forKey: "hotkeyKeyCode") }
    }

    /// Alap: controlKey (4096) + optionKey (2048) = 6144
    static var hotkeyModifiers: UInt32 {
        get { UInt32(defaults.object(forKey: "hotkeyModifiers") as? Int ?? 6144) }
        set { defaults.set(Int(newValue), forKey: "hotkeyModifiers") }
    }

    static var hotkeyDisplay: String {
        get { defaults.string(forKey: "hotkeyDisplay") ?? "⌃⌥D" }
        set { defaults.set(newValue, forKey: "hotkeyDisplay") }
    }

    // MARK: VAD (csend-detektálás → automatikus stop)

    static var vadEnabled: Bool {
        get { defaults.object(forKey: "vadEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "vadEnabled") }
    }

    static var vadSilenceSeconds: Double {
        get { defaults.object(forKey: "vadSilenceSeconds") as? Double ?? 1.6 }
        set { defaults.set(newValue, forKey: "vadSilenceSeconds") }
    }

    // MARK: Viselkedés

    /// Auto-Enter chat-appokban (Slack, Discord). Terminálban SOHA.
    static var autoSendEnabled: Bool {
        get { defaults.object(forKey: "autoSendEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "autoSendEnabled") }
    }

    /// Élő átirat-előnézet a HUD-on
    static var livePreviewEnabled: Bool {
        get { defaults.object(forKey: "livePreviewEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "livePreviewEnabled") }
    }

    /// Token-szintű élő beillesztés szöveg-módokban (kódnál mindig atomikus paste)
    static var streamingInsertEnabled: Bool {
        get { defaults.object(forKey: "streamingInsertEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "streamingInsertEnabled") }
    }

    /// Előzmények mentése lemezre (kikapcsolva: csak memóriában, app-életciklusra)
    static var historyPersistenceEnabled: Bool {
        get { defaults.object(forKey: "historyPersistenceEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "historyPersistenceEnabled") }
    }

    /// iPhone: AI-tisztítás a diktálás után (mini-LLM, kísérleti)
    static var iosCleanupEnabled: Bool {
        get { defaults.object(forKey: "iosCleanupEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "iosCleanupEnabled") }
    }

    // MARK: Modellválasztás (ModelCatalog id-k)

    static var selectedWhisperModelID: String {
        get {
            #if os(macOS)
            return defaults.string(forKey: "whisperModelID") ?? "whisper-large-v3-turbo"
            #else
            return defaults.string(forKey: "whisperModelID") ?? "whisper-small"
            #endif
        }
        set { defaults.set(newValue, forKey: "whisperModelID") }
    }

    static var selectedLLMModelID: String {
        get {
            #if os(macOS)
            return defaults.string(forKey: "llmModelID") ?? "qwen2.5-coder-7b"
            #else
            return defaults.string(forKey: "llmModelID") ?? "qwen2.5-coder-1.5b"
            #endif
        }
        set { defaults.set(newValue, forKey: "llmModelID") }
    }

    /// Mac: az élő előnézet külön kis modellje (base ↔ tiny csere a Beállításokban)
    static var liveModelID: String {
        get { defaults.string(forKey: "liveModelID") ?? "whisper-base" }
        set { defaults.set(newValue, forKey: "liveModelID") }
    }
}
