using System;
using System.Collections.Generic;

namespace Yuyue.Core;

/// <summary>
/// Physical screen pixel rectangle in Win32 virtual desktop coordinates.
/// Supports negative X/Y origins for secondary monitors positioned left of or above the primary monitor.
/// </summary>
public readonly record struct ScreenRect(int X, int Y, int Width, int Height)
{
    public int Right => X + Width;
    public int Bottom => Y + Height;
    public int CenterX => X + Width / 2;
    public int CenterY => Y + Height / 2;

    public bool IsValid => Width > 0 && Height > 0;

    public bool Contains(int px, int py) =>
        px >= X && px < Right && py >= Y && py < Bottom;
}

/// <summary>
/// Online display work area (excluding taskbar) paired with its effective DPI and primary flag.
/// </summary>
public readonly record struct MonitorWorkArea(ScreenRect WorkArea, uint Dpi = 96, bool IsPrimary = false)
{
    public double Scale => Dpi >= 96 ? Dpi / 96.0 : 1.0;
}

/// <summary>
/// Persisted main-window placement snapshot (normal/restored geometry plus maximized state).
/// </summary>
public readonly record struct SavedWindowPlacement(
    int? X,
    int? Y,
    int WidthDip,
    int HeightDip,
    int? PhysicalWidth = null,
    int? PhysicalHeight = null,
    uint? SavedDpi = null,
    bool IsMaximized = false);

/// <summary>
/// Resolved physical outer-window bounds ready to pass to <c>AppWindow.MoveAndResize</c>
/// along with the target monitor and whether to maximize after positioning.
/// </summary>
public readonly record struct ResolvedWindowBounds(
    ScreenRect Bounds,
    MonitorWorkArea TargetMonitor,
    bool ShouldMaximize,
    bool UsedSavedPosition);

/// <summary>
/// Resolved physical origin for <c>MiniPlayerWindow</c> along with its target monitor.
/// </summary>
public readonly record struct ResolvedMiniPlayerPlacement(
    int X,
    int Y,
    MonitorWorkArea TargetMonitor,
    bool UsedSavedPosition);

/// <summary>
/// Pure multi-monitor, mixed-DPI window placement math for Windows 11 shell windows and mini player.
/// </summary>
public static class WindowPlacementMath
{
    public const int DefaultMainWidthDip = 1240;
    public const int DefaultMainHeightDip = 780;
    public const int MinMainWidthDip = 900;
    public const int MinMainHeightDip = 600;
    public const int DefaultCascadeStepDip = 28;
    public const int DefaultMiniPlayerMarginDip = 20;

    /// <summary>
    /// Guard threshold rejecting Windows' iconic/minimized sentinel coordinates (<c>-32000, -32000</c>)
    /// while still permitting wide multi-monitor setups extending left of or above the primary display.
    /// </summary>
    public const int MinimizedSentinelThreshold = -16000;

    private static readonly MonitorWorkArea FallbackMonitor =
        new(new ScreenRect(0, 0, 1920, 1040), Dpi: 96, IsPrimary: true);

    public static bool IsValidScreenOrigin(int x, int y) =>
        x > MinimizedSentinelThreshold && y > MinimizedSentinelThreshold;

    public static bool IsValidLiveWindowRect(ScreenRect rect) =>
        rect.Width > 200
        && rect.Height > 200
        && IsValidScreenOrigin(rect.X, rect.Y);

    public static SavedWindowPlacement ReadMainWindowPlacement(DevicePrefs prefs) =>
        new(
            X: prefs.MainWindowX,
            Y: prefs.MainWindowY,
            WidthDip: prefs.MainWindowWidth,
            HeightDip: prefs.MainWindowHeight,
            PhysicalWidth: prefs.MainWindowPhysicalWidth,
            PhysicalHeight: prefs.MainWindowPhysicalHeight,
            SavedDpi: prefs.MainWindowDpi,
            IsMaximized: prefs.MainWindowMaximized);

