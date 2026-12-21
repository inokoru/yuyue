package app.yuyue.reader

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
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
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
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
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYGroup
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import uniffi.yuyue_core.WebSearchEngine
import uniffi.yuyue_core.WebSearchScope
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.rankWebSearchEngines
import uniffi.yuyue_core.resolveWebSearchUrl
import uniffi.yuyue_core.webSearchExtractHtmlIcons
import uniffi.yuyue_core.webSearchFaviconUrls
import uniffi.yuyue_core.webSearchPresets

/** 自定义搜索引擎查词本地偏好（引擎列表存储在 Rust Core CRDT 跨端同步）。 */
object WebSearchPrefs {
    const val PLACEMENT = "webSearch.placement"
    const val LAST_ACTIVE_PLACEMENT = "webSearch.lastActivePlacement"
    const val OPEN_MODE = "webSearch.openMode"
    const val SMART_LANG = "webSearch.smartLang"
    const val DEFAULT_PLACEMENT = "off"

    val openMode: String get() = Prefs.string(OPEN_MODE, "inApp")
}

data class WebSearchRequest(
    val query: String,
    val engine: WebSearchEngine,
)

internal data class WebBrandStyle(
    val glyph: String,
    val tint: Color,
)

private fun fnv1a64(text: String): Long {
    var hash = -3750763034362895579L // 0xcbf29ce484222325UL
    for (b in text.toByteArray(Charsets.UTF_8)) {
        hash = hash xor (b.toLong() and 0xFFL)
        hash *= 1099511628211L
    }
    return hash
}

internal fun extractSearchHost(urlTemplate: String): String {
    val normalized = urlTemplate
        .trim()
        .replace("{q}", "q")
        .replace("%s", "q")
        .replace("@", "q")
    val direct = runCatching { java.net.URI(normalized).host }.getOrNull()
    if (!direct.isNullOrEmpty()) return direct.lowercase()
    val beforeQuery = normalized.substringBefore('?').substringBefore('#')
    return runCatching { java.net.URI(beforeQuery).host.orEmpty().lowercase() }.getOrDefault("")
}

internal fun isAllowedWebUrl(url: String?): Boolean {
    val raw = url?.trim() ?: return false
    if (raw.isEmpty()) return false
    val scheme = raw.substringBefore(':', "").lowercase()
    return scheme == "http" || scheme == "https"
}

internal fun shouldAllowWebViewNavigation(url: String?): Boolean {
    val raw = url?.trim() ?: return false
    if (raw.isEmpty()) return false
    val scheme = raw.substringBefore(':', "").lowercase()
    return scheme == "http" || scheme == "https" || scheme == "about"
}

/** 网站图标加载前或离线时的通用首字占位样式（不硬编码特定网站）。 */
internal fun fallbackBrandStyle(engine: WebSearchEngine): WebBrandStyle {
    val palette = listOf(
        Color(0xFF2563EB),
        Color(0xFF0EA5A4),
        Color(0xFF6366F1),
        Color(0xFF059669),
        Color(0xFFE11D48),
        Color(0xFF7C3AED),
    )
    val idx = java.lang.Long.remainderUnsigned(fnv1a64(engine.id), palette.size.toLong()).toInt()
    val trimmed = engine.name.trim()
    val first = if (trimmed.isEmpty()) {
        "?"
    } else {
        val cp = trimmed.codePointAt(0)
        String(Character.toChars(cp)).uppercase()
    }
    return WebBrandStyle(first, palette[idx])
}

/** 网站真实 Favicon 拉取与内存/磁盘双层缓存（支持 PNG / JPEG / WebP / ICO 多分辨率选最大帧）。 */
internal object WebSearchFaviconCache {
    private const val MAX_ICON_BYTES = 512 * 1024
    private const val MAX_HTML_BYTES = 64 * 1024
    private const val DISK_TTL_MS = 14L * 24 * 60 * 60 * 1000
    private const val USER_AGENT = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"

