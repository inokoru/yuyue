package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import uniffi.yuyue_core.TranslateProviderKind

class WebSearchAndTranslateTest {

    @Test
    fun translateOrbMappingCoversEveryProviderKind() {
        assertEquals(TranslateOrbSource.MICROSOFT_EDGE, TranslateOrbSource.of(TranslateProviderKind.MICROSOFT_EDGE))
        assertEquals(TranslateOrbSource.GOOGLE_FREE, TranslateOrbSource.of(TranslateProviderKind.GOOGLE_FREE))
        assertEquals(TranslateOrbSource.LINGVA, TranslateOrbSource.of(TranslateProviderKind.LINGVA))
        assertEquals(TranslateOrbSource.TENCENT_TMT, TranslateOrbSource.of(TranslateProviderKind.TENCENT_TMT))
        assertEquals(TranslateOrbSource.DEEPL_FREE, TranslateOrbSource.of(TranslateProviderKind.DEEP_L_FREE))
        assertEquals(TranslateOrbSource.CUSTOM_HTTP, TranslateOrbSource.of(TranslateProviderKind.CUSTOM_HTTP))
    }

    @Test
    fun webSearchAndTranslatePrefKeysStayDistinct() {
        val keys = setOf(
            WebSearchPrefs.PLACEMENT,
            WebSearchPrefs.OPEN_MODE,
            WebSearchPrefs.SMART_LANG,
            TranslatePrefs.AI_MODE,
            TranslatePrefs.BILINGUAL_ENGINE,
        )
        assertEquals(5, keys.size)
        assertNotEquals(WebSearchPrefs.PLACEMENT, TranslatePrefs.BILINGUAL_ENGINE)
    }
}
