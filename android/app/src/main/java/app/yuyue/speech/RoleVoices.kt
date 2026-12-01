package app.yuyue.speech

import android.content.Context
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import uniffi.yuyue_core.Role
import uniffi.yuyue_core.RoleVoice
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * 分角色朗读: each sentence read by the voice of whoever says it. Nobody has
 * one of their own until the reader gives it: by default everything is the narrator's, so a book
 * sounds as it always did. Lines the script isn't sure of stay the narrator's too.
 */
class BookRoles(private val core: YuyueCore, private val bookID: String) {
    private var roles: List<Role> = emptyList()
    private val speakers = HashMap<Int, List<String?>>()

    init { reload() }

    fun reload() {
        roles = runCatching { core.bookRoles(bookID) }.getOrDefault(emptyList())
        speakers.clear()
    }

    val any: Boolean get() = roles.isNotEmpty()

    fun role(name: String): RoleVoice? = roles.firstOrNull { it.name == name }?.voice

    suspend fun voiceForRole(name: String, language: String, narrator: suspend () -> BookVoice?): BookVoice? {
        val role = role(name) ?: return null
        val plain = abs(role.rate - 1) < 0.01 && abs(role.pitch) < 0.01
        val configuredId = role.voice?.takeIf { it.isNotEmpty() }
        var base: BookVoice? = if (configuredId != null) {
            val found = Voices.find(configuredId, bookID)
            if (found == null || !found.speaks(language) || (found as? ClonedVoice)?.isReady == false) {
                throw IllegalStateException(t("角色「%@」设定的声音当前不可用，请在人物声音中重选", name))
            }
            found
        } else null
        if (base == null && plain) return null
        if (base == null) base = narrator() ?: return null
        return if (plain) base else TunedVoice(base, role.rate.toFloat(), role.pitch.toFloat())
    }

    /** The voice for one sentence, or null for the narrator's. */
    suspend fun voice(section: Int, sentence: Int, language: String, narrator: suspend () -> BookVoice?): BookVoice? {
        if (!any) return null
        val list = speakers.getOrPut(section) { runCatching { core.sectionRoles(bookID, section.toUInt()) }.getOrDefault(emptyList()) }
        val who = list.getOrNull(sentence) ?: return null
        return voiceForRole(who, language, narrator)
    }

    /** One spoken slice inside a multi-speaker sentence (`role == null` means narrator). */
    data class Segment(val voice: BookVoice, val text: String, val role: String?)

    /** Preserves which underlying voice (and optional role) actually failed while rendering segments. */
    class SegmentFailure(val voiceId: String, val role: String?, cause: Throwable) : Exception(cause.message, cause)

    /**
     * Segment-level plan for manual role reading (used when 广播剧模式 is off): splits
     * `"宝玉笑道：「你好。」"` into narrator + character speech so narration tags stay in the
     * narrator's voice and two speakers in one sentence don't overwrite each other.
     * Returns null when the whole sentence uses a single narrator voice.
     */
    suspend fun segmentPlan(section: Int, sentence: Int, language: String, narrator: suspend () -> BookVoice?): List<Segment>? {
        if (!any) return null
        val defaultVoice = narrator() ?: return null
        val segs = runCatching { core.roleSentenceSegments(bookID, section.toUInt(), sentence.toUInt()) }.getOrNull().orEmpty()
        if (segs.isEmpty()) return null
        var hasCustom = false
        val out = ArrayList<Segment>(segs.size)
        for (seg in segs) {
            val custom = seg.role?.let { voiceForRole(it, language) { defaultVoice } }
            if (custom != null) {
                hasCustom = true
                out += Segment(custom, seg.text, seg.role)
            } else {
                out += Segment(defaultVoice, seg.text, null)
            }
        }
        return if (hasCustom) out else null
    }

