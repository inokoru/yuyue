package app.yuyue.design

import kotlin.math.roundToInt

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.view.View
import android.view.ViewParent
import android.view.Window
import androidx.compose.foundation.isSystemInDarkTheme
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/** The palette for the appearance in effect: 浅色, 深色 or 跟随系统 (设置 · 外观). */
val LocalPalette = staticCompositionLocalOf { YYColors.Light }
val LocalDark = staticCompositionLocalOf { false }
val LocalTint = staticCompositionLocalOf { YYTints.Default }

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

    /** Type: `YYUI.font(px, weight)`. */
    fun font(px: Float, weight: FontWeight = FontWeight.Normal, family: FontFamily = FontFamily.Default, tnum: Boolean = false): TextStyle =
        TextStyle(fontSize = sp(px), fontWeight = weight, fontFamily = family, fontFeatureSettings = if (tnum) "tnum" else null)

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
}

@Composable
fun YuyueTheme(content: @Composable () -> Unit) {
    val mode = rememberPref(Appearance.KEY, Appearance.SYSTEM)
    val tintID = rememberPref("appearance.tint", YYTints.Default.id)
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
    CompositionLocalProvider(
        LocalPalette provides if (dark) YYColors.Dark else YYColors.Light,
        LocalDark provides dark,
        LocalStatusBarDark provides dark,
        LocalSystemBarOverride provides override,
        LocalTint provides (YYTints.All.firstOrNull { it.id == tintID.value } ?: YYTints.Default),
        content = content,
    )
}

/**
 * Syncs the enclosing Dialog window's system bar icon contrast (e.g. Material 3's
 * `ModalBottomSheet`, whose Dialog window otherwise inherits the light theme / system dark mode).
 */
@Composable
fun SyncDialogSystemBars(
    statusBarDark: Boolean = LocalStatusBarDark.current,
    navBarDark: Boolean = LocalDark.current,
) {
    val view = LocalView.current
    if (view.isInEditMode) return
    val latestStatusDark by rememberUpdatedState(statusBarDark)
    val latestNavDark by rememberUpdatedState(navBarDark)
    fun apply() {
        val window = view.findDialogWindow() ?: return
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !latestStatusDark
        controller.isAppearanceLightNavigationBars = !latestNavDark
    }
    SideEffect { apply() }
    LaunchedEffect(view, statusBarDark, navBarDark) {
        apply()
        view.post { apply() }
    }
}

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

