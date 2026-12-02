using Yuyue.Core;
using Yuyue.Reader;
using Xunit;

namespace Yuyue.Tests;

public class NoteMarkdownTests
{
    [Fact]
    public void Parse_BareCrAndExactUserRegressionSample_RendersAllBlocksAndInlines()
    {
        // Reproduces WinUI 3 multiline TextBox bare CR (`\r`) output from user report #29.
        const string raw =
            "# 一级标题\r\r" +
            "## 二级标题\r\r" +
            "- 无序列表\r" +
            "  - 缩进两个空格成为下一级\r" +
            "- 第二项\r\r" +
            "1. 有序列表\r" +
            "2. 回车自动续号\r\r" +
            "**加粗**、*斜体*、***加粗斜体***、~~删除线~~、==高亮==";

        var blocks = NoteMarkdown.Parse(raw);
        Assert.Equal(8, blocks.Count);

        var h1 = Assert.IsType<NoteMarkdown.HeadingBlock>(blocks[0]);
        Assert.Equal(1, h1.Level);
        Assert.Equal("一级标题", Assert.IsType<NoteMarkdown.TextInline>(Assert.Single(h1.Inlines)).Value);

        var h2 = Assert.IsType<NoteMarkdown.HeadingBlock>(blocks[1]);
        Assert.Equal(2, h2.Level);
        Assert.Equal("二级标题", Assert.IsType<NoteMarkdown.TextInline>(Assert.Single(h2.Inlines)).Value);

        var ul1 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[2]);
        Assert.Equal(NoteMarkdown.ListKind.Unordered, ul1.Kind);
        Assert.Equal(0, ul1.IndentLevel);
        Assert.Equal("•", ul1.Marker);

