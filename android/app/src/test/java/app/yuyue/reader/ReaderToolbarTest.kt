package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderToolbarTest {

    @Test
    fun parseTopHandlesNullEmptyDuplicatesUnknownsAndMaxLimit() {
        assertEquals(ReaderToolbarPrefs.DEFAULT_TOP, ReaderToolbarPrefs.parseTop(null))
        assertEquals(emptyList<ReaderTool>(), ReaderToolbarPrefs.parseTop(""))
        assertEquals(emptyList<ReaderTool>(), ReaderToolbarPrefs.parseTop("   "))
        assertEquals(ReaderToolbarPrefs.DEFAULT_TOP, ReaderToolbarPrefs.parseTop("bogus,unknown"))

        assertEquals(
            listOf(ReaderTool.Companion, ReaderTool.Notes),
            ReaderToolbarPrefs.parseTop("companion, notes, companion, invalid"),
        )

        // Clamped to MAX_TOP (3)
        assertEquals(
            listOf(ReaderTool.Search, ReaderTool.Bookmark, ReaderTool.Companion),
            ReaderToolbarPrefs.parseTop("search,bookmark,companion,notes,translate"),
        )
    }

    @Test
    fun configEnforcesMutualExclusionAndSideDefaults() {
        // Same tool present in both top and thumb -> top wins on parse, thumb cleared
        val parsed = ReaderToolbarPrefs.config("search,companion", "companion", "left")
        assertEquals(listOf(ReaderTool.Search, ReaderTool.Companion), parsed.top)
        assertNull(parsed.thumb)
        assertEquals(ThumbSide.Left, parsed.thumbSide)

        // Unknown side falls back to Right
        val sideDefault = ReaderToolbarPrefs.config("search", "companion", "center")
        assertEquals(ReaderTool.Companion, sideDefault.thumb)
        assertEquals(ThumbSide.Right, sideDefault.thumbSide)
    }

    @Test
    fun mutationsEnforceMutualExclusionBoundsAndOrder() {
        val base = ReaderToolbarPrefs.DEFAULT_CONFIG
        assertTrue(ReaderToolbarPrefs.isDefault(base))

        // Add Companion to top -> 3/3 full
        val withCompanion = ReaderToolbarPrefs.addToTop(base, ReaderTool.Companion)
        assertEquals(
            listOf(ReaderTool.Search, ReaderTool.Bookmark, ReaderTool.Companion),
            withCompanion.top,
        )
        assertFalse(ReaderToolbarPrefs.isDefault(withCompanion))

        // Adding a 4th tool is a no-op
        assertEquals(withCompanion, ReaderToolbarPrefs.addToTop(withCompanion, ReaderTool.Notes))

        // Reorder inside top bar
        val reordered = ReaderToolbarPrefs.moveInTop(withCompanion, 2, 0)
        assertEquals(
            listOf(ReaderTool.Companion, ReaderTool.Search, ReaderTool.Bookmark),
            reordered.top,
        )

        // Moving a top-bar tool to thumb removes it from top automatically
        val toThumb = ReaderToolbarPrefs.setThumb(reordered, ReaderTool.Companion)
        assertEquals(listOf(ReaderTool.Search, ReaderTool.Bookmark), toThumb.top)
        assertEquals(ReaderTool.Companion, toThumb.thumb)

        // Adding the thumb tool back to top clears thumb automatically
        val backToTop = ReaderToolbarPrefs.addToTop(toThumb, ReaderTool.Companion)
        assertEquals(
            listOf(ReaderTool.Search, ReaderTool.Bookmark, ReaderTool.Companion),
            backToTop.top,
        )
        assertNull(backToTop.thumb)

        // Removing all top tools leaves an empty top list (only pinned ··· remains)
        val cleared = ReaderToolbarPrefs.removeFromTop(
            ReaderToolbarPrefs.removeFromTop(base, ReaderTool.Search),
            ReaderTool.Bookmark,
        )
        assertEquals(emptyList<ReaderTool>(), cleared.top)
        assertEquals("", ReaderToolbarPrefs.serializeTop(cleared.top))
    }

    @Test
    fun foldedDefaultsAndAvailableInMoreStayConsistent() {
        val base = ReaderToolbarPrefs.DEFAULT_CONFIG
        assertEquals(emptyList<ReaderTool>(), ReaderToolbarPrefs.foldedDefaults(base))
        assertFalse(ReaderTool.Search in ReaderToolbarPrefs.availableInMore(base))
        assertFalse(ReaderTool.Bookmark in ReaderToolbarPrefs.availableInMore(base))
        assertTrue(ReaderTool.Companion in ReaderToolbarPrefs.availableInMore(base))

        // Remove Search from top -> Search surfaces in foldedDefaults
        val noSearch = ReaderToolbarPrefs.removeFromTop(base, ReaderTool.Search)
        assertEquals(listOf(ReaderTool.Search), ReaderToolbarPrefs.foldedDefaults(noSearch))

        // Place Search on thumb -> back on Level-1, so no longer folded
        val searchOnThumb = ReaderToolbarPrefs.setThumb(noSearch, ReaderTool.Search)
        assertEquals(emptyList<ReaderTool>(), ReaderToolbarPrefs.foldedDefaults(searchOnThumb))
        assertFalse(ReaderTool.Search in ReaderToolbarPrefs.availableInMore(searchOnThumb))

        // Remove Bookmark too while Search is on thumb -> only Bookmark folded
        val onlyBookmarkFolded = ReaderToolbarPrefs.removeFromTop(searchOnThumb, ReaderTool.Bookmark)
        assertEquals(listOf(ReaderTool.Bookmark), ReaderToolbarPrefs.foldedDefaults(onlyBookmarkFolded))

        // Total partition check: top + thumb + availableInMore == all ReaderTool entries, disjoint
        val partition = onlyBookmarkFolded.top + listOfNotNull(onlyBookmarkFolded.thumb) +
            ReaderToolbarPrefs.availableInMore(onlyBookmarkFolded)
        assertEquals(ReaderTool.entries.size, partition.size)
        assertEquals(ReaderTool.entries.toSet(), partition.toSet())
    }

    @Test
    fun contextFilteringHidesInapplicableToolsForPdfPodcastAndEInk() {
        val cfg = ReaderToolbarConfig(
            top = listOf(ReaderTool.Companion, ReaderTool.Translate, ReaderTool.DayNight),
            thumb = ReaderTool.EyeCare,
            thumbSide = ThumbSide.Left,
        )

        // Normal EPUB, non-E-Ink: all visible
        assertEquals(
            listOf(ReaderTool.Companion, ReaderTool.Translate, ReaderTool.DayNight),
            ReaderToolbarPrefs.visibleTop(cfg, isPdf = false, isPodcast = false, eink = false),
        )
        assertEquals(
            ReaderTool.EyeCare,
            ReaderToolbarPrefs.visibleThumb(cfg, isPdf = false, isPodcast = false, eink = false),
        )

        // PDF hides Companion and Translate
        assertEquals(
            listOf(ReaderTool.DayNight),
            ReaderToolbarPrefs.visibleTop(cfg, isPdf = true, isPodcast = false, eink = false),
        )

        // Podcast hides Translate but keeps Companion
        assertEquals(
            listOf(ReaderTool.Companion, ReaderTool.DayNight),
            ReaderToolbarPrefs.visibleTop(cfg, isPdf = false, isPodcast = true, eink = false),
        )

        // E-Ink hides DayNight and EyeCare
        assertEquals(
            listOf(ReaderTool.Companion, ReaderTool.Translate),
            ReaderToolbarPrefs.visibleTop(cfg, isPdf = false, isPodcast = false, eink = true),
        )
        assertNull(ReaderToolbarPrefs.visibleThumb(cfg, isPdf = false, isPodcast = false, eink = true))
    }
}
