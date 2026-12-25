import Foundation
import Testing
import XCTest
import YuyueCore
@testable import Yuyue

@MainActor
private final class MockAirTrafficSink: AirTrafficSink {
    struct RecordedEvent {
        let name: String
        let properties: [String: Any]
    }

    var optInCount = 0
    var optOutCount = 0
    var flushCount = 0
    var screens: [RecordedEvent] = []
    var events: [RecordedEvent] = []

    func optIn() { optInCount += 1 }
    func optOut() { optOutCount += 1 }
    func screen(_ name: String, properties: [String: Any]) {
        screens.append(RecordedEvent(name: name, properties: properties))
    }
    func capture(_ event: String, properties: [String: Any]) {
        events.append(RecordedEvent(name: event, properties: properties))
    }
    func flush() { flushCount += 1 }
}

final class AirTrafficTests: XCTestCase {
    @MainActor
    override func tearDown() async throws {
        AirTraffic.resetForTest()
    }

    // MARK: - Normalizers

    func testNormalizeBookFormat() {
        XCTAssertEqual(AirTraffic.normalizeBookFormat("epub"), "epub")
        XCTAssertEqual(AirTraffic.normalizeBookFormat(" .EPUB "), "epub")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("txt"), "txt")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("text"), "txt")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("md"), "markdown")
        XCTAssertEqual(AirTraffic.normalizeBookFormat(".MARKDOWN"), "markdown")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("PDF"), "pdf")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("mobi"), "mobi")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("azw"), "mobi")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("prc"), "mobi")
        XCTAssertEqual(AirTraffic.normalizeBookFormat("azw3"), "azw3")
        XCTAssertEqual(AirTraffic.normalizeBookFormat(".KF8"), "azw3")
        for audioExt in ["audio", "audiobook", "m4b", "m4a", "mp3", "aac", "flac", "ogg", "opus", "wav"] {
            XCTAssertEqual(AirTraffic.normalizeBookFormat(audioExt), "audio", "Expected audio for \(audioExt)")
        }
        XCTAssertEqual(AirTraffic.normalizeBookFormat("fb2"), "other")
        XCTAssertEqual(AirTraffic.normalizeBookFormat(""), "other")
        XCTAssertEqual(AirTraffic.normalizeBookFormat(nil), "other")
    }

    func testNormalizeReadingFormatExcludesAudio() {
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("epub"), "epub")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("txt"), "txt")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("pdf"), "pdf")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("mobi"), "mobi")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("azw3"), "azw3")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("audio"), "other")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat("m4b"), "other")
        XCTAssertEqual(AirTraffic.normalizeReadingFormat(nil), "other")
    }

    func testResolveBookFormatDistinguishesAzw3() {
        XCTAssertEqual(AirTraffic.resolveBookFormat(.mobi, fileNameOrExt: "secret-book.azw3"), "azw3")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.mobi, fileNameOrExt: "book.KF8"), "azw3")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.mobi, fileNameOrExt: "book.mobi"), "mobi")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.epub, fileNameOrExt: nil), "epub")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.txt, fileNameOrExt: nil), "txt")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.markdown, fileNameOrExt: nil), "markdown")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.pdf, fileNameOrExt: nil), "pdf")
        XCTAssertEqual(AirTraffic.resolveBookFormat(.audio, fileNameOrExt: nil), "audio")
        XCTAssertEqual(AirTraffic.resolveBookFormat(nil, fileNameOrExt: "track.m4b"), "audio")
        XCTAssertEqual(AirTraffic.resolveBookFormat(nil, fileNameOrExt: "unknown.docx"), "other")
    }

    func testNormalizeImportSource() {
        XCTAssertEqual(AirTraffic.normalizeImportSource("file_picker"), "file_picker")
        XCTAssertEqual(AirTraffic.normalizeImportSource("document-picker"), "file_picker")
        XCTAssertEqual(AirTraffic.normalizeImportSource("wi-fi"), "wifi")
        XCTAssertEqual(AirTraffic.normalizeImportSource("wifi_transfer"), "wifi")
        XCTAssertEqual(AirTraffic.normalizeImportSource("OPDS"), "opds")
        XCTAssertEqual(AirTraffic.normalizeImportSource("webdav"), "webdav")
        XCTAssertEqual(AirTraffic.normalizeImportSource("dav"), "webdav")
        XCTAssertEqual(AirTraffic.normalizeImportSource("share_in"), "share_in")
        XCTAssertEqual(AirTraffic.normalizeImportSource("open with"), "share_in")
        XCTAssertEqual(AirTraffic.normalizeImportSource("https://private.example.com"), "other")
        XCTAssertEqual(AirTraffic.normalizeImportSource(nil), "other")
    }

    func testNormalizePaperTheme() {
        XCTAssertEqual(AirTraffic.normalizePaperTheme("plain"), "plain")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("White"), "plain")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("kami"), "kami")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("sepia"), "kami")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("dark"), "dark")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("night"), "dark")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("kami_night"), "kaminight")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("kami-night"), "kaminight")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("sage"), "sage")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("e-ink"), "eink")
        XCTAssertEqual(AirTraffic.normalizePaperTheme("my-custom-paper-id"), "other")
        XCTAssertEqual(AirTraffic.normalizePaperTheme(nil), "other")
    }

    func testNormalizeTtsEngineAndVoiceID() {
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("kokoro"), "local_kokoro")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("local_kokoro"), "local_kokoro")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("system"), "system")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("avspeech"), "system")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("eleven_labs"), "elevenlabs")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("open_ai"), "openai")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("edge_tts"), "edge")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("ms_azure"), "azure")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("mlx_audio"), "custom")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("speaches"), "custom")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("voicestudio"), "custom")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine("volcengine"), "other")
        XCTAssertEqual(AirTraffic.normalizeTtsEngine(nil), "other")

        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "kokoro.zf_001"), "local_kokoro")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "system.com.apple.voice.compact.zh-CN.Tingting"), "system")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "cloud.openai.alloy"), "openai")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "cloud.elevenlabs.rachel"), "elevenlabs")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "cloud.edge.zh-CN-XiaoxiaoNeural"), "edge")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "cloud.azure.zh-CN-YunxiNeural"), "azure")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "cloud.local.myvoice"), "custom")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "actor.vivian"), "custom")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: "clone.my-secret-voice"), "other")
        XCTAssertEqual(AirTraffic.ttsEngine(forVoiceID: nil), "other")
    }

    func testNormalizeTtsSurfaceAndAudioFeatureKind() {
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("reader"), "reader")
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("pdf"), "reader")
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("podcast"), "podcast")
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("studio"), "podcast")
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("audiobook"), "audiobook")
        XCTAssertEqual(AirTraffic.normalizeTtsSurface("something-else"), "other")

        let validKinds = [
            "audiobook_play",
            "audiobook_align",
            "podcast_added",
            "podcast_play",
            "podcast_transcribe",
        ]
        for kind in validKinds {
            XCTAssertEqual(AirTraffic.normalizeAudioFeatureKind(kind), kind)
        }
        XCTAssertNil(AirTraffic.normalizeAudioFeatureKind("unknown_feature"))
        XCTAssertNil(AirTraffic.normalizeAudioFeatureKind(""))
        XCTAssertNil(AirTraffic.normalizeAudioFeatureKind(nil))
    }

    // MARK: - Event Payloads, Clamping, Dedupe, Opt-Out & Privacy Audit

    @MainActor
    func testFeedbackSubmittedClamping() {
        let sink = MockAirTrafficSink()
        AirTraffic.resetForTest(enabled: true, sink: sink)

        AirTraffic.trackFeedbackSubmitted(imageCount: -5, includeDeviceInfo: false)
        AirTraffic.trackFeedbackSubmitted(imageCount: 0, includeDeviceInfo: true)
        AirTraffic.trackFeedbackSubmitted(imageCount: 2, includeDeviceInfo: true)
        AirTraffic.trackFeedbackSubmitted(imageCount: 4, includeDeviceInfo: false)
        AirTraffic.trackFeedbackSubmitted(imageCount: 9, includeDeviceInfo: true)

        XCTAssertEqual(sink.events.count, 5)
        let expected: [(Bool, Int, Bool)] = [
            (false, 0, false),
            (false, 0, true),
            (true, 2, true),
            (true, 4, false),
            (true, 4, true),
        ]
        for (index, exp) in expected.enumerated() {
            let e = sink.events[index]
            XCTAssertEqual(e.name, "feedback_submitted")
            XCTAssertEqual(e.properties["has_images"] as? Bool, exp.0)
            XCTAssertEqual(e.properties["image_count"] as? Int, exp.1)
            XCTAssertEqual(e.properties["include_device_info"] as? Bool, exp.2)
            XCTAssertEqual(e.properties["platform"] as? String, AirTraffic.platform)
        }
    }

    @MainActor
    func testScreenDeduplication() {
        let sink = MockAirTrafficSink()
        AirTraffic.resetForTest(enabled: true, sink: sink)

        AirTraffic.screen("Shelf")
        AirTraffic.screen("Shelf")
        AirTraffic.screen("  Shelf  ")
        AirTraffic.screen("")
        AirTraffic.screen("   ")
        AirTraffic.screen("Reader")
        AirTraffic.screen("Reader")
        AirTraffic.screen("Shelf")

        XCTAssertEqual(sink.screens.map(\.name), ["Shelf", "Reader", "Shelf"])
        for recorded in sink.screens {
            XCTAssertEqual(Set(recorded.properties.keys), ["platform"])
            XCTAssertEqual(recorded.properties["platform"] as? String, AirTraffic.platform)
        }
    }

    @MainActor
    func testOptOutAndReEnable() {
        let sink = MockAirTrafficSink()
        var persisted: [Bool] = []
        AirTraffic.resetForTest(enabled: true, sink: sink) { persisted.append($0) }

        AirTraffic.screen("Shelf")
        XCTAssertEqual(sink.screens.count, 1)

        AirTraffic.setEnabled(false)
        XCTAssertFalse(AirTraffic.isEnabled)
        XCTAssertEqual(sink.optOutCount, 1)
        XCTAssertEqual(persisted, [false])

        // Suppressed while opted out.
        AirTraffic.screen("Reader")
        AirTraffic.trackBookImported(format: "epub", source: "file_picker")
        AirTraffic.trackReadingOpened(format: "epub", paperTheme: "kami")
        AirTraffic.trackTtsStarted(engine: "kokoro", surface: "reader")
        AirTraffic.trackAudioFeatureUsed(kind: "audiobook_play")
        AirTraffic.trackFeedbackSubmitted(imageCount: 1, includeDeviceInfo: true)
        XCTAssertEqual(sink.screens.count, 1)
        XCTAssertTrue(sink.events.isEmpty)

        // Re-enabling calls optIn and resets lastScreen so the same screen can be recorded again.
        AirTraffic.setEnabled(true)
        XCTAssertTrue(AirTraffic.isEnabled)
        XCTAssertEqual(sink.optInCount, 1)
        XCTAssertEqual(persisted, [false, true])

        AirTraffic.screen("Shelf")
        AirTraffic.trackReadingOpened(format: "pdf", paperTheme: "dark")
        XCTAssertEqual(sink.screens.map(\.name), ["Shelf", "Shelf"])
        XCTAssertEqual(sink.events.map(\.name), ["reading_opened"])
    }

    @MainActor
    func testAllEventsContainOnlyClosedEnumKeysAndZeroFreeText() {
        let sink = MockAirTrafficSink()
        AirTraffic.resetForTest(enabled: true, sink: sink)

        AirTraffic.trackBookImported(format: "My Secret Book.epub", source: "https://private-opds.local/feed")
        AirTraffic.trackReadingOpened(format: "azw3", paperTheme: "Custom Private Theme")
        AirTraffic.trackTtsStarted(engine: "elevenlabs", surface: "reader")
        AirTraffic.trackAudioFeatureUsed(kind: "podcast_transcribe")
        AirTraffic.trackAudioFeatureUsed(kind: "invalid_free_text_kind")
        AirTraffic.trackFeedbackSubmitted(imageCount: 2, includeDeviceInfo: true)
        AirTraffic.screen("Notes")

        let allowedKeys: [String: Set<String>] = [
            "book_imported": ["format", "source", "platform"],
            "reading_opened": ["format", "paper_theme", "platform"],
            "tts_started": ["engine", "surface", "platform"],
            "audio_feature_used": ["kind", "platform"],
            "feedback_submitted": ["has_images", "image_count", "include_device_info", "platform"],
        ]

        XCTAssertEqual(sink.events.count, 5)
        for event in sink.events {
            XCTAssertEqual(Set(event.properties.keys), allowedKeys[event.name], "Unexpected keys for \(event.name)")
            for (k, v) in event.properties {
                let s = String(describing: v)
                XCTAssertFalse(s.contains("Secret"), "Free text leaked in \(event.name).\(k)")
                XCTAssertFalse(s.contains("http"), "URL leaked in \(event.name).\(k)")
                XCTAssertFalse(s.contains("Private"), "Custom name leaked in \(event.name).\(k)")
            }
        }
        XCTAssertEqual(sink.screens.map(\.name), ["Notes"])
        XCTAssertEqual(Set(sink.screens[0].properties.keys), ["platform"])
    }
}