    /** Renders a multi-segment manual-role sentence into one `Speech` at 48 kHz with a short breath between speaker changes. */
    suspend fun renderSegments(plan: List<Segment>, language: String): Speech? {
        if (plan.size == 1) {
            val seg = plan[0]
            return try {
                seg.voice.render(seg.text, language)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                throw SegmentFailure(baseVoiceId(seg.voice), seg.role, e)
            }
        }
        val parts = ArrayList<FloatArray>(plan.size)
        for (seg in plan) {
            val sp = try {
                seg.voice.render(seg.text, language)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                throw SegmentFailure(baseVoiceId(seg.voice), seg.role, e)
            } ?: continue
            if (sp.samples.isEmpty()) continue
            val at48 = resampleShortTo48k(sp.samples, sp.rate)
            if (at48.isNotEmpty()) parts += at48
        }
        if (parts.isEmpty()) return null
        val gap = 3_840 // 0.08 s at 48 kHz
        val total = parts.sumOf { it.size } + gap * (parts.size - 1).coerceAtLeast(0)
        val joined = ShortArray(total)
        var at = 0
        parts.forEachIndexed { idx, part ->
            if (idx > 0) at += gap
            for (k in part.indices) {
                joined[at + k] = (part[k].coerceIn(-1f, 1f) * 32767).toInt().toShort()
            }
            at += part.size
        }
        return Speech(joined, 48_000)
    }

    companion object {
        internal fun baseVoiceId(voice: BookVoice): String =
            if (voice is TunedVoice) baseVoiceId(voice.base) else voice.id

        /** Zero-boxing linear resampler matching `playback_api.rs::drama_resample` (to 48 kHz). */
        internal fun resampleShortTo48k(samples: ShortArray, fromRate: Int): FloatArray {
            if (samples.isEmpty()) return FloatArray(0)
            val to = 48_000.0
            val from = maxOf(1, fromRate).toDouble()
            if (kotlin.math.abs(from - to) < 1.0) {
                return FloatArray(samples.size) { samples[it] / 32768f }
            }
            val n = kotlin.math.round(samples.size.toDouble() * to / from).toInt()
            val lastIdx = samples.size - 1
            return FloatArray(n) { i ->
                val x = i.toDouble() * from / to
                val k = kotlin.math.floor(x).toInt()
                val f = (x - k.toDouble()).toFloat()
                val a = samples[minOf(k, lastIdx)] / 32768f
                val b = samples[minOf(k + 1, lastIdx)] / 32768f
                a + (b - a) * f
            }
        }

        internal fun resampleFloatTo48k(samples: FloatArray, fromRate: Int): FloatArray {
            if (samples.isEmpty()) return FloatArray(0)
            val to = 48_000.0
            val from = maxOf(1, fromRate).toDouble()
            if (kotlin.math.abs(from - to) < 1.0) return samples
            val n = kotlin.math.round(samples.size.toDouble() * to / from).toInt()
            val lastIdx = samples.size - 1
            return FloatArray(n) { i ->
                val x = i.toDouble() * from / to
                val k = kotlin.math.floor(x).toInt()
                val f = (x - k.toDouble()).toFloat()
                val a = samples[minOf(k, lastIdx)]
                val b = samples[minOf(k + 1, lastIdx)]
                a + (b - a) * f
            }
        }
    }
}

/** A voice a little faster or slower, higher or lower: one character's own 快慢 and 高低 on top
 *  of whichever voice reads them. */
class TunedVoice(val base: BookVoice, val rate: Float, val pitch: Float) : BookVoice by base {
    override val id: String = "${base.id}#$rate#$pitch"
    override suspend fun render(text: String, language: String): Speech? {
        if (base is SystemVoice) return base.render(text, language, rate, 2f.pow(pitch / 12f))
        val s = base.render(text, language) ?: return null
        val tuned = uniffi.yuyue_core.tuneSpeechPcm(s.samples.toList(), s.rate.toUInt(), rate, pitch)
        return if (tuned.isEmpty()) s else Speech(tuned.toShortArray(), s.rate)
    }
}

/**
 * 克隆声音: a voice made from a short recording.
 * The recording stays on this device (files/clones/<id>); nothing about it syncs. What makes
 * speech of it is the reader's own ElevenLabs for now, to be swapped for a model on the device.
 */
class ClonedVoice(val meta: JSONObject) : BookVoice {
    override val id: String = meta.getString("id")
    override val name: String = meta.getString("name")
    override val qualityName: String? = t("克隆")
    override val isOffline: Boolean = false
    val remote: String? = meta.optString("remote").ifEmpty { null }
    val useElevenLabs: Boolean = meta.optBoolean("alsoElevenLabs", false)
    val isReady: Boolean get() = remote != null && useElevenLabs && CloudVoice.Provider.ElevenLabs.apiKey != null
    override fun speaks(tag: String) = true

