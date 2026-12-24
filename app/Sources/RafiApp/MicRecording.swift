import Foundation
import RafiClient

/// What the microphone test heard, to be played back. Only in memory.
/// Sound arrives on the audio thread, the rest is called from the main one.
final class MicRecording {
    static let maxSeconds = 60
    private static let rate = Int(PCMConverter.outputFormat.sampleRate), sampleBytes = 2
    private static let maxBytes = maxSeconds * rate * sampleBytes

    private let lock = NSLock()
    private var pcm: Data?  // nil: not recording

    func start() { lock.withLock { pcm = Data() } }

    /// Sound past the limit is left out.
    func add(_ chunk: Data) {
        lock.withLock { if let have = pcm?.count, have < Self.maxBytes { pcm?.append(chunk.prefix(Self.maxBytes - have)) } }
    }

    /// The recording as a WAV file; nil when nothing was heard.
    func finish() -> Data? {
        let sound = lock.withLock { defer { pcm = nil }; return pcm }
        return sound.flatMap { $0.isEmpty ? nil : Self.wav($0) }
    }

    /// 24 kHz mono PCM16, as `PCMConverter` makes it.
    private static func wav(_ pcm: Data) -> Data {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let format = le(UInt16(1)) + le(UInt16(1)) + le(UInt32(rate)) + le(UInt32(rate * sampleBytes))
            + le(UInt16(sampleBytes)) + le(UInt16(sampleBytes * 8))
        return Data("RIFF".utf8) + le(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8) + le(UInt32(format.count)) + format
            + Data("data".utf8) + le(UInt32(pcm.count)) + pcm
    }
}
