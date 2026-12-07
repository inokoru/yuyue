using System.Text.Json;
using Xunit;
using Yuyue.Reader;
using Yuyue.UI.Reader;

namespace Yuyue.Tests;

/// <summary>
/// Layer 3: Validates Windows <see cref="ReaderMessage"/> parsing against the canonical
/// <c>fixtures/conformance/reader-messages.json</c> fixtures and generated JSON Schema
/// (<c>reader/schema/bridge-messages.schema.json</c>).
/// </summary>
public sealed class ReaderBridgeContractTests
{
    [Fact]
    public void WindowsReaderMessageParser_AcceptsAllCanonicalBridgeMessagesFromSchema()
    {
        string schemaPath = Path.Combine(TestPaths.RepoRoot, "reader", "schema", "bridge-messages.schema.json");
        string fixturePath = TestPaths.Fixture("conformance", "reader-messages.json");
        Assert.True(File.Exists(schemaPath), $"Missing {schemaPath}");
        Assert.True(File.Exists(fixturePath), $"Missing {fixturePath}");

        using var schemaDoc = JsonDocument.Parse(File.ReadAllText(schemaPath));
        string[] schemaTypes = schemaDoc.RootElement
            .GetProperty("x-message-types")
            .EnumerateArray()
            .Select(e => e.GetString()!)
            .ToArray();
        Assert.True(schemaTypes.Length >= 11);

        using var fixtureDoc = JsonDocument.Parse(File.ReadAllText(fixturePath));
        var seenTypes = new HashSet<string>(StringComparer.Ordinal);

        foreach (var rawMsg in fixtureDoc.RootElement.GetProperty("valid").EnumerateArray())
        {
            string json = rawMsg.GetRawText();
            var parsed = ReaderMessage.Parse(json);
            Assert.NotNull(parsed);
            Assert.False(string.IsNullOrWhiteSpace(parsed!.Type));
            seenTypes.Add(parsed.Type);

            switch (parsed.Type)
            {
                case "ready":
                case "layout":
                    Assert.NotNull(parsed.Section);
                    Assert.True(parsed.PageCount > 0);
                    Assert.NotNull(parsed.SentencePages);
                    Assert.NotNull(parsed.PageFirstSentence);
                    break;
                case "tap":
                    Assert.NotNull(parsed.X);
                    Assert.NotNull(parsed.Y);
                    Assert.NotNull(parsed.Width);
                    Assert.NotNull(parsed.Height);
                    if (parsed.Word is not null)
                    {
                        Assert.False(string.IsNullOrWhiteSpace(parsed.Word.Text));
                        Assert.NotNull(parsed.Word.Rect);
                    }
                    if (parsed.Link?.Note is not null)
                    {
                        Assert.False(string.IsNullOrWhiteSpace(parsed.Link.Note.Label));
                    }
                    break;
                case "doubleTap":
                    Assert.NotNull(parsed.X);
                    Assert.NotNull(parsed.Y);
                    break;
                case "context":
                    Assert.NotNull(parsed.X);
                    Assert.NotNull(parsed.Y);
                    break;
                case "selection":
                    if (parsed.Text is not null)
                    {
                        Assert.NotNull(parsed.Start);
                        Assert.NotNull(parsed.End);
                        Assert.NotNull(parsed.Rect);
                    }
                    break;
                case "activePage":
                    Assert.NotNull(parsed.Sentence);
                    Assert.NotNull(parsed.Page);
                    break;
                case "bubble":
                    Assert.NotNull(parsed.Line);
                    Assert.NotNull(parsed.X);
                    Assert.NotNull(parsed.Y);
                    break;
                case "page":
                    Assert.NotNull(parsed.Page);
                    break;
                case "scroll":
                    Assert.NotNull(parsed.Progress);
                    break;
                case "continuousEdge":
                    Assert.NotNull(parsed.DeltaY);
                    Assert.NotNull(parsed.Offset);
                    break;
                case "log":
                    Assert.False(string.IsNullOrWhiteSpace(parsed.Level));
                    Assert.NotNull(parsed.Message);
                    break;
                case "markDrag":
                    Assert.False(string.IsNullOrWhiteSpace(parsed.Id));
                    Assert.NotNull(parsed.Dragging);
                    break;
                case "markRange":
                    Assert.False(string.IsNullOrWhiteSpace(parsed.Id));
                    Assert.NotNull(parsed.Start);
                    Assert.NotNull(parsed.End);
                    Assert.False(string.IsNullOrWhiteSpace(parsed.Text));
                    break;
                case "visibleTextRanges":
                    Assert.NotNull(parsed.Section);
                    Assert.NotNull(parsed.LayoutGeneration);
                    Assert.NotNull(parsed.Spans);
                    break;
                case "chapterSummary":
                    Assert.NotNull(parsed.Section);
                    Assert.False(string.IsNullOrWhiteSpace(parsed.Action));
                    break;
                default:
                    Assert.Fail($"Unexpected reader bridge message type '{parsed.Type}'");
                    break;
            }
        }

        foreach (string expectedType in schemaTypes)
        {
            Assert.Contains(expectedType, seenTypes);
        }
    }

