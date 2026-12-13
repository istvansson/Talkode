import SwiftUI
import Combine
import MultipeerConnectivity

// MARK: - App belépési pont (menübár-app + vezérlőpult-ablak)

@main
struct TalkodeMacApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        MenuBarExtra {
            TalkodeMenuView(appModel: appModel)
        } label: {
            Image(systemName: appModel.menuBarIcon)
        }
        .menuBarExtraStyle(.window)

        // Vezérlőpult-ablak: induláskor megnyílik, így ELSŐ futásnál is garantáltan
        // van látható felület (LSUIElement mellett nincs Dock-ikon, és a menüsor-ikont
        // notch-os gépen a zsúfolt menüsor el is rejtheti).
        WindowGroup("Talkode", id: "talkode-panel") {
            ControlPanelView(appModel: appModel)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            MacSettingsView(appModel: appModel)
        }
    }
}

// MARK: - Vezérlőpult-ablak (ugyanaz a tartalom, mint a menübár-panel)

struct ControlPanelView: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TalkodeMenuView(appModel: appModel)
            Divider()
            Label("A Talkode a menüsorban él — keresd a mikrofon/letöltés ikont a jobb felső sarokban. Ez az ablak bezárható (⌘W), az app fut tovább; a menüből a »Panel« gombbal nyitható újra.",
                  systemImage: "menubar.arrow.up.rectangle")
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(12)
        }
        .frame(width: 360)
    }
}

// MARK: - Alkalmazás-állapot

@MainActor
final class AppModel: ObservableObject {

    enum State: Equatable {
        case needsModels        // első indítás: modellek letöltése
        case loadingEngines     // Whisper + Qwen betöltése memóriába
        case ready
        case failed(String)
    }

    @Published var state: State = .needsModels
    @Published private(set) var dictation: LocalDictationManager?
    @Published private(set) var multipeer: MultipeerManager?

    let models = ModelManager.shared
    private var hotkey: HotkeyManager?
    private var dictationObserver: AnyCancellable?

    var whisperSpec: ModelSpec? { ModelCatalog.spec(id: TalkodeSettings.selectedWhisperModelID) }
    var llmSpec: ModelSpec? { ModelCatalog.spec(id: TalkodeSettings.selectedLLMModelID) }
    /// Az élő előnézet kis modellje — Base ↔ Tiny a Beállításokban választható
    var liveSpec: ModelSpec { ModelCatalog.spec(id: TalkodeSettings.liveModelID) ?? ModelCatalog.whisperBase }

    var requiredModelsInstalled: Bool {
        guard let w = whisperSpec, let l = llmSpec else { return false }
        return ModelManager.isInstalled(w) && ModelManager.isInstalled(l)
    }

    var menuBarIcon: String {
        switch state {
        case .ready: return dictation?.isRecording == true ? "mic.fill" : "mic"
        case .loadingEngines: return "hourglass"
        case .needsModels: return "arrow.down.circle"
        case .failed: return "mic.slash"
        }
    }

    init() {
        loadEnginesIfPossible()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { [weak self] in
                self?.multipeer?.shutdown()
            }
        }
    }

    /// Modellek megvannak → motorok betöltése háttérszálon (a 7B-s Qwen
    /// betöltése több másodperc, nem blokkolhatja a main threadet)
    func loadEnginesIfPossible() {
        guard requiredModelsInstalled else { state = .needsModels; return }
        guard state != .loadingEngines, state != .ready else { return }
        guard let whisperSpec, let llmSpec else { state = .needsModels; return }

        state = .loadingEngines
        let whisperURL = ModelManager.localURL(for: whisperSpec)
        let llmURL = ModelManager.localURL(for: llmSpec)
        let liveURL = ModelManager.isInstalled(liveSpec) && TalkodeSettings.livePreviewEnabled
            ? ModelManager.localURL(for: liveSpec) : nil

        Task {
            do {
                // Whisper + LLaMA betöltése háttérszálon (időigényes) — @unchecked Sendable ✓
                let (transcriber, live, llm) = try await Task.detached(priority: .userInitiated) {
                    () -> (WhisperTranscriber, WhisperTranscriber?, LlamaEngine) in
                    let transcriber = try WhisperTranscriber(modelURL: whisperURL)
                    let live = liveURL.flatMap { try? WhisperTranscriber(modelURL: $0) }
                    let llm = try LlamaEngine(modelURL: llmURL)
                    return (transcriber, live, llm)
                }.value

                // InferenceEngine init @MainActor-on fut (könnyű, csak referenciákat tárol)
                let engine = InferenceEngine(transcriber: transcriber, liveTranscriber: live, llm: llm)
                let dictation = LocalDictationManager(engine: engine)
                self.dictation = dictation

                // A felvétel-állapot változása frissítse a menübár-ikont is
                self.dictationObserver = dictation.objectWillChange
                    .sink { [weak self] _ in self?.objectWillChange.send() }

                let multipeer = MultipeerManager(engine: engine)
                multipeer.startAdvertising()
                self.multipeer = multipeer

                self.hotkey = self.makeHotkey()
                self.state = .ready
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Kíméletes leállítás: MCSession lebontása, hotkey törlése, majd kilépés
    func quit() {
        multipeer?.shutdown()
        hotkey = nil
        NSApplication.shared.terminate(nil)
    }

    /// Modellváltás után teljes újratöltés
    func reloadEngines() {
        dictationObserver = nil
        dictation = nil
        multipeer?.stopAdvertising()
        multipeer = nil
        hotkey = nil
        state = .needsModels
        loadEnginesIfPossible()
    }

    // MARK: Gyorsbillentyű

    private func makeHotkey() -> HotkeyManager {
        HotkeyManager(keyCode: TalkodeSettings.hotkeyKeyCode,
                      modifiers: TalkodeSettings.hotkeyModifiers,
                      onDown: { [weak self] in self?.dictation?.hotkeyDown() },
                      onUp: { [weak self] in self?.dictation?.hotkeyUp() })
    }

    /// A Beállításokban felvett új kombináció azonnali alkalmazása
    func applyHotkeyFromSettings() {
        guard case .ready = state else { return }
        hotkey = nil          // előbb a régi regisztráció szűnjön meg
        hotkey = makeHotkey()
    }
}

// MARK: - Menübár / panel tartalom

struct TalkodeMenuView: View {
    @ObservedObject var appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "waveform.circle.fill").font(.title2)
                Text("Talkode").font(.headline)
                Spacer()
                if case .ready = appModel.state {
                    Label("Helyi AI", systemImage: "lock.fill")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }

            switch appModel.state {
            case .needsModels:
                ModelSetupSection(appModel: appModel)
            case .loadingEngines:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Motorok betöltése… (~10–30 mp)").font(.caption)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundColor(.red)
                    Button("Újrapróbálás") { appModel.reloadEngines() }
                }
            case .ready:
                readySection
            }

            Divider()

            HStack {
                Button { openWindow(id: "talkode-panel") } label: {
                    Label("Panel", systemImage: "macwindow")
                }
                Spacer()
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Label("Beállítások…", systemImage: "gearshape")
                }
                Spacer()
                Button("Kilépés") { appModel.quit() }
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: 340)
    }

    @ViewBuilder
    private var readySection: some View {
        if let dictation = appModel.dictation {
            ReadyView(dictation: dictation, multipeer: appModel.multipeer)
        }
    }
}

