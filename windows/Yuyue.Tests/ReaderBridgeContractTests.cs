using System.Text.Json;
using Xunit;
using Yuyue.Core;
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
                    if (parsed.Image is not null)
                    {
                        Assert.False(string.IsNullOrWhiteSpace(parsed.Image.Src));
                        Assert.True(parsed.Image.NaturalWidth > 0 && parsed.Image.NaturalHeight > 0);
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
        // Highlighted foreign words still transition directly while sequential word lookup is active.
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, next, 1, hasLink: false, hasMark: true));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, current, 1, null, 1, hasLink: false, hasMark: true));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(false, null, null, next, 1, hasLink: false, hasMark: false));
    }

    [Fact]
    public void NormalizeLookupQuery_CleansWordsAndRejectsLongSentences()
    {
        Assert.Equal("silhouette", ReaderPaneView.NormalizeLookupQuery("silhouette"));
        Assert.Equal("wavered", ReaderPaneView.NormalizeLookupQuery("  “wavered,” "));
        Assert.Equal("don't", ReaderPaneView.NormalizeLookupQuery("don’t"));
        Assert.Equal("on the other hand", ReaderPaneView.NormalizeLookupQuery("on the other hand"));
        Assert.Null(ReaderPaneView.NormalizeLookupQuery("The silhouette of a moving cat wavered across the moonlight."));
        Assert.Null(ReaderPaneView.NormalizeLookupQuery("first line\nsecond line"));
        Assert.Null(ReaderPaneView.NormalizeLookupQuery("..."));
        Assert.Equal("一举两得", ReaderPaneView.NormalizeLookupQuery("一举两得"));
        Assert.Null(ReaderPaneView.NormalizeLookupQuery("这是一整句很长很长的中文句子不应该被当成词典词条来查"));

        const string ctxJson = """
        {
          "type": "context",
          "sentence": 3,
          "offset": 12,
          "x": 120,
          "y": 240,
          "mark": "mk-1",
          "word": {
            "text": "wavered",
            "start": { "s": 3, "o": 10 },
            "end": { "s": 3, "o": 17 },
            "sentence": "A shadow wavered across the wall.",
            "rect": { "x": 100, "y": 230, "width": 52, "height": 18 }
          }
        }
        """;
        var ctx = ReaderMessage.Parse(ctxJson);
        Assert.NotNull(ctx);
        Assert.Equal("context", ctx!.Type);
        Assert.Equal("mk-1", ctx.Mark);
        Assert.Equal("wavered", ctx.Word?.Text);
    }

    [Fact]
    public void TranslationWordTap_DeserializesTrAndLangAndDistinguishesSameSpanFromOriginalText()
    {
        const string json = """
        {
          "type": "tap",
          "x": 148,
          "y": 296,
          "width": 393,
          "height": 852,
          "sentence": null,
          "link": null,
          "mark": null,
          "word": {
            "text": "cultivator",
            "start": { "s": 0, "o": 29, "tr": 2 },
            "end": { "s": 0, "o": 39, "tr": 2 },
            "sentence": "The young cultivator gazed across the misty valley!",
            "rect": { "x": 118, "y": 286, "width": 64, "height": 18 },
            "lang": "en"
          }
        }
        """;

        var msg = JsonSerializer.Deserialize<ReaderMessage>(json, ReaderMessage.JsonOptions);
        Assert.NotNull(msg);
        Assert.NotNull(msg!.Word);
        Assert.True(msg.Word!.IsTranslation);
        Assert.Equal(2, msg.Word.Start.Tr);
        Assert.Equal(2, msg.Word.End.Tr);
        Assert.Equal("en", msg.Word.Lang);

        var sameOffsetInOriginal = new ReaderWord
        {
            Text = "cultivator",
            Start = new ReaderPoint { S = 0, O = 29 },
            End = new ReaderPoint { S = 0, O = 39 },
        };
        var nextTrWord = new ReaderWord
        {
            Text = "valley",
            Start = new ReaderPoint { S = 0, O = 56, Tr = 2 },
            End = new ReaderPoint { S = 0, O = 62, Tr = 2 },
            Lang = "en",
        };
        var sameTrWord = new ReaderWord
        {
            Text = "cultivator",
            Start = new ReaderPoint { S = 0, O = 29, Tr = 2 },
            End = new ReaderPoint { S = 0, O = 39, Tr = 2 },
            Lang = "en",
        };

        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(true, msg.Word, 1, sameOffsetInOriginal, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.LookUp,
            ReaderPaneView.ResolveWordLookupTap(true, msg.Word, 1, nextTrWord, 1, hasLink: false, hasMark: false));
        Assert.Equal(
            ReaderPaneView.WordLookupTapAction.Dismiss,
            ReaderPaneView.ResolveWordLookupTap(true, msg.Word, 1, sameTrWord, 1, hasLink: false, hasMark: false));
    }

    [Fact]
    public void SpaceKeyAction_SupportsShiftSpacePageUpAndPreservesSmartListenBehavior()
    {
        // Quiet reading with default "smart" mode: Space pages down, Shift+Space pages up.
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.NextPage,
            ReaderPaneView.ResolveSpaceKeyAction(shift: false, readerSpaceAction: "smart", ttsSessionActive: false, audioPlaying: false));
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.PrevPage,
            ReaderPaneView.ResolveSpaceKeyAction(shift: true, readerSpaceAction: "smart", ttsSessionActive: false, audioPlaying: false));

        // Active TTS session / playback: bare Space toggles playback, Shift+Space still pages up.
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.ToggleListen,
            ReaderPaneView.ResolveSpaceKeyAction(shift: false, readerSpaceAction: "smart", ttsSessionActive: true, audioPlaying: false));
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.ToggleListen,
            ReaderPaneView.ResolveSpaceKeyAction(shift: false, readerSpaceAction: "smart", ttsSessionActive: false, audioPlaying: true));
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.PrevPage,
            ReaderPaneView.ResolveSpaceKeyAction(shift: true, readerSpaceAction: "smart", ttsSessionActive: true, audioPlaying: true));

        // Explicit "listen" mode: bare Space always toggles read-aloud, Shift+Space still pages up.
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.ToggleListen,
            ReaderPaneView.ResolveSpaceKeyAction(shift: false, readerSpaceAction: "listen", ttsSessionActive: false, audioPlaying: false));
        Assert.Equal(
            ReaderPaneView.ReaderSpaceKeyAction.PrevPage,
            ReaderPaneView.ResolveSpaceKeyAction(shift: true, readerSpaceAction: "listen", ttsSessionActive: false, audioPlaying: false));
    }

    [Fact]
    public void TurnPageResult_AndLiveBridgeMessages_ParseCleanly()
    {
        var paginated = TurnPageResult.Parse("""{"moved":true,"page":23,"progress":null,"seq":7}""");
        Assert.True(paginated.Moved);
        Assert.Equal(23, paginated.Page);
        Assert.Null(paginated.ScrollProgress);
        Assert.Equal(7, paginated.Seq);

        var scrolled = TurnPageResult.Parse("""{"moved":true,"page":4,"progress":0.425,"seq":8}""");
        Assert.True(scrolled.Moved);
        Assert.Equal(4, scrolled.Page);
        Assert.Equal(0.425, scrolled.ScrollProgress);
        Assert.Equal(8, scrolled.Seq);

        Assert.False(TurnPageResult.Parse("""{"moved":false}""").Moved);
        Assert.False(TurnPageResult.Parse("null").Moved);
        Assert.False(TurnPageResult.Parse("not-json").Moved);

        var winPage = ReaderMessage.Parse("""{"type":"winPage","page":15,"seq":9}""");
        Assert.NotNull(winPage);
        Assert.Equal("winPage", winPage!.Type);
        Assert.Equal(15, winPage.Page);
        Assert.Equal(9, winPage.Seq);

        var winScroll = ReaderMessage.Parse("""{"type":"winScroll","progress":0.612,"seq":10}""");
        Assert.NotNull(winScroll);
        Assert.Equal("winScroll", winScroll!.Type);
        Assert.Equal(0.612, winScroll.Progress);
        Assert.Equal(10, winScroll.Seq);
    }

    [Fact]
    public void LivePageTracker_UpdatesImmediatelyWithoutStaleFlickerOrDoubleSideEffects()
    {
        var tracker = new ReaderLivePageTracker();

        // Single programmatic turn 22 -> 23 applies side effects immediately; settled page 23 must not double-tick.
        Assert.True(tracker.RecordProgrammaticTurn(targetPage: 23, seq: 1, appliedTurnSideEffects: true));
        Assert.Equal(23, tracker.PendingTargetPage);

        var settledMatch = tracker.EvaluateSettledPage(23);
        Assert.Equal(SettledPageAction.Accept, settledMatch.Action);
        Assert.False(settledMatch.ShouldApplyTurnSideEffects);
        Assert.Null(tracker.PendingTargetPage);

        // Rapid multi-page burst 23 -> 24 -> 25: stale winPage/page for 24 must be dropped, final 25 accepted.
        Assert.True(tracker.RecordProgrammaticTurn(targetPage: 24, seq: 2, appliedTurnSideEffects: true));
        Assert.True(tracker.RecordProgrammaticTurn(targetPage: 25, seq: 3, appliedTurnSideEffects: true));
        Assert.False(tracker.RecordProgrammaticTurn(targetPage: 24, seq: 2, appliedTurnSideEffects: true)); // out-of-order rejected
        Assert.False(tracker.ShouldAcceptLivePage(page: 24, seq: 2)); // stale live page rejected
        Assert.True(tracker.ShouldAcceptLivePage(page: 25, seq: 3));

        var staleSettled = tracker.EvaluateSettledPage(24);
        Assert.Equal(SettledPageAction.VerifyWithWebView, staleSettled.Action);
        Assert.False(tracker.ConfirmVerifiedSettledPage(settledPage: 24, webViewCurrentPage: 25)); // WebView is at 25 -> drop
        Assert.Equal(25, tracker.PendingTargetPage);

        var finalSettled = tracker.EvaluateSettledPage(25);
        Assert.Equal(SettledPageAction.Accept, finalSettled.Action);
        Assert.False(finalSettled.ShouldApplyTurnSideEffects);

        // Manual touchpad swipe after settle (seq unchanged at 3): live winPage updates immediately and settle ticks once.
        Assert.True(tracker.ShouldAcceptLivePage(page: 26, seq: 3));
        var manualSettled = tracker.EvaluateSettledPage(26);
        Assert.Equal(SettledPageAction.Accept, manualSettled.Action);
        Assert.True(manualSettled.ShouldApplyTurnSideEffects);

        // Genuine manual override while a programmatic target was never settled (e.g., forward then back to postedPage):
        Assert.True(tracker.RecordProgrammaticTurn(targetPage: 22, seq: 4, appliedTurnSideEffects: true));
        var manualOverride = tracker.EvaluateSettledPage(20);
        Assert.Equal(SettledPageAction.VerifyWithWebView, manualOverride.Action);
        Assert.True(tracker.ConfirmVerifiedSettledPage(settledPage: 20, webViewCurrentPage: 20));
        Assert.Null(tracker.PendingTargetPage);
    }

    [Fact]
    public void WindowsReader_SupportsVerticalWritingSettingsAndRtlPaging()
    {
        string schemaPath = Path.Combine(TestPaths.RepoRoot, "reader", "schema", "bridge-messages.schema.json");
        string bridgePath = Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue", "UI", "Reader", "ReaderPaneView.Bridge.cs");
        string overlayPath = Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue", "UI", "Reader", "PageTurnOverlay.cs");

        string schema = File.ReadAllText(schemaPath);
        string bridge = File.ReadAllText(bridgePath);
        string overlay = File.ReadAllText(overlayPath);

        Assert.Contains("\"writing\"", schema, StringComparison.Ordinal);
        Assert.Contains("WritingDirection.Vertical", bridge, StringComparison.Ordinal);
        Assert.Contains("writing = IsVertical ? \"vertical\" : null", bridge, StringComparison.Ordinal);
        Assert.Contains("rtl: IsVertical", bridge, StringComparison.Ordinal);
        Assert.Contains("bool rtl = false", overlay, StringComparison.Ordinal);
    }

    [Fact]
    public void SetColorLayersSerialization_UsesReaderContractPropertyNames()
    {
        Assert.Equal("[]", ReaderWebViewHost.SerializeColorLayersJson(null));

        var layers = new[]
        {
            new SectionColorLayer(
                RuleId: "rule-amber",
                LightColor: "#B8600E",
                DarkColor: "#F0B65E",
                LightBg: "rgba(184,96,14,0.22)",
                DarkBg: "rgba(240,182,94,0.30)",
                Style: ColorRuleStyle.Tint,
                Priority: 40,
                Spans: [new ColorSpan(0u, 3u, 1u, 12u)]),
        };

        using var doc = JsonDocument.Parse(ReaderWebViewHost.SerializeColorLayersJson(layers));
        var root = doc.RootElement;
        Assert.Equal(JsonValueKind.Array, root.ValueKind);
        Assert.Equal(1, root.GetArrayLength());

        var item = root[0];
        Assert.Equal("rule-amber", item.GetProperty("id").GetString());
        Assert.Equal("#B8600E", item.GetProperty("lightColor").GetString());
        Assert.Equal("#F0B65E", item.GetProperty("darkColor").GetString());
        Assert.Equal("rgba(184,96,14,0.22)", item.GetProperty("lightBg").GetString());
        Assert.Equal("rgba(240,182,94,0.30)", item.GetProperty("darkBg").GetString());
        Assert.Equal("tint", item.GetProperty("style").GetString());
        Assert.Equal(40, item.GetProperty("priority").GetInt32());

        // Guard against the legacy mismatched keys that made reader/src/colors.ts fall back to default blue.
        Assert.False(item.TryGetProperty("light", out _));
        Assert.False(item.TryGetProperty("dark", out _));
        Assert.False(item.TryGetProperty("bgLight", out _));
        Assert.False(item.TryGetProperty("bgDark", out _));

        var spans = item.GetProperty("spans");
        Assert.Equal(1, spans.GetArrayLength());
        Assert.Equal(0u, spans[0].GetProperty("start").GetProperty("s").GetUInt32());
        Assert.Equal(3u, spans[0].GetProperty("start").GetProperty("o").GetUInt32());
        Assert.Equal(1u, spans[0].GetProperty("end").GetProperty("s").GetUInt32());
        Assert.Equal(12u, spans[0].GetProperty("end").GetProperty("o").GetUInt32());
    }

    [Fact]
    public void SideMarginBalancesSingleAndDualColumnDesktopMargins()
    {
        // Compact single column (400 px, 18 px font): 窄 = 12, 适中 = 23, 宽 = 34
        Assert.Equal(12.0, ReaderPaneView.SideMargin(400, 18, 1, 1.0));
        Assert.Equal(23.0, ReaderPaneView.SideMargin(400, 18, 1, 0.5));
        Assert.Equal(34.0, ReaderPaneView.SideMargin(400, 18, 1, 0.0));

        // Wide single column (1024 px, 18 px font): 窄 < 适中 < 宽
        double narrow1 = ReaderPaneView.SideMargin(1024, 18, 1, 1.0);
        double medium1 = ReaderPaneView.SideMargin(1024, 18, 1, 0.5);
        double wide1 = ReaderPaneView.SideMargin(1024, 18, 1, 0.0);
        Assert.Equal(22.0, narrow1);
        Assert.Equal(98.0, medium1);
        Assert.Equal(206.0, wide1);
        Assert.True(narrow1 < medium1 && medium1 < wide1);

        // Full desktop single column (1646 px, 19 px font): ~46 em text (874 px), balanced margins
        Assert.Equal(386.0, ReaderPaneView.SideMargin(1646, 19, 1, 0.5));

        // Dual column spread (1280 px, 18 px font): keeps 31 em per column
        double narrow2 = ReaderPaneView.SideMargin(1280, 18, 2, 1.0);
        double medium2 = ReaderPaneView.SideMargin(1280, 18, 2, 0.5);
        double wide2 = ReaderPaneView.SideMargin(1280, 18, 2, 0.0);
        Assert.Equal(26.0, narrow2);
        Assert.Equal(41.0, medium2);
        Assert.Equal(104.0, wide2);
        Assert.True(narrow2 < medium2 && medium2 < wide2);
    }

    [Fact]
    public void ReaderImageLightbox_ParsesResourcePathsDataUrisAndZoomSteps()
    {
        Assert.Equal(
            "/book/demo/r/OEBPS/Images/_*%3Alogo.png",
            ReaderImageLightbox.ExtractResourcePath("https://yuyue.test/book/demo/r/OEBPS/Images/_*%3Alogo.png?v=1"));
        Assert.Equal(
            "/book/demo/r/cover.jpg",
            ReaderImageLightbox.ExtractResourcePath("/book/demo/r/cover.jpg"));
        Assert.Null(ReaderImageLightbox.ExtractResourcePath("data:image/png;base64,AAAA"));
        Assert.Null(ReaderImageLightbox.ExtractResourcePath("https://example.com/pic.png"));

        byte[]? decodedBase64 = ReaderImageLightbox.DecodeDataUri("data:image/png;base64,AQID");
        Assert.NotNull(decodedBase64);
        Assert.Equal(new byte[] { 1, 2, 3 }, decodedBase64);

        byte[]? decodedText = ReaderImageLightbox.DecodeDataUri("data:image/svg+xml;charset=utf-8,%3Csvg%3E%3C%2Fsvg%3E");
        Assert.NotNull(decodedText);
        Assert.Equal("<svg></svg>", System.Text.Encoding.UTF8.GetString(decodedText!));

        Assert.Equal(1.5f, ReaderImageLightbox.StepZoom(1.0f, zoomIn: true));
        Assert.Equal(2.0f, ReaderImageLightbox.StepZoom(1.5f, zoomIn: true));
        Assert.Equal(5.0f, ReaderImageLightbox.StepZoom(5.0f, zoomIn: true));
        Assert.Equal(2.0f, ReaderImageLightbox.StepZoom(2.5f, zoomIn: false));
        Assert.Equal(1.0f, ReaderImageLightbox.StepZoom(1.0f, zoomIn: false));
    }

    [Fact]
    public void ChapterSummaryFormatStripsPrefixesAndExtractsLeadPreview()
    {
        const string raw = "```markdown\n一句话总结：鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。\n```";
        Assert.Equal(
            "鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。",
            ChapterSummaryFormat.CleanOutput(raw));
        Assert.Equal(
            "Lin Zhou receives the key.",
            ChapterSummaryFormat.CleanOutput("Chapter Summary: Lin Zhou receives the key."));
        Assert.Equal(
            "鲁迅回溯弃医从文与成书缘由。",
            ChapterSummaryFormat.PreviewLine("摘要：**鲁迅**回溯弃医从文与成书缘由。\n\n要点：\n1. 家道中落：奔走质铺与药店。"));
    }
}
