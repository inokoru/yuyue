package app.yuyue.reader

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYGroup
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.WebSearchEngine
import uniffi.yuyue_core.WebSearchScope
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.rankWebSearchEngines
import uniffi.yuyue_core.resolveWebSearchUrl
import uniffi.yuyue_core.webSearchPresets

/** 自定义搜索引擎查词本地偏好（引擎列表存储在 Rust Core CRDT 跨端同步）。 */
object WebSearchPrefs {
    const val PLACEMENT = "webSearch.placement"
    const val OPEN_MODE = "webSearch.openMode"
    const val SMART_LANG = "webSearch.smartLang"

    val placement: String get() = Prefs.string(PLACEMENT, "rail")
    val openMode: String get() = Prefs.string(OPEN_MODE, "inApp")
    val smartLang: Boolean get() = Prefs.bool(SMART_LANG, true)
}

data class WebSearchRequest(
    val query: String,
    val engine: WebSearchEngine,
)

private data class WebBrandStyle(
    val glyph: String,
    val tint: Color,
    val serif: Boolean = false,
)

private fun fnv1a64(text: String): Long {
    var hash = -3750763034362895579L // 0xcbf29ce484222325UL
    for (b in text.toByteArray(Charsets.UTF_8)) {
        hash = hash xor (b.toLong() and 0xFFL)
        hash *= 1099511628211L
    }
    return hash
}

private fun brandStyleFor(engine: WebSearchEngine, dark: Boolean): WebBrandStyle {
    when (engine.id) {
        "bing" -> return WebBrandStyle("b", Color(0xFF008373))
        "google" -> return WebBrandStyle("G", Color(0xFF4285F4))
        "wiki", "enwiki" -> return WebBrandStyle("W", if (dark) Color(0xFFD4D7DD) else Color(0xFF3A3D45), serif = true)
        "zhihu" -> return WebBrandStyle("知", Color(0xFF0066FF))
        "cambridge" -> return WebBrandStyle("C", Color(0xFFC82333), serif = true)
        "eudic" -> return WebBrandStyle("欧", Color(0xFF2563EB))
        "baidu" -> return WebBrandStyle("度", Color(0xFF2932E1))
        "zdic" -> return WebBrandStyle("汉", Color(0xFF2E6F5E), serif = true)
        "douban" -> return WebBrandStyle("豆", Color(0xFF007722))
        "merriam" -> return WebBrandStyle("M", Color(0xFF1F4B7A), serif = true)
        "jisho" -> return WebBrandStyle("辞", Color(0xFF56A93B))
        "duckduckgo" -> return WebBrandStyle("D", Color(0xFFDE5833))
        "perplexity" -> return WebBrandStyle("P", Color(0xFF1FB8CD))
    }
    val host = runCatching { Uri.parse(engine.urlTemplate.replace("{q}", "q")).host.orEmpty().lowercase() }.getOrDefault("")
    if (host.contains("bing.com")) return WebBrandStyle("b", Color(0xFF008373))
    if (host.contains("google.")) return WebBrandStyle("G", Color(0xFF4285F4))
    if (host.contains("wikipedia.org")) return WebBrandStyle("W", if (dark) Color(0xFFD4D7DD) else Color(0xFF3A3D45), serif = true)
    if (host.contains("zhihu.com")) return WebBrandStyle("知", Color(0xFF0066FF))
    if (host.contains("cambridge.org")) return WebBrandStyle("C", Color(0xFFC82333), serif = true)
    if (host.contains("eudic.net")) return WebBrandStyle("欧", Color(0xFF2563EB))

    val palette = listOf(
        Color(0xFF2563EB),
        Color(0xFF0EA5A4),
        Color(0xFF6366F1),
        Color(0xFF059669),
        Color(0xFFE11D48),
        Color(0xFF7C3AED),
    )
    val idx = ((fnv1a64(engine.id) ushr 1) % palette.size.toLong()).toInt()
    val first = engine.name.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "?"
    return WebBrandStyle(first, palette[idx])
}

