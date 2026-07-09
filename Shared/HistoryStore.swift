import Foundation
import Combine

struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let text: String
    let mode: String
}

/// Diktálás-előzmények — memóriában mindig, lemezen csak ha a beállítás engedi
/// (adatvédelem: kikapcsolható, törléskor a fájl is törlődik).
@MainActor
final class HistoryStore: ObservableObject {

    static let shared = HistoryStore()

    @Published private(set) var entries: [HistoryEntry] = []
    private let maxEntries = 50

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Talkode", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private init() {
        load()
    }

    func add(text: String, mode: String) {
        entries.insert(HistoryEntry(id: UUID(), date: Date(), text: text, mode: mode), at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        saveIfEnabled()
    }

    func clear() {
        entries.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// A perzisztencia-kapcsoló váltásakor hívandó
    func persistenceSettingChanged() {
        if TalkodeSettings.historyPersistenceEnabled {
            saveIfEnabled()
        } else {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func load() {
        guard TalkodeSettings.historyPersistenceEnabled,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return }
        entries = decoded
    }

    private func saveIfEnabled() {
        guard TalkodeSettings.historyPersistenceEnabled,
              let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
