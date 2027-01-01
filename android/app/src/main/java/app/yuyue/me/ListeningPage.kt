package app.yuyue.me

import android.content.Intent
import android.speech.tts.TextToSpeech
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableStateSetOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.L10n
import app.yuyue.R
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YYButton
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.Prefs
import app.yuyue.design.RateMenu
import app.yuyue.design.YY
import app.yuyue.design.YYField
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYNote
import app.yuyue.design.YYPage
import app.yuyue.design.YYRow
import app.yuyue.design.YYSheetHeader
import app.yuyue.design.YYSlider
import app.yuyue.design.pressable
import app.yuyue.design.rateLabel
import app.yuyue.design.rememberPref
import app.yuyue.library.Keys
import app.yuyue.library.Library
import app.yuyue.reader.ReadHighlightSettingsRow
import app.yuyue.reader.ReadHighlightSettingsSheet
import app.yuyue.shelf.Field
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CloudVoice
import app.yuyue.speech.DailyQuote
import app.yuyue.speech.Player
import app.yuyue.speech.Speech
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

// 设置 · 朗读, as the Mac's and the iPhone's: first where the voices come from, a row for this phone
// and each cloud; one opened, its voices as voice messages that each say the line you sent. Tapping
// one plays it; 选择 beside it makes it read that kind of book. The one reading is pinned on top.

/** Neural local Mili/Pokka/NeuTTS/Kokoro/Cloned voices, system voices, or one of the clouds. */
private const val MILI = "mili"
private const val POKKA = "pokka"
private const val NEUTTS = "neutts"
private const val NEURAL = "neural"
private const val SYSTEM = "system"

private fun cloud(id: String) = CloudVoice.Provider.entries.firstOrNull { it.key == id }

internal fun voiceSourceTitle(id: String) = when (id) {
    MILI -> t("米粒离线语音")
    POKKA -> t("Pokka 离线语音")
    NEUTTS -> t("NeuTTS 离线语音")
    NEURAL -> t("Kokoro 离线语音")
    SYSTEM -> t("本机 · 系统语音")
    else -> cloud(id)?.title ?: t("本机 · 系统语音")
}

@Composable
private fun SourceBadgePill(text: String, tone: Int) {
    // tone: 0 = ok, 1 = warn, 2 = neutral
    val fg = when (tone) {
        0 -> YY.c.ok
        1 -> Color(0xFFD97706)
        else -> YY.c.t2
    }
    val bg = when (tone) {
        0 -> YY.c.ok.copy(alpha = 0.12f)
        1 -> Color(0xFFD97706).copy(alpha = 0.14f)
        else -> YY.c.inset
    }
    Text(
        text,
        style = YY.font(9.5f, FontWeight.SemiBold),
        color = fg,
        maxLines = 1,
        softWrap = false,
        modifier = Modifier
            .background(bg, RoundedCornerShape(YY.s(4)))
            .padding(horizontal = YY.s(5), vertical = YY.s(1)),
    )
}

private val CloudVoice.Provider.blurb: String
    get() = when (this) {
        CloudVoice.Provider.Edge -> t("免密钥直连微软 Edge 自然神经语音，含晓晓、云希、Ava 等多语种音色")
        CloudVoice.Provider.Free -> t("0 MB 免下载、免注册免密钥，已读句子缓存在本机")
        CloudVoice.Provider.Volcengine -> t("豆包大模型语音，中文播客与小说自然度高")
        CloudVoice.Provider.Fish -> t("S3 Pro / Drama 3 高表现力中英音色与社区声音库")
        CloudVoice.Provider.Xiaomi -> t("中英 8 个精品音色，支持导演语气指令")
        CloudVoice.Provider.Moss -> t("MOSS-TTS-2.0-Pro · 48 kHz 高性价比演播语音")
        CloudVoice.Provider.SiliconFlow -> t("CosyVoice2 音色与克隆，可复用书伴密钥")
        CloudVoice.Provider.DashScope -> t("千问3-TTS，约 0.1 元/千字，支持语气指令")
        CloudVoice.Provider.MiniMax -> t("Speech-2.8 高拟真情绪与呼吸感")
        CloudVoice.Provider.Gemini -> t("Gemini 3.8 Flash TTS，支持自然语言导演控情，可复用书伴密钥")
        CloudVoice.Provider.OpenAI -> t("10 个音色，支持中英双语与语气指令")
        CloudVoice.Provider.Azure -> t("中文音色丰富，每月 50 万字免费")
        CloudVoice.Provider.ElevenLabs -> t("自然度高，适合外文朗读")
        CloudVoice.Provider.Deepgram -> t("Aura-2 英文自然极速语音，注册含体验金")
        CloudVoice.Provider.VoiceStudio -> t("连接局域网电脑 3900 端口与克隆音色")
        CloudVoice.Provider.Voicebox -> t("连接局域网电脑 17493 端口多引擎语音")
        CloudVoice.Provider.MlxAudio -> t("连接局域网 Mac 8000 端口原生加速语音")
        CloudVoice.Provider.Speaches -> t("连接局域网电脑或 NAS Docker 语音服务")
        CloudVoice.Provider.Local -> t("GPT-SoVITS、Kokoro、Fish /v1/tts 或局域网地址")
    }

private val CloudVoice.Provider.keyPage: String
    get() = when (this) {
        CloudVoice.Provider.Edge -> "https://www.microsoft.com/edge"
        CloudVoice.Provider.Free -> "https://fanyi.baidu.com"
        CloudVoice.Provider.Volcengine -> "https://console.volcengine.com/speech/app"
        CloudVoice.Provider.Fish -> "https://fish.audio/app/api-keys/"
        CloudVoice.Provider.Xiaomi -> "https://platform.xiaomimimo.com"
        CloudVoice.Provider.Moss -> "https://studio.mosi.cn"
        CloudVoice.Provider.SiliconFlow -> "https://cloud.siliconflow.cn/account/ak"
        CloudVoice.Provider.DashScope -> "https://bailian.console.aliyun.com/?apiKey=1"
        CloudVoice.Provider.MiniMax -> "https://platform.minimaxi.com/user-center/basic-information/interface-key"
        CloudVoice.Provider.Gemini -> "https://aistudio.google.com/apikey"
        CloudVoice.Provider.OpenAI -> "https://platform.openai.com/api-keys"
        CloudVoice.Provider.Azure -> "https://portal.azure.com/#create/Microsoft.CognitiveServicesSpeechServices"
        CloudVoice.Provider.ElevenLabs -> "https://elevenlabs.io/app/settings/api-keys"
        CloudVoice.Provider.Deepgram -> "https://console.deepgram.com"
        CloudVoice.Provider.VoiceStudio -> "https://voicestudio.sh"
        CloudVoice.Provider.Voicebox -> "https://github.com/jamiepine/voicebox"
        CloudVoice.Provider.MlxAudio -> "https://github.com/Blaizzy/mlx-audio"
        CloudVoice.Provider.Speaches -> "https://speaches.ai"
        CloudVoice.Provider.Local -> "https://github.com/moeru-ai/unspeech"
    }

private fun sourceOf(v: BookVoice): String = when (v) {
    is app.yuyue.speech.MiliVoice -> MILI
    is app.yuyue.speech.PokkaVoice, is app.yuyue.speech.PokkaClonedVoice -> POKKA
    is app.yuyue.speech.NeuTtsVoice -> NEUTTS
    is CloudVoice -> v.provider.key
    is SystemVoice -> SYSTEM
    else -> NEURAL
}

/** Book languages with independent narrator preferences. */
private enum class VoiceBook(val tag: String) {
    ZH("zh"),
    EN("en"),
    JA("ja"),
    FR("fr"),
    KO("ko"),
    DE("de"),
    ES("es"),
    IT("it"),
    PT("pt"),
    RU("ru");

    val title: String get() = when (this) {
        ZH -> t("中文书")
        EN -> t("英文书")
        JA -> t("日文书")
        FR -> t("法文书")
        KO -> t("韩文书")
        DE -> t("德文书")
        ES -> t("西文书")
        IT -> t("意文书")
        PT -> t("葡文书")
        RU -> t("俄文书")
    }
    val nativeName: String get() = when (this) {
        ZH -> "中文"
        EN -> "English"
        JA -> "日本語"
        FR -> "Français"
        KO -> "한국어"
        DE -> "Deutsch"
        ES -> "Español"
        IT -> "Italiano"
        PT -> "Português"
        RU -> "Русский"
    }
    val key: String get() = "player.voice.$tag"
    val line: String get() = DailyQuote.current(tag).text

    /** Lines to try a voice on, under “ at the start of the box. */
    val quickLines: List<Pair<String, String>>
        get() = when (this) {
            ZH -> listOf(
                t("对话") to "“这是谁？”我问。“这是闰土呀，你忘了么？”", // copy-check: ignore
                t("数字") to "第 12 章，1986 年 3 月 4 日，下午 3:40。",
                t("中英夹杂") to "Hello，今天读到 Chapter 3 了。",
            )
            EN -> listOf(
                "Dialogue" to "\"Is it you?\" she asked. \"Of course it is,\" he said.",
                "Numbers" to "Chapter 12, page 304: the year was 1859.",
            )
            else -> emptyList()
        }

    companion object {
        const val EXTRA_LANGS_KEY = "player.voice.extraLangs"
        val defaultBooks = listOf(ZH, EN)

        fun defaultForUi(): VoiceBook = if (L10n.chinese) ZH else EN

        fun visibleBooks(extraRaw: String): List<VoiceBook> {
            val extraTags = extraRaw.split(',').map { it.trim().lowercase() }.filter { it.isNotEmpty() }.toSet()
            return entries.filter { b ->
                b in defaultBooks || b.tag in extraTags || (Prefs.isReady && Prefs.string(b.key).isNotEmpty())
            }
        }

        fun displayedReadBooks(): List<VoiceBook> = entries.filter { b ->
            b == ZH || b == EN || (Prefs.isReady && Prefs.string(b.key).isNotEmpty())
        }

        fun orderedForPicker(extraRaw: String): List<VoiceBook> {
            val out = mutableListOf<VoiceBook>()
            out += defaultBooks
            val recent = extraRaw.split(',').map { it.trim().lowercase() }.filter { it.isNotEmpty() }
            for (tag in recent) {
                entries.firstOrNull { it.tag == tag }?.let { if (it !in out) out += it }
            }
            if (Prefs.isReady) {
                for (b in entries) {
                    if (b !in out && Prefs.string(b.key).isNotEmpty()) out += b
                }
            }
            for (b in entries) {
                if (b !in out) out += b
            }
            return out
        }

        fun addExtraLanguage(book: VoiceBook) {
            if (book in defaultBooks) return
            val existing = Prefs.string(EXTRA_LANGS_KEY).split(',').map { it.trim().lowercase() }.filter { it.isNotEmpty() }.toMutableList()
            existing.removeAll { it == book.tag }
            existing.add(0, book.tag)
            Prefs.set(EXTRA_LANGS_KEY, existing.joinToString(","))
        }
    }
}

/** What 朗读's pages share while it's open: the line each kind of book is tried on, the voices
 *  heard, the one playing. */
private object ListeningFocus {
    val lines = mutableStateMapOf<VoiceBook, String>()
    val heard = mutableStateSetOf<String>()
    var playing by mutableStateOf<String?>(null)
    /** When the playing one started and how long it should take, for its bubble to fill. */
    var startedAt by mutableStateOf(0L)
    var lasts by mutableStateOf(1L)
    /** The one tapped last: 选择 shows beside it. */
    var listening by mutableStateOf<String?>(null)
    var failedId by mutableStateOf<String?>(null)
    var failedMessage by mutableStateOf<String?>(null)
    var book by mutableStateOf(VoiceBook.defaultForUi())
        private set
    private var syncedChinese = L10n.chinese
    private var userPickedBook = false
    private var job: Job? = null

    fun syncDefaultBook() {
        val chinese = L10n.chinese
        if (!userPickedBook || syncedChinese != chinese) {
            syncedChinese = chinese
            userPickedBook = false
            book = VoiceBook.defaultForUi()
        }
    }

    fun selectBook(target: VoiceBook) {
        syncedChinese = L10n.chinese
        userPickedBook = true
        book = target
    }

    fun hasCustomLine(b: VoiceBook) = lines.containsKey(b)
    fun line(b: VoiceBook) = lines[b] ?: b.line

    fun stop() {
        job?.cancel()
        SystemVoice.Engine.stopPreview()
        playing = null
    }

    fun listen(v: BookVoice, scope: kotlinx.coroutines.CoroutineScope) {
        if (playing == v.id) { stop(); return }
        stop()
        app.yuyue.speech.Session.pauseActivePlayback()
        listening = v.id
        failedId = null
        failedMessage = null
        heard += v.id
        playing = v.id
        val text = line(book)
        val secs = seconds(text)
        job = scope.launch {
            if (v is SystemVoice) {
                if (v.preview(text, book.tag)) {
                    startedAt = System.currentTimeMillis(); lasts = secs * 1000L
                    delay(secs * 1000L)
                } else {
                    failedId = v.id
                    failedMessage = t("试听暂不可用，请检查系统语音设置或稍后再试")
                }
            } else {
                startedAt = 0L
                val result = runCatching { withContext(Dispatchers.IO) { v.render(text, book.tag) } }
                val s = result.getOrNull()
                if (s != null) {
                    startedAt = System.currentTimeMillis(); lasts = s.samples.size * 1000L / s.rate
                    if (SystemVoice.Engine.preview(s)) {
                        delay(lasts)
                    } else {
                        failedId = v.id
                        failedMessage = t("试听暂不可用，请检查系统语音设置或稍后再试")
                    }
                } else {
                    val err = result.exceptionOrNull()
                    if (err !is kotlinx.coroutines.CancellationException) {
                        failedId = v.id
                        failedMessage = (err as? CloudVoice.Failure)?.message?.ifBlank { null }
                            ?: (err as? SystemVoice.Failure)?.message?.ifBlank { null }
                            ?: t("试听暂不可用，请检查网络或稍后再试")
                    }
                }
            }
            playing = null
        }
    }

    fun pick(v: BookVoice) {
        if (v is CloudVoice &&
            CloudVoice.isFishProvider(v.provider) &&
            v.voiceID != "default" &&
            CloudVoice.all().none { it.id == v.id }
        ) {
            CloudVoice.saveCustomFishVoice(v.provider, v.voiceID, v.name)
        }
        val target = VoiceBook.entries.first { it == book }
        Player.saveVoicePreference(target.tag, v.id)
        SettingsLog.voiceNames[v.id] = v.name
    }

    /** About how long the line takes at this speed. */
    fun seconds(text: String): Int {
        val latin = text.count { it.code < 128 } > text.length / 2
        val r = Prefs.float(Player.RATE_KEY, 1f).takeIf { it > 0 } ?: 1f
        return max(2, ((text.length * (if (latin) 0.07 else 0.2)) / r).roundToInt())
    }
}

/** A source's mark on its white tile. */
@Composable
private fun SourceTile(id: String, size: Float = 26f) {
    ServiceTile(size) {
        if (id == MILI) {
            Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFFC77F29), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.waveform, null, tint = Color.White, modifier = Modifier.size(YY.s(size * 0.42f)))
            }
            return@ServiceTile
        }
        if (id == POKKA) {
            Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF4F46E5), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.waveform, null, tint = Color.White, modifier = Modifier.size(YY.s(size * 0.42f)))
            }
            return@ServiceTile
        }
        if (id == NEUTTS) {
            Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF1D4ED8), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.waveform, null, tint = Color.White, modifier = Modifier.size(YY.s(size * 0.42f)))
            }
            return@ServiceTile
        }
        if (id == NEURAL) {
            Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF0F766E), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.waveform, null, tint = Color.White, modifier = Modifier.size(YY.s(size * 0.42f)))
            }
            return@ServiceTile
        }
        when (val p = cloud(id)) {
            null -> Icon(Icons.phone, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(size * 0.58f)))
            CloudVoice.Provider.Edge -> Image(painterResource(R.drawable.brand_edge), null, modifier = Modifier.size(YY.s(size * 0.64f)))
            CloudVoice.Provider.Free -> Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF16A34A), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Text(t("免"), style = YY.font(size * 0.34f, FontWeight.Bold), color = Color.White)
            }
            CloudVoice.Provider.Volcengine -> Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF1D4ED8), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Text(t("豆"), style = YY.font(size * 0.34f, FontWeight.Bold), color = Color.White)
            }
            CloudVoice.Provider.Fish -> Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF0891B2), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Text("F", style = YY.font(size * 0.36f, FontWeight.Bold), color = Color.White)
            }
            CloudVoice.Provider.Xiaomi -> Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFFFF6900), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Text("mi", style = YY.font(size * 0.34f, FontWeight.Bold), color = Color.White)
            }
            CloudVoice.Provider.Moss -> Box(
                Modifier.size(YY.s(size * 0.64f)).background(Color(0xFF2B856E), RoundedCornerShape(YY.s(size * 0.16f))),
                contentAlignment = Alignment.Center,
            ) {
                Text("M", style = YY.font(size * 0.36f, FontWeight.Bold), color = Color.White)
            }
            CloudVoice.Provider.SiliconFlow -> Image(painterResource(R.drawable.provider_siliconflow), null, modifier = Modifier.size(YY.s(size * 0.6f)))
            CloudVoice.Provider.DashScope -> Image(painterResource(R.drawable.provider_dashscope), null, modifier = Modifier.size(YY.s(size * 0.6f)))
            CloudVoice.Provider.MiniMax -> Image(painterResource(R.drawable.provider_minimax), null, modifier = Modifier.size(YY.s(size * 0.6f)))
            CloudVoice.Provider.Gemini -> Image(painterResource(R.drawable.provider_gemini), null, modifier = Modifier.size(YY.s(size * 0.6f)))
            CloudVoice.Provider.OpenAI -> Icon(painterResource(R.drawable.provider_openai), null, tint = YY.c.t1, modifier = Modifier.size(YY.s(size * 0.62f)))
            CloudVoice.Provider.Azure -> Image(painterResource(R.drawable.brand_azure), null, modifier = Modifier.size(YY.s(size * 0.6f)))
            CloudVoice.Provider.ElevenLabs -> Text("E", style = YY.font(size * 0.45f, FontWeight.SemiBold), color = YY.c.t2)
            CloudVoice.Provider.Deepgram -> Text("D", style = YY.font(size * 0.45f, FontWeight.SemiBold), color = YY.c.t2)
            CloudVoice.Provider.VoiceStudio, CloudVoice.Provider.Voicebox, CloudVoice.Provider.MlxAudio, CloudVoice.Provider.Speaches, CloudVoice.Provider.Local ->
                Icon(Icons.waveformEcg, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(size * 0.54f)))
        }
    }
}

