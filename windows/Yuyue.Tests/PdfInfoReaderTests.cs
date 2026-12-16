using Xunit;
using Yuyue.Core;
using Yuyue.Pdf;

namespace Yuyue.Tests;

public sealed class PdfInfoReaderTests
{
    [Theory]
    [InlineData(PdfFit.Width, 902, 402, 2, 1, 900)]
    [InlineData(PdfFit.Height, 902, 402, 2, 1, 200)]
    [InlineData(PdfFit.Page, 902, 402, 2, 1, 200)]
    [InlineData(PdfFit.Height, 402, 902, 0.5, 1, 1800)]
    [InlineData(PdfFit.Page, 818, 902, 0.5, 2, 400)]
    [InlineData(PdfFit.Width, 0, 0, 1, 2, 1)]
    public void FitAccountsForViewportBordersAndSpreadGap(PdfFit fit, double width, double height,
        double aspect, int columns, double expected) =>
        Assert.Equal(expected, PdfViewport.PageWidth(fit, width, height, aspect, columns));

    [Fact]
    public void HorizontalPagingAndBookSpreadsAlignAcrossSingleAndTwoUp()
    {
        Assert.Equal(0, PdfPaging.SpreadCount(0, false));
        Assert.Equal(5, PdfPaging.SpreadCount(5, false));
        Assert.Equal(0, PdfPaging.StepPage(0, false, false, 5));
        Assert.Equal(1, PdfPaging.StepPage(0, true, false, 5));
        Assert.Equal(4, PdfPaging.StepPage(4, true, false, 5));

        Assert.Equal(1, PdfPaging.SpreadCount(1, true));
        Assert.Equal(3, PdfPaging.SpreadCount(4, true));
        Assert.Equal(3, PdfPaging.SpreadCount(5, true));
        Assert.Equal([0], PdfPaging.PagesInSpread(0, 5, true));
        Assert.Equal([1, 2], PdfPaging.PagesInSpread(1, 5, true));
        Assert.Equal([3, 4], PdfPaging.PagesInSpread(2, 5, true));
        Assert.Equal([3], PdfPaging.PagesInSpread(2, 4, true));
        Assert.Equal(0, PdfPaging.SpreadIndex(0, 5, true));
        Assert.Equal(1, PdfPaging.SpreadIndex(1, 5, true));
        Assert.Equal(1, PdfPaging.SpreadIndex(2, 5, true));
        Assert.Equal(2, PdfPaging.SpreadIndex(4, 5, true));

        Assert.Equal(1, PdfPaging.StepPage(0, true, true, 5));
        Assert.Equal(3, PdfPaging.StepPage(1, true, true, 5));
        Assert.Equal(3, PdfPaging.StepPage(2, true, true, 5));
        Assert.Equal(3, PdfPaging.StepPage(3, true, true, 5));
        Assert.Equal(1, PdfPaging.StepPage(4, false, true, 5));
        Assert.Equal(0, PdfPaging.StepPage(2, false, true, 5));

        Assert.Equal(PdfTapAction.Prev, PdfPaging.DesktopTapAction(100, 1000));
        Assert.Equal(PdfTapAction.None, PdfPaging.DesktopTapAction(500, 1000));
        Assert.Equal(PdfTapAction.Next, PdfPaging.DesktopTapAction(900, 1000));
        Assert.Equal(PdfTapAction.None, PdfPaging.DesktopTapAction(10, 0));
    }

    private static string SamplePdf => TestPaths.Fixture("books", "sample.pdf");

    [Fact]
    public void ExtractPageLayout_SamplePdf_ProducesCleanCjkTextAndNormalizedGlyphs()
    {
        Assert.True(File.Exists(SamplePdf), $"Fixture missing: {SamplePdf}");

        var layout = PdfInfoReader.ExtractPageLayout(SamplePdf, 0);
        Assert.Equal(0, layout.PageIndex);
        Assert.False(string.IsNullOrWhiteSpace(layout.Text));
        Assert.NotEmpty(layout.Glyphs);
        Assert.Contains("背影", layout.Text);

        foreach (var g in layout.Glyphs)
        {
            Assert.InRange(g.X, 0.0, 1.0);
            Assert.InRange(g.Y, 0.0, 1.0);
            Assert.True(g.W > 0 && g.X + g.W <= 1.0001);
            Assert.True(g.H > 0 && g.Y + g.H <= 1.0001);
            Assert.True(g.CharStart >= 0 && g.CharEnd <= layout.Text.Length && g.CharEnd > g.CharStart);
        }
    }

