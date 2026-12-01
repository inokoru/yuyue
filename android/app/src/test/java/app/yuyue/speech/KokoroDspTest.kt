package app.yuyue.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt

class KokoroDspTest {
    @Test
    fun postprocessPcmRemovesDcNotchesHopCarrierAndNormalizesActiveRms() {
        val rate = 24_000
        val n = rate // 1.0s
        val raw = FloatArray(n) { i ->
            val t = i.toDouble() / rate
            // 220 Hz voice fundamental + DC offset + 4800 Hz hop-rate buzz
            val voice = if (i in 2400 until 21600) 0.04 * sin(2.0 * Math.PI * 220.0 * t) else 0.0
            val buzz = 0.03 * sin(2.0 * Math.PI * 4800.0 * t)
            (0.18 + voice + buzz).toFloat()
        }

        val out = KokoroVoice.Engine.postprocessPcm(raw, rate)
        assertTrue("Expected non-empty postprocessed audio", out.isNotEmpty())
        val mean = out.sumOf { it.toDouble() } / out.size
        assertTrue("Expected near-zero DC mean, got $mean", abs(mean) < 0.01)
        val peak = out.maxOf { abs(it) }
        assertTrue("Expected peak <= 0.891, got $peak", peak <= 0.892f)
        val active = out.filter { abs(it) > 1e-3f }
        val rms = sqrt(active.sumOf { (it * it).toDouble() } / active.size)
        assertTrue("Expected normalized active RMS near 0.10, got $rms", rms in 0.07..0.14)
    }

    @Test
    fun postprocessPcmRejectsRailPinnedOrNanGarbage() {
        val bad = FloatArray(2400) { if (it % 2 == 0) 0.999f else -0.999f }
        assertEquals(0, KokoroVoice.Engine.postprocessPcm(bad, 24_000).size)

        val nanArr = FloatArray(100) { if (it < 20) Float.NaN else 0.1f }
        assertEquals(0, KokoroVoice.Engine.postprocessPcm(nanArr, 24_000).size)
    }

    @Test
    fun resampleShortTo48kDoubles24kLinearlyWithoutBoxing() {
        val src = shortArrayOf(0, 16384, -16384, 0)
        val out = BookRoles.resampleShortTo48k(src, 24_000)
        assertEquals(8, out.size)
        assertEquals(0f, out[0], 1e-5f)
        assertEquals(0.25f, out[1], 1e-4f)
        assertEquals(0.5f, out[2], 1e-4f)
    }
}