@MainActor
struct DramaNarratorTests {
    @Test func `canonical voice preference stays aligned across settings and reader`() throws {
        let suite = "app.yuyue.tests.voice-pref-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(Player.canonicalLanguage("zh-Hans") == "zh")
        #expect(Player.canonicalLanguage("zh_CN") == "zh")
        #expect(Player.canonicalLanguage("zh-Hant") == "zh")
        #expect(Player.canonicalLanguage("zh-HK") == "yue")
        #expect(Player.canonicalLanguage("en-US") == "en")
        #expect(Player.canonicalLanguage("en-GB") == "en")
        #expect(Player.canonicalLanguage("ja-JP") == "ja")

        Player.saveVoicePreference("kokoro.zm_010", for: "zh", notify: false, defaults: defaults)
        #expect(Player.savedVoiceID(for: "zh-Hans", defaults: defaults) == "kokoro.zm_010")
        #expect(Player.savedVoiceID(for: "zh-CN", defaults: defaults) == "kokoro.zm_010")
        #expect(Player.savedVoiceID(for: "zh", defaults: defaults) == "kokoro.zm_010")
        #expect(Player.savedVoiceID(for: "zh-HK", defaults: defaults) == nil)

        // Saving via a regional tag writes canonically under `player.voice.zh`.
        Player.saveVoicePreference("cloud.edge.zh-CN-XiaoxiaoNeural", for: "zh-Hans", notify: false, defaults: defaults)
        #expect(defaults.string(forKey: "player.voice.zh") == "cloud.edge.zh-CN-XiaoxiaoNeural")
        #expect(Player.savedVoiceID(for: "zh", defaults: defaults) == "cloud.edge.zh-CN-XiaoxiaoNeural")

        // Clearing removes the canonical key.
        Player.saveVoicePreference(nil, for: "zh-Hans", notify: false, defaults: defaults)
        #expect(Player.savedVoiceID(for: "zh-Hans", defaults: defaults) == nil)
        #expect(Player.savedVoiceID(for: "zh", defaults: defaults) == nil)
    }

