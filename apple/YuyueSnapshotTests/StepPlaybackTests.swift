import Foundation
import Synchronization
import Testing
import YuyueCore
@testable import Yuyue

struct StepPlaybackTests {
    @MainActor @Test func enablingStepWhileLoadingStillRendersTheRequestedSentence() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "step-playback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let file = root.appending(path: "book.txt")
        try Data("Test sentence.".utf8).write(to: file)
        let book = try core.importBook(path: file.path)
        let detail = try core.book(id: book.id)
        var requested: [Int] = []
        let script = Player.Script(
            sentences: { _ in ["First.", "Second."] }, next: { _ in nil }, previous: { _ in nil },
            language: { _ in "la" }, title: { _ in nil },
            voice: { _, index, _ in
                requested.append(index)
                return EmptyVoice()
            }
        )
        let player = Player(core: core, detail: detail, script: script)
        let previous = UserDefaults.standard.object(forKey: Player.stepModeKey)
        defer {
            player.close()
            UserDefaults.standard.set(previous, forKey: Player.stepModeKey)
        }
        player.stepMode = false
        player.play(from: Position(section: 0, sentence: 1))
        #expect(player.state == .loading)
        player.stepMode = true

        // The voice returns no audio, so reaching the end requires neither an output device nor a timer.
        for _ in 0..<200 where player.state == .loading {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(requested == [1])
        #expect(player.state == .stopped)
    }

    @MainActor @Test func playerAcceptsHighPlaybackSpeedsUpToThreeX() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "speed-3x-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let file = root.appending(path: "book.txt")
        try Data("Test sentence.".utf8).write(to: file)
        let book = try core.importBook(path: file.path)
        let detail = try core.book(id: book.id)
        let player = Player(core: core, detail: detail)
        defer { player.close() }

