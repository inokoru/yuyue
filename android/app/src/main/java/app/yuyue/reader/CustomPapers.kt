package app.yuyue.reader

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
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
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Appearance
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYPaper
import app.yuyue.design.YYSegments
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CustomPaper
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.PaperHsl
import uniffi.yuyue_core.PaperImageMode
import uniffi.yuyue_core.PaperTexture
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.paperBgFromImageColor
import uniffi.yuyue_core.paperColor
import uniffi.yuyue_core.paperColors
import uniffi.yuyue_core.paperHsl
import uniffi.yuyue_core.paperImageUrl
import uniffi.yuyue_core.paperPalette
import uniffi.yuyue_core.paperStyle
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.random.Random

/** 我的纸, as on Apple: the papers the reader made, after the six presets. Their colours come
 *  from the core, so every device draws the same page. */
object Papers {
    var list by mutableStateOf<List<CustomPaper>>(emptyList())
        private set
    /** Goes up whenever a paper is made, changed or removed: open pages take it again. */
    var version by mutableIntStateOf(0)
        private set
    private var tokens = mapOf<String, YYPaper>()
    private val imagePaths = ConcurrentHashMap<String, String>()
    @Volatile private var core: YuyueCore? = null

    fun load(core: YuyueCore) {
        this.core = core
        val fresh = runCatching { core.customPapers() }.getOrNull() ?: emptyList()
        if (fresh == list) return
        list = fresh
        tokens = emptyMap()
        imagePaths.clear()
        version++
    }

    fun importImage(data: ByteArray): String? {
        val core = core ?: return null
        val file = core.importPaperImage(data)
        core.paperImagePath(file)?.let { imagePaths[file] = it }
        return file
    }

    fun imagePath(file: String?): String? {
        if (file.isNullOrEmpty()) return null
        imagePaths[file]?.let { return it }
        val path = core?.paperImagePath(file) ?: return null
        imagePaths[file] = path
        return path
    }

    fun imageURL(custom: CustomPaper?): String? {
        val file = custom?.bgImage ?: return null
        if (imagePath(file) == null) return null
        return paperImageUrl(file)
    }

    fun tokens(id: String): YYPaper? = tokens[id] ?: list.firstOrNull { it.id == id }?.let { customTokens(it) }?.also { tokens = tokens + (id to it) }

    fun paper(id: String?): CustomPaper? = id?.let { i -> list.firstOrNull { it.id == i } }

    fun save(paper: CustomPaper): CustomPaper? {
        val core = core ?: return null
        val saved = core.saveCustomPaper(paper)
        load(core)
        return saved
    }

    fun delete(id: String) {
        val core = core ?: return
        runCatching { core.deleteCustomPaper(id) }
        load(core)
    }

    /** 撤销 after 删除. */
    fun restore(id: String) {
        val core = core ?: return
        runCatching { core.restoreCustomPaper(id) }
        load(core)
    }

    fun rename(paper: CustomPaper, name: String) {
        val clean = name.trim().take(20)
        if (clean.isEmpty() || clean == paper.name) return
        runCatching { save(paper.copy(name = clean)) }
    }

    /** ＋ starts from the current settings: a copy of 我的纸, or the made colour closest to the
     *  preset. No name: the core gives it one on 完成. */
    fun newDraft(settings: ReaderSettings): CustomPaper {
        val resolved = PaperAppearance.resolve(settings)
        resolved.custom?.let { return it.copy(id = "", name = "") }
        val p = resolved.preset
        val night = p == Paper.DARK || p == Paper.KAMI_NIGHT
        val made = paperPalette(night).swatches
        val start = if (night) made[0] else made[when (p) { Paper.KAMI -> 1; Paper.SAGE -> 2; Paper.EINK -> 5; else -> 0 }]
        return CustomPaper(
            "", "", start.color, null,
            if (p == Paper.PLAIN || p == Paper.DARK) Paper.PLAIN else Paper.KAMI,
            if (p == Paper.EINK) PaperTexture.GRAIN else PaperTexture.NONE,
        )
    }

    /** 复制一张: straight onto the shelf of papers, named 豆沙绿 2 and so on. */
    fun duplicate(mine: CustomPaper): CustomPaper? {
        val base = mine.name.replace(Regex(" \\d+$"), "")
        val taken = list.map { it.name }.toSet()
        val name = generateSequence(2) { it + 1 }.map { "$base $it" }.first { it !in taken }
        return runCatching { save(mine.copy(id = "", name = name)) }.getOrNull()
    }
}

/** 我的纸: its colours over the typography of the preset it reads like. */
fun customTokens(p: CustomPaper): YYPaper {
    val c = paperColors(p)
    val preset = c.preset.tokens
    return YYPaper(
        id = p.id, name = p.name, isDark = c.dark, hasNoiseTexture = p.texture != PaperTexture.NONE,
        bg = hexColor(c.bg), ink = hexColor(c.ink), ink2 = hexColor(c.ink2), line = hexColor(c.line), accent = hexColor(c.accent),
        hl = hexColor(c.hl), wave = hexColor(c.wave), glass = hexColor(c.glass), main = hexColor(c.main), onMain = hexColor(c.onMain),
        paperAccent = hexColor(c.paperAccent), text = preset.text, title = preset.title, meta = preset.meta,
    )
}

/** The paper the page is on: 我的纸 when it is one (and still there), else the preset. */
val ReaderSettings.paperTokens: YYPaper get() = customPaper?.let { Papers.tokens(it) } ?: paper.tokens

/** The paper as the swatches know it: a 我的纸 id, or a preset's. */
val ReaderSettings.paperChoice: String get() = customPaper?.takeIf { Papers.paper(it) != null } ?: paper.tokens.id

/** 纸色跟随外观: pairs light and dark papers with the app's effective appearance (`浅色` / `深色` / `跟随系统`)
 *  and remembers the reader's preferred paper for each side without overwriting synced day settings at night. */
object PaperAppearance {
    const val FOLLOW_KEY = "paper.followAppearance"
    const val LIGHT_KEY = "paper.light"
    const val DARK_KEY = "paper.dark"

    data class Resolved(val preset: Paper, val custom: CustomPaper?) {
        val tokens: YYPaper get() = custom?.let { Papers.tokens(it.id) ?: customTokens(it) } ?: preset.tokens
        val choiceID: String get() = custom?.id ?: preset.tokens.id
        val isDark: Boolean get() = custom?.let { paperColors(it).dark } ?: preset.tokens.isDark
        val texture: PaperTexture get() = custom?.texture ?: if (preset == Paper.EINK) PaperTexture.GRAIN else PaperTexture.NONE
    }