    [Fact]
    public void ColorRulesDialog_ParsesMultiKeywordTermsAndInsertsRegexSymbolsAtCaret()
    {
        var parsed = ColorRulesDialog.ParseKeywordTerms(" 林黛玉 \n\n贾宝玉\n林黛玉\nMr. Darcy\n");
        Assert.Equal(new[] { "林黛玉", "贾宝玉", "Mr. Darcy" }, parsed);

        var split = ColorRulesDialog.SplitPastedKeywordTerms("林黛玉|黛玉、宝玉，贾宝玉\n宝玉");
        Assert.Equal(new[] { "林黛玉", "黛玉", "宝玉", "贾宝玉" }, split);

        var (withGroup, groupCaret) = ColorRulesDialog.ApplyRegexSymbol("第回", 1, 0, "()", -1);
        Assert.Equal("第()回", withGroup);
        Assert.Equal(2, groupCaret);

        var (withPipe, pipeCaret) = ColorRulesDialog.ApplyRegexSymbol(withGroup, groupCaret, 0, "|", 0);
        Assert.Equal("第(|)回", withPipe);
        Assert.Equal(3, pipeCaret);

        Assert.Equal(": ActionGenera…", ColorRulesDialog.FormatQuickColorDisplayWord(": ActionGenerator<ActionTemplate>"));
        Assert.Equal("waitOnce const", ColorRulesDialog.FormatQuickColorDisplayWord("waitOnce\r\n  const "));
        Assert.Equal("第一段 第二段", ColorRulesDialog.FormatQuickColorDisplayWord("第一段\n\n第二段"));
        Assert.Equal("a123456789012…", ColorRulesDialog.FormatQuickColorDisplayWord("a123456789012😀tail"));
    }

    [Fact]
    public void SelectionCardExpand_KeepsPositionAnchoredInPlaceAndOnlyClampsViewportOverflow()
    {
        // Normal selection in mid-page: card starts above the selection.
        var initial = ReaderPaneView.ComputeOverlayCardPosition(
            rectX: 240, rectY: 300, rectWidth: 500, rectHeight: 120,
            cardWidth: 336, cardHeight: 96, stageWidth: 1000, stageHeight: 700);
        Assert.Equal((322.0, 194.0), initial);

        // Expanding (+42px downward) keeps exact top-left (X, Y) unchanged when it fits in viewport.
        var expanded = ReaderPaneView.ClampOverlayCardPosition(
            initial.X, initial.Y, cardWidth: 336, cardHeight: 138, stageWidth: 1000, stageHeight: 700);
        Assert.Equal(initial, expanded);

        // Near-top selection: collapsed card fits above (y = 24), expanding does not flip below selection.
        var nearTop = ReaderPaneView.ComputeOverlayCardPosition(
            rectX: 240, rectY: 130, rectWidth: 500, rectHeight: 180,
            cardWidth: 336, cardHeight: 96, stageWidth: 1000, stageHeight: 700);
        Assert.Equal((322.0, 24.0), nearTop);

        var nearTopExpanded = ReaderPaneView.ClampOverlayCardPosition(
            nearTop.X, nearTop.Y, cardWidth: 336, cardHeight: 138, stageWidth: 1000, stageHeight: 700);
        Assert.Equal(nearTop, nearTopExpanded);

        // Bottom-edge card: expanding downward would clip past bottom edge, so only nudge minimally upward.
        var bottomEdgeExpanded = ReaderPaneView.ClampOverlayCardPosition(
            currentX: 322, currentY: 592, cardWidth: 336, cardHeight: 138, stageWidth: 1000, stageHeight: 700);
        Assert.Equal((322.0, 550.0), bottomEdgeExpanded);

        // Selection past viewport bottom still clamps inside stage bounds.
        var pastBottom = ReaderPaneView.ComputeOverlayCardPosition(
            rectX: 240, rectY: 760, rectWidth: 500, rectHeight: 30,
            cardWidth: 336, cardHeight: 96, stageWidth: 1000, stageHeight: 700);
        Assert.Equal((322.0, 592.0), pastBottom);
    }

    [Fact]
    public void WordLookupTap_TransitionsDirectlyToNextWordAndTogglesSameWord()
    {
        var current = new ReaderWord
        {
            Text = "your",
            Start = new ReaderPoint { S = 2, O = 10 },
            End = new ReaderPoint { S = 2, O = 14 },
        };
        var next = new ReaderWord
        {
            Text = "fixed",
            Start = new ReaderPoint { S = 1, O = 30 },
            End = new ReaderPoint { S = 1, O = 35 },
        };
        var anotherSameSpelling = new ReaderWord
        {
            Text = "your",
            Start = new ReaderPoint { S = 4, O = 2 },
            End = new ReaderPoint { S = 4, O = 6 },
        };
        var sameOccurrence = new ReaderWord
        {
            Text = "your",
            Start = new ReaderPoint { S = 2, O = 10 },
            End = new ReaderPoint { S = 2, O = 14 },
        };

        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, next, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, anotherSameSpelling, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, sameOccurrence, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, null, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, next, 1, hasLink: true, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, next, 1, hasLink: false, hasMark: true));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(false, null, null, next, 1, hasLink: false, hasMark: false));
    }
}
