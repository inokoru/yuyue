using System.Text.Json.Nodes;
using Xunit;
using Yuyue.Core;
using Yuyue.UI.Shell;

namespace Yuyue.Tests;

public sealed class DesktopCaptionTests
{
    [Fact]
    public void All17CaptionStylesHaveUniqueJsKeys()
    {
        Assert.Equal(17, DesktopCaptionService.AllStyles.Count);
        Assert.Equal(17, DesktopCaptionService.AllStyles.Select(s => s.JsKey).Distinct().Count());
        Assert.True(DesktopCaptionService.GetStyleMeta(CaptionStyleId.Margin).IsVertical);
        Assert.False(DesktopCaptionService.GetStyleMeta(CaptionStyleId.Classic).IsVertical);
    }

    [Fact]
    public void CoreCaptionSettingsTokensClampAndSpeakerColorRoundTrip()
    {
        string dir = Path.Combine(Path.GetTempPath(), $"yuyue-caption-win-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            using var core = YuyueCore.Open(dir, "WinTest", "windows");
            var def = YuyueCoreMethods.CaptionDefaultSettings();
            Assert.Equal(def, core.CaptionSettings());

            var updated = def with
            {
                Enabled = true,
                Style = CaptionStyleId.Prism,
                FontId = "serif",
                FontSize = 34,
            };
            core.SetCaptionSettings(updated);
            var loaded = core.CaptionSettings();
            Assert.True(loaded.Enabled);
            Assert.Equal(CaptionStyleId.Prism, loaded.Style);
            Assert.Equal("serif", loaded.FontId);
            Assert.Equal((ushort)34, loaded.FontSize);

            const string sentence = "天下真有这样标致的人物，我今儿才算见了！";
            var spans = YuyueCoreMethods.CaptionTokenTimings(sentence);
            Assert.Equal(sentence, string.Concat(spans.Select(s => s.Text)));
            Assert.Equal(0.0, spans[0].StartRatio, 6);
            Assert.Equal(1.0, spans[^1].EndRatio, 6);

            var frame = YuyueCoreMethods.CaptionClampFrame(0.502, 0.782, 640, 140, 1920, 1080, 0, 48, true);
            Assert.True(frame.SnappedX);
            Assert.True(frame.SnappedY);

            string c1 = YuyueCoreMethods.CaptionSpeakerColorHex("王熙凤");
            string c2 = YuyueCoreMethods.CaptionSpeakerColorHex("王熙凤");
            Assert.Equal(c1, c2);
            Assert.StartsWith("#", c1);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void CaptionSettingsWidthFontSizeAndOpacityClampToBounds()
    {
        string dir = Path.Combine(Path.GetTempPath(), $"yuyue-caption-bounds-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            using var core = YuyueCore.Open(dir, "WinBoundsTest", "windows");
            var def = YuyueCoreMethods.CaptionDefaultSettings();

            core.SetCaptionSettings(def with
            {
                WidthPx = 200,
                FontSize = 6,
                UnreadOpacity = 3,
                StyleParamsJson = """{"outline":true,"cloud":1,"eyebrow":true}""",
            });
            var low = core.CaptionSettings();
            Assert.Equal((ushort)556, low.WidthPx);
            Assert.Equal((ushort)14, low.FontSize);
            Assert.Equal((byte)15, low.UnreadOpacity);
            Assert.DoesNotContain("outline", low.StyleParamsJson);
            Assert.DoesNotContain("cloud", low.StyleParamsJson);
            Assert.Contains("eyebrow", low.StyleParamsJson);

            core.SetCaptionSettings(def with
            {
                WidthPx = 1280,
                FontSize = 99,
                UnreadOpacity = 99,
            });
            var high = core.CaptionSettings();
            Assert.Equal((ushort)860, high.WidthPx);
            Assert.Equal((ushort)56, high.FontSize);
            Assert.Equal((byte)88, high.UnreadOpacity);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void SafeFirstTextElementHandlesEmojiAndSurrogatePairs()
    {
        Assert.Equal("🦊", DesktopCaptionService.SafeFirstTextElement("🦊狐狸"));
        Assert.Equal("王", DesktopCaptionService.SafeFirstTextElement("王熙凤"));
        Assert.Equal("", DesktopCaptionService.SafeFirstTextElement("   "));
        Assert.Equal("📚红", DesktopCaptionService.SafeFirstTextElements("📚红楼梦", 2));
    }

    [Fact]
    public void BridgeJsonOmitsRetiredV1KeysAndIncludesLocalizedLabels()
    {
        var svc = DesktopCaptionService.Shared;
        var emojiLine = new CaptionLiveLine(
            Source: CaptionSourceKind.Book,
            BookId: "b1",
            BookTitle: "The Little Prince",
            ChapterTitle: "Ch. XXI",
            Text: "It is only with the heart that one can see rightly.",
            Translation: "只有用心才能看得清。",
            Speaker: "🦊Fox");

        string json = svc.BuildBridgeJson(
            lightBg: true,
            lit: false,
            previewMode: true,
            overrideLine: emojiLine);

        var root = JsonNode.Parse(json) as JsonObject;
        Assert.NotNull(root);
        Assert.Null(root!["cardHosted"]);

        var cfg = root["config"] as JsonObject;
        Assert.NotNull(cfg);
        Assert.Null(cfg!["autoContrast"]);
        Assert.Null(cfg["widthPx"]);

        var labels = root["labels"] as JsonObject;
        Assert.NotNull(labels);
        Assert.False(string.IsNullOrEmpty(labels!["prismPeek"]?.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(labels["prismBilingual"]?.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(labels["nextLine"]?.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(labels["reading"]?.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(labels["prevLine"]?.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(labels["brand"]?.GetValue<string>()));

        var line = root["line"] as JsonObject;
        Assert.NotNull(line);
        Assert.Equal("🦊", line!["speakerAvatar"]?.GetValue<string>());
    }

    [Fact]
    public void IdleOverlayNeverForcesArbitraryBookAndCatalogFiltersWork()
    {
        var svc = DesktopCaptionService.Shared;
        svc.EndPlayback();
        Assert.False(svc.EffectiveShowCover);
        Assert.False(svc.CanMarkHeard);
        Assert.False(svc.TriggerMarkHeard());
        Assert.Null(svc.DisplayLine.BookId);
        Assert.DoesNotContain("红楼梦", svc.DisplayLine.BookTitle);
        Assert.DoesNotContain("红楼梦", DesktopCaptionService.SampleLine(CaptionStyleId.Classic).BookTitle);
        Assert.False(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Paper, systemDark: true));
        Assert.True(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Pine, systemDark: false));

        // Catalog filtering (all / reading / audiobook / collection + search)
        CaptionBookItem[] items =
        [
            new("b1", "呐喊", "鲁迅", null, BookFormat.Epub, ReadingStatus.Reading, 0.35, 0, 300, 100, ["c1"]),
            new("b2", "三体", "刘慈欣", null, BookFormat.Audio, ReadingStatus.Want, 0.0, 0, null, 200, ["c2"]),
            new("b3", "朝花夕拾", "鲁迅", null, BookFormat.Txt, ReadingStatus.Finished, 1.0, 0, 150, 50, ["c1"]),
        ];
        Assert.Equal(["b1", "b2", "b3"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.All, "").Select(x => x.Id));
        Assert.Equal(["b1"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.Reading, "").Select(x => x.Id));
        Assert.Equal(["b2"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.Audiobook, "").Select(x => x.Id));
        Assert.Equal(["b1", "b3"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.ForCollection("c1"), "").Select(x => x.Id));
        Assert.Equal(["b1", "b3"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.All, "鲁迅").Select(x => x.Id));
        Assert.Equal(["b2"], DesktopCaptionService.FilterCatalog(items, CaptionBookFilter.All, "三体").Select(x => x.Id));

        var prevPlayBook = svc.OnPlayBook;
        (string Id, bool Ensure)? switched = null;
        try
        {
            svc.OnPlayBook = (id, ensure) =>
            {
                switched = (id, ensure);
                return true;
            };
            // Idle Play must NEVER arbitrarily start a random book
            svc.TriggerTogglePlayPause();
            Assert.Null(switched);

            // Explicit selection via Book Picker starts headless playback
            Assert.True(svc.SwitchToBook("b1"));
            Assert.Equal(("b1", true), switched);

            // Ending an older book must NOT clobber a newly switched book
            svc.UpdatePlayback(
                new CaptionLiveLine(CaptionSourceKind.Book, "b1", "呐喊", "", "第一句。"),
                durationMs: 2000,
                elapsedMs: 0,
                playing: true,
                rate: 1.0);
            svc.EndPlayback(CaptionSourceKind.Book, bookId: "old-book");
            Assert.True(svc.IsSessionActive);
            Assert.Equal("b1", svc.ActiveBookId);
            svc.EndPlayback(CaptionSourceKind.Book, bookId: "b1");
            Assert.False(svc.IsSessionActive);
        }
        finally
        {
            svc.OnPlayBook = prevPlayBook;
        }
    }

    [Fact]
    public void CustomBackdropColorImageAndTextPolarityWork()
    {
        Assert.Equal(CaptionBackdropPreset.Custom, DesktopCaptionService.ParseBackdrop("custom"));
        Assert.Equal("custom", DesktopCaptionService.BackdropKey(CaptionBackdropPreset.Custom));
        Assert.True(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Custom, systemDark: false, customHex: "#181B24"));
        Assert.False(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Custom, systemDark: true, customHex: "#F6EFE2"));
        Assert.True(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Paper, systemDark: false, textTheme: "light"));
        Assert.False(DesktopCaptionService.IsBackdropDark(CaptionBackdropPreset.Obsidian, systemDark: true, textTheme: "dark"));
    }

    [Fact]
    public void IslandPresentationSettingsAndSpeedHelpersPreserveAcrossPresets()
    {
        var svc = DesktopCaptionService.Shared;
        var prevParams = svc.Settings.StyleParamsJson;
        var prevRate = svc.PlaybackRate;
        var prevSeek = svc.OnSeekLine;
        try
        {
            svc.SetPresentationMode(CaptionPresentationMode.Island);
            svc.SetIslandShape(CaptionIslandShape.Floating);
            svc.SetIslandCompact(CaptionIslandCompactMode.Minimal);
            svc.SetIslandHoverExpand(false);
            svc.SetIslandMaxDodge(false);
            Assert.Equal(CaptionPresentationMode.Island, svc.PresentationMode);
            Assert.Equal(CaptionIslandShape.Floating, svc.IslandShape);
            Assert.Equal(CaptionIslandCompactMode.Minimal, svc.IslandCompact);
            Assert.False(svc.IslandHoverExpand);
            Assert.False(svc.IslandMaxDodge);

            svc.ResetCurrentStyleDefaults();
            Assert.Equal(CaptionPresentationMode.Island, svc.PresentationMode);
            Assert.Equal(CaptionIslandShape.Floating, svc.IslandShape);
            Assert.Equal(CaptionIslandCompactMode.Minimal, svc.IslandCompact);

            svc.ApplyPresetPreservingShell(DesktopCaptionService.Presets[0]);
            Assert.Equal(CaptionPresentationMode.Island, svc.PresentationMode);
            Assert.Equal(CaptionIslandCompactMode.Minimal, svc.IslandCompact);

            svc.SetRate(1.0);
            svc.StepRate(1);
            Assert.True(DesktopCaptionService.RateMatches(svc.PlaybackRate, 1.2));
            svc.StepRate(-1);
            Assert.True(DesktopCaptionService.RateMatches(svc.PlaybackRate, 1.0));
            svc.NudgeRate(0.1);
            Assert.Equal(1.1, svc.PlaybackRate, 2);
            svc.SetRate(3.0);
            svc.CycleRate();
            Assert.True(DesktopCaptionService.RateMatches(svc.PlaybackRate, 0.8));

            int? sought = null;
            svc.OnSeekLine = idx => sought = idx;
            svc.UpdatePlayback(
                new CaptionLiveLine(CaptionSourceKind.Book, "b-island", "呐喊", "第一章", "第一句。", LineIndex: 1, TotalLines: 10, RemainingSeconds: 180),
                durationMs: 2000,
                elapsedMs: 0,
                playing: true,
                rate: 1.2);
            svc.SeekLine(6);
            Assert.Equal(6, sought);
        }
        finally
        {
            svc.EndPlayback();
            svc.OnSeekLine = prevSeek;
            svc.SetRate(prevRate);
            svc.UpdateSettings(s => s with { StyleParamsJson = prevParams });
        }
    }
}
