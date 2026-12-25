import AVFoundation
import Foundation
import Observation
import UserNotifications
import YuyueCore
#if canImport(UIKit)
import UIKit
#endif

/// A single timestamped sentence shown in the live Audiobook transcript panel (either synced from
/// a paired e-book or progressively transcribed on-device like Podcast).
struct AudiobookTranscriptLine: Codable, Identifiable, Equatable, Sendable {
    let id: String
    /// Book-global start and end timestamps in seconds (matches `AudiobookPlayer.time`).
    let startSec: Double
    let endSec: Double
    let text: String
}

/// 有声书: a recording of a book laid against the e-book on the shelf, so it
/// can be listened to in the narrator's voice with the ink line following along.
///
/// The recording is kept on this device beside the library, in `audiobooks/<id>/`: its files,
/// `info.json`, what the transcriber heard of each file (so a stopped job picks up where it was),
/// and `timings.json`, where each sentence is in the recording.
struct Audiobook: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var author: String?
    /// The recording's files, in order, and how long each is in seconds.
    var files: [String]
    var seconds: [Double]
    /// The e-book it's laid against.
    var book: String?
    /// When it was made, and how long that took in seconds.
    var made: Date?
    var took: Double?
    /// 片头 looked at and skipped.
    var introSkipped = false

    var total: Double { seconds.reduce(0, +) }

    /// `6 小时 12 分`, `38 分钟`.
    static func length(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        return m >= 60 ? String(localized: "\(m / 60) 小时\(m % 60 > 0 ? String(localized: " \(m % 60) 分") : "")") : String(localized: "\(max(1, m)) 分钟")
    }
}

/// Where each sentence of the book is in the recording, from `alignRecording`, plus any 微调.
nonisolated struct Timings: Codable, Equatable, Sendable {
    struct Sentence: Codable, Equatable {
        var section: UInt32
        var sentence: UInt32
        /// Seconds from the start of the whole recording; negative when it isn't there.
        var start: Double
        var end: Double
        var heard: Float
        /// Moved by hand.
        var adjusted = false
    }

    struct Section: Codable, Equatable, Sendable {
        var section: UInt32
        var sentences: UInt32
        var heard: Float
        var missing: UInt32
        var unsure: UInt32
    }

    var sentences: [Sentence]
    var sections: [Section]
    var intro: Double
    /// Up to where the recording has been heard, in seconds; the whole of it once made.
    var through: Double

    init(_ a: Alignment, through: Double) {
        sentences = a.sentences.map { Sentence(section: $0.section, sentence: $0.sentence, start: $0.start, end: $0.end, heard: $0.heard) }
        sections = a.sections.map { Section(section: $0.section, sentences: $0.sentences, heard: $0.heard, missing: $0.missing, unsure: $0.unsure) }
        intro = a.intro
        self.through = through
        // A sentence ends by the time the next one starts.
        var next: Double?
        for i in sentences.indices.reversed() where sentences[i].start >= 0 {
            if let n = next, sentences[i].end > n, n > sentences[i].start { sentences[i].end = n }
            next = sentences[i].start
        }
    }

    func index(_ section: UInt32, _ sentence: Int) -> Int? {
        sentences.firstIndex { $0.section == section && $0.sentence == UInt32(sentence) }
    }

    /// The new lay-out's times taken in: a sentence it's sure of (精确, or pinned) gets its
    /// times; one it only spreads, or says isn't read, keeps what the alignment model alone gave,
    /// when it gave anything; one moved by hand (微调) stays where it was put.
    init(map: SyncMap, keeping old: Timings?, through: Double) {
        var byKey: [String: Sentence] = [:]
        for s in old?.sentences ?? [] { byKey["\(s.section).\(s.sentence)"] = s }
        sentences = map.rows.map { r in
            let key = "\(r.section).\(r.sentence)"
            if let o = byKey[key], o.adjusted { return o }
            let sure = r.by == .auto || r.by == .user
            if !sure, let o = byKey[key] { return o }
            switch r.by {
            case .unread: return Sentence(section: r.section, sentence: r.sentence, start: -1, end: -1, heard: 0)
            default: return Sentence(section: r.section, sentence: r.sentence, start: Double(r.t0Ms) / 1000, end: Double(r.t1Ms) / 1000, heard: Float(r.conf) / 255)
            }
        }
        sections = old?.sections ?? []
        intro = map.extras.first { $0.place == .head }?.t1 ?? old?.intro ?? 0
        self.through = through
        var next: Double?
        for i in sentences.indices.reversed() where sentences[i].start >= 0 {
            if let n = next, sentences[i].end > n, n > sentences[i].start { sentences[i].end = n }
            next = sentences[i].start
        }
    }

    /// From the sync log, as another device (or this one) kept it.
    init(_ l: Listening) {
        sentences = l.sentences.map { Sentence(section: $0.section, sentence: $0.sentence, start: $0.start, end: $0.end, heard: $0.heard, adjusted: $0.adjusted) }
        sections = l.sections.map { Section(section: $0.section, sentences: $0.sentences, heard: $0.heard, missing: $0.missing, unsure: $0.unsure) }
        intro = l.intro
        through = l.through
    }

    /// For the sync log.
    func listening(recording: String, book: String, audiobook a: Audiobook) -> Listening {
        Listening(
            recording: recording, book: book,
            sentences: sentences.map { ListenSentence(section: $0.section, sentence: $0.sentence, start: $0.start, end: $0.end, heard: $0.heard, adjusted: $0.adjusted) },
            sections: sections.map { SectionFit(section: $0.section, sentences: $0.sentences, heard: $0.heard, missing: $0.missing, unsure: $0.unsure) },
            intro: intro, through: through, introSkipped: a.introSkipped,
            madeMs: a.made.map { Int64($0.timeIntervalSince1970 * 1000) }, took: a.took)
    }

    /// Whether the sentence was heard well enough to trust where it is.
    static func unsure(_ s: Sentence) -> Bool { s.start >= 0 && s.heard < 0.5 && !s.adjusted }
}

