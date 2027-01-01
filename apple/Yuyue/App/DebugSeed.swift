import Foundation
#if DEBUG
#if os(macOS)
import AppKit
#endif
import AVFoundation
import YuyueCore

/// Test data made on launch, so a round between two scratch libraries (`-debugLibrary`,
/// `-debugSyncDir`) needs no clicking: the things one device makes for the other to receive.
///
///   -debugAudiobook <audio file> -debugAudiobookBook <part of a shelf book's title>
///       adds the recording and lays it against that book (合成), once.
///   -debugPodcast 1
///       makes the 开源动态 show from its template, if there's no show, and writes an episode.
extension Library {
    func debugSeed() {
        let d = UserDefaults.standard
        // -debugImportDir <folder in Documents>: imports every file in it (test books copied onto
        // a phone), then empties the folder so the next launch doesn't add them again.
        if let dir = d.string(forKey: "debugImportDir") {
            let folder = URL.documentsDirectory.appending(path: dir, directoryHint: .isDirectory)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if !files.isEmpty {
                Task {
                    await importFiles(files)
                    for f in files { try? FileManager.default.removeItem(at: f) }
                    if d.bool(forKey: "debugRecords"), !books.contains(where: \.record) { seedRecords() }
                }
            }
        }
        // -debugFetchBook <http url>: downloads a book into a scratch library (the sandbox reads
        // no files outside it) and adds it, once. -debugBubbles 1: every book in 气泡模式.
        if let s = d.string(forKey: "debugFetchBook"), let url = URL(string: s), books.isEmpty {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url) else { return NSLog("debugSeed: fetch failed") }
                let file = URL.temporaryDirectory.appending(path: url.lastPathComponent)
                try? data.write(to: file)
                do {
                    _ = try await Self.importBook(core, path: file.path(percentEncoded: false))
                } catch {
                    return NSLog("prepare: e-book import failed: \(error)")
                }
                reload()
                if d.bool(forKey: "debugBubbles") { for b in books { try? core.setBookBubbles(bookId: b.id, on: true) } }
            }
        }
        if d.bool(forKey: "debugBubbles") {
            for b in books { try? core.setBookBubbles(bookId: b.id, on: true) }
        }
        // -debugRecords 1: 书 filled in — statuses, scores, a line, tags, and two paper books.
        if d.bool(forKey: "debugRecords"), !books.contains(where: \.record) {
            seedRecords()
        }
        // -debugProgress 1: each book being read gets a place a third of the way in.
        if d.bool(forKey: "debugProgress") {
            for book in books where book.status == .reading && book.available && !book.record && book.progress == 0 {
                guard let detail = try? core.book(id: book.id), !detail.sections.isEmpty else { continue }
                let section = UInt32(detail.sections.count / 3)
                let sentences = detail.sections[Int(section)].sentences
                try? core.saveProgress(bookId: book.id, position: Position(section: section, sentence: sentences / 2))
            }
            reload()
        }
        if let path = d.string(forKey: "debugAudiobook"), let title = d.string(forKey: "debugAudiobookBook"),
           let book = books.first(where: { $0.title.contains(title) }),
           audiobooks.audiobook(for: book.id) == nil {
            Task {
                do {
                    let a = try await audiobooks.add([URL(filePath: path)])
                    NSLog("debugSeed: audiobook \(a.id) → \(book.title)")
                    audiobooks.make(a, with: book)
                } catch {
                    NSLog("debugSeed: audiobook failed: \(error)")
                }
            }
        }
        // -debugFakeAudiobook <http wav> -debugFakeTimings <http json> -debugAudiobookBook <title>:
        // a recording already laid against the book with the given timings, no model needed —
        // for looking at 有声书's screens.
        if let wav = d.string(forKey: "debugFakeAudiobook").flatMap(URL.init(string:)),
           let json = d.string(forKey: "debugFakeTimings").flatMap(URL.init(string:)),
           let title = d.string(forKey: "debugAudiobookBook"),
           let book = books.first(where: { $0.title.contains(title) }), audiobooks.audiobook(for: book.id) == nil {
            Task {
                guard let (audio, _) = try? await URLSession.shared.data(from: wav), let (t, _) = try? await URLSession.shared.data(from: json),
                      let timings = try? JSONDecoder().decode(Timings.self, from: t) else { return NSLog("debugSeed: fake audiobook fetch failed") }
                let file = URL.temporaryDirectory.appending(path: wav.lastPathComponent)
                try? audio.write(to: file)
                do {
                    var a = try await audiobooks.add([file])
                    a.book = book.id
                    a.made = .now
                    a.took = 1
                    audiobooks.save(a)
                    audiobooks.save(timings, for: a)
                    NSLog("debugSeed: fake audiobook \(a.id) → \(book.title)")
                } catch {
                    NSLog("debugSeed: fake audiobook failed: \(error)")
                }
            }
        }
        // -debugPrepareBook <http epub> -debugPrepareRecording <http m4b> -debugPrepareTitle <name>
        // -debugPrepareAuthor <name> -debugPrepareEbook <part of the e-book's title>: a real 有声书 and its e-book brought in as 导入 would, the
        // recording named for the shelf, then 合成 — each step once, skipped when already done.
        if let bookURL = d.string(forKey: "debugPrepareBook").flatMap(debugURL),
           let recURL = d.string(forKey: "debugPrepareRecording").flatMap(debugURL),
           let name = d.string(forKey: "debugPrepareTitle") {
            let author = d.string(forKey: "debugPrepareAuthor")
            Task { await prepareAudiobook(book: bookURL, recording: recURL, title: name, author: author) }
        }
        // -debugTextVersion <recording url>: that recording on the shelf on its own, then 转成文字.
        if let recURL = d.string(forKey: "debugTextVersion").flatMap(debugURL) {
            Task {
                if !books.contains(where: { $0.format == .audio }) {
                    let fetched: URL? = recURL.isFileURL ? recURL : try? await URLSession.shared.download(from: recURL).0
                    guard let tmp = fetched else { return NSLog("textversion: fetch failed") }
                    let dir = URL.temporaryDirectory.appending(path: "tv-\(UUID().uuidString)", directoryHint: .isDirectory)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let file = dir.appending(path: recURL.lastPathComponent)
                    try? FileManager.default.copyItem(at: tmp, to: file)
                    if var audio = try? await AudioImporter.read(core, files: [file], folderName: nil) {
                        audio.title = "背影（录音）"
                        _ = try? core.importAudiobook(import: audio)
                    }
                    reload()
                }
                guard let audio = books.first(where: { $0.format == .audio }) else { return NSLog("textversion: no recording") }
                NSLog("textversion: transcribing \(audio.title)")
                audiobooks.makeTextVersion(audio, library: self)
                while audiobooks.textJobs[audio.id] != nil { try? await Task.sleep(for: .seconds(2)) }
                let made = books.first { core.audiobookIsTextVersion(book: $0.id) }
                NSLog("textversion: made \(made.map { "\($0.title) (\($0.id))" } ?? "nothing")")
                if let made, let first = try? core.sentences(bookId: made.id, section: 0) {
                    NSLog("textversion: first sentences: \(first.prefix(6).joined(separator: " | "))")
                }
            }
        }
        // -debugRemoveAudiobooks 1: removes every 有声书 here, as 删除 would.
        if d.bool(forKey: "debugRemoveAudiobooks") {
            for a in audiobooks.all {
                NSLog("debugSeed: removing audiobook \(a.id)")
                audiobooks.remove(a)
            }
        }
        // -debugPodcastDemo 1: populates PodcastHub (正在听 + 书桌待听 + 本周书房周刊 + 报刊栏 + 文稿/边注/原声摘)
        // in a scratch library so every Podcast screen can be visually verified end-to-end.
        if d.bool(forKey: "debugPodcastDemo"), podcastHub.deskIssues.isEmpty {
            seedPodcastHubDemo()
        }
        // -debugCastTheatreDemo 1: seeds a self-contained multi-chapter Chinese novel with full Cast
        // attributions (dialogue + inner thought + all 3 voice acting modes) and ready Cloud-mode
        // Theatre episodes (including V1/V2 A/B takes & local playable WAVs) so every Cast/Theatre
        // screen can be explored live with zero API keys.
        if d.bool(forKey: "debugCastTheatreDemo"), !books.contains(where: { $0.title.contains("红楼梦") }) {
            Task { await seedCastTheatreDemo() }
        }
    }
}
extension Library {
    private func prepareAudiobook(book bookURL: URL, recording recURL: URL, title: String, author: String?) async {
        let same = { (t: String) in t == title }
        if !books.contains(where: { $0.format != .audio && $0.title.contains(UserDefaults.standard.string(forKey: "debugPrepareEbook") ?? title) }) {
            guard let (data, _) = try? await URLSession.shared.data(from: bookURL) else { return NSLog("prepare: book fetch failed") }
            let file = URL.temporaryDirectory.appending(path: bookURL.lastPathComponent)
            try? data.write(to: file)
            _ = try? await Self.importBook(core, path: file.path)
            reload()
            NSLog("prepare: e-book imported")
        }
        let ebookTitle = UserDefaults.standard.string(forKey: "debugPrepareEbook") ?? title
        guard let ebook = books.first(where: { $0.format != .audio && $0.title.contains(ebookTitle) }) else { return NSLog("prepare: no e-book among \(books.map { "\($0.title)/\($0.format)" })") }
        if !books.contains(where: { $0.format == .audio && same($0.title) }) {
            NSLog("prepare: fetching the recording")
            let fetched: URL? = recURL.isFileURL
                ? { let t = URL.temporaryDirectory.appending(path: UUID().uuidString); return (try? FileManager.default.copyItem(at: recURL, to: t)).map { t } }()
                : try? await URLSession.shared.download(from: recURL).0
            guard let tmp = fetched else { return NSLog("prepare: recording fetch failed") }
            let dir = URL.temporaryDirectory.appending(path: "prepare-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appending(path: recURL.lastPathComponent)
            try? FileManager.default.moveItem(at: tmp, to: file)
            do {
                var audio = try await AudioImporter.read(core, files: [file], folderName: nil)
                audio.title = title
                if let author { audio.authors = [author] }
                _ = try core.importAudiobook(import: audio)
                reload()
                NSLog("prepare: recording on the shelf")
            } catch {
                return NSLog("prepare: recording failed: \(error)")
            }
            try? FileManager.default.removeItem(at: dir)
        }
        guard let audio = books.first(where: { $0.format == .audio && same($0.title) }) else { return NSLog("prepare: no recording") }
        if audiobooks.all.first(where: { $0.id == audio.id })?.made == nil, audiobooks.job == nil {
            NSLog("prepare: 合成 \(audio.title) → \(ebook.title)")
            pair(audio, with: ebook)
        }
        while let job = audiobooks.job {
            NSLog("prepare: \(job.step) \(Int(job.fraction * 100))%% \(job.problem ?? "")")
            if job.problem != nil { return }
            try? await Task.sleep(for: .seconds(20))
        }
        NSLog("prepare: done, made \(audiobooks.all.first(where: { $0.id == audio.id })?.made.map { "\($0)" } ?? "no")")
    }

    private func seedRecords() {
        let shelf = books.filter { $0.format != .podcast }
        let plan: [(ReadingStatus, UInt8?, String?, [String])] = [
            (.reading, nil, nil, []),
            (.finished, 5, "父亲爬上月台的那一段，每次读都停在那里。", ["散文", "二刷"]),
            (.paused, nil, nil, []),
            (.want, nil, nil, []),
        ]
        for (book, p) in zip(shelf, plan) {
            if p.0 != book.status { try? core.setStatus(book: book.id, status: p.0) }
            if let r = p.1 { try? core.setRating(book: book.id, rating: r) }
            if let c = p.2 { try? core.setComment(book: book.id, comment: c) }
            for t in p.3 { try? core.setTag(book: book.id, tag: t, on: true) }
        }
        if let paper = try? core.addRecordBook(title: "我与地坛", authors: ["史铁生"], status: .reading) {
            try? core.setRating(book: paper.id, rating: 4)
            try? core.setComment(book: paper.id, comment: "死是一件不必急于求成的事。")
        }
        _ = try? core.addRecordBook(title: "边城", authors: ["沈从文"], status: .want)
        if let done = try? core.addRecordBook(title: "活着", authors: ["余华"], status: .finished) {
            try? core.setRating(book: done.id, rating: 5)
        }
        reload()
    }

    private func seedPodcastHubDemo() {
        // Seed 4 public-domain reading books + 11 episodes + 5 shows + 3 clips + 2 saved-later items
        // for debug preview & verification.
        var book1ID: String?
        var book2ID: String?
        if books.isEmpty {
            if let b1 = try? core.addRecordBook(title: "红楼梦", authors: ["曹雪芹"], status: .reading) {
                book1ID = b1.id
            }
            if let b2 = try? core.addRecordBook(title: "背影", authors: ["朱自清"], status: .reading) {
                book2ID = b2.id
            }
            _ = try? core.addRecordBook(title: "Pride and Prejudice", authors: ["Jane Austen"], status: .reading)
            _ = try? core.addRecordBook(title: "The Great Gatsby", authors: ["F. Scott Fitzgerald"], status: .reading)
            reload()
        } else {
            book1ID = books.first?.id
        }

        // 1. Open Source Craft (1 期 · 稍后听)
        if let acq = try? core.podcastImportSingleIssue(
            title: "Local-First Software — Designing SQLite Engines for Offline Reading",
            showTitle: "Open Source Craft",
            summary: "本地优先架构最核心的决定，不是把云端缓存搬到终端，而是让用户的本地数据库成为唯一真实数据源。",
            shownotes: "Deep dive into local-first architecture, embedded SQLite storage, and deterministic sync.",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 3820, language: "en", source: .rss
        ) {
            try? core.podcastSetViewMode(issueId: acq.id, edition: .full, track: .dub)
            try? core.podcastSetTranscript(issueId: acq.id, sentences: [
                MagazineSentence(
                    id: "osc-0", speaker: "Alex Mercer",
                    textOrig: "The defining choice of local-first software is making the database on the user's device the primary source of truth.",
                    textTrans: "本地优先架构最核心的决定，不是把云端缓存搬到终端，而是让用户的本地数据库成为唯一真实数据源。",
                    coachNote: "source of truth：唯一真实数据源；基准事实来源。", t0: 452, t1: 474, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l3CrossLingual)
            try? core.podcastSetPlacement(issueId: acq.id, placement: .archive)
        }

        // 2. 夜间书房 (1 期)
        if let shufang = try? core.podcastImportSingleIssue(
            title: "EP 18 重读朱自清《背影》：现代散文里的克制与白描",
            showTitle: "夜间书房",
            summary: "好的白描从来不需要堆砌形容词，只写买橘子时攀着月台的那几个动作，时间感就自己在纸上立起来了。",
            shownotes: "中文文学慢读，围绕现代散文的白描手法与叙事节奏展开。",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 2580, language: "zh-Hans", source: .rss
        ) {
            try? core.podcastSetTranscript(issueId: shufang.id, sentences: [
                MagazineSentence(
                    id: "sf-0", speaker: "林致",
                    textOrig: "好的白描从来不需要堆砌形容词，只写买橘子时攀着月台的那几个动作，时间感就自己在纸上立起来了。",
                    textTrans: nil, coachNote: nil, t0: 685, t1: 710, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l1LiveTranscript)
        }

        // 3. Classic Literature Desk (2 期: Stoicism + The Silk Road)
        var stoicID: String?
        if let cld2 = try? core.podcastImportSingleIssue(
            title: "Stoicism — Marcus Aurelius, Epictetus & Inner Calm",
            showTitle: "Classic Literature Desk",
            summary: "斯多葛派并不是要压抑情感，而是分辨哪些事在我们的掌控之内，哪些不在。",
            shownotes: "Reading notes on Marcus Aurelius's Meditations and Epictetus.",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 2690, language: "en", source: .rss
        ) {
            stoicID = cld2.id
            try? core.podcastSetTranscript(issueId: cld2.id, sentences: [
                MagazineSentence(
                    id: "cld2-0", speaker: "Clara Evans",
                    textOrig: "Stoicism is not about suppressing emotion; it is about distinguishing what lies within our agency from what does not.",
                    textTrans: "斯多葛派并不是要压抑情感，而是分辨哪些事在我们的掌控之内，哪些不在。",
                    coachNote: "agency：能动性；自主掌控力。", t0: 550, t1: 568, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l2Magazine)
        }

        if let cld1 = try? core.podcastImportSingleIssue(
            title: "The Silk Road — Trade, Manuscripts and Oasis Towns",
            showTitle: "Classic Literature Desk",
            summary: "丝绸之路从来不是一条单一的道路，丝绸也不是穿越中亚绿洲的唯一通货。",
            shownotes: "Historical overview of trade routes, paper manuscripts, and cultural exchange.",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 2775, language: "en", source: .rss
        ) {
            try? core.podcastSetViewMode(issueId: cld1.id, edition: .full, track: .coach)
            try? core.podcastSetTranscript(issueId: cld1.id, sentences: [
                MagazineSentence(
                    id: "cld1-0", speaker: "David Harper",
                    textOrig: "The Silk Road was never a single road, nor was silk the only currency moving across the oases of Central Asia.",
                    textTrans: "丝绸之路从来不是一条单一的道路，丝绸也不是穿越中亚绿洲的唯一通货。",
                    coachNote: "oases：绿洲（oasis 复数）。", t0: 400, t1: 422, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l3CrossLingual)
            try? core.podcastSetPlacement(issueId: cld1.id, placement: .archive)
        }

        // 4. Rust Audio Weekly (2 期未听)
        if let rw1 = try? core.podcastImportSingleIssue(
            title: "Zero-Copy Parsers — Streaming EPUB & ZIP Archives in Rust",
            showTitle: "Rust Audio Weekly",
            summary: "当我们把解析器改造成流式零拷贝架构后，打开几百兆的图文电子书也只需要几毫秒的索引开销。",
            shownotes: "Discussion on streaming archive readers, zero-copy slices, and memory budgets.",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 2500, language: "en", source: .rss
        ) {
            try? core.podcastSetTranscript(issueId: rw1.id, sentences: [
                MagazineSentence(
                    id: "rw1-0", speaker: "Evan Lin",
                    textOrig: "Once we move the parser to a streaming zero-copy pipeline, opening a multi-hundred-megabyte archive takes only milliseconds.",
                    textTrans: "当我们把解析器改造成流式零拷贝架构后，打开几百兆的图文电子书也只需要几毫秒的索引开销。",
                    coachNote: nil, t0: 690, t1: 708, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l2Magazine)
        }

        if let rw2 = try? core.podcastImportSingleIssue(
            title: "On-Device Speech Synthesis — Prosody, Pauses & Latency",
            showTitle: "Rust Audio Weekly",
            summary: "端侧语音合成真正的难点不只是字音准确，而是句与句之间的呼吸停顿与跨语言韵律衔接。",
            shownotes: "Exploring neural TTS pipelines, sentence boundary detection, and low-latency audio rings.",
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 3130, language: "en", source: .rss
        ) {
            try? core.podcastSetViewMode(issueId: rw2.id, edition: .full, track: .dub)
            try? core.podcastSetTranscript(issueId: rw2.id, sentences: [
                MagazineSentence(
                    id: "rw2-0", speaker: "Maya Chen",
                    textOrig: "The hardest part of on-device speech synthesis is not phonetic accuracy alone; it is natural breathing pauses and prosody across clauses.",
                    textTrans: "端侧语音合成真正的难点不只是字音准确，而是句与句之间的呼吸停顿与跨语言韵律衔接。",
                    coachNote: "prosody：韵律；语调与节奏。", t0: 492, t1: 514, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l3CrossLingual)
        }

        // 5. 书房电台 (其余 3 期: 生词伴听 / 难书导读 / 跨书圆桌)
        let vocDraft = ParsedStudioDraft(
            title: "生词伴听 · 凌晨通勤外语台（融入 14 个本周生词）",
            subtitle: "生词本联动 · 14 词",
            summary: "早安。今天的十二分钟通勤故事自然编进了你存下的三个词：fastidious、generalization 和 heuristics。",
            chapters: [],
            sentences: [
                MagazineSentence(
                    id: "sv-0", speaker: "Host · Claire",
                    textOrig: "Good morning. Today's short walk weaves in three words you saved: fastidious, generalization, and heuristics.",
                    textTrans: "早安。今天的十二分钟通勤故事自然编进了你存下的三个词：fastidious、generalization 和 heuristics。",
                    coachNote: "fastidious：挑剔的；对细节一丝不苟的（摘自 Pride and Prejudice）。",
                    t0: 15, t1: 720, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ],
            anchorCount: 0
        )
        _ = try? core.podcastSaveStudioIssue(kind: .vocabRadio, draft: vocDraft, bookIds: [], language: "en")

        let guideDraft = ParsedStudioDraft(
            title: "难书导读：《红楼梦》前五回的草蛇灰线与人物判词",
            subtitle: "结构拆解 · 读前热身",
            summary: "把前五回看作整部小说的总纲：冷子兴演说荣国府搭起了家族骨架，而太虚幻境的判词则悄悄埋下了伏线。",
            chapters: [],
            sentences: [
                MagazineSentence(
                    id: "sg-0", speaker: "林深 · 导读",
                    textOrig: "把前五回看作整部小说的总纲：冷子兴演说荣国府搭起了家族骨架，而太虚幻境的判词则悄悄埋下了伏线。",
                    textTrans: nil, coachNote: nil, t0: 18, t1: 840, skipReason: nil,
                    bookId: book1ID, bookTitle: "红楼梦 · 第二回", bookSection: 2, bookSentence: 2,
                    bookQuote: "满纸荒唐言，一把辛酸泪。"
                )
            ],
            anchorCount: 3
        )
        _ = try? core.podcastSaveStudioIssue(kind: .bookGuide, draft: guideDraft, bookIds: [book1ID].compactMap { $0 }, language: "zh-Hans")

        let rtDraft = ParsedStudioDraft(
            title: "跨书圆桌：古典长篇与现代散文里的日常细节",
            subtitle: "《红楼梦》×《背影》",
            summary: "今天这场圆桌只聊你书架上的两本书：《红楼梦》与朱自清的《背影》。隔着时代，却都在用极细微的日常动作写人。",
            chapters: [
                PodcastChapter(title: "两部作品里的器物与动作", startSec: 0, endSec: 480),
                PodcastChapter(title: "留白与克制：不直说的情绪", startSec: 480, endSec: 960),
            ],
            sentences: [
                MagazineSentence(
                    id: "sr-0", speaker: "林深 · 圆桌主持",
                    textOrig: "今天这场圆桌只聊你书架上的两本书：《红楼梦》与朱自清的《背影》。隔着时代，却都在用极细微的日常动作写人。",
                    textTrans: nil, coachNote: nil, t0: 24, t1: 480, skipReason: nil,
                    bookId: book1ID, bookTitle: "红楼梦", bookSection: 2, bookSentence: 8,
                    bookQuote: "世事洞明皆学问，人情练达即文章。"
                ),
                MagazineSentence(
                    id: "sr-1", speaker: "苏晚 · 书评人声卡",
                    textOrig: "无论是大观园里的一盏茶，还是浦口车站月台上的几个橘子，真正留住读者的往往是具体可感的细节。",
                    textTrans: nil, coachNote: nil, t0: 481, t1: 960, skipReason: nil,
                    bookId: book2ID, bookTitle: "背影", bookSection: 1, bookSentence: 3, bookQuote: nil
                )
            ],
            anchorCount: 2
        )
        _ = try? core.podcastSaveStudioIssue(kind: .roundtable, draft: rtDraft, bookIds: [book1ID, book2ID].compactMap { $0 }, language: "zh-Hans")

        // 6. 正在听 (2 期未完): #14 本周书房周刊 + Rust Audio Weekly (active on right tabletop card)
        var weeklyID: String?
        let wkDraft = ParsedStudioDraft(
            title: "#14 本周书房周刊：重读《红楼梦》与三段夜间划线",
            subtitle: "不剧透锁 · 含 6 条划线",
            summary: "欢迎回到第 14 期书房周刊。这周你一共翻了四本书，但在周三深夜停在《红楼梦》第三回很久。",
            chapters: [
                PodcastChapter(title: "周三深夜的三条划线", startSec: 0, endSec: 250),
                PodcastChapter(title: "从《红楼梦》翻到《背影》", startSec: 250, endSec: 460),
                PodcastChapter(title: "留白：严守已读边界", startSec: 460, endSec: 680),
            ],
            sentences: [
                MagazineSentence(
                    id: "wk-0", speaker: "林深 · 书房主播",
                    textOrig: "欢迎回到第 14 期书房周刊。这周你一共翻了四本书，但在周三深夜停在《红楼梦》第三回很久，划下了三条关于人物出场节奏的句子。",
                    textTrans: nil, coachNote: nil, t0: 12, t1: 250, skipReason: nil,
                    bookId: book1ID, bookTitle: "红楼梦", bookSection: 3, bookSentence: 12,
                    bookQuote: "两弯似蹙非蹙罥烟眉，一双似喜非喜含情目。"
                ),
                MagazineSentence(
                    id: "wk-1", speaker: "苏晚 · 对谈主持",
                    textOrig: "有意思的是，你第二天早上又翻开了《背影》，把月台送别那一段和前晚的笔记连在一起。真正的理解不是记住结论，而是能把同一件事放进另一本书的语境里重说一遍。",
                    textTrans: nil, coachNote: nil, t0: 251, t1: 459, skipReason: nil,
                    bookId: book2ID, bookTitle: "背影", bookSection: 1, bookSentence: 5,
                    bookQuote: "我看见他戴着黑布小帽，穿着黑布大马褂，深青布棉袍，蹒跚地走到铁道边，慢慢探身下去。"
                ),
                MagazineSentence(
                    id: "wk-2", speaker: "林深 · 书房主播",
                    textOrig: "我们严格停在你已经读完的页码之前，后面的章节留给你自己慢慢翻开。",
                    textTrans: nil, coachNote: nil, t0: 460, t1: 680, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ],
            anchorCount: 6
        )
        if let wk = try? core.podcastSaveStudioIssue(kind: .weeklyDigest, draft: wkDraft, bookIds: [book1ID, book2ID].compactMap { $0 }, language: "zh-Hans") {
            weeklyID = wk.id
            try? core.podcastSavePlayback(issueId: wk.id, positionSec: 254, durationSec: 680)
        }

        var activeIssueID: String?
        if let activeIssue = try? core.podcastImportSingleIssue(
            title: "Reasoning, Generalization & Fluid Intelligence in Open Models",
            showTitle: "Rust Audio Weekly",
            summary: "因为智能并不等于你已经背下来的技能，而是你在面对陌生约束时，习得一项新技能的效率。这才是流体智力真正衡量的东西。",
            shownotes: """
            Deep dive into reasoning benchmarks, generalization, and fluid intelligence.
            00:00 寒暄与开场介绍
            01:48 跑分为什么高估了真正的泛化能力
            13:45 流体智力与基准测试的设计哲学
            28:10 程序合成与深度直觉的融合
            41:20 人类学习效率与未来研究方向
            """,
            audioUrl: nil, localAudioPath: nil, artworkUrl: nil,
            durationSec: 3130, language: "en", source: .rss
        ) {
            activeIssueID = activeIssue.id
            try? core.podcastSetViewMode(issueId: activeIssue.id, edition: .full, track: .dub)
            try? core.podcastSetTranscript(issueId: activeIssue.id, sentences: [
                MagazineSentence(
                    id: "ch-ad", speaker: "HOST",
                    textOrig: "Intro note: community newsletter and open benchmark updates.",
                    textTrans: "已静默折叠 1 段片头口播（01:48）",
                    coachNote: nil, t0: 0, t1: 108, skipReason: "ad",
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-intro", speaker: "Evan Lin",
                    textOrig: "Before we dive into reasoning evaluations, what makes benchmark saturation such a recurring trap in model research?",
                    textTrans: "在深入聊推理评测之前，为什么“跑分饱和”会成为模型研究里反复出现的陷阱？",
                    coachNote: "saturation：饱和度；指基准测试分数很快刷满却不代表能力真正突破。",
                    t0: 112, t1: 148, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-0", speaker: "Evan Lin",
                    textOrig: "When people look at models solving competition math, why do we still argue that benchmark scores overstate true generalization?",
                    textTrans: "当大家看到模型已经能解竞赛数学题时，为什么我们依然认为跑分高估了真正的泛化能力？",
                    coachNote: "generalization：泛化能力，把已有经验迁移到全新未见过问题的能力。",
                    t0: 828, t1: 861, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-1", speaker: "Maya Chen",
                    textOrig: "Because intelligence is not the skill you already memorized — it is the efficiency with which you acquire a new skill under novel constraints. That is what fluid intelligence measures.",
                    textTrans: "因为智能并不等于你已经背下来的技能，而是你在面对陌生约束时，习得一项新技能的效率。这才是流体智力真正衡量的东西。",
                    coachNote: "fluid intelligence：流体智力，不依赖既有知识储备、现场推理解决陌生问题的能力。",
                    t0: 862, t1: 904, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-2", speaker: "Maya Chen",
                    textOrig: "If a system relies purely on memorized heuristics from pre-training, it looks brilliant inside the manifold and suddenly fragile one step outside it.",
                    textTrans: "如果一个系统纯粹依赖预训练记住的启发式套路，它在分布内会显得极其聪明，但只要跨出边界一步，就会突然变得非常脆弱。",
                    coachNote: "heuristics：启发式方法，凭经验快速判断的捷径规则。",
                    t0: 905, t1: 952, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-3", speaker: "Maya Chen",
                    textOrig: "Deep learning gives us intuition — a continuous geometry over past experience — while discrete program search lets you recombine primitives on the fly.",
                    textTrans: "深度学习赋予我们的是直觉——基于过往经验的连续几何流形；而离散程序搜索，才允许你在现场把基本原语重新组合。",
                    coachNote: "primitives：基本原语；可组合的最小操作单元。",
                    t0: 1695, t1: 1742, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                ),
                MagazineSentence(
                    id: "ch-4", speaker: "Evan Lin",
                    textOrig: "So the next leap isn't just bigger pre-training corpora, it's test-time adaptation guided by intuition.",
                    textTrans: "所以下一次跃迁不只是更大的预训练语料，而是在直觉引导下的测试时现场适应。",
                    coachNote: "test-time adaptation：测试时适应；面对新题实时搜索与修正推理路径。",
                    t0: 2490, t1: 2536, skipReason: nil,
                    bookId: nil, bookTitle: nil, bookSection: nil, bookSentence: nil, bookQuote: nil
                )
            ], fidelity: .l3CrossLingual)
            try? core.podcastSavePlayback(issueId: activeIssue.id, positionSec: 862, durationSec: 3130)
            _ = try? core.podcastAddInterrupt(
                issueId: activeIssue.id, atSec: 862,
                question: "这里说的流体智力和预训练记忆的区别，用一句话怎么概括？",
                answer: "预训练记住的是见过的招式，流体智力是在陌生规则下现场发明新招式的效率。"
            )
        }

        // 7. 3 原声书摘 Clips (oldest first so #14 书房周刊 clip appears first under the greeting)
        if let stoicID {
            _ = try? core.podcastAddClip(
                issueId: stoicID, t0: 550, t1: 556.2, speaker: "Clara Evans",
                quoteText: "Stoicism is not about suppressing emotion; it is about distinguishing what lies within our agency.",
                thought: nil, audioRelPath: nil
            )
        }
        if let activeIssueID {
            _ = try? core.podcastAddClip(
                issueId: activeIssueID, t0: 862, t1: 870.4, speaker: "Maya Chen",
                quoteText: "智能并不等于你已经背下来的技能，而是面对陌生约束时习得新技能的效率。",
                thought: "原声片段永久留存，整集音频可随时清理。", audioRelPath: nil
            )
        }
        if let weeklyID {
            _ = try? core.podcastAddClip(
                issueId: weeklyID, t0: 254, t1: 261.8, speaker: "苏晚 · 对谈主持",
                quoteText: "真正的理解不是记住结论，而是能把同一件事放进另一本书的语境里重说一遍。",
                thought: "和《背影》批注合在一起看。", audioRelPath: nil
            )
        }

        podcastHub.reload()
        NSLog("debugSeed: podcastHub demo seeded (11 issues, 3 clips)")
    }

    private func seedCastTheatreDemo() async {
        let novelText = """
        红楼梦 · 精选回
        作者：曹雪芹

        第一回 甄士隐梦幻识通灵

        姑苏城仁清巷内，住着一位乡宦，姓甄名费，字士隐。夏日炎炎，士隐在书房闲坐，手倦抛书，伏几少憩。

        梦里忽见一僧一道，远远走来，边行边谈。那道人笑道：“趁此何不你我也去下世度脱几个，岂不是一场功德？”

        那僧人微微颔首，接口道：“正合吾意，你且同我到警幻仙子宫中，将蠢物交割清楚。”

        士隐听得明白，遂上前施礼，笑问道：“二仙师请了，适闻所谈因果，实人世罕闻者。”

        那僧人笑着拂袖道：“此乃玄机，不可预泄。到那时不要忘我二人，便可跳出火坑。”

        第二回 贾夫人仙逝扬州城

        却说冷子兴在村肆中偶遇贾雨村，二人拣了一副临窗座头，斟上村酒，谈起京中贾府近况。

        冷子兴叹道：“如今虽说外面的架子未甚倒，内囊却也尽上来了。”

        贾雨村抚须问道：“去岁我到金陵，闻得宁荣二府人丁兴旺，怎么倒说大不如前？”

        冷子兴低声道：“你有所不知，老太爷虽极疼爱衔玉而生的宝玉，可府里开销日大，上下皆安富尊荣，谁肯省俭？”

        第三回 林黛玉抛父进京都

        黛玉扶着婆子的手，进了垂花门，穿过抄手游廊，来至贾母正房大院。正说着，只听后院中有人笑声。

        未见其人，先闻其声，王熙凤笑着跨进门来，扬声道：“我来迟了，不曾迎接远客！”

        黛玉纳罕，暗自思忖：“这些人个个皆敛声屏气，恭肃严整如此，这来者系谁，这样放诞无礼？”

        贾母笑着对黛玉道：“你不认得他。他是我们这里有名的一个泼皮破落户儿，南省俗谓作辣子，你只叫他凤辣子就是了。”

        王熙凤携着黛玉的手，上下细细打量一回，笑道：“天下真有这样标致的人物，我今儿才算见了！况且这通身的气派，竟不像老祖宗的外孙女儿，竟是个嫡亲的孙女。”

        正闲话间，外头脚步轻快，宝玉已换了常服进来。宝玉早已看见多了一个姊妹，便料定是林姑妈之女，忙来作揖。厮见毕归坐，细看形容，与众各别。

        宝玉盯着黛玉看了片刻，笑道：“这个妹妹我曾见过的。”

        贾母笑道：“可又是胡说，你又何曾见过他？”

        宝玉笑道：“虽然未曾见过他，然我看着面善，心里就算是旧相识，今日只作远别重逢，亦未为不可。”

        黛玉心中暗想：“好生奇怪，倒像在那里见过一般，何等眼熟到如此！”

        贾母笑道：“更好，更好，若如此，更相和睦了。”

        宝玉便走近黛玉身边坐下，又细细打量一番，因问：“妹妹可曾读书？”

        黛玉轻声答道：“不曾读，只上了一年学，些须认得几个字。”

        探春在旁含笑插话道：“林姐姐初来乍到，先歇歇脚，往后咱们姊妹们在一处作诗习字，有的是功夫。”

        宝玉又问：“妹妹尊名是那两个字？”

        黛玉低眉答道：“并无字。”

        宝玉笑道：“我送妹妹一妙字，莫若颦颦二字极妙。”

        第四回 薄命女偏逢薄命郎

        却说贾雨村补授了应天府，一到任便接了一桩人命官司。门子在密室里递上一张护官符，低声提醒。

        门子赔笑道：“老爷既荣任到这一省，难道就没抄一张本省的护官符来不成？”

        贾雨村皱眉道：“什么护官符？我倒不曾听说。”

        门子叹道：“这四家皆连络有亲，一损皆损，一荣皆荣，扶持遮饰，俱有照应的。”

        第五回 游幻境指迷十二钗

        宁国府梅花盛开，贾珍请贾母等人赏花饮宴。宝玉午间倦怠，秦氏引他到自己房中安歇。

        宝玉环顾四周，只觉案上设着武则天当日镜室中设的宝镜，心中暗喜，笑道：“这里好！”

        秦氏含笑道：“我这屋子大约神仙也可以住得了。”

        宝玉合眼刚一朦胧，便觉悠悠荡荡，随了秦氏来到一处朱栏白石、绿树清溪的所在。

        第六回 贾宝玉初试云雨情

        刘姥姥一进荣国府，周瑞家的领着她穿过几重院落，在凤姐房里领了二十两银子，欢喜而归。

        第七回 送宫花贾琏戏熙凤

        周瑞家的奉薛姨妈之命，挨房送十二支堆纱宫花，送到黛玉房里时已是最后两支。

        第八回 比通灵金莺微露意

        宝玉到梨香院探望薛宝钗，二人互相鉴赏通灵宝玉与金锁，薛姨妈设席款待，黛玉亦随后赶来。

        第九回 恋风流情友入家塾

        宝玉同秦钟一道进贾氏家塾读书，学堂里顽童起哄，茗烟大闹书房。

        第十回 金寡妇贪利权受辱

        秦氏病重，贾珍托冯紫英请来名医张友士诊脉开方，细论病因。

        第十一回 庆寿辰宁府排家宴

        贾敬寿辰，宁国府大摆筵席，王熙凤前往探望病中的秦氏。

        第十二回 王熙凤毒设相思局

        贾瑞在荣国府后园屡次纠缠凤姐，反被凤姐设局戏弄，冬夜冻在穿堂门道。

        第十三回 秦可卿死封龙禁尉

        秦氏托梦凤姐，叮嘱盛筵必散，须在祖茔旁置办祭田以留后路；宁府大办丧礼，凤姐协理宁国府。

        第十四回 林如海捐馆扬州城

        王熙凤在宁国府雷厉风行，分派执事井井有条；扬州传来林如海病故噩耗，贾琏护送黛玉南下奔丧。

        第十五回 王凤姐弄权铁槛寺

        送殡途中停驻馒头庵，凤姐为三千两银子暗中致信长安节度使退亲。

        第十六回 贾元春才选凤藻宫

        贾政奉旨入宫，元春晋封贤德妃，贾府上下喜气洋洋，商议修建省亲大观园。

        第十七回 大观园试才题对额

        大观园落成，贾政领众清客与宝玉游园题匾，宝玉一路对答如流，题下沁芳、潇湘馆、怡红快绿诸名。

        第十八回 皇恩重元妃省父母

        元宵佳节，元妃归省大观园，灯火通明，命众姊妹与宝玉赋诗纪盛。

        第十九回 情切切良宵花解语

        宝玉偷出府去花家探望袭人，归来又往潇湘馆与黛玉说笑，编出耗子偷香芋的趣闻逗她解闷。

        第二十回 王熙凤正言弹妒意

        正月里贾环与丫鬟掷骰子耍赖，宝钗好言相劝，宝玉听见赶来息事宁人。
        """

        let txtURL = URL.temporaryDirectory.appending(path: "红楼梦 · 精选回.txt")
        try? novelText.write(to: txtURL, atomically: true, encoding: .utf8)
        guard let imported = try? await Self.importBook(core, path: txtURL.path(percentEncoded: false)) else {
            NSLog("debugSeed: castTheatreDemo import failed")
            return
        }
        let bookID = imported.id

        // Generate a refined celadon-sage classical book cover so ambient cover tone extraction shines in 05.
        if let coverPNG = Self.makeDemoBookCoverPNG(title: "红楼梦", subtitle: "精选回 · 声剧演示") {
            _ = try? core.setCover(bookId: bookID, image: coverPNG)
        }

        guard let detail = try? core.book(id: bookID) else { return }
        let secCount = detail.sections.count
        let sec3 = UInt32(min(max(0, secCount - 1), detail.sections.firstIndex(where: { $0.title?.contains("第三回") == true }) ?? min(2, max(0, secCount - 1))))
        let sec1 = UInt32(detail.sections.firstIndex(where: { $0.title?.contains("第一回") == true }) ?? 0)

        // Enable bubbles + Full Cast mode + save reading progress at 第三回.
        try? core.setBookBubbles(bookId: bookID, on: true)
        try? core.castSetConfig(
            bookId: bookID,
            config: CastConfig(
                enabled: true,
                mode: .troupe,
                troupePreset: "cloud_director",
                narratorVoice: "demo.free.nar",
                dialogueVoice: nil,
                skipSpeechTags: false
            )
        )
        try? core.saveProgress(bookId: bookID, position: Position(section: sec3, sentence: 1))

        // 1) Attribute 第一回 so "全书其他角色" (甄士隐、道人、僧人) shows up in 04 Cast Studio!
        let ch1Out = """
        NEW | c10 | 道人 | 一僧一道 | M | middle | 朗润洒脱、略带仙风笑意
        NEW | c11 | 僧人 | 茫茫大士 | M | old | 沉缓圆融、不疾不徐
        NEW | c12 | 甄士隐 | 士隐 | M | middle | 儒雅温和、斯文诚恳
        Q | 0 | c10 | c11 | dialogue | happy | 笑意爽朗，遥指红尘
        Q | 1 | c11 | c10 | dialogue | calm | 颔首应和，从容淡定
        Q | 2 | c12 | c10 | dialogue | warm | 拱手施礼，恭敬请教
        Q | 3 | c11 | c12 | dialogue | calm | 拂袖微哂，点化留白
        """
        _ = try? core.castApplyChunkLines(bookId: bookID, section: sec1, chunkIndex: 0, text: ch1Out, isFinal: true)

        // 2) Attribute 第三回 with 5 rich characters + both spoken dialogue and inner thought!
        let ch3Out = """
        NEW | c1 | 王熙凤 | 凤姐,凤辣子 | F | young | 爽利明快、语速灵巧清脆
        NEW | c2 | 黛玉 | 林黛玉,林妹妹 | F | teen | 少女清冷温婉、语速轻缓细腻
        NEW | c3 | 贾母 | 老太太,老祖宗 | F | old | 慈和沉稳、语调从容带笑
        NEW | c4 | 宝玉 | 贾宝玉,二爷 | M | teen | 少年清亮温润、带几分灵动笑意
        NEW | c5 | 探春 | 三姑娘 | F | teen | 清脆利落、落落大方
        Q | 0 | c1 | - | dialogue | happy | 爽朗脆亮，未见人先闻笑声
        Q | 1 | c2 | - | thought | soft | 暗自纳罕，轻声思忖
        Q | 2 | c3 | c2 | dialogue | warm | 慈爱打趣，笑意温和
        Q | 3 | c1 | c2 | dialogue | happy | 热情夸赞，神采飞扬
        Q | 4 | c4 | c2 | dialogue | happy | 眼睛一亮，带着熟稔笑意
        Q | 5 | c3 | c4 | dialogue | happy | 笑着嗔怪，慈和轻松
        Q | 6 | c4 | c3 | dialogue | warm | 诚恳解释，温柔自然
        Q | 7 | c2 | - | thought | soft | 心头一震，暗自诧异眼熟
        Q | 8 | c3 | c4 | dialogue | happy | 欣慰连声称好
        Q | 9 | c4 | c2 | dialogue | warm | 坐近身侧，轻声关切询问
        Q | 10 | c2 | c4 | dialogue | soft | 轻声细语，略带矜持
        Q | 11 | c5 | c2 | dialogue | warm | 含笑圆场，清脆爽利
        Q | 12 | c4 | c2 | dialogue | warm | 兴致勃勃，继续追问
        Q | 13 | c2 | c4 | dialogue | soft | 低眉轻答，语气温婉
        Q | 14 | c4 | c2 | dialogue | happy | 灵机一动，带笑赠字
        """
        _ = try? core.castApplyChunkLines(bookId: bookID, section: sec3, chunkIndex: 0, text: ch3Out, isFinal: true)

        // Assign demo preview voices by real Core character name (Core allocates sequential IDs
        // independent of prompt c-tags), showcasing all 3 acting UI tiers (.free / .enumMood / .plain).
        let seededChars = (try? core.castCharacters(bookId: bookID, uptoSection: sec3)) ?? []
        let voiceByName: [String: String] = [
            "宝玉": "demo.free.baoyu",
            "黛玉": "demo.mood.daiyu",
            "贾母": "demo.mood.jiamu",
            "王熙凤": "demo.free.fengjie",
        ]
        for ch in seededChars {
            if let vid = voiceByName[ch.name] {
                try? core.castEditCharacter(bookId: bookID, op: .setVoice(charId: ch.id, voiceId: vid))
            }
        }

        // 3) Seed ready Cloud-mode (Seed Audio 1.5) Theatre episodes for 第一回 and 第三回
        //    with playable local WAVs and V1 + V2 A/B takes on 第三回 Scene 3 (宝黛初见)!
        seedDemoTheatreEpisode(bookID: bookID, section: sec1, chapterTitle: "第一回 · 甄士隐梦幻识通灵", withV2Take: false)
        seedDemoTheatreEpisode(bookID: bookID, section: sec3, chapterTitle: "第三回 · 林黛玉抛父进京都", withV2Take: true)

        reload()
        refreshTheatreCounts()
        NSLog("debugSeed: castTheatreDemo seeded book=\(bookID) sec1=\(sec1) sec3=\(sec3)")
        #if os(macOS)
        if let want = UserDefaults.standard.string(forKey: "debugOpen"),
           books.first(where: { $0.id == bookID && $0.title.contains(want) }) != nil {
            try? await Task.sleep(for: .milliseconds(250))
            if !OneWindowPerBook.bringToFront(bookID) {
                MacMenuBar.openWindow?(id: "reader", value: bookID)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        #endif
    }

    private func seedDemoTheatreEpisode(bookID: String, section: UInt32, chapterTitle: String, withV2Take: Bool) {
        let now = Int64(Date().timeIntervalSince1970)
        let speakers: [TheatreSpeaker] = withV2Take ? [
            TheatreSpeaker(id: "narrator", charId: nil, name: "旁白", gender: .m, age: .middle, voicePersona: "温润平实、书卷气", voiceId: nil, voiceCardId: nil),
            TheatreSpeaker(id: "s1", charId: "c1", name: "王熙凤", gender: .f, age: .young, voicePersona: "爽利明快、语速灵巧清脆", voiceId: "demo.free.fengjie", voiceCardId: nil),
            TheatreSpeaker(id: "s2", charId: "c2", name: "黛玉", gender: .f, age: .teen, voicePersona: "少女清冷温婉、语速轻缓细腻", voiceId: "demo.mood.daiyu", voiceCardId: nil),
            TheatreSpeaker(id: "s3", charId: "c3", name: "贾母", gender: .f, age: .old, voicePersona: "慈和沉稳、语调从容带笑", voiceId: "demo.mood.jiamu", voiceCardId: nil),
            TheatreSpeaker(id: "s4", charId: "c4", name: "宝玉", gender: .m, age: .teen, voicePersona: "少年清亮温润、带几分灵动笑意", voiceId: "demo.free.baoyu", voiceCardId: nil),
            TheatreSpeaker(id: "s5", charId: "c5", name: "探春", gender: .f, age: .teen, voicePersona: "清脆利落、落落大方", voiceId: nil, voiceCardId: nil),
        ] : [
            TheatreSpeaker(id: "narrator", charId: nil, name: "旁白", gender: .m, age: .middle, voicePersona: "温润平实、书卷气", voiceId: nil, voiceCardId: nil),
            TheatreSpeaker(id: "s1", charId: "c10", name: "道人", gender: .m, age: .middle, voicePersona: "朗润洒脱、略带仙风笑意", voiceId: "demo.free.baoyu", voiceCardId: nil),
            TheatreSpeaker(id: "s2", charId: "c11", name: "僧人", gender: .m, age: .old, voicePersona: "沉缓圆融、不疾不徐", voiceId: "demo.mood.jiamu", voiceCardId: nil),
            TheatreSpeaker(id: "s3", charId: "c12", name: "甄士隐", gender: .m, age: .middle, voicePersona: "儒雅温和、斯文诚恳", voiceId: nil, voiceCardId: nil),
        ]

        let sceneDefs: [(title: String, space: String, amb: String, bgm: String?, lines: [(TheatreEventKind, String?, String, String, CastMood, UInt32)])] = withV2Take ? [
            (
                "弃舟登岸",
                "荣国府垂花门外 · 开阔廊檐",
                "码头与街市，车马声远",
                "古筝疏韵（极轻铺底）",
                [
                    (.narration, "narrator", "黛玉扶着婆子的手，进了垂花门，穿过抄手游廊，来至贾母正房大院。", "", .neutral, 1),
                    (.narration, "narrator", "正说着，只听后院中有人笑声。", "", .neutral, 2),
                    (.dialogue, "s1", "我来迟了，不曾迎接远客！", "爽朗脆亮，由远及近", .happy, 3), // copy-check: ignore
                ]
            ),
            (
                "拜见贾母",
                "贾母正房大院 · 暖阁室内",
                "荣府正厅，众人低语",
                nil,
                [
                    (.dialogue, "s2", "这些人个个皆敛声屏气，恭肃严整如此，这来者系谁，这样放诞无礼？", "内心暗自纳罕，轻声思忖", .soft, 4),
                    (.dialogue, "s3", "你不认得他。他是我们这里有名的一个泼皮破落户儿，你只叫他凤辣子就是了。", "慈爱打趣，笑意温和", .warm, 5),
                    (.dialogue, "s1", "天下真有这样标致的人物，我今儿才算见了！", "热情夸赞，神采飞扬", .happy, 6), // copy-check: ignore
                ]
            ),
            (
                "宝黛初见",
                "碧纱橱前厅 · 柔和近场室内",
                "傍晚厅堂，人声渐少",
                "箫与古琴轻和（情绪转折处克制加入）",
                [
                    (.narration, "narrator", "宝玉早已看见多了一个姊妹，便料定是林姑妈之女，忙来作揖。厮见毕归坐，细看形容，与众各别。", "", .neutral, 7),
                    (.dialogue, "s4", "这个妹妹我曾见过的。", "眼睛一亮，带着熟稔笑意", .happy, 8),
                    (.dialogue, "s3", "可又是胡说，你又何曾见过他？", "笑着嗔怪，慈和轻松", .happy, 9),
                    (.dialogue, "s4", "虽然未曾见过他，然我看着面善，心里就算是旧相识，今日只作远别重逢，亦未为不可。", "诚恳自然，温柔带笑", .warm, 10),
                    (.dialogue, "s2", "好生奇怪，倒像在那里见过一般，何等眼熟到如此！", "内心微震，轻声暗忖", .soft, 11), // copy-check: ignore
                    (.sfx, nil, "众人轻笑声", "", .neutral, 11),
                    (.dialogue, "s3", "更好，更好，若如此，更相和睦了。", "欣慰连声称好", .happy, 12),
                ]
            ),
            (
                "夜宿碧纱橱",
                "内室案前 · 私密近场",
                "内室夜深，远处更鼓",
                "轻柔古琴尾声",
                [
                    (.narration, "narrator", "宝玉便走近黛玉身边坐下，又细细打量一番。", "", .neutral, 13),
                    (.dialogue, "s4", "妹妹可曾读书？", "坐近身侧，轻声关切", .warm, 14),
                    (.dialogue, "s2", "不曾读，只上了一年学，些须认得几个字。", "轻声细语，略带矜持", .soft, 15),
                    (.dialogue, "s5", "林姐姐初来乍到，先歇歇脚，往后咱们姊妹们在一处作诗习字，有的是功夫。", "含笑圆场，清脆爽利", .warm, 16),
                    (.dialogue, "s4", "我送妹妹一妙字，莫若颦颦二字极妙。", "灵机一动，带笑赠字", .happy, 19),
                ]
            ),
        ] : [
            (
                "书房午梦",
                "江南书斋 · 午后静谧室内",
                "窗外蝉鸣隐约，书页轻落",
                "古琴散音（极轻铺底）",
                [
                    (.narration, "narrator", "姑苏城仁清巷内，住着一位乡宦，姓甄名费，字士隐。夏日炎炎，士隐在书房闲坐，伏几少憩。", "", .neutral, 1),
                    (.dialogue, "s1", "趁此何不你我也去下世度脱几个，岂不是一场功德？", "笑意爽朗，遥指红尘", .happy, 2),
                    (.dialogue, "s2", "正合吾意，你且同我到警幻仙子宫中，将蠢物交割清楚。", "颔首应和，从容淡定", .calm, 3),
                ]
            ),
            (
                "问津二仙",
                "青石小径 · 开阔微风",
                "山风轻拂，袖袍微动",
                nil,
                [
                    (.dialogue, "s3", "二仙师请了，适闻所谈因果，实人世罕闻者。", "拱手施礼，恭敬请教", .warm, 4),
                    (.dialogue, "s2", "此乃玄机，不可预泄。到那时不要忘我二人，便可跳出火坑。", "拂袖微哂，点化留白", .calm, 5),
                ]
            ),
        ]

        let sectionSentences = (try? core.sentences(bookId: bookID, section: section)) ?? []
        func resolvedSentenceIndex(_ text: String, fallback: UInt32) -> UInt32 {
            let clean = text.trimmingCharacters(in: CharacterSet(charactersIn: "“”「」『』").union(.whitespacesAndNewlines))
            let probe = String(clean.prefix(8))
            if !probe.isEmpty, let hit = sectionSentences.firstIndex(where: { $0.contains(probe) }) {
                return UInt32(hit)
            }
            return fallback
        }

        var builtScenes: [TheatreScene] = []
        for (idx, def) in sceneDefs.enumerated() {
            let rel = "scene_\(idx).wav"
            let url = TheatreWorker.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: rel)
            let secs = Double(max(8, def.lines.count * 3))
            let dur = (try? TheatreWorker.writeDemoWav(to: url, durationSec: secs, baseFreq: 261.6 + Double(idx) * 32.0)) ?? UInt32(secs * 1000)
            let step = dur / UInt32(max(1, def.lines.count))
            let events: [TheatreEvent] = def.lines.enumerated().map { ei, ln in
                let src = ln.0 == .sfx ? ln.5 : resolvedSentenceIndex(ln.2, fallback: ln.5)
                return TheatreEvent(
                    eventIndex: UInt32(ei),
                    kind: ln.0,
                    speakerId: ln.1,
                    text: ln.2,
                    direction: ln.3,
                    mood: ln.4,
                    sourceSentence: src,
                    durationHintMs: step,
                    startMs: UInt32(ei) * step,
                    endMs: min(dur, UInt32(ei + 1) * step)
                )
            }
            let srcIndices = events.filter { $0.kind != .sfx }.map(\.sourceSentence)
            let firstSrc = srcIndices.min() ?? (def.lines.first?.5 ?? 0)
            let lastSrc = srcIndices.max() ?? (def.lines.last?.5 ?? 0)

            var activeRel = rel
            var activeDur = dur
            var prevRel: String? = nil
            var prevDur: UInt32 = 0
            var prevEvs: [TheatreEvent] = []
            var prevEng: TheatreEngine? = nil
            var retakeNote: String? = nil

            // Give Scene 3 (宝黛初见) both V1 and V2 takes so the A/B switch + 「保留原版」 badge shine immediately!
            if withV2Take && idx == 2 {
                let v2Rel = "scene_\(idx)_v2.wav"
                let v2URL = TheatreWorker.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: v2Rel)
                let v2Dur = (try? TheatreWorker.writeDemoWav(to: v2URL, durationSec: secs, baseFreq: 329.6)) ?? dur
                prevRel = rel
                prevDur = dur
                prevEvs = events
                prevEng = .seedAudio15
                activeRel = v2Rel
                activeDur = v2Dur
                retakeNote = "宝玉初见语气放轻些，停顿更自然"
            }

            builtScenes.append(TheatreScene(
                sceneIndex: UInt32(idx),
                title: def.title,
                firstSentence: firstSrc,
                lastSentence: lastSrc,
                acousticSpace: def.space,
                ambienceCue: def.amb,
                bgmCue: def.bgm,
                speakers: speakers,
                events: events,
                estimatedSecs: UInt32(secs),
                durationMs: activeDur,
                audioRelPath: activeRel,
                stemsRelDir: nil,
                engineUsed: .seedAudio15,
                prevAudioRelPath: prevRel,
                prevDurationMs: prevDur,
                prevEvents: prevEvs,
                prevEngineUsed: prevEng,
                retakeNote: retakeNote
            ))
        }

        let ep = TheatreEpisode(
            bookId: bookID,
            section: section,
            chapterTitle: chapterTitle,
            status: .ready,
            engine: .seedAudio15,
            errorMessage: nil,
            scenes: builtScenes,
            totalDurationMs: builtScenes.reduce(0) { $0 + $1.durationMs },
            updatedAt: now
        )
        try? core.theatreSaveEpisode(bookId: bookID, episode: ep)
    }

    private static func makeDemoBookCoverPNG(title: String, subtitle: String) -> Data? {
        #if os(macOS)
        let w = 420, h = 600
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext

        // Warm ivory paper cover with botanical celadon-sage spine (matches v5 prototype aesthetic).
        cg.setFillColor(NSColor(srgbRed: 0.992, green: 0.990, blue: 0.984, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        cg.setFillColor(NSColor(srgbRed: 0.56, green: 0.65, blue: 0.57, alpha: 0.88).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: 24, height: h))
        cg.setFillColor(NSColor(white: 0, alpha: 0.07).cgColor)
        cg.fill(CGRect(x: 24, y: 0, width: 2, height: h))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "Songti SC", size: 54) ?? NSFont.systemFont(ofSize: 54, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: 0.13, green: 0.14, blue: 0.16, alpha: 1),
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.52, green: 0.53, blue: 0.56, alpha: 1),
        ]
        let ts = title.size(withAttributes: titleAttrs)
        title.draw(at: CGPoint(x: (CGFloat(w) - ts.width) / 2 + 8, y: CGFloat(h) * 0.68), withAttributes: titleAttrs)
        let foot = "声剧"
        let ss = foot.size(withAttributes: subAttrs)
        foot.draw(at: CGPoint(x: (CGFloat(w) - ss.width) / 2 + 8, y: CGFloat(h) * 0.12), withAttributes: subAttrs)

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }
}
#endif

/// A debug argument's address: `~/…` is a file inside the app's own folder (copied onto a phone
/// with `devicectl device copy to`), anything else a URL.
nonisolated func debugURL(_ s: String) -> URL? {
    s.hasPrefix("~/") ? URL(filePath: NSHomeDirectory()).appending(path: String(s.dropFirst(2))) : URL(string: s)
}

