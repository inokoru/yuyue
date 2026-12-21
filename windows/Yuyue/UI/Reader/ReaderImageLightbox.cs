using System;
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Threading.Tasks;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

/// <summary>
/// Full-pane floating zoomable lightbox for book illustrations and diagrams (#192).
/// Supports touch pinch-to-zoom, Ctrl+wheel zoom, drag panning via WinUI <see cref="ScrollViewer"/>,
/// double-tap zoom toggle, discrete zoom controls, captions, and light backing for transparent diagrams.
/// </summary>
public sealed class ReaderImageLightbox : Grid
{
    public const float MinZoom = 1.0f;
    public const float MaxZoom = 5.0f;
    public const float DoubleTapZoom = 2.5f;
    private static readonly float[] ZoomSteps = [1.0f, 1.5f, 2.0f, 3.0f, 4.0f, 5.0f];

    private readonly LibraryService _library;
    private readonly ReaderImage _image;
    private readonly Action _onDismiss;
    private readonly ScrollViewer _scrollViewer;
    private readonly Border _imageFrame;
    private readonly Image _imageView;
    private readonly ProgressRing _loadingRing;
    private readonly TextBlock _errorText;
    private readonly TextBlock _zoomLabel;
    private readonly Button _zoomOutBtn;
    private readonly Button _zoomInBtn;
    private readonly Button _resetZoomBtn;
    private readonly Border _zoomPill;
    private bool _disposed;
    private bool _loaded;

