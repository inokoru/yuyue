package app.yuyue.caption

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.CaptionStyleId
import uniffi.yuyue_core.CaptionSubMode
import uniffi.yuyue_core.CaptionTriggerMode
import java.math.BigInteger

class CaptionManagerTest {

    @After
    fun tearDown() {
        CaptionManager.endPlayback()
        CaptionManager.markOverlayStopped()
        CaptionManager.setAppInBackground(false)
        CaptionManager.onStateChanged = null
        CaptionManager.onProgressChanged = null
        CaptionManager.onLockChanged = null
        CaptionManager.updateSettings {
            it.copy(
                enabled = false,
                style = CaptionStyleId.CLASSIC,
                triggerMode = CaptionTriggerMode.WHEN_READER_BACKGROUND,
                sourceBook = true,
                sourceAudiobook = true,
                sourcePodcast = true,
                sourcePdf = true,
            )
        }
    }

    @Test
    fun all17CaptionStylesAreRegisteredWithUniqueKeys() {
        assertEquals(17, CaptionManager.allStyles.size)
        assertEquals(17, CaptionManager.allStyles.map { it.jsKey }.toSet().size)
        assertEquals(17, CaptionStyleId.entries.size)
        assertTrue(CaptionManager.styleInfo(CaptionStyleId.MARGIN).isVertical)
        assertTrue(!CaptionManager.styleInfo(CaptionStyleId.CLASSIC).isVertical)
    }

    @Test
    fun presetsProduceDistinctTargetedStyles() {
        assertEquals(4, CaptionManager.presets.size)
        assertEquals(4, CaptionManager.presets.map { it.id }.toSet().size)
    }

    @Test
    fun clothToneColorsMatchesAppleAndWindowsUnsignedFnv1a() {
        val expectedPalette = arrayOf(
            Triple(0xFF1A241D.toInt(), 0xFFECEAE1.toInt(), 0x38ECEAE1),
            Triple(0xFFCFC4B6.toInt(), 0xFF1E1A16.toInt(), 0x3D1E1A16),
            Triple(0xFF27323D.toInt(), 0xFFEEF0F3.toInt(), 0x38EEF0F3),
            Triple(0xFF421E22.toInt(), 0xFFF2EBE0.toInt(), 0x38F2EBE0),
            Triple(0xFF26282D.toInt(), 0xFFEEF0F2.toInt(), 0x38EEF0F2),
        )
        val mask64 = BigInteger.ONE.shiftLeft(64).subtract(BigInteger.ONE)
        val offsetBasis = BigInteger("14695981039346656037")
        val prime = BigInteger("1099511628211")
        val paletteCount = BigInteger.valueOf(expectedPalette.size.toLong())

        val keys = listOf(
            "",
            "yuyue",
            "红楼梦",
            "呼兰河传",
            "The Little Prince",
            "book-001",
            "book-002",
            "book-003",
            "podcast:issue-42",
            "三体",
        )
        var sawHighBitSet = false
        for (key in keys) {
            var h = offsetBasis
            for (b in key.toByteArray(Charsets.UTF_8)) {
                h = h.xor(BigInteger.valueOf((b.toInt() and 0xFF).toLong()))
                h = h.multiply(prime).and(mask64)
            }
            if (h.testBit(63)) sawHighBitSet = true
            val expectedIdx = h.mod(paletteCount).toInt()
            assertEquals("Mismatch for key=$key", expectedPalette[expectedIdx], CaptionManager.clothToneColors(key))
        }
        assertTrue("Test keys must cover unsigned 64-bit hashes with sign bit set", sawHighBitSet)
    }