/** 朗读: 声音来源, then 语速. */
@Composable
fun ListeningPage(library: Library, open: (String) -> Unit) {
    val chineseUi = L10n.chinese
    LaunchedEffect(chineseUi) { ListeningFocus.syncDefaultBook() }
    val context = LocalContext.current
    val lib = app.yuyue.YuyueApp.instance.library
    val kokoroState = app.yuyue.speech.KokoroModel.state
    val neuTtsState = app.yuyue.speech.NeuTtsModel.state
    val miliState = app.yuyue.speech.MiliModel.state
    val pokkaStateKey = Triple(
        app.yuyue.speech.PokkaModel.miniState::class,
        app.yuyue.speech.PokkaModel.standardState::class,
        app.yuyue.speech.PokkaModel.preferredTier,
    )
    var rate by rememberPref(Player.RATE_KEY, 1f)
    val zh by rememberPref(VoiceBook.ZH.key, "")
    val en by rememberPref(VoiceBook.EN.key, "")
    val ja by rememberPref(VoiceBook.JA.key, "")
    val fr by rememberPref(VoiceBook.FR.key, "")
    val extraLangs by rememberPref(VoiceBook.EXTRA_LANGS_KEY, "")
    var adding by remember { mutableStateOf(false) }
    var highlightOpen by remember { mutableStateOf(false) }
    var highlightTick by remember { mutableIntStateOf(0) }
    var pokkaCount by remember { mutableIntStateOf(0) }
    var neuTtsCount by remember { mutableIntStateOf(0) }
    var neuralCount by remember { mutableIntStateOf(0) }
    var systemCount by remember { mutableIntStateOf(0) }
    var reading by remember { mutableStateOf<Map<VoiceBook, BookVoice>>(emptyMap()) }
    var resumeTick by remember { mutableIntStateOf(0) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    androidx.compose.runtime.DisposableEffect(lifecycle) {
        var sawFirstResume = false
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                if (sawFirstResume) resumeTick++ else sawFirstResume = true
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(zh, en, ja, fr, extraLangs, resumeTick, kokoroState::class, neuTtsState::class, miliState::class, pokkaStateKey) {
        val loaded = withContext(Dispatchers.IO) {
            if (resumeTick > 0) SystemVoice.Engine.refresh(context) else SystemVoice.Engine.init(context)
            val system = SystemVoice.Engine.voices()
            val mili = app.yuyue.speech.MiliModel.voices(lib.dataDir)
            val pokka = app.yuyue.speech.PokkaModel.voices(lib.dataDir)
            val neutts = app.yuyue.speech.NeuTtsModel.voices(lib.dataDir)
            val kokoro = app.yuyue.speech.KokoroModel.voices(lib.core, lib.dataDir)
            val cloned = runCatching { lib.core.cardsCloned() }.getOrDefault(emptyList())
            val names = buildMap {
                mili.forEach { put(it.id, it.name) }
                pokka.forEach { put(it.id, it.name) }
                neutts.forEach { put(it.id, it.name) }
                kokoro.forEach { put(it.id, it.name) }
                system.forEach { put(it.id, it.name) }
                cloned.forEach { put(it.id, it.name) }
            }
            val readingMap = VoiceBook.displayedReadBooks().mapNotNull { b ->
                val id = Prefs.string(b.key)
                val v = (if (id.isNotEmpty()) Voices.find(id)?.takeIf { it.speaks(b.tag) } else null) ?: Voices.best(b.tag)
                v?.let { b to it }
            }.toMap()
            pokkaCount = pokka.size
            neuTtsCount = neutts.size
            Triple(kokoro.size + cloned.size to system.size, names, readingMap)
        }
        neuralCount = loaded.first.first
        systemCount = loaded.first.second
        SettingsLog.voiceNames += loaded.second
        reading = loaded.third
    }
    val activeIds = remember(resumeTick, zh, en, ja, fr, neuTtsState::class, miliState::class, pokkaStateKey) {
        val offline = buildList {
            add(MILI)
            if (!app.yuyue.speech.PokkaModel.deviceUnsupported) add(POKKA)
            if (!app.yuyue.speech.NeuTtsModel.deviceUnsupported) add(NEUTTS)
            add(NEURAL)
        }
        offline + CloudVoice.Provider.entries.filter { it.isSetUp }.map { it.key } + listOf(SYSTEM)
    }
    val cloudCountsByProvider = remember(activeIds, resumeTick) {
        CloudVoice.all().groupingBy { it.provider }.eachCount()
    }
    YYPage {
        SettingsLead(t("朗读、查词发音与播客音色"))
        YYLabel(t("声音来源"))
        YYGroup {
            for (id in activeIds) row {
                val p = cloud(id)
                Row(Modifier.fillMaxWidth().clickable { open(id) }.padding(vertical = YY.s(9)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    SourceTile(id, 30f)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                        FlowRow(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                            verticalArrangement = Arrangement.spacedBy(YY.s(3)),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(voiceSourceTitle(id), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            when {
                                id == MILI -> SourceBadgePill(t("本机离线"), 0)
                                id == POKKA -> SourceBadgePill(pokkaSourceBadge(lib.dataDir), 0)
                                id == NEUTTS -> SourceBadgePill(t("9 语离线"), 0)
                                id == NEURAL -> SourceBadgePill(t("本机离线"), 2)
                                id == SYSTEM -> SourceBadgePill(t("本机离线"), 2)
                                p?.badge != null -> SourceBadgePill(p.badge!!, if (p.isFreeOnline || p == CloudVoice.Provider.Xiaomi) 0 else 2)
                            }
                        }
                        Text(
                            when {
                                id == MILI -> miliSourceSubtitle(lib.dataDir)
                                id == POKKA -> pokkaSourceSubtitle(lib.dataDir, pokkaCount)
                                id == NEUTTS -> when {
                                    !app.yuyue.speech.NeuTtsModel.runtimeAvailable -> t("当前构建暂未内置 NeuTTS 原生推理库")
                                    app.yuyue.speech.NeuTtsModel.installed(lib.dataDir) -> t("%lld 个音色 · 9 语离线，断网可用", neuTtsCount)
                                    neuTtsState is app.yuyue.speech.NeuTtsModel.State.Downloading ->
                                        t("正在下载 NeuTTS 离线语音 %lld%%", (neuTtsState.progress * 100).roundToInt().coerceIn(0, 99).toLong())
                                    else -> t("下载离线模型（67 MB）· 9 语 22 音色")
                                }
                                id == NEURAL -> if (app.yuyue.speech.KokoroModel.installed(lib.dataDir)) {
                                    t("%lld 个音色 · 跨端轻量离线，断网可用", neuralCount)
                                } else {
                                    t("下载离线模型（125 MB）· 中英 32 音色")
                                }
                                id == SYSTEM -> t("%lld 个音色 · 免下载，直接调用本机系统语音", systemCount)
                                p != null && p == CloudVoice.Provider.Edge -> t("%lld 个微软神经音色 · 免密钥直连，已读缓存在本机", cloudCountsByProvider[p] ?: 0)
                                p != null && p == CloudVoice.Provider.Free -> t("%lld 个音色 · 零配置免密钥即点即听", cloudCountsByProvider[p] ?: 0)
                                p != null && p.isLocal -> t("%lld 个音色 · 局域网语音", cloudCountsByProvider[p] ?: 0)
                                p != null -> t("%lld 个音色 · 已连接", cloudCountsByProvider[p] ?: 0)
                                else -> ""
                            },
                            style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        val sourceReads = reading.entries.filter { sourceOf(it.value) == id }.sortedBy { it.key.ordinal }
                        val visibleReads = sourceReads.take(2)
                        val overflowReads = sourceReads.size - visibleReads.size
                        visibleReads.forEachIndexed { idx, (b, v) ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(3)), modifier = Modifier.padding(top = YY.s(1))) {
                                Icon(Icons.pin, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(9)))
                                Text("${b.title} · ${v.name}", style = YY.font(10f), color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                if (idx == 1 && overflowReads > 0) {
                                    Text(
                                        "+$overflowReads",
                                        style = YY.font(8.5f, FontWeight.SemiBold, tnum = true),
                                        color = YY.c.t2,
                                        modifier = Modifier
                                            .background(YY.c.t1.copy(alpha = 0.07f), RoundedCornerShape(50))
                                            .padding(horizontal = YY.s(4), vertical = YY.s(0.5f)),
                                    )
                                }
                            }
                        }
                    }
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                }
            }
            row {
                Row(Modifier.fillMaxWidth().clickable { adding = true }.padding(vertical = YY.s(9)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    ServiceTile(30f) { Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(16))) }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                        Text(t("添加声音来源"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t2)
                        Text(t("火山豆包、Fish Audio、小米 MiMo（限时免费）、硅基流动、VoiceStudio…"), style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                }
            }
        }
        YYNote(t("下载「米粒」、「Pokka」、「NeuTTS」或「Kokoro」离线语音可断网使用，也可直接使用「本机系统语音」或免密钥的「百度在线语音」。"))
        YYLabel(t("语速"))
        YYGroup {
            row {
                val shown = if (rate == 0f) 1f else rate
                Row(Modifier.fillMaxWidth().heightIn(min = YY.s(40)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                    Text(t("慢"), style = YY.font(10f), color = YY.c.t3)
                    YYSlider(shown, { rate = (it * 10).roundToInt() / 10f }, 0.8f..3f, Modifier.weight(1f), description = t("语速"), state = rateLabel(shown))
                    Text(t("快"), style = YY.font(10f), color = YY.c.t3)
                    RateMenu(shown, listOf(0.8f, 1f, 1.2f, 1.5f, 2f, 2.5f, 3f)) { rate = it }
                }
            }
        }
        YYNote(t("与阅读页听书面板同步。"))
        var mixWithOthers by rememberPref(app.yuyue.speech.AudioMixPrefs.KEY, false)
        Spacer(Modifier.height(YY.s(10)))
        YYGroup {
            row {
                DetailSwitch(
                    t("与背景音乐同时播放"),
                    t("开启后听歌切歌不会打断听书朗读"),
                    mixWithOthers,
                ) { mixWithOthers = it }
            }
        }
        YYLabel(t("朗读高亮"))
        YYGroup {
            row { ReadHighlightSettingsRow(library, highlightTick) { highlightOpen = true } }
        }
        AsrSettingsSection(library) { resumeTick++ }
    }
    if (highlightOpen) {
        ReadHighlightSettingsSheet(library) {
            highlightOpen = false
            highlightTick++
        }
    }
    if (adding) {
        VoiceProviderSheet(
            close = { adding = false },
            pick = { picked ->
                if (picked.isFreeOnline) Prefs.set(picked.dismissedName, false)
                adding = false
                open(picked.key)
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun VoiceProviderSheet(close: () -> Unit, pick: (CloudVoice.Provider) -> Unit) {
    var query by remember { mutableStateOf("") }
    val q = query.lowercase().replace(" ", "")
    val matches = CloudVoice.Provider.entries.filter { p ->
        p != CloudVoice.Provider.Local && !p.isSetUp && (q.isEmpty() || "${p.key}${p.title}${p.aliases}${p.blurb}".lowercase().replace(" ", "").contains(q))
    }
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle(bottom = 2.dp) }) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 28.dp)) {
            YYSheetHeader(t("添加声音来源"), t("朗读"), close)
            Spacer(Modifier.height(YY.s(10)))
            Row(
                Modifier.fillMaxWidth().height(YY.s(34)).background(YY.c.inset, RoundedCornerShape(YY.s(10))).padding(horizontal = YY.s(10)),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
            ) {
                Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(14)))
                Box(Modifier.weight(1f)) { Field(query, t("搜索语音来源，比如 小米、硅基流动、VoiceStudio")) { query = it } }
            }
            for (group in CloudVoice.Group.entries) {
                val list = matches.filter { it.group == group }
                if (list.isEmpty()) continue
                Text(group.title, style = YY.font(10f, FontWeight.SemiBold), color = YY.c.t3, modifier = Modifier.padding(start = YY.s(4), top = YY.s(12), bottom = YY.s(5)))
                val tileShape = RoundedCornerShape(YY.s(10))
                val tileBorder = if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line
                Column(verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    for (pair in list.chunked(2)) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                            for (p in pair) {
                                Row(
                                    Modifier.weight(1f).height(YY.s(38))
                                        .clip(tileShape)
                                        .background(YY.c.card)
                                        .border(0.5.dp, tileBorder, tileShape)
                                        .clickable { pick(p) }
                                        .padding(horizontal = YY.s(10)),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                                ) {
                                    Box {
                                        SourceTile(p.key, 18f)
                                        if (p.companionSharedKey != null || p.isFreeOnline || p == CloudVoice.Provider.Xiaomi || p == CloudVoice.Provider.Moss || p == CloudVoice.Provider.Gemini || p == CloudVoice.Provider.Azure || p == CloudVoice.Provider.Deepgram) {
                                            Box(Modifier.align(Alignment.TopEnd).offset(x = 1.5.dp, y = (-1.5).dp).size(5.dp).background(YY.c.ok, CircleShape))
                                        }
                                    }
                                    Text(
                                        p.title,
                                        style = YY.font(11.5f),
                                        color = YY.c.t1,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            if (pair.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }
            }
            Spacer(Modifier.height(YY.s(12)))
            YYGroup {
                row {
                    Row(
                        Modifier.fillMaxWidth().clickable { pick(CloudVoice.Provider.Local) }.padding(vertical = YY.s(8)),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                    ) {
                        SourceTile(CloudVoice.Provider.Local.key, 28f)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                            Text(t("自定义语音接口"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                            Text(t("GPT-SoVITS、Kokoro、Fish /v1/tts 或局域网 /v1/audio/speech"), style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(10)))
                    }
                }
            }
        }
    }
}

// MARK: One source's voices

/** 中文书 / 英文书 and a hint; the one reading, pinned; your line and every other voice as voice
 *  messages, which alone scroll; the box to send them another line. A cloud not connected yet is
 *  its key instead. */
@Composable
fun VoiceSourcePage(id: String, openSettings: () -> Unit) {
    val context = LocalContext.current
    val lib = app.yuyue.YuyueApp.instance.library
    val kokoroState = app.yuyue.speech.KokoroModel.state
    val neuTtsState = app.yuyue.speech.NeuTtsModel.state
    val miliState = app.yuyue.speech.MiliModel.state
    val pokkaStateKey = Triple(
        app.yuyue.speech.PokkaModel.miniState::class,
        app.yuyue.speech.PokkaModel.standardState::class,
        app.yuyue.speech.PokkaModel.preferredTier,
    )
    val p = cloud(id)
    var version by remember { mutableIntStateOf(0) }
    val setUp = remember(version) { p == null || p.isSetUp }
    if (!setUp && p != null) {
        YYPage { CloudKeyPanel(p) { version++ } }
        return
    }
    val scope = rememberCoroutineScope()
    val focus = ListeningFocus
    val chineseUi = L10n.chinese
    LaunchedEffect(chineseUi) { focus.syncDefaultBook() }
    val book = focus.book
    val chosenID by rememberPref(book.key, "")
    var voices by remember { mutableStateOf<List<BookVoice>?>(null) }
    var current by remember { mutableStateOf<BookVoice?>(null) }
    var draft by remember { mutableStateOf("") }
    var linesOpen by remember { mutableStateOf(false) }
    var pickerOpen by remember { mutableStateOf(false) }
    var resumeTick by remember { mutableIntStateOf(0) }
    val isFish = remember(id, version) { p != null && CloudVoice.isFishProvider(p) }
    var fishSearchText by remember(id) { mutableStateOf("") }
    var fishActiveQuery by remember(id) { mutableStateOf<String?>(null) }
    var fishSearchResults by remember(id) { mutableStateOf<List<CloudVoice>>(emptyList()) }
    var fishSearchPage by remember(id) { mutableIntStateOf(0) }
    var fishSearchTotal by remember(id) { mutableIntStateOf(0) }
    var fishSearchHasMore by remember(id) { mutableStateOf(false) }
    var fishSearching by remember(id) { mutableStateOf(false) }
    var fishSearchError by remember(id) { mutableStateOf<String?>(null) }
    var fishLoadingMore by remember(id) { mutableStateOf(false) }
    var fishLoadMoreError by remember(id) { mutableStateOf<String?>(null) }
    var fishAddOpen by remember(id) { mutableStateOf(false) }
    var fishRefInput by remember(id) { mutableStateOf("") }
    var fishRefName by remember(id) { mutableStateOf("") }
    var fishAddingRef by remember(id) { mutableStateOf(false) }
    var fishAddError by remember(id) { mutableStateOf<String?>(null) }
    var fishAddStatus by remember(id) { mutableStateOf<String?>(null) }

    fun runFishSearch(query: String, page: Int, append: Boolean) {
        val fp = p ?: return
        val trimmed = query.trim()
        if (trimmed.isEmpty() || fishSearching) return
        fishActiveQuery = trimmed
        fishSearching = true
        fishSearchError = null
        if (!append) {
            fishSearchResults = emptyList()
            fishSearchPage = 0
            fishSearchTotal = 0
            fishSearchHasMore = false
        }
        scope.launch {
            val res = runCatching { CloudVoice.searchFishVoices(fp, trimmed, page) }
            if (fishActiveQuery != trimmed) return@launch
            res.onSuccess { r ->
                fishSearchResults = if (append) {
                    val seen = fishSearchResults.mapTo(HashSet()) { it.id }
                    fishSearchResults + r.voices.filter { seen.add(it.id) }
                } else {
                    r.voices
                }
                fishSearchPage = r.pageNumber
                fishSearchTotal = if (r.total > 0) r.total else fishSearchResults.size
                fishSearchHasMore = r.hasMore
                fishSearching = false
            }.onFailure { e ->
                fishSearching = false
                fishSearchError = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("搜索音色失败，请检查网络后重试")
            }
        }
    }

    fun submitFishRef() {
        val fp = p ?: return
        val raw = fishRefInput.trim()
        if (raw.isEmpty() || fishAddingRef) return
        fishAddingRef = true
        fishAddError = null
        fishAddStatus = null
        val customName = fishRefName
        scope.launch {
            val res = runCatching { CloudVoice.addCustomFishVoice(fp, raw, customName) }
            fishAddingRef = false
            res.onSuccess { added ->
                fishRefInput = ""
                fishRefName = ""
                fishAddStatus = t("已添加「%@」", added.name)
                fishActiveQuery = null
                version++
            }.onFailure { e ->
                fishAddError = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("添加音色失败，请重试")
            }
        }
    }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    androidx.compose.runtime.DisposableEffect(lifecycle) {
        var sawFirstResume = false
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                if (sawFirstResume) resumeTick++ else sawFirstResume = true
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(book, chosenID, version, resumeTick, kokoroState::class, neuTtsState::class, miliState::class, pokkaStateKey) {
        val loaded = withContext(Dispatchers.IO) {
            if (resumeTick > 0) SystemVoice.Engine.refresh(context) else SystemVoice.Engine.init(context)
            val all = Voices.all(book.tag)
            val filtered = all.filter { sourceOf(it) == id }
            val active = (if (chosenID.isNotEmpty()) Voices.find(chosenID)?.takeIf { it.speaks(book.tag) } else null) ?: Voices.best(book.tag)
            val names = all.associate { it.id to it.name }
            Triple(filtered, active, names)
        }
        voices = loaded.first
        current = loaded.second
        SettingsLog.voiceNames += loaded.third
    }
    LaunchedEffect(book) {
        DailyQuote.ensureToday(book.tag) {
            !focus.hasCustomLine(book) && focus.playing == null
        }
    }
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { focus.stop() } }
    fun send(text: String) {
        if (text.isBlank()) return
        focus.stop()
        focus.lines[book] = text.trim()
        focus.heard.clear()
        draft = ""
        linesOpen = false
        current?.let { focus.listen(it, scope) }
    }
    fun pickDailyQuote(refreshIfActive: Boolean) {
        val wasDaily = !focus.hasCustomLine(book)
        focus.stop()
        focus.lines.remove(book)
        focus.heard.clear()
        linesOpen = false
        scope.launch {
            if (wasDaily && refreshIfActive) {
                DailyQuote.refresh(book.tag)
            }
            current?.let { focus.listen(it, scope) }
        }
    }
    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        Column(Modifier.fillMaxSize().padding(horizontal = YY.s(16))) {
            Row(
                Modifier.fillMaxWidth().padding(top = YY.s(4), bottom = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                BookSegments(book, Modifier.weight(1f)) { focus.selectBook(it); focus.listening = null; focus.stop() }
                if (id == POKKA || id == NEURAL) {
                    Text(
                        t("克隆声音"),
                        style = YY.font(10.5f, FontWeight.Medium),
                        color = YY.tint.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { focus.stop(); pickerOpen = true }
                            .padding(horizontal = YY.s(6), vertical = YY.s(2)),
                    )
                }
            }
            if (id == MILI) {
                MiliVoiceSourceBanner(
                    dataDir = lib.dataDir,
                    book = book,
                    current = current,
                    voices = voices,
                    onSwitched = { version++ },
                )
            } else if (id == POKKA) {
                PokkaVoiceSourceBanner(
                    dataDir = lib.dataDir,
                    book = book,
                    current = current,
                    voices = voices,
                    onSwitched = { version++ },
                )
            } else if (id == NEUTTS) {
                NeuTtsVoiceSourceBanner(
                    dataDir = lib.dataDir,
                    book = book,
                    current = current,
                    voices = voices,
                    onSwitched = { version++ },
                )
            } else if (id == NEURAL) {
                if (app.yuyue.speech.KokoroModel.deviceUnsupported) {
                    Text(t("当前设备内存不足，可使用「百度在线语音（免密钥）」"), style = YY.font(10.5f), color = YY.c.t3, modifier = Modifier.padding(bottom = YY.s(6)))
                } else if (!app.yuyue.speech.KokoroModel.installed(lib.dataDir)) {
                    Box(Modifier.padding(bottom = YY.s(8))) {
                        app.yuyue.reader.PrepareBetterVoiceRow(lib.core, lib.dataDir, book.tag)
                    }
                } else {
                    val cur = current
                    val defaultOffline = remember(voices, book) {
                        Voices.defaultNarrator(book.tag) ?: voices?.firstOrNull()
                    }
                    if (cur != null && sourceOf(cur) != NEURAL && defaultOffline != null) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(bottom = YY.s(8))
                                .clip(RoundedCornerShape(10.dp))
                                .background(YY.c.card)
                                .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                .padding(horizontal = 11.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                t("离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(cur))),
                                style = YY.font(11f),
                                color = YY.c.t2,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                t("立即切换"),
                                style = YY.font(11.5f, FontWeight.SemiBold),
                                color = YY.tint.accent,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .clickable {
                                        focus.pick(defaultOffline)
                                        version++
                                    }
                                    .padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                        }
                    }
                }
            } else if (id == SYSTEM) {
                Row(
                    Modifier.fillMaxWidth().padding(bottom = YY.s(6)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                ) {
                    Text(
                        t("直接调用本机当前系统语音引擎（支持系统自带与第三方语音引擎）"),
                        style = YY.font(10f),
                        color = YY.c.t3,
                        maxLines = 2,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        t("系统设置"),
                        style = YY.font(10.5f, FontWeight.Medium),
                        color = YY.tint.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { SystemVoice.Engine.openTtsSettings(context) }
                            .padding(horizontal = YY.s(6), vertical = YY.s(2)),
                    )
                }
            }
            val others = voices.orEmpty().filter { it.id != current?.id }
            current?.let { PinnedVoice(it, book, elsewhere = sourceOf(it) != id, scope) }
            val customLine = focus.lines[book]
            if (customLine != null) {
                YourLine(customLine, Modifier.padding(top = YY.s(10), bottom = YY.s(4)))
            } else {
                DailyQuoteCard(
                    quote = DailyQuote.current(book.tag),
                    refreshing = DailyQuote.refreshing,
                    onRefresh = {
                        scope.launch {
                            focus.stop()
                            focus.heard.clear()
                            DailyQuote.refresh(book.tag)
                        }
                    },
                    modifier = Modifier.padding(top = YY.s(10), bottom = YY.s(4)),
                )
            }
            if (isFish && p != null) {
                Column(Modifier.fillMaxWidth().padding(top = YY.s(4), bottom = YY.s(6)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                        Row(
                            Modifier
                                .weight(1f)
                                .height(YY.s(32))
                                .clip(RoundedCornerShape(YY.s(9)))
                                .background(YY.c.card)
                                .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(9)))
                                .padding(horizontal = YY.s(9)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                        ) {
                            Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(13)))
                            Box(Modifier.weight(1f)) {
                                BasicTextField(
                                    value = fishSearchText,
                                    onValueChange = { fishSearchText = it },
                                    singleLine = true,
                                    textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                                    cursorBrush = SolidColor(YY.tint.accent),
                                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                                    keyboardActions = KeyboardActions(onSearch = { runFishSearch(fishSearchText, 1, false) }),
                                    decorationBox = { inner ->
                                        if (fishSearchText.isEmpty()) Text(t("搜索 Fish 社区音色…"), style = YY.font(11.5f), color = YY.c.t3, maxLines = 1)
                                        inner()
                                    },
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            if (fishSearchText.isNotEmpty() || fishActiveQuery != null) {
                                Icon(
                                    Icons.xmarkCircleFill,
                                    contentDescription = t("清空搜索"),
                                    tint = YY.c.t3,
                                    modifier = Modifier.size(YY.s(14)).clickable {
                                        fishSearchText = ""
                                        fishActiveQuery = null
                                        fishSearchResults = emptyList()
                                        fishSearchError = null
                                        fishSearchHasMore = false
                                    },
                                )
                            }
                            if (fishSearchText.trim().isNotEmpty()) {
                                if (fishSearching) {
                                    CircularProgressIndicator(Modifier.size(YY.s(12)), color = YY.c.t3, strokeWidth = 1.5.dp)
                                } else {
                                    Text(
                                        t("搜索"),
                                        style = YY.font(11f, FontWeight.SemiBold),
                                        color = YY.tint.accent,
                                        modifier = Modifier.clickable { runFishSearch(fishSearchText, 1, false) }.padding(horizontal = YY.s(2)),
                                    )
                                }
                            }
                        }
                        Row(
                            Modifier
                                .height(YY.s(32))
                                .clip(RoundedCornerShape(YY.s(9)))
                                .background(YY.c.card)
                                .border(0.5.dp, if (fishAddOpen) YY.c.t2.copy(alpha = 0.4f) else YY.c.line, RoundedCornerShape(YY.s(9)))
                                .clickable {
                                    fishAddOpen = !fishAddOpen
                                    fishAddError = null
                                    fishAddStatus = null
                                }
                                .padding(horizontal = YY.s(9)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(3)),
                        ) {
                            Icon(if (fishAddOpen) Icons.chevronUp else Icons.add, null, tint = if (fishAddOpen) YY.c.t1 else YY.c.t2, modifier = Modifier.size(YY.s(11)))
                            Text(t("音色 ID"), style = YY.font(11f, FontWeight.Medium), color = if (fishAddOpen) YY.c.t1 else YY.c.t2)
                        }
                    }

                    if (fishAddOpen) {
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(YY.s(10)))
                                .background(YY.c.card)
                                .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(10)))
                                .padding(YY.s(9)),
                            verticalArrangement = Arrangement.spacedBy(YY.s(6)),
                        ) {
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                                Box(
                                    Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(YY.s(7)))
                                        .background(YY.c.bg)
                                        .border(0.5.dp, if (fishAddError != null) YY.c.danger else YY.c.line, RoundedCornerShape(YY.s(7)))
                                        .padding(horizontal = YY.s(8), vertical = YY.s(6)),
                                ) {
                                    BasicTextField(
                                        value = fishRefInput,
                                        onValueChange = { fishRefInput = it },
                                        singleLine = true,
                                        textStyle = YY.font(11f).copy(color = YY.c.t1, fontFamily = FontFamily.Monospace),
                                        cursorBrush = SolidColor(YY.tint.accent),
                                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                        keyboardActions = KeyboardActions(onDone = { submitFishRef() }),
                                        decorationBox = { inner ->
                                            if (fishRefInput.isEmpty()) Text(t("粘贴音色 ID 或 fish.audio 音色链接"), style = YY.font(11f), color = YY.c.t3, maxLines = 1)
                                            inner()
                                        },
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }
                                Box(
                                    Modifier
                                        .clip(RoundedCornerShape(YY.s(7)))
                                        .background(YY.c.ok.copy(alpha = 0.12f))
                                        .clickable(enabled = !fishAddingRef && fishRefInput.trim().isNotEmpty()) { submitFishRef() }
                                        .padding(horizontal = YY.s(10), vertical = YY.s(6)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    if (fishAddingRef) {
                                        CircularProgressIndicator(Modifier.size(YY.s(12)), color = YY.c.ok, strokeWidth = 1.5.dp)
                                    } else {
                                        Text(t("添加"), style = YY.font(11f, FontWeight.SemiBold), color = YY.c.ok)
                                    }
                                }
                            }
                            Box(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(YY.s(7)))
                                    .background(YY.c.bg)
                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(7)))
                                    .padding(horizontal = YY.s(8), vertical = YY.s(6)),
                            ) {
                                BasicTextField(
                                    value = fishRefName,
                                    onValueChange = { fishRefName = it },
                                    singleLine = true,
                                    textStyle = YY.font(11f).copy(color = YY.c.t1),
                                    cursorBrush = SolidColor(YY.tint.accent),
                                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                    keyboardActions = KeyboardActions(onDone = { submitFishRef() }),
                                    decorationBox = { inner ->
                                        if (fishRefName.isEmpty()) Text(t("音色名称（可选，留空自动识别）"), style = YY.font(11f), color = YY.c.t3, maxLines = 1)
                                        inner()
                                    },
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            if (fishAddError != null) {
                                Text(fishAddError!!, style = YY.font(10f), color = YY.c.danger)
                            } else if (fishAddStatus != null) {
                                Text(fishAddStatus!!, style = YY.font(10f), color = YY.c.ok)
                            }
                        }
                    }
                }
            }
            val fishMeta = remember(id, version, voices?.size) { if (isFish && p != null) CloudVoice.fishCatalogMeta(p) else null }
            LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
                val activeQ = if (isFish) fishActiveQuery else null
                if (activeQ != null && p != null) {
                    item {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = YY.s(4)),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                if (fishSearchTotal > 0) t("搜索「%@」· 共 %lld 个", activeQ, fishSearchTotal) else t("搜索「%@」", activeQ),
                                style = YY.font(10.5f),
                                color = YY.c.t3,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                t("返回全部"),
                                style = YY.font(10.5f, FontWeight.Medium),
                                color = YY.c.t2,
                                modifier = Modifier.clickable {
                                    fishSearchText = ""
                                    fishActiveQuery = null
                                    fishSearchResults = emptyList()
                                    fishSearchError = null
                                    fishSearchHasMore = false
                                }.padding(start = YY.s(8), top = YY.s(2), bottom = YY.s(2)),
                            )
                        }
                    }
                    when {
                        fishSearching && fishSearchResults.isEmpty() -> item {
                            Box(Modifier.fillMaxWidth().padding(YY.s(20)), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(YY.s(16)), color = YY.c.t3, strokeWidth = 1.5.dp)
                            }
                        }
                        fishSearchError != null && fishSearchResults.isEmpty() -> item {
                            Column(Modifier.fillMaxWidth().padding(vertical = YY.s(14)), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                                Text(fishSearchError!!, style = YY.font(10.5f), color = YY.c.danger, textAlign = TextAlign.Center)
                                Text(t("重试"), style = YY.font(11f, FontWeight.SemiBold), color = YY.tint.accent, modifier = Modifier.clickable { runFishSearch(activeQ, 1, false) }.padding(YY.s(4)))
                            }
                        }
                        fishSearchResults.isEmpty() -> item {
                            Text(t("未找到匹配的 Fish 音色，也可点击上方「+ 音色 ID」直接粘贴音色 ID"), style = YY.font(10.5f), color = YY.c.t3, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = YY.s(14)))
                        }
                        else -> {
                            items(fishSearchResults, key = { "search:${it.id}" }) { v -> VoiceMessage(v, book, scope) }
                            if (fishSearchError != null) {
                                item {
                                    Text(fishSearchError!!, style = YY.font(10f), color = YY.c.danger, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = YY.s(6)))
                                }
                            }
                            if (fishSearchHasMore) {
                                item {
                                    Box(Modifier.fillMaxWidth().padding(vertical = YY.s(10)), contentAlignment = Alignment.Center) {
                                        Row(
                                            Modifier
                                                .clip(RoundedCornerShape(YY.s(16)))
                                                .background(YY.c.card)
                                                .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(16)))
                                                .clickable(enabled = !fishSearching) { runFishSearch(activeQ, fishSearchPage + 1, true) }
                                                .padding(horizontal = YY.s(14), vertical = YY.s(7)),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                                        ) {
                                            if (fishSearching) CircularProgressIndicator(Modifier.size(YY.s(12)), color = YY.c.t3, strokeWidth = 1.5.dp)
                                            else Icon(Icons.arrowDownCircle, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                                            Text(t("加载更多搜索结果"), style = YY.font(11f, FontWeight.Medium), color = YY.c.t1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    val list = voices
                    if (list == null) item { Box(Modifier.fillMaxWidth().padding(YY.s(20)), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(YY.s(16)), color = YY.c.t3, strokeWidth = 1.5.dp) } }
                    else if (others.isEmpty()) item {
                        Text(t("%@ 没有别的%@声音了", voiceSourceTitle(id), book.title), style = YY.font(10.5f), color = YY.c.t3, textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth().padding(top = YY.s(14)))
                    } else {
                        item { DayLine(t("%lld 位", others.size)) }
                        items(others, key = { it.id }) { v -> VoiceMessage(v, book, scope) }
                    }
                    if (isFish && p != null && fishMeta != null) {
                        if (fishMeta.hasMore) {
                            item {
                                Column(Modifier.fillMaxWidth().padding(vertical = YY.s(10)), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                                    Row(
                                        Modifier
                                            .clip(RoundedCornerShape(YY.s(16)))
                                            .background(YY.c.card)
                                            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(16)))
                                            .clickable(enabled = !fishLoadingMore) {
                                                fishLoadingMore = true
                                                fishLoadMoreError = null
                                                scope.launch {
                                                    val res = runCatching { CloudVoice.loadMoreFishVoices(p) }
                                                    fishLoadingMore = false
                                                    res.onSuccess { version++ }
                                                        .onFailure { e -> fishLoadMoreError = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("加载失败，请检查网络后重试") }
                                                }
                                            }
                                            .padding(horizontal = YY.s(14), vertical = YY.s(7)),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                                    ) {
                                        if (fishLoadingMore) CircularProgressIndicator(Modifier.size(YY.s(12)), color = YY.c.t3, strokeWidth = 1.5.dp)
                                        else Icon(Icons.arrowDownCircle, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                                        Text(t("加载更多社区音色"), style = YY.font(11f, FontWeight.Medium), color = YY.c.t1)
                                        val loadedCount = voices?.size ?: 0
                                        Text(
                                            if (fishMeta.total > 0) "· $loadedCount / ${fishMeta.total}" else t("· 第 %lld 页", fishMeta.pageNumber + 1),
                                            style = YY.font(10f),
                                            color = YY.c.t3,
                                        )
                                    }
                                    if (fishLoadMoreError != null) {
                                        Text(fishLoadMoreError!!, style = YY.font(10f), color = YY.c.danger, textAlign = TextAlign.Center)
                                    }
                                }
                            }
                        } else if (fishMeta.total > 0) {
                            item {
                                Text(
                                    t("已加载全部 %lld 个社区音色", fishMeta.total),
                                    style = YY.font(10f),
                                    color = YY.c.t3,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(10)),
                                )
                            }
                        }
                    }
                }
                if (id == SYSTEM) item {
                    Text(t("可在系统「文字转语音」设置切换或下载更多语音引擎，返回后自动生效。"), style = YY.font(10f), color = YY.c.t3, textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(14)))
                }
            }
            Composer(book, draft, { draft = it.take(120) }, linesOpen, { linesOpen = it }, ::send, Modifier.padding(top = YY.s(8), bottom = YY.s(10) + app.yuyue.LocalTabBarHeight.current))
        }
        if (linesOpen) Box(Modifier.fillMaxSize().clickable(indication = null, interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }) { linesOpen = false })
        // The ready lines grow out of the composer's corner, as the shelf's popups do.
        androidx.compose.animation.AnimatedVisibility(
            linesOpen, Modifier.align(Alignment.BottomStart).padding(start = YY.s(16), end = YY.s(16), bottom = YY.s(64) + app.yuyue.LocalTabBarHeight.current),
            enter = androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.quick()) + androidx.compose.animation.scaleIn(app.yuyue.design.YYMotion.quick(), initialScale = 0.92f, transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0f, 1f)),
            exit = androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit()) + androidx.compose.animation.scaleOut(app.yuyue.design.YYMotion.exit(), targetScale = 0.92f, transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0f, 1f)),
        ) {
            QuickLines(book, Modifier, useDaily = { pickDailyQuote(refreshIfActive = true) }, send = ::send, fill = { draft = it; linesOpen = false })
        }
        if (pickerOpen) {
            app.yuyue.reader.VoicePickerSheet(
                core = lib.core,
                dataDir = lib.dataDir,
                bookID = null,
                bookTitle = null,
                language = book.tag,
                selectedId = current?.id,
                nextBookSentence = focus.line(book),
                onSelect = { v -> focus.pick(v); version++ },
                dismiss = { pickerOpen = false; version++ },
            )
        }
    }
}

