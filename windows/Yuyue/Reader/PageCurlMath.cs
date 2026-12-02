namespace Yuyue.Reader;

/// <summary>
/// Horizontal pagination animation style, mirrored across Apple (`reader.pageTurn`),
/// Android (`PageTurn`), and Windows (`DevicePrefs.PageTurnAnimation`).
/// </summary>
public enum PageTurnStyle
{
    Slide,
    Cover,
    Curl,
    None,
}

public static class PageTurnStyleHelper
{
    public static PageTurnStyle Parse(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return PageTurnStyle.Slide;

        return raw.Trim().ToLowerInvariant() switch
        {
            "slide" => PageTurnStyle.Slide,
            "cover" => PageTurnStyle.Cover,
            "curl" => PageTurnStyle.Curl,
            "none" => PageTurnStyle.None,
            _ => PageTurnStyle.Slide,
        };
    }

    public static string Key(this PageTurnStyle style) => style switch
    {
        PageTurnStyle.Slide => "slide",
        PageTurnStyle.Cover => "cover",
        PageTurnStyle.Curl => "curl",
        PageTurnStyle.None => "none",
        _ => "slide",
    };

    public static string DisplayLabel(this PageTurnStyle style) => style switch
    {
        PageTurnStyle.Slide => "滑动",
        PageTurnStyle.Cover => "覆盖",
        PageTurnStyle.Curl => "仿真",
        PageTurnStyle.None => "无动画",
        _ => "滑动",
    };
}

public enum PageCurlCorner
{
    BottomRight,
    TopRight,
    Horizontal,
}

public readonly record struct CurlPt(double X, double Y);

/// <summary>
/// 2D affine matrix with column convention:
/// <c>x' = A * x + C * y + Tx</c>, <c>y' = B * x + D * y + Ty</c>.
/// </summary>
public readonly record struct CurlTransform(
    double A,
    double B,
    double C,
    double D,
    double Tx,
    double Ty)
{
    public static readonly CurlTransform Identity = new(1, 0, 0, 1, 0, 0);

    public CurlPt Apply(CurlPt p) => new(A * p.X + C * p.Y + Tx, B * p.X + D * p.Y + Ty);

    public double Determinant => A * D - B * C;
}

/// <summary>
/// WinUI 3 <c>Microsoft.UI.Xaml.Media.Matrix</c> coefficients (row-vector convention:
/// <c>x' = x * M11 + y * M21 + OffsetX</c>, <c>y' = x * M12 + y * M22 + OffsetY</c>).
/// </summary>
public readonly record struct BrushMatrix2D(
    double M11,
    double M12,
    double M21,
    double M22,
    double OffsetX,
    double OffsetY)
{
    public CurlPt Apply(CurlPt p) => new(p.X * M11 + p.Y * M21 + OffsetX, p.X * M12 + p.Y * M22 + OffsetY);
}

public sealed record PageCurlState(
    double Width,
    double Height,
    PageCurlCorner Corner,
    bool IsFlat,
    bool IsComplete,
    bool IsHorizontal,
    double Progress,
    CurlPt A,
    CurlPt B,
    CurlPt C,
    CurlPt D,
    CurlPt E,
    CurlPt F,
    CurlPt G,
    CurlPt H,
    CurlPt I,
    CurlPt J,
    CurlPt K,
    double FoldX,
    double BackLeftX,
    double NormalX,
    double NormalY,
    CurlPt RidgeAnchor,
    double FlapDepth,
    double CastShadowWidth,
    double FrontEdgeShadowWidth,
    CurlTransform Reflection,
    bool TwoPage = false,
    CurlTransform? BackTransform = null,
    double BackLightingOpacity = 1.0)
{
    public CurlTransform EffectiveBackTransform => BackTransform ?? Reflection;
}

