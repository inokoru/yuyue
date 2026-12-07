using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.UI.Library;

public sealed partial class LibraryView
{
    internal enum MarqueeSelectionMode
    {
        Replace,
        Add,
        Toggle,
    }

    internal enum MarqueeTargetKind
    {
        None,
        Books,
        Notes,
    }

    private const double MarqueeDragThresholdPx = 5.0;
    private const double MarqueeAutoScrollEdgePx = 36.0;
    private const double MarqueeAutoScrollMaxStepPx = 18.0;

    private readonly HashSet<DependencyObject> _nonMarqueeOriginElements = new();
    private readonly Dictionary<string, Border> _noteElementsByKey = new(StringComparer.Ordinal);
    private readonly List<Action> _noteSelectionVisualUpdaters = [];
    private List<string> _visibleBookIdsOrder = [];
    private string? _selectionAnchorBookId;

    private MarqueeTargetKind _marqueeTargetKind = MarqueeTargetKind.None;
    private bool _marqueeNotesWasSelecting;
    private bool _marqueePending;
    private bool _marqueeActive;
    private bool _marqueePointerCaptured;
    private uint _marqueePointerId;
    private Pointer? _marqueeCapturedPointer;
    private Point _marqueeStartViewportPoint;
    private Point _marqueeAnchorContentPoint;
    private Point _marqueeLastViewportPoint;
    private MarqueeSelectionMode _marqueeMode = MarqueeSelectionMode.Replace;
    private HashSet<string> _marqueeInitialSelection = new(StringComparer.OrdinalIgnoreCase);
    private List<(string Id, Rect Bounds)> _marqueeItemBounds = [];
    private DispatcherTimer? _marqueeAutoScrollTimer;
    private bool _suppressNextScrollerTap;

    private void InitializeMarqueeSelection()
    {
        MainStageHost.AddHandler(
            UIElement.PointerPressedEvent,
            new PointerEventHandler(MainStageHost_PointerPressed),
            handledEventsToo: true);
        MainStageHost.AddHandler(
            UIElement.PointerMovedEvent,
            new PointerEventHandler(MainStageHost_PointerMoved),
            handledEventsToo: true);
        MainStageHost.AddHandler(
            UIElement.PointerReleasedEvent,
            new PointerEventHandler(MainStageHost_PointerReleased),
            handledEventsToo: true);
        MainStageHost.AddHandler(
            UIElement.PointerCanceledEvent,
            new PointerEventHandler(MainStageHost_PointerCanceled),
            handledEventsToo: true);
        MainStageHost.AddHandler(
            UIElement.PointerCaptureLostEvent,
            new PointerEventHandler(MainStageHost_PointerCaptureLost),
            handledEventsToo: true);
        MainStageHost.AddHandler(
            UIElement.PointerWheelChangedEvent,
            new PointerEventHandler(MainStageHost_PointerWheelChanged),
            handledEventsToo: true);
    }

    internal static MarqueeSelectionMode ResolveMarqueeSelectionMode(bool ctrlPressed, bool shiftPressed)
    {
        if (ctrlPressed) return MarqueeSelectionMode.Toggle;
        if (shiftPressed) return MarqueeSelectionMode.Add;
        return MarqueeSelectionMode.Replace;
    }

    internal static bool HasExceededMarqueeThreshold(Point start, Point current, double threshold = MarqueeDragThresholdPx)
    {
        double dx = current.X - start.X;
        double dy = current.Y - start.Y;
        return (dx * dx) + (dy * dy) >= (threshold * threshold);
    }

    internal static Rect BuildNormalizedMarqueeRect(Point anchorContent, Point currentContent)
    {
        double left = Math.Min(anchorContent.X, currentContent.X);
        double top = Math.Min(anchorContent.Y, currentContent.Y);
        double right = Math.Max(anchorContent.X, currentContent.X);
        double bottom = Math.Max(anchorContent.Y, currentContent.Y);
        return new Rect(left, top, right - left, bottom - top);
    }

