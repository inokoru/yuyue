package app.yuyue.reader

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import app.yuyue.shelf.ShelfSyncStatus
import app.yuyue.sync.Sync
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ImageLightboxAndShelfSyncTest {

    @Test
    fun resourcePathExtractionPreservesPercentEncodingAndRejectsDataUris() {
        assertEquals(
            "/book/demo/r/OEBPS/Images/_*%3Alogo.png",
            ReaderImageLightboxMath.extractResourcePath("https://yuyue.app/book/demo/r/OEBPS/Images/_*%3Alogo.png?v=1"),
        )
        assertEquals(
            "/book/demo/r/cover.jpg",
            ReaderImageLightboxMath.extractResourcePath("/book/demo/r/cover.jpg"),
        )
        assertNull(ReaderImageLightboxMath.extractResourcePath("data:image/png;base64,AAAA"))
        assertNull(ReaderImageLightboxMath.extractResourcePath("https://example.com/other.png"))
    }

    @Test
    fun dataUriDecodingSupportsBase64AndUrlEncodedPayloads() {
        val decodedB64 = ReaderImageLightboxMath.decodeDataUri("data:image/png;base64,AQID")
        assertNotNull(decodedB64)
        assertArrayEquals(byteArrayOf(1, 2, 3), decodedB64)

        val raw = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
        val encoded = "data:image/svg+xml;charset=utf-8,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%3E%3C%2Fsvg%3E"
        assertArrayEquals(raw.toByteArray(Charsets.UTF_8), ReaderImageLightboxMath.decodeDataUri(encoded))
        assertNull(ReaderImageLightboxMath.decodeDataUri("https://yuyue.app/book/b1/r/a.png"))
    }

    @Test
    fun inSampleSizeKeepsDenseDiagramsSharpAndPreventsHugeOom() {
        assertEquals(1, ReaderImageLightboxMath.computeInSampleSize(2400, 1800))
        assertEquals(1, ReaderImageLightboxMath.computeInSampleSize(4096, 3000))
        assertEquals(2, ReaderImageLightboxMath.computeInSampleSize(6000, 3000))
        assertEquals(4, ReaderImageLightboxMath.computeInSampleSize(12000, 8000))
    }

    @Test
    fun clampOffsetKeepsZoomedImageWithinViewportBoundsAndStepsZoomCleanly() {
        val container = IntSize(400, 800)
        // At 1x scale, offset snaps to zero.
        assertEquals(Offset.Zero, ReaderImageLightboxMath.clampOffset(Offset(90f, -60f), 1f, 800, 400, container))

        // 800x400 fits into 400x800 as 400x200. At 3x -> 1200x600: maxX = (1200-400)/2 = 400, maxY = 0 (600 < 800).
        val clamped = ReaderImageLightboxMath.clampOffset(Offset(999f, -200f), 3f, 800, 400, container)
        assertEquals(400f, clamped.x, 0.01f)
        assertEquals(0f, clamped.y, 0.01f)

        assertEquals(1.5f, ReaderImageLightboxMath.stepZoom(1f, zoomIn = true), 0.001f)
        assertEquals(2f, ReaderImageLightboxMath.stepZoom(1.5f, zoomIn = true), 0.001f)
        assertEquals(5f, ReaderImageLightboxMath.stepZoom(5f, zoomIn = true), 0.001f)
        assertEquals(2f, ReaderImageLightboxMath.stepZoom(2.5f, zoomIn = false), 0.001f)
        assertEquals(1f, ReaderImageLightboxMath.stepZoom(1f, zoomIn = false), 0.001f)
    }

    @Test
    fun shelfSyncStatusReflectsIdleSyncingFailedAndConflictStates() {
        val id = { s: String -> s }
        val agoStub = { _: Long, _: Long -> "刚刚" }

        // Disabled + idle -> hidden on shelf.
        assertNull(ShelfSyncStatus.resolve(on = false, state = Sync.State.Idle, lastSynced = null, tr = id))

        // Syncing -> accent spinner state, quick sync button disabled.
        val syncing = ShelfSyncStatus.resolve(on = true, state = Sync.State.Syncing, lastSynced = 1000L, tr = id)
        assertNotNull(syncing)
        assertEquals(ShelfSyncStatus.Tone.Syncing, syncing!!.tone)
        assertEquals("正在同步…", syncing.label)
        assertFalse(syncing.canSyncNow)

        // Failed -> danger state, still allows retry when enabled.
        val failed = ShelfSyncStatus.resolve(on = true, state = Sync.State.Failed("timeout"), lastSynced = 1000L, tr = id)
        assertNotNull(failed)
        assertEquals(ShelfSyncStatus.Tone.Failed, failed!!.tone)
        assertEquals("同步未成功", failed.label)
        assertTrue(failed.canSyncNow)

        // Idle + synced -> green ok state with relative time.
        val synced = ShelfSyncStatus.resolve(
            on = true,
            state = Sync.State.Idle,
            lastSynced = 1000L,
            nowMs = 2000L,
            formatAgo = agoStub,
            tr = id,
        )
        assertNotNull(synced)
        assertEquals(ShelfSyncStatus.Tone.Ok, synced!!.tone)
        assertEquals("已同步 · 刚刚", synced.label)
        assertTrue(synced.canSyncNow)

        // Idle + enabled + never synced yet -> connected state.
        val connected = ShelfSyncStatus.resolve(on = true, state = Sync.State.Idle, lastSynced = null, tr = id)
        assertEquals(ShelfSyncStatus.Tone.Ok, connected!!.tone)
        assertEquals("已连接", connected.label)

        // Conflicts -> surfaced clearly.
        val conflicted = ShelfSyncStatus.resolve(on = true, state = Sync.State.Idle, lastSynced = 1000L, conflictCount = 2, tr = id)
        assertEquals(ShelfSyncStatus.Tone.Failed, conflicted!!.tone)
        assertEquals("同步冲突", conflicted.label)
    }
}
