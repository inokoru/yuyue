using System;
using System.Collections.Generic;
using System.Linq;

namespace Yuyue.Core;

/// <summary>
/// Display mode for Windows 11 Book Companion ("书伴"): docked right sidebar or free floating panel.
/// </summary>
public enum CompanionDisplayMode
{
    Sidebar,
    Floating,
}

/// <summary>
/// Bitmask of resize edges / corners for 8-direction resizing of the floating Book Companion panel.
/// </summary>
[Flags]
public enum CompanionResizeEdge
{
    None = 0,
    North = 1 << 0,
    South = 1 << 1,
    East = 1 << 2,
    West = 1 << 3,
    NorthWest = North | West,
    NorthEast = North | East,
    SouthWest = South | West,
    SouthEast = South | East,
}

/// <summary>
/// Axis-aligned rectangle inside the reader workspace coordinate space.
/// </summary>
public readonly record struct CompanionRect(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;
}

/// <summary>
/// Pure geometry math for Windows Book Companion floating &amp; sidebar placement,
/// 8-direction resizing, and magnetic right-edge docking.
/// </summary>
public static class CompanionDeckGeometry
{
    public const double MinWidth = 340;
    public const double MinHeight = 400;
    public const double MinSidebarWidth = 320;
    public const double MaxSidebarWidth = 680;
    public const double MinReaderWidthWhenDocked = 360;
    public const double DefaultFloatWidth = 404;
    public const double DefaultFloatHeight = 600;
    public const double DefaultSidebarWidth = 392;
    public const double EdgeMargin = 10;
    public const double DockThreshold = 42;
    public const double UndockDragThreshold = 6;
    public const double ExteriorGapDip = 12;
    public const double ScreenEdgeMarginDip = 8;

    /// <summary>
    /// Physical screen pixel rectangle (Win32 top-left screen coordinates).
    /// </summary>
    public readonly record struct ScreenRectInt(int X, int Y, int Width, int Height)
    {
        public int Right => X + Width;
        public int Bottom => Y + Height;
        public int CenterX => X + Width / 2;
        public int CenterY => Y + Height / 2;

        public bool Contains(int px, int py) =>
            px >= X && px < Right && py >= Y && py < Bottom;
    }

    public static CompanionDisplayMode ParseMode(string? raw) =>
        string.Equals(raw, "floating", StringComparison.OrdinalIgnoreCase)
            ? CompanionDisplayMode.Floating
            : CompanionDisplayMode.Sidebar;

    public static string ModeKey(CompanionDisplayMode mode) =>
        mode == CompanionDisplayMode.Floating ? "floating" : "sidebar";

    public static double MaxSidebarWidthForStage(double stageWidth) =>
        stageWidth > 0
            ? Math.Max(MinSidebarWidth, Math.Min(MaxSidebarWidth, stageWidth - MinReaderWidthWhenDocked))
            : MaxSidebarWidth;

    public static double MaxFloatingWidthForStage(double stageWidth)
    {
        double safeStageW = Math.Max(MinWidth + EdgeMargin * 2, stageWidth);
        return Math.Max(MinWidth, safeStageW - EdgeMargin * 2);
    }

    public static double ClampSidebarWidth(double width, double stageWidth)
    {
        double maxForStage = MaxSidebarWidthForStage(stageWidth);
        return Math.Clamp(Math.Round(width), MinSidebarWidth, maxForStage);
    }

    public static CompanionRect ClampFloatingRect(CompanionRect rect, double stageWidth, double stageHeight)
    {
        double safeStageW = Math.Max(MinWidth + EdgeMargin * 2, stageWidth);
        double safeStageH = Math.Max(MinHeight + EdgeMargin * 2, stageHeight);

        double maxW = Math.Max(MinWidth, safeStageW - EdgeMargin * 2);
        double maxH = Math.Max(MinHeight, safeStageH - EdgeMargin * 2);

        double w = Math.Clamp(Math.Round(rect.Width), MinWidth, maxW);
        double h = Math.Clamp(Math.Round(rect.Height), MinHeight, maxH);

        double minX = EdgeMargin;
        double maxX = Math.Max(minX, safeStageW - w - EdgeMargin);
        double minY = EdgeMargin;
        double maxY = Math.Max(minY, safeStageH - h - EdgeMargin);

        double x = Math.Clamp(Math.Round(rect.X), minX, maxX);
        double y = Math.Clamp(Math.Round(rect.Y), minY, maxY);
        return new CompanionRect(x, y, w, h);
    }