        player.rate = 2.7
        #expect(abs(player.rate - 2.7) < 0.001)
        player.rate = 3.0
        #expect(abs(player.rate - 3.0) < 0.001)
    }

    @MainActor @Test func changingVoiceDuringSynthesisRestartsTheSameSentence() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "voice-switch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let file = root.appending(path: "book.txt")
        try Data("Test sentence.".utf8).write(to: file)
        let book = try core.importBook(path: file.path)
        let detail = try core.book(id: book.id)
        let language = "qaa"
        let previous = Player.savedVoiceID(for: language)
        var requested: [Int] = []
        let script = Player.Script(
            sentences: { _ in ["Test sentence."] }, next: { _ in nil }, previous: { _ in nil },
            language: { _ in language }, title: { _ in nil },
            voice: { _, index, _ in
                requested.append(index)
                return EmptyVoice(delay: requested.count == 1 ? .seconds(30) : .zero)
            }
        )
        let player = Player(core: core, detail: detail, script: script)
        defer {
            player.close()
            Player.saveVoicePreference(previous, for: language, notify: false)
        }
        player.play(from: Position(section: 0, sentence: 0))
        for _ in 0..<200 where requested.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(requested == [0])
        player.choose(EmptyVoice(), for: language)
        for _ in 0..<200 where player.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(requested == [0, 0])
        #expect(player.state == .stopped)
    }

    @MainActor @Test func `applying pending Kokoro voice during playback does not recurse or lose new spot`() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kokoro-pending-reentry-\(UUID())")
        let emptyDir = root.appending(path: "empty", directoryHint: .isDirectory)
        let installedDir = root.appending(path: "installed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let core = try YuyueCore.open(dataDir: installedDir.path, deviceName: "Test", platform: "macos")
        let file = root.appending(path: "book.txt")
        try Data("第一句测试。第二句测试。".utf8).write(to: file)
        let book = try core.importBook(path: file.path)
        let detail = try core.book(id: book.id)

        let kokoroFolder = KokoroModel.folder(installedDir)
        try FileManager.default.createDirectory(at: kokoroFolder, withIntermediateDirectories: true)
        for rf in KokoroModel.rawFiles {
            try Data([0]).write(to: kokoroFolder.appending(path: rf.name))
        }

        let previousContext = LiveVoiceModel.swapContext((core, emptyDir))
        let previousZh = Player.savedVoiceID(for: "zh")
        let previousEn = Player.savedVoiceID(for: "en")
        let previousPending = UserDefaults.standard.object(forKey: "kokoro.pendingVoice")

        KokoroDownload.shared.refresh()
        LiveVoiceModel.swapContext(nil)

        let notificationCount = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: Player.voicePreferenceChanged, object: nil, queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }

        var requested: [Int] = []
        let script = Player.Script(
            sentences: { _ in ["第一句测试。", "第二句测试。"] }, next: { _ in nil }, previous: { _ in nil },
            language: { _ in "zh" }, title: { _ in nil },
            voice: { _, index, _ in
                requested.append(index)
                return EmptyVoice(delay: .seconds(30))
            }
        )
        let player = Player(core: core, detail: detail, script: script)
        defer {
            player.close()
            NotificationCenter.default.removeObserver(observer)
            Player.saveVoicePreference(previousZh, for: "zh", notify: false)
            Player.saveVoicePreference(previousEn, for: "en", notify: false)
            if let previousPending {
                UserDefaults.standard.set(previousPending, forKey: "kokoro.pendingVoice")
            } else {
                UserDefaults.standard.removeObject(forKey: "kokoro.pendingVoice")
            }
            LiveVoiceModel.swapContext(previousContext)
            KokoroDownload.shared.refresh()
        }

        // 1. Queue two pending voices while Kokoro is not installed and Player is actively loading.
        KokoroDownload.shared.queueSelection("kokoro.zf_001", for: "player.voice.zh")
        KokoroDownload.shared.queueSelection("kokoro.af_maple", for: "player.voice.en")
        player.play(from: Position(section: 0, sentence: 0))
        for _ in 0..<200 where requested.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(requested == [0])
        try #require(player.state == .loading)

        // 2. Simulate Kokoro finishing install and refreshing: previously triggered infinite recursion
        //    refresh() -> applyPendingVoices() -> voicePreferenceChanged -> Player.restartHere()
        //    -> play() -> startIfWifi() -> refresh() -> applyPendingVoices() -> stack overflow.
        LiveVoiceModel.swapContext((core, installedDir))
        KokoroDownload.shared.refresh()

        #expect(notificationCount.withLock { $0 } == 1)
        #expect(KokoroDownload.shared.phase == .ready)
        #expect(KokoroDownload.shared.pendingVoice.isEmpty)
        #expect(Player.savedVoiceID(for: "zh") == "kokoro.zf_001")
        #expect(Player.savedVoiceID(for: "en") == "kokoro.af_maple")
        #expect(player.spot == Player.Spot(section: 0, sentence: 0))

        // 3. Re-entrancy during Player.play(from: newSpot) must restart at the NEW spot, not the old one.
        LiveVoiceModel.swapContext((core, emptyDir))
        KokoroDownload.shared.refresh()
        LiveVoiceModel.swapContext(nil)
        KokoroDownload.shared.queueSelection("kokoro.zm_010", for: "player.voice.zh")
        LiveVoiceModel.swapContext((core, installedDir))

        player.play(from: Position(section: 0, sentence: 1))
        #expect(notificationCount.withLock { $0 } == 2)
        #expect(KokoroDownload.shared.pendingVoice.isEmpty)
        #expect(Player.savedVoiceID(for: "zh") == "kokoro.zm_010")
        #expect(player.spot == Player.Spot(section: 0, sentence: 1))
    }

    private struct EmptyVoice: Voice {
        var delay: Duration = .zero
        let id = "test.empty"
        let name = "Test"
        let qualityName: String? = nil
        let isOffline = true
        func speaks(_ language: String) -> Bool { true }
        func render(_ text: String, language: String) async throws -> Speech? {
            if delay > .zero { try await Task.sleep(for: delay) }
            return nil
        }
    }
}
