using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.UI;
using Yuyue.Reader;
using XamlPath = Microsoft.UI.Xaml.Shapes.Path;
using XamlRectangle = Microsoft.UI.Xaml.Shapes.Rectangle;

namespace Yuyue.UI.Reader;

/// <summary>
/// GPU-composited WinUI 3 overlay rendering both <see cref="PageTurnStyle.Cover"/> (sliding cover
/// with dynamic trailing shadow) and <see cref="PageTurnStyle.Curl"/> (Bezier/cylindrical page curl
/// with mirrored paper bleed-through, specular lighting, and multi-layer shadows) over WebView2.
/// </summary>
public sealed class PageTurnOverlay : Grid, IDisposable
{
    private readonly record struct SnapshotKey(uint Section, int Page, int Width, int Height, int Version);

    private enum ActiveKind { None, Frozen, Cover, Curl }

    private static readonly (Color Color, double Offset)[] CastStopsDark =
    {
        (Color.FromArgb(143, 0, 0, 0), 0.0),
        (Color.FromArgb(76, 0, 0, 0), 0.28),
        (Color.FromArgb(26, 0, 0, 0), 0.65),
        (Color.FromArgb(0, 0, 0, 0), 1.0),
    };
    private static readonly (Color Color, double Offset)[] CastStopsLight =
    {
        (Color.FromArgb(77, 0, 0, 0), 0.0),
        (Color.FromArgb(36, 0, 0, 0), 0.28),
        (Color.FromArgb(10, 0, 0, 0), 0.65),
        (Color.FromArgb(0, 0, 0, 0), 1.0),
    };
    private static readonly (Color Color, double Offset)[] EdgeStopsDark =
    {
        (Color.FromArgb(87, 0, 0, 0), 0.0),
        (Color.FromArgb(31, 0, 0, 0), 0.45),
        (Color.FromArgb(0, 0, 0, 0), 1.0),
    };
    private static readonly (Color Color, double Offset)[] EdgeStopsLight =
    {
        (Color.FromArgb(38, 0, 0, 0), 0.0),
        (Color.FromArgb(13, 0, 0, 0), 0.45),
        (Color.FromArgb(0, 0, 0, 0), 1.0),
    };
    private static readonly (Color Color, double Offset)[] LightingStopsDark =
    {
        (Color.FromArgb(112, 0, 0, 0), 0.0),
        (Color.FromArgb(36, 0, 0, 0), 0.14),
        (Color.FromArgb(20, 255, 255, 255), 0.33),
        (Color.FromArgb(10, 0, 0, 0), 0.62),
        (Color.FromArgb(41, 0, 0, 0), 0.90),
        (Color.FromArgb(71, 0, 0, 0), 1.0),
    };
    private static readonly (Color Color, double Offset)[] LightingStopsLight =
    {
        (Color.FromArgb(56, 0, 0, 0), 0.0),
        (Color.FromArgb(13, 0, 0, 0), 0.14),
        (Color.FromArgb(82, 255, 255, 255), 0.33),
        (Color.FromArgb(0, 0, 0, 0), 0.62),
        (Color.FromArgb(13, 0, 0, 0), 0.90),
        (Color.FromArgb(33, 0, 0, 0), 1.0),
    };

    // 4-slot LRU page snapshot cache for zero-latency backward Cover/Curl turns.
    private readonly Dictionary<SnapshotKey, BitmapImage> _snapshotCache = new();
    private readonly List<SnapshotKey> _snapshotOrder = new(5);
    private int _snapshotVersion;

    // Shared underneath image (frozen outgoing page during backward turns while WebView2 jumps underneath).
    private readonly Image _underImage = new()
    {
        Stretch = Stretch.Fill,
        HorizontalAlignment = HorizontalAlignment.Stretch,
        VerticalAlignment = VerticalAlignment.Stretch,
        Visibility = Visibility.Collapsed,
    };