    @Test func `default edge troupe provides balanced male and female voices`() {
        let zh = CastScriptWorker.defaultEdgeZhSlots
        #expect(zh.contains { $0.gender == .m })
        #expect(zh.contains { $0.gender == .f })
        #expect(zh.count >= 6)
    }

    @Test func `auto attribution predicate gates dialogue, completion, failure cooldown, and auth block`() {
        #expect(CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: false, authBlocked: false))
        #expect(CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 1, totalChunks: 2, alreadyFailed: false, authBlocked: false))
        #expect(!CastScriptWorker.shouldAutoAttribute(hasDialogue: false, doneChunks: 0, totalChunks: 1, alreadyFailed: false, authBlocked: false))
        #expect(!CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 2, totalChunks: 2, alreadyFailed: false, authBlocked: false))
        #expect(!CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 0, alreadyFailed: false, authBlocked: false))
        #expect(!CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: true, authBlocked: false))
        #expect(!CastScriptWorker.shouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: false, authBlocked: true))
    }

    @Test func `cast edit ops support rename, age, persona, bubble side, and skipSpeechTags round-trip`() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "yuyue-cast-ops-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt = dir.appending(path: "sample.txt")
        try "红楼选段\n\n第一回\n\n宝玉道：“你来了。”黛玉笑道：“早来了。”\n".write(to: txt, atomically: true, encoding: .utf8)

