package app.yuyue.speech

import android.util.Base64
import app.yuyue.YuyueApp
import app.yuyue.design.Prefs
import app.yuyue.library.Keys
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest

/**
 * 外部语音来源：支持国内语音云（小米 MiMo、硅基流动、阿里云百炼、MiniMax）、国际语音云（微软 Azure、
 * OpenAI、ElevenLabs），以及局域网/本机开源语音服务（VoiceStudio、Voicebox、Speaches / mlx-audio / unspeech）。
 */
class CloudVoice(
    val provider: Provider,
    val voiceID: String,
    override val name: String,
    val language: String?,
    gender: String? = null,
    val age: String? = null,
) : BookVoice {
    val gender: String? = gender ?: if (provider == Provider.OpenAI) openAIGender[voiceID] else null

    data class Acting(
        val instruction: String,
        val head: String,
        val tail: String,
        val style: String?,
        val degree: Double,
        val emotion: String? = null,
        val direction: String = "",
        val prevContext: String? = null,
    ) {
        val isFlat
            get() = instruction.isEmpty() && head.isEmpty() && tail.isEmpty() &&
                style == null && emotion.isNullOrEmpty() && direction.isEmpty()
        val key
            get() = "$instruction|$head|$tail|${style ?: ""}|$degree|${emotion ?: ""}|$direction"

        companion object {
            /** Converts structured + natural-language [VoiceActing] into provider cues (zero keyword guessing). */
            fun from(va: VoiceActing?): Acting? {
                if (va == null || va.isFlat) return null
                val dir = va.direction.trim()
                val persona = va.voicePersona.trim()

                val instParts = mutableListOf<String>()
                if (persona.isNotEmpty()) instParts += "声线特征：$persona"
                when (va.utteranceKind) {
                    uniffi.yuyue_core.UtteranceKind.INNER_THOUGHT -> instParts += "内心独白，轻声贴耳"
                    uniffi.yuyue_core.UtteranceKind.SYSTEM_ANNOUNCE -> instParts += "平稳清晰的播报口吻"
                    uniffi.yuyue_core.UtteranceKind.DIALOGUE -> Unit
                }
                if (dir.isNotEmpty()) {
                    instParts += "演播要求：$dir"
                } else if (va.mood != uniffi.yuyue_core.CastMood.NEUTRAL) {
                    instParts += "情绪：${moodLabel(va.mood)}"
                }

                val emotion = when (va.mood) {
                    uniffi.yuyue_core.CastMood.HAPPY -> "happy"
                    uniffi.yuyue_core.CastMood.ANGRY, uniffi.yuyue_core.CastMood.SHOUT -> "angry"
                    uniffi.yuyue_core.CastMood.SAD -> "sad"
                    uniffi.yuyue_core.CastMood.TENSE -> "fearful"
                    uniffi.yuyue_core.CastMood.CALM,
                    uniffi.yuyue_core.CastMood.WARM,
                    uniffi.yuyue_core.CastMood.SOFT,
                    uniffi.yuyue_core.CastMood.WHISPER,
                    uniffi.yuyue_core.CastMood.TENDER,
                    -> "calm"
                    uniffi.yuyue_core.CastMood.MOCKING -> "disgusted"
                    uniffi.yuyue_core.CastMood.NEUTRAL -> null
                }

                val azureStyle = when (va.mood) {
                    uniffi.yuyue_core.CastMood.HAPPY -> "cheerful"
                    uniffi.yuyue_core.CastMood.ANGRY -> "angry"
                    uniffi.yuyue_core.CastMood.SAD -> "sad"
                    uniffi.yuyue_core.CastMood.TENSE -> "fearful"
                    uniffi.yuyue_core.CastMood.SOFT, uniffi.yuyue_core.CastMood.TENDER -> "gentle"
                    uniffi.yuyue_core.CastMood.WHISPER -> "whispering"
                    uniffi.yuyue_core.CastMood.SHOUT -> "shouting"
                    uniffi.yuyue_core.CastMood.CALM -> "calm"
                    uniffi.yuyue_core.CastMood.WARM -> "affectionate"
                    uniffi.yuyue_core.CastMood.MOCKING -> "disgruntled"
                    uniffi.yuyue_core.CastMood.NEUTRAL ->
                        if (va.utteranceKind == uniffi.yuyue_core.UtteranceKind.INNER_THOUGHT) "whispering" else null
                }

                val head = when (va.mood) {
                    uniffi.yuyue_core.CastMood.WHISPER -> "[whispering] "
                    uniffi.yuyue_core.CastMood.SOFT, uniffi.yuyue_core.CastMood.TENDER -> "[softly] "
                    uniffi.yuyue_core.CastMood.HAPPY -> "[cheerfully] "
                    uniffi.yuyue_core.CastMood.SAD -> "[sadly] "
                    uniffi.yuyue_core.CastMood.ANGRY -> "[angrily] "
                    uniffi.yuyue_core.CastMood.SHOUT -> "[shouting] "
                    uniffi.yuyue_core.CastMood.TENSE -> "[nervously] "
                    uniffi.yuyue_core.CastMood.MOCKING -> "[sarcastically] "
                    uniffi.yuyue_core.CastMood.CALM,
                    uniffi.yuyue_core.CastMood.WARM,
                    uniffi.yuyue_core.CastMood.NEUTRAL,
                    -> if (va.utteranceKind == uniffi.yuyue_core.UtteranceKind.INNER_THOUGHT) "[softly] " else ""
                }

                val acting = Acting(
                    instruction = instParts.joinToString("；"),
                    head = head,
                    tail = "",
                    style = azureStyle,
                    degree = if (va.mood == uniffi.yuyue_core.CastMood.SHOUT || va.mood == uniffi.yuyue_core.CastMood.ANGRY) 1.3 else 1.0,
                    emotion = emotion,
                    direction = dir,
                    prevContext = va.prevContext,
                )
                return acting.takeIf { !it.isFlat }
            }

            private fun moodLabel(mood: uniffi.yuyue_core.CastMood): String = when (mood) {
                uniffi.yuyue_core.CastMood.NEUTRAL -> "自然平静"
                uniffi.yuyue_core.CastMood.CALM -> "沉着平静"
                uniffi.yuyue_core.CastMood.WARM -> "温和亲切"
                uniffi.yuyue_core.CastMood.HAPPY -> "愉悦带笑"
                uniffi.yuyue_core.CastMood.ANGRY -> "克制怒意"
                uniffi.yuyue_core.CastMood.SAD -> "低落哀伤"
                uniffi.yuyue_core.CastMood.TENSE -> "紧张急促"
                uniffi.yuyue_core.CastMood.SOFT -> "轻声柔和"
                uniffi.yuyue_core.CastMood.WHISPER -> "压低耳语"
                uniffi.yuyue_core.CastMood.SHOUT -> "高声急呼"
                uniffi.yuyue_core.CastMood.MOCKING -> "讥讽冷笑"
                uniffi.yuyue_core.CastMood.TENDER -> "温柔深情"
            }
        }
    }

    enum class Group {
        Domestic, Global, Local;

        val title: String
            get() = when (this) {
                Domestic -> t("国内服务")
                Global -> t("国际服务")
                Local -> t("本机与局域网")
            }
    }

    enum class Provider(val key: String, val group: Group) {
        Edge("edge", Group.Global),
        Free("free", Group.Domestic),
        Volcengine("volcengine", Group.Domestic),
        Xiaomi("xiaomi", Group.Domestic),
        Moss("moss", Group.Domestic),
        SiliconFlow("siliconflow", Group.Domestic),
        DashScope("dashscope", Group.Domestic),
        MiniMax("minimax", Group.Domestic),
        Fish("fish", Group.Global),
        Gemini("gemini", Group.Global),
        Azure("azure", Group.Global),
        OpenAI("openai", Group.Global),
        ElevenLabs("elevenlabs", Group.Global),
        Deepgram("deepgram", Group.Global),
        VoiceStudio("voicestudio", Group.Local),
        Voicebox("voicebox", Group.Local),
        MlxAudio("mlxaudio", Group.Local),
        Speaches("speaches", Group.Local),
        Local("local", Group.Local);

        val isLocal: Boolean get() = group == Group.Local
        val isFreeOnline: Boolean get() = this == Edge || this == Free
        val isPaidCloud: Boolean get() = !isLocal && !isFreeOnline

        val title: String
            get() = when (this) {
                Edge -> t("微软 Edge")
                Free -> t("百度在线语音")
                Volcengine -> t("火山引擎（豆包）")
                Fish -> "Fish Audio"
                Xiaomi -> t("小米 MiMo")
                Moss -> "MOSS-TTS"
                SiliconFlow -> t("硅基流动")
                DashScope -> t("阿里云百炼")
                MiniMax -> "MiniMax"
                Gemini -> "Google Gemini"
                OpenAI -> "OpenAI"
                Azure -> t("微软 Azure")
                ElevenLabs -> "ElevenLabs"
                Deepgram -> "Deepgram"
                VoiceStudio -> "VoiceStudio"
                Voicebox -> "Voicebox"
                MlxAudio -> "mlx-audio"
                Speaches -> "Speaches"
                Local -> Prefs.string("tts.local.title").ifEmpty { t("自定义语音接口") }
            }

        val aliases: String
            get() = when (this) {
                Edge -> "edge microsoft bing 微软 晓晓 云希 云健 免key 免费 在线 朗读"
                Free -> "baidu 百度 fanyi 翻译 free online 免key 免费 在线 语音"
                Volcengine -> "volcengine 火山 豆包 字节 doubao seedtts"
                Fish -> "fish audio fishspeech openaudio s1 s2 s3 drama 克隆"
                Xiaomi -> "xiaomi mimo 小米 小爱 冰糖 茉莉"
                Moss -> "moss mosi openmoss 2.0 复旦 48khz 导演"
                SiliconFlow -> "siliconflow 硅基 cosyvoice indextts fish"
                DashScope -> "dashscope aliyun qwen 阿里 百炼 通义 千问"
                MiniMax -> "minimax 海螺 稀宇 speech 2.8"
                Gemini -> "google gemini flash tts 谷歌 多角色 导演"
                Azure -> "microsoft azure 微软 晓晓 云希"
                OpenAI -> "openai gpt chatgpt alloy nova"
                ElevenLabs -> "elevenlabs 11labs"
                Deepgram -> "deepgram aura 英文"
                VoiceStudio -> "voicestudio omnivoice 本地 克隆 3900"
                Voicebox -> "voicebox qwen3 kokoro chatterbox 17493"
                MlxAudio -> "mlx-audio mlx apple silicon qwen3 kokoro 8000"
                Speaches -> "speaches docker kokoro piper whisper 8000"
                Local -> "local openai unspeech gptsovits localai kokoro 局域网 8880"
            }

        val badge: String?
            get() = when (this) {
                Edge, Free -> t("免密钥")
                Volcengine -> t("豆包语音")
                Fish -> "S3 Pro"
                Xiaomi -> t("限时免费")
                Moss -> t("高性价比")
                Gemini, Azure, Deepgram -> t("含免费额度")
                VoiceStudio, Voicebox, MlxAudio, Speaches -> t("局域网开源")
                else -> null
            }

        val keyName: String get() = "tts.$key.key"
        val voicesName: String get() = "tts.$key.voices"
        val customVoicesName: String get() = "tts.$key.customVoices"
        val fishCatalogMetaName: String get() = "tts.$key.fishMeta"
        val availableModelsName: String get() = "tts.$key.models"
        val urlName: String get() = "tts.$key.url"
        val modelName: String get() = "tts.$key.model"
        val enabledName: String get() = "tts.$key.enabled"
        val dismissedName: String get() = "tts.$key.dismissed"
        val responseFormatName: String get() = "tts.$key.responseFormat"
        val languageModeName: String get() = "tts.$key.languageMode"
        val languageCustomName: String get() = "tts.$key.languageCustom"
        val instructionsName: String get() = "tts.$key.instructions"
        val extraBodyName: String get() = "tts.$key.extraBody"
        val customHeadersName: String get() = "tts.$key.customHeaders"
        val modelOverrideName: String get() = "tts.$key.modelOverride"

        /** Tier 2 paid cloud providers that support custom voice IDs and advanced request parameters. */
        val supportsCloudCustomAndAdvanced: Boolean
            get() = when (this) {
                OpenAI, MiniMax, DashScope, Volcengine, SiliconFlow, ElevenLabs, Gemini, Moss, Xiaomi -> true
                else -> false
            }

        /** Paid cloud providers whose API supports natural-language speaking instructions. */
        val supportsCloudInstructions: Boolean
            get() = when (this) {
                OpenAI, Moss, DashScope, Gemini, Xiaomi, Volcengine -> true
                else -> false
            }

        /** Preset model options for Tier 2 paid cloud providers (first entry matches the default model). */
        val modelPresets: List<String>
            get() = when (this) {
                OpenAI -> listOf("gpt-4o-mini-tts", "tts-1-hd", "tts-1")
                MiniMax -> listOf("speech-2.8-hd", "speech-2.8-turbo", "speech-02-hd", "speech-02-turbo")
                DashScope -> listOf("qwen3-tts-flash", "cosyvoice-v2", "cosyvoice-v1")
                Volcengine -> listOf("seed-tts-2.0", "seed-tts-1.0")
                SiliconFlow -> listOf("FunAudioLLM/CosyVoice2-0.5B", "fishaudio/fish-speech-1.5")
                ElevenLabs -> listOf("eleven_flash_v2_5", "eleven_v3", "eleven_multilingual_v2")
                Gemini -> listOf("gemini-3.8-flash-tts", "gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts")
                Moss -> listOf("moss-tts-2.0-pro", "moss-tts-2.0-flash")
                Xiaomi -> listOf("mimo-v2.5-tts")
                else -> emptyList()
            }

        /** Effective default model name for display hints in settings. */
        val defaultCloudModel: String
            get() = defaultModel.ifEmpty { modelPresets.firstOrNull().orEmpty() }

        val urlHint: String
            get() = when (this) {
                VoiceStudio -> "http://192.168.1.5:3900/v1"
                Voicebox -> "http://192.168.1.5:17493/v1"
                else -> "http://192.168.1.5:8000/v1"
            }

        val defaultModel: String
            get() = when (this) {
                Fish -> DEFAULT_FISH_MODEL
                Moss -> "moss-tts-2.0-pro"
                Gemini -> "gemini-3.8-flash-tts"
                VoiceStudio -> "omnivoice"
                Voicebox -> "tts-1"
                MlxAudio -> "mlx-community/Kokoro-82M-bf16"
                Speaches -> "speaches-ai/Kokoro-82M-v1.0-ONNX"
                Local -> "kokoro"
                else -> ""
            }

        val savedURL: String get() = Prefs.string(urlName).trim()
        val savedModel: String get() = Prefs.string(modelName).trim().ifEmpty { defaultModel }
        val apiKey: String? get() = Keys.read(keyName)?.ifEmpty { null }

        /** 若用户在「书伴」里已配置同名服务商，可一键复用其 API Key。 */
        val companionSharedKey: String?
            get() {
                val id = when (this) {
                    SiliconFlow -> "siliconflow"
                    DashScope -> "dashscope"
                    MiniMax -> "minimax"
                    Gemini -> "gemini"
                    OpenAI -> "openai"
                    else -> null
                } ?: return null
                return Keys.read("companion.key.$id")?.ifEmpty { null }
            }

        val isSetUp: Boolean
            get() = when {
                isFreeOnline -> !Prefs.bool(dismissedName, false)
                isLocal -> Prefs.bool(enabledName, false) && savedURL.isNotEmpty()
                this == Volcengine -> {
                    val k = apiKey
                    k != null && ('|' in k || Prefs.string(VOLC_APP_ID).isNotEmpty())
                }
                else -> apiKey != null && (this != Azure || Prefs.string(REGION).isNotEmpty())
            }

        val keyHint: String
            get() = when (this) {
                Edge, Free -> t("无需填写密钥")
                Volcengine -> "Access Token…"
                Fish -> t("API 密钥…")
                Xiaomi, Moss, SiliconFlow, DashScope, OpenAI -> "sk-…"
                Gemini -> "AIza…"
                MiniMax -> "eyJ…"
                Azure -> t("资源的密钥 1")
                ElevenLabs -> "sk_…"
                Deepgram -> "Token…"
                VoiceStudio, Voicebox, MlxAudio, Speaches, Local -> t("选填")
            }

        val help: String
            get() = when (this) {
                Edge -> t("免注册免填密钥，直连微软 Edge 自然神经语音（晓晓、云希、Ava 等），已朗读句子自动缓存在本机。")
                Free -> t("0 MB 免下载、免注册免填密钥，直连百度翻译公共语音接口，已朗读句子自动缓存在本机。")
                Volcengine -> t("火山引擎控制台 › 豆包语音 › 语音合成大模型，获取 AppID 与 Access Token，支持 Seed TTS 2.0/3.0 与情绪演播。")
                Fish -> t("fish.audio › API Keys 新建密钥，默认使用最新 S3 Pro 引擎（可切 Drama 3 / S2.1 Pro 等），支持演播提示词与社区声音库。")
                Xiaomi -> t("platform.xiaomimimo.com 控制台新建 API 密钥，当前限时免费，支持自然语言导演语气控制。")
                Moss -> t("studio.mosi.cn 控制台新建 API 密钥，MOSS-TTS-2.0-Pro 支持原生 48 kHz 高保真与导演级演播指令。")
                SiliconFlow -> t("cloud.siliconflow.cn › API 密钥新建。内置 CosyVoice2 音色并支持你在控制台克隆的声音。")
                DashScope -> t("阿里云百炼控制台获取 API 密钥，千问3-TTS 按字计费（约 0.1 元/千字），支持语气指令，新开通含免费体验包。")
                MiniMax -> t("platform.minimaxi.com › 接口密钥新建。默认使用 Speech-2.8-HD，支持高拟真呼吸感与情绪朗读。")
                Gemini -> t("aistudio.google.com 获取 Gemini API 密钥（可一键复用书伴密钥），支持自然语言导演控情与精准中英多音字。")
                OpenAI -> t("platform.openai.com › API keys 中新建密钥。费用按字数计费，由你的账号直接结算。")
                Azure -> t("在 Azure 门户创建「语音」资源，复制密钥和区域（如 eastasia），含免费额度。")
                ElevenLabs -> t("elevenlabs.io › 个人资料 › API Keys。额度按字数算。")
                Deepgram -> t("console.deepgram.com 新建 API 密钥，Aura-2 英文低延迟，注册含免费体验金。")
                VoiceStudio -> t("在电脑上启动 VoiceStudio 并开启局域网访问（端口 3900），当前设备即可直接使用电脑克隆的声音听书。")
                Voicebox -> t("在电脑上启动 Voicebox（端口 17493），当前设备在同 Wi‑Fi 下即可调用。")
                MlxAudio -> t("在局域网 Mac 上运行 mlx_audio.server（默认端口 8000），当前设备在同 Wi‑Fi 下即可调用。")
                Speaches -> t("通过 Docker 部署 Speaches（默认端口 8000），适合电脑或家里 NAS 局域网共享。")
                Local -> t("支持 GPT-SoVITS、Kokoro-FastAPI、LocalAI、unspeech 等兼容 OpenAI /v1/audio/speech 的服务，也支持 Fish Audio /v1/tts 接口。")
            }

        companion object {
            const val REGION = "tts.azure.region"
            const val VOLC_APP_ID = "tts.volcengine.appid"
        }
    }

    override val id = "cloud.${provider.key}.$voiceID"
    override val qualityName: String get() = provider.title
    override val isOffline: Boolean get() = provider.isLocal
    override fun speaks(tag: String) = language?.let { SpokenLanguage.matches(it, tag) } ?: true

    suspend fun render(parts: List<uniffi.yuyue_core.SpokenPart>, language: String, acting: Acting?): Speech? {
        val text = parts.joinToString("") { it.text }
        if (text.none { it.isLetterOrDigit() }) return null
        val readings = if (provider == Provider.Azure) parts.mapNotNull { p -> p.reading?.let { "${p.text}=$it" } }.joinToString(",") else ""
        val acted = acting?.takeIf { !it.isFlat }
        val cacheKey = if (acted == null && readings.isEmpty()) text else text + "\u0002" + (acted?.key ?: "") + "\u0002" + readings
        return renderWithCacheAndDedup(text, cacheKey, language, parts, acted)
    }

    override suspend fun render(text: String, language: String): Speech? =
        render(text, language, null)

    override suspend fun render(text: String, language: String, acting: VoiceActing?): Speech? {
        if (text.none { it.isLetterOrDigit() }) return null
        val acted = Acting.from(acting)
        val cacheKey = if (acted == null) text else text + "\u0002" + acted.key
        return renderWithCacheAndDedup(text, cacheKey, language, null, acted)
    }

    private suspend fun renderWithCacheAndDedup(
        text: String,
        cacheKey: String,
        language: String,
        parts: List<uniffi.yuyue_core.SpokenPart>? = null,
        acting: Acting? = null,
    ): Speech = withContext(Dispatchers.IO) {
        readCached(cacheKey, language)?.let {
            if (provider.isPaidCloud) app.yuyue.companion.CompanionUsage.recordTts(text.length, cached = true)
            return@withContext it
        }
        val modelTag = activeModelCacheTag(language)
        val inflightKey = if (modelTag.isEmpty()) "$id\u0001$cacheKey" else "$id\u0001model=$modelTag\u0001$cacheKey"
        inFlightDeduplicator.awaitOrLaunch(inflightKey) {
            readCached(cacheKey, language)?.let { return@awaitOrLaunch it }
            if (provider.isPaidCloud) app.yuyue.companion.CompanionUsage.checkTtsBudget(text.length)
            val (data, ext) = fetch(text, language, parts, acting)
            if (provider.isPaidCloud) app.yuyue.companion.CompanionUsage.recordTts(text.length, cached = false)
            val file = writeCached(data, cacheKey, ext, language)
            decodeFile(file, ext) ?: throw Failure(t("无法解析音频数据"))
        }
    }

    /** Synthesizes (or loads from persistent `cloud-voices` cache) raw encoded audio bytes + extension
     *  for lossless chapter MP3/WAV stitching without decode-reencode loss. */
    internal suspend fun renderAudioBytes(text: String, language: String): Pair<ByteArray, String> = withContext(Dispatchers.IO) {
        readCachedBytes(text, language)?.let { return@withContext it }
        if (provider.isPaidCloud) app.yuyue.companion.CompanionUsage.checkTtsBudget(text.length)
        val (data, ext) = fetch(text, language, null, null)
        if (provider.isPaidCloud) app.yuyue.companion.CompanionUsage.recordTts(text.length, cached = false)
        writeCached(data, text, ext, language)
        data to ext
    }

    suspend fun prefetch(texts: List<String>, language: String) = coroutineScope {
        val missing = texts.filter { t -> t.any { it.isLetterOrDigit() } && !hasCached(t, language) }
        for (pair in missing.chunked(2)) {
            if (!isActive) return@coroutineScope
            val ok = pair.map {
                async {
                    try {
                        render(it, language)
                        true
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Throwable) {
                        false
                    }
                }
            }.all { it.await() }
            if (!ok) return@coroutineScope
        }
    }

    private fun activeModelCacheTag(language: String = ""): String = when {
        provider == Provider.Fish -> resolveFishTtsModel(provider)
        provider.isLocal && isFishTtsEndpoint(provider.savedURL) -> resolveFishTtsModel(provider)
        provider.isLocal -> localCacheTag(provider, language)
        provider.supportsCloudCustomAndAdvanced -> {
            val params = localAdvancedParams(provider)
            if (params.isDefault) "" else params.cacheSignature(params.modelOverride.trim(), language)
        }
        else -> ""
    }

    private fun hashKey(text: String, language: String = ""): String {
        val modelTag = activeModelCacheTag(language)
        val raw = if (modelTag.isEmpty()) "$id\u0001$text" else "$id\u0001model=$modelTag\u0001$text"
        return MessageDigest.getInstance("SHA-256").digest(raw.toByteArray()).take(16).joinToString("") { "%02x".format(it) }
    }

    private fun cacheFile(text: String, ext: String = "mp3", language: String = ""): File =
        File(persistentCacheDir, "${provider.key}/${hashKey(text, language)}.$ext")

    private fun hasCached(text: String, language: String = ""): Boolean =
        cacheCandidates(persistentCacheDir, provider.key, hashKey(text, language)).any { (file, _) -> file.exists() }

    private fun readCachedBytes(text: String, language: String = ""): Pair<ByteArray, String>? {
        for ((file, ext) in cacheCandidates(persistentCacheDir, provider.key, hashKey(text, language))) {
            if (file.exists() && file.length() > 0) {
                val bytes = runCatching { file.readBytes() }.getOrNull()?.takeIf { it.isNotEmpty() } ?: continue
                runCatching { file.setLastModified(System.currentTimeMillis()) }
                return bytes to sniffExt(bytes, ext)
            }
        }
        return null
    }

    private fun readCached(text: String, language: String = ""): Speech? {
        for ((file, ext) in cacheCandidates(persistentCacheDir, provider.key, hashKey(text, language))) {
            if (file.exists()) {
                val decoded = decodeFile(file, ext)
                if (decoded != null) {
                    runCatching { file.setLastModified(System.currentTimeMillis()) }
                    return decoded
                }
            }
        }
        return null
    }

    private fun writeCached(data: ByteArray, key: String, ext: String, language: String = ""): File {
        val file = cacheFile(key, ext, language)
        writeFileAtomically(file, data)
        trimPersistentCacheIfNeeded()
        return file
    }

    class Failure(message: String) : Exception(message)

    data class CustomLocalVoice(val id: String, val name: String, val lang: String)

    data class LocalTtsAdvancedParams(
        val responseFormat: String = "auto",
        val languageMode: String = "off",
        val languageCustom: String = "",
        val instructions: String = "",
        val extraBody: String = "",
        val customHeaders: String = "",
        val modelOverride: String = "",
    ) {
        val isDefault: Boolean
            get() = modelOverride.isBlank() &&
                (responseFormat.isBlank() || responseFormat == "auto") &&
                (languageMode.isBlank() || languageMode == "off") &&
                languageCustom.isBlank() &&
                instructions.isBlank() &&
                extraBody.isBlank() &&
                customHeaders.isBlank()

        fun cacheFingerprint(model: String, effectiveLanguage: String): String {
            val langKey = when (languageMode) {
                "auto" -> "auto:$effectiveLanguage"
                "custom" -> "custom:${languageCustom.trim()}"
                else -> "off"
            }
            val raw = listOf(
                model,
                modelOverride.trim(),
                responseFormat,
                langKey,
                instructions.trim(),
                extraBody.trim(),
                customHeaders.trim(),
            ).joinToString("\u001F")
            return MessageDigest.getInstance("SHA-256").digest(raw.toByteArray()).take(8).joinToString("") { "%02x".format(it) }
        }

        fun cacheSignature(model: String = "", effectiveLanguage: String = ""): String =
            cacheFingerprint(model, effectiveLanguage)
    }

    data class BuiltLocalSpeechRequest(
        val bodyMap: Map<String, Any?>,
        val bodyJson: String,
        val headers: List<Pair<String, String>>,
        val expectedExt: String,
    )

    data class BuiltCloudSpeechRequest(
        val model: String,
        val bodyMap: Map<String, Any?>,
        val bodyJson: String,
    )

    enum class ExtraParamValueType {
        AUTO,
        STRING,
        NUMBER,
        BOOLEAN,
    }

    data class ExtraParamRow(
        val key: String = "",
        val value: String = "",
        val valueType: ExtraParamValueType = ExtraParamValueType.AUTO,
    )

    data class HeaderRow(
        val key: String = "",
        val value: String = "",
    )

    data class ParsedCurlImport(
        val modelOverride: String? = null,
        val instructions: String? = null,
        val responseFormat: String? = null,
        val headers: List<HeaderRow> = emptyList(),
        val extraRows: List<ExtraParamRow> = emptyList(),
    )

    data class DraftPreviewResult(
        val speech: Speech,
        val format: String,
        val elapsedMs: Long,
    )

    private suspend fun fetch(
        text: String,
        language: String,
        parts: List<uniffi.yuyue_core.SpokenPart>? = null,
        acting: Acting? = null,
        paramsOverride: LocalTtsAdvancedParams? = null,
    ): Pair<ByteArray, String> {
        val activeParams = paramsOverride ?: localAdvancedParams(provider)
        return when (provider) {
            Provider.Edge -> fetchEdge(voiceID, text, language)
            Provider.Free -> fetchFreeOnline(voiceID, text, language)

            Provider.Volcengine -> {
                val rawKey = provider.apiKey?.trim().orEmpty()
                if (rawKey.isEmpty()) throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val params = activeParams
                val mergedInstruction = mergeInstructions(params.instructions, acting?.instruction)
                val effectiveActing = when {
                    mergedInstruction != null && acting != null -> acting.copy(instruction = mergedInstruction)
                    mergedInstruction != null -> Acting(instruction = mergedInstruction, head = "", tail = "", style = null, degree = 1.0)
                    else -> acting
                }
                val effectiveResource = params.modelOverride.trim().ifEmpty { provider.savedModel }
                val pair = runCatching { volcengineCredentials() }.getOrNull()
                val v3 = tryFetchVolcengineV3(
                    rawKey = rawKey,
                    credentials = pair,
                    voiceID = voiceID,
                    text = text,
                    acting = effectiveActing,
                    resourceOverride = effectiveResource,
                    extraBodyJson = params.extraBody,
                )
                if (v3 != null) return v3

                val (appId, token) = pair ?: throw Failure(t("请先填写火山引擎 AppID"))
                val built = buildVolcengineV1Request(
                    appId = appId,
                    token = token,
                    voiceID = voiceID,
                    text = text,
                    acting = effectiveActing,
                    params = params,
                )
                val resp = postJSON(provider, "https://openspeech.bytedance.com/api/v1/tts", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer;$token")
                val json = JSONObject(String(resp))
                val code = json.optInt("code", 3000)
                if (code != 3000) {
                    val msg = json.optString("message").trim()
                    throw Failure(
                        if (msg.isNotEmpty()) t("%@ 服务返回异常（%lld）：%@", provider.title, code.toLong(), msg)
                        else t("%@ 服务返回异常（%lld），请稍后重试", provider.title, code.toLong()),
                    )
                }
                val b64 = json.optString("data")
                if (b64.isEmpty()) throw Failure(t("无法解析音频数据"))
                val audio = Base64.decode(b64, Base64.DEFAULT)
                audio to sniffExt(audio, "mp3")
            }

            Provider.Fish -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                fetchFishTTS(
                    endpoint = "https://api.fish.audio/v1/tts",
                    key = key,
                    model = resolveFishTtsModel(provider),
                    text = text,
                    acting = acting,
                )
            }

            Provider.Xiaomi -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.Xiaomi,
                    defaultModel = "mimo-v2.5-tts",
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val resp = postJSON(provider, "https://api.xiaomimimo.com/v1/chat/completions", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                val b64 = JSONObject(String(resp))
                    .optJSONArray("choices")?.optJSONObject(0)
                    ?.optJSONObject("message")?.optJSONObject("audio")?.optString("data").orEmpty()
                if (b64.isEmpty()) throw Failure(t("无法解析音频数据"))
                val audio = Base64.decode(b64, Base64.DEFAULT)
                audio to sniffExt(audio, "mp3")
            }

            Provider.Moss -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.Moss,
                    defaultModel = provider.savedModel.ifEmpty { provider.defaultModel },
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val audio = postJSON(provider, "https://studio.mosi.cn/api/v1/audio/speech", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                audio to sniffExt(audio, "mp3")
            }

            Provider.Gemini -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.Gemini,
                    defaultModel = provider.savedModel.ifEmpty { provider.defaultModel },
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val encodedModel = URLEncoder.encode(built.model, "UTF-8")
                val resp = postJSON(
                    provider,
                    "https://generativelanguage.googleapis.com/v1beta/models/$encodedModel:generateContent",
                    built.bodyJson.toByteArray(Charsets.UTF_8),
                    "x-goog-api-key" to key,
                    readTimeoutMs = 40_000,
                )
                decodeGeminiAudioResponse(resp)
            }

            Provider.SiliconFlow -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val (modelName, actualVoice) = splitSiliconFlowVoice(voiceID)
                val built = buildCloudSpeechRequest(
                    provider = Provider.SiliconFlow,
                    defaultModel = modelName,
                    voiceID = actualVoice,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val audio = postJSON(provider, "https://api.siliconflow.cn/v1/audio/speech", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                audio to sniffExt(audio, "mp3")
            }

            Provider.DashScope -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.DashScope,
                    defaultModel = "qwen3-tts-flash",
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val resp = postJSON(provider, "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                val audioObj = JSONObject(String(resp)).optJSONObject("output")?.optJSONObject("audio") ?: throw Failure(t("无法解析音频数据"))
                val b64 = audioObj.optString("data")
                if (b64.isNotEmpty()) {
                    val audio = Base64.decode(b64, Base64.DEFAULT)
                    return audio to sniffExt(audio, "wav")
                }
                val urlStr = audioObj.optString("url").replace("http://", "https://")
                if (urlStr.isEmpty()) throw Failure(t("无法解析音频数据"))
                val audio = getBytes(provider, urlStr)
                audio to sniffExt(audio, "wav")
            }

            Provider.MiniMax -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.MiniMax,
                    defaultModel = "speech-2.8-hd",
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val resp = postJSON(provider, "https://api.minimaxi.com/v1/t2a_v2", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                val json = JSONObject(String(resp))
                val baseResp = json.optJSONObject("base_resp")
                val status = baseResp?.optInt("status_code", 0) ?: 0
                if (status != 0) {
                    val msg = baseResp?.optString("status_msg").orEmpty().trim()
                    if (status == 1004 || status == 2049) throw Failure(t("%@ 密钥无效，请核对后重试", provider.title))
                    if (status == 1008 || status == 1026) throw Failure(t("%@ 额度已用尽，请检查账户余额", provider.title))
                    throw Failure(
                        if (msg.isNotEmpty()) t("%@ 服务返回异常（%lld）：%@", provider.title, status.toLong(), msg)
                        else t("%@ 服务返回异常（%lld），请稍后重试", provider.title, status.toLong()),
                    )
                }
                val audioStr = json.optJSONObject("data")?.optString("audio").orEmpty()
                if (audioStr.isEmpty()) throw Failure(t("无法解析音频数据"))
                val audio = if (audioStr.startsWith("http")) getBytes(provider, audioStr) else decodeHex(audioStr) ?: throw Failure(t("无法解析音频数据"))
                audio to sniffExt(audio, "mp3")
            }

            Provider.OpenAI -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val built = buildCloudSpeechRequest(
                    provider = Provider.OpenAI,
                    defaultModel = "gpt-4o-mini-tts",
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val audio = postJSON(provider, "https://api.openai.com/v1/audio/speech", built.bodyJson.toByteArray(Charsets.UTF_8), "Authorization" to "Bearer $key")
                audio to sniffExt(audio, "mp3")
            }

            Provider.Azure -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val region = Prefs.string(Provider.REGION)
                val c = URL("https://$region.tts.speech.microsoft.com/cognitiveservices/v1").openConnection() as HttpURLConnection
                c.setRequestProperty("Ocp-Apim-Subscription-Key", key)
                c.setRequestProperty("Content-Type", "application/ssml+xml")
                c.setRequestProperty("X-Microsoft-OutputFormat", "audio-24khz-48kbitrate-mono-mp3")
                c.setRequestProperty("User-Agent", "Yuyue")
                val lang = this.language ?: SpokenLanguage.voiceLanguages(language).first()
                fun escape(t: String) = t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
                var inner = (parts ?: listOf(uniffi.yuyue_core.SpokenPart(text, null))).joinToString("") { p ->
                    val r = p.reading
                    if (r == null || !lang.startsWith("zh")) escape(p.text) else "<phoneme alphabet='sapi' ph='${sapi(r)}'>${escape(p.text)}</phoneme>"
                }
                acting?.style?.let { inner = "<mstts:express-as style='$it' styledegree='${"%.1f".format(java.util.Locale.ROOT, acting.degree)}'>$inner</mstts:express-as>" }
                val body = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='$lang'><voice name='$voiceID'>$inner</voice></speak>".toByteArray()
                c.requestMethod = "POST"
                c.doOutput = true
                c.connectTimeout = 15_000
                c.readTimeout = 30_000
                c.outputStream.use { it.write(body) }
                val code = c.responseCode
                if (code !in 200..299) throw failure(provider, code, c.errorStream?.readBytes())
                c.inputStream.use { it.readBytes() } to "mp3"
            }

            Provider.ElevenLabs -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val defaultModel = if (acting != null && (acting.head.isNotEmpty() || acting.tail.isNotEmpty())) "eleven_v3" else "eleven_flash_v2_5"
                val built = buildCloudSpeechRequest(
                    provider = Provider.ElevenLabs,
                    defaultModel = defaultModel,
                    voiceID = voiceID,
                    text = text,
                    acting = acting,
                    params = activeParams,
                )
                val audio = postJSON(provider, "https://api.elevenlabs.io/v1/text-to-speech/$voiceID?output_format=mp3_24000_48", built.bodyJson.toByteArray(Charsets.UTF_8), "xi-api-key" to key)
                audio to "mp3"
            }

            Provider.Deepgram -> {
                val key = provider.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", provider.title))
                val q = java.net.URLEncoder.encode(voiceID, "UTF-8")
                val payload = JSONObject().put("text", text)
                val audio = postJSON(provider, "https://api.deepgram.com/v1/speak?model=$q&encoding=mp3", payload.toString().toByteArray(), "Authorization" to "Token $key")
                audio to "mp3"
            }

            Provider.VoiceStudio, Provider.Voicebox, Provider.MlxAudio, Provider.Speaches, Provider.Local -> {
                val endpoint = speechEndpoint(provider.savedURL) ?: throw Failure(t("尚未填写 %@ 的服务地址", provider.title))
                if (isFishTtsEndpoint(provider.savedURL)) {
                    return fetchFishTTS(
                        endpoint = endpoint,
                        key = provider.apiKey,
                        model = resolveFishTtsModel(provider),
                        text = text,
                        acting = acting,
                    )
                }
                val params = activeParams
                val built = buildLocalSpeechRequest(
                    model = provider.savedModel,
                    voiceID = voiceID,
                    text = text,
                    language = language,
                    actingInstruction = acting?.instruction,
                    apiKey = provider.apiKey,
                    params = params,
                )
                val audio = try {
                    postJSON(provider, endpoint, built.bodyJson.toByteArray(Charsets.UTF_8), *built.headers.toTypedArray(), readTimeoutMs = 90_000)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Failure) {
                    throw e
                } catch (_: Exception) {
                    throw Failure(t("无法连接 %@，请确认服务已启动且位于同一局域网", provider.title))
                }
                audio to sniffExt(audio, built.expectedExt)
            }
        }
    }

    private fun fetchFishTTS(
        endpoint: String,
        key: String?,
        model: String,
        text: String,
        acting: Acting? = null,
    ): Pair<ByteArray, String> {
        val directedText = when {
            !acting?.direction.isNullOrEmpty() -> "[${acting!!.direction}] $text"
            !acting?.head.isNullOrEmpty() -> acting!!.head + text
            else -> text
        }
        val payload = JSONObject()
            .put("text", directedText)
            .put("format", "mp3")
            .put("mp3_bitrate", 128)
            .put("latency", "normal")
        if (voiceID.isNotEmpty() && voiceID != "default") payload.put("reference_id", voiceID)
        val headers = mutableListOf("model" to normalizeFishTtsModel(model))
        if (!key.isNullOrEmpty()) headers += "Authorization" to "Bearer $key"
        val audio = try {
            postJSON(
                provider,
                endpoint,
                payload.toString().toByteArray(),
                *headers.toTypedArray(),
                readTimeoutMs = if (provider.isLocal) 90_000 else 35_000,
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: Failure) {
            throw e
        } catch (_: Exception) {
            if (provider.isLocal) throw Failure(t("无法连接 %@，请确认服务已启动且位于同一局域网", provider.title))
            throw Failure(t("暂时无法连接「%@」，请检查网络后重试", provider.title))
        }
        return audio to sniffExt(audio, "mp3")
    }

    /** Volcengine Seed TTS v3 unidirectional HTTP endpoint (`/api/v3/tts/unidirectional`) with clean v1 fallback. */
    private fun tryFetchVolcengineV3(
        rawKey: String,
        credentials: Pair<String, String>?,
        voiceID: String,
        text: String,
        acting: Acting?,
        resourceOverride: String,
        extraBodyJson: String = "",
    ): Pair<ByteArray, String>? {
        val resourceId = resourceOverride.trim().ifEmpty { "seed-tts-2.0" }
        val built = buildVolcengineV3Request(
            voiceID = voiceID,
            text = text,
            acting = acting,
            resourceOverride = resourceId,
            extraBodyJson = extraBodyJson,
        )

        val conn = (URL("https://openspeech.bytedance.com/api/v3/tts/unidirectional").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15_000
            readTimeout = 35_000
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("X-Api-Resource-Id", resourceId)
            setRequestProperty("X-Api-Request-Id", java.util.UUID.randomUUID().toString())
            if (credentials != null) {
                setRequestProperty("X-Api-App-Id", credentials.first)
                setRequestProperty("X-Api-Access-Key", credentials.second)
            } else {
                setRequestProperty("X-Api-Key", rawKey)
            }
        }
        return try {
            conn.outputStream.use { it.write(built.bodyJson.toByteArray(Charsets.UTF_8)) }
            val httpCode = conn.responseCode
            if (httpCode == 401 || httpCode == 403) {
                if (credentials == null) throw Failure(t("%@ 的密钥无效，请核对后重试", Provider.Volcengine.title))
                return null
            }
            if (httpCode !in 200..299) return null
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            val out = java.io.ByteArrayOutputStream()
            for (rawLine in body.lineSequence()) {
                val line = rawLine.trim()
                if (line.isEmpty()) continue
                val obj = runCatching { JSONObject(line) }.getOrNull() ?: continue
                val code = obj.optInt("code", 0)
                if (code == 20_000_000) break
                if (code != 0) {
                    if (credentials != null) return null
                    val msg = obj.optString("message").trim()
                    throw Failure(
                        if (msg.isNotEmpty()) t("%@ 服务返回异常（%lld）：%@", Provider.Volcengine.title, code.toLong(), msg)
                        else t("%@ 服务返回异常（%lld），请稍后重试", Provider.Volcengine.title, code.toLong()),
                    )
                }
                val b64 = obj.optString("data")
                if (b64.isNotEmpty()) {
                    runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull()?.let { out.write(it) }
                }
            }
            val bytes = out.toByteArray()
            if (bytes.isEmpty()) null else (bytes to sniffExt(bytes, "mp3"))
        } catch (e: Failure) {
            throw e
        } catch (_: Exception) {
            null
        } finally {
            conn.disconnect()
        }
    }

    internal class InFlightDeduplicator<T>(
        private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    ) {
        private class Entry<T>(val deferred: CompletableDeferred<T>) {
            lateinit var job: Job
            var waiters: Int = 1
        }

        private val lock = Any()
        private val active = HashMap<String, Entry<T>>()

        internal fun activeCount(): Int = synchronized(lock) { active.size }

        suspend fun awaitOrLaunch(key: String, block: suspend () -> T): T {
            currentCoroutineContext().ensureActive()
            val entry: Entry<T>
            val isOwner: Boolean
            synchronized(lock) {
                val existing = active[key]
                if (existing != null) {
                    existing.waiters++
                    entry = existing
                    isOwner = false
                } else {
                    val created = Entry(CompletableDeferred<T>())
                    created.job = scope.launch(start = CoroutineStart.LAZY) {
                        try {
                            val result = block()
                            created.deferred.complete(result)
                        } catch (t: Throwable) {
                            created.deferred.completeExceptionally(t)
                        } finally {
                            synchronized(lock) {
                                if (active[key] === created) active.remove(key)
                            }
                        }
                    }
                    active[key] = created
                    entry = created
                    isOwner = true
                }
            }
            try {
                if (isOwner) {
                    entry.job.start()
                }
                return entry.deferred.await()
            } finally {
                var jobToCancel: Job? = null
                synchronized(lock) {
                    entry.waiters--
                    if (entry.waiters <= 0) {
                        if (active[key] === entry) active.remove(key)
                        if (!entry.deferred.isCompleted) {
                            jobToCancel = entry.job
                        }
                    }
                }
                jobToCancel?.cancel()
            }
        }
    }

    companion object {
        private val persistentCacheDir: File get() = File(YuyueApp.instance.filesDir, "cloud-voices")
        internal val cacheExtensions = listOf("mp3", "wav", "flac", "ogg")
        private const val MAX_PERSISTENT_CACHE_BYTES = 300_000_000L
        private val trimCount = java.util.concurrent.atomic.AtomicInteger(0)
        private val inFlightDeduplicator = InFlightDeduplicator<Speech>()

        internal fun cacheCandidates(
            persistentRoot: File,
            providerKey: String,
            hash: String,
        ): List<Pair<File, String>> =
            cacheExtensions.map { ext -> File(persistentRoot, "$providerKey/$hash.$ext") to ext }

        internal fun writeFileAtomically(file: File, data: ByteArray): File {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, ".${file.name}.${java.util.UUID.randomUUID()}.tmp")
            var renamed = false
            try {
                tmp.writeBytes(data)
                renamed = tmp.renameTo(file)
                if (!renamed) {
                    throw java.io.IOException("Failed to atomically rename ${tmp.name} to ${file.name}")
                }
            } finally {
                if (!renamed) tmp.delete()
            }
            return file
        }

        internal fun friendlyNetworkFailure(p: Provider, error: Throwable): Failure? {
            var cur: Throwable? = error
            var depth = 0
            while (cur != null && depth < 6) {
                when {
                    cur is java.net.UnknownHostException -> {
                        return if (p.isLocal) {
                            Failure(t("无法连接 %@，请确认服务已启动且位于同一局域网", p.title))
                        } else {
                            Failure(t("当前没有网络，「%@」需要联网才能朗读", p.title))
                        }
                    }
                    cur is java.net.SocketTimeoutException -> {
                        return Failure(t("连接「%@」超时，请检查网络后重试", p.title))
                    }
                    cur is java.net.ConnectException ||
                        cur is java.net.NoRouteToHostException ||
                        cur is java.net.SocketException -> {
                        return if (p.isLocal) {
                            Failure(t("无法连接 %@，请确认服务已启动且位于同一局域网", p.title))
                        } else {
                            Failure(t("暂时无法连接「%@」，请检查网络后重试", p.title))
                        }
                    }
                }
                cur = cur.cause
                depth++
            }
            return null
        }

        private fun postJSON(p: Provider, url: String, body: ByteArray, vararg headers: Pair<String, String>, readTimeoutMs: Int = 35_000): ByteArray {
            return try {
                val c = URL(url).openConnection() as HttpURLConnection
                c.requestMethod = "POST"
                c.doOutput = true
                c.connectTimeout = 15_000
                c.readTimeout = readTimeoutMs
                c.setRequestProperty("Content-Type", "application/json")
                headers.forEach { (k, v) -> c.setRequestProperty(k, v) }
                c.outputStream.use { it.write(body) }
                val code = c.responseCode
                if (code !in 200..299) throw failure(p, code, c.errorStream?.readBytes())
                c.inputStream.use { it.readBytes() }
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                throw friendlyNetworkFailure(p, e) ?: e
            }
        }

        private fun getBytes(p: Provider, url: String): ByteArray {
            return try {
                val c = URL(url).openConnection() as HttpURLConnection
                c.connectTimeout = 15_000
                c.readTimeout = 35_000
                val code = c.responseCode
                if (code !in 200..299) throw failure(p, code, c.errorStream?.readBytes())
                c.inputStream.use { it.readBytes() }
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                throw friendlyNetworkFailure(p, e) ?: e
            }
        }

        const val DEFAULT_FISH_MODEL = "s3-pro"

        val fishBuiltInModels: List<Pair<String, String>>
            get() = listOf(
                "s3-pro" to t("S3 Pro · 推荐"),
                "s3-pro-free" to t("S3 Pro Free · 免费额度"),
                "drama-3" to t("Drama 3 · 表现力演绎"),
                "s2.1-pro" to "S2.1 Pro",
                "s2.1-pro-free" to "S2.1 Pro Free",
                "s2-pro" to "S2 Pro",
                "s1" to t("S1 · 旧版"),
            )

        fun fishModelDisplayName(id: String): String {
            val norm = normalizeFishTtsModel(id)
            return fishBuiltInModels.firstOrNull { it.first.equals(norm, ignoreCase = true) }?.second ?: norm
        }

        fun normalizeFishTtsModel(raw: String): String {
            var s = raw.trim()
            if (s.isEmpty()) return DEFAULT_FISH_MODEL
            if (s.lowercase().startsWith("fish-audio/")) {
                s = s.substring("fish-audio/".length)
            }
            if (s.lowercase().endsWith(":free")) {
                s = s.dropLast(":free".length) + "-free"
            }
            s = s.trim()
            return s.ifEmpty { DEFAULT_FISH_MODEL }
        }

        fun resolveFishTtsModel(provider: Provider): String {
            val saved = provider.savedModel.trim()
            if (provider.isLocal && saved.equals("kokoro", ignoreCase = true)) {
                return DEFAULT_FISH_MODEL
            }
            return normalizeFishTtsModel(saved)
        }

        fun availableFishModels(provider: Provider = Provider.Fish): List<String> {
            val cached = runCatching {
                val arr = JSONArray(Prefs.string(provider.availableModelsName, "[]"))
                (0 until arr.length()).mapNotNull { arr.optString(it).takeIf { s -> s.isNotBlank() } }
            }.getOrDefault(emptyList())
            val merged = mergedFishModels(cached).toMutableList()
            val current = resolveFishTtsModel(provider)
            if (merged.none { it.equals(current, ignoreCase = true) }) {
                merged.add(0, current)
            }
            return merged
        }

        fun isFishTtsEndpoint(rawUrl: String): Boolean {
            var s = rawUrl.trim()
            if (s.isEmpty()) return false
            val q = s.indexOfFirst { it == '?' || it == '#' }
            if (q >= 0) s = s.substring(0, q)
            s = s.trimEnd('/')
            val lower = s.lowercase()
            if ("/compat/v1" in lower || "/openai/v1" in lower || lower.endsWith("/audio/speech")) {
                return false
            }
            if (lower.endsWith("/v1/tts")) return true
            val host = runCatching { URL(s).host.lowercase() }.getOrNull()
            return host == "api.fish.audio"
        }

        fun fishOrigin(rawUrl: String): String {
            var s = rawUrl.trim()
            val q = s.indexOfFirst { it == '?' || it == '#' }
            if (q >= 0) s = s.substring(0, q)
            s = s.trimEnd('/')
            val lower = s.lowercase()
            if (lower.endsWith("/v1/tts")) {
                s = s.dropLast("/v1/tts".length)
            } else if (lower.endsWith("/v1")) {
                s = s.dropLast("/v1".length)
            }
            return s.trimEnd('/')
        }

        fun parseFishCatalogModels(rawJson: String): List<String> {
            val nonTts = setOf("transcribe", "asr", "whisper", "live3", "stt", "embedding", "rerank")
            val root = runCatching { parseJsonLite(rawJson) }.getOrNull() ?: return emptyList()
            val arr: List<*> = when (root) {
                is List<*> -> root
                is Map<*, *> -> (root["data"] as? List<*>) ?: (root["models"] as? List<*>) ?: return emptyList()
                else -> return emptyList()
            }
            val seen = HashSet<String>()
            val out = mutableListOf<String>()
            for (el in arr) {
                val rawId = when (el) {
                    is String -> el
                    is Map<*, *> -> (el["id"] as? String)?.ifEmpty { null } ?: (el["name"] as? String).orEmpty()
                    else -> ""
                }.trim()
                if (rawId.isEmpty()) continue
                val norm = normalizeFishTtsModel(rawId)
                val low = norm.lowercase()
                val tokens = low.split(Regex("[^a-z0-9]+")).filterTo(HashSet()) { it.isNotEmpty() }
                if (tokens.any { it in nonTts } || ("voice" in tokens && "design" in tokens)) continue
                if (seen.add(low)) out += norm
            }
            return out
        }

        fun mergedFishModels(discovered: List<String>): List<String> {
            val builtInIds = fishBuiltInModels.map { it.first }
            val builtInLower = builtInIds.map { it.lowercase() }.toSet()
            val seen = HashSet<String>()
            val out = mutableListOf<String>()
            for (raw in discovered) {
                val norm = normalizeFishTtsModel(raw)
                val low = norm.lowercase()
                if (low !in builtInLower && seen.add(low)) out += norm
            }
            for (id in builtInIds) {
                if (seen.add(id.lowercase())) out += id
            }
            return out
        }

        data class FishCatalogMeta(
            val pageNumber: Int,
            val hasMore: Boolean,
            val total: Int,
            val sortBy: String,
        )

        data class FishVoicePage(
            val items: List<List<String>>,
            val total: Int,
            val pageNumber: Int,
            val pageSize: Int,
            val hasMore: Boolean,
        )

        data class CustomFishVoice(
            val id: String,
            val name: String,
        )

        data class FishSearchResult(
            val voices: List<CloudVoice>,
            val total: Int,
            val pageNumber: Int,
            val hasMore: Boolean,
        )

        data class FishLoadMoreResult(
            val added: Int,
            val totalLoaded: Int,
            val meta: FishCatalogMeta,
        )

        data class FishSingleVoice(
            val id: String,
            val title: String,
            val rejectedNonTts: Boolean,
        )

        const val FISH_COMMUNITY_PAGE_SIZE = 50

        fun isFishProvider(p: Provider): Boolean =
            p == Provider.Fish || (p.isLocal && isFishTtsEndpoint(p.savedURL))

        fun fishOrigin(p: Provider): String =
            if (p == Provider.Fish) "https://api.fish.audio" else fishOrigin(p.savedURL)

        fun extractFishReferenceID(raw: String): String {
            fun cleanToken(s: String): String = s.trim().trim('"', '\'', '`').trim()
            var s = cleanToken(raw)
            if (s.isEmpty()) return ""

            if ("://" in s) {
                val uri = runCatching { URI(s) }.getOrNull() ?: return ""
                val query = uri.rawQuery.orEmpty()
                if (query.isNotEmpty()) {
                    for (pair in query.split('&')) {
                        val eq = pair.indexOf('=')
                        if (eq > 0 && pair.substring(0, eq).equals("reference_id", ignoreCase = true)) {
                            val v = cleanToken(
                                runCatching { java.net.URLDecoder.decode(pair.substring(eq + 1), "UTF-8") }
                                    .getOrDefault(pair.substring(eq + 1)),
                            )
                            if (v.isNotEmpty() && v.none { it.isWhitespace() } && '/' !in v) return v
                        }
                    }
                }
                val segments = uri.path.orEmpty().split('/').filter { it.isNotEmpty() }
                for (i in segments.indices) {
                    val seg = segments[i].lowercase()
                    if ((seg == "m" || seg == "model" || seg == "models") && i + 1 < segments.size) {
                        val cand = cleanToken(segments[i + 1])
                        if (cand.isNotEmpty() && cand.none { it.isWhitespace() }) return cand
                    }
                }
                val host = uri.host.orEmpty().lowercase()
                if ((host == "fish.audio" || host.endsWith(".fish.audio")) && segments.isNotEmpty()) {
                    val reserved = setOf("m", "model", "models", "discovery", "app", "tts", "v1", "zh-cn", "zh-tw", "en")
                    val cand = cleanToken(segments.last())
                    if (cand.isNotEmpty() && cand.lowercase() !in reserved) return cand
                }
                return ""
            }

            val low = s.lowercase()
            if (low.startsWith("reference_id=")) {
                s = cleanToken(s.substring("reference_id=".length))
            } else if (low.startsWith("reference_id:")) {
                s = cleanToken(s.substring("reference_id:".length))
            }
            if (s.isEmpty() || s.any { it.isWhitespace() } || '/' in s || '?' in s || '#' in s) return ""
            return s
        }

        fun parseFishVoicePage(rawJson: String, owned: Boolean, pageNumber: Int, pageSize: Int): FishVoicePage {
            val effectiveSize = pageSize.coerceAtLeast(1)
            val root = runCatching { parseJsonLite(rawJson) }.getOrNull()
                ?: return FishVoicePage(emptyList(), 0, pageNumber, effectiveSize, false)
            var total = 0
            var explicitHasMore: Boolean? = null
            val items: List<*> = when (root) {
                is Map<*, *> -> {
                    total = when (val tv = root["total"]) {
                        is Number -> tv.toInt()
                        is String -> tv.toIntOrNull() ?: 0
                        else -> 0
                    }.coerceAtLeast(0)
                    explicitHasMore = root["has_more"] as? Boolean
                    (root["items"] as? List<*>) ?: return FishVoicePage(emptyList(), total, pageNumber, effectiveSize, false)
                }
                is List<*> -> root
                else -> return FishVoicePage(emptyList(), 0, pageNumber, effectiveSize, false)
            }
            val out = mutableListOf<List<String>>()
            for (el in items) {
                val item = el as? Map<*, *> ?: continue
                val id = (item["_id"] as? String)?.ifEmpty { null } ?: (item["id"] as? String).orEmpty()
                val rawTitle = (item["title"] as? String).orEmpty().trim()
                if (id.isEmpty() || rawTitle.isEmpty()) continue
                val type = (item["type"] as? String).orEmpty().lowercase()
                if (type.isNotEmpty() && type != "tts") continue
                if ((item["state"] as? String).orEmpty().equals("failed", ignoreCase = true)) continue
                val title = if (owned && !rawTitle.contains(t("我的音色"))) t("%@ · 我的音色", rawTitle) else rawTitle
                out += listOf(id, title, "", "", "")
            }
            val hasMore = when {
                explicitHasMore != null -> explicitHasMore
                total > 0 -> pageNumber * effectiveSize < total
                else -> items.size >= effectiveSize
            }
            return FishVoicePage(out, total, pageNumber, effectiveSize, hasMore)
        }

        fun parseFishVoiceItems(rawJson: String, owned: Boolean): List<List<String>> =
            parseFishVoicePage(rawJson, owned, 1, FISH_COMMUNITY_PAGE_SIZE).items

        fun parseFishSingleVoiceItem(rawJson: String, fallbackId: String): FishSingleVoice? {
            val root = runCatching { parseJsonLite(rawJson) }.getOrNull() as? Map<*, *> ?: return null
            val obj = (root["data"] as? Map<*, *>) ?: (root["item"] as? Map<*, *>) ?: root
            val type = (obj["type"] as? String).orEmpty().lowercase()
            if (type.isNotEmpty() && type != "tts") {
                return FishSingleVoice(fallbackId, "", rejectedNonTts = true)
            }
            if ((obj["state"] as? String).orEmpty().equals("failed", ignoreCase = true)) return null
            val id = ((obj["_id"] as? String)?.ifEmpty { null } ?: (obj["id"] as? String))?.trim().orEmpty()
                .ifEmpty { fallbackId }
            val title = (obj["title"] as? String).orEmpty().trim()
            return FishSingleVoice(id, title, rejectedNonTts = false)
        }

        fun mergeFishVoiceRows(
            custom: List<List<String>>,
            catalog: List<List<String>>,
            includeDefault: Boolean,
        ): List<List<String>> {
            val out = mutableListOf<List<String>>()
            val seen = HashSet<String>()
            if (includeDefault) {
                out += listOf("default", t("Fish Audio · 默认自然旁白"), "", "female", "young")
                seen.add("default")
            }
            for (row in custom) {
                val id = row.getOrNull(0).orEmpty()
                if (row.size >= 2 && id.isNotEmpty() && seen.add(id)) out += row
            }
            for (row in catalog) {
                val id = row.getOrNull(0).orEmpty()
                if (row.size >= 2 && id.isNotEmpty() && seen.add(id)) out += row
            }
            return out
        }

        private fun readStoredRows(prefKey: String): List<List<String>> =
            runCatching { JSONArray(Prefs.string(prefKey, "[]")) }.getOrDefault(JSONArray()).let { a ->
                (0 until a.length()).mapNotNull { idx ->
                    val row = a.optJSONArray(idx) ?: return@mapNotNull null
                    if (row.length() < 2) return@mapNotNull null
                    listOf(
                        row.optString(0),
                        row.optString(1),
                        row.optString(2),
                        row.optString(3),
                        row.optString(4),
                    )
                }
            }

        private fun encodeRows(rows: List<List<String>>): String {
            val arr = JSONArray()
            for (row in rows) {
                val item = JSONArray()
                row.forEach { item.put(it) }
                arr.put(item)
            }
            return arr.toString()
        }

        fun customFishVoices(p: Provider): List<CustomFishVoice> =
            readStoredRows(p.customVoicesName).mapNotNull { row ->
                val id = row.getOrNull(0).orEmpty()
                val name = row.getOrNull(1).orEmpty()
                if (id.isEmpty()) null else CustomFishVoice(id, name.ifEmpty { id })
            }

        fun saveCustomFishVoice(p: Provider, id: String, name: String) {
            val cleanId = id.trim()
            if (cleanId.isEmpty() || cleanId == "default") return
            val trimmedName = name.trim()
            val displayName = trimmedName.ifEmpty { t("自定义音色 · %@", cleanId.take(12)) }
            val existing = readStoredRows(p.customVoicesName).filterNot { it.firstOrNull() == cleanId }
            val updated = listOf(listOf(cleanId, displayName, "", "", "")) + existing
            Prefs.set(p.customVoicesName, encodeRows(updated))
        }

        fun removeCustomFishVoice(p: Provider, id: String) {
            val remaining = readStoredRows(p.customVoicesName).filterNot { it.firstOrNull() == id }
            if (remaining.isEmpty()) Prefs.set(p.customVoicesName, null)
            else Prefs.set(p.customVoicesName, encodeRows(remaining))
        }

        fun customLocalVoices(p: Provider): List<CustomLocalVoice> =
            readStoredRows(p.customVoicesName).mapNotNull { row ->
                val id = row.getOrNull(0)?.trim().orEmpty()
                if (id.isEmpty()) null
                else CustomLocalVoice(
                    id = id,
                    name = row.getOrNull(1)?.trim().orEmpty().ifEmpty { id },
                    lang = row.getOrNull(2)?.trim().orEmpty(),
                )
            }

        fun saveCustomLocalVoice(p: Provider, id: String, name: String, lang: String) {
            val cleanId = id.trim()
            if (cleanId.isEmpty()) return
            val displayName = name.trim().ifEmpty { cleanId }
            val cleanLang = lang.trim()
            val existing = readStoredRows(p.customVoicesName).filterNot { it.firstOrNull()?.equals(cleanId, ignoreCase = true) == true }
            val updated = listOf(listOf(cleanId, displayName, cleanLang, "", "")) + existing
            Prefs.set(p.customVoicesName, encodeRows(updated))
        }

        fun removeCustomLocalVoice(p: Provider, id: String) {
            val remaining = readStoredRows(p.customVoicesName).filterNot { it.firstOrNull()?.equals(id, ignoreCase = true) == true }
            if (remaining.isEmpty()) Prefs.set(p.customVoicesName, null)
            else Prefs.set(p.customVoicesName, encodeRows(remaining))
        }

        fun localAdvancedParams(p: Provider): LocalTtsAdvancedParams =
            if (!Prefs.isReady) LocalTtsAdvancedParams()
            else LocalTtsAdvancedParams(
                responseFormat = Prefs.string(p.responseFormatName, "auto").ifBlank { "auto" },
                languageMode = Prefs.string(p.languageModeName, "off").ifBlank { "off" },
                languageCustom = Prefs.string(p.languageCustomName, ""),
                instructions = Prefs.string(p.instructionsName, ""),
                extraBody = Prefs.string(p.extraBodyName, ""),
                customHeaders = Prefs.string(p.customHeadersName, ""),
                modelOverride = Prefs.string(p.modelOverrideName, ""),
            )

        fun saveLocalAdvancedParams(p: Provider, params: LocalTtsAdvancedParams) {
            Prefs.set(p.responseFormatName, params.responseFormat.ifBlank { "auto" })
            Prefs.set(p.languageModeName, params.languageMode.ifBlank { "off" })
            Prefs.set(p.languageCustomName, params.languageCustom.trim().ifEmpty { null })
            Prefs.set(p.instructionsName, params.instructions.trim().ifEmpty { null })
            Prefs.set(p.extraBodyName, params.extraBody.trim().ifEmpty { null })
            Prefs.set(p.customHeadersName, params.customHeaders.trim().ifEmpty { null })
            Prefs.set(p.modelOverrideName, params.modelOverride.trim().ifEmpty { null })
        }

        fun clearLocalAdvancedParams(p: Provider) {
            Prefs.set(p.responseFormatName, null)
            Prefs.set(p.languageModeName, null)
            Prefs.set(p.languageCustomName, null)
            Prefs.set(p.instructionsName, null)
            Prefs.set(p.extraBodyName, null)
            Prefs.set(p.customHeadersName, null)
            Prefs.set(p.modelOverrideName, null)
        }

        private val STRICT_JSON_NUMBER = Regex("""-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?""")

        private fun parseJsonValueStrict(raw: String): Result<Any?> {
            val src = raw.trim()
            if (src.isEmpty()) return Result.failure(IllegalArgumentException("Empty JSON"))
            return runCatching {
                var i = 0
                fun skipWs() { while (i < src.length && src[i].isWhitespace()) i++ }
                fun parseStr(): String {
                    require(i < src.length && src[i] == '"') { "Expected string" }
                    i++
                    val sb = StringBuilder()
                    while (i < src.length) {
                        val c = src[i++]
                        if (c == '"') return sb.toString()
                        if (c == '\\') {
                            require(i < src.length) { "Unterminated escape" }
                            when (val e = src[i++]) {
                                '"', '\\', '/' -> sb.append(e)
                                'b' -> sb.append('\b')
                                'f' -> sb.append('\u000C')
                                'n' -> sb.append('\n')
                                'r' -> sb.append('\r')
                                't' -> sb.append('\t')
                                'u' -> {
                                    require(i + 4 <= src.length) { "Short unicode escape" }
                                    sb.append(src.substring(i, i + 4).toInt(16).toChar())
                                    i += 4
                                }
                                else -> throw IllegalArgumentException("Invalid escape \\$e")
                            }
                        } else {
                            require(c.code >= 0x20) { "Unescaped control char" }
                            sb.append(c)
                        }
                    }
                    throw IllegalArgumentException("Unterminated string")
                }
                fun parseVal(): Any? {
                    skipWs()
                    require(i < src.length) { "Unexpected EOF" }
                    return when (src[i]) {
                        '"' -> parseStr()
                        '{' -> {
                            i++
                            val map = LinkedHashMap<String, Any?>()
                            skipWs()
                            if (i < src.length && src[i] == '}') { i++; return map }
                            while (true) {
                                skipWs()
                                val k = parseStr()
                                skipWs()
                                require(i < src.length && src[i] == ':') { "Expected ':'" }
                                i++
                                map[k] = parseVal()
                                skipWs()
                                require(i < src.length) { "Unterminated object" }
                                when (src[i]) {
                                    ',' -> i++
                                    '}' -> { i++; return map }
                                    else -> throw IllegalArgumentException("Expected ',' or '}'")
                                }
                            }
                        }
                        '[' -> {
                            i++
                            val list = ArrayList<Any?>()
                            skipWs()
                            if (i < src.length && src[i] == ']') { i++; return list }
                            while (true) {
                                list += parseVal()
                                skipWs()
                                require(i < src.length) { "Unterminated array" }
                                when (src[i]) {
                                    ',' -> i++
                                    ']' -> { i++; return list }
                                    else -> throw IllegalArgumentException("Expected ',' or ']'")
                                }
                            }
                        }
                        't' -> {
                            require(src.startsWith("true", i)) { "Invalid token" }
                            i += 4; true
                        }
                        'f' -> {
                            require(src.startsWith("false", i)) { "Invalid token" }
                            i += 5; false
                        }
                        'n' -> {
                            require(src.startsWith("null", i)) { "Invalid token" }
                            i += 4; null
                        }
                        else -> {
                            val start = i
                            while (i < src.length && src[i] !in ",]} \t\r\n") i++
                            val tok = src.substring(start, i)
                            require(STRICT_JSON_NUMBER.matches(tok)) { "Invalid number: $tok" }
                            if ('.' in tok || 'e' in tok || 'E' in tok) tok.toDouble() else tok.toLong()
                        }
                    }
                }
                val parsed = parseVal()
                skipWs()
                require(i == src.length) { "Trailing tokens" }
                parsed
            }
        }

        /** Validates an optional JSON object string; returns null when empty, parsed key-value map when valid,
         *  or failure when malformed / non-object (e.g. array, number, string, trailing junk). Pure Kotlin so JVM tests and Android behave identically. */
        fun parseOptionalJsonObject(raw: String): Result<Map<String, Any?>?> {
            val src = raw.trim()
            if (src.isEmpty()) return Result.success(null)
            return parseJsonValueStrict(src).mapCatching { parsed ->
                @Suppress("UNCHECKED_CAST")
                (parsed as? Map<String, Any?>) ?: throw IllegalArgumentException("Expected JSON object")
            }
        }

        private fun encodeJsonValue(v: Any?): String = when (v) {
            null -> "null"
            is Boolean -> if (v) "true" else "false"
            is Number -> v.toString()
            is String -> buildString(v.length + 2) {
                append('"')
                for (c in v) {
                    when (c) {
                        '"' -> append("\\\"")
                        '\\' -> append("\\\\")
                        '\b' -> append("\\b")
                        '\u000C' -> append("\\f")
                        '\n' -> append("\\n")
                        '\r' -> append("\\r")
                        '\t' -> append("\\t")
                        else -> if (c.code < 0x20) append("\\u%04x".format(c.code)) else append(c)
                    }
                }
                append('"')
            }
            is Map<*, *> -> v.entries.joinToString(",", "{", "}") { (k, value) ->
                "${encodeJsonValue(k.toString())}:${encodeJsonValue(value)}"
            }
            is List<*> -> v.joinToString(",", "[", "]") { encodeJsonValue(it) }
            else -> encodeJsonValue(v.toString())
        }

        private fun encodeJsonPretty(v: Any?, indent: Int = 0): String {
            val pad = "  ".repeat(indent)
            val childPad = "  ".repeat(indent + 1)
            return when (v) {
                is Map<*, *> -> {
                    if (v.isEmpty()) "{}"
                    else v.entries.joinToString(",\n", "{\n", "\n$pad}") { (k, value) ->
                        "$childPad${encodeJsonValue(k.toString())}: ${encodeJsonPretty(value, indent + 1)}"
                    }
                }
                is List<*> -> {
                    if (v.isEmpty()) "[]"
                    else v.joinToString(",\n", "[\n", "\n$pad]") { item ->
                        "$childPad${encodeJsonPretty(item, indent + 1)}"
                    }
                }
                else -> encodeJsonValue(v)
            }
        }

        /** Lowercase core request keys managed by Yuyue and ignored when merging extra request parameters. */
        fun protectedExtraKeys(provider: Provider): Set<String> = when (provider) {
            Provider.OpenAI, Provider.Moss, Provider.SiliconFlow -> setOf("input", "voice")
            Provider.DashScope -> setOf("input")
            Provider.MiniMax -> setOf("text", "stream", "output_format")
            Provider.ElevenLabs -> setOf("text")
            Provider.Gemini -> setOf("contents")
            Provider.Xiaomi -> setOf("messages", "audio")
            Provider.Volcengine -> setOf("text", "app", "user")
            Provider.VoiceStudio, Provider.Voicebox, Provider.MlxAudio, Provider.Speaches, Provider.Local -> setOf("input")
            else -> emptySet()
        }

        /** Infers a Chinese type label ("文本" / "数字" / "布尔" / "JSON") and JSON-compatible value from raw input. */
        fun inferExtraParamValue(raw: String, type: ExtraParamValueType = ExtraParamValueType.AUTO): Pair<String, Any> {
            val trimmed = raw.trim()
            fun parseNumber(): Number? {
                if (!STRICT_JSON_NUMBER.matches(trimmed)) return null
                return if ('.' in trimmed || 'e' in trimmed || 'E' in trimmed) {
                    trimmed.toDoubleOrNull()?.takeIf { it.isFinite() }
                } else {
                    trimmed.toLongOrNull() ?: trimmed.toDoubleOrNull()?.takeIf { it.isFinite() }
                }
            }
            fun parseBoolean(): Boolean? = when {
                trimmed.equals("true", ignoreCase = true) -> true
                trimmed.equals("false", ignoreCase = true) -> false
                else -> null
            }
            return when (type) {
                ExtraParamValueType.STRING -> "文本" to raw
                ExtraParamValueType.NUMBER -> parseNumber()?.let { "数字" to it } ?: ("文本" to raw)
                ExtraParamValueType.BOOLEAN -> parseBoolean()?.let { "布尔" to it } ?: ("文本" to raw)
                ExtraParamValueType.AUTO -> {
                    parseBoolean()?.let { return "布尔" to it }
                    parseNumber()?.let { return "数字" to it }
                    if ((trimmed.startsWith("{") && trimmed.endsWith("}")) ||
                        (trimmed.startsWith("[") && trimmed.endsWith("]"))
                    ) {
                        val parsed = parseJsonValueStrict(trimmed).getOrNull()
                        if (parsed is Map<*, *> || parsed is List<*>) return "JSON" to parsed
                    }
                    "文本" to raw
                }
            }
        }

        private fun toExtraParamRow(key: String, value: Any?): ExtraParamRow = when (value) {
            is Boolean -> ExtraParamRow(key, if (value) "true" else "false", ExtraParamValueType.BOOLEAN)
            is Number -> ExtraParamRow(key, value.toString(), ExtraParamValueType.NUMBER)
            is String -> {
                val inferred = inferExtraParamValue(value, ExtraParamValueType.AUTO).first
                val type = if (inferred == "文本") ExtraParamValueType.AUTO else ExtraParamValueType.STRING
                ExtraParamRow(key, value, type)
            }
            is Map<*, *>, is List<*> -> ExtraParamRow(key, encodeJsonValue(value), ExtraParamValueType.AUTO)
            null -> ExtraParamRow(key, "null", ExtraParamValueType.STRING)
            else -> ExtraParamRow(key, value.toString(), ExtraParamValueType.AUTO)
        }

        /** Parses an extra-body JSON object string into editable rows (empty list for blank, null for invalid JSON or non-object). */
        fun parseExtraParamRows(json: String): List<ExtraParamRow>? {
            if (json.isBlank()) return emptyList()
            val obj = parseOptionalJsonObject(json).getOrNull() ?: return null
            return obj.entries.map { (k, v) -> toExtraParamRow(k, v) }
        }

        /** Encodes editable key-value rows back into a pretty-printed JSON object string (or "" if empty). */
        fun encodeExtraParamRows(rows: List<ExtraParamRow>): String {
            val map = LinkedHashMap<String, Any?>()
            for (row in rows) {
                val k = row.key.trim()
                if (k.isEmpty()) continue
                val (_, value) = inferExtraParamValue(row.value, row.valueType)
                map[k] = value
            }
            if (map.isEmpty()) return ""
            return encodeJsonPretty(map)
        }

        /** Parses a custom-headers JSON object string into editable header rows. */
        fun parseHeaderRows(json: String): List<HeaderRow> {
            if (json.isBlank()) return emptyList()
            val obj = parseOptionalJsonObject(json).getOrNull() ?: return emptyList()
            return obj.entries.mapNotNull { (rawK, rawV) ->
                val k = rawK.trim()
                if (k.isEmpty()) null else HeaderRow(k, rawV?.toString()?.trim().orEmpty())
            }
        }

        /** Encodes editable header rows back into a pretty-printed JSON object string (or "" if empty). */
        fun encodeHeaderRows(rows: List<HeaderRow>): String {
            val map = LinkedHashMap<String, String>()
            for (row in rows) {
                val k = row.key.trim()
                val v = row.value.trim()
                if (k.isNotEmpty() && v.isNotEmpty()) map[k] = v
            }
            if (map.isEmpty()) return ""
            return encodeJsonPretty(map)
        }

        private fun tokenizeShellCommand(src: String): List<String> {
            val tokens = ArrayList<String>()
            val cur = StringBuilder()
            var inToken = false
            var i = 0
            while (i < src.length) {
                val c = src[i]
                when {
                    c.isWhitespace() -> {
                        if (inToken) {
                            tokens += cur.toString()
                            cur.setLength(0)
                            inToken = false
                        }
                        i++
                    }
                    c == '$' && i + 1 < src.length && src[i + 1] == '\'' -> {
                        inToken = true
                        i += 2
                        while (i < src.length && src[i] != '\'') {
                            if (src[i] == '\\' && i + 1 < src.length) {
                                i++
                                when (val e = src[i++]) {
                                    'n' -> cur.append('\n')
                                    'r' -> cur.append('\r')
                                    't' -> cur.append('\t')
                                    '\\', '\'', '"' -> cur.append(e)
                                    else -> { cur.append('\\'); cur.append(e) }
                                }
                            } else {
                                cur.append(src[i++])
                            }
                        }
                        if (i < src.length && src[i] == '\'') i++
                    }
                    c == '\'' -> {
                        inToken = true
                        i++
                        while (i < src.length && src[i] != '\'') cur.append(src[i++])
                        if (i < src.length && src[i] == '\'') i++
                    }
                    c == '"' -> {
                        inToken = true
                        i++
                        while (i < src.length && src[i] != '"') {
                            if (src[i] == '\\' && i + 1 < src.length) {
                                val next = src[i + 1]
                                if (next == '"' || next == '\\' || next == '$' || next == '`') {
                                    cur.append(next)
                                    i += 2
                                } else {
                                    cur.append(src[i++])
                                }
                            } else {
                                cur.append(src[i++])
                            }
                        }
                        if (i < src.length && src[i] == '"') i++
                    }
                    c == '\\' && i + 1 < src.length -> {
                        inToken = true
                        cur.append(src[i + 1])
                        i += 2
                    }
                    else -> {
                        inToken = true
                        cur.append(c)
                        i++
                    }
                }
            }
            if (inToken) tokens += cur.toString()
            return tokens
        }

        /** Parses a pasted cURL command or bare JSON object into structured advanced-parameter fields. */
        fun parseCurlOrJson(raw: String, provider: Provider): ParsedCurlImport? {
            val cleaned = raw.replace(Regex("""\\\r?\n"""), " ").trim()
            if (cleaned.isEmpty()) return null

            val parsedHeadersMap = LinkedHashMap<String, HeaderRow>()
            var bodyJsonStr: String? = null

            fun addHeaderPair(rawHeader: String) {
                val colon = rawHeader.indexOf(':')
                if (colon <= 0) return
                val k = rawHeader.substring(0, colon).trim()
                val v = rawHeader.substring(colon + 1).trim()
                if (k.isEmpty() || v.isEmpty()) return
                if (k.equals("Content-Type", ignoreCase = true) || k.equals("Authorization", ignoreCase = true)) return
                parsedHeadersMap[k.lowercase()] = HeaderRow(k, v)
            }

            val isCurl = cleaned.length >= 4 &&
                cleaned.substring(0, 4).equals("curl", ignoreCase = true) &&
                (cleaned.length == 4 || cleaned[4].isWhitespace())

            if (isCurl) {
                val tokens = tokenizeShellCommand(cleaned)
                var idx = 1
                while (idx < tokens.size) {
                    val tok = tokens[idx]
                    when {
                        tok == "-H" || tok == "--header" -> {
                            if (idx + 1 < tokens.size) addHeaderPair(tokens[++idx])
                        }
                        tok.startsWith("--header=") -> addHeaderPair(tok.substring("--header=".length))
                        tok.startsWith("-H") && tok.length > 2 -> addHeaderPair(tok.substring(2))
                        tok == "-d" || tok == "--data" || tok == "--data-raw" || tok == "--data-binary" || tok == "--data-ascii" -> {
                            if (idx + 1 < tokens.size) bodyJsonStr = tokens[++idx]
                        }
                        tok.startsWith("--data=") -> bodyJsonStr = tok.substring("--data=".length)
                        tok.startsWith("--data-raw=") -> bodyJsonStr = tok.substring("--data-raw=".length)
                        tok.startsWith("--data-binary=") -> bodyJsonStr = tok.substring("--data-binary=".length)
                        tok.startsWith("--data-ascii=") -> bodyJsonStr = tok.substring("--data-ascii=".length)
                        tok.startsWith("-d") && tok.length > 2 -> bodyJsonStr = tok.substring(2)
                    }
                    idx++
                }
            } else {
                bodyJsonStr = cleaned
            }

            val bodyObj: Map<String, Any?>? = if (!bodyJsonStr.isNullOrBlank()) {
                val parsed = parseOptionalJsonObject(bodyJsonStr!!)
                if (parsed.isFailure) return null
                parsed.getOrNull()
            } else null

            val headers = if (provider.isLocal) parsedHeadersMap.values.toList() else emptyList()
            if (bodyObj == null && headers.isEmpty()) return null

            val protectedKeys = protectedExtraKeys(provider)
            val validFormats = setOf("mp3", "wav", "opus", "aac")
            var modelOverride: String? = null
            var instructions: String? = null
            var responseFormat: String? = null
            val extraRows = ArrayList<ExtraParamRow>()

            bodyObj?.forEach { (k, v) ->
                val kl = k.lowercase()
                if (kl in protectedKeys) return@forEach
                if ((kl == "model" || (provider == Provider.ElevenLabs && kl == "model_id")) && v is String && v.isNotBlank()) {
                    modelOverride = v.trim()
                    return@forEach
                }
                if (kl == "instructions" && (provider.isLocal || provider.supportsCloudInstructions) && v is String && v.isNotBlank()) {
                    instructions = v.trim()
                    return@forEach
                }
                if (kl == "response_format" && provider.isLocal && v is String) {
                    val fmt = v.trim().lowercase()
                    if (fmt in validFormats) {
                        responseFormat = fmt
                        return@forEach
                    }
                }
                extraRows += toExtraParamRow(k, v)
            }

            if (modelOverride == null && instructions == null && responseFormat == null && headers.isEmpty() && extraRows.isEmpty()) {
                return null
            }
            return ParsedCurlImport(
                modelOverride = modelOverride,
                instructions = instructions,
                responseFormat = responseFormat,
                headers = headers,
                extraRows = extraRows,
            )
        }

        /** Tests unsaved draft advanced parameters live without persisting to Prefs or touching the audio cache. */
        suspend fun testDraftPreview(
            provider: Provider,
            params: LocalTtsAdvancedParams,
        ): DraftPreviewResult = withContext(Dispatchers.IO) {
            val customFirst = customLocalVoices(provider).firstOrNull()?.let { c ->
                CloudVoice(provider, c.id, c.name, c.lang.ifBlank { null })
            }
            val existingFirst = all().firstOrNull { it.provider == provider }
            val localFallback = if (provider.isLocal && provider.savedURL.isNotEmpty()) {
                CloudVoice(provider, "alloy", "Alloy", null)
            } else null
            val voice = customFirst ?: existingFirst ?: localFallback
                ?: throw Failure(t("暂无可用音色，请先连接服务或添加自定义音色"))

            val lang = voice.language?.takeIf { it.isNotBlank() } ?: if (app.yuyue.L10n.chinese) "zh-CN" else "en-US"
            val sampleText = when (Player.canonicalLanguage(lang)) {
                "en" -> "Hello, let me read this book to you."
                "ja" -> "こんにちは、この本を朗読します。"
                "fr" -> "Bonjour, je vais vous lire ce livre."
                "ko" -> "안녕하세요, 이 책을 읽어 드리겠습니다."
                "de" -> "Hallo, ich lese dir dieses Buch vor."
                "es" -> "Hola, te leeré este libro."
                "it" -> "Ciao, ti leggo questo libro."
                "pt" -> "Olá, vou ler este livro para você."
                "ru" -> "Здравствуйте, я прочитаю вам эту книгу."
                else -> "你好，我来给你读这本书。"
            }
            val startNs = System.nanoTime()
            val (bytes, ext) = voice.fetch(sampleText, lang, null, null, paramsOverride = params)
            val elapsedMs = ((System.nanoTime() - startNs) / 1_000_000L).coerceAtLeast(1L)
            val speech = decodeAudioBytes(bytes, ext) ?: throw Failure(t("无法解析音频数据"))
            DraftPreviewResult(speech = speech, format = ext.uppercase(), elapsedMs = elapsedMs)
        }

        internal fun localCacheTag(p: Provider, language: String): String {
            val params = localAdvancedParams(p)
            return "${p.savedModel}|${params.cacheFingerprint(p.savedModel, language)}"
        }

        internal fun localHeaders(apiKey: String?, customHeadersJson: String): List<Pair<String, String>> {
            val headerMap = LinkedHashMap<String, String>()
            if (!apiKey.isNullOrEmpty()) headerMap["Authorization"] = "Bearer $apiKey"
            parseOptionalJsonObject(customHeadersJson).getOrNull()?.let { ch ->
                for ((rawK, rawV) in ch) {
                    val k = rawK.trim()
                    if (k.isEmpty()) continue
                    val v = rawV?.toString()?.trim().orEmpty()
                    if (v.isNotEmpty()) headerMap[k] = v
                }
            }
            return headerMap.entries.map { it.key to it.value }
        }

        internal fun mergeInstructions(defaultInstructions: String, actingInstruction: String?): String? {
            val d = defaultInstructions.trim()
            val a = actingInstruction?.trim().orEmpty()
            return when {
                d.isNotEmpty() && a.isNotEmpty() -> if (d == a) a else "$d; $a"
                a.isNotEmpty() -> a
                d.isNotEmpty() -> d
                else -> null
            }
        }

        private fun mergeExtraBody(target: MutableMap<String, Any?>, extraBodyJson: String, protectedKeys: Set<String>) {
            parseOptionalJsonObject(extraBodyJson).getOrNull()?.let { extra ->
                for ((k, v) in extra) {
                    if (k.lowercase() !in protectedKeys) target[k] = v
                }
            }
        }

        internal fun buildLocalSpeechRequest(
            model: String,
            voiceID: String,
            text: String,
            language: String,
            actingInstruction: String?,
            apiKey: String?,
            params: LocalTtsAdvancedParams,
        ): BuiltLocalSpeechRequest {
            val fmt = when (params.responseFormat.lowercase()) {
                "mp3", "wav", "opus", "aac" -> params.responseFormat.lowercase()
                else -> "wav"
            }
            val body = LinkedHashMap<String, Any?>()
            body["model"] = model
            body["voice"] = voiceID
            body["input"] = text
            body["response_format"] = fmt
            val langVal = when (params.languageMode) {
                "auto" -> language.trim().takeIf { it.isNotEmpty() }
                "custom" -> params.languageCustom.trim().takeIf { it.isNotEmpty() }
                else -> null
            }
            if (langVal != null) body["language"] = langVal
            mergeInstructions(params.instructions, actingInstruction)?.let { body["instructions"] = it }
            mergeExtraBody(body, params.extraBody, protectedExtraKeys(Provider.Local))
            return BuiltLocalSpeechRequest(
                bodyMap = body,
                bodyJson = encodeJsonValue(body),
                headers = localHeaders(apiKey, params.customHeaders),
                expectedExt = fmt,
            )
        }

        internal fun buildCloudSpeechRequest(
            provider: Provider,
            defaultModel: String,
            voiceID: String,
            text: String,
            acting: Acting? = null,
            params: LocalTtsAdvancedParams = LocalTtsAdvancedParams(),
        ): BuiltCloudSpeechRequest {
            val effectiveModel = params.modelOverride.trim().ifEmpty { defaultModel }
            val mergedInstruction = mergeInstructions(params.instructions, acting?.instruction)
            val protectedKeys = protectedExtraKeys(provider)
            val body = LinkedHashMap<String, Any?>()
            when (provider) {
                Provider.OpenAI, Provider.Moss -> {
                    body["model"] = effectiveModel
                    body["voice"] = voiceID
                    body["input"] = text
                    body["response_format"] = "mp3"
                    if (mergedInstruction != null) body["instructions"] = mergedInstruction
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.SiliconFlow -> {
                    body["model"] = effectiveModel
                    body["voice"] = voiceID
                    body["input"] = text
                    body["response_format"] = "mp3"
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.DashScope -> {
                    val inputObj = LinkedHashMap<String, Any?>()
                    inputObj["text"] = text
                    inputObj["voice"] = voiceID
                    if (mergedInstruction != null) inputObj["instructions"] = mergedInstruction
                    body["model"] = effectiveModel
                    body["input"] = inputObj
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.MiniMax -> {
                    val voiceSetting = LinkedHashMap<String, Any?>()
                    voiceSetting["voice_id"] = voiceID
                    voiceSetting["speed"] = 1.0
                    voiceSetting["vol"] = 1.0
                    voiceSetting["pitch"] = 0
                    acting?.emotion?.takeIf { it.isNotEmpty() }?.let { voiceSetting["emotion"] = it }
                    val audioSetting = LinkedHashMap<String, Any?>()
                    audioSetting["sample_rate"] = 24000
                    audioSetting["bitrate"] = 64000
                    audioSetting["format"] = "mp3"
                    audioSetting["channel"] = 1
                    body["model"] = effectiveModel
                    body["text"] = text
                    body["stream"] = false
                    body["voice_setting"] = voiceSetting
                    body["audio_setting"] = audioSetting
                    body["output_format"] = "hex"
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.ElevenLabs -> {
                    val effectiveText = if (acting != null && (acting.head.isNotEmpty() || acting.tail.isNotEmpty())) {
                        acting.head + text + acting.tail
                    } else {
                        text
                    }
                    body["text"] = effectiveText
                    body["model_id"] = effectiveModel
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.Gemini -> {
                    val promptText = mergedInstruction
                        ?.let { "Read aloud verbatim with this performance direction ($it):\n$text" }
                        ?: text
                    val contents = listOf(mapOf("parts" to listOf(mapOf("text" to promptText))))
                    val genConfig = mapOf(
                        "responseModalities" to listOf("AUDIO"),
                        "speechConfig" to mapOf(
                            "voiceConfig" to mapOf(
                                "prebuiltVoiceConfig" to mapOf("voiceName" to voiceID),
                            ),
                        ),
                    )
                    body["contents"] = contents
                    body["generationConfig"] = genConfig
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                Provider.Xiaomi -> {
                    val msgs = ArrayList<Map<String, Any?>>()
                    if (mergedInstruction != null) {
                        val prompt = acting?.prevContext?.takeIf { it.isNotEmpty() }
                            ?.let { "$mergedInstruction（上文：$it）" }
                            ?: mergedInstruction
                        msgs += mapOf("role" to "user", "content" to prompt)
                    }
                    msgs += mapOf("role" to "assistant", "content" to text)
                    body["model"] = effectiveModel
                    body["messages"] = msgs
                    body["audio"] = mapOf("format" to "mp3", "voice" to voiceID)
                    mergeExtraBody(body, params.extraBody, protectedKeys)
                }
                else -> {
                    body["model"] = effectiveModel
                    body["voice"] = voiceID
                    body["input"] = text
                }
            }
            return BuiltCloudSpeechRequest(
                model = effectiveModel,
                bodyMap = body,
                bodyJson = encodeJsonValue(body),
            )
        }

        internal fun buildVolcengineV3Request(
            voiceID: String,
            text: String,
            acting: Acting?,
            resourceOverride: String,
            extraBodyJson: String,
        ): BuiltCloudSpeechRequest {
            val resourceId = resourceOverride.trim().ifEmpty { "seed-tts-2.0" }
            val audioParams = LinkedHashMap<String, Any?>()
            audioParams["format"] = "mp3"
            audioParams["sample_rate"] = 24000
            acting?.emotion?.takeIf { it.isNotEmpty() }?.let { audioParams["emotion"] = it }
            val additions = LinkedHashMap<String, Any?>()
            additions["disable_markdown_filter"] = true
            acting?.prevContext?.takeIf { it.isNotEmpty() }?.let { additions["context_texts"] = listOf(it) }
            acting?.instruction?.takeIf { it.isNotEmpty() }?.let { additions["instruction"] = it }
            val reqParams = LinkedHashMap<String, Any?>()
            reqParams["text"] = text
            reqParams["speaker"] = voiceID
            reqParams["audio_params"] = audioParams
            reqParams["additions"] = encodeJsonValue(additions)
            mergeExtraBody(reqParams, extraBodyJson, protectedExtraKeys(Provider.Volcengine))
            val body = LinkedHashMap<String, Any?>()
            body["user"] = mapOf("uid" to "yuyue-reader")
            body["req_params"] = reqParams
            return BuiltCloudSpeechRequest(
                model = resourceId,
                bodyMap = body,
                bodyJson = encodeJsonValue(body),
            )
        }

        internal fun buildVolcengineV1Request(
            appId: String,
            token: String,
            voiceID: String,
            text: String,
            acting: Acting?,
            params: LocalTtsAdvancedParams,
        ): BuiltCloudSpeechRequest {
            val audioObj = LinkedHashMap<String, Any?>()
            audioObj["voice_type"] = voiceID
            audioObj["encoding"] = "mp3"
            audioObj["speed_ratio"] = 1.0
            acting?.emotion?.takeIf { it.isNotEmpty() }?.let {
                audioObj["emotion"] = it
                audioObj["enable_emotion"] = true
            }
            val reqObj = LinkedHashMap<String, Any?>()
            reqObj["reqid"] = java.util.UUID.randomUUID().toString()
            reqObj["text"] = text
            reqObj["text_type"] = "plain"
            reqObj["operation"] = "query"
            acting?.instruction?.takeIf { it.isNotEmpty() }?.let { inst ->
                val extra = LinkedHashMap<String, Any?>()
                extra["instruction"] = inst
                acting.prevContext?.takeIf { it.isNotEmpty() }?.let { extra["context_texts"] = listOf(it) }
                reqObj["extra_param"] = encodeJsonValue(extra)
            }
            mergeExtraBody(reqObj, params.extraBody, protectedExtraKeys(Provider.Volcengine))
            val body = LinkedHashMap<String, Any?>()
            body["app"] = mapOf("appid" to appId, "token" to token, "cluster" to "volcano_tts")
            body["user"] = mapOf("uid" to "yuyue-reader")
            body["audio"] = audioObj
            body["request"] = reqObj
            return BuiltCloudSpeechRequest(
                model = params.modelOverride.trim().ifEmpty { "volcano_tts" },
                bodyMap = body,
                bodyJson = encodeJsonValue(body),
            )
        }

        fun fishCatalogMeta(p: Provider): FishCatalogMeta {
            val raw = Prefs.string(p.fishCatalogMetaName, "")
            if (raw.isNotEmpty()) {
                val obj = runCatching { JSONObject(raw) }.getOrNull()
                if (obj != null) {
                    val page = obj.optInt("page", 1)
                    val hasMore = obj.optBoolean("hasMore", false)
                    val total = obj.optInt("total", 0).coerceAtLeast(0)
                    val sort = obj.optString("sort", "score").ifEmpty { "score" }
                    return FishCatalogMeta(page, hasMore, total, sort)
                }
            }
            val cachedCount = readStoredRows(p.voicesName).size
            if (isFishProvider(p) && cachedCount >= 25) {
                return FishCatalogMeta(0, hasMore = true, total = 0, sortBy = "score")
            }
            return FishCatalogMeta(1, hasMore = false, total = 0, sortBy = "score")
        }

        private fun saveFishCatalogMeta(p: Provider, meta: FishCatalogMeta) {
            val obj = JSONObject()
                .put("page", meta.pageNumber)
                .put("hasMore", meta.hasMore)
                .put("total", meta.total)
                .put("sort", meta.sortBy)
            Prefs.set(p.fishCatalogMetaName, obj.toString())
        }

        private fun fishModelQueryUrl(
            origin: String,
            pageNumber: Int,
            pageSize: Int,
            sortBy: String,
            selfOnly: Boolean = false,
            title: String? = null,
        ): String {
            val sb = StringBuilder("$origin/model?")
            if (selfOnly) sb.append("self=true&")
            sb.append("page_size=").append(pageSize)
            sb.append("&page_number=").append(pageNumber.coerceAtLeast(1))
            sb.append("&sort_by=").append(URLEncoder.encode(sortBy, "UTF-8"))
            val q = title?.trim().orEmpty()
            if (q.isNotEmpty()) {
                sb.append("&title=").append(URLEncoder.encode(q, "UTF-8"))
            }
            return sb.toString()
        }

        private fun fishModelDetailUrl(origin: String, id: String): String {
            val encoded = URLEncoder.encode(id, "UTF-8").replace("+", "%20")
            return "$origin/model/$encoded"
        }

        private fun fishVoicesForProvider(p: Provider): List<CloudVoice> {
            val customRows = readStoredRows(p.customVoicesName)
            val catalogRows = readStoredRows(p.voicesName)
            return mergeFishVoiceRows(customRows, catalogRows, includeDefault = true).map { row ->
                CloudVoice(
                    p,
                    row[0],
                    row[1],
                    row.getOrNull(2)?.ifEmpty { null },
                    row.getOrNull(3)?.ifEmpty { null },
                    row.getOrNull(4)?.ifEmpty { null },
                )
            }
        }

        suspend fun addCustomFishVoice(
            p: Provider,
            rawInput: String,
            customName: String? = null,
        ): CustomFishVoice = withContext(Dispatchers.IO) {
            val extracted = extractFishReferenceID(rawInput)
            if (extracted.isEmpty()) throw Failure(t("请输入有效的音色 ID 或 Fish Audio 音色链接"))
            val cleanCustomName = customName?.trim().orEmpty()
            val origin = fishOrigin(p)
            val isOfficialFish = p == Provider.Fish ||
                runCatching { URL(origin).host.equals("api.fish.audio", ignoreCase = true) }.getOrDefault(false)

            var resolvedId = extracted
            var resolvedName = cleanCustomName

            try {
                val c = URL(fishModelDetailUrl(origin, extracted)).openConnection() as HttpURLConnection
                val key = p.apiKey
                if (!key.isNullOrEmpty()) c.setRequestProperty("Authorization", "Bearer $key")
                c.connectTimeout = 12_000
                c.readTimeout = 12_000
                val code = c.responseCode
                val bytes = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
                if (code == 401 || code == 403) throw failure(p, code, bytes)
                if (code in 200..299) {
                    val parsed = parseFishSingleVoiceItem(String(bytes), extracted)
                    if (parsed != null) {
                        if (parsed.rejectedNonTts) throw Failure(t("该 ID 不是有效的 %@ 朗读音色", p.title))
                        resolvedId = parsed.id
                        if (resolvedName.isEmpty() && parsed.title.isNotEmpty()) {
                            resolvedName = parsed.title
                        }
                    }
                } else if (code == 404 && isOfficialFish && cleanCustomName.isEmpty()) {
                    throw Failure(t("未在 %@ 音色库找到该音色 ID，请核对后重试；若为私有音色可填写名称后直接添加", p.title))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                if (isOfficialFish && cleanCustomName.isEmpty()) {
                    throw friendlyNetworkFailure(p, e) ?: Failure(t("暂时无法验证该音色，请检查网络后重试"))
                }
            }

            if (resolvedName.isEmpty()) {
                resolvedName = t("自定义音色 · %@", resolvedId.take(12))
            }
            saveCustomFishVoice(p, resolvedId, resolvedName)
            CustomFishVoice(resolvedId, resolvedName)
        }

        suspend fun loadMoreFishVoices(p: Provider): FishLoadMoreResult = withContext(Dispatchers.IO) {
            if (!isFishProvider(p)) {
                return@withContext FishLoadMoreResult(0, 0, FishCatalogMeta(1, false, 0, "score"))
            }
            val key = p.apiKey
            if (p == Provider.Fish && key.isNullOrEmpty()) {
                throw Failure(t("尚未填写 %@ 的密钥", p.title))
            }
            val origin = fishOrigin(p)
            val prev = fishCatalogMeta(p)
            val nextPage = prev.pageNumber + 1
            val url = fishModelQueryUrl(origin, nextPage, FISH_COMMUNITY_PAGE_SIZE, prev.sortBy)
            val bytes = try {
                val c = URL(url).openConnection() as HttpURLConnection
                if (!key.isNullOrEmpty()) c.setRequestProperty("Authorization", "Bearer $key")
                c.connectTimeout = 15_000
                c.readTimeout = 15_000
                val code = c.responseCode
                val raw = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
                if (code !in 200..299) throw failure(p, code, raw)
                raw
            } catch (e: CancellationException) {
                throw e
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                throw friendlyNetworkFailure(p, e) ?: Failure(t("暂时无法连接「%@」，请检查网络后重试", p.title))
            }

            val page = parseFishVoicePage(String(bytes), owned = false, pageNumber = nextPage, pageSize = FISH_COMMUNITY_PAGE_SIZE)
            val existing = readStoredRows(p.voicesName).toMutableList()
            val seen = existing.mapNotNull { it.firstOrNull() }.toHashSet()
            var added = 0
            for (row in page.items) {
                val id = row.firstOrNull().orEmpty()
                if (id.isNotEmpty() && seen.add(id)) {
                    existing += row
                    added++
                }
            }
            Prefs.set(p.voicesName, encodeRows(existing))

            val newMeta = FishCatalogMeta(
                pageNumber = nextPage,
                hasMore = page.hasMore,
                total = if (page.total > 0) page.total else prev.total,
                sortBy = prev.sortBy,
            )
            saveFishCatalogMeta(p, newMeta)
            FishLoadMoreResult(added, fishVoicesForProvider(p).size, newMeta)
        }

        suspend fun searchFishVoices(
            p: Provider,
            query: String,
            pageNumber: Int = 1,
        ): FishSearchResult = withContext(Dispatchers.IO) {
            val trimmed = query.trim()
            if (!isFishProvider(p) || trimmed.isEmpty()) {
                return@withContext FishSearchResult(emptyList(), 0, 1, false)
            }
            val key = p.apiKey
            if (p == Provider.Fish && key.isNullOrEmpty()) {
                throw Failure(t("尚未填写 %@ 的密钥", p.title))
            }
            val origin = fishOrigin(p)
            val targetPage = pageNumber.coerceAtLeast(1)
            val url = fishModelQueryUrl(origin, targetPage, FISH_COMMUNITY_PAGE_SIZE, "score", title = trimmed)
            val bytes = try {
                val c = URL(url).openConnection() as HttpURLConnection
                if (!key.isNullOrEmpty()) c.setRequestProperty("Authorization", "Bearer $key")
                c.connectTimeout = 15_000
                c.readTimeout = 15_000
                val code = c.responseCode
                val raw = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
                if (code !in 200..299) throw failure(p, code, raw)
                raw
            } catch (e: CancellationException) {
                throw e
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                throw friendlyNetworkFailure(p, e) ?: Failure(t("暂时无法连接「%@」，请检查网络后重试", p.title))
            }

            val page = parseFishVoicePage(String(bytes), owned = false, pageNumber = targetPage, pageSize = FISH_COMMUNITY_PAGE_SIZE)
            val voices = page.items.mapNotNull { row ->
                if (row.size < 2) null else CloudVoice(p, row[0], row[1], null)
            }
            FishSearchResult(voices, page.total, targetPage, page.hasMore)
        }

        private fun parseJsonLite(src: String): Any? {
            var i = 0
            fun skipWs() { while (i < src.length && src[i].isWhitespace()) i++ }
            fun parseString(): String {
                i++ // '"'
                val sb = StringBuilder()
                while (i < src.length) {
                    val c = src[i++]
                    if (c == '"') return sb.toString()
                    if (c == '\\' && i < src.length) {
                        when (val e = src[i++]) {
                            '"', '\\', '/' -> sb.append(e)
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> if (i + 4 <= src.length) {
                                sb.append(src.substring(i, i + 4).toInt(16).toChar())
                                i += 4
                            }
                            else -> sb.append(e)
                        }
                    } else sb.append(c)
                }
                error("unterminated string")
            }
            fun parseValue(): Any? {
                skipWs()
                if (i >= src.length) return null
                return when (src[i]) {
                    '"' -> parseString()
                    '{' -> {
                        i++
                        val m = LinkedHashMap<String, Any?>()
                        skipWs()
                        if (i < src.length && src[i] == '}') { i++; return m }
                        while (i < src.length) {
                            skipWs()
                            val k = parseString()
                            skipWs()
                            if (i < src.length && src[i] == ':') i++
                            m[k] = parseValue()
                            skipWs()
                            if (i < src.length && src[i] == ',') { i++; continue }
                            if (i < src.length && src[i] == '}') { i++; break }
                            break
                        }
                        m
                    }
                    '[' -> {
                        i++
                        val list = ArrayList<Any?>()
                        skipWs()
                        if (i < src.length && src[i] == ']') { i++; return list }
                        while (i < src.length) {
                            list += parseValue()
                            skipWs()
                            if (i < src.length && src[i] == ',') { i++; continue }
                            if (i < src.length && src[i] == ']') { i++; break }
                            break
                        }
                        list
                    }
                    't' -> { i += 4; true }
                    'f' -> { i += 5; false }
                    'n' -> { i += 4; null }
                    else -> {
                        val start = i
                        while (i < src.length && src[i] !in ",]} \t\r\n") i++
                        src.substring(start, i)
                    }
                }
            }
            return parseValue()
        }

        fun normalizedBaseV1(rawBase: String): String {
            var s = rawBase.trim().trimEnd('/')
            if (isFishTtsEndpoint(s)) return fishOrigin(s) + "/v1/tts"
            if (s.endsWith("/audio/speech")) s = s.removeSuffix("/audio/speech")
            if (s.isNotEmpty() && !s.endsWith("/v1")) s += "/v1"
            return s
        }

        fun speechEndpoint(rawBase: String): String? {
            var s = rawBase.trim().trimEnd('/')
            if (s.isEmpty()) return null
            if (isFishTtsEndpoint(s)) return fishOrigin(s) + "/v1/tts"
            if (s.endsWith("/audio/speech")) return s
            if (!s.endsWith("/v1") && !s.contains("/v1/")) s += "/v1"
            return "$s/audio/speech"
        }

        private fun splitSiliconFlowVoice(id: String): Pair<String, String> {
            val bar = id.indexOf('|')
            if (bar > 0) return id.substring(0, bar) to id.substring(bar + 1)
            val colon = id.indexOf(':')
            if (colon > 0 && (id.startsWith("FunAudioLLM/") || id.startsWith("fishaudio/") || id.startsWith("IndexTeam/"))) {
                return id.substring(0, colon) to id
            }
            return "FunAudioLLM/CosyVoice2-0.5B" to id
        }

        private fun decodeHex(hex: String): ByteArray? {
            if (hex.length < 4 || hex.length % 2 != 0) return null
            val out = ByteArray(hex.length / 2)
            for (i in out.indices) {
                val hi = Character.digit(hex[i * 2], 16)
                val lo = Character.digit(hex[i * 2 + 1], 16)
                if (hi < 0 || lo < 0) return null
                out[i] = ((hi shl 4) or lo).toByte()
            }
            return out
        }

        fun sniffExt(data: ByteArray, fallback: String): String {
            if (data.size >= 4) {
                if (data[0] == 0x52.toByte() && data[1] == 0x49.toByte() && data[2] == 0x46.toByte() && data[3] == 0x46.toByte()) return "wav"
                if (data[0] == 0x66.toByte() && data[1] == 0x4C.toByte() && data[2] == 0x61.toByte() && data[3] == 0x43.toByte()) return "flac"
                if (data[0] == 0x4F.toByte() && data[1] == 0x67.toByte() && data[2] == 0x67.toByte() && data[3] == 0x53.toByte()) return "ogg"
                if (data[0] == 0x49.toByte() && data[1] == 0x44.toByte() && data[2] == 0x33.toByte()) return "mp3"
                if (data[0] == 0xFF.toByte() && (data[1].toInt() and 0xE0) == 0xE0) return "mp3"
            }
            return fallback
        }

        private fun trimPersistentCacheIfNeeded() {
            if (trimCount.incrementAndGet() % 32 != 0) return
            val root = persistentCacheDir
            if (!root.isDirectory) return
            val files = root.walkTopDown().filter { it.isFile && !it.name.startsWith(".") }.toList()
            var total = files.sumOf { it.length() }
            if (total <= MAX_PERSISTENT_CACHE_BYTES) return
            val target = (MAX_PERSISTENT_CACHE_BYTES * 0.8).toLong()
            for (f in files.sortedBy { it.lastModified() }) {
                if (total <= target) break
                val sz = f.length()
                if (f.delete()) total -= sz
            }
        }

        private fun decodeFile(file: File, ext: String): Speech? {
            val head = runCatching { file.inputStream().use { val b = ByteArray(4); if (it.read(b) == 4) b else null } }.getOrNull()
            val realExt = if (head != null) sniffExt(head, ext) else ext
            return if (realExt == "wav") SystemVoice.Engine.wav(file) else decodeCompressed(file)
        }

        /** Decodes in-memory MP3/WAV cloud response bytes into a playable [Speech]. */
        internal fun decodeAudioBytes(data: ByteArray, ext: String): Speech? {
            val realExt = sniffExt(data, ext)
            val tmp = File.createTempFile("yuyue-zs-", ".$realExt")
            return try {
                tmp.writeBytes(data)
                decodeFile(tmp, realExt)
            } finally {
                tmp.delete()
            }
        }

        /** Zero-shot Fish Audio synthesis powered by a local [VoiceCard] (6–10s WAV + transcript). */
        internal fun fetchFishZeroShot(
            text: String,
            referenceWav: ByteArray,
            referenceText: String,
            acting: Acting?,
        ): Pair<ByteArray, String> {
            val key = Provider.Fish.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", Provider.Fish.title))
            val directedText = when {
                !acting?.direction.isNullOrEmpty() -> "[${acting!!.direction}] $text"
                !acting?.head.isNullOrEmpty() -> acting!!.head + text
                else -> text
            }
            val refObj = JSONObject()
                .put("audio", Base64.encodeToString(referenceWav, Base64.NO_WRAP))
                .put("text", referenceText)
            val payload = JSONObject()
                .put("text", directedText)
                .put("format", "mp3")
                .put("mp3_bitrate", 128)
                .put("latency", "normal")
                .put("references", JSONArray().put(refObj))
            val audio = postJSON(
                Provider.Fish,
                "https://api.fish.audio/v1/tts",
                payload.toString().toByteArray(Charsets.UTF_8),
                "Authorization" to "Bearer $key",
                "model" to resolveFishTtsModel(Provider.Fish),
                readTimeoutMs = 40_000,
            )
            return audio to sniffExt(audio, "mp3")
        }

        private fun decodeCompressed(file: File): Speech? {
            val ex = android.media.MediaExtractor()
            try {
                ex.setDataSource(file.path)
                if (ex.trackCount == 0) return null
                ex.selectTrack(0)
                val format = ex.getTrackFormat(0)
                val mime = format.getString(android.media.MediaFormat.KEY_MIME) ?: return null
                var rate = if (format.containsKey(android.media.MediaFormat.KEY_SAMPLE_RATE)) {
                    format.getInteger(android.media.MediaFormat.KEY_SAMPLE_RATE)
                } else 24_000
                var channels = if (format.containsKey(android.media.MediaFormat.KEY_CHANNEL_COUNT)) {
                    maxOf(1, format.getInteger(android.media.MediaFormat.KEY_CHANNEL_COUNT))
                } else 1
                val codec = android.media.MediaCodec.createDecoderByType(mime)
                codec.configure(format, null, null, 0)
                codec.start()
                var out = ShortArray(maxOf(16_000, rate * 4))
                var n = 0
                val info = android.media.MediaCodec.BufferInfo()
                var inputDone = false
                var idleAfterEos = 0
                try {
                    while (true) {
                        if (!inputDone) {
                            val i = codec.dequeueInputBuffer(10_000L)
                            if (i >= 0) {
                                val inBuf = codec.getInputBuffer(i)
                                val size = if (inBuf != null) ex.readSampleData(inBuf, 0) else -1
                                if (size < 0) {
                                    codec.queueInputBuffer(i, 0, 0, 0, android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                    inputDone = true
                                } else {
                                    codec.queueInputBuffer(i, 0, size, ex.sampleTime, 0)
                                    ex.advance()
                                }
                            }
                        }
                        val o = codec.dequeueOutputBuffer(info, 10_000L)
                        if (o == android.media.MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                            val f = codec.outputFormat
                            if (f.containsKey(android.media.MediaFormat.KEY_SAMPLE_RATE)) rate = f.getInteger(android.media.MediaFormat.KEY_SAMPLE_RATE)
                            if (f.containsKey(android.media.MediaFormat.KEY_CHANNEL_COUNT)) channels = maxOf(1, f.getInteger(android.media.MediaFormat.KEY_CHANNEL_COUNT))
                            idleAfterEos = 0
                        } else if (o >= 0) {
                            idleAfterEos = 0
                            if (info.size > 0) {
                                val raw = codec.getOutputBuffer(o)
                                if (raw != null) {
                                    val start = info.offset.coerceIn(0, raw.capacity())
                                    val end = (info.offset + info.size).coerceIn(start, raw.capacity())
                                    raw.position(start)
                                    raw.limit(end)
                                    val pcm = raw.slice().order(java.nio.ByteOrder.nativeOrder()).asShortBuffer()
                                    val ch = maxOf(1, channels)
                                    val frames = pcm.remaining() / ch
                                    if (frames > 0) {
                                        if (n + frames > out.size) out = out.copyOf(maxOf(out.size * 2, n + frames))
                                        if (ch == 1) {
                                            pcm.get(out, n, frames)
                                            n += frames
                                        } else {
                                            for (f in 0 until frames) {
                                                var sum = 0
                                                for (c in 0 until ch) sum += pcm.get()
                                                out[n++] = (sum / ch).toShort()
                                            }
                                        }
                                    }
                                }
                            }
                            codec.releaseOutputBuffer(o, false)
                            if (info.flags and android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                        } else if (inputDone && ++idleAfterEos >= 100) {
                            break
                        }
                    }
                } finally {
                    runCatching { codec.stop() }
                    runCatching { codec.release() }
                }
                return if (n > 0 && rate > 0) Speech(out.copyOf(n), rate) else null
            } catch (_: Throwable) {
                return null
            } finally {
                runCatching { ex.release() }
            }
        }

        val openAIVoices = listOf("alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer")
        val openAIGender = mapOf(
            "alloy" to "female", "ash" to "male", "ballad" to "male", "coral" to "female", "echo" to "male",
            "fable" to "male", "nova" to "female", "onyx" to "male", "sage" to "female", "shimmer" to "female",
        )

        data class PresetVoice(val id: String, val name: String, val lang: String?, val gender: String?, val age: String?)

        val edgeVoices = listOf(
            PresetVoice("zh-CN-XiaoxiaoNeural", "晓晓 · 温暖自然女声", "zh-CN", "female", "young"),
            PresetVoice("zh-CN-YunxiNeural", "云希 · 阳光清朗男声", "zh-CN", "male", "young"),
            PresetVoice("zh-CN-YunjianNeural", "云健 · 沉稳播讲男声", "zh-CN", "male", "middle_aged"),
            PresetVoice("zh-CN-XiaoyiNeural", "晓伊 · 灵动活泼女声", "zh-CN", "female", "young"),
            PresetVoice("zh-CN-YunyangNeural", "云扬 · 新闻播报男声", "zh-CN", "male", "middle_aged"),
            PresetVoice("zh-CN-YunxiaNeural", "云夏 · 少年清亮男声", "zh-CN", "male", "young"),
            PresetVoice("zh-CN-liaoning-XiaobeiNeural", "晓北 · 东北风趣女声", "zh-CN", "female", "young"),
            PresetVoice("zh-CN-shaanxi-XiaoniNeural", "晓妮 · 陕西温婉女声", "zh-CN", "female", "young"),
            PresetVoice("zh-TW-HsiaoChenNeural", "曉臻 · 台湾温润女声", "zh-TW", "female", "young"),
            PresetVoice("zh-TW-YunJheNeural", "雲哲 · 台湾沉稳男声", "zh-TW", "male", "middle_aged"),
            PresetVoice("zh-HK-HiuMaanNeural", "曉曼 · 粤语自然女声", "zh-HK", "female", "young"),
            PresetVoice("zh-HK-WanLungNeural", "雲龍 · 粤语沉稳男声", "zh-HK", "male", "middle_aged"),
            PresetVoice("en-US-AvaMultilingualNeural", "Ava · Natural Multilingual", "en-US", "female", "young"),
            PresetVoice("en-US-AndrewMultilingualNeural", "Andrew · Warm Multilingual", "en-US", "male", "middle_aged"),
            PresetVoice("en-US-EmmaMultilingualNeural", "Emma · Clear Multilingual", "en-US", "female", "young"),
            PresetVoice("en-US-BrianMultilingualNeural", "Brian · Calm Multilingual", "en-US", "male", "middle_aged"),
            PresetVoice("en-US-AriaNeural", "Aria · Expressive American", "en-US", "female", "young"),
            PresetVoice("en-US-GuyNeural", "Guy · Deep American", "en-US", "male", "middle_aged"),
            PresetVoice("en-GB-SoniaNeural", "Sonia · British Female", "en-GB", "female", "young"),
            PresetVoice("en-GB-RyanNeural", "Ryan · British Male", "en-GB", "male", "middle_aged"),
            PresetVoice("ja-JP-NanamiNeural", "七海 · 自然日本語女声", "ja-JP", "female", "young"),
            PresetVoice("ja-JP-KeitaNeural", "圭太 · 自然日本語男声", "ja-JP", "male", "young"),
            PresetVoice("fr-FR-DeniseNeural", "Denise · Français", "fr-FR", "female", "young"),
            PresetVoice("fr-FR-HenriNeural", "Henri · Français", "fr-FR", "male", "young"),
            PresetVoice("fr-CA-SylvieNeural", "Sylvie · Français (Canada)", "fr-CA", "female", "young"),
            PresetVoice("fr-CA-JeanNeural", "Jean · Français (Canada)", "fr-CA", "male", "middle_aged"),
            PresetVoice("de-DE-KatjaNeural", "Katja · Deutsch", "de-DE", "female", "young"),
            PresetVoice("de-DE-ConradNeural", "Conrad · Deutsch", "de-DE", "male", "middle_aged"),
            PresetVoice("es-ES-ElviraNeural", "Elvira · Español", "es-ES", "female", "young"),
            PresetVoice("es-ES-AlvaroNeural", "Alvaro · Español", "es-ES", "male", "middle_aged"),
            PresetVoice("ko-KR-SunHiNeural", "선희 · 한국어", "ko-KR", "female", "young"),
            PresetVoice("ko-KR-InJoonNeural", "인준 · 한국어", "ko-KR", "male", "young"),
            PresetVoice("it-IT-ElsaNeural", "Elsa · Italiano", "it-IT", "female", "young"),
            PresetVoice("it-IT-DiegoNeural", "Diego · Italiano", "it-IT", "male", "middle_aged"),
            PresetVoice("pt-BR-FranciscaNeural", "Francisca · Português", "pt-BR", "female", "young"),
            PresetVoice("pt-BR-AntonioNeural", "Antonio · Português", "pt-BR", "male", "middle_aged"),
            PresetVoice("ru-RU-SvetlanaNeural", "Светлана · Русский", "ru-RU", "female", "young"),
            PresetVoice("ru-RU-DmitryNeural", "Дмитрий · Русский", "ru-RU", "male", "middle_aged"),
        )

        private const val EDGE_VOICES_LIST_URL =
            "https://speech.platform.bing.com/consumer/speech/synthesize/readaloud/voices/list?trustedclienttoken=6A5AA1D4EAFF4E9FB37E23D68491D6F4"

        val freeOnlineVoices = listOf(
            PresetVoice("zh_baidu", "知声 · 清晰播报", "zh-CN", "female", "middle_aged"),
            PresetVoice("en_us", "Emma · American", "en-US", "female", "young"),
            PresetVoice("en_uk", "Clara · British", "en-GB", "female", "young"),
        )

        val volcengineVoices = listOf(
            PresetVoice("zh_female_cancan_mars_bigtts", "灿灿 · 温暖女声", "zh-CN", "female", "young"),
            PresetVoice("zh_female_shuangkuaisisi_moon_bigtts", "思思 · 爽快自然", "zh-CN", "female", "young"),
            PresetVoice("zh_male_wennuanahu_moon_bigtts", "阿虎 · 温暖男声", "zh-CN", "male", "young"),
            PresetVoice("zh_male_shaonianzixin_moon_bigtts", "梓新 · 少年男声", "zh-CN", "male", "young"),
            PresetVoice("zh_female_wanwanxiaohe_moon_bigtts", "小荷 · 温婉旁白", "zh-CN", "female", "young"),
            PresetVoice("en_female_anna_mars_bigtts", "Anna · English Narrator", "en-US", "female", "young"),
        )

        val fishPresets: List<PresetVoice>
            get() = listOf(
                PresetVoice("default", t("Fish Audio · 默认自然旁白"), null, "", ""),
            )

        fun volcengineCredentials(): Pair<String, String> {
            val raw = Provider.Volcengine.apiKey?.trim().orEmpty()
            if (raw.isEmpty()) throw Failure(t("尚未填写 %@ 的密钥", Provider.Volcengine.title))
            if ('|' in raw) {
                val idx = raw.indexOf('|')
                val a = raw.substring(0, idx).trim()
                val k = raw.substring(idx + 1).trim()
                if (a.isNotEmpty() && k.isNotEmpty()) return a to k
            }
            val appId = Prefs.string(Provider.VOLC_APP_ID).trim()
            if (appId.isEmpty()) throw Failure(t("请先填写火山引擎 AppID"))
            return appId to raw
        }

        internal fun freeOnlineRoute(voiceID: String, @Suppress("UNUSED_PARAMETER") text: String, language: String): String {
            val v = voiceID.trim().lowercase()
            val l = language.trim().lowercase()
            // 每个免费音色严格绑定所选播音员线路，绝不因句中夹杂汉字或外文而单句切换播音员。
            return when {
                v == "zh_baidu" -> "baidu_zh"
                v == "en_uk" -> "baidu_uk"
                v == "en_us" -> "baidu_en"
                l.startsWith("en-gb") -> "baidu_uk"
                l.startsWith("en") -> "baidu_en"
                else -> "baidu_zh"
            }
        }

        internal fun freeOnlineUrl(route: String, encodedChunk: String): String = when (route) {
            "baidu_zh" -> "https://fanyi.baidu.com/gettts?lan=zh&spd=5&source=web&text=$encodedChunk"
            "baidu_uk" -> "https://fanyi.baidu.com/gettts?lan=uk&spd=3&source=web&text=$encodedChunk"
            else -> "https://fanyi.baidu.com/gettts?lan=en&spd=3&source=web&text=$encodedChunk"
        }

        private suspend fun fetchEdge(voiceID: String, text: String, language: String): Pair<ByteArray, String> {
            val customBase = Provider.Edge.savedURL
            if (customBase.isNotEmpty()) {
                val ep = speechEndpoint(customBase)
                if (ep != null) {
                    val payload = JSONObject()
                        .put("model", Provider.Edge.savedModel.ifEmpty { "tts-1" })
                        .put("voice", voiceID)
                        .put("input", text)
                        .put("response_format", "mp3")
                    val audio = postJSON(Provider.Edge, ep, payload.toString().toByteArray(), readTimeoutMs = 30_000)
                    return audio to sniffExt(audio, "mp3")
                }
            }
            val audio = try {
                EdgeTTS.synthesize(text = text, voiceID = voiceID, language = language)
            } catch (e: CancellationException) {
                throw e
            } catch (_: EdgeTTS.EdgeTimeoutException) {
                throw Failure(t("连接微软 Edge 语音超时，请检查网络后重试"))
            } catch (e: EdgeTTS.EdgeHttpException) {
                throw Failure(t("%@ 服务返回异常（%lld），请稍后重试", Provider.Edge.title, e.code.toLong()))
            } catch (e: Exception) {
                friendlyNetworkFailure(Provider.Edge, e)?.let { throw it }
                throw Failure(t("微软 Edge 语音服务暂时不可用，请稍后重试"))
            }
            if (!looksLikeAudio(audio)) throw Failure(t("无法解析音频数据"))
            return audio to sniffExt(audio, "mp3")
        }

        private suspend fun fetchFreeOnline(voiceID: String, text: String, language: String): Pair<ByteArray, String> {
            val customBase = Provider.Free.savedURL
            if (customBase.isNotEmpty()) {
                val ep = speechEndpoint(customBase)
                if (ep != null) {
                    val payload = JSONObject()
                        .put("model", Provider.Free.savedModel.ifEmpty { "kokoro" })
                        .put("voice", voiceID)
                        .put("input", text)
                        .put("response_format", "mp3")
                    val audio = postJSON(Provider.Free, ep, payload.toString().toByteArray(), readTimeoutMs = 30_000)
                    return audio to sniffExt(audio, "mp3")
                }
            }

            val clean = text.trim()
            if (clean.isEmpty()) throw Failure(t("无法解析音频数据"))
            val chunks = splitFreeChunks(clean, 160)
            // 每个免费音色严格绑定单一线路，避免单句超时后静默切到另一家的不同声线。
            val route = freeOnlineRoute(voiceID, clean, language)

            repeat(2) { attempt ->
                currentCoroutineContext().ensureActive()
                if (attempt > 0) delay(250)
                val combined = try {
                    val out = java.io.ByteArrayOutputStream()
                    for (chunk in chunks) {
                        currentCoroutineContext().ensureActive()
                        val enc = java.net.URLEncoder.encode(chunk, "UTF-8").replace("+", "%20")
                        val url = freeOnlineUrl(route, enc)
                        val c = URL(url).openConnection() as HttpURLConnection
                        try {
                            c.requestMethod = "GET"
                            c.connectTimeout = 10_000
                            c.readTimeout = 12_000
                            c.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36")
                            if (c.responseCode !in 200..299) throw IllegalStateException("HTTP ${c.responseCode}")
                            val bytes = c.inputStream.use { it.readBytes() }
                            if (!looksLikeAudio(bytes)) throw IllegalStateException("Non-audio response")
                            out.write(bytes)
                        } finally {
                            c.disconnect()
                        }
                    }
                    out.toByteArray()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Throwable) {
                    null
                }
                if (combined != null && combined.size > 256) {
                    return combined to sniffExt(combined, "mp3")
                }
            }
            throw Failure(t("暂时无法连接百度在线语音，请重试或改用本机离线/系统语音"))
        }

        private fun splitFreeChunks(text: String, maxChars: Int): List<String> {
            if (text.length <= maxChars) return listOf(text)
            val breaks = setOf('。', '！', '？', '；', '，', '.', '!', '?', ';', ',')
            val chunks = mutableListOf<String>()
            val sb = StringBuilder()
            for (ch in text) {
                sb.append(ch)
                if (sb.length >= maxChars || (sb.length >= maxChars * 2 / 3 && ch in breaks)) {
                    val s = sb.toString().trim()
                    if (s.isNotEmpty()) chunks += s
                    sb.clear()
                }
            }
            val rem = sb.toString().trim()
            if (rem.isNotEmpty()) chunks += rem
            return chunks.ifEmpty { listOf(text) }
        }

        internal fun looksLikeAudio(bytes: ByteArray): Boolean {
            if (bytes.size <= 256) return false
            val b0 = bytes[0].toInt() and 0xFF
            val b1 = bytes[1].toInt() and 0xFF
            val b2 = bytes[2].toInt() and 0xFF
            val b3 = bytes[3].toInt() and 0xFF
            if (b0 == 0xFF && (b1 and 0xE0) == 0xE0) return true
            if (b0 == 0x49 && b1 == 0x44 && b2 == 0x33) return true
            if (b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46) return true
            if (b0 == 0x66 && b1 == 0x4C && b2 == 0x61 && b3 == 0x43) return true
            if (b0 == 0x4F && b1 == 0x67 && b2 == 0x67 && b3 == 0x53) return true
            return false
        }

        val xiaomiVoices = listOf(
            PresetVoice("冰糖", "冰糖 · 清甜活泼", "zh-CN", "female", "young"),
            PresetVoice("茉莉", "茉莉 · 温柔细腻", "zh-CN", "female", "young"),
            PresetVoice("苏打", "苏打 · 清爽阳光", "zh-CN", "male", "young"),
            PresetVoice("白桦", "白桦 · 沉稳厚重", "zh-CN", "male", "middle_aged"),
            PresetVoice("Mia", "Mia · 自然女声", "en-US", "female", "young"),
            PresetVoice("Chloe", "Chloe · 知性女声", "en-US", "female", "middle_aged"),
            PresetVoice("Milo", "Milo · 明亮男声", "en-US", "male", "young"),
            PresetVoice("Dean", "Dean · 浑厚男声", "en-US", "male", "middle_aged"),
        )

        val siliconFlowPresets = listOf(
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:anna", "安娜 · 沉稳女声", null, "female", "middle_aged"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:claire", "克莱尔 · 温柔女声", null, "female", "young"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:bella", "贝拉 · 热情女声", null, "female", "young"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:diana", "黛安娜 · 欢快女声", null, "female", "young"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:alex", "亚历克斯 · 沉稳男声", null, "male", "middle_aged"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:charles", "查尔斯 · 磁性男声", null, "male", "middle_aged"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:david", "大卫 · 明亮男声", null, "male", "young"),
            PresetVoice("FunAudioLLM/CosyVoice2-0.5B:benjamin", "本杰明 · 低沉男声", null, "male", "old"),
        )

        val dashScopeVoices = listOf(
            PresetVoice("Cherry", "芊悦 · 阳光女声", null, "female", "young"),
            PresetVoice("Serena", "苏瑶 · 温婉女声", null, "female", "young"),
            PresetVoice("Ethan", "晨煦 · 温暖男声", null, "male", "young"),
            PresetVoice("Chelsie", "千雪 · 灵动女声", null, "female", "young"),
        )

        val miniMaxPresets = listOf(
            PresetVoice("female-tianmei", "温柔甜美 · 女声", null, "female", "young"),
            PresetVoice("female-yujie", "知性御姐 · 女声", null, "female", "middle_aged"),
            PresetVoice("female-shaonv", "元气少女 · 女声", null, "female", "young"),
            PresetVoice("male-qn-qingse", "青涩青年 · 男声", null, "male", "young"),
            PresetVoice("male-qn-jingying", "精英沉稳 · 男声", null, "male", "middle_aged"),
        )

        val mossVoices = listOf(
            PresetVoice("moss-narrator-f", "墨韵 · 温润旁白女声", "zh-CN", "female", "young"),
            PresetVoice("moss-narrator-m", "青松 · 沉稳旁白男声", "zh-CN", "male", "middle_aged"),
            PresetVoice("moss-youth-f", "清荷 · 灵动少女声", "zh-CN", "female", "young"),
            PresetVoice("moss-youth-m", "朗星 · 清朗少年声", "zh-CN", "male", "young"),
            PresetVoice("moss-elder-m", "沧澜 · 厚重长者男声", "zh-CN", "male", "old"),
            PresetVoice("moss-en-f", "Clara · Natural Female", "en-US", "female", "young"),
            PresetVoice("moss-en-m", "Arthur · Warm Male", "en-US", "male", "middle_aged"),
        )

        val geminiVoices = listOf(
            PresetVoice("Kore", "Kore · 沉稳知性女声", null, "female", "middle_aged"),
            PresetVoice("Aoede", "Aoede · 轻快自然女声", null, "female", "young"),
            PresetVoice("Leda", "Leda · 清甜少女声", null, "female", "young"),
            PresetVoice("Zephyr", "Zephyr · 明朗活力女声", null, "female", "young"),
            PresetVoice("Puck", "Puck · 阳光少年男声", null, "male", "young"),
            PresetVoice("Charon", "Charon · 深沉叙事男声", null, "male", "middle_aged"),
            PresetVoice("Fenrir", "Fenrir · 浑厚磁性男声", null, "male", "middle_aged"),
            PresetVoice("Orus", "Orus · 稳重长者男声", null, "male", "old"),
        )

        val deepgramVoices = listOf(
            PresetVoice("aura-2-thalia-en", "Thalia · 温暖女声", "en-US", "female", "young"),
            PresetVoice("aura-2-andromeda-en", "Andromeda · 知性女声", "en-US", "female", "middle_aged"),
            PresetVoice("aura-2-helena-en", "Helena · 柔和女声", "en-US", "female", "young"),
            PresetVoice("aura-2-apollo-en", "Apollo · 沉稳男声", "en-US", "male", "middle_aged"),
            PresetVoice("aura-2-aries-en", "Aries · 明亮男声", "en-US", "male", "young"),
        )

        val defaultLocalVoices: List<PresetVoice>
            get() = listOf(
                PresetVoice("default", t("默认音色"), null, null, null),
                PresetVoice("alloy", "Alloy", null, "female", null),
                PresetVoice("nova", "Nova", null, "female", null),
                PresetVoice("onyx", "Onyx", null, "male", null),
            )

        fun sapi(pinyin: String): String {
            val marks = mapOf(
                'ā' to ('a' to 1), 'á' to ('a' to 2), 'ǎ' to ('a' to 3), 'à' to ('a' to 4), 'ē' to ('e' to 1), 'é' to ('e' to 2), 'ě' to ('e' to 3), 'è' to ('e' to 4),
                'ī' to ('i' to 1), 'í' to ('i' to 2), 'ǐ' to ('i' to 3), 'ì' to ('i' to 4), 'ō' to ('o' to 1), 'ó' to ('o' to 2), 'ǒ' to ('o' to 3), 'ò' to ('o' to 4),
                'ū' to ('u' to 1), 'ú' to ('u' to 2), 'ǔ' to ('u' to 3), 'ù' to ('u' to 4), 'ǖ' to ('v' to 1), 'ǘ' to ('v' to 2), 'ǚ' to ('v' to 3), 'ǜ' to ('v' to 4), 'ü' to ('v' to 0),
            )
            return pinyin.lowercase().split(' ', '\'', '-').filter { it.isNotEmpty() }.joinToString(" ") { syl ->
                var tone = 5
                val plain = syl.map { c -> marks[c]?.let { (base, t) -> if (t > 0) tone = t; base } ?: c }.joinToString("")
                val last = plain.last()
                if (last.isDigit()) "${plain.dropLast(1)} $last" else "$plain $tone"
            }
        }

        fun failure(p: Provider, code: Int, data: ByteArray?): Failure {
            val json = data?.let { runCatching { JSONObject(String(it)) }.getOrNull() }
            val message = json?.optJSONObject("error")?.optString("message")?.ifEmpty { null }
                ?: json?.optJSONObject("detail")?.optString("message")?.ifEmpty { null }
                ?: json?.optString("message")?.ifEmpty { null }
            val errorCode = json?.optJSONObject("error")?.optString("code")?.lowercase()
            val detailStatus = json?.optJSONObject("detail")?.optString("status")?.lowercase()
            return Failure(when (code) {
                401, 403 -> if (detailStatus == "quota_exceeded") t("%@ 额度已用尽，请检查账户余额", p.title) else t("%@ 密钥无效，请核对后重试", p.title)
                402 -> t("%@ 额度已用尽，请检查账户余额", p.title)
                429 -> if (errorCode == "insufficient_quota") t("%@ 额度已用尽，请检查账户余额", p.title) else t("%@ 当前服务繁忙，请稍后重试", p.title)
                else -> if (!message.isNullOrBlank()) t("%@ 服务返回异常（%lld）：%@", p.title, code.toLong(), message) else t("%@ 服务返回异常（%lld），请稍后重试", p.title, code.toLong())
            })
        }

        fun decodeGeminiAudioResponse(resp: ByteArray): Pair<ByteArray, String> {
            val parts = JSONObject(String(resp))
                .optJSONArray("candidates")?.optJSONObject(0)
                ?.optJSONObject("content")?.optJSONArray("parts")
                ?: throw Failure(t("无法解析音频数据"))
            for (i in 0 until parts.length()) {
                val inline = parts.optJSONObject(i)?.optJSONObject("inlineData") ?: continue
                val b64 = inline.optString("data")
                if (b64.isEmpty()) continue
                val raw = Base64.decode(b64, Base64.DEFAULT)
                if (raw.isEmpty()) continue
                val mime = inline.optString("mimeType").lowercase()
                if ("pcm" in mime || "l16" in mime) {
                    val rate = Regex("rate=(\\d+)").find(mime)?.groupValues?.getOrNull(1)?.toIntOrNull()
                        ?.takeIf { it in 8_000..96_000 } ?: 24_000
                    return wav(raw, rate) to "wav"
                }
                return raw to sniffExt(raw, if ("mpeg" in mime) "mp3" else "wav")
            }
            throw Failure(t("无法解析音频数据"))
        }

        fun wav(pcm: ByteArray, rate: Int): ByteArray {
            val b = java.nio.ByteBuffer.allocate(44 + pcm.size).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()).putInt(36 + pcm.size).put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
                .putInt(rate).putInt(rate * 2).putShort(2).putShort(16).put("data".toByteArray()).putInt(pcm.size).put(pcm)
            return b.array()
        }

        private fun savedTuples(p: Provider): List<CloudVoice> =
            runCatching { JSONArray(Prefs.string(p.voicesName, "[]")) }.getOrDefault(JSONArray()).let { a ->
                (0 until a.length()).map { a.getJSONArray(it) }.map {
                    CloudVoice(p, it.getString(0), it.getString(1), it.optString(2).ifEmpty { null }, it.optString(3).ifEmpty { null }, it.optString(4).ifEmpty { null })
                }
            }

        private fun edgeVoicesForProvider(): List<CloudVoice> {
            val out = ArrayList<CloudVoice>()
            val seen = HashSet<String>()
            for (v in edgeVoices) {
                if (seen.add(v.id)) out += CloudVoice(Provider.Edge, v.id, v.name, v.lang, v.gender, v.age)
            }
            for (v in savedTuples(Provider.Edge)) {
                if (seen.add(v.voiceID)) out += v
            }
            return out
        }

        private fun mergeCustomVoices(p: Provider, base: List<CloudVoice>): List<CloudVoice> {
            val custom = customLocalVoices(p)
            if (custom.isEmpty()) return base
            val out = ArrayList<CloudVoice>(custom.size + base.size)
            val seen = HashSet<String>()
            for (c in custom) {
                if (seen.add(c.id.lowercase())) {
                    out += CloudVoice(p, c.id, c.name, c.lang.ifBlank { null })
                }
            }
            for (v in base) {
                if (seen.add(v.voiceID.lowercase())) out += v
            }
            return out
        }

        private fun localVoicesForProvider(p: Provider): List<CloudVoice> {
            val merged = mergeCustomVoices(p, savedTuples(p))
            if (merged.isEmpty()) {
                return defaultLocalVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) }
            }
            return merged
        }

        fun all(): List<CloudVoice> = Provider.entries.filter { it.isSetUp }.flatMap { p ->
            when (p) {
                Provider.Edge -> edgeVoicesForProvider()
                Provider.Free -> freeOnlineVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) }
                Provider.Volcengine -> mergeCustomVoices(p, volcengineVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.Fish -> fishVoicesForProvider(p)
                Provider.OpenAI -> mergeCustomVoices(p, openAIVoices.map { CloudVoice(p, it, it.replaceFirstChar(Char::uppercase), null) })
                Provider.Xiaomi -> mergeCustomVoices(p, xiaomiVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.Moss -> mergeCustomVoices(p, mossVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.Gemini -> mergeCustomVoices(p, geminiVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.DashScope -> mergeCustomVoices(p, dashScopeVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.SiliconFlow -> mergeCustomVoices(p, savedTuples(p) + siliconFlowPresets.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.MiniMax -> mergeCustomVoices(p, savedTuples(p) + miniMaxPresets.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) })
                Provider.Azure -> savedTuples(p)
                Provider.ElevenLabs -> mergeCustomVoices(p, savedTuples(p))
                Provider.Deepgram -> deepgramVoices.map { CloudVoice(p, it.id, it.name, it.lang, it.gender, it.age) }
                Provider.VoiceStudio, Provider.Voicebox, Provider.MlxAudio, Provider.Speaches, Provider.Local -> {
                    if (isFishProvider(p)) {
                        fishVoicesForProvider(p)
                    } else {
                        localVoicesForProvider(p)
                    }
                }
            }
        }

        private data class FishCatalogResult(
            val voices: JSONArray,
            val models: List<String>,
            val meta: FishCatalogMeta,
        )

        private fun fetchFishCatalog(
            p: Provider,
            origin: String,
            key: String?,
            requireAuth: Boolean,
        ): FishCatalogResult {
            fun getRaw(url: String): Pair<Int, ByteArray> {
                val c = URL(url).openConnection() as HttpURLConnection
                if (!key.isNullOrEmpty()) c.setRequestProperty("Authorization", "Bearer $key")
                c.connectTimeout = 15_000
                c.readTimeout = 15_000
                val code = c.responseCode
                val bytes = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
                return code to bytes
            }

            var anyReachable = false
            var lastFailure: Exception? = null
            val seenIds = HashSet<String>()
            val keep = JSONArray()
            keep.put(JSONArray().put("default").put(t("Fish Audio · 默认自然旁白")).put("").put("female").put("young"))
            seenIds.add("default")

            fun appendRows(rows: List<List<String>>) {
                for (row in rows) {
                    val id = row.getOrNull(0).orEmpty()
                    if (id.isNotEmpty() && seenIds.add(id)) {
                        val arr = JSONArray()
                        row.forEach { arr.put(it) }
                        keep.put(arr)
                    }
                }
            }

            for (ownedPage in 1..4) {
                try {
                    val url = fishModelQueryUrl(origin, ownedPage, FISH_COMMUNITY_PAGE_SIZE, "created_at", selfOnly = true)
                    val (code, bytes) = getRaw(url)
                    if (code == 401 || code == 403) throw failure(p, code, bytes)
                    if (code in 200..299) {
                        anyReachable = true
                        val page = parseFishVoicePage(String(bytes), owned = true, pageNumber = ownedPage, pageSize = FISH_COMMUNITY_PAGE_SIZE)
                        appendRows(page.items)
                        if (!page.hasMore || page.items.isEmpty()) break
                    } else {
                        if (ownedPage == 1) lastFailure = failure(p, code, bytes)
                        break
                    }
                } catch (e: Failure) {
                    throw e
                } catch (e: Exception) {
                    if (ownedPage == 1) lastFailure = e
                    break
                }
            }

            var gotCommunity = false
            var communityMeta = FishCatalogMeta(1, hasMore = false, total = 0, sortBy = "score")
            for (sort in listOf("score", "task_count")) {
                if (gotCommunity) break
                try {
                    val url = fishModelQueryUrl(origin, 1, FISH_COMMUNITY_PAGE_SIZE, sort)
                    val (code, bytes) = getRaw(url)
                    if (code == 401 || code == 403) throw failure(p, code, bytes)
                    if (code in 200..299) {
                        anyReachable = true
                        val page = parseFishVoicePage(String(bytes), owned = false, pageNumber = 1, pageSize = FISH_COMMUNITY_PAGE_SIZE)
                        appendRows(page.items)
                        if (page.items.isNotEmpty()) {
                            gotCommunity = true
                            communityMeta = FishCatalogMeta(1, page.hasMore, page.total, sort)
                        }
                    } else if (lastFailure == null) {
                        lastFailure = failure(p, code, bytes)
                    }
                } catch (e: Failure) {
                    throw e
                } catch (e: Exception) {
                    if (lastFailure == null) lastFailure = e
                }
            }

            var discoveredModels = emptyList<String>()
            for (path in listOf("$origin/compat/v1/models", "$origin/v1/models")) {
                val pair = runCatching { getRaw(path) }.getOrNull() ?: continue
                val (code, bytes) = pair
                if (code == 401 || code == 403) {
                    if (!anyReachable) throw failure(p, code, bytes)
                    break
                }
                if (code in 200..299) {
                    anyReachable = true
                    val parsed = parseFishCatalogModels(String(bytes))
                    if (parsed.isNotEmpty()) {
                        discoveredModels = parsed
                        break
                    }
                }
            }

            if (!anyReachable && !requireAuth) {
                val health = runCatching { getRaw("$origin/v1/health") }.getOrNull()
                if (health != null && health.first in 200..299) anyReachable = true
            }

            if (!anyReachable) {
                val err = lastFailure
                if (err is Failure) throw err
                if (err != null) friendlyNetworkFailure(p, err)?.let { throw it }
                throw Failure(t("无法连接 %@，请确认语音服务已启动", p.title))
            }
            return FishCatalogResult(keep, mergedFishModels(discoveredModels), communityMeta)
        }

        suspend fun refresh(p: Provider): Int = withContext(Dispatchers.IO) {
            fun get(url: String, vararg headers: Pair<String, String>): String {
                return try {
                    val c = URL(url).openConnection() as HttpURLConnection
                    headers.forEach { (k, v) -> c.setRequestProperty(k, v) }
                    c.connectTimeout = 15_000
                    c.readTimeout = 15_000
                    val code = c.responseCode
                    if (code !in 200..299) throw failure(p, code, c.errorStream?.readBytes())
                    c.inputStream.use { String(it.readBytes()) }
                } catch (e: Failure) {
                    throw e
                } catch (e: Exception) {
                    throw friendlyNetworkFailure(p, e) ?: Failure(t("暂时无法连接「%@」，请检查网络后重试", p.title))
                }
            }
            when (p) {
                Provider.Edge -> {
                    val fetched = runCatching {
                        val list = JSONArray(get(EDGE_VOICES_LIST_URL))
                        val keep = JSONArray()
                        for (i in 0 until list.length()) {
                            val v = list.getJSONObject(i)
                            val shortName = v.optString("ShortName").trim()
                            val locale = v.optString("Locale").trim()
                            if (shortName.isEmpty() || locale.isEmpty()) continue
                            val friendly = v.optString("FriendlyName")
                                .removePrefix("Microsoft ")
                                .substringBefore(" Online")
                                .trim()
                                .ifEmpty { v.optString("LocalName").trim().ifEmpty { shortName } }
                            val gender = v.optString("Gender").lowercase()
                            keep.put(JSONArray().put(shortName).put("$friendly · $locale").put(locale).put(gender).put(""))
                        }
                        if (keep.length() > 0) Prefs.set(p.voicesName, keep.toString())
                        keep.length()
                    }.getOrDefault(0)
                    if (fetched == 0) {
                        fetchEdge("zh-CN-XiaoxiaoNeural", "你好，我来给你读这本书。", "zh-CN")
                    }
                    edgeVoicesForProvider().size
                }
                Provider.Free -> {
                    fetchFreeOnline("zh_baidu", "你好，我来给你读这本书。", "zh-CN")
                    freeOnlineVoices.size
                }
                Provider.Volcengine -> {
                    val (appId, token) = volcengineCredentials()
                    val probe = JSONObject()
                        .put("app", JSONObject().put("appid", appId).put("token", token).put("cluster", "volcano_tts"))
                        .put("user", JSONObject().put("uid", "yuyue-probe"))
                        .put("audio", JSONObject().put("voice_type", "zh_female_cancan_mars_bigtts").put("encoding", "mp3"))
                        .put("request", JSONObject().put("reqid", java.util.UUID.randomUUID().toString()).put("text", "好").put("text_type", "plain").put("operation", "query"))
                    val resp = postJSON(p, "https://openspeech.bytedance.com/api/v1/tts", probe.toString().toByteArray(), "Authorization" to "Bearer;$token")
                    val json = JSONObject(String(resp))
                    val code = json.optInt("code", 0)
                    if (code != 3000) {
                        val msg = json.optString("message").trim()
                        if (code == 3001 || code == 3003) throw Failure(t("%@ 的 AppID 或访问令牌无效，请核对后重试", p.title))
                        throw Failure(
                            if (msg.isNotEmpty()) t("%@ 服务返回异常（%lld）：%@", p.title, code.toLong(), msg)
                            else t("%@ 服务返回异常（%lld），请稍后重试", p.title, code.toLong()),
                        )
                    }
                    volcengineVoices.size
                }
                Provider.Fish -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    val catalog = fetchFishCatalog(p, "https://api.fish.audio", key, requireAuth = true)
                    Prefs.set(p.voicesName, catalog.voices.toString())
                    Prefs.set(p.availableModelsName, JSONArray(catalog.models).toString())
                    saveFishCatalogMeta(p, catalog.meta)
                    fishVoicesForProvider(p).size
                }
                Provider.OpenAI -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://api.openai.com/v1/models/gpt-4o-mini-tts", "Authorization" to "Bearer $key")
                    openAIVoices.size
                }
                Provider.Xiaomi -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://api.xiaomimimo.com/v1/models", "Authorization" to "Bearer $key")
                    xiaomiVoices.size
                }
                Provider.Moss -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://studio.mosi.cn/api/v1/models", "Authorization" to "Bearer $key")
                    mossVoices.size
                }
                Provider.Gemini -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://generativelanguage.googleapis.com/v1beta/models", "x-goog-api-key" to key)
                    geminiVoices.size
                }
                Provider.SiliconFlow -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    val raw = get("https://api.siliconflow.cn/v1/audio/voice/list", "Authorization" to "Bearer $key")
                    val arr = JSONObject(raw).optJSONArray("results") ?: JSONArray()
                    val keep = JSONArray()
                    for (i in 0 until arr.length()) {
                        val item = arr.getJSONObject(i)
                        val uri = item.optString("uri")
                        if (uri.isEmpty()) continue
                        val model = item.optString("model").ifEmpty { "FunAudioLLM/CosyVoice2-0.5B" }
                        val customName = item.optString("customName").ifEmpty { uri }
                        keep.put(JSONArray().put("$model|$uri").put(t("%@ · 我的克隆", customName)).put("").put("").put(""))
                    }
                    Prefs.set(p.voicesName, keep.toString())
                    siliconFlowPresets.size + keep.length()
                }
                Provider.DashScope -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://dashscope.aliyuncs.com/compatible-mode/v1/models", "Authorization" to "Bearer $key")
                    dashScopeVoices.size
                }
                Provider.MiniMax -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    val probe = JSONObject()
                        .put("model", "speech-2.8-turbo")
                        .put("text", "好")
                        .put("stream", false)
                        .put("voice_setting", JSONObject().put("voice_id", "female-tianmei"))
                        .put("audio_setting", JSONObject().put("sample_rate", 24000).put("bitrate", 32000).put("format", "mp3").put("channel", 1))
                        .put("output_format", "hex")
                    val resp = postJSON(p, "https://api.minimaxi.com/v1/t2a_v2", probe.toString().toByteArray(), "Authorization" to "Bearer $key")
                    val json = JSONObject(String(resp))
                    val baseResp = json.optJSONObject("base_resp")
                    val status = baseResp?.optInt("status_code", 0) ?: 0
                    if (status != 0) {
                        val msg = baseResp?.optString("status_msg").orEmpty().trim()
                        if (status == 1004 || status == 2049) throw Failure(t("%@ 密钥无效，请核对后重试", p.title))
                        if (status == 1008 || status == 1026) throw Failure(t("%@ 额度已用尽，请检查账户余额", p.title))
                        throw Failure(
                            if (msg.isNotEmpty()) t("%@ 服务返回异常（%lld）：%@", p.title, status.toLong(), msg)
                            else t("%@ 服务返回异常（%lld），请稍后重试", p.title, status.toLong()),
                        )
                    }
                    miniMaxPresets.size
                }
                Provider.Azure -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    val list = JSONArray(get("https://${Prefs.string(Provider.REGION)}.tts.speech.microsoft.com/cognitiveservices/voices/list", "Ocp-Apim-Subscription-Key" to key))
                    val keep = JSONArray()
                    for (i in 0 until list.length()) {
                        val v = list.getJSONObject(i)
                        val shortName = v.optString("ShortName").trim()
                        val locale = v.optString("Locale").trim()
                        if (shortName.isEmpty() || locale.isEmpty()) continue
                        keep.put(JSONArray().put(shortName).put(v.optString("LocalName").ifEmpty { shortName }).put(locale).put(v.optString("Gender").lowercase()))
                    }
                    Prefs.set(p.voicesName, keep.toString())
                    keep.length()
                }
                Provider.ElevenLabs -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    val list = JSONObject(get("https://api.elevenlabs.io/v1/voices", "xi-api-key" to key)).optJSONArray("voices") ?: JSONArray()
                    val keep = JSONArray()
                    for (i in 0 until list.length()) {
                        val v = list.getJSONObject(i)
                        val labels = v.optJSONObject("labels")
                        keep.put(JSONArray().put(v.optString("voice_id")).put(v.optString("name")).put("").put(labels?.optString("gender")?.lowercase() ?: "").put(labels?.optString("age")?.lowercase() ?: ""))
                    }
                    Prefs.set(p.voicesName, keep.toString())
                    keep.length()
                }
                Provider.Deepgram -> {
                    val key = p.apiKey ?: throw Failure(t("尚未填写 %@ 的密钥", p.title))
                    get("https://api.deepgram.com/v1/projects", "Authorization" to "Token $key")
                    deepgramVoices.size
                }
                Provider.VoiceStudio, Provider.Voicebox, Provider.MlxAudio, Provider.Speaches, Provider.Local -> {
                    val base = normalizedBaseV1(p.savedURL)
                    if (base.isEmpty()) throw Failure(t("尚未填写 %@ 的服务地址", p.title))
                    if (isFishTtsEndpoint(base)) {
                        val catalog = fetchFishCatalog(p, fishOrigin(base), p.apiKey, requireAuth = false)
                        Prefs.set(p.voicesName, catalog.voices.toString())
                        Prefs.set(p.availableModelsName, JSONArray(catalog.models).toString())
                        saveFishCatalogMeta(p, catalog.meta)
                        val curModel = Prefs.string(p.modelName).trim()
                        val chosenModel = if (curModel.isEmpty() || curModel.equals("kokoro", ignoreCase = true)) {
                            catalog.models.firstOrNull() ?: DEFAULT_FISH_MODEL
                        } else {
                            normalizeFishTtsModel(curModel)
                        }
                        Prefs.set(p.modelName, chosenModel)
                        return@withContext fishVoicesForProvider(p).size
                    }
                    val root = base.removeSuffix("/v1")
                    val headers = localHeaders(p.apiKey, localAdvancedParams(p).customHeaders).toTypedArray()
                    var reachable = false
                    val keep = JSONArray()
                    for (path in listOf("$base/audio/voices", "$base/voices", "$root/profiles")) {
                        val raw = runCatching { get(path, *headers) }.getOrNull() ?: continue
                        reachable = true
                        val arr = runCatching { JSONArray(raw) }.getOrNull()
                            ?: runCatching { JSONObject(raw) }.getOrNull()?.let { obj ->
                                obj.optJSONArray("voices") ?: obj.optJSONArray("data") ?: obj.optJSONArray("profiles")
                            }
                        if (arr != null && arr.length() > 0) {
                            for (i in 0 until arr.length()) {
                                val el = arr.get(i)
                                if (el is String && el.isNotEmpty()) {
                                    keep.put(JSONArray().put(el).put(el).put("").put("").put(""))
                                } else if (el is JSONObject) {
                                    val id = el.optString("voice_id").ifEmpty { el.optString("id").ifEmpty { el.optString("name") } }
                                    if (id.isEmpty()) continue
                                    val name = el.optString("name").ifEmpty { el.optString("title").ifEmpty { id } }
                                    keep.put(JSONArray().put(id).put(name).put("").put(el.optString("gender").lowercase()).put(""))
                                }
                            }
                            if (keep.length() > 0) break
                        }
                    }
                    val modelsRaw = runCatching { get("$base/models", *headers) }.getOrNull()
                    if (modelsRaw != null) {
                        reachable = true
                        if (Prefs.string(p.modelName).isEmpty()) {
                            val firstModel = runCatching { JSONObject(modelsRaw).optJSONArray("data")?.optJSONObject(0)?.optString("id") }.getOrNull().orEmpty()
                            if (firstModel.isNotEmpty()) Prefs.set(p.modelName, firstModel)
                        }
                    }
                    if (!reachable) throw Failure(t("无法连接 %@，请确认语音服务已启动", p.title))
                    Prefs.set(p.voicesName, keep.toString())
                    localVoicesForProvider(p).size
                }
            }
        }
    }
}
