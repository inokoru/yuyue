package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SystemSansTest {

    @Test
    fun `override leads with a quoted sans-serif family and keeps the token stack as fallback`() {
        val css = SystemSans.css("-apple-system,BlinkMacSystemFont,\"PingFang SC\",sans-serif")
        assertEquals(":root{--yy-sans:\"sans-serif\",-apple-system,BlinkMacSystemFont,\"PingFang SC\",sans-serif}", css)
        assertEquals(":root{--yy-sans:\"sans-serif\"}", SystemSans.css(""))
        assertEquals(":root{--yy-sans:\"sans-serif\"}", SystemSans.css("   "))
    }

    @Test
    fun `inject places the override after reader css and before head close`() {
        val html = """
            <!DOCTYPE html>
            <html lang="zh-CN" style="--yy-font:var(--yy-sans)">
            <head>
            <meta charset="utf-8">
            <link rel="stylesheet" href="/app/reader.css?v=1">
            </head>
            <body><main id="yy-content">正文</main></body>
            </html>
        """.trimIndent()
        val css = SystemSans.css("sans-serif")
        val out = SystemSans.inject(html, css)
        assertTrue(out.contains("<link rel=\"stylesheet\" href=\"/app/reader.css?v=1\">\n<style id=\"yy-system-sans\">$css</style>\n</head>"))
        assertTrue(out.contains("<body><main id=\"yy-content\">正文</main></body>"))
        // Empty CSS and HTML without a head are left untouched.
        assertEquals(html, SystemSans.inject(html, ""))
        assertEquals("<html><body></body></html>", SystemSans.inject("<html><body></body></html>", css))
    }
}
