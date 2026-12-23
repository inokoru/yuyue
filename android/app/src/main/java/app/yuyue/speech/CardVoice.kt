package app.yuyue.speech

import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CardOrigin
import uniffi.yuyue_core.CardStyle
import uniffi.yuyue_core.VoiceCard
import uniffi.yuyue_core.YuyueCore
import java.io.File

/**
 * 通用参考声音卡 (`CardVoice`):
 * 保存 6–10 秒干净参考音频与原文转写，供 ElevenLabs 云端克隆及零样本云引擎复用。
 */
class CardVoice(
    val card: VoiceCard,
    val bookID: String? = (card.origin as? CardOrigin.Designed)?.book,
) : BookVoice {
    override val id: String = card.id
    override val name: String = card.name
    override val qualityName: String?
        get() = if (card.origin is CardOrigin.Cloned) t("参考音色") else null
    override val isOffline: Boolean = false

    override fun speaks(tag: String): Boolean = speaksLanguage(tag)

    override suspend fun render(text: String, language: String): Speech? =
        render(text, language, null)

    override suspend fun render(text: String, language: String, acting: VoiceActing?): Speech? {
        if (text.none { it.isLetterOrDigit() }) return null
        val cloned = ClonedVoices.find(card.id)
        if (cloned != null && cloned.isReady) {
            return cloned.render(text, language, acting)
        }
        // Universal VoiceCard zero-shot L2 synthesis via Fish Audio when configured.
        if (CloudVoice.Provider.Fish.isSetUp) {
            val core = runCatching { app.yuyue.YuyueApp.instance.library.core }.getOrNull()
            val ref = core?.let { referenceWavAndText(it, bookID, card.id) }
            if (ref != null) {
                return withContext(Dispatchers.IO) {
                    val (audioData, ext) = CloudVoice.fetchFishZeroShot(
                        text = text,
                        referenceWav = ref.first,
                        referenceText = ref.second,
                        acting = CloudVoice.Acting.from(acting),
                    )
                    CloudVoice.decodeAudioBytes(audioData, ext)
                }
            }
        }
        throw IllegalStateException(t("参考声音卡已保存在本机，连接 ElevenLabs 或 Fish Audio 后即可克隆朗读"))
    }

    companion object {
        const val SAMPLE_RATE = 24_000
        const val MAX_BOOK_CACHE_BYTES = 500L * 1024L * 1024L // 500 MB

        /** Materializes a 24 kHz mono WAV + transcript from a saved [VoiceCard] for L2 zero-shot cloning. */
        fun referenceWavAndText(core: YuyueCore, bookId: String?, cardId: String): Pair<ByteArray, String>? {
            val clip = runCatching { core.cardClipResolved(bookId, cardId, CardStyle.NEUTRAL) }.getOrNull() ?: return null
            if (clip.file.isEmpty()) return null
            val samples = runCatching { core.cardDecodeClip(clip.file, SAMPLE_RATE.toUInt()) }.getOrNull()
            if (samples.isNullOrEmpty()) return null
            val pcm = ByteArray(samples.size * 2)
            for (i in samples.indices) {
                val clamped = samples[i].coerceIn(-1f, 1f)
                val v = (clamped * 32767f).toInt().coerceIn(-32768, 32767)
                pcm[i * 2] = (v and 0xFF).toByte()
                pcm[i * 2 + 1] = ((v ushr 8) and 0xFF).toByte()
            }
            return CloudVoice.wav(pcm, SAMPLE_RATE) to clip.text
        }

        /** Offline base & reference voice cards support Mandarin Chinese and English. */
        fun speaksLanguage(tag: String): Boolean {
            val t = tag.replace('_', '-').lowercase().trim()
            if (t == "yue" || t.startsWith("zh-hk") || t.startsWith("zh-mo")) return false
            return t == "zh" || t.startsWith("zh-") || t == "cmn" || t == "en" || t.startsWith("en-")
        }

        /** Strips `{词|jiǎ zhēn}` reading annotations down to plain display text. */
        internal fun plainSpokenText(text: String): String {
            if ('{' !in text) return text
            val sb = StringBuilder(text.length)
            var rest = text
            while (true) {
                val a = rest.indexOf('{')
                if (a < 0) break
                val b = rest.indexOf('}', startIndex = a + 1)
                if (b < 0) break
                sb.append(rest, 0, a)
                val inner = rest.substring(a + 1, b)
                val pipe = inner.indexOf('|')
                if (pipe >= 0) sb.append(inner, 0, pipe) else sb.append(rest, a, b + 1)
                rest = rest.substring(b + 1)
            }
            sb.append(rest)
            return sb.toString()
        }

        /** Evicts oldest files in `folder` when total size exceeds `maxBytes`. */
        internal fun trimFolderToBytes(folder: File, maxBytes: Long = MAX_BOOK_CACHE_BYTES) {
            val files = folder.listFiles()?.filter { it.isFile } ?: return
            var total = files.sumOf { it.length() }
            if (total <= maxBytes) return
            for (f in files.sortedBy { it.lastModified() }) {
                val len = f.length()
                if (f.delete()) {
                    total -= len
                    if (total <= maxBytes * 9 / 10) break
                }
            }
        }
    }

    /** Bounded LRU cache kept for unit tests and card cache helpers. */
    internal class PromptLruCache<K, V>(private val maxEntries: Int = 16) {
        private val map = object : LinkedHashMap<K, V>(maxEntries, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<K, V>?): Boolean = size > maxEntries
        }

        @Synchronized
        fun get(key: K): V? = map[key]

        @Synchronized
        fun put(key: K, value: V) {
            map[key] = value
        }

        @Synchronized
        fun removeIf(predicate: (K) -> Boolean) {
            val it = map.entries.iterator()
            while (it.hasNext()) {
                if (predicate(it.next().key)) it.remove()
            }
        }

        @Synchronized
        fun size(): Int = map.size
    }

    object Engine {
        fun invalidateCard(@Suppress("UNUSED_PARAMETER") cardId: String) {}

        /** Direct playback of the user's recorded reference clip during cloning review. */
        suspend fun renderPreviewWithClip(
            @Suppress("UNUSED_PARAMETER") core: YuyueCore,
            @Suppress("UNUSED_PARAMETER") dataDir: File,
            clipPath: String,
            @Suppress("UNUSED_PARAMETER") clipText: String,
            @Suppress("UNUSED_PARAMETER") clipLang: String,
            @Suppress("UNUSED_PARAMETER") text: String,
            @Suppress("UNUSED_PARAMETER") language: String,
        ): Speech? = withContext(Dispatchers.IO) {
            val f = File(clipPath)
            if (f.isFile) SystemVoice.Engine.wav(f) else null
        }
    }
}
