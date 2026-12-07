import Foundation
import Testing
import YuyueCore
@testable import Yuyue

struct BookVolumeTests {
    @Test func defaultsToFollowSystemAndIsolatesPerBookWithBoost() throws {
        let suiteName = "yuyue.bookvolume.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = BookVolumeStore.load(bookID: "book-a", defaults: defaults)
        #expect(initial.followSystem)
        #expect(initial.effectiveGain == 1.0)
        #expect(!initial.isBoosted)

        BookVolumeStore.save(bookID: "book-a", state: BookVolumeState(followSystem: false, volume: 0.42), defaults: defaults)
        BookVolumeStore.save(bookID: "book-b", state: BookVolumeState(followSystem: false, volume: 1.38), defaults: defaults)

        let a = BookVolumeStore.load(bookID: "book-a", defaults: defaults)
        let b = BookVolumeStore.load(bookID: "book-b", defaults: defaults)
        let c = BookVolumeStore.load(bookID: "book-c", defaults: defaults)

        #expect(!a.followSystem)
        #expect(abs(a.effectiveGain - 0.42) < 0.001)
        #expect(!a.isBoosted)
        #expect(!b.followSystem)
        #expect(abs(b.effectiveGain - 1.38) < 0.001)
        #expect(b.isBoosted)
        #expect(c.followSystem)
        #expect(c.effectiveGain == 1.0)

        // Switching followSystem back on preserves custom boost memory without altering book-a.
        BookVolumeStore.save(bookID: "book-b", state: BookVolumeState(followSystem: true, volume: b.clampedVolume), defaults: defaults)
        let bFollow = BookVolumeStore.load(bookID: "book-b", defaults: defaults)
        #expect(bFollow.followSystem)
        #expect(bFollow.effectiveGain == 1.0)
        #expect(abs(bFollow.clampedVolume - 1.38) < 0.001)
        #expect(abs(BookVolumeStore.load(bookID: "book-a", defaults: defaults).clampedVolume - 0.42) < 0.001)
    }

    @Test func barRatioSnapsMagneticallyAt100AndResolvesBoostGain() {
        #expect(BookVolumeStore.volumeFromBarRatio(0.0) == 0.0)
        #expect(abs(BookVolumeStore.volumeFromBarRatio(0.375) - 0.5) < 0.001)
        // Magnetic snap right around 12/16 (0.75) detent -> exact 1.0
        #expect(BookVolumeStore.volumeFromBarRatio(0.735) == 1.0)
        #expect(BookVolumeStore.volumeFromBarRatio(0.75) == 1.0)
        #expect(BookVolumeStore.volumeFromBarRatio(0.76) == 1.0)
        // Boost region above detent -> 100%..150%
        #expect(abs(BookVolumeStore.volumeFromBarRatio(0.875) - 1.25) < 0.001)
        #expect(abs(BookVolumeStore.volumeFromBarRatio(1.0) - 1.50) < 0.001)

        let boosted = BookVolumeState(followSystem: false, volume: 1.5)
        let full = BookVolumeStore.resolvePlaybackGain(baseGain: 1.0, state: boosted, fadeFactor: 1.0)
        #expect(full.linearVolume == 1.0)
        #expect(abs(full.boostGain - 1.5) < 0.001)
        #expect(abs(full.boostDb - 3.5218) < 0.05)

        let faded = BookVolumeStore.resolvePlaybackGain(baseGain: 1.0, state: boosted, fadeFactor: 0.5)
        #expect(abs(faded.linearVolume - 0.75) < 0.001)
        #expect(faded.boostGain == 1.0)
        #expect(faded.boostDb == 0.0)

        let (muted, remembered) = BookVolumeStore.toggleMute(current: BookVolumeState(followSystem: false, volume: 1.35), lastNonZero: 0.7)
        #expect(!muted.followSystem)
        #expect(muted.clampedVolume == 0)
        #expect(abs(remembered - 1.35) < 0.001)
    }

    @MainActor @Test func playerAppliesAndIsolatesPerBookVolumeUpTo150Percent() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "book-vol-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let file1 = root.appending(path: "one.txt")
        let file2 = root.appending(path: "two.txt")
        try Data("First book sentence.".utf8).write(to: file1)
        try Data("Second book sentence.".utf8).write(to: file2)
        let book1 = try core.importBook(path: file1.path)
        let book2 = try core.importBook(path: file2.path)
        let detail1 = try core.book(id: book1.id)
        let detail2 = try core.book(id: book2.id)

        defer {
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.followKey(book1.id))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.levelKey(book1.id))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.followKey(book2.id))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.levelKey(book2.id))
        }

        let player1 = Player(core: core, detail: detail1)
        let player2 = Player(core: core, detail: detail2)
        defer {
            player1.close()
            player2.close()
        }

        #expect(player1.followSystemVolume)
        #expect(player2.followSystemVolume)

        player1.setBookVolume(1.35)
        #expect(!player1.followSystemVolume)
        #expect(abs(player1.bookVolume - 1.35) < 0.001)
        #expect(player2.followSystemVolume)

        player1.toggleMute()
        #expect(player1.bookVolume == 0)

        player1.toggleMute()
        #expect(abs(player1.bookVolume - 1.35) < 0.001)

        player1.setFollowSystemVolume(true)
        #expect(player1.followSystemVolume)
        #expect(abs(player1.bookVolume - 1.35) < 0.001)

        player1.setFollowSystemVolume(false)
        let reopened1 = Player(core: core, detail: detail1)
        defer { reopened1.close() }
        #expect(!reopened1.followSystemVolume)
        #expect(abs(reopened1.bookVolume - 1.35) < 0.001)
    }

    @MainActor @Test func podcastHubAppliesAndIsolatesPerEpisodeVolumeUpTo150Percent() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "podcast-vol-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")

        let ep1 = "podcast-ep-a-\(UUID().uuidString)"
        let ep2 = "podcast-ep-b-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.followKey(ep1))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.levelKey(ep1))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.followKey(ep2))
            UserDefaults.standard.removeObject(forKey: BookVolumeStore.levelKey(ep2))
        }

        let hub = PodcastHub(core: core, dataDir: root)
        #expect(hub.volumeState(for: ep1).followSystem)
        #expect(hub.volumeState(for: ep2).followSystem)

        hub.setIssueVolume(1.4, for: ep1)
        let ep1Boosted = hub.volumeState(for: ep1)
        #expect(!ep1Boosted.followSystem)
        #expect(abs(ep1Boosted.clampedVolume - 1.4) < 0.001)
        #expect(hub.volumeState(for: ep2).followSystem)

        let fullGain = hub.resolvedPlaybackGain(for: ep1)
        #expect(fullGain.linearVolume == 1.0)
        #expect(abs(fullGain.boostGain - 1.4) < 0.001)

        hub.setDucking(true)
        let duckedGain = hub.resolvedPlaybackGain(for: ep1)
        #expect(abs(duckedGain.linearVolume - (1.4 * 0.065)) < 0.001)
        #expect(duckedGain.boostGain == 1.0)
        hub.setDucking(false)

        hub.toggleMute(for: ep1)
        #expect(hub.volumeState(for: ep1).clampedVolume == 0)

        hub.toggleMute(for: ep1)
        #expect(abs(hub.volumeState(for: ep1).clampedVolume - 1.4) < 0.001)

        hub.setFollowSystemVolume(true, for: ep1)
        #expect(hub.volumeState(for: ep1).followSystem)
        #expect(abs(hub.volumeState(for: ep1).clampedVolume - 1.4) < 0.001)
    }
}
