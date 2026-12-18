using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Reader;

/// <summary>
/// Detached OS-level floating window for Windows 11 Book Companion ("书伴 · 悬浮窗口").
/// Owned by the reader's <see cref="MainWindow"/> via <c>GWLP_HWNDPARENT</c> so it always stays
/// above the reader window while reading without covering unrelated apps, and can be dragged freely
/// outside the reader window or onto secondary displays.
/// </summary>
internal sealed class CompanionFloatingWindow : Window
{
    private const int GWLP_HWNDPARENT = -8;
    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongW", SetLastError = true)]
    private static extern int SetWindowLong32(IntPtr hWnd, int nIndex, int dwNewLong);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    private readonly LibraryService _library;
    private MainWindow? _ownerWindow;
    private AppWindow? _observedOwnerAppWindow;
    private readonly Border _surfaceBorder;
    private readonly Border _sizeBadge;
    private readonly TextBlock _sizeBadgeText;
    private readonly DispatcherTimer _sizeBadgeHideTimer;
    private bool _suppressGeometryEvents;
    private bool _closingPermanently;
    private bool _shouldBeShown;
    private SizeInt32 _lastRecordedSize;

    public Grid RootGrid { get; }
    public Grid BodyHost { get; }

    public event Action? RequestCloseCompanion;
    public event Action? RequestResetDefaultSize;
    public event Action<int, int, double, double>? UserBoundsChanged;

    public CompanionFloatingWindow(MainWindow ownerWindow, LibraryService library)
    {
        _library = library;
        Title = L10n.T("书伴");

        RootGrid = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            Language = UiTypography.ResolveWindowLanguageTag(),
        };
        RootGrid.PreviewKeyDown += OnRootKeyDown;

