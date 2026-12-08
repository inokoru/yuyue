using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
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
    private readonly LinearGradientBrush _coverShadowBrush;

    // Realistic page-curl layers (rendered in Z-order: underShadow -> front -> edgeShadows -> back).
    private readonly Canvas _curlHost = new()
    {
        HorizontalAlignment = HorizontalAlignment.Left,
        VerticalAlignment = VerticalAlignment.Top,
        UseLayoutRounding = false,
        Visibility = Visibility.Collapsed,
    };
    private readonly XamlPath _underShadowPath = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _frontPath = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _frontEdgeShadow1 = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _frontEdgeShadow2 = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _backBasePath = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _backContentPath = new() { Stretch = Stretch.None, UseLayoutRounding = false };
    private readonly XamlPath _backLightingPath = new() { Stretch = Stretch.None, UseLayoutRounding = false };

    private readonly ImageBrush _frontBrush = new() { Stretch = Stretch.Fill };
    private readonly ImageBrush _backContentBrush = new() { Stretch = Stretch.Fill };
    private readonly MatrixTransform _backContentTransform = new();
    private readonly SolidColorBrush _backBaseBrush = new();
    private readonly SolidColorBrush _backRimBrush = new();
    private readonly LinearGradientBrush _underShadowBrush = new() { MappingMode = BrushMappingMode.Absolute };
    private readonly LinearGradientBrush _frontEdgeBrush1 = new() { MappingMode = BrushMappingMode.Absolute };
    private readonly LinearGradientBrush _frontEdgeBrush2 = new() { MappingMode = BrushMappingMode.Absolute };
    private readonly LinearGradientBrush _backLightingBrush = new() { MappingMode = BrushMappingMode.Absolute };

    private ActiveKind _activeKind = ActiveKind.None;
    private bool _forward = true;
    private bool _rtl;
    private bool _twoPage;
    private bool _hasBackImage;
    private double _durationSec = 0.36;
    private double _startProgress;
    private double _currentProgress;
    private bool _accelerated;
    private BitmapImage? _destinationImage;
    private TaskCompletionSource<bool>? _playTcs;
    private double _width;
    private double _height;
    private bool _isDarkPaper;
    private bool? _gradientPaletteDark;
    private Stopwatch? _clock;
    private bool _renderingHooked;
    private bool _disposed;

    public bool IsAnimating => _activeKind is ActiveKind.Cover or ActiveKind.Curl;

    /// <summary>
    /// Optional callback queried when an animation reaches 100%: when true and a destination snapshot
    /// is available, the overlay stays seamlessly frozen on the destination page in DWM so the next
    /// queued rapid page-turn starts with zero re-commit latency and zero flat gap.
    /// </summary>
    public Func<bool>? ShouldHoldDestinationOnComplete { get; set; }

    public PageTurnOverlay()
    {
        IsHitTestVisible = false;
        Visibility = Visibility.Collapsed;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;

        _coverImage.RenderTransform = _coverTransform;
        _coverShadow.RenderTransform = _coverShadowTransform;
        _coverShadowBrush = MakeHorizontalShadowBrush(
            Color.FromArgb(56, 0, 0, 0),
            Color.FromArgb(20, 0, 0, 0),
            Color.FromArgb(0, 0, 0, 0));
        _coverShadow.Fill = _coverShadowBrush;

        _underShadowPath.Fill = _underShadowBrush;
        _frontPath.Fill = _frontBrush;
        _frontEdgeShadow1.Fill = _frontEdgeBrush1;
        _frontEdgeShadow2.Fill = _frontEdgeBrush2;
        _backBasePath.Fill = _backBaseBrush;
        _backBasePath.Stroke = _backRimBrush;
        _backBasePath.StrokeThickness = 0.75;
        _backContentBrush.Transform = _backContentTransform;
        _backContentPath.Fill = _backContentBrush;
        _backLightingPath.Fill = _backLightingBrush;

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
    /// Freezes the viewport with <paramref name="underImage"/> so the WebView2 underneath can turn
    /// without any visual flash before the Cover/Curl animation begins. When <paramref name="prepareCurl"/>
    /// is true (forward Curl), pre-mounts <c>_frontPath</c> with <paramref name="underImage"/> so swapping
    /// <c>_underImage</c> to the destination page in <see cref="PlayCurl"/> happens invisibly behind it.
    /// </summary>
    public void Freeze(BitmapImage underImage, double width, double height, bool prepareCurl = false)
    {
        if (_disposed || width <= 1 || height <= 1) return;
        UnhookRendering();
        _width = width;
        _height = height;
        UpdateClip(width, height);
        _activeKind = ActiveKind.Frozen;
        if (!ReferenceEquals(_underImage.Source, underImage))
            _underImage.Source = underImage;
        _underImage.Visibility = Visibility.Visible;
        _coverImage.Visibility = Visibility.Collapsed;
        _coverShadow.Visibility = Visibility.Collapsed;
        if (prepareCurl)
        {
            if (!ReferenceEquals(_frontBrush.ImageSource, underImage))
                _frontBrush.ImageSource = underImage;
            _underShadowPath.Visibility = Visibility.Collapsed;
            _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;
            _frontPath.Data = BuildRectGeometry(width, height);
            _frontPath.Visibility = Visibility.Visible;
            _curlHost.Width = width;
            _curlHost.Height = height;
            _curlHost.Visibility = Visibility.Visible;
        }
        else
        {
            _curlHost.Visibility = Visibility.Collapsed;
        }
        Visibility = Visibility.Visible;
    }

    /// <summary>
    /// Freezes the viewport with <paramref name="underImage"/> and waits until XAML + DirectComposition
    /// have actually committed and presented the opaque overlay to DWM. Without this barrier, calling
    /// <c>WebView2</c> scroll immediately lets Chromium's independent composition visual present the
    /// destination page 1-2 frames before XAML's freeze layer appears on screen.
    /// </summary>
    public async Task FreezeAndWaitAsync(
        BitmapImage underImage,
        double width,
        double height,
        bool prepareCurl = false)
    {
        bool alreadyPresentingSamePage =
            Visibility == Visibility.Visible
            && _underImage.Visibility == Visibility.Visible
            && ReferenceEquals(_underImage.Source, underImage)
            && (!prepareCurl || (_curlHost.Visibility == Visibility.Visible
                && _frontPath.Visibility == Visibility.Visible
                && ReferenceEquals(_frontBrush.ImageSource, underImage)));

        Freeze(underImage, width, height, prepareCurl);
        if (_disposed || Visibility != Visibility.Visible || alreadyPresentingSamePage) return;
        try
        {
            UpdateLayout();
            // Two Rendering ticks guarantee at least one complete post-Rendering XAML layout/raster/DComp
            // flush has occurred; RequestCommitAsync then waits for DWM to process that batch.
            await WaitRenderingTicksAsync(2);
            if (_disposed || _activeKind != ActiveKind.Frozen) return;
            var visual = ElementCompositionPreview.GetElementVisual(this);
            await visual.Compositor.RequestCommitAsync().AsTask();
        }
        catch { }
    }

    private static Task WaitRenderingTicksAsync(int ticks)
    {
        int remaining = Math.Max(1, ticks);
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        EventHandler<object>? handler = null;
        handler = (_, _) =>
        {
            if (--remaining <= 0)
            {
                CompositionTarget.Rendering -= handler;
                tcs.TrySetResult(true);
            }
        };
        CompositionTarget.Rendering += handler;
        return Task.WhenAny(tcs.Task, Task.Delay(80));
    }

    public Task<bool> PlayCoverAsync(
        bool forward,
        BitmapImage movingImage,
        BitmapImage? underImage,
        double width,
        double height,
        double? durationOverrideSec = null,
        double initialProgress = 0.0,
        bool rtl = false)
    {
        PlayCover(forward, movingImage, underImage, width, height, durationOverrideSec, initialProgress, rtl);
        return _playTcs?.Task ?? Task.FromResult(false);
    }

    public void PlayCover(
        bool forward,
        BitmapImage movingImage,
        BitmapImage? underImage,
        double width,
        double height,
        double? durationOverrideSec = null,
        double initialProgress = 0.0,
        bool rtl = false)
    {
        if (_disposed || width <= 1 || height <= 1)
        {
            Cancel();
            return;
        }
        UnhookRendering();
        CompletePlayTcs(completed: false);
        _width = width;
        _height = height;
        UpdateClip(width, height);
        _activeKind = ActiveKind.Cover;
        _forward = forward;
        _rtl = rtl;
        _coverShadowBrush.StartPoint = rtl ? new Point(1, 0.5) : new Point(0, 0.5);
        _coverShadowBrush.EndPoint = rtl ? new Point(0, 0.5) : new Point(1, 0.5);
        _durationSec = durationOverrideSec ?? 0.25;
        _startProgress = Math.Clamp(initialProgress, 0.0, 0.85);
        _currentProgress = _startProgress;
        _accelerated = false;
        _destinationImage = forward ? underImage : movingImage;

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

        RenderCover(_startProgress);
        _playTcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _clock = Stopwatch.StartNew();
        HookRendering();
    }

    public Task<bool> PlayCurlAsync(
        bool forward,
        BitmapImage curlImage,
        BitmapImage? underImage,
        Color paperBackground,
        double width,
        double height,
        bool twoPage = false,
        BitmapImage? backImage = null,
        double? durationOverrideSec = null,
        double initialProgress = 0.0)
    {
        PlayCurl(forward, curlImage, underImage, paperBackground, width, height, twoPage, backImage, durationOverrideSec, initialProgress);
        return _playTcs?.Task ?? Task.FromResult(false);
    }

    public void PlayCurl(
        bool forward,
        BitmapImage curlImage,
        BitmapImage? underImage,
        Color paperBackground,
        double width,
        double height,
        bool twoPage = false,
        BitmapImage? backImage = null,
        double? durationOverrideSec = null,
        double initialProgress = 0.0)
    {
        if (_disposed || width <= 1 || height <= 1)
        {
            Cancel();
            return;
        }
        UnhookRendering();
        CompletePlayTcs(completed: false);
        _width = width;
        _height = height;
        UpdateClip(width, height);
        ApplyPaperPalette(paperBackground);

        _activeKind = ActiveKind.Curl;
        _forward = forward;
        _twoPage = twoPage;
        _hasBackImage = twoPage && backImage is not null;
        _durationSec = durationOverrideSec ?? (twoPage ? 0.38 : 0.36);
        _startProgress = Math.Clamp(initialProgress, 0.0, 0.85);
        _currentProgress = _startProgress;
        _accelerated = false;
        _destinationImage = forward ? (backImage ?? underImage) : curlImage;

        _coverImage.Source = null;
        _coverImage.Visibility = Visibility.Collapsed;
        _coverShadow.Visibility = Visibility.Collapsed;

        if (underImage is not null)
        {
            if (!ReferenceEquals(_underImage.Source, underImage))
                _underImage.Source = underImage;
            _underImage.Visibility = Visibility.Visible;
        }
        else
        {
            _underImage.Source = null;
            _underImage.Visibility = Visibility.Collapsed;
        }

        if (!ReferenceEquals(_frontBrush.ImageSource, curlImage))
            _frontBrush.ImageSource = curlImage;
        if (_hasBackImage)
        {
            if (!ReferenceEquals(_backContentBrush.ImageSource, backImage))
                _backContentBrush.ImageSource = backImage;
            _backContentBrush.Opacity = 1.0;
        }
        else
        {
            if (!ReferenceEquals(_backContentBrush.ImageSource, curlImage))
                _backContentBrush.ImageSource = curlImage;
            _backContentBrush.Opacity = _isDarkPaper ? 0.16 : 0.20;
        }
        _curlHost.Width = width;
        _curlHost.Height = height;
        _curlHost.Visibility = Visibility.Visible;
        Visibility = Visibility.Visible;

        RenderCurl(forward ? _startProgress : (1.0 - _startProgress));
        _playTcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _clock = Stopwatch.StartNew();
        HookRendering();
    }

    /// <summary>
    /// Smoothly accelerates an in-flight Cover/Curl animation from its exact current progress
    /// so rapid consecutive page turns whip cleanly across the spine ("哗—哗—哗") instead of
    /// cutting flat mid-curl.
    /// </summary>
    public void AccelerateToFinish(double maxRemainingSec = 0.085)
    {
        if (!IsAnimating || _clock is null || _currentProgress >= 0.98) return;
        _startProgress = _currentProgress;
        _durationSec = Math.Max(0.048, maxRemainingSec * (1.0 - _currentProgress));
        _accelerated = true;
        _clock.Restart();
    }

    public void Cancel()
    {
        UnhookRendering();
        _clock = null;
        _activeKind = ActiveKind.None;
        _twoPage = false;
        _hasBackImage = false;
        _startProgress = 0.0;
        _currentProgress = 0.0;
        _accelerated = false;
        _destinationImage = null;
        _backLightingPath.Opacity = 1.0;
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
        CompletePlayTcs(completed: false);
    }

    private void CompletePlayTcs(bool completed)
    {
        var tcs = _playTcs;
        _playTcs = null;
        tcs?.TrySetResult(completed);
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
            double exp = _accelerated ? 1.55 : 2.5;
            double eased = 1.0 - Math.Pow(1.0 - rawT, exp);
            double p = _startProgress + (1.0 - _startProgress) * eased;
            _currentProgress = p;
            RenderCover(p);
        }
        else if (_activeKind == ActiveKind.Curl)
        {
            double exp = _accelerated ? 1.6 : 2.3;
            double eased = 1.0 - Math.Pow(1.0 - rawT, exp);
            double p = _startProgress + (1.0 - _startProgress) * eased;
            _currentProgress = p;
            double curlFraction = _forward ? p : (1.0 - p);
            RenderCurl(curlFraction);
        }

        if (rawT >= 1.0)
        {
            bool holdDest = ShouldHoldDestinationOnComplete?.Invoke() == true && _destinationImage is not null;
            if (holdDest)
            {
                var dest = _destinationImage!;
                bool prepCurl = _activeKind == ActiveKind.Curl && _forward;
                _destinationImage = null;
                Freeze(dest, _width, _height, prepareCurl: prepCurl);
                CompletePlayTcs(completed: true);
            }
            else
            {
                var tcs = _playTcs;
                _playTcs = null;
                Cancel();
                tcs?.TrySetResult(true);
            }
        }
    }

    private void RenderCover(double progress)
    {
        double p = Math.Clamp(progress, 0.0, 1.0);
        if (_rtl)
        {
            double x = _forward ? (p * _width) : ((1.0 - p) * _width);
            _coverTransform.X = x;
            _coverShadowTransform.X = x - _coverShadow.Width;
        }
        else
        {
            double x = _forward ? (-p * _width) : ((-1.0 + p) * _width);
            _coverTransform.X = x;
            _coverShadowTransform.X = x + _width;
        }
        double bell = Math.Max(0.0, 1.0 - Math.Abs(p * 2.0 - 1.0));
        _coverShadow.Opacity = (p <= 0.002 || p >= 0.998) ? 0.0 : (0.35 + 0.65 * bell);
    }

    private void RenderCurl(double curlFraction)
    {
        var pt = PageCurlMath.TapTouchPoint(curlFraction, _width, _height, _twoPage);
        var state = PageCurlMath.Solve(_width, _height, pt.X, pt.Y, PageCurlCorner.BottomRight, _twoPage);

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
        // Viewport-anchored PathGeometry locks WinUI 3 brush origin to exact Canvas `(0, 0)` on every frame.
        if (state.CastShadowWidth > 0.5)
        {
            _underShadowPath.Visibility = Visibility.Visible;
            _underShadowPath.Data = BuildViewportAnchoredPolygonGeometry(polyA, _width, _height);
            _underShadowBrush.StartPoint = new Point(state.RidgeAnchor.X, state.RidgeAnchor.Y);
            _underShadowBrush.EndPoint = new Point(
                state.RidgeAnchor.X + state.NormalX * state.CastShadowWidth,
                state.RidgeAnchor.Y + state.NormalY * state.CastShadowWidth);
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
                _frontEdgeShadow1.Data = BuildViewportAnchoredPolygonGeometry(strip, _width, _height);
                _frontEdgeBrush1.StartPoint = new Point(state.BackLeftX, 0);
                _frontEdgeBrush1.EndPoint = new Point(state.BackLeftX - state.FrontEdgeShadowWidth, 0);
            }
            else
            {
                _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            }
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
        }
        else if (state.FrontEdgeShadowWidth > 0.5)
        {
            UpdateEdgeShadowPath(_frontEdgeShadow1, _frontEdgeBrush1, state.A, state.B, state.F, state.FrontEdgeShadowWidth);
            UpdateEdgeShadowPath(_frontEdgeShadow2, _frontEdgeBrush2, state.A, state.K, state.F, state.FrontEdgeShadowWidth);
        }
        else
        {
            _frontEdgeShadow1.Visibility = Visibility.Collapsed;
            _frontEdgeShadow2.Visibility = Visibility.Collapsed;
        }

        // 4. Curled-back underside (`polyBack`): opaque paper base + next left page (spread) or mirrored bleed-through + cylindrical sheen.
        if (polyBack.Count >= 3)
        {
            _backBasePath.Visibility = Visibility.Visible;
            _backBasePath.Data = BuildPolygonGeometry(polyBack);

            // Viewport-anchored geometry guarantees exact [0, W] x [0, H] brush bounds so `_backContentTransform`
            // is a pure rigid isometry (`sx = 1, sy = 1`), completely eliminating `W / bw` sub-pixel text jitter.
            var r = (_twoPage && _hasBackImage) ? state.EffectiveBackTransform : state.Reflection;
            _backContentPath.Visibility = Visibility.Visible;
            _backContentPath.Data = BuildViewportAnchoredPolygonGeometry(polyBack, _width, _height);
            _backContentTransform.Matrix = new Matrix(r.A, r.B, r.C, r.D, r.Tx, r.Ty);

            double depth = Math.Max(4.0, state.FlapDepth);
            _backLightingPath.Visibility = state.BackLightingOpacity > 0.01 ? Visibility.Visible : Visibility.Collapsed;
            _backLightingPath.Opacity = state.BackLightingOpacity;
            _backLightingPath.Data = BuildViewportAnchoredPolygonGeometry(polyBack, _width, _height);
            _backLightingBrush.StartPoint = new Point(state.RidgeAnchor.X, state.RidgeAnchor.Y);
            _backLightingBrush.EndPoint = new Point(
                state.RidgeAnchor.X - state.NormalX * depth,
                state.RidgeAnchor.Y - state.NormalY * depth);
        }
        else
        {
            _backBasePath.Visibility = Visibility.Collapsed;
            _backContentPath.Visibility = Visibility.Collapsed;
            _backLightingPath.Visibility = Visibility.Collapsed;
        }
    }

    private void UpdateEdgeShadowPath(
        XamlPath target,
        LinearGradientBrush brush,
        CurlPt p0,
        CurlPt p1,
        CurlPt corner,
        double shadowWidth)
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
        double ox = nx * shadowWidth;
        double oy = ny * shadowWidth;

        var quad = PageCurlMath.ClipPolygonToViewport(
            new CurlPt[] { p0, p1, new(p1.X + ox, p1.Y + oy), new(p0.X + ox, p0.Y + oy) },
            _width,
            _height);
        if (quad.Count < 3)
        {
            target.Visibility = Visibility.Collapsed;
            return;
        }

        // Project viewport center onto edge `p0 -> p1` so the gradient anchor stays in-viewport even when `p1` is far offscreen.
        double proj = ((_width * 0.5 - p0.X) * ux) + ((_height * 0.5 - p0.Y) * uy);
        proj = Math.Clamp(proj, 0.0, len);
        double anchorX = p0.X + ux * proj;
        double anchorY = p0.Y + uy * proj;

        target.Visibility = Visibility.Visible;
        target.Data = BuildViewportAnchoredPolygonGeometry(quad, _width, _height);
        brush.StartPoint = new Point(anchorX, anchorY);
        brush.EndPoint = new Point(anchorX + ox, anchorY + oy);
    }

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

        if (_gradientPaletteDark != _isDarkPaper)
        {
            _gradientPaletteDark = _isDarkPaper;
            SetGradientStops(_underShadowBrush, _isDarkPaper ? CastStopsDark : CastStopsLight);
            var edgeStops = _isDarkPaper ? EdgeStopsDark : EdgeStopsLight;
            SetGradientStops(_frontEdgeBrush1, edgeStops);
            SetGradientStops(_frontEdgeBrush2, edgeStops);
            SetGradientStops(_backLightingBrush, _isDarkPaper ? LightingStopsDark : LightingStopsLight);
        }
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

    /// <summary>
    /// Builds a <see cref="PathGeometry"/> containing <paramref name="poly"/> plus two zero-area
    /// closed corner anchors at <c>(0, 0)</c> and <c>(width, height)</c>. In WinUI 3 this pins the
    /// <c>Path</c>'s brush coordinate bounds to exact <c>[0, width] x [0, height]</c> across every frame
    /// without rendering any corner pixels (must only be used on unstroked filled paths).
    /// </summary>
    private static PathGeometry BuildViewportAnchoredPolygonGeometry(
        IReadOnlyList<CurlPt> poly,
        double width,
        double height)
    {
        var geo = new PathGeometry();
        geo.Figures.Add(MakePolygonFigure(poly));
        geo.Figures.Add(MakeZeroAreaAnchorFigure(0.0, 0.0));
        geo.Figures.Add(MakeZeroAreaAnchorFigure(width, height));
        return geo;
    }

    private static PathFigure MakeZeroAreaAnchorFigure(double x, double y)
    {
        var pt = new Point(x, y);
        var fig = new PathFigure { StartPoint = pt, IsClosed = true, IsFilled = true };
        fig.Segments.Add(new LineSegment { Point = pt });
        return fig;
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

    private static void SetGradientStops(
        LinearGradientBrush brush,
        IReadOnlyList<(Color Color, double Offset)> stops)
    {
        brush.GradientStops.Clear();
        for (int i = 0; i < stops.Count; i++)
            brush.GradientStops.Add(new GradientStop { Color = stops[i].Color, Offset = stops[i].Offset });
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
