package app.yuyue

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import app.yuyue.design.Prefs
import java.util.Locale

/**
 * 通用 › 语言: 跟随系统, 简体中文, 繁體中文 or English, for 语阅 alone. From Android 13 it is the
 * system's own app language (the same as 设置 › 应用 › 语阅 › 语言); before that, a setting of ours.
 * Chosen, the screen is made again in the new words at once, with the ink line passing over it.
 */
object AppLanguage {
    const val SYSTEM = "system"
    const val ZH = "zh"
    const val ZH_HANT = "zh-Hant"
    const val EN = "en"
    private const val KEY = "app.language"

    /** The screen was just made again for a new language: sweep it, and stay on 通用. */
    var sweepPending = false
    var reopenGeneral = false

    fun isTraditional(locale: Locale?): Boolean {
        if (locale == null || locale.language != "zh") return false
        val script = locale.script
        if (script.equals("Hant", ignoreCase = true)) return true
        if (script.equals("Hans", ignoreCase = true)) return false
        return locale.country.equals("TW", true)
            || locale.country.equals("HK", true)
            || locale.country.equals("MO", true)
    }

    fun chosen(context: Context): String {
        if (Build.VERSION.SDK_INT >= 33) {
            val locales = context.getSystemService(LocaleManager::class.java).applicationLocales
            if (locales.isEmpty) return SYSTEM
            val first = locales[0]
            return when {
                first.language == "zh" && isTraditional(first) -> ZH_HANT
                first.language == "zh" -> ZH
                else -> EN
            }
        }
        return Prefs.string(KEY, SYSTEM)
    }

    /** The system's own UI language, under any choice of ours: ZH, ZH_HANT or EN. */
    fun systemLanguage(context: Context): String {
        val system = if (Build.VERSION.SDK_INT >= 33) context.getSystemService(LocaleManager::class.java).systemLocales
                     else Resources.getSystem().configuration.locales
        val first = system[0] ?: return ZH
        return when {
            first.language == "zh" && isTraditional(first) -> ZH_HANT
            first.language == "zh" -> ZH
            else -> EN
        }
    }

    /** Whether the system itself speaks Chinese, under any choice of ours. */
    fun systemChinese(context: Context): Boolean = systemLanguage(context) != EN

    /** The language the words are in: what was chosen, or the system's. */
    fun effective(context: Context): String {
        if (Build.VERSION.SDK_INT >= 33) {
            val first = LocaleList.getDefault()[0]
            return when {
                first?.language == "zh" && isTraditional(first) -> ZH_HANT
                first?.language == "zh" -> ZH
                else -> EN
            }
        }
        apply(context)
        return when (val chosen = Prefs.string(KEY, SYSTEM)) {
            ZH, ZH_HANT, EN -> chosen
            else -> systemLanguage(context)
        }
    }

    fun chinese(context: Context): Boolean = effective(context) != EN

    fun traditional(context: Context): Boolean = effective(context) == ZH_HANT

    /** On Android 12 and below, keep Locale.getDefault() and Resources locales aligned with the chosen app language. */
    fun apply(context: Context) {
        if (Build.VERSION.SDK_INT >= 33) return
        val locales = when (Prefs.string(KEY, SYSTEM)) {
            ZH -> LocaleList(Locale.SIMPLIFIED_CHINESE)
            ZH_HANT -> LocaleList(Locale.TRADITIONAL_CHINESE)
            EN -> LocaleList(Locale.ENGLISH)
            else -> {
                val sys = Resources.getSystem().configuration.locales
                if (!sys.isEmpty) sys else LocaleList(Locale.getDefault())
            }
        }
        val primary = locales[0]
        if (LocaleList.getDefault() != locales) LocaleList.setDefault(locales)
        if (Locale.getDefault() != primary ||
            Locale.getDefault(Locale.Category.DISPLAY) != primary ||
            Locale.getDefault(Locale.Category.FORMAT) != primary
        ) {
            Locale.setDefault(primary)
        }
        applyConfiguration(context, locales)
        context.applicationContext?.takeIf { it !== context }?.let { applyConfiguration(it, locales) }
    }

    @Suppress("DEPRECATION")
    private fun applyConfiguration(context: Context, locales: LocaleList) {
        val res = context.resources ?: return
        if (res.configuration.locales == locales) return
        val config = Configuration(res.configuration).apply { setLocales(locales) }
        res.updateConfiguration(config, res.displayMetrics)
    }

    fun choose(activity: Activity, value: String) {
        if (value == chosen(activity)) return
        val before = L10n.kind
        if (Build.VERSION.SDK_INT >= 33) {
            val tags = when (value) {
                ZH -> "zh-Hans"
                ZH_HANT -> "zh-Hant"
                EN -> "en"
                else -> ""
            }
            Prefs.set(KEY, value)
            activity.getSystemService(LocaleManager::class.java).applicationLocales = LocaleList.forLanguageTags(tags)
            val after = kindAfter(activity, value)
            if (after != before) { sweepPending = true; reopenGeneral = true }
        } else {
            Prefs.set(KEY, value)
            apply(activity)
            val after = kindAfter(activity, value)
            if (after != before) {
                sweepPending = true
                reopenGeneral = true
                activity.recreate()
            }
        }
    }

    private fun kindAfter(context: Context, value: String): L10n.Kind {
        val tag = if (value == SYSTEM) systemLanguage(context) else value
        return when (tag) {
            ZH_HANT -> L10n.Kind.Hant
            EN -> L10n.Kind.En
            else -> L10n.Kind.Hans
        }
    }
}
