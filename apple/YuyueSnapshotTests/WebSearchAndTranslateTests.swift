import Foundation
import Testing
import YuyueCore
@testable import Yuyue

struct WebSearchAndTranslateTests {
    @Test func webSearchBrandHashIsDeterministicAndUrlResolves() throws {
        let a = WebSearchBrandStyle.fnv1a("custom-engine-1")
        let b = WebSearchBrandStyle.fnv1a("custom-engine-1")
        #expect(a == b)
        #expect(a != WebSearchBrandStyle.fnv1a("custom-engine-2"))

        let url = try resolveWebSearchUrl(urlTemplate: "https://dict.eudic.net/dicts/en/@", query: "ephemeral")
        #expect(url == "https://dict.eudic.net/dicts/en/ephemeral")
        #expect(!webSearchPresets().isEmpty)
    }

    @Test func multiTranslateStructuredErrorAndBatchSupport() throws {
        #expect(!TranslateHttpClient.supportsNativeBatch(.microsoftEdge))
        #expect(TranslateHttpClient.supportsNativeBatch(.tencentTmt))
        #expect(TranslateHttpClient.supportsNativeBatch(.volcengineMt))
        #expect(TranslateHttpClient.supportsNativeBatch(.deepLFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.googleFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.bilibiliTranslate))
        #expect(!TranslateHttpClient.supportsNativeBatch(.myMemory))
        #expect(!TranslateHttpClient.supportsNativeBatch(.lingva))
        #expect(!TranslateHttpClient.supportsNativeBatch(.zhipuFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.siliconFlowFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.xiaomiMimo))
        #expect(!TranslateHttpClient.supportsNativeBatch(.baiduFanyi))
        #expect(!TranslateHttpClient.supportsNativeBatch(.customHttp))

        let parsed = TranslateParseResult(
            ok: false,
            translations: [],
            detectedLang: nil,
            phonetic: nil,
            dict: [],
            errorKind: .quotaExceeded,
            errorCode: "FailedOperation.NoFreeAmount",
            errorMessage: "Monthly free quota exhausted"
        )
        let msg = TranslateHttpClient.formatError(parsed, status: 200)
        #expect(msg.contains("Monthly free quota exhausted"))
        #expect(translateDetectTargetLang(text: "ephemeral", bookLang: "en", uiChinese: true, uiTraditional: false) == "zh-Hans")
        #expect(translateResolveTargetLang(text: "你好世界", bookLang: "zh", primaryTarget: "zh-Hans", secondaryTarget: "ja") == "ja")
        #expect(translateProviderPricing(kind: .xiaomiMimo).tier == .limitedFree)
        #expect(translateProviderPricing(kind: .zhipuFree).tier == .officialFree)
        #expect(translateProviderPricing(kind: .microsoftEdge).tier == .freeNoKey)
        let biliPricing = translateProviderPricing(kind: .bilibiliTranslate)
        #expect(biliPricing.tier == .freeNoKey)
        #expect(!biliPricing.needsKey)
        #expect(biliPricing.defaultModel == "Index-Translate-35B-A3B")
        let biliReq = try translateBuildRequest(
            provider: TranslateProviderConfig(
                id: "bilibili_translate",
                name: "bilibili 翻译",
                kind: .bilibiliTranslate,
                enabled: true,
                endpoint: "",
                httpMethod: "",
                headersJson: "",
                bodyTemplate: "",
                resultJsonPath: ""
            ),
            credentials: TranslateCredentials(apiKey: "", apiSecret: "", bearerToken: ""),
            texts: ["Hello world"],
            sourceLang: "en",
            targetLang: "zh-Hans",
            timestampSecs: 0
        )
        #expect(biliReq.url == "https://index-translate.bilibili.com/v1/chat/completions")
        #expect(biliReq.headers.contains { $0.name == "User-Agent" && $0.value == "Index-Translate-Client/1.0" })
        #expect(biliReq.body.contains("\"enable_thinking\":false"))
        #expect(translateSupportedLanguages().count >= 16)
        let bingHtml = #"var IG:"IGTEST"; data-iid="translator.5023" var params_AbusePreventionHelper = [1700000000000,"tok",3600000];"#
        let session = try translateParseEdgeAuthResponse(body: bingHtml, finalUrl: "https://cn.bing.com/translator")
        #expect(session.contains("cn.bing.com"))
    }