    internal static bool MarqueeIntersectsItem(Rect marquee, Rect item)
    {
        if (item.Width <= 0 || item.Height <= 0) return false;
        bool overlapX = marquee.Width > 0
            ? (item.Left < marquee.Right && item.Right > marquee.Left)
            : (item.Left <= marquee.Left && item.Right >= marquee.Left);
        bool overlapY = marquee.Height > 0
            ? (item.Top < marquee.Bottom && item.Bottom > marquee.Top)
            : (item.Top <= marquee.Top && item.Bottom >= marquee.Top);
        return overlapX && overlapY;
    }

    internal static HashSet<string> ComputeMarqueeSelection(
        IReadOnlySet<string> initialSelection,
        IReadOnlyList<(string Id, Rect Bounds)> items,
        Rect marqueeRect,
        MarqueeSelectionMode mode,
        IEqualityComparer<string>? comparer = null)
    {
        var cmp = comparer ?? StringComparer.OrdinalIgnoreCase;
        var hits = new HashSet<string>(cmp);
        for (int i = 0; i < items.Count; i++)
        {
            if (MarqueeIntersectsItem(marqueeRect, items[i].Bounds))
                hits.Add(items[i].Id);
        }

        var result = new HashSet<string>(cmp);
        switch (mode)
        {
            case MarqueeSelectionMode.Add:
                result.UnionWith(initialSelection);
                result.UnionWith(hits);
                break;

            case MarqueeSelectionMode.Toggle:
                result.UnionWith(initialSelection);
                result.SymmetricExceptWith(hits);
                break;

            default:
                result.UnionWith(hits);
                break;
        }
        return result;
    }

    internal static double ComputeMarqueeAutoScrollDelta(
        double pointerY,
        double viewportHeight,
        double edgeMargin = MarqueeAutoScrollEdgePx,
        double maxStep = MarqueeAutoScrollMaxStepPx)
    {
        if (viewportHeight <= 0 || edgeMargin <= 0 || maxStep <= 0) return 0.0;
        double effectiveMargin = Math.Min(edgeMargin, viewportHeight * 0.35);
        if (effectiveMargin <= 0) return 0.0;

        const double minStep = 2.0;
        double span = Math.Max(0.0, maxStep - minStep);

        if (pointerY < effectiveMargin)
        {
            double dist = effectiveMargin - pointerY;
            double ratio = Math.Clamp(dist / effectiveMargin, 0.0, 2.5);
            return -(minStep + ratio * span);
        }

        double bottomStart = viewportHeight - effectiveMargin;
        if (pointerY > bottomStart)
        {
            double dist = pointerY - bottomStart;
            double ratio = Math.Clamp(dist / effectiveMargin, 0.0, 2.5);
            return minStep + ratio * span;
        }

        return 0.0;
    }

    internal static IReadOnlyList<string> ComputeRangeSelectionIds(
        IReadOnlyList<string> orderedIds,
        string? anchorId,
        string targetId)
    {
        if (orderedIds.Count == 0 || string.IsNullOrEmpty(anchorId))
            return [targetId];

        int a = -1;
        int b = -1;
        for (int i = 0; i < orderedIds.Count; i++)
        {
            if (a < 0 && string.Equals(orderedIds[i], anchorId, StringComparison.OrdinalIgnoreCase))
                a = i;
            if (b < 0 && string.Equals(orderedIds[i], targetId, StringComparison.OrdinalIgnoreCase))
                b = i;
            if (a >= 0 && b >= 0) break;
        }

        if (a < 0 || b < 0)
            return [targetId];

        int lo = Math.Min(a, b);
        int hi = Math.Max(a, b);
        var list = new List<string>(hi - lo + 1);
        for (int i = lo; i <= hi; i++)
            list.Add(orderedIds[i]);
        return list;
    }

    internal static string EncodeBookDragPayload(string draggedBookId, IReadOnlyCollection<string> selectedBookIds)
    {
        if (selectedBookIds.Count > 1 && selectedBookIds.Contains(draggedBookId, StringComparer.OrdinalIgnoreCase))
        {
            var unique = selectedBookIds
                .Where(id => !string.IsNullOrWhiteSpace(id))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();
            if (unique.Length > 1)
                return "yuyue-books:" + string.Join("\n", unique);
        }
        return $"yuyue-book:{draggedBookId}";
    }

