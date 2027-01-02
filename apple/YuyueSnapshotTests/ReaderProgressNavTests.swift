import Foundation
import Testing
import YuyueCore
@testable import Yuyue

struct ReaderProgressNavTests {
    @Test func `resolvePosition weights counted linear text sections accurately`() throws {
        let sections: [ReaderProgressNav.SectionSpan] = [
            .init(index: 0, units: 500, sentences: 10, isCounted: false), // cover / boilerplate
            .init(index: 1, units: 1000, sentences: 20, isCounted: true),
            .init(index: 2, units: 3000, sentences: 60, isCounted: true),
            .init(index: 3, units: 200, sentences: 5, isCounted: false),  // colophon
        ]

        let start = try #require(ReaderProgressNav.resolvePosition(fraction: 0.0, sections: sections))
        #expect(start.section == 1)
        #expect(start.sentence == 0)

        let clampedLow = try #require(ReaderProgressNav.resolvePosition(fraction: -0.2, sections: sections))
        #expect(clampedLow.section == 1)
        #expect(clampedLow.sentence == 0)

        // 25% of 4000 counted units = 1000 -> boundary at end of section 1
        let quarter = try #require(ReaderProgressNav.resolvePosition(fraction: 0.25, sections: sections))
        #expect(quarter.section == 1)
        #expect(quarter.sentence == 19)

        // 62.5% of 4000 counted units = 2500 -> halfway through section 2 (1500/3000 -> sentence 30)
        let midSecond = try #require(ReaderProgressNav.resolvePosition(fraction: 0.625, sections: sections))
        #expect(midSecond.section == 2)
        #expect(midSecond.sentence == 30)

        let end = try #require(ReaderProgressNav.resolvePosition(fraction: 1.0, sections: sections))
        #expect(end.section == 2)
        #expect(end.sentence == 59)

        let clampedHigh = try #require(ReaderProgressNav.resolvePosition(fraction: 1.5, sections: sections))
        #expect(clampedHigh.section == 2)
        #expect(clampedHigh.sentence == 59)
    }

    @Test func `resolvePosition handles empty and zero-unit fallbacks safely`() throws {
        #expect(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: []) == nil)

        let zeroUnits: [ReaderProgressNav.SectionSpan] = [
            .init(index: 0, units: 0, sentences: 0, isCounted: true),
            .init(index: 1, units: 0, sentences: 0, isCounted: true),
            .init(index: 2, units: 0, sentences: 0, isCounted: true),
            .init(index: 3, units: 0, sentences: 0, isCounted: true),
        ]
        let mid = try #require(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: zeroUnits))
        #expect(mid.section == 2)
        #expect(mid.sentence == 0)

        let uncountedOnly: [ReaderProgressNav.SectionSpan] = [
            .init(index: 4, units: 100, sentences: 3, isCounted: false),
        ]
        let fallback = try #require(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: uncountedOnly))
        #expect(fallback.section == 4)
        #expect(fallback.sentence == 0)
    }

    @Test func `buildSegments preserves short books and coalesces long books to 24 segments`() {
        let empty = ReaderProgressNav.buildSegments(chapters: [])
        #expect(empty.count == 1)
        #expect(empty[0].startFraction == 0)
        #expect(empty[0].endFraction == 1)

        let shortChapters = (0 ..< 12).map { i in
            ReaderProgressNav.ChapterSpan(
                id: i,
                title: "第\(i + 1)章",
                startFraction: Double(i) / 12.0,
                endFraction: Double(i + 1) / 12.0
            )
        }
        let shortSegs = ReaderProgressNav.buildSegments(chapters: shortChapters)
        #expect(shortSegs.count == 12)
        #expect(abs(shortSegs[0].fillRatio(at: 1.0 / 24.0) - 0.5) < 0.001)
        #expect(shortSegs[0].fillRatio(at: 0.5) == 1.0)
        #expect(shortSegs[11].fillRatio(at: 0.5) == 0.0)

        let longChapters = (0 ..< 120).map { i in
            ReaderProgressNav.ChapterSpan(
                id: i,
                title: "第\(i + 1)章",
                startFraction: Double(i) / 120.0,
                endFraction: Double(i + 1) / 120.0
            )
        }
        let longSegs = ReaderProgressNav.buildSegments(chapters: longChapters)
        #expect(longSegs.count == ReaderProgressNav.maxVisualSegments)
        #expect(longSegs.first?.startFraction == 0.0)
        #expect(longSegs.last?.endFraction == 1.0)
        for i in 1 ..< longSegs.count {
            #expect(longSegs[i].startFraction >= longSegs[i - 1].startFraction)
            #expect(longSegs[i].endFraction >= longSegs[i].startFraction)
        }
    }

