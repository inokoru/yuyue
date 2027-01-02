#if os(macOS)
import AppKit
#endif
import AVFoundation
import Foundation
import SwiftUI
import Testing
import YuyueCore
@testable import Yuyue

struct WalkthroughRegressionTests {
    @Test func `synthesized speech keeps natural pauses and drops excess tail silence`() throws {
        let rate = Int(Speech.format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(rate * 3)))
        let samples = try #require(buffer.floatChannelData?.pointee)
        let spokenFrames = rate
        let shortTailFrames = rate / 4
        buffer.frameLength = buffer.frameCapacity
        samples.update(repeating: 0, count: Int(buffer.frameLength))
        samples.update(repeating: 0.2, count: rate / 4)
        // A quiet syllable after an internal pause still belongs to the sentence.
        samples.advanced(by: spokenFrames - rate / 10).update(repeating: 0.003, count: rate / 10)

        let padded = Speech(buffer: buffer)
        let shortened = padded.trimmingExcessTrailingSilence()
        let shortenedSamples = try #require(shortened.buffer.floatChannelData?.pointee)
        #expect(shortened.buffer.frameLength == AVAudioFrameCount(spokenFrames + rate * 15 / 100))
        #expect(shortenedSamples[rate / 2] == 0)
        #expect(shortenedSamples[spokenFrames - 1] == 0.003)
        #expect(padded.buffer.frameLength == AVAudioFrameCount(rate * 3))