    [Fact]
    public void MergeLineRects_And_HitTestGlyph_AlignWithCorePageSentences()
    {
        var layout = PdfInfoReader.ExtractPageLayout(SamplePdf, 0);
        var sentences = YuyueCoreMethods.PageSentences(layout.Text);
        Assert.NotEmpty(sentences);

        // Find the first multi-character sentence and verify exact text lookup + line-rect merging + hit testing
        var sent = sentences.First(s => s.Text.Length >= 6);
        int idx = layout.Text.IndexOf(sent.Text, StringComparison.Ordinal);
        Assert.True(idx >= 0, $"Sentence '{sent.Text}' not found in extracted page layout text.");

        var rects = PdfInfoReader.MergeLineRects(layout, idx, idx + sent.Text.Length);
        Assert.NotEmpty(rects);
        foreach (var r in rects)
        {
            Assert.InRange(r.X, 0.0, 1.0);
            Assert.InRange(r.Y, 0.0, 1.0);
            Assert.True(r.W > 0.01);
            Assert.True(r.H > 0.004);
        }

        // Hit-testing the center of the first merged rect must resolve to a glyph inside this sentence
        var first = rects[0];
        int hit = PdfInfoReader.HitTestGlyph(layout, first.X + first.W * 0.5, first.Y + first.H * 0.5);
        Assert.True(hit >= 0 && hit < layout.Glyphs.Length);
        Assert.True(layout.Glyphs[hit].CharStart >= idx - 1 && layout.Glyphs[hit].CharEnd <= idx + sent.Text.Length + 1);
    }

    [Fact]
    public void SearchText_FindsKnownPhraseOnPageZero()
    {
        var hits = PdfInfoReader.SearchText(SamplePdf, "背影");
        Assert.NotEmpty(hits);
        Assert.Contains(hits, h => h.PageZeroBased == 0 && h.Snippet.Contains("背影"));
    }

    [Fact]
    public void FindNormalizedMatches_MatchesCjkAndHyphenatedLatinAcrossLineBreaks()
    {
        string cjkWrapped = "第一行末尾的漫漫\r\n长途终有回转。";
        var cjkHits = PdfInfoReader.FindNormalizedMatches(cjkWrapped, "漫漫长途");
        Assert.Single(cjkHits);
        Assert.Equal("漫漫\r\n长途", cjkWrapped.Substring(cjkHits[0].Start, cjkHits[0].Length));

        string enHyphenWrapped = "This is an inter-\nnational reading room.";
        var enHits = PdfInfoReader.FindNormalizedMatches(enHyphenWrapped, "international reading");
        Assert.Single(enHits);
        Assert.Equal("inter-\nnational reading", enHyphenWrapped.Substring(enHits[0].Start, enHits[0].Length));
    }

    [Fact]
    public void PdfCropHelper_DetectsMarginsIgnoresSpecklesAndMapsCoordinatesRoundTrip()
    {
        const int w = 200, h = 300;
        var bgra = new byte[w * h * 4];
        for (int i = 0; i < w * h; i++)
        {
            bgra[i * 4 + 0] = 224; // B (warm cream paper)
            bgra[i * 4 + 1] = 240; // G
            bgra[i * 4 + 2] = 246; // R
            bgra[i * 4 + 3] = 255;
        }
        for (int y = 45; y < 255; y++)
        {
            for (int x = 40; x < 160; x++)
            {
                int off = (y * w + x) * 4;
                bgra[off] = 25;
                bgra[off + 1] = 25;
                bgra[off + 2] = 25;
            }
        }
        // Single speckle inside margin must not prevent cropping
        int dust = (10 * w + 10) * 4;
        bgra[dust] = 10; bgra[dust + 1] = 10; bgra[dust + 2] = 10;

        var crop = PdfCropHelper.DetectBoundsBgra(bgra, w, h);
        Assert.NotNull(crop);
        Assert.False(crop!.IsFull);
        Assert.InRange(crop.X, 0.16, 0.20);
        Assert.InRange(crop.Y, 0.12, 0.16);
        Assert.InRange(crop.W, 0.60, 0.68);
        Assert.InRange(crop.H, 0.70, 0.78);

        // Coordinate mapping round-trip between full-page and cropped view
        var fullRect = new PdfLineRect(0.30, 0.25, 0.40, 0.05);
        var mapped = crop.MapLineRectToView(fullRect);
        Assert.NotNull(mapped);
        var (backX, backY) = crop.MapViewToPage(mapped!.X, mapped.Y);
        Assert.InRange(Math.Abs(backX - fullRect.X), 0.0, 0.001);
        Assert.InRange(Math.Abs(backY - fullRect.Y), 0.0, 0.001);

        // Dark cover returns Full; blank page returns null
        var dark = new byte[w * h * 4];
        for (int i = 0; i < w * h; i++) { dark[i * 4] = 30; dark[i * 4 + 1] = 30; dark[i * 4 + 2] = 30; dark[i * 4 + 3] = 255; }
        Assert.Equal(PdfCropRect.Full, PdfCropHelper.DetectBoundsBgra(dark, w, h));

        var blank = new byte[w * h * 4];
        Array.Fill(blank, (byte)255);
        Assert.Null(PdfCropHelper.DetectBoundsBgra(blank, w, h));

        // Parity plan preserves cover and odd/even gutters
        var even = new PdfCropRect(0.16, 0.10, 0.70, 0.80);
        var odd = new PdfCropRect(0.10, 0.10, 0.70, 0.80);
        var plan = PdfCropHelper.BuildPlan(10, new Dictionary<int, PdfCropRect?>
        {
            [0] = PdfCropRect.Full,
            [1] = odd,
            [2] = even,
            [4] = null,
        });
        Assert.Equal(PdfCropRect.Full, plan.RectFor(0));
        Assert.Equal(even, plan.RectFor(4));
        Assert.Equal(odd, plan.RectFor(7));
    }
}
