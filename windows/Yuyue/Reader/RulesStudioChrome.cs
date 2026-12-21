using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// Shared Windows 11 Fluent 2 Two-Column Studio primitives used by both
/// <see cref="ColorRulesDialog"/> (着色规则) and <see cref="BookToolsDialogs"/> (替换规则).
/// Aligns desktop information architecture with macOS (<c>ColorRules.swift</c> / <c>ReplaceRules.swift</c>)
/// while strictly following Windows 11 Fluent 2 geometry (6px/8px/10px radii, 3px left selection indicator,
/// recessed Fluent command footer, drag-and-drop reordering, and native <see cref="MenuFlyout"/> context menus).
/// </summary>
internal static class RulesStudioChrome
{
    public const double StudioWidth = 796;
    public const double StudioHeight = 628;
    public const double LeftPaneWidth = 276;
    public const double HeaderHeight = 50;

    public static Color SidebarBg(bool dark) =>
        dark ? Color.FromArgb(255, 27, 26, 24) : Color.FromArgb(255, 245, 242, 237);

    public static Color FooterBg(bool dark) =>
        dark ? Color.FromArgb(255, 25, 24, 22) : Color.FromArgb(255, 242, 239, 234);

    public static Color ContentBg(bool dark) =>
        dark ? Color.FromArgb(255, 32, 30, 28) : Color.FromArgb(255, 250, 248, 244);

    public static Grid CreateStudioShell(bool dark, out Grid leftHost, out Grid rightHost)
    {
        var p = ThemeHelper.Palette(dark);
        var root = new Grid
        {
            Width = StudioWidth,
            Height = StudioHeight,
            Background = ThemeHelper.Brush(ContentBg(dark)),
        };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(LeftPaneWidth) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        leftHost = new Grid { Background = ThemeHelper.Brush(SidebarBg(dark)) };
        Grid.SetColumn(leftHost, 0);
        root.Children.Add(leftHost);

        var sep = new Border { Background = ThemeHelper.Brush(p.Line) };
        Grid.SetColumn(sep, 1);
        root.Children.Add(sep);

        rightHost = new Grid { Background = ThemeHelper.Brush(ContentBg(dark)) };
        Grid.SetColumn(rightHost, 2);
        root.Children.Add(rightHost);

        return root;
    }