        let brief = try #require(AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(spokenFrames + shortTailFrames)))
        brief.frameLength = brief.frameCapacity
        let briefSamples = try #require(brief.floatChannelData?.pointee)
        briefSamples.update(from: samples, count: Int(brief.frameLength))
        let natural = Speech(buffer: brief)
        #expect(natural.trimmingExcessTrailingSilence() === natural)
    }

    @Test func `iPad portrait stays single column while landscape uses two columns`() {
        // iPad Pro 13" portrait: 1032 x 1376 (>= 880 wide, but taller than wide) -> 1 column
        #expect(
            ReaderPager.columnCount(
                width: 1032, height: 1376, spread: false,
                prefersTwoColumns: true, chat: false, mode: .paginated, requireLandscape: true
            ) == 1
        )
        // iPad Pro 13" landscape: 1376 x 1032 -> 2 columns
        #expect(
            ReaderPager.columnCount(
                width: 1376, height: 1032, spread: false,
                prefersTwoColumns: true, chat: false, mode: .paginated, requireLandscape: true
            ) == 2
        )
        // iPhone Duo spread still uses 2 columns regardless of aspect ratio
        #expect(
            ReaderPager.columnCount(
                width: 780, height: 820, spread: true,
                prefersTwoColumns: false, chat: false, mode: .paginated, requireLandscape: true
            ) == 2
        )
        // macOS wide window keeps 2 columns
        #expect(
            ReaderPager.columnCount(
                width: 1040, height: 720, spread: false,
                prefersTwoColumns: true, chat: false, mode: .paginated, requireLandscape: false
            ) == 2
        )
        // Vertical writing mode always forces 1 column even on wide screens or Duo spreads
        #expect(
            ReaderPager.columnCount(
                width: 1376, height: 1032, spread: true,
                prefersTwoColumns: true, chat: false, mode: .paginated, requireLandscape: false,
                vertical: true
            ) == 1
        )
    }

    @Test func `TOC chapter number column widens for five and six character chapter numbers`() {
        let shortWidth = ChapterTitle.columnWidth(for: ["第一回 甄士隐", "第二回 贾夫人"], minWidth: 46)
        #expect(shortWidth == 46)

        let fiveCharWidth = ChapterTitle.columnWidth(for: ["第一回 甄士隐", "第一二零回 甄士隐详说太虚情"], minWidth: 46)
        #expect(fiveCharWidth >= 60)

        let sixCharWidth = ChapterTitle.columnWidth(for: ["第一百二十回 甄士隐详说太虚情"], minWidth: 46)
        #expect(sixCharWidth >= 72)
    }

    @Test func `storage usage separates voice models from aligner and removes them independently`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-storage-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func writeBytes(_ rel: String, count: Int) throws {
            let url = root.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x5A, count: count).write(to: url)
        }

        try writeBytes("books/active1/original.epub", count: 8_192)
        try writeBytes("books/deleted1/original.epub", count: 4_096)
        try writeBytes("audiobooks/rec1/part1.m4a", count: 16_384)
        try writeBytes("models/\(AsrModelTier.nano.fileName)", count: 32_768)
        try writeBytes("models/\(KokoroModel.folderName)/kokoro-v1.1-zh.onnx", count: 65_536)
        try writeBytes("models/\(KokoroModel.folderName)/voices-v1.1-zh.bin", count: 4_096)
        try writeBytes("fonts/LXGWWenKai.ttf", count: 12_288)
        try writeBytes("library.db", count: 4_096)

        let usage = await StorageUsage.measure(dir: root, active: ["active1": "红楼梦"])
        #expect(usage.bookBytes > 0)
        #expect(usage.deletedBytes > 0)
        #expect(usage.audioBytes > 0)
        #expect(usage.cohereBytes > 0)
        #expect(usage.voiceModelBytes > usage.cohereBytes)
        #expect(usage.fontBytes > 0)
        // Voice models must NOT be lumped into "other"
        #expect(usage.otherBytes < usage.voiceModelBytes)

        // Removing Cohere ASR models must preserve voice models
        StorageUsage.removeCohere(in: root)
        let afterCohere = await StorageUsage.measure(dir: root, active: ["active1": "红楼梦"])
        #expect(afterCohere.cohereBytes == 0)
        #expect(afterCohere.voiceModelBytes == usage.voiceModelBytes)

        // Removing voice models leaves books and audiobooks intact
        StorageUsage.removeVoiceModels(in: root)
        let afterVoice = await StorageUsage.measure(dir: root, active: ["active1": "红楼梦"])
        #expect(afterVoice.voiceModelBytes == 0)
        #expect(afterVoice.bookBytes == usage.bookBytes)
        #expect(afterVoice.audioBytes == usage.audioBytes)
    }

    @Test func `StorageUsage lists recoverable deleted books and clears after restore`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-storage-deleted-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let core = try YuyueCore.open(dataDir: root.path(percentEncoded: false), deviceName: "TestMac", platform: "macos")
        let sampleURL = root.appending(path: "sample.txt")
        try "第一章 起点\n\n窗外下着小雨，屋里点着一盏暖灯。\n".write(to: sampleURL, atomically: true, encoding: .utf8)

        let imported = try core.importBook(path: sampleURL.path(percentEncoded: false))
        try core.deleteBook(id: imported.id)

        let deletedUsage = await StorageUsage.measure(dir: root, active: [:], core: core)
        #expect(deletedUsage.deleted.count == 1)
        #expect(deletedUsage.deleted.first?.id == imported.id)
        #expect(deletedUsage.deleted.first?.summary.title == imported.title)
        #expect((deletedUsage.deleted.first?.bytes ?? 0) > 0)
        #expect(deletedUsage.deletedBytes > 0)

        _ = try core.restoreBook(id: imported.id)
        let restoredUsage = await StorageUsage.measure(dir: root, active: [imported.id: imported.title], core: core)
        #expect(restoredUsage.deleted.isEmpty)
        #expect(restoredUsage.books.contains { $0.id == imported.id })
        #expect(restoredUsage.sectionCacheClearableBytes > 0)
        #expect(restoredUsage.bookBytes + restoredUsage.sectionCacheClearableBytes <= restoredUsage.total)

        let cleaned = try core.pruneSectionCache(maxBooks: 0, maxBytes: 0)
        #expect(cleaned.clearedBooks == 1)
        #expect(cleaned.freedBytes > 0)

        let clearedUsage = await StorageUsage.measure(dir: root, active: [imported.id: imported.title], core: core)
        #expect(clearedUsage.sectionCacheClearableBytes == 0)
        #expect(clearedUsage.bookBytes == restoredUsage.bookBytes)
        #expect(clearedUsage.total < restoredUsage.total)
    }

    #if os(macOS)
    @Test func `LinkedSourceAccess deduplicates shared ZIP bookmarks and prunes safely`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-linked-access-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = root.appending(path: "novels.zip")
        try Data("stub".utf8).write(to: archive)

        let access = LinkedSourceAccess(dataDir: root)
        let batch = (0..<50).map { i in (url: archive, bookID: String(format: "%032x", i)) }
        access.rememberBatch(batch)

        // Check persisted JSON stores 1 URL entry instead of 50 duplicated bookmark blobs.
        let storePath = root.appending(path: "linked-bookmarks.json")
        if let raw = try? Data(contentsOf: storePath),
           let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let urls = json["urls"] as? [String: Any],
           let bookPath = json["bookPath"] as? [String: Any] {
            #expect(urls.count <= 1)
            #expect(bookPath.count == (urls.isEmpty ? 0 : 50))
        }

        // Pruning to empty set drops all book entries cleanly.
        access.pruneForgottenBookmarks(keeping: [])
        if let raw = try? Data(contentsOf: storePath),
           let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let urls = json["urls"] as? [String: Any],
           let bookPath = json["bookPath"] as? [String: Any] {
            #expect(urls.isEmpty)
            #expect(bookPath.isEmpty)
        }
        access.stopAll()
    }
    #endif

    @Test func `OPDS author splitting and fallback metadata apply when ebook lacks embedded metadata`() async throws {
        #expect(Library.splitAuthors("曹雪芹、高鹗") == ["曹雪芹", "高鹗"])
        #expect(Library.splitAuthors("  Jane Austen ; Charlotte Bronte  ") == ["Jane Austen", "Charlotte Bronte"])
        #expect(Library.splitAuthors("   ").isEmpty)

        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-import-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let txt = root.appending(path: "test.txt")
        try Data("第一章 开始\n这是一段测试文字。\n".utf8).write(to: txt)

        let core = try YuyueCore.open(dataDir: root.path(percentEncoded: false), deviceName: "Test", platform: "macos")
        let imported = try await Library.importBook(
            core,
            path: txt.path(percentEncoded: false),
            fallbackTitle: "OPDS Catalog Title",
            fallbackAuthors: ["测试作者"]
        )
        #expect(imported.title == "OPDS Catalog Title")
        #expect(imported.authors == ["测试作者"])
    }

    @Test func `capsule progress text uses chapter percentage matching the progress bar`() {
        let chapterNote = ReaderModel.capsuleProgressText(chapterProgress: 160.0 / 282.0, minutesLeft: 6, isPodcast: false)
        #expect(chapterNote.contains("57%"))
        #expect(chapterNote.contains("6"))
        #expect(!chapterNote.contains("0%"))

        let episodeNote = ReaderModel.capsuleProgressText(chapterProgress: 0.25, minutesLeft: 12, isPodcast: true)
        #expect(episodeNote.contains("25%"))
        #expect(episodeNote.contains("12"))
        #expect(episodeNote != chapterNote)

        let clamped = ReaderModel.capsuleProgressText(chapterProgress: 1.5, minutesLeft: 1, isPodcast: false)
        #expect(clamped.contains("100%"))
    }

    @Test func `side margin responds to bodyWidth across phone, wide single-column, and spread`() {
        // Phone (393 pt, 18 pt font): 窄 = 12, 适中 = 24, 宽 = 36
        #expect(ReaderPager.sideMargin(width: 393, fontSize: 18, columns: 1, bodyWidth: 1.0) == 12)
        #expect(ReaderPager.sideMargin(width: 393, fontSize: 18, columns: 1, bodyWidth: 0.5) == 24)
        #expect(ReaderPager.sideMargin(width: 393, fontSize: 18, columns: 1, bodyWidth: 0.0) == 36)

        // Wide single column (1024 pt, 18 pt font): 窄 < 适中 < 宽
        let narrow1 = ReaderPager.sideMargin(width: 1024, fontSize: 18, columns: 1, bodyWidth: 1.0)
        let medium1 = ReaderPager.sideMargin(width: 1024, fontSize: 18, columns: 1, bodyWidth: 0.5)
        let wide1 = ReaderPager.sideMargin(width: 1024, fontSize: 18, columns: 1, bodyWidth: 0.0)
        #expect(narrow1 == 24)
        #expect(medium1 == 98)
        #expect(wide1 == 206)
        #expect(narrow1 < medium1 && medium1 < wide1)

        // Desktop wide single column (1646 pt, 19 pt font): ~46 em text (874 pt), balanced margins
        let desktopMedium = ReaderPager.sideMargin(width: 1646, fontSize: 19, columns: 1, bodyWidth: 0.5)
        #expect(desktopMedium == 386)

        // Dual-column spread (1280 pt, 18 pt font): 窄 < 适中 < 宽
        let narrow2 = ReaderPager.sideMargin(width: 1280, fontSize: 18, columns: 2, bodyWidth: 1.0)
        let medium2 = ReaderPager.sideMargin(width: 1280, fontSize: 18, columns: 2, bodyWidth: 0.5)
        let wide2 = ReaderPager.sideMargin(width: 1280, fontSize: 18, columns: 2, bodyWidth: 0.0)
        #expect(narrow2 == 28)
        #expect(medium2 == 41)
        #expect(wide2 == 104)
        #expect(narrow2 < medium2 && medium2 < wide2)

        #expect(TypesetCard.normalizeBodyWidth(0.95) == 1.0)
        #expect(TypesetCard.normalizeBodyWidth(0.5) == 0.5)
        #expect(TypesetCard.normalizeBodyWidth(0.1) == 0.0)
    }

    @Test func `TOC boilerplate detection separates license entries from main chapters`() {
        let kinds: [SectionKind] = [.boilerplate, .text, .text, .boilerplate]
        #expect(TocChapter.isBoilerplateRange(0..<1, in: kinds) == true)
        #expect(TocChapter.isBoilerplateRange(1..<2, in: kinds) == false)
        #expect(TocChapter.isBoilerplateRange(2..<4, in: kinds) == false)
        #expect(TocChapter.isBoilerplateRange(3..<4, in: kinds) == true)
        #expect(TocChapter.isBoilerplateRange(4..<5, in: kinds) == false)
    }

    @Test func `companion slash query detects leading slash and stops on whitespace or newline`() {
        #expect(CompanionCommand.slashQuery(in: "") == nil)
        #expect(CompanionCommand.slashQuery(in: "普通问题") == nil)
        #expect(CompanionCommand.slashQuery(in: "什么是 /recap") == nil)
        #expect(CompanionCommand.slashQuery(in: "/") == "")
        #expect(CompanionCommand.slashQuery(in: "／") == "")
        #expect(CompanionCommand.slashQuery(in: "/re") == "re")
        #expect(CompanionCommand.slashQuery(in: "/人物") == "人物")
        #expect(CompanionCommand.slashQuery(in: "/characters 闰土") == nil)
        #expect(CompanionCommand.slashQuery(in: "/recap\n第二行") == nil)
    }

    @Test func `companion slash matching supports English names and Chinese keywords`() {
        #expect(CompanionCommand.matching("").count == CompanionCommand.all.count)

        let byPrefix = CompanionCommand.matching("re")
        #expect(byPrefix.map(\.name).prefix(2) == ["recap", "read"])

        let byChineseTitle = CompanionCommand.matching("人物")
        #expect(byChineseTitle.first?.name == "characters")

        let byChineseKeyword = CompanionCommand.matching("剧透")
        #expect(byChineseKeyword.contains(where: { $0.name == "whole" }))

        #expect(CompanionCommand.matching("zzzz-no-match").isEmpty)
    }

    @Test func `companion slash parsing extracts command and optional multiline argument`() throws {
        let clear = try #require(CompanionCommand.parse("/clear"))
        #expect(clear.command.action == .clear)
        #expect(clear.argument.isEmpty)

        let fullWidth = try #require(CompanionCommand.parse("／人物关系 闰土"))
        #expect(fullWidth.command.action == .characters)
        #expect(fullWidth.argument == "闰土")

        let multiline = try #require(CompanionCommand.parse("/whole 结局是什么\n还有伏笔吗"))
        #expect(multiline.command.action == .scope(.whole))
        #expect(multiline.argument == "结局是什么\n还有伏笔吗")

        #expect(CompanionCommand.parse("/unknown something") == nil)
        #expect(CompanionCommand.parse("第一行\n第二行") == nil)

        let promptWithArg = try #require(fullWidth.command.question(argument: fullWidth.argument, hasQuote: false, chapterTitle: "故乡"))
        #expect(promptWithArg.contains("闰土"))

        let chapterCmd = try #require(CompanionCommand.parse("/chapter")?.command)
        let chapterPrompt = try #require(chapterCmd.question(argument: "", hasQuote: false, chapterTitle: "孔乙己"))
        #expect(chapterPrompt.contains("孔乙己"))
    }

    @MainActor @Test func `companion streaming strips reasoning blocks, trailing follow-ups, and clean note citations`() {
        let thinkingOnly = BookCompanion.streamingPreview(from: "<think>正在推理人物动机")
        #expect(thinkingOnly.visible.isEmpty)
        #expect(thinkingOnly.thinking == true)

        let midStream = BookCompanion.streamingPreview(
            from: "<think>先核对原文</think>\n父亲买橘子这一幕写得很克制 [e1]，但细节极重 [e2"
        )
        #expect(midStream.thinking == false)
        #expect(midStream.visible == "父亲买橘子这一幕写得很克制 [e1]，但细节极重")

        let withFollowUp = BookCompanion.streamingPreview(
            from: "<think>ok</think>这是回答正文 [e1]。\n接着问：后来呢｜父亲说了什么"
        )
        #expect(withFollowUp.visible == "这是回答正文 [e1]。")

        let proseMentionsFollowUp = BookCompanion.streamingPreview(
            from: "他在文中接着问了一句为什么。\n第二段应该保留。\n接着问：后续如何？"
        )
        #expect(proseMentionsFollowUp.visible == "他在文中接着问了一句为什么。\n第二段应该保留。")

        let enFollowUp = BookCompanion.streamingPreview(
            from: "Main answer.\nFollow-up: Why did he leave?"
        )
        #expect(enFollowUp.visible == "Main answer.")

        let normalNextLine = BookCompanion.streamingPreview(
            from: "Step 1.\nNext: he leaves the city."
        )
        #expect(normalNextLine.visible == "Step 1.\nNext: he leaves the city.")

        #expect(BookCompanion.noteText(from: "第一段分析 [e1]。\n第二段补充 [3]。") == "第一段分析。\n第二段补充。")

        // Markdown rendering next to CJK punctuation & bullet list cleanup
        let mdReply = "* **神经症的根源在于性格结构**：人格紊乱是精神疾病的根源 [e1]。\n* **文化因素**：不同于前人 [2]。"
        let segs = BookCompanion.richSegments(from: mdReply)
        #expect(segs.contains(.bullet))
        #expect(segs.contains(.bold("神经症的根源在于性格结构")))
        #expect(segs.contains(.citation(1)))
        #expect(BookCompanion.noteText(from: mdReply) == "• 神经症的根源在于性格结构：人格紊乱是精神疾病的根源。\n• 文化因素：不同于前人。")

        // Multi-select composed thought: replies only vs Q+A combined
        let t1 = BookCompanion.Turn(
            question: "这一章讲了什么？",
            quote: nil,
            scope: .read,
            anchor: nil,
            askedAt: Position(section: 0, sentence: 0),
            answer: BookCompanion.Answer(text: "* **核心观点**：性格冲突 [e1]。", sources: [:], label: "m")
        )
        let t2 = BookCompanion.Turn(
            question: "那弗洛伊德怎么看？",
            quote: nil,
            scope: .read,
            anchor: nil,
            askedAt: Position(section: 0, sentence: 1),
            answer: BookCompanion.Answer(text: "他更强调本能 [e2]。", sources: [:], label: "m")
        )
        let answersOnly = BookCompanion.composedThought(from: [t1, t2], picks: [
            .init(turnID: t1.id, role: .answer),
            .init(turnID: t2.id, role: .answer),
        ])
        #expect(answersOnly == "• 核心观点：性格冲突。\n\n他更强调本能。")

        let qaMixed = BookCompanion.composedThought(from: [t1, t2], picks: [
            .init(turnID: t1.id, role: .question),
            .init(turnID: t1.id, role: .answer),
            .init(turnID: t2.id, role: .question),
        ])
        let expectedQA = [
            String(localized: "问：\("这一章讲了什么？")"),
            String(localized: "答：\("• 核心观点：性格冲突。")"),
        ].joined(separator: "\n") + "\n\n" + String(localized: "问：\("那弗洛伊德怎么看？")")
        #expect(qaMixed == expectedQA)
    }

    @Test func `note markdown parses bare CR and full CommonMark + GFM + highlight syntax`() {
        let raw =
            "# 一级标题\r\r" +
            "## 二级标题\r\r" +
            "- 无序列表\r" +
            "  - 缩进两个空格成为下一级\r" +
            "- 第二项\r\r" +
            "1. 有序列表\r" +
            "2. 回车自动续号\r\r" +
            "**加粗**、*斜体*、***加粗斜体***、~~删除线~~、==高亮=="

        let blocks = NoteMarkdown.parse(raw)
        #expect(blocks.count == 8)
        #expect(blocks[0] == .heading(level: 1, inlines: [.text("一级标题")]))
        #expect(blocks[1] == .heading(level: 2, inlines: [.text("二级标题")]))
        #expect(blocks[2] == .listItem(kind: .unordered, indent: 0, marker: "•", checked: nil, inlines: [.text("无序列表")]))
        #expect(blocks[3] == .listItem(kind: .unordered, indent: 1, marker: "◦", checked: nil, inlines: [.text("缩进两个空格成为下一级")]))
        #expect(blocks[5] == .listItem(kind: .ordered, indent: 0, marker: "1.", checked: nil, inlines: [.text("有序列表")]))
        #expect(blocks[6] == .listItem(kind: .ordered, indent: 0, marker: "2.", checked: nil, inlines: [.text("回车自动续号")]))
        if case .paragraph(let inlines) = blocks[7] {
            #expect(inlines.contains(.strong([.text("加粗")])))
            #expect(inlines.contains(.emphasis([.text("斜体")])))
            #expect(inlines.contains(.strong([.emphasis([.text("加粗斜体")])])))
            #expect(inlines.contains(.strike([.text("删除线")])))
            #expect(inlines.contains(.highlight([.text("高亮")])))
        } else {
            Issue.record("Expected final paragraph block")
        }

        let gfm = """
        - [ ] 待办
          - [x] 完成

        > [!tip] 阅读提示
        > 嵌套引用
        > > 第二层

        ```swift
        let x = "**raw**"
        ```

        | 人物 | 主张 |
        | :--- | ---: |
        | 阿多诺 | **批判** |

        ---

        保留\\*星号\\*，snake_case_name 不变，[链接](https://example.com)[^1]。

        [^1]: 脚注
        """
        let gfmBlocks = NoteMarkdown.parse(gfm)
        #expect(gfmBlocks.contains(where: { if case .listItem(.task, 0, _, false, _) = $0 { return true }; return false }))
        #expect(gfmBlocks.contains(where: { if case .listItem(.task, 1, _, true, _) = $0 { return true }; return false }))
        #expect(gfmBlocks.contains(where: { if case .blockQuote(_, "TIP", "阅读提示") = $0 { return true }; return false }))
        #expect(gfmBlocks.contains(.codeBlock(language: "swift", code: "let x = \"**raw**\"")))
        #expect(gfmBlocks.contains(where: { if case .table([.left, .right], _, _) = $0 { return true }; return false }))
        #expect(gfmBlocks.contains(.horizontalRule))
        #expect(gfmBlocks.contains(where: { if case .footnoteDef("1", _) = $0 { return true }; return false }))
        #expect(NoteMarkdown.safeLinkURL("https://example.com") != nil)
        #expect(NoteMarkdown.safeLinkURL("javascript:alert(1)") == nil)
    }

    @Test func `paragraph translation detects classical Chinese vs Japanese vs English and parses numbered batches`() {
        #expect(ParagraphTranslation.target(texts: ["北冥有鱼，其名为鲲。鲲之大，不知其几千里也。"], bookLanguage: "zh", uiChinese: true) == .zhModern)
        #expect(ParagraphTranslation.target(texts: ["国境の長いトンネルを抜けると雪国であった。"], bookLanguage: "ja", uiChinese: true) == .zhHans)
        #expect(ParagraphTranslation.target(texts: ["It is a truth universally acknowledged."], bookLanguage: "en", uiChinese: true) == .zhHans)
        #expect(ParagraphTranslation.target(texts: ["北冥有鱼，其名为鲲。"], bookLanguage: "zh", uiChinese: false) == .en)
        #expect(ParagraphTranslation.target(texts: ["It is a truth universally acknowledged."], bookLanguage: "en", uiChinese: false) == .zhHans)

        let raw = """
        <think>逐段翻译</think>
        [1] 北海里有一条鱼，它的名字叫鲲。
        鲲的体型非常巨大，不知道有几千里长。

        【2】：它变化成为鸟，名字叫鹏。
        """
        let parsed = ParagraphTranslation.parseNumbered(raw, count: 3)
        #expect(parsed[0] == "北海里有一条鱼，它的名字叫鲲。\n鲲的体型非常巨大，不知道有几千里长。")
        #expect(parsed[1] == "它变化成为鸟，名字叫鹏。")
        #expect(parsed[2] == nil)

        #expect(ParagraphTranslation.parseNumbered("单段直接返回译文。", count: 1) == ["单段直接返回译文。"])
    }

    #if os(macOS)
    @Test @MainActor func `macOS translate popover exposes contextual header and semantic options`() throws {
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "zh-Hans", uiChinese: true) == String(localized: "文言 / 古文译白话"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: nil, uiChinese: true) == String(localized: "文言 / 古文译白话"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "und", uiChinese: true) == String(localized: "文言 / 古文译白话"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "en-US", uiChinese: true) == String(localized: "外文译中文"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "ja", uiChinese: true) == String(localized: "外文译中文"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "zh-Hans", uiChinese: false) == String(localized: "外文译英文"))
        #expect(MacReaderTranslatePopover.headerTitle(bookLanguage: "en", uiChinese: false) == String(localized: "外文译中文"))

        let opts = MacReaderTranslatePopover.options
        #expect(opts.map(\.mode) == [.off, .bilingual, .only])
        #expect(opts.map(\.icon) == ["text.alignleft", "translate", "text.quote"])

        // Inline floating card positioning: centered under toolbar trigger, trailing under shelf split pill, and clamped near edges.
        let centered = YYInlineMenuGeometry.cardOrigin(
            triggerRect: CGRect(x: 860, y: 16, width: 34, height: 26),
            cardWidth: 212,
            containerSize: CGSize(width: 1040, height: 720),
            alignment: .centered,
            gap: 9,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: 700, y: 52)
        )
        #expect(centered == CGPoint(x: 771, y: 51))

        let trailing = YYInlineMenuGeometry.cardOrigin(
            triggerRect: CGRect(x: 786, y: 20, width: 86, height: 28),
            cardWidth: 304,
            containerSize: CGSize(width: 900, height: 680),
            alignment: .trailing,
            gap: 6,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: 568, y: 54)
        )
        #expect(trailing == CGPoint(x: 568, y: 54))

        let clampedRight = YYInlineMenuGeometry.cardOrigin(
            triggerRect: CGRect(x: 980, y: 16, width: 34, height: 26),
            cardWidth: 212,
            containerSize: CGSize(width: 1040, height: 720),
            alignment: .centered,
            gap: 9,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: 700, y: 52)
        )
        #expect(clampedRight == CGPoint(x: 816, y: 51))

        let fallback = YYInlineMenuGeometry.cardOrigin(
            triggerRect: .zero,
            cardWidth: 212,
            containerSize: CGSize(width: 1040, height: 720),
            alignment: .centered,
            gap: 9,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: 700, y: 52)
        )
        #expect(fallback == CGPoint(x: 700, y: 52))

        // Render the arrowless inline card in light and dark mode to verify layout.
        let previewDir = ProcessInfo.processInfo.environment["YY_INLINE_MENU_PREVIEW_DIR"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
        if let previewDir {
            try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
        }
        for (name, dark) in [("translate-light", false), ("translate-dark", true)] {
            let canvasSize = NSSize(width: 272, height: 210)
            let view = ZStack {
                YYColor.bg
                MacReaderTranslateMenuContent(
                    header: String(localized: "文言 / 古文译白话"),
                    selectedMode: .off,
                    onSelect: { _ in }
                )
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .environment(\.colorScheme, dark ? .dark : .light)
            .transaction { $0.disablesAnimations = true }
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = NSRect(origin: .zero, size: canvasSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            #expect(png.count > 1000)
            if let previewDir {
                try png.write(to: previewDir.appending(path: "\(name).png"))
            }
        }
    }
    #endif

    @Test func `custom companion prompts deduplicate, sanitize commands, cap at eight, and wire into slash commands`() {
        #expect(CompanionPrompts.defaults.map(\.command) == ["grammar", "baihua", "logic"])

        var items: [CompanionPrompts.Item] = []
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id: "a", command: "  /Syntax  ", prompt: "  拆解这句语法与长难句  "),
            in: items
        )
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id: "dup", command: "other", prompt: "拆解这句语法与长难句"),
            in: items
        )
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id: "b", command: "", prompt: "把这段古文译成现代白话"),
            in: items
        )
        #expect(items.map(\.command) == ["syntax", "ask1"])
        #expect(items.map(\.prompt) == ["拆解这句语法与长难句", "把这段古文译成现代白话"])

        // Editing an existing item updates its command and avoids reserved command collisions.
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id: "b", command: "/recap", prompt: "把这段古文译成现代白话"),
            in: items
        )
        #expect(items[1].command == "recap2")

        for i in 1 ... 10 {
            items = CompanionPrompts.upserting(
                CompanionPrompts.Item(id: "item-\(i)", command: "", prompt: "提问 \(i)"),
                in: items
            )
        }
        #expect(items.count == CompanionPrompts.maxCount)
        items = CompanionPrompts.removing(id: "b", from: items)
        #expect(items.count == CompanionPrompts.maxCount - 1)

        let cmds = CompanionCommand.customCommands(from: [
            CompanionPrompts.Item(id: "1", command: "grammar", prompt: "拆解这句长难句"),
            CompanionPrompts.Item(id: "2", command: "fy", prompt: "文言译白话"),
        ])
        #expect(cmds.map(\.name) == ["grammar", "fy"])
        let matched = CompanionCommand.matching("文言", in: cmds)
        #expect(matched.first?.action == .custom("文言译白话"))
        let parsed = CompanionCommand.parse("/grammar 重点看从句", in: cmds)
        #expect(parsed?.command.question(argument: parsed?.argument ?? "", hasQuote: true, chapterTitle: nil) == "拆解这句长难句\n重点看从句")

        // Long prompts (> 160 chars) are preserved without truncation and display via short title.
        let longBody = String(repeating: "请逐句分析逻辑结构并结合上下文给出例证。", count: 20)
        #expect(longBody.count > 300)
        let titled = CompanionPrompts.upserting(
            CompanionPrompts.Item(id: "long1", command: "deep", prompt: longBody, title: "深度精读"),
            in: []
        )
        #expect(titled.count == 1)
        #expect(titled[0].prompt == longBody)
        #expect(titled[0].displayTitle == "深度精读")
        let titledCmd = CompanionCommand.customCommands(from: titled).first
        #expect(titledCmd?.title == "深度精读")

        // Persisted v0.1.0–v0.1.10 JSON without `title` must keep decoding cleanly.
        let legacyData = #"[{"id":"old","command":"ask1","prompt":"老提问"}]"#.data(using: .utf8)!
        let decodedLegacy = try! JSONDecoder().decode([CompanionPrompts.Item].self, from: legacyData)
        #expect(decodedLegacy.first?.title == "")
        #expect(decodedLegacy.first?.displayTitle == "老提问")

        // Selection action resolution.
        #expect(CompanionPrompts.resolvedSelectionPrompt(action: "", items: titled) == nil)
        #expect(CompanionPrompts.resolvedSelectionPrompt(action: "explain", items: titled)?.commandAction == .explain)
        #expect(CompanionPrompts.resolvedSelectionPrompt(action: "prompt:long1", items: titled)?.displayTitle == "深度精读")
        #expect(CompanionPrompts.resolvedSelectionPrompt(action: "prompt:missing", items: titled) == nil)
    }

    @Test func `annual reading heatmap aligns weeks to Monday and computes active days and longest streak`() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        let jan1 = cal.date(from: DateComponents(year: 2026, month: 1, day: 1))! // Thursday -> 3 leading pads (Mon, Tue, Wed)
        let yearDays = (0 ..< 365).compactMap { cal.date(byAdding: .day, value: $0, to: jan1) }
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 1))!

        let times: [DayTime] = [
            DayTime(day: "2026-01-02", book: "b1", readSeconds: 600, listenSeconds: 0),
            DayTime(day: "2026-01-03", book: "b1", readSeconds: 1200, listenSeconds: 700),
            DayTime(day: "2026-01-04", book: "b2", readSeconds: 3600, listenSeconds: 0),
            DayTime(day: "2026-02-10", book: "b1", readSeconds: 300, listenSeconds: 0),
        ]
        let map = ReadingHeatmap(yearDays: yearDays, times: times, now: now, calendar: cal)
        #expect(map.weeks.count == 53)
        #expect(map.weeks.allSatisfy { $0.count == 7 })
        #expect(map.weeks[0][0].date == nil)
        #expect(map.weeks[0][1].date == nil)
        #expect(map.weeks[0][2].date == nil)
        #expect(map.weeks[0][3].dayKey == "2026-01-01")
        #expect(map.activeDays == 4)
        #expect(map.longestStreak == 3)
        #expect(ReadingHeatmap.level(for: 0) == 0)
        #expect(ReadingHeatmap.level(for: 600) == 1)
        #expect(ReadingHeatmap.level(for: 1500) == 2)
        #expect(ReadingHeatmap.level(for: 2400) == 3)
        #expect(ReadingHeatmap.level(for: 4000) == 4)
    }

    @Test func `paper appearance pairs day and night presets keeping typography`() {
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .plain, custom: nil), dark: true) == .dark)
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .kami, custom: nil), dark: true) == .kamiNight)
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .sage, custom: nil), dark: true) == .kamiNight)
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .eink, custom: nil), dark: true) == .kamiNight)
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .dark, custom: nil), dark: false) == .plain)
        #expect(PaperAppearance.pairedPreset(for: .init(preset: .kamiNight, custom: nil), dark: false) == .kami)
    }

    @Test func `paper appearance rewrites initial section HTML without flashing`() {
        let raw = """
        <!DOCTYPE html>
        <html lang="zh-CN" data-yy-paper="kami" data-yy-mode="paginated" data-yy-texture="xuan" style="--yy-fs:18px;--yy-p-bg:#F5F4ED;color-scheme:light">
        <body><p>故乡</p></body></html>
        """

        let nightPreset = PaperAppearance.applyToHTML(raw, presetID: "kaminight", customStyle: nil, customTexture: nil)
        #expect(nightPreset.contains(#"data-yy-paper="kaminight""#))
        #expect(!nightPreset.contains("data-yy-texture="))
        #expect(nightPreset.contains(#"style="--yy-fs:18px""#))
        #expect(!nightPreset.contains("--yy-p-bg:"))

        let nightCustom = PaperAppearance.applyToHTML(
            raw,
            presetID: "dark",
            customStyle: "--yy-p-bg:#18202B;--yy-p-ink:#C9D3DE;color-scheme:dark",
            customTexture: "linen"
        )
        #expect(nightCustom.contains(#"data-yy-paper="dark""#))
        #expect(nightCustom.contains(#"data-yy-texture="linen""#))
        #expect(nightCustom.contains(#"style="--yy-fs:18px;--yy-p-bg:#18202B;--yy-p-ink:#C9D3DE;color-scheme:dark""#))

        let withImage = PaperAppearance.applyToHTML(
            raw,
            presetID: "kami",
            customStyle: "--yy-p-bg:#F5F0E1;--yy-p-ink:#2B261E;color-scheme:light",
            customTexture: nil,
            bgImageURL: "/papers/a1b2c3d4e5f67890.jpg",
            bgImageMode: "stretch",
            bgImageOpacity: 0.75
        )
        #expect(withImage.contains(#"data-yy-bg-img="1""#))
        #expect(withImage.contains(#"data-yy-bg-mode="stretch""#))
        #expect(withImage.contains("--yy-p-bg-img:url(/papers/a1b2c3d4e5f67890.jpg)"))
        #expect(withImage.contains("--yy-p-bg-alpha:0.75"))

        let clearedImage = PaperAppearance.applyToHTML(withImage, presetID: "dark", customStyle: nil, customTexture: nil)
        #expect(!clearedImage.contains("data-yy-bg-img="))
        #expect(!clearedImage.contains("data-yy-bg-mode="))
        #expect(!clearedImage.contains("--yy-p-bg-img:"))
        #expect(!clearedImage.contains("--yy-p-bg-alpha:"))
    }

    @MainActor @Test func `font settings forward fontFace and system sans to reader script`() {
        var s = ReaderSettings.standard
        s.paper = .kami
        // With font == nil on serif-default kami (when follow is off), default id reflects serif,
        // and explicitly choosing "system" applies .sans so the reading page switches to sans.
        FontShelf.shared.apply("system", to: &s)
        #expect(s.font == .sans)
        #expect(s.script()["font"] as? String == "sans")

        FontShelf.shared.apply("notoserif", to: &s)
        #expect(s.fontFace == "notoserif")
        #expect(s.script()["font"] as? String == "\"yy-notoserif\", var(--yy-serif)")

        FontShelf.shared.apply("file:我的字.ttf", to: &s)
        #expect(s.script()["font"] as? String == "\"yy-file:我的字.ttf\", var(--yy-serif)")

        FontShelf.shared.apply("local:Yuanti SC", to: &s)
        #expect(s.script()["font"] as? String == "\"Yuanti SC\", var(--yy-sans)")

        FontShelf.shared.apply("publisher", to: &s)
        #expect(s.font == .publisher)
        #expect(s.fontFace == nil)
        #expect(FontShelf.id(of: s) == "publisher")
        #expect(s.script()["font"] as? String == "publisher")
    }

    @Test func `remote library hasEntry clears after deletion and restores on undo`() {
        func summary(id: String, title: String, available: Bool = true, record: Bool = false) -> BookSummary {
            BookSummary(
                id: id,
                title: title,
                authors: ["F. Scott Fitzgerald"],
                language: "en",
                format: .epub,
                coverPath: nil,
                addedAt: 1,
                openedAt: nil,
                finishedAt: nil,
                progress: 0,
                status: .want,
                collections: [],
                readMinutes: 0,
                listenMinutes: 0,
                available: available,
                page: 0,
                record: record,
                rating: nil,
                comment: nil,
                tags: [],
                startedAt: nil
            )
        }

        let got = ["src1/entry-gatsby": "book-123"]
        let book = summary(id: "book-123", title: "The Great Gatsby")
        #expect(RemoteSources.hasEntry(entryID: "entry-gatsby", entryTitle: "1925_gatsby", sourceID: "src1", got: got, books: [book]) == true)
        #expect(RemoteSources.hasEntry(entryID: "entry-gatsby", entryTitle: "The Great Gatsby", sourceID: "src1", got: got, books: []) == false)
        #expect(RemoteSources.hasEntry(entryID: "entry-gatsby", entryTitle: "The Great Gatsby", sourceID: "src1", got: got, books: [summary(id: "book-123", title: "The Great Gatsby", record: true)]) == false)
        #expect(RemoteSources.hasEntry(entryID: "entry-gatsby", entryTitle: "The Great Gatsby", sourceID: "src1", got: got, books: [summary(id: "book-123", title: "The Great Gatsby", available: false)]) == false)
    }

    @Test func `kokoro installation checks English lexicon, gates unknown network path, and aligns default narrators`() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-kokoro-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let dir = KokoroModel.folder(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for name in ["model.int8.onnx", "voices.bin", "tokens.txt", "lexicon-zh.txt"] {
            try Data([1]).write(to: dir.appending(path: name))
        }
        #expect(KokoroModel.installed(root) == false)

        try Data([1]).write(to: dir.appending(path: "lexicon-us-en.txt"))
        if !KokoroModel.deviceUnsupported {
            #expect(KokoroModel.installed(root) == true)
        }

        // Unknown network path or cellular path must never auto-start large model downloads (#46).
        #expect(KokoroDownload.canAutoStartOnWifi(pathKnown: false, isSatisfied: false, isExpensive: false) == false)
        #expect(KokoroDownload.canAutoStartOnWifi(pathKnown: false, isSatisfied: true, isExpensive: false) == false)
        #expect(KokoroDownload.canAutoStartOnWifi(pathKnown: true, isSatisfied: false, isExpensive: false) == false)
        #expect(KokoroDownload.canAutoStartOnWifi(pathKnown: true, isSatisfied: true, isExpensive: true) == false)
        #expect(KokoroDownload.canAutoStartOnWifi(pathKnown: true, isSatisfied: true, isExpensive: false) == true)

        let zhDefault = try #require(KokoroModel.fallbackSpeakers.first(where: { $0.id == "kokoro.zf_001" }))
        let enDefault = try #require(KokoroModel.fallbackSpeakers.first(where: { $0.id == "kokoro.af_maple" }))
        #expect(KokoroVoice(speaker: zhDefault).isDefaultNarrator == true)
        #expect(KokoroVoice(speaker: enDefault).isDefaultNarrator == true)
    }

    // MARK: - #58 EdgeTTS truncated stream rejection

    @Test func `EdgeTTS rejects truncated stream without Path turn.end and accepts complete stream`() async throws {
        func makeAudioFrame(_ payload: Data) -> URLSessionWebSocketTask.Message {
            let header = Data("X-RequestId:test\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n".utf8)
            var frame = Data([UInt8((header.count >> 8) & 0xFF), UInt8(header.count & 0xFF)])
            frame.append(header)
            frame.append(payload)
            return .data(frame)
        }

        // Partial audio followed by disconnect (no Path:turn.end) must throw, never return partial bytes.
        let partialFrames: [Result<URLSessionWebSocketTask.Message, Error>] = [
            .success(makeAudioFrame(Data([0xFF, 0xFB, 0x10, 0x20]))),
            .failure(URLError(.networkConnectionLost)),
        ]
        var partialIdx = 0
        await #expect(throws: URLError.self) {
            _ = try await EdgeTTS.collectAudioFrames {
                defer { partialIdx += 1 }
                return try partialFrames[partialIdx].get()
            }
        }

        // Complete stream ending with Path:turn.end returns concatenated audio bytes.
        let partA = Data([0xFF, 0xFB, 0x01, 0x02])
        let partB = Data([0x03, 0x04, 0x05])
        let completeFrames: [URLSessionWebSocketTask.Message] = [
            makeAudioFrame(partA),
            makeAudioFrame(partB),
            .string("X-RequestId:test\r\nPath:turn.end\r\n"),
        ]
        var completeIdx = 0
        let audio = try await EdgeTTS.collectAudioFrames {
            defer { completeIdx += 1 }
            return completeFrames[completeIdx]
        }
        #expect(audio == partA + partB)

        // Path:turn.end with zero audio bytes throws emptyAudio.
        var emptySent = false
        await #expect(throws: EdgeTTS.EdgeError.self) {
            _ = try await EdgeTTS.collectAudioFrames {
                if !emptySent {
                    emptySent = true
                    return .string("X-RequestId:test\r\nPath:turn.end\r\n")
                }
                throw URLError(.networkConnectionLost)
            }
        }

        // Cancelled task throws CancellationError even if receive fails.
        let cancelTask = Task {
            try await EdgeTTS.collectAudioFrames {
                try await Task.sleep(for: .seconds(5))
                return .string("Path:turn.end")
            }
        }
        cancelTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }
    }

    // MARK: - #59 Sleep timer precedence over single and range loop

    @Test func `local speech lookahead covers short lines and shrinks when the device heats up`() {
        let kokoro = Player.Buffering.kokoro
        #expect(kokoro.wantsMore(count: 6, seconds: 6, thermal: .nominal))
        #expect(!kokoro.wantsMore(count: 12, seconds: 6, thermal: .nominal))
        #expect(!kokoro.wantsMore(count: 6, seconds: 20, thermal: .nominal))
        #expect(!kokoro.wantsMore(count: 6, seconds: 8, thermal: .serious))
        #expect(!kokoro.wantsMore(count: 6, seconds: 6, thermal: .critical))
        #expect(Player.Buffering.voiceCard.wantsMore(count: 1, seconds: 21, thermal: .serious))
        #expect(!Player.Buffering.standard.wantsMore(count: 3, seconds: 1, thermal: .nominal))
    }

    @Test func `Player sleep timer takes precedence over advance and step mode`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expired = now.addingTimeInterval(-1)
        let future = now.addingTimeInterval(60)
        let done = Player.Spot(section: 1, sentence: 5)
        let nextSameSection = Player.Spot(section: 1, sentence: 6)
        let nextChapter = Player.Spot(section: 2, sentence: 0)

        // Continuous playback + sleep timer boundaries
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .sentence, now: now) == .sleepAt(nextSameSection))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .until(expired, minutes: 10), now: now) == .sleepAt(nextSameSection))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .until(future, minutes: 10), now: now) == .advance)
        #expect(Player.nextActionAfterPlayed(done: done, next: nextChapter, sleep: .chapter, now: now) == .sleepAt(nextChapter))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .chapter, now: now) == .advance)
        #expect(Player.nextActionAfterPlayed(done: done, next: nil, sleep: .chapter, now: now) == .sleepAt(done))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .off, now: now) == .advance)

        // Step-by-sentence mode pauses in place on `done` unless sleep timer fired
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .off, stepMode: true, now: now) == .pauseAtDone(done))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .sentence, stepMode: true, now: now) == .sleepAt(done))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .until(expired, minutes: 10), stepMode: true, now: now) == .sleepAt(done))
        #expect(Player.nextActionAfterPlayed(done: done, next: nextSameSection, sleep: .until(future, minutes: 10), stepMode: true, now: now) == .pauseAtDone(done))
    }

    // MARK: - #60 Audio claim notification on voice preview

    @MainActor @Test func `voice preview posts yyAudioClaimed and stops when another player claims audio`() async throws {
        let previewClaims = Mutex(0)
        let observer = NotificationCenter.default.addObserver(forName: .yyAudioClaimed, object: nil, queue: nil) { note in
            if (note.object as AnyObject?) === Voices.previewAudioOwner {
                previewClaims.withLock { $0 += 1 }
            }
        }
        defer {
            Voices.stopPreview()
            NotificationCenter.default.removeObserver(observer)
        }

        let stub = StubPreviewVoice()
        Voices.preview(stub, text: "试听测试")
        #expect(previewClaims.withLock { $0 } == 1)
        #expect(PreviewState.shared.voiceID == stub.id)

        // Another player claiming audio must stop the active preview.
        let otherPlayer = NSObject()
        NotificationCenter.default.post(name: .yyAudioClaimed, object: otherPlayer)
        for _ in 0 ..< 50 where PreviewState.shared.voiceID != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(PreviewState.shared.voiceID == nil)

        // Direct SystemVoice.preview also posts .yyAudioClaimed when a system voice exists.
        if let sys = SystemVoice.best(for: "zh") ?? SystemVoice.all().first {
            let before = previewClaims.withLock { $0 }
            SystemVoice.preview(sys, text: "测试")
            #expect(previewClaims.withLock { $0 } == before + 1)
            Voices.stopPreview()
        }
    }

    // MARK: - #61 CloudVoice in-flight deduplication and cancellation safety

    @Test func `CloudVoice deduplicates concurrent fetches and isolates per-waiter cancellation`() async throws {
        let voiceA = CloudVoice(provider: .edge, voiceID: "zh-CN-XiaoxiaoNeural", name: "晓晓", language: "zh-CN")
        let voiceB = CloudVoice(provider: .edge, voiceID: "zh-CN-XiaoxiaoNeural", name: "晓晓", language: "zh-CN")
        let sampleWAV = CloudVoice.wav(pcm: Data(repeating: 0, count: 4_800), rate: 24_000)

        // 1. Concurrent render() + prefetch() across separate instances share one fetch & disk write.
        let text1 = "dedup-share-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: voiceA.cacheFile(text1, ext: "wav")) }

        let fetchCount1 = Mutex(0)
        let entered1 = TestAsyncGate()
        let release1 = TestAsyncGate()

        try await CloudVoice.$testFetchOverride.withValue({ _, _, _ in
            fetchCount1.withLock { $0 += 1 }
            entered1.open()
            await release1.wait()
            return (sampleWAV, "wav")
        }) {
            let renderTask = Task { try await voiceA.render(text1, language: "zh-CN") }
            await entered1.wait()
            let voiceID = await voiceA.id
            let prefetchTask = Task { await voiceB.prefetch([text1], language: "zh-CN") }
            while CloudVoice.inFlightWaiterCount(voiceID: voiceID, cacheKey: text1) < 2 {
                await Task.yield()
            }
            release1.open()

            let speech = try await renderTask.value
            await prefetchTask.value
            #expect(speech != nil)
            #expect(fetchCount1.withLock { $0 } == 1)
            #expect(FileManager.default.fileExists(atPath: voiceA.cacheFile(text1, ext: "wav").path))
        }

        // 2. Cancelling one waiter does NOT cancel the shared fetch for remaining waiters.
        let text2 = "dedup-cancel-one-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: voiceA.cacheFile(text2, ext: "wav")) }

        let fetchCount2 = Mutex(0)
        let entered2 = TestAsyncGate()
        let release2 = TestAsyncGate()

        try await CloudVoice.$testFetchOverride.withValue({ _, _, _ in
            fetchCount2.withLock { $0 += 1 }
            entered2.open()
            await release2.wait()
            try Task.checkCancellation()
            return (sampleWAV, "wav")
        }) {
            let waiter1 = Task { try await voiceA.render(text2, language: "zh-CN") }
            await entered2.wait()
            let voiceID = await voiceA.id
            let waiter2 = Task { try await voiceB.render(text2, language: "zh-CN") }
            while CloudVoice.inFlightWaiterCount(voiceID: voiceID, cacheKey: text2) < 2 {
                await Task.yield()
            }

            waiter1.cancel()
            await #expect(throws: CancellationError.self) {
                _ = try await waiter1.value
            }

            release2.open()
            let speech = try await waiter2.value
            #expect(speech != nil)
            #expect(fetchCount2.withLock { $0 } == 1)
        }

        // 3. Cancelling the last remaining waiter cancels the underlying fetch.
        let text3 = "dedup-cancel-all-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: voiceA.cacheFile(text3, ext: "wav")) }

        let entered3 = TestAsyncGate()
        let cancelled3 = TestAsyncGate()
        let sawCancel = Mutex(false)

        try await CloudVoice.$testFetchOverride.withValue({ _, _, _ in
            entered3.open()
            do {
                try await Task.sleep(for: .seconds(30))
                cancelled3.open()
                return (sampleWAV, "wav")
            } catch is CancellationError {
                sawCancel.withLock { $0 = true }
                cancelled3.open()
                throw CancellationError()
            }
        }) {
            let solo = Task { try await voiceA.render(text3, language: "zh-CN") }
            await entered3.wait()
            solo.cancel()
            await #expect(throws: CancellationError.self) {
                _ = try await solo.value
            }
            await cancelled3.wait()
            #expect(sawCancel.withLock { $0 } == true)
        }
    }

    @MainActor @Test func `Edge Chinese voices include Cantonese WanLung and HiuMaan for Chinese books`() {
        #expect(SpokenLanguage.matches("zh-HK", "zh"))
        #expect(SpokenLanguage.matches("zh-HK", "zh-Hans"))
        #expect(SpokenLanguage.matches("yue-HK", "zh"))
        #expect(SpokenLanguage.voiceLanguages(for: "zh") == ["zh-CN", "zh-TW", "zh-HK"])
        let zhEdge = CloudVoice.edgeVoices
            .map { CloudVoice(provider: .edge, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) }
            .filter { $0.speaks("zh") }
        #expect(zhEdge.count == 12)
        #expect(zhEdge.contains { $0.voiceID == "zh-HK-WanLungNeural" })
        #expect(zhEdge.contains { $0.voiceID == "zh-HK-HiuMaanNeural" })
    }

    @MainActor @Test func `TapTurnZone routes horizontal vertical and combined page turn regions`() {
        #expect(TapTurnZone.of(nil) == .horizontal)
        #expect(TapTurnZone.of("vertical") == .vertical)
        #expect(TapTurnZone.of("both") == .both)

        #expect(TapTurnZone.horizontal.action(x: 100, y: 1000, width: 1000, height: 2000) == .prev)
        #expect(TapTurnZone.horizontal.action(x: 900, y: 1000, width: 1000, height: 2000) == .next)
        #expect(TapTurnZone.horizontal.action(x: 500, y: 100, width: 1000, height: 2000) == .menu)

        #expect(TapTurnZone.vertical.action(x: 500, y: 200, width: 1000, height: 2000) == .prev)
        #expect(TapTurnZone.vertical.action(x: 500, y: 1800, width: 1000, height: 2000) == .next)
        #expect(TapTurnZone.vertical.action(x: 100, y: 1000, width: 1000, height: 2000) == .menu)

        #expect(TapTurnZone.both.action(x: 100, y: 1000, width: 1000, height: 2000) == .prev)
        #expect(TapTurnZone.both.action(x: 900, y: 1000, width: 1000, height: 2000) == .next)
        #expect(TapTurnZone.both.action(x: 500, y: 200, width: 1000, height: 2000) == .prev)
        #expect(TapTurnZone.both.action(x: 500, y: 1800, width: 1000, height: 2000) == .next)
        #expect(TapTurnZone.both.action(x: 500, y: 1000, width: 1000, height: 2000) == .menu)

        // Vertical writing mode mirrors horizontal left/right tap zones (RTL: left = next, right = prev)
        #expect(TapTurnZone.horizontal.action(x: 100, y: 1000, width: 1000, height: 2000, rtl: true) == .next)
        #expect(TapTurnZone.horizontal.action(x: 900, y: 1000, width: 1000, height: 2000, rtl: true) == .prev)
        #expect(TapTurnZone.horizontal.action(x: 500, y: 1000, width: 1000, height: 2000, rtl: true) == .menu)
        #expect(TapTurnZone.both.action(x: 100, y: 1000, width: 1000, height: 2000, rtl: true) == .next)
        #expect(TapTurnZone.both.action(x: 900, y: 1000, width: 1000, height: 2000, rtl: true) == .prev)
        #expect(TapTurnZone.both.action(x: 500, y: 200, width: 1000, height: 2000, rtl: true) == .prev)
        #expect(TapTurnZone.both.action(x: 500, y: 1800, width: 1000, height: 2000, rtl: true) == .next)

        // Left-handed swap reverses horizontal tap zones while keeping vertical zones intact
        #expect(TapTurnZone.horizontal.action(x: 100, y: 1000, width: 1000, height: 2000, swapHorizontal: true) == .next)
        #expect(TapTurnZone.horizontal.action(x: 900, y: 1000, width: 1000, height: 2000, swapHorizontal: true) == .prev)
        #expect(TapTurnZone.horizontal.action(x: 500, y: 1000, width: 1000, height: 2000, swapHorizontal: true) == .menu)
        #expect(TapTurnZone.both.action(x: 100, y: 1000, width: 1000, height: 2000, swapHorizontal: true) == .next)
        #expect(TapTurnZone.both.action(x: 900, y: 1000, width: 1000, height: 2000, swapHorizontal: true) == .prev)
        #expect(TapTurnZone.both.action(x: 500, y: 200, width: 1000, height: 2000, swapHorizontal: true) == .prev)
        #expect(TapTurnZone.both.action(x: 500, y: 1800, width: 1000, height: 2000, swapHorizontal: true) == .next)
        #expect(TapTurnZone.vertical.action(x: 500, y: 200, width: 1000, height: 2000, swapHorizontal: true) == .prev)
        #expect(TapTurnZone.vertical.action(x: 500, y: 1800, width: 1000, height: 2000, swapHorizontal: true) == .next)

        // Swapping in RTL vertical mode flips back to left = prev, right = next
        #expect(TapTurnZone.horizontal.action(x: 100, y: 1000, width: 1000, height: 2000, rtl: true, swapHorizontal: true) == .prev)
        #expect(TapTurnZone.horizontal.action(x: 900, y: 1000, width: 1000, height: 2000, rtl: true, swapHorizontal: true) == .next)

        // Desktop PDF edge clicks honor left/right swap
        #expect(PdfPaging.desktopTapAction(x: 100, width: 1000, swapHorizontal: false) == .prev)
        #expect(PdfPaging.desktopTapAction(x: 900, width: 1000, swapHorizontal: false) == .next)
        #expect(PdfPaging.desktopTapAction(x: 100, width: 1000, swapHorizontal: true) == .next)
        #expect(PdfPaging.desktopTapAction(x: 900, width: 1000, swapHorizontal: true) == .prev)
        #expect(PdfPaging.desktopTapAction(x: 500, width: 1000, swapHorizontal: true) == .menu)

        let suite = "yuyue.tapTurnZone.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PageTurnPrefs.tapHintShownKey)
        PageTurnPrefs.setTapZone(.horizontal, defaults: defaults)
        #expect(defaults.bool(forKey: PageTurnPrefs.tapHintShownKey) == true)
        PageTurnPrefs.setTapZone(.vertical, defaults: defaults)
        #expect(defaults.string(forKey: PageTurnPrefs.tapZoneKey) == TapTurnZone.vertical.rawValue)
        #expect(defaults.bool(forKey: PageTurnPrefs.tapHintShownKey) == false)

        defaults.set(true, forKey: PageTurnPrefs.tapHintShownKey)
        PageTurnPrefs.setTapSwap(false, defaults: defaults)
        #expect(defaults.bool(forKey: PageTurnPrefs.tapHintShownKey) == true)
        PageTurnPrefs.setTapSwap(true, defaults: defaults)
        #expect(defaults.bool(forKey: PageTurnPrefs.tapSwapKey) == true)
        #expect(defaults.bool(forKey: PageTurnPrefs.tapHintShownKey) == false)
    }

    @Test func `Fish Audio v1/tts endpoint normalization, model discovery, and cache isolation`() {
        #expect(CloudVoice.Provider.fish.defaultModel == "s3-pro")
        #expect(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/v1/tts"))
        #expect(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/v1/tts/"))
        #expect(CloudVoice.isFishTtsEndpoint("https://api.fish.audio"))
        #expect(CloudVoice.isFishTtsEndpoint("https://proxy.example.com/v1/tts"))
        #expect(!CloudVoice.isFishTtsEndpoint("https://api.fish.audio/compat/v1"))
        #expect(!CloudVoice.isFishTtsEndpoint("https://api.fish.audio/compat/v1/audio/speech"))
        #expect(!CloudVoice.isFishTtsEndpoint("http://127.0.0.1:8000/v1"))

        #expect(CloudVoice.fishOrigin(from: "https://api.fish.audio/v1/tts/") == "https://api.fish.audio")
        #expect(CloudVoice.fishOrigin(from: "https://proxy.example.com/v1/tts?foo=1") == "https://proxy.example.com")
        #expect(CloudVoice.normalizedBaseV1("https://api.fish.audio/v1/tts") == "https://api.fish.audio/v1/tts")
        #expect(CloudVoice.speechEndpoint(from: "https://api.fish.audio/v1/tts")?.absoluteString == "https://api.fish.audio/v1/tts")
        #expect(CloudVoice.speechEndpoint(from: "https://api.fish.audio/compat/v1")?.absoluteString == "https://api.fish.audio/compat/v1/audio/speech")

        #expect(CloudVoice.normalizeFishTtsModel("") == "s3-pro")
        #expect(CloudVoice.normalizeFishTtsModel("fish-audio/s3-pro") == "s3-pro")
        #expect(CloudVoice.normalizeFishTtsModel("fish-audio/s3-pro:free") == "s3-pro-free")
        #expect(CloudVoice.normalizeFishTtsModel("drama-3") == "drama-3")

        let catalogJSON = Data("""
        {"data":[
          {"id":"s1"},
          {"id":"fish-audio/s3-pro"},
          {"id":"fish-audio/s3-pro:free"},
          {"id":"fish-audio/s4-pro"},
          {"id":"transcribe-2-pro"},
          {"id":"voice-design-1"},
          {"id":"live3"}
        ]}
        """.utf8)
        let parsedModels = CloudVoice.parseFishCatalogModels(from: catalogJSON)
        #expect(parsedModels == ["s1", "s3-pro", "s3-pro-free", "s4-pro"])
        let merged = CloudVoice.mergedFishModels(discovered: parsedModels)
        #expect(merged.first == "s4-pro")
        #expect(merged.contains("s3-pro"))
        #expect(merged.contains("drama-3"))
        #expect(merged.filter { $0 == "s3-pro" }.count == 1)

        let voicesJSON = Data("""
        {"items":[
          {"_id":"v1","title":"温柔女声","type":"tts","state":"trained","tags":["female","zh"]},
          {"_id":"v2","title":"Singing","type":"svc","state":"trained"},
          {"_id":"v3","title":"Broken","type":"tts","state":"failed"}
        ]}
        """.utf8)
        let owned = CloudVoice.parseFishVoiceItems(from: voicesJSON, owned: true)
        #expect(owned.count == 1)
        #expect(owned[0][0] == "v1")
        #expect(owned[0][1] == "温柔女声 · 我的音色")
        #expect(owned[0][3] == "")

        let oldModel = UserDefaults.standard.string(forKey: CloudVoice.Provider.fish.modelName)
        defer {
            if let oldModel { UserDefaults.standard.set(oldModel, forKey: CloudVoice.Provider.fish.modelName) }
            else { UserDefaults.standard.removeObject(forKey: CloudVoice.Provider.fish.modelName) }
        }
        let voice = CloudVoice(provider: .fish, voiceID: "default", name: "Fish Audio", language: nil)
        UserDefaults.standard.set("s3-pro", forKey: CloudVoice.Provider.fish.modelName)
        let fileS3 = voice.cacheFile("测试文本", ext: "mp3")
        UserDefaults.standard.set("drama-3", forKey: CloudVoice.Provider.fish.modelName)
        let fileDrama = voice.cacheFile("测试文本", ext: "mp3")
        #expect(fileS3 != fileDrama)
    }

    @Test func `Fish Audio reference_id extraction, catalog pagination, and custom voice persistence`() {
        #expect(CloudVoice.extractFishReferenceID("7f92f8afb8ec43bf81429cc1c9199cb1") == "7f92f8afb8ec43bf81429cc1c9199cb1")
        #expect(CloudVoice.extractFishReferenceID("  \"my_speaker-01\"  ") == "my_speaker-01")
        #expect(CloudVoice.extractFishReferenceID("reference_id=7f92f8afb8ec43bf81429cc1c9199cb1") == "7f92f8afb8ec43bf81429cc1c9199cb1")
        #expect(CloudVoice.extractFishReferenceID("https://fish.audio/m/7f92f8afb8ec43bf81429cc1c9199cb1/") == "7f92f8afb8ec43bf81429cc1c9199cb1")
        #expect(CloudVoice.extractFishReferenceID("https://fish.audio/zh-CN/m/abc123def456?from=discovery") == "abc123def456")
        #expect(CloudVoice.extractFishReferenceID("https://fish.audio/app/model/model_42") == "model_42")
        #expect(CloudVoice.extractFishReferenceID("https://api.fish.audio/model/m999") == "m999")
        #expect(CloudVoice.extractFishReferenceID("https://example.com/tts?reference_id=custom_ref_9") == "custom_ref_9")
        #expect(CloudVoice.extractFishReferenceID("   ") == "")
        #expect(CloudVoice.extractFishReferenceID("has space id") == "")
        #expect(CloudVoice.extractFishReferenceID("https://fish.audio/discovery") == "")

        // Explicit has_more + total
        let page1JSON = Data("""
        {"total":120,"has_more":true,"items":[
          {"_id":"a1","title":"旁白男声","type":"tts","state":"trained"},
          {"_id":"a2","title":"NonTts","type":"svc","state":"trained"}
        ]}
        """.utf8)
        let page1 = CloudVoice.parseFishVoicePage(from: page1JSON, owned: false, pageNumber: 1, pageSize: 50)
        #expect(page1.total == 120)
        #expect(page1.hasMore)
        #expect(page1.items.count == 1)
        #expect(page1.items[0][0] == "a1")

        // Fallback hasMore via total when has_more omitted
        let page3JSON = Data("""
        {"total":120,"items":[{"_id":"a3","title":"清朗女声","type":"tts","state":"trained"}]}
        """.utf8)
        let page3 = CloudVoice.parseFishVoicePage(from: page3JSON, owned: false, pageNumber: 3, pageSize: 50)
        #expect(!page3.hasMore)
        #expect(page3.total == 120)

        // Single voice detail parsing
        let detailJSON = Data("""
        {"_id":"ref_01","title":"温润书声","type":"tts","state":"trained"}
        """.utf8)
        let detail = CloudVoice.parseFishSingleVoiceItem(from: detailJSON, fallbackID: "fallback")
        #expect(detail?.id == "ref_01")
        #expect(detail?.title == "温润书声")
        #expect(detail?.rejectedNonTTS == false)

        let nonTtsJSON = Data("""
        {"_id":"svc_01","title":"Sing","type":"svc","state":"trained"}
        """.utf8)
        #expect(CloudVoice.parseFishSingleVoiceItem(from: nonTtsJSON, fallbackID: "svc_01")?.rejectedNonTTS == true)

        // Merge ordering & deduplication: default -> custom -> catalog
        let mergedRows = CloudVoice.mergeFishVoiceRows(
            custom: [["v2", "我的自定义 V2", "", "", ""], ["c1", "自定义 C1", "", "", ""]],
            catalog: [["default", "Dup", "", "", ""], ["v1", "社区 V1", "", "", ""], ["v2", "社区 V2", "", "", ""]],
            includeDefault: true
        )
        #expect(mergedRows.map(\.[0]) == ["default", "v2", "c1", "v1"])
        #expect(mergedRows[1][1] == "我的自定义 V2")

        // Persistence survives catalog refresh
        let p = CloudVoice.Provider.fish
        let oldCustom = UserDefaults.standard.array(forKey: p.customVoicesName)
        defer {
            if let oldCustom { UserDefaults.standard.set(oldCustom, forKey: p.customVoicesName) }
            else { UserDefaults.standard.removeObject(forKey: p.customVoicesName) }
        }
        UserDefaults.standard.removeObject(forKey: p.customVoicesName)
        CloudVoice.saveCustomFishVoice(for: p, id: "ref_alpha", name: "Alpha 声音")
        CloudVoice.saveCustomFishVoice(for: p, id: "ref_beta", name: "Beta 声音")
        #expect(CloudVoice.customFishVoices(for: p).map(\.id) == ["ref_beta", "ref_alpha"])
        CloudVoice.removeCustomFishVoice(for: p, id: "ref_beta")
        #expect(CloudVoice.customFishVoices(for: p).map(\.id) == ["ref_alpha"])
    }

    // MARK: - #66 ModelDownload corrupt .part retry from byte 0 on last healthy fallback

    @Test func `ModelDownload retries healthy fallback source from byte 0 after corrupt part digest mismatch`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-download-retry-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Build deterministic valid payload and compute its real BLAKE3 digest.
        let payload = Data((0 ..< 1024).map { UInt8($0 & 0xFF) })
        let refFile = root.appending(path: "reference.bin")
        try payload.write(to: refFile)
        let expectedDigest = try fileDigest(path: refFile.path(percentEncoded: false))

        // Pre-seed .part with a 128-byte corrupt prefix (simulating corruption from an earlier failed mirror).
        let partFile = root.appending(path: "model.bin.part")
        try Data(repeating: 0xEE, count: 128).write(to: partFile)

        let url = URL(string: "https://yuyue-test-66.local/model.bin")!
        CorruptPartFallbackURLProtocol.mock.withLock { st in
            st.payload = payload
            st.observedRanges = []
        }

        try await ModelDownload.downloadWithResume(
            urls: [url],
            to: partFile,
            expectedBytes: Int64(payload.count),
            expectedBlake3: expectedDigest,
            sessionConfig: {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.protocolClasses = [CorruptPartFallbackURLProtocol.self]
                return cfg
            }
        ) { _, _ in }

        let downloaded = try Data(contentsOf: partFile)
        #expect(downloaded == payload)
        let ranges = CorruptPartFallbackURLProtocol.mock.withLock { $0.observedRanges }
        #expect(ranges == ["bytes=128-", nil])
    }

    // MARK: - #72 DailyQuote.current must stay read-only during SwiftUI body evaluation

    @Test @MainActor func `DailyQuote current does not mutate Observable state or trigger self-invalidation`() {
        let ud = UserDefaults.standard
        let keys = ["voice.daily.zh.date", "voice.daily.zh.text", "voice.daily.zh.source", "voice.daily.zh.online",
                    "voice.daily.en.date", "voice.daily.en.text", "voice.daily.en.source", "voice.daily.en.online"]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, ud.object(forKey: $0)) })
        defer {
            for (k, v) in saved {
                if let v { ud.set(v, forKey: k) } else { ud.removeObject(forKey: k) }
            }
        }
        for k in keys { ud.removeObject(forKey: k) }

        let quote = DailyQuote()
        let invalidated = Mutex(false)
        withObservationTracking {
            let zh = quote.current("zh")
            let en = quote.current("en")
            #expect(!zh.text.isEmpty)
            #expect(!en.text.isEmpty)
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        // Calling current() again from subsequent body passes must not trigger observation invalidation.
        _ = quote.current("zh")
        _ = quote.current("en")
        #expect(!invalidated.withLock { $0 })
    }

    @Test func `Above selection card stays inside viewport for tall cross-column and scrolled selections`() {
        let viewport = CGSize(width: 900, height: 680)
        let card = CGSize(width: 332, height: 120)

        // Normal mid-page selection: placed above with bottom pointer.
        let mid = Above.place(rect: CGRect(x: 100, y: 260, width: 280, height: 48), card: card, in: viewport)
        #expect(mid.pointer == .bottom)
        #expect(mid.origin.y == 126)
        #expect(mid.origin.y + card.height <= viewport.height - 12)

        // Short selection at the top of a column: flips below with top pointer.
        let top = Above.place(rect: CGRect(x: 440, y: 40, width: 280, height: 56), card: card, in: viewport)
        #expect(top.pointer == .top)
        #expect(top.origin.y == 110)
        #expect(top.origin.y + card.height <= viewport.height - 12)

        // Cross-column / full-column selection (starts at top of right column, ends at bottom margin):
        // neither above nor below fits, so the card must clamp inside the window instead of clipping below.
        let tall = Above.place(rect: CGRect(x: 110, y: 40, width: 610, height: 544), card: card, in: viewport)
        #expect(tall.pointer == .none)
        #expect(tall.origin.x >= 12)
        #expect(tall.origin.x + card.width <= viewport.width - 12)
        #expect(tall.origin.y >= 12)
        #expect(tall.origin.y + card.height <= viewport.height - 12)
        #expect(tall.origin.y == viewport.height - card.height - 12)

        // When the bottom listening capsule occupies bottom insets, the card stays clear of it too.
        let insets = EdgeInsets(top: 0, leading: 0, bottom: 68, trailing: 0)
        let withNote = CGSize(width: 332, height: 175)
        let listening = Above.place(rect: CGRect(x: 110, y: 40, width: 610, height: 544), card: withNote, in: viewport, insets: insets)
        #expect(listening.origin.y >= 12)
        #expect(listening.origin.y + withNote.height <= viewport.height - insets.bottom - 12)

        // Scrolled-mode extreme rects: spanning past both edges, completely above, completely below.
        for rect in [
            CGRect(x: 100, y: -400, width: 500, height: 1600),
            CGRect(x: 100, y: -300, width: 500, height: 100),
            CGRect(x: 100, y: 900, width: 500, height: 100),
        ] {
            let p = Above.place(rect: rect, card: card, in: viewport)
            #expect(p.origin.x >= 12)
            #expect(p.origin.x + card.width <= viewport.width - 12)
            #expect(p.origin.y >= 12)
            #expect(p.origin.y + card.height <= viewport.height - 12)
        }

        // iOS safe area insets keep the card clear of the notch and home indicator.
        let phone = CGSize(width: 393, height: 852)
        let phoneCard = CGSize(width: 340, height: 120)
        let phoneSafe = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let phoneFull = Above.place(rect: CGRect(x: 24, y: 87, width: 345, height: 691), card: phoneCard, in: phone, insets: phoneSafe)
        #expect(phoneFull.origin.y >= phoneSafe.top + 12)
        #expect(phoneFull.origin.y + phoneCard.height <= phone.height - phoneSafe.bottom - 12)

        // Tight viewport narrower/shorter than card + margins stays centered within bounds.
        let tiny = CGSize(width: 340, height: 130)
        let tight = Above.place(rect: CGRect(x: 10, y: 10, width: 300, height: 110), card: card, in: tiny)
        #expect(tight.origin.x >= 0)
        #expect(tight.origin.x + card.width <= tiny.width)
        #expect(tight.origin.y >= 0)
        #expect(tight.origin.y + card.height <= tiny.height)
    }

    #if os(macOS)
    @Test func macOSBottomCapsuleAutoHideAndPinLock() {
        // Default: hidden while mouse is away
        #expect(MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: false, hasAlert: false, stepGuideOpen: false
        ))
        // Summoned when hovering the bottom edge
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: true, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: false, hasAlert: false, stepGuideOpen: false
        ))
        // Locked/pinned stays visible even when mouse leaves
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: true, peeking: false, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: false, hasAlert: false, stepGuideOpen: false
        ))
        // Open Listen popover, listen-only mode, morph strip, alert, or step guide keeps capsule open
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: true,
            listenOnly: false, capsuleModeActive: false, hasAlert: false, stepGuideOpen: false
        ))
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: false,
            listenOnly: true, capsuleModeActive: false, hasAlert: false, stepGuideOpen: false
        ))
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: true, hasAlert: false, stepGuideOpen: false
        ))
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: false, hasAlert: true, stepGuideOpen: false
        ))
        #expect(!MacReaderCapsulePrefs.shouldHide(
            pinned: false, peeking: false, listenPopoverOpen: false,
            listenOnly: false, capsuleModeActive: false, hasAlert: false, stepGuideOpen: true
        ))
    }

    @Test func macOSPdfBottomCapsuleAutoHidePinAndCompleteHide() {
        // Default: auto-hidden while pointer is away from the bottom edge
        #expect(MacPdfCapsulePrefs.shouldHide(
            hidden: false, pinned: false, peeking: false, listenPopoverOpen: false
        ))
        // Revealed when hovering the bottom edge or peeking briefly on playback start
        #expect(!MacPdfCapsulePrefs.shouldHide(
            hidden: false, pinned: false, peeking: true, listenPopoverOpen: false
        ))
        // Stays visible while pinned or while the ListenCard popover is open
        #expect(!MacPdfCapsulePrefs.shouldHide(
            hidden: false, pinned: true, peeking: false, listenPopoverOpen: false
        ))
        #expect(!MacPdfCapsulePrefs.shouldHide(
            hidden: false, pinned: false, peeking: false, listenPopoverOpen: true
        ))
        // Explicit "hide bottom listening bar" overrides pin, hover peek, and popover state
        #expect(MacPdfCapsulePrefs.shouldHide(
            hidden: true, pinned: true, peeking: true, listenPopoverOpen: true
        ))
    }

    @Test func macOSTrafficLightsCenteredLayoutAndWindowAlignment() async throws {
        // Vertical centering adapts to whatever unified titlebar height AppKit assigns (52pt or 58pt).
        #expect(TrafficLightsLayout.targetMidY(requestedY: nil, barHeight: 52, isFlipped: false) == 26)
        #expect(TrafficLightsLayout.targetMidY(requestedY: nil, barHeight: 58, isFlipped: false) == 29)
        #expect(TrafficLightsLayout.targetMidY(requestedY: 20, barHeight: 52, isFlipped: false) == 32)
        #expect(TrafficLightsLayout.targetMidY(requestedY: 20, barHeight: 52, isFlipped: true) == 20)

        let sizes = Array(repeating: CGSize(width: 14, height: 14), count: 3)
        let origins = TrafficLightsLayout.origins(closeMidX: 24, midY: 26, step: 23, sizes: sizes)
        #expect(origins == [NSPoint(x: 17, y: 19), NSPoint(x: 40, y: 19), NSPoint(x: 63, y: 19)])

        // Real NSWindow regression check (#224): attaching a unified toolbar triggers sequential
        // AppKit frameDidChange notifications on close/miniaturize/zoom; all three buttons must
        // settle on the exact same vertical center with equal horizontal spacing.
        try await MainActor.run {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.toolbarStyle = .unified
            let host = NSHostingView(rootView: Color.clear.frame(width: 900, height: 600).trafficLights(x: 24))
            window.contentView = host
            window.layoutIfNeeded()

            let toolbar = NSToolbar(identifier: "yy.test.trafficLights")
            toolbar.showsBaselineSeparator = false
            window.toolbar = toolbar
            window.layoutIfNeeded()

            RunLoop.main.run(until: Date().addingTimeInterval(0.08))

            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            #expect(buttons.count == 3)
            let bar = try #require(buttons[0].superview)
            let expectedMidY = bar.bounds.height / 2
            for b in buttons {
                #expect(abs(b.frame.midY - expectedMidY) <= 1.0)
            }
            #expect(buttons[0].frame.minY == buttons[1].frame.minY)
            #expect(buttons[1].frame.minY == buttons[2].frame.minY)
            let d01 = buttons[1].frame.minX - buttons[0].frame.minX
            let d12 = buttons[2].frame.minX - buttons[1].frame.minX
            #expect(abs(d01 - d12) <= 1.0)
            window.close()
        }
    }

    @Test func `Beneath lookup card stays inside viewport and respects bottom insets`() {
        let viewport = CGSize(width: 900, height: 680)
        let card = CGSize(width: 330, height: 180)
        let insets = EdgeInsets(top: 0, leading: 0, bottom: 68, trailing: 0)

        let bottom = Beneath.place(rect: CGRect(x: 440, y: 520, width: 80, height: 24), card: card, in: viewport, insets: insets)
        #expect(bottom.origin.y >= 12)
        #expect(bottom.origin.y + card.height <= viewport.height - insets.bottom - 12)

        let tall = Beneath.place(rect: CGRect(x: 100, y: 40, width: 600, height: 544), card: card, in: viewport, insets: insets)
        #expect(tall.origin.y >= 12)
        #expect(tall.origin.y + card.height <= viewport.height - insets.bottom - 12)
    }

    @Test
    @MainActor
    func macAboutSpreadMetricsFitNarrowDefaultAndWideWindows() {
        let narrow = AboutSpreadMetrics(viewportWidth: 676) // 860pt window − 184pt sidebar
        #expect(narrow.leftWidth + narrow.gutter + narrow.rightWidth + narrow.horizontalMargin * 2 <= 676)
        #expect(narrow.leftWidth >= 204)
        #expect(narrow.rightWidth >= 388)

        let standard = AboutSpreadMetrics(viewportWidth: 836) // 1020pt default window
        #expect(standard.leftWidth + standard.gutter + standard.rightWidth + standard.horizontalMargin * 2 <= 836)
        #expect(standard.rightWidth > narrow.rightWidth)

        let wide = AboutSpreadMetrics(viewportWidth: 1196) // 1380pt wide window
        let ultrawide = AboutSpreadMetrics(viewportWidth: 1600)
        #expect(wide.rightWidth == 600)
        #expect(wide.leftWidth == 218)
        #expect(wide.gutter == 48)
        #expect(ultrawide.rightWidth == wide.rightWidth)
        #expect(ultrawide.leftWidth == wide.leftWidth)

        let tight = AboutSpreadMetrics(viewportWidth: 560)
        #expect(tight.leftWidth + tight.gutter + tight.rightWidth + tight.horizontalMargin * 2 <= 560.5)
    }
    #endif

    @Test func `page turn sound styles synthesize clean 44.1kHz WAVs with distinct variants`() {
        #expect(PageTurnSoundStyle.allCases.count == 6)
        #expect(PageTurnSoundStyle.of("unknown") == .softPaper)
        #expect(PageTurnSoundStyle.of("inkDrop") == .inkDrop)

        for style in PageTurnSoundStyle.allCases {
            var variants: [Data] = []
            for v in 0 ..< PageTurnSound.variantCount {
                let wav = PageTurnSound.synthesizeWav(style: style, variant: v)
                #expect(wav.count > 44 + 4_000)
                #expect(String(decoding: wav[0 ..< 4], as: UTF8.self) == "RIFF")
                #expect(String(decoding: wav[8 ..< 12], as: UTF8.self) == "WAVE")
                #expect(String(decoding: wav[36 ..< 40], as: UTF8.self) == "data")
                let sr = wav.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self).littleEndian }
                #expect(Int(sr) == PageTurnSound.sampleRate)

                let sampleCount = (wav.count - 44) / 2
                var sum = 0.0
                var peak = 0
                wav.withUnsafeBytes { raw in
                    let base = raw.baseAddress!.advanced(by: 44)
                    for i in 0 ..< sampleCount {
                        let s = Int(base.loadUnaligned(fromByteOffset: i * 2, as: Int16.self).littleEndian)
                        sum += Double(s)
                        peak = max(peak, abs(s))
                    }
                    // Edges fade cleanly to near silence (no audible click).
                    let first = abs(Int(base.loadUnaligned(fromByteOffset: 0, as: Int16.self).littleEndian))
                    let last = abs(Int(base.loadUnaligned(fromByteOffset: (sampleCount - 1) * 2, as: Int16.self).littleEndian))
                    #expect(first < 64)
                    #expect(last < 64)
                }
                let mean = abs(sum / Double(sampleCount)) / Double(Int16.max)
                #expect(mean < 0.01)
                #expect(peak > 10_000 && peak < 25_000)
                variants.append(wav)
            }
            #expect(variants[0] != variants[1])
            #expect(variants[1] != variants[2])
        }
    }

    @Test func `custom page turn sound processor trims silence, caps duration, and rejects silent clips`() throws {
        let sr = PageTurnSound.sampleRate

        // 1. 300 ms leading silence + 120 ms 700 Hz burst + 400 ms trailing silence → trimmed & normalized.
        let lead = Int(Double(sr) * 0.30)
        let burst = Int(Double(sr) * 0.12)
        let trail = Int(Double(sr) * 0.40)
        var padded = [Float](repeating: 0, count: lead + burst + trail)
        for i in 0 ..< burst {
            let env = sin(Double.pi * Double(i) / Double(burst))
            padded[lead + i] = Float(0.18 * env * sin(2.0 * Double.pi * 700.0 * Double(i) / Double(sr)))
        }
        let trimmed = try CustomPageTurnSounds.trimAndNormalize(samples: padded, sampleRate: sr)
        #expect(trimmed.durationMs >= 100 && trimmed.durationMs <= 185)
        #expect(trimmed.waveform.count == CustomPageTurnSounds.waveformBarCount)
        #expect(trimmed.trimStart >= 0.0 && trimmed.trimEnd <= 1.0 && trimmed.trimEnd > trimmed.trimStart)
        #expect(String(decoding: trimmed.wavData[0 ..< 4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: trimmed.wavData[8 ..< 12], as: UTF8.self) == "WAVE")
        let trimmedCount = (trimmed.wavData.count - 44) / 2
        trimmed.wavData.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: 44)
            var peak = 0
            for i in 0 ..< trimmedCount {
                peak = max(peak, abs(Int(base.loadUnaligned(fromByteOffset: i * 2, as: Int16.self).littleEndian)))
            }
            let first = abs(Int(base.loadUnaligned(fromByteOffset: 0, as: Int16.self).littleEndian))
            let last = abs(Int(base.loadUnaligned(fromByteOffset: (trimmedCount - 1) * 2, as: Int16.self).littleEndian))
            #expect(first < 64)
            #expect(last < 64)
            #expect(peak >= 17_000 && peak <= 22_000)
        }

        // 1b. Interactive micro-trim re-slices cleanly inside the context window.
        let midEnd = (trimmed.trimStart + trimmed.trimEnd) * 0.5
        let sub = CustomPageTurnSounds.renderTrimmed(from: trimmed, startFraction: trimmed.trimStart, endFraction: midEnd)
        #expect(sub != nil)
        if let sub {
            #expect(sub.durationMs < trimmed.durationMs)
            #expect(sub.durationMs >= 25)
            #expect(sub.autoTrimStart == trimmed.autoTrimStart)
        }

        // 2. 2.0 s continuous tone → capped to <= 0.65 s with smooth fade-out.
        let longCount = sr * 2
        var longTone = [Float](repeating: 0, count: longCount)
        for i in 0 ..< longCount {
            longTone[i] = Float(0.30 * sin(2.0 * Double.pi * 520.0 * Double(i) / Double(sr)))
        }
        let capped = try CustomPageTurnSounds.trimAndNormalize(samples: longTone, sampleRate: sr)
        #expect(capped.durationMs >= 640 && capped.durationMs <= 660)
        let cappedCount = (capped.wavData.count - 44) / 2
        capped.wavData.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: 44)
            let last = abs(Int(base.loadUnaligned(fromByteOffset: (cappedCount - 1) * 2, as: Int16.self).littleEndian))
            #expect(last < 64)
        }

        // 3. Silent / near-silent buffer → rejected with .silentOrEmpty.
        let silent = [Float](repeating: 0.0005, count: sr / 4)
        #expect(throws: CustomSoundError.silentOrEmpty) {
            _ = try CustomPageTurnSounds.trimAndNormalize(samples: silent, sampleRate: sr)
        }
    }

    @Test func `page turn curl enum and Bezier geometry preserve spine, reflection, and continuity invariants`() {
        #expect(PageTurn.allCases == [.slide, .cover, .curl, .none])
        #expect(PageTurn.of("curl") == .curl)
        #expect(PageTurn.of("unknown") == .slide)

        let w: CGFloat = 400
        let h: CGFloat = 800

        // Corner classification across vertical thirds.
        #expect(PageCurlMath.corner(forStartY: 120, height: h) == .topRight)
        #expect(PageCurlMath.corner(forStartY: 400, height: h) == .horizontal)
        #expect(PageCurlMath.corner(forStartY: 680, height: h) == .bottomRight)

        // Flat (progress == 0) and complete (progress == 1) endpoints.
        let flat = PageCurlMath.solve(width: w, height: h, touchX: w, touchY: h, corner: .bottomRight)
        #expect(flat.isFlat)
        #expect(!flat.isComplete)

        let complete = PageCurlMath.solve(
            width: w,
            height: h,
            touchX: w - w * PageCurlMath.fullTravelFactor,
            touchY: h,
            corner: .bottomRight
        )
        #expect(complete.isComplete)
        #expect(!complete.isFlat)

        // Diagonal curl invariants: spine-bound `c.x >= 0`, rigid reflection `f -> a`, fold fixed, det == -1.
        let diag = PageCurlMath.solve(width: w, height: h, touchX: 200, touchY: 620, corner: .bottomRight)
        #expect(!diag.isFlat && !diag.isComplete && !diag.isHorizontal)
        #expect(diag.c.x >= -0.01)
        let det = diag.reflection.a * diag.reflection.d - diag.reflection.b * diag.reflection.c
        #expect(abs(det + 1) < 1e-4)
        let reflectedF = diag.f.applying(diag.reflection)
        #expect(hypot(reflectedF.x - diag.a.x, reflectedF.y - diag.a.y) < 1e-2)
        let reflectedE = diag.e.applying(diag.reflection)
        #expect(hypot(reflectedE.x - diag.e.x, reflectedE.y - diag.e.y) < 1e-2)
        #expect(diag.flapDepth > 10)
        #expect(diag.castShadowWidth > 4)

        // Extreme upward pull stays bound to the left spine (`c.x >= 0`).
        let extreme = PageCurlMath.solve(width: w, height: h, touchX: 40, touchY: 120, corner: .bottomRight)
        #expect(extreme.c.x >= -0.01)

        // Top-right corner is exact vertical mirror of bottom-right corner.
        let topDiag = PageCurlMath.solve(width: w, height: h, touchX: 200, touchY: h - 620, corner: .topRight)
        #expect(abs(topDiag.a.x - diag.a.x) < 1e-3)
        #expect(abs((h - topDiag.a.y) - diag.a.y) < 1e-3)
        #expect(abs((h - topDiag.d.y) - diag.d.y) < 1e-3)

        // Horizontal roll tracks finger 1:1 (`delta = 200` -> `foldX = W - 200`).
        let horizPt = PageCurlMath.dragTouchPoint(
            startX: 350, currentX: 150, currentY: 400,
            width: w, height: h, forward: true, corner: .horizontal
        )
        let horiz = PageCurlMath.solve(width: w, height: h, touchX: horizPt.x, touchY: horizPt.y, corner: .horizontal)
        #expect(horiz.isHorizontal)
        #expect(abs(horiz.foldX - 200) < 0.5)

        // Tap arc sweeps cleanly from flat to complete with monotonic progress.
        let tapStart = PageCurlMath.tapTouchPoint(progress: 0, width: w, height: h)
        let tapMid = PageCurlMath.tapTouchPoint(progress: 0.4, width: w, height: h)
        let tapEnd = PageCurlMath.tapTouchPoint(progress: 1, width: w, height: h)
        #expect(PageCurlMath.solve(width: w, height: h, touchX: tapStart.x, touchY: tapStart.y, corner: .bottomRight).isFlat)
        #expect(!PageCurlMath.solve(width: w, height: h, touchX: tapMid.x, touchY: tapMid.y, corner: .bottomRight).isHorizontal)
        #expect(PageCurlMath.solve(width: w, height: h, touchX: tapEnd.x, touchY: tapEnd.y, corner: .bottomRight).isComplete)

        // Two-page book spread turns only the right leaf around center spine `W / 2` with unmirrored back page (det == +1).
        let sw: CGFloat = 1200
        let sh: CGFloat = 800
        let spineX = sw * 0.5
        let spreadEnd = PageCurlMath.tapTouchPoint(progress: 1, width: sw, height: sh, twoPage: true)
        let spreadDone = PageCurlMath.solve(width: sw, height: sh, touchX: spreadEnd.x, touchY: spreadEnd.y, corner: .bottomRight, twoPage: true)
        #expect(spreadDone.isComplete)
        #expect(abs(spreadDone.foldX - spineX) < 0.01)
        #expect(abs(spreadDone.backLeftX) < 0.01)

        for p: CGFloat in [0.08, 0.25, 0.50, 0.72, 0.90, 0.98] {
            let pt = PageCurlMath.tapTouchPoint(progress: p, width: sw, height: sh, twoPage: true)
            let st = PageCurlMath.solve(width: sw, height: sh, touchX: pt.x, touchY: pt.y, corner: .bottomRight, twoPage: true)
            #expect(st.twoPage)
            #expect(st.foldX >= spineX - 0.01)
            #expect(st.e.x >= spineX - 0.01)
            if !st.isHorizontal { #expect(st.c.x >= spineX - 0.01) }
            let bDet = st.backTransform.a * st.backTransform.d - st.backTransform.b * st.backTransform.c
            #expect(abs(bDet - 1) < 1e-4)
            let mappedCorner = CGPoint(x: 0, y: sh).applying(st.backTransform)
            #expect(hypot(mappedCorner.x - st.a.x, mappedCorner.y - st.a.y) < 0.05)
        }
    }

    @MainActor @Test func `shelf filter round-trips storage key and falls back when collection is missing`() {
        let cases: [(ShelfFilter, String)] = [
            (.all, "books"),
            (.books, "progress"),
            (.podcasts, "podcasts"),
            (.audio, "audio"),
            (.notes, "notes"),
            (.words, "words"),
            (.collections, "collections"),
            (.collection("col-42"), "collection:col-42"),
        ]
        for (filter, key) in cases {
            #expect(filter.storageKey == key)
            #expect(ShelfFilter.parse(key) == filter)
        }
        #expect(ShelfFilter.parse(nil) == .all)
        #expect(ShelfFilter.parse("") == .all)
        #expect(ShelfFilter.parse("collection:") == .all)
        #expect(ShelfFilter.parse("unknown") == .all)

        #expect(ShelfFilter.resolveValid(.collection("col-42"), collectionIDs: ["col-42"]) == .collection("col-42"))
        #expect(ShelfFilter.resolveValid(.collection("gone"), collectionIDs: ["col-42"]) == .all)
        #expect(ShelfFilter.resolveValid(.podcasts, collectionIDs: []) == .podcasts)
    }

    #if os(iOS)
    @MainActor @Test func `phone shelf place round-trips storage key and validates against folded places and collections`() {
        let cases: [(ShelfPlace, String)] = [
            (.books, "books"),
            (.progress, "progress"),
            (.podcasts, "podcasts"),
            (.audio, "audio"),
            (.notes, "notes"),
            (.collection("c1"), "collection:c1"),
        ]
        for (place, key) in cases {
            #expect(place.storageKey == key)
            #expect(ShelfPlace.parse(key) == place)
        }
        #expect(ShelfPlace.parse(nil) == .books)
        #expect(ShelfPlace.parse("collection:") == .books)

        let folded: [ShelfPlace] = [.books, .progress, .audio]
        #expect(ShelfPlace.resolveValid(.podcasts, foldedPlaces: folded, collectionIDs: ["c1"]) == .books)
        #expect(ShelfPlace.resolveValid(.audio, foldedPlaces: folded, collectionIDs: ["c1"]) == .audio)
        #expect(ShelfPlace.resolveValid(.collection("c1"), foldedPlaces: folded, collectionIDs: ["c1"]) == .collection("c1"))
        #expect(ShelfPlace.resolveValid(.collection("gone"), foldedPlaces: folded, collectionIDs: ["c1"]) == .books)
    }
    #endif

    #if os(macOS)
    @MainActor @Test func macReadingCardBodyClickOpensBookWhileListenAndMoreStayIndependent() {
        let book = BookSummary(
            id: "three-body",
            title: "《三体》《三体前传：球状闪电》",
            authors: ["刘慈欣"],
            language: "zh",
            format: .epub,
            coverPath: nil,
            addedAt: 1,
            openedAt: 2,
            finishedAt: nil,
            progress: 0.01,
            status: .reading,
            collections: [],
            readMinutes: 3720,
            listenMinutes: 0,
            available: true,
            page: 0,
            record: false,
            rating: nil,
            comment: nil,
            tags: [],
            startedAt: nil
        )

        var openedIntents: [Library.OpenIntent?] = []
        var menuClicks: [CGPoint] = []
        var rightClicks: [CGPoint] = []

        let cardHeight: CGFloat = 88
        let cardWidth: CGFloat = 316
        let windowSize = NSSize(width: 400, height: 200)

        let root = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ReadingCard(
                    book: book,
                    listening: false,
                    tinted: false,
                    menuAt: { menuClicks.append($0) },
                    open: { openedIntents.append($0) }
                )
                .frame(width: cardWidth, alignment: .leading)
                .overlay(RightClickCatcher { rightClicks.append($0) })
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: windowSize.width, height: windowSize.height)

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: windowSize.width, height: windowSize.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: windowSize)
        window.contentView = host
        window.orderFront(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        func click(cardX: CGFloat, cardYFromTop: CGFloat, right: Bool = false) {
            let location = NSPoint(x: cardX, y: windowSize.height - cardYFromTop)
            let downType: NSEvent.EventType = right ? .rightMouseDown : .leftMouseDown
            let upType: NSEvent.EventType = right ? .rightMouseUp : .leftMouseUp
            let down = NSEvent.mouseEvent(
                with: downType,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: upType,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            )!
            NSApp.postEvent(down, atStart: false)
            NSApp.postEvent(up, atStart: false)
            while let queued = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) {
                NSApp.sendEvent(queued)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }

        // Listen button (🎧) opens with .listen intent.
        click(cardX: cardWidth - 11 - 28 - 2 - 14, cardYFromTop: cardHeight / 2)
        #expect(openedIntents.count == 1)
        #expect(openedIntents.last == Optional<Library.OpenIntent>.some(.listen))

        // More button (···) opens the menu without opening the book.
        click(cardX: cardWidth - 11 - 14, cardYFromTop: cardHeight / 2)
        #expect(menuClicks.count == 1)
        #expect(openedIntents.count == 1)

        // Right-click hits RightClickCatcher without opening the book.
        click(cardX: 140, cardYFromTop: cardHeight / 2, right: true)
        #expect(rightClicks.count == 1)
        #expect(openedIntents.count == 1)

        // Cover click opens the book for reading (nil intent).
        click(cardX: 34, cardYFromTop: cardHeight / 2)
        #expect(openedIntents.count == 2)
        #expect(openedIntents.last == Optional<Library.OpenIntent>.none)

        // Title / text area click opens the book.
        click(cardX: 140, cardYFromTop: 24)
        #expect(openedIntents.count == 3)
        #expect(openedIntents.last == Optional<Library.OpenIntent>.none)

        // Near-top padding inside the card still opens the book (not only a narrow center strip).
        click(cardX: 140, cardYFromTop: 8)
        #expect(openedIntents.count == 4)
        #expect(openedIntents.last == Optional<Library.OpenIntent>.none)

        // Near-bottom area (over progress hairline) also opens the book.
        click(cardX: 140, cardYFromTop: cardHeight - 5)
        #expect(openedIntents.count == 5)
        #expect(openedIntents.last == Optional<Library.OpenIntent>.none)

        window.close()
    }

    @MainActor @Test func macShelfSelectionHeaderDockAndReadingCardSelection() {
        let book = BookSummary(
            id: "bombadil",
            title: "The Bombadil Manual",
            authors: ["J.R.R. Tolkien"],
            language: "en",
            format: .epub,
            coverPath: nil,
            addedAt: 1,
            openedAt: 2,
            finishedAt: nil,
            progress: 0.01,
            status: .reading,
            collections: [],
            readMinutes: 33,
            listenMinutes: 0,
            available: true,
            page: 0,
            record: false,
            rating: nil,
            comment: nil,
            tags: [],
            startedAt: nil
        )

        var toggledReadingCard = 0
        var toggleAllCount = 0
        var doneCount = 0
        var addToCollectionCount = 0
        var deleteCount = 0

        let windowSize = NSSize(width: 780, height: 420)
        let root = ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                MacShelfSelectionHeader(
                    selectedCount: 2,
                    allSelected: false,
                    headerInset: 30,
                    tint: .standard,
                    eink: false,
                    onToggleAll: { toggleAllCount += 1 },
                    onDone: { doneCount += 1 }
                )

                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        ReadingCard(
                            book: book,
                            listening: false,
                            tinted: false,
                            selecting: true,
                            selected: true,
                            onToggleSelect: { toggledReadingCard += 1 },
                            menuAt: { _ in },
                            open: { _ in }
                        )
                        .frame(width: 316)

                        ReadingCard(
                            book: book,
                            listening: false,
                            tinted: false,
                            selecting: true,
                            selected: false,
                            onToggleSelect: { toggledReadingCard += 1 },
                            menuAt: { _ in },
                            open: { _ in }
                        )
                        .frame(width: 316)
                    }

                    HStack(spacing: 20) {
                        ForEach([true, false], id: \.self) { isSel in
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    BookCover(book: book)
                                        .frame(width: 96, height: 138)
                                        .overlay {
                                            if isSel {
                                                RoundedRectangle(cornerRadius: 4)
                                                    .strokeBorder(YYTint.standard.accent, lineWidth: 2)
                                                    .padding(-4)
                                            }
                                        }
                                    MacShelfCheckBadge(selected: isSel, accent: YYTint.standard.accent, eink: false)
                                        .padding(6)
                                }
                                Text(book.title)
                                    .font(.yy(size: 11.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                    .frame(width: 96, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            MacShelfSelectionDock(
                disabled: false,
                onAddToCollection: { addToCollectionCount += 1 },
                onSetStatus: { _ in },
                onDelete: { deleteCount += 1 }
            )
        }
        .frame(width: windowSize.width, height: windowSize.height)
        .background(YYColor.bg)

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: windowSize.width, height: windowSize.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: windowSize)
        window.contentView = host
        window.orderFront(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        // Verify viewport-pinned exclusion blocks marquee/empty-click even after scrolling.
        let marquee = MacMarqueeController()
        marquee.updateExcludedViewport(id: "selection-header", frame: CGRect(x: 220, y: 8, width: 780, height: 69))
        #expect(marquee.isPointInExcludedViewport(CGPoint(x: 400, y: 34)))
        #expect(!marquee.isPointInExcludedViewport(CGPoint(x: 400, y: 120)))
        marquee.removeExcludedViewport(id: "selection-header")
        #expect(!marquee.isPointInExcludedViewport(CGPoint(x: 400, y: 34)))

        // Verify the dock fits comfortably without collapsing (3 × 108pt slots + padding ≈ 392pt with outer horizontal margin).
        let dockHost = NSHostingView(
            rootView: MacShelfSelectionDock(
                disabled: false,
                onAddToCollection: {},
                onSetStatus: { _ in },
                onDelete: {}
            )
        )
        let dockSize = dockHost.fittingSize
        #expect(dockSize.width >= 350 && dockSize.width <= 420)
        #expect(dockSize.height >= 64 && dockSize.height <= 90)

        func click(x: CGFloat, yFromTop: CGFloat) {
            let location = NSPoint(x: x, y: windowSize.height - yFromTop)
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            )!
            NSApp.postEvent(down, atStart: false)
            NSApp.postEvent(up, atStart: false)
            while let queued = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) {
                NSApp.sendEvent(queued)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }

        // Trailing checkmark on first ReadingCard (x ≈ 28 + 316 - 11 - 14 = 319, y ≈ 69 + 16 + 44 = 129).
        click(x: 28 + 316 - 11 - 14, yFromTop: 69 + 16 + 44)
        #expect(toggledReadingCard == 1)

        // Done pill on top-right of header (x ≈ 780 - 28 - 26 = 726, y ≈ 34).
        click(x: windowSize.width - 28 - 26, yFromTop: 34)
        #expect(doneCount == 1)

        // Bottom dock: left slot (加入合集) and right slot (删除) are clickable at full width.
        let dockCenterY = windowSize.height - 16 - 28
        click(x: windowSize.width / 2 - 112, yFromTop: dockCenterY)
        #expect(addToCollectionCount == 1)
        click(x: windowSize.width / 2 + 112, yFromTop: dockCenterY)
        #expect(deleteCount == 1)
        #expect(toggleAllCount == 0)
    }
    #endif
    @Test func `color rule multi-keyword terms and regex quick symbol cursor placement`() {
        #expect(
            ColorRule.parseKeywordTerms(" 林黛玉 \n\n贾宝玉\n林黛玉\nMr. Darcy\n")
                == ["林黛玉", "贾宝玉", "Mr. Darcy"]
        )
        #expect(
            ColorRule.splitPastedKeywordTerms("林黛玉|黛玉、宝玉，贾宝玉\n宝玉")
                == ["林黛玉", "黛玉", "宝玉", "贾宝玉"]
        )

        var expr = "第回"
        let mid = expr.index(after: expr.startIndex)
        let groupSym = QuickRegexSymbol(insert: "()", label: "捕获组", cursorOffset: -1)
        let caret = QuickRegexSymbol.apply(groupSym, into: &expr, replacing: mid ..< mid)
        #expect(expr == "第()回")
        #expect(expr[caret] == ")")

        let pipeSym = QuickRegexSymbol(insert: "|", label: "或", cursorOffset: 0)
        let pipeCaret = QuickRegexSymbol.apply(pipeSym, into: &expr, replacing: caret ..< caret)
        #expect(expr == "第(|)回")
        #expect(expr[pipeCaret] == ")")

        let rule = ColorRule(
            id: "",
            book: nil,
            name: "",
            kind: .keyword,
            pattern: "林黛玉\n黛玉\n宝玉\n贾宝玉",
            close: "",
            includeDelimiters: true,
            color: "pine",
            darkColor: nil,
            style: .tint,
            enabled: true,
            order: 0
        )
        #expect(rule.keywordTerms.count == 4)
        #expect(rule.badgeGlyph == "林黛")
        #expect(rule.patternSummary == "林黛玉、黛玉、宝玉 +1")
    }

    @MainActor @Test func `macOS typeset paper grid keeps all presets, standalone add slot, and active custom paper visible`() {
        let limit = TypesetCard.macMaxInlineCustomPapers
        let expectedLimit = max(1, 15 - YYPaper.all.count - 1)
        #expect(limit == expectedLimit)

        let papers = (1 ... (limit + 3)).map { i in
            CustomPaper(id: "cp-\(i)", name: "纸\(i)", bg: "#F5F1E6", ink: nil, layout: .kami, texture: .none)
        }
        #expect(TypesetCard.visibleMacCustomPapers([], activeID: "plain").isEmpty)
        #expect(TypesetCard.visibleMacCustomPapers(Array(papers.prefix(limit)), activeID: "plain").count == limit)

        let overflowDefault = TypesetCard.visibleMacCustomPapers(papers, activeID: "plain")
        #expect(overflowDefault.count == limit - 1)
        #expect(overflowDefault.map(\.id) == (1 ..< limit).map { "cp-\($0)" })

        let tailID = papers[papers.count - 1].id
        let overflowActiveTail = TypesetCard.visibleMacCustomPapers(papers, activeID: tailID)
        #expect(overflowActiveTail.count == limit - 1)
        #expect(overflowActiveTail.last?.id == tailID)
    }

    #if os(macOS)
    @MainActor @Test func `yyGlass preserves child view state when toggling liquid permission across eink paper transitions`() {
        let savedGlass = UserDefaults.standard.object(forKey: LiquidGlass.key)
        defer {
            if let savedGlass {
                UserDefaults.standard.set(savedGlass, forKey: LiquidGlass.key)
            } else {
                UserDefaults.standard.removeObject(forKey: LiquidGlass.key)
            }
        }

        for glassOn in [false, true] {
            UserDefaults.standard.set(glassOn, forKey: LiquidGlass.key)
            let probe = YYGlassProbeState()
            let toggle = YYGlassToggleModel()
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 200, height: 80),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            defer { window.orderOut(nil) }

            let host = NSHostingView(rootView: YYGlassProbeHostView(model: toggle, probe: probe))
            host.frame = NSRect(x: 0, y: 0, width: 200, height: 80)
            window.contentView = host
            window.orderFront(nil)
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            #expect(probe.appearCount == 1)
            #expect(probe.disappearCount == 0)

            toggle.liquid = true
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            toggle.liquid = false
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            #expect(probe.appearCount == 1)
            #expect(probe.disappearCount == 0)
            #expect(Set(probe.tokens).count == 1)
        }
    }

    @MainActor @Test func `yyGlass on macOS keeps pure paper tone without behind-window gray material tint`() {
        let savedGlass = UserDefaults.standard.object(forKey: LiquidGlass.key)
        let savedEInk = UserDefaults.standard.object(forKey: EInk.key)
        defer {
            if let savedGlass {
                UserDefaults.standard.set(savedGlass, forKey: LiquidGlass.key)
            } else {
                UserDefaults.standard.removeObject(forKey: LiquidGlass.key)
            }
            if let savedEInk {
                UserDefaults.standard.set(savedEInk, forKey: EInk.key)
            } else {
                UserDefaults.standard.removeObject(forKey: EInk.key)
            }
        }
        UserDefaults.standard.set(false, forKey: LiquidGlass.key)
        UserDefaults.standard.set(false, forKey: EInk.key)

        func centerRGB(for paper: YYPaper) -> (r: Int, g: Int, b: Int)? {
            let view = ZStack {
                paper.bg
                Color.clear
                    .frame(width: 120, height: 36)
                    .yyGlass(Capsule(), fill: paper.glass, line: paper.line, shadow: 0.06, radius: 7, liquid: false)
            }
            .frame(width: 200, height: 80)
            .preferredColorScheme(paper.isDark ? .dark : .light)

            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let cg = renderer.cgImage else { return nil }
            let rep = NSBitmapImageRep(cgImage: cg)
            guard let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) else {
                return nil
            }
            return (
                Int((c.redComponent * 255).rounded()),
                Int((c.greenComponent * 255).rounded()),
                Int((c.blueComponent * 255).rounded())
            )
        }

        let plain = centerRGB(for: .plain)
        #expect(plain != nil)
        if let plain {
            #expect(plain.r >= 254 && plain.g >= 254 && plain.b >= 254)
        }

        let kami = centerRGB(for: .kami)
        #expect(kami != nil)
        if let kami {
            #expect(kami.r >= 248 && kami.g >= 247 && kami.b >= 241)
            #expect(kami.r > kami.b)
        }

        let dark = centerRGB(for: .dark)
        #expect(dark != nil)
        if let dark {
            #expect((28...40).contains(dark.r))
            #expect((28...40).contains(dark.g))
            #expect((30...44).contains(dark.b))
        }

        // Verify default macOS `yyGlass` does not install an AppKit `NSVisualEffectView`
        // (behind-window `.regularMaterial` is what tinted pure-white capsules gray `#FBFBFB`).
        func containsVisualEffectView(_ view: NSView) -> Bool {
            if view is NSVisualEffectView { return true }
            return view.subviews.contains(where: containsVisualEffectView)
        }
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 200, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.orderOut(nil) }
        let host = NSHostingView(
            rootView: Color.clear
                .frame(width: 120, height: 36)
                .yyGlass(Capsule(), fill: YYPaper.plain.glass, line: YYPaper.plain.line, shadow: 0.06, radius: 7, liquid: false)
        )
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 80)
        window.contentView = host
        window.orderFront(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(!containsVisualEffectView(host))
    }
    #endif

    @Test func `global persistent mark index powers Apple notes listing, multi-token search, and rebuild`() async throws {
        let work = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-mark-index-swift-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let epub = repoRoot.appending(path: "fixtures/books/beiying.epub").path(percentEncoded: false)
        let md = repoRoot.appending(path: "fixtures/books/lecture-1.md").path(percentEncoded: false)

        let core = try YuyueCore.open(dataDir: work.path(percentEncoded: false), deviceName: "Apple Test", platform: "mac")
        let b1 = try core.importBook(path: epub)
        let b2 = try core.importBook(path: md)

        let m1 = try core.addMark(
            book: b1.id, section: 0,
            start: TextPoint(sentence: 0, offset: 0), end: TextPoint(sentence: 0, offset: 6),
            text: "买橘子背影片段", style: .yellow, note: "父亲月台思考"
        )
        let m2 = try core.addMark(
            book: b2.id, section: 0,
            start: TextPoint(sentence: 0, offset: 0), end: TextPoint(sentence: 0, offset: 6),
            text: "Markdown heading quote", style: .blue, note: nil
        )

        let books = try core.books()
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })

        // 1. Full library + single-book load via markIndexBooks + queryMarkIndex
        let allLoaded = MarkIndexStore.loadBooksSync(core: core, books: books)
        #expect(allLoaded.count == 2)
        #expect(allLoaded.flatMap(\.marks).count == 2)
        #expect(MarkIndexStore.totalAvailableNotes(core: core, booksByID: booksByID) == 2)

        let singleLoaded = MarkIndexStore.loadBooksSync(core: core, books: books, only: [b1.id])
        #expect(singleLoaded.count == 1)
        #expect(singleLoaded[0].marks.map(\.id) == [m1.id])

        // 2. Multi-token search across quote + thought + book title
        let hit = MarkIndexStore.searchNotes(core: core, booksByID: booksByID, query: "橘子 月台", limit: 10)
        #expect(hit.total == 1)
        #expect(hit.items.first?.mark.id == m1.id)
        #expect(hit.items.first?.book.id == b1.id)

        let mdHit = MarkIndexStore.searchNotes(core: core, booksByID: booksByID, query: "Markdown", limit: 10)
        #expect(mdHit.total == 1)
        #expect(mdHit.items.first?.mark.id == m2.id)

        // 3. Explicit rebuildMarkIndex returns live highlight count
        let rebuilt = await MarkIndexStore.rebuild(core: core)
        #expect(rebuilt == 2)
    }

    @Test func audiobookGuideUnsureStretchAndChapterOnly() {
        let map = SyncMap(
            audioId: "audio-1",
            bookId: "book-1",
            matchKind: .same,
            durations: [120.0],
            chapters: [],
            rows: [
                // Section 0: auto, auto, spread(2..4), auto, spread(6..6)
                SyncRow(section: 0, sentence: 0, t0Ms: 0, t1Ms: 2_000, by: .auto, conf: 240, noGap: false),
                SyncRow(section: 0, sentence: 1, t0Ms: 2_000, t1Ms: 4_000, by: .auto, conf: 230, noGap: false),
                SyncRow(section: 0, sentence: 2, t0Ms: 4_000, t1Ms: 6_000, by: .spread, conf: 60, noGap: false),
                SyncRow(section: 0, sentence: 3, t0Ms: 6_000, t1Ms: 8_000, by: .spread, conf: 60, noGap: false),
                SyncRow(section: 0, sentence: 4, t0Ms: 8_000, t1Ms: 10_000, by: .spread, conf: 60, noGap: false),
                SyncRow(section: 0, sentence: 5, t0Ms: 10_000, t1Ms: 12_000, by: .auto, conf: 220, noGap: false),
                SyncRow(section: 0, sentence: 6, t0Ms: 12_000, t1Ms: 14_000, by: .spread, conf: 50, noGap: false),
                // Section 1: chapter-only section must not emit sentence-level margin flags
                SyncRow(section: 1, sentence: 0, t0Ms: 20_000, t1Ms: 25_000, by: .chapter, conf: 120, noGap: false),
                SyncRow(section: 1, sentence: 1, t0Ms: 25_000, t1Ms: 30_000, by: .spread, conf: 50, noGap: false),
            ],
            extras: [],
            version: "test"
        )
        let settings = SkipSettings(
            headTail: true,
            middle: false,
            shortenChapterGaps: false,
            clearerVoice: false,
            shortenPauses: false,
            fillUnread: false,
            wordFollow: false
        )
        let guide = RecordingGuide(map: map, settings: settings, timings: nil)

        #expect(guide.unsureStretch(0, 0) == nil)
        #expect(guide.unsureStretch(0, 1) == nil)
        #expect(guide.unsureStretch(0, 2) == 2...4)
        #expect(guide.unsureStretch(0, 3) == 2...4)
        #expect(guide.unsureStretch(0, 4) == 2...4)
        #expect(guide.unsureStretch(0, 5) == nil)
        #expect(guide.unsureStretch(0, 6) == 6...6)
        #expect(guide.chapterOnly(1))
        #expect(guide.unsureStretch(1, 1) == nil)
    }

    @Test("Rest reminder clock counts active reading, pauses when idle or sleeping, snoozes and resets")
    func restReminderClockLifecycle() {
        #expect(RestReminderClock.clampMinutes(1) == RestReminderClock.minMinutes)
        #expect(RestReminderClock.clampMinutes(999) == RestReminderClock.maxMinutes)

        var clock = RestReminderClock(enabled: true, intervalMinutes: 20, skipDuringSleep: true, pauseAudioOnRemind: true)

        // Sleep timer active defers rest reminder accumulation when skipDuringSleep is on.
        let firedDuringSleep = clock.tick(deltaSeconds: 600, isActiveSession: true, isForeground: true, isListening: true, isSleepArmed: true, secondsSinceActivity: 0)
        #expect(!firedDuringSleep)
        #expect(clock.elapsedSeconds == 0)

        // Active silent reading accumulates toward 20 min (1200 s).
        let firedAt600 = clock.tick(deltaSeconds: 600, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 10)
        #expect(!firedAt600)
        #expect(clock.elapsedSeconds == 600)
        #expect(clock.remainingMinutesCeil == 10)

        // Idle >= 180s while not listening pauses accumulation; >= 300s resets as a natural break.
        let firedIdle1 = clock.tick(deltaSeconds: 100, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 200)
        #expect(!firedIdle1)
        #expect(clock.elapsedSeconds == 600)
        let firedIdle2 = clock.tick(deltaSeconds: 200, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 400)
        #expect(!firedIdle2)
        #expect(clock.elapsedSeconds == 0)

        // Reach interval -> triggers banner once.
        let firedAtLimit = clock.tick(deltaSeconds: 1200, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 0)
        #expect(firedAtLimit)
        #expect(clock.bannerVisible)

        // Snooze schedules next reminder in 10 minutes (600 s remaining).
        clock.snooze()
        #expect(!clock.bannerVisible)
        #expect(clock.remainingSeconds == RestReminderClock.snoozeSeconds)

        // Reaching snooze deadline triggers again, acknowledge resets for next full cycle.
        let firedAfterSnooze = clock.tick(deltaSeconds: 600, isActiveSession: true, isForeground: true, isListening: true, isSleepArmed: false, secondsSinceActivity: 500)
        #expect(firedAfterSnooze)
        #expect(clock.bannerVisible)
        clock.acknowledge()
        #expect(!clock.bannerVisible)
        #expect(clock.elapsedSeconds == 0)
    }

    @MainActor @Test func foreignGlossStyleAndWordVoiceResolution() {
        let d = UserDefaults.standard
        let oldSize = d.object(forKey: ForeignPrefs.glossSizeKey)
        let oldColor = d.object(forKey: ForeignPrefs.glossColorKey)
        let oldVoice = d.object(forKey: ForeignPrefs.voiceKey)
        let oldReading = d.object(forKey: Player.voiceKey("en"))
        defer {
            if let oldSize { d.set(oldSize, forKey: ForeignPrefs.glossSizeKey) } else { d.removeObject(forKey: ForeignPrefs.glossSizeKey) }
            if let oldColor { d.set(oldColor, forKey: ForeignPrefs.glossColorKey) } else { d.removeObject(forKey: ForeignPrefs.glossColorKey) }
            if let oldVoice { d.set(oldVoice, forKey: ForeignPrefs.voiceKey) } else { d.removeObject(forKey: ForeignPrefs.voiceKey) }
            if let oldReading { d.set(oldReading, forKey: Player.voiceKey("en")) } else { d.removeObject(forKey: Player.voiceKey("en")) }
        }

        d.removeObject(forKey: ForeignPrefs.glossSizeKey)
        d.removeObject(forKey: ForeignPrefs.glossColorKey)
        #expect(ForeignPrefs.glossSize == .md)
        #expect(ForeignPrefs.glossSize.cssValue == nil)
        #expect(ForeignPrefs.glossColorsCSS == nil)

        d.set(ForeignPrefs.GlossSize.xxl.rawValue, forKey: ForeignPrefs.glossSizeKey)
        d.set("indigo", forKey: ForeignPrefs.glossColorKey)
        #expect(ForeignPrefs.glossSize == .xxl)
        #expect(ForeignPrefs.glossSize.cssValue == "xxl")
        #expect(ForeignPrefs.glossSizeCSS == "xxl")
        #expect(ForeignPrefs.glossPercent(for: "xxl") == 145)

        // Custom relative percentage stops (70%–160%, 5% step) work seamlessly alongside presets.
        d.set("120%", forKey: ForeignPrefs.glossSizeKey)
        #expect(ForeignPrefs.glossPreset(for: "120%") == nil)
        #expect(ForeignPrefs.glossPercent(for: "120%") == 120)
        #expect(ForeignPrefs.glossSizeCSS == "120%")
        #expect(ForeignPrefs.glossStorageValue(forPercent: 115) == "lg")
        #expect(ForeignPrefs.glossStorageValue(forPercent: 160) == "160%")
        #expect(ForeignPrefs.glossSizeCSS(for: "100%") == nil)
        let css = ForeignPrefs.glossColorsCSS ?? ""
        #expect(css.contains("--yy-gl-l:#1F5CC4"))
        #expect(css.contains("--yy-gl-d:#7BB6FA"))

        // Explicit missing word voice must report unavailable instead of silently falling back.
        d.set("cloud.nonexistent.voice", forKey: ForeignPrefs.voiceKey)
        if case .unavailable(let msg) = ForeignWordVoice.resolve(for: "en") {
            #expect(!msg.isEmpty)
        } else {
            Issue.record("Expected unavailable for missing explicit foreign voice")
        }

        // Following an unavailable saved reading voice must also report unavailable without silent fallback.
        d.set("", forKey: ForeignPrefs.voiceKey)
        d.set("cloud.nonexistent.reading", forKey: Player.voiceKey("en"))
        if case .unavailable(let msg) = ForeignWordVoice.resolve(for: "en") {
            #expect(!msg.isEmpty)
        } else {
            Issue.record("Expected unavailable for missing saved reading voice")
        }

        // Explicit system sentinel resolves to system voice.
        d.set(ForeignPrefs.systemVoiceSentinel, forKey: ForeignPrefs.voiceKey)
        if case .system(_, let lang) = ForeignWordVoice.resolve(for: "en") {
            #expect(lang == "en-GB" || lang == "en-US")
        } else {
            Issue.record("Expected system voice for system sentinel")
        }
    }
}