    /** Increments whenever follow, appearance, or remembered light/dark slots change. */
    var version by mutableIntStateOf(0)
        private set

    @Volatile private var darkFlag = false
    @Volatile private var initialized = false
    @Volatile private var followFlag = true
    @Volatile private var lightSlot: String? = null
    @Volatile private var darkSlot: String? = null

    private fun ensureLoaded() {
        if (initialized || !Prefs.isReady) return
        followFlag = Prefs.bool(FOLLOW_KEY, true)
        lightSlot = Prefs.string(LIGHT_KEY, "").ifEmpty { null }
        darkSlot = Prefs.string(DARK_KEY, "").ifEmpty { null }
        initialized = true
    }

    val follow: Boolean
        get() {
            val _v = version
            ensureLoaded()
            return followFlag
        }

    val isDark: Boolean
        get() {
            val _v = version
            return darkFlag
        }

    fun syncAppearance(dark: Boolean) {
        ensureLoaded()
        if (darkFlag == dark) return
        darkFlag = dark
        if (followFlag) version++
    }

    fun syncFromContext(context: android.content.Context) {
        ensureLoaded()
        val mode = if (Prefs.isReady) Prefs.string(Appearance.KEY, Appearance.SYSTEM) else Appearance.SYSTEM
        val dark = when (mode) {
            Appearance.LIGHT -> false
            Appearance.DARK -> true
            else -> (context.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) == android.content.res.Configuration.UI_MODE_NIGHT_YES
        }
        syncAppearance(dark)
    }

    fun reloadFromPrefs() {
        if (!Prefs.isReady) return
        val next = Prefs.bool(FOLLOW_KEY, true)
        lightSlot = Prefs.string(LIGHT_KEY, "").ifEmpty { null }
        darkSlot = Prefs.string(DARK_KEY, "").ifEmpty { null }
        initialized = true
        if (next != followFlag) {
            followFlag = next
            version++
        }
    }

    fun raw(settings: ReaderSettings): Resolved {
        val mine = Papers.paper(settings.customPaper)
        return if (mine != null) Resolved(paperColors(mine).preset, mine) else Resolved(settings.paper, null)
    }

    fun resolve(settings: ReaderSettings, dark: Boolean = isDark): Resolved {
        val _v = version
        ensureLoaded()
        return resolveForThread(settings, dark)
    }

    /** Safe to call from WebView's background `shouldInterceptRequest` thread (no Compose snapshot reads). */
    fun resolveForThread(settings: ReaderSettings, dark: Boolean = darkFlag): Resolved {
        ensureLoaded()
        val base = raw(settings)
        if (!followFlag) return base
        if (base.isDark == dark) return base
        val savedID = if (dark) darkSlot else lightSlot
        if (savedID != null) {
            val saved = resolveID(savedID)
            if (saved != null && saved.isDark == dark) return saved
        }
        return Resolved(pairedPreset(base, dark), null)
    }

    private fun resolveID(id: String): Resolved? {
        presetFromID(id)?.let { return Resolved(it, null) }
        Papers.paper(id)?.let { return Resolved(paperColors(it).preset, it) }
        return null
    }

    private fun presetFromID(id: String): Paper? = when (id) {
        "plain" -> Paper.PLAIN
        "dark" -> Paper.DARK
        "kami" -> Paper.KAMI
        "kaminight" -> Paper.KAMI_NIGHT
        "sage" -> Paper.SAGE
        "eink" -> Paper.EINK
        else -> null
    }

    fun pairedPreset(base: Resolved, dark: Boolean): Paper {
        val layout = base.custom?.layout ?: base.preset
        return when {
            (layout == Paper.PLAIN || layout == Paper.DARK) && !dark -> Paper.PLAIN
            (layout == Paper.PLAIN || layout == Paper.DARK) && dark -> Paper.DARK
            !dark -> Paper.KAMI
            else -> Paper.KAMI_NIGHT
        }
    }

    fun pick(preset: Paper, settings: ReaderSettings, apply: ((ReaderSettings) -> ReaderSettings) -> Unit) {
        pick(Resolved(preset, null), settings, apply)
    }

    fun pick(custom: CustomPaper, settings: ReaderSettings, apply: ((ReaderSettings) -> ReaderSettings) -> Unit) {
        pick(Resolved(paperColors(custom).preset, custom), settings, apply)
    }

    /** One-tap switch between light and dark paper, remembering each polarity's choice. */
    fun togglePolarity(settings: ReaderSettings, apply: ((ReaderSettings) -> ReaderSettings) -> Unit) {
        ensureLoaded()
        val current = resolveForThread(settings)
        val wantDark = !current.isDark
        remember(current.choiceID, current.isDark)
        val savedID = if (wantDark) darkSlot else lightSlot
        val target = savedID?.let { resolveID(it) }?.takeIf { it.isDark == wantDark }
            ?: Resolved(pairedPreset(current, wantDark), null)
        pick(target, settings, apply)
    }

    private fun pick(chosen: Resolved, settings: ReaderSettings, apply: ((ReaderSettings) -> ReaderSettings) -> Unit) {
        ensureLoaded()
        val base = raw(settings)
        remember(chosen.choiceID, chosen.isDark)

        if (followFlag) {
            if (chosen.isDark == darkFlag) {
                if (base.isDark == chosen.isDark) {
                    apply { it.copy(paper = chosen.preset, customPaper = chosen.custom?.id) }
                } else if (!darkFlag) {
                    if (darkSlot == null) remember(base.choiceID, true)
                    apply { it.copy(paper = chosen.preset, customPaper = chosen.custom?.id) }
                } else {
                    version++
                }
            } else {
                if (base.isDark == darkFlag) remember(base.choiceID, darkFlag)
                setFollowRaw(false)
                apply { it.copy(paper = chosen.preset, customPaper = chosen.custom?.id) }
            }
        } else {
            apply { it.copy(paper = chosen.preset, customPaper = chosen.custom?.id) }
        }
    }

    fun setFollow(on: Boolean, settings: ReaderSettings, apply: ((ReaderSettings) -> ReaderSettings) -> Unit) {
        ensureLoaded()
        if (on == followFlag) return
        if (!on) {
            val visible = resolveForThread(settings)
            val base = raw(settings)
            if (base.isDark != visible.isDark) {
                remember(base.choiceID, base.isDark)
            }
            setFollowRaw(false)
            if (visible.preset != settings.paper || visible.custom?.id != settings.customPaper) {
                apply { it.copy(paper = visible.preset, customPaper = visible.custom?.id) }
            }
        } else {
            setFollowRaw(true)
        }
    }