/** 方向 ①：纯图标品牌圆点（浅色清透底 + 品牌色标）。 */
@Composable
fun WebSearchBrandOrb(
    engine: WebSearchEngine,
    size: Dp = 24.dp,
    active: Boolean = false,
) {
    val dark = YY.c.t1.luminance() > 0.5f
    val st = remember(engine.id, engine.urlTemplate, engine.name, dark) { brandStyleFor(engine, dark) }
    val bg = if (active) st.tint else st.tint.copy(alpha = if (dark) 0.22f else 0.12f)
    val stroke = if (active) st.tint else st.tint.copy(alpha = if (dark) 0.36f else 0.20f)
    val fg = if (active) Color.White else st.tint

    Box(
        modifier = Modifier
            .size(size)
            .clip(CircleShape)
            .background(bg)
            .border(if (active) 1.dp else 0.6.dp, stroke, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = st.glyph,
            fontSize = (size.value * 0.48f).sp,
            fontWeight = if (st.serif) FontWeight.Bold else FontWeight.SemiBold,
            fontFamily = if (st.serif) FontFamily.Serif else FontFamily.SansSerif,
            color = fg,
            maxLines = 1,
        )
    }
}

/** 选词卡附加的品牌圆点快捷查词栏（Placement A 底栏 / Placement B 抽屉）。 */
@Composable
fun WebSearchOrbsStrip(
    core: YuyueCore,
    query: String,
    onSelect: (WebSearchEngine) -> Unit,
) {
    val smartLang by rememberPref(WebSearchPrefs.SMART_LANG, true)
    var engines by remember { mutableStateOf<List<WebSearchEngine>>(emptyList()) }
    LaunchedEffect(core, query) {
        engines = withContext(Dispatchers.IO) { runCatching { core.webSearchEngines() }.getOrDefault(emptyList()) }
    }
    val ranked = remember(engines, query, smartLang) {
        if (engines.isEmpty()) emptyList() else rankWebSearchEngines(engines, query, smartLang)
    }
    if (ranked.isEmpty()) return

    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(40.dp)
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.search, contentDescription = null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
            Row(
                modifier = Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                for (engine in ranked) {
                    Box(
                        modifier = Modifier
                            .size(30.dp)
                            .clip(CircleShape)
                            .clickable(onClickLabel = t("用 %@ 搜索", engine.name)) { onSelect(engine) },
                        contentAlignment = Alignment.Center,
                    ) {
                        WebSearchBrandOrb(engine = engine, size = 25.dp)
                    }
                }
            }
        }
    }
}

/** 根据用户偏好在应用内打开查词底栏，或直接跳系统浏览器。 */
fun openWebSearch(
    context: Context,
    engine: WebSearchEngine,
    query: String,
    onOpenInApp: (WebSearchRequest) -> Unit,
) {
    val trimmed = query.trim()
    if (trimmed.isEmpty()) return
    if (WebSearchPrefs.openMode == "external") {
        val url = runCatching { resolveWebSearchUrl(engine.urlTemplate, trimmed) }.getOrNull() ?: return
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    } else {
        onOpenInApp(WebSearchRequest(trimmed, engine))
    }
}

