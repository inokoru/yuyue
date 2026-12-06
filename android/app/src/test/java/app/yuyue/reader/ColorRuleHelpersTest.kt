package app.yuyue.reader

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import org.junit.Assert.assertEquals
import org.junit.Test

class ColorRuleHelpersTest {

    @Test
    fun parsesAndSplitsMultiKeywordTermsWithoutBreakingEnglishSpaces() {
        assertEquals(
            listOf("林黛玉", "贾宝玉", "Mr. Darcy"),
            ColorRuleHelpers.parseKeywordTerms(" 林黛玉 \n\n贾宝玉\n林黛玉\nMr. Darcy\n"),
        )
        assertEquals(
            listOf("林黛玉", "黛玉", "宝玉", "贾宝玉"),
            ColorRuleHelpers.splitPastedKeywordTerms("林黛玉|黛玉、宝玉，贾宝玉\n宝玉"),
        )
    }

    @Test
    fun insertsRegexSymbolsAtCaretAndPlacesCursorInsideBrackets() {
        val initial = TextFieldValue("第回", selection = TextRange(1))
        val withGroup = ColorRuleHelpers.applyRegexSymbol(initial, "()", -1)
        assertEquals("第()回", withGroup.text)
        assertEquals(TextRange(2), withGroup.selection)

        val withPipe = ColorRuleHelpers.applyRegexSymbol(withGroup, "|", 0)
        assertEquals("第(|)回", withPipe.text)
        assertEquals(TextRange(3), withPipe.selection)

        val replaced = ColorRuleHelpers.applyRegexSymbol(
            TextFieldValue("abc", selection = TextRange(1, 2)),
            "[]",
            -1,
        )
        assertEquals("a[]c", replaced.text)
        assertEquals(TextRange(2), replaced.selection)
    }
}