    @Test
    fun firstGraphemePreservesEmojiAndSupplementaryCodePoints() {
        assertEquals("王", CaptionManager.firstGrapheme("王熙凤"))
        assertEquals("T", CaptionManager.firstGrapheme("  The Fox"))
        assertEquals("🦊", CaptionManager.firstGrapheme("🦊 Fox"))
        assertEquals("\uD840\uDC00", CaptionManager.firstGrapheme("\uD840\uDC00书"))
        assertEquals("", CaptionManager.firstGrapheme(""))
        assertEquals("", CaptionManager.firstGrapheme("   "))
    }

    @Test
    fun resetCurrentStyleDefaultsRestoresPerStyleTypography() {
        val marginInfo = CaptionManager.styleInfo(CaptionStyleId.MARGIN)
        CaptionManager.updateSettings {
            it.copy(style = CaptionStyleId.MARGIN, fontId = "mono", fontSize = 52u, tracking = -4)
        }
        CaptionManager.resetCurrentStyleDefaults()
        assertEquals(marginInfo.defaultFontId, CaptionManager.settings.fontId)
        assertEquals(marginInfo.defaultFontSize, CaptionManager.settings.fontSize)
        assertEquals(marginInfo.defaultTracking, CaptionManager.settings.tracking)
        assertEquals(CaptionSubMode.AUTO, CaptionManager.settings.subMode)

        val prismInfo = CaptionManager.styleInfo(CaptionStyleId.PRISM)
        CaptionManager.updateSettings {
            it.copy(style = CaptionStyleId.PRISM, fontId = "kai", fontSize = 16u, subMode = CaptionSubMode.META)
        }
        CaptionManager.resetCurrentStyleDefaults()
        assertEquals(prismInfo.defaultFontId, CaptionManager.settings.fontId)
        assertEquals(prismInfo.defaultFontSize, CaptionManager.settings.fontSize)
        assertEquals(prismInfo.defaultTracking, CaptionManager.settings.tracking)
        assertEquals(CaptionSubMode.TRANSLATION, CaptionManager.settings.subMode)
    }

    @Test
    fun backgroundTriggerAndMarkOverlayStoppedBehaveWithoutServiceLoop() {
        CaptionManager.updateSettings {
            it.copy(enabled = true, triggerMode = CaptionTriggerMode.WHEN_READER_BACKGROUND)
        }
        CaptionManager.setAppInBackground(false)
        assertFalse(CaptionManager.shouldDisplayOverlay)

        CaptionManager.updatePlayback(
            nextLine = CaptionLiveLine(
                source = CaptionSourceKind.PODCAST,
                bookTitle = "Podcast",
                text = "Hello world",
                translation = "你好世界",
                lineIndex = 1,
            ),
            durationMs = 3000.0,
            elapsedMs = 0.0,
            playing = true,
            rate = 1.0,
        )
        assertFalse(CaptionManager.shouldDisplayOverlay)

        CaptionManager.setAppInBackground(true)
        assertTrue(CaptionManager.shouldDisplayOverlay)

        CaptionManager.setAppInBackground(false)
        assertFalse(CaptionManager.shouldDisplayOverlay)

        CaptionManager.updateSettings { it.copy(triggerMode = CaptionTriggerMode.ALWAYS_WHILE_PLAYING) }
        assertTrue(CaptionManager.shouldDisplayOverlay)

        CaptionManager.updateSettings { it.copy(triggerMode = CaptionTriggerMode.MANUAL_ONLY) }
        assertFalse(CaptionManager.shouldDisplayOverlay)

        // Side-effect-free teardown state sync (used by FloatingCaptionService ACTION_HIDE / ✕)
        CaptionManager.markOverlayStopped()
        assertFalse(CaptionManager.overlayVisible)
        assertFalse(CaptionManager.manuallyShown)
    }

