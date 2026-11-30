package app.yuyue

import android.content.Context
import org.json.JSONObject

/**
 * The interface's words. Code says `t("已导入 %lld 本书", n)`: the Chinese is the key, exactly as
 * in the Apple app's catalog (apple/Yuyue/Localizable.xcstrings), Swift format specifiers and
 * all, so both apps say the same thing. 简体中文 shows the key; 繁體中文 looks it up in
 * assets/l10n/zh-Hant.json (scripts/l10n-zh-hant.py, the same ZhHant tables the books use);
 * any other language gets assets/l10n/en.json (scripts/l10n-android.py).
 */
object L10n {
    enum class Kind { Hans, Hant, En }

    private var table: Map<String, Any>? = null

    var kind: Kind = Kind.Hans
        private set

    /** Whether the interface speaks Chinese, as the core is told too. */
    val chinese: Boolean get() = kind != Kind.En

    val traditional: Boolean get() = kind == Kind.Hant

    fun load(context: Context) {
        kind = when {
            AppLanguage.traditional(context) -> Kind.Hant
            AppLanguage.chinese(context) -> Kind.Hans
            else -> Kind.En
        }
        table = null
        val asset = when (kind) {
            Kind.Hans -> return
            Kind.Hant -> "l10n/zh-Hant.json"
            Kind.En -> "l10n/en.json"
        }
        val text = context.assets.open(asset).bufferedReader().use { it.readText() }
        val json = JSONObject(text)
        table = buildMap {
            for (key in json.keys()) {
                when (val v = json.get(key)) {
                    is JSONObject if v.has("subs") -> put(key, Counted(v.getString("text"), v.getJSONObject("subs").let { subs ->
                        subs.keys().asSequence().associateWith { name ->
                            subs.getJSONArray(name).let { Counted.Sub(it.getInt(0), it.getString(1), it.getString(2), it.getString(3)) }
                        }
                    }))
                    is JSONObject -> put(key, v.keys().asSequence().associateWith { v.getString(it) })
                    else -> put(key, v.toString())
                }
            }
        }
    }

    fun get(key: String, args: Array<out Any?>): String {
        val norm = Array(args.size) { i ->
            when (val a = args[i]) {
                is UInt -> a.toLong()
                is ULong -> a.toLong()
                is UShort -> a.toInt()
                is UByte -> a.toInt()
                else -> a
            }
        }
        val found = table?.get(key)
        val pattern = when (found) {
            is String -> found
            is Counted -> found.pattern(norm)
            is Map<*, *> -> {
                val n = norm.firstOrNull { it is Number } as Number?
                (found[if (n?.toLong() == 1L) "one" else "other"] ?: found["other"]) as String
            }
            else -> key
        }
        if (norm.isEmpty()) return pattern.replace("%%", "%")
        return String.format(kotlin(pattern), *norm)
    }

    /** A key with several counts, each worded on its own: `%#@n@` in `text` becomes `n`'s one or
     *  other, with `%arg` as its argument. */
    private class Counted(val text: String, val subs: Map<String, Sub>) {
        class Sub(val arg: Int, val spec: String, val one: String, val other: String)

        fun pattern(args: Array<out Any?>): String = Regex("""%#@(\w+)@""").replace(text) { m ->
            val sub = subs[m.groupValues[1]] ?: return@replace m.value
            val n = (args.getOrNull(sub.arg - 1) as? Number)?.toLong()
            (if (n == 1L) sub.one else sub.other).replace("%arg", "%${sub.arg}\$${sub.spec}")
        }
    }

    private val swiftSpec = Regex("""%(\d+\$)?([-+ 0#]*\d*(?:\.\d+)?)(lld|ld|llu|lu|u|@)""")

    /** Swift's specifiers as Java's: %@ → %s, %lld → %d. */
    private fun kotlin(p: String): String = swiftSpec.replace(p) { m ->
        val (pos, flags, kind) = m.destructured
        "%$pos$flags" + if (kind == "@") "s" else "d"
    }
}

/** The interface's words for `key` (Chinese, as in the Apple catalog), formatted with `args`. */
fun t(key: String, vararg args: Any?): String = L10n.get(key, args)
