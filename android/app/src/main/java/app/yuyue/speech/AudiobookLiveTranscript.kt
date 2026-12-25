package app.yuyue.speech

import androidx.compose.runtime.mutableStateMapOf
import app.yuyue.design.Prefs
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.AudioFile
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.HeardWord
import uniffi.yuyue_core.podcastSentencesFromWords
import java.io.File
import java.util.Locale
import kotlin.coroutines.coroutineContext
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * One time-aligned sentence shown in the live Audiobook paper reader (either synced from a paired
 * e-book or progressively transcribed on-device like Podcast).
 */
data class AudiobookTranscriptLine(
    val id: String,
    /** Book-global start timestamp in seconds (matches [AudiobookPlayer.time]). */
    val startSec: Double,
    /** Book-global end timestamp in seconds (matches [AudiobookPlayer.time]). */
    val endSec: Double,
    val text: String,
)

/**
 * 边听边转（章节实时逐字稿，首屏片刻即出）:
 * Focus-first progressive chapter transcription matching Apple's `Audiobooks.startLiveChapterTranscript`:
 * transcribes a fast 25s window around `anchorInChapter` first, then streams forward in 45s chunks
 * and wraps around to earlier audio in the chapter, persisting per-chapter JSON to
 * `audiobooks/<bookID>/live_transcript_v2_ch<N>.json`.
 */
class AudiobookLiveTranscript(private val library: Library) {
    private val rootDir: File get() = File(library.dataDir, "audiobooks").apply { mkdirs() }

    /** Live progressive chapter transcript lines keyed by `"$bookID#$chapter"`. */
    val lines = mutableStateMapOf<String, List<AudiobookTranscriptLine>>()
    /** Live status text while transcribing a chapter. */
    val status = mutableStateMapOf<String, String>()
    /** Completion fraction (`0.0..1.0`) while transcribing a chapter. */
    val fraction = mutableStateMapOf<String, Double>()
    /** Last error message for a chapter's live transcription, if any. */
    val error = mutableStateMapOf<String, String>()
    /** Per-book transcription language override (`"auto"` = acoustic auto-detection). */
    val langOverrides = mutableStateMapOf<String, String>()
    private val jobs = mutableStateMapOf<String, Job>()

    private fun bookFolder(bookID: String): File = File(rootDir, bookID)

    private fun cacheFile(bookID: String, chapter: Int): File =
        File(bookFolder(bookID), "live_transcript_v2_ch$chapter.json")

    fun transcriptLanguage(bookID: String): String {
        langOverrides[bookID]?.let { return it }
        val stored = if (Prefs.isReady) Prefs.string(langPrefKey(bookID), "auto") else "auto"
        return CohereListener.normalizeRequestLanguage(stored)
    }

    fun transcriptLanguageLabel(bookID: String): String {
        val code = transcriptLanguage(bookID)
        return languageOptions().firstOrNull { it.first == code }?.second ?: code
    }

    fun setTranscriptLanguage(code: String, bookID: String) {
        val normalized = CohereListener.normalizeRequestLanguage(code)
        langOverrides[bookID] = normalized
        if (Prefs.isReady) Prefs.set(langPrefKey(bookID), normalized)
    }

    fun isTranscribing(bookID: String, chapter: Int): Boolean =
        jobs[key(bookID, chapter)]?.isActive == true

    fun hasCachedFile(bookID: String, chapter: Int): Boolean =
        cacheFile(bookID, chapter).isFile

    /** Loads cached live transcript lines for a chapter from disk into memory if available. */
    fun loadIfCached(bookID: String, chapter: Int): List<AudiobookTranscriptLine> {
        val k = key(bookID, chapter)
        lines[k]?.takeIf { it.isNotEmpty() }?.let { return it }
        val f = cacheFile(bookID, chapter)
        if (!f.isFile) return emptyList()
        val decoded = decodeCache(f)
        if (decoded.isNotEmpty()) {
            lines[k] = decoded
        }
        return decoded
    }

    fun cancelChapter(bookID: String, chapter: Int) {
        val k = key(bookID, chapter)
        jobs.remove(k)?.cancel()
        status.remove(k)
        fraction.remove(k)
    }

    /** Cancel all live chapter transcripts for a book (e.g. when full e-book alignment starts). */
    fun cancelBook(bookID: String) {
        val prefix = "$bookID#"
        val targets = jobs.keys.filter { it.startsWith(prefix) }
        for (k in targets) {
            jobs.remove(k)?.cancel()
            status.remove(k)
            fraction.remove(k)
        }
    }

    fun cancelAll() {
        val targets = jobs.keys.toList()
        for (k in targets) {
            jobs.remove(k)?.cancel()
            status.remove(k)
            fraction.remove(k)
        }
    }