        var ulSub = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[3]);
        Assert.Equal(NoteMarkdown.ListKind.Unordered, ulSub.Kind);
        Assert.Equal(1, ulSub.IndentLevel);
        Assert.Equal("◦", ulSub.Marker);

        var ul2 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[4]);
        Assert.Equal(0, ul2.IndentLevel);

        var ol1 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[5]);
        Assert.Equal(NoteMarkdown.ListKind.Ordered, ol1.Kind);
        Assert.Equal("1.", ol1.Marker);

        var ol2 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[6]);
        Assert.Equal(NoteMarkdown.ListKind.Ordered, ol2.Kind);
        Assert.Equal("2.", ol2.Marker);

        var para = Assert.IsType<NoteMarkdown.ParagraphBlock>(blocks[7]);
        Assert.Contains(para.Inlines, n => n is NoteMarkdown.StrongInline s && s.Children.Count == 1 && s.Children[0] is NoteMarkdown.TextInline { Value: "加粗" });
        Assert.Contains(para.Inlines, n => n is NoteMarkdown.EmphasisInline e && e.Children.Count == 1 && e.Children[0] is NoteMarkdown.TextInline { Value: "斜体" });
        Assert.Contains(para.Inlines, n =>
            n is NoteMarkdown.StrongInline s
            && s.Children.Count == 1
            && s.Children[0] is NoteMarkdown.EmphasisInline e
            && e.Children.Count == 1
            && e.Children[0] is NoteMarkdown.TextInline { Value: "加粗斜体" });
        Assert.Contains(para.Inlines, n => n is NoteMarkdown.StrikeInline st && st.Children[0] is NoteMarkdown.TextInline { Value: "删除线" });
        Assert.Contains(para.Inlines, n => n is NoteMarkdown.HighlightInline hl && hl.Children[0] is NoteMarkdown.TextInline { Value: "高亮" });
    }

    [Fact]
    public void Parse_SupportsFullGfmBlocks_CodeTableTasksCalloutNestedQuoteHrFootnotes()
    {
        const string md = """
            ### 标题含 **粗体** 与 C#
            #不是标题的标签

            - [ ] 待办事项
              - [x] 已完成子项

            > [!tip] 阅读提示
            > 第一层引用
            > > 第二层嵌套引用

            ```csharp
            var x = "**not bold**";
            ```

            | 人物 | 立场 | 评分 |
            | :--- | :---: | ---: |
            | 霍克海默 | **批判理论** | 9.5 |

            ---

            参考[^1]与 `code with *stars*` 和 ``a `b` c``。

            [^1]: 注释内容
            """;

        var blocks = NoteMarkdown.Parse(md);

        var h3 = Assert.IsType<NoteMarkdown.HeadingBlock>(blocks[0]);
        Assert.Equal(3, h3.Level);
        Assert.Contains(h3.Inlines, n => n is NoteMarkdown.StrongInline);
        Assert.Contains(h3.Inlines, n => n is NoteMarkdown.TextInline t && t.Value.Contains("C#"));

        var tagPara = Assert.IsType<NoteMarkdown.ParagraphBlock>(blocks[1]);
        Assert.Equal("#不是标题的标签", Assert.IsType<NoteMarkdown.TextInline>(Assert.Single(tagPara.Inlines)).Value);

        var task1 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[2]);
        Assert.Equal(NoteMarkdown.ListKind.Task, task1.Kind);
        Assert.Equal(false, task1.Checked);
        Assert.Equal(0, task1.IndentLevel);

        var task2 = Assert.IsType<NoteMarkdown.ListItemBlock>(blocks[3]);
        Assert.Equal(NoteMarkdown.ListKind.Task, task2.Kind);
        Assert.Equal(true, task2.Checked);
        Assert.Equal(1, task2.IndentLevel);

        var callout = Assert.IsType<NoteMarkdown.BlockQuoteBlock>(blocks[4]);
        Assert.Equal("TIP", callout.CalloutType);
        Assert.Equal("阅读提示", callout.CalloutTitle);
        Assert.Contains(callout.Children, c => c is NoteMarkdown.BlockQuoteBlock);

        var code = Assert.IsType<NoteMarkdown.CodeBlock>(blocks[5]);
        Assert.Equal("csharp", code.Language);
        Assert.Equal("var x = \"**not bold**\";", code.Code);

        var table = Assert.IsType<NoteMarkdown.TableBlock>(blocks[6]);
        Assert.Equal(new[] { NoteMarkdown.TableAlign.Left, NoteMarkdown.TableAlign.Center, NoteMarkdown.TableAlign.Right }, table.Alignments);
        Assert.Equal(3, table.Headers.Count);
        Assert.Single(table.Rows);
        Assert.Contains(table.Rows[0][1], n => n is NoteMarkdown.StrongInline);

        Assert.IsType<NoteMarkdown.HorizontalRuleBlock>(blocks[7]);

        var refPara = Assert.IsType<NoteMarkdown.ParagraphBlock>(blocks[8]);
        Assert.Contains(refPara.Inlines, n => n is NoteMarkdown.FootnoteRefInline { Label: "1" });
        Assert.Contains(refPara.Inlines, n => n is NoteMarkdown.CodeSpanInline { Code: "code with *stars*" });
        Assert.Contains(refPara.Inlines, n => n is NoteMarkdown.CodeSpanInline { Code: "a `b` c" });

        var fnDef = Assert.IsType<NoteMarkdown.FootnoteDefBlock>(blocks[9]);
        Assert.Equal("1", fnDef.Label);
    }

    [Fact]
    public void ParseInlines_HandlesEscapesSnakeCaseLinksHtmlAndSafety()
    {
        var nodes = NoteMarkdown.ParseInlines(@"保留\*星号\*，snake_case_name 不变，[**链接**](https://example.com)，<u>下划线</u>，==**高亮粗体**==，<br>换行");
        Assert.Contains(nodes, n => n is NoteMarkdown.TextInline t && t.Value.Contains("保留*星号*，snake_case_name 不变"));
        Assert.Contains(nodes, n => n is NoteMarkdown.LinkInline { Url: "https://example.com" } l && l.Label[0] is NoteMarkdown.StrongInline);
        Assert.Contains(nodes, n => n is NoteMarkdown.UnderlineInline);
        Assert.Contains(nodes, n => n is NoteMarkdown.HighlightInline h && h.Children[0] is NoteMarkdown.StrongInline);
        Assert.Contains(nodes, n => n is NoteMarkdown.SoftBreakInline);

        Assert.True(NoteMarkdown.IsSafeLinkUri("https://meta.appinn.net", out _));
        Assert.True(NoteMarkdown.IsSafeLinkUri("mailto:a@b.com", out _));
        Assert.False(NoteMarkdown.IsSafeLinkUri("javascript:alert(1)", out _));
        Assert.False(NoteMarkdown.IsSafeLinkUri("file:///C:/Windows/win.ini", out _));
    }

    [Fact]
    public void EditorHelpers_ContinueListsAutoIncrementNumbersAndIndentWithTab()
    {
        // Ordered list auto-increment with WinUI bare `\r`
        var ol = NoteMarkdown.TryHandleEditorEnter("1. 有序列表", 7, 0, "\r");
        Assert.NotNull(ol);
        Assert.Equal("1. 有序列表\r2. ", ol!.Text);
        Assert.Equal(ol.Text.Length, ol.SelectionStart);

        // Pressing Enter on an empty bullet exits the list
        var exit = NoteMarkdown.TryHandleEditorEnter("- 第一项\r- ", 8, 0, "\r");
        Assert.NotNull(exit);
        Assert.Equal("- 第一项\r", exit!.Text);
        Assert.Equal(6, exit.SelectionStart);

        // Task list continues as unchecked
        var task = NoteMarkdown.TryHandleEditorEnter("- [x] 完成", 8, 0, "\r");
        Assert.NotNull(task);
        Assert.Equal("- [x] 完成\r- [ ] ", task!.Text);

        // Tab indents list line by 2 spaces, Shift+Tab outdents
        var indented = NoteMarkdown.TryHandleEditorTab("- 无序列表\r- ", 9, 0, shift: false);
        Assert.NotNull(indented);
        Assert.Equal("- 无序列表\r  - ", indented!.Text);
        Assert.Equal(11, indented.SelectionStart);

        var outdented = NoteMarkdown.TryHandleEditorTab(indented.Text, indented.SelectionStart, 0, shift: true);
        Assert.NotNull(outdented);
        Assert.Equal("- 无序列表\r- ", outdented!.Text);
        Assert.Equal(9, outdented.SelectionStart);

        // Plain non-list line does not hijack Tab focus navigation
        Assert.Null(NoteMarkdown.TryHandleEditorTab("普通段落", 4, 0, shift: false));
    }

    [Fact]
    public void CompanionClient_ParseRichSegments_HandlesBareCr()
    {
        var segs = CompanionClient.ParseRichSegments("# 标题\r\r- 列表项");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Heading && s.Text == "标题");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Bullet);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Text && s.Text == "列表项");
    }
}