/// What the map says about the book, for reading along with the recording: which sentences it
/// doesn't read, which it reads in a stretch not sure sentence by sentence, which chapters are
/// only followed as a whole, and what it has that the book doesn't (片头, talk in the middle).
nonisolated struct RecordingGuide: @unchecked Sendable {
    var settings: SkipSettings
    /// By section, each sentence's grade.
    var grades: [UInt32: [UInt32: SyncBy]] = [:]
    var extras: [ExtraSpan] = []
    /// Sentences the reader asked the voice to read (用朗读补上这段 in 微调).
    var voiced: Set<String> = []
    /// The recording's first sentence of the book, and its last.
    var first: (UInt32, UInt32)?
    var last: (UInt32, UInt32)?
    /// Each sentence's start and end in the recording.
    var times: [String: (Double, Double)] = [:]

    static func key(_ section: UInt32, _ sentence: UInt32) -> String { "\(section).\(sentence)" }

    init(map: SyncMap?, settings: SkipSettings, timings: Timings?) {
        self.settings = settings
        guard let map else { return }
        for r in map.rows {
            grades[r.section, default: [:]][r.sentence] = r.by
        }
        extras = map.extras
        for s in timings?.sentences ?? [] {
            if s.adjusted, s.start < 0 { voiced.insert(Self.key(s.section, s.sentence)) }
            if s.start >= 0, s.end > s.start { times[Self.key(s.section, s.sentence)] = (s.start, s.end) }
        }
        let timed = (timings?.sentences ?? []).filter { $0.start >= 0 && $0.end > $0.start }
        if let f = timed.min(by: { $0.start < $1.start }) { first = (f.section, f.sentence) }
        if let l = timed.max(by: { $0.end < $1.end }) { last = (l.section, l.sentence) }
    }

    func grade(_ section: UInt32, _ sentence: Int) -> SyncBy? { grades[section]?[UInt32(max(0, sentence))] }

    /// Not in the recording: skipped, unless the voice reads it (用朗读补上, or asked for in 微调).
    func skips(_ section: UInt32, _ sentence: Int) -> Bool {
        grade(section, sentence) == .unread && !settings.fillUnread && !voiced.contains(Self.key(section, UInt32(max(0, sentence))))
    }

    /// The whole chapter only followed as a whole.
    func chapterOnly(_ section: UInt32) -> Bool {
        guard let g = grades[section], !g.isEmpty else { return false }
        return g.values.contains(.chapter) && !g.values.contains(.auto)
    }

    /// The chapter's sentences the recording doesn't read.
    func unread(_ section: UInt32) -> [Int] {
        (grades[section] ?? [:]).filter { $0.value == .unread }.map { Int($0.key) }.sorted()
    }

    /// A sentence in a stretch not sure sentence by sentence starts from the stretch's first.
    func stretchStart(_ section: UInt32, _ sentence: Int) -> Int {
        guard grade(section, sentence) == .spread else { return sentence }
        var s = sentence
        while s > 0, grade(section, s - 1) == .spread { s -= 1 }
        return s
    }

    /// Contiguous `.spread` stretch containing `sentence`, or `nil` when alignment is confident
    /// or the whole chapter is only followed at chapter granularity.
    func unsureStretch(_ section: UInt32, _ sentence: Int) -> ClosedRange<Int>? {
        guard !chapterOnly(section), grade(section, sentence) == .spread else { return nil }
        let first = stretchStart(section, sentence)
        var last = sentence
        while grade(section, last + 1) == .spread { last += 1 }
        return first...last
    }

    /// 片头: before the recording's first sentence.
    var head: ExtraSpan? { extras.first { $0.place == .head } }

    func isFirst(_ section: UInt32, _ sentence: Int) -> Bool {
        first.map { $0.0 == section && $0.1 == UInt32(max(0, sentence)) } ?? false
    }

    /// What the recording has right after this sentence and plays (not skipped by the settings):
    /// talk in the middle, or 片尾 after the last.
    func extra(after section: UInt32, _ sentence: Int) -> ExtraSpan? {
        guard let end = times[Self.key(section, UInt32(max(0, sentence)))]?.1 else { return nil }
        return extras.first { e in
            abs(e.t0 - end) < 0.5 && e.t1 - e.t0 >= 1 && (e.place == .middle && !settings.middle || e.place == .tail && !settings.headTail)
        }
    }
}