    /**
     * Focus-first progressive chapter transcription:
     * 25s initial window around `anchorInChapter`, then 45s forward chunks, then 45s wrap-around
     * from chapter start to focus. Auto-downloads the preferred Cohere model if missing.
     */
    fun startChapter(
        audio: BookSummary,
        chapter: Int,
        anchorInChapter: Double,
        forceRestart: Boolean = false,
    ) {
        val k = key(audio.id, chapter)
        if (jobs[k]?.isActive == true) return
        val rec = runCatching { library.core.audioRecording(audio.id) }.getOrNull() ?: return
        val ch = rec.chapters.getOrNull(chapter) ?: return

        if (forceRestart) {
            lines[k] = emptyList()
            runCatching { cacheFile(audio.id, chapter).delete() }
        } else {
            loadIfCached(audio.id, chapter)
        }

        val chStart = ch.start
        val chDuration = max(0.1, ch.seconds)
        val chEnd = chStart + chDuration
        val files = rec.files
        val dataDir = library.dataDir
        val initialLang = transcriptLanguage(audio.id)
        val outFile = cacheFile(audio.id, chapter)
        // Remove legacy pre-v2 cache if any.
        runCatching { File(bookFolder(audio.id), "live_transcript_ch$chapter.json").delete() }

        val slices = buildFocusFirstSlices(chStart, chDuration, anchorInChapter)
        if (slices.isEmpty()) return

        error.remove(k)
        status[k] = t("正在识别首屏文字…")
        fraction[k] = 0.02

        val job = library.scope.launch {
            try {
                if (!CohereListener.runtimeAvailable()) {
                    error[k] = t("当前设备暂不支持离线语音识别")
                    return@launch
                }
                if (!CohereListener.supportsLanguage(initialLang)) {
                    error[k] = t("离线语音识别暂不支持所选语言")
                    return@launch
                }
                if (!Listener.preferredInstalled(dataDir, initialLang)) {
                    status[k] = t("正在准备离线识别模型…")
                    Listener.ensurePreferred(dataDir, initialLang) { frac ->
                        val pct = (frac * 100.0).roundToInt().coerceIn(0, 100)
                        library.scope.launch {
                            if (jobs[k]?.isActive == true) {
                                status[k] = t("正在下载离线模型 · %lld%%…", pct.toLong())
                            }
                        }
                    }
                    coroutineContext.ensureActive()
                    if (!Listener.preferredInstalled(dataDir, initialLang)) {
                        error[k] = t("离线语音识别模型未就绪，请检查网络后重试")
                        return@launch
                    }
                    status[k] = t("正在识别首屏文字…")
                }

                data class FileRange(val file: AudioFile, val start: Double, val end: Double)
                val fileRanges = buildList {
                    var offset = 0.0
                    for (f in files) {
                        add(FileRange(f, offset, offset + f.seconds))
                        offset += f.seconds
                    }
                }

                var activeLang = initialLang
                var doneSec = 0.0
                for ((idx, slice) in slices.withIndex()) {
                    coroutineContext.ensureActive()
                    val (s0, s1) = slice
                    if (idx > 0) {
                        val pct = ((doneSec / chDuration) * 100.0).roundToInt().coerceIn(1, 99)
                        status[k] = t("边听边转 · %lld%%", pct.toLong())
                        fraction[k] = min(0.99, doneSec / chDuration)
                    }

                    val sliceWords = ArrayList<HeardWord>()
                    for (entry in fileRanges) {
                        val ov0 = max(s0, entry.start)
                        val ov1 = min(s1, entry.end)
                        if (ov1 <= ov0 + 0.05) continue
                        val audioFile = File(entry.file.path)
                        if (!audioFile.isFile) continue
                        val detailed = CohereListener.fileRangeDetailed(
                            dataDir = dataDir,
                            audio = audioFile,
                            fromSec = max(0.0, ov0 - entry.start),
                            toSec = max(0.0, ov1 - entry.start),
                            lang = activeLang,
                            offset = entry.start,
                            vadSplit = true,
                        )
                        coroutineContext.ensureActive()
                        if (detailed != null) {
                            if (activeLang == "auto") {
                                val det = detailed.detectedLanguage?.trim().orEmpty()
                                if (det.isNotEmpty() && !det.equals("auto", ignoreCase = true)) {
                                    activeLang = CohereListener.normalizeRequestLanguage(det)
                                }
                            }
                            sliceWords.addAll(detailed.words)
                        } else if (lines[k].isNullOrEmpty()) {
                            error[k] = t("离线语音识别未能完成，请重试")
                            return@launch
                        }
                    }

                    doneSec += max(0.0, s1 - s0)
                    if (sliceWords.isNotEmpty()) {
                        val sentenceLang = if (activeLang == "auto") {
                            Locale.getDefault().language.ifBlank { "zh" }
                        } else {
                            activeLang
                        }
                        val sentences = withContext(Dispatchers.Default) {
                            podcastSentencesFromWords(sliceWords, null, sentenceLang)
                        }
                        val newLines = sentences.mapIndexedNotNull { offsetIdx, s ->
                            val trimmed = s.textOrig.trim()
                            if (trimmed.isEmpty()) return@mapIndexedNotNull null
                            val t0 = max(chStart, s.t0)
                            val t1 = max(t0 + 0.1, min(chEnd, s.t1))
                            AudiobookTranscriptLine(
                                id = String.format(Locale.US, "live-%d-%.2f-%d", chapter, t0, offsetIdx),
                                startSec = t0,
                                endSec = t1,
                                text = trimmed,
                            )
                        }
                        if (newLines.isNotEmpty()) {
                            val existing = lines[k].orEmpty().filter { line ->
                                val mid = (line.startSec + line.endSec) / 2.0
                                mid < s0 - 0.1 || mid > s1 + 0.1
                            }
                            val merged = (existing + newLines).sortedBy { it.startSec }
                            lines[k] = merged
                            withContext(Dispatchers.IO) { encodeCache(outFile, merged) }
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (lines[k].isNullOrEmpty()) {
                    error[k] = if (Library.outOfSpace(e)) {
                        t("存储空间不足，下载离线语音识别模型需要约 700 MB 可用空间")
                    } else if (e is java.io.IOException) {
                        t("离线语音识别模型下载失败，请检查网络后重试")
                    } else {
                        t("离线语音识别未能完成，请重试")
                    }
                }
            } finally {
                if (jobs[k] === coroutineContext[Job]) {
                    jobs.remove(k)
                }
                status.remove(k)
                fraction.remove(k)
                CohereListener.unload()
            }
        }
        jobs[k] = job
    }

    companion object {
        fun key(bookID: String, chapter: Int): String = "$bookID#$chapter"

        private fun langPrefKey(bookID: String): String = "audiobook.transcriptLang.$bookID"

        fun languageOptions(): List<Pair<String, String>> = listOf(
            "auto" to t("自动识别"),
            "zh" to t("中文"),
            "en" to "English",
            "ja" to "日本語",
            "ko" to "한국어",
            "yue" to t("粤语"),
            "fr" to "Français",
            "de" to "Deutsch",
            "es" to "Español",
        )

        internal fun buildFocusFirstSlices(
            chStart: Double,
            chDuration: Double,
            anchorInChapter: Double,
            firstSpan: Double = 25.0,
            laterSpan: Double = 45.0,
        ): List<Pair<Double, Double>> {
            val dur = max(0.1, chDuration)
            val chEnd = chStart + dur
            val clampedAnchor = (floor(max(0.0, anchorInChapter) / 10.0) * 10.0)
                .coerceIn(0.0, max(0.0, dur - 12.0))
            val focus = chStart + clampedAnchor
            val slices = mutableListOf<Pair<Double, Double>>()
            val firstEnd = min(chEnd, focus + firstSpan)
            if (firstEnd > focus + 0.05) {
                slices += focus to firstEnd
            }
            var cursor = firstEnd
            while (cursor < chEnd - 0.05) {
                val end = min(chEnd, cursor + laterSpan)
                slices += cursor to end
                cursor = end
            }
            cursor = chStart
            while (cursor < focus - 0.05) {
                val end = min(focus, cursor + laterSpan)
                slices += cursor to end
                cursor = end
            }
            return slices
        }

        internal fun decodeCache(file: File): List<AudiobookTranscriptLine> = runCatching {
            val arr = JSONArray(file.readText())
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val text = obj.optString("text", "")
                    if (text.isEmpty()) continue
                    add(
                        AudiobookTranscriptLine(
                            id = obj.optString("id", "live-$i"),
                            startSec = obj.optDouble("startSec", 0.0),
                            endSec = obj.optDouble("endSec", 0.0),
                            text = text,
                        ),
                    )
                }
            }
        }.getOrDefault(emptyList())

        internal fun encodeCache(file: File, items: List<AudiobookTranscriptLine>) {
            runCatching {
                file.parentFile?.mkdirs()
                val arr = JSONArray()
                for (item in items) {
                    arr.put(
                        JSONObject()
                            .put("id", item.id)
                            .put("startSec", item.startSec)
                            .put("endSec", item.endSec)
                            .put("text", item.text),
                    )
                }
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(arr.toString())
                if (!tmp.renameTo(file)) {
                    tmp.copyTo(file, overwrite = true)
                    tmp.delete()
                }
            }
        }
    }
}
