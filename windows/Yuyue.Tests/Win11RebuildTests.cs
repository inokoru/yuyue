using Xunit;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Settings;

namespace Yuyue.Tests;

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
            Assert.True(lib.Prefs.UseWarmMica);

            // Mutate & persist including SavedTabEntry with SplitBookId
            lib.Prefs.OpenBookInTab = false;
            lib.Prefs.CloseWindowBehavior = "always_tray";
            lib.Prefs.ShelfSingleClickOpen = true;
            lib.Prefs.ShelfViewMode = "list";
            lib.Prefs.LastShelfSection = "podcasts";
            lib.Prefs.ReaderSpaceAction = "listen";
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
        Assert.False(reloaded.Prefs.UseWarmMica);
        Assert.True(reloaded.Prefs.NavPaneCompact);
        Assert.Equal(2, reloaded.Prefs.LastOpenTabs.Count);
        Assert.Equal("book-a", reloaded.Prefs.LastOpenTabs[0].BookId);
        Assert.Equal("book-b", reloaded.Prefs.LastOpenTabs[0].SplitBookId);
        Assert.Equal("pdf", reloaded.Prefs.LastOpenTabs[1].Kind);
    }

    [Fact]
    public void ThemeHelper_ResolvesAll4OrientalTintsPlusWindowsSystemBlue()
    {
        Assert.Equal(5, ThemeHelper.AllTints.Count);
        Assert.Equal("camel", ThemeHelper.ResolveTint("camel").Id);
        Assert.Equal("sage", ThemeHelper.ResolveTint("sage").Id);
        Assert.Equal("mist", ThemeHelper.ResolveTint("mist").Id);
        Assert.Equal("blush", ThemeHelper.ResolveTint("blush").Id);
        Assert.Equal("winblue", ThemeHelper.ResolveTint("winblue").Id);
        Assert.Equal("camel", ThemeHelper.ResolveTint("unknown-id").Id);

        using var lib = new LibraryService(_tempDir);
        lib.Prefs.TintId = "winblue";
        Assert.Equal("winblue", lib.Prefs.Tint.Id);
    }

    [Fact]
    public void SettingsSearchIndex_MatchesChineseAndEnglishQueriesAcrossDomains()
    {
        Assert.Contains(SettingsSearchIndex.Search("托盘"), e => e.PageId == "general");
        Assert.Contains(SettingsSearchIndex.Search("mica"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("系统蓝"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("界面字体"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("文字大小"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("ui font"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("text size"), e => e.PageId == "appearance");
        Assert.Contains(SettingsSearchIndex.Search("空格"), e => e.PageId == "general");
        Assert.Contains(SettingsSearchIndex.Search("webdav"), e => e.PageId == "sync");
        Assert.Contains(SettingsSearchIndex.Search("obsidian"), e => e.PageId == "export");
        Assert.Contains(SettingsSearchIndex.Search("kokoro"), e => e.PageId == "listening");
        Assert.Contains(SettingsSearchIndex.Search("deepseek"), e => e.PageId == "companion");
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
}
