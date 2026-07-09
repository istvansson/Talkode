import Foundation
import AppKit
import AVFoundation
import ApplicationServices

@MainActor
enum PermissionsManager {

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Rendszerprompttal együtt kéri az Accessibility (Kisegítő lehetőségek) jogot —
    /// enélkül a CGEvent-posztolás (Cmd+C, Cmd+V) csendben a semmibe megy.
    @discardableResult
    static func requestAccessibilityIfNeeded() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