private struct ReadyView: View {
    @ObservedObject var dictation: LocalDictationManager
    let multipeer: MultipeerManager?
    @ObservedObject private var historyStore = HistoryStore.shared
    @State private var mode = TalkodeSettings.dictationMode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(dictation.statusMessage)
                .font(.caption).foregroundColor(.secondary)

            // Mód-profil (Automatikus / Kód / Tiszta szöveg / E-mail / Commit)
            Picker(selection: $mode) {
                ForEach(DictationMode.allCases) { m in
                    Label(m.displayName, systemImage: m.symbol).tag(m)
                }
            } label: {
                Text("Mód")
            }
            .pickerStyle(.menu)
            .onChange(of: mode) { _, newMode in
                TalkodeSettings.dictationMode = newMode
            }

            Button {
                dictation.toggleDictation()
            } label: {
                Label(dictation.isRecording ? "Leállítás és beillesztés" : "Diktálás indítása",
                      systemImage: dictation.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)

            Text("\(TalkodeSettings.hotkeyDisplay) — rövid tap: indít/leállít • nyomva tartás: push-to-talk")
                .font(.caption2).foregroundColor(.secondary)

            if let multipeer {
                PeerStatusView(multipeer: multipeer)
            }

            if !historyStore.entries.isEmpty {
                Divider()
                Text("Előzmények (kattints a másoláshoz)")
                    .font(.caption2).foregroundColor(.secondary)
                ForEach(historyStore.entries.prefix(5)) { entry in
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                    } label: {
                        Text(entry.text)
                            .lineLimit(1).truncationMode(.tail)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

private struct PeerStatusView: View {
    @ObservedObject var multipeer: MultipeerManager

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(multipeer.connectedPeers.isEmpty ? Color.gray : Color.green)
                .frame(width: 8, height: 8)
            Text(multipeer.connectedPeers.isEmpty
                 ? "iPhone: nincs csatlakozva"
                 : "iPhone: \(multipeer.connectedPeers.map(\.displayName).joined(separator: ", "))")
                .font(.caption2).foregroundColor(.secondary)
        }
    }
}

// MARK: - Első indítás: modell-letöltő szekció

struct ModelSetupSection: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var models = ModelManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Első lépés: modellek letöltése")
                .font(.subheadline).bold()
            Text("Egyszeri letöltés, utána minden offline fut.")
                .font(.caption).foregroundColor(.secondary)

            if let whisper = appModel.whisperSpec {
                ModelRow(spec: whisper, title: "Beszédfelismerés") { appModel.loadEnginesIfPossible() }
            }
            if let llm = appModel.llmSpec {
                ModelRow(spec: llm, title: "Kód/szöveg AI") { appModel.loadEnginesIfPossible() }
            }
            ModelRow(spec: appModel.liveSpec, title: "Élő előnézet (opcionális)") { appModel.loadEnginesIfPossible() }

            if let error = models.lastError {
                Text(error).font(.caption2).foregroundColor(.red)
            }
        }
    }
}

struct ModelRow: View {
    @ObservedObject var models = ModelManager.shared
    let spec: ModelSpec
    let title: String
    let onInstalled: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption).bold()
                    Text("\(spec.displayName) • \(sizeText)").font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
                if ModelManager.isInstalled(spec) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                } else if models.downloadingIDs.contains(spec.id) {
                    Text("\(Int((models.progress[spec.id] ?? 0) * 100)) %")
                        .font(.caption2).monospacedDigit()
                } else {
                    Button("Letöltés") {
                        Task {
                            await models.download(spec)
                            if ModelManager.isInstalled(spec) { onInstalled() }
                        }
                    }
                    .controlSize(.small)
                }
            }
            if models.downloadingIDs.contains(spec.id) {
                ProgressView(value: models.progress[spec.id] ?? 0)
                    .controlSize(.small)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var sizeText: String {
        spec.approxSizeMB >= 1000
            ? String(format: "%.1f GB", Double(spec.approxSizeMB) / 1000)
            : "\(spec.approxSizeMB) MB"
    }
}
