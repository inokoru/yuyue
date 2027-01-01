package app.yuyue.design

import kotlin.math.roundToInt

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.view.ViewParent
import android.view.Window
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.statusBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.ui.Modifier
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.material3.LocalTextStyle
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner

/** The palette for the appearance in effect: 浅色, 深色 or 跟随系统 (设置 · 外观). */
val LocalPalette = staticCompositionLocalOf { YYColors.Light }
val LocalDark = staticCompositionLocalOf { false }
val LocalTint = staticCompositionLocalOf { YYTints.Default }
val LocalUiFontFamily = staticCompositionLocalOf<FontFamily> { FontFamily.Default }
/** Unscaled host density captured before applying in-app 文字大小, for book sample previews. */
val LocalBaseDensity = staticCompositionLocalOf<Density?> { null }
/** Hoisted 墨水屏 preferences so shelf/cover items avoid per-item SharedPreferences listeners. */
val LocalEInkOn = compositionLocalOf { false }
val LocalEInkGrayscale = compositionLocalOf { true }
/** Hoisted reduce-motion state (e-ink OR system animator scale == 0), refreshed on resume to avoid per-item Binder IPC. */
val LocalReduceMotion = compositionLocalOf { false }
/** Shared immutable monochrome ColorFilter for e-ink grayscale covers. */
val GrayscaleColorFilter: ColorFilter = ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(0f) })

/**
 * Effective darkness behind the status bar (`true` = dark background -> light/white icons).
 * Outside the reader this matches [LocalDark]; inside [app.yuyue.reader.ReaderScreen] it follows
 * the active reading paper's `isDark`, so modal sheets inherit the right status bar contrast.
 */
val LocalStatusBarDark = compositionLocalOf { false }

/** Coordinates Activity system bar overrides so [YuyueTheme] recompositions never clobber the reader. */
internal class SystemBarOverride {
    private var owner: Any? = null
    var statusBarDark by mutableStateOf<Boolean?>(null)
        private set
    var navBarDark by mutableStateOf<Boolean?>(null)
        private set

    fun set(owner: Any, statusBarDark: Boolean, navBarDark: Boolean) {
        this.owner = owner
        this.statusBarDark = statusBarDark
        this.navBarDark = navBarDark
    }

    fun clear(owner: Any): Boolean {
        if (this.owner !== owner) return false
        this.owner = null
        this.statusBarDark = null
        this.navBarDark = null
        return true
    }
}

internal val LocalSystemBarOverride = staticCompositionLocalOf<SystemBarOverride?> { null }

/** The UI colours and the 主题色, as the iPhone's `YYColor` and `YYTint.standard`. */
object YY {
    val c: YYPalette
        @Composable @ReadOnlyComposable get() = LocalPalette.current

    val tint: YYTintColors
        @Composable @ReadOnlyComposable get() = if (LocalDark.current) LocalTint.current.dark else LocalTint.current.light

    val dark: Boolean
        @Composable @ReadOnlyComposable get() = LocalDark.current

    /** Sizes are design pixels; points are those times 1.2 (as on iPhone). */
    const val K = 1.2f

    fun s(px: Float): Dp = (px * K).dp
    fun s(px: Int): Dp = (px * K).dp
    fun sp(px: Float): TextUnit = (px * K).sp

    /** Active UI font family set by [YuyueTheme]; read by [font] so every UI surface updates live. */
    internal var uiFontFamily by mutableStateOf<FontFamily>(FontFamily.Default)

    /** Type: `YYUI.font(px, weight)`. Passing `family = null` follows the user's 界面字体. */
    fun font(px: Float, weight: FontWeight = FontWeight.Normal, family: FontFamily? = null, tnum: Boolean = false): TextStyle =
        TextStyle(fontSize = sp(px), fontWeight = weight, fontFamily = family ?: uiFontFamily, fontFeatureSettings = if (tnum) "tnum" else null)