    override suspend fun render(text: String, language: String): Speech? {
        val r = remote?.takeIf { useElevenLabs } ?: throw CloudVoice.Failure(
            if (LiveVoiceModel.deviceUnsupported && !useElevenLabs) {
                t("这台设备内存不足 6 GB，暂不支持用本机克隆声音朗读")
            } else {
                t("这个克隆的声音还不能念：要先在设置里接上 ElevenLabs")
            }
        )
        return CloudVoice(CloudVoice.Provider.ElevenLabs, r, name, null).render(text, language)
    }
}

object ClonedVoices {
    private lateinit var dir: File

    fun init(context: Context) {
        if (!::dir.isInitialized) dir = File(context.filesDir, "clones").apply { mkdirs() }
    }

    fun all(): List<ClonedVoice> {
        if (!::dir.isInitialized) return emptyList()
        return (dir.listFiles() ?: emptyArray()).mapNotNull { f ->
            runCatching { ClonedVoice(JSONObject(File(f, "meta.json").readText())) }.getOrNull()
        }.sortedByDescending { it.meta.optLong("created") }
    }

    fun find(id: String): ClonedVoice? = all().firstOrNull { it.id == id }

    val engineAvailable: Boolean get() = CloudVoice.Provider.ElevenLabs.apiKey != null

    fun delete(v: ClonedVoice) = deleteById(v.id)

    fun deleteById(id: String) {
        if (::dir.isInitialized) File(dir, id).deleteRecursively()
        CardVoice.Engine.invalidateCard(id)
    }

    fun alsoElevenLabs(id: String): Boolean = find(id)?.useElevenLabs ?: false

    fun recordLocalCardMeta(card: uniffi.yuyue_core.VoiceCard, neutralText: String, seconds: Double) {
        if (!::dir.isInitialized) return
        val folder = File(dir, card.id).apply { mkdirs() }
        val metaFile = File(folder, "meta.json")
        val meta = runCatching { JSONObject(metaFile.readText()) }.getOrDefault(JSONObject())
        meta.put("id", card.id)
        meta.put("name", card.name)
        if (!meta.has("created")) meta.put("created", System.currentTimeMillis())
        meta.put("seconds", seconds)
        meta.put("text", neutralText)
        if (!meta.has("alsoElevenLabs")) meta.put("alsoElevenLabs", false)
        metaFile.writeText(meta.toString(2))
    }

    fun renameMeta(id: String, newName: String) {
        if (!::dir.isInitialized) return
        val metaFile = File(dir, "$id/meta.json")
        if (!metaFile.isFile) return
        val meta = runCatching { JSONObject(metaFile.readText()) }.getOrNull() ?: return
        meta.put("name", newName)
        metaFile.writeText(meta.toString(2))
    }

    /** Toggles "也用 ElevenLabs 念" on a cloned card. */
    suspend fun setAlsoElevenLabs(card: uniffi.yuyue_core.VoiceCard, clipFile: File, enabled: Boolean) = withContext(Dispatchers.IO) {
        if (!::dir.isInitialized) return@withContext
        val folder = File(dir, card.id).apply { mkdirs() }
        val metaFile = File(folder, "meta.json")
        val meta = runCatching { JSONObject(metaFile.readText()) }.getOrDefault(JSONObject().put("id", card.id).put("name", card.name).put("created", System.currentTimeMillis()))
        if (enabled && meta.optString("remote").isEmpty()) {
            val remoteId = elevenLabs(card.name, clipFile)
            meta.put("remote", remoteId).put("engine", "ElevenLabs")
        }
        meta.put("alsoElevenLabs", enabled)
        metaFile.writeText(meta.toString(2))
    }

    /** Decodes `.ogg`, `.wav`, or platform `.m4a`/`.mp3`/`.aac` into mono float samples `[-1, 1]` and sample rate. */
    suspend fun decodeAudioFile(core: YuyueCore, file: File): Pair<FloatArray, Int>? = withContext(Dispatchers.IO) {
        if (!file.isFile) return@withContext null
        val direct = runCatching { core.cardDecodeClip(file.path, CardVoice.SAMPLE_RATE.toUInt()) }.getOrNull()
        if (direct != null && direct.isNotEmpty()) {
            return@withContext direct.toFloatArray() to CardVoice.SAMPLE_RATE
        }
        runCatching {
            Aligner.Wave(file).use { wave ->
                wave.fillTo(Aligner.RATE * 30)
                if (wave.end <= 0) null else wave.copy(0, wave.end) to Aligner.RATE
            }
        }.getOrNull()
    }

