using Xunit;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class PageCurlMathTests
{
    [Fact]
    public void PageTurnStyle_ParsesAllFourModes()
    {
        Assert.Equal(PageTurnStyle.Slide, PageTurnStyleHelper.Parse("slide"));
        Assert.Equal(PageTurnStyle.Cover, PageTurnStyleHelper.Parse("cover"));
        Assert.Equal(PageTurnStyle.Curl, PageTurnStyleHelper.Parse("curl"));
        Assert.Equal(PageTurnStyle.None, PageTurnStyleHelper.Parse("none"));
        Assert.Equal(PageTurnStyle.Slide, PageTurnStyleHelper.Parse("unknown"));
        Assert.Equal(PageTurnStyle.Slide, PageTurnStyleHelper.Parse(""));

        var prefs = new DevicePrefs();
        Assert.Equal("slide", prefs.PageTurnAnimation);
        Assert.Equal(PageTurnStyle.Slide, prefs.EffectivePageTurnStyle());

        prefs.SetPageTurnStyle(PageTurnStyle.Curl);
        Assert.Equal("curl", prefs.PageTurnAnimation);
        Assert.Equal(PageTurnStyle.Curl, prefs.EffectivePageTurnStyle());

        prefs.SetPageTurnStyle(PageTurnStyle.None);
        Assert.Equal("none", prefs.PageTurnAnimation);
        Assert.Equal(PageTurnStyle.None, prefs.EffectivePageTurnStyle());
    }

    [Fact]
    public void Solve_PreservesEndpointsSpineReflectionAndSymmetry()
    {
        const double w = 400.0;
        const double h = 800.0;

        Assert.Equal(PageCurlCorner.TopRight, PageCurlMath.CornerForStartY(120, h));
        Assert.Equal(PageCurlCorner.Horizontal, PageCurlMath.CornerForStartY(400, h));
        Assert.Equal(PageCurlCorner.BottomRight, PageCurlMath.CornerForStartY(680, h));

        var flat = PageCurlMath.Solve(w, h, w, h, PageCurlCorner.BottomRight);
        Assert.True(flat.IsFlat);
        Assert.False(flat.IsComplete);

        var complete = PageCurlMath.Solve(w, h, w - w * PageCurlMath.FullTravelFactor, h, PageCurlCorner.BottomRight);
        Assert.True(complete.IsComplete);
        Assert.False(complete.IsFlat);

        var diag = PageCurlMath.Solve(w, h, 200, 620, PageCurlCorner.BottomRight);
        Assert.False(diag.IsFlat);
        Assert.False(diag.IsComplete);
        Assert.False(diag.IsHorizontal);
        Assert.True(diag.C.X >= -0.01);
        Assert.Equal(-1.0, diag.Reflection.Determinant, precision: 4);

        var reflectedF = diag.Reflection.Apply(diag.F);
        Assert.True(Math.Sqrt(Math.Pow(reflectedF.X - diag.A.X, 2) + Math.Pow(reflectedF.Y - diag.A.Y, 2)) < 0.05);
        var reflectedE = diag.Reflection.Apply(diag.E);
        Assert.True(Math.Sqrt(Math.Pow(reflectedE.X - diag.E.X, 2) + Math.Pow(reflectedE.Y - diag.E.Y, 2)) < 0.05);

        // Extreme upward pull stays bound to the left spine.
        var extreme = PageCurlMath.Solve(w, h, 40, 120, PageCurlCorner.BottomRight);
        Assert.True(extreme.C.X >= -0.01);

        // Top-right corner mirrors bottom-right corner across vertical midline.
        var top = PageCurlMath.Solve(w, h, 200, h - 620, PageCurlCorner.TopRight);
        Assert.Equal(diag.A.X, top.A.X, precision: 3);
        Assert.Equal(diag.A.Y, h - top.A.Y, precision: 3);
        Assert.Equal(diag.D.Y, h - top.D.Y, precision: 3);
    }

    [Fact]
    public void BuildClippedPolygons_StaysInsideViewportAndBackBrushMatrixMapsCornerToTip()
    {
        const double w = 400.0;
        const double h = 800.0;

        foreach (double p in new[] { 0.12, 0.35, 0.60, 0.85 })
        {
            var touch = PageCurlMath.TapTouchPoint(p, w, h);
            var state = PageCurlMath.Solve(w, h, touch.X, touch.Y, PageCurlCorner.BottomRight);
            var (polyA, polyBack) = PageCurlMath.BuildClippedPolygons(state);

            Assert.True(polyA.Count >= 3);
            Assert.All(polyA, pt =>
            {
                Assert.InRange(pt.X, -1e-6, w + 1e-6);
                Assert.InRange(pt.Y, -1e-6, h + 1e-6);
            });

            if (polyBack.Count >= 3)
            {
                Assert.All(polyBack, pt =>
                {
                    Assert.InRange(pt.X, -1e-6, w + 1e-6);
                    Assert.InRange(pt.Y, -1e-6, h + 1e-6);
                });

                var mat = PageCurlMath.ComputeBackBrushMatrix(state, polyBack);
                Assert.NotNull(mat);
                // Bottom-right corner of the polygon's bbox corresponds to UV (1, 1) -> original corner F=(W, H),
                // which must map directly to lifted tip A=(ax, ay).
                double maxX = polyBack.Max(pt => pt.X);
                double maxY = polyBack.Max(pt => pt.Y);
                var mappedCorner = mat!.Value.Apply(new CurlPt(maxX, maxY));
                Assert.Equal(state.A.X, mappedCorner.X, precision: 2);
                Assert.Equal(state.A.Y, mappedCorner.Y, precision: 2);
            }
        }
    }
}
