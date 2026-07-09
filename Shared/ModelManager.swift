import Foundation
import Combine

// MARK: - Modellkatalógus

struct ModelSpec: Identifiable, Hashable {
    enum Kind { case whisper, llm }
    let id: String
    let displayName: String
    let kind: Kind
    let url: URL
    let filename: String
    let approxSizeMB: Int
    let note: String
}

enum ModelCatalog {

    // Whisper (STT) — a Hunglish kevert beszédhez a nagyobb modellek érezhetően jobbak
    static let whisperLargeTurbo = ModelSpec(
        id: "whisper-large-v3-turbo",
        displayName: "Whisper Large v3 Turbo",
        kind: .whisper,
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!,
        filename: "ggml-large-v3-turbo.bin",
        approxSizeMB: 1620,
        note: "Ajánlott Macre — legjobb magyar/Hunglish minőség, gyors Apple Siliconon")

    static let whisperSmall = ModelSpec(
        id: "whisper-small",
        displayName: "Whisper Small",
        kind: .whisper,
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin")!,
        filename: "ggml-small.bin",
        approxSizeMB: 488,
        note: "Ajánlott iPhone-ra — jó minőség/méret arány")

    static let whisperBase = ModelSpec(
        id: "whisper-base",
        displayName: "Whisper Base",
        kind: .whisper,
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!,
        filename: "ggml-base.bin",
        approxSizeMB: 148,
        note: "Élő előnézethez a Macen — kiegyensúlyozott")

    static let whisperTiny = ModelSpec(
        id: "whisper-tiny",
        displayName: "Whisper Tiny",
        kind: .whisper,
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin")!,
        filename: "ggml-tiny.bin",
        approxSizeMB: 78,
        note: "Élő előnézet legkisebb késleltetéssel (pontatlanabb — csak előnézet!)")

    // LLM (kód-refaktor / szövegtisztítás)
    static let qwenCoder7B = ModelSpec(
        id: "qwen2.5-coder-7b",
        displayName: "Qwen2.5-Coder 7B (Q4_K_M)",
        kind: .llm,
        url: URL(string: "https://huggingface.co/bartowski/Qwen2.5-Coder-7B-Instruct-GGUF/resolve/main/Qwen2.5-Coder-7B-Instruct-Q4_K_M.gguf")!,
        filename: "Qwen2.5-Coder-7B-Instruct-Q4_K_M.gguf",
        approxSizeMB: 4680,
        note: "Ajánlott 16 GB+ RAM-hoz — legjobb kódminőség")

    static let qwenCoder3B = ModelSpec(
        id: "qwen2.5-coder-3b",
        displayName: "Qwen2.5-Coder 3B (Q4_K_M)",
        kind: .llm,
        url: URL(string: "https://huggingface.co/bartowski/Qwen2.5-Coder-3B-Instruct-GGUF/resolve/main/Qwen2.5-Coder-3B-Instruct-Q4_K_M.gguf")!,
        filename: "Qwen2.5-Coder-3B-Instruct-Q4_K_M.gguf",
        approxSizeMB: 1930,
        note: "8 GB RAM-os Machez — gyengébb, de használható")

    static let qwenCoder1_5B = ModelSpec(
        id: "qwen2.5-coder-1.5b",
        displayName: "Qwen2.5-Coder 1.5B (Q4_K_M)",
        kind: .llm,
        url: URL(string: "https://huggingface.co/bartowski/Qwen2.5-Coder-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-Coder-1.5B-Instruct-Q4_K_M.gguf")!,
        filename: "Qwen2.5-Coder-1.5B-Instruct-Q4_K_M.gguf",
        approxSizeMB: 990,
        note: "iPhone AI-tisztításhoz (iPhone 12+ ajánlott, ~1,4 GB RAM futáskor)")

    static let all: [ModelSpec] = [
        whisperLargeTurbo, whisperSmall, whisperBase, whisperTiny,
        qwenCoder7B, qwenCoder3B, qwenCoder1_5B
    ]

    static func spec(id: String) -> ModelSpec? { all.first { $0.id == id } }
}

// MARK: - Letöltő (progress-szel)

/// URLSessionDownloadDelegate-alapú letöltő — a delegateQueue = .main miatt
/// minden állapot a main szálon módosul, ezért nem kell külön lock.
final class ModelManager: NSObject, ObservableObject, URLSessionDownloadDelegate {

    static let shared = ModelManager()

    @Published var progress: [String: Double] = [:]     // spec.id → 0...1
    @Published var downloadingIDs: Set<String> = []
    @Published var lastError: String?

    private var continuations: [Int: CheckedContinuation<Void, Error>] = [:]
    private var specsByTask: [Int: ModelSpec] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 60 * 60 // nagy fájlok
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    // MARK: Elérési utak

    static var modelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Talkode/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func localURL(for spec: ModelSpec) -> URL {
        modelsDirectory.appendingPathComponent(spec.filename)
    }

    static func isInstalled(_ spec: ModelSpec) -> Bool {
        FileManager.default.fileExists(atPath: localURL(for: spec).path)
    }

    // MARK: Letöltés

    @MainActor
    func download(_ spec: ModelSpec) async {
        guard !downloadingIDs.contains(spec.id), !Self.isInstalled(spec) else { return }
        downloadingIDs.insert(spec.id)
        lastError = nil
        progress[spec.id] = 0

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let task = session.downloadTask(with: spec.url)
                continuations[task.taskIdentifier] = cont
                specsByTask[task.taskIdentifier] = spec
                task.resume()
            }
            progress[spec.id] = 1.0
        } catch {
            lastError = "Letöltési hiba (\(spec.displayName)): \(error.localizedDescription)"
            progress[spec.id] = nil
        }
        downloadingIDs.remove(spec.id)
    }

    @MainActor
    func delete(_ spec: ModelSpec) {
        try? FileManager.default.removeItem(at: Self.localURL(for: spec))
        progress[spec.id] = nil
        objectWillChange.send()
    }

    // MARK: URLSessionDownloadDelegate (delegateQueue = .main)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let spec = specsByTask[downloadTask.taskIdentifier],
              totalBytesExpectedToWrite > 0 else { return }
        progress[spec.id] = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard let spec = specsByTask[id], let cont = continuations[id] else { return }
        continuations[id] = nil
        specsByTask[id] = nil

        // A temp fájlt SZINKRON kell átmozgatni, mert a delegate visszatérése után törlődik
        let dest = Self.localURL(for: spec)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            cont.resume()
        } catch {
            cont.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let cont = continuations[task.taskIdentifier] else { return }
        continuations[task.taskIdentifier] = nil
        specsByTask[task.taskIdentifier] = nil
        cont.resume(throwing: error)
    }
}