/// <summary>
/// Pure C# Bezier/cylindrical page-curl solver and viewport polygon clipper, mirrored from
/// Apple (`PageCurl.swift`) and Android (`PageCurlMath.kt`). Zero WinUI dependencies for xUnit tests.
/// Supports both single-page (`twoPage = false`, spine at `x = 0`) and two-page book spread
/// (`twoPage = true`, center spine at `x = W / 2` turning only the right leaf onto the left page).
/// </summary>
public static class PageCurlMath
{
    /// <summary>Horizontal travel <c>u = W - ax</c> at which <c>foldX = W - 0.625 * u</c> reaches <c>0</c>.</summary>
    public const double FullTravelFactor = 1.6;

    /// <summary>Horizontal travel for two-page spread where right corner <c>(W, H)</c> lands on left edge <c>(0, H)</c>.</summary>
    public const double SpreadTravelFactor = 1.0;

    /// <summary>Fold-ridge multiplier matching Bezier peak <c>d.x = W - 0.625 * u</c> as <c>v -&gt; 0+</c>.</summary>
    public const double FoldRidgeFactor = 0.625;

    /// <summary>Below this vertical lift, switch seamlessly to the analytical vertical-cylinder limit.</summary>
    public const double HorizontalThreshold = 6.0;

    public static double TravelFactor(bool twoPage) => twoPage ? SpreadTravelFactor : FullTravelFactor;

    public static PageCurlCorner CornerForStartY(double startY, double height)
    {
        if (height <= 0) return PageCurlCorner.Horizontal;
        double ratio = startY / height;
        if (ratio < 0.36) return PageCurlCorner.TopRight;
        if (ratio > 0.64) return PageCurlCorner.BottomRight;
        return PageCurlCorner.Horizontal;
    }

    /// <summary>Graceful natural corner-curl sweep for click / keyboard turns (<paramref name="progress"/> in <c>0..1</c>).</summary>
    public static CurlPt TapTouchPoint(double progress, double width, double height, bool twoPage = false)
    {
        double p = Math.Clamp(progress, 0.0, 1.0);
        if (twoPage)
        {
            double uSpread = width * SpreadTravelFactor * p;
            double axSpread = width - uSpread;
            double maxLiftSpread = Math.Min(height * 0.20, (width * 0.5) * 0.36);
            double vSpread = Math.Sin(p * Math.PI) * maxLiftSpread;
            return new CurlPt(axSpread, height - vSpread);
        }

        double u = width * FullTravelFactor * p;
        double ax = width - u;
        double liftPhase = Math.Min(1.0, p / 0.78);
        double maxLift = Math.Min(height * 0.22, width * 0.34);
        double v = Math.Sin(liftPhase * Math.PI) * maxLift;
        return new CurlPt(ax, height - v);
    }

