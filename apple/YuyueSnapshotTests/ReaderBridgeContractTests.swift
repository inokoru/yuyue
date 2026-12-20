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
}
