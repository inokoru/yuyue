package app.yuyue

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import androidx.annotation.DrawableRes
import androidx.compose.ui.graphics.Color

/**
 * The primary blue fish followed by the six original 阅 paper and bookcloth icons,
 * matching iOS/macOS (`AppIconChoice`) and Windows (`ThemeHelper.AppIcons`).
 *
 * Each entry corresponds to an `<activity-alias>` in `AndroidManifest.xml` targeting
 * `.AppActivity`. Keep [aliasName] stable once shipped so existing launcher shortcuts stay valid.
 */
enum class AppIconChoice(
    val id: String,
    val titleKey: String,
    val aliasName: String,
    val isDefault: Boolean,
    val bgTop: Color,
    val bgBottom: Color,
    @param:DrawableRes val previewForegroundRes: Int,
    /** Whether [previewForegroundRes] is a 108dp adaptive-icon vector (cropped 1.5x to the 72dp mask). */
    val isAdaptiveForeground: Boolean,
) {
    Fish(
        id = "fish",
        titleKey = "蓝鱼",
        aliasName = ".MainActivity",
        isDefault = true,
        bgTop = Color(0xFFF7EFE6),
        bgBottom = Color(0xFFF7EFE6),
        previewForegroundRes = R.drawable.about_brand_mark,
        isAdaptiveForeground = false,
    ),
    Default(
        id = "default",
        titleKey = "宣纸",
        aliasName = ".AppIconPaper",
        isDefault = false,
        bgTop = Color(0xFFFCFBF8),
        bgBottom = Color(0xFFEDE8DD),
        previewForegroundRes = R.drawable.ic_launcher_paper_foreground,
        isAdaptiveForeground = true,
    ),
    Night(
        id = "night",
        titleKey = "暗夜",
        aliasName = ".AppIconNight",
        isDefault = false,
        bgTop = Color(0xFF25231F),
        bgBottom = Color(0xFF171613),
        previewForegroundRes = R.drawable.ic_launcher_night_foreground,
        isAdaptiveForeground = true,
    ),
    Camel(
        id = "camel",
        titleKey = "暖纸",
        aliasName = ".AppIconCamel",
        isDefault = false,
        bgTop = Color(0xFF8F6840),
        bgBottom = Color(0xFF6E4E2D),
        previewForegroundRes = R.drawable.ic_launcher_camel_foreground,
        isAdaptiveForeground = true,
    ),
    Sage(
        id = "sage",
        titleKey = "草木",
        aliasName = ".AppIconSage",
        isDefault = false,
        bgTop = Color(0xFF4F7657),
        bgBottom = Color(0xFF3B5B42),
        previewForegroundRes = R.drawable.ic_launcher_sage_foreground,
        isAdaptiveForeground = true,
    ),
    Mist(
        id = "mist",
        titleKey = "烟雨",
        aliasName = ".AppIconMist",
        isDefault = false,
        bgTop = Color(0xFF4F6D88),
        bgBottom = Color(0xFF3A536A),
        previewForegroundRes = R.drawable.ic_launcher_mist_foreground,
        isAdaptiveForeground = true,
    ),
    Blush(
        id = "blush",
        titleKey = "海棠",
        aliasName = ".AppIconBlush",
        isDefault = false,
        bgTop = Color(0xFFA5656F),
        bgBottom = Color(0xFF854D57),
        previewForegroundRes = R.drawable.ic_launcher_blush_foreground,
        isAdaptiveForeground = true,
    );

    val title: String get() = t(titleKey)

    fun componentName(packageName: String): ComponentName =
        ComponentName(packageName, fullClassName(packageName, aliasName))

    companion object {
        fun byId(id: String?): AppIconChoice =
            entries.firstOrNull { it.id == id } ?: Fish

        internal fun fullClassName(packageName: String, aliasName: String): String =
            if (aliasName.startsWith(".")) "$packageName$aliasName" else aliasName
    }
}

/** Reads and switches Android launcher `<activity-alias>` components via [PackageManager]. */
object AppIcon {
    internal interface Backend {
        fun stateOf(choice: AppIconChoice): Int
        fun setEnabled(choice: AppIconChoice, enabled: Boolean)
    }

    internal fun isAliasEnabled(state: Int, defaultEnabled: Boolean): Boolean = when (state) {
        PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
        PackageManager.COMPONENT_ENABLED_STATE_DISABLED_USER,
        PackageManager.COMPONENT_ENABLED_STATE_DISABLED_UNTIL_USED -> false
        else -> defaultEnabled
    }

    internal fun resolveCurrent(stateOf: (AppIconChoice) -> Int): AppIconChoice {
        val enabled = AppIconChoice.entries.filter { choice ->
            isAliasEnabled(stateOf(choice), choice.isDefault)
        }
        // If an interrupted switch ever left two aliases enabled, prefer the explicitly chosen alternate.
        return enabled.firstOrNull { !it.isDefault } ?: enabled.firstOrNull() ?: AppIconChoice.Fish
    }

    /**
     * Switches to [target] by enabling its alias first and disabling every other enabled alias second,
     * so at no point is the app left without a launcher entry.
     */
    internal fun applyChoice(target: AppIconChoice, backend: Backend): Boolean {
        val currentlyEnabled = AppIconChoice.entries.filter { choice ->
            isAliasEnabled(backend.stateOf(choice), choice.isDefault)
        }
        if (currentlyEnabled.size == 1 && currentlyEnabled.first() == target) {
            return true
        }
        if (target !in currentlyEnabled) {
            backend.setEnabled(target, true)
        }
        for (other in currentlyEnabled) {
            if (other != target) {
                backend.setEnabled(other, false)
            }
        }
        return true
    }

    fun current(context: Context): AppIconChoice {
        val appContext = context.applicationContext ?: context
        val pm = appContext.packageManager ?: return AppIconChoice.Fish
        val pkg = appContext.packageName
        return runCatching {
            resolveCurrent { choice -> pm.getComponentEnabledSetting(choice.componentName(pkg)) }
        }.getOrDefault(AppIconChoice.Fish)
    }

    fun select(context: Context, target: AppIconChoice): Boolean {
        val appContext = context.applicationContext ?: context
        val pm = appContext.packageManager ?: return false
        val pkg = appContext.packageName
        val backend = object : Backend {
            override fun stateOf(choice: AppIconChoice): Int =
                pm.getComponentEnabledSetting(choice.componentName(pkg))

            override fun setEnabled(choice: AppIconChoice, enabled: Boolean) {
                val newState = if (enabled) {
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                } else {
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                }
                pm.setComponentEnabledSetting(
                    choice.componentName(pkg),
                    newState,
                    PackageManager.DONT_KILL_APP,
                )
            }
        }
        return runCatching { applyChoice(target, backend) }.getOrDefault(false)
    }
}
