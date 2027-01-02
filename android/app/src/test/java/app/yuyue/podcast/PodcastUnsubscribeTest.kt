package app.yuyue.podcast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.yuyue_core.PodcastPlacement
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.parsePodcastRss
import java.nio.file.Files

class PodcastUnsubscribeTest {

    private fun coreAvailable(): Boolean = try {
        val dir = Files.createTempDirectory("yuyue-pod-probe").toFile()
        try {
            YuyueCore.open(dir.absolutePath, "Test", "android")
            true
        } finally {
            dir.deleteRecursively()
        }
    } catch (_: Throwable) {
        false
    }

    @Test
    fun unsubscribeChannelRespectsKeepSavedAndSupportsUndo() {
        assumeTrue("Host libyuyue_core not on jna.library.path", coreAvailable())
        val dir = Files.createTempDirectory("yuyue-pod-unsub-kt").toFile()
        try {
            val core = YuyueCore.open(dir.absolutePath, "Test", "android")
            val rss = """
                <?xml version="1.0" encoding="UTF-8"?>
                <rss version="2.0"><channel>
                  <title>Android Test Show</title>
                  <description>Desc</description>
                  <item><guid>ep-1</guid><title>Ep 1</title><enclosure url="https://example.com/1.mp3" type="audio/mpeg"/></item>
                  <item><guid>ep-2</guid><title>Ep 2</title><enclosure url="https://example.com/2.mp3" type="audio/mpeg"/></item>
                </channel></rss>
            """.trimIndent()
            val feed = parsePodcastRss(rss)
            val ch = core.podcastUpsertChannelFromFeed("https://example.com/feed.xml", feed, true)
            val issues = core.podcastIssues(null)
            assertEquals(2, issues.size)

            val savedEp = issues.first { it.title == "Ep 1" }
            core.podcastSetPlacement(savedEp.id, PodcastPlacement.ARCHIVE)

            val impact = core.podcastUnsubscribeImpact(ch.id)
            assertEquals(2u, impact.totalEpisodes)
            assertEquals(1u, impact.keptSavedEpisodes)
            assertEquals(1u, impact.removableEpisodes)

            val receipt = core.podcastUnsubscribeChannel(ch.id, true)
            assertTrue(core.podcastChannels().isEmpty())
            val remaining = core.podcastIssues(null)
            assertEquals(1, remaining.size)
            assertEquals(savedEp.id, remaining[0].id)

            core.podcastRestoreChannel(receipt.channelId, receipt.removedIssueIds)
            assertEquals(1, core.podcastChannels().size)
            assertEquals(2, core.podcastIssues(null).size)
        } finally {
            dir.deleteRecursively()
        }
    }
}