    public static bool ApplyMainWindowPlacement(DevicePrefs prefs, SavedWindowPlacement next)
    {
        bool changed = prefs.MainWindowX != next.X
            || prefs.MainWindowY != next.Y
            || prefs.MainWindowWidth != next.WidthDip
            || prefs.MainWindowHeight != next.HeightDip
            || prefs.MainWindowPhysicalWidth != next.PhysicalWidth
            || prefs.MainWindowPhysicalHeight != next.PhysicalHeight
            || prefs.MainWindowDpi != next.SavedDpi
            || prefs.MainWindowMaximized != next.IsMaximized;

        if (!changed) return false;

        prefs.MainWindowX = next.X;
        prefs.MainWindowY = next.Y;
        prefs.MainWindowWidth = next.WidthDip;
        prefs.MainWindowHeight = next.HeightDip;
        prefs.MainWindowPhysicalWidth = next.PhysicalWidth;
        prefs.MainWindowPhysicalHeight = next.PhysicalHeight;
        prefs.MainWindowDpi = next.SavedDpi;
        prefs.MainWindowMaximized = next.IsMaximized;
        return true;
    }

    public static MonitorWorkArea FindPrimaryMonitor(IReadOnlyList<MonitorWorkArea>? monitors)
    {
        if (monitors is not null)
        {
            for (int i = 0; i < monitors.Count; i++)
            {
                if (monitors[i].IsPrimary && monitors[i].WorkArea.IsValid)
                    return monitors[i];
            }
            for (int i = 0; i < monitors.Count; i++)
            {
                if (monitors[i].WorkArea.IsValid)
                    return monitors[i];
            }
        }
        return FallbackMonitor;
    }

    public static ScreenRect Intersect(ScreenRect a, ScreenRect b)
    {
        int x0 = Math.Max(a.X, b.X);
        int y0 = Math.Max(a.Y, b.Y);
        int x1 = Math.Min(a.Right, b.Right);
        int y1 = Math.Min(a.Bottom, b.Bottom);
        return x1 > x0 && y1 > y0
            ? new ScreenRect(x0, y0, x1 - x0, y1 - y0)
            : default;
    }

    public static MonitorWorkArea? FindBestMonitorByOverlap(ScreenRect rect, IReadOnlyList<MonitorWorkArea>? monitors)
    {
        if (!rect.IsValid || monitors is null || monitors.Count == 0)
            return null;

        long bestArea = 0;
        MonitorWorkArea? best = null;
        for (int i = 0; i < monitors.Count; i++)
        {
            var m = monitors[i];
            if (!m.WorkArea.IsValid) continue;
            var inter = Intersect(rect, m.WorkArea);
            if (!inter.IsValid) continue;
            long area = (long)inter.Width * inter.Height;
            if (area > bestArea)
            {
                bestArea = area;
                best = m;
            }
        }
        return best;
    }

    public static int ComputeEffectiveMinDip(int minDip, double scale, int workAreaExtentPx, int floorDip)
    {
        if (minDip <= 0) return 0;
        double safeScale = scale > 0.25 ? scale : 1.0;
        int maxWorkDip = Math.Max(floorDip, (int)Math.Floor(workAreaExtentPx / safeScale));
        return Math.Min(minDip, maxWorkDip);
    }