    @Test
    fun stepProgressAdvancesSmoothlyAndEndPlaybackClearsStrongCallbacks() {
        val reported = mutableListOf<Double>()
        CaptionManager.onProgressChanged = { reported.add(it) }
        CaptionManager.onTogglePlay = {}
        CaptionManager.onPrevious = {}
        CaptionManager.onNext = {}
        CaptionManager.onMarkHeard = {}
        CaptionManager.onJumpToSource = {}
        CaptionManager.onChangeRate = {}

        val now = System.nanoTime() / 1_000_000L
        CaptionManager.updatePlayback(
            nextLine = CaptionLiveLine(
                source = CaptionSourceKind.BOOK,
                bookTitle = "红楼梦",
                text = "满纸荒唐言，一把辛酸泪。",
                lineIndex = 0,
            ),
            durationMs = 2000.0,
            elapsedMs = 0.0,
            playing = true,
            rate = 1.0,
        )
        assertEquals(0.0, CaptionManager.progress, 0.01)

        val mid = CaptionManager.stepProgress(nowMs = now + 1000L)
        assertTrue("Expected progress around 0.5, got $mid", mid in 0.45..0.55)
        assertTrue("onProgressChanged should fire when progress advances", reported.isNotEmpty())

        val end = CaptionManager.stepProgress(nowMs = now + 2600L)
        assertEquals(1.0, end, 0.001)

        // Ending a different source must NOT clobber the active BOOK session
        CaptionManager.endPlayback(CaptionSourceKind.PDF)
        assertTrue(CaptionManager.isSessionActive)

        // Ending the active source must stop playback and release every strong callback ref
        CaptionManager.endPlayback(CaptionSourceKind.BOOK)
        assertFalse(CaptionManager.isSessionActive)
        assertFalse(CaptionManager.isPlaying)
        assertNull(CaptionManager.onTogglePlay)
        assertNull(CaptionManager.onPrevious)
        assertNull(CaptionManager.onNext)
        assertNull(CaptionManager.onMarkHeard)
        assertNull(CaptionManager.onJumpToSource)
        assertNull(CaptionManager.onChangeRate)
    }

