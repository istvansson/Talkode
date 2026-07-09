import AppKit
import ApplicationServices

/// Kétféle beillesztés:
///  • insert() — atomikus ghost-paste (vágólap + Cmd+V) — KÓDHOZ. Az IDE-k
///    auto-indentje a gépelt kódot szétverné; a paste-et literálisan kezelik,
///    és a kijelölt régi kódot atomikusan cseréli.
///  • typeText() — token-szintű élő gépelés CGEvent-unicode-dal — SZÖVEGHEZ
///    (tiszta szöveg / e-mail / chat): a mondat a szemed előtt épül, és a
///    vágólaphoz hozzá sem nyúl.
@MainActor
final class TextInserter {

    // MARK: Atomikus paste (kód-módok)

    func insert(_ text: String, targetPID: pid_t? = nil) async {
        guard AXIsProcessTrusted() else { return }
        await activateTarget(targetPID)

        let pb = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pb)

        pb.clearContents()
        pb.setString(text, forType: .string)

        try? await Task.sleep(nanoseconds: 50_000_000) // a cél-app lássa az új tartalmat

        let source = CGEventSource(stateID: .combinedSessionState)
        let vDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true) // 'V'
        let vUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        vDown?.flags = .maskCommand
        vUp?.flags = .maskCommand
        vDown?.post(tap: .cghidEventTap)
        vUp?.post(tap: .cghidEventTap)

        // Megvárjuk a paste-et, majd visszaállítjuk az eredeti vágólapot
        try? await Task.sleep(nanoseconds: 300_000_000)
        snapshot.restore(to: pb)
    }

    // MARK: Élő gépelés (szöveg-módok)

    /// Streaming beillesztés előtt EGYSZER hívandó: visszaaktiválja a cél-appot,
    /// hogy a CGEventek a jó helyre érkezzenek.
    func prepareForStreaming(targetPID: pid_t?) async {
        guard AXIsProcessTrusted() else { return }
        await activateTarget(targetPID)
    }

    /// Unicode-szöveg "begépelése" CGEventtel — vágólap nélkül.
    /// A keyboardSetUnicodeString eseményenként ~20 UTF-16 egységet visz
    /// megbízhatóan, ezért darabolunk.
    func typeText(_ text: String) {
        guard AXIsProcessTrusted(), !text.isEmpty else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        let utf16 = Array(text.utf16)
        var index = 0
        while index < utf16.count {
            let end = min(index + 20, utf16.count)
            var chunk = Array(utf16[index..<end])
            chunk.withUnsafeMutableBufferPointer { buffer in
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
                down?.keyboardSetUnicodeString(stringLength: buffer.count,
                                               unicodeString: buffer.baseAddress)
                down?.post(tap: .cghidEventTap)
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                up?.post(tap: .cghidEventTap)
            }
            index = end
        }
    }

    func pressEnter() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true) // Return
        let up = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    // MARK: Közös

    private func activateTarget(_ pid: pid_t?) async {
        if let pid,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isActive {
            app.activate()
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }
}
