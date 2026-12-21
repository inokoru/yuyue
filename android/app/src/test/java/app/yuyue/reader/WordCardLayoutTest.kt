package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.ceil

class WordCardLayoutTest {

    @Test
    fun contentHeightPxNeverExceedsCssPixelBoundaryAcrossFractionalDensities() {
        val densities = floatArrayOf(
            1.0f, 1.25f, 1.5f, 1.75f, 2.0f, 2.25f, 2.5f, 2.55f,
            2.625f, 2.7f, 2.75f, 2.8125f, 3.0f, 3.0625f, 3.25f, 3.5f, 4.0f,
        )
        for (scale in densities) {
            for (cssHeight in listOf(24, 96, 187, 211, 240, 319, 420, 640)) {
                val px = WordCardLayout.contentHeightPx(cssHeight, scale)
                assertTrue("Expected positive pixels for css=$cssHeight scale=$scale", px > 0)
                // Floor must never round above the exact CSS-to-pixel product, avoiding
                // the ceil(ceil(H / scale) * scale) growth cascade on fractional densities.
                assertTrue(
                    "px=$px exceeded css=$cssHeight * scale=$scale",
                    px <= cssHeight * scale.toDouble() + 1e-6,
                )
                assertTrue(
                    "ceil(px / scale) exceeded cssHeight for css=$cssHeight scale=$scale",
                    ceil(px / scale.toDouble()).toInt() <= cssHeight,
                )
            }
        }
    }

    @Test
    fun contentHeightPxRejectsNonPositiveAndNonFiniteInputs() {
        assertEquals(0, WordCardLayout.contentHeightPx(0, 2.75f))
        assertEquals(0, WordCardLayout.contentHeightPx(-10, 2.75f))
        assertEquals(0, WordCardLayout.contentHeightPx(200, 0f))
        assertEquals(0, WordCardLayout.contentHeightPx(200, -2f))
        assertEquals(0, WordCardLayout.contentHeightPx(200, Float.NaN))
        assertEquals(0, WordCardLayout.contentHeightPx(200, Float.POSITIVE_INFINITY))
    }

    @Test
    fun placePutsCardBelowWordWhenSpaceBelowSuffices() {
        val p = WordCardLayout.place(
            containerWidthPx = 1080,
            containerHeightPx = 2400,
            cardWidthPx = 960,
            cardHeightPx = 900,
            horizontalInsetPx = 44f,
            wordTopPx = 400f,
            wordBottomPx = 460f,
            wordMidXPx = 540f,
            minYPx = 154f,
            bottomMarginPx = 33f,
            gapPx = 28f,
        )
        assertTrue(p.placeBelow)
        assertEquals(60, p.x)
        assertEquals(488, p.y)
        assertEquals(0f, p.originY, 1e-5f)
        assertEquals(0.5f, p.originX, 1e-3f)
    }

    @Test
    fun placePutsExpandedCardAboveWordWhenBelowOverflows() {
        val p = WordCardLayout.place(
            containerWidthPx = 1080,
            containerHeightPx = 2400,
            cardWidthPx = 960,
            cardHeightPx = 1150,
            horizontalInsetPx = 44f,
            wordTopPx = 1400f,
            wordBottomPx = 1460f,
            wordMidXPx = 200f,
            minYPx = 154f,
            bottomMarginPx = 33f,
            gapPx = 28f,
        )
        assertFalse(p.placeBelow)
        assertEquals(1400 - 1150 - 28, p.y)
        assertEquals(1f, p.originY, 1e-5f)
        assertTrue(p.originX in 0.15f..0.85f)
    }

    @Test
    fun placeClampsTallCardToMinYWhenAboveHasMoreRoom() {
        val p = WordCardLayout.place(
            containerWidthPx = 1080,
            containerHeightPx = 2400,
            cardWidthPx = 960,
            cardHeightPx = 1400,
            horizontalInsetPx = 44f,
            wordTopPx = 1400f,
            wordBottomPx = 1460f,
            wordMidXPx = null,
            minYPx = 154f,
            bottomMarginPx = 33f,
            gapPx = 28f,
        )
        assertFalse(p.placeBelow)
        assertEquals(154, p.y)
        assertEquals(0.5f, p.originX, 1e-5f)
        assertEquals(1f, p.originY, 1e-5f)
    }

