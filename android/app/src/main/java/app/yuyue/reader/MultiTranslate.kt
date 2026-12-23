package app.yuyue.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ResolveInfo
import android.net.Uri
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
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
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import app.yuyue.design.YYLabel
import app.yuyue.design.YYMotion
import app.yuyue.design.YYNote
import app.yuyue.design.YYPage
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.rememberPref
import app.yuyue.library.Keys
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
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
import uniffi.yuyue_core.TranslateLanguageOption
import uniffi.yuyue_core.TranslateLanguagePrefs
import uniffi.yuyue_core.TranslateParseResult
import uniffi.yuyue_core.TranslatePricingInfo
import uniffi.yuyue_core.TranslatePricingTier
import uniffi.yuyue_core.TranslateProviderConfig
import uniffi.yuyue_core.TranslateProviderKind
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.translateBuildRequest
import uniffi.yuyue_core.translateDetectSourceLang
import uniffi.yuyue_core.translateEdgeAuthRequest
import uniffi.yuyue_core.translateParseEdgeAuthResponse
import uniffi.yuyue_core.translateParseResponse
import uniffi.yuyue_core.translateProviderPricing
import uniffi.yuyue_core.translateResolveTargetLang
import uniffi.yuyue_core.translateSupportedLanguages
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

    private fun keyStorageName(id: String) = "translate.cred.$id.key"
    private fun secretStorageName(id: String) = "translate.cred.$id.secret"

    private fun readSecret(storageKey: String): String {
        val secure = if (Keys.isReady) Keys.read(storageKey) else null
        if (!secure.isNullOrEmpty()) {
            if (Prefs.contains(storageKey)) Prefs.set(storageKey, null)
            return secure
        }
        if (Prefs.contains(storageKey)) {
            val legacy = Prefs.string(storageKey, "").trim()
            if (legacy.isNotEmpty() && Keys.isReady) {
                Keys.write(storageKey, legacy)
            }
            Prefs.set(storageKey, null)
            return legacy
        }
        return ""
    }

    private fun writeSecret(storageKey: String, value: String) {
        val trimmed = value.trim()
        if (Keys.isReady) {
            if (trimmed.isEmpty()) Keys.delete(storageKey) else Keys.write(storageKey, trimmed)
        }
        if (Prefs.contains(storageKey)) Prefs.set(storageKey, null)
    }

    fun apiKey(id: String): String = readSecret(keyStorageName(id))
    fun setApiKey(id: String, value: String) = writeSecret(keyStorageName(id), value)
    fun apiSecret(id: String): String = readSecret(secretStorageName(id))
    fun setApiSecret(id: String, value: String) = writeSecret(secretStorageName(id), value)

    fun clearCredentials(id: String) {
        val k = keyStorageName(id)
        val s = secretStorageName(id)
        if (Keys.isReady) {
            Keys.delete(k)
            Keys.delete(s)
        }
        if (Prefs.contains(k)) Prefs.set(k, null)
        if (Prefs.contains(s)) Prefs.set(s, null)
    }

    fun credentials(id: String, bearerToken: String = ""): TranslateCredentials =
        TranslateCredentials(apiKey(id), apiSecret(id), bearerToken)
}

enum class TranslateOrbSource {
    MICROSOFT_EDGE,
    GOOGLE_FREE,
    BILIBILI_TRANSLATE,
    MY_MEMORY,
    LINGVA,
    ZHIPU_FREE,
    SILICON_FLOW_FREE,
    XIAOMI_MIMO,
    TENCENT_TMT,
    VOLCENGINE_MT,
    BAIDU_FANYI,
    DEEPL_FREE,
    CUSTOM_HTTP,
    COMPANION_AI;

    companion object {
        fun of(kind: TranslateProviderKind): TranslateOrbSource = when (kind) {
            TranslateProviderKind.MICROSOFT_EDGE -> MICROSOFT_EDGE
            TranslateProviderKind.GOOGLE_FREE -> GOOGLE_FREE
            TranslateProviderKind.BILIBILI_TRANSLATE -> BILIBILI_TRANSLATE
            TranslateProviderKind.MY_MEMORY -> MY_MEMORY
            TranslateProviderKind.LINGVA -> LINGVA
            TranslateProviderKind.ZHIPU_FREE -> ZHIPU_FREE
            TranslateProviderKind.SILICON_FLOW_FREE -> SILICON_FLOW_FREE
            TranslateProviderKind.XIAOMI_MIMO -> XIAOMI_MIMO
            TranslateProviderKind.TENCENT_TMT -> TENCENT_TMT
            TranslateProviderKind.VOLCENGINE_MT -> VOLCENGINE_MT
            TranslateProviderKind.BAIDU_FANYI -> BAIDU_FANYI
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
        TranslateOrbSource.BILIBILI_TRANSLATE -> Triple("B", false, Color(0xFFFB7299))
        TranslateOrbSource.MY_MEMORY -> Triple("MM", false, Color(0xFF0D9488))
        TranslateOrbSource.LINGVA -> Triple("L", false, Color(0xFF6366F1))
        TranslateOrbSource.ZHIPU_FREE -> Triple("智", false, Color(0xFF2563EB))
        TranslateOrbSource.SILICON_FLOW_FREE -> Triple("硅", false, Color(0xFF7C3AED))
        TranslateOrbSource.XIAOMI_MIMO -> Triple("米", false, Color(0xFFFF6900))
        TranslateOrbSource.TENCENT_TMT -> Triple("腾", false, Color(0xFF006EFF))
        TranslateOrbSource.VOLCENGINE_MT -> Triple("火", false, Color(0xFFEA580C))
        TranslateOrbSource.BAIDU_FANYI -> Triple("百", false, Color(0xFF2932E1))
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
                fontSize = (size.value * if (glyph.length > 1) 0.36f else 0.48f).sp,
                fontWeight = FontWeight.SemiBold,
                color = tint,
                maxLines = 1,
            )
        }
    }
}

@Composable
fun TranslatePricingBadge(info: TranslatePricingInfo, compact: Boolean = false) {
    val dark = YY.c.t1.luminance() > 0.5f
    val tint = when (info.tier) {
        TranslatePricingTier.FREE_NO_KEY, TranslatePricingTier.OFFICIAL_FREE -> YY.c.ok
        TranslatePricingTier.LIMITED_FREE -> if (dark) Color(0xFFF59E0B) else Color(0xFFD97706)
        TranslatePricingTier.FREE_QUOTA -> if (dark) Color(0xFF60A5FA) else Color(0xFF2563EB)
        TranslatePricingTier.CUSTOM -> YY.c.t2
    }
    Text(
        text = if (compact) info.shortBadge else info.badge,
        fontSize = if (compact) 9.5.sp else 10.sp,
        fontWeight = FontWeight.Medium,
        color = tint,
        maxLines = 1,
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(tint.copy(alpha = if (dark) 0.20f else 0.11f))
            .padding(horizontal = if (compact) 5.5.dp else 6.5.dp, vertical = if (compact) 1.5.dp else 2.dp),
    )
}

object TranslateLanguageHelper {
    fun loadPrefs(core: YuyueCore): TranslateLanguagePrefs =
        runCatching {
            core.translateLanguagePrefs(app.yuyue.L10n.chinese, app.yuyue.L10n.traditional)
        }.getOrElse {
            val primary = if (app.yuyue.L10n.chinese) {
                if (app.yuyue.L10n.traditional) "zh-Hant" else "zh-Hans"
            } else {
                "en"
            }
            val secondary = if (app.yuyue.L10n.chinese) "en" else if (app.yuyue.L10n.traditional) "zh-Hant" else "zh-Hans"
            TranslateLanguagePrefs(primary, secondary)
        }