    /** Tabular numerals (`tnum`) merged onto the current text style, so live counts and timers never jitter. */
    val tnum: TextStyle
        @Composable @ReadOnlyComposable get() = androidx.compose.material3.LocalTextStyle.current.copy(fontFeatureSettings = "tnum")

    /** `--serif`: Songti on Apple; Noto Serif CJK where the phone has it. */
    val serif: FontFamily = FontFamily.Serif
}

object Appearance {
    const val KEY = "appearance.mode"
    const val SYSTEM = "system"
    const val LIGHT = "light"
    const val DARK = "dark"
    const val FONT_KEY = "appearance.font"
    const val DEFAULT_FONT = "system"
    const val CUSTOM_TINT_LAST_KEY = "appearance.tint.custom"
    const val DEFAULT_CUSTOM_TINT_HEX = "#3B6EA5"
    const val TEXT_SCALE_KEY = "appearance.textScale"
    const val FOLLOW_SYSTEM_TEXT_SCALE_KEY = "appearance.followSystemTextScale"
    val TEXT_SCALE_STOPS = floatArrayOf(0.92f, 1.00f, 1.08f, 1.16f, 1.24f)
    const val DEFAULT_STOP_INDEX = 1
    const val DEFAULT_TEXT_SCALE = 1.0f

    fun stopIndex(raw: Float): Int {
        if (!raw.isFinite() || raw <= 0f) return DEFAULT_STOP_INDEX
        var bestIdx = DEFAULT_STOP_INDEX
        var bestDist = Float.MAX_VALUE
        for (i in TEXT_SCALE_STOPS.indices) {
            val dist = kotlin.math.abs(TEXT_SCALE_STOPS[i] - raw)
            if (dist < bestDist) {
                bestDist = dist
                bestIdx = i
            }
        }
        return bestIdx
    }

    fun clampTextScale(raw: Float): Float = TEXT_SCALE_STOPS[stopIndex(raw)]

    fun stopNameZh(scale: Float): String = when (stopIndex(scale)) {
        0 -> "偏小"
        1 -> "标准"
        2 -> "偏大"
        3 -> "大号"
        else -> "特大"
    }

    fun scaleLabel(scale: Float): String = app.yuyue.t(stopNameZh(scale))
}