/** 应用内轻量网页查词底栏（支持顶部品牌圆点一键切换引擎、外部浏览器打开、复制摘录）。 */
@SuppressLint("SetJavaScriptEnabled")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WebSearchSheet(
    model: ReaderModel,
    initial: WebSearchRequest,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val smartLang by rememberPref(WebSearchPrefs.SMART_LANG, true)
    var current by remember(initial) { mutableStateOf(initial) }
    var engines by remember { mutableStateOf<List<WebSearchEngine>>(listOf(initial.engine)) }
    var progress by remember { mutableIntStateOf(10) }
    var pageTitle by remember { mutableStateOf("") }
    var reloadToken by remember { mutableIntStateOf(0) }

    LaunchedEffect(model.core) {
        val loaded = withContext(Dispatchers.IO) { runCatching { model.core.webSearchEngines() }.getOrDefault(emptyList()) }
        if (loaded.isNotEmpty()) engines = loaded
    }

    val ranked = remember(engines, current.query, smartLang) {
        rankWebSearchEngines(engines, current.query, smartLang)
    }
    val resolvedUrl = remember(current) {
        runCatching { resolveWebSearchUrl(current.engine.urlTemplate, current.query) }.getOrNull()
    }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                WebSearchBrandOrb(engine = current.engine, size = 24.dp, active = true)
                Column(Modifier.weight(1f)) {
                    Text(current.query, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        if (pageTitle.isBlank()) current.engine.name else "${current.engine.name} · $pageTitle",
                        fontSize = 11.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                Box(
                    Modifier.size(32.dp).clip(CircleShape).clickable { reloadToken++ },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.sync, t("刷新"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                }
                if (resolvedUrl != null) {
                    Box(
                        Modifier.size(32.dp).clip(CircleShape).clickable {
                            runCatching {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(resolvedUrl)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                        },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.external, t("外部浏览器打开"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    }
                    Box(
                        Modifier.size(32.dp).clip(CircleShape).clickable {
                            val snippet = "[${current.engine.name}] ${current.query}\n$resolvedUrl"
                            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                                .setPrimaryClip(ClipData.newPlainText("", snippet))
                            model.show(Library.Toast(Library.Toast.Icon.Check, t("已复制查词链接"), current.query))
                        },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.noteEdit, t("摘录"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    }
                }
                Box(
                    Modifier.size(30.dp).clip(CircleShape).background(YY.c.inset).clickable { dismiss() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
                }
            }

            if (ranked.size > 1) {
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (eng in ranked) {
                        val on = eng.id == current.engine.id
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(if (on) YY.c.inset else Color.Transparent)
                                .clickable {
                                    current = current.copy(engine = eng)
                                    pageTitle = ""
                                }
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            WebSearchBrandOrb(engine = eng, size = 18.dp, active = on)
                            Text(
                                eng.name,
                                fontSize = 11.5.sp,
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (on) YY.c.t1 else YY.c.t2,
                                maxLines = 1,
                            )
                        }
                    }
                }
            }

            if (progress in 1..99) {
                LinearProgressIndicator(
                    progress = { progress / 100f },
                    modifier = Modifier.fillMaxWidth().height(2.dp),
                    color = YY.c.t2,
                    trackColor = Color.Transparent,
                )
            } else {
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
            }

            if (resolvedUrl != null) {
                AndroidView(
                    modifier = Modifier.fillMaxWidth().height(480.dp),
                    factory = { ctx ->
                        WebView(ctx).apply {
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            webViewClient = WebViewClient()
                            webChromeClient = object : WebChromeClient() {
                                override fun onProgressChanged(view: WebView?, newProgress: Int) {
                                    progress = newProgress
                                }

                                override fun onReceivedTitle(view: WebView?, title: String?) {
                                    if (!title.isNullOrBlank()) pageTitle = title
                                }
                            }
                            tag = "$resolvedUrl#$reloadToken"
                            loadUrl(resolvedUrl)
                        }
                    },
                    update = { web ->
                        val targetTag = "$resolvedUrl#$reloadToken"
                        if (web.tag != targetTag) {
                            web.tag = targetTag
                            web.loadUrl(resolvedUrl)
                        }
                    },
                    onRelease = { it.destroy() },
                )
            } else {
                Box(Modifier.fillMaxWidth().height(220.dp), contentAlignment = Alignment.Center) {
                    Text(t("无效的搜索引擎链接模板"), color = YY.c.t2, fontSize = 13.sp)
                }
            }
        }
    }
}

// MARK: - Settings UI (`ForeignPage`)

@Composable
fun WebSearchSettingsSection(core: YuyueCore) {
    var placement by rememberPref(WebSearchPrefs.PLACEMENT, "rail")
    var openMode by rememberPref(WebSearchPrefs.OPEN_MODE, "inApp")
    var smartLang by rememberPref(WebSearchPrefs.SMART_LANG, true)
    var engines by remember { mutableStateOf<List<WebSearchEngine>>(emptyList()) }
    var editing by remember { mutableStateOf<WebSearchEngine?>(null) }
    var addingNew by remember { mutableStateOf(false) }
    var version by remember { mutableIntStateOf(0) }

    LaunchedEffect(core, version) {
        engines = withContext(Dispatchers.IO) { runCatching { core.webSearchEngines() }.getOrDefault(emptyList()) }
    }

    YYGroup {
        row {
            Column(Modifier.fillMaxWidth().padding(vertical = YY.s(8)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                Text(t("选词栏入口"), style = YY.font(11.5f), color = YY.c.t1)
                YYSegments(
                    listOf("rail" to t("底栏"), "drawer" to t("抽屉"), "off" to t("关闭")),
                    placement,
                    { placement = it },
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        row {
            Column(Modifier.fillMaxWidth().padding(vertical = YY.s(8)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                Text(t("打开方式"), style = YY.font(11.5f), color = YY.c.t1)
                YYSegments(
                    listOf("inApp" to t("应用内浮窗"), "external" to t("外部浏览器")),
                    openMode,
                    { openMode = it },
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        row {
            YYRow(t("按选词语言智能排序"), trailing = {
                Switch(
                    checked = smartLang,
                    onCheckedChange = { smartLang = it },
                    colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line),
                )
            })
        }
    }

    Spacer(Modifier.height(YY.s(8)))

    YYGroup {
        engines.forEachIndexed { idx, engine ->
            row {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(6)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .clickable { editing = engine },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                    ) {
                        WebSearchBrandOrb(engine = engine, size = 24.dp)
                        Column(Modifier.weight(1f)) {
                            Text(engine.name, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1, maxLines = 1)
                            val host = runCatching {
                                Uri.parse(engine.urlTemplate.replace("{q}", "q").replace("%s", "q").replace("@", "q")).host
                            }.getOrNull() ?: engine.urlTemplate
                            Text("${scopeTitle(engine.scope)} · $host", style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (engines.size > 1) {
                        Row(horizontalArrangement = Arrangement.spacedBy(1.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable(enabled = idx > 0) {
                                    val ids = engines.map { it.id }.toMutableList()
                                    ids[idx] = ids[idx - 1].also { ids[idx - 1] = ids[idx] }
                                    runCatching { core.orderWebSearchEngines(ids) }
                                    version++
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.chevronUp, t("上移"), tint = if (idx > 0) YY.c.t3 else YY.c.t3.copy(alpha = 0.3f), modifier = Modifier.size(12.dp))
                            }
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable(enabled = idx < engines.lastIndex) {
                                    val ids = engines.map { it.id }.toMutableList()
                                    ids[idx] = ids[idx + 1].also { ids[idx + 1] = ids[idx] }
                                    runCatching { core.orderWebSearchEngines(ids) }
                                    version++
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.chevronDown, t("下移"), tint = if (idx < engines.lastIndex) YY.c.t3 else YY.c.t3.copy(alpha = 0.3f), modifier = Modifier.size(12.dp))
                            }
                        }
                    }
                    Switch(
                        checked = engine.enabled,
                        onCheckedChange = { on ->
                            runCatching { core.saveWebSearchEngine(engine.copy(enabled = on)) }
                            version++
                        },
                        colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line),
                    )
                }
            }
        }
        row {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { addingNew = true }
                    .padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
            ) {
                Box(
                    Modifier.size(24.dp).clip(CircleShape).background(YY.c.inset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                }
                Text(t("添加搜索引擎"), style = YY.font(11.5f), color = YY.c.t2, modifier = Modifier.weight(1f))
                Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
            }
        }
    }

    if (addingNew) {
        WebSearchAddSheet(
            core = core,
            initialExistingUrls = engines.mapTo(mutableSetOf()) { it.urlTemplate },
            onAdded = { version++ },
            onDismiss = { addingNew = false },
        )
    }
    editing?.let { eng ->
        WebSearchEditSheet(
            core = core,
            existing = eng,
            onSaved = {
                editing = null
                version++
            },
            onDismiss = { editing = null },
        )
    }
}

private fun scopeTitle(scope: WebSearchScope): String = when (scope) {
    WebSearchScope.ALL -> t("通用")
    WebSearchScope.CHINESE -> t("中文优先")
    WebSearchScope.FOREIGN -> t("外文优先")
}

@Composable
internal fun ForeignSheetHeader(
    title: String,
    subtitle: String,
    onBack: (() -> Unit)? = null,
    leading: (@Composable () -> Unit)? = null,
    onClose: () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (onBack != null) {
            Box(
                Modifier.size(28.dp).clip(CircleShape).clickable(onClick = onBack),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
            }
        }
        leading?.invoke()
        Row(
            modifier = Modifier.weight(1f),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle, fontSize = 12.sp, color = YY.c.t3, maxLines = 1)
        }
        Box(
            Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable(onClick = onClose),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(12.dp))
        }
    }
}

@Composable
internal fun ForeignPanelCard(content: @Composable () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp)),
    ) {
        content()
    }
}

@Composable
internal fun ForeignPanelDivider() {
    Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp).height(0.5.dp).background(YY.c.line))
}

