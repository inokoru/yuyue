package app.yuyue.speech

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.ByteOrder
import kotlin.coroutines.coroutineContext

/**
 * Shared 16 kHz mono audio decoding ([Wave]) and 30 ms loudness measurement ([levels])
 * used by VAD, Cohere Transcribe 2.0, Sortformer diarization, Podcasts, and VoiceClone.
 */
object Aligner {
    const val RATE = 16_000

    /** Each 30 ms frame's level (dB) over a whole file, for 人声检测: decoded once, start to end. */
    suspend fun levels(audio: File): FloatArray = withContext(Dispatchers.Default) {
        val frame = 480
        val out = FloatArrayBuilder()
        Wave(audio).use { wave ->
            var at = 0
            while (true) {
                coroutineContext.ensureActive()
                wave.fillTo(at + frame * 2000)
                val end = at + (wave.end - at) / frame * frame
                if (end <= at) break
                val x = wave.copy(at, end)
                var i = 0
                while (i < x.size) {
                    var sum = 0.0
                    for (j in i until i + frame) sum += x[j] * x[j]
                    out.add((10 * Math.log10(sum / frame + 1e-10)).toFloat())
                    i += frame
                }
                at = end
                wave.dropBefore(at)
            }
        }
        out.toArray()
    }

    /** A file's sound, one channel at 16 kHz, decoded by the system's codecs as it's asked for.
     *  Holds only what hasn't been dropped. Sample `i` of the whole file is `copy(i, i + 1)`.
     *  When [startSec] > 0, seeks the extractor to the previous sync frame so range decoding stays O(N). */
    internal class Wave(audio: File, startSec: Double = 0.0) : java.io.Closeable {
        private val ex = MediaExtractor()
        private val codec: MediaCodec
        private var rate: Int
        private var channels: Int
        private val info = MediaCodec.BufferInfo()
        private var inputDone = false
        private var outputDone = false
        private var anchored = startSec <= 0.0
        /** 16 kHz samples kept, from `base`. */
        private var buf = FloatArray(1 shl 20)
        private var base = 0
        private var n = 0
        val position: Int get() = base
        val end: Int get() = base + n
        // Resampling state: the moving average (against aliasing) and where the next output falls.
        private var ring = FloatArray(1)
        private var ringAt = 0
        private var ringSum = 0f
        private var inCount = 0L
        private var prev = 0f
        private var outCount = 0L

        init {
            ex.setDataSource(audio.path)
            val track = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
                ?: throw java.io.IOException("no audio")
            ex.selectTrack(track)
            if (startSec > 0.0) {
                val targetUs = (startSec * 1_000_000.0).toLong().coerceAtLeast(0L)
                ex.seekTo(targetUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            val format = ex.getTrackFormat(track)
            rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(format, null, null, 0)
            codec.start()
            setRate(rate)
        }

        /** Decodes until the seeked starting timestamp is anchored (or EOF), so [position] reflects actual file time. */
        fun ensureAnchored() {
            while (!anchored && !outputDone) step()
        }

        private fun setRate(r: Int) {
            rate = r
            ring = FloatArray(if (r > RATE * 2) r / RATE else 1)
            ringAt = 0
            ringSum = 0f
        }

        /** Decodes until sample `want` is there, or the file is over. */
        fun fillTo(want: Int) {
            while (end < want && !outputDone) step()
        }

        fun copy(a: Int, b: Int): FloatArray = buf.copyOfRange(a - base, b - base)

        fun dropBefore(at: Int) {
            val k = (at - base).coerceIn(0, n)
            if (k == 0) return
            System.arraycopy(buf, k, buf, 0, n - k)
            n -= k
            base += k
        }

        private fun push(v: Float) {
            if (n == buf.size) buf = buf.copyOf(buf.size * 2)
            buf[n++] = v
        }

        /** One native sample in: smoothed, then as many 16 kHz samples out as fall before it. */
        private fun input(x: Float) {
            ringSum += x - ring[ringAt]
            ring[ringAt] = x
            ringAt = (ringAt + 1) % ring.size
            val v = ringSum / minOf(inCount + 1, ring.size.toLong())
            while (true) {
                val p = outCount.toDouble() * rate / RATE
                if (p > inCount) break
                val f = (p - (inCount - 1)).toFloat().coerceIn(0f, 1f)
                push(if (inCount == 0L) v else prev + (v - prev) * f)
                outCount++
            }
            prev = v
            inCount++
        }

        private fun step() {
            if (!inputDone) {
                val i = codec.dequeueInputBuffer(10_000)
                if (i >= 0) {
                    val b = codec.getInputBuffer(i)!!
                    val k = ex.readSampleData(b, 0)
                    if (k < 0) {
                        codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(i, 0, k, ex.sampleTime, 0)
                        ex.advance()
                    }
                }
            }
            val o = codec.dequeueOutputBuffer(info, 10_000)
            when {
                o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val f = codec.outputFormat
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    val r = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    if (r != rate) setRate(r)
                }
                o >= 0 -> {
                    val shorts = codec.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder()).asShortBuffer()
                    val frames = shorts.remaining() / channels
                    if (!anchored && frames > 0) {
                        val ptsUs = info.presentationTimeUs.takeIf { it >= 0L } ?: ex.sampleTime.coerceAtLeast(0L)
                        base = ((ptsUs.toDouble() / 1_000_000.0) * RATE).toInt().coerceAtLeast(0)
                        anchored = true
                    }
                    for (k in 0 until frames) {
                        var sum = 0f
                        for (c in 0 until channels) sum += shorts.get(k * channels + c)
                        input(sum / channels / 32768f)
                    }
                    codec.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                }
            }
        }

        override fun close() {
            runCatching { codec.stop() }
            codec.release()
            ex.release()
        }
    }

    private class FloatArrayBuilder {
        private var data = FloatArray(1 shl 20)
        private var n = 0
        fun add(v: Float) {
            if (n == data.size) data = data.copyOf(data.size * 2)
            data[n++] = v
        }
        fun toArray() = data.copyOf(n)
    }
}
