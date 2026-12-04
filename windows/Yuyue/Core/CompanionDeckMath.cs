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
