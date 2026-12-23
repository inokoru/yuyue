import AVFoundation
import Foundation

/// Shared 16 kHz mono audio decoding (`Wave`) and `models/` directory helper used by
/// VAD, Cohere Transcribe 2.0, Sortformer diarization, Podcasts, and VoiceTap.
nonisolated enum Aligner {
    static let rate = 16_000.0

    static func folder(_ dataDir: URL) -> URL {
        dataDir.appending(path: "models", directoryHint: .isDirectory)
    }

    /// A file's sound, one channel at 16 kHz, decoded as it's asked for from `from` seconds on;
    /// only what hasn't been dropped is kept. Indexes count from the start of the file.
    final class Wave {
        private let file: AVAudioFile
        private let converter: AVAudioConverter
        private let input: AVAudioPCMBuffer
        private let output: AVAudioPCMBuffer
        private let chunk: AVAudioFrameCount = 1 << 16
        private var kept: [Float] = []
        private var base = 0
        private var over = false
        var end: Int { base + kept.count }

        init(_ url: URL, from: Double = 0) throws {
            file = try AVAudioFile(forReading: url)
            if from > 0 {
                file.framePosition = min(file.length, AVAudioFramePosition(from * file.processingFormat.sampleRate))
                base = Int(from * Aligner.rate)
            }
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Aligner.rate, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: file.processingFormat, to: format),
                  let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(chunk) * Aligner.rate / file.processingFormat.sampleRate) + 1024)
            else { throw AudiobookError.unreadable(url.lastPathComponent) }
            self.converter = converter
            self.input = input
            self.output = output
        }

        func fill(to want: Int) throws {
            while end < want, !over {
                output.frameLength = 0
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { [file, input, chunk] _, state in
                    do { try file.read(into: input, frameCount: chunk) } catch {
                        state.pointee = .endOfStream
                        return nil
                    }
                    if input.frameLength == 0 {
                        state.pointee = .endOfStream
                        return nil
                    }
                    state.pointee = .haveData
                    return input
                }
                if let error { throw error }
                if let p = output.floatChannelData?[0] { kept.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(output.frameLength))) }
                if status == .endOfStream || status == .error || output.frameLength == 0 { over = true }
            }
        }

        func copy(_ a: Int, _ b: Int) -> [Float] { Array(kept[(a - base)..<(b - base)]) }

        func drop(before at: Int) {
            let k = min(max(0, at - base), kept.count)
            guard k > 0 else { return }
            kept.removeFirst(k)
            base += k
        }
    }
}
