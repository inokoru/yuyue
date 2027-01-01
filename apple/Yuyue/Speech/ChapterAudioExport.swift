import AVFoundation
import Foundation
import Observation
import YuyueCore

/// Exports a single book chapter's spoken sentences to an audio file (`.mp3` for MP3 cloud voices,
/// `.wav` for PCM/local voices) alongside a synchronized `.lrc` lyrics/subtitle file.
@MainActor @Observable
final class ChapterAudioExporter {
    enum ExportContent: String, CaseIterable, Hashable, Sendable {
        case audioAndLrc
        case audioOnly
        case lrcOnly

        var title: String {
            switch self {
            case .audioAndLrc: String(localized: "音频与字幕")
            case .audioOnly: String(localized: "仅音频")
            case .lrcOnly: String(localized: "仅字幕")
            }
        }
    }

    struct ExportResult: Equatable, Sendable {
        let content: ExportContent
        let audioURL: URL?
        let lrcURL: URL?
        let sentenceCount: Int
        let durationMs: UInt64

        var exportedURLs: [URL] {
            [audioURL, lrcURL].compactMap { $0 }
        }
    }

    enum Phase: Equatable {
        case idle
        case running(done: Int, total: Int)
        case finished(ExportResult)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isRunning {
            phase = .idle
        }
    }

    func reset() {
        cancel()
        phase = .idle
    }