    @Test
    fun idleDisplayNeverForcesArbitraryBookAndCatalogFiltersWork() {
        CaptionManager.endPlayback()
        assertFalse(CaptionManager.effectiveShowCover)
        assertFalse(CaptionManager.canMarkHeard)
        assertFalse(CaptionManager.triggerMarkHeard())
        val idle = CaptionManager.displayLine()
        assertNull(idle.bookId)
        assertFalse(idle.bookTitle.contains("红楼梦"))
        assertFalse(CaptionManager.sampleLine(CaptionStyleId.CLASSIC).bookTitle.contains("红楼梦"))
        assertFalse(CaptionBackdropPreset.PAPER.isDarkSurface(systemDark = true))
        assertTrue(CaptionBackdropPreset.PINE.isDarkSurface(systemDark = false))

        // Catalog filtering (all / reading / audiobook / collection + search)
        val items = listOf(
            CaptionBookItem("b1", "呐喊", "鲁迅", null, uniffi.yuyue_core.BookFormat.EPUB, uniffi.yuyue_core.ReadingStatus.READING, 0.35, 0u, 300L, 100L, listOf("c1")),
            CaptionBookItem("b2", "三体", "刘慈欣", null, uniffi.yuyue_core.BookFormat.AUDIO, uniffi.yuyue_core.ReadingStatus.WANT, 0.0, 0u, null, 200L, listOf("c2")),
            CaptionBookItem("b3", "朝花夕拾", "鲁迅", null, uniffi.yuyue_core.BookFormat.TXT, uniffi.yuyue_core.ReadingStatus.FINISHED, 1.0, 0u, 150L, 50L, listOf("c1")),
        )
        assertEquals(listOf("b1", "b2", "b3"), CaptionManager.filterCatalog(items, CaptionBookFilter.All, "").map { it.id })
        assertEquals(listOf("b1"), CaptionManager.filterCatalog(items, CaptionBookFilter.Reading, "").map { it.id })
        assertEquals(listOf("b2"), CaptionManager.filterCatalog(items, CaptionBookFilter.Audiobook, "").map { it.id })
        assertEquals(listOf("b1", "b3"), CaptionManager.filterCatalog(items, CaptionBookFilter.Collection("c1"), "").map { it.id })
        assertEquals(listOf("b1", "b3"), CaptionManager.filterCatalog(items, CaptionBookFilter.All, "鲁迅").map { it.id })
        assertEquals(listOf("b2"), CaptionManager.filterCatalog(items, CaptionBookFilter.All, "三体").map { it.id })

        // In-memory catalog sync updates catalogRevision without invalidating revision
        val revBefore = CaptionManager.revision
        val catRevBefore = CaptionManager.catalogRevision
        CaptionManager.syncCatalog(emptyList(), emptyList())
        assertEquals(revBefore, CaptionManager.revision)
        assertTrue(CaptionManager.catalogRevision >= catRevBefore)

        val prevPlayBook = CaptionManager.onPlayBook
        var switched: Pair<String, Boolean>? = null
        try {
            CaptionManager.onPlayBook = { id, ensure ->
                switched = id to ensure
                true
            }
            // Idle Play must NEVER arbitrarily start a random book
            CaptionManager.triggerPlayOrOpen(context = null)
            assertNull(switched)
            // Explicit book switch starts background playback
            assertTrue(CaptionManager.switchToBook("b1", context = null))
            assertEquals("b1" to true, switched)

            // Ending an older book must NOT clobber the newly switched active book
            CaptionManager.updatePlayback(
                nextLine = CaptionLiveLine(source = CaptionSourceKind.BOOK, bookId = "b1", bookTitle = "呐喊", text = "第一句。"),
                durationMs = 2000.0,
                elapsedMs = 0.0,
                playing = true,
                rate = 1.0,
            )
            CaptionManager.endPlayback(CaptionSourceKind.BOOK, bookId = "old-book")
            assertTrue(CaptionManager.isSessionActive)
            assertEquals("b1", CaptionManager.activeBookId)
            CaptionManager.endPlayback(CaptionSourceKind.BOOK, bookId = "b1")
            assertFalse(CaptionManager.isSessionActive)
        } finally {
            CaptionManager.onPlayBook = prevPlayBook
        }
    }

    @Test
    fun customBackdropColorImageAndTextPolarityWork() {
        val prevBackdrop = CaptionManager.backdrop
        val prevParams = CaptionManager.settings.styleParamsJson
        try {
            CaptionManager.setCustomBgColor("#f4ead5")
            assertEquals(CaptionBackdropPreset.CUSTOM, CaptionManager.backdrop)
            assertEquals("#F4EAD5", CaptionManager.customBgColorHex)
            assertFalse(CaptionManager.isEffectiveBackdropDark(systemDark = true))

            CaptionManager.setCustomBgColor("#1E293B")
            assertTrue(CaptionManager.isEffectiveBackdropDark(systemDark = false))

            CaptionManager.setBgImage("aabbccdd11223344.jpg", uniffi.yuyue_core.PaperImageMode.TILE, 0.72)
            CaptionManager.setBgTextTheme("dark")
            assertEquals("aabbccdd11223344.jpg", CaptionManager.bgImage)
            assertEquals(uniffi.yuyue_core.PaperImageMode.TILE, CaptionManager.bgImageMode)
            assertEquals(0.72, CaptionManager.bgImageOpacity, 0.001)
            assertEquals("dark", CaptionManager.bgTextTheme)
            assertFalse(CaptionManager.isEffectiveBackdropDark(systemDark = true))

            // Resetting style defaults and applying literary presets must preserve custom backdrop keys
            CaptionManager.resetCurrentStyleDefaults()
            assertEquals("#1E293B", CaptionManager.customBgColorHex)
            assertEquals("aabbccdd11223344.jpg", CaptionManager.bgImage)
            assertEquals(uniffi.yuyue_core.PaperImageMode.TILE, CaptionManager.bgImageMode)
            assertEquals("dark", CaptionManager.bgTextTheme)

            CaptionManager.updateSettings(CaptionManager.presets.first().apply)
            assertEquals("#1E293B", CaptionManager.customBgColorHex)
            assertEquals("aabbccdd11223344.jpg", CaptionManager.bgImage)
            assertEquals("dark", CaptionManager.bgTextTheme)

            CaptionManager.setBgImage(null)
            CaptionManager.setBgTextTheme("auto")
            assertNull(CaptionManager.bgImage)
            assertEquals("auto", CaptionManager.bgTextTheme)
        } finally {
            CaptionManager.updateBackdrop(prevBackdrop)
            CaptionManager.updateSettings { it.copy(styleParamsJson = prevParams) }
        }
    }

