import Foundation
import Testing
@testable import Yuyue

@Suite(.timeLimit(.minutes(1)))
struct SpeechCancellationTests {
    private final class FakeTask: @unchecked Sendable {
        private let lock = NSLock()
        private var stops = 0
        var cancelCount: Int { lock.withLock { stops } }
        func cancel() { lock.withLock { stops += 1 } }
    }

    @Test func cancellationWithoutCallbackStopsOnceAndIgnoresLateResults() async throws {
        let fake = FakeTask()
        typealias Callback = @Sendable (Result<Int, Error>) -> Void
        let (callbacks, started) = AsyncStream<Callback>.makeStream()
        let recognition = Task {
            try await SpeechRecognitionWait<Int>.run { finish in
                started.yield(finish)
                started.finish()
                return { fake.cancel() }
            }
        }
        var iterator = callbacks.makeAsyncIterator()
        let callback = await iterator.next()
        let finish = try #require(callback)
        recognition.cancel()
        recognition.cancel()
        await #expect(throws: CancellationError.self) { try await recognition.value }
        finish(.success(1))
        finish(.failure(CancellationError()))
        #expect(fake.cancelCount == 1)
    }

    @Test func cancellationBeforeStartSkipsRecognition() async {
        let recognition = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SpeechRecognitionWait<Int>.run { finish in
                Issue.record("Started recognition after cancellation")
                finish(.success(1))
                return {}
            }
        }
        await #expect(throws: CancellationError.self) { try await recognition.value }
    }

    @Test func cancellationDuringStartStopsLateHandleAndAllowsReentrantCallback() async {
        let fake = FakeTask()
        let recognition = Task {
            try await SpeechRecognitionWait<Int>.run { finish in
                withUnsafeCurrentTask { $0?.cancel() }
                return {
                    fake.cancel()
                    finish(.success(1))
                }
            }
        }
        await #expect(throws: CancellationError.self) { try await recognition.value }
        #expect(fake.cancelCount == 1)
    }

    @Test func synchronousCompletionWinsOverDuplicateCallbacks() async throws {
        let fake = FakeTask()
        let result = try await SpeechRecognitionWait<Int>.run { finish in
            finish(.success(42))
            finish(.failure(CancellationError()))
            return { fake.cancel() }
        }
        #expect(result == 42)
        #expect(fake.cancelCount == 0)
    }

    @Test func huggingFaceFallbackURLsPrependChinaMirrorAndPreserveOrigin() {
        let hf = URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf")!
        let cn = ModelDownload.huggingFaceFallbackURLs(for: hf, preferChina: true)
        #expect(cn.map(\.absoluteString) == [
            "https://hf-mirror.com/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf",
            hf.absoluteString,
        ])
        let global = ModelDownload.huggingFaceFallbackURLs(for: hf, preferChina: false)
        #expect(global == [hf])
    }

    @MainActor
    @Test func asrShortTitlesStayCompactForNarrowPhoneRows() {
        #expect(AsrModelTier.nano.shortTitle.count < AsrModelTier.nano.title.count)
        #expect(AsrModelTier.full.shortTitle.count < AsrModelTier.full.title.count)
        #expect(AsrEnginePref.auto.shortTitle.count < AsrEnginePref.auto.title.count)
    }

    @MainActor
    @Test func neuTtsCatalogCoversNineLanguagesAndRoutesEngineMetrics() {
        let speakers = NeuTtsModel.allSpeakers()
        #expect(speakers.count == 22)
        #expect(NeuTtsModel.supportsLanguage("zh-Hans"))
        #expect(NeuTtsModel.supportsLanguage("en-GB"))
        #expect(NeuTtsModel.supportsLanguage("ja-JP"))
        #expect(NeuTtsModel.supportsLanguage("ko-KR"))
        #expect(NeuTtsModel.supportsLanguage("fr-FR"))
        #expect(NeuTtsModel.supportsLanguage("de-DE"))
        #expect(NeuTtsModel.supportsLanguage("es-ES"))
        #expect(NeuTtsModel.supportsLanguage("it-IT"))
        #expect(NeuTtsModel.supportsLanguage("pt-BR"))
        #expect(!NeuTtsModel.supportsLanguage("sv-SE"))

        let mei = NeuTtsModel.find("neutts.mei")
        #expect(mei?.name != nil)
        #expect(mei?.speaks("zh-Hans") == true)
        #expect(mei?.speaks("en-US") == false)
        #expect(AirTraffic.ttsEngine(forVoiceID: "neutts.mei") == "local_neutts")
        if let mei {
            #expect(VoiceSource.of(mei) == .neutts)
        }
        #expect(VoiceSource.neutts != VoiceSource.kokoro)
        #expect(VoiceSource.neutts.voices(for: "zh").allSatisfy { !$0.id.hasPrefix("kokoro.") })
        #expect(VoiceSource.kokoro.voices(for: "zh").allSatisfy { !$0.id.hasPrefix("neutts.") })
    }
}
