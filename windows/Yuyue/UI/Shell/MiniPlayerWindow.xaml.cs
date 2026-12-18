using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics;
using Windows.System;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.UI.Shell;

/// <summary>
/// Always-on-Top Windows 11 Acrylic Mini Player (PiP) for listening to ebooks, audiobooks, PDFs, or podcasts
/// while working in other desktop apps.
/// </summary>
public sealed partial class MiniPlayerWindow : Window
{
    private readonly LibraryService _library;
    private IMiniPlayerSource? _source;
    private string? _loadedCoverPath;
    private bool _alwaysOnTop = true;
    private bool _suppressGeometryEvents;
    private PointInt32? _initialAppliedOrigin;

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    private const uint WM_NCLBUTTONDOWN = 0x00A1;
    private static readonly IntPtr HTCAPTION = new(2);

    public MiniPlayerWindow(LibraryService library)
    {
        _library = library;
        InitializeComponent();

        try
        {
            if (DesktopAcrylicController.IsSupported())
                SystemBackdrop = new DesktopAcrylicBackdrop();
        }
        catch { }

        ConfigurePresenter();
        ApplyAppearance();
        RestoreOrPositionBottomRight();

        if (AppWindow is { } appWin)
            appWin.Changed += OnAppWindowChanged;

        Closed += OnWindowClosed;
    }

    private void ConfigurePresenter()
    {
        try
        {
            var appWindow = AppWindow;
            if (appWindow is null) return;

            if (appWindow.Presenter is OverlappedPresenter op)
            {
                op.IsAlwaysOnTop = _alwaysOnTop;
                op.IsResizable = false;
                op.IsMaximizable = false;
                op.IsMinimizable = false;
                op.SetBorderAndTitleBar(true, false);
            }

            double scale = ThemeHelper.GetWindowScale(this);
            appWindow.ResizeClient(new SizeInt32(
                (int)Math.Round(388 * scale),
                (int)Math.Round(152 * scale)));

            ThemeHelper.ApplyWindowIcon(
                this,
                _library.Prefs.AppIconId,
                ThemeHelper.IsDark(_library.Prefs.ToElementTheme()));
        }
        catch { }
    }