    @Test @MainActor func bilingualCacheSuffixIsolatesEngines() {
        #expect(MultiEngineTranslator.cacheSuffix(for: "auto") == "")
        #expect(MultiEngineTranslator.cacheSuffix(for: "microsoft_edge") == "-microsoft_edge")
        #expect(MultiEngineTranslator.cacheSuffix(for: "google_free") == "-google_free")
    }

    @Test @MainActor func webSearchUsesFaviconDiscoveryAndGenericFallbackWithoutHardcoding() {
        #expect(WebSearchBrandStyle.normalizedHost(for: "https://www.bing.com/search?q=%s") == "www.bing.com")
        #expect(WebSearchBrandStyle.normalizedHost(for: "https://dict.eudic.net/dicts/en/@") == "dict.eudic.net")

        let favUrls = webSearchFaviconUrls(urlTemplate: "https://zh.wikipedia.org/w/index.php?search={q}")
        #expect(favUrls == ["https://zh.wikipedia.org/apple-touch-icon.png", "https://zh.wikipedia.org/favicon.ico"])

        let html = #"<head><link rel="apple-touch-icon" sizes="180x180" href="/static/apple-touch/wikipedia.png"></head>"#
        #expect(webSearchExtractHtmlIcons(html: html, baseUrl: "https://zh.wikipedia.org/") == ["https://zh.wikipedia.org/static/apple-touch/wikipedia.png"])

        let wiki = WebSearchEngine(id: "wiki", name: "维基百科", urlTemplate: "https://zh.wikipedia.org/w/index.php?search={q}", scope: .all, enabled: true)
        #expect(WebSearchBrandStyle.style(for: wiki, dark: false).glyph == "维")

        let custom = WebSearchEngine(id: "custom-bing", name: "My Bing", urlTemplate: "https://www.bing.com/search?q=%s", scope: .all, enabled: true)
        #expect(WebSearchBrandStyle.style(for: custom, dark: false).glyph == "M")
    }

    @Test func markSelectionMatcherFindsExactAndOverlappingMarks() {
        let m1 = Mark(id: "m1", section: 0, start: TextPoint(sentence: 4, offset: 6), end: TextPoint(sentence: 4, offset: 7), text: "充", style: .blue, note: nil, at: 1, heard: false)
        let m2 = Mark(id: "m2", section: 0, start: TextPoint(sentence: 5, offset: 10), end: TextPoint(sentence: 5, offset: 17), text: "以便测试翻页与", style: .pink, note: nil, at: 2, heard: false)
        let other = Mark(id: "m3", section: 1, start: TextPoint(sentence: 4, offset: 6), end: TextPoint(sentence: 4, offset: 7), text: "充", style: .yellow, note: nil, at: 3, heard: false)
        let marks = [m1, m2, other]

        let exact = MarkSelectionMatcher.findMatch(in: marks, section: 0, start: TextPoint(sentence: 4, offset: 6), end: TextPoint(sentence: 4, offset: 7), selectedText: "充")
        #expect(exact.exactOrContained?.id == "m1")
        #expect(exact.overlapping?.id == "m1")

        let partial = MarkSelectionMatcher.findMatch(in: marks, section: 0, start: TextPoint(sentence: 5, offset: 8), end: TextPoint(sentence: 5, offset: 14), selectedText: "多页，以便测试")
        #expect(partial.exactOrContained == nil)
        #expect(partial.overlapping?.id == "m2")

        let adjacent = MarkSelectionMatcher.findMatch(in: marks, section: 0, start: TextPoint(sentence: 4, offset: 7), end: TextPoint(sentence: 4, offset: 9), selectedText: "文字")
        #expect(adjacent.exactOrContained == nil)
        #expect(adjacent.overlapping == nil)
    }

