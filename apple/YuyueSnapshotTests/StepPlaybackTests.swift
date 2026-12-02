import Foundation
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
