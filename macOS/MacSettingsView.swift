import SwiftUI
import AppKit
import Carbon.HIToolbox

/// Beállítások ablak (⌘,) — gyorsbillentyű, szakszótár, modellek, viselkedés,
/// előzmények, iPhone-párosítás
struct MacSettingsView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject private var models = ModelManager.shared

    @State private var vocabulary = TalkodeSettings.customVocabulary
    @State private var whisperID = TalkodeSettings.selectedWhisperModelID
    @State private var llmID = TalkodeSettings.selectedLLMModelID
    @State private var liveID = TalkodeSettings.liveModelID
    @State private var vadEnabled = TalkodeSettings.vadEnabled
    @State private var vadSilence = TalkodeSettings.vadSilenceSeconds
    @State private var autoSend = TalkodeSettings.autoSendEnabled
    @State private var livePreview = TalkodeSettings.livePreviewEnabled
    @State private var streamingInsert = TalkodeSettings.streamingInsertEnabled
    @State private var historyPersist = TalkodeSettings.historyPersistenceEnabled
    @State private var pairingCode = KeychainHelper.load(key: "pairingSecret") ?? ""
    @State private var savedFeedback = false

    private var modelSelectionChanged: Bool {
        whisperID != TalkodeSettings.selectedWhisperModelID
            || llmID != TalkodeSettings.selectedLLMModelID
            || liveID != TalkodeSettings.liveModelID
    }

    var body: some View {
        Form {
            // MARK: Gyorsbillentyű
            Section {
                HotkeyRecorderField(appModel: appModel)
                Text("Rövid tap: indít/leállít • nyomva tartás: push-to-talk. Legalább egy módosító (⌃ ⌥ ⌘) kötelező; Esc = mégse.")
                    .font(.caption2).foregroundColor(.secondary)
            } header: {
                Text("Gyorsbillentyű")
            }

            // MARK: Szakszótár
            Section {
                Text("Vesszővel elválasztott kifejezések, amiket a Whisper előnyben részesít (Hunglish IT-szleng, projektneveid, keretrendszerek).")
                    .font(.caption).foregroundColor(.secondary)
                TextEditor(text: $vocabulary)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 90)
                    .onChange(of: vocabulary) { _, newValue in
                        TalkodeSettings.customVocabulary = newValue
                    }
                Button("Alapértelmezett szótár visszaállítása") {
                    vocabulary = TalkodeSettings.defaultVocabulary
                }
                .controlSize(.small)
            } header: {
                Text("Szakszótár")
            }

            // MARK: Modellek
            Section {
                Picker("Beszédfelismerés (Whisper)", selection: $whisperID) {
                    Text("Large v3 Turbo — legjobb (1,6 GB)").tag("whisper-large-v3-turbo")
                    Text("Small — gyorsabb (0,5 GB)").tag("whisper-small")
                    Text("Base — leggyorsabb (150 MB)").tag("whisper-base")
                }
                Picker("Kód/szöveg AI (Qwen2.5-Coder)", selection: $llmID) {
                    Text("7B — legjobb minőség (16 GB+ RAM)").tag("qwen2.5-coder-7b")
                    Text("3B — könnyebb (8 GB RAM)").tag("qwen2.5-coder-3b")
                }
                Picker("Élő előnézet modellje", selection: $liveID) {
                    Text("Base — pontosabb (148 MB)").tag("whisper-base")
                    Text("Tiny — legkisebb késleltetés (78 MB)").tag("whisper-tiny")
                }
                if modelSelectionChanged {
                    Button("Alkalmazás és motorok újratöltése") {
                        TalkodeSettings.selectedWhisperModelID = whisperID
                        TalkodeSettings.selectedLLMModelID = llmID
                        TalkodeSettings.liveModelID = liveID
                        appModel.reloadEngines()
                    }
                    Text("Ha az új modell még nincs letöltve, a menübár felajánlja a letöltést.")
                        .font(.caption2).foregroundColor(.secondary)
                }
            } header: {
                Text("Modellek")
            }

            // MARK: Letöltött modellek (törlés lemezterület felszabadításához)
            Section {
                ForEach(ModelCatalog.all) { spec in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(spec.displayName)
                                .font(.caption)
                            Text(spec.approxSizeMB >= 1000
                                 ? String(format: "%.1f GB", Double(spec.approxSizeMB) / 1000)
                                 : "\(spec.approxSizeMB) MB")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if models.downloadingIDs.contains(spec.id) {
                            ProgressView().controlSize(.small)
                        } else if ModelManager.isInstalled(spec) {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green).font(.caption)
                                Button("Törlés", role: .destructive) {
                                    models.delete(spec)
                                }
                                .controlSize(.small)
                            }
                        } else {
                            Text("Nincs letöltve").font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
            } header: {
                Text("Letöltött modellek")
            } footer: {
                Text("A törölt modell újra letölthető a menübárból. Az aktív modell törlése után az app újratöltést kér.")
            }

            // MARK: Viselkedés
            Section {
                Toggle("Automatikus leállítás csendre (VAD)", isOn: $vadEnabled)
                    .onChange(of: vadEnabled) { _, v in TalkodeSettings.vadEnabled = v }
                if vadEnabled {
                    HStack {
                        Text("Csend hossza a leállításig")
                        Slider(value: $vadSilence, in: 1.0...3.0, step: 0.2)
                            .onChange(of: vadSilence) { _, v in TalkodeSettings.vadSilenceSeconds = v }
                        Text(String(format: "%.1f mp", vadSilence))
                            .monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                }
                Toggle("Élő átirat-előnézet a HUD-on", isOn: $livePreview)
                    .onChange(of: livePreview) { _, v in TalkodeSettings.livePreviewEnabled = v }
                Toggle("Élő beillesztés szöveg-módokban (token-szintű gépelés)", isOn: $streamingInsert)
                    .onChange(of: streamingInsert) { _, v in TalkodeSettings.streamingInsertEnabled = v }
                Text("Kód-módban a beillesztés mindig atomikus paste marad, hogy az IDE auto-indentje ne torzítson.")
                    .font(.caption2).foregroundColor(.secondary)
                Toggle("Auto-Enter chat-appokban (Slack, Discord)", isOn: $autoSend)
                    .onChange(of: autoSend) { _, v in TalkodeSettings.autoSendEnabled = v }
                Text("Terminálban az auto-Enter szándékosan SOHA nem fut le.")
                    .font(.caption2).foregroundColor(.secondary)
            } header: {
                Text("Viselkedés")
            }

            // MARK: Előzmények
            Section {
                Toggle("Előzmények mentése lemezre", isOn: $historyPersist)
                    .onChange(of: historyPersist) { _, v in
                        TalkodeSettings.historyPersistenceEnabled = v
                        HistoryStore.shared.persistenceSettingChanged()
                    }
                Button("Előzmények törlése", role: .destructive) {
                    HistoryStore.shared.clear()
                }
                Text("Kikapcsolva az előzmények csak a memóriában élnek, az app bezárásáig. A törlés a lemezen tárolt fájlt is eltávolítja.")
                    .font(.caption2).foregroundColor(.secondary)
            } header: {
                Text("Előzmények")
            }

            // MARK: iPhone párosítás
            Section {
                SecureField("Párosítási kód", text: $pairingCode)
                HStack {
                    Button("Mentés") {
                        KeychainHelper.save(key: "pairingSecret", data: pairingCode)
                        savedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { savedFeedback = false }
                    }
                    if savedFeedback {
                        Label("Mentve", systemImage: "checkmark").font(.caption).foregroundColor(.green)
                    }
                }
                Text("Ugyanezt a kódot add meg az iPhone Talkode appjában is. Enélkül a Mac minden csatlakozási kérést elutasít.")
                    .font(.caption2).foregroundColor(.secondary)
            } header: {
                Text("iPhone billentyűzet")
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 700)
        .background(KeyWindowActivator())
    }
}

