package app.yuyue.speech

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import app.yuyue.library.Library
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import uniffi.yuyue_core.AudiobookCaps
import uniffi.yuyue_core.AudiobookResult
import uniffi.yuyue_core.AudiobookTask
import uniffi.yuyue_core.AudioRecording
import uniffi.yuyue_core.HeardWord
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 有声书's background work on Android: the core hands out what's to be done for a recording
 * (find speech via loudness VAD, transcribe via Cohere Transcribe 2.0),
 * this runs it on-device and hands the answer back until the core has made the recording's map.
 */
class AudiobookWork(private val context: Context, private val library: Library) {
    private val running = mutableMapOf<String, Job>()
    private val focus = mutableMapOf<String, Double>()
    /** What was asked for this run of the app, to take up again when the whole book may go on. */
    private val asked = mutableMapOf<String, String>()

    init {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_POWER_CONNECTED)
        }
        context.applicationContext.registerReceiver(object : android.content.BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                library.scope.launch { asked.toMap().forEach { (audio, ebook) -> start(audio, ebook, null) } }
            }
        }, filter)
    }

    /** Work on 有声书 `audio` laid against `ebook`, nearest `at` seconds first. */
    fun start(audio: String, ebook: String, at: Double?) {
        if (at != null) focus[audio] = at
        asked[audio] = ebook
        if (running[audio]?.isActive == true) return
        val core = library.core
        if (runCatching { core.audiobookProgress(audio).pairedWith }.getOrNull() != ebook) {
            runCatching { core.audiobookPair(audio, ebook) }
        }
        running[audio] = library.scope.launch(Dispatchers.Default) {
            runCatching { run(audio, ebook) }
            running.remove(audio)
            if (runCatching { library.core.audiobookProgress(audio).done }.getOrDefault(false)) {
                library.scope.launch { library.recordings.mapChanged(ebook) }
            }
        }
    }

    fun stop(audio: String) {
        asked.remove(audio)
        running.remove(audio)?.cancel()
    }

    private suspend fun kotlinx.coroutines.CoroutineScope.run(audio: String, ebook: String) {
        val core = library.core
        val rec = core.audioRecording(audio)
        val folder = library.recordings.folderOf(ebook)
        val bookLang = runCatching { core.book(ebook).summary.language }.getOrDefault("auto")
        val primaryLang = CohereListener.normalizeRequestLanguage(bookLang)
        var usedCohere = false
        try {
            while (isActive) {
                val canTranscribe = Listener.preferredInstalled(library.dataDir, primaryLang)
                core.audiobookSetCaps(AudiobookCaps(vad = true, transcribe = canTranscribe, wholeBookNow = charging() && !screenOn()))
                val task = core.audiobookNextTask(audio, focus[audio]) ?: break
                val (id, result) = when (task) {
                    is AudiobookTask.Vad -> task.id to vad(rec, folder, task.file.toInt(), task.from, task.to, task.fileOffset)
                    is AudiobookTask.Transcribe -> {
                        val useCohere = CohereListener.shouldUse(library.dataDir, task.lang)
                        if (useCohere) usedCohere = true
                        task.id to transcribe(
                            rec = rec,
                            file = task.file.toInt(),
                            spans = task.spans.map { it.t0 to it.t1 },
                            lang = task.lang,
                            offset = task.fileOffset,
                            useCohere = useCohere,
                        )
                    }
                }
                val progress = core.audiobookSubmit(audio, id, if (isActive) result else AudiobookResult.Returned)
                if (app.yuyue.BuildConfig.DEBUG) android.util.Log.d("AudiobookWork", "$id → ${brief(result)}; paired ${progress.pairedWith} ${progress.matchKind}, ${progress.sentences} sentences, exact ${progress.exact} spread ${progress.spread} unread ${progress.unread}, done ${progress.done}")
                if (progress.done) {
                    if (app.yuyue.BuildConfig.DEBUG) {
                        for (r in runCatching { core.audiobookMap(audio)?.rows }.getOrNull().orEmpty()) android.util.Log.d("AudiobookWork", "row ${r.sentence} ${r.t0Ms} ${r.t1Ms} ${r.by}")
                        android.util.Log.d("AudiobookWork", "done; extras " + runCatching { core.audiobookExtras(audio) }.getOrNull().orEmpty().joinToString { "${it.place} ${"%.1f".format(it.t0)}–${"%.1f".format(it.t1)}" })
                    }
                    break
                }
            }
        } finally {
            if (usedCohere) CohereListener.unload()
        }
    }

    private fun brief(r: AudiobookResult): String = when (r) {
        is AudiobookResult.Vad -> "${r.speech.size} speech"
        is AudiobookResult.Transcribe -> "${r.words.size} words: " + r.words.take(40).joinToString("") { it.text }
        is AudiobookResult.Failed -> "failed ${r.reason}"
        else -> "returned"
    }

    private fun screenOn(): Boolean = (context.getSystemService(android.content.Context.POWER_SERVICE) as android.os.PowerManager).isInteractive

    private fun charging(): Boolean {
        val status = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        return status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
    }

    // MARK: 人声检测

    private suspend fun vad(rec: AudioRecording, folder: File, file: Int, from: Double, to: Double, offset: Double): AudiobookResult = try {
        val levels = levelsFile(rec, folder, file)
        val frame = 0.03
        val count = (levels.length() / 4).toInt()
        val lo = minOf(count, maxOf(0, ((from - offset) / frame).toInt()))
        val hi = minOf(count, maxOf(lo, ((to - offset) / frame).toInt()))
        val values = readFloats(levels, lo.toLong(), hi - lo)
        AudiobookResult.Vad(library.core.audiobookSpeech(values.toList(), frame, offset + lo * frame), emptyList())
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (_: Exception) {
        AudiobookResult.Failed(app.yuyue.t("有声书对齐未能完成，请重试"))
    }

    private suspend fun levelsFile(rec: AudioRecording, folder: File, file: Int): File {
        val f = File(folder, "levels-$file.f32")
        if (f.isFile && f.length() > 0) return f
        val values = Aligner.levels(File(rec.files[file].path))
        val part = File(folder, "levels-$file.f32.part")
        part.outputStream().use { out ->
            val b = ByteBuffer.allocate(values.size * 4).order(ByteOrder.LITTLE_ENDIAN)
            b.asFloatBuffer().put(values)
            out.write(b.array())
        }
        part.renameTo(f)
        return f
    }

    private fun readFloats(f: File, at: Long, n: Int): FloatArray {
        val out = FloatArray(n)
        RandomAccessFile(f, "r").use { r ->
            val bytes = ByteArray(n * 4)
            r.seek(at * 4)
            r.readFully(bytes)
            ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(out)
        }
        return out
    }

    // MARK: 离线语音识别（Cohere Transcribe 2.0）

    private suspend fun transcribe(
        rec: AudioRecording,
        file: Int,
        spans: List<Pair<Double, Double>>,
        lang: String,
        offset: Double,
        useCohere: Boolean,
    ): AudiobookResult = try {
        val seconds = rec.files[file].seconds
        val audioFile = File(rec.files[file].path)
        val words = mutableListOf<HeardWord>()
        if (useCohere) {
            for ((a, b) in spans) {
                val fromSec = maxOf(0.0, a - offset)
                val toSec = minOf(seconds, b - offset)
                if (toSec <= fromSec + 0.05) continue
                val res = CohereListener.fileRangeDetailed(
                    dataDir = library.dataDir,
                    audio = audioFile,
                    fromSec = fromSec,
                    toSec = toSec,
                    lang = lang,
                    offset = offset,
                    vadSplit = false,
                    forceVerbatim = true,
                )
                if (res != null) words += res.words
            }
            AudiobookResult.Transcribe(words)
        } else {
            AudiobookResult.Failed(app.yuyue.t("请先下载 Cohere 2.0 离线语音识别模型后重试"))
        }
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (_: Exception) {
        AudiobookResult.Failed(app.yuyue.t("有声书对齐未能完成，请重试"))
    }
}
