using Xunit;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class ReaderProgressNavigationTests
{
    [Fact]
    public void ResolvePosition_WeightsCountedTextSectionsAccurately()
    {
        var sections = new[]
        {
            new ReaderProgressNavigation.SectionSpan(0, 500, 10, IsCounted: false),
            new ReaderProgressNavigation.SectionSpan(1, 1000, 20, IsCounted: true),
            new ReaderProgressNavigation.SectionSpan(2, 3000, 60, IsCounted: true),
            new ReaderProgressNavigation.SectionSpan(3, 200, 5, IsCounted: false),
        };

        Assert.Equal((1u, 0), ReaderProgressNavigation.ResolvePosition(0.0, sections));
        Assert.Equal((1u, 0), ReaderProgressNavigation.ResolvePosition(-0.2, sections));
        Assert.Equal((1u, 19), ReaderProgressNavigation.ResolvePosition(0.25, sections));
        Assert.Equal((2u, 30), ReaderProgressNavigation.ResolvePosition(0.625, sections));
        Assert.Equal((2u, 59), ReaderProgressNavigation.ResolvePosition(1.0, sections));
        Assert.Equal((2u, 59), ReaderProgressNavigation.ResolvePosition(1.5, sections));
    }

    [Fact]
    public void ResolvePosition_HandlesEmptyAndZeroUnitFallbacksSafely()
    {
        Assert.Null(ReaderProgressNavigation.ResolvePosition(0.5, []));

        var zeroUnits = new[]
        {
            new ReaderProgressNavigation.SectionSpan(0, 0, 0, IsCounted: true),
            new ReaderProgressNavigation.SectionSpan(1, 0, 0, IsCounted: true),
            new ReaderProgressNavigation.SectionSpan(2, 0, 0, IsCounted: true),
            new ReaderProgressNavigation.SectionSpan(3, 0, 0, IsCounted: true),
        };
        Assert.Equal((2u, 0), ReaderProgressNavigation.ResolvePosition(0.5, zeroUnits));

        var uncountedOnly = new[]
        {
            new ReaderProgressNavigation.SectionSpan(4, 100, 3, IsCounted: false),
        };
        Assert.Equal((4u, 0), ReaderProgressNavigation.ResolvePosition(0.5, uncountedOnly));
    }

    [Fact]
    public void BuildSegments_PreservesShortBooksAndCoalescesLongBooks()
    {
        var empty = ReaderProgressNavigation.BuildSegments([]);
        Assert.Single(empty);
        Assert.Equal(0.0, empty[0].StartFraction, precision: 4);
        Assert.Equal(1.0, empty[0].EndFraction, precision: 4);

        var shortChapters = Enumerable.Range(0, 12)
            .Select(i => new ReaderProgressNavigation.ChapterSpan(i, $"第{i + 1}章", i / 12.0, (i + 1) / 12.0))
            .ToArray();
        var shortSegs = ReaderProgressNavigation.BuildSegments(shortChapters);
        Assert.Equal(12, shortSegs.Count);
        Assert.Equal(0.5, shortSegs[0].FillRatio(1.0 / 24.0), precision: 3);
        Assert.Equal(1.0, shortSegs[0].FillRatio(0.5), precision: 4);
        Assert.Equal(0.0, shortSegs[11].FillRatio(0.5), precision: 4);

        var longChapters = Enumerable.Range(0, 120)
            .Select(i => new ReaderProgressNavigation.ChapterSpan(i, $"第{i + 1}章", i / 120.0, (i + 1) / 120.0))
            .ToArray();
        var longSegs = ReaderProgressNavigation.BuildSegments(longChapters);
        Assert.Equal(ReaderProgressNavigation.MaxVisualSegments, longSegs.Count);
        Assert.Equal(0.0, longSegs[0].StartFraction, precision: 4);
        Assert.Equal(1.0, longSegs[^1].EndFraction, precision: 4);
        for (int i = 1; i < longSegs.Count; i++)
        {
            Assert.True(longSegs[i].StartFraction >= longSegs[i - 1].StartFraction);
            Assert.True(longSegs[i].EndFraction >= longSegs[i].StartFraction);
        }
    }

    [Fact]
    public void ParseJump_HandlesPagesPercentagesChaptersFullWidthAndErrors()
    {
        Assert.Equal(
            ProgressJumpResolutionKind.Empty,
            ReaderProgressNavigation.ParseJump("   ", ProgressJumpUnit.Page, 360, 12).Kind);

        var p1 = ReaderProgressNavigation.ParseJump("1", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Page, p1.Kind);
        Assert.Equal(1, p1.Value);
        Assert.Equal(0.0, p1.Fraction, precision: 4);

        var p360 = ReaderProgressNavigation.ParseJump("３６０", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Page, p360.Kind);
        Assert.Equal(360, p360.Value);
        Assert.Equal(1.0, p360.Fraction, precision: 4);

        var lowPage = ReaderProgressNavigation.ParseJump("0", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Invalid, lowPage.Kind);
        Assert.Equal(ProgressJumpErrorKind.PageOutOfRange, lowPage.Error);
        Assert.Equal(360, lowPage.Limit);

        var highPage = ReaderProgressNavigation.ParseJump("361", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpErrorKind.PageOutOfRange, highPage.Error);

        var pctExplicit = ReaderProgressNavigation.ParseJump("45%", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Percent, pctExplicit.Kind);
        Assert.Equal(45, pctExplicit.Value);
        Assert.Equal(0.45, pctExplicit.Fraction, precision: 4);

        var pctFullWidth = ReaderProgressNavigation.ParseJump("４５％", ProgressJumpUnit.Page, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Percent, pctFullWidth.Kind);
        Assert.Equal(45, pctFullWidth.Value);

        var pctUnit = ReaderProgressNavigation.ParseJump("50", ProgressJumpUnit.Percent, 360, 12);
        Assert.Equal(ProgressJumpResolutionKind.Percent, pctUnit.Kind);
        Assert.Equal(50, pctUnit.Value);
        Assert.Equal(0.5, pctUnit.Fraction, precision: 4);

        Assert.Equal(
            ProgressJumpErrorKind.PercentOutOfRange,
            ReaderProgressNavigation.ParseJump("101%", ProgressJumpUnit.Page, 360, 12).Error);
        Assert.Equal(
            ProgressJumpErrorKind.PercentOutOfRange,
            ReaderProgressNavigation.ParseJump("-5", ProgressJumpUnit.Percent, 360, 12).Error);

        Assert.Equal(7, ReaderProgressNavigation.ParseJump("第8章", ProgressJumpUnit.Page, 360, 12).Value);
        Assert.Equal(11, ReaderProgressNavigation.ParseJump("第 12 回", ProgressJumpUnit.Page, 360, 12).Value);
        Assert.Equal(7, ReaderProgressNavigation.ParseJump("第８章", ProgressJumpUnit.Page, 360, 12).Value);
        Assert.Equal(2, ReaderProgressNavigation.ParseJump("ch 3", ProgressJumpUnit.Page, 360, 12).Value);
        Assert.Equal(11, ReaderProgressNavigation.ParseJump("Chapter 12", ProgressJumpUnit.Page, 360, 12).Value);

        Assert.Equal(
            ProgressJumpErrorKind.ChapterOutOfRange,
            ReaderProgressNavigation.ParseJump("第13章", ProgressJumpUnit.Page, 360, 12).Error);
        Assert.Equal(
            ProgressJumpErrorKind.ChapterOutOfRange,
            ReaderProgressNavigation.ParseJump("第0章", ProgressJumpUnit.Page, 360, 12).Error);
        Assert.Equal(
            ProgressJumpErrorKind.InvalidFormat,
            ReaderProgressNavigation.ParseJump("hello", ProgressJumpUnit.Page, 360, 12).Error);
    }

    [Fact]
    public void EstimatedPagesReturnDirectionAndChapterNumber_RemainConsistent()
    {
        Assert.Equal(1, ReaderProgressNavigation.TotalEstimatedPages(0, null));
        Assert.Equal(2, ReaderProgressNavigation.TotalEstimatedPages(900, null));
        Assert.Equal(4, ReaderProgressNavigation.TotalEstimatedPages(1000, 250));

        Assert.Equal(1, ReaderProgressNavigation.EstimatedPage(0.0, 360));
        Assert.Equal(360, ReaderProgressNavigation.EstimatedPage(1.0, 360));
        Assert.Equal(1, ReaderProgressNavigation.EstimatedPage(0.5, 1));

        Assert.Equal(ProgressReturnDirection.Up, ReaderProgressNavigation.ReturnDirection(0.2, 0.6));
        Assert.Equal(ProgressReturnDirection.Up, ReaderProgressNavigation.ReturnDirection(0.5, 0.5));
        Assert.Equal(ProgressReturnDirection.Down, ReaderProgressNavigation.ReturnDirection(0.8, 0.3));

        Assert.Equal("第五回", ReaderProgressNavigation.ExtractChapterNumber("第五回 游幻境指迷十二钗"));
        Assert.Equal("第五回", ReaderProgressNavigation.ExtractChapterNumber("第五回游幻境指迷十二钗"));
        Assert.Equal("Chapter 05", ReaderProgressNavigation.ExtractChapterNumber("Chapter 05 逃避人"));
        Assert.Equal("Ch. 5", ReaderProgressNavigation.ExtractChapterNumber("Ch. 5: Avoidance"));
        Assert.Null(ReaderProgressNavigation.ExtractChapterNumber("Chapter 05"));
        Assert.Null(ReaderProgressNavigation.ExtractChapterNumber("序言"));

        Assert.Equal(ReaderFooterMode.BookPage, ReaderFooterModeHelper.Parse("unknown"));
        Assert.Equal(ReaderFooterMode.ChapterRemain, ReaderFooterMode.BookPage.Next());
        Assert.Equal(ReaderFooterMode.BookRemain, ReaderFooterMode.ChapterRemain.Next());
        Assert.Equal(ReaderFooterMode.BookPage, ReaderFooterMode.BookRemain.Next());
        Assert.Equal("bookPage", ReaderFooterMode.BookPage.ToKey());
        Assert.Equal("chapterRemain", ReaderFooterMode.ChapterRemain.ToKey());
        Assert.Equal("bookRemain", ReaderFooterMode.BookRemain.ToKey());
    }

    [Fact]
    public void SegmentedTrackCoordinateMapping_AlignsThumbWithClampedFrontMatterSegments()
    {
        var chapters = new[]
        {
            new ReaderProgressNavigation.ChapterSpan(0, "封面", 0.0, 0.002),
            new ReaderProgressNavigation.ChapterSpan(1, "序言", 0.002, 0.005),
            new ReaderProgressNavigation.ChapterSpan(2, "第一章", 0.005, 0.505),
            new ReaderProgressNavigation.ChapterSpan(3, "第二章", 0.505, 1.0),
        };
        var segs = ReaderProgressNavigation.BuildSegments(chapters);

        Assert.Equal(0.0, ReaderProgressNavigation.FractionToTrackPosition(0.0, segs, 300.0, 2.0), precision: 4);
        Assert.Equal(300.0, ReaderProgressNavigation.FractionToTrackPosition(1.0, segs, 300.0, 2.0), precision: 4);

        // Round-trip across both short front-matter chapters and main chapters
        foreach (double f in new[] { 0.0, 0.001, 0.004, 0.25, 0.505, 0.75, 1.0 })
        {
            double x = ReaderProgressNavigation.FractionToTrackPosition(f, segs, 300.0, 2.0);
            double back = ReaderProgressNavigation.TrackPositionToFraction(x, segs, 300.0, 2.0);
            Assert.Equal(f, back, precision: 3);
        }

        // Clamped front-matter segments occupy more visual width than their raw 0.5% fraction,
        // and the mapped X position advances past those two visual segments accordingly.
        double ch1StartX = ReaderProgressNavigation.FractionToTrackPosition(0.005, segs, 300.0, 2.0);
        Assert.True(ch1StartX > 0.005 * 300.0);
    }
}
