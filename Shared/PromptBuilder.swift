import Foundation

/// System + user szétválasztva: a helyi LLM ChatML-sablonja és a felhő
/// chat-API-ja is így várja.
struct LLMPrompt {
    let system: String
    let user: String
}

/// Diktálási profilok — a Wispr Flow / Superwhisper "modes" megfelelője.
enum DictationMode: String, CaseIterable, Identifiable {
    case auto      // aktív app alapján dönt (IDE → kód, egyébként tiszta szöveg)
    case code      // mindig kód-kimenet
    case plain     // nyelvtani tisztítás
    case email     // udvarias, bekezdésekre tagolt e-mail törzs
    case commit    // Conventional Commits üzenet (angolul)

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Automatikus"
        case .code: return "Kód"
        case .plain: return "Tiszta szöveg"
        case .email: return "E-mail"
        case .commit: return "Commit-üzenet"
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "wand.and.stars"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .plain: return "text.alignleft"
        case .email: return "envelope"
        case .commit: return "arrow.triangle.branch"
        }
    }
}

struct PromptBuilder {
    static let developerApps: Set<String> = [
        "Xcode", "Visual Studio Code", "Code", "RustRover", "Cursor",
        "IntelliJ IDEA", "Terminal", "iTerm2", "Warp", "Zed"
    ]

    /// A feloldott mód kód-e? A streaming-beillesztés döntése is erre épül:
    /// kódnál marad az atomikus paste (auto-indent!), szövegnél mehet a
    /// token-szintű élő gépelés.
    static func isCodeContext(activeApp: String?, mode: DictationMode) -> Bool {
        switch mode {
        case .code: return true
        case .auto: return developerApps.contains(activeApp ?? "")
        default: return false
        }
    }

    /// A meta-instrukciók ANGOLUL mennek (a kis modellek az angol utasításokat
    /// követik megbízhatóan), a kimenet nyelvét a Whisper nyelvdetektálása vezérli.
    static func build(rawText: String,
                      activeApp: String?,
                      clipboardText: String?,
                      language: String? = nil,
                      selectedCode: String? = nil,
                      mode: DictationMode = .auto) -> LLMPrompt {

        let langName = displayName(for: language ?? "hu")

        // KÓD ÁG (mode == .code, vagy auto + fejlesztői app)
        if isCodeContext(activeApp: activeApp, mode: mode) {
            let rules = """
            STRICT RULES:
            1. Output ONLY raw source code.
            2. NEVER wrap the output in Markdown code fences (```).
            3. No explanation, greeting or commentary of any kind.
            4. Preserve the original indentation style.
            5. Keep identifiers in English; write comments and user-facing strings in \(langName).
            """

            if let code = selectedCode, !code.isEmpty {
                let system = """
                You are a precise coding assistant inside a dictation tool. \
                Modify or refactor the given code according to the user's spoken request.

                \(rules)
                """
                let user = """
                ORIGINAL CODE:
                \(code)

                USER REQUEST (spoken, \(langName)):
                "\(rawText)"
                """
                return LLMPrompt(system: system, user: user)
            }

            let system = """
            You are a precise coding assistant inside a dictation tool. \
            Generate new code from the user's spoken intent.

            \(rules)
            """
            var user = "USER REQUEST (spoken, \(langName)):\n\"\(rawText)\""
            if let clip = clipboardText, !clip.isEmpty {
                user += "\n\nBACKGROUND CONTEXT (CLIPBOARD):\n\(clip)"
            }
            return LLMPrompt(system: system, user: user)
        }

        // SZÖVEGES ÁGAK
        switch mode {
        case .email:
            let system = """
            Rewrite the dictated text as a clear, polite e-mail body in \(langName). \
            Fix grammar and structure it into short paragraphs. Keep the meaning exactly — \
            do not invent facts, names or details that were not dictated. \
            Output only the e-mail text: no subject line, no quotes, no commentary.
            """
            return LLMPrompt(system: system, user: rawText)

        case .commit:
            let system = """
            Convert the dictated description into a Conventional Commits message in English. \
            Format: "type(scope): imperative summary" — the first line must be at most \
            72 characters. Add an empty line and a short body only if the description \
            contains extra detail. Pick the type (feat, fix, refactor, docs, chore, test) \
            from the description. Output only the commit message, nothing else.
            """
            return LLMPrompt(system: system, user: rawText)

        default: // .plain, illetve .auto nem-fejlesztői appban
            let system = """
            Fix the grammar and punctuation of the dictated text. \
            Keep it in \(langName). Output only the corrected text — no quotes, no commentary.
            """
            return LLMPrompt(system: system, user: rawText)
        }
    }

    private static func displayName(for code: String) -> String {
        switch code.prefix(2) {
        case "hu": return "Hungarian"
        case "de": return "German"
        case "en": return "English"
        case "fr": return "French"
        case "es": return "Spanish"
        case "it": return "Italian"
        case "pt": return "Portuguese"
        case "nl": return "Dutch"
        case "pl": return "Polish"
        case "cs": return "Czech"
        case "sk": return "Slovak"
        case "ro": return "Romanian"
        case "ru": return "Russian"
        case "uk": return "Ukrainian"
        case "ja": return "Japanese"
        case "zh": return "Chinese"
        case "ko": return "Korean"
        case "ar": return "Arabic"
        case "tr": return "Turkish"
        case "sv": return "Swedish"
        case "da": return "Danish"
        case "fi": return "Finnish"
        case "nb": return "Norwegian"
        default: return "the same language as the input"
        }
    }
}