    private val http: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .build()
    }

    private val mem = ConcurrentHashMap<String, ImageBitmap>()
    private val failed = ConcurrentHashMap.newKeySet<String>()
    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<ImageBitmap?>>()

    private fun originOf(urlTemplate: String): Pair<String, List<String>>? {
        val direct = runCatching { webSearchFaviconUrls(urlTemplate) }.getOrDefault(emptyList())
        if (direct.isEmpty()) return null
        val origin = direct.first().substringBefore("/apple-touch-icon.png")
        return origin to direct
    }

    private fun cacheKey(origin: String): String =
        java.lang.Long.toUnsignedString(fnv1a64(origin), 16).padStart(16, '0')

    fun peek(urlTemplate: String): ImageBitmap? {
        val (origin, _) = originOf(urlTemplate) ?: return null
        return mem[origin]
    }

    suspend fun load(context: Context, urlTemplate: String): ImageBitmap? {
        val (origin, directUrls) = originOf(urlTemplate) ?: return null
        mem[origin]?.let { return it }
        if (failed.contains(origin)) return null

        val fresh = CompletableDeferred<ImageBitmap?>()
        val existing = inFlight.putIfAbsent(origin, fresh)
        if (existing != null) return existing.await()

        val result = try {
            withContext(Dispatchers.IO) {
                val cacheDir = File(context.cacheDir, "web-search-favicons").apply { mkdirs() }
                val cacheFile = File(cacheDir, "${cacheKey(origin)}.img")
                if (cacheFile.isFile && System.currentTimeMillis() - cacheFile.lastModified() < DISK_TTL_MS) {
                    runCatching { cacheFile.readBytes() }.getOrNull()?.let { cachedBytes ->
                        decodeFaviconBitmap(cachedBytes)?.let { bmp ->
                            val img = bmp.asImageBitmap()
                            mem[origin] = img
                            return@withContext img
                        }
                    }
                }

                // 1. Direct website origin icon candidates (apple-touch-icon.png, favicon.ico).
                for (url in directUrls) {
                    val fetched = fetchIconBytes(url) ?: continue
                    val bmp = decodeFaviconBitmap(fetched) ?: continue
                    runCatching { cacheFile.writeBytes(fetched) }
                    val img = bmp.asImageBitmap()
                    mem[origin] = img
                    return@withContext img
                }

                // 2. Fallback: inspect homepage HTML <link rel="icon" / "apple-touch-icon">.
                val page = fetchHtmlHead("$origin/")
                if (page != null) {
                    val htmlIcons = runCatching {
                        webSearchExtractHtmlIcons(page.first, page.second)
                    }.getOrDefault(emptyList())
                    for (url in htmlIcons.take(4)) {
                        val fetched = fetchIconBytes(url) ?: continue
                        val bmp = decodeFaviconBitmap(fetched) ?: continue
                        runCatching { cacheFile.writeBytes(fetched) }
                        val img = bmp.asImageBitmap()
                        mem[origin] = img
                        return@withContext img
                    }
                }

                failed.add(origin)
                null
            }
        } finally {
            inFlight.remove(origin, fresh)
        }
        fresh.complete(result)
        return result
    }

    private fun fetchIconBytes(url: String): ByteArray? {
        if (!isAllowedWebUrl(url)) return null
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", USER_AGENT)
            .header("Accept", "image/png,image/webp,image/x-icon,image/*;q=0.8,*/*;q=0.5")
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val contentType = resp.header("Content-Type").orEmpty().lowercase()
                if (contentType.contains("text/html") || contentType.contains("svg")) return@use null
                val body = resp.body ?: return@use null
                val len = body.contentLength()
                if (len > MAX_ICON_BYTES) return@use null
                val stream = body.byteStream()
                val buf = ByteArray(8192)
                val out = java.io.ByteArrayOutputStream()
                while (true) {
                    val n = stream.read(buf)
                    if (n <= 0) break
                    if (out.size() + n > MAX_ICON_BYTES) return@use null
                    out.write(buf, 0, n)
                }
                out.toByteArray().takeIf { it.isNotEmpty() }
            }
        }.getOrNull()
    }

    private fun fetchHtmlHead(url: String): Pair<String, String>? {
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", USER_AGENT)
            .header("Accept", "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5")
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val body = resp.body ?: return@use null
                val stream = body.byteStream()
                val buf = ByteArray(8192)
                val out = java.io.ByteArrayOutputStream()
                while (out.size() < MAX_HTML_BYTES) {
                    val toRead = minOf(buf.size, MAX_HTML_BYTES - out.size())
                    val n = stream.read(buf, 0, toRead)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                }
                val html = out.toString(Charsets.UTF_8.name())
                val finalUrl = resp.request.url.toString()
                html to finalUrl
            }
        }.getOrNull()
    }
}