        BodyHost = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };

        _sizeBadgeText = new TextBlock
        {
            FontSize = 10.5,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        };
        L10n.Skip(_sizeBadgeText);

        _sizeBadge = new Border
        {
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 12, 12),
            Padding = new Thickness(7, 3, 7, 3),
            CornerRadius = new CornerRadius(5),
            BorderThickness = new Thickness(1),
            IsHitTestVisible = false,
            Child = _sizeBadgeText,
        };

        var cardGrid = new Grid();
        cardGrid.Children.Add(BodyHost);
        cardGrid.Children.Add(_sizeBadge);

        _surfaceBorder = new Border
        {
            BorderThickness = new Thickness(0),
            Child = cardGrid,
        };
        RootGrid.Children.Add(_surfaceBorder);

        // Inner edge double-tap strips to reset floating window size to default 404 × 600 DIPs,
        // complementing Windows 11's native 8-directional OverlappedPresenter border resize.
        AddResetStrip(HorizontalAlignment.Stretch, VerticalAlignment.Top, double.NaN, 5, new Thickness(14, 0, 14, 0));
        AddResetStrip(HorizontalAlignment.Stretch, VerticalAlignment.Bottom, double.NaN, 5, new Thickness(14, 0, 14, 0));
        AddResetStrip(HorizontalAlignment.Left, VerticalAlignment.Stretch, 5, double.NaN, new Thickness(0, 14, 0, 14));
        AddResetStrip(HorizontalAlignment.Right, VerticalAlignment.Stretch, 5, double.NaN, new Thickness(0, 14, 0, 14));

        Content = RootGrid;

        _sizeBadgeHideTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(650) };
        _sizeBadgeHideTimer.Tick += (_, _) =>
        {
            _sizeBadgeHideTimer.Stop();
            _sizeBadge.Visibility = Visibility.Collapsed;
        };

        ConfigurePresenter();
        AttachOwnerWindow(ownerWindow);

        if (AppWindow is { } appWin)
        {
            appWin.Closing += OnAppWindowClosing;
            appWin.Changed += OnAppWindowChanged;
        }
    }

    private void AddResetStrip(
        HorizontalAlignment hAlign,
        VerticalAlignment vAlign,
        double width,
        double height,
        Thickness margin)
    {
        var strip = new Border
        {
            Background = new SolidColorBrush(Colors.Transparent),
            HorizontalAlignment = hAlign,
            VerticalAlignment = vAlign,
            Margin = margin,
        };
        if (!double.IsNaN(width)) strip.Width = width;
        if (!double.IsNaN(height)) strip.Height = height;
        strip.DoubleTapped += (_, e) =>
        {
            e.Handled = true;
            RequestResetDefaultSize?.Invoke();
        };
        RootGrid.Children.Add(strip);
    }

    private void ConfigurePresenter()
    {
        try
        {
            var appWindow = AppWindow;
            if (appWindow is null) return;

            appWindow.IsShownInSwitchers = false;
            if (appWindow.Presenter is OverlappedPresenter op)
            {
                op.IsAlwaysOnTop = false;
                op.IsResizable = true;
                op.IsMaximizable = false;
                op.IsMinimizable = false;
                op.SetBorderAndTitleBar(true, false);
            }

            ThemeHelper.SetWindowMinimumSize(
                this,
                (int)CompanionDeckGeometry.MinWidth,
                (int)CompanionDeckGeometry.MinHeight);

            ThemeHelper.ApplyWindowIcon(
                this,
                _library.Prefs.AppIconId,
                ThemeHelper.IsDark(_library.Prefs.ToElementTheme()));
        }
        catch { }
    }

    public void AttachOwnerWindow(MainWindow ownerWindow)
    {
        if (ReferenceEquals(_ownerWindow, ownerWindow))
            return;

        DetachOwnerObserver();
        _ownerWindow = ownerWindow;

        try
        {
            IntPtr childHwnd = WindowNative.GetWindowHandle(this);
            IntPtr ownerHwnd = WindowNative.GetWindowHandle(ownerWindow);
            if (childHwnd != IntPtr.Zero && ownerHwnd != IntPtr.Zero)
            {
                if (IntPtr.Size == 8)
                    SetWindowLongPtr64(childHwnd, GWLP_HWNDPARENT, ownerHwnd);
                else
                    SetWindowLong32(childHwnd, GWLP_HWNDPARENT, ownerHwnd.ToInt32());
            }
        }
        catch { }

        if (ownerWindow.AppWindow is { } ownerAppWin)
        {
            _observedOwnerAppWindow = ownerAppWin;
            ownerAppWin.Changed += OnOwnerAppWindowChanged;
        }
    }

    private void DetachOwnerObserver()
    {
        if (_observedOwnerAppWindow is not null)
        {
            try { _observedOwnerAppWindow.Changed -= OnOwnerAppWindowChanged; } catch { }
            _observedOwnerAppWindow = null;
        }
    }

    private void OnOwnerAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (_closingPermanently) return;
        if (!args.DidVisibilityChange && !args.DidPresenterChange) return;

        bool ownerHiddenOrMinimized = !sender.IsVisible
            || (sender.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized);

        try
        {
            if (ownerHiddenOrMinimized)
            {
                if (AppWindow is { IsVisible: true })
                    AppWindow.Hide();
            }
            else if (_shouldBeShown && AppWindow is { IsVisible: false })
            {
                AppWindow.Show(false);
            }
        }
        catch { }
    }

    public void ApplyPaperTheme(Color paneBg, Color borderColor, bool dark, YYTint tint)
    {
        RootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        RootGrid.Language = UiTypography.ResolveWindowLanguageTag();
        ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, dark, tint);
        UiTypography.ApplyThemeFontResource(RootGrid.Resources);
        _surfaceBorder.Background = ThemeHelper.Brush(paneBg);
        _surfaceBorder.BorderBrush = ThemeHelper.Brush(borderColor);

        var pal = ThemeHelper.Palette(dark);
        _sizeBadge.Background = ThemeHelper.Brush(pal.Card);
        _sizeBadge.BorderBrush = ThemeHelper.Brush(pal.Line);
        _sizeBadgeText.Foreground = ThemeHelper.Brush(pal.T2);

        try
        {
            IntPtr hwnd = WindowNative.GetWindowHandle(this);
            if (hwnd != IntPtr.Zero)
            {
                int useDark = dark ? 1 : 0;
                DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref useDark, sizeof(int));
            }
        }
        catch { }
    }

    public void SetBounds(CompanionDeckGeometry.ScreenRectInt bounds)
    {
        var appWindow = AppWindow;
        if (appWindow is null) return;

        _suppressGeometryEvents = true;
        try
        {
            appWindow.MoveAndResize(new RectInt32(bounds.X, bounds.Y, bounds.Width, bounds.Height));
            _lastRecordedSize = new SizeInt32(bounds.Width, bounds.Height);
        }
        catch { }
        finally
        {
            _suppressGeometryEvents = false;
        }
    }

    public void MoveToScreenOrigin(int screenX, int screenY)
    {
        var appWindow = AppWindow;
        if (appWindow is null) return;

        _suppressGeometryEvents = true;
        try
        {
            appWindow.Move(new PointInt32(screenX, screenY));
        }
        catch { }
        finally
        {
            _suppressGeometryEvents = false;
        }
    }

    public void ShowFloating(bool activate)
    {
        _shouldBeShown = true;
        var appWindow = AppWindow;
        if (appWindow is null) return;

        bool ownerReady = _ownerWindow?.AppWindow is { IsVisible: true } ownerApp
            && !(ownerApp.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized);
        if (!ownerReady) return;

        try
        {
            if (activate)
            {
                appWindow.Show(true);
                Activate();
            }
            else if (!appWindow.IsVisible)
            {
                appWindow.Show(false);
            }
        }
        catch { }
    }

    public void HideFloating()
    {
        _shouldBeShown = false;
        _sizeBadgeHideTimer.Stop();
        _sizeBadge.Visibility = Visibility.Collapsed;
        try
        {
            if (AppWindow is { IsVisible: true } appWin)
                appWin.Hide();
        }
        catch { }
    }

    public void DestroyWindow()
    {
        if (_closingPermanently) return;
        _closingPermanently = true;
        _shouldBeShown = false;
        _sizeBadgeHideTimer.Stop();
        DetachOwnerObserver();
        BodyHost.Children.Clear();
        try
        {
            if (AppWindow is { } appWin)
            {
                appWin.Closing -= OnAppWindowClosing;
                appWin.Changed -= OnAppWindowChanged;
            }
        }
        catch { }
        try { Close(); } catch { }
    }

    private void OnAppWindowClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (_closingPermanently || App.CurrentApp.IsExitingApp)
            return;

        args.Cancel = true;
        RequestCloseCompanion?.Invoke();
    }

    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (_closingPermanently || _suppressGeometryEvents || !_shouldBeShown || !sender.IsVisible)
            return;
        if (!args.DidSizeChange && !args.DidPositionChange)
            return;
        if (sender.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized)
            return;

        var pos = sender.Position;
        var sz = sender.Size;
        if (sz.Width <= 100 || sz.Height <= 100)
            return;

        double scale = ThemeHelper.GetWindowScale(this);
        double wDip = Math.Max(CompanionDeckGeometry.MinWidth, Math.Round(sz.Width / scale));
        double hDip = Math.Max(CompanionDeckGeometry.MinHeight, Math.Round(sz.Height / scale));

        if (args.DidSizeChange && (sz.Width != _lastRecordedSize.Width || sz.Height != _lastRecordedSize.Height))
        {
            _lastRecordedSize = sz;
            _sizeBadgeText.Text = $"{(int)wDip} × {(int)hDip}";
            _sizeBadge.Visibility = Visibility.Visible;
            _sizeBadgeHideTimer.Stop();
            _sizeBadgeHideTimer.Start();
        }

        UserBoundsChanged?.Invoke(pos.X, pos.Y, wDip, hDip);
    }

    private void OnRootKeyDown(object sender, KeyRoutedEventArgs e)
    {
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);

        if (ctrl && !shift && !alt && e.Key == VirtualKey.J)
        {
            RequestCloseCompanion?.Invoke();
            e.Handled = true;
        }
    }

    public static IReadOnlyList<CompanionDeckGeometry.ScreenRectInt> QueryAllWorkAreas(AppWindow? preferredWindow)
    {
        var list = new List<CompanionDeckGeometry.ScreenRectInt>();
        try
        {
            var all = DisplayArea.FindAll();
            int count = all.Count;
            for (int i = 0; i < count; i++)
            {
                var d = all[i];
                if (d is not null && d.WorkArea.Width > 0 && d.WorkArea.Height > 0)
                {
                    list.Add(new CompanionDeckGeometry.ScreenRectInt(
                        d.WorkArea.X, d.WorkArea.Y, d.WorkArea.Width, d.WorkArea.Height));
                }
            }
        }
        catch { }

        if (list.Count == 0)
        {
            try
            {
                var fallback = preferredWindow is not null
                    ? DisplayArea.GetFromWindowId(preferredWindow.Id, DisplayAreaFallback.Primary)
                    : DisplayArea.Primary;
                if (fallback is not null)
                {
                    list.Add(new CompanionDeckGeometry.ScreenRectInt(
                        fallback.WorkArea.X, fallback.WorkArea.Y, fallback.WorkArea.Width, fallback.WorkArea.Height));
                }
            }
            catch { }
        }

        return list;
    }
}