    @Test func `parseJump handles pages percentages chapters full-width digits and validation errors`() {
        #expect(ReaderProgressNav.parseJump("   ", unit: .page, totalPages: 360, chapterCount: 12) == .empty)

        // Page parsing (half-width & full-width)
        let p1 = ReaderProgressNav.parseJump("1", unit: .page, totalPages: 360, chapterCount: 12)
        #expect(p1 == .page(1, fraction: 0.0))

        let p360 = ReaderProgressNav.parseJump("３６０", unit: .page, totalPages: 360, chapterCount: 12)
        #expect(p360 == .page(360, fraction: 1.0))

        #expect(ReaderProgressNav.parseJump("0", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.pageOutOfRange(maxPages: 360)))
        #expect(ReaderProgressNav.parseJump("361", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.pageOutOfRange(maxPages: 360)))

        // Percent parsing (explicit % in page mode, bare number in percent mode, full-width)
        #expect(ReaderProgressNav.parseJump("45%", unit: .page, totalPages: 360, chapterCount: 12) == .percent(45, fraction: 0.45))
        #expect(ReaderProgressNav.parseJump("４５％", unit: .page, totalPages: 360, chapterCount: 12) == .percent(45, fraction: 0.45))
        #expect(ReaderProgressNav.parseJump("50", unit: .percent, totalPages: 360, chapterCount: 12) == .percent(50, fraction: 0.5))
        #expect(ReaderProgressNav.parseJump("101%", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.percentOutOfRange))
        #expect(ReaderProgressNav.parseJump("-5", unit: .percent, totalPages: 360, chapterCount: 12) == .invalid(.percentOutOfRange))

        // Chapter parsing
        #expect(ReaderProgressNav.parseJump("第8章", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 7))
        #expect(ReaderProgressNav.parseJump("第 12 回", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 11))
        #expect(ReaderProgressNav.parseJump("第８章", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 7))
        #expect(ReaderProgressNav.parseJump("ch 3", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 2))
        #expect(ReaderProgressNav.parseJump("Chapter 12", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 11))
        #expect(ReaderProgressNav.parseJump("第13章", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.chapterOutOfRange(maxChapters: 12)))
        #expect(ReaderProgressNav.parseJump("第0章", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.chapterOutOfRange(maxChapters: 12)))

        // Invalid syntax
        #expect(ReaderProgressNav.parseJump("hello", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.invalidFormat))
    }