    public static PageCurlState Solve(
        double width,
        double height,
        double touchX,
        double touchY,
        PageCurlCorner corner,
        bool twoPage = false)
    {
        if (width <= 1.0 || height <= 1.0)
            return EmptyState(Math.Max(0, width), Math.Max(0, height), corner, complete: false, twoPage);

        double spineX = twoPage ? width * 0.5 : 0.0;
        double maxU = width * TravelFactor(twoPage);
        double u = Math.Clamp(width - touchX, 0.0, maxU);
        double progress = Math.Clamp(u / maxU, 0.0, 1.0);

        if (u <= 0.5) return EmptyState(width, height, corner, complete: false, twoPage);
        if (u >= maxU - 0.5) return EmptyState(width, height, corner, complete: true, twoPage);

        if (corner == PageCurlCorner.Horizontal)
            return SolveHorizontal(width, height, u, progress, corner, twoPage);

        bool flipY = corner == PageCurlCorner.TopRight;
        double localY = flipY ? (height - touchY) : touchY;
        double rawV = Math.Clamp(height - localY, 0.0, height * 0.90);

        // Spine-bound circle constraint:
        // - Single page (`spine = 0`): keeps `c.x >= 0` while `u < 4/3 * W`.
        // - Two-page spread (`spine = W / 2`): exact radius-`S` semicircle around `(S, H)` (`u^2 + v^2 <= W * u`),
        //   guaranteeing `e.x >= S` and keeping the turning right leaf attached to the center book spine.
        double spineLimit = twoPage ? width : (4.0 / 3.0) * width;
        double maxV = u < spineLimit ? Math.Sqrt(Math.Max(0.0, u * (spineLimit - u))) * 0.96 : 0.0;
        double v = Math.Min(rawV, maxV);

        // Only switch to the vertical-cylinder limit when the drag is virtually horizontal
        // (`v < 0.5` or slope `v / u < 0.0025` once `u > 40`). An absolute pixel threshold
        // snaps tap turns between a full-height vertical strip and a tiny corner curl at the endpoints.
        if (v < 0.5 || (u > 40.0 && v / u < 0.0025))
            return SolveHorizontal(width, height, u, progress, corner, twoPage);

        var f = new CurlPt(width, height);
        var a = new CurlPt(width - u, height - v);
        var g = new CurlPt((a.X + f.X) * 0.5, (a.Y + f.Y) * 0.5);

        double dxFG = Math.Max(0.25, f.X - g.X);
        double dyFG = Math.Max(0.25, f.Y - g.Y);
        double ex = g.X - (dyFG * dyFG) / dxFG;
        if (twoPage) ex = Math.Max(spineX, ex);
        var e = new CurlPt(ex, f.Y);
        var h = new CurlPt(f.X, g.Y - (dxFG * dxFG) / dyFG);

        // Keep `c-j` strictly parallel to `e-h` while tightening curve bulge smoothly to 0 at the center spine.
        double edgeSpan = Math.Max(0.5, f.X - e.X);
        double lambda = twoPage ? Math.Min(0.5, Math.Max(0.0, e.X - spineX) / edgeSpan) : 0.5;
        var c = new CurlPt(e.X - edgeSpan * lambda, f.Y);
        var j = new CurlPt(f.X, h.Y - (f.Y - h.Y) * lambda);

        CurlPt b, k, d, i;
        if (lambda <= 0.002)
        {
            b = e;
            k = h;
            d = e;
            i = h;
        }
        else
        {
            b = Intersect(a, e, c, j) ?? new CurlPt((a.X + e.X) * 0.5, (a.Y + e.Y) * 0.5);
            k = Intersect(a, h, c, j) ?? new CurlPt((a.X + h.X) * 0.5, (a.Y + h.Y) * 0.5);
            d = new CurlPt((c.X + 2.0 * e.X + b.X) * 0.25, (c.Y + 2.0 * e.Y + b.Y) * 0.25);
            i = new CurlPt((j.X + 2.0 * h.X + k.X) * 0.25, (j.Y + 2.0 * h.Y + k.Y) * 0.25);
        }

        CurlPt MapPt(CurlPt pt) => flipY ? new CurlPt(pt.X, height - pt.Y) : pt;

        var ma = MapPt(a); var mb = MapPt(b); var mc = MapPt(c); var md = MapPt(d);
        var me = MapPt(e); var mf = MapPt(f); var mg = MapPt(g); var mh = MapPt(h);
        var mi = MapPt(i); var mj = MapPt(j); var mk = MapPt(k);

        double distFA = Math.Sqrt((mf.X - ma.X) * (mf.X - ma.X) + (mf.Y - ma.Y) * (mf.Y - ma.Y));
        double nx = distFA > 0.001 ? (mf.X - ma.X) / distFA : 1.0;
        double ny = distFA > 0.001 ? (mf.Y - ma.Y) / distFA : 0.0;

        var reflection = MakeReflection(mg, nx, ny);
        var backTransform = twoPage ? ComposeWithSpineMirror(reflection, width) : reflection;
        var ridgeAnchor = ProjectCenterOntoLine(md, nx, ny, width, height);
        double flapDepth = Math.Max(4.0, (md.X - ma.X) * nx + (md.Y - ma.Y) * ny);

        double bell = Math.Sin(progress * Math.PI);
        double castShadowWidth = twoPage
            ? Math.Clamp(flapDepth * 0.42, 10.0, 48.0) * bell
            : Math.Clamp(flapDepth * 0.42, 14.0, 56.0) * (0.45 + 0.55 * bell);
        double frontEdgeShadowWidth = twoPage
            ? Math.Clamp(flapDepth * 0.16, 5.0, 16.0) * bell
            : Math.Clamp(flapDepth * 0.16, 6.0, 18.0) * (0.40 + 0.60 * bell);
        double backLightingOpacity = twoPage ? Math.Min(1.0, bell * 1.45) : 1.0;

        return new PageCurlState(
            Width: width,
            Height: height,
            Corner: corner,
            IsFlat: false,
            IsComplete: false,
            IsHorizontal: false,
            Progress: progress,
            A: ma, B: mb, C: mc, D: md, E: me, F: mf, G: mg, H: mh, I: mi, J: mj, K: mk,
            FoldX: md.X,
            BackLeftX: ma.X,
            NormalX: nx,
            NormalY: ny,
            RidgeAnchor: ridgeAnchor,
            FlapDepth: flapDepth,
            CastShadowWidth: castShadowWidth,
            FrontEdgeShadowWidth: frontEdgeShadowWidth,
            Reflection: reflection,
            TwoPage: twoPage,
            BackTransform: backTransform,
            BackLightingOpacity: backLightingOpacity);
    }

