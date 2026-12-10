package app.yuyue.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ResolveInfo
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.companion.BookCompanion
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYGroup
import app.yuyue.design.YYMotion
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.TranslateCredentials
import uniffi.yuyue_core.TranslateDictSense
import uniffi.yuyue_core.TranslateErrorKind
import uniffi.yuyue_core.TranslateParseResult
import uniffi.yuyue_core.TranslateProviderConfig
import uniffi.yuyue_core.TranslateProviderKind
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.translateBuildRequest
import uniffi.yuyue_core.translateDetectTargetLang
import uniffi.yuyue_core.translateEdgeAuthRequest
import uniffi.yuyue_core.translateParseResponse
import java.net.HttpURLConnection
import java.net.URL

/** 多引擎翻译本机偏好与凭据（引擎配置通过 Core CRDT 跨端同步，密钥仅留存本机）。 */
object TranslatePrefs {
    const val AI_MODE = "translate.aiMode"
    const val BILINGUAL_ENGINE = "translate.bilingualEngine"

    val aiMode: String get() = Prefs.string(AI_MODE, "onDemand")
    var bilingualEngine: String
        get() = Prefs.string(BILINGUAL_ENGINE, "auto")
        set(value) { Prefs.set(BILINGUAL_ENGINE, value) }

    fun apiKey(id: String): String = Prefs.string("translate.cred.$id.key", "")
    fun setApiKey(id: String, value: String) = Prefs.set("translate.cred.$id.key", value.trim())
    fun apiSecret(id: String): String = Prefs.string("translate.cred.$id.secret", "")
    fun setApiSecret(id: String, value: String) = Prefs.set("translate.cred.$id.secret", value.trim())

    fun credentials(id: String, bearerToken: String = ""): TranslateCredentials =
        TranslateCredentials(apiKey(id), apiSecret(id), bearerToken)
}

enum class TranslateOrbSource {
    MICROSOFT_EDGE,
    GOOGLE_FREE,
    LINGVA,
    TENCENT_TMT,
    DEEPL_FREE,
    CUSTOM_HTTP,
    COMPANION_AI;

    companion object {
        fun of(kind: TranslateProviderKind): TranslateOrbSource = when (kind) {
            TranslateProviderKind.MICROSOFT_EDGE -> MICROSOFT_EDGE
            TranslateProviderKind.GOOGLE_FREE -> GOOGLE_FREE
            TranslateProviderKind.LINGVA -> LINGVA
            TranslateProviderKind.TENCENT_TMT -> TENCENT_TMT
            TranslateProviderKind.DEEP_L_FREE -> DEEPL_FREE
            TranslateProviderKind.CUSTOM_HTTP -> CUSTOM_HTTP
        }
    }
}