    // Cover transition layers.
    private readonly Image _coverImage = new()
    {
        Stretch = Stretch.Fill,
        HorizontalAlignment = HorizontalAlignment.Stretch,
        VerticalAlignment = VerticalAlignment.Stretch,
        Visibility = Visibility.Collapsed,
    };
    private readonly TranslateTransform _coverTransform = new();
    private readonly XamlRectangle _coverShadow = new()
    {
        Width = 22,
        HorizontalAlignment = HorizontalAlignment.Left,
        VerticalAlignment = VerticalAlignment.Stretch,
        Visibility = Visibility.Collapsed,
    };
    private readonly TranslateTransform _coverShadowTransform = new();

    // Realistic page-curl layers (rendered in Z-order: underShadow -> front -> edgeShadows -> back).
    private readonly Canvas _curlHost = new()
    {
        HorizontalAlignment = HorizontalAlignment.Stretch,
        VerticalAlignment = VerticalAlignment.Stretch,
        Visibility = Visibility.Collapsed,
    };
    private readonly XamlPath _underShadowPath = new() { Stretch = Stretch.None };
    private readonly XamlPath _frontPath = new() { Stretch = Stretch.None };
    private readonly XamlPath _frontEdgeShadow1 = new() { Stretch = Stretch.None };
    private readonly XamlPath _frontEdgeShadow2 = new() { Stretch = Stretch.None };
    private readonly XamlPath _backBasePath = new() { Stretch = Stretch.None };
    private readonly XamlPath _backContentPath = new() { Stretch = Stretch.None };
    private readonly XamlPath _backLightingPath = new() { Stretch = Stretch.None };

    private readonly ImageBrush _frontBrush = new() { Stretch = Stretch.Fill };
    private readonly ImageBrush _backContentBrush = new() { Stretch = Stretch.Fill };
    private readonly MatrixTransform _backContentTransform = new();
    private readonly SolidColorBrush _backBaseBrush = new();
    private readonly SolidColorBrush _backRimBrush = new();

    private ActiveKind _activeKind = ActiveKind.None;
    private bool _forward = true;
    private double _durationSec = 0.36;
    private double _width;
    private double _height;
    private bool _isDarkPaper;
    private Stopwatch? _clock;
    private bool _renderingHooked;
    private bool _disposed;

    public bool IsAnimating => _activeKind is ActiveKind.Cover or ActiveKind.Curl;

    public PageTurnOverlay()
    {
        IsHitTestVisible = false;
        Visibility = Visibility.Collapsed;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;

        _coverImage.RenderTransform = _coverTransform;
        _coverShadow.RenderTransform = _coverShadowTransform;
        _coverShadow.Fill = MakeHorizontalShadowBrush(
            Color.FromArgb(56, 0, 0, 0),
            Color.FromArgb(20, 0, 0, 0),
            Color.FromArgb(0, 0, 0, 0));

        _frontPath.Fill = _frontBrush;
        _backBasePath.Fill = _backBaseBrush;
        _backContentBrush.Transform = _backContentTransform;
        _backContentPath.Fill = _backContentBrush;
        _backLightingPath.Stroke = _backRimBrush;
        _backLightingPath.StrokeThickness = 0.75;

        _curlHost.Children.Add(_underShadowPath);
        _curlHost.Children.Add(_frontPath);
        _curlHost.Children.Add(_frontEdgeShadow1);
        _curlHost.Children.Add(_frontEdgeShadow2);
        _curlHost.Children.Add(_backBasePath);
        _curlHost.Children.Add(_backContentPath);
        _curlHost.Children.Add(_backLightingPath);

        Children.Add(_underImage);
        Children.Add(_coverImage);
        Children.Add(_coverShadow);
        Children.Add(_curlHost);
    }

    public void InvalidateSnapshots()
    {
        _snapshotVersion++;
        _snapshotCache.Clear();
        _snapshotOrder.Clear();
    }

    public void StoreSnapshot(uint section, int page, double width, double height, BitmapImage image)
    {
        if (width <= 1 || height <= 1) return;
        var key = new SnapshotKey(section, page, (int)Math.Round(width), (int)Math.Round(height), _snapshotVersion);
        _snapshotCache[key] = image;
        _snapshotOrder.Remove(key);
        _snapshotOrder.Add(key);
        while (_snapshotOrder.Count > 4)
        {
            var oldest = _snapshotOrder[0];
            _snapshotOrder.RemoveAt(0);
            _snapshotCache.Remove(oldest);
        }
    }