    fun forget(id: String) {
        ensureLoaded()
        var changed = false
        if (lightSlot == id) {
            lightSlot = null
            if (Prefs.isReady) Prefs.set(LIGHT_KEY, "")
            changed = true
        }
        if (darkSlot == id) {
            darkSlot = null
            if (Prefs.isReady) Prefs.set(DARK_KEY, "")
            changed = true
        }
        if (changed) version++
    }

    private fun remember(id: String, dark: Boolean) {
        if (dark) {
            if (darkSlot == id) return
            darkSlot = id
            if (Prefs.isReady) Prefs.set(DARK_KEY, id)
        } else {
            if (lightSlot == id) return
            lightSlot = id
            if (Prefs.isReady) Prefs.set(LIGHT_KEY, id)
        }
    }

    private fun setFollowRaw(on: Boolean) {
        followFlag = on
        if (Prefs.isReady) Prefs.set(FOLLOW_KEY, on)
        version++
    }

    internal fun resetForTest(follow: Boolean = true, dark: Boolean = false) {
        followFlag = follow
        darkFlag = dark
        lightSlot = null
        darkSlot = null
        initialized = true
        version++
    }

    fun applyToHTML(body: String, resolved: Resolved): String {
        val bgURL = Papers.imageURL(resolved.custom)
        return applyToHTML(
            body,
            resolved.preset.tokens.id,
            resolved.custom?.let { paperStyle(it) },
            resolved.custom?.texture?.css,
            bgURL,
            if (bgURL != null) (resolved.custom?.bgImageMode ?: PaperImageMode.COVER).css else null,
            if (bgURL != null) resolved.custom?.bgImageOpacity else null,
        )
    }

    fun applyToHTML(
        body: String,
        presetID: String,
        customStyle: String?,
        customTexture: String?,
        bgImageURL: String? = null,
        bgImageMode: String? = null,
        bgImageOpacity: Double? = null,
    ): String {
        val start = body.indexOf("<html ")
        if (start < 0) return body
        val end = body.indexOf('>', start)
        if (end < 0) return body
        var tag = body.substring(start, end)
        if (!tag.contains("data-yy-paper=")) return body

        tag = tag.replace(Regex("""data-yy-paper="[^"]*""""), """data-yy-paper="$presetID"""")
        tag = tag.replace(Regex(""" data-yy-texture="[^"]*""""), "")
        tag = tag.replace(Regex(""" data-yy-bg-img="[^"]*""""), "")
        tag = tag.replace(Regex(""" data-yy-bg-mode="[^"]*""""), "")
        if (!customTexture.isNullOrEmpty()) {
            val styleIdx = tag.indexOf(" style=\"")
            if (styleIdx >= 0) {
                tag = tag.substring(0, styleIdx) + """ data-yy-texture="$customTexture"""" + tag.substring(styleIdx)
            }
        }
        if (!bgImageURL.isNullOrEmpty()) {
            val styleIdx = tag.indexOf(" style=\"")
            if (styleIdx >= 0) {
                val mode = bgImageMode?.takeIf { it.isNotEmpty() } ?: "cover"
                tag = tag.substring(0, styleIdx) + """ data-yy-bg-img="1" data-yy-bg-mode="$mode"""" + tag.substring(styleIdx)
            }
        }
        val styleMatch = Regex("""style="[^"]*"""").find(tag)
        if (styleMatch != null) {
            var styleAttr = styleMatch.value
            var readTail = ""
            val readIdx = styleAttr.indexOf(";--yy-read-l:")
            if (readIdx >= 0) {
                readTail = styleAttr.substring(readIdx, styleAttr.length - 1)
                styleAttr = styleAttr.substring(0, readIdx) + "\""
            }
            val customIdx = styleAttr.indexOf(";--yy-p-bg:")
            if (customIdx >= 0) {
                styleAttr = styleAttr.substring(0, customIdx) + "\""
            }
            styleAttr = styleAttr.replace(Regex(""";--yy-p-bg-img:[^;"]*"""), "")
            styleAttr = styleAttr.replace(Regex(""";--yy-p-bg-alpha:[^;"]*"""), "")
            if (!customStyle.isNullOrEmpty()) {
                styleAttr = styleAttr.dropLast(1) + ";" + customStyle + "\""
            }
            if (!bgImageURL.isNullOrEmpty()) {
                val imgCSS = buildString {
                    append(";--yy-p-bg-img:url(").append(bgImageURL).append(')')
                    if (bgImageOpacity != null && bgImageOpacity.isFinite()) {
                        val clamped = (bgImageOpacity.coerceIn(0.05, 1.0) * 100.0).roundToInt() / 100.0
                        val formatted = if (clamped == clamped.toInt().toDouble()) clamped.toInt().toString() else clamped.toString()
                        append(";--yy-p-bg-alpha:").append(formatted)
                    }
                }
                styleAttr = styleAttr.dropLast(1) + imgCSS + "\""
            }
            if (readTail.isNotEmpty()) {
                styleAttr = styleAttr.dropLast(1) + readTail + "\""
            }
            tag = tag.replaceRange(styleMatch.range, styleAttr)
        }
        return body.substring(0, start) + tag + body.substring(end)
    }
}

/** `data-yy-texture` (reader contract §2). */
val PaperTexture.css: String?
    get() = when (this) {
        PaperTexture.NONE -> null
        PaperTexture.GRAIN -> "grain"
        PaperTexture.XUAN -> "xuan"
        PaperTexture.LINEN -> "linen"
    }

private val PaperTexture.title: String
    get() = when (this) {
        PaperTexture.NONE -> t("无纹理")
        PaperTexture.GRAIN -> t("细颗粒")
        PaperTexture.XUAN -> t("宣纸")
        PaperTexture.LINEN -> t("亚麻")
    }

val PaperImageMode.css: String
    get() = when (this) {
        PaperImageMode.COVER -> "cover"
        PaperImageMode.STRETCH -> "stretch"
        PaperImageMode.TILE -> "tile"
    }

private val PaperImageMode.title: String
    get() = when (this) {
        PaperImageMode.COVER -> t("铺满")
        PaperImageMode.STRETCH -> t("拉伸")
        PaperImageMode.TILE -> t("平铺")
    }

internal object PaperImageProcessor {
    data class Prepared(val data: ByteArray, val averageHex: String?)

    private const val MAX_EDGE = 2400
    private const val PASSTHROUGH_LIMIT = 8 * 1024 * 1024