    /// <summary>
    /// Resolves the initial physical bounds for the primary <c>MainWindow</c>.
    /// Preserves exact user-placed coordinates (including Win11 Aero Snap invisible borders and
    /// negative secondary-monitor coordinates) when comfortably visible, and cleanly recovers onto
    /// the primary display if the saved monitor was disconnected or the titlebar became unreachable.
    /// </summary>
    public static ResolvedWindowBounds ResolveMainWindowBounds(
        SavedWindowPlacement saved,
        int minWidthDip,
        int minHeightDip,
        IReadOnlyList<MonitorWorkArea>? monitors)
    {
        var primary = FindPrimaryMonitor(monitors);
        int requestedWDip = saved.WidthDip > 0 ? saved.WidthDip : DefaultMainWidthDip;
        int requestedHDip = saved.HeightDip > 0 ? saved.HeightDip : DefaultMainHeightDip;

        bool hasSavedPos = saved.X is int sx && saved.Y is int sy && IsValidScreenOrigin(sx, sy);
        if (!hasSavedPos)
        {
            var area = primary.WorkArea;
            double scale = primary.Scale;
            int minW = ComputeMinPhysicalSize(minWidthDip, scale, area.Width);
            int minH = ComputeMinPhysicalSize(minHeightDip, scale, area.Height);

            bool isDefaultSize = requestedWDip == DefaultMainWidthDip && requestedHDip == DefaultMainHeightDip;
            int maxW = isDefaultSize ? Math.Max(minW, (int)(area.Width * 0.90)) : area.Width;
            int maxH = isDefaultSize ? Math.Max(minH, (int)(area.Height * 0.88)) : area.Height;

            int w = Math.Clamp((int)Math.Round(requestedWDip * scale), minW, Math.Min(area.Width, maxW));
            int h = Math.Clamp((int)Math.Round(requestedHDip * scale), minH, Math.Min(area.Height, maxH));
            int cx = area.X + Math.Max(0, (area.Width - w) / 2);
            int cy = area.Y + Math.Max(0, (area.Height - h) / 2);
            return new ResolvedWindowBounds(new ScreenRect(cx, cy, w, h), primary, saved.IsMaximized, UsedSavedPosition: false);
        }

        int savedX = saved.X!.Value;
        int savedY = saved.Y!.Value;
        int probeW = saved.PhysicalWidth is int spw && spw > 200
            ? spw
            : Math.Max(320, (int)Math.Round(requestedWDip * primary.Scale));
        int probeH = saved.PhysicalHeight is int sph && sph > 200
            ? sph
            : Math.Max(240, (int)Math.Round(requestedHDip * primary.Scale));
        var matched = FindBestMonitorByOverlap(new ScreenRect(savedX, savedY, probeW, probeH), monitors);

        // Saved monitor is disconnected or completely off-screen -> recover cleanly centered on primary monitor.
        if (matched is null)
        {
            var area = primary.WorkArea;
            double scale = primary.Scale;
            int minW = ComputeMinPhysicalSize(minWidthDip, scale, area.Width);
            int minH = ComputeMinPhysicalSize(minHeightDip, scale, area.Height);
            int w = Math.Clamp((int)Math.Round(requestedWDip * scale), minW, area.Width);
            int h = Math.Clamp((int)Math.Round(requestedHDip * scale), minH, area.Height);
            int cx = area.X + Math.Max(0, (area.Width - w) / 2);
            int cy = area.Y + Math.Max(0, (area.Height - h) / 2);
            return new ResolvedWindowBounds(new ScreenRect(cx, cy, w, h), primary, saved.IsMaximized, UsedSavedPosition: false);
        }

        var target = matched.Value;
        var targetArea = target.WorkArea;
        double targetScale = target.Scale;
        // Win10/11 overlapped windows include ~7-8 DIP invisible DWM resize borders on left, right, and bottom.
        int framePad = (int)Math.Round(10 * targetScale);
        int targetMinW = ComputeMinPhysicalSize(minWidthDip, targetScale, targetArea.Width);
        int targetMinH = ComputeMinPhysicalSize(minHeightDip, targetScale, targetArea.Height);

        bool dpiMatched = saved.SavedDpi is uint sDpi && sDpi == target.Dpi;
        bool dpiChanged = saved.SavedDpi is uint prevDpi && prevDpi >= 96 && prevDpi != target.Dpi;

        int resolvedW;
        int resolvedH;
        if (dpiMatched && saved.PhysicalWidth is int savedPw && savedPw > 200 && saved.PhysicalHeight is int savedPh && savedPh > 200)
        {
            resolvedW = savedPw;
            resolvedH = savedPh;
        }
        else
        {
            resolvedW = (int)Math.Round(requestedWDip * targetScale);
            resolvedH = (int)Math.Round(requestedHDip * targetScale);
        }

        bool shrunk = false;
        if (resolvedW > targetArea.Width + framePad * 2)
        {
            resolvedW = targetArea.Width;
            shrunk = true;
        }
        if (resolvedH > targetArea.Height + framePad)
        {
            resolvedH = targetArea.Height;
            shrunk = true;
        }
        if (resolvedW < targetMinW) resolvedW = targetMinW;
        if (resolvedH < targetMinH) resolvedH = targetMinH;

        var candidate = new ScreenRect(savedX, savedY, resolvedW, resolvedH);
        bool overflowAfterDpiChange = dpiChanged && (
            candidate.X < targetArea.X - framePad
            || candidate.Y < targetArea.Y
            || candidate.Right > targetArea.Right + framePad
            || candidate.Bottom > targetArea.Bottom + framePad);

        if (!shrunk
            && !overflowAfterDpiChange
            && IsRestoredPlacementComfortablyVisible(candidate, monitors, targetScale))
        {
            return new ResolvedWindowBounds(candidate, target, saved.IsMaximized, UsedSavedPosition: true);
        }

        int clampedW = Math.Clamp(resolvedW, targetMinW, targetArea.Width);
        int clampedH = Math.Clamp(resolvedH, targetMinH, targetArea.Height);
        int clampedX = Math.Clamp(savedX, targetArea.X, Math.Max(targetArea.X, targetArea.Right - clampedW));
        int clampedY = Math.Clamp(savedY, targetArea.Y, Math.Max(targetArea.Y, targetArea.Bottom - clampedH));
        return new ResolvedWindowBounds(
            new ScreenRect(clampedX, clampedY, clampedW, clampedH),
            target,
            saved.IsMaximized,
            UsedSavedPosition: true);
    }

