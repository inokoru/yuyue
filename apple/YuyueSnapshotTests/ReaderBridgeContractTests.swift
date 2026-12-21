import Foundation
import Testing
@testable import Yuyue

/// Layer 3: Validates Apple's real `ReaderMessage(body:)` decoder against `reader/schema/bridge-messages.schema.json`
/// and every canonical payload in `fixtures/conformance/reader-messages.json`.
struct ReaderBridgeContractTests {
    private static func repoRoot() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @MainActor
    @Test func `Apple ReaderMessage decodes all canonical bridge messages from schema`() throws {
        let root = Self.repoRoot()
        let schemaData = try Data(contentsOf: root.appending(path: "reader/schema/bridge-messages.schema.json"))
        let schema = try #require(JSONSerialization.jsonObject(with: schemaData) as? [String: Any])
        let schemaTypes = try #require(schema["x-message-types"] as? [String])
        #expect(schemaTypes.count >= 11)

        let fixtureData = try Data(contentsOf: root.appending(path: "fixtures/conformance/reader-messages.json"))
        let fixture = try #require(JSONSerialization.jsonObject(with: fixtureData) as? [String: Any])
        let valid = try #require(fixture["valid"] as? [[String: Any]])

        var seen: Set<String> = []
        for raw in valid {
            let decoded = try #require(ReaderMessage(body: raw))
            seen.insert(decoded.type.rawValue)
            switch decoded.type {
            case .ready, .layout:
                #expect(decoded.section != nil)
                #expect((decoded.pageCount ?? 0) > 0)
                #expect(decoded.sentencePages != nil)
                #expect(decoded.pageFirstSentence != nil)
            case .tap:
                #expect(decoded.x != nil && decoded.y != nil)
                #expect(decoded.width != nil && decoded.height != nil)
                if let word = decoded.word {
                    #expect(!word.text.isEmpty)
                }
                if let image = decoded.image {
                    #expect(!image.src.isEmpty)
                    #expect(image.naturalWidth > 0 && image.naturalHeight > 0)
                }
            case .doubleTap, .context:
                #expect(decoded.x != nil && decoded.y != nil)
            case .selection:
                if decoded.text != nil {
                    #expect(decoded.start != nil && decoded.end != nil && decoded.rect != nil)
                }
            case .activePage:
                #expect(decoded.sentence != nil && decoded.page != nil)
            case .bubble:
                #expect(decoded.line != nil)
            case .page:
                #expect(decoded.page != nil)
            case .scroll:
                #expect(decoded.progress != nil)
            case .continuousEdge:
                #expect(decoded.deltaY != nil && decoded.offset != nil)
            case .visibleTextRanges:
                #expect(decoded.section != nil && decoded.layoutGeneration != nil && decoded.spans != nil)
            case .chapterSummary:
                #expect(decoded.section != nil && decoded.action != nil)
            case .log:
                #expect(decoded.level != nil && decoded.message != nil)
            case .markDrag:
                #expect(decoded.id != nil && decoded.dragging != nil)
            case .markRange:
                #expect(decoded.id != nil && decoded.start != nil && decoded.end != nil && decoded.text != nil)
            }
        }

        for expected in schemaTypes {
            #expect(seen.contains(expected))
        }
    }

