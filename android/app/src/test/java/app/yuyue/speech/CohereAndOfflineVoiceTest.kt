package app.yuyue.speech

import app.yuyue.reader.shadowingAlignment
import uniffi.yuyue_core.ShadowToken
import uniffi.yuyue_core.ShadowTokenKind
import uniffi.yuyue_core.ShadowingReport
import app.yuyue.reader.SHADOWING_FEATURE_ENABLED
import app.yuyue.reader.ShadowingPracticeItem
import app.yuyue.reader.ShadowingPracticeMode
import app.yuyue.reader.ShadowingTextSplitter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.SpeakerTurn

class CohereAndOfflineVoiceTest {

    @Test
    fun shadowingPracticeIsAvailableWithOptionalTranslation() {
        assertTrue(SHADOWING_FEATURE_ENABLED)
        val item = ShadowingPracticeItem("1", "Hello.", subtitle = "0:05", translation = "你好。")
        assertEquals("你好。", item.translation)
        assertEquals("0:05", item.subtitle)
        assertEquals(null, ShadowingPracticeItem("2", "Hello.").translation)
    }

    @Test
    fun shadowingDotsStayOnSecondOccurrenceAfterEmojiAndPunctuation() {
        val report = ShadowingReport(50u, 1u, 2u, 0u, null, 1.0, listOf(
            ShadowToken("你", "你", ShadowTokenKind.MATCHED, 0.0, 0.3),
            ShadowToken("你", null, ShadowTokenKind.MISSED, null, null),
        ), emptyList())
        val aligned = shadowingAlignment("🌱你，你。", report)
        assertEquals(listOf(2..2, 4..4), aligned.map { it.first })
        assertEquals(4..4, aligned.single { it.second.kind == ShadowTokenKind.MISSED }.first)
    }

    @Test
    fun shadowingTextSplitterDistinguishesKoreanJapaneseChineseAndEnglish() {
        // Korean Hangul is space-delimited, NOT unspaced CJK
        assertTrue(ShadowingTextSplitter.containsHangul("안녕하세요 반갑습니다"))
        assertFalse(ShadowingTextSplitter.containsCjk("안녕하세요 반갑습니다"))
        assertFalse(ShadowingTextSplitter.containsKana("안녕하세요 반갑습니다"))
        assertFalse(ShadowingTextSplitter.isUnspacedLanguage("auto", "안녕하세요 반갑습니다"))
        assertFalse(ShadowingTextSplitter.isUnspacedLanguage("ko-KR", "안녕하세요"))
        assertEquals("ko", ShadowingTextSplitter.effectiveLanguage("auto", "안녕하세요 반갑습니다"))
        assertEquals("ko", ShadowingTextSplitter.effectiveLanguage("", "한국어"))

        // Multi-word Korean phrase must NOT be treated as a single word; single Korean word IS a single word
        assertTrue(ShadowingTextSplitter.isSingleWord("안녕하세요"))
        assertFalse(ShadowingTextSplitter.isSingleWord("안녕하세요 반갑습니다"))

        // Japanese with Kana
        assertTrue(ShadowingTextSplitter.containsKana("こんにちは世界"))
        assertTrue(ShadowingTextSplitter.containsCjk("こんにちは世界"))
        assertTrue(ShadowingTextSplitter.isUnspacedLanguage("auto", "こんにちは世界"))
        assertTrue(ShadowingTextSplitter.isUnspacedLanguage("ja-JP", "熾烈"))
        assertEquals("ja", ShadowingTextSplitter.effectiveLanguage("auto", "熾烈な"))

        // Chinese Han
        assertTrue(ShadowingTextSplitter.containsCjk("满纸荒唐言"))
        assertFalse(ShadowingTextSplitter.containsKana("满纸荒唐言"))
        assertFalse(ShadowingTextSplitter.containsHangul("满纸荒唐言"))
        assertTrue(ShadowingTextSplitter.isUnspacedLanguage("auto", "满纸荒唐言"))
        assertEquals("zh", ShadowingTextSplitter.effectiveLanguage("auto", "满纸荒唐言"))

        // English & explicit language overrides
        assertFalse(ShadowingTextSplitter.containsCjk("Hello world"))
        assertFalse(ShadowingTextSplitter.isUnspacedLanguage("en", "Hello world"))
        assertEquals("en", ShadowingTextSplitter.effectiveLanguage("auto", "Hello world"))
        assertEquals("fr", ShadowingTextSplitter.effectiveLanguage("fr-FR", "Bonjour"))
        assertEquals("de", ShadowingTextSplitter.effectiveLanguage("de", "Hallo"))
    }

    @Test
    fun shadowingTextSplitterClassifiesWordPhraseAndParagraph() {
        val (wordMode, wordItems, _) = ShadowingTextSplitter.classify("serendipity")
        assertEquals(ShadowingPracticeMode.Word, wordMode)
        assertEquals(listOf("serendipity"), wordItems.map { it.text })

        val (phraseMode, phraseItems, _) = ShadowingTextSplitter.classify("It is only with the heart.")
        assertEquals(ShadowingPracticeMode.Phrase, phraseMode)
        assertEquals(1, phraseItems.size)

        val (paraMode, paraItems, _) = ShadowingTextSplitter.classify("First sentence. Second sentence! Third?")
        assertEquals(ShadowingPracticeMode.Para, paraMode)
        assertEquals(3, paraItems.size)
    }