    @Test @MainActor func translatePrefsMigratesLegacyUserDefaultsToKeychainAndDeletes() {
        let providerID = "test-translate-cred-\(UUID().uuidString)"
        let keyName = "translate.cred.\(providerID).key"
        let secretName = "translate.cred.\(providerID).secret"
        defer {
            TranslatePrefs.deleteCredentials(for: providerID)
        }

        // Simulate legacy plaintext UserDefaults storage before migration.
        UserDefaults.standard.set("  legacy-api-key  ", forKey: keyName)
        UserDefaults.standard.set("legacy-api-secret", forKey: secretName)

        #expect(TranslatePrefs.apiKey(for: providerID) == "legacy-api-key")
        #expect(TranslatePrefs.apiSecret(for: providerID) == "legacy-api-secret")

        // When Keychain is active, legacy plaintext UserDefaults entries must be purged.
        if Keychain.read(keyName) != nil {
            #expect(UserDefaults.standard.string(forKey: keyName) == nil)
            #expect(UserDefaults.standard.string(forKey: secretName) == nil)
            #expect(Keychain.read(keyName) == "legacy-api-key")
            #expect(Keychain.read(secretName) == "legacy-api-secret")
        }

        TranslatePrefs.setApiKey("updated-key", for: providerID)
        #expect(UserDefaults.standard.string(forKey: keyName) == nil)
        if Keychain.read(keyName) != nil {
            #expect(TranslatePrefs.apiKey(for: providerID) == "updated-key")
        }

        TranslatePrefs.deleteCredentials(for: providerID)
        #expect(Keychain.read(keyName) == nil)
        #expect(Keychain.read(secretName) == nil)
        #expect(UserDefaults.standard.string(forKey: keyName) == nil)
        #expect(UserDefaults.standard.string(forKey: secretName) == nil)
        #expect(TranslatePrefs.apiKey(for: providerID).isEmpty)
        #expect(TranslatePrefs.apiSecret(for: providerID).isEmpty)
    }

    @Test @MainActor func shadowingPracticeIsAvailableWithOptionalTranslation() {
        #expect(ShadowingFeature.enabled)
        let item = ShadowingPracticeItem(id: "1", text: "Hello.", subtitle: "0:05", translation: "你好。")
        #expect(item.translation == "你好。")
        #expect(item.subtitle == "0:05")
        #expect(ShadowingPracticeItem(id: "2", text: "Hello.").translation == nil)
    }

    @Test @MainActor func shadowingCursorPreservesPunctuationAndSkipsMissingAudio() {
        let text = "🌱你，你好。"
        let report = ShadowingReport(accuracyPct: 67, matchedCount: 2, totalCount: 3, hesitationCount: 0,
            paceRatio: nil, spokenSeconds: 1, tokens: [
                ShadowToken(expected: "你", heard: "你", kind: .matched, t0: 0, t1: 0.3),
                ShadowToken(expected: "你", heard: nil, kind: .missed, t0: nil, t1: nil),
                ShadowToken(expected: "好", heard: "好", kind: .matched, t0: 0.5, t1: 0.9)
            ], extraWords: [])
        let timeline = ShadowingTimeline(text, recordingReport: report)
        let missed = NSRange(location: 4, length: 1)
        #expect(ShadowingTimeline.mistakes(in: text, report: report) == [missed])
        #expect(timeline.locate(.spoken(missed)).1 == missed)
        #expect(timeline.locate(.recording(seconds: 0.4, duration: 1)).1 == nil)
        #expect(timeline.locate(.recording(seconds: 0.6, duration: 1)).1 == NSRange(location: 5, length: 1))
        #expect(timeline.locate(.fraction(1)).1 == NSRange(location: 5, length: 1))
    }