    /// <summary>
    /// Updates a saved placement when the window is maximized.
    /// If the saved normal bounds already reside on <paramref name="currentMonitor"/>, preserves them
    /// verbatim; if the user moved a maximized window to another monitor (e.g. via <c>Win+Shift+Arrow</c>),
    /// relocates the normal bounds centered on the new monitor so next launch maximizes on that monitor.
    /// </summary>
    public static SavedWindowPlacement UpdatePlacementForMaximizedMonitor(
        SavedWindowPlacement current,
        MonitorWorkArea currentMonitor,
        IReadOnlyList<MonitorWorkArea>? monitors,
        int minWidthDip = MinMainWidthDip,
        int minHeightDip = MinMainHeightDip)
    {
        int requestedWDip = current.WidthDip > 0 ? current.WidthDip : DefaultMainWidthDip;
        int requestedHDip = current.HeightDip > 0 ? current.HeightDip : DefaultMainHeightDip;

        if (current.X is int sx && current.Y is int sy && IsValidScreenOrigin(sx, sy))
        {
            int probeW = current.PhysicalWidth is int spw && spw > 200
                ? spw
                : Math.Max(320, (int)Math.Round(requestedWDip * currentMonitor.Scale));
            int probeH = current.PhysicalHeight is int sph && sph > 200
                ? sph
                : Math.Max(240, (int)Math.Round(requestedHDip * currentMonitor.Scale));
            var best = FindBestMonitorByOverlap(new ScreenRect(sx, sy, probeW, probeH), monitors);
            if (best is MonitorWorkArea existingMon && existingMon.WorkArea == currentMonitor.WorkArea)
            {
                return current with { IsMaximized = true };
            }
        }

        var area = currentMonitor.WorkArea;
        double scale = currentMonitor.Scale;
        int minW = ComputeMinPhysicalSize(minWidthDip, scale, area.Width);
        int minH = ComputeMinPhysicalSize(minHeightDip, scale, area.Height);
        int w = Math.Clamp((int)Math.Round(requestedWDip * scale), minW, area.Width);
        int h = Math.Clamp((int)Math.Round(requestedHDip * scale), minH, area.Height);
        int cx = area.X + Math.Max(0, (area.Width - w) / 2);
        int cy = area.Y + Math.Max(0, (area.Height - h) / 2);
        int finalWDip = Math.Max(320, (int)Math.Round(w / scale));
        int finalHDip = Math.Max(240, (int)Math.Round(h / scale));

        return new SavedWindowPlacement(
            X: cx,
            Y: cy,
            WidthDip: finalWDip,
            HeightDip: finalHDip,
            PhysicalWidth: w,
            PhysicalHeight: h,
            SavedDpi: currentMonitor.Dpi,
            IsMaximized: true);
    }