private fun isPngHeader(bytes: ByteArray, offset: Int): Boolean =
    offset + 8 <= bytes.size &&
        bytes[offset] == 0x89.toByte() &&
        bytes[offset + 1] == 0x50.toByte() &&
        bytes[offset + 2] == 0x4E.toByte() &&
        bytes[offset + 3] == 0x47.toByte() &&
        bytes[offset + 4] == 0x0D.toByte() &&
        bytes[offset + 5] == 0x0A.toByte() &&
        bytes[offset + 6] == 0x1A.toByte() &&
        bytes[offset + 7] == 0x0A.toByte()

/** Decodes PNG/JPEG/WebP/GIF/BMP and multi-frame Windows `.ico` (picking the highest-resolution frame). */
internal fun decodeFaviconBitmap(bytes: ByteArray): Bitmap? {
    if (bytes.size < 8) return null
    if (bytes[0] == 0.toByte() && bytes[1] == 0.toByte() && bytes[2] == 1.toByte() && bytes[3] == 0.toByte()) {
        decodeIcoBestBitmap(bytes)?.let { return it }
    }
    return runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
        .getOrNull()
        ?.takeIf { it.width >= 8 && it.height >= 8 }
}

private data class IcoEntry(val width: Int, val height: Int, val bpp: Int, val size: Int, val offset: Int)

private fun decodeIcoBestBitmap(bytes: ByteArray): Bitmap? {
    if (bytes.size < 6) return null
    val bb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
    val count = bb.getShort(4).toInt() and 0xFFFF
    if (count <= 0 || count > 64 || 6 + count * 16 > bytes.size) return null

    val entries = ArrayList<IcoEntry>(count)
    for (i in 0 until count) {
        val base = 6 + i * 16
        val rawW = bytes[base].toInt() and 0xFF
        val rawH = bytes[base + 1].toInt() and 0xFF
        val w = if (rawW == 0) 256 else rawW
        val h = if (rawH == 0) 256 else rawH
        val bpp = bb.getShort(base + 6).toInt() and 0xFFFF
        val size = bb.getInt(base + 8)
        val offset = bb.getInt(base + 12)
        if (size > 0 && offset >= 6 && offset.toLong() + size.toLong() <= bytes.size.toLong()) {
            entries.add(IcoEntry(w, h, bpp, size, offset))
        }
    }
    entries.sortWith(compareByDescending<IcoEntry> { it.width * it.height }.thenByDescending { it.bpp })

    for (e in entries) {
        if (isPngHeader(bytes, e.offset)) {
            val bmp = runCatching { BitmapFactory.decodeByteArray(bytes, e.offset, e.size) }.getOrNull()
            if (bmp != null && bmp.width >= 8 && bmp.height >= 8) return bmp
        } else {
            val bmp = decodeIcoDib(bytes, e.offset, e.size, e.width, e.height)
            if (bmp != null && bmp.width >= 8 && bmp.height >= 8) return bmp
        }
    }
    return null
}