/// Reads a sentence's stretch of the recording as audio the player can play. Off the main actor:
/// the player asks for the next sentences while one plays.
nonisolated final class Recording: @unchecked Sendable {
    private let dir: URL
    private let files: [String]
    private let starts: [Double]
    /// Protects fast in-memory `timings` and its O(1)/O(log K) indices; never held across blocking audio I/O.
    private let timingsLock = NSLock()
    /// Serializes `AVAudioFile` opening and disk `read(into:frameCount:)` independently of metadata reads.
    private let ioLock = NSLock()
    private var timings: Timings
    private var indexByKey: [UInt64: Int] = [:]
    private var heardBySection: [UInt32: [Timings.Sentence]] = [:]
    private var open: [Int: AVAudioFile] = [:]

    private static func sentenceKey(_ section: UInt32, _ sentence: UInt32) -> UInt64 {
        (UInt64(section) << 32) | UInt64(sentence)
    }

    private static func buildIndices(for timings: Timings) -> ([UInt64: Int], [UInt32: [Timings.Sentence]]) {
        var byKey: [UInt64: Int] = [:]
        byKey.reserveCapacity(timings.sentences.count)
        var bySec: [UInt32: [Timings.Sentence]] = [:]
        for (i, s) in timings.sentences.enumerated() {
            let k = sentenceKey(s.section, s.sentence)
            if byKey[k] == nil { byKey[k] = i }
            if s.start >= 0 {
                bySec[s.section, default: []].append(s)
            }
        }
        return (byKey, bySec)
    }

    init(dir: URL, audiobook: Audiobook, timings: Timings) {
        self.dir = dir
        files = audiobook.files
        var at = 0.0
        starts = audiobook.seconds.map { s in defer { at += s }; return at }
        self.timings = timings
        let (byKey, bySec) = Self.buildIndices(for: timings)
        self.indexByKey = byKey
        self.heardBySection = bySec
    }

    func update(_ timings: Timings) {
        let (byKey, bySec) = Self.buildIndices(for: timings)
        timingsLock.withLock {
            self.timings = timings
            self.indexByKey = byKey
            self.heardBySection = bySec
        }
    }

    /// The sentence in the narrator's voice, or nil when the recording doesn't have it; from
    /// `from` seconds when that's inside it (a word found by 搜索).
    func speech(section: UInt32, sentence: Int, from: Double? = nil) -> Speech? {
        guard sentence >= 0 else { return nil }
        let key = Self.sentenceKey(section, UInt32(sentence))
        let t: Timings.Sentence? = timingsLock.withLock {
            indexByKey[key].map { timings.sentences[$0] }
        }
        guard let t, t.start >= 0, t.end > t.start else { return nil }
        let start = from.map { min(max($0, t.start), t.end - 0.05) } ?? t.start
        return clip(from: start, to: t.end)
    }

    /// Where the sentence starts in the recording.
    func start(section: UInt32, sentence: Int) -> Double? {
        guard sentence >= 0 else { return nil }
        let key = Self.sentenceKey(section, UInt32(sentence))
        return timingsLock.withLock {
            guard let idx = indexByKey[key] else { return nil }
            let st = timings.sentences[idx].start
            return st >= 0 ? st : nil
        }
    }

    /// Seconds of the recording from this sentence to the end of its chapter, for 本章还剩.
    func secondsLeft(section: UInt32, sentence: Int) -> Double? {
        let target = UInt32(max(0, sentence))
        return timingsLock.withLock {
            guard let here = heardBySection[section], let end = here.last?.end else { return nil }
            var lo = 0
            var hi = here.count
            while lo < hi {
                let mid = lo + ((hi - lo) >> 1)
                if here[mid].sentence < target {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            guard lo < here.count else { return nil }
            return max(0, end - here[lo].start)
        }
    }

    /// Any stretch of the recording, for 试听.
    func clip(from start: Double, to end: Double) -> Speech? {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard let i = starts.lastIndex(where: { $0 <= start }), let file = file(i) else { return nil }
        let rate = file.processingFormat.sampleRate
        let from = AVAudioFramePosition((start - starts[i]) * rate)
        let count = AVAudioFrameCount(max(0, min((end - start) * rate, Double(file.length - from))))
        guard count > 0, from < file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return nil }
        file.framePosition = max(0, from)
        do { try file.read(into: buffer, frameCount: count) } catch { return nil }
        return Speech.make(from: [buffer])
    }

    /// Loudness around a moment, for the 微调 waveform: `bars` values 0–1 from `start` to `end`.
    func levels(from start: Double, to end: Double, bars: Int) -> [Float] {
        guard let speech = clip(from: max(0, start), to: end), let data = speech.buffer.floatChannelData?[0] else { return [] }
        let n = Int(speech.buffer.frameLength)
        let per = max(1, n / bars)
        var out: [Float] = []
        for b in 0 ..< bars {
            let lo = b * per, hi = min(n, lo + per)
            guard lo < hi else { out.append(0); continue }
            var peak: Float = 0
            for k in stride(from: lo, to: hi, by: 8) { peak = max(peak, abs(data[k])) }
            out.append(peak)
        }
        let top = max(out.max() ?? 1, 0.01)
        return out.map { $0 / top }
    }

    private func file(_ i: Int) -> AVAudioFile? {
        if let f = open[i] { return f }
        guard files.indices.contains(i), let f = try? AVAudioFile(forReading: dir.appending(path: files[i])) else { return nil }
        open[i] = f
        return f
    }
}

@Observable
final class Audiobooks {
    /// The one the app uses; set when the library opens.
    static var shared: Audiobooks?

    private(set) var all: [Audiobook] = []
    /// The one being made, while it is.
    private(set) var job: Job?
    /// Just imported, waiting to be paired with an e-book.
    var pairing: Audiobook?
    /// The 合成 page to show: the one being made, or how one came out.
    var showing: String?

    @ObservationIgnored private let core: YuyueCore
    @ObservationIgnored let dir: URL
    /// The library's folder, where the alignment model is kept.
    @ObservationIgnored let dataDir: URL
    @ObservationIgnored private var recordings: [String: Recording] = [:]
    /// 听写、精修 in the background, toward the recording's map.
    @ObservationIgnored private lazy var work = AudiobookWork(core: core, dataDir: dataDir)

    nonisolated static let extensions: Set<String> = ["m4b", "m4a", "mp3", "aac", "wav", "aiff", "flac"]
    /// Formats that are always locked (Audible's, the old iTunes Store's).
    nonisolated static let locked: Set<String> = ["aa", "aax", "aaxc", "m4p"]
    /// 以后同名的书都这样配.
    static let autoPairKey = "audiobooks.autoPair"

    /// Removed on this device: what the log says of them isn't taken in again.
    private var removedHere: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "audiobooks.removedHere") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "audiobooks.removedHere") }
    }

    init(core: YuyueCore, dataDir: URL) {
        self.core = core
        self.dataDir = dataDir
        dir = dataDir.appending(path: "audiobooks", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
        // Defer multi-MB `timings.json` sync comparison until after cold-start Frame 1 renders.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            self?.adopt()
        }
        #if os(macOS)
        // A Mac does the whole of each laid-out recording, a little after opening.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self else { return }
            for a in all where a.book != nil { work(on: a.id, at: nil) }
        }
        #endif
    }

    /// The new lay-out of recording `id` is made: its times go into the timings everything else
    /// reads (朗读 in the narrator's voice, 微调, the sync log).
    func adoptMap(_ id: String) {
        guard let a = all.first(where: { $0.id == id }), a.book != nil, job?.audiobook != id,
              let map = try? core.audiobookMap(bookId: id), !map.rows.isEmpty else { return }
        let existing = timings(a)
        let t = Timings(map: map, keeping: existing, through: a.total)
        guard t != existing else { return }
        save(t, for: a)
    }

    // MARK: 文字版

    /// 转成文字 under way, by recording.
    @Observable final class TextJob {
        let files: Int
        let total: Double
        var file = 0
        var heard = 0.0
        var problem: String?
        let started = Date()
        init(files: Int, total: Double) { self.files = files; self.total = total }
        var fraction: Double { total > 0 ? min(1, heard / total) : 0 }
        var left: Double? {
            let spent = Date().timeIntervalSince(started)
            guard fraction > 0.03, spent > 5 else { return nil }
            return spent / fraction * (1 - fraction)
        }
    }

    private(set) var textJobs: [String: TextJob] = [:]
    private var textTasks: [String: Task<Void, Never>] = [:]

    // MARK: 边听边转（章节实时逐字稿，首屏片刻即出）

    /// Live progressive chapter transcript lines keyed by `"\(bookID)#\(chapterIndex)"`.
    private(set) var liveTranscriptLines: [String: [AudiobookTranscriptLine]] = [:]
    /// Live progressive status text while transcribing a chapter (`"正在识别首屏文字…"` / `"边听边转 · 24%"`).
    private(set) var liveTranscriptStatus: [String: String] = [:]
    /// Live progressive completion fraction (`0...1`) while transcribing a chapter.
    private(set) var liveTranscriptFraction: [String: Double] = [:]
    /// Last error notice for a chapter's live transcription, if any.
    private(set) var liveTranscriptError: [String: String] = [:]
    /// Per-book transcription language override (`"auto"` = acoustic auto-detection).
    private(set) var liveTranscriptLangOverrides: [String: String] = [:]
    private var liveTranscriptTasks: [String: Task<Void, Never>] = [:]

    static var transcriptLanguageOptions: [(code: String, label: String)] {
        [
            ("auto", String(localized: "自动识别")),
            ("zh", String(localized: "中文")),
            ("en", "English"),
            ("ja", "日本語"),
            ("ko", "한국어"),
            ("yue", String(localized: "粤语")),
            ("fr", "Français"),
            ("de", "Deutsch"),
            ("es", "Español"),
        ]
    }

    func transcriptLanguage(for bookID: String) -> String {
        if let cached = liveTranscriptLangOverrides[bookID] { return cached }
        let stored = UserDefaults.standard.string(forKey: "audiobook.transcriptLang.\(bookID)")
        let normalized = CohereListener.normalizeRequestLanguage(stored ?? "auto")
        return normalized
    }

    func transcriptLanguageLabel(for bookID: String) -> String {
        let code = transcriptLanguage(for: bookID)
        return Self.transcriptLanguageOptions.first(where: { $0.code == code })?.label ?? code
    }

    func setTranscriptLanguage(_ code: String, for bookID: String) {
        let normalized = CohereListener.normalizeRequestLanguage(code)
        liveTranscriptLangOverrides[bookID] = normalized
        UserDefaults.standard.set(normalized, forKey: "audiobook.transcriptLang.\(bookID)")
    }

    static func liveTranscriptKey(bookID: String, chapter: Int) -> String {
        "\(bookID)#\(chapter)"
    }

    private func liveTranscriptCacheURL(bookID: String, chapter: Int) -> URL {
        folder(bookID).appending(path: "live_transcript_v2_ch\(chapter).json")
    }

    func isLiveTranscribing(bookID: String, chapter: Int) -> Bool {
        liveTranscriptTasks[Self.liveTranscriptKey(bookID: bookID, chapter: chapter)] != nil
    }

    /// Loads cached live transcript lines for a chapter from disk into memory if available.
    func loadLiveTranscriptIfCached(bookID: String, chapter: Int) {
        let key = Self.liveTranscriptKey(bookID: bookID, chapter: chapter)
        guard liveTranscriptLines[key] == nil else { return }
        let url = liveTranscriptCacheURL(bookID: bookID, chapter: chapter)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AudiobookTranscriptLine].self, from: data),
              !decoded.isEmpty else { return }
        liveTranscriptLines[key] = decoded
    }

    func cancelLiveChapterTranscript(bookID: String, chapter: Int) {
        let key = Self.liveTranscriptKey(bookID: bookID, chapter: chapter)
        liveTranscriptTasks[key]?.cancel()
        liveTranscriptTasks[key] = nil
        liveTranscriptStatus[key] = nil
        liveTranscriptFraction[key] = nil
    }

    /// Focus-first progressive chapter transcription (modeled after `PodcastHub.startTranscription`):
    /// transcribes a fast 25s window right around `anchorInChapter` first so live text appears within
    /// seconds, then streams forward in 45s chunks and wraps around to earlier audio in the chapter.
    func startLiveChapterTranscript(
        audio: BookSummary,
        chapter: Int,
        anchorInChapter: Double,
        forceRestart: Bool = false
    ) {
        let key = Self.liveTranscriptKey(bookID: audio.id, chapter: chapter)
        if liveTranscriptTasks[key] != nil { return }
        guard let rec = try? core.audioRecording(bookId: audio.id),
              rec.chapters.indices.contains(chapter) else { return }

        if forceRestart {
            liveTranscriptLines[key] = []
            try? FileManager.default.removeItem(at: liveTranscriptCacheURL(bookID: audio.id, chapter: chapter))
        } else {
            loadLiveTranscriptIfCached(bookID: audio.id, chapter: chapter)
        }

        let ch = rec.chapters[chapter]
        let chStart = ch.start
        let chDuration = max(0.1, ch.seconds)
        let chEnd = chStart + chDuration
        let files = rec.files
        let dataDir = self.dataDir
        // Never trust filename-guessed `audio.language` (e.g. `[Chinese]Call to Arms` → `"en"`);
        // default to `"auto"` acoustic detection unless the user explicitly selected a language.
        let initialLang = transcriptLanguage(for: audio.id)
        let cacheURL = liveTranscriptCacheURL(bookID: audio.id, chapter: chapter)
        // Remove any legacy pre-v2 cache that may have used filename-guessed English.
        try? FileManager.default.removeItem(at: folder(audio.id).appending(path: "live_transcript_ch\(chapter).json"))

        // Focus-first slices in book-global seconds.
        let clampedAnchor = max(0.0, min(max(0.0, chDuration - 12.0), floor(max(0.0, anchorInChapter) / 10.0) * 10.0))
        let focus = chStart + clampedAnchor
        let firstSpan = 25.0
        let laterSpan = 45.0
        var slices: [(Double, Double)] = []
        let firstEnd = min(chEnd, focus + firstSpan)
        if firstEnd > focus + 0.05 {
            slices.append((focus, firstEnd))
        }
        var cursor = firstEnd
        while cursor < chEnd - 0.05 {
            let end = min(chEnd, cursor + laterSpan)
            slices.append((cursor, end))
            cursor = end
        }
        cursor = chStart
        while cursor < focus - 0.05 {
            let end = min(focus, cursor + laterSpan)
            slices.append((cursor, end))
            cursor = end
        }
        guard !slices.isEmpty else { return }

        liveTranscriptError[key] = nil
        liveTranscriptStatus[key] = String(localized: "正在识别首屏文字…")
        liveTranscriptFraction[key] = 0.02

        liveTranscriptTasks[key] = Task { [weak self] in
            defer {
                self?.liveTranscriptTasks[key] = nil
                self?.liveTranscriptStatus[key] = nil
                self?.liveTranscriptFraction[key] = nil
                CohereListener.releaseIdleSessions()
            }

            if CohereListener.enginePref == .cohere,
               CohereListener.runtimeAvailable(),
               CohereListener.supportsLanguage(initialLang),
               !CohereListener.installed(dataDir) {
                self?.liveTranscriptStatus[key] = String(localized: "正在准备离线识别模型…")
                try? await CohereListener.ensure(dataDir) { [weak self] frac in
                    let pct = Int((frac * 100.0).rounded())
                    Task { @MainActor [weak self] in
                        guard let self, self.liveTranscriptTasks[key] != nil else { return }
                        self.liveTranscriptStatus[key] = String(localized: "正在下载离线模型 · \(pct)%…")
                    }
                }
                guard !Task.isCancelled else { return }
                self?.liveTranscriptStatus[key] = String(localized: "正在识别首屏文字…")
            }

            // Precompute book-global [start, end) ranges for every audio file.
            var fileRanges: [(file: AudioFile, start: Double, end: Double)] = []
            var fileOffset = 0.0
            for f in files {
                fileRanges.append((f, fileOffset, fileOffset + f.seconds))
                fileOffset += f.seconds
            }

            var activeLang = initialLang
            var doneSec = 0.0
            for (idx, (s0, s1)) in slices.enumerated() {
                guard !Task.isCancelled else { return }
                if idx > 0 {
                    let pct = min(99, max(1, Int(((doneSec / chDuration) * 100.0).rounded())))
                    self?.liveTranscriptStatus[key] = String(localized: "边听边转 · \(pct)%")
                    self?.liveTranscriptFraction[key] = min(0.99, doneSec / chDuration)
                }

                var sliceWords: [HeardWord] = []
                for entry in fileRanges {
                    let ov0 = max(s0, entry.start)
                    let ov1 = min(s1, entry.end)
                    guard ov1 > ov0 + 0.05 else { continue }
                    let url = URL(filePath: entry.file.path)
                    let spans = [AudioSpan(t0: ov0, t1: ov1)]
                    var handledByCohere = false

                    if CohereListener.shouldUse(dataDir: dataDir, lang: activeLang) {
                        do {
                            let detailed = try await CohereListener.transcribeFileDetailed(
                                dataDir,
                                url: url,
                                spans: spans,
                                lang: activeLang,
                                punctuated: true,
                                offset: entry.start,
                                vadSplit: true
                            )
                            guard !Task.isCancelled else { return }
                            if activeLang == "auto",
                               let det = detailed.detectedLanguage?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !det.isEmpty,
                               det.caseInsensitiveCompare("auto") != .orderedSame {
                                activeLang = CohereListener.normalizeRequestLanguage(det)
                            }
                            sliceWords.append(contentsOf: detailed.words)
                            handledByCohere = true
                        } catch is CancellationError {
                            return
                        } catch let asrError as AsrError {
                            if case let .Failed(kind, _) = asrError, kind == .aborted { return }
                        } catch {
                            NSLog("CohereListener live chapter fallback: \(error.localizedDescription)")
                        }
                    }

                    if !handledByCohere {
                        let res = await Transcriber.words(
                            url: url,
                            spans: spans,
                            lang: activeLang,
                            offset: entry.start,
                            punctuated: true,
                            dataDir: dataDir,
                            vadSplit: true,
                            allowCohere: false
                        )
                        guard !Task.isCancelled else { return }
                        switch res {
                        case .transcribe(let w):
                            sliceWords.append(contentsOf: w)
                        case .failed(let reason):
                            if (self?.liveTranscriptLines[key]?.isEmpty ?? true) {
                                self?.liveTranscriptError[key] = reason
                                return
                            }
                        default:
                            return
                        }
                    }
                }

                doneSec += max(0.0, s1 - s0)
                if !sliceWords.isEmpty {
                    let sentenceLang = activeLang == "auto"
                        ? (Locale.current.language.languageCode?.identifier ?? "zh")
                        : activeLang
                    let sentences = podcastSentencesFromWords(
                        words: sliceWords,
                        defaultSpeaker: nil,
                        language: sentenceLang
                    )
                    let newLines: [AudiobookTranscriptLine] = sentences.enumerated().compactMap { offsetIdx, s in
                        let trimmed = s.textOrig.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return nil }
                        let t0 = max(chStart, s.t0)
                        let t1 = max(t0 + 0.1, min(chEnd, s.t1))
                        return AudiobookTranscriptLine(
                            id: String(format: "live-%d-%.2f-%d", chapter, t0, offsetIdx),
                            startSec: t0,
                            endSec: t1,
                            text: trimmed
                        )
                    }

                    if let self, !newLines.isEmpty {
                        var merged = (self.liveTranscriptLines[key] ?? []).filter { line in
                            let mid = (line.startSec + line.endSec) / 2.0
                            return mid < s0 - 0.1 || mid > s1 + 0.1
                        }
                        merged.append(contentsOf: newLines)
                        merged.sort { $0.startSec < $1.startSec }
                        self.liveTranscriptLines[key] = merged
                        if let encoded = try? JSONEncoder().encode(merged) {
                            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try? encoded.write(to: cacheURL, options: .atomic)
                        }
                    }
                }
            }
        }
    }

    /// Cancel all live chapter transcripts for a given audiobook (e.g. before starting e-book alignment
    /// so ASR never contends with itself on CPU/GPU).
    func cancelLiveTranscripts(forBookID bookID: String) {
        let prefix = "\(bookID)#"
        for key in liveTranscriptTasks.keys where key.hasPrefix(prefix) {
            liveTranscriptTasks[key]?.cancel()
            liveTranscriptTasks[key] = nil
            liveTranscriptStatus[key] = nil
            liveTranscriptFraction[key] = nil
        }
    }

    func cancelBackgroundTranscription() {
        for task in textTasks.values {
            task.cancel()
        }
        textTasks.removeAll()
        for task in liveTranscriptTasks.values {
            task.cancel()
        }
        liveTranscriptTasks.removeAll()
        liveTranscriptStatus.removeAll()
        liveTranscriptFraction.removeAll()
        work.suspendForBackground()
    }

    /// 没有电子书: the whole recording transcribed with care on this device, made into a book, and
    /// laid against it like any e-book.
    func makeTextVersion(_ audio: BookSummary, library: Library) {
        guard textJobs[audio.id] == nil, let rec = try? core.audioRecording(bookId: audio.id) else { return }
        let job = TextJob(files: rec.files.count, total: rec.seconds)
        textJobs[audio.id] = job
        let core = core
        let dataDir = library.dataDir
        let lang = transcriptLanguage(for: audio.id)
        textTasks[audio.id] = Task { [weak self] in
            defer {
                self?.textTasks[audio.id] = nil
                CohereListener.releaseIdleSessions()
            }
            if CohereListener.enginePref == .cohere,
               CohereListener.runtimeAvailable(),
               CohereListener.supportsLanguage(lang),
               !CohereListener.installed(dataDir) {
                try? await CohereListener.ensure(dataDir) { _ in }
            }
            guard !Task.isCancelled else {
                self?.textJobs[audio.id] = nil
                return
            }
            var words: [HeardWord] = []
            var offset = 0.0
            for (i, f) in rec.files.enumerated() {
                guard !Task.isCancelled else {
                    self?.textJobs[audio.id] = nil
                    return
                }
                job.file = i
                // Ten minutes at a time, so a long file shows how far it's got.
                var from = 0.0
                while from < f.seconds {
                    guard !Task.isCancelled else {
                        self?.textJobs[audio.id] = nil
                        return
                    }
                    let to = min(f.seconds, from + 600)
                    let r = await Transcriber.words(url: URL(filePath: f.path), spans: [AudioSpan(t0: offset + from, t1: offset + to)], lang: lang, offset: offset, punctuated: true, dataDir: dataDir, vadSplit: true)
                    guard !Task.isCancelled else {
                        self?.textJobs[audio.id] = nil
                        return
                    }
                    guard case let .transcribe(got) = r else {
                        job.problem = String(localized: "转写尚未完成，请重试以继续")
                        self?.textJobs[audio.id] = nil
                        return
                    }
                    words += got
                    from = to
                    job.heard = offset + from
                }
                offset += f.seconds
            }
            guard !Task.isCancelled else {
                self?.textJobs[audio.id] = nil
                return
            }
            let made = await Self.makeTextVersion(core, bookID: audio.id, words: words, title: audio.title)
            self?.textJobs[audio.id] = nil
            guard let made else { return }
            library.reload()
            library.pair(audio, with: made)
        }
    }

    @concurrent nonisolated private static func makeTextVersion(_ core: YuyueCore, bookID: String, words: [HeardWord], title: String) async -> BookSummary? {
        try? core.audiobookMakeTextVersion(bookId: bookID, words: words, title: title)
    }

    /// Toward the map of recording `id` (an 有声书 on the shelf), nearest `at` seconds first.
    func work(on id: String, at: Double?) {
        guard let a = all.first(where: { $0.id == id }), a.book != nil, (try? core.audioRecording(bookId: id)) != nil else { return }
        work.start(id, book: a.book, at: at, folder: folder(id))
    }

    private func load() {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        all = ids.compactMap { id in
            (try? Data(contentsOf: folder(id).appending(path: "info.json"))).flatMap { try? JSONDecoder().decode(Audiobook.self, from: $0) }
        }
        .sorted { $0.title < $1.title }
    }

    /// After 同步 brought one in, or changed one's timings.
    func reload() {
        recordings = [:]
        timingsCache = [:]
        load()
        adopt()
    }

    // MARK: 同步

    /// What another device laid out comes in through the sync log: where each sentence is and
    /// which e-book the recording goes with. Here it's taken in for every recording this device
    /// has (its own copy, same id).
    private func adopt() {
        guard let pairs = try? core.listeningPairs() else { return }
        var changed = false
        // One being made here is this device's to write.
        let removed = removedHere
        for pair in pairs where job?.audiobook != pair.recording && !removed.contains(pair.recording) {
            guard let l = try? core.listening(recording: pair.recording) else { continue }
            var a: Audiobook
            if let mine = all.first(where: { $0.id == pair.recording }) {
                a = mine
            } else {
                // An 有声书 on this shelf that another device laid out: link its files in.
                guard let shelf = try? core.book(id: pair.recording).summary, shelf.available, shelf.format == .audio,
                      let added = try? add(shelf: shelf) else { continue }
                a = added
            }
            let t = Timings(l)
            if timings(a) != t {
                timingsCache[a.id] = t
                if let data = try? JSONEncoder().encode(t) { try? data.write(to: folder(a.id).appending(path: "timings.json"), options: .atomic) }
                recordings[a.id]?.update(t)
                NotificationCenter.default.post(name: Self.timingsChanged, object: a.id)
                changed = true
            }
            let made = l.madeMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            if a.book != l.book || a.made != made || a.took != l.took || a.introSkipped != l.introSkipped {
                a.book = l.book
                a.made = made
                a.took = l.took
                a.introSkipped = l.introSkipped
                write(a)
                changed = true
            }
        }
        if changed {
            recordings = [:]
            timingsCache = [:]
        }
    }

    /// This device's lay-out into the sync log.
    private func push(_ a: Audiobook, _ t: Timings) {
        guard let book = a.book else { return }
        try? core.saveListening(listening: t.listening(recording: a.id, book: book, audiobook: a))
    }

    func folder(_ id: String) -> URL { dir.appending(path: id, directoryHint: .isDirectory) }

    func save(_ a: Audiobook) {
        write(a)
        if a.book != nil, let t = timings(a) { push(a, t) }
    }

    private func write(_ a: Audiobook) {
        if let data = try? JSONEncoder().encode(a) { try? data.write(to: folder(a.id).appending(path: "info.json"), options: .atomic) }
        if let i = all.firstIndex(where: { $0.id == a.id }) { all[i] = a } else { all.append(a) }
    }

    /// The recording laid against `book`.
    func audiobook(for book: String) -> Audiobook? {
        all.first { $0.book == book }
    }

    @ObservationIgnored private var timingsCache: [String: Timings] = [:]

    func timings(_ a: Audiobook) -> Timings? {
        if let hit = timingsCache[a.id] { return hit }
        guard let loaded = (try? Data(contentsOf: folder(a.id).appending(path: "timings.json"))).flatMap({ try? JSONDecoder().decode(Timings.self, from: $0) }) else {
            return nil
        }
        timingsCache[a.id] = loaded
        return loaded
    }

    func save(_ t: Timings, for a: Audiobook) {
        timingsCache[a.id] = t
        if let data = try? JSONEncoder().encode(t) { try? data.write(to: folder(a.id).appending(path: "timings.json"), options: .atomic) }
        recordings[a.id]?.update(t)
        NotificationCenter.default.post(name: Self.timingsChanged, object: a.id)
        push(all.first { $0.id == a.id } ?? a, t)
    }

    /// Posted with the audiobook's id after 微调 saves its timings, for the pages showing them.
    static let timingsChanged = Notification.Name("yuyue.audiobook.timings")

    /// For the player: the narrator's voice for `book`, once some of it has been laid out.
    func recording(for book: String) -> Recording? {
        guard let a = audiobook(for: book) else { return nil }
        if let r = recordings[a.id] { return r }
        guard let t = timings(a) else { return nil }
        let r = Recording(dir: folder(a.id), audiobook: a, timings: t)
        recordings[a.id] = r
        return r
    }

    // MARK: 这本录音

    /// What the map says about the book `book` (the e-book) for reading along with its recording.
    func guide(for book: String) -> RecordingGuide? {
        guard let a = audiobook(for: book) else { return nil }
        return RecordingGuide(map: try? core.audiobookMap(bookId: a.id), settings: settings(a.id), timings: timings(a))
    }

    /// A recording's own settings (片头片尾, 章间音乐, 人声, 停顿, 朗读补上), synced.
    func settings(_ recording: String) -> SkipSettings {
        (try? core.audiobookSkipSettings(bookId: recording)) ?? SkipSettings(headTail: true, middle: false, shortenChapterGaps: true, clearerVoice: false, shortenPauses: false, fillUnread: false, wordFollow: false)
    }

    func set(_ s: SkipSettings, for recording: String) {
        try? core.audiobookSetSkipSettings(bookId: recording, s: s)
        NotificationCenter.default.post(name: Self.timingsChanged, object: recording)
    }

    // MARK: Bringing one in

    /// A recording's files (one book in one or more files) into the library, waiting to be paired.
    func add(_ urls: [URL]) async throws -> Audiobook {
        let files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = files.first else { throw CocoaError(.fileNoSuchFile) }
        let id = UUID().uuidString.lowercased()
        let folder = folder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var names: [String] = []
        var seconds: [Double] = []
        do {
            for (i, url) in files.enumerated() {
                let name = String(format: "%03d.", i) + url.pathExtension.lowercased()
                try FileManager.default.copyItem(at: url, to: folder.appending(path: name))
                guard let f = try? AVAudioFile(forReading: folder.appending(path: name)), f.length > 0 else {
                    throw AudiobookError.unreadable(url.lastPathComponent)
                }
                names.append(name)
                seconds.append(Double(f.length) / f.processingFormat.sampleRate)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let (title, author) = await AudioImporter.metadata(first, folderName: urls.count > 1 ? first.deletingLastPathComponent().lastPathComponent : nil)
        let a = Audiobook(id: id, title: title, author: author, files: names, seconds: seconds)
        save(a)
        if let cover = await AudioImporter.cover(first) { try? cover.write(to: folder.appending(path: "cover.jpg")) }
        return a
    }

    /// An 有声书 on the shelf, to lay against its e-book: its files linked in (the same disk, so
    /// no second copy), under the shelf book's id.
    func add(shelf book: BookSummary) throws -> Audiobook {
        if let a = all.first(where: { $0.id == book.id }) { return a }
        removedHere.remove(book.id)
        let r = try core.audioRecording(bookId: book.id)
        let folder = folder(book.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var names: [String] = []
        for f in r.files {
            let source = URL(filePath: f.path)
            let name = source.lastPathComponent
            let target = folder.appending(path: name)
            if !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                do { try FileManager.default.linkItem(at: source, to: target) } catch { try FileManager.default.copyItem(at: source, to: target) }
            }
            names.append(name)
        }
        if let cover = book.coverPath { try? FileManager.default.copyItem(at: URL(filePath: cover), to: folder.appending(path: "cover.jpg")) }
        let a = Audiobook(id: book.id, title: book.title, author: book.authors.first, files: names, seconds: r.files.map(\.seconds))
        save(a)
        return a
    }

    func coverURL(_ a: Audiobook) -> URL? {
        let url = folder(a.id).appending(path: "cover.jpg")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// Off this device. Where its sentences are stays in the sync log: the other devices keep
    /// their own copies of the recording. It isn't taken in again here from the log, until it's
    /// laid out again by hand.
    func remove(_ a: Audiobook) {
        if job?.audiobook == a.id { job?.cancel() }
        work.stop(a.id)
        try? FileManager.default.removeItem(at: folder(a.id))
        removedHere.insert(a.id)
        recordings[a.id] = nil
        timingsCache[a.id] = nil
        all.removeAll { $0.id == a.id }
    }

    /// The e-book on the shelf that is the same book: same title once the extras are taken off
    /// (有声书, 播讲, brackets), and the same author when both say one.
    func match(_ a: Audiobook, in books: [BookSummary]) -> BookSummary? {
        let want = Self.plain(a.title)
        if let id = (UserDefaults.standard.dictionary(forKey: Self.pairsKey) as? [String: String])?[want],
           let book = books.first(where: { $0.id == id && $0.available }) {
            return book
        }
        let candidates = books.filter { $0.available && $0.format != .pdf && $0.format != .audio }
        let same = candidates.filter { Self.plain($0.title) == want }
        let near = same.isEmpty ? candidates.filter { want.count >= 2 && (Self.plain($0.title).contains(want) || want.contains(Self.plain($0.title))) && Self.plain($0.title).count >= 2 } : same
        guard !near.isEmpty else { return nil }
        if let author = a.author.map(Self.plain), !author.isEmpty,
           let both = near.first(where: { $0.authors.contains { author.contains(Self.plain($0)) || Self.plain($0).contains(author) } }) {
            return both
        }
        return near.first
    }

    private static let plainBracketsRegex = /[（(【\[《].*?[)）】\]》]/
    private static let plainAudioRegex = /有声(?:书|小说|版)?/
    private static let plainEditionRegex = /(?:全集|完整版|精品|播讲|朗读|演播)/
    private static let plainLeadingNumRegex = /^\d+[\s._-]*/

    static func plain(_ s: String) -> String {
        var t = s.lowercased()
        t.replace(Self.plainBracketsRegex, with: "")
        t.replace(Self.plainAudioRegex, with: "")
        t.replace(Self.plainEditionRegex, with: "")
        t.replace(Self.plainLeadingNumRegex, with: "")
        return t.filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Making it

    /// Lays the recording against `book` on this device (强制对齐): a file at a time through the
    /// alignment model, the sentences laid out again after each, so chapters can be listened to
    /// as they come.
    func make(_ a: Audiobook, with book: BookSummary, focusChapter: Int? = nil, showSheet: Bool = true) {
        var a = a
        a.book = book.id
        a.made = nil
        // One job at a time: one already running (合成 again, another recording) stops first, or
        // the two would run the model side by side and write each other's timings.
        job?.cancel()
        cancelLiveTranscripts(forBookID: a.id)
        // Another recording of the same book gives way.
        for other in all where other.book == book.id && other.id != a.id { remove(other) }
        save(a)
        pairing = nil
        showing = showSheet ? a.id : nil
        let chapterCount = (try? core.audioRecording(bookId: a.id))?.chapters.count ?? a.files.count
        let sectionCount = (try? core.book(id: book.id).sections.filter { $0.sentences > 0 }.count) ?? 0
        let job = Job(
            audiobook: a.id,
            bookTitle: book.title,
            total: a.total,
            sections: sectionCount,
            totalChapters: max(1, chapterCount)
        )
        self.job = job
        AirTraffic.trackAudioFeatureUsed(kind: "audiobook_align")
        job.task = Task { [weak self] in
            await self?.run(job, a, book, focusChapter: focusChapter)
        }
    }

    private func run(_ job: Job, _ a: Audiobook, _ book: BookSummary, focusChapter: Int?) async {
        let started = Date()
        #if os(iOS)
        // A little longer when the app is left; past that it waits until it's back.
        let background = BackgroundTime(name: String(localized: "有声书合成"))
        defer { background.end() }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
        var usedCohere = false
        defer {
            if usedCohere {
                CohereListener.unload()
            }
        }
        do {
            let lang = book.language.isEmpty ? "auto" : book.language
            // Ensure Cohere Transcribe 2.0 when enabled and supported for this language (about 319 MB for Nano).
            if CohereListener.enginePref != .system,
               !CohereListener.deviceUnsupported,
               CohereListener.supportsLanguage(lang),
               !CohereListener.installed(dataDir) {
                job.step = .reading
                try await CohereListener.ensure(dataDir) { f in Task { @MainActor in job.downloaded = f } }
                job.downloaded = nil
            }
            try Task.checkCancellation()
            job.step = .transcribing

            // Build file global ranges and chapter spans so we align the active chapter FIRST
            // (getting real synced e-book text on screen in seconds instead of waiting hours).
            var fileRanges: [(url: URL, start: Double, end: Double)] = []
            var cursor = 0.0
            for (i, name) in a.files.enumerated() {
                let dur = a.seconds[i]
                fileRanges.append((folder(a.id).appending(path: name), cursor, cursor + dur))
                cursor += dur
            }
            let rawChapters: [(start: Double, end: Double)] = {
                if let rec = try? core.audioRecording(bookId: a.id), !rec.chapters.isEmpty {
                    return rec.chapters.map { ($0.start, $0.start + max(0.1, $0.seconds)) }
                }
                return fileRanges.map { ($0.start, $0.end) }
            }()
            job.totalChapters = max(1, rawChapters.count)

            let clampedFocus = focusChapter.map { max(0, min(rawChapters.count - 1, $0)) } ?? 0
            let chapterOrder = Array(clampedFocus ..< rawChapters.count) + Array(0 ..< clampedFocus)

            var allWords: [HeardWord] = []
            var heardTotal = 0.0

            for (orderIdx, chIdx) in chapterOrder.enumerated() {
                try Task.checkCancellation()
                let ch = rawChapters[chIdx]
                let isFocusChapter = (orderIdx == 0)
                // For the active chapter, start with a fast 150s slice so real e-book text appears
                // within seconds, then finish the chapter in 180s chunks; remaining chapters use 240s chunks.
                let firstSpan = isFocusChapter ? 150.0 : 240.0
                let restSpan = isFocusChapter ? 180.0 : 240.0
                var slices: [(Double, Double)] = []
                var pos = ch.start
                while pos < ch.end - 0.05 {
                    let span = slices.isEmpty ? firstSpan : restSpan
                    let next = min(ch.end, pos + span)
                    slices.append((pos, next))
                    pos = next
                }

                for (sliceIdx, (s0, s1)) in slices.enumerated() {
                    try Task.checkCancellation()
                    job.step = .transcribing
                    for entry in fileRanges {
                        let ov0 = max(s0, entry.start)
                        let ov1 = min(s1, entry.end)
                        guard ov1 > ov0 + 0.05 else { continue }
                        if CohereListener.shouldUse(dataDir: dataDir, lang: lang) {
                            usedCohere = true
                        }
                        let res = await Transcriber.words(
                            url: entry.url,
                            spans: [AudioSpan(t0: ov0, t1: ov1)],
                            lang: lang,
                            offset: entry.start,
                            punctuated: false,
                            dataDir: dataDir,
                            vadSplit: true
                        )
                        try Task.checkCancellation()
                        switch res {
                        case let .transcribe(got):
                            allWords.append(contentsOf: got)
                        case .returned:
                            throw CancellationError()
                        case let .failed(reason):
                            job.problem = reason
                            return
                        case .vad:
                            break
                        }
                    }
                    heardTotal += max(0, s1 - s0)
                    job.heard = min(a.total, heardTotal)

                    // Align immediately after the very first slice of the focus chapter so the user
                    // sees synced zero-typo e-book prose right away!
                    if isFocusChapter && sliceIdx == 0 && slices.count > 1 && !allWords.isEmpty {
                        let sorted = allWords.sorted { $0.t0 < $1.t0 }
                        job.step = .aligning
                        await layOutWords(a, sorted, through: max(s1, job.heard), job: job)
                        job.focusReady = true
                    }
                }

                // Align after every single chapter so progress saves permanently chapter-by-chapter.
                let sorted = allWords.sorted { $0.t0 < $1.t0 }
                job.transcribed = Date().timeIntervalSince(started)
                job.step = .aligning
                await layOutWords(a, sorted, through: max(ch.end, job.heard), job: job)
                job.alignedChapters = orderIdx + 1
                if isFocusChapter {
                    job.focusReady = true
                }
            }

            job.step = .checking
            let finalSorted = allWords.sorted { $0.t0 < $1.t0 }
            await layOutWords(a, finalSorted, through: a.total, job: job)
            var done = a
            done.made = .now
            done.took = Date().timeIntervalSince(started)
            save(done)
            job.step = .done
            if self.job === job { self.job = nil }
            work(on: done.id, at: nil)
            if showing != nil {
                Self.notify(String(localized: "《\(book.title)》有声书合成完成"), Timings.summary(timings(done)))
            }
        } catch is CancellationError {
            // Cancelled cleanly; any chapters already aligned remain saved in timings.json & Listening.
        } catch {
            job.problem = Library.isOutOfSpace(error) ? String(localized: "存储空间不足，下载离线语音识别模型需要约 700 MB 可用空间")
                : (error as? AudiobookError)?.message ?? (Library.offline(error) != nil ? String(localized: "离线语音识别模型下载失败，请检查网络后重试")
                : String(localized: "有声书同步未完成，请稍后重试"))
        }
    }

    @concurrent nonisolated private static func computeLayoutWords(
        core: YuyueCore,
        book: String,
        words: [HeardWord],
        through: Double,
        old: Timings?,
        timingsURL: URL
    ) async -> Timings? {
        guard let alignment = try? core.audiobookAlignWords(bookId: book, words: words, pauses: []) else { return nil }
        var t = Timings(alignment, through: through)
        // Moves made by hand stay (O(N) index lookup instead of O(N²)).
        if let old {
            var idxByKey: [UInt64: Int] = Dictionary(minimumCapacity: t.sentences.count)
            for (i, s) in t.sentences.enumerated() {
                idxByKey[(UInt64(s.section) << 32) | UInt64(s.sentence)] = i
            }
            for s in old.sentences where s.adjusted {
                let key = (UInt64(s.section) << 32) | UInt64(s.sentence)
                if let i = idxByKey[key] { t.sentences[i] = s }
            }
        }
        if let data = try? JSONEncoder().encode(t) {
            try? data.write(to: timingsURL, options: .atomic)
        }
        return t
    }

    private func layOutWords(_ a: Audiobook, _ words: [HeardWord], through: Double, job: Job) async {
        guard let book = a.book else { return }
        let old = timings(a)
        let url = folder(a.id).appending(path: "timings.json")
        guard let t = await Self.computeLayoutWords(core: core, book: book, words: words, through: through, old: old, timingsURL: url) else { return }
        timingsCache[a.id] = t
        recordings[a.id]?.update(t)
        NotificationCenter.default.post(name: Self.timingsChanged, object: a.id)
        push(all.first { $0.id == a.id } ?? a, t)
        job.timings = t
    }

    func cancel() {
        job?.cancel()
        job = nil
    }

    /// The sheet put away. A recording not paired stays: it's on the shelf as an 有声书 of its own.
    func dismiss() {
        pairing = nil
        showing = nil
        stopListening()
    }

    /// 换一本电子书: remembered, so the next recording of the same name goes to the same book.
    func remember(_ a: Audiobook, _ book: BookSummary) {
        var pairs = UserDefaults.standard.dictionary(forKey: Self.pairsKey) as? [String: String] ?? [:]
        pairs[Self.plain(a.title)] = book.id
        UserDefaults.standard.set(pairs, forKey: Self.pairsKey)
    }

    private static let pairsKey = "audiobooks.pairs"

    /// 以后同名的书都这样配, once it's been seen on the 配对 sheet.
    static var autoPair: Bool { UserDefaults.standard.object(forKey: autoPairKey) as? Bool == true }

    /// 片头 looked at: it's left out when listening anyway, so it only stops being asked about.
    func skipIntro(_ a: Audiobook) {
        var a = a
        a.introSkipped = true
        save(a)
    }

    // MARK: 试听

    @ObservationIgnored private lazy var clips = ClipPlayer()

    /// A stretch of the recording on its own, for 试听 on the result and 微调 pages.
    func listen(_ a: Audiobook, from start: Double, to end: Double) {
        guard let book = a.book, let r = recording(for: book) else { return }
        Task {
            guard let speech = await Self.clip(r, max(0, start), end) else { return }
            clips.play(speech)
        }
    }

    func stopListening() { clips.stop() }

    @concurrent nonisolated private static func clip(_ r: Recording, _ start: Double, _ end: Double) async -> Speech? {
        r.clip(from: start, to: end)
    }

    private static func askToNotify() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// 合成中: the four steps, how far, and each chapter as it's laid out.
@Observable
final class Job {
    enum Step: Int { case reading, transcribing, aligning, checking, done }

    let audiobook: String
    let bookTitle: String
    let total: Double
    let sections: Int
    var totalChapters: Int
    var alignedChapters = 0
    var focusReady = false
    var step = Step.reading
    /// Seconds of the recording heard so far.
    var heard = 0.0
    /// How long running the model took, once it's done.
    var transcribed: Double?
    /// 0–1 while the alignment model is being fetched.
    var downloaded: Double?
    var timings: Timings?
    var problem: String?
    let started = Date()
    @ObservationIgnored var task: Task<Void, Never>?

    init(audiobook: String, bookTitle: String = "", total: Double, sections: Int, totalChapters: Int = 1) {
        self.audiobook = audiobook
        self.bookTitle = bookTitle
        self.total = total
        self.sections = sections
        self.totalChapters = totalChapters
    }

    var fraction: Double { total > 0 ? min(1, heard / total) : 0 }

    /// Seconds left, from how fast it's gone so far.
    var left: Double? {
        let spent = Date().timeIntervalSince(started)
        guard fraction > 0.02, spent > 5 else { return nil }
        return spent / fraction * (1 - fraction)
    }

    func cancel() { task?.cancel() }
}

enum AudiobookError: Error {
    case unreadable(String)
    case locked(String)
    case language(String)
    case model

    var message: String {
        switch self {
        case .unreadable(let name): String(localized: "无法解析「\(name)」的音频，请尝试 M4B、MP3 或 M4A 格式")
        case .locked(let name): String(localized: "「\(name)」受 DRM 版权保护，无法打开，请使用未加密的音频文件")
        case .language(let l): String(localized: "当前设备暂不支持转写该语言（\(l)）")
        case .model: String(localized: "语音对齐模型未下载完整，请连接网络后重试")
        }
    }
}

extension Timings {
    /// `21 章已准备好，可以开始听`.
    static func summary(_ t: Timings?) -> String {
        guard let t else { return "" }
        return String(localized: "\(t.sections.count) 章已准备好，可以开始听")
    }
}

#if os(iOS)
/// A finite extension for work already in progress when iOS suspends the app.
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    isolated deinit { end() }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