    public BitmapImage? TryGetSnapshot(uint section, int page, double width, double height)
    {
        if (width <= 1 || height <= 1) return null;
        var key = new SnapshotKey(section, page, (int)Math.Round(width), (int)Math.Round(height), _snapshotVersion);
        return _snapshotCache.TryGetValue(key, out var img) ? img : null;
    }

    /// <summary>
    /// Freezes the viewport with <paramref name="underImage"/> so the WebView2 underneath can jump
    /// backward without any visual flash before the backward Cover/Curl animation begins.
    /// </summary>
    public void Freeze(BitmapImage underImage, double width, double height)
    {
        if (_disposed || width <= 1 || height <= 1) return;
        UnhookRendering();
        _width = width;
        _height = height;
        UpdateClip(width, height);
        _activeKind = ActiveKind.Frozen;
        _underImage.Source = underImage;
        _underImage.Visibility = Visibility.Visible;
        _coverImage.Visibility = Visibility.Collapsed;
        _coverShadow.Visibility = Visibility.Collapsed;
        _curlHost.Visibility = Visibility.Collapsed;
        Visibility = Visibility.Visible;
    }

    public void PlayCover(
        bool forward,
        BitmapImage movingImage,
        BitmapImage? underImage,
        double width,
        double height)
    {
        if (_disposed || width <= 1 || height <= 1)
        {
            Cancel();
            return;
        }
        UnhookRendering();
        _width = width;
        _height = height;
        UpdateClip(width, height);
        _activeKind = ActiveKind.Cover;
        _forward = forward;
        _durationSec = 0.25;

        _curlHost.Visibility = Visibility.Collapsed;
        if (underImage is not null)
        {
            _underImage.Source = underImage;
            _underImage.Visibility = Visibility.Visible;
        }
        else
        {
            _underImage.Source = null;
            _underImage.Visibility = Visibility.Collapsed;
        }

        _coverImage.Source = movingImage;
        _coverImage.Visibility = Visibility.Visible;
        _coverShadow.Visibility = Visibility.Visible;
        Visibility = Visibility.Visible;

        RenderCover(0.0);
        _clock = Stopwatch.StartNew();
        HookRendering();
    }

    public void PlayCurl(
        bool forward,
        BitmapImage curlImage,
        BitmapImage? underImage,
        Color paperBackground,
        double width,
        double height)
    {
        if (_disposed || width <= 1 || height <= 1)
        {
            Cancel();
            return;
        }
        UnhookRendering();
        _width = width;
        _height = height;
        UpdateClip(width, height);
        ApplyPaperPalette(paperBackground);

        _activeKind = ActiveKind.Curl;
        _forward = forward;
        _durationSec = 0.36;

        _coverImage.Source = null;
        _coverImage.Visibility = Visibility.Collapsed;
        _coverShadow.Visibility = Visibility.Collapsed;

        if (underImage is not null)
        {
            _underImage.Source = underImage;
            _underImage.Visibility = Visibility.Visible;
        }
        else
        {
            _underImage.Source = null;
            _underImage.Visibility = Visibility.Collapsed;
        }

        _frontBrush.ImageSource = curlImage;
        _backContentBrush.ImageSource = curlImage;
        _curlHost.Width = width;
        _curlHost.Height = height;
        _curlHost.Visibility = Visibility.Visible;
        Visibility = Visibility.Visible;

        RenderCurl(forward ? 0.0 : 1.0);
        _clock = Stopwatch.StartNew();
        HookRendering();
    }

    public void Cancel()
    {
        UnhookRendering();
        _clock = null;
        _activeKind = ActiveKind.None;
        Visibility = Visibility.Collapsed;
        _underImage.Source = null;
        _underImage.Visibility = Visibility.Collapsed;
        _coverImage.Source = null;
        _coverImage.Visibility = Visibility.Collapsed;
        _coverShadow.Visibility = Visibility.Collapsed;
        _curlHost.Visibility = Visibility.Collapsed;
        _frontBrush.ImageSource = null;
        _backContentBrush.ImageSource = null;
        _frontPath.Data = null;
        _underShadowPath.Data = null;
        _frontEdgeShadow1.Data = null;
        _frontEdgeShadow2.Data = null;
        _backBasePath.Data = null;
        _backContentPath.Data = null;
        _backLightingPath.Data = null;
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        Cancel();
        InvalidateSnapshots();
    }