        let core = try YuyueCore.open(dataDir: dir.appending(path: "lib").path, deviceName: "TestMac", platform: "macos")
        let book = try core.importBook(path: txt.path)
        let detail = try core.book(id: book.id)
        let sec = UInt32((0 ..< detail.sections.count).first { s in
            ((try? core.castSectionStatus(bookId: book.id, section: UInt32(s)).hasDialogue) ?? false)
        } ?? 0)

        let cfg = CastConfig(
            enabled: true,
            mode: .troupe,
            troupePreset: "cloud_director",
            narratorVoice: "cloud.edge.zh-CN-YunxiNeural",
            dialogueVoice: nil,
            skipSpeechTags: true
        )
        try core.castSetConfig(bookId: book.id, config: cfg)
        let reloadedCfg = try core.castConfig(bookId: book.id)
        #expect(reloadedCfg.skipSpeechTags == true)

        _ = try core.castSetLineSpeaker(bookId: book.id, section: sec, quoteIndex: 0, pick: .newCharacter(name: "宝二爷", gender: .m))
        let chars0 = try core.castCharacters(bookId: book.id, uptoSection: sec)
        let c1 = try #require(chars0.first(where: { $0.name == "宝二爷" }))

        try core.castEditCharacter(bookId: book.id, op: .rename(charId: c1.id, name: "贾宝玉"))
        try core.castEditCharacter(bookId: book.id, op: .setAge(charId: c1.id, age: .teen))
        try core.castEditCharacter(bookId: book.id, op: .setPersona(charId: c1.id, persona: "清朗少年"))
        try core.castEditCharacter(bookId: book.id, op: .setBubbleRight(charId: c1.id, right: true))

