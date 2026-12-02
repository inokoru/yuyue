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
                // In WinUI 3, ImageBrush(Stretch.Fill) stretches [0, W] x [0, H] to brush-local [0, bw] x [0, bh]
                // anchored at (minX, minY), so source corner F=(W, H) sits at brush-local (bw, bh) and maps to
                // canvas (minX + mapped.X, minY + mapped.Y) == lifted tip A=(ax, ay).
                double minX = polyBack.Min(pt => pt.X);
                double maxX = polyBack.Max(pt => pt.X);
                double minY = polyBack.Min(pt => pt.Y);
                double maxY = polyBack.Max(pt => pt.Y);
                var mappedLocal = mat!.Value.Apply(new CurlPt(maxX - minX, maxY - minY));
                Assert.Equal(state.A.X, minX + mappedLocal.X, precision: 2);
                Assert.Equal(state.A.Y, minY + mappedLocal.Y, precision: 2);
            }
        }
    }

    [Fact]
    public void TwoPageSpread_TurnsRightLeafAroundCenterSpineWithUnmirroredBackPage()
    {
        const double w = 1200.0;
        const double h = 800.0;
        const double spineX = w * 0.5;

        var startPt = PageCurlMath.TapTouchPoint(0.0, w, h, twoPage: true);
        var flat = PageCurlMath.Solve(w, h, startPt.X, startPt.Y, PageCurlCorner.BottomRight, twoPage: true);
        Assert.True(flat.IsFlat);
        Assert.True(flat.TwoPage);

        var endPt = PageCurlMath.TapTouchPoint(1.0, w, h, twoPage: true);
        var complete = PageCurlMath.Solve(w, h, endPt.X, endPt.Y, PageCurlCorner.BottomRight, twoPage: true);
        Assert.True(complete.IsComplete);
        Assert.Equal(spineX, complete.FoldX, precision: 3);
        Assert.Equal(0.0, complete.BackLeftX, precision: 3);

        // Opening and near-closing tap frames stay smoothly diagonal (never snapping into a full-height vertical strip).
        var openingPt = PageCurlMath.TapTouchPoint(0.01, w, h, twoPage: true);
        var opening = PageCurlMath.Solve(w, h, openingPt.X, openingPt.Y, PageCurlCorner.BottomRight, twoPage: true);
        Assert.False(opening.IsFlat);
        Assert.False(opening.IsHorizontal);

        foreach (double p in new[] { 0.08, 0.25, 0.50, 0.72, 0.90, 0.98 })
        {
            var pt = PageCurlMath.TapTouchPoint(p, w, h, twoPage: true);
            var state = PageCurlMath.Solve(w, h, pt.X, pt.Y, PageCurlCorner.BottomRight, twoPage: true);
            Assert.False(state.IsFlat);
            Assert.False(state.IsComplete);
            Assert.True(state.TwoPage);

            // Fold ridge and crease base never cross left of the center book spine.
            Assert.True(state.FoldX >= spineX - 0.01, $"FoldX={state.FoldX} crossed spine {spineX} at p={p}");
            Assert.True(state.E.X >= spineX - 0.01, $"E.X={state.E.X} crossed spine {spineX} at p={p}");
            if (!state.IsHorizontal)
                Assert.True(state.C.X >= spineX - 0.01, $"C.X={state.C.X} crossed spine {spineX} at p={p}");

            // Back transform is orientation-preserving (det = +1) and pins next spread's left outer corner (0, H) to tip A.
            var bt = state.EffectiveBackTransform;
            Assert.Equal(1.0, bt.Determinant, precision: 4);
            var mappedBottomLeft = bt.Apply(new CurlPt(0.0, h));
            Assert.Equal(state.A.X, mappedBottomLeft.X, precision: 2);
            Assert.Equal(state.A.Y, mappedBottomLeft.Y, precision: 2);

            // Clipped polygons stay within viewport and WinUI brush-local matrix maps UV (0, 1) -> tip A and spine -> bt(spine).
            var (polyA, polyBack) = PageCurlMath.BuildClippedPolygons(state);
            Assert.True(polyA.Count >= 3);
            Assert.All(polyA, v =>
            {
                Assert.InRange(v.X, -1e-6, w + 1e-6);
                Assert.InRange(v.Y, -1e-6, h + 1e-6);
            });
            if (polyBack.Count >= 3)
            {
                var mat = PageCurlMath.ComputeBackBrushMatrix(state, polyBack, useBackTransform: true);
                Assert.NotNull(mat);
                double minX = polyBack.Min(v => v.X);
                double maxX = polyBack.Max(v => v.X);
                double minY = polyBack.Min(v => v.Y);
                double maxY = polyBack.Max(v => v.Y);
                double bw = maxX - minX;
                double bh = maxY - minY;
                var mappedTipLocal = mat!.Value.Apply(new CurlPt(0.0, bh));
                Assert.Equal(state.A.X, minX + mappedTipLocal.X, precision: 2);
                Assert.Equal(state.A.Y, minY + mappedTipLocal.Y, precision: 2);

                var expectedSpine = bt.Apply(new CurlPt(spineX, h));
                var mappedSpineLocal = mat.Value.Apply(new CurlPt(bw * 0.5, bh));
                Assert.Equal(expectedSpine.X, minX + mappedSpineLocal.X, precision: 2);
                Assert.Equal(expectedSpine.Y, minY + mappedSpineLocal.Y, precision: 2);
            }
        }

        // Near completion (p -> 1), back page settles to exact identity on left half [0, spineX] and shadows fade out.
        var nearlyDone = PageCurlMath.Solve(w, h, 1.0, h, PageCurlCorner.Horizontal, twoPage: true);
        Assert.Equal(spineX, nearlyDone.FoldX, precision: 0);
        Assert.True(nearlyDone.CastShadowWidth < 1.0);
        Assert.True(nearlyDone.BackLightingOpacity < 0.05);
        var settledTopLeft = nearlyDone.EffectiveBackTransform.Apply(new CurlPt(0, 0));
        var settledSpineBottom = nearlyDone.EffectiveBackTransform.Apply(new CurlPt(spineX, h));
        Assert.InRange(settledTopLeft.X, -1.5, 1.5);
        Assert.InRange(settledTopLeft.Y, -0.1, 0.1);
        Assert.InRange(settledSpineBottom.X, spineX - 1.5, spineX + 1.5);
        Assert.InRange(settledSpineBottom.Y, h - 0.1, h + 0.1);
    }
}