private fun decodeIcoDib(bytes: ByteArray, offset: Int, size: Int, entryW: Int, entryH: Int): Bitmap? {
    if (size < 40 || offset + 40 > bytes.size) return null
    val bb = ByteBuffer.wrap(bytes, offset, size).order(ByteOrder.LITTLE_ENDIAN)
    val headerSize = bb.getInt(0)
    if (headerSize < 40 || headerSize > size) return null
    val biW = bb.getInt(4)
    val biH = bb.getInt(8)
    val bpp = bb.getShort(14).toInt() and 0xFFFF
    val compression = bb.getInt(16)
    val colorsUsed = bb.getInt(32)
    if (compression != 0) return null // BI_RGB only

    val width = if (biW > 0) biW else entryW
    val topDown = biH < 0
    val rawH = kotlin.math.abs(biH)
    val height = when {
        rawH == entryH * 2 -> entryH
        rawH > 0 -> rawH / 2
        else -> entryH
    }
    if (width <= 0 || height <= 0 || width > 512 || height > 512) return null
    if (bpp != 32 && bpp != 24 && bpp != 8 && bpp != 4 && bpp != 1) return null

    val paletteCount = when {
        bpp <= 8 -> if (colorsUsed > 0) colorsUsed else (1 shl bpp)
        else -> 0
    }
    val paletteOffset = offset + headerSize
    val pixelOffset = paletteOffset + paletteCount * 4
    val rowStride = ((width * bpp + 31) / 32) * 4
    val xorSize = rowStride * height
    if (pixelOffset + xorSize > offset + size) return null

    val maskOffset = pixelOffset + xorSize
    val maskStride = ((width + 31) / 32) * 4
    val hasMask = maskOffset + maskStride * height <= offset + size

    val palette = if (paletteCount > 0) {
        IntArray(paletteCount) { i ->
            val p = paletteOffset + i * 4
            val b = bytes[p].toInt() and 0xFF
            val g = bytes[p + 1].toInt() and 0xFF
            val r = bytes[p + 2].toInt() and 0xFF
            (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }
    } else {
        IntArray(0)
    }

    val pixels = IntArray(width * height)
    var hasNonZeroAlpha = false
    for (row in 0 until height) {
        val dstY = if (topDown) row else (height - 1 - row)
        val srcRow = pixelOffset + row * rowStride
        val dstRow = dstY * width
        when (bpp) {
            32 -> for (x in 0 until width) {
                val p = srcRow + x * 4
                val b = bytes[p].toInt() and 0xFF
                val g = bytes[p + 1].toInt() and 0xFF
                val r = bytes[p + 2].toInt() and 0xFF
                val a = bytes[p + 3].toInt() and 0xFF
                if (a != 0) hasNonZeroAlpha = true
                pixels[dstRow + x] = (a shl 24) or (r shl 16) or (g shl 8) or b
            }
            24 -> for (x in 0 until width) {
                val p = srcRow + x * 3
                val b = bytes[p].toInt() and 0xFF
                val g = bytes[p + 1].toInt() and 0xFF
                val r = bytes[p + 2].toInt() and 0xFF
                pixels[dstRow + x] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
            8 -> for (x in 0 until width) {
                val idx = bytes[srcRow + x].toInt() and 0xFF
                pixels[dstRow + x] = if (idx < palette.size) palette[idx] else 0
            }
            4 -> for (x in 0 until width) {
                val byteVal = bytes[srcRow + (x ushr 1)].toInt() and 0xFF
                val idx = if ((x and 1) == 0) (byteVal ushr 4) else (byteVal and 0x0F)
                pixels[dstRow + x] = if (idx < palette.size) palette[idx] else 0
            }
            1 -> for (x in 0 until width) {
                val byteVal = bytes[srcRow + (x ushr 3)].toInt() and 0xFF
                val idx = (byteVal ushr (7 - (x and 7))) and 1
                pixels[dstRow + x] = if (idx < palette.size) palette[idx] else 0
            }
        }
    }

    if ((bpp < 32 || !hasNonZeroAlpha) && hasMask) {
        for (row in 0 until height) {
            val dstY = if (topDown) row else (height - 1 - row)
            val mRow = maskOffset + row * maskStride
            val dstRow = dstY * width
            for (x in 0 until width) {
                val transparent = ((bytes[mRow + (x ushr 3)].toInt() ushr (7 - (x and 7))) and 1) != 0
                val rgb = pixels[dstRow + x] and 0x00FFFFFF
                pixels[dstRow + x] = if (transparent) 0 else (0xFF shl 24) or rgb
            }
        }
    } else if (bpp == 32 && !hasNonZeroAlpha) {
        for (i in pixels.indices) {
            pixels[i] = (0xFF shl 24) or (pixels[i] and 0x00FFFFFF)
        }
    }

    return runCatching { Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888) }.getOrNull()
}

/** 搜索引擎网站图标（优先加载网站真实 Favicon，加载前或离线时回退到首字占位）。 */
@Composable
fun WebSearchBrandOrb(
    engine: WebSearchEngine,
    size: Dp = 24.dp,
    active: Boolean = false,
) {
    val context = LocalContext.current
    val dark = YY.c.t1.luminance() > 0.5f
    var icon by remember(engine.urlTemplate) { mutableStateOf(WebSearchFaviconCache.peek(engine.urlTemplate)) }
    LaunchedEffect(engine.urlTemplate) {
        if (icon == null) {
            icon = WebSearchFaviconCache.load(context, engine.urlTemplate)
        }
    }
    val shape = RoundedCornerShape(size * 0.28f)
    val loaded = icon
    if (loaded != null) {
        val plateBg = if (dark) Color(0xFFF2F1ED) else Color.White
        val borderColor = if (active) YY.tint.accent else YY.c.line
        Box(
            modifier = Modifier
                .size(size)
                .clip(shape)
                .background(plateBg)
                .border(if (active) 1.25.dp else 0.6.dp, borderColor, shape)
                .padding(size * 0.12f),
            contentAlignment = Alignment.Center,
        ) {
            Image(
                bitmap = loaded,
                contentDescription = null,
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(size * 0.16f)),
            )
        }
    } else {
        val st = remember(engine.id, engine.name) { fallbackBrandStyle(engine) }
        val bg = if (active) st.tint else st.tint.copy(alpha = if (dark) 0.22f else 0.12f)
        val stroke = if (active) st.tint else st.tint.copy(alpha = if (dark) 0.36f else 0.20f)
        val fg = if (active) Color.White else st.tint

        Box(
            modifier = Modifier
                .size(size)
                .clip(shape)
                .background(bg)
                .border(if (active) 1.dp else 0.6.dp, stroke, shape),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = st.glyph,
                fontSize = (size.value * 0.48f).sp,
                fontWeight = FontWeight.SemiBold,
                color = fg,
                maxLines = 1,
            )
        }
    }
}

