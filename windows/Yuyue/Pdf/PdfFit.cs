namespace Yuyue.Pdf;

public enum PdfFit { Width, Height, Page }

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
