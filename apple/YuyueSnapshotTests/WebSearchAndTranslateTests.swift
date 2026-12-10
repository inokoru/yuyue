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

    @Test func multiTranslateStructuredErrorAndBatchSupport() {
        #expect(TranslateHttpClient.supportsNativeBatch(.microsoftEdge))
        #expect(TranslateHttpClient.supportsNativeBatch(.tencentTmt))
        #expect(TranslateHttpClient.supportsNativeBatch(.deepLFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.googleFree))
        #expect(!TranslateHttpClient.supportsNativeBatch(.lingva))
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
    }

    @Test @MainActor func bilingualCacheSuffixIsolatesEngines() {
        #expect(MultiEngineTranslator.cacheSuffix(for: "auto") == "")
        #expect(MultiEngineTranslator.cacheSuffix(for: "microsoft_edge") == "-microsoft_edge")
        #expect(MultiEngineTranslator.cacheSuffix(for: "google_free") == "-google_free")
    }
}