    internal static IReadOnlyList<string> ParseBookDragPayload(string? payload)
    {
        if (string.IsNullOrEmpty(payload)) return [];
        if (payload.StartsWith("yuyue-books:", StringComparison.Ordinal))
        {
            return payload["yuyue-books:".Length..]
                .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        if (payload.StartsWith("yuyue-book:", StringComparison.Ordinal))
        {
            string id = payload["yuyue-book:".Length..].Trim();
            return string.IsNullOrEmpty(id) ? [] : [id];
        }
        return [];
    }

    private bool IsNonMarqueeOrigin(DependencyObject? source)
    {
        var cur = source;
        while (cur is not null && !ReferenceEquals(cur, MainStageHost))
        {
            if (_nonMarqueeOriginElements.Contains(cur))
                return true;
            if (cur is ScrollBar
                or Thumb
                or ButtonBase
                or TextBox
                or RichEditBox
                or PasswordBox
                or Slider
                or ComboBox)
                return true;
            try
            {
                cur = VisualTreeHelper.GetParent(cur);
            }
            catch
            {
                break;
            }
        }
        return false;
    }

    private MarqueeTargetKind GetActiveMarqueeTargetKind()
    {
        if (IsBooksSection() && _bookElementsById.Count > 0)
            return MarqueeTargetKind.Books;
        if (_activeSection == "notes" && _noteElementsByKey.Count > 0)
            return MarqueeTargetKind.Notes;
        return MarqueeTargetKind.None;
    }

    private void MainStageHost_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (_marqueePending || _marqueeActive) return;
        _suppressNextScrollerTap = false;

        var targetKind = GetActiveMarqueeTargetKind();
        if (targetKind == MarqueeTargetKind.None) return;
        if (e.Pointer.PointerDeviceType is not (PointerDeviceType.Mouse or PointerDeviceType.Pen)) return;

        var pt = e.GetCurrentPoint(MainScroller);
        if (!pt.Properties.IsLeftButtonPressed) return;

        double viewportW = MainScroller.ViewportWidth > 0 ? MainScroller.ViewportWidth : MainScroller.ActualWidth;
        double viewportH = MainScroller.ViewportHeight > 0 ? MainScroller.ViewportHeight : MainScroller.ActualHeight;
        if (pt.Position.X < 0 || pt.Position.X > viewportW || pt.Position.Y < 0 || pt.Position.Y > viewportH)
            return;

        if (IsNonMarqueeOrigin(e.OriginalSource as DependencyObject))
            return;

        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);

