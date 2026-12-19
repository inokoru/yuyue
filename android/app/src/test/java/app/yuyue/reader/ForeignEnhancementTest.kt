package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ForeignEnhancementTest {
    @Test
    fun glossSizeDefaultsToMdAndMapsCssValues() {
        assertEquals(ForeignPrefs.GlossSize.MD, ForeignPrefs.GlossSize.of(null))
        assertEquals(ForeignPrefs.GlossSize.MD, ForeignPrefs.GlossSize.of(""))
        assertEquals(ForeignPrefs.GlossSize.MD, ForeignPrefs.GlossSize.of("invalid"))
        assertNull(ForeignPrefs.GlossSize.MD.cssValue)
        assertEquals("sm", ForeignPrefs.GlossSize.SM.cssValue)
        assertEquals("lg", ForeignPrefs.GlossSize.LG.cssValue)
        assertEquals("xl", ForeignPrefs.GlossSize.XL.cssValue)
        assertEquals("xxl", ForeignPrefs.GlossSize.XXL.cssValue)

        assertEquals(100, ForeignPrefs.glossPercent(null))
        assertEquals(145, ForeignPrefs.glossPercent("xxl"))
        assertEquals(120, ForeignPrefs.glossPercent("120%"))
        assertEquals(70, ForeignPrefs.glossPercent("40%"))
        assertEquals(160, ForeignPrefs.glossPercent("200%"))
        assertNull(ForeignPrefs.glossPreset("120%"))
        assertEquals(ForeignPrefs.GlossSize.LG, ForeignPrefs.glossPreset("115%"))
        assertEquals("lg", ForeignPrefs.glossStorageValue(115))
        assertEquals("120%", ForeignPrefs.glossStorageValue(120))
        assertNull(ForeignPrefs.glossSizeCss("md"))
        assertNull(ForeignPrefs.glossSizeCss("100%"))
        assertEquals("120%", ForeignPrefs.glossSizeCss("120%"))
        assertEquals("xxl", ForeignPrefs.glossSizeCss("145%"))
    }

    @Test
    fun wordVoicePreferenceClassifiesFollowSystemAndExplicit() {
        assertEquals(WordVoice.PreferenceKind.FOLLOW_READING, WordVoice.classifyPreference(""))
        assertEquals(WordVoice.PreferenceKind.FOLLOW_READING, WordVoice.classifyPreference("   "))
        assertEquals(WordVoice.PreferenceKind.SYSTEM, WordVoice.classifyPreference(ForeignPrefs.SYSTEM_VOICE_SENTINEL))
        assertEquals(WordVoice.PreferenceKind.EXPLICIT, WordVoice.classifyPreference("kokoro.af_heart"))
        assertEquals(WordVoice.PreferenceKind.EXPLICIT, WordVoice.classifyPreference("cloud.edge.en-US-JennyNeural"))
    }
}