    @Test
    fun cohereLanguageRoutingCoversAll14LanguagesAndFallback() {
        assertEquals("auto", CohereListener.normalizeRequestLanguage(null))
        assertEquals("auto", CohereListener.normalizeRequestLanguage(""))
        assertEquals("auto", CohereListener.normalizeRequestLanguage("auto"))
        assertEquals("auto", CohereListener.normalizeRequestLanguage("und"))
        assertEquals("zh", CohereListener.normalizeRequestLanguage("zh-Hans"))
        assertEquals("zh", CohereListener.normalizeRequestLanguage("zh_TW"))
        assertEquals("en", CohereListener.normalizeRequestLanguage("en-US"))
        assertEquals("ja", CohereListener.normalizeRequestLanguage("ja-JP"))
        assertEquals("ko", CohereListener.normalizeRequestLanguage("ko-KR"))
        assertEquals("fr", CohereListener.normalizeRequestLanguage("fr-FR"))
        assertEquals("de", CohereListener.normalizeRequestLanguage("de-DE"))
        assertEquals("es", CohereListener.normalizeRequestLanguage("es-ES"))
        assertEquals("it", CohereListener.normalizeRequestLanguage("it"))
        assertEquals("pt", CohereListener.normalizeRequestLanguage("pt-BR"))
        assertEquals("nl", CohereListener.normalizeRequestLanguage("nl"))
        assertEquals("pl", CohereListener.normalizeRequestLanguage("pl"))
        assertEquals("ar", CohereListener.normalizeRequestLanguage("ar"))
        assertEquals("vi", CohereListener.normalizeRequestLanguage("vi"))
        assertEquals("el", CohereListener.normalizeRequestLanguage("el"))
        assertEquals("yue", CohereListener.normalizeRequestLanguage("yue-HK"))
    }

    @Test
    fun cohereTierPreferencesParseStably() {
        assertEquals(AsrModelTier.NANO, AsrModelTier.parse("nano"))
        assertEquals(AsrModelTier.FULL, AsrModelTier.parse("full"))
        assertEquals(AsrModelTier.NANO, AsrModelTier.parse("unknown"))

        // Per-tier download states are completely isolated (Nano download never mutates Full state)
        try {
            CohereListener.setTierState(AsrModelTier.NANO, CohereListener.State.Idle)
            CohereListener.setTierState(AsrModelTier.FULL, CohereListener.State.Idle)
            CohereListener.setTierState(AsrModelTier.NANO, CohereListener.State.Downloading(0.42))
            assertEquals(CohereListener.State.Downloading(0.42), CohereListener.stateFor(AsrModelTier.NANO))
            assertEquals(CohereListener.State.Idle, CohereListener.stateFor(AsrModelTier.FULL))
            CohereListener.setTierState(AsrModelTier.FULL, CohereListener.State.Ready)
            assertEquals(CohereListener.State.Downloading(0.42), CohereListener.stateFor(AsrModelTier.NANO))
            assertEquals(CohereListener.State.Ready, CohereListener.stateFor(AsrModelTier.FULL))
        } finally {
            CohereListener.setTierState(AsrModelTier.NANO, CohereListener.State.Idle)
            CohereListener.setTierState(AsrModelTier.FULL, CohereListener.State.Idle)
        }
    }

    @Test
    fun cohereDownloadFailureClassificationIsTyped() {
        assertEquals(
            CohereListener.DownloadFailureKind.OutOfSpace,
            CohereListener.classifyDownloadFailure(app.yuyue.library.Library.OutOfSpaceException()),
        )
        assertEquals(
            CohereListener.DownloadFailureKind.Integrity,
            CohereListener.classifyDownloadFailure(ModelDownload.DigestMismatchException()),
        )
        assertEquals(
            CohereListener.DownloadFailureKind.Network,
            CohereListener.classifyDownloadFailure(java.io.IOException("timeout")),
        )
    }

    @Test
    fun stitchSpeakerTurnsAlignsFlippedSpeakerIdsAcrossOverlapWindow() {
        // Window 1 (0..100s): speaker 0 speaks at 86..93s, speaker 1 speaks at 94..99s.
        val prev = listOf(
            SpeakerTurn(speakerId = 0u, t0 = 10.0, t1 = 40.0),
            SpeakerTurn(speakerId = 0u, t0 = 86.0, t1 = 93.0),
            SpeakerTurn(speakerId = 1u, t0 = 94.0, t1 = 99.0),
        )
        // Window 2 (85..185s): Sortformer flipped IDs so local 1 = global 0 and local 0 = global 1.
        val next = listOf(
            SpeakerTurn(speakerId = 1u, t0 = 86.0, t1 = 93.0),
            SpeakerTurn(speakerId = 0u, t0 = 94.0, t1 = 99.0),
            SpeakerTurn(speakerId = 1u, t0 = 102.0, t1 = 120.0),
            SpeakerTurn(speakerId = 0u, t0 = 121.0, t1 = 140.0),
        )
        val stitched = CohereListener.stitchSpeakerTurns(
            prev = prev,
            next = next,
            overlapStart = 85.0,
            overlapEnd = 100.0,
        )
        // Midpoint is 92.5s; turn 1 (86..93) gets clipped to 92.5..93 and remapped 1 -> 0;
        // subsequent turns at 102..120 (local 1) -> global 0, 121..140 (local 0) -> global 1.
        assertEquals(4, stitched.size)
        assertEquals(0u, stitched[0].speakerId)
        assertEquals(92.5, stitched[0].t0, 0.001)
        assertEquals(1u, stitched[1].speakerId)
        assertEquals(0u, stitched[2].speakerId)
        assertEquals(1u, stitched[3].speakerId)
    }
}