@Composable
fun TranslateBrandOrb(source: TranslateOrbSource, size: Dp = 20.dp) {
    val dark = YY.c.t1.luminance() > 0.5f
    val (glyph, useSparkle, tint) = when (source) {
        TranslateOrbSource.MICROSOFT_EDGE -> Triple("M", false, Color(0xFF008373))
        TranslateOrbSource.GOOGLE_FREE -> Triple("G", false, Color(0xFF4285F4))
        TranslateOrbSource.LINGVA -> Triple("L", false, Color(0xFF6366F1))
        TranslateOrbSource.TENCENT_TMT -> Triple("腾", false, Color(0xFF006EFF))
        TranslateOrbSource.DEEPL_FREE -> Triple("D", false, if (dark) Color(0xFF60A5FA) else Color(0xFF0F2B46))
        TranslateOrbSource.CUSTOM_HTTP -> Triple("{}", false, Color(0xFF059669))
        TranslateOrbSource.COMPANION_AI -> Triple("", true, Color(0xFF7C3AED))
    }

    Box(
        modifier = Modifier
            .size(size)
            .clip(CircleShape)
            .background(tint.copy(alpha = if (dark) 0.22f else 0.12f))
            .border(0.6.dp, tint.copy(alpha = if (dark) 0.36f else 0.22f), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        if (useSparkle) {
            Icon(Icons.sparkle, null, tint = tint, modifier = Modifier.size(size * 0.52f))
        } else {
            Text(
                text = glyph,
                fontSize = (size.value * if (glyph.length > 1) 0.38f else 0.48f).sp,
                fontWeight = FontWeight.SemiBold,
                color = tint,
                maxLines = 1,
            )
        }
    }
}

data class TranslateSingleOutcome(
    val ok: Boolean,
    val translations: List<String>,
    val detectedLang: String?,
    val phonetic: String?,
    val dict: List<TranslateDictSense>,
    val latencyMs: Int,
    val errorMessage: String?,
)

object TranslateHttpClient {
    private val tokenMutex = Mutex()
    private var edgeToken: String? = null
    private var edgeTokenExpiryMs: Long = 0L

    private suspend fun fetchEdgeToken(forceRefresh: Boolean): String = tokenMutex.withLock {
        val now = System.currentTimeMillis()
        if (!forceRefresh && edgeToken != null && edgeTokenExpiryMs > now) {
            return edgeToken!!
        }
        val spec = translateEdgeAuthRequest()
        val (status, body) = executeRaw(spec.method, spec.url, spec.headers.map { it.name to it.value }, spec.body)
        val trimmed = body.trim()
        if (status !in 200..299 || trimmed.isEmpty()) {
            throw IllegalStateException("HTTP $status")
        }
        edgeToken = trimmed
        edgeTokenExpiryMs = now + 480_000L
        trimmed
    }

    private suspend fun executeRaw(
        method: String,
        urlStr: String,
        headers: List<Pair<String, String>>,
        body: String,
    ): Pair<Int, String> = withContext(Dispatchers.IO) {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 12_000
            readTimeout = 16_000
            doInput = true
            for ((k, v) in headers) {
                if (k.equals("Host", ignoreCase = true)) continue
                setRequestProperty(k, v)
            }
            if (body.isNotEmpty() && method != "GET") {
                doOutput = true
                outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
        }
        try {
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val text = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            code to text
        } finally {
            conn.disconnect()
        }
    }

    suspend fun execute(
        provider: TranslateProviderConfig,
        credentials: TranslateCredentials,
        texts: List<String>,
        sourceLang: String,
        targetLang: String,
    ): TranslateSingleOutcome {
        val t0 = System.currentTimeMillis()
        val first = executeOnce(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken = false)
        if (!first.ok && provider.kind == TranslateProviderKind.MICROSOFT_EDGE && first.retriableAuth) {
            val second = executeOnce(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken = true)
            return second.toOutcome(System.currentTimeMillis() - t0)
        }
        return first.toOutcome(System.currentTimeMillis() - t0)
    }

    private data class Attempt(
        val ok: Boolean,
        val parsed: TranslateParseResult?,
        val errorMessage: String?,
        val retriableAuth: Boolean,
    ) {
        fun toOutcome(elapsedMs: Long) = TranslateSingleOutcome(
            ok = ok,
            translations = parsed?.translations.orEmpty(),
            detectedLang = parsed?.detectedLang,
            phonetic = parsed?.phonetic,
            dict = parsed?.dict.orEmpty(),
            latencyMs = elapsedMs.coerceAtLeast(1L).toInt(),
            errorMessage = errorMessage,
        )
    }

    private suspend fun executeOnce(
        provider: TranslateProviderConfig,
        credentials: TranslateCredentials,
        texts: List<String>,
        sourceLang: String,
        targetLang: String,
        forceRefreshToken: Boolean,
    ): Attempt {
        val creds = if (provider.kind == TranslateProviderKind.MICROSOFT_EDGE) {
            val token = try {
                fetchEdgeToken(forceRefreshToken)
            } catch (e: Exception) {
                return Attempt(false, null, t("获取微软翻译令牌失败：%@", e.message ?: ""), false)
            }
            credentials.copy(bearerToken = token)
        } else {
            credentials
        }

        val spec = try {
            translateBuildRequest(
                provider = provider,
                credentials = creds,
                texts = texts,
                sourceLang = sourceLang,
                targetLang = targetLang,
                timestampSecs = System.currentTimeMillis() / 1000L,
            )
        } catch (e: Exception) {
            return Attempt(false, null, Library.message(e), false)
        }

        return try {
            val (status, body) = executeRaw(spec.method, spec.url, spec.headers.map { it.name to it.value }, spec.body)
            val parsed = translateParseResponse(
                kind = provider.kind,
                resultJsonPath = provider.resultJsonPath,
                statusCode = status.coerceIn(0, 65535).toUShort(),
                body = body,
                expectedCount = texts.size.toUInt(),
            )
            if (parsed.ok) {
                Attempt(true, parsed, null, false)
            } else {
                Attempt(
                    ok = false,
                    parsed = parsed,
                    errorMessage = formatError(parsed, status),
                    retriableAuth = parsed.errorKind == TranslateErrorKind.AUTH_FAILED,
                )
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            Attempt(false, null, e.message ?: t("网络连接失败"), false)
        }
    }

    private fun formatError(parsed: TranslateParseResult, status: Int): String {
        val base = when (parsed.errorKind) {
            TranslateErrorKind.AUTH_FAILED -> t("鉴权失败，请检查密钥配置")
            TranslateErrorKind.RATE_LIMITED -> t("请求过于频繁，请稍后重试")
            TranslateErrorKind.QUOTA_EXCEEDED -> t("免费额度或账户配额已用尽")
            TranslateErrorKind.UNSUPPORTED_LANGUAGE -> t("当前引擎不支持此语言方向")
            TranslateErrorKind.BAD_REQUEST -> t("请求参数或规则模板有误")
            TranslateErrorKind.SERVER_ERROR -> t("翻译服务端暂时不可用")
            TranslateErrorKind.INVALID_RESPONSE -> t("返回格式解析失败")
            TranslateErrorKind.HTTP_STATUS, null -> t("请求失败（HTTP %@）", status.toString())
        }
        val raw = parsed.errorMessage?.trim()
        return if (!raw.isNullOrEmpty()) "$base：$raw" else base
    }

    private fun supportsNativeBatch(kind: TranslateProviderKind): Boolean = when (kind) {
        TranslateProviderKind.MICROSOFT_EDGE,
        TranslateProviderKind.TENCENT_TMT,
        TranslateProviderKind.DEEP_L_FREE -> true
        TranslateProviderKind.GOOGLE_FREE,
        TranslateProviderKind.LINGVA,
        TranslateProviderKind.CUSTOM_HTTP -> false
    }

    suspend fun translateBatch(
        provider: TranslateProviderConfig,
        texts: List<String>,
        targetLang: String,
    ): Pair<List<String?>, String?> {
        if (texts.isEmpty()) return emptyList<String?>() to null
        val creds = TranslatePrefs.credentials(provider.id)
        val out = MutableList<String?>(texts.size) { null }
        var lastErr: String? = null
        if (supportsNativeBatch(provider.kind)) {
            var offset = 0
            while (offset < texts.size) {
                val end = minOf(offset + 12, texts.size)
                val slice = texts.subList(offset, end)
                val res = execute(provider, creds, slice, "auto", targetLang)
                if (res.ok) {
                    res.translations.forEachIndexed { idx, tr ->
                        if (offset + idx < out.size) out[offset + idx] = tr
                    }
                } else {
                    lastErr = res.errorMessage
                    break
                }
                offset = end
            }
        } else {
            var offset = 0
            while (offset < texts.size) {
                val end = minOf(offset + 4, texts.size)
                val slice = texts.subList(offset, end)
                val results = coroutineScope {
                    slice.mapIndexed { idx, txt ->
                        async { idx to execute(provider, creds, listOf(txt), "auto", targetLang) }
                    }.awaitAll()
                }
                var anyOk = false
                for ((idx, res) in results) {
                    if (res.ok && res.translations.isNotEmpty()) {
                        out[offset + idx] = res.translations.first()
                        anyOk = true
                    } else if (lastErr == null) {
                        lastErr = res.errorMessage
                    }
                }
                if (!anyOk) break
                offset = end
            }
        }
        return out to lastErr
    }
}

fun enabledTranslateProviders(core: YuyueCore): List<TranslateProviderConfig> =
    runCatching { core.translateProviders().filter { it.enabled } }.getOrDefault(emptyList())

data class BilingualEngineOption(
    val id: String,
    val name: String,
    val orb: TranslateOrbSource?,
)

fun bilingualEngineOptions(core: YuyueCore): List<BilingualEngineOption> = buildList {
    add(BilingualEngineOption("auto", t("自动选择（免费优先）"), null))
    for (p in enabledTranslateProviders(core)) {
        add(BilingualEngineOption(p.id, p.name, TranslateOrbSource.of(p.kind)))
    }
    CompanionConfig.current?.takeIf { it.isReady }?.let { cfg ->
        add(BilingualEngineOption("companion_ai", t("书伴 AI（%@）", cfg.provider.title), TranslateOrbSource.COMPANION_AI))
    }
}

fun ReaderModel.selectBilingualEngine(engineId: String) {
    TranslatePrefs.bilingualEngine = engineId
    if (translateMode != TranslateMode.OFF) {
        pager.setTranslating(false, only = false)
        pager.setTranslating(true, only = translateMode == TranslateMode.ONLY)
    }
}

// MARK: - Bob-Style Multi-Engine Translation Bottom Sheet

private sealed interface BobItemState {
    data object Loading : BobItemState
    data class Done(val text: String, val phonetic: String?, val dict: List<TranslateDictSense>, val latencyMs: Int) : BobItemState
    data class Failed(val message: String) : BobItemState
    data object IdleAI : BobItemState
}

private data class BobEngineRow(
    val id: String,
    val name: String,
    val orb: TranslateOrbSource,
    val provider: TranslateProviderConfig?,
    val state: BobItemState,
    val collapsed: Boolean = false,
)

private val TARGET_LANGUAGES = listOf(
    "zh-Hans" to "简体中文",
    "zh-Hant" to "繁體中文",
    "en" to "English",
    "ja" to "日本語",
    "ko" to "한국어",
    "fr" to "Français",
    "de" to "Deutsch",
    "es" to "Español",
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BobTranslateSheet(
    model: ReaderModel,
    initialText: String,
    recheck: Int,
    openSettings: () -> Unit,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sectionLang = remember(model.section) { model.languageAt(model.section) }
    var sourceText by remember(initialText) { mutableStateOf(initialText.trim()) }
    var targetLang by remember(initialText) {
        mutableStateOf(
            translateDetectTargetLang(
                text = initialText.trim(),
                bookLang = sectionLang,
                uiChinese = app.yuyue.L10n.chinese,
                uiTraditional = app.yuyue.L10n.traditional,
            ),
        )
    }
    var targetMenuOpen by remember { mutableStateOf(false) }
    var runTrigger by remember(initialText) { mutableIntStateOf(0) }
    val rows = remember { mutableStateListOf<BobEngineRow>() }
    var dictHeadword by remember(initialText) { mutableStateOf<String?>(null) }
    var dictSummary by remember(initialText) { mutableStateOf<String?>(null) }
    var dictSource by remember(initialText) { mutableStateOf<String?>(null) }
    var dictKept by remember(initialText) { mutableStateOf(false) }
    val external = remember(context) { externalTranslateApps(context) }

    fun updateRow(id: String, transform: (BobEngineRow) -> BobEngineRow) {
        val idx = rows.indexOfFirst { it.id == id }
        if (idx >= 0) rows[idx] = transform(rows[idx])
    }

    fun runAI() {
        val cfg = CompanionConfig.current ?: return
        if (!cfg.isReady) return
        val q = sourceText.trim()
        if (q.isEmpty()) return
        val targetLabel = TARGET_LANGUAGES.firstOrNull { it.first == targetLang }?.second ?: targetLang
        updateRow("__companion_ai") { it.copy(state = BobItemState.Loading) }
        val t0 = System.currentTimeMillis()
        scope.launch {
            try {
                val sys = "Translate the following excerpt naturally and accurately into $targetLabel. Output only the translation."
                val raw = Companion.answer(cfg, sys, q)
                val clean = BookCompanion.stripThinking(raw).first.trim()
                val ms = (System.currentTimeMillis() - t0).coerceAtLeast(1L).toInt()
                updateRow("__companion_ai") { it.copy(state = BobItemState.Done(clean, null, emptyList(), ms)) }
            } catch (e: Exception) {
                updateRow("__companion_ai") { it.copy(state = BobItemState.Failed(Companion.message(e))) }
            }
        }
    }

    suspend fun executeProvider(prov: TranslateProviderConfig, query: String): TranslateSingleOutcome =
        TranslateHttpClient.execute(prov, TranslatePrefs.credentials(prov.id), listOf(query), "auto", targetLang)

    fun retryProvider(row: BobEngineRow) {
        if (row.id == "__companion_ai") {
            runAI()
            return
        }
        val prov = row.provider ?: return
        val q = sourceText.trim()
        if (q.isEmpty()) return
        updateRow(row.id) { it.copy(state = BobItemState.Loading) }
        scope.launch {
            val res = executeProvider(prov, q)
            updateRow(row.id) {
                if (res.ok && res.translations.isNotEmpty()) {
                    it.copy(state = BobItemState.Done(res.translations.first(), res.phonetic, res.dict, res.latencyMs))
                } else {
                    it.copy(state = BobItemState.Failed(res.errorMessage ?: t("翻译失败")))
                }
            }
        }
    }

    LaunchedEffect(runTrigger, targetLang, recheck) {
        val q = sourceText.trim()
        if (q.isEmpty()) return@LaunchedEffect

        // 1. Local MDict / ECDICT short word hit
        if (q.length <= 48 && q.split(Regex("\\s+")).size <= 2) {
            val cleaned = q.trim('“', '”', '"', '\'', '‘', '’', ',', '.', ';', ':', '!', '?', '(', ')')
            if (cleaned.isNotEmpty()) {
                val mdict = withContext(Dispatchers.IO) { runCatching { model.core.lookUp(cleaned) }.getOrNull() }
                val ecdict = if (mdict == null) Dictionary.define(context, cleaned) else null
                if (mdict != null) {
                    dictHeadword = mdict.headword
                    dictSummary = mdict.summary
                    dictSource = mdict.dictionary
                } else if (ecdict != null) {
                    dictHeadword = ecdict.headword
                    dictSummary = ecdict.lines.joinToString("\n")
                    dictSource = t("英汉词典（内置）")
                } else {
                    dictHeadword = null
                    dictSummary = null
                }
                dictHeadword?.let { hw ->
                    dictKept = withContext(Dispatchers.IO) {
                        runCatching { model.core.words().any { it.word.equals(hw, true) && !it.known } }.getOrDefault(false)
                    }
                }
            }
        } else {
            dictHeadword = null
            dictSummary = null
        }

        // 2. Concurrent multi-engine fan-out
        val enabled = withContext(Dispatchers.IO) { enabledTranslateProviders(model.core) }
        rows.clear()
        for (p in enabled) {
            rows.add(BobEngineRow(p.id, p.name, TranslateOrbSource.of(p.kind), p, BobItemState.Loading))
        }
        val cfg = CompanionConfig.current
        val aiMode = TranslatePrefs.aiMode
        if (cfg?.isReady == true && aiMode != "off") {
            rows.add(
                BobEngineRow(
                    id = "__companion_ai",
                    name = t("书伴 AI · %@", cfg.provider.title),
                    orb = TranslateOrbSource.COMPANION_AI,
                    provider = null,
                    state = if (aiMode == "auto") BobItemState.Loading else BobItemState.IdleAI,
                ),
            )
        }

        for (p in enabled) {
            launch {
                val res = executeProvider(p, q)
                updateRow(p.id) {
                    if (res.ok && res.translations.isNotEmpty()) {
                        it.copy(state = BobItemState.Done(res.translations.first(), res.phonetic, res.dict, res.latencyMs))
                    } else {
                        it.copy(state = BobItemState.Failed(res.errorMessage ?: t("翻译失败")))
                    }
                }
            }
        }
        if (cfg?.isReady == true && aiMode == "auto") {
            runAI()
        }
    }

    val primaryTranslation = rows.firstNotNullOfOrNull { (it.state as? BobItemState.Done)?.text }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .animateContentSize(YYMotion.layout())
                .padding(bottom = 20.dp),
        ) {
            // Header: Language selector + close
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(YY.c.inset)
                            .clickable { targetMenuOpen = true }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Text(t("自动检测"), fontSize = 11.5.sp, color = YY.c.t2)
                        Icon(Icons.arrowRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                        Text(
                            TARGET_LANGUAGES.firstOrNull { it.first == targetLang }?.second ?: targetLang,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = YY.c.t1,
                        )
                        Icon(Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                    }
                    DropdownMenu(expanded = targetMenuOpen, onDismissRequest = { targetMenuOpen = false }) {
                        for ((code, label) in TARGET_LANGUAGES) {
                            DropdownMenuItem(
                                text = { Text(label, color = YY.c.t1, fontWeight = if (code == targetLang) FontWeight.SemiBold else FontWeight.Normal) },
                                onClick = {
                                    targetMenuOpen = false
                                    targetLang = code
                                },
                            )
                        }
                    }
                }
                Spacer(Modifier.weight(1f))
                Box(
                    Modifier.size(30.dp).clip(CircleShape).background(YY.c.inset).clickable { dismiss() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            // Editable source text
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                BasicTextField(
                    value = sourceText,
                    onValueChange = { sourceText = it },
                    textStyle = TextStyle(fontSize = 13.5.sp, lineHeight = 20.sp, color = YY.c.t2),
                    cursorBrush = SolidColor(YY.tint.accent),
                    maxLines = 4,
                    modifier = Modifier.weight(1f),
                )
                if (model.isForeign && sourceText.length <= 140) {
                    Box(
                        Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable { model.say(sourceText) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.speakerWave, t("朗读原文"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
                    }
                }
                Box(
                    Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable { runTrigger++ },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.sync, t("重新翻译"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            // Scrollable multi-engine results
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 380.dp)
                    .verticalScroll(rememberScrollState()),
            ) {
                if (dictHeadword != null && dictSummary != null) {
                    Column(
                        Modifier.fillMaxWidth().background(YY.c.inset.copy(alpha = 0.45f)).padding(horizontal = 14.dp, vertical = 9.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Icon(Icons.bookClosed, null, tint = YY.tint.accent, modifier = Modifier.size(13.dp))
                            Text(dictHeadword!!, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                            dictSource?.let { Text(it, fontSize = 10.5.sp, color = YY.c.t3) }
                        }
                        Text(dictSummary!!, fontSize = 12.5.sp, lineHeight = 18.sp, color = YY.c.t1, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    }
                    Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                }

                rows.forEachIndexed { idx, row ->
                    if (idx > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                            TranslateBrandOrb(row.orb, size = 20.dp)
                            Text(row.name, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                            (row.state as? BobItemState.Done)?.let { done ->
                                Text("${done.latencyMs} ms", fontSize = 10.sp, color = YY.c.t3)
                            }
                            Spacer(Modifier.weight(1f))
                            (row.state as? BobItemState.Done)?.let { done ->
                                Box(
                                    Modifier.size(26.dp).clip(CircleShape).clickable {
                                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                                            .setPrimaryClip(ClipData.newPlainText("", done.text))
                                        model.show(Library.Toast(Library.Toast.Icon.Check, t("已复制"), ""))
                                    },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.copy, t("复制"), tint = YY.c.t2, modifier = Modifier.size(13.dp))
                                }
                            }
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable {
                                    updateRow(row.id) { it.copy(collapsed = !it.collapsed) }
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.chevronDown,
                                    null,
                                    tint = YY.c.t3,
                                    modifier = Modifier.size(12.dp).rotate(if (row.collapsed) -90f else 0f),
                                )
                            }
                        }

                        if (!row.collapsed) {
                            when (val st = row.state) {
                                BobItemState.Loading -> Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = YY.c.t3)
                                    Text(t("翻译中…"), fontSize = 12.sp, color = YY.c.t3)
                                }
                                is BobItemState.Done -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    st.phonetic?.takeIf { it.isNotBlank() }?.let {
                                        Text("/$it/", fontSize = 11.sp, color = YY.c.t3)
                                    }
                                    SelectionContainer {
                                        Text(st.text, fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t1)
                                    }
                                    if (st.dict.isNotEmpty()) {
                                        for (sense in st.dict.take(3)) {
                                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                                if (sense.pos.isNotEmpty()) {
                                                    Text(sense.pos, fontSize = 10.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t3)
                                                }
                                                Text(sense.terms.joinToString("；"), fontSize = 11.5.sp, color = YY.c.t2, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                            }
                                        }
                                    }
                                }
                                is BobItemState.Failed -> Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Text(st.message, fontSize = 12.sp, color = YY.c.danger, modifier = Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    Box(
                                        Modifier.size(26.dp).clip(CircleShape).background(YY.c.inset).clickable { retryProvider(row) },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(Icons.sync, t("重试"), tint = YY.c.t2, modifier = Modifier.size(13.dp))
                                    }
                                }
                                BobItemState.IdleAI -> Row(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(YY.c.inset)
                                        .clickable { runAI() }
                                        .padding(horizontal = 10.dp, vertical = 5.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    Icon(Icons.sparkle, null, tint = Color(0xFF7C3AED), modifier = Modifier.size(12.dp))
                                    Text(t("点击调用书伴 AI 精翻"), fontSize = 12.sp, color = YY.c.t2)
                                }
                            }
                        }
                    }
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            // Pure-icon footer toolbar (Direction ①: no heavy black capsules)
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Box(
                    Modifier.size(34.dp).clip(CircleShape).clickable(enabled = primaryTranslation != null) {
                        primaryTranslation?.let { tr ->
                            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                                .setPrimaryClip(ClipData.newPlainText("", tr))
                            model.show(Library.Toast(Library.Toast.Icon.Check, t("已复制主译文"), ""))
                        }
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.copy, t("复制主译文"), tint = if (primaryTranslation != null) YY.c.t1 else YY.c.t3, modifier = Modifier.size(16.dp))
                }
                Box(
                    Modifier.size(34.dp).clip(CircleShape).clickable {
                        val word = dictHeadword ?: sourceText.trim()
                        val meaning = primaryTranslation ?: dictSummary ?: ""
                        if (word.isNotEmpty()) {
                            runCatching {
                                val pos = model.pager.here()
                                model.core.addWord(word, null, meaning, model.bookID, pos?.section ?: 0u, pos?.sentence ?: 0u, sourceText)
                                dictKept = true
                                model.loadVocab()
                                model.library.notesChanged()
                                model.show(Library.Toast(Library.Toast.Icon.Check, t("加入了生词本"), word))
                            }
                        }
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.starFill, t("加入生词本"), tint = if (dictKept) Color(0xFFF59E0B) else YY.c.t2, modifier = Modifier.size(16.dp))
                }
                if (external.isNotEmpty()) {
                    Box(
                        Modifier.size(34.dp).clip(CircleShape).clickable {
                            val info = external.first()
                            val intent = Intent(Intent.ACTION_PROCESS_TEXT)
                                .setType("text/plain")
                                .putExtra(Intent.EXTRA_PROCESS_TEXT, sourceText)
                                .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
                                .setClassName(info.activityInfo.packageName, info.activityInfo.name)
                            runCatching { context.startActivity(intent) }
                        },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.external, t("用翻译 App 打开"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    }
                }
                Spacer(Modifier.weight(1f))
                Box(
                    Modifier.size(34.dp).clip(CircleShape).clickable { openSettings() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.general, t("书伴与翻译设置"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                }
            }
        }
    }
}

private fun externalTranslateApps(context: Context): List<ResolveInfo> {
    val intent = Intent(Intent.ACTION_PROCESS_TEXT).setType("text/plain")
    return context.packageManager.queryIntentActivities(intent, 0).filter { info ->
        val pkg = info.activityInfo.packageName.lowercase()
        val cls = info.activityInfo.name.lowercase()
        pkg != context.packageName.lowercase() && !pkg.contains("tts") && !pkg.contains("speech") && !cls.contains("tts")
    }
}

// MARK: - Settings UI (`ForeignPage`)

private sealed interface TranslatePingState {
    data object Idle : TranslatePingState
    data object Busy : TranslatePingState
    data class Ok(val ms: Int) : TranslatePingState
    data class Failed(val message: String) : TranslatePingState
}

@Composable
fun TranslateSettingsSection(core: YuyueCore) {
    val scope = rememberCoroutineScope()
    var aiMode by rememberPref(TranslatePrefs.AI_MODE, "onDemand")
    var providers by remember { mutableStateOf<List<TranslateProviderConfig>>(emptyList()) }
    var editing by remember { mutableStateOf<TranslateProviderConfig?>(null) }
    var addingNew by remember { mutableStateOf(false) }
    var version by remember { mutableIntStateOf(0) }
    var pingStates by remember { mutableStateOf<Map<String, TranslatePingState>>(emptyMap()) }

    fun ping(prov: TranslateProviderConfig) {
        pingStates = pingStates + (prov.id to TranslatePingState.Busy)
        scope.launch {
            val res = TranslateHttpClient.execute(prov, TranslatePrefs.credentials(prov.id), listOf("Hello world"), "en", "zh-Hans")
            pingStates = pingStates + (
                prov.id to if (res.ok && res.translations.isNotEmpty()) {
                    TranslatePingState.Ok(res.latencyMs)
                } else {
                    TranslatePingState.Failed(res.errorMessage ?: t("连接失败"))
                }
            )
        }
    }

    LaunchedEffect(core, version) {
        providers = withContext(Dispatchers.IO) { runCatching { core.translateProviders() }.getOrDefault(emptyList()) }
    }

    YYGroup {
        providers.forEachIndexed { idx, prov ->
            val pingState = pingStates[prov.id] ?: TranslatePingState.Idle
            val detail = when (pingState) {
                TranslatePingState.Busy -> t("正在检查连接…")
                is TranslatePingState.Failed -> pingState.message
                TranslatePingState.Idle, is TranslatePingState.Ok -> providerSubtitle(prov)
            }
            val isError = pingState is TranslatePingState.Failed
            row {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(6)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Row(
                        modifier = Modifier.weight(1f).clickable { editing = prov },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                    ) {
                        TranslateBrandOrb(TranslateOrbSource.of(prov.kind), size = 24.dp)
                        Column(Modifier.weight(1f)) {
                            Text(prov.name, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1, maxLines = 1)
                            Text(
                                detail,
                                style = YY.font(10f),
                                color = if (isError) YY.c.danger else YY.c.t3,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        when (pingState) {
                            TranslatePingState.Busy -> CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = YY.c.t3)
                            is TranslatePingState.Ok -> Text(
                                "${pingState.ms} ms",
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Medium,
                                color = YY.c.ok,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(YY.c.ok.copy(alpha = 0.13f))
                                    .padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                            TranslatePingState.Idle, is TranslatePingState.Failed -> Unit
                        }
                    }
                    if (providers.size > 1) {
                        Row(horizontalArrangement = Arrangement.spacedBy(1.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable(enabled = idx > 0) {
                                    val ids = providers.map { it.id }.toMutableList()
                                    ids[idx] = ids[idx - 1].also { ids[idx - 1] = ids[idx] }
                                    runCatching { core.orderTranslateProviders(ids) }
                                    version++
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.chevronUp, t("上移"), tint = if (idx > 0) YY.c.t3 else YY.c.t3.copy(alpha = 0.3f), modifier = Modifier.size(12.dp))
                            }
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable(enabled = idx < providers.lastIndex) {
                                    val ids = providers.map { it.id }.toMutableList()
                                    ids[idx] = ids[idx + 1].also { ids[idx + 1] = ids[idx] }
                                    runCatching { core.orderTranslateProviders(ids) }
                                    version++
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.chevronDown, t("下移"), tint = if (idx < providers.lastIndex) YY.c.t3 else YY.c.t3.copy(alpha = 0.3f), modifier = Modifier.size(12.dp))
                            }
                        }
                    }
                    Switch(
                        checked = prov.enabled,
                        onCheckedChange = { on ->
                            runCatching { core.saveTranslateProvider(prov.copy(enabled = on)) }
                            version++
                        },
                        colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line),
                    )
                }
            }
        }
        row {
            Row(
                modifier = Modifier.fillMaxWidth().clickable { addingNew = true }.padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
            ) {
                Box(
                    Modifier.size(24.dp).clip(CircleShape).background(YY.c.inset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                }
                Text(t("添加翻译引擎"), style = YY.font(11.5f), color = YY.c.t2, modifier = Modifier.weight(1f))
                Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
            }
        }
    }

    if (providers.size > 1) {
        Row(Modifier.fillMaxWidth().padding(top = 6.dp, end = 4.dp), horizontalArrangement = Arrangement.End) {
            Text(
                t("全部检查"),
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t2,
                modifier = Modifier.clickable { providers.forEach(::ping) }.padding(horizontal = 4.dp, vertical = 2.dp),
            )
        }
    }

    Spacer(Modifier.height(YY.s(8)))

    YYGroup {
        row {
            Column(Modifier.fillMaxWidth().padding(vertical = YY.s(8)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                Text(t("书伴 AI 精翻"), style = YY.font(11.5f), color = YY.c.t1)
                YYSegments(
                    listOf("onDemand" to t("按需点击"), "auto" to t("自动并发"), "off" to t("关闭")),
                    aiMode,
                    { aiMode = it },
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }

    if (addingNew) {
        TranslateProviderAddSheet(
            core = core,
            onAdded = { saved, latencyMs ->
                addingNew = false
                if (latencyMs != null) pingStates = pingStates + (saved.id to TranslatePingState.Ok(latencyMs))
                version++
            },
            onDismiss = { addingNew = false },
        )
    }
    editing?.let { prov ->
        TranslateProviderEditSheet(
            core = core,
            existing = prov,
            onSaved = {
                editing = null
                pingStates = pingStates - prov.id
                version++
            },
            onDismiss = { editing = null },
        )
    }
}

private fun providerSubtitle(p: TranslateProviderConfig): String = when (p.kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("免配置免费 · 支持整页批量翻译")
    TranslateProviderKind.GOOGLE_FREE -> p.endpoint.ifEmpty { t("免配置免费 · 可填写镜像地址") }
    TranslateProviderKind.LINGVA -> p.endpoint.ifEmpty { "https://lingva.ml" }
    TranslateProviderKind.TENCENT_TMT -> if (TranslatePrefs.apiKey(p.id).isEmpty()) t("500 万字/月免费 · 未填密钥") else t("已保存本机 SecretId")
    TranslateProviderKind.DEEP_L_FREE -> if (TranslatePrefs.apiKey(p.id).isEmpty()) t("50 万字/月免费 · 未填密钥") else t("已保存本机 API Key")
    TranslateProviderKind.CUSTOM_HTTP -> p.endpoint.ifEmpty { t("自定义 HTTP / JSON") }
}

private fun kindTitle(kind: TranslateProviderKind): String = when (kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("微软翻译")
    TranslateProviderKind.GOOGLE_FREE -> t("Google 镜像")
    TranslateProviderKind.LINGVA -> "Lingva"
    TranslateProviderKind.TENCENT_TMT -> t("腾讯云翻译")
    TranslateProviderKind.DEEP_L_FREE -> "DeepL"
    TranslateProviderKind.CUSTOM_HTTP -> t("自定义添加")
}

private fun kindTag(kind: TranslateProviderKind): String = when (kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("直连 · 支持批量")
    TranslateProviderKind.GOOGLE_FREE -> t("可填反代地址")
    TranslateProviderKind.LINGVA -> t("开源免 Key 代理")
    TranslateProviderKind.TENCENT_TMT -> t("500 万字 / 月")
    TranslateProviderKind.DEEP_L_FREE -> t("50 万字 / 月")
    TranslateProviderKind.CUSTOM_HTTP -> "HTTP / JSON"
}

private fun kindHint(kind: TranslateProviderKind): String = when (kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("开箱免配置使用，仅在网络受限时填写自建镜像地址。")
    TranslateProviderKind.GOOGLE_FREE -> t("默认直连 Google 翻译，也可填入自建反代镜像地址。")
    TranslateProviderKind.LINGVA -> t("开源 Google 翻译前端代理，可替换为你自己的实例地址。")
    TranslateProviderKind.TENCENT_TMT -> t("SecretId 与 SecretKey 仅保存在当前设备，不同步、不上传。")
    TranslateProviderKind.DEEP_L_FREE -> t("以 :fx 结尾的密钥会自动走 DeepL Free 接口；密钥仅存本机。")
    TranslateProviderKind.CUSTOM_HTTP -> t("支持 Via 风格变量 {{text}}、{{from}}、{{to_upper}}、{{key}}，兼容 DeepLX 与 LibreTranslate。")
}

private fun kindNeedsKey(kind: TranslateProviderKind): Boolean =
    kind == TranslateProviderKind.TENCENT_TMT || kind == TranslateProviderKind.DEEP_L_FREE

@Composable
private fun TranslateProviderFormFields(
    kind: TranslateProviderKind,
    name: String,
    onName: (String) -> Unit,
    endpoint: String,
    onEndpoint: (String) -> Unit,
    httpMethod: String,
    onMethod: (String) -> Unit,
    headersJson: String,
    onHeaders: (String) -> Unit,
    bodyTemplate: String,
    onBody: (String) -> Unit,
    resultJsonPath: String,
    onJsonPath: (String) -> Unit,
    apiKey: String,
    onApiKey: (String) -> Unit,
    apiSecret: String,
    onApiSecret: (String) -> Unit,
    footer: @Composable () -> Unit,
) {
    ForeignPanelCard {
        ForeignPanelField(t("名称"), name, onName, t("显示名称"), mono = false)
        when (kind) {
            TranslateProviderKind.TENCENT_TMT -> {
                ForeignPanelDivider()
                ForeignPanelField("SecretId", apiKey, onApiKey, "AKID…")
                ForeignPanelDivider()
                ForeignPanelField("SecretKey", apiSecret, onApiSecret, t("粘贴密钥"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("地域"), endpoint, onEndpoint, "ap-guangzhou")
            }
            TranslateProviderKind.DEEP_L_FREE -> {
                ForeignPanelDivider()
                ForeignPanelField("API Key", apiKey, onApiKey, "xxxx…:fx", secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("代理地址"), endpoint, onEndpoint, t("可不填"))
            }
            TranslateProviderKind.CUSTOM_HTTP -> {
                ForeignPanelDivider()
                ForeignPanelStackedField(
                    label = t("接口地址"),
                    value = endpoint,
                    onValueChange = onEndpoint,
                    placeholder = "https://example.com/translate",
                    chips = listOf(
                        "DeepLX" to {
                            onName("DeepLX")
                            onEndpoint("https://your-host/translate")
                            onMethod("POST")
                            onHeaders("""{"Authorization":"Bearer {{key}}"}""")
                            onBody("""{"text":"{{text}}","source_lang":"{{from_upper}}","target_lang":"{{to_upper}}"}""")
                            onJsonPath("$.data")
                        },
                        "LibreTranslate" to {
                            onName("LibreTranslate")
                            onEndpoint("https://libretranslate.com/translate")
                            onMethod("POST")
                            onHeaders("")
                            onBody("""{"q":"{{text}}","source":"{{from_short}}","target":"{{to_short}}","api_key":"{{key}}"}""")
                            onJsonPath("$.translatedText")
                        },
                    ),
                )
                ForeignPanelDivider()
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(t("方式"), fontSize = 13.sp, color = YY.c.t1)
                    Spacer(Modifier.weight(1f))
                    YYSegments(listOf("POST" to "POST", "GET" to "GET"), httpMethod, onMethod, small = true, modifier = Modifier.width(120.dp))
                }
                ForeignPanelDivider()
                ForeignPanelField("Key", apiKey, onApiKey, t("可不填（{{key}}）"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("请求头"), headersJson, onHeaders, t("选填 JSON"))
                if (httpMethod == "POST") {
                    ForeignPanelDivider()
                    ForeignPanelStackedField(t("请求体"), bodyTemplate, onBody, """{"text":"{{text}}","target_lang":"{{to_upper}}"}""", caption = "{{text}} {{from}} {{to_upper}}", singleLine = false)
                }
                ForeignPanelDivider()
                ForeignPanelField(t("译文路径"), resultJsonPath, onJsonPath, "$.data")
            }
            TranslateProviderKind.MICROSOFT_EDGE, TranslateProviderKind.GOOGLE_FREE, TranslateProviderKind.LINGVA -> {
                ForeignPanelDivider()
                ForeignPanelField(
                    label = if (kind == TranslateProviderKind.LINGVA) t("实例地址") else t("镜像地址"),
                    value = endpoint,
                    onValueChange = onEndpoint,
                    placeholder = if (kind == TranslateProviderKind.LINGVA) "https://lingva.ml" else t("可不填，留空直连"),
                )
            }
        }
        ForeignPanelDivider()
        footer()
    }
    Text(kindHint(kind), fontSize = 11.sp, color = YY.c.t3, lineHeight = 16.sp, modifier = Modifier.padding(horizontal = 6.dp))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TranslateProviderAddSheet(
    core: YuyueCore,
    onAdded: (TranslateProviderConfig, Int?) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var pickedKind by remember { mutableStateOf<TranslateProviderKind?>(null) }
    var name by remember { mutableStateOf("") }
    var endpoint by remember { mutableStateOf("") }
    var httpMethod by remember { mutableStateOf("POST") }
    var headersJson by remember { mutableStateOf("") }
    var bodyTemplate by remember { mutableStateOf("""{"text":"{{text}}","source_lang":"{{from_upper}}","target_lang":"{{to_upper}}"}""") }
    var resultJsonPath by remember { mutableStateOf("$.data") }
    var apiKey by remember { mutableStateOf("") }
    var apiSecret by remember { mutableStateOf("") }
    var checking by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun openKind(k: TranslateProviderKind) {
        pickedKind = k
        name = if (k == TranslateProviderKind.CUSTOM_HTTP) "DeepLX" else kindTitle(k)
        endpoint = when (k) {
            TranslateProviderKind.TENCENT_TMT -> "ap-guangzhou"
            TranslateProviderKind.LINGVA -> "https://lingva.ml"
            else -> ""
        }
        httpMethod = "POST"
        headersJson = if (k == TranslateProviderKind.CUSTOM_HTTP) """{"Authorization":"Bearer {{key}}"}""" else ""
        bodyTemplate = """{"text":"{{text}}","source_lang":"{{from_upper}}","target_lang":"{{to_upper}}"}"""
        resultJsonPath = "$.data"
        apiKey = ""
        apiSecret = ""
        checking = false
        errorMsg = null
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            val k = pickedKind
            if (k == null) {
                ForeignSheetHeader(title = t("添加翻译引擎"), subtitle = t("外文"), onClose = onDismiss)
                val groups = listOf(
                    t("免配置免费") to listOf(TranslateProviderKind.MICROSOFT_EDGE, TranslateProviderKind.GOOGLE_FREE, TranslateProviderKind.LINGVA),
                    t("官方免费额度") to listOf(TranslateProviderKind.TENCENT_TMT, TranslateProviderKind.DEEP_L_FREE),
                )
                for ((gTitle, kinds) in groups) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(gTitle, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.padding(start = 4.dp))
                        kinds.chunked(2).forEach { pair ->
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                for (item in pair) {
                                    Row(
                                        modifier = Modifier
                                            .weight(1f)
                                            .clip(RoundedCornerShape(10.dp))
                                            .background(YY.c.card)
                                            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                            .clickable { openKind(item) }
                                            .padding(horizontal = 10.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        TranslateBrandOrb(TranslateOrbSource.of(item), size = 24.dp)
                                        Column(Modifier.weight(1f)) {
                                            Text(kindTitle(item), fontSize = 12.sp, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                            Text(kindTag(item), fontSize = 10.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                                    }
                                }
                                if (pair.size == 1) Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                        .clickable { openKind(TranslateProviderKind.CUSTOM_HTTP) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    Column(Modifier.weight(1f)) {
                        Text(t("自定义添加"), fontSize = 12.5.sp, color = YY.c.t1)
                        Text(t("任何返回 JSON 的 HTTP 接口（DeepLX、LibreTranslate）"), fontSize = 10.5.sp, color = YY.c.t3, maxLines = 1)
                    }
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                }
            } else {
                val filled = name.isNotBlank()
                    && (!kindNeedsKey(k) || apiKey.isNotBlank())
                    && (k != TranslateProviderKind.TENCENT_TMT || apiSecret.isNotBlank())
                    && (k != TranslateProviderKind.CUSTOM_HTTP || endpoint.isNotBlank())
                fun buildDraft() = TranslateProviderConfig(
                    id = "",
                    name = name.trim(),
                    kind = k,
                    enabled = true,
                    endpoint = endpoint,
                    httpMethod = if (k == TranslateProviderKind.CUSTOM_HTTP) httpMethod else "",
                    headersJson = if (k == TranslateProviderKind.CUSTOM_HTTP) headersJson else "",
                    bodyTemplate = if (k == TranslateProviderKind.CUSTOM_HTTP) bodyTemplate else "",
                    resultJsonPath = if (k == TranslateProviderKind.CUSTOM_HTTP) resultJsonPath else "",
                )
                fun saveNow(latencyMs: Int?) {
                    runCatching {
                        val saved = core.saveTranslateProvider(buildDraft())
                        TranslatePrefs.setApiKey(saved.id, apiKey)
                        TranslatePrefs.setApiSecret(saved.id, apiSecret)
                        saved
                    }.onSuccess { onAdded(it, latencyMs) }.onFailure { errorMsg = Library.message(it) }
                }
                ForeignSheetHeader(
                    title = kindTitle(k),
                    subtitle = t("外文"),
                    onBack = { pickedKind = null; checking = false; errorMsg = null },
                    leading = if (k != TranslateProviderKind.CUSTOM_HTTP) ({ TranslateBrandOrb(TranslateOrbSource.of(k), size = 20.dp) }) else null,
                    onClose = onDismiss,
                )
                TranslateProviderFormFields(
                    kind = k,
                    name = name, onName = { name = it },
                    endpoint = endpoint, onEndpoint = { endpoint = it },
                    httpMethod = httpMethod, onMethod = { httpMethod = it },
                    headersJson = headersJson, onHeaders = { headersJson = it },
                    bodyTemplate = bodyTemplate, onBody = { bodyTemplate = it },
                    resultJsonPath = resultJsonPath, onJsonPath = { resultJsonPath = it },
                    apiKey = apiKey, onApiKey = { apiKey = it },
                    apiSecret = apiSecret, onApiSecret = { apiSecret = it },
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .alpha(if (filled || checking) 1f else 0.55f)
                            .clickable(enabled = filled && !checking) {
                                checking = true
                                errorMsg = null
                                val draft = buildDraft()
                                val creds = TranslateCredentials(apiKey.trim(), apiSecret.trim(), "")
                                scope.launch {
                                    val res = TranslateHttpClient.execute(draft, creds, listOf("Hello world"), "en", "zh-Hans")
                                    checking = false
                                    if (res.ok && res.translations.isNotEmpty()) saveNow(res.latencyMs)
                                    else errorMsg = res.errorMessage ?: t("连接失败")
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.checkCircle, null, tint = YY.c.ok, modifier = Modifier.size(15.dp))
                        Text(t("检查并添加"), fontSize = 13.sp, color = YY.c.ok, modifier = Modifier.weight(1f))
                        if (checking) {
                            CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = YY.c.t3)
                        } else if (!filled) {
                            Text(if (kindNeedsKey(k)) t("先填密钥") else if (k == TranslateProviderKind.CUSTOM_HTTP) t("先填地址") else t("先填名称"), fontSize = 11.sp, color = YY.c.t3)
                        }
                    }
                }
                errorMsg?.let { Text(it, fontSize = 11.5.sp, color = YY.c.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
                if (name.isNotBlank() && !checking) {
                    Text(
                        t("跳过检查，直接添加"),
                        fontSize = 12.sp,
                        color = YY.c.t2,
                        modifier = Modifier.clickable { saveNow(null) }.padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TranslateProviderEditSheet(
    core: YuyueCore,
    existing: TranslateProviderConfig,
    onSaved: () -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var name by remember(existing) { mutableStateOf(existing.name) }
    var endpoint by remember(existing) { mutableStateOf(existing.endpoint) }
    var httpMethod by remember(existing) { mutableStateOf(existing.httpMethod.ifEmpty { "POST" }) }
    var headersJson by remember(existing) { mutableStateOf(existing.headersJson) }
    var bodyTemplate by remember(existing) { mutableStateOf(existing.bodyTemplate) }
    var resultJsonPath by remember(existing) { mutableStateOf(existing.resultJsonPath) }
    var apiKey by remember(existing) { mutableStateOf(TranslatePrefs.apiKey(existing.id)) }
    var apiSecret by remember(existing) { mutableStateOf(TranslatePrefs.apiSecret(existing.id)) }
    var ping by remember { mutableStateOf<TranslatePingState>(TranslatePingState.Idle) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun currentConfig() = TranslateProviderConfig(
        id = existing.id,
        name = name.trim(),
        kind = existing.kind,
        enabled = existing.enabled,
        endpoint = endpoint,
        httpMethod = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) httpMethod else "",
        headersJson = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) headersJson else "",
        bodyTemplate = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) bodyTemplate else "",
        resultJsonPath = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) resultJsonPath else "",
    )

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ForeignSheetHeader(
                title = existing.name,
                subtitle = kindTag(existing.kind),
                leading = { TranslateBrandOrb(TranslateOrbSource.of(existing.kind), size = 22.dp) },
                onClose = onDismiss,
            )
            TranslateProviderFormFields(
                kind = existing.kind,
                name = name, onName = { name = it },
                endpoint = endpoint, onEndpoint = { endpoint = it },
                httpMethod = httpMethod, onMethod = { httpMethod = it },
                headersJson = headersJson, onHeaders = { headersJson = it },
                bodyTemplate = bodyTemplate, onBody = { bodyTemplate = it },
                resultJsonPath = resultJsonPath, onJsonPath = { resultJsonPath = it },
                apiKey = apiKey, onApiKey = { apiKey = it },
                apiSecret = apiSecret, onApiSecret = { apiSecret = it },
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            ping = TranslatePingState.Busy
                            val cfg = currentConfig()
                            val creds = TranslateCredentials(apiKey.trim(), apiSecret.trim(), "")
                            scope.launch {
                                val res = TranslateHttpClient.execute(cfg, creds, listOf("Hello world"), "en", "zh-Hans")
                                ping = if (res.ok && res.translations.isNotEmpty()) TranslatePingState.Ok(res.latencyMs)
                                else TranslatePingState.Failed(res.errorMessage ?: t("连接失败"))
                            }
                        }
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.checkCircle, null, tint = YY.c.ok, modifier = Modifier.size(15.dp))
                    Text(t("检查连接"), fontSize = 13.sp, color = YY.c.ok, modifier = Modifier.weight(1f))
                    when (val st = ping) {
                        TranslatePingState.Busy -> CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = YY.c.t3)
                        is TranslatePingState.Ok -> Text(
                            t("正常 · %@ ms", st.ms.toString()),
                            fontSize = 10.5.sp,
                            color = YY.c.ok,
                            modifier = Modifier.clip(RoundedCornerShape(999.dp)).background(YY.c.ok.copy(alpha = 0.13f)).padding(horizontal = 7.dp, vertical = 2.dp),
                        )
                        is TranslatePingState.Failed -> Text(st.message, fontSize = 10.5.sp, color = YY.c.danger, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        TranslatePingState.Idle -> Unit
                    }
                }
            }
            val canSave = name.isNotBlank()
            ForeignPanelCard {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .alpha(if (canSave) 1f else 0.55f)
                        .clickable(enabled = canSave) {
                            runCatching {
                                val saved = core.saveTranslateProvider(currentConfig())
                                TranslatePrefs.setApiKey(saved.id, apiKey)
                                TranslatePrefs.setApiSecret(saved.id, apiSecret)
                            }.onSuccess { onSaved() }.onFailure { errorMsg = Library.message(it) }
                        }
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.check, null, tint = YY.c.ok, modifier = Modifier.size(15.dp))
                    Text(t("保存更改"), fontSize = 13.sp, color = YY.c.ok)
                }
            }
            errorMsg?.let { Text(it, fontSize = 11.5.sp, color = YY.c.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
            ForeignPanelCard {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            runCatching { core.removeTranslateProvider(existing.id) }
                            onSaved()
                        }
                        .padding(vertical = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("移除 %@", existing.name), fontSize = 13.sp, color = YY.c.danger)
                }
            }
        }
    }
}