    @Test
    fun islandPresentationSettingsAndSpeedHelpersPreserveAcrossPresets() {
        val prevParams = CaptionManager.settings.styleParamsJson
        val prevRate = CaptionManager.playbackRate
        val prevSeek = CaptionManager.onSeekLine
        try {
            CaptionManager.setPresentationMode(CaptionPresentationMode.ISLAND)
            CaptionManager.setIslandShape(CaptionIslandShape.FLOATING)
            CaptionManager.setIslandCompact(CaptionIslandCompactMode.MINIMAL)
            CaptionManager.setIslandHoverExpand(false)
            CaptionManager.setIslandMaxDodge(false)
            assertEquals(CaptionPresentationMode.ISLAND, CaptionManager.presentationMode)
            assertEquals(CaptionIslandShape.FLOATING, CaptionManager.islandShape)
            assertEquals(CaptionIslandCompactMode.MINIMAL, CaptionManager.islandCompact)
            assertFalse(CaptionManager.islandHoverExpand)
            assertFalse(CaptionManager.islandMaxDodge)

            CaptionManager.resetCurrentStyleDefaults()
            assertEquals(CaptionPresentationMode.ISLAND, CaptionManager.presentationMode)
            assertEquals(CaptionIslandShape.FLOATING, CaptionManager.islandShape)
            assertEquals(CaptionIslandCompactMode.MINIMAL, CaptionManager.islandCompact)

            CaptionManager.updateSettings(CaptionManager.presets.first().apply)
            assertEquals(CaptionPresentationMode.ISLAND, CaptionManager.presentationMode)
            assertEquals(CaptionIslandCompactMode.MINIMAL, CaptionManager.islandCompact)

            CaptionManager.setRate(1.0)
            CaptionManager.stepRate(1)
            assertTrue(CaptionManager.rateMatches(CaptionManager.playbackRate, 1.2))
            CaptionManager.stepRate(-1)
            assertTrue(CaptionManager.rateMatches(CaptionManager.playbackRate, 1.0))
            CaptionManager.nudgeRate(0.1)
            assertEquals(1.1, CaptionManager.playbackRate, 0.01)
            CaptionManager.setRate(3.0)
            CaptionManager.cycleRate()
            assertTrue(CaptionManager.rateMatches(CaptionManager.playbackRate, 0.8))

            var sought: Int? = null
            CaptionManager.onSeekLine = { sought = it }
            CaptionManager.updatePlayback(
                nextLine = CaptionLiveLine(
                    source = CaptionSourceKind.BOOK,
                    bookId = "b-island",
                    bookTitle = "呐喊",
                    text = "第一句。",
                    lineIndex = 1,
                    totalLines = 10,
                    remainingSeconds = 180,
                ),
                durationMs = 2000.0,
                elapsedMs = 0.0,
                playing = true,
                rate = 1.2,
            )
            CaptionManager.seekLine(4)
            assertEquals(4, sought)
        } finally {
            CaptionManager.endPlayback()
            CaptionManager.onSeekLine = prevSeek
            CaptionManager.setRate(prevRate)
            CaptionManager.updateSettings { it.copy(styleParamsJson = prevParams) }
        }
    }
}