        _marqueeTargetKind = targetKind;
        _marqueeMode = ResolveMarqueeSelectionMode(ctrl, shift);
        _marqueePointerId = e.Pointer.PointerId;
        _marqueePending = true;
        _marqueeActive = false;
        _marqueeStartViewportPoint = pt.Position;
        _marqueeLastViewportPoint = pt.Position;
        _marqueeAnchorContentPoint = new Point(
            pt.Position.X + MainScroller.HorizontalOffset,
            pt.Position.Y + MainScroller.VerticalOffset);
        _marqueeCapturedPointer = e.Pointer;
        _marqueePointerCaptured = MainStageHost.CapturePointer(e.Pointer);
    }

    private void MainStageHost_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if ((!_marqueePending && !_marqueeActive) || e.Pointer.PointerId != _marqueePointerId)
            return;

        var pt = e.GetCurrentPoint(MainScroller);
        if (!pt.Properties.IsLeftButtonPressed)
        {
            if (_marqueeActive)
                FinishMarqueeSelection();
            else
                ResetMarqueeTrackingState();
            return;
        }

        _marqueeLastViewportPoint = pt.Position;

        if (_marqueePending && !_marqueeActive)
        {
            if (!HasExceededMarqueeThreshold(_marqueeStartViewportPoint, pt.Position))
                return;
            BeginActiveMarquee();
        }

        UpdateMarqueeAtOffset(MainScroller.HorizontalOffset, MainScroller.VerticalOffset);
        e.Handled = true;
    }

    private void MainStageHost_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if ((!_marqueePending && !_marqueeActive) || e.Pointer.PointerId != _marqueePointerId)
            return;

        if (_marqueeActive)
        {
            _marqueeLastViewportPoint = e.GetCurrentPoint(MainScroller).Position;
            UpdateMarqueeAtOffset(MainScroller.HorizontalOffset, MainScroller.VerticalOffset);
            FinishMarqueeSelection();
            e.Handled = true;
            return;
        }

        // Empty-space click without exceeding drag threshold
        var mode = _marqueeMode;
        var kind = _marqueeTargetKind;
        ResetMarqueeTrackingState();
        _suppressNextScrollerTap = true;

        if (kind == MarqueeTargetKind.Books && mode == MarqueeSelectionMode.Replace)
        {
            _lastClickedBookId = null;
            _selectionAnchorBookId = null;
            if (_selectedBookIds.Count > 0)
            {
                _selectedBookIds.Clear();
                UpdateBatchBarAndSelectionVisuals();
            }
        }
    }

    private void MainStageHost_PointerCanceled(object sender, PointerRoutedEventArgs e)
    {
        if ((!_marqueePending && !_marqueeActive) || e.Pointer.PointerId != _marqueePointerId)
            return;
        CancelMarqueeSelection(restoreInitialSelection: true);
    }

    private void MainStageHost_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        if (!_marqueePending && !_marqueeActive) return;
        if (_marqueeActive)
            FinishMarqueeSelection();
        else
            ResetMarqueeTrackingState();
    }

    private void MainStageHost_PointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        if (!_marqueeActive) return;
        var pt = e.GetCurrentPoint(MainScroller);
        int wheelDelta = pt.Properties.MouseWheelDelta;
        if (wheelDelta == 0) return;

        _marqueeLastViewportPoint = pt.Position;
        double current = MainScroller.VerticalOffset;
        double maxOffset = MainScroller.ScrollableHeight;
        double next = Math.Clamp(current - wheelDelta * 0.6, 0.0, maxOffset);
        if (Math.Abs(next - current) >= 0.1)
        {
            MainScroller.ChangeView(null, next, null, disableAnimation: true);
            UpdateMarqueeAtOffset(MainScroller.HorizontalOffset, next);
        }
        e.Handled = true;
    }

    private void MainScroller_ViewChanged(object sender, ScrollViewerViewChangedEventArgs e)
    {
        if (_marqueeActive)
            UpdateMarqueeAtOffset(MainScroller.HorizontalOffset, MainScroller.VerticalOffset);
    }

    private void BeginActiveMarquee()
    {
        _marqueePending = false;
        _marqueeActive = true;
        _lastClickedBookId = null;
        if (RootGrid.XamlRoot is { } xr
            && FocusManager.GetFocusedElement(xr) is TextBox or RichEditBox or PasswordBox)
        {
            MainScroller.Focus(FocusState.Programmatic);
        }
        if (_marqueeTargetKind == MarqueeTargetKind.Notes)
        {
            _marqueeNotesWasSelecting = _notesSelecting;
            _marqueeInitialSelection = new HashSet<string>(_selectedNoteKeys, StringComparer.Ordinal);
            ClearNotesDockNotice();
            _notesSelecting = true;
            _marqueeItemBounds = CaptureContentBounds(_noteElementsByKey);
            UpdateNotesSelectionChrome();
        }
        else
        {
            _marqueeInitialSelection = new HashSet<string>(_selectedBookIds, StringComparer.OrdinalIgnoreCase);
            _marqueeItemBounds = CaptureContentBounds(_bookElementsById);
        }

        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        MarqueeSelectionBox.Background = ThemeHelper.Brush(
            Color.FromArgb(dark ? (byte)54 : (byte)38, tc.Accent.R, tc.Accent.G, tc.Accent.B));
        MarqueeSelectionBox.BorderBrush = ThemeHelper.Brush(
            Color.FromArgb(dark ? (byte)220 : (byte)205, tc.Accent.R, tc.Accent.G, tc.Accent.B));

        MarqueeOverlayCanvas.Visibility = Visibility.Visible;
        StartMarqueeAutoScroll();
    }

    private List<(string Id, Rect Bounds)> CaptureContentBounds(IReadOnlyDictionary<string, Border> elements)
    {
        var list = new List<(string Id, Rect Bounds)>(elements.Count);
        double hOff = MainScroller.HorizontalOffset;
        double vOff = MainScroller.VerticalOffset;

        foreach (var (id, elem) in elements)
        {
            if (elem.ActualWidth <= 0 || elem.ActualHeight <= 0) continue;
            try
            {
                var topLeft = elem.TransformToVisual(MainScroller).TransformPoint(new Point(0, 0));
                list.Add((id, new Rect(topLeft.X + hOff, topLeft.Y + vOff, elem.ActualWidth, elem.ActualHeight)));
            }
            catch
            {
                // Element detached or visual tree not yet laid out
            }
        }
        return list;
    }

    private void UpdateNotesMarqueeVisualsAndChrome()
    {
        foreach (var updater in _noteSelectionVisualUpdaters)
            updater();
        UpdateNotesSelectionChrome();
    }

    private void UpdateMarqueeAtOffset(double horizontalOffset, double verticalOffset)
    {
        if (!_marqueeActive) return;

        double viewportW = MainScroller.ViewportWidth > 0 ? MainScroller.ViewportWidth : MainScroller.ActualWidth;
        double viewportH = MainScroller.ViewportHeight > 0 ? MainScroller.ViewportHeight : MainScroller.ActualHeight;
        double contentMaxX = Math.Max(viewportW, MainScroller.ExtentWidth);
        double contentMaxY = Math.Max(viewportH, MainScroller.ExtentHeight);

        double currentContentX = Math.Clamp(_marqueeLastViewportPoint.X + horizontalOffset, 0.0, contentMaxX);
        double currentContentY = Math.Clamp(_marqueeLastViewportPoint.Y + verticalOffset, 0.0, contentMaxY);

        var marqueeContentRect = BuildNormalizedMarqueeRect(
            _marqueeAnchorContentPoint,
            new Point(currentContentX, currentContentY));

        MarqueeOverlayCanvas.Clip = new RectangleGeometry
        {
            Rect = new Rect(0, 0, Math.Max(0, viewportW), Math.Max(0, viewportH)),
        };
        Canvas.SetLeft(MarqueeSelectionBox, marqueeContentRect.X - horizontalOffset);
        Canvas.SetTop(MarqueeSelectionBox, marqueeContentRect.Y - verticalOffset);
        MarqueeSelectionBox.Width = Math.Max(1.0, marqueeContentRect.Width);
        MarqueeSelectionBox.Height = Math.Max(1.0, marqueeContentRect.Height);

        if (_marqueeTargetKind == MarqueeTargetKind.Notes)
        {
            var nextSelection = ComputeMarqueeSelection(
                _marqueeInitialSelection,
                _marqueeItemBounds,
                marqueeContentRect,
                _marqueeMode,
                StringComparer.Ordinal);

            if (!_selectedNoteKeys.SetEquals(nextSelection))
            {
                _selectedNoteKeys.Clear();
                foreach (var key in nextSelection)
                    _selectedNoteKeys.Add(key);
                UpdateNotesMarqueeVisualsAndChrome();
            }
            return;
        }

        var nextBooks = ComputeMarqueeSelection(
            _marqueeInitialSelection,
            _marqueeItemBounds,
            marqueeContentRect,
            _marqueeMode,
            StringComparer.OrdinalIgnoreCase);

        if (!_selectedBookIds.SetEquals(nextBooks))
        {
            _selectedBookIds.Clear();
            foreach (var id in nextBooks)
                _selectedBookIds.Add(id);
            UpdateBatchBarAndSelectionVisuals();
        }
    }

    private void StartMarqueeAutoScroll()
    {
        if (_marqueeAutoScrollTimer is null)
        {
            _marqueeAutoScrollTimer = new DispatcherTimer
            {
                Interval = System.TimeSpan.FromMilliseconds(16),
            };
            _marqueeAutoScrollTimer.Tick += MarqueeAutoScrollTimer_Tick;
        }
        if (!_marqueeAutoScrollTimer.IsEnabled)
            _marqueeAutoScrollTimer.Start();
    }

    private void StopMarqueeAutoScroll()
    {
        _marqueeAutoScrollTimer?.Stop();
    }

    private void MarqueeAutoScrollTimer_Tick(object? sender, object e)
    {
        if (!_marqueeActive || _disposed)
        {
            StopMarqueeAutoScroll();
            return;
        }

        double viewportH = MainScroller.ViewportHeight > 0 ? MainScroller.ViewportHeight : MainScroller.ActualHeight;
        double dy = ComputeMarqueeAutoScrollDelta(_marqueeLastViewportPoint.Y, viewportH);
        if (Math.Abs(dy) < 0.01) return;

        double current = MainScroller.VerticalOffset;
        double maxOffset = MainScroller.ScrollableHeight;
        double next = Math.Clamp(current + dy, 0.0, maxOffset);
        if (Math.Abs(next - current) < 0.1) return;

        MainScroller.ChangeView(null, next, null, disableAnimation: true);
        UpdateMarqueeAtOffset(MainScroller.HorizontalOffset, next);
    }

    private void FinishMarqueeSelection()
    {
        _suppressNextScrollerTap = true;
        var kind = _marqueeTargetKind;
        bool notesWasSelecting = _marqueeNotesWasSelecting;

        if (kind == MarqueeTargetKind.Notes)
        {
            if (_selectedNoteKeys.Count == 0)
            {
                _notesSelectAnchorKey = null;
                if (!notesWasSelecting)
                    _notesSelecting = false;
            }
            else if (_notesSelectAnchorKey is null || !_selectedNoteKeys.Contains(_notesSelectAnchorKey))
            {
                _notesSelectAnchorKey = _notesVisibleEntries
                    .Select(e => NoteKey(e.BookId, e.Mark.Id))
                    .FirstOrDefault(k => _selectedNoteKeys.Contains(k))
                    ?? _selectedNoteKeys.First();
            }

            ResetMarqueeTrackingState();
            if (_notesSelecting)
                RerenderNotesIfMounted();
            else
                UpdateNotesMarqueeVisualsAndChrome();
            return;
        }

        if (_selectedBookIds.Count == 0)
        {
            _selectionAnchorBookId = null;
        }
        else if (_selectionAnchorBookId is null || !_selectedBookIds.Contains(_selectionAnchorBookId))
        {
            _selectionAnchorBookId = _visibleBookIdsOrder.FirstOrDefault(id => _selectedBookIds.Contains(id))
                ?? _selectedBookIds.First();
        }
        ResetMarqueeTrackingState();
    }

    private void CancelMarqueeSelection(bool restoreInitialSelection)
    {
        bool wasActive = _marqueeActive;
        var kind = _marqueeTargetKind;
        bool notesWasSelecting = _marqueeNotesWasSelecting;
        HashSet<string>? restore = (wasActive && restoreInitialSelection)
            ? new HashSet<string>(_marqueeInitialSelection, kind == MarqueeTargetKind.Notes ? StringComparer.Ordinal : StringComparer.OrdinalIgnoreCase)
            : null;

        if (wasActive)
            _suppressNextScrollerTap = true;

        ResetMarqueeTrackingState();

        if (restore is null)
            return;

        if (kind == MarqueeTargetKind.Notes)
        {
            _notesSelecting = notesWasSelecting;
            _selectedNoteKeys.Clear();
            foreach (var key in restore)
                _selectedNoteKeys.Add(key);
            UpdateNotesMarqueeVisualsAndChrome();
            return;
        }

        if (!_selectedBookIds.SetEquals(restore))
        {
            _selectedBookIds.Clear();
            foreach (var id in restore)
                _selectedBookIds.Add(id);
            UpdateBatchBarAndSelectionVisuals();
        }
    }

    private void ResetMarqueeTrackingState()
    {
        StopMarqueeAutoScroll();
        var capturedPointer = _marqueeCapturedPointer;
        bool wasCaptured = _marqueePointerCaptured;

        _marqueeTargetKind = MarqueeTargetKind.None;
        _marqueeNotesWasSelecting = false;
        _marqueePending = false;
        _marqueeActive = false;
        _marqueePointerCaptured = false;
        _marqueeCapturedPointer = null;
        _marqueePointerId = 0;
        _marqueeItemBounds.Clear();
        _marqueeInitialSelection.Clear();

        if (MarqueeOverlayCanvas is not null)
            MarqueeOverlayCanvas.Visibility = Visibility.Collapsed;
        if (MarqueeSelectionBox is not null)
        {
            MarqueeSelectionBox.Width = 0;
            MarqueeSelectionBox.Height = 0;
        }

        if (wasCaptured)
        {
            try
            {
                if (capturedPointer is not null)
                    MainStageHost.ReleasePointerCapture(capturedPointer);
                else
                    MainStageHost.ReleasePointerCaptures();
            }
            catch { }
        }
    }

    private void TryShowBatchContextMenu(FrameworkElement anchor, ContextRequestedEventArgs e, BookSummary book)
    {
        if (_selectedBookIds.Count <= 1 || !_selectedBookIds.Contains(book.Id))
            return;

        var menu = BuildBatchBookMenuFlyout();
        UiTypography.ApplyFlyout(menu);
        if (e.TryGetPosition(anchor, out var pos))
            menu.ShowAt(anchor, new FlyoutShowOptions { Position = pos });
        else
            menu.ShowAt(anchor);
        e.Handled = true;
    }

    private MenuFlyout BuildBatchBookMenuFlyout()
    {
        var menu = new MenuFlyout();

        var openItem = new MenuFlyoutItem
        {
            Text = L10n.T("在新标签打开"),
            KeyboardAcceleratorTextOverride = "Enter",
        };
        openItem.Click += (_, _) => OpenSelectedBooksInTabs();
        menu.Items.Add(openItem);

        menu.Items.Add(new MenuFlyoutSeparator());

        var statusSub = new MenuFlyoutSubItem { Text = L10n.T("状态") };
        foreach (var (st, lbl) in new[]
        {
            (ReadingStatus.Reading, "在读"),
            (ReadingStatus.Want, "想读"),
            (ReadingStatus.Finished, "读过"),
            (ReadingStatus.Paused, "搁置"),
            (ReadingStatus.Dropped, "弃读"),
        })
        {
            var sCap = st;
            var lblCap = lbl;
            var subItem = new MenuFlyoutItem { Text = L10n.T(lbl) };
            subItem.Click += (_, _) => ApplyBatchStatus(sCap, lblCap);
            statusSub.Items.Add(subItem);
        }
        menu.Items.Add(statusSub);

        var colItem = new MenuFlyoutItem { Text = L10n.T("加入合集…") };
        colItem.Click += (_, _) =>
        {
            var targets = _keptBooks.Where(b => _selectedBookIds.Contains(b.Id)).ToList();
            if (targets.Count > 0) _ = ShowPickCollectionDialogAsync(targets);
        };
        menu.Items.Add(colItem);

        menu.Items.Add(new MenuFlyoutSeparator());

        var delItem = new MenuFlyoutItem
        {
            Text = L10n.T("删除"),
            KeyboardAcceleratorTextOverride = "Del",
            Foreground = (Brush)Application.Current.Resources["YYDangerBrush"],
        };
        delItem.Click += (_, _) =>
        {
            var targets = _keptBooks.Where(b => _selectedBookIds.Contains(b.Id)).ToList();
            if (targets.Count > 0) _ = HandleDeleteBooksAsync(targets);
        };
        menu.Items.Add(delItem);

        return menu;
    }

    private void ApplyBatchStatus(ReadingStatus targetStatus, string statusLabel)
    {
        var snapshots = _shelfBooks
            .Concat(_keptBooks)
            .GroupBy(b => b.Id, StringComparer.OrdinalIgnoreCase)
            .Select(g => g.First())
            .Where(b => _selectedBookIds.Contains(b.Id) && b.Status != targetStatus)
            .Select(b => (b.Id, Prev: b.Status))
            .ToList();
        if (snapshots.Count == 0) return;
        foreach (var (id, prev) in snapshots)
        {
            try { ApplyBookStatusRaw(id, prev, targetStatus); } catch { }
        }
        RefreshBooks();
        ShowToast(
            $"已将 {snapshots.Count} 本书标为「{L10n.T(statusLabel)}」",
            canUndo: true,
            undo: () =>
            {
                foreach (var (id, prev) in snapshots)
                    try { ApplyBookStatusRaw(id, targetStatus, prev); } catch { }
                RefreshBooks();
            });
    }
}