    @Test @MainActor func shadowingTextSplitterDistinguishesKoreanJapaneseChineseAndEnglish() {
        let ko = "안녕하세요 반갑습니다"
        #expect(ShadowingTextSplitter.containsHangul(ko))
        #expect(!ShadowingTextSplitter.containsCJK(ko))
        #expect(!ShadowingTextSplitter.isUnspacedLanguage("auto", text: ko))
        #expect(!ShadowingTextSplitter.isUnspacedLanguage("ko-KR", text: ko))
        #expect(ShadowingTextSplitter.effectiveLanguage(language: "auto", text: ko) == "ko")

        let ja = "こんにちは世界"
        #expect(ShadowingTextSplitter.containsKana(ja))
        #expect(ShadowingTextSplitter.containsCJK(ja))
        #expect(ShadowingTextSplitter.isUnspacedLanguage("auto", text: ja))
        #expect(ShadowingTextSplitter.effectiveLanguage(language: "auto", text: ja) == "ja")

        let zh = "天下真有这样标致的人物"
        #expect(ShadowingTextSplitter.containsHan(zh))
        #expect(ShadowingTextSplitter.containsCJK(zh))
        #expect(ShadowingTextSplitter.isUnspacedLanguage("auto", text: zh))
        #expect(ShadowingTextSplitter.effectiveLanguage(language: "auto", text: zh) == "zh")

        let en = "Hello brave world"
        #expect(!ShadowingTextSplitter.containsCJK(en))
        #expect(!ShadowingTextSplitter.isUnspacedLanguage("auto", text: en))
        #expect(ShadowingTextSplitter.effectiveLanguage(language: "auto", text: en) == "en")
    }

    @Test @MainActor func cohereLanguageRoutingAndAudiobookCharacterSplit() {
        #expect(CohereListener.normalizeRequestLanguage("zh-Hans") == "zh")
        #expect(CohereListener.normalizeRequestLanguage("en-US") == "en")
        #expect(CohereListener.normalizeRequestLanguage("ja-JP") == "ja")
        #expect(CohereListener.normalizeRequestLanguage("ko-KR") == "ko")
        #expect(CohereListener.normalizeRequestLanguage("fr-FR") == "fr")
        #expect(CohereListener.normalizeRequestLanguage("auto") == "auto")
        #expect(CohereListener.normalizeRequestLanguage("") == "auto")

        #expect(CohereListener.supportsLanguage("zh"))
        #expect(CohereListener.supportsLanguage("en"))
        #expect(CohereListener.supportsLanguage("ja"))
        #expect(CohereListener.supportsLanguage("ko"))
        #expect(CohereListener.supportsLanguage("fr"))
        #expect(CohereListener.supportsLanguage("de"))
        #expect(CohereListener.supportsLanguage("es"))
        #expect(CohereListener.supportsLanguage("auto"))
        #expect(!CohereListener.supportsLanguage("th"))

        #expect(Transcriber.isCharacterSplitLanguage("zh"))
        #expect(Transcriber.isCharacterSplitLanguage("zh-Hans"))
        #expect(Transcriber.isCharacterSplitLanguage("ja"))
        #expect(Transcriber.isCharacterSplitLanguage("yue"))
        #expect(!Transcriber.isCharacterSplitLanguage("en"))
        #expect(!Transcriber.isCharacterSplitLanguage("fr"))
        #expect(!Transcriber.isCharacterSplitLanguage("de"))
        #expect(!Transcriber.isCharacterSplitLanguage("es"))
        #expect(!Transcriber.isCharacterSplitLanguage("ko"))
        #expect(!Transcriber.isCharacterSplitLanguage("ru"))
    }
}