    private static PageCurlState SolveHorizontal(
        double width,
        double height,
        double u,
        double progress,
        PageCurlCorner corner,
        bool twoPage)
    {
        double axisX = width - 0.5 * u;
        double backLeftX = width - u;
        double foldX;
        if (twoPage)
        {
            double spineX = width * 0.5;
            double deltaC = Math.Min(0.25 * u, Math.Max(0.0, axisX - spineX));
            foldX = Math.Clamp(axisX - 0.5 * deltaC, spineX, width);
        }
        else
        {
            foldX = Math.Clamp(width - FoldRidgeFactor * u, 0.0, width);
        }
        var reflection = MakeReflection(new CurlPt(axisX, height * 0.5), 1.0, 0.0);
        var backTransform = twoPage ? ComposeWithSpineMirror(reflection, width) : reflection;
        double flapDepth = Math.Max(4.0, foldX - backLeftX);
        double bell = Math.Sin(progress * Math.PI);
        double castShadowWidth = twoPage
            ? Math.Clamp(flapDepth * 0.42, 10.0, 46.0) * bell
            : Math.Clamp(flapDepth * 0.42, 14.0, 52.0) * (0.45 + 0.55 * bell);
        double frontEdgeShadowWidth = twoPage
            ? Math.Clamp(flapDepth * 0.16, 5.0, 15.0) * bell
            : Math.Clamp(flapDepth * 0.16, 6.0, 16.0) * (0.40 + 0.60 * bell);
        double backLightingOpacity = twoPage ? Math.Min(1.0, bell * 1.45) : 1.0;
        var z = new CurlPt(0, 0);

        return new PageCurlState(
            Width: width,
            Height: height,
            Corner: corner,
            IsFlat: false,
            IsComplete: false,
            IsHorizontal: true,
            Progress: progress,
            A: new CurlPt(backLeftX, height),
            B: z, C: z,
            D: new CurlPt(foldX, height),
            E: new CurlPt(axisX, height),
            F: new CurlPt(width, height),
            G: new CurlPt(axisX, height * 0.5),
            H: new CurlPt(axisX, 0),
            I: new CurlPt(foldX, 0),
            J: z, K: z,
            FoldX: foldX,
            BackLeftX: backLeftX,
            NormalX: 1.0,
            NormalY: 0.0,
            RidgeAnchor: new CurlPt(foldX, height * 0.5),
            FlapDepth: flapDepth,
            CastShadowWidth: castShadowWidth,
            FrontEdgeShadowWidth: frontEdgeShadowWidth,
            Reflection: reflection,
            TwoPage: twoPage,
            BackTransform: backTransform,
            BackLightingOpacity: backLightingOpacity);
    }