    private fun isWebSafeMagic(raw: ByteArray): Boolean {
        if (raw.size >= 8 && raw[0] == 0x89.toByte() && raw[1] == 0x50.toByte() && raw[2] == 0x4E.toByte() && raw[3] == 0x47.toByte()) return true
        if (raw.size >= 3 && raw[0] == 0xFF.toByte() && raw[1] == 0xD8.toByte() && raw[2] == 0xFF.toByte()) return true
        if (raw.size >= 12 && raw[0] == 'R'.code.toByte() && raw[1] == 'I'.code.toByte() && raw[2] == 'F'.code.toByte() && raw[3] == 'F'.code.toByte()
            && raw[8] == 'W'.code.toByte() && raw[9] == 'E'.code.toByte() && raw[10] == 'B'.code.toByte() && raw[11] == 'P'.code.toByte()) return true
        if (raw.size >= 6 && raw[0] == 'G'.code.toByte() && raw[1] == 'I'.code.toByte() && raw[2] == 'F'.code.toByte()) return true
        return false
    }

    fun prepare(context: Context, uri: Uri): Prepared? {
        val raw = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return null
        if (raw.isEmpty()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
        val w = bounds.outWidth
        val h = bounds.outHeight
        val avgHex = if (w > 0 && h > 0) sampleAverageHex(raw, w, h) else null

        if (isWebSafeMagic(raw) && maxOf(w, h) in 1..MAX_EDGE && raw.size <= PASSTHROUGH_LIMIT) {
            return Prepared(raw, avgHex)
        }
        if (w <= 0 || h <= 0) return Prepared(raw, avgHex)

        var sample = 1
        while (maxOf(w / sample, h / sample) > MAX_EDGE * 2) sample *= 2
        val decoded = BitmapFactory.decodeByteArray(raw, 0, raw.size, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: return Prepared(raw, avgHex)
        val longest = maxOf(decoded.width, decoded.height)
        val scaled = if (longest > MAX_EDGE) {
            val ratio = MAX_EDGE.toFloat() / longest.toFloat()
            Bitmap.createScaledBitmap(decoded, maxOf(1, (decoded.width * ratio).roundToInt()), maxOf(1, (decoded.height * ratio).roundToInt()), true)
                .also { if (it !== decoded) decoded.recycle() }
        } else decoded
        val out = ByteArrayOutputStream()
        val format = if (scaled.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
        scaled.compress(format, 88, out)
        scaled.recycle()
        return Prepared(out.toByteArray(), avgHex)
    }

    private fun sampleAverageHex(raw: ByteArray, w: Int, h: Int): String? {
        var sample = 1
        while (maxOf(w / sample, h / sample) > 64) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
        val tiny = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(tiny)
        canvas.drawColor(0xFFF5F4ED.toInt())
        canvas.drawBitmap(bmp, null, android.graphics.Rect(0, 0, 16, 16), null)
        bmp.recycle()
        val pixels = IntArray(256)
        tiny.getPixels(pixels, 0, 16, 0, 0, 16, 16)
        tiny.recycle()
        var r = 0L; var g = 0L; var b = 0L
        for (px in pixels) {
            r += (px shr 16) and 0xFF
            g += (px shr 8) and 0xFF
            b += px and 0xFF
        }
        return String.format("#%02X%02X%02X", (r / 256).toInt(), (g / 256).toInt(), (b / 256).toInt())
    }
}

private val paperImageCache = LruCache<String, ImageBitmap>(48)

private fun cachedPaperBitmap(path: String, maxPixel: Int): ImageBitmap? =
    paperImageCache.get("$path|$maxPixel")

private fun loadPaperBitmap(path: String, maxPixel: Int): ImageBitmap? {
    val key = "$path|$maxPixel"
    paperImageCache.get(key)?.let { return it }
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    val w = bounds.outWidth
    val h = bounds.outHeight
    if (w <= 0 || h <= 0) return null
    var sample = 1
    while (maxOf(w / sample, h / sample) > maxPixel * 2) sample *= 2
    val bmp = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
    val img = bmp.asImageBitmap()
    paperImageCache.put(key, img)
    return img
}

/** Renders a custom paper background image for native tiles, thumbnails, and reading samples. */
@Composable
internal fun PaperImageLayer(
    file: String?,
    mode: PaperImageMode,
    opacity: Double,
    modifier: Modifier,
    maxPixel: Int = 360,
) {
    if (file.isNullOrEmpty()) return
    val path = remember(file, Papers.version) { Papers.imagePath(file) } ?: return
    val cached = remember(path, maxPixel) { cachedPaperBitmap(path, maxPixel) }
    var decoded by remember(path, maxPixel) { mutableStateOf(cached) }
    LaunchedEffect(path, maxPixel) {
        if (decoded != null) return@LaunchedEffect
        decoded = withContext(Dispatchers.IO) { loadPaperBitmap(path, maxPixel) }
    }
    val bitmap = decoded ?: return
    val alpha = opacity.toFloat().coerceIn(0.05f, 1f)
    when (mode) {
        PaperImageMode.COVER -> Image(bitmap, null, modifier.alpha(alpha), contentScale = ContentScale.Crop)
        PaperImageMode.STRETCH -> Image(bitmap, null, modifier.alpha(alpha), contentScale = ContentScale.FillBounds)
        PaperImageMode.TILE -> {
            val brush = remember(bitmap) { ShaderBrush(ImageShader(bitmap, TileMode.Repeated, TileMode.Repeated)) }
            Canvas(modifier.alpha(alpha)) { drawRect(brush) }
        }
    }
}

/** `#RRGGBB` or `#RRGGBBAA`. */
fun hexColor(hex: String): Color {
    val h = hex.removePrefix("#")
    val v = h.toLongOrNull(16) ?: return Color.White
    return if (h.length == 8) Color(((v and 0xFF) shl 24) or (v shr 8)) else Color(0xFF000000 or v)
}

fun Color.hex(): String = String.format("#%06X", toArgb() and 0xFFFFFF)

internal val paperPresets = listOf(Paper.PLAIN, Paper.DARK, Paper.KAMI, Paper.KAMI_NIGHT, Paper.SAGE, Paper.EINK)

/** The presets, then 我的纸 (long-press: 调整颜色、重命名、复制一张、删除), scrolling when there are
 *  too many; ＋ stays pinned at the right so making one is always in sight. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PaperRow(model: ReaderModel, edit: (CustomPaper) -> Unit) {
    var asking by remember { mutableStateOf<app.yuyue.me.Confirm?>(null) }
    app.yuyue.me.ConfirmHost(asking) { asking = null }
    val einkOn = app.yuyue.design.LocalEInkOn.current
    val resolved = PaperAppearance.resolve(model.settings)
    val choice = resolved.choiceID
    val follow = PaperAppearance.follow
    val scroll = rememberScrollState()
    var renaming by remember { mutableStateOf<CustomPaper?>(null) }
    // The paper the page is on stays in sight, a new one too.
    val at = paperPresets.map { it.tokens.id }.plus(Papers.list.map { it.id }).indexOf(choice)
    val step = with(LocalDensity.current) { 58.dp.roundToPx() }
    LaunchedEffect(choice) { if (at > 3) scroll.animateScrollTo((at - 3) * step) }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (einkOn) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.eink, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                Text(t("墨水屏模式已接管纸色，关闭后恢复原纸色"), style = YY.font(10.5f), color = YY.c.t2)
            }
        }
        Row(
            Modifier.fillMaxWidth().alpha(if (einkOn) 0.45f else 1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(t("纸色"), style = YY.font(11f, FontWeight.SemiBold), color = YY.c.t2)
            Spacer(Modifier.weight(1f))
            Text(t("跟随外观"), style = YY.font(11f), color = YY.c.t2)
            Switch(
                checked = follow,
                onCheckedChange = { PaperAppearance.setFollow(it, model.settings) { editFn -> model.update(editFn) } },
                enabled = !einkOn,
                modifier = Modifier.semantics { contentDescription = t("跟随外观") },
                colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line),
            )
        }
        Row(Modifier.fillMaxWidth().alpha(if (einkOn) 0.45f else 1f), verticalAlignment = Alignment.Top) {
            Row(Modifier.weight(1f).horizontalScroll(scroll), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (p in paperPresets) {
                    PaperTile(p.tokens, if (p == Paper.EINK) PaperTexture.GRAIN else PaperTexture.NONE, t(p.tokens.name), choice == p.tokens.id,
                        Modifier.clickable(enabled = !einkOn) { PaperAppearance.pick(p, model.settings) { model.update(it) } })
                }
                for (mine in Papers.list) {
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        PaperTile(
                            Papers.tokens(mine.id) ?: customTokens(mine),
                            mine.texture,
                            mine.name,
                            choice == mine.id,
                            Modifier.combinedClickable(enabled = !einkOn, onLongClick = { menu = true }) { model.choose(mine) },
                            bgImage = mine.bgImage,
                            bgImageMode = mine.bgImageMode ?: PaperImageMode.COVER,
                            bgImageOpacity = mine.bgImageOpacity ?: 1.0,
                        )
                        DropdownMenu(menu, { menu = false }, containerColor = YY.c.card) {
                            DropdownMenuItem({ Text(t("调整颜色"), color = YY.c.t1) }, { menu = false; edit(mine) })
                            DropdownMenuItem({ Text(t("重命名"), color = YY.c.t1) }, { menu = false; renaming = mine })
                            DropdownMenuItem({ Text(t("复制纸张"), color = YY.c.t1) }, { menu = false; model.duplicatePaper(mine) })
                            DropdownMenuItem({ Text(t("删除"), color = YY.c.danger) }, {
                                menu = false
                                asking = app.yuyue.me.Confirm(t("删除“%@”？", mine.name), t("正在使用这张纸的书将恢复为相近的预设纸色。"), t("删除")) { model.deletePaper(mine) }
                            })
                        }
                    }
                }
            }
            Box(Modifier.padding(start = 6.dp).width(0.5.dp).height(44.dp).background(YY.c.line))
            Column(
                Modifier.padding(start = 6.dp).width(52.dp).clickable(enabled = !einkOn) { edit(model.newPaper()) }.semantics { contentDescription = t("自定义纸张") },
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Box(Modifier.fillMaxWidth().height(44.dp).background(YY.c.inset, RoundedCornerShape(10.dp)), contentAlignment = Alignment.Center) {
                    Text("＋", fontSize = 18.sp, color = YY.c.t2)
                }
                Text(t("新建"), fontSize = 10.sp, color = YY.c.t2, maxLines = 1)
            }
        }
    }
    renaming?.let { paper ->
        var name by remember(paper) { mutableStateOf(paper.name) }
        AlertDialog(
            onDismissRequest = { renaming = null },
            containerColor = YY.c.card,
            title = { Text(t("重命名"), color = YY.c.t1) },
            text = { OutlinedTextField(name, { name = it.take(20) }, singleLine = true) },
            confirmButton = { TextButton({ Papers.rename(paper, name); renaming = null }) { Text(t("确定"), color = YY.tint.accent) } },
            dismissButton = { TextButton({ renaming = null }) { Text(t("取消"), color = YY.c.t2) } },
        )
    }
}

/** A paper as a small tile with 文 in its ink, its texture on it. */
@Composable
internal fun PaperTile(
    tokens: YYPaper,
    texture: PaperTexture,
    name: String,
    on: Boolean,
    modifier: Modifier,
    height: Int = 44,
    bgImage: String? = null,
    bgImageMode: PaperImageMode = PaperImageMode.COVER,
    bgImageOpacity: Double = 1.0,
) {
    Column(
        modifier.width(60.dp).semantics { selected = on },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        val tileBorder = if (tokens.isDark) {
            if (YY.dark) Color.White.copy(alpha = 0.14f) else Color.Transparent
        } else YY.c.line
        Box(
            Modifier.fillMaxWidth().height(height.dp)
                .border(if (on) 1.5.dp else 0.dp, if (on) YY.c.t1 else Color.Transparent, RoundedCornerShape(12.dp)).padding(if (on) 3.dp else 0.dp)
                .clip(RoundedCornerShape(10.dp)).background(tokens.bg)
                .border(0.5.dp, tileBorder, RoundedCornerShape(10.dp)),
            contentAlignment = Alignment.Center,
        ) {
            TextureLayer(texture, tokens.isDark, Modifier.fillMaxSize())
            PaperImageLayer(bgImage, bgImageMode, bgImageOpacity, Modifier.fillMaxSize(), maxPixel = 140)
            Text(t("文"), fontFamily = FontFamily.Serif, fontSize = 16.sp, color = tokens.ink, maxLines = 1, softWrap = false)
        }
        // 52 wide: a longer English name (Letterpress) gets smaller, and only then …
        androidx.compose.foundation.text.BasicText(
            name, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            style = androidx.compose.ui.text.TextStyle(fontSize = 10.sp, color = if (on) YY.c.t1 else YY.c.t2, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal),
            autoSize = androidx.compose.foundation.text.TextAutoSize.StepBased(minFontSize = 7.5.sp, maxFontSize = 10.sp, stepSize = 0.5.sp),
        )
    }
}

/** Pre-rendered repeating tile cache for `TextureLayer` (matching Apple `PaperTextureView`).
 *  Renders each `(texture, dark, scale)` once into a small tileable bitmap instead of issuing
 *  tens of thousands of physical-pixel `drawRect`/`drawLine` calls on every Compose draw frame. */
internal object PaperTextureTiles {
    const val TILE_DP = 120
    private const val LINEN_STEP_DP = 3f

    internal data class Key(val texture: PaperTexture, val dark: Boolean, val scaleHalf: Int)

    private val cache = LruCache<Key, ShaderBrush>(12)

    internal fun quantizeScaleHalf(density: Float): Int {
        val clamped = if (density.isFinite()) density.coerceIn(1f, 3f) else 2f
        return (clamped * 2f).roundToInt().coerceIn(2, 6)
    }

    internal fun tilePixelSide(scaleHalf: Int): Int = TILE_DP * scaleHalf / 2

    fun brush(texture: PaperTexture, dark: Boolean, density: Float): ShaderBrush? {
        if (texture == PaperTexture.NONE) return null
        val scaleHalf = quantizeScaleHalf(density)
        val key = Key(texture, dark, scaleHalf)
        cache.get(key)?.let { return it }
        val built = renderBrush(texture, dark, scaleHalf) ?: return null
        cache.put(key, built)
        return built
    }

    private fun renderBrush(texture: PaperTexture, dark: Boolean, scaleHalf: Int): ShaderBrush? {
        val scale = scaleHalf / 2f
        val pxSide = tilePixelSide(scaleHalf)
        val bmp = runCatching { Bitmap.createBitmap(pxSide, pxSide, Bitmap.Config.ARGB_8888) }.getOrNull() ?: return null
        val canvas = android.graphics.Canvas(bmp)
        canvas.scale(scale, scale)
        val paint = android.graphics.Paint().apply { isAntiAlias = false }
        val w = TILE_DP.toFloat()
        val h = TILE_DP.toFloat()
        val r = Random(7)
        when (texture) {
            PaperTexture.GRAIN -> {
                paint.style = android.graphics.Paint.Style.FILL
                paint.color = (if (dark) Color.White.copy(alpha = 0.07f) else Color.Black.copy(alpha = 0.09f)).toArgb()
                val count = (w * h / 7f).toInt()
                repeat(count) {
                    val x = r.nextFloat() * w
                    val y = r.nextFloat() * h
                    canvas.drawRect(x, y, x + 0.8f, y + 0.8f, paint)
                }
            }
            PaperTexture.XUAN -> {
                paint.style = android.graphics.Paint.Style.STROKE
                paint.strokeWidth = 0.6f
                paint.isAntiAlias = true
                paint.color = Color(0.5f, 0.44f, 0.32f, if (dark) 0.16f else 0.11f).toArgb()
                val count = (w * h / 90f).toInt()
                repeat(count) {
                    val x = r.nextFloat() * w
                    val y = r.nextFloat() * h
                    val len = 6f + r.nextFloat() * 22f
                    val dy = (r.nextFloat() - 0.5f) * 2f
                    canvas.drawLine(x, y, x + len, y + dy, paint)
                    // Wrap fibres crossing the right edge so the repeated tile has no visible seam.
                    if (x + len > w) {
                        canvas.drawLine(x - w, y, x + len - w, y + dy, paint)
                    }
                }
            }
            PaperTexture.LINEN -> {
                paint.style = android.graphics.Paint.Style.FILL
                paint.color = Color.Gray.copy(alpha = 0.09f).toArgb()
                var x = 0f
                while (x < w - 0.01f) {
                    canvas.drawRect(x, 0f, x + 0.6f, h, paint)
                    x += LINEN_STEP_DP
                }
                var y = 0f
                while (y < h - 0.01f) {
                    canvas.drawRect(0f, y, w, y + 0.6f, paint)
                    y += LINEN_STEP_DP
                }
            }
            PaperTexture.NONE -> {
                bmp.recycle()
                return null
            }
        }
        return ShaderBrush(ImageShader(bmp.asImageBitmap(), TileMode.Repeated, TileMode.Repeated))
    }
}

/** 纹理 drawn natively, to look like the page's (reader.css `data-yy-texture`). */
@Composable
internal fun TextureLayer(texture: PaperTexture, dark: Boolean, modifier: Modifier) {
    if (texture == PaperTexture.NONE) return
    val density = LocalDensity.current.density
    val brush = remember(texture, dark, density) { PaperTextureTiles.brush(texture, dark, density) } ?: return
    Canvas(modifier) { drawRect(brush) }
}

/** 调纸: 白天 or 夜里, six made colours for it, 微调 within bounds
 *  that stay restful (色调、浓淡、深浅), a texture, and the text: picked for the colour or one of
 *  four inks. Everything it can reach reads well, so there is nothing to warn about. No name to
 *  type: the core names a new paper after the colour it is closest to. The page behind changes as
 *  it is set; 取消 (or closing the sheet) puts it back. */
@Composable
fun PaperEditor(model: ReaderModel, start: CustomPaper, finish: (CustomPaper?) -> Unit) {
    PaperEditor(start = start, backTitle = t("排版"), preview = { model.previewPaper(it) }, finish = finish)
}

@Composable
fun PaperEditor(
    start: CustomPaper,
    backTitle: String = t("取消"),
    preview: (CustomPaper?) -> Unit = {},
    finish: (CustomPaper?) -> Unit,
) {
    var draft by remember(start) { mutableStateOf(start) }
    var night by remember(start) { mutableStateOf(paperColors(start).dark) }
    var hsl by remember(start) { mutableStateOf(paperHsl(start.bg)) }
    var tuning by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var loadingImage by remember { mutableStateOf(false) }
    var pickImageMenu by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val palette = paperPalette(night)
    val colors = paperColors(draft)
    fun set(p: CustomPaper) { draft = p; preview(p) }
    fun swatch(h: Double = hsl.h, s: Double = hsl.s, l: Double = hsl.l) = hexColor(paperColor(PaperHsl(h, s, l), night))
    fun handlePickedUri(uri: Uri?) {
        if (uri == null) return
        failure = null
        loadingImage = true
        scope.launch {
            try {
                val prepared = withContext(Dispatchers.IO) { PaperImageProcessor.prepare(context, uri) }
                if (prepared == null) {
                    loadingImage = false
                    return@launch
                }
                val file = withContext(Dispatchers.IO) { Papers.importImage(prepared.data) }
                loadingImage = false
                if (file == null) return@launch
                var next = draft.copy(
                    bgImage = file,
                    bgImageMode = draft.bgImageMode ?: PaperImageMode.COVER,
                    bgImageOpacity = draft.bgImageOpacity ?: 1.0,
                )
                prepared.averageHex?.let { avg ->
                    val suggested = paperBgFromImageColor(avg)
                    val probe = next.copy(bg = suggested, ink = null)
                    night = paperColors(probe).dark
                    hsl = paperHsl(suggested)
                    next = probe
                }
                set(next)
            } catch (e: Exception) {
                loadingImage = false
                failure = Library.message(e)
            }
        }
    }
    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { handlePickedUri(it) }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { handlePickedUri(it) }
    LaunchedEffect(start) { preview(start) }
    // Closed without 完成 (the sheet pulled down): as 取消.
    DisposableEffect(Unit) { onDispose { preview(null) } }

    // `.ed-top`
    Row(Modifier.fillMaxWidth().heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.wrapContentWidth().clip(RoundedCornerShape(8.dp)).clickable { preview(null); finish(null) }.padding(vertical = 6.dp, horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.chevronLeft, t("取消"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
            Text(backTitle, fontSize = 13.sp, color = YY.c.t2, maxLines = 1, softWrap = false)
        }
        Text(
            if (draft.id.isEmpty()) t("自定义纸张") else t("调整“%@”", draft.name),
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = YY.c.t1,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
            modifier = Modifier.weight(2f),
        )
        Box(Modifier.wrapContentWidth(), contentAlignment = Alignment.CenterEnd) {
            Text(
                t("完成"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.onBlack, maxLines = 1, softWrap = false,
                modifier = Modifier.clip(CircleShape).background(YY.tint.black).clickable {
                    try {
                        val saved = Papers.save(draft)
                        preview(null)
                        finish(saved)
                    } catch (e: Exception) {
                        failure = Library.message(e)
                    }
                }.padding(horizontal = 14.dp, vertical = 6.dp),
            )
        }
    }
    YYSegments(listOf(false to t("白天"), true to t("夜里")), night, { toNight ->
        if (toNight != night) {
            val first = paperPalette(toNight).swatches.first()
            night = toNight
            hsl = paperHsl(first.color)
            set(draft.copy(bg = first.color, ink = null))
        }
    }, small = true, modifier = Modifier.fillMaxWidth())
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        for (sw in palette.swatches) {
            val made = draft.copy(bg = sw.color, name = sw.name)
            PaperTile(customTokens(made), draft.texture, sw.name, draft.bg == sw.color,
                Modifier.clickable { hsl = paperHsl(sw.color); set(draft.copy(bg = sw.color)) }, height = 40)
        }
    }
    // `.grp`
    Column(Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(horizontal = 12.dp)) {
        Row(Modifier.fillMaxWidth().height(42.dp).clickable { tuning = !tuning }, verticalAlignment = Alignment.CenterVertically) {
            Text(t("微调颜色"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            Text(t("色调、浓淡、深浅"), fontSize = 11.sp, color = YY.c.t3)
            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(14.dp).rotate(if (tuning) 90f else 0f))
        }
        if (tuning) {
            fun move(h: Double = hsl.h, s: Double = hsl.s, l: Double = hsl.l) {
                hsl = PaperHsl(h, s, l)
                set(draft.copy(bg = paperColor(hsl, night)))
            }
            val thumb = hexColor(colors.bg)
            Tune(t("色调"), hsl.h, 0.0, 359.0, (0..6).map { swatch(h = it * 60.0, s = maxOf(hsl.s, 30.0)) }, thumb) { move(h = it) }
            Tune(t("浓淡"), hsl.s, 0.0, palette.saturationMax, listOf(swatch(s = 0.0), swatch(s = palette.saturationMax)), thumb) { move(s = it) }
            // 深浅: light on the left on both sides, dark on the right.
            Tune(t("深浅"), hsl.l, palette.lightnessMin, palette.lightnessMax, listOf(swatch(l = palette.lightnessMax), swatch(l = palette.lightnessMin)), thumb, reversed = true) { move(l = it) }
            Box(Modifier.height(6.dp))
        }
        Line()
        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(t("纹理"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            for (tx in listOf(PaperTexture.NONE, PaperTexture.GRAIN, PaperTexture.XUAN, PaperTexture.LINEN)) {
                val on = draft.texture == tx
                Box(
                    Modifier.padding(start = 6.dp).size(40.dp, 30.dp)
                        .border(if (on) 1.5.dp else 0.dp, if (on) YY.c.t1 else Color.Transparent, RoundedCornerShape(9.dp)).padding(if (on) 2.5.dp else 0.dp)
                        .clip(RoundedCornerShape(7.dp)).background(hexColor(colors.bg))
                        .border(0.5.dp, if (colors.dark && YY.dark) Color.White.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.14f), RoundedCornerShape(7.dp))
                        .clickable { set(draft.copy(texture = tx)) }
                        .semantics { contentDescription = tx.title; selected = on },
                ) { TextureLayer(tx, colors.dark, Modifier.fillMaxSize()) }
            }
        }
        Line()
        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(t("背景图片"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            if (loadingImage) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = YY.c.t2)
            } else {
                val imgFile = draft.bgImage
                if (imgFile != null) {
                    Box(
                        Modifier.padding(end = 6.dp).size(36.dp, 26.dp)
                            .clip(RoundedCornerShape(6.dp)).background(hexColor(colors.bg))
                            .border(0.5.dp, if (colors.dark && YY.dark) Color.White.copy(alpha = 0.16f) else Color.Black.copy(alpha = 0.14f), RoundedCornerShape(6.dp)),
                    ) {
                        PaperImageLayer(imgFile, draft.bgImageMode ?: PaperImageMode.COVER, draft.bgImageOpacity ?: 1.0, Modifier.fillMaxSize(), maxPixel = 120)
                    }
                }
                Box {
                    Row(
                        Modifier.clip(CircleShape).background(YY.c.inset)
                            .border(0.5.dp, YY.c.line, CircleShape)
                            .clickable { pickImageMenu = true }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (imgFile == null) {
                            Icon(Icons.photo, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                        }
                        Text(if (imgFile == null) t("选择图片") else t("更换"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                    }
                    DropdownMenu(pickImageMenu, { pickImageMenu = false }, containerColor = YY.c.card) {
                        DropdownMenuItem({ Text(t("从相册选择"), color = YY.c.t1) }, {
                            pickImageMenu = false
                            photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                        })
                        DropdownMenuItem({ Text(t("从文件选择"), color = YY.c.t1) }, {
                            pickImageMenu = false
                            filePicker.launch(arrayOf("image/*"))
                        })
                    }
                }
                if (imgFile != null) {
                    Box(
                        Modifier.padding(start = 6.dp).size(26.dp).clip(CircleShape)
                            .clickable { set(draft.copy(bgImage = null, bgImageMode = null, bgImageOpacity = null)) }
                            .semantics { contentDescription = t("移除图片") },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.xmarkCircleFill, t("移除图片"), tint = YY.c.t3, modifier = Modifier.size(16.dp))
                    }
                }
            }
        }
        if (draft.bgImage != null) {
            Row(
                Modifier.fillMaxWidth().padding(bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("显示方式"), fontSize = 12.sp, color = YY.c.t2)
                Spacer(Modifier.weight(1f))
                YYSegments(
                    listOf(
                        PaperImageMode.COVER to PaperImageMode.COVER.title,
                        PaperImageMode.STRETCH to PaperImageMode.STRETCH.title,
                        PaperImageMode.TILE to PaperImageMode.TILE.title,
                    ),
                    draft.bgImageMode ?: PaperImageMode.COVER,
                    { set(draft.copy(bgImageMode = it)) },
                    small = true,
                    modifier = Modifier.width(184.dp),
                )
            }
            val op = draft.bgImageOpacity ?: 1.0
            Row(Modifier.fillMaxWidth().padding(bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Tune(
                        t("图片浓度"),
                        op,
                        0.1,
                        1.0,
                        listOf(hexColor(colors.bg), hexColor(colors.ink).copy(alpha = 0.55f)),
                        hexColor(colors.bg),
                    ) { v ->
                        val rounded = (v.coerceIn(0.1, 1.0) * 100.0).roundToInt() / 100.0
                        set(draft.copy(bgImageOpacity = rounded))
                    }
                }
                Text(
                    "${(op * 100).roundToInt()}%",
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    textAlign = TextAlign.End,
                    modifier = Modifier.width(36.dp),
                )
            }
        }
        Line()
        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(t("字色"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            val auto = draft.ink == null
            Text(t("自动"), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = if (auto) YY.c.t1 else YY.c.t2,
                modifier = Modifier.border(if (auto) 1.5.dp else 0.dp, if (auto) YY.c.t1 else Color.Transparent, CircleShape).padding(2.dp)
                    .clip(CircleShape).background(YY.c.inset).clickable { set(draft.copy(ink = null)) }.padding(horizontal = 9.dp, vertical = 4.dp))
            for (ink in palette.inks) {
                val on = draft.ink == ink.color
                Box(
                    Modifier.padding(start = 6.dp).size(30.dp)
                        .border(if (on) 1.5.dp else 0.dp, if (on) YY.c.t1 else Color.Transparent, CircleShape).padding(2.5.dp)
                        .clip(CircleShape).background(hexColor(colors.bg))
                        .border(0.5.dp, if (colors.dark && YY.dark) Color.White.copy(alpha = 0.18f) else Color.Black.copy(alpha = 0.18f), CircleShape)
                        .clickable { set(draft.copy(ink = ink.color)) }
                        .semantics { contentDescription = ink.name; selected = on },
                    contentAlignment = Alignment.Center,
                ) { Text(ink.name, fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = hexColor(ink.color), textAlign = TextAlign.Center) }
            }
        }
    }
    failure?.let { Text(it, fontSize = 11.sp, color = YY.c.danger) }
}

@Composable
private fun Line() = Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

/** One 微调 slider on a coloured track (`.sl input`): the track shows where it goes, the knob is the colour. */
@Composable
private fun Tune(label: String, value: Double, lo: Double, hi: Double, track: List<Color>, thumb: Color, reversed: Boolean = false, change: (Double) -> Unit) {
    val onChange by rememberUpdatedState(change)
    val currentValue by rememberUpdatedState(value)
    val span = (hi - lo).coerceAtLeast(1e-9)
    val p = ((value - lo) / span).toFloat().coerceIn(0f, 1f)
    val visualFraction = if (reversed) 1f - p else p
    val knob = 22.dp
    val trackBrush = remember(track) { Brush.horizontalGradient(track) }
    Row(Modifier.fillMaxWidth().heightIn(min = 38.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 12.sp, color = YY.c.t2, maxLines = 1, modifier = Modifier.width(36.dp))
        BoxWithConstraints(
            Modifier.weight(1f).heightIn(min = 38.dp)
                .semantics {
                    contentDescription = label
                    progressBarRangeInfo = ProgressBarRangeInfo(value.toFloat(), lo.toFloat()..hi.toFloat())
                    setProgress { onChange(it.toDouble().coerceIn(lo, hi)); true }
                }
                .pointerInput(lo, hi, reversed) {
                    val k = knob.toPx()
                    val localSpan = (hi - lo).coerceAtLeast(1e-9)
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val usable = (size.width - k).coerceAtLeast(1f)
                        val rawFrac = ((currentValue - lo) / localSpan).toFloat().coerceIn(0f, 1f)
                        val currentFraction = if (reversed) 1f - rawFrac else rawFrac
                        val knobCenterPx = k / 2f + currentFraction * usable
                        fun emitAt(frac: Float) {
                            val clamped = frac.coerceIn(0f, 1f)
                            onChange(lo + (if (reversed) 1f - clamped else clamped) * localSpan)
                        }
                        val grabOffset = if (abs(down.position.x - knobCenterPx) <= k * 0.85f) {
                            down.position.x - knobCenterPx
                        } else {
                            emitAt((down.position.x - k / 2f) / usable)
                            0f
                        }
                        drag(down.id) { c ->
                            c.consume()
                            emitAt((c.position.x - grabOffset - k / 2f) / usable)
                        }
                    }
                },
            contentAlignment = Alignment.CenterStart,
        ) {
            val travelPx = with(LocalDensity.current) { (maxWidth - knob).coerceAtLeast(0.dp).toPx() }
            Spacer(
                Modifier
                    .padding(horizontal = knob / 2)
                    .fillMaxWidth()
                    .height(6.dp)
                    .drawBehind {
                        drawRoundRect(brush = trackBrush, cornerRadius = CornerRadius(size.height / 2f))
                    }
            )
            Box(
                Modifier
                    .graphicsLayer { translationX = travelPx * visualFraction }
                    .size(knob)
                    .shadow(2.dp, CircleShape)
                    .clip(CircleShape)
                    .background(Color.White)
                    .padding(2.5.dp)
                    .clip(CircleShape)
                    .background(thumb)
            )
        }
    }
}
