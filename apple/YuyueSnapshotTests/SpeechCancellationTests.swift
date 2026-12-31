import Foundation
import Testing
import YuyueCore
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

    @MainActor
    @Test func pokkaCatalogCoversDualTiersAndRoutesEngineMetrics() {
        #expect(PokkaModel.allSpeakers(tier: .mini).count == 30)
        #expect(PokkaModel.allSpeakers(tier: .standard).count == 40)
        #expect(PokkaModel.supportsLanguage("zh-Hans", tier: .mini))
        #expect(PokkaModel.supportsLanguage("en-GB", tier: .mini))
        #expect(!PokkaModel.supportsLanguage("yue", tier: .mini))
        #expect(!PokkaModel.supportsLanguage("zh-HK", tier: .mini))
        #expect(PokkaModel.supportsLanguage("yue", tier: .standard))
        #expect(PokkaModel.supportsLanguage("zh-HK", tier: .standard))

        let zh = PokkaModel.find("pokka.zh")
        #expect(zh?.speaks("zh-Hans") == true)
        #expect(zh?.speaks("en-US") == false)
        let yue = PokkaModel.find("pokka.yue")
        #expect(yue?.spec.mini == false)
        #expect(yue?.speaks("zh-HK") == true)
        #expect(AirTraffic.ttsEngine(forVoiceID: "pokka.zh") == "local_pokka")
        if let zh {
            #expect(VoiceSource.of(zh) == .pokka)
        }
        #expect(VoiceSource.pokka != VoiceSource.neutts)
        #expect(VoiceSource.pokka.voices(for: "zh").allSatisfy { !$0.id.hasPrefix("neutts.") && !$0.id.hasPrefix("kokoro.") })
    }

    @MainActor
    @Test func miliCatalogCoversBilingualVoicesAndRoutesEngineMetrics() {
        #expect(MiliModel.allSpeakers().count == 3)
        #expect(MiliModel.supportsLanguage("zh-Hans"))
        #expect(MiliModel.supportsLanguage("zh-TW"))
        #expect(MiliModel.supportsLanguage("en-US"))
        #expect(MiliModel.supportsLanguage("en-GB"))
        #expect(!MiliModel.supportsLanguage("yue"))
        #expect(!MiliModel.supportsLanguage("zh-HK"))
        #expect(!MiliModel.supportsLanguage("ja"))

        let suqing = MiliModel.find("mili.suqing")
        #expect(suqing != nil)
        #expect(suqing?.speaks("zh-Hans") == true)
        #expect(suqing?.speaks("en-US") == true)
        #expect(suqing?.speaks("ja") == false)
        #expect(AirTraffic.ttsEngine(forVoiceID: "mili.suqing") == "local_mili")
        if let suqing {
            #expect(VoiceSource.of(suqing) == .mili)
            #expect(AirTraffic.ttsEngine(for: suqing) == "local_mili")
        }
        #expect(VoiceSource.mili != VoiceSource.pokka)
        let zhVoices = VoiceSource.mili.voices(for: "zh")
        let enVoices = VoiceSource.mili.voices(for: "en")
        #expect(zhVoices.count == 3)
        #expect(enVoices.count == 3)
        let zhGroups = VoiceGroup.groups(zhVoices, source: .mili)
        #expect(zhGroups.count == 1)
        #expect(zhGroups.first?.voices.count == 3)
        let enGroups = VoiceGroup.groups(enVoices, source: .mili)
        #expect(enGroups.count == 1)
        #expect(enGroups.first?.voices.count == 3)
    }

    @Test func playerFailureActionMatchesTypedFailureKind() {
        #expect(Player.resolveFailureAction(kind: .voice, usingSystemVoice: false) == .switchToSystemVoice)
        #expect(Player.resolveFailureAction(kind: .voice, usingSystemVoice: true) == .retry)
        #expect(Player.resolveFailureAction(kind: .audioOutput, usingSystemVoice: false) == .retry)
        #expect(Player.resolveFailureAction(kind: .audioOutput, usingSystemVoice: true) == .retry)
        #expect(Player.resolveFailureAction(kind: .noSpeakableText, usingSystemVoice: false) == .dismissOnly)
        #expect(Player.resolveFailureAction(kind: .missingSystemVoice, usingSystemVoice: false) == .dismissOnly)
    }

    @MainActor
    @Test func playerFailureKindsDriveNoticeActionsOnRealPlayer() async throws {
        struct BoomError: LocalizedError {
            var errorDescription: String? { "synthetic synthesis failure" }
        }
        struct FailingVoice: Voice {
            let id = "test.failing"
            let name = "Failing"
            var qualityName: String? { nil }
            var isOffline: Bool { false }
            func speaks(_ language: String) -> Bool { true }
            func render(_ text: String, language: String) async throws -> Speech? { throw BoomError() }
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "player-failure-kind-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let file = root.appending(path: "book.txt")
        try Data("Hello world.".utf8).write(to: file)
        let book = try core.importBook(path: file.path)
        let detail = try core.book(id: book.id)

        // 1. No speakable text -> dismissOnly (never "换成系统声音").
        let emptyPlayer = Player(
            core: core,
            detail: detail,
            script: Player.Script(
                sentences: { _ in ["   "] },
                next: { _ in nil },
                previous: { _ in nil },
                language: { _ in "en" },
                title: { _ in nil }
            )
        )
        defer { emptyPlayer.close() }
        emptyPlayer.play(from: Position(section: 0, sentence: 0))
        #expect(emptyPlayer.failure != nil)
        #expect(emptyPlayer.failureKind == .noSpeakableText)
        #expect(emptyPlayer.failureAction == .dismissOnly)
        emptyPlayer.failure = nil
        #expect(emptyPlayer.failureKind == .voice)

        // 2. Non-system voice render error -> switchToSystemVoice.
        let failingPlayer = Player(
            core: core,
            detail: detail,
            script: Player.Script(
                sentences: { _ in ["Hello world."] },
                next: { _ in nil },
                previous: { _ in nil },
                language: { _ in "en" },
                title: { _ in nil },
                voice: { _, _, _ in FailingVoice() }
            )
        )
        defer { failingPlayer.close() }
        failingPlayer.play(from: Position(section: 0, sentence: 0))
        for _ in 0..<200 where failingPlayer.failure == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(failingPlayer.failure != nil)
        #expect(failingPlayer.failureKind == .voice)
        #expect(failingPlayer.failureAction == .switchToSystemVoice)
    }

    @Test func iosAudioSessionNeverPassesInvalidCategoryOptions() throws {
        let appleSources = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Yuyue")
        let enumerator = try #require(FileManager.default.enumerator(
            at: appleSources,
            includingPropertiesForKeys: nil
        ))
        var checkedPlaybackCalls = 0
        var checkedAmbientCalls = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                guard s.contains("setCategory(") else { continue }
                let loc = "\(url.lastPathComponent):\(index + 1)"
                if s.contains("setCategory(.playback") {
                    checkedPlaybackCalls += 1
                    #expect(!s.contains(".allowAirPlay"), "\(loc) passes .allowAirPlay to .playback (OSStatus -50 on iOS)")
                    #expect(!s.contains(".allowBluetoothA2DP"), "\(loc) passes .allowBluetoothA2DP to .playback (OSStatus -50 on iOS)")
                    if s.contains("options:"), !s.contains("options: []") {
                        #expect(s.contains("policy: .default"), "\(loc) sets non-empty .playback options without resetting policy: .default")
                    }
                }
                if s.contains("setCategory(.ambient") {
                    checkedAmbientCalls += 1
                    #expect(!s.contains(".mixWithOthers"), "\(loc) passes .mixWithOthers to .ambient (OSStatus -50 on iOS)")
                }
            }
        }
        #expect(checkedPlaybackCalls >= 5)
        #expect(checkedAmbientCalls >= 2)
    }
}
