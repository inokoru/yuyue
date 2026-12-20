package app.yuyue.reader

import android.view.KeyEvent
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class VolumeKeysTest {

    @Before
    fun setUp() {
        VolumeKeys.clear()
    }

    @After
    fun tearDown() {
        VolumeKeys.clear()
    }

    @Test
    fun `maps volume down to forward and volume up to backward`() {
        assertEquals(true, VolumeKeys.forwardFor(KeyEvent.KEYCODE_VOLUME_DOWN))
        assertEquals(false, VolumeKeys.forwardFor(KeyEvent.KEYCODE_VOLUME_UP))
        assertNull(VolumeKeys.forwardFor(KeyEvent.KEYCODE_SPACE))
    }

    @Test
    fun `defaults to enabled for backwards compatibility`() {
        assertEquals("reader.volumeKeys", PageTurnPrefs.VOLUME_KEYS_KEY)
        assertTrue(PageTurnPrefs.VOLUME_KEYS_DEFAULT)
        assertTrue(PageTurnPrefs.volumeKeys)
    }

    @Test
    fun `consumes key up only when matching key down was consumed`() {
        val turns = mutableListOf<Boolean>()
        VolumeKeys.handler = { forward ->
            turns.add(forward)
            true
        }

        assertTrue(VolumeKeys.onVolumeKeyDown(KeyEvent.KEYCODE_VOLUME_DOWN, enabled = true))
        assertEquals(listOf(true), turns)
        assertTrue(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_DOWN))
        // Repeated or unpaired key up is not consumed.
        assertFalse(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_DOWN))
        assertFalse(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_UP))
    }

    @Test
    fun `disabled setting bypasses handler and lets system handle volume keys`() {
        var calls = 0
        VolumeKeys.handler = {
            calls++
            true
        }

        assertFalse(VolumeKeys.onVolumeKeyDown(KeyEvent.KEYCODE_VOLUME_DOWN, enabled = false))
        assertFalse(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_DOWN))
        assertEquals(0, calls)

        // Pen gestures invoke VolumeKeys.handler directly and continue working while volume keys are off.
        assertEquals(true, VolumeKeys.handler?.invoke(true))
        assertEquals(1, calls)
    }

    @Test
    fun `declined page turn does not swallow matching key up`() {
        VolumeKeys.handler = { false }

        assertFalse(VolumeKeys.onVolumeKeyDown(KeyEvent.KEYCODE_VOLUME_UP, enabled = true))
        assertFalse(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_UP))
    }

    @Test
    fun `resetPressedKeys and guarded clear keep handler lifecycle safe`() {
        val first: (Boolean) -> Boolean = { true }
        val second: (Boolean) -> Boolean = { true }

        VolumeKeys.handler = first
        assertTrue(VolumeKeys.onVolumeKeyDown(KeyEvent.KEYCODE_VOLUME_DOWN, enabled = true))
        VolumeKeys.resetPressedKeys()
        assertFalse(VolumeKeys.onVolumeKeyUp(KeyEvent.KEYCODE_VOLUME_DOWN))

        // Clearing with a stale handler must not erase a newly attached reader's handler.
        VolumeKeys.handler = second
        VolumeKeys.clear(first)
        assertSame(second, VolumeKeys.handler)

        VolumeKeys.clear(second)
        assertNull(VolumeKeys.handler)
    }
}