        let chars1 = try core.castCharacters(bookId: book.id, uptoSection: sec)
        let updated = try #require(chars1.first(where: { $0.id == c1.id }))
        #expect(updated.name == "贾宝玉")
        #expect(updated.aliases.contains("宝二爷"))
        #expect(updated.age == .teen)
        #expect(updated.voicePersona == "清朗少年")
        #expect(updated.bubbleRight == true)

        let plan = try core.castSectionPlan(
            bookId: book.id,
            section: sec,
            voices: CastScriptWorker.defaultEdgeZhSlots,
            defaultNarratorVoice: "cloud.edge.zh-CN-YunxiNeural"
        )
        #expect(plan.contains { $0.roleId == c1.id && $0.text.contains("你来了") })
        #expect(!plan.contains { !$0.isDialogue && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == "宝玉道：" })
    }

    @Test func `voice acting preserves direction and structured mood without losing cues`() {
        let va = VoiceActing(
            direction: "压低声音，带着克制的冷笑",
            mood: .mocking,
            utteranceKind: .innerThought,
            voicePersona: "少年男声、清朗微冷",
            prevContext: "他微微抬眼。"
        )
        let mapped = CloudVoice.Acting.from(va)
        #expect(mapped != nil)
        #expect(mapped?.direction == "压低声音，带着克制的冷笑")
        #expect(mapped?.instruction.contains("压低声音，带着克制的冷笑") == true)
        #expect(mapped?.instruction.contains("内心独白") == true)
        #expect(mapped?.instruction.contains("少年男声") == true)
        #expect(mapped?.emotion == "disgusted")
        #expect(mapped?.head == "[sarcastically] ")
    }

    #if os(macOS)
    @Test func `macOS theatre worker compiles and mixes scene clips through core`() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "yuyue-theatre-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt = dir.appending(path: "sample.txt")
        try "夜雨听剑\n\n第一章 夜雨\n\n窗外暴雨如注。少年低声道：“别出声。”\n".write(to: txt, atomically: true, encoding: .utf8)

        let core = try YuyueCore.open(dataDir: dir.appending(path: "lib").path, deviceName: "TestMac", platform: "macos")
        let book = try core.importBook(path: txt.path)
        let detail = try core.book(id: book.id)
        let sec = UInt32((0 ..< detail.sections.count).first { s in
            ((try? core.sentences(bookId: book.id, section: UInt32(s))) ?? []).isEmpty == false
        } ?? 0)

        let prompt = try #require(try core.theatreScriptPartPrompt(
            bookId: book.id,
            section: sec,
            partIndex: 0,
            engine: .gemini38Multi,
            directorNote: nil
        ))
        #expect(prompt.systemPrompt.contains("统一声学空间"))
        #expect(prompt.partIndex == 0)
        #expect(prompt.totalParts >= 1)

        let json = """
        {"scenes":[{"title":"夜雨","acoustic_space":"木质客栈，窗外暴雨","ambience_cue":"细雨敲窗","bgm_cue":"古琴铺底","speakers":[{"id":"narrator","name":"旁白","gender":"M","age":"middle","voice_persona":"沉稳叙事"},{"id":"s1","name":"少年","gender":"M","age":"teen","voice_persona":"清亮紧张"}],"events":[{"kind":"narration","speaker_id":"narrator","text":"窗外暴雨如注。","direction":"沉静","mood":"calm","source_sentence":0},{"kind":"dialogue","speaker_id":"s1","text":"别出声。","direction":"贴耳压低","mood":"whisper","source_sentence":1}]}]}
        """
        let ep = try core.theatreApplyScriptPart(
            bookId: book.id,
            section: sec,
            partIndex: 0,
            engine: .gemini38Multi,
            llmOutput: json,
            voices: CastScriptWorker.defaultEdgeZhSlots,
            defaultNarratorVoice: "cloud.edge.zh-CN-YunxiNeural"
        )
        #expect(ep.scenes.count == 1)
        let editedSp = try core.theatreUpdateSceneSpeaker(
            bookId: book.id,
            section: sec,
            sceneIndex: 0,
            speakerId: "s1",
            voiceId: "cloned.hero01",
            voiceCardId: nil
        )
        #expect(editedSp.scenes[0].speakers[1].voiceId == "cloned.hero01")
        #expect(editedSp.scenes[0].speakers[1].voiceCardId == "cloned.hero01")

        let editedCues = try core.theatreUpdateSceneCues(
            bookId: book.id,
            section: sec,
            sceneIndex: 0,
            acousticSpace: "木质客栈，雨声渐歇",
            ambienceCue: "屋檐滴水",
            bgmCue: nil
        )
        #expect(editedCues.scenes[0].bgmCue == nil)

        let resolved = try core.theatreResolveVoices(
            bookId: book.id,
            section: sec,
            voices: CastScriptWorker.defaultEdgeZhSlots,
            defaultNarratorVoice: "cloud.edge.zh-CN-YunxiNeural"
        )
        #expect(resolved.scenes[0].speakers[1].voiceId == "cloned.hero01")

        let episodes = try core.theatreListEpisodes(bookId: book.id)
        #expect(episodes.count == 1)

        let compiled = try core.theatreCompileScene(bookId: book.id, section: sec, sceneIndex: 0, engine: .gemini38Multi)
        #expect(compiled.jsonBody.contains("multiSpeakerVoiceConfig"))
        #expect(compiled.lines.count == 2)

        let mixed = core.theatreMixScenePcm(
            clips: [
                TheatreMixClip(eventIndex: 0, kind: .narration, samples: [Float](repeating: 0.1, count: 4800), rate: 24_000, pauseAfterMs: 120, overlapPrevMs: 0, sourceSentence: 0),
                TheatreMixClip(eventIndex: 1, kind: .dialogue, samples: [Float](repeating: 0.1, count: 4800), rate: 24_000, pauseAfterMs: 0, overlapPrevMs: 0, sourceSentence: 1),
            ],
            targetRate: 24_000
        )
        #expect(mixed.durationMs > 300)
        #expect(mixed.timings.count == 2)
    }
    #endif
}