@Composable
internal fun ForeignPanelField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    mono: Boolean = true,
    secret: Boolean = false,
) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(label, fontSize = 13.sp, color = YY.c.t1)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            if (value.isEmpty()) {
                Text(
                    placeholder,
                    fontSize = if (mono) 12.sp else 13.sp,
                    fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default,
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = true,
                textStyle = TextStyle(
                    fontSize = if (mono) 12.sp else 13.sp,
                    fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default,
                    color = YY.c.t1,
                    textAlign = TextAlign.End,
                ),
                cursorBrush = SolidColor(YY.c.t1),
                visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
internal fun ForeignPanelStackedField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    chips: List<Pair<String, () -> Unit>> = emptyList(),
    caption: String? = null,
    singleLine: Boolean = true,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(label, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            if (chips.isNotEmpty()) {
                chips.forEach { (chipLabel, onClick) ->
                    Text(
                        chipLabel,
                        fontSize = 10.5.sp,
                        fontFamily = FontFamily.Monospace,
                        color = YY.c.t2,
                        modifier = Modifier
                            .clip(RoundedCornerShape(5.dp))
                            .background(YY.c.inset)
                            .clickable(onClick = onClick)
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            } else if (caption != null) {
                Text(caption, fontSize = 10.sp, color = YY.c.t3, maxLines = 1)
            }
        }
        Box(Modifier.fillMaxWidth()) {
            if (value.isEmpty()) {
                Text(placeholder, fontSize = 12.sp, fontFamily = FontFamily.Monospace, color = YY.c.t3, maxLines = 2)
            }
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = singleLine,
                maxLines = if (singleLine) 1 else 4,
                textStyle = TextStyle(fontSize = 12.sp, fontFamily = FontFamily.Monospace, color = YY.c.t1),
                cursorBrush = SolidColor(YY.c.t1),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun WebSearchFormFields(
    name: String,
    onName: (String) -> Unit,
    urlTemplate: String,
    onUrl: (String) -> Unit,
    scope: WebSearchScope,
    onScope: (WebSearchScope) -> Unit,
) {
    ForeignPanelCard {
        ForeignPanelField(label = t("名称"), value = name, onValueChange = onName, placeholder = t("比如 汉典、豆瓣"), mono = false)
        ForeignPanelDivider()
        ForeignPanelStackedField(
            label = t("搜索地址"),
            value = urlTemplate,
            onValueChange = onUrl,
            placeholder = "https://www.bing.com/search?q={q}",
            chips = listOf("{q}", "%s", "@").map { tok -> tok to { onUrl(urlTemplate + tok) } },
        )
        ForeignPanelDivider()
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(t("优先语种"), fontSize = 13.sp, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            YYSegments(
                listOf(WebSearchScope.ALL to t("通用"), WebSearchScope.CHINESE to t("中文"), WebSearchScope.FOREIGN to t("外文")),
                scope,
                onScope,
                small = true,
                modifier = Modifier.width(174.dp),
            )
        }
    }
    val preview = remember(urlTemplate) { runCatching { resolveWebSearchUrl(urlTemplate.trim(), "fortune") }.getOrNull() }
    Text(
        preview ?: t("在地址中放入 {q}、%s 或 @ 作为选中词占位符。"),
        fontSize = if (preview != null) 10.5.sp else 11.sp,
        fontFamily = if (preview != null) FontFamily.Monospace else FontFamily.Default,
        color = YY.c.t3,
        maxLines = 2,
        overflow = TextOverflow.Ellipsis,
        modifier = Modifier.padding(horizontal = 6.dp),
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun WebSearchAddSheet(
    core: YuyueCore,
    initialExistingUrls: Set<String>,
    onAdded: () -> Unit,
    onDismiss: () -> Unit,
) {
    val allPresets = remember { webSearchPresets() }
    var customStep by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var existingUrls by remember { mutableStateOf(initialExistingUrls) }
    var name by remember { mutableStateOf("") }
    var urlTemplate by remember { mutableStateOf("") }
    var scope by remember { mutableStateOf(WebSearchScope.ALL) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (!customStep) {
                ForeignSheetHeader(title = t("添加搜索引擎"), subtitle = t("外文"), onClose = onDismiss)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(38.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.inset)
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
                    Box(Modifier.weight(1f)) {
                        if (query.isEmpty()) Text(t("搜索网站或词典"), fontSize = 12.5.sp, color = YY.c.t3)
                        BasicTextField(
                            value = query,
                            onValueChange = { query = it },
                            singleLine = true,
                            textStyle = TextStyle(fontSize = 12.5.sp, color = YY.c.t1),
                            cursorBrush = SolidColor(YY.c.t1),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                val q = query.trim().lowercase()
                val filtered = allPresets.filter { q.isEmpty() || it.name.lowercase().contains(q) || it.urlTemplate.lowercase().contains(q) }
                val groups = listOf(
                    WebSearchScope.FOREIGN to t("外文与词典"),
                    WebSearchScope.CHINESE to t("中文与百科"),
                    WebSearchScope.ALL to t("综合搜索"),
                )
                Column(
                    modifier = Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).weight(1f, fill = false),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    for ((gScope, gTitle) in groups) {
                        val items = filtered.filter { it.scope == gScope }
                        if (items.isEmpty()) continue
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(gTitle, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.padding(start = 4.dp))
                            items.chunked(2).forEach { pair ->
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    for (preset in pair) {
                                        val added = preset.urlTemplate in existingUrls
                                        Row(
                                            modifier = Modifier
                                                .weight(1f)
                                                .height(42.dp)
                                                .clip(RoundedCornerShape(10.dp))
                                                .background(YY.c.card)
                                                .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                                .alpha(if (added) 0.56f else 1f)
                                                .clickable(enabled = !added) {
                                                    runCatching {
                                                        core.saveWebSearchEngine(
                                                            WebSearchEngine(preset.id, preset.name, preset.urlTemplate, preset.scope, true),
                                                        )
                                                    }.onSuccess { saved ->
                                                        existingUrls = existingUrls + saved.urlTemplate
                                                        onAdded()
                                                    }
                                                }
                                                .padding(horizontal = 10.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        ) {
                                            WebSearchBrandOrb(engine = preset, size = 20.dp)
                                            Text(preset.name, fontSize = 12.sp, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                            if (added) Icon(Icons.check, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                                        }
                                    }
                                    if (pair.size == 1) Spacer(Modifier.weight(1f))
                                }
                            }
                        }
                    }
                    if (filtered.isEmpty()) {
                        Text(t("未找到匹配预设，可在下方自定义添加"), fontSize = 12.sp, color = YY.c.t3, modifier = Modifier.padding(vertical = 28.dp).align(Alignment.CenterHorizontally))
                    }
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                        .clickable {
                            errorMsg = null
                            customStep = true
                        }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    Column(Modifier.weight(1f)) {
                        Text(t("自定义添加"), fontSize = 12.5.sp, color = YY.c.t1)
                        Text(t("支持 {q}、%s 或 Via 风格 @ 占位符"), fontSize = 10.5.sp, color = YY.c.t3, maxLines = 1)
                    }
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                }
            } else {
                val canSave = name.isNotBlank() && remember(urlTemplate) { runCatching { resolveWebSearchUrl(urlTemplate.trim(), "q") }.isSuccess }
                ForeignSheetHeader(title = t("自定义添加"), subtitle = t("外文"), onBack = { customStep = false }, onClose = onDismiss)
                WebSearchFormFields(name, { name = it }, urlTemplate, { urlTemplate = it }, scope, { scope = it })
                ForeignPanelCard {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .alpha(if (canSave) 1f else 0.55f)
                            .clickable(enabled = canSave) {
                                runCatching {
                                    core.saveWebSearchEngine(WebSearchEngine("", name.trim(), urlTemplate.trim(), scope, true))
                                }.onSuccess {
                                    onAdded()
                                    onDismiss()
                                }.onFailure { errorMsg = Library.message(it) }
                            }
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.add, null, tint = YY.c.ok, modifier = Modifier.size(15.dp))
                        Text(t("添加到搜索引擎"), fontSize = 13.sp, color = YY.c.ok, modifier = Modifier.weight(1f))
                        if (!canSave) Text(t("先填名称与链接"), fontSize = 11.sp, color = YY.c.t3)
                    }
                }
                errorMsg?.let { Text(it, fontSize = 11.5.sp, color = YY.c.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun WebSearchEditSheet(
    core: YuyueCore,
    existing: WebSearchEngine,
    onSaved: () -> Unit,
    onDismiss: () -> Unit,
) {
    var name by remember(existing) { mutableStateOf(existing.name) }
    var urlTemplate by remember(existing) { mutableStateOf(existing.urlTemplate) }
    var scope by remember(existing) { mutableStateOf(existing.scope) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    val canSave = name.isNotBlank() && remember(urlTemplate) { runCatching { resolveWebSearchUrl(urlTemplate.trim(), "q") }.isSuccess }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ForeignSheetHeader(
                title = existing.name,
                subtitle = t("搜索引擎"),
                leading = { WebSearchBrandOrb(engine = existing, size = 22.dp) },
                onClose = onDismiss,
            )
            WebSearchFormFields(name, { name = it }, urlTemplate, { urlTemplate = it }, scope, { scope = it })
            ForeignPanelCard {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .alpha(if (canSave) 1f else 0.55f)
                        .clickable(enabled = canSave) {
                            runCatching {
                                core.saveWebSearchEngine(WebSearchEngine(existing.id, name.trim(), urlTemplate.trim(), scope, existing.enabled))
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
                            runCatching { core.removeWebSearchEngine(existing.id) }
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