@Composable
fun YuyueTheme(content: @Composable () -> Unit) {
    val mode = rememberPref(Appearance.KEY, Appearance.SYSTEM)
    val tintID = rememberPref("appearance.tint", YYTints.Default.id)
    val uiFontID = rememberPref(Appearance.FONT_KEY, Appearance.DEFAULT_FONT)
    val uiTextScale = rememberPref(Appearance.TEXT_SCALE_KEY, Appearance.DEFAULT_TEXT_SCALE)
    val followSystemScale = rememberPref(Appearance.FOLLOW_SYSTEM_TEXT_SCALE_KEY, true)
    val einkOn = rememberPref("eink.on", false)
    val einkGrayscale = rememberPref("eink.grayscale", true)
    val dark = when (mode.value) {
        Appearance.LIGHT -> false
        Appearance.DARK -> true
        else -> isSystemInDarkTheme()
    }
    val override = remember { SystemBarOverride() }
    val statusBarDark = override.statusBarDark ?: dark
    val navBarDark = override.navBarDark ?: dark
    val view = LocalView.current
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var systemReduceMotion by remember(context, view.isInEditMode) {
        mutableStateOf(
            if (view.isInEditMode) false
            else Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f,
        )
    }
    if (!view.isInEditMode) {
        DisposableEffect(lifecycleOwner, context) {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) {
                    systemReduceMotion = Settings.Global.getFloat(
                        context.contentResolver,
                        Settings.Global.ANIMATOR_DURATION_SCALE,
                        1f,
                    ) == 0f
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
        }
    }
    val baseDensity = LocalDensity.current
    val clampedScale = Appearance.clampTextScale(uiTextScale.value)
    val scaledDensity = remember(baseDensity, clampedScale, followSystemScale.value) {
        if (followSystemScale.value) baseDensity
        else Density(
            density = baseDensity.density,
            fontScale = clampedScale,
        )
    }
    val resolvedUiFont = if (uiFontID.value.isEmpty() || uiFontID.value == Appearance.DEFAULT_FONT || view.isInEditMode) {
        FontFamily.Default
    } else {
        @Suppress("UNUSED_EXPRESSION") app.yuyue.reader.FontShelf.version
        runCatching { app.yuyue.reader.FontShelf.family(uiFontID.value) }.getOrDefault(FontFamily.Default)
    }
    YY.uiFontFamily = resolvedUiFont
    LaunchedEffect(uiFontID.value) {
        val id = uiFontID.value
        if (!view.isInEditMode && id.isNotEmpty() && id != Appearance.DEFAULT_FONT) {
            runCatching {
                if (!app.yuyue.reader.FontShelf.isReady(id)) app.yuyue.reader.FontShelf.ensure(id)
            }
        }
    }
    SideEffect {
        app.yuyue.reader.PaperAppearance.syncAppearance(dark)
    }
    LaunchedEffect(view, statusBarDark, navBarDark) {
        if (!view.isInEditMode) {
            val window = context.findActivity()?.window ?: return@LaunchedEffect
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.isAppearanceLightStatusBars = !(override.statusBarDark ?: dark)
            controller.isAppearanceLightNavigationBars = !(override.navBarDark ?: dark)
        }
    }
    val baseTextStyle = LocalTextStyle.current
    val themedTextStyle = remember(baseTextStyle, resolvedUiFont) {
        baseTextStyle.copy(fontFamily = resolvedUiFont)
    }
    CompositionLocalProvider(
        LocalPalette provides if (dark) YYColors.Dark else YYColors.Light,
        LocalDark provides dark,
        LocalStatusBarDark provides dark,
        LocalSystemBarOverride provides override,
        LocalTint provides resolveYYTint(tintID.value),
        LocalUiFontFamily provides resolvedUiFont,
        LocalBaseDensity provides baseDensity,
        LocalDensity provides scaledDensity,
        LocalTextStyle provides themedTextStyle,
        LocalEInkOn provides einkOn.value,
        LocalEInkGrayscale provides einkGrayscale.value,
        LocalReduceMotion provides (einkOn.value || systemReduceMotion),
        content = content,
    )
}

/**
 * Syncs the enclosing Dialog window's system bar icon contrast (e.g. Material 3's
 * `ModalBottomSheet`, whose Dialog window otherwise inherits the light theme / system dark mode).
 * Pass [fullScreen] = `true` for full-screen edge-to-edge Dialog sheets so the window preserves
 * `MATCH_PARENT` bounds and `decorFitsSystemWindows = false` across recompositions.
 */
@Composable
fun SyncDialogSystemBars(
    statusBarDark: Boolean = LocalStatusBarDark.current,
    navBarDark: Boolean = LocalDark.current,
    fullScreen: Boolean = false,
) {
    val view = LocalView.current
    if (view.isInEditMode) return
    val latestStatusDark by rememberUpdatedState(statusBarDark)
    val latestNavDark by rememberUpdatedState(navBarDark)
    val latestFullScreen by rememberUpdatedState(fullScreen)
    fun apply() {
        val window = view.findDialogWindow() ?: return
        if (latestFullScreen) {
            WindowCompat.setDecorFitsSystemWindows(window, false)
            window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        }
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !latestStatusDark
        controller.isAppearanceLightNavigationBars = !latestNavDark
    }
    SideEffect { apply() }
    LaunchedEffect(view, statusBarDark, navBarDark, fullScreen) {
        apply()
        view.post { apply() }
    }
}