    public static Grid MakeColumnScaffold(
        FrameworkElement header,
        FrameworkElement body,
        FrameworkElement? footer,
        bool dark,
        bool bottomLeftCorner = false,
        bool bottomRightCorner = false)
    {
        var p = ThemeHelper.Palette(dark);
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(HeaderHeight) });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        Grid.SetRow(header, 0);
        grid.Children.Add(header);

        var topLine = new Border { Background = ThemeHelper.Brush(p.Line) };
        Grid.SetRow(topLine, 1);
        grid.Children.Add(topLine);

        Grid.SetRow(body, 2);
        grid.Children.Add(body);

        if (footer is not null)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var botLine = new Border { Background = ThemeHelper.Brush(p.Line) };
            Grid.SetRow(botLine, 3);
            grid.Children.Add(botLine);

            var footerWrap = new Border
            {
                Background = ThemeHelper.Brush(FooterBg(dark)),
                CornerRadius = new CornerRadius(0, 0, bottomRightCorner ? 10 : 0, bottomLeftCorner ? 10 : 0),
                Padding = new Thickness(14, 10, 14, 10),
                Child = footer,
            };
            Grid.SetRow(footerWrap, 4);
            grid.Children.Add(footerWrap);
        }

        return grid;
    }

    public static Grid MakeLeftHeader(string title, bool canCreate, Action onCreate, bool dark, YYTint tint)
    {
        var p = ThemeHelper.Palette(dark);
        var row = new Grid { Padding = new Thickness(14, 0, 12, 0), ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        row.Children.Add(new TextBlock
        {
            Text = L10n.T(title),
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        var newContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        newContent.Children.Add(YYIcons.Make("plus", 10.5, ThemeHelper.Brush(p.T1)));
        newContent.Children.Add(new TextBlock
        {
            Text = L10n.T("新建"),
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var newBtn = YYChrome.MakeDialogButton(newContent, onCreate, dark, tint, kind: "secondary", height: 28, horizontalPadding: 10);
        newBtn.IsEnabled = canCreate;
        AutomationProperties.SetName(newBtn, L10n.T("新建"));
        Grid.SetColumn(newBtn, 1);
        row.Children.Add(newBtn);

        return row;
    }

    /// <summary>
    /// Compact Fluent 2 bordered priority reorder pair (<c>↑</c> / <c>↓</c>) for the Right Editor header,
    /// keeping the narrow left list clean while giving one-click mouse access to priority ordering.
    /// </summary>
    public static Border MakePriorityControls(Action? onMoveUp, Action? onMoveDown, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 0 };

        Button MakeBtn(string glyph, string tip, Action? onClick)
        {
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Content = new TextBlock
                {
                    Text = glyph,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Center,
                },
                Width = 26,
                Height = 26,
                MinWidth = 26,
                MinHeight = 26,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(4),
                IsEnabled = onClick is not null,
            };
            ToolTipService.SetToolTip(btn, L10n.T(tip));
            if (onClick is not null) btn.Click += (_, _) => onClick();
            return btn;
        }

        row.Children.Add(MakeBtn("↑", "上移（提高优先级）", onMoveUp));
        row.Children.Add(new Border
        {
            Width = 1,
            Height = 14,
            Background = ThemeHelper.Brush(p.Line),
            VerticalAlignment = VerticalAlignment.Center,
        });
        row.Children.Add(MakeBtn("↓", "下移（降低优先级）", onMoveDown));

        return new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = row,
        };
    }

    public static Grid MakeRightHeader(
        string title,
        string? subtitle,
        Action onClose,
        bool dark,
        bool skipTitleL10n = false,
        FrameworkElement? trailingActions = null)
    {
        var p = ThemeHelper.Palette(dark);
        var row = new Grid { Padding = new Thickness(20, 0, 14, 0), ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var titleTb = new TextBlock
        {
            Text = skipTitleL10n ? title : L10n.T(title),
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            MaxWidth = 240,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        if (skipTitleL10n) L10n.Skip(titleTb);
        left.Children.Add(titleTb);

        if (!string.IsNullOrWhiteSpace(subtitle))
        {
            left.Children.Add(L10n.Skip(new TextBlock
            {
                Text = subtitle,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                MaxWidth = 150,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
        }
        row.Children.Add(left);

        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (trailingActions is not null) right.Children.Add(trailingActions);
        right.Children.Add(YYChrome.MakeDialogCloseButton(onClose, dark, size: 28));
        Grid.SetColumn(right, 1);
        row.Children.Add(right);

        return row;
    }

    /// <summary>
    /// Full-width Fluent 2 scope segmented bar with counts (<c>这本书 N | 全部书 M</c>).
    /// </summary>
    public static Border MakeScopeBar(bool scopeBook, int bookCount, int allCount, Action<bool> onSelect, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        Color activeBorderColor = dark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(20, 42, 43, 46);
        Color inactiveHoverColor = dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(12, 42, 43, 46);

        var grid = new Grid { ColumnSpacing = 2 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        Button MakeCell(int col, bool isBook, string label, int count)
        {
            bool on = scopeBook == isBook;
            var sp = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 12,
                FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            sp.Children.Add(L10n.Skip(new TextBlock
            {
                Text = count.ToString(),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            }));

            var bg = new SolidColorBrush(on ? p.Card : Colors.Transparent);
            var hoverBg = new SolidColorBrush(on ? p.Card : inactiveHoverColor);
            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(4),
                BorderThickness = new Thickness(on ? 1 : 0),
                BorderBrush = on ? ThemeHelper.Brush(activeBorderColor) : null,
                Background = bg,
                UseSystemFocusVisuals = false,
                Content = sp,
            };
            btn.Resources["ButtonBackground"] = bg;
            btn.Resources["ButtonBackgroundPointerOver"] = hoverBg;
            btn.Resources["ButtonBackgroundPressed"] = hoverBg;
            btn.Click += (_, _) => { if (scopeBook != isBook) onSelect(isBook); };
            Grid.SetColumn(btn, col);
            return btn;
        }

        grid.Children.Add(MakeCell(0, true, "这本书", bookCount));
        grid.Children.Add(MakeCell(1, false, "全部书", allCount));

        return new Border
        {
            Height = 28,
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(1),
            Child = grid,
        };
    }

    /// <summary>
    /// Clean Windows 11 Fluent 2 selectable rule row: 3px left accent indicator when selected,
    /// full breathing room for badge + title/subtitle, cleanly clamped 40px <see cref="ToggleSwitch"/>,
    /// native drag-and-drop reordering, and right-click <see cref="MenuFlyout"/>.
    /// </summary>
    public static Border MakeRuleListItem(
        bool selected,
        bool enabled,
        FrameworkElement? leading,
        FrameworkElement mainContent,
        Action onSelect,
        Action<bool> onToggle,
        Action? onMoveUp,
        Action? onMoveDown,
        Action onDelete,
        bool dark,
        YYTint tint,
        string? dragId = null,
        Action<string>? onDropRule = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        Color baseBg = selected ? p.Card : Colors.Transparent;
        Color hoverBg = selected
            ? p.Card
            : (dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(12, 42, 43, 46));
        Color borderCol = selected ? p.Line : Colors.Transparent;

        var rowGrid = new Grid { ColumnSpacing = 8, Padding = new Thickness(8, 6, 8, 6), Opacity = enabled ? 1.0 : 0.58 };
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        FrameworkElement bodyContent;
        if (leading is not null)
        {
            var inner = new Grid { ColumnSpacing = 9 };
            inner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
            inner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            leading.HorizontalAlignment = HorizontalAlignment.Stretch;
            Grid.SetColumn(leading, 0);
            Grid.SetColumn(mainContent, 1);
            inner.Children.Add(leading);
            inner.Children.Add(mainContent);
            bodyContent = inner;
        }
        else
        {
            bodyContent = mainContent;
        }

        var clickBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(4, 2, 0, 2),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = bodyContent,
        };
        clickBtn.Resources["ButtonBackground"] = new SolidColorBrush(Colors.Transparent);
        clickBtn.Resources["ButtonBackgroundPointerOver"] = new SolidColorBrush(Colors.Transparent);
        clickBtn.Resources["ButtonBackgroundPressed"] = new SolidColorBrush(Colors.Transparent);
        clickBtn.Click += (_, _) => onSelect();
        Grid.SetColumn(clickBtn, 0);
        rowGrid.Children.Add(clickBtn);

        // Use App.xaml's native 44px Fluent ToggleSwitch style (clean right-aligned pill, zero clipping)
        var sw = new ToggleSwitch
        {
            IsOn = enabled,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        bool wired = false;
        sw.Loaded += (_, _) => wired = true;
        sw.Toggled += (_, _) =>
        {
            if (wired) onToggle(sw.IsOn);
        };
        Grid.SetColumn(sw, 1);
        rowGrid.Children.Add(sw);

        var wrapGrid = new Grid();
        if (selected)
        {
            wrapGrid.Children.Add(new Border
            {
                Width = 3,
                Height = 18,
                CornerRadius = new CornerRadius(1.5),
                Background = ThemeHelper.Brush(tc.Accent),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(2, 0, 0, 0),
                IsHitTestVisible = false,
            });
        }
        wrapGrid.Children.Add(rowGrid);

        var card = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(baseBg),
            BorderBrush = ThemeHelper.Brush(borderCol),
            BorderThickness = new Thickness(1),
            Child = wrapGrid,
        };
        card.PointerEntered += (_, _) => { if (!selected) card.Background = ThemeHelper.Brush(hoverBg); };
        card.PointerExited += (_, _) => { if (!selected) card.Background = ThemeHelper.Brush(baseBg); };

        // Native drag-and-drop priority reordering
        if (!string.IsNullOrEmpty(dragId) && onDropRule is not null)
        {
            string capturedId = dragId;
            card.CanDrag = true;
            card.AllowDrop = true;
            card.DragStarting += (_, args) =>
            {
                args.Data.RequestedOperation = DataPackageOperation.Move;
                args.Data.Properties["YuyueRuleId"] = capturedId;
            };
            card.DragOver += (_, args) =>
            {
                if (args.DataView.Properties.TryGetValue("YuyueRuleId", out var v) && v is string src && src != capturedId)
                {
                    args.AcceptedOperation = DataPackageOperation.Move;
                    card.BorderBrush = ThemeHelper.Brush(tc.Accent);
                }
            };
            card.DragLeave += (_, _) => card.BorderBrush = ThemeHelper.Brush(borderCol);
            card.Drop += (_, args) =>
            {
                card.BorderBrush = ThemeHelper.Brush(borderCol);
                if (args.DataView.Properties.TryGetValue("YuyueRuleId", out var v) && v is string src && src != capturedId)
                    onDropRule(src);
            };
        }

        // Native Windows right-click context menu
        var ctx = new MenuFlyout();
        var editMi = new MenuFlyoutItem { Text = L10n.T("编辑") };
        editMi.Click += (_, _) => onSelect();
        ctx.Items.Add(editMi);
        if (onMoveUp is not null)
        {
            var upMi = new MenuFlyoutItem { Text = L10n.T("上移（提高优先级）") };
            upMi.Click += (_, _) => onMoveUp();
            ctx.Items.Add(upMi);
        }
        if (onMoveDown is not null)
        {
            var downMi = new MenuFlyoutItem { Text = L10n.T("下移（降低优先级）") };
            downMi.Click += (_, _) => onMoveDown();
            ctx.Items.Add(downMi);
        }
        ctx.Items.Add(new MenuFlyoutSeparator());
        var delMi = new MenuFlyoutItem { Text = L10n.T("删除"), Foreground = ThemeHelper.Brush(p.Danger) };
        delMi.Click += (_, _) => onDelete();
        ctx.Items.Add(delMi);
        card.ContextFlyout = ctx;

        return card;
    }

    public static Border MakePendingDraftRow(string title, string subtitle, bool dark, YYTint tint)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var stack = new StackPanel { Spacing = 2, Padding = new Thickness(12, 8, 10, 8) };
        stack.Children.Add(new TextBlock
        {
            Text = L10n.T(title),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(tc.Accent),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        stack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = subtitle,
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));

        var wrap = new Grid();
        wrap.Children.Add(new Border
        {
            Width = 3,
            Height = 18,
            CornerRadius = new CornerRadius(1.5),
            Background = ThemeHelper.Brush(tc.Accent),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(2, 0, 0, 0),
        });
        wrap.Children.Add(stack);

        return new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(tc.Edge),
            BorderThickness = new Thickness(1),
            Child = wrap,
        };
    }

    public static Border MakeUndoBanner(string message, Action onUndo, bool dark, YYTint tint)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var g = new Grid { ColumnSpacing = 6, Padding = new Thickness(10, 7, 8, 7) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        g.Children.Add(L10n.Skip(new TextBlock
        {
            Text = message,
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));

        var undoBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("撤销"),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(tc.Accent),
            MinHeight = 22,
            Padding = new Thickness(6, 0, 6, 0),
        };
        undoBtn.Click += (_, _) => onUndo();
        Grid.SetColumn(undoBtn, 1);
        g.Children.Add(undoBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = g,
        };
    }

    public static Button MakeCrossScopeHint(string text, Action onSwitch, bool dark, YYTint tint)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var g = new Grid { ColumnSpacing = 6 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.Children.Add(L10n.Skip(new TextBlock
        {
            Text = text,
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        var go = new TextBlock
        {
            Text = L10n.T("查看 ›"),
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(tc.Accent),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(go, 1);
        g.Children.Add(go);

        var btn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(10, 7, 10, 7),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
            Content = g,
        };
        btn.Click += (_, _) => onSwitch();
        return btn;
    }

    /// <summary>
    /// Preset row for Common Rules right column.
    /// Locks action controls into a fixed 2-column grid (56px secondary + 84px status/add) with identical
    /// 28px height, 6px Fluent radius, 12px typography, and centered icon+label geometry so every row aligns cleanly.
    /// </summary>
    public static Grid MakePresetRow(
        FrameworkElement? leading,
        string title,
        string detail,
        bool added,
        Action onEditOrUse,
        Action onAddDirect,
        bool dark,
        YYTint tint,
        FrameworkElement? samplePreview = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);

        var row = new Grid { Padding = new Thickness(14, 11, 14, 11), ColumnSpacing = 10 };
        if (leading is not null)
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(50) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        int col = 0;
        if (leading is not null)
        {
            leading.HorizontalAlignment = HorizontalAlignment.Stretch;
            leading.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(leading, col++);
            row.Children.Add(leading);
        }

        var meta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        meta.Children.Add(new TextBlock
        {
            Text = L10n.T(title),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        meta.Children.Add(new TextBlock
        {
            Text = L10n.T(detail),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        if (samplePreview is not null)
            meta.Children.Add(samplePreview);
        Grid.SetColumn(meta, col++);
        row.Children.Add(meta);

        // Fixed 2-column action grid so [使用/编辑] and [+ 加上 / ✓ 已加上] align pixel-for-pixel across all rows
        var actions = new Grid
        {
            ColumnSpacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(56) });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(84) });

        string editOrUseLabel = L10n.T(added ? "编辑" : "使用");
        var editOrUseBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            Foreground = ThemeHelper.Brush(p.T1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
            Content = new TextBlock
            {
                Text = editOrUseLabel,
                FontSize = 12,
                FontWeight = FontWeights.Normal,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            },
        };
        AutomationProperties.SetName(editOrUseBtn, editOrUseLabel);
        editOrUseBtn.Click += (_, _) => onEditOrUse();
        Grid.SetColumn(editOrUseBtn, 0);
        actions.Children.Add(editOrUseBtn);

        if (added)
        {
            var chkIcon = YYIcons.Make("checkmark", 10.5, ThemeHelper.Brush(p.Ok));
            chkIcon.VerticalAlignment = VerticalAlignment.Center;
            var badgeInner = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            badgeInner.Children.Add(chkIcon);
            badgeInner.Children.Add(new TextBlock
            {
                Text = L10n.T("已添加"),
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var addedChip = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Height = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = badgeInner,
            };
            Grid.SetColumn(addedChip, 1);
            actions.Children.Add(addedChip);
        }
        else
        {
            var plusIcon = YYIcons.Make("plus", 10, ThemeHelper.Brush(tc.Accent));
            plusIcon.VerticalAlignment = VerticalAlignment.Center;
            var addInner = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            addInner.Children.Add(plusIcon);
            addInner.Children.Add(new TextBlock
            {
                Text = L10n.T("添加"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(tc.Accent),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var addBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentSoftAccentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                VerticalContentAlignment = VerticalAlignment.Center,
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(tc.Soft),
                Foreground = ThemeHelper.Brush(tc.Accent),
                BorderBrush = ThemeHelper.Brush(tc.Edge),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = addInner,
            };
            AutomationProperties.SetName(addBtn, L10n.T("添加"));
            addBtn.Click += (_, _) => onAddDirect();
            Grid.SetColumn(addBtn, 1);
            actions.Children.Add(addBtn);
        }

        Grid.SetColumn(actions, col);
        row.Children.Add(actions);
        return row;
    }

    /// <summary>
    /// Creates a Fluent 2 Save button with transient in-place <c>✓ 已保存</c> confirmation state.
    /// </summary>
    public static (Button Button, Action FlashSaved, Action ResetVisual) MakeSaveButtonWithFeedback(
        string idleLabel,
        Action onSave,
        bool dark,
        YYTint tint)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var onAccent = ThemeHelper.OnAccentFill(tc.Fill);
        int flashSeq = 0;

        FrameworkElement MakeIdleContent() => new TextBlock
        {
            Text = L10n.T(idleLabel),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(onAccent),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };

        FrameworkElement MakeSavedContent()
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(YYIcons.Make("checkmark", 11.5, ThemeHelper.Brush(p.Ok)));
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T("已保存"),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.Ok),
                VerticalAlignment = VerticalAlignment.Center,
            });
            return sp;
        }

        var btn = YYChrome.MakeDialogButton(MakeIdleContent(), onSave, dark, tint, kind: "primary", height: 32, horizontalPadding: 18);
        btn.MinWidth = 92;
        AutomationProperties.SetName(btn, L10n.T(idleLabel));
        ToolTipService.SetToolTip(btn, "Ctrl+Enter");

        void ResetVisual()
        {
            flashSeq++;
            btn.Background = ThemeHelper.Brush(tc.Fill);
            btn.BorderBrush = ThemeHelper.Brush(tc.Fill);
            btn.BorderThickness = new Thickness(1);
            btn.Content = MakeIdleContent();
        }

        void FlashSaved()
        {
            int seq = ++flashSeq;
            Color okBg = Color.FromArgb((byte)(dark ? 36 : 30), p.Ok.R, p.Ok.G, p.Ok.B);
            Color okEdge = Color.FromArgb((byte)(dark ? 82 : 72), p.Ok.R, p.Ok.G, p.Ok.B);
            btn.Background = ThemeHelper.Brush(okBg);
            btn.BorderBrush = ThemeHelper.Brush(okEdge);
            btn.BorderThickness = new Thickness(1);
            btn.Content = MakeSavedContent();
            _ = Task.Delay(1500).ContinueWith(_ =>
            {
                btn.DispatcherQueue?.TryEnqueue(() =>
                {
                    if (flashSeq == seq) ResetVisual();
                });
            });
        }

        return (btn, FlashSaved, ResetVisual);
    }
}
