namespace Yuyue.Pdf;

public enum PdfFit { Width, Height, Page }

public enum PdfTapAction { None, Prev, Next }

public static class PdfViewport
{
    // WinRT stores page aspect as height / width. Each border adds one pixel per edge.
    public const double SpreadGap = 14;

    public static double PageWidth(PdfFit fit, double width, double height, double aspect, int columns)
    {
        double byWidth = (width - (columns - 1) * SpreadGap) / columns - 2;
        double byHeight = (height - 2) / aspect;
        return Math.Max(1, Math.Floor(fit switch
        {
            PdfFit.Height => byHeight,
            PdfFit.Page => Math.Min(byWidth, byHeight),
            _ => byWidth,
        }));
    }
}

/// <summary>
/// Pure horizontal pagination &amp; two-page book-spread math for native PDF reading,
/// mirrored in Apple (<c>PdfPaging</c> in <c>PdfFit.swift</c>) and Android (<c>PdfPaging</c> in <c>PdfLayoutMath.kt</c>).
/// </summary>
public static class PdfPaging
{
    public static int SpreadCount(int pageCount, bool twoUp)
    {
        if (pageCount <= 0) return 0;
        if (!twoUp) return pageCount;
        return pageCount == 1 ? 1 : 1 + pageCount / 2;
    }

    public static int SpreadIndex(int page, int pageCount, bool twoUp)
    {
        if (pageCount <= 0) return 0;
        int clamped = Math.Clamp(page, 0, pageCount - 1);
        if (!twoUp) return clamped;
        return clamped == 0 ? 0 : (clamped + 1) / 2;
    }

    public static int[] PagesInSpread(int spreadIndex, int pageCount, bool twoUp)
    {
        if (pageCount <= 0) return [];
        int count = SpreadCount(pageCount, twoUp);
        int s = Math.Clamp(spreadIndex, 0, count - 1);
        if (!twoUp) return [s];
        if (s == 0) return [0];
        int first = s * 2 - 1;
        int second = first + 1;
        return second < pageCount ? [first, second] : [first];
    }

    public static int StepPage(int currentPage, bool forward, bool twoUp, int pageCount)
    {
        if (pageCount <= 0) return 0;
        int count = SpreadCount(pageCount, twoUp);
        int curSpread = SpreadIndex(currentPage, pageCount, twoUp);
        int nextSpread = Math.Clamp(curSpread + (forward ? 1 : -1), 0, count - 1);
        return PagesInSpread(nextSpread, pageCount, twoUp)[0];
    }

    public static PdfTapAction DesktopTapAction(double x, double width, bool swapHorizontal = false)
    {
        if (width <= 0) return PdfTapAction.None;
        PdfTapAction leftAction = swapHorizontal ? PdfTapAction.Next : PdfTapAction.Prev;
        PdfTapAction rightAction = swapHorizontal ? PdfTapAction.Prev : PdfTapAction.Next;
        if (x < width * 0.18) return leftAction;
        if (x > width * 0.82) return rightAction;
        return PdfTapAction.None;
    }
}
