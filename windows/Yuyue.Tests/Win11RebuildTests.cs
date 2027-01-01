using Xunit;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Settings;

namespace Yuyue.Tests;

[Collection("L10n")]
public sealed class Win11RebuildTests : IDisposable
{
    private readonly string _tempDir;

    public Win11RebuildTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-win11-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void Win11DevicePrefs_DefaultsAndPersistence_WorkCleanly()
    {
        using (var lib = new LibraryService(_tempDir))
        {
            // Locked Windows 11 native defaults
            Assert.True(lib.Prefs.OpenBookInTab);
            Assert.True(lib.Prefs.RestoreLastTabs);
            Assert.Equal("tray_when_playing", lib.Prefs.CloseWindowBehavior);
            Assert.False(lib.Prefs.ShelfSingleClickOpen); // default: single-click select + double-click open
            Assert.Equal("grid", lib.Prefs.ShelfViewMode);
            Assert.Equal("all", lib.Prefs.LastShelfSection);
            Assert.Equal("smart", lib.Prefs.ReaderSpaceAction); // default: smart space
            Assert.Equal("floating", lib.Prefs.ReaderBottomBarMode); // default: Win11 floating capsule
            Assert.False(lib.Prefs.ReaderFloatingBarPinned);
            Assert.True(lib.Prefs.UseWarmMica);

            // Mutate & persist including SavedTabEntry with SplitBookId
            lib.Prefs.OpenBookInTab = false;
            lib.Prefs.CloseWindowBehavior = "always_tray";
            lib.Prefs.ShelfSingleClickOpen = true;
            lib.Prefs.ShelfViewMode = "list";
            lib.Prefs.LastShelfSection = "podcasts";
            lib.Prefs.ReaderSpaceAction = "listen";
            lib.Prefs.ReaderBottomBarMode = "docked";
            lib.Prefs.ReaderFloatingBarPinned = true;
            lib.Prefs.UseWarmMica = false;
            lib.Prefs.NavPaneCompact = true;
            lib.Prefs.LastOpenTabs =
            [
                new SavedTabEntry("book-a", "reader", "book-b"),
                new SavedTabEntry("book-pdf", "pdf"),
            ];
            lib.SavePrefs();
        }

        using var reloaded = new LibraryService(_tempDir);
        Assert.False(reloaded.Prefs.OpenBookInTab);
        Assert.Equal("always_tray", reloaded.Prefs.CloseWindowBehavior);
        Assert.True(reloaded.Prefs.ShelfSingleClickOpen);
        Assert.Equal("list", reloaded.Prefs.ShelfViewMode);
        Assert.Equal("podcasts", reloaded.Prefs.LastShelfSection);
        Assert.Equal("listen", reloaded.Prefs.ReaderSpaceAction);
        Assert.Equal("docked", reloaded.Prefs.ReaderBottomBarMode);
        Assert.True(reloaded.Prefs.ReaderFloatingBarPinned);
        Assert.False(reloaded.Prefs.UseWarmMica);
        Assert.True(reloaded.Prefs.NavPaneCompact);
        Assert.Equal(2, reloaded.Prefs.LastOpenTabs.Count);
        Assert.Equal("book-a", reloaded.Prefs.LastOpenTabs[0].BookId);
        Assert.Equal("book-b", reloaded.Prefs.LastOpenTabs[0].SplitBookId);
        Assert.Equal("pdf", reloaded.Prefs.LastOpenTabs[1].Kind);
    }

    [Fact]
    public void ThemeHelper_ResolvesAll4OrientalTints_AndMigratesLegacyWinBlue()
    {
        Assert.Equal(4, ThemeHelper.AllTints.Count);
        Assert.Equal("camel", ThemeHelper.ResolveTint("camel").Id);
        Assert.Equal("sage", ThemeHelper.ResolveTint("sage").Id);
        Assert.Equal("mist", ThemeHelper.ResolveTint("mist").Id);
        Assert.Equal("blush", ThemeHelper.ResolveTint("blush").Id);
        Assert.Equal("camel", ThemeHelper.ResolveTint("winblue").Id);
        Assert.Equal("camel", ThemeHelper.ResolveTint("unknown-id").Id);

        using (var lib = new LibraryService(_tempDir))
        {
            lib.Prefs.TintId = "winblue";
            Assert.Equal("camel", lib.Prefs.TintId);
            Assert.Equal("camel", lib.Prefs.Tint.Id);

            Assert.True(ThemeHelper.IsCustomTint("#2563eb"));
            Assert.False(ThemeHelper.IsCustomTint("camel"));
            Assert.False(ThemeHelper.IsCustomTint("2563EB"));

            var custom = ThemeHelper.ResolveTint("#2563eb");
            Assert.Equal("#2563EB", custom.Id);
            Assert.Equal(Windows.UI.Color.FromArgb(255, 0x25, 0x63, 0xEB), custom.Light.Accent);

            var readerTint = ThemeHelper.TintReaderArgs("#2563eb");
            Assert.Equal("custom", readerTint.TintAttr);
            Assert.NotNull(readerTint.TintStyle);
            Assert.Contains("--yy-tc-accent-l:#2563EB", readerTint.TintStyle);

            var bpLight = ThemeHelper.ButtonPalette("#2563EB", dark: false);
            var bpDark = ThemeHelper.ButtonPalette("#2563EB", dark: true);
            Assert.NotEqual(ThemeHelper.ButtonPalette("camel", dark: false).Ink, bpLight.Ink);
            Assert.NotEqual(ThemeHelper.ButtonPalette("camel", dark: true).Ink, bpDark.Ink);

            lib.Prefs.TintId = "#2563eb";
            lib.Prefs.LastCustomTintHex = "#2563EB";
            lib.SavePrefs();
            Assert.Equal("#2563EB", lib.Prefs.TintId);
            Assert.Equal("#2563EB", lib.Prefs.Tint.Id);
        }

        using var reloaded = new LibraryService(_tempDir);
        Assert.Equal("#2563EB", reloaded.Prefs.TintId);
        Assert.Equal("#2563EB", reloaded.Prefs.LastCustomTintHex);
        Assert.Equal("#2563EB", reloaded.Prefs.Tint.Id);
    }

