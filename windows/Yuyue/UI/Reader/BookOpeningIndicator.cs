using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.UI.ViewManagement;
using Yuyue.Core;

namespace Yuyue.UI.Reader;

internal sealed class BookOpeningIndicator : Grid
{
    // The same 8 × 4 sheet of 40 ms frames used by the mobile reader.
    private const int Columns = 8;
    private const int Rows = 4;
    private const int FrameMilliseconds = 40;
    private const double FrameWidth = 80;
    private const double FrameHeight = 52;

    private readonly Image _sheet;
    private readonly TranslateTransform _offset = new();
    private readonly DispatcherTimer _delay = new() { Interval = System.TimeSpan.FromMilliseconds(180) };
    private readonly DispatcherTimer _frames = new() { Interval = System.TimeSpan.FromMilliseconds(FrameMilliseconds) };
    private readonly Stopwatch _elapsed = new();
    private bool _reduceMotion;

    public BookOpeningIndicator()
    {
        Visibility = Visibility.Collapsed;
        IsHitTestVisible = false;
        AutomationProperties.SetName(this, L10n.T("正在准备…"));
        _sheet = new Image
        {
            Width = FrameWidth * Columns,
            Height = FrameHeight * Rows,
            Stretch = Stretch.Fill,
            RenderTransform = _offset,
        };
        var viewport = new Canvas
        {
            Width = FrameWidth,
            Height = FrameHeight,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Clip = new RectangleGeometry { Rect = new Rect(0, 0, FrameWidth, FrameHeight) },
        };
        viewport.Children.Add(_sheet);
        Children.Add(viewport);
        _delay.Tick += (_, _) => Reveal();
        _frames.Tick += (_, _) => Tick();
    }

    public void Start(bool eink)
    {
        Stop();
        _reduceMotion = eink || !new UISettings().AnimationsEnabled;
        _delay.Start();
    }

    public void Stop()
    {
        _delay.Stop();
        _frames.Stop();
        _elapsed.Reset();
        Visibility = Visibility.Collapsed;
    }

    private void Reveal()
    {
        _delay.Stop();
        _sheet.Source ??= new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "Shared", "book-opening.png")));
        DrawFrame(0);
        Visibility = Visibility.Visible;
        _elapsed.Restart();
        _frames.Interval = System.TimeSpan.FromMilliseconds(_reduceMotion ? 6000 : FrameMilliseconds);
        _frames.Start();
    }

    private void Tick()
    {
        // Leave the document accessible if the engine never sends its first layout.
        if (_elapsed.ElapsedMilliseconds >= 6000) { Stop(); return; }
        if (!_reduceMotion)
            DrawFrame((int)(_elapsed.ElapsedMilliseconds / FrameMilliseconds % (Columns * Rows)));
    }

    private void DrawFrame(int frame)
    {
        _offset.X = -(frame % Columns) * FrameWidth;
        _offset.Y = -(frame / Columns) * FrameHeight;
    }
}