    /** ElevenLabs' 即时克隆: the recording goes to the reader's own account. */
    private fun elevenLabs(name: String, sample: File): String {
        val key = CloudVoice.Provider.ElevenLabs.apiKey ?: throw CloudVoice.Failure(t("还没填 %@ 的 Key", "ElevenLabs"))
        val boundary = "yuyue-" + UUID.randomUUID()
        val c = URL("https://api.elevenlabs.io/v1/voices/add").openConnection() as HttpURLConnection
        c.requestMethod = "POST"
        c.doOutput = true
        c.connectTimeout = 30_000
        c.readTimeout = 60_000
        c.setRequestProperty("xi-api-key", key)
        c.setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        c.outputStream.use { out ->
            fun field(k: String, v: String) = out.write("--$boundary\r\nContent-Disposition: form-data; name=\"$k\"\r\n\r\n$v\r\n".toByteArray())
            field("name", "语阅 · $name")
            field("remove_background_noise", "true")
            val type = when (sample.extension) { "wav" -> "audio/wav"; "m4a", "mp4" -> "audio/mp4"; else -> "audio/mpeg" }
            out.write("--$boundary\r\nContent-Disposition: form-data; name=\"files\"; filename=\"${sample.name}\"\r\nContent-Type: $type\r\n\r\n".toByteArray())
            out.write(sample.readBytes())
            out.write("\r\n--$boundary--\r\n".toByteArray())
        }
        val code = c.responseCode
        val body = (if (code in 200..299) c.inputStream else c.errorStream)?.readBytes()
        if (code !in 200..299) throw CloudVoice.failure(CloudVoice.Provider.ElevenLabs, code, body)
        return JSONObject(String(body ?: ByteArray(0))).optString("voice_id").ifEmpty { throw CloudVoice.Failure(t("ElevenLabs 没有给回声音")) }
    }
}

/** 检查录音: what can be told from the samples alone. It never refuses a recording. */
data class SampleCheck(val seconds: Double, val items: List<Item>) {
    data class Item(val ok: Boolean, val title: String, val detail: String? = null)

    companion object {
        /** `samples` 16-bit mono at `rate`. */
        fun of(samples: ShortArray, rate: Int): SampleCheck {
            val seconds = samples.size.toDouble() / rate
            val hop = maxOf(1, rate / 20)
            val frames = ArrayList<Double>()
            var peak = 0.0
            var i = 0
            while (i + hop <= samples.size) {
                var sum = 0.0
                for (k in i until i + hop) {
                    val s = samples[k] / 32768.0
                    sum += s * s
                    peak = maxOf(peak, abs(s))
                }
                frames.add(sqrt(sum / hop))
                i += hop
            }
            frames.sort()
            fun at(q: Double) = if (frames.isEmpty()) 0.0 else frames[minOf(frames.size - 1, (frames.size * q).toInt())]
            val room = at(0.1)
            val voice = at(0.9)
            val items = ArrayList<Item>()
            items += if (seconds < 8) Item(false, t("只有 %lld 秒", seconds.toInt()), t("多念几句，8 秒以上更像"))
            else Item(true, t("长度 %lld 秒", Math.round(seconds)))
            items += when {
                voice < 0.02 -> Item(false, t("声音有点小"), t("离手机近一点，或者大声一点"))
                peak > 0.99 -> Item(false, t("声音太大，有的地方破了"), t("离远一点再录"))
                else -> Item(true, t("音量合适"))
            }
            val snr = if (voice > 0 && room > 0) 20 * log10(voice / room) else 60.0
            // Without a voice to compare with, nothing can be said about the room.
            if (voice >= 0.02) items += if (snr < 20) Item(false, t("背景有点吵"), t("能用；换个安静的地方再录会更像")) else Item(true, t("背景很安静"))
            return SampleCheck(seconds, items)
        }
    }
}
