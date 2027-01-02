package app.yuyue.podcast

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.AudioAttributes as PlatformAudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.media.PlaybackParams
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import app.yuyue.L10n
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.library.Library
import app.yuyue.reader.VoiceSampleRecorder
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CardVoice
import app.yuyue.speech.ClonedVoices
import app.yuyue.speech.CohereListener
import app.yuyue.speech.KokoroModel
import app.yuyue.speech.Listener
import app.yuyue.speech.PlaybackService
import app.yuyue.speech.Session
import app.yuyue.speech.Speech
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.AsrTranscriptStyle
import uniffi.yuyue_core.MagazineSentence
import uniffi.yuyue_core.PodcastChannel
import uniffi.yuyue_core.PodcastUnsubscribeImpact
import uniffi.yuyue_core.PodcastUnsubscribeReceipt
import uniffi.yuyue_core.PodcastClip
import uniffi.yuyue_core.PodcastEdition
import uniffi.yuyue_core.PodcastFidelity
import uniffi.yuyue_core.PodcastInterrupt
import uniffi.yuyue_core.PodcastIssue
import uniffi.yuyue_core.PodcastPlacement
import uniffi.yuyue_core.PodcastSourceKind
import uniffi.yuyue_core.PodcastTrack
import uniffi.yuyue_core.SentencePlayState
import uniffi.yuyue_core.StepControlAction
import uniffi.yuyue_core.StepControlInput
import uniffi.yuyue_core.StepEndOutcome
import uniffi.yuyue_core.StudioKind
import uniffi.yuyue_core.parseEpisodeWebpage
import uniffi.yuyue_core.parsePodcastOpml
import uniffi.yuyue_core.parsePodcastRss
import uniffi.yuyue_core.playbackAfterSentenceEnd
import uniffi.yuyue_core.playbackControlAction
import uniffi.yuyue_core.podcastAssignSpeakers
import uniffi.yuyue_core.podcastSentencesFromWords
import uniffi.yuyue_core.resolveClipWindow
import java.io.File
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.coroutines.coroutineContext
import kotlin.coroutines.resume
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import androidx.media3.common.Player as Media3Player

data class PodcastSearchHit(
    val id: String,
    val title: String,
    val author: String,
    val feedURL: String,
    val artworkURL: String? = null,
    val genre: String? = null,
    val episodeCount: Int? = null,
)

data class PodcastVoiceOption(
    val id: String,
    val title: String,
    val subtitle: String,
    val isCloned: Boolean = false,
)

val StudioKind.title: String
    get() = when (this) {
        StudioKind.WEEKLY_DIGEST -> t("书房周刊")
        StudioKind.BOOK_GUIDE -> t("读前导读")
        StudioKind.ROUNDTABLE -> t("跨书圆桌")
        StudioKind.VOCAB_RADIO -> t("生词伴听")
    }

val StudioKind.subtitle: String
    get() = when (this) {
        StudioKind.WEEKLY_DIGEST -> t("串联本周阅读与划线")
        StudioKind.BOOK_GUIDE -> t("读前热身精讲 · 拆解核心脉络")
        StudioKind.ROUNDTABLE -> t("多本书同桌交锋对谈")
        StudioKind.VOCAB_RADIO -> t("把生词自然融进通勤对话")
    }

object PodcastFormat {
    fun clock(sec: Double): String {
        val total = max(0, sec.roundToInt())
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s)
        else String.format(Locale.US, "%02d:%02d", m, s)
    }

    fun compactDuration(durationSec: UInt): String {
        val sec = durationSec.toInt()
        if (sec <= 0) return t("待播")
        val mins = max(1, (sec + 30) / 60)
        return if (mins < 60) t("%lld 分", mins)
        else {
            val h = mins / 60
            val m = mins % 60
            if (m == 0) t("%lld 小时", h) else t("%lld 小时 %lld 分", h, m)
        }
    }

    fun remaining(position: Double, duration: Double): String {
        if (duration <= 0) return ""
        val left = max(0.0, duration - position)
        if (left < 45) return t("即将听完")
        val mins = max(1, (left / 60.0).roundToInt())
        return if (position <= 3.0) t("约 %lld 分钟", mins) else t("还剩 %lld 分钟", mins)
    }

    fun trackLabel(track: PodcastTrack, language: String = "en"): String = when (track) {
        PodcastTrack.ORIGINAL -> if (language.lowercase().startsWith("en")) t("英文原声") else t("原声")
        PodcastTrack.DUB -> t("原声线中文")
        PodcastTrack.COACH -> t("双语助教")
    }

    fun sentenceText(sentence: MagazineSentence, track: PodcastTrack): String = when (track) {
        PodcastTrack.ORIGINAL -> sentence.textOrig
        PodcastTrack.DUB -> sentence.textTrans?.takeIf { it.isNotBlank() } ?: sentence.textOrig
        PodcastTrack.COACH -> {
            val trans = sentence.textTrans?.takeIf { it.isNotBlank() }
            if (trans != null && trans != sentence.textOrig) "${sentence.textOrig}\n$trans" else sentence.textOrig
        }
    }

    fun skipReasonLabel(reason: String?): String = when (reason?.lowercase()) {
        "ad", "sponsor" -> t("赞助口播")
        "intro" -> t("片头寒暄")
        "outro" -> t("片尾致谢")
        else -> t("闲聊段落")
    }
}

/** Lightweight remote artwork loader with an in-memory LRU cache and warm stationery fallback. */
object PodcastArtwork {
    private val cache = object : LruCache<String, ImageBitmap>(64) {}
    private val failed = mutableSetOf<String>()
    private val http = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build()

    fun cached(url: String?): ImageBitmap? {
        val key = url?.trim()?.takeIf { it.startsWith("http") } ?: return null
        synchronized(cache) { return cache.get(key) }
    }

    suspend fun load(url: String?, targetPx: Int = 256): ImageBitmap? = withContext(Dispatchers.IO) {
        val key = url?.trim()?.takeIf { it.startsWith("http") } ?: return@withContext null
        synchronized(cache) {
            cache.get(key)?.let { return@withContext it }
            if (key in failed) return@withContext null
        }
        runCatching {
            http.newCall(Request.Builder().url(key).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                if (!r.isSuccessful) return@runCatching null
                val bytes = r.body?.bytes() ?: return@runCatching null
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                val longest = max(bounds.outWidth, bounds.outHeight)
                while (longest / (sample * 2) >= targetPx) sample *= 2
                val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)?.asImageBitmap()
            }
        }.getOrNull().also { bmp ->
            synchronized(cache) {
                if (bmp != null) cache.put(key, bmp) else failed.add(key)
            }
        }
    }
}

@Composable
fun PodcastShowMark(
    title: String,
    artworkURL: String? = null,
    isStudio: Boolean = false,
    size: Dp = 32.dp,
    modifier: Modifier = Modifier,
) {
    val radius = (size.value * 0.27f).coerceIn(5f, 12f).dp
    val shape = RoundedCornerShape(radius)
    var bitmap by remember(artworkURL) { mutableStateOf(PodcastArtwork.cached(artworkURL)) }
    LaunchedEffect(artworkURL) {
        if (bitmap == null && !artworkURL.isNullOrBlank()) {
            bitmap = PodcastArtwork.load(artworkURL)
        }
    }
    if (bitmap != null && !isStudio) {
        Image(
            bitmap = bitmap!!,
            contentDescription = title,
            contentScale = ContentScale.Crop,
            modifier = modifier
                .size(size)
                .clip(shape)
                .border(0.5.dp, YY.c.line, shape),
        )
        return
    }
    val palettes = if (YY.dark) {
        listOf(
            Color(0xFF2D2722) to Color(0xFFD6B48E),
            Color(0xFF232D26) to Color(0xFF8EC29E),
            Color(0xFF242B34) to Color(0xFF9AB6D3),
            Color(0xFF322628) to Color(0xFFD49AA2),
        )
    } else {
        listOf(
            Color(0xFFF2E7DB) to Color(0xFF7B5734),
            Color(0xFFE3ECE5) to Color(0xFF3E6848),
            Color(0xFFE2EAF2) to Color(0xFF426280),
            Color(0xFFF2E3E5) to Color(0xFF8F525C),
        )
    }
    val (bg, fg) = if (isStudio) {
        (if (YY.dark) Color.White.copy(alpha = 0.06f) else Color(0xFFF6F3EC)) to YY.c.t2
    } else {
        val idx = (title.hashCode() and 0x7FFFFFFF) % palettes.size
        palettes[idx]
    }
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(bg)
            .border(0.5.dp, YY.c.line, shape),
        contentAlignment = Alignment.Center,
    ) {
        if (isStudio) {
            Icon(Icons.book, contentDescription = null, tint = fg, modifier = Modifier.size(size * 0.52f))
        } else {
            val glyph = title.trim().firstOrNull { !it.isWhitespace() }?.uppercaseChar()?.toString() ?: "播"
            Text(
                glyph,
                fontFamily = YY.serif,
                fontWeight = FontWeight.SemiBold,
                fontSize = (size.value * 0.44f).sp,
                color = fg,
            )
        }
    }
}

/**
 * Android Podcast & Private Studio coordinator ("收听台 + 书房电台"):
 * - External RSS / webpage / OPML / local audio playback via Media3 ExoPlayer.
 * - Private Studio ("书房电台") & cross-lingual `.DUB` playback via Yuyue's on-device `CardVoice` / `ClonedVoices` / `SystemVoice` with parallel next-sentence prefetching.
 * - Live microphone cut-in interjection ("语音插话") via Android `SpeechRecognizer` with live RMS waveform levels, audio ducking, and 3-second rewind on resume.
 * - Blind clip marking ("原声划线") & on-device Cohere Transcribe 2.0 transcription (`Listener`) for local audio.
 */
