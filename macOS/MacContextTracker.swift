import AppKit
import ApplicationServices

struct DictationContext {
    var activeApp: String? = nil
    var activeAppPID: pid_t? = nil   // visszaaktiváláshoz, ha közben appot vált a user
    var clipboardText: String? = nil
    var selectedCode: String? = nil
}

@MainActor
final class MacContextTracker {

    func getCurrentContext() async -> DictationContext {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let selected = await copySelectedTextPreservingClipboard()
        let clipboard = readClipboard() // a snapshot-visszaállítás UTÁN → az eredeti tartalom
        return DictationContext(activeApp: frontmost?.localizedName,
                                activeAppPID: frontmost?.processIdentifier,
                                clipboardText: clipboard,
                                selectedCode: selected)
    }

    // MARK: Kijelölt szöveg (Cmd+C szimuláció)

    private func copySelectedTextPreservingClipboard() async -> String? {
        guard AXIsProcessTrusted() else { return nil }

        let pb = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pb)
        let originalChangeCount = pb.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let cDown = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true)  // 'C'
        let cUp = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false)
        cDown?.flags = .maskCommand
        cUp?.flags = .maskCommand
        cDown?.post(tap: .cghidEventTap)
        cUp?.post(tap: .cghidEventTap)

        // changeCount-polling max. 500 ms-ig — lassabb appoknál is működik, és
        // nincs fals negatív akkor sem, ha ugyanaz a szöveg volt a vágólapon
        var copied: String?
        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            if pb.changeCount != originalChangeCount {
                copied = pb.string(forType: .string)
                break
            }
        }

        // Teljes (minden típusra kiterjedő) visszaállítás
        if pb.changeCount != originalChangeCount {
            snapshot.restore(to: pb)
        }

        guard let copied, !copied.isEmpty else { return nil }
        return copied
    }

    // MARK: Vágólap-olvasás

    private func readClipboard() -> String? {
        let pb = NSPasteboard.general

        // Jelszókezelők (1Password, Bitwarden...) által jelölt tartalmat kihagyjuk
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        if pb.availableType(from: [concealedType]) != nil { return nil }

        guard let clipboardString = pb.string(forType: .string),
              !clipboardString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let maxLength = 2000
        return clipboardString.count > maxLength
            ? String(clipboardString.prefix(maxLength)) + "... [csonkolva]"
            : clipboardString
    }
}