    fun resolveTarget(core: YuyueCore, text: String, bookLang: String?): String {
        val prefs = loadPrefs(core)
        return translateResolveTargetLang(text, bookLang, prefs.primaryTarget, prefs.secondaryTarget)
    }

    fun label(code: String, languages: List<TranslateLanguageOption>): String {
        if (code == "auto") return t("自动检测")
        val lower = code.lowercase()
        languages.firstOrNull { it.code.equals(lower, ignoreCase = true) }?.let { return it.nativeName }
        if (lower == "zh" || lower == "zh-cn" || lower == "zh-sg") {
            return languages.firstOrNull { it.code == "zh-Hans" }?.nativeName ?: "简体中文"
        }
        if (lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo") {
            return languages.firstOrNull { it.code == "zh-Hant" }?.nativeName ?: "繁體中文"
        }
        val prefix = lower.substringBefore('-')
        return languages.firstOrNull { it.code.equals(prefix, ignoreCase = true) }?.nativeName ?: code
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
        val (status, body, finalUrl) = executeRaw(spec.method, spec.url, spec.headers.map { it.name to it.value }, spec.body)
        if (status !in 200..299 || body.trim().isEmpty()) {
            throw IllegalStateException("HTTP $status")
        }
        val sessionToken = translateParseEdgeAuthResponse(body, finalUrl)
        edgeToken = sessionToken
        edgeTokenExpiryMs = now + 3_000_000L
        sessionToken
    }

