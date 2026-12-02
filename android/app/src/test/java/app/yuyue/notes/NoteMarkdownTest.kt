package app.yuyue.notes

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NoteMarkdownTest {
    @Test
    fun parse_bareCrAndUserRegressionSample_rendersAllBlocksAndInlines() {
        val raw =
            "# 一级标题\r\r" +
                "## 二级标题\r\r" +
                "- 无序列表\r" +
                "  - 缩进两个空格成为下一级\r" +
                "- 第二项\r\r" +
                "1. 有序列表\r" +
                "2. 回车自动续号\r\r" +
                "**加粗**、*斜体*、***加粗斜体***、~~删除线~~、==高亮=="

        val blocks = NoteMarkdown.parse(raw)
        assertEquals(8, blocks.size)

        val h1 = blocks[0] as NoteMarkdown.Block.Heading
        assertEquals(1, h1.level)
        assertEquals(listOf(NoteMarkdown.Inline.Text("一级标题")), h1.inlines)

        val h2 = blocks[1] as NoteMarkdown.Block.Heading
        assertEquals(2, h2.level)

        val ul1 = blocks[2] as NoteMarkdown.Block.ListItem
        assertEquals(NoteMarkdown.ListKind.Unordered, ul1.kind)
        assertEquals(0, ul1.indent)
        assertEquals("•", ul1.marker)

        val ulSub = blocks[3] as NoteMarkdown.Block.ListItem
        assertEquals(1, ulSub.indent)
        assertEquals("◦", ulSub.marker)

        val ol1 = blocks[5] as NoteMarkdown.Block.ListItem
        assertEquals(NoteMarkdown.ListKind.Ordered, ol1.kind)
        assertEquals("1.", ol1.marker)

        val ol2 = blocks[6] as NoteMarkdown.Block.ListItem
        assertEquals("2.", ol2.marker)

        val para = blocks[7] as NoteMarkdown.Block.Paragraph
        assertTrue(para.inlines.any { it is NoteMarkdown.Inline.Strong && it.children == listOf(NoteMarkdown.Inline.Text("加粗")) })
        assertTrue(para.inlines.any { it is NoteMarkdown.Inline.Emphasis && it.children == listOf(NoteMarkdown.Inline.Text("斜体")) })
        assertTrue(
            para.inlines.any {
                it is NoteMarkdown.Inline.Strong &&
                    it.children == listOf(NoteMarkdown.Inline.Emphasis(listOf(NoteMarkdown.Inline.Text("加粗斜体"))))
            },
        )
        assertTrue(para.inlines.any { it is NoteMarkdown.Inline.Strike && it.children == listOf(NoteMarkdown.Inline.Text("删除线")) })
        assertTrue(para.inlines.any { it is NoteMarkdown.Inline.Highlight && it.children == listOf(NoteMarkdown.Inline.Text("高亮")) })
    }

    @Test
    fun parse_fullGfmBlocksAndInlineSafety() {
        val md = """
            ### 标题含 **粗体** 与 C#
            #不是标题

            - [ ] 待办
              - [x] 完成

            > [!tip] 提示
            > 第一层
            > > 第二层

            ```kotlin
            val x = "**raw**"
            ```

            | A | B | C |
            | :--- | :---: | ---: |
            | 1 | **2** | 3 |

            ---

            保留\*星号\*，snake_case_var 不变，[链接](https://example.com)，==**高亮粗体**==[^1]。

            [^1]: 脚注说明
        """.trimIndent()

        val blocks = NoteMarkdown.parse(md)
        val h3 = blocks[0] as NoteMarkdown.Block.Heading
        assertEquals(3, h3.level)
        assertTrue(h3.inlines.any { it is NoteMarkdown.Inline.Text && "C#" in it.value })

        val task1 = blocks[2] as NoteMarkdown.Block.ListItem
        assertEquals(NoteMarkdown.ListKind.Task, task1.kind)
        assertEquals(false, task1.checked)

        val task2 = blocks[3] as NoteMarkdown.Block.ListItem
        assertEquals(true, task2.checked)
        assertEquals(1, task2.indent)

        val quote = blocks[4] as NoteMarkdown.Block.BlockQuote
        assertEquals("TIP", quote.calloutType)
        assertEquals("提示", quote.calloutTitle)
        assertTrue(quote.children.any { it is NoteMarkdown.Block.BlockQuote })

        val code = blocks[5] as NoteMarkdown.Block.CodeBlock
        assertEquals("kotlin", code.language)
        assertEquals("val x = \"**raw**\"", code.code)

        val table = blocks[6] as NoteMarkdown.Block.Table
        assertEquals(listOf(NoteMarkdown.TableAlign.Left, NoteMarkdown.TableAlign.Center, NoteMarkdown.TableAlign.Right), table.alignments)
        assertEquals(1, table.rows.size)

        assertTrue(blocks[7] is NoteMarkdown.Block.HorizontalRule)
        assertTrue(blocks[9] is NoteMarkdown.Block.FootnoteDef)

        assertTrue(NoteMarkdown.isSafeLinkUri("https://example.com"))
        assertFalse(NoteMarkdown.isSafeLinkUri("javascript:alert(1)"))
    }
}