    public static CompanionRect DefaultFloatingRect(
        double stageWidth,
        double stageHeight,
        double? savedWidth = null,
        double? savedHeight = null,
        double? savedX = null,
        double? savedY = null)
    {
        double w = savedWidth is > 0 ? savedWidth.Value : DefaultFloatWidth;
        double h = savedHeight is > 0 ? savedHeight.Value : Math.Min(DefaultFloatHeight, Math.Max(MinHeight, stageHeight - EdgeMargin * 2 - 12));
        double x = savedX ?? (stageWidth - w - EdgeMargin - 4);
        double y = savedY ?? Math.Max(EdgeMargin, (stageHeight - h) * 0.45);
        return ClampFloatingRect(new CompanionRect(x, y, w, h), stageWidth, stageHeight);
    }

    public static CompanionRect ApplyResize(
        CompanionRect start,
        CompanionResizeEdge edge,
        double dx,
        double dy,
        double stageWidth,
        double stageHeight)
    {
        double safeStageW = Math.Max(MinWidth + EdgeMargin * 2, stageWidth);
        double safeStageH = Math.Max(MinHeight + EdgeMargin * 2, stageHeight);
        double maxW = Math.Max(MinWidth, safeStageW - EdgeMargin * 2);
        double maxH = Math.Max(MinHeight, safeStageH - EdgeMargin * 2);

        double left = start.X;
        double right = start.Right;
        double top = start.Y;
        double bottom = start.Bottom;

        if (edge.HasFlag(CompanionResizeEdge.West))
        {
            double proposedLeft = start.X + dx;
            double minLeft = Math.Max(EdgeMargin, right - maxW);
            double maxLeft = right - MinWidth;
            left = Math.Clamp(proposedLeft, minLeft, maxLeft);
        }
        else if (edge.HasFlag(CompanionResizeEdge.East))
        {
            double proposedRight = start.Right + dx;
            double minRight = left + MinWidth;
            double maxRight = Math.Min(safeStageW - EdgeMargin, left + maxW);
            right = Math.Clamp(proposedRight, minRight, maxRight);
        }

        if (edge.HasFlag(CompanionResizeEdge.North))
        {
            double proposedTop = start.Y + dy;
            double minTop = Math.Max(EdgeMargin, bottom - maxH);
            double maxTop = bottom - MinHeight;
            top = Math.Clamp(proposedTop, minTop, maxTop);
        }
        else if (edge.HasFlag(CompanionResizeEdge.South))
        {
            double proposedBottom = start.Bottom + dy;
            double minBottom = top + MinHeight;
            double maxBottom = Math.Min(safeStageH - EdgeMargin, top + maxH);
            bottom = Math.Clamp(proposedBottom, minBottom, maxBottom);
        }

        return new CompanionRect(
            Math.Round(left),
            Math.Round(top),
            Math.Round(Math.Max(MinWidth, right - left)),
            Math.Round(Math.Max(MinHeight, bottom - top)));
    }

    public static bool ShouldArmRightEdgeDock(double pointerXInStage, double stageWidth) =>
        stageWidth > 0 && pointerXInStage >= stageWidth - DockThreshold;

    /// <summary>
    /// True when a screen-dragged cursor mapped into <c>WorkspaceGrid</c> DIPs sits inside the
    /// reader's inner right-edge dock strip. Moving past <c>stageWidth + 8</c> (outside the reader
    /// window to the right) returns <c>false</c> so placing 书伴 beside the reader window never docks it.
    /// </summary>
    public static bool ShouldArmRightEdgeDockInStage(
        double pointerXInStage,
        double pointerYInStage,
        double stageWidth,
        double stageHeight) =>
        stageWidth > 120
        && stageHeight > 120
        && pointerYInStage >= 0
        && pointerYInStage <= stageHeight
        && pointerXInStage >= stageWidth - DockThreshold
        && pointerXInStage <= stageWidth + 8;

    public static bool IsNearRightEdgeDockZone(
        double pointerXInStage,
        double pointerYInStage,
        double stageWidth,
        double stageHeight,
        double extraMargin = 16) =>
        stageWidth > 120
        && stageHeight > 120
        && pointerYInStage >= -extraMargin
        && pointerYInStage <= stageHeight + extraMargin
        && pointerXInStage >= stageWidth - DockThreshold - extraMargin
        && pointerXInStage <= stageWidth + 8 + extraMargin;

