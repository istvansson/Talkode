import Foundation
import AVFoundation
import OSLog

/// 16 kHz mono Float32 felvevő, beépített energia-alapú VAD-dal
/// (csend-detektálás → automatikus stop, mint a Superwhisperben).
final class AudioRecorder: NSObject {
    private let logger = Logger(subsystem: "com.sajat.Talkode", category: "AudioRecorder")

    static let targetSampleRate: Double = 16_000

    private var audioEngine: AVAudioEngine?
    private var converter: AVAudioConverter?

    private let bufferLock = NSLock()
    private var recordedData = Data()

    private var liveUpdateTimer: Timer?
    private var maxDurationTimer: Timer?

    // MARK: Konfiguráció

    /// Élő előnézet: csak az utolsó N másodperc megy transzkripcióra (O(n²) elkerülése)
    var liveWindowSeconds: Double = 10
    var liveUpdateInterval: TimeInterval = 0.7
    var maxRecordingSeconds: Double = 120

    /// VAD: automatikus leállítás, ha a beszéd után csend van
    var vadEnabled = false
    var vadSilenceSeconds: Double = 1.6
    var vadMinimumSpeechSeconds: Double = 0.6
    var vadEnergyThreshold: Float = 0.012

    // MARK: Callbackek

    /// Az élő előnézet ablakát adja át (már megvágva, nem a teljes buffert)
    var onLiveBufferUpdate: ((Data) -> Void)?
    /// Időlimit elérésekor — a hívó felelőssége a stopRecording() + feldolgozás
    var onMaxDurationReached: (() -> Void)?
    /// VAD: beszéd utáni csendre — a hívó felelőssége a stopRecording() + feldolgozás
    var onSilenceAutoStop: (() -> Void)?

    // MARK: VAD-állapot (csak az audio-tap szálról írjuk)

    private var vadFirstSpeechTime: Date?
    private var vadLastSpeechTime: Date?
    private var vadAutoStopFired = false

    // MARK: Felvétel

    func startRecording() throws {
        bufferLock.lock(); recordedData.removeAll(); bufferLock.unlock()
        vadFirstSpeechTime = nil
        vadLastSpeechTime = nil
        vadAutoStopFired = false

        #if os(iOS)
        // Enélkül iOS-en a felvétel el sem indul
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement,
                                options: [.duckOthers, .allowBluetooth])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Talkode.Audio", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Nincs elérhető mikrofonbemenet."])
        }

        guard let whisperFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                sampleRate: Self.targetSampleRate,
                                                channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: whisperFormat) else {
            throw NSError(domain: "Talkode.Audio", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Nem hozható létre formátumkonverter."])
        }
        self.converter = converter

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            let ratio = whisperFormat.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: whisperFormat,
                                                   frameCapacity: capacity) else { return }

            // A buffert pontosan EGYSZER adjuk át a konverternek, utána .noDataNow —
            // különben a konverter duplikálva fogyasztaná ugyanazt az inputot.
            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, conversionError == nil,
                  outBuffer.frameLength > 0,
                  let channelData = outBuffer.floatChannelData?[0] else { return }

            let frameCount = Int(outBuffer.frameLength)

            if self.vadEnabled {
                var sum: Float = 0
                for i in 0..<frameCount {
                    let v = channelData[i]
                    sum += v * v
                }
                self.updateVAD(rms: (sum / Float(frameCount)).squareRoot())
            }

            let byteCount = frameCount * MemoryLayout<Float>.size
            let chunk = Data(bytes: channelData, count: byteCount)

            self.bufferLock.lock()
            self.recordedData.append(chunk)
            self.bufferLock.unlock()
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine

        startTimers()
        logger.info("Felvétel elindult (\(inputFormat.sampleRate) Hz → 16 kHz mono, VAD: \(self.vadEnabled))")
    }

    /// Energia-alapú csend-detektálás. Csak az audio-tap szálról hívjuk.
    private func updateVAD(rms: Float) {
        let now = Date()
        if rms > vadEnergyThreshold {
            if vadFirstSpeechTime == nil { vadFirstSpeechTime = now }
            vadLastSpeechTime = now
            return
        }
        guard !vadAutoStopFired,
              let first = vadFirstSpeechTime,
              let last = vadLastSpeechTime,
              now.timeIntervalSince(first) >= vadMinimumSpeechSeconds,
              now.timeIntervalSince(last) >= vadSilenceSeconds else { return }

        vadAutoStopFired = true
        DispatchQueue.main.async { [weak self] in self?.onSilenceAutoStop?() }
    }

    private func startTimers() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            self.liveUpdateTimer?.invalidate()
            if self.onLiveBufferUpdate != nil {
                self.liveUpdateTimer = Timer.scheduledTimer(withTimeInterval: self.liveUpdateInterval,
                                                            repeats: true) { [weak self] _ in
                    guard let self else { return }
                    let window = self.liveWindowSnapshot()
                    guard !window.isEmpty else { return }
                    self.onLiveBufferUpdate?(window)
                }
            }

            self.maxDurationTimer?.invalidate()
            self.maxDurationTimer = Timer.scheduledTimer(withTimeInterval: self.maxRecordingSeconds,
                                                         repeats: false) { [weak self] _ in
                self?.onMaxDurationReached?()
            }
        }
    }

    private func liveWindowSnapshot() -> Data {
        let bytesPerSecond = Int(Self.targetSampleRate) * MemoryLayout<Float>.size
        let maxBytes = Int(liveWindowSeconds * Double(bytesPerSecond))
        bufferLock.lock(); defer { bufferLock.unlock() }
        if recordedData.count <= maxBytes { return recordedData }
        return Data(recordedData.suffix(maxBytes))
    }

    func stopRecording() -> Data {
        DispatchQueue.main.async { [weak self] in
            self?.liveUpdateTimer?.invalidate(); self?.liveUpdateTimer = nil
            self?.maxDurationTimer?.invalidate(); self?.maxDurationTimer = nil
        }

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        converter = nil

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif

        bufferLock.lock(); defer { bufferLock.unlock() }
        return recordedData
    }
}
