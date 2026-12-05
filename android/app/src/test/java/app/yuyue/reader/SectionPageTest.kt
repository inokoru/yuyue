package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SectionPageTest {

    @Test
    fun `generationOfUrl extracts g parameter and rejects about-blank or missing generation`() {
        assertEquals(1, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html?g=1"))
        assertEquals(42, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/3.html?g=42#fn1"))
        assertEquals(7, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/3.html?foo=1&g=7&bar=2#"))
        assertNull(SectionPage.generationOfUrl("about:blank"))
        assertNull(SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html"))
        assertNull(SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html?g=abc"))
        assertNull(SectionPage.generationOfUrl(null))
        assertNull(SectionPage.generationOfUrl(""))
    }
}