    @Test func `estimated pages and return direction remain consistent at boundaries`() {
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 0, unitsPerPage: nil) == 1)
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 900, unitsPerPage: nil) == 2)
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 1000, unitsPerPage: 250) == 4)

        #expect(ReaderProgressNav.estimatedPage(at: 0.0, totalPages: 360) == 1)
        #expect(ReaderProgressNav.estimatedPage(at: 1.0, totalPages: 360) == 360)
        #expect(ReaderProgressNav.estimatedPage(at: 0.5, totalPages: 1) == 1)

        #expect(ReaderProgressNav.returnDirection(originFraction: 0.2, currentFraction: 0.6) == .up)
        #expect(ReaderProgressNav.returnDirection(originFraction: 0.5, currentFraction: 0.5) == .up)
        #expect(ReaderProgressNav.returnDirection(originFraction: 0.8, currentFraction: 0.3) == .down)
    }

    @Test func `core bookPageEstimate stays steady across covers and short chapters`() {
        let onNormal = bookPageEstimate(
            totalUnits: 146_000,
            bookFraction: 0.35,
            totalReadMinutes: 480,
            fontSize: 18,
            lineHeight: 1.9,
            viewportWidth: 390,
            viewportHeight: 844,
            sideMargin: 24,
            columns: 1,
            samples: [
                SectionPageSample(units: 6_300, pageCount: 15),
                SectionPageSample(units: 8_400, pageCount: 20),
            ]
        )
        let onShort = bookPageEstimate(
            totalUnits: 146_000,
            bookFraction: 0.36,
            totalReadMinutes: 480,
            fontSize: 18,
            lineHeight: 1.9,
            viewportWidth: 390,
            viewportHeight: 844,
            sideMargin: 24,
            columns: 1,
            samples: [
                SectionPageSample(units: 6_300, pageCount: 15),
                SectionPageSample(units: 8_400, pageCount: 20),
                SectionPageSample(units: 95, pageCount: 1),
            ]
        )
        #expect(onNormal.totalPages == onShort.totalPages)
        #expect(onShort.currentPage >= onNormal.currentPage)
        #expect(onNormal.remainingMinutes > 0)

        #expect(ReaderFooterMode.of("invalid") == .bookPage)
        #expect(ReaderFooterMode.bookPage.next == .chapterRemain)
        #expect(ReaderFooterMode.chapterRemain.next == .bookRemain)
        #expect(ReaderFooterMode.bookRemain.next == .bookPage)
    }

    @MainActor @Test func `Chapters rows preserve permanent read state via furthestSection and furthestProgress`() {
        let summary = BookSummary(
            id: "b1",
            title: "Test",
            authors: [],
            language: "zh",
            format: .epub,
            coverPath: nil,
            addedAt: 0,
            openedAt: 100,
            finishedAt: nil,
            progress: 0.1,
            status: .reading,
            collections: [],
            readMinutes: 60,
            listenMinutes: 60,
            available: true,
            page: 0,
            record: false,
            rating: nil,
            comment: nil,
            tags: [],
            startedAt: nil,
            furthestProgress: 0.99
        )
        let sections = (0..<3).map { i in
            SectionSummary(
                title: "第 \(i + 1) 章",
                kind: .text,
                linear: true,
                continued: false,
                lang: "zh",
                sentences: 20,
                units: 1000,
                pages: 0
            )
        }
        let toc = (0..<3).map { i in
            TocItem(title: "第 \(i + 1) 章", depth: 0, section: UInt32(i), anchor: nil, sentence: nil)
        }
        let detail = BookDetail(summary: summary, start: 0, sections: sections, toc: toc, vertical: false)

        // User flipped back to section 0 after having read through the end (furthestSection = 2, furthestProgress = 0.99).
        let rows = Chapters.rows(detail, at: Position(section: 0, sentence: 2), furthestSection: 2, furthestProgress: 0.99)
        #expect(rows.count == 3)
        if case .current = rows[0].state {
            // Expected: currently viewing chapter 1
        } else {
            Issue.record("Expected chapter 0 to be .current")
        }
        #expect(rows[1].state == .read)
        #expect(rows[2].state == .read)
        #expect(summary.displayedProgress == 0.99)
    }

    @Test func `Custom TTS advanced params signature and Edge multilingual fallback`() {
        let def = CloudVoice.LocalAdvancedParams()
        #expect(def.isDefault)
        #expect(def.cacheSignature.isEmpty)

        var custom = def
        custom.responseFormat = .mp3
        custom.languageMode = .custom
        custom.customLanguage = "ja"
        custom.extraBodyJSON = #"{"speed": 1.1}"#
        #expect(!custom.isDefault)
        #expect(!custom.cacheSignature.isEmpty)
        #expect(custom.cacheSignature == custom.cacheSignature)
        #expect(CloudVoice.parseJSONObject(custom.extraBodyJSON) != nil)
        #expect(CloudVoice.parseJSONObject("not-json") == nil)
        #expect(CloudVoice.parseJSONObject("[1, 2]") == nil)

        for lang in ["de-DE", "es-ES", "ko-KR", "it-IT", "pt-BR", "ru-RU", "fr-CA"] {
            #expect(CloudVoice.edgeVoices.contains { $0.lang == lang })
        }

        let wav = ChapterAudioExporter.wrapWaveHeader(pcm16: Data(repeating: 0, count: 16), sampleRate: 48_000, channels: 1)
        #expect(wav.count == 60)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        #expect(ChapterAudioExporter.exportFileBase(bookTitle: "Book: A/B", chapterTitle: "Ch? 1", section: 0) == "Book A B - Ch 1")
    }

    @MainActor @Test func `Tiered cloud TTS custom params, protected keys, and cache invalidation`() {
        // Tier classification: 9 paid cloud providers support Tier 2; Fish & Tier 3 do not.
        let tier2: [CloudVoice.Provider] = [.openai, .minimax, .dashscope, .volcengine, .siliconflow, .elevenlabs, .gemini, .moss, .xiaomi]
        for p in tier2 {
            #expect(p.supportsCloudCustomAndAdvanced)
        }
        for p in [CloudVoice.Provider.fish, .edge, .free, .azure, .deepgram, .local, .voicestudio, .voicebox, .mlxaudio, .speaches] {
            #expect(!p.supportsCloudCustomAndAdvanced)
        }

        // Model override + merged instructions + protected keys in extra JSON.
        var params = CloudVoice.LocalAdvancedParams()
        params.modelOverride = "gpt-4o-mini-tts-2025-12-15"
        params.defaultInstructions = "温和克制"
        params.extraBodyJSON = #"{"speed": 1.15, "input": "hijack", "voice": "hijack"}"#
        #expect(!params.isDefault)

        let acting = CloudVoice.Acting(instruction: "轻声低语", head: "", tail: "", style: nil, degree: 1)
        var openAIBody: [String: Any] = ["voice": "alloy", "input": "Hello", "response_format": "mp3"]
        CloudVoice.applyCloudAdvancedParams(
            for: .openai,
            body: &openAIBody,
            params: params,
            acting: acting,
            fallbackModel: "gpt-4o-mini-tts",
            applyInstructionsKey: "instructions"
        )
        #expect(openAIBody["model"] as? String == "gpt-4o-mini-tts-2025-12-15")
        #expect(openAIBody["instructions"] as? String == "温和克制; 轻声低语")
        #expect(openAIBody["speed"] as? Double == 1.15)
        #expect(openAIBody["input"] as? String == "Hello")
        #expect(openAIBody["voice"] as? String == "alloy")

        // ElevenLabs uses `model_id` and protects `text`.
        var elevenParams = CloudVoice.LocalAdvancedParams()
        elevenParams.modelOverride = "eleven_multilingual_v2"
        elevenParams.extraBodyJSON = #"{"text": "hijack", "voice_settings": {"stability": 0.4}}"#
        var elevenBody: [String: Any] = ["text": "Original"]
        CloudVoice.applyCloudAdvancedParams(
            for: .elevenlabs,
            body: &elevenBody,
            params: elevenParams,
            fallbackModel: "eleven_flash_v2_5",
            modelKey: "model_id"
        )
        #expect(elevenBody["model_id"] as? String == "eleven_multilingual_v2")
        #expect(elevenBody["text"] as? String == "Original")
        #expect((elevenBody["voice_settings"] as? [String: Any])?["stability"] as? Double == 0.4)

        // MiniMax protects `text`, `stream`, `output_format`.
        var mmParams = CloudVoice.LocalAdvancedParams()
        mmParams.extraBodyJSON = #"{"text": "x", "stream": true, "output_format": "url", "language_boost": "Japanese"}"#
        var mmBody: [String: Any] = ["text": "你好", "stream": false, "output_format": "hex"]
        CloudVoice.applyCloudAdvancedParams(for: .minimax, body: &mmBody, params: mmParams, fallbackModel: "speech-2.8-hd")
        #expect(mmBody["model"] as? String == "speech-2.8-hd")
        #expect(mmBody["text"] as? String == "你好")
        #expect(mmBody["stream"] as? Bool == false)
        #expect(mmBody["output_format"] as? String == "hex")
        #expect(mmBody["language_boost"] as? String == "Japanese")

        // Cache signature & modelCacheTag invalidation for Tier 2 vs Tier 3.
        let defaultTag = CloudVoice.modelCacheTag(for: .openai, params: CloudVoice.LocalAdvancedParams())
        let overriddenTag = CloudVoice.modelCacheTag(for: .openai, params: params)
        var params2 = params
        params2.modelOverride = "tts-1-hd"
        let overriddenTag2 = CloudVoice.modelCacheTag(for: .openai, params: params2)
        #expect(defaultTag.isEmpty)
        #expect(!overriddenTag.isEmpty)
        #expect(overriddenTag != overriddenTag2)
        #expect(CloudVoice.modelCacheTag(for: .edge, params: params).isEmpty)

        // Custom headers parser used by LocalVoiceProbe.
        let parsedHeaders = CloudVoice.parseCustomHeaders(#"{" X-API-Key ": "secret", "X-Num": 42}"#)
        #expect(parsedHeaders["X-API-Key"] == "secret")
        #expect(parsedHeaders["X-Num"] == "42")
        #expect(CloudVoice.parseCustomHeaders("invalid").isEmpty)

        // Protected keys across remaining Tier 2 cloud providers.
        #expect(CloudVoice.protectedExtraBodyKeys(for: .dashscope) == ["input"])
        #expect(CloudVoice.protectedExtraBodyKeys(for: .gemini) == ["contents"])
        #expect(CloudVoice.protectedExtraBodyKeys(for: .xiaomi) == ["messages", "audio"])
        #expect(CloudVoice.protectedExtraBodyKeys(for: .volcengine) == ["text", "app", "user"])
        #expect(CloudVoice.protectedExtraBodyKeys(for: .siliconflow) == ["input", "voice"])
        #expect(CloudVoice.protectedExtraBodyKeys(for: .moss) == ["input", "voice"])

        // Custom voice prepending & case-insensitive deduplication.
        let testProvider = CloudVoice.Provider.openai
        let savedRows = UserDefaults.standard.array(forKey: testProvider.customVoicesName)
        defer {
            if let savedRows {
                UserDefaults.standard.set(savedRows, forKey: testProvider.customVoicesName)
            } else {
                UserDefaults.standard.removeObject(forKey: testProvider.customVoicesName)
            }
        }
        CloudVoice.saveCustomVoice(for: testProvider, id: "ALLOY", name: "My Alloy", lang: "en")
        CloudVoice.saveCustomVoice(for: testProvider, id: "custom-pro", name: "Custom Pro", lang: "")
        let merged = CloudVoice.mergeCustomVoices(
            for: testProvider,
            base: [
                CloudVoice(provider: testProvider, voiceID: "alloy", name: "Alloy", language: nil),
                CloudVoice(provider: testProvider, voiceID: "nova", name: "Nova", language: nil),
            ]
        )
        #expect(merged.map(\.voiceID) == ["custom-pro", "ALLOY", "nova"])
        #expect(merged.first(where: { $0.voiceID == "ALLOY" })?.name == "My Alloy")
    }

    @MainActor @Test func `Advanced request param key-value inference, round-trip, and cURL/JSON import`() {
        // Auto type inference: boolean, integer, float, JSON object/array, string.
        let bTrue = CloudVoice.inferExtraParamValue("true", type: .auto)
        #expect(bTrue.jsonValue as? Bool == true)
        let bFalse = CloudVoice.inferExtraParamValue("FALSE", type: .auto)
        #expect(bFalse.jsonValue as? Bool == false)

        let intVal = CloudVoice.inferExtraParamValue("-42", type: .auto)
        #expect(intVal.jsonValue as? Int == -42)
        let dblVal = CloudVoice.inferExtraParamValue("1.25", type: .auto)
        #expect(dblVal.jsonValue as? Double == 1.25)

        let objVal = CloudVoice.inferExtraParamValue(#"{"stability": 0.5}"#, type: .auto)
        #expect(objVal.label == "JSON")
        #expect((objVal.jsonValue as? [String: Any])?["stability"] as? Double == 0.5)

        let arrVal = CloudVoice.inferExtraParamValue("[1, 2]", type: .auto)
        #expect(arrVal.label == "JSON")
        #expect((arrVal.jsonValue as? [Int]) == [1, 2])

        let strVal = CloudVoice.inferExtraParamValue("warm", type: .auto)
        #expect(strVal.jsonValue as? String == "warm")

        // Forced overrides.
        let forcedStr = CloudVoice.inferExtraParamValue("123", type: .string)
        #expect(forcedStr.jsonValue as? String == "123")
        let forcedBool = CloudVoice.inferExtraParamValue("1", type: .boolean)
        #expect(forcedBool.jsonValue as? Bool == true)
        let forcedNum = CloudVoice.inferExtraParamValue("0.8", type: .number)
        #expect(forcedNum.jsonValue as? Double == 0.8)

        // Extra param rows encode/parse lossless round-trip (including forced string `"123"`).
        let sourceRows = [
            CloudVoice.ExtraParamRow(key: "speed", value: "1.15", valueType: .auto),
            CloudVoice.ExtraParamRow(key: "normalize", value: "true", valueType: .auto),
            CloudVoice.ExtraParamRow(key: "tag", value: "123", valueType: .string),
            CloudVoice.ExtraParamRow(key: "nested", value: #"{"k":"v"}"#, valueType: .auto),
        ]
        let encodedExtra = CloudVoice.encodeExtraParamRows(sourceRows)
        let reparsedExtra = CloudVoice.parseExtraParamRows(from: encodedExtra)
        #expect(reparsedExtra != nil)
        #expect(reparsedExtra?.count == 4)
        #expect(reparsedExtra?.first(where: { $0.key == "tag" })?.valueType == .string)
        #expect(CloudVoice.encodeExtraParamRows(reparsedExtra ?? []) == encodedExtra)
        #expect(CloudVoice.parseExtraParamRows(from: "   ") == [])
        #expect(CloudVoice.parseExtraParamRows(from: "not json") == nil)
        #expect(CloudVoice.parseExtraParamRows(from: "[1, 2]") == nil)

        // Header rows round-trip.
        let headerRows = [
            CloudVoice.HeaderRow(key: "X-API-Key", value: "secret"),
            CloudVoice.HeaderRow(key: "X-Tenant", value: "reader"),
        ]
        let encodedHeaders = CloudVoice.encodeHeaderRows(headerRows)
        let reparsedHeaders = CloudVoice.parseHeaderRows(from: encodedHeaders)
        #expect(reparsedHeaders.map { "\($0.key)=\($0.value)" } == ["X-API-Key=secret", "X-Tenant=reader"])
        #expect(CloudVoice.encodeHeaderRows([]) == "")

        // cURL import: extracts custom headers (skipping Authorization/Content-Type), model, instructions, response_format, and non-protected extras.
        let curlSample = """
        curl -X POST https://tts.example.com/v1/audio/speech \\
          -H "Authorization: Bearer sk-secret" \\
          -H "Content-Type: application/json" \\
          -H "X-API-Key: custom-key-123" \\
          --data-raw '{"model":"tts-1-hd","voice":"alloy","input":"hello","instructions":"gentle","response_format":"mp3","speed":1.1}'
        """
        let localParsed = CloudVoice.parseCurlOrJson(curlSample, provider: .local)
        #expect(localParsed != nil)
        #expect(localParsed?.headers.count == 1)
        #expect(localParsed?.headers.first?.key == "X-API-Key")
        #expect(localParsed?.headers.first?.value == "custom-key-123")
        #expect(localParsed?.responseFormat == .mp3)
        #expect(localParsed?.modelOverride == "tts-1-hd")
        #expect(localParsed?.instructions == "gentle")
        #expect(localParsed?.extraRows.contains(where: { $0.key == "input" }) == false)
        #expect(localParsed?.extraRows.contains(where: { $0.key == "speed" && $0.value == "1.1" }) == true)

        let openAIParsed = CloudVoice.parseCurlOrJson(curlSample, provider: .openai)
        #expect(openAIParsed != nil)
        #expect(openAIParsed?.headers.isEmpty == true)
        #expect(openAIParsed?.responseFormat == nil)
        #expect(openAIParsed?.modelOverride == "tts-1-hd")
        #expect(openAIParsed?.instructions == "gentle")
        #expect(openAIParsed?.extraRows.contains(where: { $0.key == "input" || $0.key == "voice" }) == false)
        #expect(openAIParsed?.extraRows.contains(where: { $0.key == "speed" }) == true)

        // Bare JSON import for MiniMax filters protected keys (`text`, `stream`, `output_format`).
        let bareJSON = #"{"model":"speech-2.8-turbo","text":"hi","stream":true,"output_format":"hex","language_boost":"Japanese"}"#
        let miniMaxParsed = CloudVoice.parseCurlOrJson(bareJSON, provider: .minimax)
        #expect(miniMaxParsed != nil)
        #expect(miniMaxParsed?.modelOverride == "speech-2.8-turbo")
        #expect(miniMaxParsed?.instructions == nil)
        #expect(miniMaxParsed?.extraRows.map(\.key) == ["language_boost"])

        // Invalid input rejected cleanly.
        #expect(CloudVoice.parseCurlOrJson("not valid", provider: .openai) == nil)
        #expect(CloudVoice.parseCurlOrJson("[1, 2, 3]", provider: .openai) == nil)
        #expect(CloudVoice.parseCurlOrJson("curl https://example.com", provider: .local) == nil)

        // Model presets always start with defaultModel where populated.
        for p in [CloudVoice.Provider.openai, .minimax, .dashscope, .volcengine, .siliconflow, .elevenlabs, .gemini] {
            #expect(p.modelPresets.first == p.defaultModel)
        }
        #expect(CloudVoice.Provider.local.modelPresets.isEmpty)
    }
}