    private static PageCurlState EmptyState(double width, double height, PageCurlCorner corner, bool complete, bool twoPage)
    {
        double edgeX = complete ? (twoPage ? width * 0.5 : 0.0) : width;
        double backLeft = complete ? 0.0 : width;
        var z = new CurlPt(0, 0);
        return new PageCurlState(
            Width: width,
            Height: height,
            Corner: corner,
            IsFlat: !complete,
            IsComplete: complete,
            IsHorizontal: true,
            Progress: complete ? 1.0 : 0.0,
            A: new CurlPt(backLeft, height),
            B: z, C: z, D: new CurlPt(edgeX, height), E: z,
            F: new CurlPt(width, height),
            G: z, H: z, I: new CurlPt(edgeX, 0), J: z, K: z,
            FoldX: edgeX,
            BackLeftX: backLeft,
            NormalX: 1.0,
            NormalY: 0.0,
            RidgeAnchor: new CurlPt(edgeX, height * 0.5),
            FlapDepth: 0.0,
            CastShadowWidth: 0.0,
            FrontEdgeShadowWidth: 0.0,
            Reflection: CurlTransform.Identity,
            TwoPage: twoPage,
            BackTransform: CurlTransform.Identity,
            BackLightingOpacity: 0.0);
    }

    /// <summary>
    /// Composes page-fold reflection <paramref name="reflection"/> with horizontal mirror across the center
    /// book spine <c>x = width / 2</c> (<c>(x, y) -&gt; (width - x, y)</c>), producing a rigid orientation-preserving
    /// transform (<c>det = +1</c>) that maps the next spread's left page <c>[0, W/2]</c> right-side-up onto the
    /// curled-back leaf underside and converges to identity at <c>progress = 1</c>.
    /// </summary>
    public static CurlTransform ComposeWithSpineMirror(CurlTransform reflection, double width) => new(
        A: -reflection.A,
        B: -reflection.B,
        C: reflection.C,
        D: reflection.D,
        Tx: reflection.A * width + reflection.Tx,
        Ty: reflection.B * width + reflection.Ty);

    public static CurlTransform MakeReflection(CurlPt point, double nx, double ny)
    {
        double dot = point.X * nx + point.Y * ny;
        double a = 1.0 - 2.0 * nx * nx;
        double b = -2.0 * nx * ny;
        double d = 1.0 - 2.0 * ny * ny;
        return new CurlTransform(A: a, B: b, C: b, D: d, Tx: 2.0 * dot * nx, Ty: 2.0 * dot * ny);
    }

    public static CurlPt? Intersect(CurlPt p1, CurlPt p2, CurlPt p3, CurlPt p4)
    {
        double a1 = p2.Y - p1.Y;
        double b1 = p1.X - p2.X;
        double c1 = a1 * p1.X + b1 * p1.Y;

        double a2 = p4.Y - p3.Y;
        double b2 = p3.X - p4.X;
        double c2 = a2 * p3.X + b2 * p3.Y;

        double det = a1 * b2 - a2 * b1;
        if (Math.Abs(det) <= 1e-5) return null;
        return new CurlPt((b2 * c1 - b1 * c2) / det, (a1 * c2 - a2 * c1) / det);
    }

    private static CurlPt ProjectCenterOntoLine(CurlPt point, double nx, double ny, double width, double height)
    {
        double cx = width * 0.5;
        double cy = height * 0.5;
        double tx = -ny;
        double ty = nx;
        double proj = (cx - point.X) * tx + (cy - point.Y) * ty;
        return new CurlPt(point.X + proj * tx, point.Y + proj * ty);
    }