    @Test
    fun placeClampsTallCardToMaxYWhenBelowHasMoreRoom() {
        val p = WordCardLayout.place(
            containerWidthPx = 1080,
            containerHeightPx = 2400,
            cardWidthPx = 960,
            cardHeightPx = 1600,
            horizontalInsetPx = 44f,
            wordTopPx = 800f,
            wordBottomPx = 860f,
            wordMidXPx = 1050f,
            minYPx = 154f,
            bottomMarginPx = 33f,
            gapPx = 28f,
        )
        assertTrue(p.placeBelow)
        assertEquals(2400 - 1600 - 33, p.y)
        assertEquals(0.85f, p.originX, 1e-5f)
        assertEquals(0f, p.originY, 1e-5f)
    }

    @Test
    fun resolveTapTransitionsDirectlyToNextWordAndTogglesSameWord() {
        val current = WordLookup(
            word = "your",
            section = 1,
            start = TextPoint(2, 10),
            end = TextPoint(2, 14),
            context = "express general properties of your system",
            rect = TextRect(40.0, 80.0, 42.0, 20.0),
        )
        assertEquals(
            WordLookup.TapAction.LOOK_UP,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(1, 30),
                tappedEnd = TextPoint(1, 35),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
        assertEquals(
            WordLookup.TapAction.LOOK_UP,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(4, 2),
                tappedEnd = TextPoint(4, 6),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
        assertEquals(
            WordLookup.TapAction.DISMISS,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(2, 10),
                tappedEnd = TextPoint(2, 14),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
        assertEquals(
            WordLookup.TapAction.DISMISS,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = null,
                tappedEnd = null,
                hasWord = false,
                hasLink = false,
                hasMark = false,
            ),
        )
        assertEquals(
            WordLookup.TapAction.DISMISS,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(1, 30),
                tappedEnd = TextPoint(1, 35),
                hasWord = true,
                hasLink = true,
                hasMark = false,
            ),
        )
        // Highlighted foreign words still transition directly while sequential lookup is active.
        assertEquals(
            WordLookup.TapAction.LOOK_UP,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(1, 30),
                tappedEnd = TextPoint(1, 35),
                hasWord = true,
                hasLink = false,
                hasMark = true,
            ),
        )
        assertEquals(
            WordLookup.TapAction.DISMISS,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = null,
                tappedEnd = null,
                hasWord = false,
                hasLink = false,
                hasMark = true,
            ),
        )
    }

    @Test
    fun queryFromSelectionCleansWordsAndRejectsLongSentences() {
        assertEquals("silhouette", WordLookup.queryFromSelection("silhouette"))
        assertEquals("wavered", WordLookup.queryFromSelection("  “wavered,” "))
        assertEquals("don't", WordLookup.queryFromSelection("don’t"))
        assertEquals("on the other hand", WordLookup.queryFromSelection("on the other hand"))
        assertEquals(null, WordLookup.queryFromSelection("The silhouette of a moving cat wavered across the moonlight."))
        assertEquals(null, WordLookup.queryFromSelection("first line\nsecond line"))
        assertEquals(null, WordLookup.queryFromSelection("..."))
        assertEquals("一举两得", WordLookup.queryFromSelection("一举两得"))
        assertEquals(null, WordLookup.queryFromSelection("这是一整句很长很长的中文句子不应该被当成词典词条来查"))
    }

    @Test
    fun resolveTapDistinguishesTranslationWordsAndTextPointPreservesTrKey() {
        val trStart = TextPoint(s = 0, o = 29, tr = 2)
        val trEnd = TextPoint(s = 0, o = 39, tr = 2)
        assertEquals(2, trStart.tr)
        val current = WordLookup(
            word = "cultivator",
            section = 1,
            start = trStart,
            end = trEnd,
            context = "The young cultivator gazed across the misty valley!",
            rect = TextRect(118.0, 286.0, 64.0, 18.0),
            lang = "en",
        )
        assertEquals(true, current.isTranslation)
        assertEquals("en", current.lang)

        // Same s/o without `tr` is a distinct point in original text, not the same translation word.
        assertEquals(
            WordLookup.TapAction.LOOK_UP,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(s = 0, o = 29),
                tappedEnd = TextPoint(s = 0, o = 39),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
        // Another word in the same `<yy-tr>` switches immediately.
        assertEquals(
            WordLookup.TapAction.LOOK_UP,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(s = 0, o = 56, tr = 2),
                tappedEnd = TextPoint(s = 0, o = 62, tr = 2),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
        // Re-tapping the exact same translation word dismisses the card.
        assertEquals(
            WordLookup.TapAction.DISMISS,
            WordLookup.resolveTap(
                current = current,
                section = 1,
                tappedStart = TextPoint(s = 0, o = 29, tr = 2),
                tappedEnd = TextPoint(s = 0, o = 39, tr = 2),
                hasWord = true,
                hasLink = false,
                hasMark = false,
            ),
        )
    }
}