#if os(macOS)
private final class YYGlassProbeState {
    var appearCount = 0
    var disappearCount = 0
    var tokens: [UUID] = []
}

@MainActor @Observable
private final class YYGlassToggleModel {
    var liquid = false
}

private struct YYGlassProbeChildView: View {
    let probe: YYGlassProbeState
    @State private var token = UUID()

    var body: some View {
        Text(token.uuidString)
            .onAppear {
                probe.appearCount += 1
                probe.tokens.append(token)
            }
            .onDisappear {
                probe.disappearCount += 1
            }
    }
}

private struct YYGlassProbeHostView: View {
    let model: YYGlassToggleModel
    let probe: YYGlassProbeState

    var body: some View {
        YYGlassProbeChildView(probe: probe)
            .frame(width: 120, height: 32)
            .yyGlass(Capsule(), fill: Color.white.opacity(0.8), line: Color.gray.opacity(0.2), liquid: model.liquid)
    }
}
#endif

private struct StubPreviewVoice: Voice {
    let id = "stub.preview.voice"
    let name = "Stub"
    let qualityName: String? = nil
    let isOffline = true
    func speaks(_ language: String) -> Bool { true }
    func render(_ text: String, language: String) async throws -> Speech? {
        try await Task.sleep(for: .seconds(5))
        return nil
    }
}