    private suspend fun executeRaw(
        method: String,
        urlStr: String,
        headers: List<Pair<String, String>>,
        body: String,
    ): Triple<Int, String, String> = withContext(Dispatchers.IO) {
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
            val finalUrl = runCatching { conn.url?.toString() }.getOrNull().orEmpty().ifEmpty { urlStr }
            Triple(code, text, finalUrl)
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
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                return Attempt(false, null, t("连接微软翻译服务失败，请检查网络后重试"), false)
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
            val (status, body, _) = executeRaw(spec.method, spec.url, spec.headers.map { it.name to it.value }, spec.body)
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
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Attempt(false, null, Library.message(e), false)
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
            TranslateErrorKind.HTTP_STATUS, null -> t("翻译服务返回异常（%lld），请稍后重试", status.toLong())
        }
        val raw = parsed.errorMessage?.trim()
        return if (!raw.isNullOrEmpty()) "$base：$raw" else base
    }

    private fun supportsNativeBatch(kind: TranslateProviderKind): Boolean = when (kind) {
        // Only true structured-array batch APIs belong here. `MICROSOFT_EDGE` uses Bing Web v3
        // (`ttranslatev3`), which concatenates lines into a single URL-encoded `text` parameter
        // with a strict character limit and an LLM backend that may alter line breaks.
        TranslateProviderKind.TENCENT_TMT,
        TranslateProviderKind.VOLCENGINE_MT,
        TranslateProviderKind.DEEP_L_FREE -> true
        TranslateProviderKind.MICROSOFT_EDGE,
        TranslateProviderKind.GOOGLE_FREE,
        TranslateProviderKind.BILIBILI_TRANSLATE,
        TranslateProviderKind.MY_MEMORY,
        TranslateProviderKind.LINGVA,
        TranslateProviderKind.ZHIPU_FREE,
        TranslateProviderKind.SILICON_FLOW_FREE,
        TranslateProviderKind.XIAOMI_MIMO,
        TranslateProviderKind.BAIDU_FANYI,
        TranslateProviderKind.CUSTOM_HTTP -> false
    }

    suspend fun translateBatch(
        provider: TranslateProviderConfig,
        texts: List<String>,
        targetLang: String,
        onBatch: ((List<String?>) -> Unit)? = null,
    ): Pair<List<String?>, String?> {
        if (texts.isEmpty()) return emptyList<String?>() to null
        val creds = TranslatePrefs.credentials(provider.id)
        val out = MutableList<String?>(texts.size) { null }
        var lastErr: String? = null
        if (supportsNativeBatch(provider.kind)) {
            val maxBatchItems = 12
            val maxBatchChars = 1800
            var offset = 0
            while (offset < texts.size) {
                var end = offset
                var charCount = 0
                while (end < texts.size && end - offset < maxBatchItems) {
                    val len = texts[end].length
                    if (end > offset && charCount + len > maxBatchChars) break
                    charCount += len
                    end++
                }
                val slice = texts.subList(offset, end)
                val res = execute(provider, creds, slice, "auto", targetLang)
                if (res.ok) {
                    var wrote = false
                    res.translations.forEachIndexed { idx, tr ->
                        if (offset + idx < out.size && tr.isNotEmpty()) {
                            out[offset + idx] = tr
                            wrote = true
                        }
                    }
                    if (wrote) onBatch?.invoke(out.toList())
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
                    if (res.ok && res.translations.isNotEmpty() && res.translations.first().isNotEmpty()) {
                        out[offset + idx] = res.translations.first()
                        anyOk = true
                    } else if (lastErr == null) {
                        lastErr = res.errorMessage
                    }
                }
                if (!anyOk) break
                onBatch?.invoke(out.toList())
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
    translateProgress = null
    if (lookup?.isTranslation == true) closeLookup()
    pager.clearTranslations()
    if (translateMode == TranslateMode.OFF) {
        setTranslateMode(if (lastActiveTranslateMode == TranslateMode.OFF) TranslateMode.BILINGUAL else lastActiveTranslateMode)
        return
    }
    pager.setTranslating(false, only = false)
    pager.setTranslating(true, only = translateMode == TranslateMode.ONLY)
}

fun ReaderModel.selectTranslateTargetLang(code: String) {
    val normalized = code.trim().ifEmpty { "auto" }
    translateTargetLang = normalized
    Prefs.set("translateTargetLang.$bookID", normalized)
    translateProgress = null
    if (lookup?.isTranslation == true) closeLookup()
    pager.clearTranslations()
    if (translateMode == TranslateMode.OFF) {
        setTranslateMode(if (lastActiveTranslateMode == TranslateMode.OFF) TranslateMode.BILINGUAL else lastActiveTranslateMode)
        return
    }
    pager.setTranslating(false, only = false)
    pager.setTranslating(true, only = translateMode == TranslateMode.ONLY)
}

// MARK: - Multi-Engine Translation Bottom Sheet

private sealed interface TranslateItemState {
    data object Loading : TranslateItemState
    data class Done(val text: String, val phonetic: String?, val dict: List<TranslateDictSense>, val latencyMs: Int) : TranslateItemState
    data class Failed(val message: String) : TranslateItemState
    data object IdleAI : TranslateItemState
}

private data class TranslateEngineRow(
    val id: String,
    val name: String,
    val orb: TranslateOrbSource,
    val provider: TranslateProviderConfig?,
    val state: TranslateItemState,
    val collapsed: Boolean = false,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MultiTranslateSheet(
    model: ReaderModel,
    initialText: String,
    recheck: Int,
    openSettings: () -> Unit,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sectionLang = remember(model.section) { model.languageAt(model.section) }
    val languages = remember { translateSupportedLanguages() }
    var sourceText by remember(initialText) { mutableStateOf(initialText.trim()) }
    var sourceLang by remember(initialText) { mutableStateOf("auto") }
    var detectedSourceLang by remember(initialText) {
        val det = translateDetectSourceLang(initialText.trim())
        mutableStateOf(if (det == "auto") null else det)
    }
    var targetMode by remember(initialText) { mutableStateOf("auto") }
    var resolvedTargetLang by remember(initialText) {
        mutableStateOf(TranslateLanguageHelper.resolveTarget(model.core, initialText.trim(), sectionLang))
    }
    var sourceMenuOpen by remember { mutableStateOf(false) }
    var targetMenuOpen by remember { mutableStateOf(false) }
    var runTrigger by remember(initialText) { mutableIntStateOf(0) }
    var lookupGen by remember { mutableIntStateOf(0) }
    var enginesLoaded by remember(initialText) { mutableStateOf(false) }
    var aiJob by remember { mutableStateOf<Job?>(null) }
    val retryJobs = remember { mutableMapOf<String, Job>() }
    val rows = remember { mutableStateListOf<TranslateEngineRow>() }
    var dictHeadword by remember(initialText) { mutableStateOf<String?>(null) }
    var dictSummary by remember(initialText) { mutableStateOf<String?>(null) }
    var dictSource by remember(initialText) { mutableStateOf<String?>(null) }
    var dictKept by remember(initialText) { mutableStateOf(false) }
    val external = remember(context) { externalTranslateApps(context) }

    fun autoTargetFor(text: String): String = TranslateLanguageHelper.resolveTarget(model.core, text, sectionLang)

    val sourcePickerTitle = if (sourceLang == "auto") {
        val det = detectedSourceLang
        if (!det.isNullOrEmpty() && det != "auto") {
            t("自动 · %@", TranslateLanguageHelper.label(det, languages))
        } else {
            t("自动检测")
        }
    } else {
        TranslateLanguageHelper.label(sourceLang, languages)
    }

    val targetPickerTitle = run {
        val label = TranslateLanguageHelper.label(resolvedTargetLang, languages)
        if (targetMode == "auto") t("自动 · %@", label) else label
    }

    val effectiveSourceForSwap = if (sourceLang == "auto") {
        detectedSourceLang ?: translateDetectSourceLang(sourceText)
    } else {
        sourceLang
    }
    val canSwap = effectiveSourceForSwap != "auto" && effectiveSourceForSwap != resolvedTargetLang

    DisposableEffect(Unit) {
        onDispose {
            aiJob?.cancel()
            aiJob = null
            retryJobs.values.forEach { it.cancel() }
            retryJobs.clear()
        }
    }

    fun updateRow(id: String, transform: (TranslateEngineRow) -> TranslateEngineRow) {
        val idx = rows.indexOfFirst { it.id == id }
        if (idx >= 0) rows[idx] = transform(rows[idx])
    }

    fun runAI(expectedGen: Int = lookupGen) {
        val cfg = CompanionConfig.current ?: return
        if (!cfg.isReady) return
        val q = sourceText.trim()
        if (q.isEmpty()) return
        val targetLabel = TranslateLanguageHelper.label(resolvedTargetLang, languages)
        val sourceClause = if (sourceLang == "auto") "" else " from ${TranslateLanguageHelper.label(sourceLang, languages)}"
        aiJob?.cancel()
        updateRow("__companion_ai") { it.copy(state = TranslateItemState.Loading) }
        val t0 = System.currentTimeMillis()
        aiJob = scope.launch {
            try {
                val sys = "Translate the following excerpt$sourceClause naturally and accurately into $targetLabel. Output only the translation."
                val raw = Companion.answer(cfg, sys, q)
                val clean = BookCompanion.stripThinking(raw).first.trim()
                val ms = (System.currentTimeMillis() - t0).coerceAtLeast(1L).toInt()
                if (lookupGen != expectedGen) return@launch
                updateRow("__companion_ai") { it.copy(state = TranslateItemState.Done(clean, null, emptyList(), ms)) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (lookupGen != expectedGen) return@launch
                updateRow("__companion_ai") { it.copy(state = TranslateItemState.Failed(Companion.message(e))) }
            }
        }
    }

    suspend fun executeProvider(prov: TranslateProviderConfig, query: String, src: String, dst: String): TranslateSingleOutcome =
        TranslateHttpClient.execute(prov, TranslatePrefs.credentials(prov.id), listOf(query), src, dst)

    fun retryProvider(row: TranslateEngineRow) {
        if (row.id == "__companion_ai") {
            runAI(lookupGen)
            return
        }
        val prov = row.provider ?: return
        val q = sourceText.trim()
        if (q.isEmpty()) return
        val gen = lookupGen
        val src = sourceLang
        val dst = resolvedTargetLang
        retryJobs.remove(row.id)?.cancel()
        updateRow(row.id) { it.copy(state = TranslateItemState.Loading) }
        retryJobs[row.id] = scope.launch {
            val res = executeProvider(prov, q, src, dst)
            if (lookupGen != gen) return@launch
            if (res.ok && src == "auto" && !res.detectedLang.isNullOrEmpty() && res.detectedLang != "auto") {
                detectedSourceLang = res.detectedLang
            }
            updateRow(row.id) {
                if (res.ok && res.translations.isNotEmpty()) {
                    it.copy(state = TranslateItemState.Done(res.translations.first(), res.phonetic, res.dict, res.latencyMs))
                } else {
                    it.copy(state = TranslateItemState.Failed(res.errorMessage ?: t("翻译失败")))
                }
            }
        }
    }

    LaunchedEffect(runTrigger, sourceLang, targetMode, recheck) {
        val gen = ++lookupGen
        aiJob?.cancel()
        aiJob = null
        retryJobs.values.forEach { it.cancel() }
        retryJobs.clear()
        dictKept = false

        val q = sourceText.trim()
        if (q.isEmpty()) {
            dictHeadword = null
            dictSummary = null
            dictSource = null
            rows.clear()
            enginesLoaded = true
            return@LaunchedEffect
        }

        val effectiveTarget = if (targetMode == "auto") {
            withContext(Dispatchers.IO) { autoTargetFor(q) }
        } else {
            targetMode
        }
        if (lookupGen != gen) return@LaunchedEffect
        resolvedTargetLang = effectiveTarget
        if (sourceLang == "auto") {
            val det = translateDetectSourceLang(q)
            detectedSourceLang = if (det == "auto") null else det
        } else {
            detectedSourceLang = null
        }

        // 1. Local MDict / ECDICT short word hit
        if (q.length <= 48 && q.split(Regex("\\s+")).size <= 2) {
            val cleaned = q.trim('“', '”', '"', '\'', '‘', '’', ',', '.', ';', ':', '!', '?', '(', ')')
            if (cleaned.isNotEmpty()) {
                val mdict = withContext(Dispatchers.IO) { runCatching { model.core.lookUp(cleaned) }.getOrNull() }
                val ecdict = if (mdict == null) Dictionary.define(context, cleaned) else null
                if (lookupGen != gen) return@LaunchedEffect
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
                    dictSource = null
                }
                val hw = dictHeadword
                dictKept = if (hw != null) {
                    withContext(Dispatchers.IO) {
                        runCatching { model.core.words().any { it.word.equals(hw, true) && !it.known } }.getOrDefault(false)
                    }
                } else {
                    false
                }
            } else {
                dictHeadword = null
                dictSummary = null
                dictSource = null
                dictKept = false
            }
        } else {
            dictHeadword = null
            dictSummary = null
            dictSource = null
            dictKept = false
        }

        // 2. Concurrent multi-engine fan-out
        val enabled = withContext(Dispatchers.IO) { enabledTranslateProviders(model.core) }
        if (lookupGen != gen) return@LaunchedEffect
        rows.clear()
        for (p in enabled) {
            rows.add(TranslateEngineRow(p.id, p.name, TranslateOrbSource.of(p.kind), p, TranslateItemState.Loading))
        }
        val cfg = CompanionConfig.current
        val aiMode = TranslatePrefs.aiMode
        if (cfg?.isReady == true && aiMode != "off") {
            rows.add(
                TranslateEngineRow(
                    id = "__companion_ai",
                    name = t("书伴 AI · %@", cfg.provider.title),
                    orb = TranslateOrbSource.COMPANION_AI,
                    provider = null,
                    state = if (aiMode == "auto") TranslateItemState.Loading else TranslateItemState.IdleAI,
                ),
            )
        }
        enginesLoaded = true

        val src = sourceLang
        val dst = effectiveTarget
        for (p in enabled) {
            launch {
                val res = executeProvider(p, q, src, dst)
                if (lookupGen != gen) return@launch
                if (res.ok && src == "auto" && !res.detectedLang.isNullOrEmpty() && res.detectedLang != "auto") {
                    detectedSourceLang = res.detectedLang
                }
                updateRow(p.id) {
                    if (res.ok && res.translations.isNotEmpty()) {
                        it.copy(state = TranslateItemState.Done(res.translations.first(), res.phonetic, res.dict, res.latencyMs))
                    } else {
                        it.copy(state = TranslateItemState.Failed(res.errorMessage ?: t("翻译失败")))
                    }
                }
            }
        }
        if (cfg?.isReady == true && aiMode == "auto") {
            runAI(gen)
        }
    }

    val primaryTranslation = rows.firstNotNullOfOrNull { (it.state as? TranslateItemState.Done)?.text }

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
            // Header: [source ▾] ⇄ [target ▾] + close
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Box {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(YY.c.inset)
                            .clickable { sourceMenuOpen = true }
                            .padding(horizontal = 9.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(sourcePickerTitle, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2, maxLines = 1)
                        Icon(Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                    }
                    DropdownMenu(expanded = sourceMenuOpen, onDismissRequest = { sourceMenuOpen = false }, containerColor = YY.c.card) {
                        DropdownMenuItem(
                            text = { Text(t("自动检测"), color = YY.c.t1, fontWeight = if (sourceLang == "auto") FontWeight.SemiBold else FontWeight.Normal) },
                            trailingIcon = { if (sourceLang == "auto") Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                            onClick = {
                                sourceMenuOpen = false
                                sourceLang = "auto"
                            },
                        )
                        HorizontalDivider(color = YY.c.line)
                        for (lang in languages) {
                            val selected = sourceLang == lang.code
                            DropdownMenuItem(
                                text = { Text(lang.nativeName, color = YY.c.t1, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
                                trailingIcon = { if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                                onClick = {
                                    sourceMenuOpen = false
                                    sourceLang = lang.code
                                    detectedSourceLang = null
                                },
                            )
                        }
                    }
                }

                Box(
                    modifier = Modifier
                        .size(26.dp)
                        .clip(CircleShape)
                        .clickable(enabled = canSwap) {
                            val currentSrc = effectiveSourceForSwap
                            val currentDst = resolvedTargetLang
                            if (currentSrc != "auto" && currentSrc != currentDst) {
                                sourceLang = currentDst
                                targetMode = currentSrc
                                resolvedTargetLang = currentSrc
                                detectedSourceLang = null
                            }
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.swapHoriz,
                        t("互换源语言与目标语言"),
                        tint = if (canSwap) YY.c.t2 else YY.c.t3.copy(alpha = 0.4f),
                        modifier = Modifier.size(13.dp),
                    )
                }

                Box {
                    val autoResolvedLabel = TranslateLanguageHelper.label(autoTargetFor(sourceText), languages)
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(YY.c.inset)
                            .clickable { targetMenuOpen = true }
                            .padding(horizontal = 9.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(targetPickerTitle, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1)
                        Icon(Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                    }
                    DropdownMenu(expanded = targetMenuOpen, onDismissRequest = { targetMenuOpen = false }, containerColor = YY.c.card) {
                        DropdownMenuItem(
                            text = {
                                Text(
                                    t("自动选择（%@）", autoResolvedLabel),
                                    color = YY.c.t1,
                                    fontWeight = if (targetMode == "auto") FontWeight.SemiBold else FontWeight.Normal,
                                )
                            },
                            trailingIcon = { if (targetMode == "auto") Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                            onClick = {
                                targetMenuOpen = false
                                targetMode = "auto"
                            },
                        )
                        HorizontalDivider(color = YY.c.line)
                        for (lang in languages) {
                            val selected = targetMode == lang.code
                            DropdownMenuItem(
                                text = { Text(lang.nativeName, color = YY.c.t1, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
                                trailingIcon = { if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                                onClick = {
                                    targetMenuOpen = false
                                    targetMode = lang.code
                                    resolvedTargetLang = lang.code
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

                if (enginesLoaded && rows.isEmpty()) {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 22.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            t("未开启任何翻译引擎"),
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = YY.c.t1,
                        )
                        Text(
                            t("请前往翻译设置开启免费引擎，或配置书伴 AI 精翻。"),
                            fontSize = 11.5.sp,
                            color = YY.c.t3,
                        )
                        Spacer(Modifier.height(2.dp))
                        YYButton(
                            title = t("前往翻译设置"),
                            kind = ButtonKind.Main,
                            size = ButtonSize.Small,
                            onClick = openSettings,
                        )
                    }
                }

                rows.forEachIndexed { idx, row ->
                    if (idx > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                            TranslateBrandOrb(row.orb, size = 20.dp)
                            Text(row.name, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            row.provider?.let { prov ->
                                TranslatePricingBadge(translateProviderPricing(prov.kind), compact = true)
                            }
                            (row.state as? TranslateItemState.Done)?.let { done ->
                                Text("${done.latencyMs} ms", fontSize = 10.sp, color = YY.c.t3)
                            }
                            Spacer(Modifier.weight(1f))
                            (row.state as? TranslateItemState.Done)?.let { done ->
                                Box(
                                    Modifier.size(26.dp).clip(CircleShape).clickable {
                                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                                            .setPrimaryClip(ClipData.newPlainText("", done.text))
                                        model.show(Library.Toast(Library.Toast.Icon.Check, t("已复制译文"), ""))
                                    },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.copy, t("复制译文"), tint = YY.c.t2, modifier = Modifier.size(13.dp))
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
                                TranslateItemState.Loading -> Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = YY.c.t3)
                                    Text(t("翻译中…"), fontSize = 12.sp, color = YY.c.t3)
                                }
                                is TranslateItemState.Done -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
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
                                is TranslateItemState.Failed -> Row(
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
                                TranslateItemState.IdleAI -> Row(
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
                                model.show(Library.Toast(Library.Toast.Icon.Check, t("已加入生词本"), word))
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

private val CAMEL_SPLIT_RE = Regex("(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])")
private val EXCLUDED_PROCESS_TEXT_RE = Regex("""(?:^|[^a-z])(?:tts|speech|texttospeech|readaloud)(?:[^a-z]|$)""")
private val TRANSLATE_APP_PRIORITY_RE = Regex("""(?:^|[^a-z])(?:translate|translator|translation|deepl|dict|dictionary|eudic|youdao|papago|reverso)(?:[^a-z]|$)""")

private fun tokenizeComponentName(raw: String): String =
    CAMEL_SPLIT_RE.replace(raw, " ").lowercase()

internal fun isExcludedProcessTextTarget(
    packageName: String,
    className: String,
    ownPackageName: String,
): Boolean {
    if (packageName.equals(ownPackageName, ignoreCase = true)) return true
    val pkg = tokenizeComponentName(packageName)
    val cls = tokenizeComponentName(className)
    return EXCLUDED_PROCESS_TEXT_RE.containsMatchIn(pkg) || EXCLUDED_PROCESS_TEXT_RE.containsMatchIn(cls)
}

internal fun translateAppPriority(packageName: String, className: String): Int {
    val pkg = tokenizeComponentName(packageName)
    val cls = tokenizeComponentName(className)
    return if (TRANSLATE_APP_PRIORITY_RE.containsMatchIn(pkg) || TRANSLATE_APP_PRIORITY_RE.containsMatchIn(cls)) 0 else 1
}

private fun externalTranslateApps(context: Context): List<ResolveInfo> {
    val intent = Intent(Intent.ACTION_PROCESS_TEXT).setType("text/plain")
    val ownPkg = context.packageName
    return context.packageManager.queryIntentActivities(intent, 0)
        .filterNot { info ->
            isExcludedProcessTextTarget(info.activityInfo.packageName, info.activityInfo.name, ownPkg)
        }
        .sortedBy { info ->
            translateAppPriority(info.activityInfo.packageName, info.activityInfo.name)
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
    val supportedLangs = remember { translateSupportedLanguages() }
    var langPrefs by remember { mutableStateOf(TranslateLanguageHelper.loadPrefs(core)) }
    var primaryLangMenuOpen by remember { mutableStateOf(false) }
    var secondaryLangMenuOpen by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<TranslateProviderConfig?>(null) }
    var addingNew by remember { mutableStateOf(false) }
    var version by remember { mutableIntStateOf(0) }
    var pingStates by remember { mutableStateOf<Map<String, TranslatePingState>>(emptyMap()) }
    val pingJobs = remember { mutableMapOf<String, Job>() }

    DisposableEffect(Unit) {
        onDispose {
            pingJobs.values.forEach { it.cancel() }
            pingJobs.clear()
        }
    }

    fun ping(prov: TranslateProviderConfig) {
        pingJobs.remove(prov.id)?.cancel()
        pingStates = pingStates + (prov.id to TranslatePingState.Busy)
        pingJobs[prov.id] = scope.launch {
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
        langPrefs = withContext(Dispatchers.IO) { TranslateLanguageHelper.loadPrefs(core) }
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
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                Text(prov.name, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                TranslatePricingBadge(translateProviderPricing(prov.kind), compact = true)
                            }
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
            Row(
                modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(t("首选目标语言"), style = YY.font(11.5f), color = YY.c.t1)
                    Text(t("翻译外文时的默认目标语言"), style = YY.font(10f), color = YY.c.t3)
                }
                Box {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(YY.c.inset)
                            .clickable { primaryLangMenuOpen = true }
                            .padding(horizontal = 9.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(TranslateLanguageHelper.label(langPrefs.primaryTarget, supportedLangs), fontSize = 11.5.sp, color = YY.c.t2)
                        Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                    }
                    DropdownMenu(expanded = primaryLangMenuOpen, onDismissRequest = { primaryLangMenuOpen = false }, containerColor = YY.c.card) {
                        for (lang in supportedLangs) {
                            val selected = lang.code == langPrefs.primaryTarget
                            DropdownMenuItem(
                                text = { Text(lang.nativeName, color = YY.c.t1, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
                                trailingIcon = { if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                                onClick = {
                                    primaryLangMenuOpen = false
                                    scope.launch {
                                        val saved = withContext(Dispatchers.IO) {
                                            runCatching { core.setTranslateLanguagePrefs(TranslateLanguagePrefs(lang.code, langPrefs.secondaryTarget)) }.getOrNull()
                                        }
                                        if (saved != null) langPrefs = saved
                                    }
                                },
                            )
                        }
                    }
                }
            }
        }
        row {
            Row(
                modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(t("第二目标语言"), style = YY.font(11.5f), color = YY.c.t1)
                    Text(t("选中文字已是首选语言时自动互译"), style = YY.font(10f), color = YY.c.t3)
                }
                Box {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(YY.c.inset)
                            .clickable { secondaryLangMenuOpen = true }
                            .padding(horizontal = 9.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(TranslateLanguageHelper.label(langPrefs.secondaryTarget, supportedLangs), fontSize = 11.5.sp, color = YY.c.t2)
                        Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                    }
                    DropdownMenu(expanded = secondaryLangMenuOpen, onDismissRequest = { secondaryLangMenuOpen = false }, containerColor = YY.c.card) {
                        for (lang in supportedLangs) {
                            val selected = lang.code == langPrefs.secondaryTarget
                            DropdownMenuItem(
                                text = { Text(lang.nativeName, color = YY.c.t1, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
                                trailingIcon = { if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) },
                                onClick = {
                                    secondaryLangMenuOpen = false
                                    scope.launch {
                                        val saved = withContext(Dispatchers.IO) {
                                            runCatching { core.setTranslateLanguagePrefs(TranslateLanguagePrefs(langPrefs.primaryTarget, lang.code)) }.getOrNull()
                                        }
                                        if (saved != null) langPrefs = saved
                                    }
                                },
                            )
                        }
                    }
                }
            }
        }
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

private fun kindIsFreeLLM(kind: TranslateProviderKind): Boolean =
    kind == TranslateProviderKind.ZHIPU_FREE ||
        kind == TranslateProviderKind.SILICON_FLOW_FREE ||
        kind == TranslateProviderKind.XIAOMI_MIMO

private fun kindHasModel(kind: TranslateProviderKind): Boolean =
    kind == TranslateProviderKind.BILIBILI_TRANSLATE || kindIsFreeLLM(kind)

internal fun providerSubtitle(p: TranslateProviderConfig): String {
    val pricing = translateProviderPricing(p.kind)
    val hasKey = TranslatePrefs.apiKey(p.id).isNotEmpty()
    return when (p.kind) {
        TranslateProviderKind.MICROSOFT_EDGE -> p.endpoint.ifEmpty { pricing.detail }
        TranslateProviderKind.GOOGLE_FREE -> p.endpoint.ifEmpty { pricing.detail }
        TranslateProviderKind.BILIBILI_TRANSLATE -> {
            val model = p.bodyTemplate.trim()
            if (model.isNotEmpty()) "${pricing.badge} · $model" else p.endpoint.ifEmpty { pricing.detail }
        }
        TranslateProviderKind.MY_MEMORY -> if (hasKey) t("已填邮箱 · 每日 5 万字免费") else pricing.detail
        TranslateProviderKind.LINGVA -> p.endpoint.ifEmpty { "https://lingva.ml" }
        TranslateProviderKind.ZHIPU_FREE,
        TranslateProviderKind.SILICON_FLOW_FREE,
        TranslateProviderKind.XIAOMI_MIMO -> {
            val model = p.bodyTemplate.trim().ifEmpty { pricing.defaultModel }
            if (hasKey) t("已填本机密钥 · %@", model) else t("%@ · 未填密钥", pricing.badge)
        }
        TranslateProviderKind.TENCENT_TMT -> if (hasKey) t("已保存本机 SecretId") else t("%@ · 未填密钥", pricing.badge)
        TranslateProviderKind.VOLCENGINE_MT -> if (hasKey) t("已保存本机 AccessKey") else t("%@ · 未填密钥", pricing.badge)
        TranslateProviderKind.BAIDU_FANYI -> if (hasKey) t("已保存本机 APP ID") else t("%@ · 未填密钥", pricing.badge)
        TranslateProviderKind.DEEP_L_FREE -> if (hasKey) t("已保存本机 API 密钥") else t("%@ · 未填密钥", pricing.badge)
        TranslateProviderKind.CUSTOM_HTTP -> p.endpoint.ifEmpty { pricing.detail }
    }
}

private fun kindTitle(kind: TranslateProviderKind): String = when (kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("微软翻译")
    TranslateProviderKind.GOOGLE_FREE -> t("Google 翻译")
    TranslateProviderKind.BILIBILI_TRANSLATE -> t("bilibili 翻译")
    TranslateProviderKind.MY_MEMORY -> "MyMemory"
    TranslateProviderKind.LINGVA -> "Lingva"
    TranslateProviderKind.ZHIPU_FREE -> t("智谱 GLM-4-Flash")
    TranslateProviderKind.SILICON_FLOW_FREE -> t("硅基流动免费模型")
    TranslateProviderKind.XIAOMI_MIMO -> t("小米 MiMo")
    TranslateProviderKind.TENCENT_TMT -> t("腾讯云翻译")
    TranslateProviderKind.VOLCENGINE_MT -> t("火山翻译")
    TranslateProviderKind.BAIDU_FANYI -> t("百度翻译")
    TranslateProviderKind.DEEP_L_FREE -> "DeepL"
    TranslateProviderKind.CUSTOM_HTTP -> t("自定义添加")
}

private fun kindTag(kind: TranslateProviderKind): String =
    translateProviderPricing(kind).badge

private fun kindHint(kind: TranslateProviderKind): String = when (kind) {
    TranslateProviderKind.MICROSOFT_EDGE -> t("开箱免配置免费使用（必应 Web v3 接口，支持批量翻译）；仅网络受限时填写自建镜像地址。")
    TranslateProviderKind.GOOGLE_FREE -> t("默认直连 Google 翻译，也可填入自建反向代理镜像地址。")
    TranslateProviderKind.BILIBILI_TRANSLATE -> t("B 站开源 Index-Translate 免费公网接口，免密钥开箱即用；默认 Index-Translate-35B-A3B，也可改填 Index-Translate-9B / Index-Translate-2B。")
    TranslateProviderKind.MY_MEMORY -> t("免密钥每日 5,000 字免费；选填邮箱可将免费额度提升至每日 50,000 字。")
    TranslateProviderKind.LINGVA -> t("开源 Google 翻译前端代理；公共节点偶发限流，建议替换为你自己的实例地址。")
    TranslateProviderKind.ZHIPU_FREE -> t("智谱开放平台官方永久免费模型（默认 glm-4-flash）；API 密钥仅保存在当前设备，不同步、不上传。")
    TranslateProviderKind.SILICON_FLOW_FREE -> t("硅基流动官方永久免费模型（默认 Qwen/Qwen2.5-7B-Instruct，也可填 Qwen/Qwen3-8B 等）；密钥仅存本机。")
    TranslateProviderKind.XIAOMI_MIMO -> t("小米 MiMo 开放平台限时免费模型（默认 mimo-v2-flash）；密钥仅存本机，限时活动以官方公告为准。")
    TranslateProviderKind.TENCENT_TMT -> t("每月 500 万字符免费额度；SecretId 与 SecretKey 仅保存在当前设备，不同步、不上传。")
    TranslateProviderKind.VOLCENGINE_MT -> t("每月 200 万字符免费额度，支持批量；AccessKeyId 与 SecretAccessKey 仅存本机。")
    TranslateProviderKind.BAIDU_FANYI -> t("百度翻译开放平台每月免费字符额度；APP ID 与密钥仅保存在当前设备。")
    TranslateProviderKind.DEEP_L_FREE -> t("每月 50 万字符免费，自动识别免费版（以 :fx 结尾）与专业版密钥；密钥仅存本机。")
    TranslateProviderKind.CUSTOM_HTTP -> t("支持模板变量 {{text}}、{{from}}、{{to_upper}}、{{key}}，兼容 DeepLX 与 LibreTranslate。")
}

private fun kindNeedsKey(kind: TranslateProviderKind): Boolean =
    translateProviderPricing(kind).needsKey

private fun kindNeedsSecret(kind: TranslateProviderKind): Boolean =
    translateProviderPricing(kind).needsSecret

private enum class CustomTranslateHttpFormat {
    deeplx, libreTranslate, advanced;

    companion object {
        const val DEEPLX_HEADERS = """{"Authorization":"Bearer {{key}}"}"""
        const val DEEPLX_BODY = """{"text":"{{text}}","source_lang":"{{from_upper}}","target_lang":"{{to_upper}}"}"""
        const val DEEPLX_PATH = "$.data"
        const val LIBRE_BODY = """{"q":"{{text}}","source":"{{from_short}}","target":"{{to_short}}","api_key":"{{key}}"}"""
        const val LIBRE_PATH = "$.translatedText"

        fun detect(httpMethod: String, headersJson: String, bodyTemplate: String, resultJsonPath: String): CustomTranslateHttpFormat {
            val m = httpMethod.trim().uppercase()
            val h = headersJson.trim()
            val b = bodyTemplate.trim()
            val p = resultJsonPath.trim()
            if (m != "GET" && p == DEEPLX_PATH && (b.isEmpty() || b == DEEPLX_BODY) && (h.isEmpty() || h == DEEPLX_HEADERS)) {
                return deeplx
            }
            if (m != "GET" && p == LIBRE_PATH && b == LIBRE_BODY && h.isEmpty()) {
                return libreTranslate
            }
            return advanced
        }
    }
}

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
    val context = LocalContext.current
    val pricing = remember(kind) { translateProviderPricing(kind) }
    var customFormat by remember(kind) {
        mutableStateOf(CustomTranslateHttpFormat.detect(httpMethod, headersJson, bodyTemplate, resultJsonPath))
    }
    fun applyFormat(next: CustomTranslateHttpFormat) {
        customFormat = next
        when (next) {
            CustomTranslateHttpFormat.deeplx -> {
                onMethod("POST")
                onHeaders(CustomTranslateHttpFormat.DEEPLX_HEADERS)
                onBody(CustomTranslateHttpFormat.DEEPLX_BODY)
                onJsonPath(CustomTranslateHttpFormat.DEEPLX_PATH)
            }
            CustomTranslateHttpFormat.libreTranslate -> {
                onMethod("POST")
                onHeaders("")
                onBody(CustomTranslateHttpFormat.LIBRE_BODY)
                onJsonPath(CustomTranslateHttpFormat.LIBRE_PATH)
            }
            CustomTranslateHttpFormat.advanced -> {
                if (httpMethod.isBlank()) onMethod("POST")
            }
        }
    }
    val namePlaceholder = if (kind == TranslateProviderKind.CUSTOM_HTTP) {
        when (customFormat) {
            CustomTranslateHttpFormat.deeplx -> t("如「我的 DeepLX」")
            CustomTranslateHttpFormat.libreTranslate -> t("如「我的 LibreTranslate」")
            CustomTranslateHttpFormat.advanced -> t("如「自建翻译接口」")
        }
    } else {
        t("显示名称")
    }
    val endpointPlaceholder = when (customFormat) {
        CustomTranslateHttpFormat.deeplx -> "http://127.0.0.1:1188/translate"
        CustomTranslateHttpFormat.libreTranslate -> "https://libretranslate.com/translate"
        CustomTranslateHttpFormat.advanced -> "https://example.com/translate"
    }
    ForeignPanelCard {
        if (kind == TranslateProviderKind.CUSTOM_HTTP) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("接口格式"), fontSize = 13.sp, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                YYSegments(
                    items = listOf(
                        CustomTranslateHttpFormat.deeplx to "DeepLX",
                        CustomTranslateHttpFormat.libreTranslate to "LibreTranslate",
                        CustomTranslateHttpFormat.advanced to t("自定义 JSON"),
                    ),
                    selection = customFormat,
                    onSelect = ::applyFormat,
                    small = true,
                )
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("资费类型"), fontSize = 13.sp, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                TranslatePricingBadge(pricing, compact = false)
                if (pricing.keyUrl.isNotEmpty()) {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .clickable {
                                runCatching {
                                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(pricing.keyUrl)))
                                }
                            }
                            .padding(horizontal = 4.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text(t("免费获取密钥"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.tint.accent)
                        Icon(Icons.external, null, tint = YY.tint.accent.copy(alpha = 0.75f), modifier = Modifier.size(9.dp))
                    }
                }
            }
        }
        ForeignPanelDivider()
        ForeignPanelField(t("名称"), name, onName, namePlaceholder, mono = false)
        when {
            kind == TranslateProviderKind.BILIBILI_TRANSLATE -> {
                ForeignPanelDivider()
                ForeignPanelField(t("模型"), bodyTemplate, onBody, pricing.defaultModel)
                ForeignPanelDivider()
                ForeignPanelField(t("接口地址"), endpoint, onEndpoint, t("可不填，留空直连官方"))
            }
            kindIsFreeLLM(kind) -> {
                ForeignPanelDivider()
                ForeignPanelField(t("API 密钥"), apiKey, onApiKey, t("粘贴免费 API 密钥"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("模型"), bodyTemplate, onBody, pricing.defaultModel)
                ForeignPanelDivider()
                ForeignPanelField(t("接口地址"), endpoint, onEndpoint, t("可不填，留空直连官方"))
            }
            kind == TranslateProviderKind.TENCENT_TMT -> {
                ForeignPanelDivider()
                ForeignPanelField("SecretId", apiKey, onApiKey, "AKID…")
                ForeignPanelDivider()
                ForeignPanelField("SecretKey", apiSecret, onApiSecret, t("粘贴密钥"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("地域"), endpoint, onEndpoint, "ap-guangzhou")
            }
            kind == TranslateProviderKind.VOLCENGINE_MT -> {
                ForeignPanelDivider()
                ForeignPanelField("AccessKeyId", apiKey, onApiKey, "AKLT…")
                ForeignPanelDivider()
                ForeignPanelField("SecretAccessKey", apiSecret, onApiSecret, t("粘贴密钥"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("接口地址"), endpoint, onEndpoint, t("可不填，留空直连官方"))
            }
            kind == TranslateProviderKind.BAIDU_FANYI -> {
                ForeignPanelDivider()
                ForeignPanelField("APP ID", apiKey, onApiKey, t("数字 APP ID"))
                ForeignPanelDivider()
                ForeignPanelField(t("密钥"), apiSecret, onApiSecret, t("粘贴密钥"), secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("接口地址"), endpoint, onEndpoint, t("可不填，留空直连官方"))
            }
            kind == TranslateProviderKind.DEEP_L_FREE -> {
                ForeignPanelDivider()
                ForeignPanelField(t("API 密钥"), apiKey, onApiKey, "xxxx…:fx", secret = true)
                ForeignPanelDivider()
                ForeignPanelField(t("代理地址"), endpoint, onEndpoint, t("可不填"))
            }
            kind == TranslateProviderKind.MY_MEMORY -> {
                ForeignPanelDivider()
                ForeignPanelField(t("邮箱"), apiKey, onApiKey, t("选填，提额至 5 万字/日"))
                ForeignPanelDivider()
                ForeignPanelField(t("镜像地址"), endpoint, onEndpoint, t("可不填，留空直连"))
            }
            kind == TranslateProviderKind.CUSTOM_HTTP -> {
                ForeignPanelDivider()
                ForeignPanelField(t("接口地址"), endpoint, onEndpoint, endpointPlaceholder)
                ForeignPanelDivider()
                ForeignPanelField(t("访问密钥"), apiKey, onApiKey, t("选填，未设鉴权可留空"), secret = true)
                if (customFormat == CustomTranslateHttpFormat.advanced) {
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
                    ForeignPanelField(t("请求头"), headersJson, onHeaders, t("选填 JSON"))
                    if (httpMethod == "POST") {
                        ForeignPanelDivider()
                        ForeignPanelStackedField(t("请求体"), bodyTemplate, onBody, """{"text":"{{text}}","target_lang":"{{to_upper}}"}""", caption = "{{text}} {{from}} {{to_upper}}", singleLine = false)
                    }
                    ForeignPanelDivider()
                    ForeignPanelField(t("译文路径"), resultJsonPath, onJsonPath, "$.data")
                }
            }
            else -> {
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
    val hintText = if (kind == TranslateProviderKind.CUSTOM_HTTP && customFormat != CustomTranslateHttpFormat.advanced) {
        t("只需填写名称与接口地址即可测试连接；如服务端开启了鉴权再填访问密钥，无需手写 JSON 模板。")
    } else {
        kindHint(kind)
    }
    Text(hintText, fontSize = 11.sp, color = YY.c.t3, lineHeight = 16.sp, modifier = Modifier.padding(horizontal = 6.dp))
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
    var checkJob by remember { mutableStateOf<Job?>(null) }
    var checkGen by remember { mutableIntStateOf(0) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun cancelCheck() {
        checkGen++
        checkJob?.cancel()
        checkJob = null
        checking = false
    }

    DisposableEffect(Unit) {
        onDispose { cancelCheck() }
    }

    fun openKind(k: TranslateProviderKind) {
        cancelCheck()
        pickedKind = k
        name = if (k == TranslateProviderKind.CUSTOM_HTTP) "" else kindTitle(k)
        endpoint = when (k) {
            TranslateProviderKind.TENCENT_TMT -> "ap-guangzhou"
            TranslateProviderKind.LINGVA -> "https://lingva.ml"
            else -> ""
        }
        httpMethod = "POST"
        headersJson = if (k == TranslateProviderKind.CUSTOM_HTTP) CustomTranslateHttpFormat.DEEPLX_HEADERS else ""
        bodyTemplate = if (k == TranslateProviderKind.CUSTOM_HTTP) {
            CustomTranslateHttpFormat.DEEPLX_BODY
        } else {
            ""
        }
        resultJsonPath = CustomTranslateHttpFormat.DEEPLX_PATH
        apiKey = ""
        apiSecret = ""
        errorMsg = null
    }

    ModalBottomSheet(
        onDismissRequest = {
            cancelCheck()
            onDismiss()
        },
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
                ForeignSheetHeader(title = t("添加翻译引擎"), subtitle = t("工具"), onClose = onDismiss)
                val groups = listOf(
                    t("免密钥免费") to listOf(
                        TranslateProviderKind.MICROSOFT_EDGE,
                        TranslateProviderKind.GOOGLE_FREE,
                        TranslateProviderKind.BILIBILI_TRANSLATE,
                        TranslateProviderKind.MY_MEMORY,
                        TranslateProviderKind.LINGVA,
                    ),
                    t("免费 / 限时免费大模型") to listOf(
                        TranslateProviderKind.ZHIPU_FREE,
                        TranslateProviderKind.SILICON_FLOW_FREE,
                        TranslateProviderKind.XIAOMI_MIMO,
                    ),
                    t("官方免费额度") to listOf(
                        TranslateProviderKind.TENCENT_TMT,
                        TranslateProviderKind.VOLCENGINE_MT,
                        TranslateProviderKind.BAIDU_FANYI,
                        TranslateProviderKind.DEEP_L_FREE,
                    ),
                )
                for ((gTitle, kinds) in groups) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(gTitle, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.padding(start = 4.dp))
                        kinds.chunked(2).forEach { pair ->
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                for (item in pair) {
                                    val pricing = translateProviderPricing(item)
                                    val freeHighlight = !pricing.needsKey || kindIsFreeLLM(item)
                                    Row(
                                        modifier = Modifier
                                            .weight(1f)
                                            .clip(RoundedCornerShape(10.dp))
                                            .background(YY.c.card)
                                            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                            .clickable { openKind(item) }
                                            .padding(horizontal = 10.dp, vertical = 9.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Box {
                                            TranslateBrandOrb(TranslateOrbSource.of(item), size = 20.dp)
                                            if (freeHighlight) {
                                                Box(
                                                    modifier = Modifier
                                                        .size(5.dp)
                                                        .align(Alignment.TopEnd)
                                                        .clip(RoundedCornerShape(999.dp))
                                                        .background(YY.c.ok),
                                                )
                                            }
                                        }
                                        Text(kindTitle(item), fontSize = 12.sp, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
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
                        Text(t("自定义翻译接口"), fontSize = 12.5.sp, color = YY.c.t1)
                        Text(t("兼容 DeepLX、LibreTranslate 或任意 HTTP JSON 翻译接口"), fontSize = 10.5.sp, color = YY.c.t3, maxLines = 1)
                    }
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                }
            } else {
                val filled = name.isNotBlank()
                    && (!kindNeedsKey(k) || apiKey.isNotBlank())
                    && (!kindNeedsSecret(k) || apiSecret.isNotBlank())
                    && (k != TranslateProviderKind.CUSTOM_HTTP || endpoint.isNotBlank())
                fun buildDraft() = TranslateProviderConfig(
                    id = "",
                    name = name.trim(),
                    kind = k,
                    enabled = true,
                    endpoint = endpoint,
                    httpMethod = if (k == TranslateProviderKind.CUSTOM_HTTP) httpMethod else "",
                    headersJson = if (k == TranslateProviderKind.CUSTOM_HTTP) headersJson else "",
                    bodyTemplate = if (k == TranslateProviderKind.CUSTOM_HTTP || kindHasModel(k)) bodyTemplate else "",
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
                    title = if (k == TranslateProviderKind.CUSTOM_HTTP) t("自定义翻译接口") else kindTitle(k),
                    subtitle = t("工具"),
                    onBack = { cancelCheck(); pickedKind = null; errorMsg = null },
                    leading = if (k != TranslateProviderKind.CUSTOM_HTTP) ({ TranslateBrandOrb(TranslateOrbSource.of(k), size = 20.dp) }) else null,
                    onClose = { cancelCheck(); onDismiss() },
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
                                cancelCheck()
                                val gen = ++checkGen
                                checking = true
                                errorMsg = null
                                val draft = buildDraft()
                                val creds = TranslateCredentials(apiKey.trim(), apiSecret.trim(), "")
                                checkJob = scope.launch {
                                    val res = TranslateHttpClient.execute(draft, creds, listOf("Hello world"), "en", "zh-Hans")
                                    if (checkGen != gen) return@launch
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
                            val reason = when {
                                name.isBlank() -> t("先填名称")
                                k == TranslateProviderKind.CUSTOM_HTTP && endpoint.isBlank() -> t("先填地址")
                                kindNeedsKey(k) -> t("先填密钥")
                                else -> t("先填必填项")
                            }
                            Text(reason, fontSize = 11.sp, color = YY.c.t3)
                        }
                    }
                }
                errorMsg?.let { Text(it, fontSize = 11.5.sp, color = YY.c.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
                if (name.isNotBlank() && (k != TranslateProviderKind.CUSTOM_HTTP || endpoint.isNotBlank()) && !checking) {
                    Text(
                        t("跳过检查，直接添加"),
                        fontSize = 12.sp,
                        color = YY.c.t2,
                        modifier = Modifier.clickable { cancelCheck(); saveNow(null) }.padding(horizontal = 6.dp, vertical = 2.dp),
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
    var pingJob by remember { mutableStateOf<Job?>(null) }
    var pingGen by remember { mutableIntStateOf(0) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun cancelPing() {
        pingGen++
        pingJob?.cancel()
        pingJob = null
    }

    DisposableEffect(Unit) {
        onDispose { cancelPing() }
    }

    fun currentConfig() = TranslateProviderConfig(
        id = existing.id,
        name = name.trim(),
        kind = existing.kind,
        enabled = existing.enabled,
        endpoint = endpoint,
        httpMethod = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) httpMethod else "",
        headersJson = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) headersJson else "",
        bodyTemplate = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP || kindHasModel(existing.kind)) bodyTemplate else "",
        resultJsonPath = if (existing.kind == TranslateProviderKind.CUSTOM_HTTP) resultJsonPath else "",
    )

    ModalBottomSheet(
        onDismissRequest = {
            cancelPing()
            onDismiss()
        },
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
                onClose = { cancelPing(); onDismiss() },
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
                            cancelPing()
                            val gen = ++pingGen
                            ping = TranslatePingState.Busy
                            val cfg = currentConfig()
                            val creds = TranslateCredentials(apiKey.trim(), apiSecret.trim(), "")
                            pingJob = scope.launch {
                                val res = TranslateHttpClient.execute(cfg, creds, listOf("Hello world"), "en", "zh-Hans")
                                if (pingGen != gen) return@launch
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
                            cancelPing()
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
                            cancelPing()
                            runCatching { core.removeTranslateProvider(existing.id) }
                            TranslatePrefs.clearCredentials(existing.id)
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

/** 「工具 › 多引擎翻译」共享主体内容（设置页与阅读器翻译弹窗直接复用同一份实现）。 */
@Composable
fun ToolsTranslateContent(
    core: YuyueCore,
    openCompanionSettings: () -> Unit,
) {
    TranslateSettingsSection(core)
    YYNote(t("默认内置免费多引擎翻译；API 密钥仅保存在本机加密存储，不会同步到云端。"))
    YYLabel(t("书伴 AI"))
    YYGroup {
        row {
            val current = CompanionConfig.current
            YYRow(
                title = t("书伴模型服务"),
                value = current?.takeIf { it.isReady }?.provider?.title ?: t("未配置"),
                chevron = true,
                onClick = openCompanionSettings,
            )
        }
    }
}

/** 阅读页翻译弹窗的「设置」入口：直接以 Sheet 承载「工具 › 多引擎翻译」同一配置界面。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TranslateSettingsSheet(
    core: YuyueCore,
    openCompanionSettings: () -> Unit,
    dismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.88f)) {
            Box(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                ForeignSheetHeader(title = t("多引擎翻译"), subtitle = t("工具"), onClose = dismiss)
            }
            YYPage {
                ToolsTranslateContent(core, openCompanionSettings)
            }
        }
    }
}