    private void DragSurface_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        try
        {
            if (!e.GetCurrentPoint(null).Properties.IsLeftButtonPressed) return;
            IntPtr hwnd = WindowNative.GetWindowHandle(this);
            if (hwnd != IntPtr.Zero)
            {
                ReleaseCapture();
                SendMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, IntPtr.Zero);
                e.Handled = true;
            }
        }
        catch { }
    }

    private void RestoreOrPositionBottomRight()
    {
        _suppressGeometryEvents = true;
        try
        {
            var appWindow = AppWindow;
            if (appWindow is null) return;
            var monitors = ThemeHelper.QueryMonitorWorkAreas(this);
            double initialScale = ThemeHelper.GetWindowScale(this);
            var placement = WindowPlacementMath.ResolveMiniPlayerPosition(
                _library.Prefs.MiniPlayerX,
                _library.Prefs.MiniPlayerY,
                appWindow.Size.Width,
                appWindow.Size.Height,
                initialScale,
                monitors);

            appWindow.Move(new PointInt32(placement.X, placement.Y));
            _initialAppliedOrigin = new PointInt32(placement.X, placement.Y);

            // If restoring onto a secondary monitor with a different DPI changed window scale,
            // resize client to the new monitor's DIP scale and re-apply exact clamped position.
            double afterScale = ThemeHelper.GetWindowScale(this);
            if (Math.Abs(afterScale - initialScale) > 0.01)
            {
                appWindow.ResizeClient(new SizeInt32(
                    (int)Math.Round(388 * afterScale),
                    (int)Math.Round(152 * afterScale)));
                var adjusted = WindowPlacementMath.ResolveMiniPlayerPosition(
                    _library.Prefs.MiniPlayerX,
                    _library.Prefs.MiniPlayerY,
                    appWindow.Size.Width,
                    appWindow.Size.Height,
                    afterScale,
                    monitors);
                appWindow.Move(new PointInt32(adjusted.X, adjusted.Y));
                _initialAppliedOrigin = new PointInt32(adjusted.X, adjusted.Y);
            }
        }
        catch { }
        finally
        {
            _suppressGeometryEvents = false;
        }
    }

    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (_suppressGeometryEvents || !args.DidPositionChange || !sender.IsVisible)
            return;
        if (ThemeHelper.IsWindowMinimized(this))
            return;

        var pos = sender.Position;
        if (!WindowPlacementMath.IsValidScreenOrigin(pos.X, pos.Y))
            return;

        // Avoid persisting the default bottom-right anchor until the user actually drags the window.
        if (_library.Prefs.MiniPlayerX is null
            && _library.Prefs.MiniPlayerY is null
            && _initialAppliedOrigin is PointInt32 initPos
            && pos.X == initPos.X
            && pos.Y == initPos.Y)
        {
            return;
        }

        if (_library.Prefs.MiniPlayerX != pos.X || _library.Prefs.MiniPlayerY != pos.Y)
        {
            _library.Prefs.MiniPlayerX = pos.X;
            _library.Prefs.MiniPlayerY = pos.Y;
            _library.SavePrefsDebounced(400);
        }
    }

    private void OnWindowClosed(object sender, WindowEventArgs args)
    {
        try
        {
            if (AppWindow is { } appWin)
                appWin.Changed -= OnAppWindowChanged;
        }
        catch { }
        try { _library.FlushPendingPrefs(); } catch { }
        DetachSource();
    }

    public void BindSource(IMiniPlayerSource? source)
    {
        if (ReferenceEquals(_source, source))
        {
            RefreshUi();
            return;
        }
        DetachSource();
        _source = source;
        if (_source is not null)
            _source.StateChanged += OnSourceStateChanged;
        RefreshUi();
    }

    private void DetachSource()
    {
        if (_source is not null)
        {
            _source.StateChanged -= OnSourceStateChanged;
            _source = null;
        }
    }

    private void OnSourceStateChanged()
    {
        DispatcherQueue.TryEnqueue(RefreshUi);
    }

    public void ApplyAppearance()
    {
        Title = L10n.T("语阅 · 迷你听书");
        var theme = _library.Prefs.ToElementTheme();
        RootGrid.RequestedTheme = theme;
        RootGrid.Language = UiTypography.ResolveWindowLanguageTag();
        bool dark = ThemeHelper.IsDark(theme);
        ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, dark, _library.Prefs.Tint);
        UiTypography.ApplyThemeFontResource(RootGrid.Resources);
        ThemeHelper.ApplyWindowIcon(this, _library.Prefs.AppIconId, dark);
        L10n.ApplyTree(RootGrid);

        var p = ThemeHelper.Palette(dark);
        // Semi-translucent warm card over DesktopAcrylicBackdrop
        CardShell.Background = ThemeHelper.Brush(dark
            ? Windows.UI.Color.FromArgb(228, 30, 28, 26)
            : Windows.UI.Color.FromArgb(232, 252, 250, 246));
        CardShell.BorderBrush = ThemeHelper.Brush(p.Line);

        JumpBackBtn.Content = YYIcons.Make("detach", 13, ThemeHelper.Brush(p.T2));
        CloseBtn.Content = YYIcons.Make("xmark", 12, ThemeHelper.Brush(p.T2));
        PrevBtn.Content = YYIcons.Make("chevron-left", 14, ThemeHelper.Brush(p.T1));
        NextBtn.Content = YYIcons.Make("chevron-right", 14, ThemeHelper.Brush(p.T1));
        CoverFallbackIcon.Content = YYIcons.Make("headphones", 24, ThemeHelper.Brush(p.T3));
        UpdatePinButtonVisual();
        RefreshUi();
    }

    private void UpdatePinButtonVisual()
    {
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var fg = ThemeHelper.Brush(_alwaysOnTop ? tc.Accent : p.T3);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(YYIcons.Make("pin", 10.5, fg, filled: _alwaysOnTop));
        row.Children.Add(new TextBlock
        {
            Text = L10n.T("置顶"),
            FontSize = 10.5,
            Foreground = fg,
            VerticalAlignment = VerticalAlignment.Center,
        });
        PinToggleBtn.Content = row;
    }

    private void ProgressTrack_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        UpdateProgressWidth();
    }

    private void UpdateProgressWidth()
    {
        if (_source is null)
        {
            ProgressFill.Width = 0;
            return;
        }
        double ratio = Math.Clamp(_source.ProgressRatio, 0.0, 1.0);
        double trackW = ProgressTrack.ActualWidth > 0 ? ProgressTrack.ActualWidth : 260;
        ProgressFill.Width = Math.Round(trackW * ratio);
    }

    private (bool Dark, string TintId)? _lastAccentKey;
    private bool? _lastPlayingIcon;

    private void RefreshUi()
    {
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var accentKey = (dark, _library.Prefs.Tint.Id);
        if (_lastAccentKey != accentKey)
        {
            _lastAccentKey = accentKey;
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
            var fillBrush = ThemeHelper.Brush(tc.Fill);
            PlayPauseBtn.Background = fillBrush;
            PlayPauseBtn.BorderThickness = new Thickness(0);
            ProgressFill.Background = fillBrush;
        }

        if (_source is null)
        {
            _loadedCoverPath = null;
            CoverImage.Source = null;
            string idleTitle = L10n.T("语阅 · 迷你听书");
            string idleSub = L10n.T("在书籍或有声书中开始朗读后将在此同步显示");
            if (TitleText.Text != idleTitle) TitleText.Text = idleTitle;
            if (SubtitleText.Text != idleSub) SubtitleText.Text = idleSub;
            if (!Equals(RateBtn.Content, "1.0×")) RateBtn.Content = "1.0×";
            if (_lastPlayingIcon != false)
            {
                _lastPlayingIcon = false;
                PlayPauseBtn.Content = YYIcons.Make("play", 13, ThemeHelper.Brush(Colors.White), filled: true);
            }
            if (ProgressFill.Width != 0) ProgressFill.Width = 0;
            CoverImage.Visibility = Visibility.Collapsed;
            CoverFallbackIcon.Visibility = Visibility.Visible;
            return;
        }

        string nextTitle = string.IsNullOrWhiteSpace(_source.Title) ? L10n.T("正在播放") : _source.Title;
        string nextSub = string.IsNullOrWhiteSpace(_source.Subtitle) ? L10n.T("正在朗读…") : _source.Subtitle;
        string nextRate = $"{_source.PlaybackRate:0.##}×";
        if (TitleText.Text != nextTitle) TitleText.Text = nextTitle;
        if (SubtitleText.Text != nextSub) SubtitleText.Text = nextSub;
        if (!Equals(RateBtn.Content, nextRate)) RateBtn.Content = nextRate;

        bool playing = _source.IsPlaying;
        if (_lastPlayingIcon != playing)
        {
            _lastPlayingIcon = playing;
            PlayPauseBtn.Content = YYIcons.Make(playing ? "pause" : "play", 13, ThemeHelper.Brush(Colors.White), filled: true);
        }

        UpdateProgressWidth();

        if (!string.Equals(_loadedCoverPath, _source.CoverPath, StringComparison.OrdinalIgnoreCase))
        {
            _loadedCoverPath = _source.CoverPath;
            if (!string.IsNullOrEmpty(_loadedCoverPath) && File.Exists(_loadedCoverPath))
            {
                try
                {
                    var bmp = new BitmapImage { DecodePixelWidth = 160 };
                    bmp.UriSource = new Uri(_loadedCoverPath);
                    CoverImage.Source = bmp;
                    CoverImage.Visibility = Visibility.Visible;
                    CoverFallbackIcon.Visibility = Visibility.Collapsed;
                }
                catch
                {
                    CoverImage.Visibility = Visibility.Collapsed;
                    CoverFallbackIcon.Visibility = Visibility.Visible;
                }
            }
            else
            {
                CoverImage.Visibility = Visibility.Collapsed;
                CoverFallbackIcon.Visibility = Visibility.Visible;
            }
        }
    }

    private void SafeInvokeSource(Action<IMiniPlayerSource> action)
    {
        if (_source is null) return;
        try { action(_source); }
        catch (ObjectDisposedException)
        {
            App.CurrentApp.ClearActiveMiniPlayerSource(_source);
            BindSource(null);
        }
        catch { }
    }

    private void RootGrid_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Space)
        {
            SafeInvokeSource(s => s.TogglePlayPause());
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Left)
        {
            SafeInvokeSource(s => s.SkipPrevious());
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Right)
        {
            SafeInvokeSource(s => s.SkipNext());
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Escape)
        {
            Close();
            e.Handled = true;
        }
    }

    private void PlayPause_Click(object sender, RoutedEventArgs e) => SafeInvokeSource(s => s.TogglePlayPause());
    private void Prev_Click(object sender, RoutedEventArgs e) => SafeInvokeSource(s => s.SkipPrevious());
    private void Next_Click(object sender, RoutedEventArgs e) => SafeInvokeSource(s => s.SkipNext());
    private void Rate_Click(object sender, RoutedEventArgs e) => SafeInvokeSource(s => s.CycleRate());
    private void JumpBack_Click(object sender, RoutedEventArgs e)
    {
        if (_source is not null)
            SafeInvokeSource(s => s.JumpToSource());
        else
            App.CurrentApp.ActivateActiveAudioSurface();
        Close();
    }

    private void PinToggle_Click(object sender, RoutedEventArgs e)
    {
        _alwaysOnTop = !_alwaysOnTop;
        try
        {
            if (AppWindow?.Presenter is OverlappedPresenter op)
                op.IsAlwaysOnTop = _alwaysOnTop;
        }
        catch { }
        UpdatePinButtonVisual();
    }

    private void Close_Click(object sender, RoutedEventArgs e) => Close();
}
