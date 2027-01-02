import Foundation
import Testing
import YuyueCore
@testable import Yuyue

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PodcastCancellationTests {
    @Test func leavingEpisodeCancelsOnlyItsOwnLocalJobAndAllowsRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "podcast-cancel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let issue = try core.podcastImportSingleIssue(
            title: "Test", showTitle: "Local", summary: "", shownotes: "", audioUrl: nil,
            localAudioPath: root.appending(path: "test.wav").path, artworkUrl: nil,
            durationSec: 10, language: "en", source: .localAudio
        )
        let hub = PodcastHub(core: core, dataDir: root)
        // All starts/cancels run on the same actor before the audio file can be opened.
        let first = try #require(hub.startTranscription(issueID: issue.id))
        #expect(hub.startTranscription(issueID: issue.id) == nil)
        hub.cancelTranscription(for: "another-episode")
        #expect(!first.isCancelled)
        hub.cancelTranscription(for: issue.id)
        hub.cancelTranscription(for: issue.id)
        #expect(first.isCancelled)
        #expect(hub.autoTranscribeSkippedIDs.contains(issue.id))
        let retry = try #require(hub.startTranscription(issueID: issue.id))
        #expect(!retry.isCancelled)
        #expect(!hub.autoTranscribeSkippedIDs.contains(issue.id))
        hub.cancelTranscription(for: issue.id)
        await first.value
        await retry.value
        #expect(hub.isTranscribingIssueID == nil)
        #expect(hub.transcribeStatus == nil)
        #expect(hub.lastNotice == nil)

        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await hub.ensureTranscriptIfNeeded(for: issue)
            return hub.startTranscription(issueID: issue.id) == nil
        }
        let skipped = await cancelled.value
        #expect(skipped)
        #expect(hub.autoTranscribeSkippedIDs.contains(issue.id))
        #expect(hub.isTranscribingIssueID == nil)
    }

    @Test func cancelActiveRecognitionThenRetryWithoutLosingSubtitles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "podcast-active-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let audio = root.appending(path: "test.wav")
        // Short PCM silence. The speech service is simulated, the app and store are real.
        var wav = Data(base64Encoded: "UklGRiQAAABXQVZFZm10IBAAAAABAAEAgD4AAAB9AAACABAAZGF0YQAAAAA=")!
        wav.replaceSubrange(4..<8, with: [0x24, 0x7d, 0, 0])
        wav.replaceSubrange(40..<44, with: [0, 0x7d, 0, 0])
        wav.append(Data(count: 32000))
        try wav.write(to: audio)
        let episode = try core.podcastImportSingleIssue(
            title: "Test", showTitle: "Local", summary: "", shownotes: "", audioUrl: nil,
            localAudioPath: audio.path, artworkUrl: nil, durationSec: 1, language: "yue", source: .localAudio
        )
        let id = episode.id
        _ = try core.podcastImportSubtitleBytes(issueId: id, bytes: Data("1\n00:00:00,000 --> 00:00:00,900\nOriginal\n\n".utf8), fileNameOrMime: "test.srt")
        let hub = PodcastHub(core: core, dataDir: root)
        let (events, signal) = AsyncStream<String>.makeStream()
        let active = try #require(hub.startTranscription(issueID: id, automatic: true) { _, _, _, prompt in
            #expect(!prompt)
            do {
                return try await SpeechRecognitionWait<AudiobookResult>.run { _ in
                    signal.yield("started")
                    return { signal.yield("stopped") }
                }
            } catch {
                #expect(error is CancellationError)
                return .returned
            }
        })
        var iterator = events.makeAsyncIterator()
        let started = await iterator.next()
        #expect(started == "started")
        #expect(hub.startTranscription(issueID: id) == nil)
        hub.cancelTranscription(for: id)
        hub.cancelTranscription(for: id)
        let retry = try #require(hub.startTranscription(issueID: id) { _, _, _, prompt in
            #expect(prompt)
            signal.yield("retried")
            return .failed(reason: "test failure")
        })
        await active.value
        await retry.value
        signal.finish()
        var remaining: [String] = []
        while let event = await iterator.next() { remaining.append(event) }
        #expect(remaining == ["stopped", "retried"])
        #expect(hub.isTranscribingIssueID == nil)
        #expect(hub.lastNotice != nil)
        #expect(core.podcastTranscript(issueId: id).map(\.textOrig) == ["Original"])
    }

    @Test func unsubscribeChannelPreservesSavedEpisodesAndSupportsUndo() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "podcast-unsub-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try YuyueCore.open(dataDir: root.path, deviceName: "Test", platform: "macos")
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <title>Test Show</title>
          <description>Desc</description>
          <item><guid>ep-1</guid><title>Ep 1</title><enclosure url="https://example.com/1.mp3" type="audio/mpeg"/></item>
          <item><guid>ep-2</guid><title>Ep 2</title><enclosure url="https://example.com/2.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """
        let feed = try parsePodcastRss(xml: rss)
        let ch = try core.podcastUpsertChannelFromFeed(feedUrl: "https://example.com/feed.xml", feed: feed, putLatestOnDesk: true)
        let hub = PodcastHub(core: core, dataDir: root)
        #expect(hub.channels.count == 1)
        #expect(hub.allIssues.count == 2)

        let savedEp = try #require(hub.allIssues.first(where: { $0.title == "Ep 1" }))
        hub.move(savedEp, to: .archive)
        let impact = hub.unsubscribeImpact(for: ch)
        #expect(impact.totalEpisodes == 2)
        #expect(impact.keptSavedEpisodes == 1)
        #expect(impact.removableEpisodes == 1)

        let receipt = try #require(hub.unsubscribe(channel: ch, keepSaved: true))
        #expect(hub.channels.isEmpty)
        #expect(hub.allIssues.count == 1)
        #expect(hub.allIssues[0].id == savedEp.id)

        hub.restoreUnsubscribedChannel(receipt)
        #expect(hub.channels.count == 1)
        #expect(hub.allIssues.count == 2)
    }
}
