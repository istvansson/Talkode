import Foundation

/// Streamelt LLM-kimenet menet közbeni tisztítása élő beillesztéshez.
///
/// A gond: a Markdown-kerítés (```lang … ```) csak a stream ELEJÉN és VÉGÉN
/// ismerhető fel, élő gépelésnél viszont nem "szedhetjük vissza" a már beírt
/// karaktereket. Megoldás: a nyitó kerítést az első sor végéig visszatartva
/// levágjuk, a végén pedig a backtick/whitespace-gyanús futamot csak a stream
/// lezárásakor engedjük ki (kerítés nélkül).
final class StreamingSanitizer {

    private var pending = ""
    private var atStart = true

    /// Új tokendarab feldolgozása → a most már biztonságosan kiírható rész
    func feed(_ chunk: String) -> String {
        pending += chunk

        if atStart {
            // Vezető whitespace eldobása
            let trimmed = String(pending.drop(while: { $0.isWhitespace }))
            if trimmed.isEmpty { pending = ""; return "" }
            pending = trimmed

            if pending.hasPrefix("```") {
                // Nyitó kerítés: a teljes első sort ("```swift\n") eldobjuk
                if let newline = pending.firstIndex(of: "\n") {
                    pending = String(pending[pending.index(after: newline)...])
                    atStart = false
                } else if pending.count > 80 {
                    atStart = false // gyanúsan hosszú "nyelvcímke" — feladjuk, kiengedjük
                } else {
                    return ""       // várunk a sor végére
                }
            } else if pending.hasPrefix("`") && pending.count < 3 {
                return ""           // 1-2 backtick — még nem eldönthető
            } else {
                atStart = false
            }
            if atStart { return "" }
        }

        // A vég backtick/whitespace-futama lehet záró kerítés kezdete — visszatartjuk
        let holdback = trailingFenceCandidateLength()
        let emitCount = pending.count - holdback
        guard emitCount > 0 else { return "" }

        let out = String(pending.prefix(emitCount))
        pending = String(pending.suffix(holdback))
        return out
    }

    /// A stream lezárásakor: a visszatartott maradék, záró kerítés nélkül
    func finish() -> String {
        var rest = pending
        pending = ""
        while let last = rest.last, last.isWhitespace { rest.removeLast() }
        if rest.hasSuffix("```") {
            rest = String(rest.dropLast(3))
            while let last = rest.last, last.isWhitespace { rest.removeLast() }
        }
        return rest
    }

    private func trailingFenceCandidateLength() -> Int {
        var count = 0
        for character in pending.reversed() {
            guard character == "`" || character.isWhitespace else { break }
            count += 1
            if count >= 12 { break }
        }
        return count
    }
}
