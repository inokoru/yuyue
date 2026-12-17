using Xunit;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class WebView2VirtualDesktopGuardTests
{
    private const nint WebView2GhostExStyle =
        WebView2VirtualDesktopGuard.WS_EX_LAYERED
        | WebView2VirtualDesktopGuard.WS_EX_NOACTIVATE
        | WebView2VirtualDesktopGuard.WS_EX_TOOLWINDOW
        | WebView2VirtualDesktopGuard.WS_EX_NOREDIRECTIONBITMAP;

    [Theory]
    [InlineData(2u, true, false, true, true)]   // DWM_CLOAKED_SHELL (virtual desktop switch)
    [InlineData(1u, true, false, true, true)]   // DWM_CLOAKED_APP
    [InlineData(4u, true, false, true, true)]   // DWM_CLOAKED_INHERITED
    [InlineData(0u, false, false, true, true)]  // Hidden to tray (IsWindowVisible == false)
    [InlineData(0u, true, true, true, true)]    // Minimized (IsIconic == true)
    [InlineData(0u, true, false, false, true)]  // IVirtualDesktopManager reports off current desktop
    [InlineData(0u, true, false, true, false)]  // Visible on current desktop (even if unfocused side-by-side)
    [InlineData(0u, true, false, null, false)]  // Visible, uncloaked, IVirtualDesktopManager unavailable
    public void IsHostWindowOccluded_ClassifiesShellCloakHideMinimizeAndVisibleStates(
        uint dwmCloaked,
        bool isVisible,
        bool isMinimized,
        bool? onCurrentVirtualDesktop,
        bool expectedOccluded)
    {
        bool actual = WebView2VirtualDesktopGuard.IsHostWindowOccluded(
            dwmCloaked,
            isVisible,
            isMinimized,
            onCurrentVirtualDesktop);

        Assert.Equal(expectedOccluded, actual);
    }

    [Fact]
    public void IsGhostWebView2Window_MatchesReportedVirtualDesktopSurrogateSignature()
    {
        // Exact signature from Yuyue #185 & MicrosoftEdge/WebView2Feedback#5668:
        // Chrome_WidgetWin_1, IsWindowVisible=TRUE, exStyle=0x08280080, LWA_ALPHA alpha=0
        Assert.Equal((nint)0x08280080, WebView2GhostExStyle);

        Assert.True(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: true,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 0));

        Assert.True(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_0",
            isVisible: true,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 0));
    }

    [Fact]
    public void IsGhostWebView2Window_IgnoresVisiblePopupsAndStandardWindows()
    {
        // Visible layered popup (alpha > 0) must never be made click-through.
        Assert.False(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: true,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 255));

        Assert.False(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: true,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 1));

        // Hidden window cannot absorb clicks.
        Assert.False(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: false,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 0));

        // Non-surrogate Chrome window (e.g. DevTools / normal window without TOOLWINDOW + NOACTIVATE).
        Assert.False(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: true,
            exStyle: WebView2VirtualDesktopGuard.WS_EX_LAYERED,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 0));

        // Unrelated window class.
        Assert.False(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "WinUIDesktopWin32WindowClass",
            isVisible: true,
            exStyle: WebView2GhostExStyle,
            hasLayeredAttributes: true,
            layeredFlags: WebView2VirtualDesktopGuard.LWA_ALPHA,
            layeredAlpha: 0));
    }

    [Fact]
    public void IsGhostWebView2Window_MatchesDCompOnlySurrogateWithoutGdiAlpha()
    {
        // DirectComposition surrogate without GDI SetLayeredWindowAttributes call
        Assert.True(WebView2VirtualDesktopGuard.IsGhostWebView2Window(
            className: "Chrome_WidgetWin_1",
            isVisible: true,
            exStyle: WebView2VirtualDesktopGuard.WS_EX_NOACTIVATE
                     | WebView2VirtualDesktopGuard.WS_EX_TOOLWINDOW
                     | WebView2VirtualDesktopGuard.WS_EX_NOREDIRECTIONBITMAP,
            hasLayeredAttributes: false,
            layeredFlags: 0,
            layeredAlpha: 255));
    }

    [Fact]
    public void ShouldShieldGhostWindow_RespectsVisibleHostCoverageAcrossSingleMultiWindowAndMultiMonitor()
    {
        var ghost = new ScreenRect(0, 40, 1920, 1040);

        // Switched to empty virtual desktop (no visible host windows): must shield.
        Assert.True(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(ghost, []));

        // Single visible MainWindow covering ghost: do NOT shield.
        var mainHost = new ScreenRect(0, 0, 1920, 1080);
        Assert.False(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(ghost, [mainHost]));

        // Small tolerance (e.g. Win11 DWM border rounding): still covered.
        var slightlyTighterHost = new ScreenRect(4, 44, 1912, 1032);
        Assert.False(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(ghost, [slightlyTighterHost], tolerancePx: 8));

        // Multi-window across desktops: Window 1 (maximized on Desktop 1, cloaked) leaves a full-screen ghost,
        // while Window 2 (half-screen on Desktop 2, visible) does NOT cover Window 1's ghost -> must shield!
        var smallerWindowOnDesktop2 = new ScreenRect(100, 100, 960, 720);
        Assert.True(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(ghost, [smallerWindowOnDesktop2]));

        // Window 2's own WebView2 inside Window 2 is covered -> stays unshielded!
        var window2WebView = new ScreenRect(108, 140, 944, 672);
        Assert.False(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(window2WebView, [smallerWindowOnDesktop2]));

        // Multi-monitor negative coordinates (secondary monitor left of primary).
        var leftMonitorHost = new ScreenRect(-1928, -8, 1936, 1096);
        var leftMonitorGhost = new ScreenRect(-1920, 40, 1920, 1040);
        Assert.False(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(leftMonitorGhost, [leftMonitorHost]));

        // Zero-size helper window does not need shielding.
        Assert.False(WebView2VirtualDesktopGuard.ShouldShieldGhostWindow(new ScreenRect(0, 0, 0, 0), []));
    }

    [Fact]
    public void ComputeNextExStyle_TogglesTransparentBitSafelyWithoutClobberingForeignFlags()
    {
        // Adding shield sets WS_EX_TRANSPARENT while preserving every existing flag.
        nint shielded = WebView2VirtualDesktopGuard.ComputeNextExStyle(
            WebView2GhostExStyle,
            shouldShield: true,
            wasShieldedByUs: false);
        Assert.Equal(WebView2GhostExStyle | WebView2VirtualDesktopGuard.WS_EX_TRANSPARENT, shielded);

        // Removing shield we added restores exact original style.
        nint restored = WebView2VirtualDesktopGuard.ComputeNextExStyle(
            shielded,
            shouldShield: false,
            wasShieldedByUs: true);
        Assert.Equal(WebView2GhostExStyle, restored);

        // If Chromium/OS already had WS_EX_TRANSPARENT before us, do not clear it when unshielding.
        nint alreadyTransparent = WebView2GhostExStyle | WebView2VirtualDesktopGuard.WS_EX_TRANSPARENT;
        nint untouched = WebView2VirtualDesktopGuard.ComputeNextExStyle(
            alreadyTransparent,
            shouldShield: false,
            wasShieldedByUs: false);
        Assert.Equal(alreadyTransparent, untouched);
    }

    [Theory]
    [InlineData(true, true, false, false, true)]    // Active visible tab + visible host -> active slot visible
    [InlineData(false, true, false, false, true)]   // Active visible tab + visible host -> preloaded slot visible
    [InlineData(true, false, false, false, true)]   // Initialized current slot before first section -> visible
    [InlineData(false, false, false, false, false)] // Empty idle neighbor slot -> collapsed
    [InlineData(true, true, true, false, false)]    // Host window cloaked/hidden -> active slot collapsed
    [InlineData(false, true, true, false, false)]   // Host window cloaked/hidden -> preloaded slots collapsed
    [InlineData(true, true, false, true, false)]    // Switched to another tab (e.g. Library) -> collapsed
    [InlineData(false, true, false, true, false)]   // Switched to another tab -> preloaded slots collapsed
    [InlineData(true, true, true, true, false)]     // Both hidden -> collapsed
    public void ReaderPagerHost_ShouldSlotBeVisible_CollapsesAllSlotsWhenHostOrTabHidden(
        bool isCurrent,
        bool hasSection,
        bool hostWindowHidden,
        bool tabHidden,
        bool expectedVisible)
    {
        bool actual = ReaderPagerHost.ShouldSlotBeVisible(
            isCurrent,
            hasSection,
            hostWindowHidden,
            tabHidden);

        Assert.Equal(expectedVisible, actual);
    }
}