// MARK: - Ablak fókusz-aktivátor (LSUIElement menübar-apphoz)

/// NSViewRepresentable, ami a nézet NSWindow-ját közvetlenül hozzáférhetővé teszi
/// és makeKeyAndOrderFront-ot hív — szükséges, hogy a szövegmezők billentyűzetbevitelt fogadjanak.
private struct KeyWindowActivator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            view.window?.makeKeyAndOrderFront(nil)
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Gyorsbillentyű-felvevő

/// Élő hotkey-felvevő: kattints a Módosításra, nyomd le az új kombinációt.
/// NSEvent local monitorral fut — csak amíg a Beállítások ablak fókuszban van.
struct HotkeyRecorderField: View {
    let appModel: AppModel

    @State private var display = TalkodeSettings.hotkeyDisplay
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 12) {
            Text(isRecording ? "Nyomd le az új kombinációt…" : display)
                .font(.system(.body, design: .monospaced))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(minWidth: 150)
                .background(Color.primary.opacity(isRecording ? 0.12 : 0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Button(isRecording ? "Mégse" : "Módosítás") {
                isRecording ? stopCapture() : startCapture()
            }
        }
        .onDisappear { stopCapture() }
    }

    private func startCapture() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc — mégse
                stopCapture()
                return nil
            }
            let mods = carbonModifiers(from: event.modifierFlags)
            let required = UInt32(cmdKey | controlKey | optionKey)
            guard mods & required != 0 else {
                NSSound.beep() // módosító nélkül minden sima gépelést elkapna
                return nil
            }

            let displayString = modifierSymbols(from: event.modifierFlags) + keyName(for: event)

            TalkodeSettings.hotkeyKeyCode = UInt32(event.keyCode)
            TalkodeSettings.hotkeyModifiers = mods
            TalkodeSettings.hotkeyDisplay = displayString
            display = displayString
            appModel.applyHotkeyFromSettings()

            stopCapture()
            return nil // az eseményt elnyeljük
        }
    }

    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }

    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option)  { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift)   { result |= UInt32(shiftKey) }
        return result
    }

    private func modifierSymbols(from flags: NSEvent.ModifierFlags) -> String {
        var symbols = ""
        if flags.contains(.control) { symbols += "⌃" }
        if flags.contains(.option)  { symbols += "⌥" }
        if flags.contains(.shift)   { symbols += "⇧" }
        if flags.contains(.command) { symbols += "⌘" }
        return symbols
    }

    private func keyName(for event: NSEvent) -> String {
        if event.keyCode == 49 { return "Space" }
        if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            return chars.uppercased()
        }
        return "#\(event.keyCode)"
    }
}
