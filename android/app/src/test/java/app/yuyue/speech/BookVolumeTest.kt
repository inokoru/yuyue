package app.yuyue.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BookVolumeTest {

    @Test
    fun defaultsToFollowSystemWithFullPassThrough() {
        val store = mutableMapOf<String, Any?>()
        val state = BookVolumeStore.load(
            bookID = "book-a",
            readBool = { k, d -> (store[k] as? Boolean) ?: d },
            readFloat = { k, d -> (store[k] as? Float) ?: d },
        )

        assertTrue(state.followSystem)
        assertEquals(1.0f, state.effectiveGain, 0.0001f)
        assertEquals(100, state.percent)
        assertFalse(state.isBoosted)
    }

    @Test
    fun perBookPersistenceNeverOverwritesAnotherBookAndPreservesBoost() {
        val store = mutableMapOf<String, Any?>()
        val readBool: (String, Boolean) -> Boolean = { k, d -> (store[k] as? Boolean) ?: d }
        val readFloat: (String, Float) -> Float = { k, d -> (store[k] as? Float) ?: d }
        val write: (String, Any?) -> Unit = { k, v -> store[k] = v }

        BookVolumeStore.save("book-a", BookVolumeStore.State(followSystem = false, volume = 0.42f), write)
        BookVolumeStore.save("book-b", BookVolumeStore.State(followSystem = false, volume = 1.35f), write)

        val a = BookVolumeStore.load("book-a", readBool, readFloat)
        val b = BookVolumeStore.load("book-b", readBool, readFloat)
        val c = BookVolumeStore.load("book-c", readBool, readFloat)

        assertFalse(a.followSystem)
        assertEquals(0.42f, a.clampedVolume, 0.0001f)
        assertFalse(a.isBoosted)

        assertFalse(b.followSystem)
        assertEquals(1.35f, b.clampedVolume, 0.0001f)
        assertEquals(135, b.percent)
        assertTrue(b.isBoosted)

        assertTrue(c.followSystem)
        assertEquals(1.0f, c.effectiveGain, 0.0001f)

        // Turning followSystem back on preserves the remembered custom level for book-b only.
        BookVolumeStore.save("book-b", BookVolumeStore.State(followSystem = true, volume = b.clampedVolume), write)
        val bFollow = BookVolumeStore.load("book-b", readBool, readFloat)
        assertTrue(bFollow.followSystem)
        assertEquals(1.0f, bFollow.effectiveGain, 0.0001f)
        assertEquals(1.35f, bFollow.clampedVolume, 0.0001f)
        assertEquals(0.42f, BookVolumeStore.load("book-a", readBool, readFloat).clampedVolume, 0.0001f)
    }

    @Test
    fun barRatioMapsTwelveBaseAndFourBoostSegmentsWithMagneticSnapAt100() {
        assertEquals(0.0f, BookVolumeStore.volumeFromBarRatio(0.0f), 0.0001f)
        assertEquals(0.5f, BookVolumeStore.volumeFromBarRatio(0.375f), 0.0001f)
        // Magnetic snap right around the 12/16 (0.75) detent -> exact 1.0f
        assertEquals(1.0f, BookVolumeStore.volumeFromBarRatio(0.735f), 0.0001f)
        assertEquals(1.0f, BookVolumeStore.volumeFromBarRatio(0.75f), 0.0001f)
        assertEquals(1.0f, BookVolumeStore.volumeFromBarRatio(0.76f), 0.0001f)
        // Boost region above detent -> 100%..150%
        assertEquals(1.25f, BookVolumeStore.volumeFromBarRatio(0.875f), 0.0001f)
        assertEquals(1.50f, BookVolumeStore.volumeFromBarRatio(1.0f), 0.0001f)
    }

    @Test
    fun resolvePlaybackGainDecomposesLinearAndLoudnessBoostCleanly() {
        val boosted = BookVolumeStore.State(followSystem = false, volume = 1.5f)
        val full = BookVolumeStore.resolvePlaybackGain(baseGain = 1.0f, state = boosted, fadeFactor = 1.0f)
        assertEquals(1.0f, full.linearVolume, 0.0001f)
        assertEquals(1.5f, full.boostGain, 0.0001f)
        assertEquals(352, full.boostMillibels) // +3.52 dB

        // Sleep fade smoothly reduces combined gain below 1.0
        val faded = BookVolumeStore.resolvePlaybackGain(baseGain = 1.0f, state = boosted, fadeFactor = 0.5f)
        assertEquals(0.75f, faded.linearVolume, 0.0001f)
        assertEquals(1.0f, faded.boostGain, 0.0001f)
        assertEquals(0, faded.boostMillibels)

        // Clamping & NaN resilience (max 1.5f)
        assertEquals(1.0f, BookVolumeStore.clamp(Float.NaN), 0.0001f)
        assertEquals(0.0f, BookVolumeStore.clamp(-0.5f), 0.0001f)
        assertEquals(1.5f, BookVolumeStore.clamp(2.4f), 0.0001f)
    }

    @Test
    fun toggleMuteExitsFollowSystemAndRestoresLastAudibleLevel() {
        val (mutedFromBoost, rem1) = BookVolumeStore.toggleMute(
            current = BookVolumeStore.State(followSystem = false, volume = 1.35f),
            lastNonZero = 0.7f,
        )
        assertFalse(mutedFromBoost.followSystem)
        assertEquals(0.0f, mutedFromBoost.clampedVolume, 0.0001f)
        assertEquals(1.35f, rem1, 0.0001f)

        val (restored, _) = BookVolumeStore.toggleMute(mutedFromBoost, rem1)
        assertEquals(1.35f, restored.clampedVolume, 0.0001f)
    }
}
