package app.yuyue.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.CastMood
import uniffi.yuyue_core.TheatreCompiledLine
import uniffi.yuyue_core.TheatreEventKind
import uniffi.yuyue_core.TheatreScene

class TheatreWorkerTest {

    @Test
    fun encodeAndMeasureMonoPcm16WavDuration() {
        val samples = List(24_000) { 0.0f } // exactly 1.0 second at 24 kHz
        val wav = TheatreWorker.encodePcm16MonoWav(samples, 24_000)
        assertTrue(wav.size == 44 + 24_000 * 2)
        assertEquals(1000u, TheatreWorker.wavDurationMs(wav))
    }

    @Test
    fun distributeTimingsProportionallyCoversDuration() {
        val lines = listOf(
            TheatreCompiledLine(
                eventIndex = 0u,
                kind = TheatreEventKind.NARRATION,
                speakerId = "narrator",
                voiceId = "v1",
                voicePersona = "",
                text = "一二三四",
                direction = "",
                mood = CastMood.NEUTRAL,
                prevContext = null,
                pauseAfterMs = 0u,
                overlapPrevMs = 0u,
                sourceSentence = 1u,
            ),
            TheatreCompiledLine(
                eventIndex = 1u,
                kind = TheatreEventKind.PAUSE,
                speakerId = null,
                voiceId = "",
                voicePersona = "",
                text = "",
                direction = "",
                mood = CastMood.NEUTRAL,
                prevContext = null,
                pauseAfterMs = 800u,
                overlapPrevMs = 0u,
                sourceSentence = 1u,
            ),
            TheatreCompiledLine(
                eventIndex = 2u,
                kind = TheatreEventKind.DIALOGUE,
                speakerId = "s1",
                voiceId = "v2",
                voicePersona = "",
                text = "一二三四五六七八",
                direction = "低声",
                mood = CastMood.SOFT,
                prevContext = null,
                pauseAfterMs = 0u,
                overlapPrevMs = 0u,
                sourceSentence = 2u,
            ),
        )
        val timings = TheatreWorker.distributeTimingsProportionally(lines, 3000u)
        assertEquals(2, timings.size)
        assertEquals(0u, timings[0].startMs)
        assertEquals(1000u, timings[0].endMs)
        assertEquals(1000u, timings[1].startMs)
        assertEquals(3000u, timings[1].endMs)
    }

    @Test
    fun playableRelPathFallsBackToPreservedV1DuringRetake() {
        val base = TheatreScene(
            sceneIndex = 0u,
            title = "第一场",
            firstSentence = 0u,
            lastSentence = 5u,
            acousticSpace = "木屋",
            ambienceCue = "雨声",
            bgmCue = null,
            speakers = emptyList(),
            events = emptyList(),
            estimatedSecs = 60u,
            durationMs = 0u,
            audioRelPath = null,
            stemsRelDir = null,
            engineUsed = null,
            prevAudioRelPath = "scene_0.wav",
            prevDurationMs = 58_000u,
            prevEvents = emptyList(),
            prevEngineUsed = null,
            retakeNote = null,
        )
        assertEquals("scene_0.wav", TheatreWorker.playableRelPath(base))
        assertEquals("scene_0_v2.wav", TheatreWorker.playableRelPath(base.copy(audioRelPath = "scene_0_v2.wav")))
        assertNull(TheatreWorker.playableRelPath(base.copy(audioRelPath = null, prevAudioRelPath = null)))
    }

    @Test
    fun castScriptWorkerRunningStateTracksStreamingQuotes() {
        val st = CastScriptWorker.State.Running(section = 2, done = 0, total = 1, appliedQuotes = 14, totalQuotes = 32)
        assertEquals(14, st.appliedQuotes)
        assertEquals(32, st.totalQuotes)
    }
}