    func start(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        chapterTitle: String,
        bookTitle: String,
        language: String,
        voice: any Voice,
        content: ExportContent = .audioAndLrc,
        destinationDir: URL
    ) {
        task?.cancel()
        phase = .running(done: 0, total: 0)
        let scoped = destinationDir.startAccessingSecurityScopedResource()
        let voiceName = voice.name
        let reportProgress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.phase = .running(done: done, total: total)
            }
        }
        task = Task { [weak self] in
            defer {
                if scoped { destinationDir.stopAccessingSecurityScopedResource() }
            }
            do {
                let result = try await Self.exportChapter(
                    core: core,
                    bookID: bookID,
                    section: section,
                    chapterTitle: chapterTitle,
                    bookTitle: bookTitle,
                    language: language,
                    voice: voice,
                    voiceName: voiceName,
                    content: content,
                    destinationDir: destinationDir,
                    onProgress: reportProgress
                )
                guard !Task.isCancelled, let self else { return }
                self.phase = .finished(result)
                self.task = nil
            } catch is CancellationError {
                guard let self else { return }
                self.phase = .idle
                self.task = nil
            } catch {
                guard let self else { return }
                self.phase = .failed(Library.userMessage(for: error, fallback: String(localized: "导出音频与字幕失败，请稍后重试")))
                self.task = nil
            }
        }
    }

    @concurrent nonisolated static func exportChapter(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        chapterTitle: String,
        bookTitle: String,
        language: String,
        voice: any Voice,
        voiceName: String,
        content: ExportContent = .audioAndLrc,
        destinationDir: URL,
        onProgress: @Sendable (Int, Int) -> Void
    ) async throws -> ExportResult {
        let rawSpoken = (try? core.spokenSentences(bookId: bookID, section: section)) ?? []
        let rawSentences = rawSpoken.isEmpty ? ((try? core.sentences(bookId: bookID, section: section)) ?? []) : rawSpoken
        let sentences = rawSentences
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { s in s.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) }
        guard !sentences.isEmpty else {
            throw NSError(
                domain: "YuyueChapterAudioExport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "当前章节没有可导出的朗读文本")]
            )
        }

        let total = sentences.count
        onProgress(0, total)

        var useMp3: Bool? = nil
        var mp3Payload = Data()
        var pcm16Payload = Data()
        let sampleRate = UInt32(Speech.format.sampleRate)
        var lrcLines: [LrcLine] = []
        lrcLines.reserveCapacity(total)
        var cursorMs: UInt64 = 0

        for (index, sentence) in sentences.enumerated() {
            try Task.checkCancellation()

            if let cloud = voice as? CloudVoice, useMp3 != false {
                if let raw = try await cloud.renderRawAudio(sentence, language: language),
                   raw.ext.lowercased() == "mp3" {
                    let info = stripMp3MetadataAndDuration(bytes: raw.data)
                    if !info.frames.isEmpty && info.durationMs > 0 {
                        useMp3 = true
                        mp3Payload.append(info.frames)
                        lrcLines.append(LrcLine(
                            startMs: cursorMs,
                            endMs: cursorMs + info.durationMs,
                            text: sentence,
                            translation: nil,
                            words: []
                        ))
                        cursorMs += info.durationMs
                        onProgress(index + 1, total)
                        continue
                    }
                }
                if useMp3 == nil {
                    useMp3 = false
                }
            }

            if useMp3 == nil {
                useMp3 = false
            }

            if let speech = try await voice.render(sentence, language: language) {
                let pcm = Self.pcm16LittleEndian(from: speech.buffer)
                let durationMs = UInt64((speech.seconds * 1000.0).rounded())
                if !pcm.isEmpty && durationMs > 0 {
                    pcm16Payload.append(pcm)
                    lrcLines.append(LrcLine(
                        startMs: cursorMs,
                        endMs: cursorMs + durationMs,
                        text: sentence,
                        translation: nil,
                        words: []
                    ))
                    cursorMs += durationMs
                }
            }
            onProgress(index + 1, total)
        }

        try Task.checkCancellation()
        guard !lrcLines.isEmpty else {
            throw NSError(
                domain: "YuyueChapterAudioExport",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "未生成有效音频数据")]
            )
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let baseName = Self.exportFileBase(bookTitle: bookTitle, chapterTitle: chapterTitle, section: section)
        let isMp3Output = (useMp3 == true) && !mp3Payload.isEmpty
        let audioExt = isMp3Output ? "mp3" : "wav"

        var savedAudioURL: URL?
        if content != .lrcOnly {
            let audioURL = destinationDir.appending(path: "\(baseName).\(audioExt)")
            let audioBytes = isMp3Output ? mp3Payload : Self.wrapWaveHeader(pcm16: pcm16Payload, sampleRate: sampleRate, channels: 1)
            try audioBytes.write(to: audioURL, options: .atomic)
            savedAudioURL = audioURL
        }

        var savedLrcURL: URL?
        if content != .audioOnly {
            let lrcURL = destinationDir.appending(path: "\(baseName).lrc")
            let lrcText = formatLrc(
                lines: lrcLines,
                meta: LrcMeta(
                    title: chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : chapterTitle,
                    artist: voiceName.isEmpty ? nil : voiceName,
                    album: bookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : bookTitle
                ),
                enhanced: false
            )
            try Data(lrcText.utf8).write(to: lrcURL, options: .atomic)
            savedLrcURL = lrcURL
        }

        return ExportResult(
            content: content,
            audioURL: savedAudioURL,
            lrcURL: savedLrcURL,
            sentenceCount: lrcLines.count,
            durationMs: cursorMs
        )
    }

    nonisolated static func exportFileBase(bookTitle: String, chapterTitle: String, section: UInt32) -> String {
        let cleanBook = sanitize(bookTitle)
        let cleanChapter = sanitize(chapterTitle)
        if !cleanBook.isEmpty && !cleanChapter.isEmpty {
            return "\(cleanBook) - \(cleanChapter)"
        }
        if !cleanBook.isEmpty {
            return "\(cleanBook) - \(section + 1)"
        }
        return cleanChapter.isEmpty ? "chapter-\(section + 1)" : cleanChapter
    }

    nonisolated static func sanitize(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return String(cleaned.prefix(80))
    }

    nonisolated private static func pcm16LittleEndian(from buffer: AVAudioPCMBuffer) -> Data {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channel = buffer.floatChannelData?.pointee else { return Data() }
        var out = Data(count: frames * 2)
        out.withUnsafeMutableBytes { rawBuf in
            let dst = rawBuf.bindMemory(to: Int16.self)
            for i in 0 ..< frames {
                let clamped = max(-1.0, min(1.0, channel[i]))
                dst[i] = Int16((clamped * 32767.0).rounded()).littleEndian
            }
        }
        return out
    }

    nonisolated static func wrapWaveHeader(pcm16: Data, sampleRate: UInt32, channels: UInt16) -> Data {
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(min(UInt64(UInt32.max - 36), UInt64(pcm16.count)))
        let riffSize = 36 + dataSize

        var header = Data(capacity: 44 + pcm16.count)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        header.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        header.append(pcm16.prefix(Int(dataSize)))
        return header
    }
}