/** Adaptive book-language segmented bar: fits as many languages as the available width allows in
 *  one unified inset track, tucking only overflow languages into an in-track `+N ▾` menu. */
@Composable
private fun BookSegments(selection: VoiceBook, modifier: Modifier = Modifier, choose: (VoiceBook) -> Unit) {
    val extraRaw by rememberPref(VoiceBook.EXTRA_LANGS_KEY, "")
    val ordered = remember(extraRaw) { VoiceBook.orderedForPicker(extraRaw) }
    var menuOpen by remember { mutableStateOf(false) }

    fun tabWidthEstimateDp(b: VoiceBook): Float =
        if (L10n.chinese) 56f else (b.title.length * 6.8f + 20f).coerceAtLeast(58f)

    BoxWithConstraints(modifier = modifier) {
        val availDp = maxWidth.value
        val trackPadDp = 5f
        val overflowChipDp = 48f
        val totalAllDp = trackPadDp + ordered.sumOf { tabWidthEstimateDp(it).toDouble() }.toFloat() + (ordered.size - 1) * 2f

        val visibleCount = if (totalAllDp <= availDp) {
            ordered.size
        } else {
            var used = trackPadDp + overflowChipDp + 6f
            var count = 0
            for (b in ordered) {
                val w = tabWidthEstimateDp(b) + 2f
                if (used + w <= availDp) {
                    used += w
                    count++
                } else {
                    break
                }
            }
            count
        }

        if (visibleCount < 2) {
            // Ultra-narrow fallback: single crisp paper dropdown pill.
            Box {
                Row(
                    Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(8.dp))
                        .clickable { menuOpen = true }
                        .padding(horizontal = YY.s(10), vertical = YY.s(5)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(5)),
                ) {
                    Text(selection.title, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1)
                    Icon(Icons.chevronUpDown, t("更多语种"), tint = YY.c.t3, modifier = Modifier.size(YY.s(10)))
                }
                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, containerColor = YY.c.card) {
                    for (lang in ordered) {
                        DropdownMenuItem(
                            text = {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(YY.s(8)), verticalAlignment = Alignment.CenterVertically) {
                                    Text(lang.title, style = YY.font(12f, if (lang == selection) FontWeight.SemiBold else FontWeight.Normal), color = YY.c.t1)
                                    Spacer(Modifier.weight(1f))
                                    Text(lang.nativeName, style = YY.font(11f), color = YY.c.t3)
                                }
                            },
                            onClick = {
                                menuOpen = false
                                VoiceBook.addExtraLanguage(lang)
                                choose(lang)
                            },
                        )
                    }
                }
            }
        } else {
            val visible = remember(ordered, selection, visibleCount) {
                if (visibleCount >= ordered.size) {
                    ordered
                } else {
                    val kept = ordered.take(visibleCount).toMutableList()
                    if (selection !in kept) kept[kept.lastIndex] = selection
                    kept
                }
            }
            val hidden = remember(ordered, visible) { ordered.filter { it !in visible } }

            Row(
                Modifier
                    .background(YY.c.inset, RoundedCornerShape(9.5.dp))
                    .padding(2.5.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                for (b in visible) {
                    val on = b == selection
                    Text(
                        b.title,
                        style = YY.font(11.5f, if (on) FontWeight.SemiBold else FontWeight.Normal),
                        color = if (on) YY.c.t1 else YY.c.t2,
                        maxLines = 1,
                        modifier = Modifier
                            .then(
                                if (on) Modifier.shadow(1.dp, RoundedCornerShape(7.dp)).background(YY.c.card, RoundedCornerShape(7.dp))
                                else Modifier.clip(RoundedCornerShape(7.dp))
                            )
                            .clickable {
                                VoiceBook.addExtraLanguage(b)
                                choose(b)
                            }
                            .padding(horizontal = YY.s(9), vertical = YY.s(4.5f)),
                    )
                }
                if (hidden.isNotEmpty()) {
                    Box(Modifier.width(1.dp).height(11.dp).background(YY.c.line))
                    Box {
                        Row(
                            Modifier
                                .clip(RoundedCornerShape(7.dp))
                                .clickable { menuOpen = true }
                                .padding(horizontal = YY.s(7), vertical = YY.s(4.5f)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text("+${hidden.size}", style = YY.font(10.5f, FontWeight.Medium, tnum = true), color = YY.c.t2, maxLines = 1)
                            Icon(Icons.chevronDown, t("更多语种"), tint = YY.c.t2, modifier = Modifier.size(YY.s(9.5f)))
                        }
                        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, containerColor = YY.c.card) {
                            for (lang in hidden) {
                                DropdownMenuItem(
                                    text = {
                                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(YY.s(8)), verticalAlignment = Alignment.CenterVertically) {
                                            Text(lang.title, style = YY.font(12f), color = YY.c.t1)
                                            Spacer(Modifier.weight(1f))
                                            Text(lang.nativeName, style = YY.font(11f), color = YY.c.t3)
                                        }
                                    },
                                    onClick = {
                                        menuOpen = false
                                        VoiceBook.addExtraLanguage(lang)
                                        choose(lang)
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/** A line across, words in the middle: as a chat's date. */
@Composable
private fun DayLine(title: String) {
    Row(Modifier.fillMaxWidth().padding(top = YY.s(12), bottom = YY.s(4)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
        Box(Modifier.weight(1f).height(0.5.dp).background(YY.c.line))
        Text(title, style = YY.font(10f), color = YY.c.t3)
        Box(Modifier.weight(1f).height(0.5.dp).background(YY.c.line))
    }
}

/** Default trial line before you type your own: a quiet literary card (no fake "我" avatar), tappable to swap. */
@Composable
private fun DailyQuoteCard(
    quote: DailyQuote.Entry,
    refreshing: Boolean,
    onRefresh: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var spinCount by remember { mutableIntStateOf(0) }
    val spinDeg by androidx.compose.animation.core.animateFloatAsState(
        targetValue = spinCount * 180f,
        animationSpec = app.yuyue.design.YYMotion.standard(),
        label = "quoteSpin",
    )
    Column(
        modifier
            .fillMaxWidth()
            .shadow(0.5.dp, RoundedCornerShape(YY.s(12)))
            .clip(RoundedCornerShape(YY.s(12)))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(12)))
            .pressable(label = t("换一句"), enabled = !refreshing, scale = 0.985f) {
                spinCount++
                onRefresh()
            }
            .padding(horizontal = YY.s(12), vertical = YY.s(9)),
        verticalArrangement = Arrangement.spacedBy(YY.s(5)),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(5)),
        ) {
            Icon(Icons.quote, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
            Text(t("每日一言"), style = YY.font(10f, FontWeight.SemiBold), color = YY.c.t2)
            if (quote.source.isNotEmpty()) {
                Text(
                    "· ${quote.source}",
                    style = YY.font(10f),
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(3)),
            ) {
                Icon(
                    Icons.clockwise,
                    null,
                    tint = YY.c.t3,
                    modifier = Modifier
                        .size(YY.s(10.5f))
                        .graphicsLayer { rotationZ = spinDeg },
                )
                Text(t("换一句"), style = YY.font(10f, FontWeight.Medium), color = YY.c.t3)
            }
        }
        val reduceMotion = app.yuyue.design.YYMotion.isReduceMotion()
        androidx.compose.animation.AnimatedContent(
            targetState = quote.text,
            transitionSpec = { app.yuyue.design.YYMotion.swap(reduceMotion) },
            label = "dailyQuoteText",
        ) { line ->
            Text(
                line,
                fontFamily = FontFamily.Serif,
                fontSize = YY.sp(12.5f),
                lineHeight = YY.sp(19f),
                color = YY.c.t1,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/** What every voice says back: your line, as your own dark bubble on the right, 我 beside it. */
@Composable
private fun YourLine(text: String, modifier: Modifier) {
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(YY.s(8), Alignment.End), verticalAlignment = Alignment.Top) {
        Text(text, fontFamily = FontFamily.Serif, fontSize = YY.sp(12.5f), lineHeight = YY.sp(19f), color = YY.c.card,
            modifier = Modifier.padding(start = YY.s(20)).widthIn(max = YY.s(240)).background(YY.c.t1, RoundedCornerShape(YY.s(14))).padding(horizontal = YY.s(13), vertical = YY.s(9)))
        Box(Modifier.size(YY.s(32)).background(YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
            Text(t("我"), style = YY.font(12f, FontWeight.SemiBold), color = YY.c.t2)
        }
    }
}

/** A voice's own colours: a pale ground and a dark letter, picked from its id so it keeps them. */
private val voiceColors = listOf(
    Color(0xFFEBDDC8) to Color(0xFF6B4E33), Color(0xFFDCE5DB) to Color(0xFF34503F), Color(0xFFF2E6BF) to Color(0xFF6E5A1E),
    Color(0xFFDEDAEA) to Color(0xFF3E3A5A), Color(0xFFEDD2C3) to Color(0xFF7A3A24), Color(0xFFD6DCE4) to Color(0xFF2F3A4A),
    Color(0xFFDDD9D2) to Color(0xFF3C3A36), Color(0xFFF6DDD3) to Color(0xFF8B3B2A),
)

private fun colorsOf(id: String): Pair<Color, Color> {
    var n = 7u
    for (c in id) n = n * 31u + c.code.toUInt()
    return voiceColors[(n % voiceColors.size.toUInt()).toInt()]
}

/** A system voice's letter (声音 A → A); others, their name's first. */
private fun initial(v: BookVoice) = (if (v is SystemVoice) v.name.substringAfterLast(' ') else v.name).take(1).ifEmpty { "?" }

/** Its letter on its own colour; pinned, a little pin at its foot. */
@Composable
private fun VoiceAvatar(v: BookVoice, size: Float = 32f, pinned: Boolean = false) {
    val (ground, ink) = colorsOf(v.id)
    val latin = initial(v).first().code < 128
    Box {
        val avatarBorder = if (YY.dark) Color.White.copy(alpha = 0.08f) else Color.Black.copy(alpha = 0.06f)
        Box(Modifier.size(YY.s(size)).background(ground, CircleShape).border(0.5.dp, avatarBorder, CircleShape), contentAlignment = Alignment.Center) {
            Text(initial(v), fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold, fontSize = YY.sp(size * (if (latin) 0.44f else 0.42f)), color = ink)
        }
        if (pinned) Box(
            Modifier.align(Alignment.BottomEnd).offset(x = 4.dp, y = 4.dp).size(YY.s(14)).shadow(1.dp, CircleShape).background(YY.c.card, CircleShape),
            contentAlignment = Alignment.Center,
        ) { Icon(Icons.pin, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(8))) }
    }
}

/** Bar heights for a voice, the same every time. */
private fun waveHeights(seed: String, bars: Int, tallest: Float): List<Float> {
    var x = seed.fold(17L) { a, c -> (a * 31 + c.code) % 233_280 }
    return (0 until bars).map { i ->
        x = (x * 9301 + 49297) % 233_280
        val k = sin(PI * (i + 0.5) / bars).pow(0.5) * (0.3 + 0.7 * x / 233_280.0)
        max(3f, (tallest * k).toFloat())
    }
}

/** A voice message: ▶, a little wave, the seconds; its bars darken as it plays. Dark for the one reading. */
@Composable
private fun VoiceBubble(v: BookVoice, book: VoiceBook, scope: kotlinx.coroutines.CoroutineScope, dark: Boolean = false, height: Float = 34f, widest: Float = 180f, lifted: Boolean = false) {
    val focus = ListeningFocus
    val text = focus.line(book)
    val secs = focus.seconds(text)
    val playing = focus.playing == v.id
    val bars = min(20, min(8 + secs * 2, max(4, ((widest - 94) / 4).toInt())))
    var now by remember { mutableStateOf(0L) }
    LaunchedEffect(playing, focus.startedAt) { while (playing) { now = System.currentTimeMillis(); delay(50) } }
    val heard = if (playing && focus.startedAt > 0) ((now - focus.startedAt).toFloat() / focus.lasts).coerceIn(0f, 1f) else 0f
    val ink = if (dark) YY.c.card.copy(alpha = 0.5f) else YY.c.t3.copy(alpha = 0.6f)
    val playedInk = if (dark) YY.c.card else YY.c.t1
    Row(
        Modifier.width(YY.s(min(widest, 66f + bars * 4 + 28))).heightIn(min = YY.s(height))
            .then(if (dark) Modifier else Modifier.shadow(0.5.dp, RoundedCornerShape(YY.s(14))))
            .clip(RoundedCornerShape(YY.s(14))).background(if (dark) YY.c.t1 else YY.c.card)
            .border(0.5.dp, if (dark) Color.Transparent else if (lifted) YY.c.t3 else YY.c.line, RoundedCornerShape(YY.s(14)))
            .clickable { focus.listen(v, scope) }.padding(start = YY.s(5), end = YY.s(11), top = YY.s(4), bottom = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(7)),
    ) {
        Box(Modifier.size(YY.s(22)).background(if (dark) Color.White.copy(alpha = 0.16f) else YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
            if (playing && focus.startedAt == 0L) CircularProgressIndicator(Modifier.size(YY.s(10)), color = if (dark) YY.c.card else YY.c.t1, strokeWidth = 1.2.dp)
            else Icon(if (playing) Icons.pause else Icons.play, null, tint = if (dark) YY.c.card else YY.c.t1, modifier = Modifier.size(YY.s(11)))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically, modifier = Modifier.weight(1f)) {
            waveHeights(v.id, bars, 13f).forEachIndexed { i, h ->
                Box(Modifier.width(2.dp).height(h.dp).background(if (i < (heard * bars).toInt()) playedInk else ink, RoundedCornerShape(1.dp)))
            }
        }
        Text("$secs″", style = YY.font(10.5f, tnum = true), color = if (dark) YY.c.card.copy(alpha = 0.6f) else YY.c.t3)
    }
}

/** 选择: white, a hairline, a pin; once chosen, green ✓ 已选择. */
@Composable
private fun ChooseButton(chosen: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.heightIn(min = YY.s(26)).clip(RoundedCornerShape(50)).background(if (chosen) YY.c.ok.copy(alpha = 0.11f) else YY.c.card)
            .border(0.5.dp, if (chosen) Color.Transparent else YY.c.line, RoundedCornerShape(50))
            .clickable(enabled = !chosen, onClick = onClick).padding(start = YY.s(9), end = YY.s(11), top = YY.s(4), bottom = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
    ) {
        Icon(if (chosen) Icons.check else Icons.pin, null, tint = if (chosen) YY.c.ok else YY.c.t1, modifier = Modifier.size(YY.s(11)))
        Text(if (chosen) t("已选择") else t("选择"), style = YY.font(11f, if (chosen) FontWeight.SemiBold else FontWeight.Medium), color = if (chosen) YY.c.ok else YY.c.t1)
    }
}

/** One voice in the list: its letter and bubble on one line, its name above; a red dot until heard;
 *  选择 beside the bubble once it has been tapped. */
@Composable
private fun VoiceMessage(v: BookVoice, book: VoiceBook, scope: kotlinx.coroutines.CoroutineScope) {
    val focus = ListeningFocus
    val open = focus.listening == v.id
    Row(
        Modifier.fillMaxWidth().clickable(indication = null, interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }) { focus.listen(v, scope) }
            .padding(vertical = YY.s(7)),
        verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        VoiceAvatar(v)
        Column(verticalArrangement = Arrangement.spacedBy(YY.s(4))) {
            Row(horizontalArrangement = Arrangement.spacedBy(YY.s(6)), verticalAlignment = Alignment.CenterVertically) {
                Text(v.name, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                if (v is SystemVoice) {
                    val sysTag = listOfNotNull(v.qualityName, if (v.isOffline) null else t("联网")).joinToString(" · ")
                    if (sysTag.isNotEmpty()) {
                        Text(sysTag, style = YY.font(10f), color = YY.c.t3, maxLines = 1)
                    }
                } else if (v is app.yuyue.speech.PokkaVoice && v.summaryLine.isNotEmpty()) {
                    Text(v.summaryLine, style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else if (v is app.yuyue.speech.NeuTtsVoice && v.summaryLine.isNotEmpty()) {
                    Text(v.summaryLine, style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else if (v is app.yuyue.speech.KokoroVoice) {
                    Text(v.summaryLine, style = YY.font(10f), color = YY.c.t3, maxLines = 1)
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                VoiceBubble(v, book, scope, lifted = open)
                if (v.id !in focus.heard) Box(Modifier.size(6.dp).background(Color(0xFFE5483B), CircleShape))
                if (open) ChooseButton(false) { focus.pick(v) }
            }
            if (focus.failedId == v.id) {
                Text(
                    focus.failedMessage ?: t("试听暂不可用，请检查网络或稍后再试"),
                    style = YY.font(10f),
                    color = YY.c.danger,
                    maxLines = 2,
                )
            }
        }
    }
}

/** The one reading this kind of book, pinned on top: a card of its own colour. */
@Composable
private fun PinnedVoice(v: BookVoice, book: VoiceBook, elsewhere: Boolean, scope: kotlinx.coroutines.CoroutineScope) {
    val focus = ListeningFocus
    val (ground, ink) = colorsOf(v.id)
    val pinTint = if (YY.dark) YY.c.t2 else ink
    Column(
        Modifier.fillMaxWidth().heightIn(min = YY.s(44)).shadow(6.dp, RoundedCornerShape(YY.s(14)), ambientColor = Color(0x22332E29), spotColor = Color(0x33332E29))
            .clip(RoundedCornerShape(YY.s(14))).background(YY.c.card).background(if (YY.dark) ground.copy(alpha = 0.12f) else ground.copy(alpha = 0.34f))
            .border(0.5.dp, if (YY.dark) YY.c.line else ink.copy(alpha = 0.16f), RoundedCornerShape(YY.s(14)))
            .padding(horizontal = YY.s(10), vertical = YY.s(7)),
        verticalArrangement = Arrangement.spacedBy(YY.s(5)),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
        ) {
            VoiceAvatar(v, 28f, pinned = true)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                // A system voice's name leads with its language; pinned on a narrow row, only 声音 A.
                Text(
                    if (v is SystemVoice) v.name.substringAfterLast(" · ") else v.name,
                    style = YY.font(11.5f, FontWeight.SemiBold),
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (elsewhere) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(3)),
                    ) {
                        Icon(Icons.pin, t("念你的%@", book.title), tint = pinTint, modifier = Modifier.size(YY.s(9.5f)))
                        Text(
                            voiceSourceTitle(sourceOf(v)),
                            style = YY.font(9.5f, FontWeight.Medium),
                            color = pinTint,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
            VoiceBubble(v, book, scope, dark = true, height = 30f, widest = 108f)
            if (!elsewhere) {
                Icon(Icons.pin, t("念你的%@", book.title), tint = pinTint, modifier = Modifier.size(YY.s(14)))
            }
        }
        if (focus.failedId == v.id) {
            Text(
                focus.failedMessage ?: t("试听暂不可用，请检查网络或稍后再试"),
                style = YY.font(10f),
                color = YY.c.danger,
                maxLines = 2,
            )
        }
    }
}

/** The box under the voices: “ for a ready line, what you type, how much of it, ↑ to send. */
@Composable
private fun Composer(book: VoiceBook, draft: String, change: (String) -> Unit, linesOpen: Boolean, openLines: (Boolean) -> Unit, send: (String) -> Unit, modifier: Modifier) {
    val ready = draft.isNotBlank()
    Row(
        modifier.fillMaxWidth().heightIn(min = maxOf(44.dp, YY.s(40))).shadow(1.dp, RoundedCornerShape(50)).clip(RoundedCornerShape(50)).background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(50)).padding(horizontal = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
    ) {
        Box(Modifier.size(38.dp).clip(CircleShape).clickable(onClickLabel = t("换一段示例")) { openLines(!linesOpen) }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(YY.s(28)).background(if (linesOpen) YY.c.inset else Color.Transparent, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.quote, t("换一段示例"), tint = if (linesOpen) YY.c.t1 else YY.c.t2, modifier = Modifier.size(YY.s(16)))
            }
        }
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (draft.isEmpty()) Text(t("输入任意文字进行试听对比"), style = YY.font(11f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            BasicTextField(draft, change, singleLine = true, textStyle = YY.font(12f).copy(color = YY.c.t1, fontFamily = FontFamily.Serif),
                cursorBrush = SolidColor(YY.tint.accent), keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { send(draft) }), modifier = Modifier.fillMaxWidth())
        }
        if (draft.isNotEmpty()) Text("${draft.length} / 120", style = YY.font(10f, tnum = true), color = YY.c.t3)
        Box(Modifier.size(38.dp).clip(CircleShape).clickable(enabled = ready, onClickLabel = t("应用到全部音色")) { send(draft) }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(YY.s(28)).alpha(if (ready) 1f else 0.25f).background(YY.c.t1, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.send, t("应用到全部音色"), tint = YY.c.card, modifier = Modifier.size(YY.s(14)))
            }
        }
    }
}

/** The ready lines, over the box: one sends it; 书里的一句 puts one in the box to change. */
@Composable
private fun QuickLines(book: VoiceBook, modifier: Modifier, useDaily: () -> Unit, send: (String) -> Unit, fill: (String) -> Unit) {
    val dailyLabel = t("每日一言")
    val usingDaily = !ListeningFocus.hasCustomLine(book)
    val daily = DailyQuote.current(book.tag)
    Column(
        modifier.fillMaxWidth().shadow(16.dp, RoundedCornerShape(YY.s(12)), ambientColor = Color(0x29282420), spotColor = Color(0x29282420))
            .clip(RoundedCornerShape(YY.s(12))).background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(12))).padding(YY.s(5)),
    ) {
        QuickLine(if (usingDaily) t("%@ · 正在用", dailyLabel) else dailyLabel, daily.text, onClick = useDaily)
        for ((name, line) in book.quickLines) {
            val using = ListeningFocus.hasCustomLine(book) && ListeningFocus.line(book) == line
            QuickLine(if (using) t("%@ · 正在用", name) else name, line) { send(line) }
        }
        if (book == VoiceBook.ZH || book == VoiceBook.EN) QuickLine(if (book == VoiceBook.ZH) t("书里的一句") else "From a book", if (book == VoiceBook.ZH) t("从《故乡》里随手取一句") else "A line from Pride and Prejudice") {
            fill(if (book == VoiceBook.ZH) "时候既然是深冬；渐近故乡时，天气又阴晦了。" else "It is a truth universally acknowledged.")
        }
    }
}

@Composable
private fun QuickLine(name: String, line: String, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(YY.s(8))).clickable(onClick = onClick).padding(horizontal = YY.s(10), vertical = YY.s(7)), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
        Text(name, style = YY.font(10.5f, FontWeight.Medium), color = YY.c.t3)
        Text(line, fontFamily = FontFamily.Serif, fontSize = YY.sp(12f), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

// MARK: Keys and connections

@Composable
private fun CloudKeyPanel(p: CloudVoice.Provider, connected: () -> Unit) {
    val context = LocalContext.current
    PanelHeader(p.title, p.blurb) { SourceTile(p.key, 34f) }
    KeyCard(p, connected = false, changed = connected)
    if (p.isLocal && !CloudVoice.isFishProvider(p)) {
        LocalAdvancedParamsCard(p, cloudMode = false) {}
    }
    Spacer(Modifier.height(YY.s(10)))
    YYGroup { row { LinkRow(if (p.isLocal) t("了解项目说明") else t("获取 API 密钥")) { openLink(context, p.keyPage) } } }
    YYNote(p.help + (if (p.isLocal) "" else t("API 密钥仅在本机加密保存，调用费用由服务商直接结算。")))
}

@Composable
fun VoiceSourceSettings(id: String, back: () -> Unit) {
    val context = LocalContext.current
    val lib = app.yuyue.YuyueApp.instance.library
    val p = cloud(id)
    val book = ListeningFocus.book
    val chosenID by rememberPref(book.key, "")
    val kokoroState = app.yuyue.speech.KokoroModel.state
    val neuTtsState = app.yuyue.speech.NeuTtsModel.state
    val miliState = app.yuyue.speech.MiliModel.state
    val pokkaStateKey = Triple(
        app.yuyue.speech.PokkaModel.miniState::class,
        app.yuyue.speech.PokkaModel.standardState::class,
        app.yuyue.speech.PokkaModel.preferredTier,
    )
    var count by remember { mutableIntStateOf(0) }
    var version by remember { mutableIntStateOf(0) }
    var current by remember { mutableStateOf<BookVoice?>(null) }
    var defaultOffline by remember { mutableStateOf<BookVoice?>(null) }
    var resumeTick by remember { mutableIntStateOf(0) }
    var engineLabel by remember { mutableStateOf<String?>(null) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    androidx.compose.runtime.DisposableEffect(lifecycle) {
        var sawFirstResume = false
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                if (sawFirstResume) resumeTick++ else sawFirstResume = true
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(id, book, chosenID, version, resumeTick, kokoroState::class, neuTtsState::class, miliState::class, pokkaStateKey) {
        if (id == SYSTEM) {
            val (c, label) = withContext(Dispatchers.IO) {
                if (resumeTick > 0) SystemVoice.Engine.refresh(context) else SystemVoice.Engine.init(context)
                SystemVoice.Engine.voices().size to SystemVoice.Engine.defaultEngineLabel()
            }
            count = c
            engineLabel = label
        } else if (id == MILI) {
            val loaded = withContext(Dispatchers.IO) {
                SystemVoice.Engine.init(context)
                val mili = app.yuyue.speech.MiliModel.voices(lib.dataDir)
                val cur = (if (chosenID.isNotEmpty()) Voices.find(chosenID)?.takeIf { it.speaks(book.tag) } else null) ?: Voices.best(book.tag)
                val def = app.yuyue.speech.MiliModel.defaultNarrator(lib.dataDir, book.tag) ?: mili.firstOrNull { it.speaks(book.tag) } ?: mili.firstOrNull()
                Triple(mili.size, cur, def)
            }
            count = loaded.first
            current = loaded.second
            defaultOffline = loaded.third
        } else if (id == POKKA) {
            val loaded = withContext(Dispatchers.IO) {
                SystemVoice.Engine.init(context)
                val pokka = app.yuyue.speech.PokkaModel.voices(lib.dataDir)
                val cur = (if (chosenID.isNotEmpty()) Voices.find(chosenID)?.takeIf { it.speaks(book.tag) } else null) ?: Voices.best(book.tag)
                val def = app.yuyue.speech.PokkaModel.defaultNarrator(lib.dataDir, book.tag) ?: pokka.firstOrNull { it.speaks(book.tag) } ?: pokka.firstOrNull()
                Triple(pokka.size, cur, def)
            }
            count = loaded.first
            current = loaded.second
            defaultOffline = loaded.third
        } else if (id == NEUTTS) {
            val loaded = withContext(Dispatchers.IO) {
                SystemVoice.Engine.init(context)
                val neutts = app.yuyue.speech.NeuTtsModel.voices(lib.dataDir)
                val cur = (if (chosenID.isNotEmpty()) Voices.find(chosenID)?.takeIf { it.speaks(book.tag) } else null) ?: Voices.best(book.tag)
                val def = app.yuyue.speech.NeuTtsModel.defaultNarrator(lib.dataDir, book.tag) ?: neutts.firstOrNull { it.speaks(book.tag) } ?: neutts.firstOrNull()
                Triple(neutts.size, cur, def)
            }
            count = loaded.first
            current = loaded.second
            defaultOffline = loaded.third
        } else if (id == NEURAL) {
            val loaded = withContext(Dispatchers.IO) {
                SystemVoice.Engine.init(context)
                val kokoro = app.yuyue.speech.KokoroModel.voices(lib.core, lib.dataDir)
                val cur = (if (chosenID.isNotEmpty()) Voices.find(chosenID)?.takeIf { it.speaks(book.tag) } else null) ?: Voices.best(book.tag)
                val def = Voices.defaultNarrator(book.tag) ?: kokoro.firstOrNull { it.speaks(book.tag) } ?: kokoro.firstOrNull()
                Triple(kokoro.size, cur, def)
            }
            count = loaded.first
            current = loaded.second
            defaultOffline = loaded.third
        }
    }
    YYPage {
        if (id == MILI) {
            MiliSourceSettingsBody(
                dataDir = lib.dataDir,
                current = current,
                defaultOffline = defaultOffline,
                onChanged = { version++ },
            )
        } else if (id == POKKA) {
            PokkaSourceSettingsBody(
                dataDir = lib.dataDir,
                voiceCount = count,
                current = current,
                defaultOffline = defaultOffline,
                onChanged = { version++ },
            )
        } else if (id == NEUTTS) {
            NeuTtsSourceSettingsBody(
                dataDir = lib.dataDir,
                voiceCount = count,
                current = current,
                defaultOffline = defaultOffline,
                onChanged = { version++ },
            )
        } else if (id == NEURAL) {
            val kokoroReady = app.yuyue.speech.KokoroModel.installed(lib.dataDir)
            val cur = current
            val usingOffline = cur != null && sourceOf(cur) == NEURAL
            PanelHeader(voiceSourceTitle(NEURAL), t("跨端轻量离线模型"), YY.c.ok) { SourceTile(NEURAL, 34f) }
            YYGroup {
                row { YYRow(t("旁白模型"), value = if (kokoroReady) t("已就绪 · %lld 音色", count.takeIf { it > 0 }?.toLong() ?: 32L) else t("待下载 · 125 MB")) }
                if (kokoroReady) {
                    val statusVal = when {
                        usingOffline -> t("已启用 · %@", cur.name)
                        cur != null -> t("仍在使用「%@」", voiceSourceTitle(sourceOf(cur)))
                        else -> t("未选用")
                    }
                    row { YYRow(t("当前朗读"), value = statusVal) }
                }
                row { YYRow(t("费用"), value = t("免费 · 不联网")) }
            }
            if (kokoroReady && cur != null && !usingOffline && defaultOffline != null) {
                Spacer(Modifier.height(YY.s(10)))
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                        .padding(horizontal = 11.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        t("离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(cur))),
                        style = YY.font(11f),
                        color = YY.c.t2,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        t("立即切换"),
                        style = YY.font(11.5f, FontWeight.SemiBold),
                        color = YY.tint.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable {
                                defaultOffline?.let {
                                    ListeningFocus.pick(it)
                                    version++
                                }
                            }
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
            if (!kokoroReady) {
                Spacer(Modifier.height(YY.s(10)))
                app.yuyue.reader.PrepareBetterVoiceRow(lib.core, lib.dataDir, "zh")
            }
            YYNote(t("轻量级离线朗读语音，无需联网即可自然朗读中英文书籍。"))
        } else if (p == null) {
            PanelHeader(voiceSourceTitle(SYSTEM), t("系统自带 · 免下载离线朗读"), YY.c.t2) { SourceTile(SYSTEM, 34f) }
            YYGroup {
                row { YYRow(t("当前引擎"), value = engineLabel ?: SystemVoice.Engine.defaultEngineLabel() ?: t("系统默认")) }
                row { YYRow(t("声音"), value = t("%lld 个声音", count)) }
                row { YYRow(t("费用"), value = t("免费 · 不联网")) }
            }
            Spacer(Modifier.height(YY.s(10)))
            YYGroup {
                row {
                    LinkRow(t("打开系统文字转语音设置")) {
                        SystemVoice.Engine.openTtsSettings(context)
                    }
                }
                row {
                    LinkRow(t("下载系统文字转语音数据")) {
                        SystemVoice.Engine.openSettings(context)
                    }
                }
            }
            YYNote(t("直接调用本机已配置的系统语音引擎（支持系统自带与第三方语音引擎），无需下载额外模型。"))
        } else {
            var removing by remember { mutableStateOf(false) }
            var fishTick by remember { mutableIntStateOf(0) }
            val prefix = "cloud.${p.key}."
            val inUse = remember(p, fishTick) {
                Prefs.shared.all.entries.any { (k, v) ->
                    (k.startsWith("player.voice.") || k.startsWith("player.bookVoice.")) &&
                        (v as? String)?.startsWith(prefix) == true
                }
            }
            PanelHeader(p.title, if (inUse) t("当前使用") else p.blurb, if (inUse) YY.c.ok else YY.c.t3) { SourceTile(p.key, 34f) }
            KeyCard(p, connected = true) { fishTick++ }
            if (!p.isLocal && !p.isFreeOnline) YYNote(t("粘贴后自动验证，有效才会替换。"))
            if (CloudVoice.isFishProvider(p)) {
                FishCustomVoicesCard(p, externalTick = fishTick) { fishTick++ }
            } else if (p.isLocal) {
                LocalCustomVoicesCard(p, externalTick = fishTick) { fishTick++ }
                VoicePreferencesCard(p, cloudMode = false, externalTick = fishTick) { fishTick++ }
                LocalAdvancedParamsCard(p, cloudMode = false, externalTick = fishTick) { fishTick++ }
            } else if (p.supportsCloudCustomAndAdvanced) {
                LocalCustomVoicesCard(p, externalTick = fishTick) { fishTick++ }
                VoicePreferencesCard(p, cloudMode = true, externalTick = fishTick) { fishTick++ }
                LocalAdvancedParamsCard(p, cloudMode = true, externalTick = fishTick) { fishTick++ }
            }
            DestructiveCard(if (p.isFreeOnline) t("隐藏 %@", p.title) else t("断开 %@", p.title)) { removing = true }
            if (removing) AlertDialog(
                onDismissRequest = { removing = false },
                containerColor = YY.c.card,
                title = { Text(if (p.isFreeOnline) t("隐藏 %@？", p.title) else t("断开 %@？", p.title), color = YY.c.t1) },
                text = { Text(if (p.isFreeOnline) t("隐藏后可在「添加声音来源」重新开启。") else t("断开后将移除配置；使用该服务音色的书籍将切回本地音色。"), color = YY.c.t2) },
                confirmButton = {
                    TextButton({
                        Keys.delete(p.keyName)
                        Prefs.set(p.voicesName, null)
                        Prefs.set(p.customVoicesName, null)
                        Prefs.set(p.fishCatalogMetaName, null)
                        Prefs.set(p.availableModelsName, null)
                        Prefs.set(p.urlName, null)
                        Prefs.set(p.modelName, null)
                        Prefs.set(p.enabledName, false)
                        CloudVoice.clearLocalAdvancedParams(p)
                        if (p.isFreeOnline) Prefs.set(p.dismissedName, true)
                        if (p == CloudVoice.Provider.Volcengine) Prefs.set(CloudVoice.Provider.VOLC_APP_ID, null)
                        if (p == CloudVoice.Provider.Local) Prefs.set("tts.local.title", null)
                        val voiceKeys = Prefs.shared.all.keys.filter { it.startsWith("player.voice.") && it != VoiceBook.EXTRA_LANGS_KEY }
                        for (k in voiceKeys) {
                            val lang = k.removePrefix("player.voice.")
                            if (Player.savedVoiceId(lang).startsWith(prefix)) {
                                Player.saveVoicePreference(lang, "")
                            }
                        }
                        val bookOverrideKeys = Prefs.shared.all.keys.filter { it.startsWith("player.bookVoice.") }
                        for (k in bookOverrideKeys) {
                            if (Prefs.string(k).startsWith(prefix)) {
                                Prefs.set(k, null)
                            }
                        }
                        removing = false
                        back()
                        back()
                    }) { Text(if (p.isFreeOnline) t("隐藏") else t("断开"), color = YY.c.danger) }
                },
                dismissButton = { TextButton({ removing = false }) { Text(t("取消"), color = YY.c.t2) } },
            )
        }
    }
}

@Composable
private fun KeyCard(p: CloudVoice.Provider, connected: Boolean, changed: () -> Unit) {
    var key by remember { mutableStateOf("") }
    var appId by remember { mutableStateOf(Prefs.string(CloudVoice.Provider.VOLC_APP_ID)) }
    var url by remember { mutableStateOf(p.savedURL) }
    var model by remember {
        mutableStateOf(
            if (p == CloudVoice.Provider.Fish) CloudVoice.resolveFishTtsModel(p)
            else Prefs.string(p.modelName).ifEmpty { p.defaultModel }
        )
    }
    var fishModelMenuOpen by remember { mutableStateOf(false) }
    var fishCustomModel by remember { mutableStateOf(false) }
    var fishModelsVersion by remember { mutableIntStateOf(0) }
    var customTitle by remember { mutableStateOf(Prefs.string("tts.local.title")) }
    var region by remember { mutableStateOf(Prefs.string(CloudVoice.Provider.REGION)) }
    var editing by remember { mutableStateOf(!connected) }
    var checking by remember { mutableStateOf(false) }
    var outcome by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var fishLoadingMore by remember { mutableStateOf(false) }
    var fishLoadMoreErr by remember { mutableStateOf<String?>(null) }
    val fishMeta = remember(p, fishModelsVersion, outcome) {
        if (connected && CloudVoice.isFishProvider(p)) CloudVoice.fishCatalogMeta(p) else null
    }
    val scope = rememberCoroutineScope()

    if (p.isFreeOnline) {
        YYGroup {
            row { YYRow(t("模式"), value = t("免密钥 · 零配置即用")) }
            row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(38)).clickable(enabled = !checking) {
                        checking = true
                        outcome = null
                        Prefs.set(p.dismissedName, false)
                        scope.launch {
                            outcome = try {
                                val n = withContext(Dispatchers.IO) { CloudVoice.refresh(p) }
                                true to t("正常 · %lld 个音色", n)
                            } catch (e: Exception) {
                                false to ((e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("服务暂时繁忙，请稍后重试"))
                            }
                            checking = false
                            if (outcome?.first == true) { delay(500); changed() }
                        }
                    },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Icon(Icons.waveformEcg, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                    Text(if (connected) t("检查在线线路") else t("开启 %@", p.title), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                    when {
                        checking -> CircularProgressIndicator(Modifier.size(12.dp), color = YY.c.t3, strokeWidth = 1.5.dp)
                        outcome != null -> Text(outcome!!.second, style = YY.font(10.5f), color = if (outcome!!.first) YY.c.ok else YY.c.danger, maxLines = 2, textAlign = TextAlign.End)
                    }
                }
            }
        }
        return
    }

    fun checkLocal() {
        checking = true
        outcome = null
        scope.launch {
            val oldUrl = Prefs.string(p.urlName)
            val oldModel = Prefs.string(p.modelName)
            val oldEnabled = Prefs.bool(p.enabledName, false)
            val cleanUrl = CloudVoice.normalizedBaseV1(url)
            Prefs.set(p.urlName, cleanUrl)
            val trimmedModel = model.trim()
            if (trimmedModel.isEmpty() || (CloudVoice.isFishTtsEndpoint(cleanUrl) && trimmedModel.equals("kokoro", ignoreCase = true))) {
                Prefs.set(p.modelName, null)
            } else {
                Prefs.set(p.modelName, trimmedModel)
            }
            Prefs.set(p.enabledName, true)
            if (p == CloudVoice.Provider.Local && customTitle.isNotBlank()) Prefs.set("tts.local.title", customTitle.trim())
            if (key.isNotBlank()) Keys.write(p.keyName, key.trim())
            outcome = try {
                val n = withContext(Dispatchers.IO) { CloudVoice.refresh(p) }
                model = Prefs.string(p.modelName).ifEmpty { p.defaultModel }
                if (connected) editing = false
                true to t("正常 · %lld 个音色", n)
            } catch (e: Exception) {
                Prefs.set(p.urlName, oldUrl)
                Prefs.set(p.modelName, oldModel)
                Prefs.set(p.enabledName, oldEnabled)
                false to ((e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("无法连接服务，请检查配置与网络后重试"))
            }
            checking = false
            if (outcome?.first == true) { delay(600); changed() }
        }
    }

    fun check(newKey: String?) {
        checking = true
        outcome = null
        scope.launch {
            val old = Keys.read(p.keyName)
            val oldRegion = Prefs.string(CloudVoice.Provider.REGION)
            val oldAppId = Prefs.string(CloudVoice.Provider.VOLC_APP_ID)
            val oldModel = Prefs.string(p.modelName)
            if (newKey != null) Keys.write(p.keyName, newKey)
            if (p == CloudVoice.Provider.Azure) Prefs.set(CloudVoice.Provider.REGION, region.trim().lowercase())
            if (p == CloudVoice.Provider.Volcengine) Prefs.set(CloudVoice.Provider.VOLC_APP_ID, appId.trim())
            if (p == CloudVoice.Provider.Fish) {
                val normModel = CloudVoice.normalizeFishTtsModel(model)
                model = normModel
                Prefs.set(p.modelName, normModel)
            }
            outcome = try {
                val n = withContext(Dispatchers.IO) { CloudVoice.refresh(p) }
                fishModelsVersion++
                if (newKey != null && connected) { editing = false; key = "" }
                true to t("正常 · %lld 个音色", n)
            } catch (e: Exception) {
                if (newKey != null) { if (old != null) Keys.write(p.keyName, old) else Keys.delete(p.keyName) }
                Prefs.set(CloudVoice.Provider.REGION, oldRegion)
                if (p == CloudVoice.Provider.Volcengine) Prefs.set(CloudVoice.Provider.VOLC_APP_ID, oldAppId)
                if (p == CloudVoice.Provider.Fish) Prefs.set(p.modelName, oldModel.ifEmpty { null })
                false to ((e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("无法连接服务，请检查配置与网络后重试"))
            }
            checking = false
            if (outcome?.first == true) { delay(600); changed() }
        }
    }

    LaunchedEffect(key, region) {
        if (p.isLocal) return@LaunchedEffect
        val k = key.trim()
        if (!editing || k.length < 20 || (p == CloudVoice.Provider.Azure && region.isBlank())) return@LaunchedEffect
        delay(600)
        check(k)
    }

    val shared = if (!connected && !p.isLocal) p.companionSharedKey else null
    if (shared != null) {
        YYGroup {
            row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(40)).clickable(enabled = !checking) { check(shared) },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Text(t("直接使用「书伴」已填写的密钥"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.ok, modifier = Modifier.weight(1f))
                    Text("…" + shared.takeLast(4), style = YY.font(10.5f), color = YY.c.t3)
                }
            }
        }
        Spacer(Modifier.height(YY.s(10)))
    }

    YYGroup {
        if (p.isLocal) {
            if (p == CloudVoice.Provider.Local && editing) {
                row { YYField(t("名称"), 44f) { Field(customTitle, t("比如 家里电脑")) { customTitle = it } } }
            }
            row {
                YYField(t("地址"), 44f) {
                    if (editing) Field(url, p.urlHint) { url = it }
                    else Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(p.savedURL, style = YY.font(11f), color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        Text(t("更换"), style = YY.font(10.5f), color = YY.c.t2, modifier = Modifier.clickable { editing = true }.padding(start = YY.s(8), top = YY.s(6), bottom = YY.s(6)))
                    }
                }
            }
            row {
                YYField(t("模型"), 44f) {
                    if (editing) Field(model, if (CloudVoice.isFishTtsEndpoint(url)) CloudVoice.DEFAULT_FISH_MODEL else p.defaultModel) { model = it }
                    else Text(p.savedModel, style = YY.font(11f), color = YY.c.t2)
                }
            }
            if (editing) {
                row { YYField(t("密钥"), 44f) { Secret(key, p.keyHint) { key = it } } }
            }
            row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(38)).clickable(enabled = !checking && url.isNotBlank()) { checkLocal() },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Icon(Icons.waveformEcg, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                    Text(if (connected && !editing) t("刷新音色与状态") else t("连接并获取音色"), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                    when {
                        checking -> CircularProgressIndicator(Modifier.size(YY.s(12)), color = YY.c.t3, strokeWidth = 1.5.dp)
                        outcome != null -> Text(outcome!!.second, style = YY.font(10.5f), color = if (outcome!!.first) YY.c.ok else YY.c.danger, maxLines = 2, textAlign = TextAlign.End)
                    }
                }
            }
        } else {
            if (p == CloudVoice.Provider.Azure) row { YYField(t("区域"), 44f) { Field(region, "eastasia") { region = it } } }
            if (p == CloudVoice.Provider.Volcengine) row { YYField("AppID", 44f) { Field(appId, t("应用 AppID")) { appId = it } } }
            if (p == CloudVoice.Provider.Fish) {
                row {
                    val fishOptions = remember(fishModelsVersion, model) { CloudVoice.availableFishModels(p) }
                    YYField(t("模型"), 44f) {
                        if (fishCustomModel) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.weight(1f)) {
                                    Field(model, CloudVoice.DEFAULT_FISH_MODEL) {
                                        model = it
                                        if (connected) Prefs.set(p.modelName, CloudVoice.normalizeFishTtsModel(it))
                                    }
                                }
                                Text(
                                    t("完成"),
                                    style = YY.font(10.5f, FontWeight.Medium),
                                    color = YY.c.ok,
                                    modifier = Modifier
                                        .clickable {
                                            val norm = CloudVoice.normalizeFishTtsModel(model)
                                            model = norm
                                            Prefs.set(p.modelName, norm)
                                            fishCustomModel = false
                                        }
                                        .padding(start = YY.s(8), top = YY.s(6), bottom = YY.s(6)),
                                )
                            }
                        } else {
                            Box {
                                Row(
                                    Modifier.fillMaxWidth().clickable { fishModelMenuOpen = true },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        CloudVoice.fishModelDisplayName(model),
                                        style = YY.font(11.5f),
                                        color = YY.c.t2,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f),
                                    )
                                    Text(t("切换"), style = YY.font(10.5f), color = YY.c.t2, modifier = Modifier.padding(start = YY.s(8)))
                                }
                                DropdownMenu(
                                    expanded = fishModelMenuOpen,
                                    onDismissRequest = { fishModelMenuOpen = false },
                                    containerColor = YY.c.card,
                                ) {
                                    fishOptions.forEach { opt ->
                                        val isCurrent = opt.equals(CloudVoice.normalizeFishTtsModel(model), ignoreCase = true)
                                        DropdownMenuItem(
                                            text = {
                                                Text(
                                                    CloudVoice.fishModelDisplayName(opt),
                                                    style = YY.font(11.5f, if (isCurrent) FontWeight.SemiBold else FontWeight.Normal),
                                                    color = YY.c.t1,
                                                )
                                            },
                                            trailingIcon = { if (isCurrent) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13))) },
                                            onClick = {
                                                model = opt
                                                Prefs.set(p.modelName, opt)
                                                fishModelMenuOpen = false
                                            },
                                        )
                                    }
                                    DropdownMenuItem(
                                        text = { Text(t("自定义模型 ID…"), style = YY.font(11.5f), color = YY.c.t2) },
                                        onClick = {
                                            fishModelMenuOpen = false
                                            fishCustomModel = true
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
            }
            row {
                YYField(if (p == CloudVoice.Provider.Volcengine) t("令牌") else t("密钥"), 44f) {
                    if (editing) Secret(key, if (connected) t("粘贴新密钥") else p.keyHint) { key = it }
                    else Row(verticalAlignment = Alignment.CenterVertically) {
                        val saved = Keys.read(p.keyName).orEmpty()
                        Text(if (saved.length <= 8) "•".repeat(saved.length) else "…" + saved.takeLast(4), style = YY.font(11.5f), color = YY.c.t2, modifier = Modifier.weight(1f))
                        Text(t("更换"), style = YY.font(10.5f), color = YY.c.t2, modifier = Modifier.clickable { editing = true }.padding(start = YY.s(8), top = YY.s(6), bottom = YY.s(6)))
                    }
                }
            }
            if (connected || checking || outcome != null) row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(38)).clickable(enabled = !checking) { check(if (editing) key.trim().ifEmpty { null } else null) },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Icon(Icons.waveformEcg, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                    Text(if (p == CloudVoice.Provider.Fish) t("刷新音色与模型") else t("检查连接"), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                    when {
                        checking -> CircularProgressIndicator(Modifier.size(12.dp), color = YY.c.t3, strokeWidth = 1.5.dp)
                        outcome != null -> Text(outcome!!.second, style = YY.font(10.5f), color = if (outcome!!.first) YY.c.ok else YY.c.danger, maxLines = 2, textAlign = TextAlign.End)
                    }
                }
            }
        }
        if (fishMeta != null && fishMeta.hasMore) {
            row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(38)).clickable(enabled = !fishLoadingMore) {
                        fishLoadingMore = true
                        fishLoadMoreErr = null
                        scope.launch {
                            val res = runCatching { CloudVoice.loadMoreFishVoices(p) }
                            fishLoadingMore = false
                            res.onSuccess {
                                fishModelsVersion++
                                changed()
                            }.onFailure { e ->
                                fishLoadMoreErr = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("加载失败，请检查网络后重试")
                            }
                        }
                    },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Icon(Icons.arrowDownCircle, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(14)))
                    Text(t("加载更多社区音色"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                    when {
                        fishLoadingMore -> CircularProgressIndicator(Modifier.size(12.dp), color = YY.c.t3, strokeWidth = 1.5.dp)
                        fishLoadMoreErr != null -> Text(fishLoadMoreErr!!, style = YY.font(10f), color = YY.c.danger, maxLines = 2, textAlign = TextAlign.End)
                        fishMeta.total > 0 -> Text("${CloudVoice.all().count { it.provider == p }} / ${fishMeta.total}", style = YY.font(10.5f), color = YY.c.t3)
                        else -> Text(t("第 %lld 页", fishMeta.pageNumber + 1), style = YY.font(10.5f), color = YY.c.t3)
                    }
                }
            }
        }
    }
}

@Composable
private fun FishCustomVoicesCard(p: CloudVoice.Provider, externalTick: Int = 0, onChanged: () -> Unit) {
    var refInput by remember { mutableStateOf("") }
    var nameInput by remember { mutableStateOf("") }
    var adding by remember { mutableStateOf(false) }
    var statusOK by remember { mutableStateOf<String?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var listVersion by remember { mutableIntStateOf(0) }
    val saved = remember(p, listVersion, externalTick) { CloudVoice.customFishVoices(p) }
    val scope = rememberCoroutineScope()

    fun submit() {
        val raw = refInput.trim()
        if (raw.isEmpty() || adding) return
        adding = true
        statusOK = null
        errorText = null
        val customName = nameInput
        scope.launch {
            val res = runCatching { CloudVoice.addCustomFishVoice(p, raw, customName) }
            adding = false
            res.onSuccess { added ->
                refInput = ""
                nameInput = ""
                statusOK = t("已添加「%@」", added.name)
                listVersion++
                onChanged()
            }.onFailure { e ->
                errorText = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() } ?: t("添加音色失败，请重试")
            }
        }
    }

    Spacer(Modifier.height(YY.s(12)))
    YYLabel(t("自定义音色（音色 ID）"))
    YYGroup {
        row { YYField(t("音色 ID"), 52f) { Field(refInput, t("粘贴音色 ID 或 fish.audio 音色链接")) { refInput = it } } }
        row { YYField(t("名称"), 44f) { Field(nameInput, t("可选，留空自动获取")) { nameInput = it } } }
        row {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = YY.s(38))
                    .clickable(enabled = !adding && refInput.trim().isNotEmpty()) { submit() }
                    .alpha(if (adding || refInput.trim().isNotEmpty()) 1f else 0.55f),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Icon(Icons.add, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                Text(t("添加自定义音色"), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                when {
                    adding -> CircularProgressIndicator(Modifier.size(12.dp), color = YY.c.t3, strokeWidth = 1.5.dp)
                    statusOK != null -> Text(statusOK!!, style = YY.font(10.5f), color = YY.c.ok, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        saved.forEach { v ->
            row {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = YY.s(42)).padding(vertical = YY.s(4)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(v.name, style = YY.font(11.5f), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(v.id, style = YY.font(10f).copy(fontFamily = FontFamily.Monospace), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Icon(
                        Icons.xmarkCircleFill,
                        contentDescription = t("移除自定义音色"),
                        tint = YY.c.t3,
                        modifier = Modifier
                            .size(YY.s(16))
                            .clickable {
                                CloudVoice.removeCustomFishVoice(p, v.id)
                                statusOK = null
                                listVersion++
                                onChanged()
                            },
                    )
                }
            }
        }
    }
    if (errorText != null) {
        Text(errorText!!, style = YY.font(10.5f), color = YY.c.danger, modifier = Modifier.padding(top = YY.s(6), start = YY.s(4)))
    }
    YYNote(t("从 fish.audio 复制音色 ID 或详情页链接粘贴即可；刷新列表不会清除已添加的自定义音色。"))
}

@Composable
private fun AsrSettingsSection(library: Library, onChanged: () -> Unit) {
    var modelTier by remember { mutableStateOf(app.yuyue.speech.CohereListener.modelTier) }
    var cleanMode by remember { mutableStateOf(app.yuyue.speech.CohereListener.cleanMode) }
    var diarizeEnabled by remember { mutableStateOf(app.yuyue.speech.CohereListener.diarizeEnabled) }
    var tierMenuOpen by remember { mutableStateOf(false) }
    var confirmingRemove by remember { mutableStateOf(false) }
    val cohereState = app.yuyue.speech.CohereListener.stateFor(modelTier)
    val vadState = app.yuyue.speech.CohereListener.vadState
    val diarizeState = app.yuyue.speech.CohereListener.diarizeState
    var runtimeOK by remember { mutableStateOf(true) }
    val fullSupported = remember { app.yuyue.speech.CohereListener.fullTierSupported }

    LaunchedEffect(library.dataDir, modelTier) {
        runtimeOK = withContext(Dispatchers.IO) { app.yuyue.speech.CohereListener.runtimeAvailable() }
        app.yuyue.speech.CohereListener.refresh(library.dataDir)
    }

    fun shortTierTitle(tier: app.yuyue.speech.AsrModelTier): String = when (tier) {
        app.yuyue.speech.AsrModelTier.NANO -> t("轻量通用")
        app.yuyue.speech.AsrModelTier.FULL -> t("高清精听")
    }

    fun tierTitle(tier: app.yuyue.speech.AsrModelTier): String = when (tier) {
        app.yuyue.speech.AsrModelTier.NANO -> t("轻量通用 · Nano (319 MB)")
        app.yuyue.speech.AsrModelTier.FULL -> t("高清精听 · 2.0 Full (1.3 GB)")
    }

    fun tierSummary(tier: app.yuyue.speech.AsrModelTier): String = when (tier) {
        app.yuyue.speech.AsrModelTier.NANO -> t("轻量离线识别模型，启动快、占内存少，适合日常播客与移动设备通用")
        app.yuyue.speech.AsrModelTier.FULL -> t("2B 旗舰模型，中英混讲与外语精听误差降低过半，建议 ≥ 8 GB 内存设备")
    }

    fun failureText(kind: app.yuyue.speech.CohereListener.DownloadFailureKind): String = when (kind) {
        app.yuyue.speech.CohereListener.DownloadFailureKind.OutOfSpace -> t("存储空间不足")
        app.yuyue.speech.CohereListener.DownloadFailureKind.Integrity -> t("文件校验未通过，请重试")
        app.yuyue.speech.CohereListener.DownloadFailureKind.Network -> t("下载失败，请检查网络后重试")
    }

    YYLabel(t("离线语音识别"))
    YYGroup {
        if (runtimeOK && fullSupported) {
            row {
                DetailRow(t("模型档位"), tierSummary(modelTier)) {
                    Box {
                        Row(
                            Modifier
                                .clip(RoundedCornerShape(YY.s(7)))
                                .background(YY.c.bg)
                                .clickable { tierMenuOpen = true }
                                .padding(horizontal = YY.s(9), vertical = YY.s(5)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
                        ) {
                            Text(shortTierTitle(modelTier), style = YY.font(11f, FontWeight.Medium), color = YY.c.t1, maxLines = 1)
                            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(10)))
                        }
                        DropdownMenu(tierMenuOpen, { tierMenuOpen = false }, containerColor = YY.c.card) {
                            for (choice in app.yuyue.speech.AsrModelTier.entries) {
                                DropdownMenuItem(
                                    text = { Text(tierTitle(choice), style = YY.font(11.5f, if (choice == modelTier) FontWeight.SemiBold else FontWeight.Normal), color = YY.c.t1) },
                                    trailingIcon = { if (choice == modelTier) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13))) },
                                    onClick = {
                                        modelTier = choice
                                        app.yuyue.speech.CohereListener.modelTier = choice
                                        app.yuyue.speech.CohereListener.refresh(library.dataDir)
                                        tierMenuOpen = false
                                        onChanged()
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
        row {
            DetailRow(t("去除语气词与重复（纯净转写）"), t("关闭后按逐字原声保留“嗯、啊”与口吃重复；声音克隆与开口跟读始终逐字原样")) {
                androidx.compose.material3.Switch(
                    checked = cleanMode,
                    onCheckedChange = {
                        cleanMode = it
                        app.yuyue.speech.CohereListener.cleanMode = it
                        onChanged()
                    },
                    colors = androidx.compose.material3.SwitchDefaults.colors(
                        checkedTrackColor = YY.tint.fill,
                        checkedThumbColor = YY.c.card,
                        uncheckedTrackColor = YY.c.inset,
                        uncheckedBorderColor = YY.c.line,
                    ),
                )
            }
        }
        row {
            val detail = when {
                !runtimeOK -> t("当前设备暂不支持离线语音识别引擎")
                cohereState is app.yuyue.speech.CohereListener.State.Failed -> failureText(cohereState.kind)
                else -> t("14 语通用离线识别模型 · 约 %lld MB", modelTier.totalMb)
            }
            DetailRow(
                if (modelTier == app.yuyue.speech.AsrModelTier.FULL) "Cohere Transcribe 2.0 Full" else "Cohere Transcribe 2.0 Nano",
                detail,
            ) {
                when (cohereState) {
                    app.yuyue.speech.CohereListener.State.Unsupported ->
                        Text(t("设备内存不足"), style = YY.font(10.5f), color = YY.c.t3)
                    is app.yuyue.speech.CohereListener.State.Downloading ->
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                            Text(t("下载中 %lld%%", (cohereState.progress * 100).roundToInt().toLong()), style = YY.font(11f, FontWeight.Medium), color = YY.c.ok)
                            YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                                app.yuyue.speech.CohereListener.cancelDownload(modelTier)
                            }
                        }
                    app.yuyue.speech.CohereListener.State.Ready ->
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                            val backend = app.yuyue.speech.CohereListener.lastBackend
                            val readyLabel = when {
                                !runtimeOK -> t("仅存储")
                                !backend.isNullOrBlank() -> t("已就绪 · %@", backend)
                                else -> t("已就绪")
                            }
                            Text(readyLabel, style = YY.font(10.5f), color = if (runtimeOK) YY.c.ok else YY.c.t3)
                            YYButton(t("移除"), ButtonKind.Raised, ButtonSize.Small) { confirmingRemove = true }
                        }
                    is app.yuyue.speech.CohereListener.State.Failed ->
                        YYButton(t("重试"), ButtonKind.Raised, ButtonSize.Small) {
                            app.yuyue.speech.CohereListener.startDownload(library.dataDir, modelTier)
                        }
                    app.yuyue.speech.CohereListener.State.Idle ->
                        if (runtimeOK) {
                            YYButton(t("下载"), ButtonKind.Main, ButtonSize.Small) {
                                app.yuyue.speech.CohereListener.startDownload(library.dataDir, modelTier)
                            }
                        } else {
                            Text(t("自动使用轻量识别"), style = YY.font(10.5f), color = YY.c.t3)
                        }
                }
            }
        }
        if (runtimeOK) {
            row {
                val vadDetail = if (vadState is app.yuyue.speech.CohereListener.State.Failed) {
                    failureText(vadState.kind)
                } else {
                    t("精准剔除播客片头音乐与背景噪音，减少静音误识别")
                }
                DetailRow(t("智能人声检测（过滤配乐 · 1.2 MB）"), vadDetail) {
                    when (vadState) {
                        app.yuyue.speech.CohereListener.State.Unsupported ->
                            Text(t("不可用"), style = YY.font(10.5f), color = YY.c.t3)
                        is app.yuyue.speech.CohereListener.State.Downloading ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                                Text(t("下载中 %lld%%", (vadState.progress * 100).roundToInt().toLong()), style = YY.font(11f, FontWeight.Medium), color = YY.c.ok)
                                YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.cancelVadDownload()
                                }
                            }
                        app.yuyue.speech.CohereListener.State.Ready ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                                Text(t("已开启"), style = YY.font(10.5f), color = YY.c.ok)
                                YYButton(t("移除"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.deleteVad(library.dataDir)
                                    onChanged()
                                }
                            }
                        is app.yuyue.speech.CohereListener.State.Failed ->
                            YYButton(t("重试"), ButtonKind.Raised, ButtonSize.Small) {
                                app.yuyue.speech.CohereListener.startVadDownload(library.dataDir)
                            }
                        app.yuyue.speech.CohereListener.State.Idle ->
                            YYButton(t("下载"), ButtonKind.Raised, ButtonSize.Small) {
                                app.yuyue.speech.CohereListener.startVadDownload(library.dataDir)
                            }
                    }
                }
            }
            row {
                val diarizeDetail = if (diarizeState is app.yuyue.speech.CohereListener.State.Failed) {
                    failureText(diarizeState.kind)
                } else {
                    t("自动区分访谈播客中的最多 4 位主播/嘉宾并标注说话人")
                }
                DetailRow(t("自动区分说话人（最多 4 位 · 133 MB）"), diarizeDetail) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                        when (diarizeState) {
                            app.yuyue.speech.CohereListener.State.Unsupported ->
                                Text(t("不可用"), style = YY.font(10.5f), color = YY.c.t3)
                            is app.yuyue.speech.CohereListener.State.Downloading -> {
                                Text(t("下载中 %lld%%", (diarizeState.progress * 100).roundToInt().toLong()), style = YY.font(11f, FontWeight.Medium), color = YY.c.ok)
                                YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.cancelDiarizeDownload()
                                }
                            }
                            app.yuyue.speech.CohereListener.State.Ready -> {
                                androidx.compose.material3.Switch(
                                    checked = diarizeEnabled,
                                    onCheckedChange = {
                                        diarizeEnabled = it
                                        app.yuyue.speech.CohereListener.diarizeEnabled = it
                                        onChanged()
                                    },
                                    colors = androidx.compose.material3.SwitchDefaults.colors(
                                        checkedTrackColor = YY.tint.fill,
                                        checkedThumbColor = YY.c.card,
                                        uncheckedTrackColor = YY.c.inset,
                                        uncheckedBorderColor = YY.c.line,
                                    ),
                                )
                                YYButton(t("移除"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.deleteDiarize(library.dataDir)
                                    onChanged()
                                }
                            }
                            is app.yuyue.speech.CohereListener.State.Failed ->
                                YYButton(t("重试"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.startDiarizeDownload(library.dataDir)
                                }
                            app.yuyue.speech.CohereListener.State.Idle ->
                                YYButton(t("下载"), ButtonKind.Raised, ButtonSize.Small) {
                                    app.yuyue.speech.CohereListener.startDiarizeDownload(library.dataDir)
                                }
                        }
                    }
                }
            }
        }
    }
    YYNote(t("用于播客秒出字幕、多人说话人分离、外语开口跟读、写想法与书伴离线语音输入，以及 14 语有声书转写。"))

    if (confirmingRemove) {
        ConfirmDialog(
            t("移除离线语音识别模型？"),
            t("已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"),
            t("移除"),
            {
                app.yuyue.speech.CohereListener.deleteModel(library.dataDir, modelTier)
                onChanged()
            },
        ) { confirmingRemove = false }
    }
}

private fun pokkaSourceBadge(dataDir: java.io.File): String =
    if (app.yuyue.speech.PokkaModel.activeTier(dataDir) == uniffi.yuyue_core.PokkaTier.STANDARD) {
        t("25 语离线")
    } else {
        t("15 语离线")
    }

private fun pokkaSourceSubtitle(dataDir: java.io.File, pokkaCount: Int): String {
    val active = app.yuyue.speech.PokkaModel.activeTier(dataDir)
    if (active != null) {
        return if (active == uniffi.yuyue_core.PokkaTier.STANDARD) {
            t("%lld 个音色 · 标准版 25 语 · 支持本地克隆", pokkaCount.coerceAtLeast(40).toLong())
        } else {
            t("%lld 个音色 · 精简版 15 语 · 支持本地克隆", pokkaCount.coerceAtLeast(30).toLong())
        }
    }
    val miniSt = app.yuyue.speech.PokkaModel.miniState
    val stdSt = app.yuyue.speech.PokkaModel.standardState
    val dl = (miniSt as? app.yuyue.speech.PokkaModel.State.Downloading)
        ?: (stdSt as? app.yuyue.speech.PokkaModel.State.Downloading)
    if (dl != null) {
        return t("正在下载 Pokka 离线语音 %lld%%", (dl.progress * 100).roundToInt().coerceIn(0, 99).toLong())
    }
    if (miniSt is app.yuyue.speech.PokkaModel.State.Failed || stdSt is app.yuyue.speech.PokkaModel.State.Failed) {
        return t("下载中断 · 点进去继续下载（支持断点续传）")
    }
    return t("15 语 30 音色（约 162 MB）· 可选标准版 25 语含粤语")
}

@Composable
private fun PokkaVoiceSourceBanner(
    dataDir: java.io.File,
    book: VoiceBook,
    current: BookVoice?,
    voices: List<BookVoice>?,
    onSwitched: () -> Unit,
) {
    val _mini = app.yuyue.speech.PokkaModel.miniState
    val _std = app.yuyue.speech.PokkaModel.standardState
    if (app.yuyue.speech.PokkaModel.deviceUnsupported) {
        Text(
            t("当前设备内存不足，可使用「百度在线语音（免密钥）」"),
            style = YY.font(10.5f),
            color = YY.c.t3,
            modifier = Modifier.padding(bottom = YY.s(6)),
        )
    } else if (app.yuyue.speech.PokkaModel.activeTier(dataDir) == null) {
        Box(Modifier.padding(bottom = YY.s(8))) {
            app.yuyue.reader.PreparePokkaRow(dataDir, book.tag)
        }
    } else {
        val defaultOffline = remember(voices, book) {
            app.yuyue.speech.PokkaModel.defaultNarrator(dataDir, book.tag) ?: voices?.firstOrNull()
        }
        if (current != null && sourceOf(current) != POKKA && defaultOffline != null) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(bottom = YY.s(8))
                    .clip(RoundedCornerShape(10.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                    .padding(horizontal = 11.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("Pokka 离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                    style = YY.font(11f),
                    color = YY.c.t2,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    t("立即切换"),
                    style = YY.font(11.5f, FontWeight.SemiBold),
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable {
                            ListeningFocus.pick(defaultOffline)
                            onSwitched()
                        }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun PokkaTierRow(
    dataDir: java.io.File,
    tier: uniffi.yuyue_core.PokkaTier,
    title: String,
    subtitle: String,
    onAskRemove: () -> Unit,
    onChanged: () -> Unit,
) {
    val st = app.yuyue.speech.PokkaModel.stateFor(tier)
    val supported = app.yuyue.speech.PokkaModel.tierSupported(tier)
    val isInstalled = app.yuyue.speech.PokkaModel.installed(dataDir, tier)
    val isActive = app.yuyue.speech.PokkaModel.activeTier(dataDir) == tier

    Row(
        Modifier.fillMaxWidth().padding(vertical = YY.s(8)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
            Text(title, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
            Text(subtitle, style = YY.font(10f), color = YY.c.t3)
        }
        when {
            !supported || st is app.yuyue.speech.PokkaModel.State.Unsupported -> {
                SourceBadgePill(t("内存不足"), 2)
            }
            isInstalled -> {
                if (isActive) {
                    SourceBadgePill(t("当前使用"), 0)
                } else {
                    YYButton(t("切换使用"), ButtonKind.Raised, ButtonSize.Small) {
                        app.yuyue.speech.PokkaModel.selectTier(tier, dataDir)
                        onChanged()
                    }
                }
                YYButton(t("删除"), ButtonKind.Raised, ButtonSize.Small) {
                    onAskRemove()
                }
            }
            st is app.yuyue.speech.PokkaModel.State.Downloading -> {
                Text(
                    t("下载中 %lld%%", (st.progress * 100).roundToInt().coerceIn(0, 99).toLong()),
                    style = YY.font(11f, tnum = true),
                    color = YY.c.ok,
                )
                YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                    app.yuyue.speech.PokkaModel.cancelDownload(tier)
                }
            }
            st is app.yuyue.speech.PokkaModel.State.Failed -> {
                YYButton(t("再试"), ButtonKind.Main, ButtonSize.Small) {
                    app.yuyue.speech.PokkaModel.startDownload(dataDir, tier)
                }
            }
            else -> {
                YYButton(t("下载"), ButtonKind.Main, ButtonSize.Small) {
                    app.yuyue.speech.PokkaModel.startDownload(dataDir, tier)
                }
            }
        }
    }
}

@Composable
private fun PokkaSourceSettingsBody(
    dataDir: java.io.File,
    voiceCount: Int,
    current: BookVoice?,
    defaultOffline: BookVoice?,
    onChanged: () -> Unit,
) {
    val _mini = app.yuyue.speech.PokkaModel.miniState
    val _std = app.yuyue.speech.PokkaModel.standardState
    val activeTier = app.yuyue.speech.PokkaModel.activeTier(dataDir)
    val pokkaReady = activeTier != null
    val usingPokka = current != null && sourceOf(current) == POKKA
    var removingTier by remember { mutableStateOf<uniffi.yuyue_core.PokkaTier?>(null) }

    PanelHeader(voiceSourceTitle(POKKA), t("多语种本机离线语音与本地克隆"), YY.c.ok) { SourceTile(POKKA, 34f) }
    YYGroup {
        row {
            PokkaTierRow(
                dataDir = dataDir,
                tier = uniffi.yuyue_core.PokkaTier.MINI,
                title = t("Pokka Mini（精简版）"),
                subtitle = t("约 162 MB · 15 语 30 音色"),
                onAskRemove = { removingTier = uniffi.yuyue_core.PokkaTier.MINI },
                onChanged = onChanged,
            )
        }
        row {
            PokkaTierRow(
                dataDir = dataDir,
                tier = uniffi.yuyue_core.PokkaTier.STANDARD,
                title = t("Pokka 标准版（含粤语）"),
                subtitle = t("约 497 MB · 25 语 40 音色"),
                onAskRemove = { removingTier = uniffi.yuyue_core.PokkaTier.STANDARD },
                onChanged = onChanged,
            )
        }
        if (pokkaReady) {
            val statusVal = when {
                usingPokka -> t("已启用 · %@", current!!.name)
                current != null -> t("仍在使用「%@」", voiceSourceTitle(sourceOf(current)))
                else -> t("未选用")
            }
            row { YYRow(t("当前朗读"), value = statusVal) }
        }
        row { YYRow(t("费用"), value = t("免费 · 不联网")) }
    }
    if (pokkaReady && current != null && !usingPokka && defaultOffline != null) {
        Spacer(Modifier.height(YY.s(10)))
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                .padding(horizontal = 11.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("Pokka 离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                style = YY.font(11f),
                color = YY.c.t2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                t("立即切换"),
                style = YY.font(11.5f, FontWeight.SemiBold),
                color = YY.tint.accent,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable {
                        ListeningFocus.pick(defaultOffline)
                        onChanged()
                    }
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
    }
    YYNote(t("精简版支持 15 语 30 音色（约 162 MB），高内存设备可选标准版 25 语含粤语（约 497 MB），均支持本地离线克隆。"))

    removingTier?.let { tier ->
        val label = if (tier == uniffi.yuyue_core.PokkaTier.STANDARD) t("Pokka 标准版（含粤语）") else t("Pokka Mini（精简版）")
        ConfirmDialog(
            t("移除 %@？", label),
            t("移除后将改用其他离线或系统声音朗读，随时可重新下载。"),
            t("移除"),
            {
                app.yuyue.speech.PokkaModel.remove(dataDir, tier)
                onChanged()
            },
        ) { removingTier = null }
    }
}

private fun miliSourceSubtitle(dataDir: java.io.File): String {
    if (app.yuyue.speech.MiliModel.installed(dataDir)) {
        return t("已下载 · 中英双语 3 个音色 · 离线可用")
    }
    return when (val st = app.yuyue.speech.MiliModel.state) {
        is app.yuyue.speech.MiliModel.State.Downloading ->
            t("正在下载米粒离线语音 %lld%%", (st.progress * 100).roundToInt().coerceIn(0, 99).toLong())
        app.yuyue.speech.MiliModel.State.Failed ->
            t("下载中断 · 点进去继续下载（支持断点续传）")
        else ->
            t("中英双语 3 个音色（约 8.5 MB）· 含多音字与停顿模型")
    }
}

@Composable
private fun MiliVoiceSourceBanner(
    dataDir: java.io.File,
    book: VoiceBook,
    current: BookVoice?,
    voices: List<BookVoice>?,
    onSwitched: () -> Unit,
) {
    val _st = app.yuyue.speech.MiliModel.state
    if (!app.yuyue.speech.MiliModel.installed(dataDir)) {
        Box(Modifier.padding(bottom = YY.s(8))) {
            app.yuyue.reader.PrepareMiliRow(dataDir, book.tag)
        }
    } else {
        val defaultOffline = remember(voices, book) {
            app.yuyue.speech.MiliModel.defaultNarrator(dataDir, book.tag) ?: voices?.firstOrNull()
        }
        if (current != null && sourceOf(current) != MILI && defaultOffline != null) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(bottom = YY.s(8))
                    .clip(RoundedCornerShape(10.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                    .padding(horizontal = 11.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("米粒离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                    style = YY.font(11f),
                    color = YY.c.t2,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    t("立即切换"),
                    style = YY.font(11.5f, FontWeight.SemiBold),
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable {
                            ListeningFocus.pick(defaultOffline)
                            onSwitched()
                        }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun MiliSourceSettingsBody(
    dataDir: java.io.File,
    current: BookVoice?,
    defaultOffline: BookVoice?,
    onChanged: () -> Unit,
) {
    val st = app.yuyue.speech.MiliModel.state
    val miliReady = app.yuyue.speech.MiliModel.installed(dataDir)
    val usingMili = current != null && sourceOf(current) == MILI
    var askingRemove by remember { mutableStateOf(false) }

    PanelHeader(voiceSourceTitle(MILI), t("中英双语超轻量离线语音"), YY.c.ok) { SourceTile(MILI, 34f) }
    YYGroup {
        row {
            Row(
                Modifier.fillMaxWidth().padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                    Text(t("米粒 v0.3.1（中英双语）"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                    Text(t("约 8.5 MB · 3 个音色与多音字停顿模型"), style = YY.font(10f), color = YY.c.t3)
                }
                when {
                    miliReady -> {
                        SourceBadgePill(t("已就绪"), 0)
                        YYButton(t("删除"), ButtonKind.Raised, ButtonSize.Small) {
                            askingRemove = true
                        }
                    }
                    st is app.yuyue.speech.MiliModel.State.Downloading -> {
                        Text(
                            t("下载中 %lld%%", (st.progress * 100).roundToInt().coerceIn(0, 99).toLong()),
                            style = YY.font(11f, tnum = true),
                            color = YY.c.ok,
                        )
                        YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                            app.yuyue.speech.MiliModel.cancelDownload()
                        }
                    }
                    st is app.yuyue.speech.MiliModel.State.Failed -> {
                        YYButton(t("再试"), ButtonKind.Main, ButtonSize.Small) {
                            app.yuyue.speech.MiliModel.startDownload(dataDir)
                        }
                    }
                    else -> {
                        YYButton(t("下载"), ButtonKind.Main, ButtonSize.Small) {
                            app.yuyue.speech.MiliModel.startDownload(dataDir)
                        }
                    }
                }
            }
        }
        if (miliReady) {
            val statusVal = when {
                usingMili -> t("已启用 · %@", current!!.name)
                current != null -> t("仍在使用「%@」", voiceSourceTitle(sourceOf(current)))
                else -> t("未选用")
            }
            row { YYRow(t("当前朗读"), value = statusVal) }
        }
        row { YYRow(t("费用"), value = t("免费 · 不联网")) }
    }
    if (miliReady && current != null && !usingMili && defaultOffline != null) {
        Spacer(Modifier.height(YY.s(10)))
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                .padding(horizontal = 11.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("米粒离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                style = YY.font(11f),
                color = YY.c.t2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                t("立即切换"),
                style = YY.font(11.5f, FontWeight.SemiBold),
                color = YY.tint.accent,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable {
                        ListeningFocus.pick(defaultOffline)
                        onChanged()
                    }
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
    }
    YYNote(t("约 8.5 MB 包含中英双语共享主干、3 个音色（苏晴、林溪、陆川）与多音字停顿模型，支持中英混排离线朗读。"))

    if (askingRemove) {
        ConfirmDialog(
            t("移除米粒离线语音？"),
            t("移除后将改用其他离线或系统声音朗读，随时可重新下载。"),
            t("移除"),
            {
                app.yuyue.speech.MiliModel.removeInstalled(dataDir)
                onChanged()
            },
        ) { askingRemove = false }
    }
}

@Composable
private fun NeuTtsVoiceSourceBanner(
    dataDir: java.io.File,
    book: VoiceBook,
    current: BookVoice?,
    voices: List<BookVoice>?,
    onSwitched: () -> Unit,
) {
    if (app.yuyue.speech.NeuTtsModel.deviceUnsupported) {
        Text(
            t("当前设备内存不足，可使用「百度在线语音（免密钥）」"),
            style = YY.font(10.5f),
            color = YY.c.t3,
            modifier = Modifier.padding(bottom = YY.s(6)),
        )
    } else if (!app.yuyue.speech.NeuTtsModel.installed(dataDir) || !app.yuyue.speech.NeuTtsModel.runtimeAvailable) {
        Box(Modifier.padding(bottom = YY.s(8))) {
            app.yuyue.reader.PrepareNeuTtsRow(dataDir, book.tag)
        }
    } else {
        val defaultOffline = remember(voices, book) {
            app.yuyue.speech.NeuTtsModel.defaultNarrator(dataDir, book.tag) ?: voices?.firstOrNull()
        }
        if (current != null && sourceOf(current) != NEUTTS && defaultOffline != null) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(bottom = YY.s(8))
                    .clip(RoundedCornerShape(10.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                    .padding(horizontal = 11.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("NeuTTS 离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                    style = YY.font(11f),
                    color = YY.c.t2,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    t("立即切换"),
                    style = YY.font(11.5f, FontWeight.SemiBold),
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable {
                            ListeningFocus.pick(defaultOffline)
                            onSwitched()
                        }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun NeuTtsSourceSettingsBody(
    dataDir: java.io.File,
    voiceCount: Int,
    current: BookVoice?,
    defaultOffline: BookVoice?,
    onChanged: () -> Unit,
) {
    val neuReady = app.yuyue.speech.NeuTtsModel.canRun(dataDir)
    val jaState = app.yuyue.speech.NeuTtsModel.jaState
    val jaReady = app.yuyue.speech.NeuTtsModel.japaneseInstalled(dataDir)
    val usingNeu = current != null && sourceOf(current) == NEUTTS
    var confirmingRemove by remember { mutableStateOf(false) }

    PanelHeader(voiceSourceTitle(NEUTTS), t("9 语轻量离线旁白"), YY.c.ok) { SourceTile(NEUTTS, 34f) }
    YYGroup {
        row {
            YYRow(
                t("基础模型"),
                value = when {
                    !app.yuyue.speech.NeuTtsModel.runtimeAvailable -> t("当前构建不支持")
                    neuReady -> t("已就绪 · %lld 音色", voiceCount.coerceAtLeast(22).toLong())
                    else -> t("待下载 · 67 MB")
                },
            )
        }
        if (neuReady) {
            val statusVal = when {
                usingNeu -> t("已启用 · %@", current!!.name)
                current != null -> t("仍在使用「%@」", voiceSourceTitle(sourceOf(current)))
                else -> t("未选用")
            }
            row { YYRow(t("当前朗读"), value = statusVal) }
            row {
                Row(
                    Modifier.fillMaxWidth().padding(vertical = YY.s(7)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                        Text(t("日文词典（23 MB）"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                        Text(t("朗读日文书籍时需要"), style = YY.font(10f), color = YY.c.t3)
                    }
                    when {
                        jaReady -> Text(t("已就绪"), style = YY.font(11f, FontWeight.Medium), color = YY.c.ok)
                        jaState is app.yuyue.speech.NeuTtsModel.State.Downloading -> {
                            Text(t("下载中 %lld%%", (jaState.progress * 100).roundToInt().toLong()), style = YY.font(11f), color = YY.c.t2)
                            YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small) {
                                app.yuyue.speech.NeuTtsModel.cancelJapaneseDownload()
                            }
                        }
                        else -> YYButton(t("下载"), ButtonKind.Raised, ButtonSize.Small) {
                            app.yuyue.speech.NeuTtsModel.startJapaneseDownload(dataDir)
                        }
                    }
                }
            }
        }
        row { YYRow(t("费用"), value = t("免费 · 不联网")) }
    }
    if (neuReady && current != null && !usingNeu && defaultOffline != null) {
        Spacer(Modifier.height(YY.s(10)))
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                .padding(horizontal = 11.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("NeuTTS 离线语音已就绪，当前仍在使用「%@」", voiceSourceTitle(sourceOf(current))),
                style = YY.font(11f),
                color = YY.c.t2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                t("立即切换"),
                style = YY.font(11.5f, FontWeight.SemiBold),
                color = YY.tint.accent,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable {
                        ListeningFocus.pick(defaultOffline)
                        onChanged()
                    }
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
    }
    if (!neuReady) {
        Spacer(Modifier.height(YY.s(10)))
        app.yuyue.reader.PrepareNeuTtsRow(dataDir, "zh")
    } else {
        Spacer(Modifier.height(YY.s(10)))
        DestructiveCard(t("移除 NeuTTS 离线语音")) { confirmingRemove = true }
    }
    YYNote(t("支持中、英、日、韩、法、德、西、意、葡 9 种语言离线朗读，无需联网即可自然朗读。"))

    if (confirmingRemove) {
        ConfirmDialog(
            t("移除 NeuTTS 离线语音？"),
            t("移除后将改用其他离线或系统声音朗读，随时可重新下载。"),
            t("移除"),
            {
                app.yuyue.speech.NeuTtsModel.deleteInstalledModel(dataDir)
                onChanged()
            },
        ) { confirmingRemove = false }
    }
}