    /// <summary>
    /// Builds viewport-clipped closed polygons for <c>pathA</c> (curled-away corner) and
    /// <c>pathBack</c> (curled-back underside), strictly bounded inside <c>[0, W] x [0, H]</c>
    /// so WinUI 3 <c>Path.Fill</c> <c>ImageBrush</c> bounding boxes stay exact.
    /// </summary>
    public static (List<CurlPt> PathA, List<CurlPt> PathBack) BuildClippedPolygons(PageCurlState s, int curveSamples = 14)
    {
        if (s.IsFlat || s.IsComplete || s.Width <= 1 || s.Height <= 1)
            return (new List<CurlPt>(), new List<CurlPt>());

        if (s.IsHorizontal)
        {
            var polyA = new List<CurlPt>(4)
            {
                new(s.FoldX, 0),
                new(s.Width, 0),
                new(s.Width, s.Height),
                new(s.FoldX, s.Height),
            };
            double left = Math.Max(0.0, s.BackLeftX);
            var polyBack = s.FoldX - left > 0.25
                ? new List<CurlPt>(4) { new(left, 0), new(s.FoldX, 0), new(s.FoldX, s.Height), new(left, s.Height) }
                : new List<CurlPt>();
            return (polyA, polyBack);
        }

        // Sample PathA: c -> quad(e, b) -> a -> k -> quad(h, j) -> f
        var rawA = new List<CurlPt>(curveSamples * 2 + 5) { s.C };
        AppendQuadBezier(rawA, s.C, s.E, s.B, curveSamples);
        rawA.Add(s.A);
        rawA.Add(s.K);
        AppendQuadBezier(rawA, s.K, s.H, s.J, curveSamples);
        rawA.Add(s.F);

        // Sample PathBack: d -> quad((e+b)/2, b) -> a -> k -> quad((h+k)/2, i)
        var ebMid = new CurlPt((s.E.X + s.B.X) * 0.5, (s.E.Y + s.B.Y) * 0.5);
        var hkMid = new CurlPt((s.H.X + s.K.X) * 0.5, (s.H.Y + s.K.Y) * 0.5);
        var rawBack = new List<CurlPt>(curveSamples * 2 + 4) { s.D };
        AppendQuadBezier(rawBack, s.D, ebMid, s.B, curveSamples);
        rawBack.Add(s.A);
        rawBack.Add(s.K);
        AppendQuadBezier(rawBack, s.K, hkMid, s.I, curveSamples);

        return (ClipPolygonToViewport(rawA, s.Width, s.Height), ClipPolygonToViewport(rawBack, s.Width, s.Height));
    }

    private static void AppendQuadBezier(List<CurlPt> dest, CurlPt p0, CurlPt ctrl, CurlPt p2, int steps)
    {
        for (int step = 1; step <= steps; step++)
        {
            double t = (double)step / steps;
            double omt = 1.0 - t;
            double x = omt * omt * p0.X + 2.0 * omt * t * ctrl.X + t * t * p2.X;
            double y = omt * omt * p0.Y + 2.0 * omt * t * ctrl.Y + t * t * p2.Y;
            dest.Add(new CurlPt(x, y));
        }
    }

    /// <summary>Sutherland-Hodgman clip against axis-aligned viewport rectangle <c>[0, W] x [0, H]</c>.</summary>
    public static List<CurlPt> ClipPolygonToViewport(IReadOnlyList<CurlPt> input, double width, double height)
    {
        if (input.Count < 3) return new List<CurlPt>();
        var poly = new List<CurlPt>(input);
        poly = ClipEdge(poly, p => p.X >= 0, (a, b) => IntersectX(a, b, 0));
        poly = ClipEdge(poly, p => p.X <= width, (a, b) => IntersectX(a, b, width));
        poly = ClipEdge(poly, p => p.Y >= 0, (a, b) => IntersectY(a, b, 0));
        poly = ClipEdge(poly, p => p.Y <= height, (a, b) => IntersectY(a, b, height));
        return poly.Count >= 3 ? poly : new List<CurlPt>();
    }

