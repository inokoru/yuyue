package app.yuyue.speech

import app.yuyue.analytics.AirTraffic
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MiliVoiceTest {

    @Test
    fun miliLanguageSupportCoversMandarinAndEnglishOnly() {
        assertTrue(MiliModel.supportsLanguage("zh"))
        assertTrue(MiliModel.supportsLanguage("zh-Hans"))
        assertTrue(MiliModel.supportsLanguage("zh-Hant"))
        assertTrue(MiliModel.supportsLanguage("zh-TW"))
        assertTrue(MiliModel.supportsLanguage("cmn"))
        assertTrue(MiliModel.supportsLanguage("en"))
        assertTrue(MiliModel.supportsLanguage("en-US"))
        assertTrue(MiliModel.supportsLanguage("en-GB"))

        assertFalse(MiliModel.supportsLanguage("yue"))
        assertFalse(MiliModel.supportsLanguage("zh-HK"))
        assertFalse(MiliModel.supportsLanguage("ja"))
        assertFalse(MiliModel.supportsLanguage("fr"))
        assertFalse(MiliModel.supportsLanguage(""))
    }

    @Test
    fun miliBuiltinVoiceCatalogAndManifestMatchV031() {
        val voices = MiliModel.allSpeakers()
        assertEquals(3, voices.size)
        assertEquals(listOf("mili.suqing", "mili.linxi", "mili.luchuan"), voices.map { it.id })

        val manifest = MiliModel.bundleManifest()
        assertEquals(5, manifest.size)
        assertEquals(8_458_272uL, manifest.sumOf { it.sizeBytes })
        assertTrue(manifest.all { it.sha256.length == 64 && it.sizeBytes > 0uL })
    }

    @Test
    fun airTrafficClassifiesMiliVoicesAsLocalMili() {
        assertEquals("local_mili", AirTraffic.normalizeTtsEngine("mili"))
        assertEquals("local_mili", AirTraffic.normalizeTtsEngine("local_mili"))
        assertEquals("local_mili", AirTraffic.ttsEngineForVoiceId("mili.suqing"))
        assertEquals("local_mili", AirTraffic.ttsEngineForVoiceId("mili.luchuan"))

        val spec = MiliModel.allSpeakers().first()
        val voice = MiliVoice(spec)
        assertEquals("local_mili", AirTraffic.ttsEngineForVoice(voice))
        assertTrue(voice.speaks("zh-Hans"))
        assertTrue(voice.speaks("en-US"))
        assertFalse(voice.speaks("ja"))
    }
}