    [Fact]
    public void SettingsSearchIndex_MatchesChineseAndEnglishQueriesAcrossDomains()
    {
        Assert.Contains(SettingsSearchIndex.Search("托盘"), e => e.PageId == "general");
        Assert.Contains(SettingsSearchIndex.Search("mica"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("界面字体"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("文字大小"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("ui font"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("text size"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("空格"), e => e.PageId == "general");
        Assert.Contains(SettingsSearchIndex.Search("悬浮胶囊"), e => e.PageId == "reading");
        Assert.Contains(SettingsSearchIndex.Search("floating"), e => e.PageId == "reading");
        Assert.Contains(SettingsSearchIndex.Search("左右点击互换"), e => e.PageId == "reading");
        Assert.Contains(SettingsSearchIndex.Search("left hand"), e => e.PageId == "reading");
        Assert.Contains(SettingsSearchIndex.Search("webdav"), e => e.PageId == "sync");
        Assert.Contains(SettingsSearchIndex.Search("obsidian"), e => e.PageId == "export");
        Assert.Contains(SettingsSearchIndex.Search("kokoro"), e => e.PageId == "listening");
        Assert.Contains(SettingsSearchIndex.Search("deepseek"), e => e.PageId == "companion");
        Assert.Contains(SettingsSearchIndex.Search("bilibili"), e => e.PageId == "tools/translate");
        Assert.Contains(SettingsSearchIndex.Search("搜索引擎"), e => e.PageId == "tools/search");
        Assert.Contains(SettingsSearchIndex.Search("桌面书词"), e => e.PageId == "tools/caption");
        Assert.Empty(SettingsSearchIndex.Search("   "));
    }

    [Fact]
    public void UiTypography_AndFontRow_ClampPersistAndResolveCleanly()
    {
        Assert.Equal(1.0, UiTypography.ClampScale(0));
        Assert.Equal(1.0, UiTypography.ClampScale(double.NaN));
        Assert.Equal(0.92, UiTypography.ClampScale(0.5));
        Assert.Equal(1.24, UiTypography.ClampScale(2.0));
        Assert.Equal(1.16, UiTypography.ClampScale(1.13));
        Assert.Equal("大号", UiTypography.StopNameZh(1.13));
        Assert.Equal("标准", UiTypography.StopNameZh(1.0));
        Assert.True(UiTypography.IsProtectedFontSource("Segoe Fluent Icons"));
        Assert.True(UiTypography.IsProtectedFontSource("Cascadia Mono, Consolas"));
        Assert.False(UiTypography.IsProtectedFontSource("Microsoft YaHei UI"));

        using (var lib = new LibraryService(_tempDir))
        {
            Assert.Equal("system", lib.Prefs.UiFont);
            Assert.Equal(1.0, lib.Prefs.UiTextScale);
            Assert.Equal(["wenkai"], FontShelfService.GetFontRowIds(lib.Prefs));
            Assert.Equal(["hanrounded"], FontShelfService.GetUiFontRowIds(lib.Prefs));
            Assert.NotNull(lib.Fonts.FindPack("hanrounded"));
            Assert.Null(lib.Fonts.ResolveUiFontSource("system"));
            Assert.Contains("SimSun", lib.Fonts.ResolveUiFontSource("serif") ?? "");
            Assert.Contains("KaiTi", lib.Fonts.ResolveUiFontSource("kai") ?? "");

            Assert.True(FontShelfService.AddToFontRow(lib.Prefs, "notoserif"));
            Assert.Contains("wenkai", FontShelfService.GetFontRowIds(lib.Prefs));
            Assert.Contains("notoserif", FontShelfService.GetFontRowIds(lib.Prefs));
            Assert.True(FontShelfService.RemoveFromFontRow(lib.Prefs, "wenkai"));
            Assert.DoesNotContain("wenkai", FontShelfService.GetFontRowIds(lib.Prefs));

            Assert.True(FontShelfService.AddToUiFontRow(lib.Prefs, "serif"));
            Assert.Contains("hanrounded", FontShelfService.GetUiFontRowIds(lib.Prefs));
            Assert.Contains("serif", FontShelfService.GetUiFontRowIds(lib.Prefs));
            Assert.True(FontShelfService.RemoveFromUiFontRow(lib.Prefs, "hanrounded"));
            Assert.DoesNotContain("hanrounded", FontShelfService.GetUiFontRowIds(lib.Prefs));

            lib.Prefs.UiFont = "serif";
            lib.Prefs.UiTextScale = 1.16;
            lib.SavePrefs();
        }

        using var reloaded = new LibraryService(_tempDir);
        Assert.Equal("serif", reloaded.Prefs.UiFont);
        Assert.Equal(1.16, reloaded.Prefs.UiTextScale, 3);
        Assert.Equal(["notoserif"], FontShelfService.GetFontRowIds(reloaded.Prefs));
        Assert.Equal(["serif"], FontShelfService.GetUiFontRowIds(reloaded.Prefs));
    }

    [Fact]
    public void ThemeHelper_ShouldApplyWindowIcon_DeduplicatesUnchangedPaths()
    {
        Assert.False(ThemeHelper.ShouldApplyWindowIcon(null, null));
        Assert.False(ThemeHelper.ShouldApplyWindowIcon(null, ""));
        Assert.True(ThemeHelper.ShouldApplyWindowIcon(null, @"C:\App\Assets\AppIcons\fish-light.ico"));
        Assert.False(ThemeHelper.ShouldApplyWindowIcon(
            @"C:\App\Assets\AppIcons\fish-light.ico",
            @"c:\app\assets\appicons\fish-light.ico"));
        Assert.True(ThemeHelper.ShouldApplyWindowIcon(
            @"C:\App\Assets\AppIcons\fish-light.ico",
            @"C:\App\Assets\AppIcons\fish-dark.ico"));
        Assert.True(ThemeHelper.ShouldApplyWindowIcon(
            @"C:\App\Assets\AppIcons\fish-light.ico",
            @"C:\App\Assets\AppIcons\sage-light.ico"));
    }

    [Fact]
    public void WindowsFontPicker_CanUpdateTileProgressInPlace_OnlyWhenDownloadStateStable()
    {
        var downloading = new WindowsFontPicker.FontTileVisualKey(
            FaceId: "hanrounded",
            Selected: true,
            Ready: false,
            Downloading: true,
            Failure: null,
            DownloadSize: null,
            CanDelete: false,
            DisplayName: "资源圆体");

        Assert.True(WindowsFontPicker.CanUpdateTileProgressInPlace(downloading, downloading));
        Assert.False(WindowsFontPicker.CanUpdateTileProgressInPlace(downloading, downloading with { Selected = false }));
        Assert.False(WindowsFontPicker.CanUpdateTileProgressInPlace(downloading, downloading with { Ready = true, Downloading = false, CanDelete = true }));
        Assert.False(WindowsFontPicker.CanUpdateTileProgressInPlace(downloading, downloading with { Downloading = false, Failure = "没下载下来" }));
        Assert.False(WindowsFontPicker.CanUpdateTileProgressInPlace(
            downloading with { Ready = true, Downloading = false },
            downloading with { Ready = true, Downloading = false }));
    }

    [Fact]
    public void UiTypography_ComputeFontSizeUpdate_RepeatedRoundTripsStayIdempotentAndExact()
    {
        // Local FontSize element (e.g. TextBlock { FontSize = 13 }):
        // stay untouched at 1.0 before first non-default scale.
        var state = new UiTypography.FontSizeTrackingState(double.NaN, false, false);
        double rendered = 13.0;
        var initial = UiTypography.ComputeFontSizeUpdate(state, rendered, hasLocalFontSize: true, eligibleToScale: true, scale: 1.0);
        Assert.False(initial.ShouldSetValue);
        Assert.False(initial.ShouldClearValue);
        Assert.False(initial.NextState.HasBaseline);

        double[] sequence = [1.08, 1.16, 1.24, 1.16, 1.08, 1.0, 0.92, 1.0, 1.24, 0.92, 1.16, 1.0];
        foreach (double scale in sequence)
        {
            // Simulate two consecutive ApplyTree passes per stop (SettingsView.OnAppearanceChanged + L10n.ApplyTree).
            for (int pass = 0; pass < 2; pass++)
            {
                var res = UiTypography.ComputeFontSizeUpdate(state, rendered, hasLocalFontSize: true, eligibleToScale: true, scale);
                state = res.NextState;
                if (res.ShouldSetValue) rendered = res.TargetFontSize;
                else if (res.ShouldClearValue) rendered = 13.0;

                double expected = Math.Abs(scale - 1.0) < 0.001 ? 13.0 : Math.Round(13.0 * scale, 2);
                Assert.Equal(expected, rendered, 3);
                Assert.Equal(13.0, state.BaseFontSize, 3);
                if (pass == 1)
                {
                    Assert.False(res.ShouldSetValue);
                    Assert.False(res.ShouldClearValue);
                }
            }
        }
        Assert.False(state.MutatedFontSize);

        // Styled Control without local FontSize (e.g. YYFluentButtonStyle FontSize=12.5):
        // returning to 1.0 clears local override and re-scaling still uses original 12.5 baseline.
        var styleState = new UiTypography.FontSizeTrackingState(double.NaN, false, false);
        double styleRendered = 12.5;
        var scaled = UiTypography.ComputeFontSizeUpdate(styleState, styleRendered, hasLocalFontSize: false, eligibleToScale: true, scale: 1.16);
        Assert.True(scaled.ShouldSetValue);
        Assert.True(scaled.OwnsScaledSubtree);
        Assert.Equal(14.5, scaled.TargetFontSize, 3);
        styleState = scaled.NextState;
        styleRendered = scaled.TargetFontSize;

        var restored = UiTypography.ComputeFontSizeUpdate(styleState, styleRendered, hasLocalFontSize: true, eligibleToScale: true, scale: 1.0);
        Assert.False(restored.ShouldSetValue);
        Assert.True(restored.ShouldClearValue);
        styleState = restored.NextState;
        styleRendered = 12.5;

        var rescaled = UiTypography.ComputeFontSizeUpdate(styleState, styleRendered, hasLocalFontSize: false, eligibleToScale: true, scale: 1.24);
        Assert.True(rescaled.ShouldSetValue);
        Assert.Equal(15.5, rescaled.TargetFontSize, 3);

        // Inherited child TextBlock inside an already-scaled Control must not capture/double-scale.
        var inherited = UiTypography.ComputeFontSizeUpdate(
            new UiTypography.FontSizeTrackingState(double.NaN, false, false),
            currentFontSize: 14.5,
            hasLocalFontSize: false,
            eligibleToScale: false,
            scale: 1.16);
        Assert.False(inherited.ShouldSetValue);
        Assert.False(inherited.NextState.HasBaseline);
    }

    [Fact]
    public void BookVisuals_ComputeQuoteLineCount_HandlesScaledAndDegenerateSizes()
    {
        // Standard 13.5px quote -> lineHeight = 22, bottom padding = 4
        Assert.Equal(1, BookVisuals.ComputeQuoteLineCount(26, 4, 22));
        Assert.Equal(3, BookVisuals.ComputeQuoteLineCount(70, 4, 22));
        // Scaled 1.24x quote -> lineHeight = 27.28
        Assert.Equal(2, BookVisuals.ComputeQuoteLineCount(59, 4, 27.28));
        // Degenerate / huge values safely clamped
        Assert.Equal(1, BookVisuals.ComputeQuoteLineCount(0, 4, 22));
        Assert.Equal(1, BookVisuals.ComputeQuoteLineCount(double.NaN, 4, 22));
        Assert.Equal(1, BookVisuals.ComputeQuoteLineCount(50, 4, 0));
        Assert.Equal(200, BookVisuals.ComputeQuoteLineCount(50000, 4, 22));
    }

    [Fact]
    public void MarkLookup_FindsMarksForRightClickAndSelectionReHighlight()
    {
        static Mark MakeMark(string id, uint section, uint s0, uint o0, uint s1, uint o1, string text) =>
            new(id, section, new TextPoint(s0, o0), new TextPoint(s1, o1), text, MarkStyle.Yellow, null, 1_700_000_000_000, false);

        var m1 = MakeMark("m1", 2, 10, 2, 10, 12, "alpha beta");
        var m2 = MakeMark("m2", 2, 10, 8, 11, 4, "beta gamma");
        var otherSec = MakeMark("m3", 3, 10, 0, 10, 20, "other section");
        IReadOnlyList<Mark> marks = [m1, m2, otherSec];

        // Right-click interior hits newest overlapping mark; boundary click still resolves.
        Assert.Equal("m1", MarkLookup.FindMarkAtPoint(marks, 2, 10, 4)?.Id);
        Assert.Equal("m2", MarkLookup.FindMarkAtPoint(marks, 2, 10, 9)?.Id);
        Assert.Equal("m2", MarkLookup.FindMarkAtPoint(marks, 2, 11, 4)?.Id); // end-boundary fallback
        Assert.Null(MarkLookup.FindMarkAtPoint(marks, 2, 10, 1));
        Assert.Null(MarkLookup.FindMarkAtPoint(marks, 1, 10, 4));
        Assert.Equal("m2", MarkLookup.FindMarkAtPoint(marks, 2, 10, null)?.Id);

        // Exact selection (including reversed start/end) resolves to ExactOrContained.
        var exact = MarkLookup.FindSelectionMarkMatch(marks, 2, new TextPoint(10, 12), new TextPoint(10, 2), "alpha beta");
        Assert.Equal("m1", exact.ExactOrContained?.Id);
        Assert.Equal("m1", exact.Overlapping?.Id);

        // Partial overlap keeps ExactOrContained null so user can still create a new highlight,
        // while exposing Overlapping so the Cancel button can remove the existing highlight.
        var partial = MarkLookup.FindSelectionMarkMatch(marks, 2, new TextPoint(10, 0), new TextPoint(10, 6), "xx alp");
        Assert.Null(partial.ExactOrContained);
        Assert.Equal("m1", partial.Overlapping?.Id);

        // Disjoint selection returns no match.
        var none = MarkLookup.FindSelectionMarkMatch(marks, 2, new TextPoint(12, 0), new TextPoint(12, 5), "delta");
        Assert.Null(none.ExactOrContained);
        Assert.Null(none.Overlapping);
    }

    [Fact]
    public void GlobalMarkIndex_EndToEndQueryBooksSearchAndHelpers_WorkThroughCore()
    {
        // Locate fixtures/books relative to repo root
        string? repoRoot = Directory.GetCurrentDirectory();
        while (repoRoot is not null && !Directory.Exists(Path.Combine(repoRoot, "fixtures", "books")))
            repoRoot = Directory.GetParent(repoRoot)?.FullName;
        Assert.NotNull(repoRoot);
        string epubPath = Path.Combine(repoRoot!, "fixtures", "books", "pride-and-prejudice.epub");
        string txtPath = Path.Combine(repoRoot!, "fixtures", "books", "beiying.txt");

        using (var lib = new LibraryService(_tempDir))
        {
            Assert.Equal("book", lib.Prefs.NotesViewMode);
            lib.Prefs.NotesViewMode = "timeline";
            lib.SavePrefs();

            var epub = lib.Core.ImportBook(epubPath);
            var txt = lib.Core.ImportBook(txtPath);
            var detail = lib.GetBookDetail(epub.Id);
            var ch1 = detail.Toc.First(t => t.Title == "Chapter I").Section;

            var m1 = lib.AddMark(epub.Id, ch1, new TextPoint(1, 0), new TextPoint(1, 18), "It is a truth universally", MarkStyle.Underline, "Opening line");
            Thread.Sleep(5);
            var m2 = lib.AddMark(txt.Id, 0, new TextPoint(5, 0), new TextPoint(5, 8), "我买几个橘子去", MarkStyle.Dotted, "月台背影");
            Thread.Sleep(5);
            var m3 = lib.AddMark(txt.Id, 0, new TextPoint(6, 0), new TextPoint(6, 8), "你就在此地不要走动", MarkStyle.Yellow, null);

            // Global query returns real chapter title and totals
            var all = lib.QueryMarkIndex(sort: MarkIndexSort.Recent);
            Assert.Equal(3u, all.TotalCount);
            Assert.Equal(2u, all.BookCount);
            Assert.Equal(2u, all.ThoughtCount);
            Assert.Equal(m3.Id, all.Items[0].Mark.Id);
            Assert.Equal("Chapter I", all.Items[2].ChapterTitle);

            // Note filter: WithoutNote ("仅划线") vs WithNote ("有想法")
            var plainOnly = lib.QueryMarkIndex(noteFilter: MarkNoteFilter.WithoutNote, sort: MarkIndexSort.Recent);
            Assert.Equal(1u, plainOnly.TotalCount);
            Assert.Equal(0u, plainOnly.ThoughtCount);
            Assert.Equal(m3.Id, plainOnly.Items[0].Mark.Id);
            var plainBooks = lib.GetMarkIndexBooks(noteFilter: MarkNoteFilter.WithoutNote);
            Assert.Single(plainBooks);
            Assert.Equal(txt.Id, plainBooks[0].BookId);

            var withNote = lib.QueryMarkIndex(noteFilter: MarkNoteFilter.WithNote, sort: MarkIndexSort.Recent);
            Assert.Equal(2u, withNote.TotalCount);

            // Multi-token search across chapter title + note
            var hit = lib.QueryMarkIndex(query: "chapter opening", sort: MarkIndexSort.Recent);
            Assert.Single(hit.Items);
            Assert.Equal(m1.Id, hit.Items[0].Mark.Id);

            // Filter by Underline / Dotted styles
            var dotted = lib.QueryMarkIndex(style: MarkStyle.Dotted, sort: MarkIndexSort.Recent);
            Assert.Single(dotted.Items);
            Assert.Equal(m2.Id, dotted.Items[0].Mark.Id);

            // Per-book summary aggregation
            var books = lib.GetMarkIndexBooks();
            Assert.Equal(2, books.Count);
            Assert.Equal(txt.Id, books[0].BookId);
            Assert.Equal(2u, books[0].TotalMarks);
            Assert.Equal(1u, books[0].ThoughtCount);

            // Atomic batch style change, batch delete, and batch restore
            var batchRefs = new[] { new MarkRef(epub.Id, m1.Id), new MarkRef(txt.Id, m3.Id) };
            Assert.Equal(2u, lib.SetMarksStyle(batchRefs, MarkStyle.Pink));
            Assert.Equal(2u, lib.QueryMarkIndex(style: MarkStyle.Pink).TotalCount);

            Assert.Equal(2u, lib.DeleteMarks(batchRefs));
            var afterBatchDel = lib.QueryMarkIndex();
            Assert.Equal(1u, afterBatchDel.TotalCount);
            Assert.Equal(m2.Id, afterBatchDel.Items[0].Mark.Id);

            Assert.Equal(2u, lib.RestoreMarks(batchRefs));
            Assert.Equal(3u, lib.QueryMarkIndex().TotalCount);
            Assert.Equal(3u, lib.RebuildMarkIndex());
        }

        // NotesViewMode persisted cleanly
        using var reloaded = new LibraryService(_tempDir);
        Assert.Equal("timeline", reloaded.Prefs.NotesViewMode);

        // Helper tests (all 6 styles + plain/thought filters + location formatting + multi-token match mask)
        Assert.Equal((MarkStyle.Underline, MarkNoteFilter.All), global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter("underline"));
        Assert.Equal((MarkStyle.Dotted, MarkNoteFilter.All), global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter("dotted"));
        Assert.Equal(((MarkStyle?)null, MarkNoteFilter.WithoutNote), global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter("plain"));
        Assert.Equal(((MarkStyle?)null, MarkNoteFilter.WithNote), global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter("thought"));
        bool prevEnglish = L10n.IsEnglish;
        bool prevTraditional = L10n.IsTraditional;
        try
        {
            L10n.IsEnglish = false;
            L10n.IsTraditional = false;
            Assert.Equal("第一章", global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(" 第一章 ", BookFormat.Epub, 2, 0));
            Assert.Equal("第 6 页", global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(null, BookFormat.Pdf, 0, 5));
            Assert.Equal("第 3 节", global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(null, BookFormat.Epub, 2, 0));
        }
        finally
        {
            L10n.IsEnglish = prevEnglish;
            L10n.IsTraditional = prevTraditional;
        }

        var mask = global::Yuyue.Shelf.QuickSearchDialog.ComputeMatchMask("背影里的橘子真甜", "背影 橘子");
        Assert.NotNull(mask);
        Assert.True(mask![0] && mask[1] && !mask[2] && mask[4] && mask[5]);
    }

    [Fact]
    public void WindowsFileAssociations_ProvideDistinctDocumentIconsForEveryFormat()
    {
        string assetsRoot = Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue");
        Assert.True(WindowsFileAssociations.SupportedFormats.Count >= 8);
        foreach (var fmt in WindowsFileAssociations.SupportedFormats)
        {
            string? resolved = WindowsFileAssociations.ResolveIconPath(fmt.IconFileName, assetsRoot);
            Assert.NotNull(resolved);
            Assert.True(File.Exists(resolved!), $"Missing document icon: {resolved}");
            Assert.DoesNotContain("AppIcon", resolved!, StringComparison.OrdinalIgnoreCase);
            Assert.EndsWith(".ico", resolved!, StringComparison.OrdinalIgnoreCase);
        }
        string? fallback = WindowsFileAssociations.ResolveIconPath("nonexistent.ico", assetsRoot);
        Assert.NotNull(fallback);
        Assert.EndsWith("book-doc.ico", fallback!, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LibraryView_SelectAllHeaderCheckState_HandlesEmptyPartialAndFullSelection()
    {
        Assert.Equal(false, global::Yuyue.UI.Library.LibraryView.ComputeSelectAllCheckState(0, 0));
        Assert.Equal(false, global::Yuyue.UI.Library.LibraryView.ComputeSelectAllCheckState(2, 0));
        Assert.Null(global::Yuyue.UI.Library.LibraryView.ComputeSelectAllCheckState(2, 1));
        Assert.Equal(true, global::Yuyue.UI.Library.LibraryView.ComputeSelectAllCheckState(2, 2));

        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldSelectAllOnHeaderToggle(0, 0));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldSelectAllOnHeaderToggle(2, 0));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldSelectAllOnHeaderToggle(2, 1));
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldSelectAllOnHeaderToggle(2, 2));
    }

    [Fact]
    public void LibraryView_FilterAndViewModeGuards_SkipNoOpClicks()
    {
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyFilterChange("all", "all"));
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyFilterChange("", ""));
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyFilterChange(null, ""));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldApplyFilterChange("all", "reading"));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldApplyFilterChange("want", "all"));

        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyViewModeChange(null, "grid"));
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyViewModeChange("grid", "grid"));
        Assert.False(global::Yuyue.UI.Library.LibraryView.ShouldApplyViewModeChange("LIST", "list"));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldApplyViewModeChange("grid", "list"));
        Assert.True(global::Yuyue.UI.Library.LibraryView.ShouldApplyViewModeChange("list", "grid"));
    }

    [Fact]
    public void BookVisuals_ComputeCoverDecodePixelWidth_BucketsCoverSizes()
    {
        Assert.Equal(64, BookVisuals.ComputeCoverDecodePixelWidth(20));
        Assert.Equal(64, BookVisuals.ComputeCoverDecodePixelWidth(24));
        Assert.Equal(64, BookVisuals.ComputeCoverDecodePixelWidth(32));
        Assert.Equal(128, BookVisuals.ComputeCoverDecodePixelWidth(48));
        Assert.Equal(128, BookVisuals.ComputeCoverDecodePixelWidth(56));
        Assert.Equal(256, BookVisuals.ComputeCoverDecodePixelWidth(84));
        Assert.Equal(256, BookVisuals.ComputeCoverDecodePixelWidth(118));
        Assert.Equal(256, BookVisuals.ComputeCoverDecodePixelWidth(128));
        Assert.Equal(384, BookVisuals.ComputeCoverDecodePixelWidth(148));
        Assert.Equal(440, BookVisuals.ComputeCoverDecodePixelWidth(220));
    }

    [Fact]
    public void BookVisuals_CoverLruCache_HandlesHitEvictionStaleVersionAndInvalidation()
    {
        var cache = new BookVisuals.CoverLruCache<string>(maxEntries: 2);
        var k1 = new BookVisuals.CoverCacheKey(@"C:\Books\a\cover.jpg", 100, 1024, 64);
        var k1Upper = new BookVisuals.CoverCacheKey(@"c:\books\A\cover.jpg", 100, 1024, 64);
        var k2 = new BookVisuals.CoverCacheKey(@"C:\Books\b\cover.jpg", 200, 2048, 64);
        var k3 = new BookVisuals.CoverCacheKey(@"C:\Books\c\cover.jpg", 300, 4096, 64);

        cache.Set(k1, "cover-a");
        cache.Set(k2, "cover-b");

        // Case-insensitive lookup promotes k1 so k2 is evicted on next insert
        Assert.True(cache.TryGet(k1Upper, out var hit1));
        Assert.Equal("cover-a", hit1);

        cache.Set(k3, "cover-c");
        Assert.Equal(2, cache.Count);
        Assert.True(cache.TryGet(k1, out _));
        Assert.False(cache.TryGet(k2, out _));
        Assert.True(cache.TryGet(k3, out _));

        // Same path+decodeWidth with updated mtime/length detects stale version and replaces it
        var k1Updated = new BookVisuals.CoverCacheKey(@"C:\Books\a\cover.jpg", 999, 1500, 64);
        Assert.True(cache.HasStaleVersion(k1Updated));
        cache.Set(k1Updated, "cover-a-v2");
        Assert.Equal(2, cache.Count);
        Assert.False(cache.TryGet(k1, out _));
        Assert.True(cache.TryGet(k1Updated, out var hit1v2));
        Assert.Equal("cover-a-v2", hit1v2);

        // Path invalidation removes matching entries regardless of casing
        Assert.Equal(1, cache.InvalidatePath(@"c:\books\a\cover.jpg"));
        Assert.False(cache.TryGet(k1Updated, out _));
        Assert.Equal(1, cache.Count);
    }

    [Fact]
    public void MainWindow_PrototypeWin11TabSurfaceAndScrollBudget_MatchContract()
    {
        // Library fuses into Warm Mica Base when sidebar is expanded (214px), and into Canvas (with 1px seam bridge) when compact (54px)
        var libOpen = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("library", hasPaperChrome: false, isLeftSidebarOpen: true);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.MicaBase, libOpen);
        Assert.False(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(libOpen, isLeftSidebarOpen: true));

        var libCompact = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("library", hasPaperChrome: false, isLeftSidebarOpen: false);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.Canvas, libCompact);
        Assert.True(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(libCompact, isLeftSidebarOpen: false));

        // Settings fuses into Mica Base when nav sidebar is open, or Canvas (with 1px seam bridge) when collapsed
        var setOpen = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("settings", hasPaperChrome: false, isLeftSidebarOpen: true);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.MicaBase, setOpen);
        Assert.False(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(setOpen, isLeftSidebarOpen: true));

        var setClosed = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("settings", hasPaperChrome: false, isLeftSidebarOpen: false);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.Canvas, setClosed);
        Assert.True(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(setClosed, isLeftSidebarOpen: false));

        // Reader / PDF fuse into paper; extend 1px seam when TOC is closed OR when TOC docks below the full-width paper TopBar (prototype-win11 Reader)
        var readerClosed = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("reader", hasPaperChrome: true, isLeftSidebarOpen: false);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.Paper, readerClosed);
        Assert.True(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(readerClosed, isLeftSidebarOpen: false));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(readerClosed, isLeftSidebarOpen: true));
        Assert.True(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(readerClosed, isLeftSidebarOpen: true, leftSidebarDockedBelowTopBar: true));

        // Audiobook fuses into full-width Canvas with 1px seam bridge
        var audio = global::Yuyue.UI.Shell.MainWindow.ResolveActiveTabSurface("audiobook", hasPaperChrome: false, isLeftSidebarOpen: false);
        Assert.Equal(global::Yuyue.UI.Shell.MainWindow.ActiveTabSurfaceKind.Canvas, audio);
        Assert.True(global::Yuyue.UI.Shell.MainWindow.ShouldExtendActiveTabSeam(audio, isLeftSidebarOpen: false));

        // Tab strip scroll budget reserves fixed 54px sidebar slot + 34px '+' button + 168px right drag/captions
        Assert.Equal(944, global::Yuyue.UI.Shell.MainWindow.ComputeTabStripMaxWidth(1200), 3);
        Assert.Equal(120, global::Yuyue.UI.Shell.MainWindow.ComputeTabStripMaxWidth(320), 3);
        Assert.True(double.IsPositiveInfinity(global::Yuyue.UI.Shell.MainWindow.ComputeTabStripMaxWidth(0)));
    }

    [Fact]
    public void MainWindow_TabReorderMath_RespectsPinnedTabsAndMixedWidths()
    {
        var slots = new global::Yuyue.UI.Shell.MainWindow.TabSlot[]
        {
            new(0, 80, IsPinned: true),     // 0: 书架 (pinned)
            new(80, 112, IsPinned: false),  // 1: narrow book
            new(192, 204, IsPinned: false), // 2: wide book (mid=294)
            new(396, 120, IsPinned: false), // 3: trailing book (mid=456)
        };

        Assert.Equal(1, global::Yuyue.UI.Shell.MainWindow.FindFirstMovableTabIndex(slots));

        // Pinned tab cannot move
        Assert.Equal(0.0, global::Yuyue.UI.Shell.MainWindow.ClampTabDragOffset(slots, 0, 120), 3);
        Assert.Equal(0, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 0, 120));

        // Narrow tab 1 dragged left clamps cleanly at pinned boundary (x=80 -> minDx=0)
        Assert.Equal(0.0, global::Yuyue.UI.Shell.MainWindow.ClampTabDragOffset(slots, 1, -60), 3);

        // Narrow tab 1 dragged right past wide tab 2 (mid=294 -> dragRight = 192 + dx > 294 -> dx > 102)
        Assert.Equal(1, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 1, 90));
        Assert.Equal(2, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 1, 110));
        // Continuing past tab 3 (mid=456 -> dragRight = 192 + dx > 456 -> dx > 264)
        Assert.Equal(3, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 1, 280));
        // Clamped right limit: totalRight=516, originRight=192 -> maxDx=324
        Assert.Equal(324.0, global::Yuyue.UI.Shell.MainWindow.ClampTabDragOffset(slots, 1, 999), 3);

        // Wide tab 2 (192..396) dragged left past narrow tab 1 (80..192, mid=136 -> dragLeft = 192 + dx < 136 -> dx < -56)
        Assert.Equal(-112.0, global::Yuyue.UI.Shell.MainWindow.ClampTabDragOffset(slots, 2, -250), 3);
        Assert.Equal(2, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 2, -40));
        Assert.Equal(1, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 2, -70));
        Assert.Equal(1, global::Yuyue.UI.Shell.MainWindow.ComputeTabReorderTargetIndex(slots, 2, -112));

        // Sibling shift directions
        Assert.Equal(0.0, global::Yuyue.UI.Shell.MainWindow.ComputeSiblingShiftX(0, 1, 3, 112), 3);
        Assert.Equal(-112.0, global::Yuyue.UI.Shell.MainWindow.ComputeSiblingShiftX(2, 1, 3, 112), 3);
        Assert.Equal(-112.0, global::Yuyue.UI.Shell.MainWindow.ComputeSiblingShiftX(3, 1, 3, 112), 3);
        Assert.Equal(204.0, global::Yuyue.UI.Shell.MainWindow.ComputeSiblingShiftX(1, 2, 1, 204), 3);
        Assert.Equal(0.0, global::Yuyue.UI.Shell.MainWindow.ComputeSiblingShiftX(3, 2, 1, 204), 3);

        // In-place list reorder respects pinned tabs and clamps out-of-range targets
        var tabs = new List<(string Id, bool Pinned)>
        {
            ("shelf", true),
            ("a", false),
            ("b", false),
            ("c", false),
        };
        Assert.False(global::Yuyue.UI.Shell.MainWindow.TryMoveTabItem(tabs, static t => t.Pinned, 0, 2));
        Assert.True(global::Yuyue.UI.Shell.MainWindow.TryMoveTabItem(tabs, static t => t.Pinned, 1, 3));
        Assert.Equal(new[] { "shelf", "b", "c", "a" }, tabs.Select(t => t.Id).ToArray());

        // Attempting to move onto pinned index 0 clamps cleanly to index 1
        Assert.True(global::Yuyue.UI.Shell.MainWindow.TryMoveTabItem(tabs, static t => t.Pinned, 3, 0));
        Assert.Equal(new[] { "shelf", "a", "b", "c" }, tabs.Select(t => t.Id).ToArray());

        // Moving to same slot is a clean no-op
        Assert.False(global::Yuyue.UI.Shell.MainWindow.TryMoveTabItem(tabs, static t => t.Pinned, 1, 1));
    }

    [Fact]
    public void LibraryView_MarqueeGeometryAndSelectionModes_MatchExplorerSemantics()
    {
        Assert.Equal(
            global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Replace,
            global::Yuyue.UI.Library.LibraryView.ResolveMarqueeSelectionMode(ctrlPressed: false, shiftPressed: false));
        Assert.Equal(
            global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Add,
            global::Yuyue.UI.Library.LibraryView.ResolveMarqueeSelectionMode(ctrlPressed: false, shiftPressed: true));
        Assert.Equal(
            global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Toggle,
            global::Yuyue.UI.Library.LibraryView.ResolveMarqueeSelectionMode(ctrlPressed: true, shiftPressed: false));
        Assert.Equal(
            global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Toggle,
            global::Yuyue.UI.Library.LibraryView.ResolveMarqueeSelectionMode(ctrlPressed: true, shiftPressed: true));

        // Drag threshold (Euclidean distance >= 5px)
        Assert.False(global::Yuyue.UI.Library.LibraryView.HasExceededMarqueeThreshold(new(100, 100), new(103, 103))); // ~4.24px
        Assert.True(global::Yuyue.UI.Library.LibraryView.HasExceededMarqueeThreshold(new(100, 100), new(103, 104)));  // 5px
        Assert.True(global::Yuyue.UI.Library.LibraryView.HasExceededMarqueeThreshold(new(100, 100), new(95, 100)));   // 5px left

        // Normalized rect from any drag quadrant
        var norm = global::Yuyue.UI.Library.LibraryView.BuildNormalizedMarqueeRect(new(300, 250), new(120, 80));
        Assert.Equal(120, norm.X, 3);
        Assert.Equal(80, norm.Y, 3);
        Assert.Equal(180, norm.Width, 3);
        Assert.Equal(170, norm.Height, 3);

        // Intersection checks including exact-edge non-overlap and zero-thickness straight-line drag
        var tile = new Windows.Foundation.Rect(100, 100, 120, 180);
        Assert.True(global::Yuyue.UI.Library.LibraryView.MarqueeIntersectsItem(new(90, 90, 20, 20), tile));
        Assert.False(global::Yuyue.UI.Library.LibraryView.MarqueeIntersectsItem(new(50, 100, 50, 50), tile)); // touches left edge only
        Assert.True(global::Yuyue.UI.Library.LibraryView.MarqueeIntersectsItem(new(80, 150, 100, 0), tile));  // horizontal line drag
        Assert.True(global::Yuyue.UI.Library.LibraryView.MarqueeIntersectsItem(new(150, 80, 0, 100), tile));  // vertical line drag
        Assert.False(global::Yuyue.UI.Library.LibraryView.MarqueeIntersectsItem(new(90, 90, 50, 50), new(100, 100, 0, 50)));

        // Replace / Add / Toggle modes across a 3-book row
        var items = new List<(string Id, Windows.Foundation.Rect Bounds)>
        {
            ("book-a", new(24, 40, 120, 180)),
            ("book-b", new(160, 40, 120, 180)),
            ("book-c", new(296, 40, 120, 180)),
        };
        var initial = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "book-a", "book-c" };
        var boxAB = new Windows.Foundation.Rect(50, 60, 150, 100); // hits A and B

        var replaceRes = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeSelection(
            initial, items, boxAB, global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Replace);
        Assert.Equal(2, replaceRes.Count);
        Assert.Contains("book-a", replaceRes);
        Assert.Contains("book-b", replaceRes);

        var addRes = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeSelection(
            initial, items, boxAB, global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Add);
        Assert.Equal(3, addRes.Count);
        Assert.Contains("book-a", addRes);
        Assert.Contains("book-b", addRes);
        Assert.Contains("book-c", addRes);

        var toggleRes = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeSelection(
            initial, items, boxAB, global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Toggle);
        Assert.Equal(2, toggleRes.Count);
        Assert.DoesNotContain("book-a", toggleRes); // toggled off
        Assert.Contains("book-b", toggleRes);       // toggled on
        Assert.Contains("book-c", toggleRes);       // untouched outside box

        // Ordinal comparer for case-sensitive note keys ("book/markA" vs "book/marka")
        var noteItems = new List<(string Id, Windows.Foundation.Rect Bounds)>
        {
            ("b1/markA", new(24, 40, 420, 88)),
            ("b1/marka", new(24, 136, 420, 88)),
        };
        var noteInitial = new HashSet<string>(StringComparer.Ordinal) { "b1/markA" };
        var noteToggle = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeSelection(
            noteInitial, noteItems, new(10, 140, 200, 40),
            global::Yuyue.UI.Library.LibraryView.MarqueeSelectionMode.Toggle,
            StringComparer.Ordinal);
        Assert.Equal(2, noteToggle.Count);
        Assert.Contains("b1/markA", noteToggle);
        Assert.Contains("b1/marka", noteToggle);
    }

    [Fact]
    public void LibraryView_MarqueeAutoScrollRangeAndDragPayload_WorkCleanly()
    {
        // Auto-scroll deadzone and edge acceleration
        Assert.Equal(0.0, global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(300, 600), 3);
        double topNear = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(20, 600);
        double topOutside = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(-30, 600);
        Assert.True(topNear < 0);
        Assert.True(topOutside < topNear);

        double botNear = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(580, 600);
        double botOutside = global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(640, 600);
        Assert.True(botNear > 0);
        Assert.True(botOutside > botNear);
        Assert.Equal(0.0, global::Yuyue.UI.Library.LibraryView.ComputeMarqueeAutoScrollDelta(20, 0), 3);

        // Shift+Click range selection (forward, reverse, missing anchor)
        string[] order = ["b1", "b2", "b3", "b4"];
        Assert.Equal(["b2", "b3", "b4"], global::Yuyue.UI.Library.LibraryView.ComputeRangeSelectionIds(order, "b2", "b4"));
        Assert.Equal(["b1", "b2", "b3"], global::Yuyue.UI.Library.LibraryView.ComputeRangeSelectionIds(order, "B3", "b1"));
        Assert.Equal(["b4"], global::Yuyue.UI.Library.LibraryView.ComputeRangeSelectionIds(order, null, "b4"));
        Assert.Equal(["b4"], global::Yuyue.UI.Library.LibraryView.ComputeRangeSelectionIds(order, "missing", "b4"));

        // Multi-book vs single-book drag payload encode/decode
        var single = global::Yuyue.UI.Library.LibraryView.EncodeBookDragPayload("b2", ["b1", "b3"]);
        Assert.Equal("yuyue-book:b2", single);
        Assert.Equal(["b2"], global::Yuyue.UI.Library.LibraryView.ParseBookDragPayload(single));

        var multi = global::Yuyue.UI.Library.LibraryView.EncodeBookDragPayload("b2", ["b1", "b2", "b3"]);
        Assert.StartsWith("yuyue-books:", multi);
        Assert.Equal(["b1", "b2", "b3"], global::Yuyue.UI.Library.LibraryView.ParseBookDragPayload(multi));
        Assert.Empty(global::Yuyue.UI.Library.LibraryView.ParseBookDragPayload("other-text"));
        Assert.Empty(global::Yuyue.UI.Library.LibraryView.ParseBookDragPayload(null));
    }

    [Fact]
    public void MultiWindowFocusAndTabTearOutGuards_PreventCrossWindowFocusStealing()
    {
        // Only non-pinned tabs hosted alongside at least one other tab can tear out into a new window.
        Assert.True(global::Yuyue.UI.Shell.MainWindow.CanTearOutTab(isPinned: false, tabCount: 2, containsTab: true));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.CanTearOutTab(isPinned: true, tabCount: 2, containsTab: true));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.CanTearOutTab(isPinned: false, tabCount: 1, containsTab: true));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.CanTearOutTab(isPinned: false, tabCount: 3, containsTab: false));

        // Foreground window check accepts exact host HWND and hosted descendants (e.g. WebView2 child HWND),
        // while rejecting sibling/other overlapping windows or zero handles.
        IntPtr winA = new(0x1001);
        IntPtr winB = new(0x2002);
        IntPtr webViewChildOfB = new(0x2099);
        Assert.True(global::Yuyue.UI.Shell.MainWindow.IsWindowOrDescendantForeground(winB, winB, winB));
        Assert.True(global::Yuyue.UI.Shell.MainWindow.IsWindowOrDescendantForeground(winB, webViewChildOfB, winB));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.IsWindowOrDescendantForeground(winB, winA, winA));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.IsWindowOrDescendantForeground(IntPtr.Zero, winB, winB));
        Assert.False(global::Yuyue.UI.Shell.MainWindow.IsWindowOrDescendantForeground(winB, IntPtr.Zero, IntPtr.Zero));

        // ReaderPagerHost must never programmatically focus a WebView2 when its host window is in the background.
        Assert.True(global::Yuyue.Reader.ReaderPagerHost.ShouldFocusActiveWebView(
            disposed: false, hasView: true, hasXamlRoot: true,
            isHostWindowForeground: true, focusedElementIsTextInput: false, hasBlockingModalOrFlyout: false));
        Assert.False(global::Yuyue.Reader.ReaderPagerHost.ShouldFocusActiveWebView(
            disposed: false, hasView: true, hasXamlRoot: true,
            isHostWindowForeground: false, focusedElementIsTextInput: false, hasBlockingModalOrFlyout: false));
        Assert.False(global::Yuyue.Reader.ReaderPagerHost.ShouldFocusActiveWebView(
            disposed: false, hasView: true, hasXamlRoot: true,
            isHostWindowForeground: true, focusedElementIsTextInput: true, hasBlockingModalOrFlyout: false));
        Assert.False(global::Yuyue.Reader.ReaderPagerHost.ShouldFocusActiveWebView(
            disposed: false, hasView: true, hasXamlRoot: true,
            isHostWindowForeground: true, focusedElementIsTextInput: false, hasBlockingModalOrFlyout: true));
        Assert.False(global::Yuyue.Reader.ReaderPagerHost.ShouldFocusActiveWebView(
            disposed: true, hasView: true, hasXamlRoot: true,
            isHostWindowForeground: true, focusedElementIsTextInput: false, hasBlockingModalOrFlyout: false));

        // Navigation history stacks preserve exact LIFO order across fresh-window tab recreation.
        var src = new Stack<(uint Section, int Sentence)>();
        src.Push((1u, 10));
        src.Push((3u, 42));
        src.Push((5u, 7));
        var snapshot = global::Yuyue.UI.Reader.ReaderPaneView.CaptureNavigationStack(src);
        var restored = new Stack<(uint Section, int Sentence)>();
        global::Yuyue.UI.Reader.ReaderPaneView.RestoreNavigationStack(restored, snapshot);
        Assert.Equal((5u, 7), restored.Pop());
        Assert.Equal((3u, 42), restored.Pop());
        Assert.Equal((1u, 10), restored.Pop());
        Assert.Empty(restored);
    }

    [Fact]
    public void FileDropOverlayCopyAndBounds_AdaptToCollectionsLanguageAndSidebar()
    {
        bool prevEn = L10n.IsEnglish;
        bool prevHant = L10n.IsTraditional;
        try
        {
            L10n.IsEnglish = false;
            L10n.IsTraditional = false;

            var libDefault = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: null);
            Assert.Equal("松开即可导入书库", libDefault.Headline);
            Assert.Equal("放进「书架」· 书名、作者和封面从文件里读出来，之后都能改", libDefault.Subtitle);
            Assert.Equal("导入到语阅书库", libDefault.DragCaption);

            var colCopy = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: "随笔");
            Assert.Equal("松开即可导入「随笔」", colCopy.Headline);
            Assert.Equal("放进「随笔」· 书名、作者和封面从文件里读出来，之后都能改", colCopy.Subtitle);
            Assert.Equal("放进「随笔」", colCopy.DragCaption);

            var multiCopy = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: "随笔", fileCount: 3);
            Assert.Equal("松开即可导入这 3 个文件", multiCopy.Headline);
            Assert.Equal("放进「随笔」· 书名、作者和封面从文件里读出来，之后都能改", multiCopy.Subtitle);

            L10n.IsEnglish = true;
            var enCol = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: "Essays");
            Assert.Equal("Drop to import into \"Essays\"", enCol.Headline);
            Assert.Equal("Into \"Essays\" · Title, author, and cover are read from the file and can be edited later", enCol.Subtitle);
            Assert.Equal("Add to \"Essays\"", enCol.DragCaption);

            var enLib = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: null);
            Assert.Equal("Release to import to Library", enLib.Headline);
            Assert.Equal("Into Library · Title, author, and cover are read from the file and can be edited later", enLib.Subtitle);
            Assert.Equal("Import to Yuyue Library", enLib.DragCaption);

            L10n.IsEnglish = false;
            L10n.IsTraditional = true;
            var hantCol = global::Yuyue.UI.Shell.MainWindow.FormatFileDropHintCopy(collection: "随笔");
            Assert.Equal("放開即可匯入「随笔」", hantCol.Headline);
            Assert.Equal("放進「随笔」· 書名、作者和封面從檔案裡讀出來，之後都能改", hantCol.Subtitle);
            Assert.Equal("放進「随笔」", hantCol.DragCaption);

            // Bounds stay clear of the expanded/compact Library sidebar while filling non-Library tabs edge-to-edge.
            Assert.Equal((215.0, 1.0, 9.0), global::Yuyue.UI.Shell.MainWindow.ComputeDropOverlayBounds(leftInset: 214, hasCanvasTopLeftRadius: true));
            Assert.Equal((55.0, 1.0, 0.0), global::Yuyue.UI.Shell.MainWindow.ComputeDropOverlayBounds(leftInset: 54, hasCanvasTopLeftRadius: false));
            Assert.Equal((0.0, 0.0, 0.0), global::Yuyue.UI.Shell.MainWindow.ComputeDropOverlayBounds(leftInset: 0, hasCanvasTopLeftRadius: false));
        }
        finally
        {
            L10n.IsEnglish = prevEn;
            L10n.IsTraditional = prevHant;
        }
    }

    [Fact]
    public void FloatingBarBottomClearance_MatchesExpectedRules()
    {
        // Docked mode sits above a dedicated 28px StatusBar row.
        Assert.Equal(28.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveBaseBottomInset(isFloatingBottomBar: false, isFloatingBarPinned: false));
        Assert.Equal(12.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveMinBottomInset(isFloatingBottomBar: false, isFloatingBarPinned: false));

        // Floating mode reserves 80px base / 72px hard floor in both unpinned and pinned states so
        // the 48px+16px=64px capsule never collides with bottom-line footnotes even if bottom margin is 0.
        Assert.Equal(80.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveBaseBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: false));
        Assert.Equal(80.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveBaseBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: true));
        Assert.Equal(72.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveMinBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: false));
        Assert.Equal(72.0, global::Yuyue.UI.Reader.ReaderPaneView.ResolveMinBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: true));

        // Even with a user inset of 0 (-22px offset in Core), applying the floor keeps clearance >= 72px (> 64px capsule).
        var page = new PageGeometry(
            Paging: Paging.Snap,
            Margin: 48,
            Top: 28,
            Bottom: global::Yuyue.UI.Reader.ReaderPaneView.ResolveBaseBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: false),
            Columns: (byte)2,
            ReducedMotion: false);
        var zeroBottomInsets = new ReaderInsets(Left: null, Right: null, Top: 22, Bottom: 0, SplitSides: false, SplitVertical: true);
        var resolved = YuyueCoreMethods.ResolveReaderGeometry(page, zeroBottomInsets, 1280, 800, 0);
        double minBottom = global::Yuyue.UI.Reader.ReaderPaneView.ResolveMinBottomInset(isFloatingBottomBar: true, isFloatingBarPinned: false);
        double effectiveBottom = Math.Max(minBottom, resolved.Bottom);
        Assert.Equal(58.0, resolved.Bottom);
        Assert.Equal(72.0, effectiveBottom);
    }

    [Fact]
    public void BackdropDismiss_NeverMisclassifiesDialogCommandButtonsOrFallsBackToContent()
    {
        // Standard ContentDialog chrome parts belong to the dialog surface, never the outer scrim.
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("BackgroundElement"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("DialogSpace"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("CommandSpace"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("PrimaryButton"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("SecondaryButton"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("CloseButton"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("Button1Host"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("Button2Host"));
        Assert.True(YYChrome.IsDialogSurfaceTemplateName("CloseButtonHost"));

        // Scrim / outer container elements must NOT be treated as dialog surface.
        Assert.False(YYChrome.IsDialogSurfaceTemplateName("SmokeLayerBackground"));
        Assert.False(YYChrome.IsDialogSurfaceTemplateName("LayoutRoot"));
        Assert.False(YYChrome.IsDialogSurfaceTemplateName("Container"));
        Assert.False(YYChrome.IsDialogSurfaceTemplateName(null));
        Assert.False(YYChrome.IsDialogSurfaceTemplateName(""));

        // Standard ContentDialogs with Title or Primary/Secondary/Close buttons must never fall back
        // to ContentDialog.Content when BackgroundElement isn't realized yet (doing so puts the
        // Confirm button outside the hit rect and cancels edits on click).
        Assert.False(YYChrome.CanUseContentAsBackdropBounds(hasSurfaceOverride: false, hasDialogChromeButtonsOrTitle: true));
        Assert.False(YYChrome.CanUseContentAsBackdropBounds(hasSurfaceOverride: true, hasDialogChromeButtonsOrTitle: false));
        Assert.True(YYChrome.CanUseContentAsBackdropBounds(hasSurfaceOverride: false, hasDialogChromeButtonsOrTitle: false));
    }
}