    private void HookRendering()
    {
        if (_renderingHooked) return;
        _renderingHooked = true;
        CompositionTarget.Rendering += OnRendering;
    }

    private void UnhookRendering()
    {
        if (!_renderingHooked) return;
        _renderingHooked = false;
        CompositionTarget.Rendering -= OnRendering;
    }

    private void OnRendering(object? sender, object e)
    {
        if (_disposed || _clock is null || _activeKind is ActiveKind.None or ActiveKind.Frozen)
        {
            UnhookRendering();
            return;
        }

        double rawT = Math.Clamp(_clock.Elapsed.TotalSeconds / Math.Max(0.01, _durationSec), 0.0, 1.0);
        if (_activeKind == ActiveKind.Cover)
        {
            double eased = 1.0 - Math.Pow(1.0 - rawT, 2.5);
            RenderCover(eased);
        }
        else if (_activeKind == ActiveKind.Curl)
        {
            double eased = 1.0 - Math.Pow(1.0 - rawT, 2.3);
            double curlFraction = _forward ? eased : (1.0 - eased);
            RenderCurl(curlFraction);
        }

        if (rawT >= 1.0)
            Cancel();
    }

    private void RenderCover(double progress)
    {
        double p = Math.Clamp(progress, 0.0, 1.0);
        double x = _forward ? (-p * _width) : ((-1.0 + p) * _width);
        _coverTransform.X = x;
        _coverShadowTransform.X = x + _width;
        double bell = Math.Max(0.0, 1.0 - Math.Abs(p * 2.0 - 1.0));
        _coverShadow.Opacity = (p <= 0.002 || p >= 0.998) ? 0.0 : (0.35 + 0.65 * bell);
    }