    /// <summary>
    /// Resolves the detached OS floating window bounds in Win32 physical screen pixels.
    /// When no saved screen position exists, places 书伴 right outside the reader window
    /// (right side first, then left side) so reading content is never obscured when monitor space allows.
    /// </summary>
    public static ScreenRectInt ResolveFloatingScreenBounds(
        double widthDip,
        double heightDip,
        int? savedScreenX,
        int? savedScreenY,
        double scale,
        ScreenRectInt ownerBounds,
        IReadOnlyList<ScreenRectInt> workAreas)
    {
        double safeScale = scale > 0.25 ? scale : 1.0;
        int minW = (int)Math.Round(MinWidth * safeScale);
        int minH = (int)Math.Round(MinHeight * safeScale);
        int margin = (int)Math.Round(ScreenEdgeMarginDip * safeScale);
        int gap = (int)Math.Round(ExteriorGapDip * safeScale);

        var fallbackArea = new ScreenRectInt(0, 0, 1920, 1040);
        var ownerArea = BestWorkArea(ownerBounds, workAreas) ?? fallbackArea;

        double requestedWDip = widthDip > 0 ? widthDip : DefaultFloatWidth;
        double requestedHDip = heightDip > 0 ? heightDip : DefaultFloatHeight;

        if (savedScreenX is int sx && savedScreenY is int sy)
        {
            int rawW = Math.Max(minW, (int)Math.Round(requestedWDip * safeScale));
            int rawH = Math.Max(minH, (int)Math.Round(requestedHDip * safeScale));
            var candidate = new ScreenRectInt(sx, sy, rawW, rawH);
            var targetArea = BestWorkArea(candidate, workAreas) ?? ownerArea;

            int maxW = Math.Max(minW, targetArea.Width - margin * 2);
            int maxH = Math.Max(minH, targetArea.Height - margin * 2);
            int w = Math.Clamp(rawW, minW, maxW);
            int h = Math.Clamp(rawH, minH, maxH);
            int minX = targetArea.X + margin;
            int maxX = Math.Max(minX, targetArea.Right - w - margin);
            int minY = targetArea.Y + margin;
            int maxY = Math.Max(minY, targetArea.Bottom - h - margin);
            return new ScreenRectInt(
                Math.Clamp(sx, minX, maxX),
                Math.Clamp(sy, minY, maxY),
                w,
                h);
        }

        {
            int maxW = Math.Max(minW, ownerArea.Width - margin * 2);
            int maxH = Math.Max(minH, ownerArea.Height - margin * 2);
            int w = Math.Clamp((int)Math.Round(requestedWDip * safeScale), minW, maxW);
            int rawH = (int)Math.Round(requestedHDip * safeScale);
            int ownerContentMaxH = Math.Max(minH, ownerBounds.Height - (int)Math.Round(24 * safeScale));
            int h = Math.Clamp(Math.Min(rawH, ownerContentMaxH), minH, maxH);

            int rightCandidate = ownerBounds.Right + gap;
            int leftCandidate = ownerBounds.X - w - gap;
            int x;
            if (rightCandidate + w <= ownerArea.Right - margin)
            {
                x = rightCandidate;
            }
            else if (leftCandidate >= ownerArea.X + margin)
            {
                x = leftCandidate;
            }
            else
            {
                int minX = ownerArea.X + margin;
                int maxX = Math.Max(minX, ownerArea.Right - w - margin);
                x = Math.Clamp(ownerBounds.Right - w - (int)Math.Round(20 * safeScale), minX, maxX);
            }

            int minY = ownerArea.Y + margin;
            int maxY = Math.Max(minY, ownerArea.Bottom - h - margin);
            int desiredY = ownerBounds.Y + (int)Math.Round(40 * safeScale);
            int y = Math.Clamp(desiredY, minY, maxY);
            return new ScreenRectInt(x, y, w, h);
        }
    }

    /// <summary>
    /// Keeps the floating window's draggable header reachable on the monitor containing the cursor,
    /// without clamping to the reader window's frame.
    /// </summary>
    public static (int X, int Y) ClampDraggedScreenOrigin(
        int x,
        int y,
        int width,
        int height,
        int cursorX,
        int cursorY,
        double scale,
        IReadOnlyList<ScreenRectInt> workAreas)
    {
        if (workAreas is null || workAreas.Count == 0)
            return (x, y);

        double safeScale = scale > 0.25 ? scale : 1.0;
        ScreenRectInt? target = null;
        for (int i = 0; i < workAreas.Count; i++)
        {
            if (workAreas[i].Contains(cursorX, cursorY))
            {
                target = workAreas[i];
                break;
            }
        }
        var area = target ?? BestWorkArea(new ScreenRectInt(x, y, width, height), workAreas) ?? workAreas[0];

        int keepVisibleX = (int)Math.Round(64 * safeScale);
        int keepBottomY = (int)Math.Round(48 * safeScale);
        int minX = area.X - width + keepVisibleX;
        int maxX = area.Right - keepVisibleX;
        int minY = area.Y;
        int maxY = Math.Max(minY, area.Bottom - keepBottomY);

        return (
            Math.Clamp(x, minX, Math.Max(minX, maxX)),
            Math.Clamp(y, minY, maxY));
    }

