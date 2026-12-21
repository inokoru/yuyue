package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChapterSummariesTest {
    @Test
    fun cleanSummaryOutputStripsPrefixesAndPreservesStructuredLines() {
        val raw = "```markdown\n一句话总结：鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。\n```"
        assertEquals(
            "鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。",
            ChapterSummaryController.cleanSummaryOutput(raw),
        )
        assertEquals(
            "Lin Zhou receives the key.",
            ChapterSummaryController.cleanSummaryOutput("Chapter Summary: Lin Zhou receives the key."),
        )
    }

    @Test
    fun previewLineExtractsLeadWithoutBoldMarkers() {
        val structured = "摘要：**鲁迅**回溯弃医从文与成书缘由。\n\n要点：\n1. 家道中落：奔走质铺与药店。"
        assertEquals("鲁迅回溯弃医从文与成书缘由。", ChapterSummaryController.previewLine(structured))
    }

    @Test
    fun headnoteStateJsonEncodesFields() {
        val json = ChapterSummaryHeadnoteState(
            enabled = true,
            text = "摘要正文",
            loading = false,
            collapsed = true,
            error = null,
        ).toJson()
        assertTrue(json.contains("\"enabled\":true"))
        assertTrue(json.contains("\"text\":\"摘要正文\""))
        assertTrue(json.contains("\"collapsed\":true"))
        assertFalse(json.contains("\"loading\":true"))
    }
}