    /// <summary>
    /// Resolves bounds for a secondary / torn-out <c>MainWindow</c>, cascading gently from the anchor
    /// window without ever auto-maximizing or clobbering the primary window's saved placement.
    /// </summary>
    public static ResolvedWindowBounds ResolveCascadedBounds(
        ScreenRect? anchorRestoredBounds,
        MonitorWorkArea? anchorMonitor,
        SavedWindowPlacement primaryPlacement,
        int minWidthDip,
        int minHeightDip,
        IReadOnlyList<MonitorWorkArea>? monitors,
        int cascadeStepDip = DefaultCascadeStepDip)
    {
        MonitorWorkArea target;
        if (anchorRestoredBounds is { IsValid: true } anchorRect)
            target = FindBestMonitorByOverlap(anchorRect, monitors) ?? anchorMonitor ?? FindPrimaryMonitor(monitors);
        else if (anchorMonitor is { WorkArea.IsValid: true } explicitMonitor)
            target = explicitMonitor;
        else
            target = ResolveMainWindowBounds(primaryPlacement, minWidthDip, minHeightDip, monitors).TargetMonitor;

        var area = target.WorkArea;
        double scale = target.Scale;
        int minW = ComputeMinPhysicalSize(minWidthDip, scale, area.Width);
        int minH = ComputeMinPhysicalSize(minHeightDip, scale, area.Height);
        int step = Math.Max(16, (int)Math.Round(cascadeStepDip * scale));

        int w;
        int h;
        int x;
        int y;

        if (anchorRestoredBounds is { IsValid: true } ab)
        {
            w = Math.Clamp(ab.Width, minW, area.Width);
            h = Math.Clamp(ab.Height, minH, area.Height);
            x = ab.X + step;
            y = ab.Y + step;

            if (x + w > area.Right)
                x = Math.Max(area.X, area.Right - w);
            if (y + h > area.Bottom)
                y = Math.Max(area.Y, area.Bottom - h);
            if (x < area.X) x = area.X;
            if (y < area.Y) y = area.Y;

            // If clamping pushed us directly on top of the anchor (e.g. near bottom-right corner),
            // nudge back toward top-left when room exists so both windows remain visibly distinct.
            if (x == ab.X && y == ab.Y)
            {
                int altX = Math.Max(area.X, ab.X - step);
                int altY = Math.Max(area.Y, ab.Y - step);
                x = altX;
                y = altY;
            }
        }
        else
        {
            int reqW = primaryPlacement.WidthDip > 0 ? primaryPlacement.WidthDip : DefaultMainWidthDip;
            int reqH = primaryPlacement.HeightDip > 0 ? primaryPlacement.HeightDip : DefaultMainHeightDip;
            w = Math.Clamp((int)Math.Round(reqW * scale), minW, area.Width);
            h = Math.Clamp((int)Math.Round(reqH * scale), minH, area.Height);
            int cx = area.X + Math.Max(0, (area.Width - w) / 2);
            int cy = area.Y + Math.Max(0, (area.Height - h) / 2);
            x = Math.Clamp(cx + step, area.X, Math.Max(area.X, area.Right - w));
            y = Math.Clamp(cy + step, area.Y, Math.Max(area.Y, area.Bottom - h));
        }

        return new ResolvedWindowBounds(
            new ScreenRect(x, y, w, h),
            target,
            ShouldMaximize: false,
            UsedSavedPosition: anchorRestoredBounds is { IsValid: true });
    }