    private static ScreenRectInt? BestWorkArea(ScreenRectInt rect, IReadOnlyList<ScreenRectInt>? workAreas)
    {
        if (workAreas is null || workAreas.Count == 0)
            return null;

        long bestOverlap = 0;
        ScreenRectInt? best = null;
        for (int i = 0; i < workAreas.Count; i++)
        {
            var a = workAreas[i];
            int ix0 = Math.Max(rect.X, a.X);
            int iy0 = Math.Max(rect.Y, a.Y);
            int ix1 = Math.Min(rect.Right, a.Right);
            int iy1 = Math.Min(rect.Bottom, a.Bottom);
            if (ix1 > ix0 && iy1 > iy0)
            {
                long area = (long)(ix1 - ix0) * (iy1 - iy0);
                if (area > bestOverlap)
                {
                    bestOverlap = area;
                    best = a;
                }
            }
        }
        if (best is not null)
            return best;

        int cx = rect.CenterX;
        int cy = rect.CenterY;
        for (int i = 0; i < workAreas.Count; i++)
        {
            if (workAreas[i].Contains(cx, cy))
                return workAreas[i];
        }

        ScreenRectInt closest = workAreas[0];
        double bestDistSq = double.MaxValue;
        for (int i = 0; i < workAreas.Count; i++)
        {
            double dx = workAreas[i].CenterX - cx;
            double dy = workAreas[i].CenterY - cy;
            double d2 = dx * dx + dy * dy;
            if (d2 < bestDistSq)
            {
                bestDistSq = d2;
                closest = workAreas[i];
            }
        }
        return closest;
    }

    public static bool ShouldUndockOnDrag(double dx, double dy) =>
        Math.Sqrt(dx * dx + dy * dy) >= UndockDragThreshold;
}

/// <summary>
/// Active <c>@query</c> mention token found at the caret in the Book Companion input box.
/// </summary>
public readonly record struct CompanionMentionMatch(int TokenStart, int TokenLength, string Query);

/// <summary>
/// Parses and filters <c>@</c> book mentions in the Book Companion composer for multi-book comparative reading.
/// </summary>
public static class CompanionMention
{
    private const string AllowedPrecedingPunct = "，。、；：！？（【「『“‘([{\"',.;:!?";

    public static CompanionMentionMatch? FindActiveMatch(string? text, int cursorIndex)
    {
        if (string.IsNullOrEmpty(text)) return null;
        int clamped = Math.Clamp(cursorIndex, 0, text.Length);
        if (clamped == 0) return null;

        int i = clamped - 1;
        while (i >= 0)
        {
            char c = text[i];
            if (c is '@' or '＠')
            {
                if (i > 0)
                {
                    char prev = text[i - 1];
                    if (!char.IsWhiteSpace(prev) && !AllowedPrecedingPunct.Contains(prev))
                        return null;
                }
                string query = text.Substring(i + 1, clamped - i - 1);
                return new CompanionMentionMatch(i, clamped - i, query);
            }
            if (char.IsWhiteSpace(c)) return null;
            i--;
        }
        return null;
    }

    public static (string Text, int CursorIndex) RemoveMatch(string text, CompanionMentionMatch match)
    {
        if (string.IsNullOrEmpty(text)) return ("", 0);
        int start = Math.Clamp(match.TokenStart, 0, text.Length);
        int end = Math.Clamp(match.TokenStart + match.TokenLength, start, text.Length);
        string before = text[..start];
        string after = text[end..];
        if (before.EndsWith(' ') && after.StartsWith(' '))
            after = after[1..];
        return (before + after, start);
    }

    public static bool IsComparableFormat(BookFormat format) =>
        format is BookFormat.Epub or BookFormat.Txt or BookFormat.Markdown or BookFormat.Mobi or BookFormat.Pdf;

    public static List<BookSummary> FilterBooks(
        IEnumerable<BookSummary> shelfBooks,
        string currentBookId,
        string? query,
        int limit = 20)
    {
        string q = (query ?? "").Trim();
        var readable = shelfBooks
            .Where(b => b.Available && IsComparableFormat(b.Format))
            .Where(b => string.IsNullOrEmpty(q)
                || b.Title.Contains(q, StringComparison.OrdinalIgnoreCase)
                || b.Authors.Any(a => a.Contains(q, StringComparison.OrdinalIgnoreCase)))
            .OrderByDescending(b => string.Equals(b.Id, currentBookId, StringComparison.Ordinal))
            .ThenByDescending(b => b.OpenedAt ?? b.AddedAt)
            .Take(limit)
            .ToList();
        return readable;
    }
}
