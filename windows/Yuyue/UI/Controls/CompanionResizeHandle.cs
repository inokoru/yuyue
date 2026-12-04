using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Yuyue.Core;

namespace Yuyue.UI.Controls;

/// <summary>
/// Invisible edge/corner resize strip for the floating Windows 11 Book Companion card,
/// exposing native WinUI 3 directional resize cursors via <see cref="Microsoft.UI.Xaml.UIElement.ProtectedCursor"/>.
/// </summary>
public sealed class CompanionResizeHandle : Grid
{
    private CompanionResizeEdge _edge = CompanionResizeEdge.None;
    private bool _resizing;
    private Point _startRootPos;

    public CompanionResizeEdge Edge
    {
        get => _edge;
        set
        {
            if (_edge == value) return;
            _edge = value;
            UpdateCursor();
        }
    }

    public event Action<CompanionResizeEdge>? ResizeStarted;
    public event Action<CompanionResizeEdge, double, double>? ResizeDelta;
    public event Action<CompanionResizeEdge>? ResizeCompleted;
    public event Action? ResetDoubleTapped;

    public CompanionResizeHandle()
    {
        Background = new SolidColorBrush(Colors.Transparent);
        UpdateCursor();

        PointerPressed += OnPointerPressed;
        PointerMoved += OnPointerMoved;
        PointerReleased += OnPointerReleased;
        PointerCanceled += OnPointerReleased;
        PointerCaptureLost += OnPointerCaptureLost;
        DoubleTapped += OnDoubleTapped;
    }

    private void UpdateCursor()
    {
        var shape = _edge switch
        {
            CompanionResizeEdge.North or CompanionResizeEdge.South => InputSystemCursorShape.SizeNorthSouth,
            CompanionResizeEdge.East or CompanionResizeEdge.West => InputSystemCursorShape.SizeWestEast,
            CompanionResizeEdge.NorthWest or CompanionResizeEdge.SouthEast => InputSystemCursorShape.SizeNorthwestSoutheast,
            CompanionResizeEdge.NorthEast or CompanionResizeEdge.SouthWest => InputSystemCursorShape.SizeNortheastSouthwest,
            _ => InputSystemCursorShape.Arrow,
        };
        ProtectedCursor = InputSystemCursor.Create(shape);
    }

    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (_edge == CompanionResizeEdge.None) return;
        if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        _resizing = true;
        _startRootPos = e.GetCurrentPoint(null).Position;
        CapturePointer(e.Pointer);
        ResizeStarted?.Invoke(_edge);
        e.Handled = true;
    }

    private void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_resizing) return;
        var cur = e.GetCurrentPoint(null).Position;
        ResizeDelta?.Invoke(_edge, cur.X - _startRootPos.X, cur.Y - _startRootPos.Y);
        e.Handled = true;
    }

    private void FinishResize(Pointer? pointer)
    {
        if (!_resizing) return;
        _resizing = false;
        if (pointer is not null)
        {
            try { ReleasePointerCapture(pointer); } catch { }
        }
        ResizeCompleted?.Invoke(_edge);
    }

    private void OnPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_resizing) return;
        FinishResize(e.Pointer);
        e.Handled = true;
    }

    private void OnPointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        FinishResize(null);
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        ResetDoubleTapped?.Invoke();
        e.Handled = true;
    }
}

/// <summary>
/// Draggable header surface for Book Companion (supports continuous Sidebar-to-Floating undock
/// by forwarding left-button press to <c>WorkspaceGrid</c> pointer capture).
/// </summary>
public sealed class CompanionHeaderDragStrip : Grid
{
    public event Action<PointerRoutedEventArgs>? DragInitiated;

    public CompanionHeaderDragStrip()
    {
        Background = new SolidColorBrush(Colors.Transparent);
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.Arrow);

        PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
            DragInitiated?.Invoke(e);
        };
    }

    public void SetDraggingCursor(bool dragging)
    {
        ProtectedCursor = InputSystemCursor.Create(dragging ? InputSystemCursorShape.SizeAll : InputSystemCursorShape.Arrow);
    }
}