    /// <summary>
    /// Resolves the initial screen position for <c>MiniPlayerWindow</c>: restores the last dragged
    /// location clamped inside its online monitor, or falls back to the primary monitor's bottom-right corner.
    /// </summary>
    public static ResolvedMiniPlayerPlacement ResolveMiniPlayerPosition(
        int? savedX,
        int? savedY,
        int widthPx,
        int heightPx,
        double currentScale,
        IReadOnlyList<MonitorWorkArea>? monitors,
        int defaultMarginDip = DefaultMiniPlayerMarginDip)
    {
        var primary = FindPrimaryMonitor(monitors);
        double safeCurrentScale = currentScale > 0.25 ? currentScale : primary.Scale;
        int safeW = Math.Max(120, widthPx);
        int safeH = Math.Max(60, heightPx);

        if (savedX is int sx && savedY is int sy && IsValidScreenOrigin(sx, sy))
        {
            var matched = FindBestMonitorByOverlap(new ScreenRect(sx, sy, safeW, safeH), monitors);
            if (matched is MonitorWorkArea target)
            {
                double ratio = target.Scale / safeCurrentScale;
                int estW = Math.Max(120, (int)Math.Round(safeW * ratio));
                int estH = Math.Max(60, (int)Math.Round(safeH * ratio));
                int minX = target.WorkArea.X;
                int maxX = Math.Max(minX, target.WorkArea.Right - estW);
                int minY = target.WorkArea.Y;
                int maxY = Math.Max(minY, target.WorkArea.Bottom - estH);
                return new ResolvedMiniPlayerPlacement(
                    Math.Clamp(sx, minX, maxX),
                    Math.Clamp(sy, minY, maxY),
                    target,
                    UsedSavedPosition: true);
            }
        }

        double primaryRatio = primary.Scale / safeCurrentScale;
        int fallbackW = Math.Max(120, (int)Math.Round(safeW * primaryRatio));
        int fallbackH = Math.Max(60, (int)Math.Round(safeH * primaryRatio));
        int margin = (int)Math.Round(defaultMarginDip * primary.Scale);
        int fx = Math.Max(primary.WorkArea.X, primary.WorkArea.Right - fallbackW - margin);
        int fy = Math.Max(primary.WorkArea.Y, primary.WorkArea.Bottom - fallbackH - margin);
        return new ResolvedMiniPlayerPlacement(fx, fy, primary, UsedSavedPosition: false);
    }

    internal static bool IsRestoredPlacementComfortablyVisible(
        ScreenRect rect,
        IReadOnlyList<MonitorWorkArea>? monitors,
        double scale)
    {
        if (!rect.IsValid || monitors is null || monitors.Count == 0)
            return false;

        double safeScale = scale > 0.25 ? scale : 1.0;
        int titleBarH = Math.Max(28, (int)Math.Round(40 * safeScale));
        int minTitleVisibleH = Math.Max(20, (int)Math.Round(24 * safeScale));
        int minTitleVisibleW = Math.Min(rect.Width, (int)Math.Round(180 * safeScale));
        int topTolerance = (int)Math.Round(2 * safeScale);

        var titleStrip = new ScreenRect(rect.X, rect.Y, rect.Width, Math.Min(rect.Height, titleBarH));
        long visibleTitleW = 0;
        bool topEdgeReachable = false;
        long visibleBodyArea = 0;

        for (int i = 0; i < monitors.Count; i++)
        {
            var area = monitors[i].WorkArea;
            if (!area.IsValid) continue;

            var bodyInter = Intersect(rect, area);
            if (bodyInter.IsValid)
                visibleBodyArea += (long)bodyInter.Width * bodyInter.Height;

            var titleInter = Intersect(titleStrip, area);
            if (titleInter.IsValid && titleInter.Height >= minTitleVisibleH)
            {
                visibleTitleW += titleInter.Width;
                if (rect.Y >= area.Y - topTolerance)
                    topEdgeReachable = true;
            }
        }

        if (!topEdgeReachable || visibleTitleW < minTitleVisibleW)
            return false;

        long totalBodyArea = (long)rect.Width * rect.Height;
        return visibleBodyArea * 2 >= totalBodyArea;
    }

    private static int ComputeMinPhysicalSize(int minDip, double scale, int workAreaExtentPx)
    {
        if (minDip <= 0) return 0;
        return Math.Min(workAreaExtentPx, (int)Math.Round(minDip * scale));
    }
}
