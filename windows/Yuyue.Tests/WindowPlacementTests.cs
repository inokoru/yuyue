using System.Text.Json;
using Xunit;
using Yuyue.Core;

namespace Yuyue.Tests;

public sealed class WindowPlacementTests
{
    private static readonly MonitorWorkArea Primary1080At100 =
        new(new ScreenRect(0, 0, 1920, 1040), Dpi: 96, IsPrimary: true);

    private static readonly MonitorWorkArea Primary1080At150 =
        new(new ScreenRect(0, 0, 1920, 1020), Dpi: 144, IsPrimary: true);

    private static readonly MonitorWorkArea LeftSecondary1080At100 =
        new(new ScreenRect(-1920, 0, 1920, 1040), Dpi: 96, IsPrimary: false);

    private static readonly MonitorWorkArea RightSecondary1080At100 =
        new(new ScreenRect(1920, 0, 1920, 1040), Dpi: 96, IsPrimary: false);

    [Fact]
    public void ReaderSplitScreen_RestoresNarrowWindowAndHonorsScaledMinimum()
    {
        var saved = new SavedWindowPlacement(X: 1420, Y: 60, WidthDip: 380, HeightDip: 600);
        var result = WindowPlacementMath.ResolveMainWindowBounds(saved, WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip, [Primary1080At100]);
        Assert.Equal(380, result.Bounds.Width);
        var small = new SavedWindowPlacement(X: null, Y: null, WidthDip: 260, HeightDip: 390);
        var scaled = WindowPlacementMath.ResolveMainWindowBounds(small, WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip, [Primary1080At150]);
        Assert.Equal(540, scaled.Bounds.Width);
        Assert.Equal(630, scaled.Bounds.Height);
    }

    [Fact]
    public void FirstLaunch_NoSavedPosition_CentersOnPrimaryAndCapsDefaultOnHiDpiLaptop()
    {
        var defaultSaved = new SavedWindowPlacement(
            X: null,
            Y: null,
            WidthDip: WindowPlacementMath.DefaultMainWidthDip,
            HeightDip: WindowPlacementMath.DefaultMainHeightDip);

        var res100 = WindowPlacementMath.ResolveMainWindowBounds(
            defaultSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);

        Assert.False(res100.UsedSavedPosition);
        Assert.False(res100.ShouldMaximize);
        Assert.Equal(new ScreenRect(340, 130, 1240, 780), res100.Bounds);

        // On a 1920x1080@150% laptop (1280x680 DIP work area), the default 1240x780 DIP
        // stays capped gently (90% width, 88% height) and centered.
        var res150 = WindowPlacementMath.ResolveMainWindowBounds(
            defaultSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At150]);

