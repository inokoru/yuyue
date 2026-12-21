package app.yuyue.reader

/**
 * Android WebView's generic `sans-serif` goes through Blink's CJK fallback hack for zh/ja/ko
 * content (`FontCache::GetGenericFamilyNameForScript`), which returns the locale fallback face
 * (Noto Sans CJK on many ROMs) instead of the system's default `sans-serif` family that Compose
 * and the system UI draw with. A quoted "sans-serif" is an ordinary family name, so Blink skips
 * the generic-family path and Skia looks it up directly in the system font config. The reader's
 * existing stack stays behind it as fallback for platforms or ROMs without that family.
 */
internal object SystemSans {
    internal fun css(fallbackSans: String): String {
        val stack = if (fallbackSans.isBlank()) "\"sans-serif\"" else "\"sans-serif\",$fallbackSans"
        return ":root{--yy-sans:$stack}"
    }

    /** Puts the override after reader.css so it wins the cascade. */
    internal fun inject(html: String, css: String): String {
        if (css.isEmpty()) return html
        val head = html.indexOf("</head>")
        if (head < 0) return html
        return html.substring(0, head) + "<style id=\"yy-system-sans\">" + css + "</style>\n" + html.substring(head)
    }
}