    private static List<CurlPt> ClipEdge(
        List<CurlPt> poly,
        Func<CurlPt, bool> inside,
        Func<CurlPt, CurlPt, CurlPt> intersect)
    {
        int n = poly.Count;
        if (n == 0) return poly;
        var output = new List<CurlPt>(n + 2);
        var prev = poly[n - 1];
        bool prevIn = inside(prev);
        for (int idx = 0; idx < n; idx++)
        {
            var cur = poly[idx];
            bool curIn = inside(cur);
            if (curIn)
            {
                if (!prevIn) output.Add(intersect(prev, cur));
                output.Add(cur);
            }
            else if (prevIn)
            {
                output.Add(intersect(prev, cur));
            }
            prev = cur;
            prevIn = curIn;
        }
        return output;
    }

    private static CurlPt IntersectX(CurlPt a, CurlPt b, double x)
    {
        double dx = b.X - a.X;
        double t = Math.Abs(dx) > 1e-9 ? (x - a.X) / dx : 0.0;
        return new CurlPt(x, a.Y + (b.Y - a.Y) * t);
    }

    private static CurlPt IntersectY(CurlPt a, CurlPt b, double y)
    {
        double dy = b.Y - a.Y;
        double t = Math.Abs(dy) > 1e-9 ? (y - a.Y) / dy : 0.0;
        return new CurlPt(a.X + (b.X - a.X) * t, y);
    }

    /// <summary>
    /// Computes the exact WinUI 3 <c>ImageBrush.Transform</c> matrix for a <c>Path</c> whose geometry
    /// bounding box is <c>[minX, maxX] x [minY, maxY]</c>.
    ///
    /// In WinUI 3 XAML, <c>ImageBrush(Stretch.Fill)</c> maps source pixels <c>[0, W] x [0, H]</c>
    /// into the Path's brush-local box <c>[0, bw] x [0, bh]</c> (rendered at Canvas offset
    /// <c>+(minX, minY)</c>), and <c>ImageBrush.Transform</c> operates in that same brush-local space:
    /// <c>q_local = T(S_local⁻¹(q_s)) - (minX, minY)</c>.
    /// </summary>
    public static BrushMatrix2D? ComputeBackBrushMatrix(
        PageCurlState state,
        IReadOnlyList<CurlPt> backPolygon,
        bool useBackTransform = true)
    {
        if (backPolygon.Count < 3 || state.Width <= 1 || state.Height <= 1) return null;
        double minX = double.PositiveInfinity, maxX = double.NegativeInfinity;
        double minY = double.PositiveInfinity, maxY = double.NegativeInfinity;
        for (int idx = 0; idx < backPolygon.Count; idx++)
        {
            var pt = backPolygon[idx];
            if (pt.X < minX) minX = pt.X;
            if (pt.X > maxX) maxX = pt.X;
            if (pt.Y < minY) minY = pt.Y;
            if (pt.Y > maxY) maxY = pt.Y;
        }
        double bw = maxX - minX;
        double bh = maxY - minY;
        if (bw <= 0.5 || bh <= 0.5) return null;

        double sx = state.Width / bw;
        double sy = state.Height / bh;

        var r = (state.TwoPage && useBackTransform) ? state.EffectiveBackTransform : state.Reflection;
        return new BrushMatrix2D(
            M11: r.A * sx,
            M12: r.B * sx,
            M21: r.C * sy,
            M22: r.D * sy,
            OffsetX: r.Tx - minX,
            OffsetY: r.Ty - minY);
    }
}