        Assert.False(res150.UsedSavedPosition);
        Assert.Equal(new ScreenRect(96, 61, 1728, 897), res150.Bounds);
    }

    [Fact]
    public void LegacyUpgrade_SavedSizeWithoutPosition_RespectsFullSizeAndMinBounds()
    {
        var largeLegacy = new SavedWindowPlacement(X: null, Y: null, WidthDip: 1800, HeightDip: 1000);
        var largeRes = WindowPlacementMath.ResolveMainWindowBounds(
            largeLegacy,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);

        Assert.Equal(new ScreenRect(60, 20, 1800, 1000), largeRes.Bounds);

        // User-chosen compact size between 900x600 and the old 980x660 floor must not bounce back up.
        var compactSaved = new SavedWindowPlacement(
            X: 120,
            Y: 90,
            WidthDip: 920,
            HeightDip: 620,
            PhysicalWidth: 920,
            PhysicalHeight: 620,
            SavedDpi: 96);
        var compactRes = WindowPlacementMath.ResolveMainWindowBounds(
            compactSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);

        Assert.True(compactRes.UsedSavedPosition);
        Assert.Equal(new ScreenRect(120, 90, 920, 620), compactRes.Bounds);
    }

    [Fact]
    public void Win11Snap_WithInvisibleDwmBorders_RestoresPixelPerfectWithoutShrinking()
    {
        // Win11 left-half snap on 1920x1040@100%: outer rect includes ~7px invisible DWM borders on L/R/B.
        var leftSnap = new SavedWindowPlacement(
            X: -7,
            Y: 0,
            WidthDip: 974,
            HeightDip: 1047,
            PhysicalWidth: 974,
            PhysicalHeight: 1047,
            SavedDpi: 96);

        var leftRes = WindowPlacementMath.ResolveMainWindowBounds(
            leftSnap,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);

        Assert.True(leftRes.UsedSavedPosition);
        Assert.Equal(new ScreenRect(-7, 0, 974, 1047), leftRes.Bounds);

        // Win11 right-half snap on 4K@150% (3840x2100 work area): outer rect includes ~11px invisible DWM borders.
        var primary4kAt150 = new MonitorWorkArea(new ScreenRect(0, 0, 3840, 2100), Dpi: 144, IsPrimary: true);
        var rightSnap = new SavedWindowPlacement(
            X: 1909,
            Y: 0,
            WidthDip: 1295,
            HeightDip: 1407,
            PhysicalWidth: 1942,
            PhysicalHeight: 2111,
            SavedDpi: 144);

        var rightRes = WindowPlacementMath.ResolveMainWindowBounds(
            rightSnap,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [primary4kAt150]);

        Assert.True(rightRes.UsedSavedPosition);
        Assert.Equal(new ScreenRect(1909, 0, 1942, 2111), rightRes.Bounds);
    }

    [Fact]
    public void MultiMonitor_NegativeLeftRightSecondaryAndMixedDpi_RestoreAccurately()
    {
        var primary1440At150 = new MonitorWorkArea(new ScreenRect(0, 0, 2560, 1380), Dpi: 144, IsPrimary: true);
        var rightAt100 = new MonitorWorkArea(new ScreenRect(2560, 0, 1920, 1040), Dpi: 96, IsPrimary: false);
        MonitorWorkArea[] monitors = [LeftSecondary1080At100, primary1440At150, rightAt100];

        // Left secondary monitor uses negative X coordinates.
        var leftSaved = new SavedWindowPlacement(
            X: -1720,
            Y: 90,
            WidthDip: 1180,
            HeightDip: 760,
            PhysicalWidth: 1180,
            PhysicalHeight: 760,
            SavedDpi: 96);
        var leftRes = WindowPlacementMath.ResolveMainWindowBounds(
            leftSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            monitors);

        Assert.True(leftRes.UsedSavedPosition);
        Assert.Equal(LeftSecondary1080At100, leftRes.TargetMonitor);
        Assert.Equal(new ScreenRect(-1720, 90, 1180, 760), leftRes.Bounds);

        // Maximized window saved on right secondary monitor restores normal rect on that monitor and maximizes there.
        var rightMaxSaved = new SavedWindowPlacement(
            X: 2700,
            Y: 100,
            WidthDip: 1100,
            HeightDip: 720,
            PhysicalWidth: 1100,
            PhysicalHeight: 720,
            SavedDpi: 96,
            IsMaximized: true);
        var rightRes = WindowPlacementMath.ResolveMainWindowBounds(
            rightMaxSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            monitors);

        Assert.True(rightRes.UsedSavedPosition);
        Assert.True(rightRes.ShouldMaximize);
        Assert.Equal(rightAt100, rightRes.TargetMonitor);
        Assert.Equal(new ScreenRect(2700, 100, 1100, 720), rightRes.Bounds);

        // If monitor DPI changed between sessions (150% -> 100%), recompute physical pixels from DIPs cleanly.
        var dpiChangedSaved = new SavedWindowPlacement(
            X: 200,
            Y: 80,
            WidthDip: 1100,
            HeightDip: 720,
            PhysicalWidth: 1650,
            PhysicalHeight: 1080,
            SavedDpi: 144);
        var dpiChangedRes = WindowPlacementMath.ResolveMainWindowBounds(
            dpiChangedSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);

        Assert.Equal(new ScreenRect(200, 80, 1100, 720), dpiChangedRes.Bounds);
    }

    [Fact]
    public void DisconnectedMonitor_UnreachableTitlebar_AndResolutionShrink_RecoverSafely()
    {
        // 1. Secondary monitor disconnected -> center cleanly on primary with primary DPI scaling.
        var disconnectedSaved = new SavedWindowPlacement(
            X: 2100,
            Y: 120,
            WidthDip: 1150,
            HeightDip: 740,
            PhysicalWidth: 1150,
            PhysicalHeight: 740,
            SavedDpi: 96,
            IsMaximized: true);
        var recovered = WindowPlacementMath.ResolveMainWindowBounds(
            disconnectedSaved,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At150]);

        Assert.False(recovered.UsedSavedPosition);
        Assert.True(recovered.ShouldMaximize);
        Assert.Equal(Primary1080At150, recovered.TargetMonitor);
        Assert.Equal(new ScreenRect(97, 0, 1725, 1020), recovered.Bounds);

        // 2. Titlebar above top edge -> pulled down inside work area.
        var topOff = new SavedWindowPlacement(200, -40, 1200, 760, 1200, 760, 96);
        var topRes = WindowPlacementMath.ResolveMainWindowBounds(
            topOff,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);
        Assert.Equal(0, topRes.Bounds.Y);

        // 3. Pushed mostly off right edge -> pulled back into monitor.
        var rightOff = new SavedWindowPlacement(1850, 100, 1200, 760, 1200, 760, 96);
        var rightOffRes = WindowPlacementMath.ResolveMainWindowBounds(
            rightOff,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);
        Assert.Equal(720, rightOffRes.Bounds.X);
        Assert.Equal(1920, rightOffRes.Bounds.Right);

        // 4. Resolution shrunk smaller than saved window -> shrinks cleanly to work area.
        var oversized = new SavedWindowPlacement(100, 50, 2200, 1200, 2200, 1200, 96);
        var shrunkRes = WindowPlacementMath.ResolveMainWindowBounds(
            oversized,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100]);
        Assert.Equal(new ScreenRect(0, 0, 1920, 1040), shrunkRes.Bounds);

        // 5. Window intentionally straddling two online monitors with visible titlebar is preserved verbatim.
        var straddle = new SavedWindowPlacement(1400, 100, 1200, 760, 1200, 760, 96);
        var straddleRes = WindowPlacementMath.ResolveMainWindowBounds(
            straddle,
            WindowPlacementMath.MinMainWidthDip,
            WindowPlacementMath.MinMainHeightDip,
            [Primary1080At100, RightSecondary1080At100]);
        Assert.Equal(new ScreenRect(1400, 100, 1200, 760), straddleRes.Bounds);
    }

    [Fact]
    public void UpdatePlacementForMaximizedMonitor_PreservesSameMonitorAndRelocatesOnMonitorSwitch()
    {
        MonitorWorkArea[] monitors = [Primary1080At100, RightSecondary1080At100];
        var current = new SavedWindowPlacement(
            X: 180,
            Y: 95,
            WidthDip: 1200,
            HeightDip: 760,
            PhysicalWidth: 1200,
            PhysicalHeight: 760,
            SavedDpi: 96,
            IsMaximized: false);

        // Maximizing on the same monitor preserves exact normal X/Y/size.
        var sameMon = WindowPlacementMath.UpdatePlacementForMaximizedMonitor(current, Primary1080At100, monitors);
        Assert.True(sameMon.IsMaximized);
        Assert.Equal(180, sameMon.X);
        Assert.Equal(95, sameMon.Y);
        Assert.Equal(1200, sameMon.PhysicalWidth);
        Assert.Equal(760, sameMon.PhysicalHeight);

        // Moving maximized window to secondary monitor (e.g. Win+Shift+Right) relocates normal rect there.
        var movedMon = WindowPlacementMath.UpdatePlacementForMaximizedMonitor(current, RightSecondary1080At100, monitors);
        Assert.True(movedMon.IsMaximized);
        Assert.Equal(1920 + (1920 - 1200) / 2, movedMon.X);
        Assert.Equal((1040 - 760) / 2, movedMon.Y);
        Assert.Equal(1200, movedMon.PhysicalWidth);
        Assert.Equal(760, movedMon.PhysicalHeight);
        Assert.Equal(96u, movedMon.SavedDpi);
    }

    [Fact]
    public void IsValidLiveWindowRect_RejectsMinimizedSentinelAndAcceptsNegativeMonitorCoords()
    {
        Assert.False(WindowPlacementMath.IsValidLiveWindowRect(new ScreenRect(-32000, -32000, 1240, 780)));
        Assert.False(WindowPlacementMath.IsValidLiveWindowRect(new ScreenRect(100, 100, 160, 40)));
        Assert.True(WindowPlacementMath.IsValidLiveWindowRect(new ScreenRect(-2560, 40, 1240, 780)));
        Assert.True(WindowPlacementMath.IsValidLiveWindowRect(new ScreenRect(-7, 0, 974, 1047)));
    }

    [Fact]
    public void ResolveCascadedBounds_OffsetsSecondaryWindowsAndNeverAutoMaximizes()
    {
        var primarySaved = new SavedWindowPlacement(120, 80, 1100, 720, 1100, 720, 96, IsMaximized: true);

        // Cascades +28 DIP from a restored anchor.
        var cascaded = WindowPlacementMath.ResolveCascadedBounds(
            anchorRestoredBounds: new ScreenRect(120, 80, 1100, 720),
            anchorMonitor: Primary1080At100,
            primaryPlacement: primarySaved,
            minWidthDip: WindowPlacementMath.MinMainWidthDip,
            minHeightDip: WindowPlacementMath.MinMainHeightDip,
            monitors: [Primary1080At100]);

        Assert.False(cascaded.ShouldMaximize);
        Assert.Equal(new ScreenRect(148, 108, 1100, 720), cascaded.Bounds);

        // Anchor flush against bottom-right nudges inward instead of overlapping identically.
        var cornerCascade = WindowPlacementMath.ResolveCascadedBounds(
            anchorRestoredBounds: new ScreenRect(820, 320, 1100, 720),
            anchorMonitor: Primary1080At100,
            primaryPlacement: primarySaved,
            minWidthDip: WindowPlacementMath.MinMainWidthDip,
            minHeightDip: WindowPlacementMath.MinMainHeightDip,
            monitors: [Primary1080At100]);

        Assert.False(cornerCascade.ShouldMaximize);
        Assert.Equal(new ScreenRect(792, 292, 1100, 720), cornerCascade.Bounds);

        // When anchor is maximized (no restored anchor rect), opens normal size cascaded on anchor's monitor.
        var fromMax = WindowPlacementMath.ResolveCascadedBounds(
            anchorRestoredBounds: null,
            anchorMonitor: RightSecondary1080At100,
            primaryPlacement: primarySaved,
            minWidthDip: WindowPlacementMath.MinMainWidthDip,
            minHeightDip: WindowPlacementMath.MinMainHeightDip,
            monitors: [Primary1080At100, RightSecondary1080At100]);

        Assert.False(fromMax.ShouldMaximize);
        Assert.Equal(RightSecondary1080At100, fromMax.TargetMonitor);
        Assert.Equal(1100, fromMax.Bounds.Width);
        Assert.Equal(720, fromMax.Bounds.Height);
        Assert.True(fromMax.Bounds.X >= RightSecondary1080At100.WorkArea.X);
        Assert.True(fromMax.Bounds.Right <= RightSecondary1080At100.WorkArea.Right);
    }

    [Fact]
    public void ResolveMiniPlayerPosition_RestoresDraggedLocationAndFallsBackToBottomRight()
    {
        // First open -> bottom-right with 20 DIP margin.
        var first = WindowPlacementMath.ResolveMiniPlayerPosition(
            savedX: null,
            savedY: null,
            widthPx: 390,
            heightPx: 154,
            currentScale: 1.0,
            monitors: [Primary1080At100]);

        Assert.False(first.UsedSavedPosition);
        Assert.Equal(1510, first.X);
        Assert.Equal(866, first.Y);

        // Saved position on secondary monitor restores directly.
        var onSecondary = WindowPlacementMath.ResolveMiniPlayerPosition(
            savedX: 2050,
            savedY: 140,
            widthPx: 390,
            heightPx: 154,
            currentScale: 1.0,
            monitors: [Primary1080At100, RightSecondary1080At100]);

        Assert.True(onSecondary.UsedSavedPosition);
        Assert.Equal(RightSecondary1080At100, onSecondary.TargetMonitor);
        Assert.Equal(2050, onSecondary.X);
        Assert.Equal(140, onSecondary.Y);

        // Disconnected secondary monitor falls back cleanly to primary bottom-right.
        var disconnected = WindowPlacementMath.ResolveMiniPlayerPosition(
            savedX: 2050,
            savedY: 140,
            widthPx: 390,
            heightPx: 154,
            currentScale: 1.0,
            monitors: [Primary1080At100]);

        Assert.False(disconnected.UsedSavedPosition);
        Assert.Equal(1510, disconnected.X);
        Assert.Equal(866, disconnected.Y);

        // Minimized sentinel coordinates are ignored.
        var sentinel = WindowPlacementMath.ResolveMiniPlayerPosition(
            savedX: -32000,
            savedY: -32000,
            widthPx: 390,
            heightPx: 154,
            currentScale: 1.0,
            monitors: [Primary1080At100]);

        Assert.False(sentinel.UsedSavedPosition);
        Assert.Equal(1510, sentinel.X);
        Assert.Equal(866, sentinel.Y);
    }

    [Fact]
    public void DevicePrefs_WindowPlacementJsonRoundTrip_IsBackwardCompatibleAndDiffGuarded()
    {
        // Legacy v0.2.5 prefs JSON without X/Y/Physical/Dpi/MiniPlayer fields deserializes cleanly.
        const string legacyJson = """{"MainWindowWidth":1360,"MainWindowHeight":840,"MainWindowMaximized":true}""";
        var legacy = JsonSerializer.Deserialize<DevicePrefs>(legacyJson);
        Assert.NotNull(legacy);
        Assert.Equal(1360, legacy!.MainWindowWidth);
        Assert.Equal(840, legacy.MainWindowHeight);
        Assert.True(legacy.MainWindowMaximized);
        Assert.Null(legacy.MainWindowX);
        Assert.Null(legacy.MainWindowY);
        Assert.Null(legacy.MainWindowPhysicalWidth);
        Assert.Null(legacy.MainWindowPhysicalHeight);
        Assert.Null(legacy.MainWindowDpi);
        Assert.Null(legacy.MiniPlayerX);
        Assert.Null(legacy.MiniPlayerY);

        var next = new SavedWindowPlacement(
            X: -1680,
            Y: 64,
            WidthDip: 1280,
            HeightDip: 820,
            PhysicalWidth: 1280,
            PhysicalHeight: 820,
            SavedDpi: 96,
            IsMaximized: false);

        Assert.True(WindowPlacementMath.ApplyMainWindowPlacement(legacy, next));
        Assert.False(WindowPlacementMath.ApplyMainWindowPlacement(legacy, next));

        legacy.MiniPlayerX = 2120;
        legacy.MiniPlayerY = 820;

        string roundTrippedJson = JsonSerializer.Serialize(legacy);
        var loaded = JsonSerializer.Deserialize<DevicePrefs>(roundTrippedJson);
        Assert.NotNull(loaded);
        Assert.Equal(next, WindowPlacementMath.ReadMainWindowPlacement(loaded!));
        Assert.Equal(2120, loaded!.MiniPlayerX);
        Assert.Equal(820, loaded.MiniPlayerY);
    }
}