/**
 * Stable top safe-area inset for full-screen Dialog sheets opened from immersive surfaces
 * (such as the reader where status bars may be hidden): uses [WindowInsets.statusBarsIgnoringVisibility]
 * unioned with the top display cutout so top buttons never snap under the status bar.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun Modifier.fullScreenDialogTopPadding(): Modifier =
    this.windowInsetsPadding(
        WindowInsets.statusBarsIgnoringVisibility.union(
            WindowInsets.displayCutout.only(WindowInsetsSides.Top),
        ),
    )

private fun View.findDialogWindow(): Window? {
    var cur: Any? = this
    while (cur != null) {
        if (cur is DialogWindowProvider) return cur.window
        cur = when (cur) {
            is View -> cur.parent
            is ViewParent -> cur.parent
            else -> null
        }
    }
    return null
}

internal tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/** The app's settings, like the iPhone's UserDefaults. */
object Prefs {
    private lateinit var prefs: SharedPreferences

    /** False until [init]. The reader chrome asks about 墨水屏 before drawing; a preview that has
     *  not opened the app's preferences yet is not in that mode. */
    internal val isReady: Boolean get() = ::prefs.isInitialized

    fun init(context: Context) {
        prefs = context.getSharedPreferences("yuyue", Context.MODE_PRIVATE)
    }

    val shared: SharedPreferences get() = prefs

    fun contains(key: String): Boolean = isReady && prefs.contains(key)
    fun string(key: String, default: String = ""): String = prefs.getString(key, default) ?: default
    fun bool(key: String, default: Boolean): Boolean = prefs.getBoolean(key, default)
    fun float(key: String, default: Float): Float = prefs.getFloat(key, default)
    fun int(key: String, default: Int): Int = prefs.getInt(key, default)
    fun long(key: String): Long? = if (prefs.contains(key)) runCatching { prefs.getLong(key, 0) }.getOrNull() else null
    fun set(key: String, value: Any?) {
        prefs.edit().apply {
            when (value) {
                null -> remove(key)
                is String -> putString(key, value)
                is Boolean -> putBoolean(key, value)
                is Float -> putFloat(key, value)
                is Double -> putFloat(key, value.toFloat())
                is Int -> putInt(key, value)
                is Long -> putLong(key, value)
            }
        }.apply()
    }
}

/** A setting as Compose state that writes through, like `@AppStorage`. */
@Composable
fun <T> rememberPref(key: String, default: T): MutableState<T> {
    @Suppress("UNCHECKED_CAST")
    fun read(): T = when (default) {
        is String -> Prefs.string(key, default)
        is Boolean -> Prefs.bool(key, default)
        is Float -> Prefs.float(key, default)
        is Int -> Prefs.int(key, default)
        else -> default
    } as T

    val state = remember(key) {
        object : MutableState<T> {
            val inner = mutableStateOf(read())
            override var value: T
                get() = inner.value
                set(v) {
                    inner.value = v
                    Prefs.set(key, v)
                }
            override fun component1() = value
            override fun component2(): (T) -> Unit = { value = it }
        }
    }
    DisposableEffect(key) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, k -> if (k == key) state.inner.value = read() }
        Prefs.shared.registerOnSharedPreferenceChangeListener(listener)
        onDispose { Prefs.shared.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    return state
}

fun Color.alpha(a: Float) = copy(alpha = a)

internal fun tintHexColor(hex: String, fallback: Color = YYTints.Default.light.accent): Color {
    val clean = hex.trim().removePrefix("#")
    if (clean.length != 6) return fallback
    val rgb = clean.toLongOrNull(16) ?: return fallback
    return Color(0xFF000000L or rgb)
}

private val customTintCacheLock = Any()
private val customTintCache = LinkedHashMap<String, Pair<YYTint, uniffi.yuyue_core.TintPalette>>()

fun isCustomTint(raw: String?): Boolean {
    val s = raw?.trim().orEmpty()
    if (!s.startsWith("#") || s.length != 7) return false
    return s.substring(1).all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
}