/** 选词卡附加的品牌圆点快捷查词栏（Placement A 底栏 / Placement B 抽屉）。 */
@Composable
fun WebSearchOrbsStrip(
    core: YuyueCore,
    query: String,
    columns: Int = 5,
    horizontalPadding: Dp = 4.dp,
    trailingGutter: Dp = 0.dp,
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

    val colCount = columns.coerceAtLeast(1)
    val rows = remember(ranked, colCount) { ranked.chunked(colCount) }
    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        val gridModifier = if (rows.size > 2) {
            Modifier.fillMaxWidth().heightIn(max = 148.dp).verticalScroll(rememberScrollState())
        } else {
            Modifier.fillMaxWidth()
        }
        Column(
            modifier = gridModifier.padding(horizontal = horizontalPadding, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            for (row in rows) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (i in 0 until colCount) {
                        if (i < row.size) {
                            val engine = row[i]
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 48.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable(onClickLabel = t("用 %@ 搜索", engine.name)) { onSelect(engine) }
                                    .padding(horizontal = 2.dp, vertical = 4.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
                            ) {
                                WebSearchBrandOrb(engine = engine, size = 24.dp)
                                Text(
                                    engine.name,
                                    fontSize = 10.sp,
                                    color = YY.c.t2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        } else {
                            Spacer(Modifier.weight(1f))
                        }
                    }
                    if (trailingGutter > 0.dp) {
                        Spacer(Modifier.width(trailingGutter))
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
    var currentPageUrl by remember(initial) { mutableStateOf<String?>(null) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }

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
    val activeUrl = currentPageUrl?.takeIf { isAllowedWebUrl(it) } ?: resolvedUrl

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
                    Modifier.size(32.dp).clip(CircleShape).clickable { webViewRef?.reload() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.sync, t("刷新"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                }
                if (activeUrl != null) {
                    Box(
                        Modifier.size(32.dp).clip(CircleShape).clickable {
                            runCatching {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(activeUrl)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                        },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.external, t("外部浏览器打开"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    }
                    Box(
                        Modifier.size(32.dp).clip(CircleShape).clickable {
                            val snippet = "[${current.engine.name}] ${current.query}\n$activeUrl"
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
                                    currentPageUrl = null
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
                        object : WebView(ctx) {
                            private var lastTouchY = 0f

                            override fun onTouchEvent(event: android.view.MotionEvent?): Boolean {
                                when (event?.actionMasked) {
                                    android.view.MotionEvent.ACTION_DOWN -> {
                                        lastTouchY = event.y
                                        parent?.requestDisallowInterceptTouchEvent(true)
                                    }
                                    android.view.MotionEvent.ACTION_MOVE -> {
                                        val dy = event.y - lastTouchY
                                        lastTouchY = event.y
                                        // Yield downward drag to the ModalBottomSheet only when already at the top.
                                        val draggingDownAtTop = dy > 0f && !canScrollVertically(-1)
                                        parent?.requestDisallowInterceptTouchEvent(!draggingDownAtTop)
                                    }
                                    android.view.MotionEvent.ACTION_UP,
                                    android.view.MotionEvent.ACTION_CANCEL,
                                    -> parent?.requestDisallowInterceptTouchEvent(false)
                                }
                                return super.onTouchEvent(event)
                            }
                        }.apply {
                            isVerticalScrollBarEnabled = true
                            overScrollMode = WebView.OVER_SCROLL_IF_CONTENT_SCROLLS
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.useWideViewPort = true
                            settings.loadWithOverviewMode = true
                            settings.setSupportZoom(true)
                            settings.builtInZoomControls = true
                            settings.displayZoomControls = false
                            webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                                    return !shouldAllowWebViewNavigation(request?.url?.toString())
                                }

                                @Deprecated("Deprecated in Java")
                                override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean {
                                    return !shouldAllowWebViewNavigation(url)
                                }

                                override fun onPageFinished(view: WebView?, url: String?) {
                                    if (isAllowedWebUrl(url)) currentPageUrl = url
                                }

                                override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
                                    if (isAllowedWebUrl(url)) currentPageUrl = url
                                }
                            }
                            webChromeClient = object : WebChromeClient() {
                                override fun onProgressChanged(view: WebView?, newProgress: Int) {
                                    progress = newProgress
                                }

                                override fun onReceivedTitle(view: WebView?, title: String?) {
                                    if (!title.isNullOrBlank()) pageTitle = title
                                }
                            }
                            webViewRef = this
                            tag = resolvedUrl
                            loadUrl(resolvedUrl)
                        }
                    },
                    update = { web ->
                        webViewRef = web
                        if (web.tag != resolvedUrl) {
                            web.tag = resolvedUrl
                            currentPageUrl = null
                            web.loadUrl(resolvedUrl)
                        }
                    },
                    onRelease = { web ->
                        if (webViewRef === web) webViewRef = null
                        web.destroy()
                    },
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
    var placement by rememberPref(WebSearchPrefs.PLACEMENT, WebSearchPrefs.DEFAULT_PLACEMENT)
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
                    { next ->
                        placement = next
                        if (next != "off") Prefs.set(WebSearchPrefs.LAST_ACTIVE_PLACEMENT, next)
                    },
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
                            val host = extractSearchHost(engine.urlTemplate).ifEmpty { engine.urlTemplate }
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
            initialExistingIds = engines.mapTo(mutableSetOf()) { it.id },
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

private sealed interface WebSearchAddStep {
    data object Pick : WebSearchAddStep
    data class Preset(val engine: WebSearchEngine) : WebSearchAddStep
    data object Custom : WebSearchAddStep
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun WebSearchAddSheet(
    core: YuyueCore,
    initialExistingIds: Set<String>,
    initialExistingUrls: Set<String>,
    onAdded: () -> Unit,
    onDismiss: () -> Unit,
) {
    val allPresets = remember { webSearchPresets() }
    var step by remember { mutableStateOf<WebSearchAddStep>(WebSearchAddStep.Pick) }
    var query by remember { mutableStateOf("") }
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
            when (val cur = step) {
                WebSearchAddStep.Pick -> {
                    ForeignSheetHeader(title = t("添加搜索引擎"), subtitle = t("工具"), onClose = onDismiss)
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
                                            val added = preset.id in initialExistingIds || preset.urlTemplate in initialExistingUrls
                                            Row(
                                                modifier = Modifier
                                                    .weight(1f)
                                                    .height(42.dp)
                                                    .clip(RoundedCornerShape(10.dp))
                                                    .background(YY.c.card)
                                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                                    .alpha(if (added) 0.56f else 1f)
                                                    .clickable(enabled = !added) {
                                                        name = preset.name
                                                        urlTemplate = preset.urlTemplate
                                                        scope = preset.scope
                                                        errorMsg = null
                                                        step = WebSearchAddStep.Preset(preset)
                                                    }
                                                    .padding(horizontal = 10.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            ) {
                                                WebSearchBrandOrb(engine = preset, size = 20.dp)
                                                Text(preset.name, fontSize = 12.sp, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                                if (added) Icon(Icons.check, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                                                else Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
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
                                name = ""
                                urlTemplate = ""
                                scope = WebSearchScope.ALL
                                errorMsg = null
                                step = WebSearchAddStep.Custom
                            }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                        Column(Modifier.weight(1f)) {
                            Text(t("自定义添加"), fontSize = 12.5.sp, color = YY.c.t1)
                            Text(t("支持 {q}、%s 或 @ 查询占位符"), fontSize = 10.5.sp, color = YY.c.t3, maxLines = 1)
                        }
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                    }
                }
                is WebSearchAddStep.Preset, WebSearchAddStep.Custom -> {
                    val preset = (cur as? WebSearchAddStep.Preset)?.engine
                    val canSave = name.isNotBlank() && remember(urlTemplate) { runCatching { resolveWebSearchUrl(urlTemplate.trim(), "q") }.isSuccess }
                    ForeignSheetHeader(
                        title = preset?.name ?: t("自定义添加"),
                        subtitle = t("工具"),
                        onBack = { step = WebSearchAddStep.Pick; errorMsg = null },
                        leading = preset?.let { p -> { WebSearchBrandOrb(engine = p, size = 20.dp) } },
                        onClose = onDismiss,
                    )
                    WebSearchFormFields(name, { name = it }, urlTemplate, { urlTemplate = it }, scope, { scope = it })
                    ForeignPanelCard {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .alpha(if (canSave) 1f else 0.55f)
                                .clickable(enabled = canSave) {
                                    val targetId = preset?.id?.takeIf { it !in initialExistingIds }.orEmpty()
                                    runCatching {
                                        core.saveWebSearchEngine(WebSearchEngine(targetId, name.trim(), urlTemplate.trim(), scope, true))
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