private final class TestAsyncGate: @unchecked Sendable {
    private let state = Mutex<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func open() {
        let waiters = state.withLock { st -> [CheckedContinuation<Void, Never>] in
            st.opened = true
            let list = st.waiters
            st.waiters.removeAll()
            return list
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { st -> Bool in
                if st.opened { return true }
                st.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

private final class CorruptPartFallbackURLProtocol: URLProtocol, @unchecked Sendable {
    struct MockState {
        var payload = Data()
        var observedRanges: [String?] = []
    }

    static let mock = Mutex(MockState())

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "yuyue-test-66.local"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let rangeHeader = request.value(forHTTPHeaderField: "Range")
        let payload = Self.mock.withLock { st -> Data in
            st.observedRanges.append(rangeHeader)
            return st.payload
        }
        if let rangeHeader, rangeHeader.hasPrefix("bytes="),
           let dash = rangeHeader.firstIndex(of: "-"),
           let start = Int(rangeHeader[rangeHeader.index(rangeHeader.startIndex, offsetBy: 6) ..< dash]),
           start >= 0, start < payload.count {
            let slice = payload[start...]
            let end = payload.count - 1
            let headers = [
                "Content-Range": "bytes \(start)-\(end)/\(payload.count)",
                "Content-Length": "\(slice.count)",
            ]
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(slice))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let headers = ["Content-Length": "\(payload.count)"]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