private fun tintCacheEntry(raw: String?): Pair<YYTint, uniffi.yuyue_core.TintPalette> {
    val trimmed = raw?.trim().orEmpty()
    val key = trimmed.uppercase()
    synchronized(customTintCacheLock) {
        customTintCache[key]?.let { return it }
    }
    val p = uniffi.yuyue_core.resolveTint(trimmed)
    val tint = if (!p.isCustom) {
        YYTints.All.firstOrNull { it.id == p.id } ?: YYTints.Default
    } else {
        YYTint(
            id = p.id,
            name = "自选",
            light = YYTintColors(
                black = tintHexColor(p.light.black),
                onBlack = tintHexColor(p.light.onBlack),
                accent = tintHexColor(p.light.accent),
                accentSoft = tintHexColor(p.light.accentSoft),
                edge = tintHexColor(p.light.edge),
                fill = tintHexColor(p.light.fill),
                soft = tintHexColor(p.light.soft),
                onSoft = tintHexColor(p.light.onSoft),
            ),
            dark = YYTintColors(
                black = tintHexColor(p.dark.black),
                onBlack = tintHexColor(p.dark.onBlack),
                accent = tintHexColor(p.dark.accent),
                accentSoft = tintHexColor(p.dark.accentSoft),
                edge = tintHexColor(p.dark.edge),
                fill = tintHexColor(p.dark.fill),
                soft = tintHexColor(p.dark.soft),
                onSoft = tintHexColor(p.dark.onSoft),
            ),
            paperAccentLight = tintHexColor(p.paperAccentLight),
            paperAccentDark = tintHexColor(p.paperAccentDark),
            playPlain = tintHexColor(p.playLight),
            playKami = tintHexColor(p.playLight),
            playDark = tintHexColor(p.playDark),
            playKaminight = tintHexColor(p.playDark),
            playSage = tintHexColor(p.playLight),
        )
    }
    val entry = tint to p
    synchronized(customTintCacheLock) {
        if (customTintCache.size > 64) customTintCache.clear()
        customTintCache[key] = entry
    }
    return entry
}

fun resolveYYTint(raw: String?): YYTint {
    val trimmed = raw?.trim().orEmpty()
    YYTints.All.firstOrNull { it.id.equals(trimmed, ignoreCase = true) }?.let { return it }
    if (!isCustomTint(trimmed)) return YYTints.Default
    return tintCacheEntry(trimmed).first
}

fun resolveTintPalette(raw: String?): uniffi.yuyue_core.TintPalette = tintCacheEntry(raw).second

fun readerTintArgs(raw: String?): Pair<String, String?> {
    val trimmed = raw?.trim().orEmpty()
    YYTints.All.firstOrNull { it.id.equals(trimmed, ignoreCase = true) }?.let { return it.id to null }
    if (!isCustomTint(trimmed)) return YYTints.Default.id to null
    val p = resolveTintPalette(trimmed)
    return if (p.isCustom) "custom" to p.readerStyle else p.id to null
}

fun tintShortLabel(raw: String?): String {
    val trimmed = raw?.trim().orEmpty()
    YYTints.All.firstOrNull { it.id.equals(trimmed, ignoreCase = true) }?.let { return app.yuyue.t(it.name) }
    return if (isCustomTint(trimmed)) app.yuyue.t("自选") else app.yuyue.t(YYTints.Default.name)
}

fun tintDetailLabel(raw: String?): String {
    val trimmed = raw?.trim().orEmpty()
    YYTints.All.firstOrNull { it.id.equals(trimmed, ignoreCase = true) }?.let { return app.yuyue.t(it.name) }
    if (isCustomTint(trimmed)) return "${app.yuyue.t("自选")} ${trimmed.uppercase()}"
    return app.yuyue.t(YYTints.Default.name)
}