    public ReaderImageLightbox(LibraryService library, ReaderImage image, Action onDismiss)
    {
        _library = library;
        _image = image;
        _onDismiss = onDismiss;

        AutomationProperties.SetAutomationId(this, "yy.reader.imageLightbox");
        Background = new SolidColorBrush(Color.FromArgb(228, 12, 12, 14));
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;

        // Click on the dark backdrop outside the image dismisses the lightbox.
        var backdropHit = new Border
        {
            Background = new SolidColorBrush(Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        backdropHit.Tapped += (_, e) =>
        {
            e.Handled = true;
            Dismiss();
        };
        Children.Add(backdropHit);

        _imageView = new Image
        {
            Stretch = Stretch.Uniform,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };

        _imageFrame = new Border
        {
            Child = _imageView,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(0),
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            Visibility = Visibility.Collapsed,
        };
        _imageFrame.DoubleTapped += (_, e) =>
        {
            e.Handled = true;
            ToggleDoubleTapZoom();
        };
        _imageFrame.Tapped += (_, e) =>
        {
            // Keep clicks directly on the image from falling through to the backdrop.
            e.Handled = true;
        };

        _scrollViewer = new ScrollViewer
        {
            ZoomMode = ZoomMode.Enabled,
            MinZoomFactor = MinZoom,
            MaxZoomFactor = MaxZoom,
            HorizontalScrollMode = ScrollMode.Auto,
            VerticalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Padding = new Thickness(32, 56, 32, 84),
            Content = _imageFrame,
        };
        _scrollViewer.ViewChanged += (_, _) => SyncZoomControls();
        _scrollViewer.Tapped += (_, e) =>
        {
            if (ReferenceEquals(e.OriginalSource, _scrollViewer))
            {
                e.Handled = true;
                Dismiss();
            }
        };
        _scrollViewer.SizeChanged += (_, _) => UpdateFitBounds();
        Children.Add(_scrollViewer);

        _loadingRing = new ProgressRing
        {
            IsActive = true,
            Width = 30,
            Height = 30,
            Foreground = new SolidColorBrush(Colors.White),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Children.Add(_loadingRing);

        _errorText = new TextBlock
        {
            Text = L10n.T("无法加载图片"),
            FontSize = 14,
            Foreground = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
        };
        Children.Add(_errorText);

        var pillBg = new SolidColorBrush(Color.FromArgb(214, 28, 28, 30));
        var pillBorder = new SolidColorBrush(Color.FromArgb(44, 255, 255, 255));
        var whiteBrush = new SolidColorBrush(Colors.White);

        // Top-right close button.
        var closeBtn = new Button
        {
            Width = 36,
            Height = 36,
            MinWidth = 36,
            MinHeight = 36,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(18),
            Background = pillBg,
            BorderBrush = pillBorder,
            BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 16, 18, 0),
            Content = YYIcons.Make("xmark", 14, whiteBrush),
        };
        AutomationProperties.SetAutomationId(closeBtn, "yy.reader.imageLightbox.close");
        ToolTipService.SetToolTip(closeBtn, L10n.T("关闭"));
        closeBtn.Click += (_, _) => Dismiss();
        Children.Add(closeBtn);

        // Bottom caption & zoom controls.
        var bottomStack = new StackPanel
        {
            Spacing = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(24, 0, 24, 18),
        };

        if (!string.IsNullOrWhiteSpace(image.Caption))
        {
            var captionBorder = new Border
            {
                MaxWidth = 560,
                Background = pillBg,
                BorderBrush = pillBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(14, 8, 14, 8),
                Child = new TextBlock
                {
                    Text = image.Caption,
                    FontSize = 13,
                    Foreground = new SolidColorBrush(Color.FromArgb(236, 255, 255, 255)),
                    TextWrapping = TextWrapping.Wrap,
                    MaxLines = 3,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    TextAlignment = TextAlignment.Center,
                },
            };
            bottomStack.Children.Add(captionBorder);
        }

        _zoomOutBtn = MakeZoomButton("minus", L10n.T("缩小"), whiteBrush, () => StepZoomBy(zoomIn: false));
        _zoomLabel = new TextBlock
        {
            Text = "100%",
            FontSize = 12,
            Foreground = whiteBrush,
            VerticalAlignment = VerticalAlignment.Center,
        };
        _resetZoomBtn = new Button
        {
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            MinWidth = 52,
            MinHeight = 30,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(15),
            Content = _zoomLabel,
        };
        ToolTipService.SetToolTip(_resetZoomBtn, L10n.T("重置缩放"));
        _resetZoomBtn.Click += (_, _) => ApplyZoom(MinZoom);
        _zoomInBtn = MakeZoomButton("plus", L10n.T("放大"), whiteBrush, () => StepZoomBy(zoomIn: true));

        var zoomRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
        };
        zoomRow.Children.Add(_zoomOutBtn);
        zoomRow.Children.Add(_resetZoomBtn);
        zoomRow.Children.Add(_zoomInBtn);

        _zoomPill = new Border
        {
            Background = pillBg,
            BorderBrush = pillBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(18),
            Padding = new Thickness(4, 2, 4, 2),
            HorizontalAlignment = HorizontalAlignment.Center,
            Visibility = Visibility.Collapsed,
            Child = zoomRow,
        };
        bottomStack.Children.Add(_zoomPill);
        Children.Add(bottomStack);

        Loaded += (_, _) => _ = LoadImageAsync();
    }

    public void StepZoomBy(bool zoomIn)
    {
        if (!_loaded) return;
        ApplyZoom(StepZoom(_scrollViewer.ZoomFactor, zoomIn));
    }

    public void ResetZoom()
    {
        if (!_loaded) return;
        ApplyZoom(MinZoom);
    }

    public void Dismiss()
    {
        if (_disposed) return;
        _disposed = true;
        _onDismiss();
    }

    /// <summary>Extracts a core resource path (<c>/book/&lt;id&gt;/r/...</c>), preserving percent-encoding.</summary>
    public static string? ExtractResourcePath(string? src)
    {
        if (string.IsNullOrWhiteSpace(src)) return null;
        string trimmed = src.Trim();
        if (trimmed.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) return null;
        if (trimmed.StartsWith("/book/", StringComparison.Ordinal))
        {
            int cut = trimmed.IndexOfAny(['?', '#']);
            return cut >= 0 ? trimmed[..cut] : trimmed;
        }
        if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri))
        {
            string path = uri.AbsolutePath;
            return path.StartsWith("/book/", StringComparison.Ordinal) ? path : null;
        }
        return null;
    }

    /// <summary>Decodes a <c>data:</c> URI (base64 or percent-encoded) into raw bytes.</summary>
    public static byte[]? DecodeDataUri(string? src)
    {
        if (string.IsNullOrWhiteSpace(src)) return null;
        string trimmed = src.Trim();
        if (!trimmed.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) return null;
        int comma = trimmed.IndexOf(',');
        if (comma < 0) return null;
        string meta = trimmed[5..comma];
        string payload = trimmed[(comma + 1)..];
        try
        {
            if (meta.Contains(";base64", StringComparison.OrdinalIgnoreCase))
            {
                return Convert.FromBase64String(payload);
            }
            return Encoding.UTF8.GetBytes(Uri.UnescapeDataString(payload));
        }
        catch
        {
            return null;
        }
    }

    /// <summary>Returns the next discrete zoom step above or below <paramref name="current"/>.</summary>
    public static float StepZoom(float current, bool zoomIn)
    {
        if (zoomIn)
        {
            foreach (float step in ZoomSteps)
            {
                if (step > current + 0.08f) return step;
            }
            return MaxZoom;
        }
        for (int i = ZoomSteps.Length - 1; i >= 0; i--)
        {
            if (ZoomSteps[i] < current - 0.08f) return ZoomSteps[i];
        }
        return MinZoom;
    }

    private void ToggleDoubleTapZoom()
    {
        if (!_loaded) return;
        float target = _scrollViewer.ZoomFactor > 1.15f ? MinZoom : DoubleTapZoom;
        ApplyZoom(target);
    }

    private void ApplyZoom(float target)
    {
        float clamped = Math.Clamp(target, MinZoom, MaxZoom);
        _scrollViewer.ChangeView(null, null, (float)clamped, disableAnimation: false);
        SyncZoomControls(clamped);
    }

    private void SyncZoomControls(float? overrideZoom = null)
    {
        float z = overrideZoom ?? _scrollViewer.ZoomFactor;
        int pct = (int)Math.Round(z * 100f);
        _zoomLabel.Text = $"{pct}%";
        _zoomOutBtn.IsEnabled = z > MinZoom + 0.05f;
        _zoomInBtn.IsEnabled = z < MaxZoom - 0.05f;
        _resetZoomBtn.IsEnabled = z > MinZoom + 0.02f;
    }

    private void UpdateFitBounds()
    {
        double availW = Math.Max(120, _scrollViewer.ActualWidth - 64);
        double availH = Math.Max(120, _scrollViewer.ActualHeight - 140);
        _imageView.MaxWidth = availW;
        _imageView.MaxHeight = availH;
    }

    private async Task LoadImageAsync()
    {
        byte[]? bytes = DecodeDataUri(_image.Src);
        if (bytes is null)
        {
            string? path = ExtractResourcePath(_image.Src);
            if (path is not null)
            {
                bytes = await Task.Run(() =>
                {
                    var served = _library.Serve(path, new PageGeometry(Paging: Paging.Snap, Margin: 0, Top: 0, Bottom: 0, Columns: (byte)1, ReducedMotion: false));
                    return served switch
                    {
                        Served.Bytes b => b.Data,
                        Served.File f when File.Exists(f.Path) => File.ReadAllBytes(f.Path),
                        _ => (byte[]?)null,
                    };
                });
            }
        }

        if (_disposed) return;
        if (bytes is not { Length: > 0 })
        {
            _loadingRing.IsActive = false;
            _loadingRing.Visibility = Visibility.Collapsed;
            _errorText.Visibility = Visibility.Visible;
            return;
        }

        try
        {
            bool transparent = await DetectTransparencyAsync(bytes);
            if (_disposed) return;

            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            var bmp = new BitmapImage();
            await bmp.SetSourceAsync(stream);
            if (_disposed) return;

            _imageView.Source = bmp;
            if (transparent)
            {
                _imageFrame.Background = new SolidColorBrush(Color.FromArgb(255, 250, 248, 243));
                _imageFrame.CornerRadius = new CornerRadius(8);
                _imageFrame.Padding = new Thickness(10);
            }
            UpdateFitBounds();
            _loaded = true;
            _loadingRing.IsActive = false;
            _loadingRing.Visibility = Visibility.Collapsed;
            _imageFrame.Visibility = Visibility.Visible;
            _zoomPill.Visibility = Visibility.Visible;
            SyncZoomControls(MinZoom);
        }
        catch
        {
            if (_disposed) return;
            _loadingRing.IsActive = false;
            _loadingRing.Visibility = Visibility.Collapsed;
            _errorText.Visibility = Visibility.Visible;
        }
    }

    private static async Task<bool> DetectTransparencyAsync(byte[] bytes)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var transform = new BitmapTransform
            {
                ScaledWidth = 16,
                ScaledHeight = 16,
                InterpolationMode = BitmapInterpolationMode.Linear,
            };
            var pixelData = await decoder.GetPixelDataAsync(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Straight,
                transform,
                ExifOrientationMode.IgnoreExifOrientation,
                ColorManagementMode.DoNotColorManage);
            byte[] pixels = pixelData.DetachPixelData();
            for (int i = 3; i < pixels.Length; i += 4)
            {
                if (pixels[i] < 245) return true;
            }
            return false;
        }
        catch
        {
            return false;
        }
    }

    private static Button MakeZoomButton(string iconName, string tooltip, Brush fg, Action onClick)
    {
        var btn = new Button
        {
            Width = 32,
            Height = 30,
            MinWidth = 32,
            MinHeight = 30,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(15),
            Content = YYIcons.Make(iconName, 13, fg),
        };
        ToolTipService.SetToolTip(btn, tooltip);
        btn.Click += (_, _) => onClick();
        return btn;
    }
}