    private void RenderCurl(double curlFraction)
    {
        var pt = PageCurlMath.TapTouchPoint(curlFraction, _width, _height);
        var state = PageCurlMath.Solve(_width, _height, pt.X, pt.Y, PageCurlCorner.BottomRight);

        if (state.IsFlat)
        {
            _underShadowPath.Visibility = Visibility.Collapsed;
            _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;

            _frontPath.Visibility = Visibility.Visible;
            _frontPath.Data = BuildRectGeometry(_width, _height);
            return;
        }

        if (state.IsComplete)
        {
            _underShadowPath.Visibility = Visibility.Collapsed;
            _frontPath.Visibility = Visibility.Collapsed;
            _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;
            return;
        }

        var (polyA, polyBack) = PageCurlMath.BuildClippedPolygons(state);
        if (polyA.Count < 3)
        {
            _frontPath.Visibility = Visibility.Visible;
            _frontPath.Data = BuildRectGeometry(_width, _height);
            _underShadowPath.Visibility = Visibility.Collapsed;
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;
            return;
        }

        // 1. Cast shadow on revealed destination page (clipped to `polyA`, occluded underneath opaque `polyBack`).
        if (state.CastShadowWidth > 0.5)
        {
            _underShadowPath.Visibility = Visibility.Visible;
            _underShadowPath.Data = BuildPolygonGeometry(polyA);
            _underShadowPath.Fill = MakeAbsoluteGradient(
                new Point(state.RidgeAnchor.X, state.RidgeAnchor.Y),
                new Point(
                    state.RidgeAnchor.X + state.NormalX * state.CastShadowWidth,
                    state.RidgeAnchor.Y + state.NormalY * state.CastShadowWidth),
                _isDarkPaper ? CastStopsDark : CastStopsLight);
        }
        else
        {
            _underShadowPath.Visibility = Visibility.Collapsed;
        }

        // 2. Flat front of curling page (`[0, W] x [0, H] - polyA`) via EvenOdd fill rule.
        // Outer viewport rect guarantees exact `(0, 0, W, H)` geometry bounds for `ImageBrush(Stretch.Fill)`.
        _frontPath.Visibility = Visibility.Visible;
        _frontPath.Data = BuildFrontCutGeometry(_width, _height, polyA);

        // 3. Soft lifted-lip drop shadows onto the flat front page.
        if (state.IsHorizontal)
        {
            if (state.BackLeftX > 0.5 && state.FrontEdgeShadowWidth > 0.5)
            {
                double left = Math.Max(0.0, state.BackLeftX - state.FrontEdgeShadowWidth);
                var strip = new List<CurlPt>(4)
                {
                    new(left, 0), new(state.BackLeftX, 0), new(state.BackLeftX, _height), new(left, _height),
                };
                _frontEdgeShadow1.Visibility = Visibility.Visible;
                _frontEdgeShadow1.Data = BuildPolygonGeometry(strip);
                _frontEdgeShadow1.Fill = MakeAbsoluteGradient(
                    new Point(state.BackLeftX, 0),
                    new Point(state.BackLeftX - state.FrontEdgeShadowWidth, 0),
                    EdgeShadowStops());
            }
            else
            {
                _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            }
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
        }
        else if (state.FrontEdgeShadowWidth > 0.5)
        {
            UpdateEdgeShadowPath(_frontEdgeShadow1, state.A, state.B, state.F, state.FrontEdgeShadowWidth);
            UpdateEdgeShadowPath(_frontEdgeShadow2, state.A, state.K, state.F, state.FrontEdgeShadowWidth);
        }
        else
        {
            _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
        }

        // 4. Curled-back underside (`polyBack`): opaque paper base + mirrored ink bleed-through + cylindrical sheen.
        if (polyBack.Count >= 3)
        {
            _backBasePath.Visibility = Visibility.Visible;
            _backBasePath.Data = BuildPolygonGeometry(polyBack);

            var backMatrix = PageCurlMath.ComputeBackBrushMatrix(state, polyBack);
            if (backMatrix is { } m)
            {
                _backContentPath.Visibility = Visibility.Visible;
                _backContentPath.Data = BuildPolygonGeometry(polyBack);
                _backContentTransform.Matrix = new Matrix(m.M11, m.M12, m.M21, m.M22, m.OffsetX, m.OffsetY);
            }
            else
            {
                _backContentPath.Visibility = Visibility.Collapsed;
            }

            double depth = Math.Max(4.0, state.FlapDepth);
            _backLightingPath.Visibility = Visibility.Visible;
            _backLightingPath.Data = BuildPolygonGeometry(polyBack);
            _backLightingPath.Fill = MakeAbsoluteGradient(
                new Point(state.RidgeAnchor.X, state.RidgeAnchor.Y),
                new Point(
                    state.RidgeAnchor.X - state.NormalX * depth,
                    state.RidgeAnchor.Y - state.NormalY * depth),
                _isDarkPaper ? LightingStopsDark : LightingStopsLight);
        }
        else
        {
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;
        }
    }

    private void UpdateEdgeShadowPath(XamlPath target, CurlPt p0, CurlPt p1, CurlPt corner, double shadowWidth)
    {
        double dx = p1.X - p0.X;
        double dy = p1.Y - p0.Y;
        double len = Math.Sqrt(dx * dx + dy * dy);
        if (len <= 1.0)
        {
            target.Visibility = Visibility.Collapsed;
            return;
        }
        double nx = -dy / len;
        double ny = dx / len;
        if (nx * (corner.X - p0.X) + ny * (corner.Y - p0.Y) > 0)
        {
            nx = -nx;
            ny = -ny;
        }
        double ux = dx / len;
        double uy = dy / len;
        const double pad = 10.0;
        var s0 = new CurlPt(p0.X - ux * pad, p0.Y - uy * pad);
        var s1 = new CurlPt(p1.X + ux * pad, p1.Y + uy * pad);
        double ox = nx * shadowWidth;
        double oy = ny * shadowWidth;

        var quad = PageCurlMath.ClipPolygonToViewport(
            new CurlPt[] { s0, s1, new(s1.X + ox, s1.Y + oy), new(s0.X + ox, s0.Y + oy) },
            _width,
            _height);
        if (quad.Count < 3)
        {
            target.Visibility = Visibility.Collapsed;
            return;
        }

        double midX = (p0.X + p1.X) * 0.5;
        double midY = (p0.Y + p1.Y) * 0.5;
        target.Visibility = Visibility.Visible;
        target.Data = BuildPolygonGeometry(quad);
        target.Fill = MakeAbsoluteGradient(
            new Point(midX, midY),
            new Point(midX + ox, midY + oy),
            EdgeShadowStops());
    }

