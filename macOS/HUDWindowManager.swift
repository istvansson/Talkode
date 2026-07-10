import AppKit
import SwiftUI

@MainActor
final class HUDWindowManager {
    static let shared = HUDWindowManager()
    private var hudPanel: NSPanel?

    func showHUD(manager: LocalDictationManager) {
        if hudPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                styleMask: [.borderless, .nonactivatingPanel], // NEM veszi el a fókuszt
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
            panel.becomesKeyOnlyIfNeeded = true
            panel.contentViewController = NSHostingController(rootView: HUDView(manager: manager))
            self.hudPanel = panel
        }

        if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
            let rect = screen.visibleFrame
            hudPanel?.setFrameOrigin(NSPoint(x: rect.minX + (rect.width - 400) / 2, y: rect.minY + 100))
        }

        hudPanel?.orderFrontRegardless()
        hudPanel?.alphaValue = 0.0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            hudPanel?.animator().alphaValue = 1.0
        }
    }

    func hideHUD() {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            hudPanel?.animator().alphaValue = 0.0
        }, completionHandler: {
            MainActor.assumeIsolated {
                self.hudPanel?.close()
                self.hudPanel = nil
            }
        })
    }
}

struct HUDView: View {
    @ObservedObject var manager: LocalDictationManager

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: manager.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(manager.isRecording ? .red : .primary)
                .symbolEffect(.pulse, options: .repeating, isActive: manager.isRecording)
            VStack(alignment: .leading, spacing: 4) {
                Text(manager.statusMessage).font(.caption).foregroundColor(.secondary)
                if !manager.liveText.isEmpty {
                    // Felvétel közben a csúszóablak miatt az utolsó ~10 mp látszik
                    Text(manager.liveText)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(width: 400, alignment: .leading)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
    }
}
