package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class FontShelfTest {

    @Test
    fun sanitizeFontBaseStripsForbiddenCharsAndLeadingDots() {
        assertEquals("Noto Serif SC", FontShelf.sanitizeFontBase("Noto Serif SC"))
        assertEquals("霞鹜文楷", FontShelf.sanitizeFontBase("霞鹜文楷"))

        val nasty = FontShelf.sanitizeFontBase("..\"'a/b\\c<d>e;f{g}h")
        assertFalse(nasty.startsWith("."))
        for (forbidden in listOf('/', '\\', '"', '\'', '<', '>', ';', '{', '}')) {
            assertFalse("Should not contain '$forbidden'", nasty.contains(forbidden))
        }
        assertEquals("a-b-cdefgh", nasty)

        // Leading dot exposed after stripping quotes/whitespace must also be trimmed.
        assertEquals("hidden", FontShelf.sanitizeFontBase("  \"..hidden\"  "))
        assertEquals("font", FontShelf.sanitizeFontBase("..."))
        assertEquals("font", FontShelf.sanitizeFontBase("\"'<>;{}"))
        assertEquals("font", FontShelf.sanitizeFontBase("   "))
    }

    @Test
    fun appearanceTextScaleClampsAndSnapsToDiscreteStops() {
        assertEquals(1.0f, app.yuyue.design.Appearance.clampTextScale(0f), 0.0001f)
        assertEquals(1.0f, app.yuyue.design.Appearance.clampTextScale(Float.NaN), 0.0001f)
        assertEquals(0.92f, app.yuyue.design.Appearance.clampTextScale(0.5f), 0.0001f)
        assertEquals(1.24f, app.yuyue.design.Appearance.clampTextScale(2.0f), 0.0001f)
        assertEquals(1.16f, app.yuyue.design.Appearance.clampTextScale(1.13f), 0.0001f)
        assertEquals("大号", app.yuyue.design.Appearance.stopNameZh(1.13f))
        assertEquals("标准", app.yuyue.design.Appearance.stopNameZh(1.0f))
    }
}
