import SwiftUI

// MARK: - App belépési pont

@main
struct TalkodeiOSApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @StateObject private var dictation = IOSDictationManager()

    var body: some View {
        TabView {
            DictationView(manager: dictation)
                .tabItem { Label("Diktálás", systemImage: "mic") }
            IOSSettingsView(manager: dictation)
                .tabItem { Label("Beállítások", systemImage: "gearshape") }
        }
    }
}

// MARK: - Diktálás fül (önálló on-device mód)

struct DictationView: View {
    @ObservedObject var manager: IOSDictationManager
    @ObservedObject private var historyStore = HistoryStore.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    switch manager.phase {
                    case .needsModel:
                        ModelDownloadCard(manager: manager)
                    case .loadingEngine:
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Modell betöltése…").font(.caption).foregroundColor(.secondary)
                        }
                        .padding(.top, 60)
                    default:
                        micSection
                        resultSection
                        historySection
                    }
                }
                .padding()
            }
            .navigationTitle("Talkode")
        }
    }

    // MARK: Mikrofon gomb

    private var micSection: some View {
        VStack(spacing: 12) {
            Button {
                manager.toggleRecording()
            } label: {
                ZStack {
                    Circle()
                        .fill(buttonColor)
                        .frame(width: 120, height: 120)
                        .shadow(color: buttonColor.opacity(0.35), radius: 16)
                    Image(systemName: iconName)
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundColor(.white)
                        .symbolEffect(.pulse, options: .repeating,
                                      isActive: manager.phase == .recording || manager.phase == .cleaning)
                }
            }
            .disabled(manager.phase == .transcribing || manager.phase == .cleaning)

            Text(statusText)
                .font(.subheadline)
                .foregroundColor(statusColor)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
    }

    private var buttonColor: Color {
        switch manager.phase {
        case .recording: return .red
        case .cleaning: return .purple
        default: return .accentColor
        }
    }

    private var iconName: String {
        switch manager.phase {
        case .recording: return "stop.fill"
        case .transcribing: return "waveform"
        case .cleaning: return "sparkles"
        default: return "mic.fill"
        }
    }

    private var statusText: String {
        switch manager.phase {
        case .recording: return "Hallgatom… (csendre magától leáll)"
        case .transcribing: return "Feldolgozás az eszközön…"
        case .cleaning: return "AI-tisztítás az eszközön…"
        case .failed(let msg): return msg
        default: return "Koppints a diktáláshoz — minden az iPhone-on fut"
        }
    }

    private var statusColor: Color {
        if case .failed = manager.phase { return .red }
        return .secondary
    }

    // MARK: Eredmény

    @ViewBuilder
    private var resultSection: some View {
        if !manager.resultText.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(manager.resultText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Tisztítás után a nyers átirat is megnézhető
                if !manager.rawText.isEmpty && manager.rawText != manager.resultText {
                    DisclosureGroup("Nyers átirat") {
                        Text(manager.rawText)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    .font(.caption)
                }

                HStack {
                    Button {
                        manager.copyToClipboard(manager.resultText)
                    } label: {
                        Label("Másolás", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)

                    ShareLink(item: manager.resultText) {
                        Label("Megosztás", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: Előzmények (perzisztens)

    @ViewBuilder
    private var historySection: some View {
        if !historyStore.entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Előzmények")
                    .font(.caption).foregroundColor(.secondary)
                ForEach(historyStore.entries.prefix(10)) { entry in
                    Button {
                        manager.copyToClipboard(entry.text)
                    } label: {
                        HStack {
                            Text(entry.text).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "doc.on.doc").font(.caption)
                        }
                        .padding(10)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Modell-letöltő kártya (első indítás)

struct ModelDownloadCard: View {
    @ObservedObject var manager: IOSDictationManager
    @ObservedObject var models = ModelManager.shared

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 44))
                .foregroundColor(.accentColor)
            Text("Első lépés: beszédfelismerő modell")
                .font(.headline)
            Text("Egyszeri letöltés — utána a diktálás teljesen offline és ingyen működik.")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if let spec = manager.whisperSpec {
                if models.downloadingIDs.contains(spec.id) {
                    VStack(spacing: 6) {
                        ProgressView(value: models.progress[spec.id] ?? 0)
                        Text("\(Int((models.progress[spec.id] ?? 0) * 100)) % • \(spec.displayName)")
                            .font(.caption2).monospacedDigit().foregroundColor(.secondary)
                    }
                } else {
                    Button {
                        Task {
                            await models.download(spec)
                            manager.refresh()
                        }
                    } label: {
                        Label("\(spec.displayName) letöltése (\(spec.approxSizeMB) MB)",
                              systemImage: "arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let error = models.lastError {
                Text(error).font(.caption2).foregroundColor(.red)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.top, 32)
    }
}

// MARK: - Beállítások fül

struct IOSSettingsView: View {
    @ObservedObject var manager: IOSDictationManager
    @ObservedObject var models = ModelManager.shared

    @State private var whisperID = TalkodeSettings.selectedWhisperModelID
    @State private var vocabulary = TalkodeSettings.customVocabulary
    @State private var vadEnabled = TalkodeSettings.vadEnabled
    @State private var historyPersist = TalkodeSettings.historyPersistenceEnabled
    @State private var cleanupEnabled = TalkodeSettings.iosCleanupEnabled
    @State private var cleanupMode: DictationMode = {
        let mode = TalkodeSettings.dictationMode
        return [.plain, .email, .commit].contains(mode) ? mode : .plain
    }()
    @State private var pairingCode = KeychainHelper.load(key: "pairingSecret") ?? ""
    @State private var openAIKey = KeychainHelper.load(key: "openAIKey") ?? ""
    @State private var savedPairing = false
    @State private var savedKey = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: Modell
                Section {
                    Picker("Whisper modell", selection: $whisperID) {
                        Text("Small — ajánlott (488 MB)").tag("whisper-small")
                        Text("Base — leggyorsabb (148 MB)").tag("whisper-base")
                        Text("Large v3 Turbo — legjobb (1,6 GB)").tag("whisper-large-v3-turbo")
                    }
                    if whisperID != TalkodeSettings.selectedWhisperModelID {
                        Button("Alkalmazás") {
                            TalkodeSettings.selectedWhisperModelID = whisperID
                            manager.applyModelChange()
                        }
                    }
                } header: {
                    Text("Beszédfelismerés")
                } footer: {
                    Text("A Large v3 Turbo újabb iPhone-okon (12+) fut jól; magyarhoz a Small a jó középút.")
                }

                // MARK: AI-tisztítás (mini-LLM)
                Section {
                    Toggle("AI-tisztítás a diktálás után", isOn: $cleanupEnabled)
                        .onChange(of: cleanupEnabled) { _, enabled in
                            TalkodeSettings.iosCleanupEnabled = enabled
                            if !enabled { manager.resetLLM() }
                        }
                    if cleanupEnabled, let spec = manager.llmSpec {
                        if ModelManager.isInstalled(spec) {
                            Label("\(spec.displayName) telepítve", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.footnote)
                        } else if models.downloadingIDs.contains(spec.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                ProgressView(value: models.progress[spec.id] ?? 0)
                                Text("\(Int((models.progress[spec.id] ?? 0) * 100)) % • \(spec.displayName)")
                                    .font(.caption2).monospacedDigit().foregroundColor(.secondary)
                            }
                        } else {
                            Button {
                                Task { await models.download(spec) }
                            } label: {
                                Label("\(spec.displayName) letöltése (\(spec.approxSizeMB) MB)",
                                      systemImage: "arrow.down")
                            }
                        }
                        Picker("Tisztítási mód", selection: $cleanupMode) {
                            Text("Tiszta szöveg").tag(DictationMode.plain)
                            Text("E-mail").tag(DictationMode.email)
                            Text("Commit-üzenet").tag(DictationMode.commit)
                        }
                        .onChange(of: cleanupMode) { _, mode in
                            TalkodeSettings.dictationMode = mode
                        }
                    }
                } header: {
                    Text("AI-tisztítás (kísérleti)")
                } footer: {
                    Text("Mini-LLM (Qwen2.5-Coder 1.5B) fut az eszközön — iPhone 12 vagy újabb ajánlott (~1,4 GB RAM futás közben). Kikapcsolva a nyers Whisper-átirat marad, ami gyorsabb.")
                }

                // MARK: Szótár
                Section {
                    TextEditor(text: $vocabulary)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 100)
                        .onChange(of: vocabulary) { _, v in TalkodeSettings.customVocabulary = v }
                } header: {
                    Text("Szakszótár")
                } footer: {
                    Text("Vesszővel elválasztott kifejezések, amiket a felismerő előnyben részesít.")
                }

                // MARK: Viselkedés
                Section("Viselkedés") {
                    Toggle("Automatikus leállítás csendre", isOn: $vadEnabled)
                        .onChange(of: vadEnabled) { _, v in TalkodeSettings.vadEnabled = v }
                    Toggle("Előzmények mentése az eszközre", isOn: $historyPersist)
                        .onChange(of: historyPersist) { _, v in
                            TalkodeSettings.historyPersistenceEnabled = v
                            HistoryStore.shared.persistenceSettingChanged()
                        }
                    Button("Előzmények törlése", role: .destructive) {
                        HistoryStore.shared.clear()
                    }
                }

                // MARK: Mac párosítás (billentyűzethez)
                Section {
                    SecureField("Párosítási kód", text: $pairingCode)
                    Button(savedPairing ? "Mentve ✓" : "Mentés") {
                        KeychainHelper.save(key: "pairingSecret", data: pairingCode)
                        savedPairing = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { savedPairing = false }
                    }
                } header: {
                    Text("Mac párosítás")
                } footer: {
                    Text("Ugyanaz a kód, amit a Mac Talkode Beállításokban megadtál. A billentyűzet ezzel csatlakozik a Machez a helyi hálózaton.")
                }

                // MARK: Opcionális felhő
                Section {
                    SecureField("OpenAI API-kulcs (sk-…)", text: $openAIKey)
                    HStack {
                        Button(savedKey ? "Mentve ✓" : "Mentés") {
                            KeychainHelper.save(key: "openAIKey", data: openAIKey)
                            savedKey = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { savedKey = false }
                        }
                        Spacer()
                        Button("Törlés", role: .destructive) {
                            KeychainHelper.delete(key: "openAIKey")
                            openAIKey = ""
                        }
                    }
                } header: {
                    Text("Felhő-fallback (opcionális, fizetős)")
                } footer: {
                    Text("Csak akkor használt, ha a billentyűzet nem éri el a Macet ÉS megadtál kulcsot. Ilyenkor a NYERS HANG az OpenAI-hoz kerül — üresen hagyva minden 100%-ban helyben marad.")
                }

                // MARK: Billentyűzet bekapcsolása
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Beállítások → Általános → Billentyűzet → Billentyűzetek")
                        Text("2. Új billentyűzet hozzáadása → Talkode")
                        Text("3. Talkode → Teljes hozzáférés BE (a Mac-kapcsolathoz kell)")
                        Text("4. Bármely appban: 🌐 ikon → Talkode")
                    }
                    .font(.footnote)
                } header: {
                    Text("Billentyűzet bekapcsolása")
                }
            }
            .navigationTitle("Beállítások")
        }
    }
}