    @MainActor
    @Test func `WordLookup tapAction transitions directly to next word and toggles same word`() {
        let rect = ReaderMessage.Rect(x: 40, y: 80, width: 42, height: 20)
        let currentWord = ReaderMessage.Word(
            text: "your",
            start: .init(s: 2, o: 10),
            end: .init(s: 2, o: 14),
            sentence: "express general properties of your system",
            rect: rect
        )
        let nextWord = ReaderMessage.Word(
            text: "fixed",
            start: .init(s: 1, o: 30),
            end: .init(s: 1, o: 35),
            sentence: "in terms of fixed test cases",
            rect: rect
        )
        let anotherSameSpelling = ReaderMessage.Word(
            text: "your",
            start: .init(s: 4, o: 2),
            end: .init(s: 4, o: 6),
            sentence: "explores your system",
            rect: rect
        )
        let openLookup = WordLookup(
            word: currentWord.text,
            section: 1,
            start: currentWord.start,
            end: currentWord.end,
            context: currentWord.sentence,
            rect: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        )

        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: nextWord, isForeign: true, hasLink: false, hasMark: false) == .lookUp)
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: anotherSameSpelling, isForeign: true, hasLink: false, hasMark: false) == .lookUp)
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: currentWord, isForeign: true, hasLink: false, hasMark: false) == .dismiss)
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: nil, isForeign: true, hasLink: false, hasMark: false) == .dismiss)
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: nextWord, isForeign: true, hasLink: true, hasMark: false) == .dismiss)
        // Highlighted foreign words still transition directly while sequential word lookup is active.
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: nextWord, isForeign: true, hasLink: false, hasMark: true) == .lookUp)
        #expect(WordLookup.tapAction(current: openLookup, section: 1, tappedWord: nil, isForeign: true, hasLink: false, hasMark: true) == .dismiss)
        #expect(WordLookup.tapAction(current: nil, section: 1, tappedWord: nextWord, isForeign: true, hasLink: false, hasMark: false) == .lookUp)
    }

    @MainActor
    @Test func `WordLookup query cleans selections and rejects long sentences`() throws {
        #expect(WordLookup.query(fromSelection: "silhouette") == "silhouette")
        #expect(WordLookup.query(fromSelection: "  “wavered,” ") == "wavered")
        #expect(WordLookup.query(fromSelection: "don’t") == "don't")
        #expect(WordLookup.query(fromSelection: "on the other hand") == "on the other hand")
        #expect(WordLookup.query(fromSelection: "The silhouette of a moving cat wavered across the moonlight.") == nil)
        #expect(WordLookup.query(fromSelection: "first line\nsecond line") == nil)
        #expect(WordLookup.query(fromSelection: "...") == nil)
        #expect(WordLookup.query(fromSelection: "一举两得") == "一举两得")
        #expect(WordLookup.query(fromSelection: "这是一整句很长很长的中文句子不应该被当成词典词条来查") == nil)

        let ctxJson = """
        {
          "type": "context",
          "sentence": 3,
          "offset": 12,
          "x": 120,
          "y": 240,
          "mark": "mk-1",
          "word": {
            "text": "wavered",
            "start": { "s": 3, "o": 10 },
            "end": { "s": 3, "o": 17 },
            "sentence": "A shadow wavered across the wall.",
            "rect": { "x": 100, "y": 230, "width": 52, "height": 18 }
          }
        }
        """
        let ctx = try JSONDecoder().decode(ReaderMessage.self, from: Data(ctxJson.utf8))
        #expect(ctx.type == .context)
        #expect(ctx.mark == "mk-1")
        #expect(ctx.word?.text == "wavered")
    }

    @Test func `ReaderImageLoader resolves resource paths, data URIs, zoom steps, and bounds`() throws {
        #expect(ReaderImageLoader.extractResourcePath(from: "yuyue://local/book/demo/r/OEBPS/Images/_*%3Alogo.png?v=1") == "/book/demo/r/OEBPS/Images/_*%3Alogo.png")
        #expect(ReaderImageLoader.extractResourcePath(from: "/book/demo/r/cover.jpg") == "/book/demo/r/cover.jpg")
        #expect(ReaderImageLoader.extractResourcePath(from: "data:image/png;base64,AAAA") == nil)
        #expect(ReaderImageLoader.extractResourcePath(from: "https://example.com/other.png") == nil)

        let decodedB64 = try #require(ReaderImageLoader.decodeDataURI("data:image/png;base64,AQID"))
        #expect([UInt8](decodedB64) == [1, 2, 3])
        let decodedSvg = try #require(ReaderImageLoader.decodeDataURI("data:image/svg+xml;charset=utf-8,%3Csvg%3E%3C%2Fsvg%3E"))
        #expect(String(data: decodedSvg, encoding: .utf8) == "<svg></svg>")

        #expect(ReaderImageLoader.stepZoom(1.0, zoomIn: true) == 1.5)
        #expect(ReaderImageLoader.stepZoom(1.5, zoomIn: true) == 2.0)
        #expect(ReaderImageLoader.stepZoom(5.0, zoomIn: true) == 5.0)
        #expect(ReaderImageLoader.stepZoom(2.5, zoomIn: false) == 2.0)
        #expect(ReaderImageLoader.stepZoom(1.0, zoomIn: false) == 1.0)

        let clamped = ReaderImageLoader.clampOffset(
            CGSize(width: 999, height: -200),
            scale: 3.0,
            imageSize: CGSize(width: 800, height: 400),
            containerSize: CGSize(width: 400, height: 800)
        )
        #expect(abs(clamped.width - 400) < 0.01)
        #expect(abs(clamped.height) < 0.01)
    }

    @MainActor
    @Test func `PhoneShelfSyncStatus reflects disabled, syncing, failed, connected, and synced states`() {
        #expect(PhoneShelfSyncStatus.resolve(isOn: false, state: .idle, lastSynced: nil) == nil)

        let syncing = PhoneShelfSyncStatus.resolve(
            isOn: true, state: .syncing, lastSynced: Date(),
            syncedText: "已同步", connectedText: "已连接", syncingText: "正在同步…", failedText: "同步未成功"
        )
        #expect(syncing == .init(tone: .syncing, label: "正在同步…", canSyncNow: false))

        let failed = PhoneShelfSyncStatus.resolve(
            isOn: true, state: .failed("timeout"), lastSynced: Date(),
            syncedText: "已同步", connectedText: "已连接", syncingText: "正在同步…", failedText: "同步未成功"
        )
        #expect(failed == .init(tone: .failed, label: "同步未成功", canSyncNow: true))

        let connected = PhoneShelfSyncStatus.resolve(
            isOn: true, state: .idle, lastSynced: nil,
            syncedText: "已同步", connectedText: "已连接", syncingText: "正在同步…", failedText: "同步未成功"
        )
        #expect(connected == .init(tone: .ok, label: "已连接", canSyncNow: true))

        let synced = PhoneShelfSyncStatus.resolve(
            isOn: true, state: .idle, lastSynced: Date(),
            syncedText: "已同步", connectedText: "已连接", syncingText: "正在同步…", failedText: "同步未成功",
            formatAgo: { _ in "刚刚" }
        )
        #expect(synced == .init(tone: .ok, label: "已同步 · 刚刚", canSyncNow: true))
    }

    @MainActor
    @Test func `WordLookup tapAction supports translated English words on Chinese books`() throws {
        let json = """
        {
          "type": "tap",
          "x": 148,
          "y": 296,
          "width": 393,
          "height": 852,
          "sentence": null,
          "link": null,
          "mark": null,
          "word": {
            "text": "cultivator",
            "start": { "s": 0, "o": 29, "tr": 2 },
            "end": { "s": 0, "o": 39, "tr": 2 },
            "sentence": "The young cultivator gazed across the misty valley!",
            "rect": { "x": 118, "y": 286, "width": 64, "height": 18 },
            "lang": "en"
          }
        }
        """
        let msg = try JSONDecoder().decode(ReaderMessage.self, from: Data(json.utf8))
        let trWord = try #require(msg.word)
        #expect(trWord.isTranslation)
        #expect(trWord.start == .init(s: 0, o: 29, tr: 2))
        #expect(trWord.lang == "en")

        let rect = ReaderMessage.Rect(x: 118, y: 286, width: 64, height: 18)
        let secondTrWord = ReaderMessage.Word(
            text: "valley",
            start: .init(s: 0, o: 56, tr: 2),
            end: .init(s: 0, o: 62, tr: 2),
            sentence: "The young cultivator gazed across the misty valley!",
            rect: rect,
            lang: "en"
        )
        let plainWord = ReaderMessage.Word(
            text: "VIP",
            start: .init(s: 0, o: 29),
            end: .init(s: 0, o: 32),
            sentence: "VIP 章节",
            rect: rect
        )
        let openTrLookup = WordLookup(
            word: trWord.text,
            section: 1,
            start: trWord.start,
            end: trWord.end,
            context: trWord.sentence,
            rect: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
            lang: trWord.lang
        )

        #expect(WordLookup.tapAction(current: nil, section: 1, tappedWord: trWord, isForeign: false, hasLink: false, hasMark: false) == .lookUp)
        #expect(WordLookup.tapAction(current: openTrLookup, section: 1, tappedWord: secondTrWord, isForeign: false, hasLink: false, hasMark: false) == .lookUp)
        #expect(WordLookup.tapAction(current: openTrLookup, section: 1, tappedWord: trWord, isForeign: false, hasLink: false, hasMark: false) == .dismiss)
        #expect(WordLookup.tapAction(current: nil, section: 1, tappedWord: plainWord, isForeign: false, hasLink: false, hasMark: false) == .dismiss)
    }
}