@androidx.annotation.OptIn(UnstableApi::class)
@Stable
class PodcastHub(
    private val context: Context,
    private val library: Library,
) {
    private val core get() = library.core
    private val scope get() = library.scope
    private val mainHandler = Handler(Looper.getMainLooper())

    // MARK: - Observable State

    var channels by mutableStateOf<List<PodcastChannel>>(emptyList())
        private set
    var deskIssues by mutableStateOf<List<PodcastIssue>>(emptyList())
        private set
    var newsstandIssues by mutableStateOf<List<PodcastIssue>>(emptyList())
        private set
    var archiveIssues by mutableStateOf<List<PodcastIssue>>(emptyList())
        private set
    var clips by mutableStateOf<List<PodcastClip>>(emptyList())
        private set

    var discoveredShows by mutableStateOf<List<PodcastSearchHit>>(emptyList())
        private set
    var isLoadingDiscovery by mutableStateOf(false)
        private set
    var subscribingFeedURLs by mutableStateOf<Set<String>>(emptySet())
        private set
    var loadingMoreChannelIDs by mutableStateOf<Set<String>>(emptySet())
        private set
    var exhaustedChannelIDs by mutableStateOf<Set<String>>(emptySet())
        private set

    var activeIssueID by mutableStateOf<String?>(null)
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var currentTime by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    var rate by mutableFloatStateOf(Prefs.float(PREF_RATE, 1f).coerceIn(0.8f, 3.0f))
        private set

    /// Unified sentence-step mode matching Book Reader (`逐句模式 · 每句停下`), persisted across launches.
    var stepMode by mutableStateOf(Prefs.bool(PREF_STEP_MODE, false))
        private set
    var sentencePlayState by mutableStateOf(SentencePlayState.STOPPED)
        private set
    var followSentenceID by mutableStateOf<String?>(null)
        private set

    val pausedAtSentenceEnd: Boolean
        get() = sentencePlayState == SentencePlayState.PAUSED_AT_END

    var isDucked by mutableStateOf(false)
        private set
    var isListeningInterrupt by mutableStateOf(false)
        private set
    var interruptVoiceLevel by mutableFloatStateOf(0f)
        private set
    var interruptVoiceHint by mutableStateOf<String?>(null)
        private set
    var isSpeakingInterruptReply by mutableStateOf(false)
        private set

    var activeSentenceID by mutableStateOf<String?>(null)
        private set
    var playingClipID by mutableStateOf<String?>(null)
        private set

    var isGeneratingStudio by mutableStateOf(false)
        private set
    var studioStatus by mutableStateOf<String?>(null)
        private set
    var isAddingFeed by mutableStateOf(false)
        private set
    var addError by mutableStateOf<String?>(null)
    var isTranscribingIssueID by mutableStateOf<String?>(null)
        private set
    var transcribeStatus by mutableStateOf<String?>(null)
        private set
    var fetchingTranscriptIssueID by mutableStateOf<String?>(null)
        private set
    var autoTranscribeSkippedIDs by mutableStateOf<Set<String>>(emptySet())
        private set
    var lastNotice by mutableStateOf<String?>(null)

    var studioVoiceStyle by mutableStateOf(Prefs.string(PREF_STUDIO_VOICE, "warm_duo"))
        private set
    var voiceOptions by mutableStateOf<List<PodcastVoiceOption>>(emptyList())
        private set

    /** Cross-screen request to open the full-screen `PodcastReaderScreen` for an episode. */
    var requestedOpenIssueID by mutableStateOf<String?>(null)

    // MARK: - Internal Caches & Playback Engines

    private val transcriptCache = mutableMapOf<String, List<MagazineSentence>>()
    private val highlightCache = mutableMapOf<String, Set<String>>()
    private val interruptCache = mutableMapOf<String, List<PodcastInterrupt>>()
    internal var cacheVersion by mutableStateOf(0)
        private set
    var audioCacheVersion by mutableStateOf(0)
        private set
    var downloadingAudioIds by mutableStateOf<Set<String>>(emptySet())
        private set

    data class DownloadedEpisode(
        val issueId: String,
        val issue: PodcastIssue?,
        val file: File?,
        val sizeBytes: Long,
        val hasTranscript: Boolean,
        val hasRemoteAudio: Boolean = false,
    )

    private val http = OkHttpClient.Builder()
        .connectTimeout(18, TimeUnit.SECONDS)
        .readTimeout(45, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private var exo: ExoPlayer? = null
    private var pollJob: Job? = null
    private var spokenJob: Job? = null
    private var transcribeJob: Job? = null
    private var spokenTrack: AudioTrack? = null
    private var replyJob: Job? = null
    private var replyTrack: AudioTrack? = null
    private var clipJob: Job? = null
    private var clipPlayer: ExoPlayer? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var offlineVoiceRecorder: VoiceSampleRecorder? = null
    private var offlineVoiceLang: String = "auto"
    private var offlineVoiceCallback: ((String) -> Unit)? = null
    private var offlineVoiceMeterJob: Job? = null
    private var offlineVoiceAsrJob: Job? = null
    private var wasPlayingBeforeInterrupt = false
    private var lastSavedSec = -999.0
    private var lastCaptionKey: String? = null

    val allIssues: List<PodcastIssue>
        get() = deskIssues + newsstandIssues + archiveIssues

    val studioIssues: List<PodcastIssue>
        get() = allIssues.filter { it.studioKind != null || it.source == PodcastSourceKind.STUDIO }

    val activeIssue: PodcastIssue?
        get() {
            val id = activeIssueID
            if (id != null) issue(id)?.let { return it }
            return deskIssues.firstOrNull() ?: newsstandIssues.firstOrNull()
        }

    val sessionPlayer: PodcastSessionPlayer by lazy { PodcastSessionPlayer() }

    init {
        reload(eagerTranscript = false)
        refreshVoiceOptions()
    }

    fun startService() {
        PlaybackService.start(context)
    }

    // MARK: - Reload & Queries

    fun reload(eagerTranscript: Boolean = false) {
        channels = runCatching { core.podcastChannels() }.getOrDefault(emptyList())
        deskIssues = runCatching { core.podcastIssues(PodcastPlacement.DESK) }.getOrDefault(emptyList())
        newsstandIssues = runCatching { core.podcastIssues(PodcastPlacement.NEWSSTAND) }.getOrDefault(emptyList())
        archiveIssues = runCatching { core.podcastIssues(PodcastPlacement.ARCHIVE) }.getOrDefault(emptyList())
        clips = runCatching { core.podcastClips(null) }.getOrDefault(emptyList())

        if (activeIssueID == null) {
            val first = deskIssues.firstOrNull()
            if (first != null) {
                activeIssueID = first.id
                currentTime = first.positionSec
                duration = first.durationSec.toDouble()
                if (eagerTranscript) {
                    ensureTranscriptLoaded(first.id)
                    updateActiveSentence()
                }
            }
        } else {
            val cur = issue(activeIssueID!!)
            if (cur == null) {
                stopPlayback()
                activeIssueID = deskIssues.firstOrNull()?.id
            } else if (!isPlaying) {
                duration = max(duration, cur.durationSec.toDouble())
            }
        }
        cacheVersion++
        sessionPlayer.refresh()
    }

    fun refreshVoiceOptions() {
        val options = mutableListOf(
            PodcastVoiceOption("warm_duo", t("书房双人 · 温润对谈"), t("男女双声道自然交替，适合导读与圆桌")),
            PodcastVoiceOption("calm_solo", t("夜读单人 · 沉静主理"), t("舒缓叙述，适合睡前书房周刊")),
        )
        val lang = if (L10n.chinese) "zh-Hans" else "en"
        if (KokoroModel.canRun(library.dataDir)) {
            KokoroModel.voices(core, library.dataDir, lang).take(4).forEach { kv ->
                options += PodcastVoiceOption(
                    id = "card:${kv.id}",
                    title = kv.name,
                    subtitle = t("Kokoro 离线语音 · 自然人声"),
                )
            }
        }
        ClonedVoices.all().filter { it.isReady }.forEach { cv ->
            if (options.none { it.id == "cloned:${cv.id}" || it.title == cv.name }) {
                options += PodcastVoiceOption(
                    id = "cloned:${cv.id}",
                    title = cv.name,
                    subtitle = t("克隆声音 · ElevenLabs"),
                    isCloned = true,
                )
            }
        }
        voiceOptions = options
    }

    fun selectStudioVoiceStyle(styleId: String) {
        studioVoiceStyle = styleId
        Prefs.set(PREF_STUDIO_VOICE, styleId)
    }

    fun issue(id: String): PodcastIssue? =
        allIssues.firstOrNull { it.id == id } ?: runCatching { core.podcastIssue(id) }.getOrNull()

    fun sentences(issueID: String): List<MagazineSentence> {
        @Suppress("UNUSED_EXPRESSION") cacheVersion
        return transcriptCache[issueID] ?: ensureTranscriptLoaded(issueID)
    }

    private fun ensureTranscriptLoaded(issueID: String): List<MagazineSentence> {
        transcriptCache[issueID]?.let { return it }
        val loaded = runCatching { core.podcastTranscript(issueID) }.getOrDefault(emptyList())
        transcriptCache[issueID] = loaded
        highlightCache[issueID] = runCatching { core.podcastHighlightSentenceIds(issueID).toSet() }.getOrDefault(emptySet())
        return loaded
    }

    fun highlightSet(issueID: String): Set<String> {
        @Suppress("UNUSED_EXPRESSION") cacheVersion
        if (issueID !in highlightCache) ensureTranscriptLoaded(issueID)
        return highlightCache[issueID].orEmpty()
    }

    fun interrupts(issueID: String): List<PodcastInterrupt> {
        @Suppress("UNUSED_EXPRESSION") cacheVersion
        return interruptCache.getOrPut(issueID) {
            runCatching { core.podcastInterrupts(issueID) }.getOrDefault(emptyList())
        }
    }

    fun activeSentence(issueID: String): MagazineSentence? {
        val list = sentences(issueID).filter { it.skipReason == null }
        if (list.isEmpty()) return null
        if (activeIssueID == issueID && activeSentenceID != null) {
            list.firstOrNull { it.id == activeSentenceID }?.let { return it }
        }
        val pos = if (activeIssueID == issueID) currentTime else (issue(issueID)?.positionSec ?: 0.0)
        return list.firstOrNull { pos >= it.t0 && pos <= it.t1 }
            ?: list.lastOrNull { pos >= it.t0 }
            ?: list.firstOrNull()
    }

    /** Only expose 3-way track switch when the episode actually carries cross-lingual translations! */
    fun supportsTrackSwitch(issue: PodcastIssue): Boolean {
        if (issue.studioKind != null || issue.source == PodcastSourceKind.STUDIO) return false
        if (issue.fidelity == PodcastFidelity.L3_CROSS_LINGUAL) return true
        val list = transcriptCache[issue.id] ?: return false
        return list.any { !it.textTrans.isNullOrBlank() && it.textTrans != it.textOrig }
    }

    fun setPlacement(issueID: String, placement: PodcastPlacement) {
        runCatching { core.podcastSetPlacement(issueID, placement) }
        reload()
    }

    fun deleteIssue(issueID: String) {
        if (activeIssueID == issueID) stopPlayback()
        transcriptCache.remove(issueID)
        highlightCache.remove(issueID)
        interruptCache.remove(issueID)
        runCatching { core.podcastDeleteIssue(issueID) }
        reload()
    }

    fun deleteClip(clipID: String) {
        if (playingClipID == clipID) stopClip()
        runCatching { core.podcastDeleteClip(clipID) }
        clips = runCatching { core.podcastClips(null) }.getOrDefault(emptyList())
    }

    fun setViewMode(issueID: String, edition: PodcastEdition, track: PodcastTrack) {
        runCatching { core.podcastSetViewMode(issueID, edition, track) }
        reload()
    }

    fun setTrack(newTrack: PodcastTrack, issue: PodcastIssue) {
        val wasPlayingHere = activeIssueID == issue.id && isPlaying
        val at = if (activeIssueID == issue.id) currentTime else issue.positionSec
        runCatching { core.podcastSetViewMode(issue.id, issue.edition, newTrack) }
        reload()
        val updated = issue(issue.id) ?: return
        if (wasPlayingHere) {
            start(updated, from = at)
        }
    }

    // MARK: - Playback Engine (ExoPlayer + On-Device Studio/Dub Voice Engine)

    private fun usesSpokenEngine(issue: PodcastIssue): Boolean {
        if (issue.studioKind != null || issue.source == PodcastSourceKind.STUDIO) return true
        if (issue.audioUrl.isNullOrBlank() && issue.localAudioPath.isNullOrBlank()) return true
        if (issue.track == PodcastTrack.DUB && supportsTrackSwitch(issue)) return true
        return false
    }

    fun selectAndPlay(issue: PodcastIssue) {
        if (activeIssueID == issue.id) {
            togglePlay()
        } else {
            start(issue, from = issue.positionSec)
        }
    }

    fun togglePlay() {
        val cur = activeIssue ?: return
        if (stepMode) {
            handleStepControl(StepControlInput.PLAY_PAUSE, cur)
            return
        }
        if (isPlaying) {
            pause()
        } else {
            start(cur, from = if (activeIssueID == cur.id) currentTime else cur.positionSec)
        }
    }

    fun setStepMode(on: Boolean, issueID: String? = activeIssueID) {
        stepMode = on
        Prefs.set(PREF_STEP_MODE, on)
        if (on) {
            followSentenceID = issueID?.let { activeSentence(it)?.id }
        } else {
            followSentenceID = null
            if (sentencePlayState == SentencePlayState.PAUSED_AT_END) {
                sentencePlayState = SentencePlayState.PAUSED_MID
            }
        }
    }

    /// Unified sentence-level control matching Book Reader (`Player.kt`) via core `playbackControlAction`.
    fun handleStepControl(input: StepControlInput, issue: PodcastIssue) {
        val curState = if (activeIssueID == issue.id) sentencePlayState else SentencePlayState.STOPPED
        if (curState == SentencePlayState.STOPPED && stepMode) {
            when (input) {
                StepControlInput.NEXT -> {
                    stepSentence(1, issue, play = true)
                    return
                }
                StepControlInput.PREVIOUS, StepControlInput.MEDIA_PREVIOUS -> {
                    stepSentence(-1, issue, play = true)
                    return
                }
                else -> Unit
            }
        }
        when (playbackControlAction(curState, stepMode, input, false)) {
            StepControlAction.NO_OP, StepControlAction.MARK_HEARD -> Unit
            StepControlAction.PAUSE_MID -> pause()
            StepControlAction.RESUME_MID -> {
                start(issue, from = if (activeIssueID == issue.id) currentTime else issue.positionSec)
            }
            StepControlAction.START_FROM_SCREEN -> {
                val sent = activeSentence(issue.id)
                if (sent != null) jumpToSentence(issue, sent, sent.t0)
                else start(issue, from = issue.positionSec)
            }
            StepControlAction.REPLAY_CURRENT -> replayCurrentSentence(issue)
            StepControlAction.FINISH_CURRENT -> finishCurrentSentence(issue)
            StepControlAction.NEXT_AND_PLAY -> stepSentence(1, issue, play = true)
            StepControlAction.NEXT_STAY_PAUSED -> stepSentence(1, issue, play = false)
            StepControlAction.PREVIOUS_AND_PLAY -> stepSentence(-1, issue, play = true)
            StepControlAction.PREVIOUS_STAY_PAUSED -> stepSentence(-1, issue, play = false)
        }
    }

    fun finishCurrentSentence(issue: PodcastIssue) {
        val sent = activeSentence(issue.id)
        if (sent == null) {
            pause()
            return
        }
        activeIssueID = issue.id
        activeSentenceID = sent.id
        followSentenceID = if (stepMode) sent.id else null
        currentTime = sent.t1
        pause(asEndOfSentence = true)
        exo?.seekTo((sent.t1 * 1000.0).roundToLong())
    }

    fun jumpToSentence(issue: PodcastIssue, sentence: MagazineSentence, atSec: Double = sentence.t0) {
        val clamped = atSec.coerceIn(sentence.t0, max(sentence.t0, sentence.t1))
        followSentenceID = if (stepMode) sentence.id else null
        activeSentenceID = sentence.id
        if (activeIssueID != issue.id || !isPlaying) {
            start(issue, from = clamped)
            activeSentenceID = sentence.id
            if (stepMode) {
                followSentenceID = sentence.id
            }
        } else {
            seek(clamped)
            activeSentenceID = sentence.id
            if (stepMode) {
                followSentenceID = sentence.id
            }
        }
    }

    fun replayCurrentSentence(issue: PodcastIssue) {
        val sent = activeSentence(issue.id)
        if (sent != null) {
            jumpToSentence(issue, sent, sent.t0)
        } else {
            start(issue, from = max(0.0, currentTime - 5.0))
        }
    }

    fun stepSentence(delta: Int, issue: PodcastIssue, play: Boolean = true) {
        val spoken = sentences(issue.id).filter { it.skipReason == null }
        if (spoken.isEmpty()) {
            skip(delta * 10.0)
            return
        }
        val curId = (if (activeIssueID == issue.id) (followSentenceID ?: activeSentenceID) else null)
            ?: activeSentence(issue.id)?.id
        val curIdx = curId?.let { id -> spoken.indexOfFirst { it.id == id } }?.takeIf { it >= 0 } ?: 0
        val nextIdx = (curIdx + delta).coerceIn(0, spoken.lastIndex)
        val target = spoken[nextIdx]
        if (play) {
            jumpToSentence(issue, target, target.t0)
        } else {
            activeIssueID = issue.id
            activeSentenceID = target.id
            followSentenceID = if (stepMode) target.id else null
            seek(target.t0)
            sentencePlayState = SentencePlayState.PAUSED_MID
        }
    }

    fun start(issue: PodcastIssue, from: Double = issue.positionSec) {
        stopClip()
        stopSpeakingInterruptAnswer()
        // Yield any open book / audiobook playback cleanly via global Session
        (library.nowPlaying as? app.yuyue.reader.ReaderModel)?.player?.pause()
        (library.nowPlaying as? app.yuyue.speech.AudiobookPlayer)?.pause()
        Session.claimPodcast(this)

        activeIssueID = issue.id
        isDucked = false
        val list = ensureTranscriptLoaded(issue.id)
        val estDur = max(
            issue.durationSec.toDouble(),
            list.maxOfOrNull { it.t1 } ?: 0.0
        )
        duration = estDur
        val safeStart = if (estDur > 4.0 && from >= estDur - 1.5) 0.0 else max(0.0, from)
        currentTime = safeStart
        updateActiveSentence()
        if (stepMode) {
            followSentenceID = activeSentenceID
        }

        if (issue.placement == PodcastPlacement.NEWSSTAND) {
            runCatching { core.podcastSetPlacement(issue.id, PodcastPlacement.DESK) }
            reload()
        }

        if (usesSpokenEngine(issue)) {
            stopExo()
            startSpokenEngine(issue, safeStart)
        } else {
            stopSpokenEngine()
            startExo(issue, safeStart)
        }
        if (isPlaying) {
            sentencePlayState = SentencePlayState.PLAYING
            app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_play")
        }
        publishCaption(force = true)
        sessionPlayer.refresh()
    }

    private fun ensureExo(): ExoPlayer {
        exo?.let { return it }
        return ExoPlayer.Builder(context)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
                true
            )
            .setHandleAudioBecomingNoisy(true)
            .setSeekBackIncrementMs(15_000L)
            .setSeekForwardIncrementMs(15_000L)
            .build()
            .also { player ->
                player.addListener(object : Media3Player.Listener {
                    override fun onIsPlayingChanged(playing: Boolean) {
                        if (activeIssue?.let { !usesSpokenEngine(it) } == true) {
                            isPlaying = playing
                            if (playing) {
                                sentencePlayState = SentencePlayState.PLAYING
                                startPolling()
                            } else {
                                if (sentencePlayState == SentencePlayState.PLAYING) {
                                    sentencePlayState = SentencePlayState.PAUSED_MID
                                }
                                pollJob?.cancel()
                                saveCurrentProgress(force = true)
                            }
                            publishCaption(force = true)
                            sessionPlayer.refresh()
                        }
                    }

                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Media3Player.STATE_READY && player.duration > 0) {
                            duration = player.duration / 1000.0
                        } else if (playbackState == Media3Player.STATE_ENDED) {
                            isPlaying = false
                            sentencePlayState = SentencePlayState.STOPPED
                            pollJob?.cancel()
                            currentTime = duration
                            saveCurrentProgress(force = true)
                            app.yuyue.caption.CaptionManager.endPlayback(app.yuyue.caption.CaptionSourceKind.PODCAST)
                            sessionPlayer.refresh()
                        }
                    }
                })
                exo = player
            }
    }

    private fun startExo(issue: PodcastIssue, fromSec: Double) {
        val uri = downloadedAudioFile(issue.id)?.let { Uri.fromFile(it) }
            ?: issue.audioUrl?.takeIf { it.isNotBlank() }?.let { Uri.parse(it) }
        if (uri == null) {
            lastNotice = t("这期节目没有可播放的音频源")
            isPlaying = false
            return
        }
        val player = ensureExo()
        val currentUri = player.currentMediaItem?.localConfiguration?.uri
        if (currentUri != uri) {
            val meta = MediaMetadata.Builder()
                .setTitle(issue.title)
                .setArtist(issue.showTitle)
                .setAlbumTitle(issue.showTitle)
                .apply { issue.artworkUrl?.let { setArtworkUri(Uri.parse(it)) } }
                .build()
            val item = MediaItem.Builder().setMediaId(issue.id).setUri(uri).setMediaMetadata(meta).build()
            player.setMediaItem(item)
            player.prepare()
        }
        player.volume = if (isDucked) 0.065f else 1f
        player.playbackParameters = PlaybackParameters(rate)
        player.seekTo((fromSec * 1000.0).roundToLong())
        player.playWhenReady = true
        isPlaying = true
        startPolling()
    }

    private fun startPolling() {
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive) {
                val p = exo
                if (p != null && p.isPlaying) {
                    val pos = p.currentPosition / 1000.0
                    if (p.duration > 0) duration = p.duration / 1000.0
                    val id = activeIssueID
                    if (stepMode && id != null) {
                        val spoken = transcriptCache[id]?.filter { it.skipReason == null }.orEmpty()
                        val target = followSentenceID?.let { fid -> spoken.firstOrNull { it.id == fid } }
                            ?: spoken.firstOrNull { currentTime >= it.t0 && currentTime <= it.t1 }
                            ?: spoken.firstOrNull { pos >= it.t0 && pos <= it.t1 }
                        if (target != null && target.t1 > target.t0 + 0.15) {
                            if (followSentenceID == null) followSentenceID = target.id
                            if (pos >= target.t1 - 0.05) {
                                when (playbackAfterSentenceEnd(stepMode, false, false, false)) {
                                    StepEndOutcome.PAUSE_AT_DONE, StepEndOutcome.SLEEP_AT_DONE,
                                    StepEndOutcome.SLEEP_AT_LOOP, StepEndOutcome.SLEEP_AT_NEXT -> {
                                        currentTime = target.t1
                                        activeSentenceID = target.id
                                        pause(asEndOfSentence = true)
                                        break
                                    }
                                    StepEndOutcome.LOOP_BACK, StepEndOutcome.ADVANCE -> Unit
                                }
                            }
                        }
                    }
                    currentTime = pos
                    updateActiveSentence()
                    saveCurrentProgress(force = false)
                }
                delay(65L)
            }
        }
    }

    private fun stopExo() {
        pollJob?.cancel()
        pollJob = null
        exo?.playWhenReady = false
        exo?.stop()
    }

    private fun startSpokenEngine(issue: PodcastIssue, fromSec: Double) {
        stopSpokenEngine()
        val all = sentences(issue.id).filter { it.skipReason == null }
        if (all.isEmpty()) {
            lastNotice = t("这期节目还没有可朗读的文稿")
            isPlaying = false
            return
        }
        val startIndex = all.indexOfFirst { it.t1 > fromSec + 0.15 }.let { if (it < 0) 0 else it }
        isPlaying = true
        spokenJob = scope.launch {
            SystemVoice.Engine.init(context)
            if (KokoroModel.state is KokoroModel.State.Idle && !KokoroModel.deviceUnsupported) {
                KokoroModel.onFirstListen(context, core, library.dataDir)
            }
            val lang = if (issue.track == PodcastTrack.DUB) "zh-Hans" else issue.language.ifBlank { "zh-Hans" }
            val (hostA, hostB) = resolveStudioVoicePair(lang)
            (hostA ?: hostB)?.let { primary ->
                app.yuyue.analytics.AirTraffic.trackTtsStarted(
                    app.yuyue.analytics.AirTraffic.ttsEngineForVoice(primary),
                    "podcast",
                )
            }
            val speakers = LinkedHashSet<String>()

            fun voiceFor(s: MagazineSentence): BookVoice? {
                val sp = s.speaker?.trim()?.takeIf { it.isNotEmpty() } ?: "A"
                speakers.add(sp)
                val idx = speakers.indexOf(sp)
                return if (idx % 2 == 0) hostA else (hostB ?: hostA)
            }

            fun spokenLine(s: MagazineSentence): String =
                if (issue.track == PodcastTrack.DUB) s.textTrans?.takeIf { it.isNotBlank() } ?: s.textOrig
                else s.textOrig

            var prefetched: Deferred<Speech?>? = async {
                voiceFor(all[startIndex])?.render(spokenLine(all[startIndex]), lang)
            }

            try {
                var i = startIndex
                while (i < all.size) {
                    ensureActive()
                    val sentence = all[i]
                    currentTime = sentence.t0
                    activeSentenceID = sentence.id
                    if (stepMode) {
                        followSentenceID = sentence.id
                    }
                    publishCaption(force = true)
                    saveCurrentProgress(force = false)
                    sessionPlayer.refresh()

                    val nextDeferred = if (i + 1 < all.size) {
                        val nextS = all[i + 1]
                        async { voiceFor(nextS)?.render(spokenLine(nextS), lang) }
                    } else null

                    val speech = prefetched?.await() ?: voiceFor(sentence)?.render(spokenLine(sentence), lang)
                    prefetched = nextDeferred

                    ensureActive()
                    if (speech != null && speech.samples.isNotEmpty()) {
                        playPcmSentence(speech, sentence.t0, sentence.t1)
                    } else {
                        delay(450L)
                    }
                    currentTime = sentence.t1
                    when (playbackAfterSentenceEnd(stepMode, false, false, false)) {
                        StepEndOutcome.PAUSE_AT_DONE, StepEndOutcome.SLEEP_AT_DONE,
                        StepEndOutcome.SLEEP_AT_LOOP, StepEndOutcome.SLEEP_AT_NEXT -> {
                            nextDeferred?.cancel()
                            isPlaying = false
                            sentencePlayState = SentencePlayState.PAUSED_AT_END
                            publishCaption(force = true)
                            saveCurrentProgress(force = true)
                            sessionPlayer.refresh()
                            return@launch
                        }
                        StepEndOutcome.LOOP_BACK, StepEndOutcome.ADVANCE -> {
                            delay(90L)
                            i++
                        }
                    }
                }
                if (isActive) {
                    currentTime = duration
                    isPlaying = false
                    sentencePlayState = SentencePlayState.STOPPED
                    saveCurrentProgress(force = true)
                    app.yuyue.caption.CaptionManager.endPlayback(app.yuyue.caption.CaptionSourceKind.PODCAST)
                    sessionPlayer.refresh()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                isPlaying = false
                sessionPlayer.refresh()
            }
        }
    }

    private suspend fun resolveStudioVoicePair(language: String): Pair<BookVoice?, BookVoice?> {
        val style = studioVoiceStyle
        val kokoro = if (KokoroModel.canRun(library.dataDir)) KokoroModel.voices(core, library.dataDir, language) else emptyList()
        if (style.startsWith("card:")) {
            val id = style.removePrefix("card:")
            val chosen = Voices.find(id)
            val fallback = kokoro.firstOrNull { it.id != id }
            if (chosen != null) return chosen to (fallback ?: chosen)
        } else if (style.startsWith("cloned:")) {
            val id = style.removePrefix("cloned:")
            val chosen = ClonedVoices.find(id)?.takeIf { it.isReady } ?: Voices.find(id)
            val partner = kokoro.firstOrNull() ?: Voices.best(language)
            if (chosen != null) return chosen to (partner ?: chosen)
        }
        if (kokoro.isNotEmpty()) {
            val primary = kokoro[0]
            if (style == "calm_solo" || kokoro.size == 1) return primary to primary
            val secondary = kokoro.firstOrNull { it.speaker.gender != primary.speaker.gender }
                ?: kokoro.firstOrNull { it.id != primary.id }
                ?: primary
            return primary to secondary
        }
        val sys = SystemVoice.Engine.voices().filter { it.speaks(language) }
        if (sys.isNotEmpty()) {
            val a = sys[0]
            val b = if (style == "calm_solo" || sys.size == 1) a else sys[1]
            return a to b
        }
        val best = Voices.best(language)
        return best to best
    }

    private fun buildSpeechAudioTrack(speech: Speech): AudioTrack = AudioTrack.Builder()
        .setAudioAttributes(
            PlatformAudioAttributes.Builder()
                .setUsage(PlatformAudioAttributes.USAGE_MEDIA)
                .setContentType(PlatformAudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
        )
        .setAudioFormat(
            AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(speech.rate)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()
        )
        .setTransferMode(AudioTrack.MODE_STATIC)
        .setBufferSizeInBytes(max(2, speech.samples.size * 2))
        .build()
        .also { it.write(speech.samples, 0, speech.samples.size) }

    private suspend fun playPcmSentence(speech: Speech, t0: Double, t1: Double) {
        val track = buildSpeechAudioTrack(speech)
        val vol = if (isDucked) 0.065f else 1f
        track.setVolume(vol)
        if (kotlin.math.abs(rate - 1f) > 0.02f) {
            runCatching {
                track.playbackParams = PlaybackParams().setSpeed(rate).setPitch(1f)
            }
        }
        spokenTrack = track
        try {
            track.play()
            val totalFrames = speech.samples.size
            val span = max(0.2, t1 - t0)
            while (coroutineContext.isActive) {
                val head = track.playbackHeadPosition
                if (head >= totalFrames) break
                val frac = (head.toDouble() / max(1, totalFrames)).coerceIn(0.0, 1.0)
                currentTime = t0 + span * frac
                delay(65L)
            }
        } finally {
            runCatching { track.stop() }
            runCatching { track.release() }
            if (spokenTrack === track) spokenTrack = null
        }
    }

    private fun stopSpokenEngine() {
        spokenJob?.cancel()
        spokenJob = null
        spokenTrack?.let {
            runCatching { it.pause() }
            runCatching { it.flush() }
            runCatching { it.release() }
        }
        spokenTrack = null
    }

    fun pause(asEndOfSentence: Boolean = false) {
        isPlaying = false
        sentencePlayState = if (asEndOfSentence) SentencePlayState.PAUSED_AT_END else SentencePlayState.PAUSED_MID
        pollJob?.cancel()
        exo?.playWhenReady = false
        stopSpokenEngine()
        saveCurrentProgress(force = true)
        publishCaption(force = true)
        sessionPlayer.refresh()
    }

    fun stopPlayback() {
        pause()
        sentencePlayState = SentencePlayState.STOPPED
        app.yuyue.caption.CaptionManager.endPlayback(app.yuyue.caption.CaptionSourceKind.PODCAST)
        Session.releasePodcast(this)
    }

    fun seek(toSec: Double) {
        val cur = activeIssue ?: return
        val clamped = toSec.coerceIn(0.0, max(duration, toSec))
        currentTime = clamped
        updateActiveSentence()
        saveCurrentProgress(force = true)
        if (usesSpokenEngine(cur)) {
            if (isPlaying) startSpokenEngine(cur, clamped)
        } else {
            exo?.seekTo((clamped * 1000.0).roundToLong())
        }
        publishCaption(force = true)
        sessionPlayer.refresh()
    }

    fun skip(deltaSec: Double) {
        val base = currentTime
        val upper = if (duration > 0) duration else Double.MAX_VALUE
        seek((base + deltaSec).coerceIn(0.0, upper))
    }

    fun setPlaybackRate(newRate: Float) {
        val r = newRate.coerceIn(0.8f, 3.0f)
        rate = r
        Prefs.set(PREF_RATE, r)
        exo?.playbackParameters = PlaybackParameters(r)
        spokenTrack?.let { tr ->
            runCatching { tr.playbackParams = PlaybackParams().setSpeed(r).setPitch(1f) }
        }
        if (activeIssueID != null) publishCaption(force = true)
        sessionPlayer.refresh()
    }

    private fun updateActiveSentence() {
        val id = activeIssueID ?: return
        val list = transcriptCache[id]?.filter { it.skipReason == null } ?: return
        if (list.isEmpty()) {
            activeSentenceID = null
            return
        }
        val t = currentTime
        val match = list.firstOrNull { t >= it.t0 && t <= it.t1 }
            ?: list.lastOrNull { t >= it.t0 }
            ?: list.first()
        if (activeSentenceID != match.id) {
            activeSentenceID = match.id
            publishCaption(force = false)
        }
    }

    private fun publishCaption(force: Boolean) {
        val issue = activeIssueID?.let { issue(it) } ?: return
        val mgr = app.yuyue.caption.CaptionManager
        mgr.onTogglePlay = { togglePlay() }
        mgr.onPrevious = { activeIssue?.let { stepSentence(-1, it, play = isPlaying) } }
        mgr.onNext = { activeIssue?.let { stepSentence(1, it, play = isPlaying) } }
        mgr.onMarkHeard = { scope.launch { markCurrentMoment() } }
        mgr.onChangeRate = { r -> setPlaybackRate(r.toFloat()) }
        mgr.onJumpToSource = {
            requestedOpenIssueID = issue.id
            mgr.bringAppToFront()
        }
        val effRate = rate.toDouble().coerceAtLeast(0.5)
        val spoken = transcriptCache[issue.id]?.filter { it.skipReason == null }.orEmpty()
        val idx = activeSentenceID?.let { sid -> spoken.indexOfFirst { it.id == sid } }?.takeIf { it >= 0 }
            ?: spoken.indexOfFirst { currentTime >= it.t0 && currentTime <= it.t1 }.takeIf { it >= 0 }
            ?: spoken.indexOfLast { currentTime >= it.t0 }.takeIf { it >= 0 }
            ?: if (spoken.isNotEmpty()) 0 else -1
        if (idx >= 0) {
            val s = spoken[idx]
            val key = "${issue.id}:${s.id}:$isPlaying:${s.textTrans.orEmpty()}"
            if (!force && key == lastCaptionKey) return
            lastCaptionKey = key
            val rawDurSec = max(0.6, s.t1 - s.t0)
            val rawElapsedSec = (currentTime - s.t0).coerceIn(0.0, rawDurSec)
            mgr.updatePlayback(
                nextLine = app.yuyue.caption.CaptionLiveLine(
                    source = app.yuyue.caption.CaptionSourceKind.PODCAST,
                    bookId = issue.id,
                    bookTitle = issue.showTitle.ifBlank { issue.title },
                    chapterTitle = issue.title,
                    text = s.textOrig,
                    prevText = if (idx > 0) spoken[idx - 1].textOrig else "",
                    nextText = if (idx + 1 < spoken.size) spoken[idx + 1].textOrig else "",
                    translation = s.textTrans.orEmpty(),
                    speaker = s.speaker.orEmpty(),
                    timeLabel = PodcastFormat.clock(currentTime),
                    seqLabel = String.format(java.util.Locale.US, "%02d / %02d", idx + 1, max(1, spoken.size)),
                    lineIndex = idx,
                ),
                durationMs = (rawDurSec * 1000.0) / effRate,
                elapsedMs = (rawElapsedSec * 1000.0) / effRate,
                playing = isPlaying,
                rate = effRate,
                context = context,
            )
        } else {
            val key = "${issue.id}:title:$isPlaying"
            if (!force && key == lastCaptionKey) return
            lastCaptionKey = key
            val totalDur = max(1.0, max(duration, issue.durationSec.toDouble()))
            mgr.updatePlayback(
                nextLine = app.yuyue.caption.CaptionLiveLine(
                    source = app.yuyue.caption.CaptionSourceKind.PODCAST,
                    bookId = issue.id,
                    bookTitle = issue.showTitle.ifBlank { issue.title },
                    chapterTitle = issue.showTitle,
                    text = issue.title,
                    timeLabel = PodcastFormat.clock(currentTime),
                    lineIndex = 0,
                ),
                durationMs = (totalDur * 1000.0) / effRate,
                elapsedMs = (max(0.0, currentTime) * 1000.0) / effRate,
                playing = isPlaying,
                rate = effRate,
                context = context,
            )
        }
    }

    private fun saveCurrentProgress(force: Boolean) {
        val id = activeIssueID ?: return
        if (!force && kotlin.math.abs(currentTime - lastSavedSec) < 3.0) return
        lastSavedSec = currentTime
        val durArg = duration.takeIf { it > 1.0 }?.roundToInt()?.toUInt()
        runCatching { core.podcastSavePlayback(id, currentTime, durArg) }
    }

    // MARK: - Audio Ducking & Live Voice Cut-In ("语音插话")

    fun beginInterruptSession() {
        if (!isDucked) {
            wasPlayingBeforeInterrupt = isPlaying
        }
        isDucked = true
        exo?.volume = 0.065f
        spokenTrack?.setVolume(0.065f)
        // Pause spoken TTS during voice capture so microphone doesn't hear our own synthesis
        if (activeIssue?.let { usesSpokenEngine(it) } == true && isPlaying) {
            pause()
        }
    }

    /** Tears down any active interrupt capture/reply and restores normal volume without resuming playback (used when entering shadowing). */
    fun clearInterruptAudioState() {
        stopVoiceInterrupt()
        stopSpeakingInterruptAnswer()
        wasPlayingBeforeInterrupt = false
        isDucked = false
        exo?.volume = 1f
        spokenTrack?.setVolume(1f)
    }

    fun endInterruptSession(rewindOnResume: Boolean = true) {
        stopVoiceInterrupt()
        stopSpeakingInterruptAnswer()
        isDucked = false
        exo?.volume = 1f
        spokenTrack?.setVolume(1f)
        if (wasPlayingBeforeInterrupt) {
            wasPlayingBeforeInterrupt = false
            val cur = activeIssue ?: return
            val target = if (rewindOnResume) max(0.0, currentTime - 3.0) else currentTime
            start(cur, from = target)
        }
    }

    fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    fun startVoiceInterrupt(onPartial: (String) -> Unit) {
        mainHandler.post {
            stopVoiceInterruptInternal(commit = false)
            interruptVoiceHint = null
            if (!hasMicPermission()) {
                interruptVoiceHint = t("请先允许麦克风权限后再语音插话")
                return@post
            }
            val langTag = activeIssue?.language?.takeIf { it.isNotBlank() }
                ?: if (L10n.chinese) "zh-CN" else "en-US"
            val cohereLang = CohereListener.normalizeRequestLanguage(langTag)

            fun tryOfflineCohereFallback(sessionAlreadyBegun: Boolean): Boolean {
                if (!CohereListener.shouldUse(library.dataDir, cohereLang)) {
                    return false
                }
                val rec = VoiceSampleRecorder()
                if (!rec.start()) return false
                if (!sessionAlreadyBegun) {
                    beginInterruptSession()
                }
                exo?.playWhenReady = false
                isPlaying = false
                offlineVoiceRecorder = rec
                offlineVoiceLang = cohereLang
                offlineVoiceCallback = onPartial
                isListeningInterrupt = true
                interruptVoiceLevel = 0.14f
                interruptVoiceHint = t("离线录音中，再点麦克风结束并转文字…")
                offlineVoiceMeterJob = scope.launch {
                    while (isListeningInterrupt && offlineVoiceRecorder === rec) {
                        interruptVoiceLevel = (rec.level * 1.4f).coerceIn(0.08f, 1f)
                        if (rec.autoStopped) {
                            finishVoiceInterrupt()
                            break
                        }
                        delay(80L)
                    }
                }
                return true
            }

            if (!SpeechRecognizer.isRecognitionAvailable(context)) {
                if (!tryOfflineCohereFallback(sessionAlreadyBegun = false)) {
                    interruptVoiceHint = t("当前设备暂不支持系统语音听写，可下载离线语音识别模型或直接输入提问")
                }
                return@post
            }
            beginInterruptSession()
            // Pause ExoPlayer cleanly while the mic listens so Android audio route doesn't echo
            exo?.playWhenReady = false
            isPlaying = false

            val recognizer = runCatching { SpeechRecognizer.createSpeechRecognizer(context) }.getOrNull()
            if (recognizer == null) {
                if (!tryOfflineCohereFallback(sessionAlreadyBegun = true)) {
                    interruptVoiceHint = t("无法启动语音识别，请直接打字提问")
                }
                return@post
            }
            speechRecognizer = recognizer
            isListeningInterrupt = true
            interruptVoiceLevel = 0.15f

            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    interruptVoiceHint = t("正在听你说…")
                }
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {
                    val norm = ((rmsdB + 2f) / 12f).coerceIn(0.08f, 1f)
                    interruptVoiceLevel = interruptVoiceLevel * 0.45f + norm * 0.55f
                }
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {
                    isListeningInterrupt = false
                    interruptVoiceLevel = 0f
                }
                override fun onError(error: Int) {
                    isListeningInterrupt = false
                    interruptVoiceLevel = 0f
                    if (error != SpeechRecognizer.ERROR_CLIENT && error != SpeechRecognizer.ERROR_NO_MATCH) {
                        interruptVoiceHint = t("未识别到清晰语音，可再点麦克风或直接输入提问")
                    } else if (error == SpeechRecognizer.ERROR_NO_MATCH) {
                        interruptVoiceHint = t("未识别到清晰语音，请重试或改用文字提问")
                    }
                }
                override fun onResults(results: Bundle?) {
                    isListeningInterrupt = false
                    interruptVoiceLevel = 0f
                    val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim()
                    if (!text.isNullOrEmpty()) {
                        interruptVoiceHint = null
                        onPartial(text)
                    }
                }
                override fun onPartialResults(partialResults: Bundle?) {
                    val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim()
                    if (!text.isNullOrEmpty()) {
                        onPartial(text)
                    }
                }
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })

            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, if (langTag.startsWith("zh")) "zh-CN" else langTag)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            }
            runCatching { recognizer.startListening(intent) }.onFailure {
                isListeningInterrupt = false
                interruptVoiceLevel = 0f
                if (!tryOfflineCohereFallback(sessionAlreadyBegun = true)) {
                    interruptVoiceHint = t("启动语音识别失败，请直接输入问题")
                }
            }
        }
    }

    /** Cancels any active voice interrupt recording without running offline ASR or delivering stale text. */
    fun stopVoiceInterrupt() {
        mainHandler.post { stopVoiceInterruptInternal(commit = false) }
    }

    /** Completes an active voice interrupt recording (mic tap / silence auto-stop) and transcribes captured speech. */
    fun finishVoiceInterrupt() {
        mainHandler.post { stopVoiceInterruptInternal(commit = true) }
    }

    private fun stopVoiceInterruptInternal(commit: Boolean) {
        offlineVoiceMeterJob?.cancel()
        offlineVoiceMeterJob = null
        if (!commit) {
            offlineVoiceAsrJob?.cancel()
            offlineVoiceAsrJob = null
        }
        val offlineRec = offlineVoiceRecorder
        if (offlineRec != null) {
            offlineVoiceRecorder = null
            val lang = offlineVoiceLang
            val cb = offlineVoiceCallback
            offlineVoiceCallback = null
            isListeningInterrupt = false
            interruptVoiceLevel = 0f
            if (!commit) {
                interruptVoiceHint = null
                scope.launch(Dispatchers.IO) { offlineRec.stop() }
            } else {
                interruptVoiceHint = t("正在离线整理语音…")
                offlineVoiceAsrJob?.cancel()
                offlineVoiceAsrJob = scope.launch {
                    val captured = withContext(Dispatchers.IO) { offlineRec.stop() }
                    if (captured == null) {
                        interruptVoiceHint = t("未识别到清晰语音，请重试或改用文字提问")
                        return@launch
                    }
                    val (samples, sr) = captured
                    val text = if (CohereListener.shouldUse(library.dataDir, lang)) {
                        CohereListener.text(
                            dataDir = library.dataDir,
                            samples = samples,
                            rate = sr,
                            lang = lang,
                            forceVerbatim = false,
                            styleOverride = AsrTranscriptStyle.CLEAN,
                        )
                    } else {
                        Listener.textPreferred(library.dataDir, samples, sr, if (lang == "auto") "zh" else lang, forceVerbatim = false)
                    }
                    val clean = text?.trim().orEmpty()
                    if (clean.isNotEmpty()) {
                        interruptVoiceHint = null
                        cb?.invoke(clean)
                    } else {
                        interruptVoiceHint = t("未识别到清晰语音，请重试或改用文字提问")
                    }
                }
            }
        }
        isListeningInterrupt = false
        interruptVoiceLevel = 0f
        speechRecognizer?.let { rec ->
            if (commit) {
                runCatching { rec.stopListening() }
            } else {
                runCatching { rec.stopListening() }
                runCatching { rec.cancel() }
                runCatching { rec.destroy() }
                speechRecognizer = null
            }
        }
    }

    suspend fun submitInterrupt(issue: PodcastIssue, question: String, speakAnswer: Boolean = true): PodcastInterrupt? {
        val q = question.trim()
        if (q.isEmpty()) return null
        stopVoiceInterrupt()
        val atSec = if (activeIssueID == issue.id) currentTime else issue.positionSec
        val list = sentences(issue.id).filter { it.skipReason == null }
        val contextWindow = list.filter { it.t1 >= atSec - 90.0 && it.t0 <= atSec + 25.0 }
            .takeLast(8)
            .joinToString("\n") { s ->
                val who = s.speaker?.takeIf { it.isNotBlank() }?.let { "$it: " } ?: ""
                "$who${s.textOrig}" + (s.textTrans?.takeIf { it.isNotBlank() }?.let { " ($it)" } ?: "")
            }

        val cfg = CompanionConfig.current
        val answer = if (cfg != null && cfg.isReady) {
            val system = """
                你是语阅（Yuyue）播客收听台的随身书伴。听众正在听《${issue.showTitle}》的单集《${issue.title}》，在 ${PodcastFormat.clock(atSec)} 处插话提问。
                请结合当前上下文简洁、自然、像温和的对谈搭档一样回答（控制在 2～4 句以内，适合口播朗读，不要列机械大纲，严禁剧透听众尚未读到的书籍后文）。
            """.trimIndent()
            val prompt = buildString {
                if (contextWindow.isNotBlank()) {
                    append("【刚才听到的段落】\n").append(contextWindow).append("\n\n")
                } else if (issue.summary.isNotBlank()) {
                    append("【单集简介】\n").append(issue.summary).append("\n\n")
                }
                append("【听众插话提问】\n").append(q)
            }
            runCatching { app.yuyue.companion.Companion.answer(cfg, system, prompt, maxTokens = 512, fast = true, source = app.yuyue.companion.CompanionUsage.Source.Podcast) }.getOrElse { e ->
                fallbackInterruptAnswer(issue, atSec, contextWindow, app.yuyue.companion.Companion.message(e))
            }
        } else {
            fallbackInterruptAnswer(issue, atSec, contextWindow, null)
        }

        val saved = runCatching { core.podcastAddInterrupt(issue.id, atSec, q, answer) }.getOrNull()
        interruptCache[issue.id] = runCatching { core.podcastInterrupts(issue.id) }.getOrDefault(emptyList())
        cacheVersion++
        if (saved != null && speakAnswer) {
            speakInterruptAnswer(saved.answer)
        }
        return saved
    }

    private fun fallbackInterruptAnswer(issue: PodcastIssue, atSec: Double, contextLines: String, errNote: String?): String {
        val anchor = activeSentence(issue.id)
        val quote = anchor?.let { PodcastFormat.sentenceText(it, issue.track) }
            ?: contextLines.lineSequence().lastOrNull().orEmpty()
        val head = if (quote.isNotBlank()) {
            t("已为你记在 %@ 处。刚才提到：「%@」。", PodcastFormat.clock(atSec), quote.take(64))
        } else {
            t("已把你的问题记在 %@ 处。", PodcastFormat.clock(atSec))
        }
        val tail = errNote ?: t("在「我的 › 书伴」中配置大模型后，插话将实时结合上下文为你解答。")
        return "$head $tail"
    }

    fun speakInterruptAnswer(answer: String, onDone: (() -> Unit)? = null) {
        stopSpeakingInterruptAnswer()
        if (answer.isBlank()) {
            onDone?.invoke()
            return
        }
        isSpeakingInterruptReply = true
        replyJob = scope.launch {
            try {
                SystemVoice.Engine.init(context)
                val lang = if (L10n.chinese || answer.any { it.code > 0x3000 }) "zh-Hans" else "en"
                val voice = Voices.best(lang)
                if (voice != null) {
                    app.yuyue.analytics.AirTraffic.trackTtsStarted(
                        app.yuyue.analytics.AirTraffic.ttsEngineForVoice(voice),
                        "podcast",
                    )
                }
                val speech = voice?.render(answer, lang)
                if (speech != null && speech.samples.isNotEmpty()) {
                    val track = buildSpeechAudioTrack(speech)
                    replyTrack = track
                    try {
                        track.play()
                        while (isActive && track.playbackHeadPosition < speech.samples.size) {
                            delay(100L)
                        }
                    } finally {
                        runCatching { track.stop() }
                        runCatching { track.release() }
                        if (replyTrack === track) replyTrack = null
                    }
                }
            } finally {
                isSpeakingInterruptReply = false
                onDone?.invoke()
            }
        }
    }

    fun stopSpeakingInterruptAnswer() {
        replyJob?.cancel()
        replyJob = null
        replyTrack?.let {
            runCatching { it.pause() }
            runCatching { it.release() }
        }
        replyTrack = null
        isSpeakingInterruptReply = false
    }

    // MARK: - Blind Clip Marking ("原声划线") & Micro-Clip Replay

    suspend fun markCurrentMoment(thought: String? = null): PodcastClip? {
        val cur = activeIssue ?: return null
        val list = sentences(cur.id)
        val pos = if (activeIssueID == cur.id) currentTime else cur.positionSec
        val dur = max(duration, cur.durationSec.toDouble()).let { if (it > 0) it else max(60.0, pos + 30.0) }
        val window = resolveClipWindow(list, pos, dur)
        val quote = window.quoteText.ifBlank {
            cur.summary.takeIf { it.isNotBlank() }?.take(90) ?: cur.title
        }

        // Deduplicate: pressing clip repeatedly at the same moment/sentence returns the existing clip
        // instead of creating identical duplicate entries.
        val existing = clips.firstOrNull {
            it.issueId == cur.id && kotlin.math.abs(it.t0 - window.t0) < 1.5 && it.quoteText == quote
        }
        if (existing != null) {
            lastNotice = t("这段原声已在书摘中")
            return existing
        }

        val relPath = cur.localAudioPath?.takeIf { File(it).isFile }?.let { localPath ->
            withContext(Dispatchers.IO) {
                exportLocalAudioSlice(File(localPath), window.t0, window.t1)
            }
        }

        val clip = runCatching {
            core.podcastAddClip(
                cur.id,
                window.t0,
                window.t1,
                window.speaker,
                quote,
                thought?.ifBlank { null },
                relPath,
            )
        }.getOrNull()

        if (clip != null) {
            clips = runCatching { core.podcastClips(null) }.getOrDefault(emptyList())
            library.notesChanged()
            lastNotice = t("已记下原声书摘（%@）", "${PodcastFormat.clock(window.t0)}–${PodcastFormat.clock(window.t1)}")
        }
        return clip
    }

    private fun exportLocalAudioSlice(sourceFile: File, t0: Double, t1: Double): String? {
        val clipsDir = File(core.podcastClipsDir()).apply { mkdirs() }
        val fileName = "clip-${UUID.randomUUID().toString().take(12)}.m4a"
        val outFile = File(clipsDir, fileName)
        return runCatching {
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(sourceFile.path)
                val trackIndex = (0 until extractor.trackCount).firstOrNull {
                    val mime = extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME).orEmpty()
                    mime.startsWith("audio/mp4a") || mime == MediaFormat.MIMETYPE_AUDIO_AAC
                } ?: return@runCatching null
                extractor.selectTrack(trackIndex)
                val format = extractor.getTrackFormat(trackIndex)
                val muxer = MediaMuxer(outFile.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                val outTrack = muxer.addTrack(format)
                muxer.start()
                val startUs = (max(0.0, t0) * 1_000_000.0).roundToLong()
                val endUs = (max(t0 + 1.0, t1) * 1_000_000.0).roundToLong()
                extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                val buf = ByteBuffer.allocate(256 * 1024)
                val info = MediaCodec.BufferInfo()
                var wrote = false
                while (true) {
                    val size = extractor.readSampleData(buf, 0)
                    if (size < 0) break
                    val pts = extractor.sampleTime
                    if (pts > endUs) break
                    if (pts >= startUs - 250_000L) {
                        info.offset = 0
                        info.size = size
                        info.presentationTimeUs = max(0L, pts - startUs)
                        info.flags = extractor.sampleFlags
                        muxer.writeSampleData(outTrack, buf, info)
                        wrote = true
                    }
                    extractor.advance()
                }
                runCatching { muxer.stop() }
                muxer.release()
                if (wrote && outFile.length() > 0) fileName else {
                    outFile.delete()
                    null
                }
            } finally {
                extractor.release()
            }
        }.getOrNull()
    }

    fun playClip(clip: PodcastClip) {
        if (playingClipID == clip.id) {
            stopClip()
            return
        }
        stopClip()
        pause()
        val localSlice = clip.audioRelPath?.let { File(core.podcastClipsDir(), it) }?.takeIf { it.isFile }
        val targetIssue = issue(clip.issueId)
        val uri = when {
            localSlice != null -> Uri.fromFile(localSlice)
            targetIssue?.localAudioPath?.let { File(it).isFile } == true -> Uri.fromFile(File(targetIssue.localAudioPath!!))
            !targetIssue?.audioUrl.isNullOrBlank() -> Uri.parse(targetIssue.audioUrl!!)
            else -> null
        }
        if (uri == null && targetIssue != null && usesSpokenEngine(targetIssue)) {
            start(targetIssue, from = clip.t0)
            return
        }
        if (uri == null) return

        playingClipID = clip.id
        val player = ExoPlayer.Builder(context)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
                true
            )
            .build()
        clipPlayer = player
        player.setMediaItem(MediaItem.fromUri(uri))
        player.prepare()
        val startMs = if (localSlice != null) 0L else (clip.t0 * 1000.0).roundToLong()
        val spanMs = ((clip.t1 - clip.t0).coerceIn(2.0, 90.0) * 1000.0).roundToLong()
        player.seekTo(startMs)
        player.playWhenReady = true
        clipJob = scope.launch {
            delay(spanMs + 400L)
            if (playingClipID == clip.id) stopClip()
        }
    }

    fun stopClip() {
        clipJob?.cancel()
        clipJob = null
        clipPlayer?.let {
            runCatching { it.stop() }
            runCatching { it.release() }
        }
        clipPlayer = null
        playingClipID = null
    }

    // MARK: - Discovery, RSS, Single-Episode URL, OPML & Local Audio

    suspend fun loadDiscoveryIfNeeded() {
        if (discoveredShows.isNotEmpty() || isLoadingDiscovery) return
        isLoadingDiscovery = true
        try {
            val query = if (L10n.chinese) "读书 文化 历史" else "books literature history"
            val country = if (L10n.chinese) "CN" else "US"
            val found = fetchItunesSearch(query, country, limit = 8)
            if (found.isNotEmpty()) {
                discoveredShows = found
            }
        } finally {
            isLoadingDiscovery = false
        }
    }

    suspend fun searchDirectory(query: String): List<PodcastSearchHit> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val hasCjk = q.any { it.code > 0x2E80 }
        val primaryCountry = if (hasCjk || L10n.chinese) "CN" else "US"
        val first = fetchItunesSearch(q, primaryCountry, limit = 18)
        if (first.isNotEmpty()) return first
        val fallbackCountry = if (primaryCountry == "CN") "US" else "CN"
        return fetchItunesSearch(q, fallbackCountry, limit = 18)
    }

    private suspend fun fetchItunesSearch(term: String, country: String, limit: Int): List<PodcastSearchHit> =
        withContext(Dispatchers.IO) {
            val encoded = URLEncoder.encode(term, "UTF-8")
            val url = "https://itunes.apple.com/search?media=podcast&entity=podcast&limit=$limit&country=$country&term=$encoded"
            runCatching {
                http.newCall(Request.Builder().url(url).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                    if (!r.isSuccessful) return@runCatching emptyList()
                    val root = JSONObject(r.body?.string().orEmpty())
                    val arr = root.optJSONArray("results") ?: JSONArray()
                    val out = ArrayList<PodcastSearchHit>(arr.length())
                    val seen = HashSet<String>()
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val feed = o.optString("feedUrl").trim()
                        val title = o.optString("collectionName").trim()
                        if (feed.isEmpty() || title.isEmpty() || !seen.add(feed)) continue
                        out += PodcastSearchHit(
                            id = o.optLong("collectionId", i.toLong()).toString(),
                            title = title,
                            author = o.optString("artistName").trim(),
                            feedURL = feed,
                            artworkURL = o.optString("artworkUrl600").ifEmpty { o.optString("artworkUrl100") }.ifEmpty { null },
                            genre = o.optString("primaryGenreName").ifEmpty { null },
                            episodeCount = o.optInt("trackCount", 0).takeIf { it > 0 },
                        )
                    }
                    out
                }
            }.getOrDefault(emptyList())
        }

    suspend fun subscribeFeaturedShow(hit: PodcastSearchHit): Boolean {
        if (hit.feedURL in subscribingFeedURLs) return false
        subscribingFeedURLs = subscribingFeedURLs + hit.feedURL
        return try {
            subscribeRSS(hit.feedURL, putLatestOnDesk = true)
        } finally {
            subscribingFeedURLs = subscribingFeedURLs - hit.feedURL
        }
    }

    suspend fun subscribeRSS(urlString: String, putLatestOnDesk: Boolean = true, trackAdd: Boolean = true): Boolean {
        val clean = urlString.trim()
        if (clean.isEmpty()) return false
        val normalized = if (clean.startsWith("http://") || clean.startsWith("https://")) clean else "https://$clean"
        isAddingFeed = true
        addError = null
        val added = try {
            val lower = normalized.substringBefore('?').lowercase()
            if (lower.endsWith(".mp3") || lower.endsWith(".m4a") || lower.endsWith(".aac") || lower.endsWith(".ogg") || lower.endsWith(".wav")) {
                val title = normalized.substringBefore('?').substringAfterLast('/').substringBeforeLast('.').ifBlank { t("单集音频") }
                val issue = withContext(Dispatchers.IO) {
                    core.podcastImportSingleIssue(
                        title = Uri.decode(title),
                        showTitle = t("单集直链"),
                        summary = "",
                        shownotes = "",
                        audioUrl = normalized,
                        localAudioPath = null,
                        artworkUrl = null,
                        durationSec = 0u,
                        language = "auto",
                        source = PodcastSourceKind.SINGLE_IMPORT,
                    )
                }
                reload()
                lastNotice = t("已将《%@》加入收听台", issue.title)
                true
            } else {
                val (body, contentType) = withContext(Dispatchers.IO) {
                    http.newCall(
                        Request.Builder()
                            .url(normalized)
                            .header("User-Agent", "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 YuyuePodcast/1.0")
                            .header("Accept", "application/rss+xml, application/xml, text/xml, text/html, */*")
                            .build()
                    ).execute().use { r ->
                        if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
                        (r.body?.string().orEmpty()) to (r.header("Content-Type").orEmpty().lowercase())
                    }
                }
                val trimmed = body.trimStart()
                val looksXml = contentType.contains("xml") || trimmed.startsWith("<?xml") || trimmed.startsWith("<rss") || trimmed.startsWith("<feed")
                if (looksXml) {
                    ingestRssXml(normalized, body, putLatestOnDesk)
                } else {
                    val web = parseEpisodeWebpage(body, normalized)
                    when {
                        !web.audioUrl.isNullOrBlank() -> {
                            val issue = core.podcastImportSingleIssue(
                                title = web.title.ifBlank { t("单集节目") },
                                showTitle = web.showTitle.ifBlank { t("单集导入") },
                                summary = web.summary,
                                shownotes = web.summary,
                                audioUrl = web.audioUrl,
                                localAudioPath = null,
                                artworkUrl = web.artworkUrl,
                                durationSec = web.durationSec,
                                language = "auto",
                                source = PodcastSourceKind.SINGLE_IMPORT,
                            )
                            reload()
                            lastNotice = t("已将单集《%@》加入收听台", issue.title)
                            true
                        }
                        !web.rssUrl.isNullOrBlank() -> {
                            val rssBody = withContext(Dispatchers.IO) {
                                http.newCall(Request.Builder().url(web.rssUrl!!).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                                    if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
                                    r.body?.string().orEmpty()
                                }
                            }
                            ingestRssXml(web.rssUrl!!, rssBody, putLatestOnDesk)
                        }
                        else -> {
                            // Try RSS parser anyway in case server sent text/plain
                            val rssAttempt = runCatching { parsePodcastRss(body) }.getOrNull()
                            if (rssAttempt != null && rssAttempt.episodes.isNotEmpty()) {
                                val ch = core.podcastUpsertChannelFromFeed(normalized, rssAttempt, putLatestOnDesk)
                                reload()
                                prefetchFeedTranscripts(ch.id, rssAttempt)
                                true
                            } else {
                                addError = t("未能从该链接解析出播客音频或 RSS 源")
                                false
                            }
                        }
                    }
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            addError = t("无法解析该链接，请检查地址与网络后重试")
            false
        } finally {
            isAddingFeed = false
        }
        if (added && trackAdd) app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_added")
        return added
    }

    private fun ingestRssXml(feedUrl: String, xml: String, putLatestOnDesk: Boolean): Boolean {
        val parsed = parsePodcastRss(xml)
        if (parsed.title.isBlank() && parsed.episodes.isEmpty()) {
            addError = t("这不是有效的播客 RSS 订阅源")
            return false
        }
        val ch = core.podcastUpsertChannelFromFeed(feedUrl, parsed, putLatestOnDesk)
        exhaustedChannelIDs = exhaustedChannelIDs - ch.id
        reload()
        prefetchFeedTranscripts(ch.id, parsed)
        lastNotice = t("已订阅《%@》", ch.title)
        return true
    }

    private fun prefetchFeedTranscripts(channelId: String, feed: uniffi.yuyue_core.ParsedPodcastFeed) {
        val withLinks = feed.episodes.filter { it.transcripts.isNotEmpty() }.take(3)
        if (withLinks.isEmpty()) return
        scope.launch(Dispatchers.IO) {
            val channelIssues = allIssues.filter { it.channelId == channelId }
            for (ep in withLinks) {
                val target = channelIssues.firstOrNull { it.title == ep.title || it.audioUrl == ep.audioUrl } ?: continue
                val link = ep.transcripts.firstOrNull() ?: continue
                runCatching {
                    http.newCall(Request.Builder().url(link.url).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                        if (!r.isSuccessful) return@use
                        val rawBytes = r.body?.bytes() ?: return@use
                        if (rawBytes.isEmpty()) return@use
                        val count = core.podcastImportSubtitleBytes(target.id, rawBytes, link.mimeType.ifBlank { link.url })
                        if (count > 0u) {
                            val loaded = core.podcastTranscript(target.id)
                            withContext(Dispatchers.Main) {
                                transcriptCache[target.id] = loaded
                                highlightCache[target.id] = runCatching { core.podcastHighlightSentenceIds(target.id).toSet() }.getOrDefault(emptySet())
                                reload()
                            }
                        }
                    }
                }
            }
        }
    }

    /** True when opening this episode without subtitles can auto-start offline ASR without downloading a model. */
    fun canAutoTranscribe(issue: PodcastIssue): Boolean {
        if (issue.studioKind != null) return false
        val hasAudio = !issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()
        if (!hasAudio) return false
        val lang = CohereListener.normalizeRequestLanguage(issue.language)
        return Listener.preferredInstalled(library.dataDir, lang)
    }

    /** Fetches official RSS transcript first when linked; otherwise auto-generates offline captions when ready. */
    suspend fun ensureTranscriptIfNeeded(issue: PodcastIssue) {
        if (sentences(issue.id).isNotEmpty() || issue.studioKind != null) return
        fetchRemoteTranscriptIfNeeded(issue)
        val latest = issue(issue.id) ?: return
        if (sentences(latest.id).isNotEmpty()) return
        if (!canAutoTranscribe(latest)) return
        if (latest.id in autoTranscribeSkippedIDs || isTranscribingIssueID != null) return
        autoTranscribeSkippedIDs = autoTranscribeSkippedIDs + latest.id
        transcribeOnDevice(latest.id, automatic = true)
    }

    suspend fun fetchRemoteTranscriptIfNeeded(issue: PodcastIssue) {
        if (sentences(issue.id).isNotEmpty()) return
        val url = issue.transcriptUrl?.takeIf { it.isNotBlank() } ?: return
        if (fetchingTranscriptIssueID == issue.id) return
        fetchRemoteTranscript(issue.id, url, issue.transcriptMime ?: url)
    }

    suspend fun fetchRemoteTranscript(issueID: String, urlString: String, mime: String): Int {
        if (fetchingTranscriptIssueID == issueID) return 0
        fetchingTranscriptIssueID = issueID
        return try {
            val bytes = withContext(Dispatchers.IO) {
                http.newCall(Request.Builder().url(urlString).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                    if (!r.isSuccessful) return@use ByteArray(0)
                    r.body?.bytes() ?: ByteArray(0)
                }
            }
            if (bytes.isEmpty()) return 0
            autoTranscribeSkippedIDs = autoTranscribeSkippedIDs + issueID
            if (isTranscribingIssueID == issueID) cancelTranscription()
            val count = withContext(Dispatchers.IO) {
                core.podcastImportSubtitleBytes(issueID, bytes, mime.ifBlank { urlString }).toInt()
            }
            if (count > 0) {
                transcriptCache[issueID] = runCatching { core.podcastTranscript(issueID) }.getOrDefault(emptyList())
                highlightCache[issueID] = runCatching { core.podcastHighlightSentenceIds(issueID).toSet() }.getOrDefault(emptySet())
                reload()
                lastNotice = t("已载入节目字幕（共 %lld 句）", count)
            }
            count
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            0
        } finally {
            if (fetchingTranscriptIssueID == issueID) fetchingTranscriptIssueID = null
        }
    }

    suspend fun importSubtitle(issueID: String, uri: Uri): Int {
        return try {
            val (bytes, name) = withContext(Dispatchers.IO) {
                val data = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: ByteArray(0)
                val display = queryDisplayName(uri) ?: uri.lastPathSegment ?: "subtitle.srt"
                data to display
            }
            if (bytes.isEmpty()) {
                lastNotice = t("字幕文件为空或无法读取")
                return 0
            }
            autoTranscribeSkippedIDs = autoTranscribeSkippedIDs + issueID
            if (isTranscribingIssueID == issueID) cancelTranscription()
            val count = withContext(Dispatchers.IO) {
                core.podcastImportSubtitleBytes(issueID, bytes, name).toInt()
            }
            if (count > 0) {
                transcriptCache[issueID] = runCatching { core.podcastTranscript(issueID) }.getOrDefault(emptyList())
                highlightCache[issueID] = runCatching { core.podcastHighlightSentenceIds(issueID).toSet() }.getOrDefault(emptySet())
                reload()
                lastNotice = t("已导入字幕（共 %lld 句），支持逐字逐行跟读", count)
            }
            count
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            lastNotice = t("字幕文件无法导入，请确认格式为 SRT、VTT、LRC 或 JSON")
            0
        }
    }

    suspend fun refreshAllChannels() {
        val list = channels
        if (list.isEmpty()) return
        withContext(Dispatchers.IO) {
            for (ch in list) {
                runCatching {
                    http.newCall(Request.Builder().url(ch.feedUrl).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                        if (r.isSuccessful) {
                            val parsed = parsePodcastRss(r.body?.string().orEmpty())
                            core.podcastUpsertChannelFromFeed(ch.feedUrl, parsed, false)
                        }
                    }
                }
            }
        }
        exhaustedChannelIDs = emptySet()
        reload()
    }

    suspend fun refreshChannel(channel: PodcastChannel) {
        withContext(Dispatchers.IO) {
            runCatching {
                http.newCall(Request.Builder().url(channel.feedUrl).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                    if (r.isSuccessful) {
                        val parsed = parsePodcastRss(r.body?.string().orEmpty())
                        core.podcastUpsertChannelFromFeed(channel.feedUrl, parsed, false)
                    }
                }
            }
        }
        exhaustedChannelIDs = exhaustedChannelIDs - channel.id
        reload()
    }

    fun unsubscribeImpact(channel: PodcastChannel): PodcastUnsubscribeImpact =
        runCatching { core.podcastUnsubscribeImpact(channel.id) }
            .getOrElse { PodcastUnsubscribeImpact(0u, 0u, 0u, 0u) }

    fun unsubscribeChannel(channel: PodcastChannel, keepSaved: Boolean): PodcastUnsubscribeReceipt? {
        val receipt = runCatching { core.podcastUnsubscribeChannel(channel.id, keepSaved) }.getOrNull() ?: return null
        val removedSet = receipt.removedIssueIds.toHashSet()
        if (activeIssueID != null && activeIssueID in removedSet) {
            stopPlayback()
            activeIssueID = null
        }
        for (id in receipt.removedIssueIds) {
            transcriptCache.remove(id)
            highlightCache.remove(id)
            interruptCache.remove(id)
        }
        exhaustedChannelIDs = exhaustedChannelIDs - channel.id
        loadingMoreChannelIDs = loadingMoreChannelIDs - channel.id
        reload()
        return receipt
    }

    fun restoreUnsubscribedChannel(receipt: PodcastUnsubscribeReceipt) {
        runCatching { core.podcastRestoreChannel(receipt.channelId, receipt.removedIssueIds) }
        reload()
    }

    fun channelForShowKey(key: String): PodcastChannel? =
        channels.firstOrNull { it.title.ifBlank { it.id } == key }

    suspend fun loadMoreEpisodes(channel: PodcastChannel): Int {
        if (channel.id in loadingMoreChannelIDs) return 0
        loadingMoreChannelIDs = loadingMoreChannelIDs + channel.id
        return try {
            val xml = withContext(Dispatchers.IO) {
                http.newCall(
                    Request.Builder()
                        .url(channel.feedUrl)
                        .header("User-Agent", "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 YuyuePodcast/1.0")
                        .header("Accept", "application/rss+xml, application/xml, text/xml, */*")
                        .build()
                ).execute().use { r ->
                    if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
                    r.body?.string().orEmpty()
                }
            }
            val parsed = withContext(Dispatchers.IO) { parsePodcastRss(xml) }
            val existing = allIssues.filter { it.channelId == channel.id }
            val existingAudio = existing.mapNotNull { it.audioUrl }.toSet()
            val existingTitles = existing.map { it.title }.toSet()
            val lastIdx = parsed.episodes.indexOfLast { it.audioUrl in existingAudio || it.title in existingTitles }
            val remaining = parsed.episodes.drop(lastIdx + 1)
            val batch = remaining.take(20)
            if (batch.isEmpty()) {
                exhaustedChannelIDs = exhaustedChannelIDs + channel.id
                lastNotice = t("已加载该节目全部往期")
                return 0
            }
            val beforeCount = allIssues.size
            val batchFeed = parsed.copy(episodes = batch)
            withContext(Dispatchers.IO) {
                core.podcastUpsertChannelFromFeed(channel.feedUrl, batchFeed, false)
            }
            reload()
            val added = max(0, allIssues.size - beforeCount)
            if (remaining.size <= batch.size || added == 0) {
                exhaustedChannelIDs = exhaustedChannelIDs + channel.id
            }
            lastNotice = if (added > 0) t("已加载 %lld 期往期节目", added) else t("已加载该节目全部往期")
            added
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            lastNotice = t("加载往期节目失败，请检查网络后重试")
            0
        } finally {
            loadingMoreChannelIDs = loadingMoreChannelIDs - channel.id
        }
    }

    suspend fun importOPML(uri: Uri): Int {
        val xml = withContext(Dispatchers.IO) {
            context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }.orEmpty()
        }
        if (xml.isBlank()) return 0
        val feeds = runCatching { parsePodcastOpml(xml) }.getOrDefault(emptyList())
        var count = 0
        for (f in feeds.take(24)) {
            if (subscribeRSS(f.xmlUrl, putLatestOnDesk = count == 0, trackAdd = false)) count++
        }
        if (count > 0) app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_added")
        reload()
        return count
    }

    suspend fun importLocalAudio(uri: Uri): PodcastIssue? = withContext(Dispatchers.IO) {
        val displayName = queryDisplayName(uri) ?: "audio-${System.currentTimeMillis()}.m4a"
        val ext = displayName.substringAfterLast('.', "m4a").lowercase().take(5)
        val audioDir = File(File(core.podcastClipsDir()).parentFile, "audio").apply { mkdirs() }
        val dst = File(audioDir, "local-${UUID.randomUUID().toString().take(10)}.$ext")
        context.contentResolver.openInputStream(uri)?.use { input ->
            dst.outputStream().use { out -> input.copyTo(out) }
        } ?: return@withContext null

        val retriever = MediaMetadataRetriever()
        var durSec = 0u
        var metaTitle: String? = null
        var metaArtist: String? = null
        try {
            retriever.setDataSource(dst.path)
            durSec = ((retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) / 1000L).toUInt()
            metaTitle = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.trim()?.takeIf { it.isNotEmpty() }
            metaArtist = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
        } finally {
            runCatching { retriever.release() }
        }

        val cleanTitle = metaTitle ?: displayName.substringBeforeLast('.').ifBlank { t("本地录音") }
        val issue = core.podcastImportSingleIssue(
            title = cleanTitle,
            showTitle = metaArtist ?: t("本机音频"),
            summary = "",
            shownotes = "",
            audioUrl = null,
            localAudioPath = dst.path,
            artworkUrl = null,
            durationSec = durSec,
            language = "auto",
            source = PodcastSourceKind.LOCAL_AUDIO,
        )
        withContext(Dispatchers.Main) {
            reload()
            lastNotice = t("已将《%@》加入收听台", issue.title)
        }
        app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_added")
        issue
    }

    private fun queryDisplayName(uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    // MARK: - On-Device Cohere 2.0 Transcription (`Listener`)

    fun cancelTranscription() {
        isTranscribingIssueID?.let { autoTranscribeSkippedIDs = autoTranscribeSkippedIDs + it }
        transcribeJob?.cancel()
        transcribeJob = null
        isTranscribingIssueID = null
        transcribeStatus = null
    }

    private fun podcastAudioCacheDir(): File =
        File(File(core.podcastClipsDir()).parentFile, "cache").apply { mkdirs() }

    private val cachedAudioExts = listOf("mp3", "m4a", "aac", "ogg", "opus", "wav", "flac")

    fun cachedAudioFile(issueId: String): File? {
        val dir = runCatching { podcastAudioCacheDir() }.getOrNull() ?: return null
        for (ext in cachedAudioExts) {
            val f = File(dir, "$issueId.$ext")
            if (f.isFile && f.length() > 1024) return f
        }
        return null
    }

    fun downloadedAudioFile(issueId: String): File? {
        issue(issueId)?.localAudioPath?.let(::File)?.takeIf { it.isFile && it.length() > 1024 }?.let { return it }
        return cachedAudioFile(issueId)
    }

    fun hasOfflineAudio(issueId: String): Boolean {
        @Suppress("UNUSED_EXPRESSION") audioCacheVersion
        return downloadedAudioFile(issueId) != null
    }

    suspend fun downloadEpisodeAudio(issue: PodcastIssue): File? {
        downloadedAudioFile(issue.id)?.let { return it }
        val remoteUrl = issue.audioUrl?.takeIf { it.isNotBlank() } ?: return null
        if (issue.id in downloadingAudioIds) return null
        downloadingAudioIds = downloadingAudioIds + issue.id
        return try {
            val file = withContext(Dispatchers.IO) {
                val cacheDir = podcastAudioCacheDir()
                val rawPath = remoteUrl.substringBefore('?')
                val ext = rawPath.substringAfterLast('.', "mp3").lowercase().takeIf { it in cachedAudioExts } ?: "mp3"
                val dest = File(cacheDir, "${issue.id}.$ext")
                if (dest.isFile && dest.length() > 1024) return@withContext dest
                val tmp = File(cacheDir, "${issue.id}.$ext.part")
                try {
                    http.newCall(Request.Builder().url(remoteUrl).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                        if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
                        val stream = r.body?.byteStream() ?: throw java.io.IOException("empty audio body")
                        tmp.outputStream().use { out -> stream.copyTo(out) }
                    }
                    if (dest.exists()) dest.delete()
                    if (!tmp.renameTo(dest)) {
                        tmp.copyTo(dest, overwrite = true)
                        tmp.delete()
                    }
                    dest
                } catch (e: Throwable) {
                    tmp.delete()
                    throw e
                }
            }
            audioCacheVersion++
            lastNotice = t("已下载离线音频")
            file
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            lastNotice = t("下载音频失败，请检查网络后重试")
            null
        } finally {
            downloadingAudioIds = downloadingAudioIds - issue.id
        }
    }

    fun removeDownloadedAudio(issueId: String): Boolean {
        val dir = runCatching { podcastAudioCacheDir() }.getOrNull() ?: return false
        var removed = false
        for (ext in cachedAudioExts) {
            val f = File(dir, "$issueId.$ext")
            if (f.isFile && f.delete()) removed = true
            val part = File(dir, "$issueId.$ext.part")
            if (part.isFile) part.delete()
        }
        if (removed) audioCacheVersion++
        return removed
    }

    fun listDownloadedEpisodes(): List<DownloadedEpisode> {
        @Suppress("UNUSED_EXPRESSION") audioCacheVersion
        @Suppress("UNUSED_EXPRESSION") cacheVersion
        val cacheById = LinkedHashMap<String, File>()
        val dir = runCatching { podcastAudioCacheDir() }.getOrNull()
        dir?.listFiles()
            ?.filter { it.isFile && it.length() > 1024 && !it.name.endsWith(".part") }
            ?.forEach { file -> cacheById[file.nameWithoutExtension] = file }

        val all = allIssues
        val issueById = LinkedHashMap<String, PodcastIssue>(all.size)
        val orderedIds = LinkedHashSet<String>()
        for (item in all) {
            issueById[item.id] = item
            val localFile = item.localAudioPath?.let(::File)?.takeIf { it.isFile && it.length() > 1024 }
            if (localFile != null && item.id !in cacheById) {
                cacheById[item.id] = localFile
            }
            val hasAudio = item.id in cacheById
            val hasSub = sentences(item.id).isNotEmpty()
            if (hasAudio || hasSub) orderedIds += item.id
        }
        for (id in cacheById.keys) {
            orderedIds += id
        }

        return orderedIds.map { id ->
            val found = issueById[id] ?: issue(id)
            val audioFile = cacheById[id] ?: downloadedAudioFile(id)
            val hasSub = sentences(id).isNotEmpty()
            val hasRemote = !found?.audioUrl.isNullOrBlank()
            DownloadedEpisode(
                issueId = id,
                issue = found,
                file = audioFile,
                sizeBytes = audioFile?.length() ?: 0L,
                hasTranscript = hasSub,
                hasRemoteAudio = hasRemote,
            )
        }.sortedWith(
            compareByDescending<DownloadedEpisode> { it.file != null }
                .thenByDescending { it.file?.lastModified() ?: ((it.issue?.lastPlayedAt ?: it.issue?.addedAt ?: 0L) * 1000L) },
        )
    }

    fun exportAudioExtension(issueId: String, target: PodcastIssue? = issue(issueId)): String {
        downloadedAudioFile(issueId)?.extension?.lowercase()?.takeIf { it.isNotEmpty() }?.let { return it }
        val rawPath = target?.audioUrl?.substringBefore('?')?.trim().orEmpty()
        return rawPath.substringAfterLast('.', "mp3").lowercase().takeIf { it in cachedAudioExts } ?: "mp3"
    }

    fun exportFileStem(issueId: String, target: PodcastIssue? = issue(issueId)): String =
        app.yuyue.speech.ChapterAudioExport.sanitizeFilename(
            listOfNotNull(target?.showTitle?.takeIf { it.isNotBlank() }, target?.title?.takeIf { it.isNotBlank() })
                .joinToString(" - "),
            issueId,
        )

    fun exportEpisodeLrc(
        issueId: String,
        includeSpeaker: Boolean = true,
        includeTranslation: Boolean = true,
        enhanced: Boolean = false,
    ): String = core.podcastExportLrc(issueId, includeSpeaker, includeTranslation, enhanced)

    suspend fun prepareExportFiles(
        issueId: String,
        includeAudio: Boolean,
        includeLrc: Boolean,
    ): List<Pair<File, String>> {
        val target = issue(issueId)
        var audioSrc: File? = if (includeAudio) downloadedAudioFile(issueId) else null
        if (includeAudio && (audioSrc == null || !audioSrc.isFile)) {
            if (target != null && !target.audioUrl.isNullOrBlank()) {
                audioSrc = downloadEpisodeAudio(target)
            }
        }
        return withContext(Dispatchers.IO) {
            val stem = exportFileStem(issueId, target)
            val outDir = File(context.cacheDir, "export/podcast").apply { mkdirs() }
            val result = mutableListOf<Pair<File, String>>()
            if (includeAudio) {
                val src = audioSrc
                if (src != null && src.isFile) {
                    val ext = src.extension.lowercase().ifEmpty { "mp3" }
                    val dest = File(outDir, "$stem.$ext")
                    src.copyTo(dest, overwrite = true)
                    val mime = when (ext) {
                        "mp3" -> "audio/mpeg"
                        "m4a", "aac" -> "audio/mp4"
                        "wav" -> "audio/wav"
                        "ogg", "opus" -> "audio/ogg"
                        "flac" -> "audio/flac"
                        else -> "audio/*"
                    }
                    result += dest to mime
                }
            }
            if (includeLrc) {
                val lrc = runCatching { exportEpisodeLrc(issueId) }.getOrNull()?.takeIf { it.isNotBlank() }
                if (lrc != null) {
                    val dest = File(outDir, "$stem.lrc")
                    dest.writeText(lrc, Charsets.UTF_8)
                    result += dest to "text/plain"
                }
            }
            result
        }
    }

    private suspend fun ensureLocalAudioFile(target: PodcastIssue): File? {
        downloadedAudioFile(target.id)?.let { return it }
        val remoteUrl = target.audioUrl?.takeIf { it.isNotBlank() } ?: return null
        val cacheDir = podcastAudioCacheDir()
        val rawPath = remoteUrl.substringBefore('?')
        val ext = rawPath.substringAfterLast('.', "mp3").lowercase().takeIf {
            it in cachedAudioExts
        } ?: "mp3"
        val cached = File(cacheDir, "${target.id}.$ext")
        if (cached.isFile && cached.length() > 1024) return cached

        transcribeStatus = t("正在缓存单集音频以便本机识别…")
        lastNotice = transcribeStatus
        val tmp = File(cacheDir, "${target.id}.$ext.part")
        return withContext(Dispatchers.IO) {
            http.newCall(Request.Builder().url(remoteUrl).header("User-Agent", "YuyuePodcast/1.0").build()).execute().use { r ->
                if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
                val stream = r.body?.byteStream() ?: throw java.io.IOException("empty audio body")
                tmp.outputStream().use { out -> stream.copyTo(out) }
            }
            if (cached.exists()) cached.delete()
            if (!tmp.renameTo(cached)) {
                tmp.copyTo(cached, overwrite = true)
                tmp.delete()
            }
            withContext(Dispatchers.Main) { audioCacheVersion++ }
            cached
        }
    }

    suspend fun transcribeOnDevice(issueID: String, automatic: Boolean = false): Boolean {
        val target = issue(issueID) ?: return false
        if (!automatic) {
            autoTranscribeSkippedIDs = autoTranscribeSkippedIDs - issueID
            if (isTranscribingIssueID != null && isTranscribingIssueID != issueID) {
                cancelTranscription()
            }
        }
        if (isTranscribingIssueID != null) return false
        isTranscribingIssueID = issueID
        transcribeStatus = if (automatic) t("正在自动准备字幕…") else t("正在准备音频…")
        app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_transcribe")

        val job = scope.launch {
            try {
                val path = ensureLocalAudioFile(target)
                if (path == null) {
                    lastNotice = t("这期节目没有可用的音频文件或直链")
                    return@launch
                }
                val lang = CohereListener.normalizeRequestLanguage(target.language)
                if (!Listener.preferredInstalled(library.dataDir, lang)) {
                    if (!Listener.willDownloadCohere(library.dataDir, lang)) {
                        lastNotice = t("当前设备或语言暂不支持本机 Cohere 2.0 离线转写")
                        return@launch
                    }
                    val tier = CohereListener.modelTier
                    transcribeStatus = t("正在准备 Cohere 2.0 离线识别模型（约 %lld MB）…", tier.totalMb)
                    lastNotice = transcribeStatus
                    Listener.ensurePreferred(library.dataDir, lang) { p ->
                        transcribeStatus = t("正在下载语音识别模型 · %lld%%", (p * 100).roundToInt())
                        lastNotice = transcribeStatus
                    }
                }

                // Focus-first progressive transcription when Cohere is active:
                // slice around the current playback position first (30 s) so live captions appear within seconds,
                // then stream remaining 60 s chunks in the background with optional Sortformer speaker diarization.
                if (CohereListener.shouldUse(library.dataDir, lang)) {
                    var totalDur = if (activeIssueID == issueID) {
                        max(duration, target.durationSec.toDouble())
                    } else {
                        target.durationSec.toDouble()
                    }
                    if (totalDur <= 1.0) {
                        val r = MediaMetadataRetriever()
                        runCatching {
                            r.setDataSource(path.path)
                            totalDur = (r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) / 1000.0
                        }
                        runCatching { r.release() }
                    }
                    val rawFocus = if (activeIssueID == issueID) currentTime else target.positionSec
                    val focusSec = if (totalDur > 0.0) rawFocus.coerceIn(0.0, totalDur) else max(0.0, rawFocus)
                    val slices = ArrayList<Pair<Double, Double>>()
                    if (totalDur > 35.0) {
                        val firstStart = max(0.0, focusSec - 2.0)
                        val firstEnd = min(totalDur, firstStart + 30.0)
                        slices += firstStart to firstEnd
                        var cursor = firstEnd
                        while (cursor < totalDur - 0.5) {
                            val nextEnd = min(totalDur, cursor + 60.0)
                            slices += cursor to nextEnd
                            cursor = nextEnd
                        }
                        if (firstStart > 0.5) {
                            var back = 0.0
                            while (back < firstStart - 0.5) {
                                val nextEnd = min(firstStart, back + 60.0)
                                slices += back to nextEnd
                                back = nextEnd
                            }
                        }
                    } else {
                        slices += 0.0 to max(0.0, totalDur)
                    }

                    val speakerPrefix = if (L10n.chinese) "嘉宾" else "Speaker"
                    val useDiarize = CohereListener.diarizeEnabled && CohereListener.diarizeInstalled(library.dataDir)
                    var coveredSec = 0.0
                    var mergedTotal = 0
                    for ((idx, range) in slices.withIndex()) {
                        coroutineContext.ensureActive()
                        val (s0, s1) = range
                        val span = if (s1 > s0) s1 - s0 else max(1.0, totalDur)
                        transcribeStatus = if (idx == 0) {
                            t("正在优先转写当前位置字幕…")
                        } else {
                            val pct = ((coveredSec / max(1.0, totalDur)) * 100.0).roundToInt().coerceIn(1, 99)
                            t("正在后台转写其余段落 · %lld%%", pct)
                        }
                        lastNotice = transcribeStatus
                        val res = CohereListener.fileRangeDetailed(
                            dataDir = library.dataDir,
                            audio = path,
                            fromSec = s0,
                            toSec = s1,
                            lang = lang,
                            offset = 0.0,
                            vadSplit = true,
                        )
                        if (res != null) {
                            val built = if (res.words.isNotEmpty()) {
                                val effLang = res.detectedLanguage?.takeIf { it.isNotBlank() } ?: target.language.ifBlank { "auto" }
                                withContext(Dispatchers.Default) {
                                    podcastSentencesFromWords(
                                        res.words,
                                        if (useDiarize) null else target.showTitle.takeIf { it.isNotBlank() },
                                        effLang,
                                    )
                                }
                            } else {
                                emptyList()
                            }
                            val rangeEnd = if (s1 > s0) s1 else (built.lastOrNull()?.t1 ?: (s0 + 1.0))
                            val merged = withContext(Dispatchers.IO) {
                                core.podcastMergeTranscriptChunk(
                                    issueId = issueID,
                                    rangeStartSec = s0,
                                    rangeEndSec = rangeEnd,
                                    chunkSentences = built,
                                    fidelity = PodcastFidelity.L2_MAGAZINE,
                                    detectedLanguage = res.detectedLanguage,
                                )
                            }
                            mergedTotal = merged.size
                            transcriptCache[issueID] = merged
                            highlightCache[issueID] = runCatching { core.podcastHighlightSentenceIds(issueID).toSet() }.getOrDefault(emptySet())
                            reload()
                        }
                        coveredSec += span
                    }
                    // Run one full-episode streaming Sortformer pass after all slices finish so speaker IDs never flip across chunks.
                    if (useDiarize && mergedTotal > 0) {
                        coroutineContext.ensureActive()
                        transcribeStatus = t("正在区分说话人…")
                        lastNotice = transcribeStatus
                        val turns = CohereListener.diarizeRange(library.dataDir, path, 0.0, totalDur, offset = 0.0)
                        if (turns.isNotEmpty()) {
                            val current = withContext(Dispatchers.IO) {
                                runCatching { core.podcastTranscript(issueID) }.getOrDefault(transcriptCache[issueID].orEmpty())
                            }
                            if (current.isNotEmpty()) {
                                val assigned = withContext(Dispatchers.Default) {
                                    podcastAssignSpeakers(current, turns, speakerPrefix)
                                }
                                withContext(Dispatchers.IO) {
                                    core.podcastSetTranscript(issueID, assigned, PodcastFidelity.L2_MAGAZINE)
                                }
                                val reloaded = withContext(Dispatchers.IO) {
                                    runCatching { core.podcastTranscript(issueID) }.getOrDefault(assigned)
                                }
                                mergedTotal = reloaded.size
                                transcriptCache[issueID] = reloaded
                                highlightCache[issueID] = runCatching { core.podcastHighlightSentenceIds(issueID).toSet() }.getOrDefault(emptySet())
                                reload()
                            }
                        }
                    }
                    if (mergedTotal > 0) {
                        lastNotice = t("已生成逐字字幕（共 %lld 句）", mergedTotal)
                    } else {
                        lastNotice = t("未能从该音频中识别出清晰语音")
                    }
                    return@launch
                }

                lastNotice = t("当前设备或语言暂不支持本机 Cohere 2.0 离线转写")
            } catch (e: CancellationException) {
                lastNotice = t("已取消生成字幕")
                throw e
            } catch (_: Exception) {
                lastNotice = t("本机生成字幕未能完成，请稍后重试")
            } finally {
                if (isTranscribingIssueID == issueID) {
                    CohereListener.unload()
                    isTranscribingIssueID = null
                    transcribeStatus = null
                    transcribeJob = null
                }
            }
        }
        transcribeJob = job
        job.join()
        return sentences(issueID).isNotEmpty()
    }

    // MARK: - Private Studio Generation ("酿一期书房电台")

    suspend fun generateStudioEpisode(
        kind: StudioKind,
        bookIDs: List<String>,
        minutes: UInt,
        topic: String?,
        noSpoiler: Boolean = true,
        voiceStyle: String = studioVoiceStyle,
    ): PodcastIssue? {
        if (isGeneratingStudio) return null
        isGeneratingStudio = true
        selectStudioVoiceStyle(voiceStyle)
        studioStatus = t("正在整理书摘与阅读进度…")
        return try {
            val brief = withContext(Dispatchers.IO) {
                core.buildStudioBrief(kind, bookIDs, minutes, topic?.trim()?.ifEmpty { null })
            }
            val cfg = CompanionConfig.current
            val rawJson = if (cfg != null && cfg.isReady) {
                studioStatus = t("正在用 %@ 编排双人对谈台本…", cfg.provider.title)
                val sys = if (noSpoiler) brief.systemPrompt
                else brief.systemPrompt + "\n（听众已允许结合全书脉络深入展开讨论。）"
                runCatching {
                    app.yuyue.companion.Companion.answer(cfg, sys, brief.userPrompt, maxTokens = 2800)
                }.getOrDefault("")
            } else {
                studioStatus = t("正在本机编排精读电台…")
                ""
            }
            studioStatus = t("正在封存逐字稿与章节锚点…")
            val lang = if (kind == StudioKind.VOCAB_RADIO) "en" else if (L10n.chinese) "zh-Hans" else "en"
            val issue = withContext(Dispatchers.IO) {
                val draft = core.finalizeStudioScript(brief, rawJson)
                core.podcastSaveStudioIssue(kind, draft, bookIDs, lang)
            }
            transcriptCache.remove(issue.id)
            highlightCache.remove(issue.id)
            reload()
            ensureTranscriptLoaded(issue.id)
            lastNotice = t("《%@》已生成", issue.title)
            app.yuyue.analytics.AirTraffic.trackAudioFeatureUsed("podcast_added")
            issue
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            addError = app.yuyue.companion.Companion.message(e)
            null
        } finally {
            isGeneratingStudio = false
            studioStatus = null
        }
    }

    // MARK: - Media3 Notification & Lock-Screen Bridge

    inner class PodcastSessionPlayer : SimpleBasePlayer(Looper.getMainLooper()) {
        fun refresh() = invalidateState()

        override fun getState(): State {
            val commands = Media3Player.Commands.Builder().addAll(
                COMMAND_PLAY_PAUSE,
                COMMAND_STOP,
                COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
                COMMAND_SEEK_TO_NEXT,
                COMMAND_SEEK_TO_PREVIOUS,
                COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
                COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
                COMMAND_GET_CURRENT_MEDIA_ITEM,
                COMMAND_GET_METADATA,
                COMMAND_GET_TIMELINE,
            ).build()
            val builder = State.Builder()
                .setAvailableCommands(commands)
                .setSeekBackIncrementMs(15_000L)
                .setSeekForwardIncrementMs(15_000L)
            val cur = activeIssue
            if (cur == null) {
                return builder.setPlaybackState(STATE_IDLE)
                    .setPlayWhenReady(false, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                    .build()
            }
            val sentenceLine = activeSentence(cur.id)?.let { PodcastFormat.sentenceText(it, cur.track) }
            val subtitleLine = app.yuyue.speech.PlaybackNotificationFormatter.formatSubtitle(
                line = sentenceLine,
                author = cur.showTitle,
                fallback = cur.title,
            )
            val meta = MediaMetadata.Builder()
                .setTitle(cur.title)
                .setDisplayTitle(cur.title)
                .setArtist(subtitleLine)
                .setSubtitle(subtitleLine)
                .setAlbumTitle(cur.showTitle)
                .apply { cur.artworkUrl?.takeIf { it.isNotBlank() }?.let { setArtworkUri(Uri.parse(it)) } }
                .build()
            val episodeDuration = this@PodcastHub.duration
            val durUs = if (episodeDuration > 0) (episodeDuration * 1_000_000.0).roundToLong() else C.TIME_UNSET
            val item = MediaItemData.Builder(cur.id)
                .setMediaItem(MediaItem.Builder().setMediaId(cur.id).setMediaMetadata(meta).build())
                .setMediaMetadata(meta)
                .setDurationUs(durUs)
                .setIsSeekable(true)
                .build()
            val posMs = (currentTime * 1000.0).roundToLong()
            return builder
                .setPlaylist(listOf(item))
                .setCurrentMediaItemIndex(0)
                .setContentPositionMs(posMs)
                .setPlaybackParameters(PlaybackParameters(rate))
                .setPlaybackState(STATE_READY)
                .setPlayWhenReady(this@PodcastHub.isPlaying, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                .build()
        }

        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
            if (playWhenReady) {
                activeIssue?.let { start(it, from = currentTime) }
            } else {
                pause()
            }
            return Futures.immediateVoidFuture()
        }

        override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
            when (seekCommand) {
                COMMAND_SEEK_BACK, COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> skip(-15.0)
                COMMAND_SEEK_FORWARD, COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> skip(15.0)
                else -> if (positionMs >= 0) seek(positionMs / 1000.0)
            }
            return Futures.immediateVoidFuture()
        }

        override fun handleStop(): ListenableFuture<*> {
            stopPlayback()
            return Futures.immediateVoidFuture()
        }
    }

    companion object {
        private const val PREF_RATE = "podcast.rate"
        private const val PREF_STUDIO_VOICE = "podcast.studio.voice"
        private const val PREF_STEP_MODE = "podcast.stepBySentence"

        /** Unified playback speed presets shared with Audiobook & Reader (`3×` ceiling). */
        val SUPPORTED_RATES: List<Float> = listOf(0.75f, 1f, 1.1f, 1.2f, 1.25f, 1.5f, 1.75f, 2f, 2.5f, 3f)

        fun formatRate(r: Float): String =
            (if (r == r.toInt().toFloat()) r.toInt().toString() else r.toString().trimEnd('0')) + "×"
    }
}
