import Foundation

/// A kis helyi modellek a tiltás ellenére is rendszeresen Markdown-kerítésbe
/// (``` ... ```) csomagolják a választ. Beillesztés előtt EZ MINDIG lefut —
/// a prompt-szabály önmagában nem elég.
enum OutputSanitizer {

    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Teljes választ körbeölelő fence: ```lang\n ... \n```
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            } else {
                text = String(text.dropFirst(3))
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Idézőjelbe csomagolt sima szöveg kibontása (kódot nem bántunk)
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 {
            let inner = String(text.dropFirst().dropLast())
            if !inner.contains("\"") { text = inner }
        }

        return text
    }
}
