package app.yuyue.speech

import android.media.AudioManager
import app.yuyue.reader.RestReminderClock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class PlayerLogicTest {

    @Test
    fun trimsOnlyExcessSilenceFromSynthesizedSentence() {
        val rate = 24_000
        val samples = ShortArray(rate * 3)
        samples.fill(6500, toIndex = rate / 4)
        samples.fill(-98, fromIndex = rate * 9 / 10, toIndex = rate)
        val padded = Speech(samples, rate)
        val trimmed = padded.trimmingExcessTrailingSilence()

        assertEquals(rate * 115 / 100, trimmed.samples.size)
        assertEquals(0, trimmed.samples[rate / 2].toInt())
        assertEquals(-98, trimmed.samples[rate - 1].toInt())
        assertEquals(rate * 3, padded.samples.size)

        val natural = Speech(samples.copyOf(rate * 5 / 4), rate)
        assertSame(natural, natural.trimmingExcessTrailingSilence())
        val silent = Speech(ShortArray(rate), rate)
        assertSame(silent, silent.trimmingExcessTrailingSilence())
    }

    @Test
    fun sleepTakesPriorityOverAdvance() {
        val done = Player.Spot(section = 1, sentence = 4)
        val next = Player.Spot(section = 1, sentence = 5)

        assertEquals(
            Player.PlayedAction.SleepAt(next),
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Sentence, nowMs = 1_000L),
        )
        assertEquals(
            Player.PlayedAction.SleepAt(next),
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Until(at = 1_000L, minutes = 15), nowMs = 1_000L),
        )
        assertEquals(
            Player.PlayedAction.Advance,
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Until(at = 5_000L, minutes = 15), nowMs = 1_000L),
        )
    }

    @Test
    fun sleepChapterStopsAtChapterEnd() {
        val lastInChapter = Player.Spot(section = 0, sentence = 9)
        val firstInNext = Player.Spot(section = 1, sentence = 0)

        assertEquals(
            Player.PlayedAction.SleepAt(firstInNext),
            Player.nextActionAfterPlayed(lastInChapter, firstInNext, Player.Sleep.Chapter, nowMs = 0L),
        )
        assertEquals(
            Player.PlayedAction.SleepAt(lastInChapter),
            Player.nextActionAfterPlayed(lastInChapter, next = null, Player.Sleep.Chapter, nowMs = 0L),
        )
    }

    @Test
    fun stepModePausesInPlaceOnDoneSentenceUnlessSleepTriggered() {
        val done = Player.Spot(section = 0, sentence = 4)
        val next = Player.Spot(section = 0, sentence = 5)

        assertEquals(
            Player.PlayedAction.PauseAtDone(done),
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Off, nowMs = 1_000L, stepMode = true),
        )
        assertEquals(
            Player.PlayedAction.SleepAt(done),
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Until(at = 1_000L, minutes = 15), nowMs = 1_000L, stepMode = true),
        )
        assertEquals(
            Player.PlayedAction.PauseAtDone(done),
            Player.nextActionAfterPlayed(done, next, Player.Sleep.Until(at = 5_000L, minutes = 15), nowMs = 1_000L, stepMode = true),
        )
    }

    @Test
    fun focusLossTransientOnlyArmsAutoResumeWhenActivelyPlayingOrLoading() {
        val fromPlaying = Player.focusTransition(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, Player.State.Playing, pausedForFocus = false)
        assertEquals(Player.FocusAction.PauseKeepFocus, fromPlaying.action)
        assertTrue(fromPlaying.pausedForFocus)

        val fromLoading = Player.focusTransition(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, Player.State.Loading, pausedForFocus = false)
        assertEquals(Player.FocusAction.PauseKeepFocus, fromLoading.action)
        assertTrue(fromLoading.pausedForFocus)

        val fromManualPause = Player.focusTransition(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, Player.State.Paused, pausedForFocus = false)
        assertEquals(Player.FocusAction.None, fromManualPause.action)
        assertFalse(fromManualPause.pausedForFocus)

        val fromStopped = Player.focusTransition(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, Player.State.Stopped, pausedForFocus = false)
        assertEquals(Player.FocusAction.None, fromStopped.action)
        assertFalse(fromStopped.pausedForFocus)
    }

    @Test
    fun focusGainNeverResumesAfterManualPauseOrPermanentLoss() {
        val resumeAfterTransient = Player.focusTransition(AudioManager.AUDIOFOCUS_GAIN, Player.State.Paused, pausedForFocus = true)
        assertEquals(Player.FocusAction.Resume, resumeAfterTransient.action)
        assertFalse(resumeAfterTransient.pausedForFocus)

        val ignoreAfterManualPause = Player.focusTransition(AudioManager.AUDIOFOCUS_GAIN, Player.State.Paused, pausedForFocus = false)
        assertEquals(Player.FocusAction.None, ignoreAfterManualPause.action)
        assertFalse(ignoreAfterManualPause.pausedForFocus)

        val permanentLossWhileTransient = Player.focusTransition(AudioManager.AUDIOFOCUS_LOSS, Player.State.Paused, pausedForFocus = true)
        assertEquals(Player.FocusAction.None, permanentLossWhileTransient.action)
        assertFalse(permanentLossWhileTransient.pausedForFocus)
    }

    @Test
    fun fadeVolumeIsFullWhenNotFadingAndClampedDuringFadeout() {
        val expired = Player.Sleep.Until(at = 10_000L, minutes = 15)
        assertEquals(1f, Player.fadeVolume(expired, fading = false, nowMs = 15_000L), 0.0001f)
        assertEquals(0.5f, Player.fadeVolume(Player.Sleep.Until(at = 20_000L, minutes = 15), fading = true, nowMs = 10_000L), 0.0001f)
        assertEquals(0f, Player.fadeVolume(expired, fading = true, nowMs = 15_000L), 0.0001f)
        assertEquals(1f, Player.fadeVolume(Player.Sleep.Off, fading = true, nowMs = 15_000L), 0.0001f)
    }

    @Test
    fun focusRequestDelayedArmsAutoResumeAndFailedPausesWithoutFocus() {
        val granted = Player.focusRequestTransition(AudioManager.AUDIOFOCUS_REQUEST_GRANTED, Player.State.Loading)
        assertEquals(Player.FocusRequestAction.Play, granted.action)
        assertFalse(granted.pausedForFocus)

        val delayed = Player.focusRequestTransition(AudioManager.AUDIOFOCUS_REQUEST_DELAYED, Player.State.Loading)
        assertEquals(Player.FocusRequestAction.PauseKeepFocus, delayed.action)
        assertTrue(delayed.pausedForFocus)

        // When delayed focus is later granted, playback resumes automatically.
        val gainedAfterDelayed = Player.focusTransition(
            AudioManager.AUDIOFOCUS_GAIN,
            Player.State.Paused,
            pausedForFocus = delayed.pausedForFocus,
        )
        assertEquals(Player.FocusAction.Resume, gainedAfterDelayed.action)
        assertFalse(gainedAfterDelayed.pausedForFocus)

        val failed = Player.focusRequestTransition(AudioManager.AUDIOFOCUS_REQUEST_FAILED, Player.State.Loading)
        assertEquals(Player.FocusRequestAction.PauseReleaseFocus, failed.action)
        assertFalse(failed.pausedForFocus)

        // After focus failure, a later unrelated AUDIOFOCUS_GAIN does not unexpectedly resume.
        val gainedAfterFailed = Player.focusTransition(
            AudioManager.AUDIOFOCUS_GAIN,
            Player.State.Paused,
            pausedForFocus = failed.pausedForFocus,
        )
        assertEquals(Player.FocusAction.None, gainedAfterFailed.action)
    }

    @Test
    fun canonicalVoicePreferenceUnifiesChineseAndEnglishTagVariants() {
        assertEquals("zh", Player.canonicalLanguage("zh-Hans"))
        assertEquals("zh", Player.canonicalLanguage("zh_CN"))
        assertEquals("zh", Player.canonicalLanguage("zh-Hant"))
        assertEquals("yue", Player.canonicalLanguage("zh-HK"))
        assertEquals("en", Player.canonicalLanguage("en-US"))
        assertEquals("en", Player.canonicalLanguage("en-GB"))
        assertEquals("ja", Player.canonicalLanguage("ja-JP"))

        val store = mutableMapOf<String, String>()
        Player.saveVoicePreference("zh", "kokoro.zf_001") { k, v ->
            if (v.isNullOrEmpty()) store.remove(k) else store[k] = v
        }
        assertEquals("kokoro.zf_001", Player.savedVoiceId("zh-Hans") { store[it].orEmpty() })
        assertEquals("kokoro.zf_001", Player.savedVoiceId("zh-CN") { store[it].orEmpty() })
        assertEquals("", Player.savedVoiceId("zh-HK") { store[it].orEmpty() })

        Player.saveVoicePreference("zh-Hans", "kokoro.zm_010") { k, v ->
            if (v.isNullOrEmpty()) store.remove(k) else store[k] = v
        }
        assertEquals("kokoro.zm_010", store["player.voice.zh"])
        assertEquals("kokoro.zm_010", Player.savedVoiceId("zh-CN") { store[it].orEmpty() })
        assertEquals("kokoro.zm_010", Player.savedVoiceId("zh") { store[it].orEmpty() })
    }

    @Test
    fun offlineFallbackOfferedForCloudOrSystemFailureButNotSelfLoop() {
        assertTrue(Player.shouldOfferOfflineFallback("kokoro.zf_001", "cloud.edge.zh-CN-XiaoxiaoNeural"))
        assertTrue(Player.shouldOfferOfflineFallback("kokoro.zf_001", SystemVoice.DEFAULT_ID))
        assertTrue(Player.shouldOfferOfflineFallback("kokoro.zf_001", null))
        assertFalse(Player.shouldOfferOfflineFallback("kokoro.zf_001", "kokoro.zf_001"))
        assertFalse(Player.shouldOfferOfflineFallback(null, "cloud.edge.zh-CN-XiaoxiaoNeural"))
        assertFalse(Player.shouldOfferOfflineFallback("", "cloud.edge.zh-CN-XiaoxiaoNeural"))
    }

    @Test
    fun tunedVoicePreservesBaseVoiceIdForFallbackAttribution() {
        val fakeCloud = object : BookVoice {
            override val id = "cloud.edge.zh-CN-XiaoxiaoNeural"
            override val name = "Xiaoxiao"
            override val qualityName: String? = null
            override val isOffline = false
            override fun speaks(tag: String) = true
            override suspend fun render(text: String, language: String): Speech? = null
        }
        val tuned = TunedVoice(fakeCloud, rate = 1.1f, pitch = 1.0f)
        assertEquals("cloud.edge.zh-CN-XiaoxiaoNeural", tuned.base.id)
        assertTrue(Player.shouldOfferOfflineFallback("kokoro.zf_001", tuned.base.id))
    }

    @Test
    fun rateClampsBetweenHalfAndThreeX() {
        assertEquals(0.5f, Player.clampRate(0.2f), 1e-6f)
        assertEquals(0.8f, Player.clampRate(0.8f), 1e-6f)
        assertEquals(2.7f, Player.clampRate(2.7f), 1e-6f)
        assertEquals(3.0f, Player.clampRate(3.0f), 1e-6f)
        assertEquals(3.0f, Player.clampRate(4.5f), 1e-6f)
    }

    @Test
    fun trackBufferBytesAccommodatesThreeXSpeedAndStaysFrameAligned() {
        val sampleRate = 24_000
        // Normal low-latency minBufferSize (~100 ms = 4800 bytes at 24 kHz mono 16-bit)
        val normalBuf = Player.trackBufferBytes(sampleRate, minBufferBytes = 4_800)
        assertEquals(0, normalBuf % 2)
        assertTrue(normalBuf >= 4_800 * 3)
        assertTrue(normalBuf >= sampleRate * 3)

        // High-latency Bluetooth minBufferSize (~400 ms = 19200 bytes; 3x = 57600 bytes)
        val btBuf = Player.trackBufferBytes(sampleRate, minBufferBytes = 19_200)
        assertEquals(0, btBuf % 2)
        assertTrue(btBuf >= 19_200 * 3)

        // Very high-latency minBufferSize exceeding 1.5 s PCM (e.g. 30001 odd bytes)
        val hugeBuf = Player.trackBufferBytes(sampleRate, minBufferBytes = 30_001)
        assertEquals(0, hugeBuf % 2)
        assertTrue(hugeBuf >= 30_001 * 3)
    }

    @Test
    fun startThresholdFramesStaysSmallRelativeToThreeXBuffer() {
        val bufBytes = Player.trackBufferBytes(sampleRate = 24_000, minBufferBytes = 4_800)
        val bufFrames = bufBytes / 2
        assertTrue(bufFrames >= 36_000)
        assertEquals(1_200, Player.startThresholdFrames(sampleRate = 24_000, bufferFrames = bufFrames))
        assertEquals(100, Player.startThresholdFrames(sampleRate = 24_000, bufferFrames = 100))
        assertEquals(1, Player.startThresholdFrames(sampleRate = 24_000, bufferFrames = 0))
    }

    @Test
    fun evaluateTrackWatchAdvancesOnNormalCompletionAndUnderrunTail() {
        // Normal playback reaching endFrame finishes immediately.
        assertEquals(
            Player.TrackWatchDecision.LineFinished,
            Player.evaluateTrackWatch(
                head = 24_000,
                startFrame = 0,
                endFrame = 24_000,
                writtenFrames = 24_000,
                sampleRate = 24_000,
                playbackRate = 1.5f,
                elapsedSinceLineStartMs = 660,
                startRefFrame = 0,
                idleMs = 0,
                hasNextQueued = true,
                trackDraining = false,
                playStatePlaying = true,
            ),
        )
        // Sonic time-stretcher / HAL underrun holding back final ~500 frames when single sentence is on track.
        assertEquals(
            Player.TrackWatchDecision.LineFinished,
            Player.evaluateTrackWatch(
                head = 23_500,
                startFrame = 0,
                endFrame = 24_000,
                writtenFrames = 24_000,
                sampleRate = 24_000,
                playbackRate = 2.0f,
                elapsedSinceLineStartMs = 900,
                startRefFrame = 0,
                idleMs = 360,
                hasNextQueued = false,
                trackDraining = false,
                playStatePlaying = true,
            ),
        )
        // Bluetooth startup delay on short draining clip does NOT cut off before expected duration + margin.
        assertEquals(
            Player.TrackWatchDecision.KeepWaiting,
            Player.evaluateTrackWatch(
                head = 0,
                startFrame = 0,
                endFrame = 6_000, // 250ms at 24kHz
                writtenFrames = 6_000,
                sampleRate = 24_000,
                playbackRate = 1.0f,
                elapsedSinceLineStartMs = 360,
                startRefFrame = 0,
                idleMs = 360,
                hasNextQueued = false,
                trackDraining = true,
                playStatePlaying = true,
            ),
        )
        // Once full expected duration + 600ms margin elapses with idle head, draining clip completes cleanly.
        assertEquals(
            Player.TrackWatchDecision.LineFinished,
            Player.evaluateTrackWatch(
                head = 0,
                startFrame = 0,
                endFrame = 6_000, // 250ms at 24kHz -> expected + 600 = 850ms
                writtenFrames = 6_000,
                sampleRate = 24_000,
                playbackRate = 1.0f,
                elapsedSinceLineStartMs = 900,
                startRefFrame = 0,
                idleMs = 500,
                hasNextQueued = false,
                trackDraining = true,
                playStatePlaying = true,
            ),
        )
    }

    @Test
    fun evaluateTrackWatchDrainsShortTracksStuckAtStartAndRecoversDeadTrack() {
        // Two tiny sentences totaling < bufferSizeInFrames stuck at head == 0 on API < 31 -> DrainShortTrack.
        assertEquals(
            Player.TrackWatchDecision.DrainShortTrack,
            Player.evaluateTrackWatch(
                head = 0,
                startFrame = 0,
                endFrame = 5_000,
                writtenFrames = 10_000,
                scheduledFrames = 10_000,
                sampleRate = 24_000,
                playbackRate = 1.0f,
                elapsedSinceLineStartMs = 260,
                startRefFrame = 0,
                idleMs = 260,
                hasNextQueued = true,
                trackDraining = false,
                playStatePlaying = true,
            ),
        )
        // AudioTrack unexpectedly stopped mid-sentence -> RecoverStalledTrack.
        assertEquals(
            Player.TrackWatchDecision.RecoverStalledTrack,
            Player.evaluateTrackWatch(
                head = 12_000,
                startFrame = 0,
                endFrame = 72_000,
                writtenFrames = 72_000,
                sampleRate = 24_000,
                playbackRate = 1.0f,
                elapsedSinceLineStartMs = 2_000,
                startRefFrame = 0,
                idleMs = 1_500,
                hasNextQueued = true,
                trackDraining = false,
                playStatePlaying = false,
            ),
        )
        // AudioTrack frozen mid-sentence with > 2s left for 3 full seconds -> RecoverStalledTrack.
        assertEquals(
            Player.TrackWatchDecision.RecoverStalledTrack,
            Player.evaluateTrackWatch(
                head = 12_000,
                startFrame = 0,
                endFrame = 72_000,
                writtenFrames = 72_000,
                sampleRate = 24_000,
                playbackRate = 1.0f,
                elapsedSinceLineStartMs = 3_500,
                startRefFrame = 0,
                idleMs = 3_000,
                hasNextQueued = false,
                trackDraining = false,
                playStatePlaying = true,
            ),
        )
    }

    @Test
    fun smartRewindUsesCoreRuleAndRespectsStepModeAndHeardDuration() {
        // Continuous mode paused ≥ 90s rewinds: replay current if ≥ 2s heard, else step back one sentence.
        assertEquals(
            Player.SmartRewindTarget.ReplayCurrent,
            Player.smartRewindTarget(stepMode = false, enabled = true, pausedSeconds = 90.0, heardSeconds = 2.0),
        )
        assertEquals(
            Player.SmartRewindTarget.PreviousSentence,
            Player.smartRewindTarget(stepMode = false, enabled = true, pausedSeconds = 180.0, heardSeconds = 1.2),
        )
        // Short pauses, disabled pref, or step-by-sentence mode must never smart-rewind.
        assertEquals(
            Player.SmartRewindTarget.None,
            Player.smartRewindTarget(stepMode = false, enabled = true, pausedSeconds = 89.9, heardSeconds = 0.0),
        )
        assertEquals(
            Player.SmartRewindTarget.None,
            Player.smartRewindTarget(stepMode = false, enabled = false, pausedSeconds = 300.0, heardSeconds = 0.0),
        )
        assertEquals(
            Player.SmartRewindTarget.None,
            Player.smartRewindTarget(stepMode = true, enabled = true, pausedSeconds = 300.0, heardSeconds = 0.0),
        )
    }

    @Test
    fun restReminderClockLifecycleAndSleepDeferral() {
        assertEquals(RestReminderClock.MIN_MINUTES, RestReminderClock.clampMinutes(1))
        assertEquals(RestReminderClock.MAX_MINUTES, RestReminderClock.clampMinutes(999))

        var clock = RestReminderClock(enabled = true, intervalMinutes = 20, skipDuringSleep = true, pauseAudioOnRemind = true)

        // Deferred while sleep timer is armed
        val (afterSleep, firedDuringSleep) = clock.tick(
            deltaSeconds = 600,
            isActiveSession = true,
            isForeground = true,
            isListening = true,
            isSleepArmed = true,
            secondsSinceActivity = 0,
        )
        assertFalse(firedDuringSleep)
        assertEquals(0, afterSleep.elapsedSeconds)

        // Accumulates active reading time
        val (afterRead, firedRead) = afterSleep.tick(
            deltaSeconds = 600,
            isActiveSession = true,
            isForeground = true,
            isListening = false,
            isSleepArmed = false,
            secondsSinceActivity = 10,
        )
        assertFalse(firedRead)
        assertEquals(600, afterRead.elapsedSeconds)
        assertEquals(10, afterRead.remainingMinutesCeil)

        // Idle pause + natural break reset after 300s paused
        val (afterIdle1, _) = afterRead.tick(100, isActiveSession = true, isForeground = true, isListening = false, isSleepArmed = false, secondsSinceActivity = 200)
        assertEquals(600, afterIdle1.elapsedSeconds)
        val (afterIdle2, _) = afterIdle1.tick(200, isActiveSession = true, isForeground = true, isListening = false, isSleepArmed = false, secondsSinceActivity = 400)
        assertEquals(0, afterIdle2.elapsedSeconds)

        // Trigger, snooze 10m, re-trigger while listening, then acknowledge
        val (triggered, didTrigger) = afterIdle2.tick(1200, isActiveSession = true, isForeground = true, isListening = false, isSleepArmed = false, secondsSinceActivity = 0)
        assertTrue(didTrigger)
        assertTrue(triggered.bannerVisible)

        val snoozed = triggered.snooze()
        assertFalse(snoozed.bannerVisible)
        assertEquals(RestReminderClock.SNOOZE_SECONDS, snoozed.remainingSeconds)

        val (reTriggered, didReTrigger) = snoozed.tick(600, isActiveSession = true, isForeground = true, isListening = true, isSleepArmed = false, secondsSinceActivity = 500)
        assertTrue(didReTrigger)
        assertTrue(reTriggered.bannerVisible)

        clock = reTriggered.acknowledge()
        assertFalse(clock.bannerVisible)
        assertEquals(0, clock.elapsedSeconds)
    }

    @Test
    fun neuralLookaheadStartsImmediatelyWhenRunwayIsThinAndDebouncesOnlyWhenAhead() {
        assertEquals(0L, Player.neuralLookaheadDelayMs(bufferedCount = 0, queuedAheadSeconds = 0.0, stepMode = false))
        assertEquals(0L, Player.neuralLookaheadDelayMs(bufferedCount = 1, queuedAheadSeconds = 10.0, stepMode = false))
        assertEquals(0L, Player.neuralLookaheadDelayMs(bufferedCount = 2, queuedAheadSeconds = 4.9, stepMode = false))
        assertEquals(
            Player.NEURAL_LOOKAHEAD_DEBOUNCE_MS,
            Player.neuralLookaheadDelayMs(bufferedCount = 2, queuedAheadSeconds = 5.0, stepMode = false),
        )
        assertEquals(
            Player.NEURAL_LOOKAHEAD_DEBOUNCE_MS,
            Player.neuralLookaheadDelayMs(bufferedCount = 1, queuedAheadSeconds = 1.0, stepMode = true),
        )
    }

    @Test
    fun resolvePrewarmVoiceIdTargetsSelectedOfflineEngineOnly() {
        assertEquals(
            "neutts.mei",
            Player.resolvePrewarmVoiceId(
                bookOverrideId = "neutts.mei",
                savedId = "kokoro.zf_001",
                defaultOfflineId = "mili.suqing",
            ),
        )
        assertEquals(
            "pokka.zh",
            Player.resolvePrewarmVoiceId(
                bookOverrideId = "",
                savedId = "pokka.zh",
                defaultOfflineId = "kokoro.zf_001",
            ),
        )
        assertNull(
            Player.resolvePrewarmVoiceId(
                bookOverrideId = "",
                savedId = "cloud.edge.zh-CN-XiaoxiaoNeural",
                defaultOfflineId = "kokoro.zf_001",
            ),
        )
        assertNull(
            Player.resolvePrewarmVoiceId(
                bookOverrideId = "",
                savedId = SystemVoice.DEFAULT_ID,
                defaultOfflineId = "kokoro.zf_001",
            ),
        )
        assertEquals(
            "mili.suqing",
            Player.resolvePrewarmVoiceId(
                bookOverrideId = "",
                savedId = "",
                defaultOfflineId = "mili.suqing",
            ),
        )
    }

    @Test
    fun offlineInferenceTuningRespectsCoreCountMemoryThresholdAndCancellation() = runBlocking {
        assertEquals(1, OfflineVoiceInference.inferenceThreads(1))
        assertEquals(2, OfflineVoiceInference.inferenceThreads(2))
        assertEquals(2, OfflineVoiceInference.inferenceThreads(3))
        assertEquals(3, OfflineVoiceInference.inferenceThreads(4))
        assertEquals(4, OfflineVoiceInference.inferenceThreads(6))
        assertEquals(4, OfflineVoiceInference.inferenceThreads(8))
        assertEquals(4, OfflineVoiceInference.inferenceThreads(12))

        assertFalse(OfflineVoiceInference.shouldEnableMemoryArena(0L))
        assertFalse(OfflineVoiceInference.shouldEnableMemoryArena(4_000_000_000L))
        assertTrue(OfflineVoiceInference.shouldEnableMemoryArena(OfflineVoiceInference.MEMORY_ARENA_MIN_RAM_BYTES))
        assertTrue(OfflineVoiceInference.shouldEnableMemoryArena(8_000_000_000L))

        val normalCancelled = AtomicBoolean(false)
        val ok = OfflineVoiceInference.runCancellable(onCancel = { normalCancelled.set(true) }) { 42 }
        assertEquals(42, ok)
        assertFalse(normalCancelled.get())

        val started = CountDownLatch(1)
        val nativeCancelled = CountDownLatch(1)
        var sawCancellation = false
        val job = launch(Dispatchers.IO) {
            try {
                OfflineVoiceInference.runCancellable(onCancel = { nativeCancelled.countDown() }) {
                    started.countDown()
                    nativeCancelled.await(2, TimeUnit.SECONDS)
                }
            } catch (_: CancellationException) {
                sawCancellation = true
            }
        }
        assertTrue(started.await(2, TimeUnit.SECONDS))
        job.cancel()
        assertTrue(nativeCancelled.await(2, TimeUnit.SECONDS))
        job.join()
        assertTrue(sawCancellation)
    }
}