    private (Color Color, double Offset)[] EdgeShadowStops() => _isDarkPaper ? EdgeStopsDark : EdgeStopsLight;

    private void ApplyPaperPalette(Color bg)
    {
        double r = bg.R / 255.0;
        double g = bg.G / 255.0;
        double b = bg.B / 255.0;
        double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        _isDarkPaper = lum < 0.45;

        byte backR, backG, backB;
        if (_isDarkPaper)
        {
            backR = (byte)Math.Round(Math.Min(1.0, r + 0.045) * 255.0);
            backG = (byte)Math.Round(Math.Min(1.0, g + 0.043) * 255.0);
            backB = (byte)Math.Round(Math.Min(1.0, b + 0.040) * 255.0);
        }
        else
        {
            backR = (byte)Math.Round(Math.Max(0.0, r * 0.962) * 255.0);
            backG = (byte)Math.Round(Math.Max(0.0, g * 0.958) * 255.0);
            backB = (byte)Math.Round(Math.Max(0.0, b * 0.946) * 255.0);
        }
        _backBaseBrush.Color = Color.FromArgb(255, backR, backG, backB);
        _backRimBrush.Color = _isDarkPaper ? Color.FromArgb(36, 255, 255, 255) : Color.FromArgb(28, 0, 0, 0);
        _backContentBrush.Opacity = _isDarkPaper ? 0.16 : 0.20;
    }

    private void UpdateClip(double width, double height)
    {
        Clip = new RectangleGeometry { Rect = new Rect(0, 0, width, height) };
    }

    private static PathGeometry BuildRectGeometry(double width, double height)
    {
        var geo = new PathGeometry();
        geo.Figures.Add(MakePolygonFigure(new CurlPt[] { new(0, 0), new(width, 0), new(width, height), new(0, height) }));
        return geo;
    }

    private static PathGeometry BuildPolygonGeometry(IReadOnlyList<CurlPt> poly)
    {
        var geo = new PathGeometry();
        geo.Figures.Add(MakePolygonFigure(poly));
        return geo;
    }

    private static PathGeometry BuildFrontCutGeometry(double width, double height, IReadOnlyList<CurlPt> hole)
    {
        var geo = new PathGeometry { FillRule = FillRule.EvenOdd };
        geo.Figures.Add(MakePolygonFigure(new CurlPt[] { new(0, 0), new(width, 0), new(width, height), new(0, height) }));
        geo.Figures.Add(MakePolygonFigure(hole));
        return geo;
    }

    private static PathFigure MakePolygonFigure(IReadOnlyList<CurlPt> poly)
    {
        var fig = new PathFigure
        {
            StartPoint = new Point(poly[0].X, poly[0].Y),
            IsClosed = true,
            IsFilled = true,
        };
        var seg = new PolyLineSegment();
        for (int i = 1; i < poly.Count; i++)
            seg.Points.Add(new Point(poly[i].X, poly[i].Y));
        fig.Segments.Add(seg);
        return fig;
    }

    private static LinearGradientBrush MakeAbsoluteGradient(
        Point start,
        Point end,
        IReadOnlyList<(Color Color, double Offset)> stops)
    {
        var brush = new LinearGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            StartPoint = start,
            EndPoint = end,
        };
        for (int i = 0; i < stops.Count; i++)
            brush.GradientStops.Add(new GradientStop { Color = stops[i].Color, Offset = stops[i].Offset });
        return brush;
    }

    private static LinearGradientBrush MakeHorizontalShadowBrush(Color c0, Color c1, Color c2)
    {
        var brush = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0.5),
            EndPoint = new Point(1, 0.5),
        };
        brush.GradientStops.Add(new GradientStop { Color = c0, Offset = 0.0 });
        brush.GradientStops.Add(new GradientStop { Color = c1, Offset = 0.45 });
        brush.GradientStops.Add(new GradientStop { Color = c2, Offset = 1.0 });
        return brush;
    }
}
