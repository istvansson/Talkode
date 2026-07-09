import Foundation
import Carbon.HIToolbox

/// Globális gyorsbillentyű Carbon RegisterEventHotKey-jel, LENYOMÁS + FELENGEDÉS
/// eseményekkel — ez teszi lehetővé a Wispr Flow-féle kettős módot:
///   • rövid tap  → toggle (indít, következő tap leállít)
///   • nyomva tartás → push-to-talk (felengedésre azonnal feldolgoz)
/// Nem igényel Accessibility jogot, háttérben lévő appként is működik.
final class HotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private let onDown: () -> Void
    private let onUp: () -> Void

    /// Alapértelmezés: ⌃⌥D
    init(keyCode: UInt32 = UInt32(kVK_ANSI_D),
         modifiers: UInt32 = UInt32(controlKey | optionKey),
         onDown: @escaping () -> Void,
         onUp: @escaping () -> Void) {
        self.onDown = onDown
        self.onUp = onUp
        register(keyCode: keyCode, modifiers: modifiers)
    }

    fileprivate func handle(kind: UInt32) {
        DispatchQueue.main.async { [self] in
            if kind == UInt32(kEventHotKeyPressed) { onDown() } else { onUp() }
        }
    }

    private func register(keyCode: UInt32, modifiers: UInt32) {
        let eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            manager.handle(kind: GetEventKind(event))
            return noErr
        }, 2, eventTypes, selfPtr, &eventHandlerRef)

        let hotKeyID = EventHotKeyID(signature: OSType(0x544B4431), id: 1) // 'TKD1'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }
}
