import Foundation

/// Float32 <-> Int16 PCM konverziók.
/// A Whisper Float32 mintákat vár, a hálózaton (Multipeer) viszont az Int16
/// fele akkora payload azonos felismerési minőség mellett.
enum AudioSample {

    /// Alignment-biztos Data → [Float]
    static func float32DataToFloatArray(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        var result = [Float](repeating: 0, count: count)
        _ = result.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return result
    }

    /// Float32 [-1, 1] → Int16 PCM
    static func float32ToInt16(_ data: Data) -> Data {
        let floats = float32DataToFloatArray(data)
        guard !floats.isEmpty else { return Data() }
        var samples = [Int16](repeating: 0, count: floats.count)
        for i in 0..<floats.count {
            let clamped = max(-1.0 as Float, min(1.0, floats[i]))
            samples[i] = Int16(clamped * Float(Int16.max))
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Int16 PCM → [Float] [-1, 1]
    static func int16ToFloatArray(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return [] }
        var ints = [Int16](repeating: 0, count: count)
        _ = ints.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return ints.map { Float($0) / Float(Int16.max) }
    }
}
