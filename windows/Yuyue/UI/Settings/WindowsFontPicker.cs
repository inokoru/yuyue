using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Line = Microsoft.UI.Xaml.Shapes.Line;
using Windows.Foundation;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Settings;

/// <summary>
/// Windows 11 Fluent Design 2 font picker mirroring macOS Reading's font tile row and 3-column
/// <c>字样册</c> (FontBook) specimen dialog, shared by both Appearance (界面字体) and Reading (字体).
/// Uses Windows 11 6px control radii, 1px warm hairlines, 3px Fluent selection indicators,
/// and warm paper specimen rendering.
/// </summary>
internal static class WindowsFontPicker
{
    private const string DefaultPassage = "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。时候既然是深冬；渐近故乡时，天气又阴晦了，冷风吹进船舱中，呜呜的响。";

    private enum FontGroup
    {
        All,
        Song,
        Kai,
        Hei,
        Fang,
        Hand,
        Local,
    }

    private static readonly FontGroup[] AllGroups =
    [
        FontGroup.All,
        FontGroup.Song,
        FontGroup.Kai,
        FontGroup.Hei,
        FontGroup.Fang,
        FontGroup.Hand,
        FontGroup.Local,
    ];

    internal readonly record struct FontTileVisualKey(
        string FaceId,
        bool Selected,
        bool Ready,
        bool Downloading,
        string? Failure,
        string? DownloadSize,
        bool CanDelete,
        string DisplayName);

    internal static bool CanUpdateTileProgressInPlace(FontTileVisualKey previous, FontTileVisualKey next) =>
        previous == next && next.Downloading && !next.Ready;

    internal sealed class FontTilesCardHandle
    {
        private readonly MainWindow _ownerWindow;
        private readonly LibraryService _library;
        private readonly Func<XamlRoot?> _getXamlRoot;
        private readonly bool _dark;
        private readonly Action<string> _onChoose;
        private readonly Action<string> _onRemoveFromRow;
        private readonly Action<string> _onDeleteFont;
        private readonly Action _onRefreshPage;
        private readonly bool _isUiFont;
        private readonly TextBlock _activeLabel;
        private readonly Border _gridHost;

        private string _activeId;
        private Grid? _grid;
        private int _columns;
        private List<string> _renderedIds = [];
        private readonly List<FontTileEntry> _entries = [];

        public Border Root { get; }

        internal FontTilesCardHandle(
            MainWindow ownerWindow,
            LibraryService library,
            Func<XamlRoot?> getXamlRoot,
            string title,
            string description,
            string selectedId,
            bool dark,
            Action<string> onChoose,
            Action<string> onRemoveFromRow,
            Action<string> onDeleteFont,
            Action onRefreshPage,
            bool isUiFont)
        {
            _ownerWindow = ownerWindow;
            _library = library;
            _getXamlRoot = getXamlRoot;
            _dark = dark;
            _onChoose = onChoose;
            _onRemoveFromRow = onRemoveFromRow;
            _onDeleteFont = onDeleteFont;
            _onRefreshPage = onRefreshPage;
            _isUiFont = isUiFont;
            _activeId = NormalizeActiveId(selectedId);

            var p = ThemeHelper.Palette(dark);

            Root = new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 13, 16, 15),
                HorizontalAlignment = HorizontalAlignment.Stretch,
            };

            var rootStack = new StackPanel { Spacing = 12 };

            // Fluent card header (aligned with FluentSettingsCard 22px icon slot + header/desc + active label)
            var header = new Grid { ColumnSpacing = 14 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var icon = YYIcons.Make("char-book", 17, ThemeHelper.Brush(p.T2));
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            icon.VerticalAlignment = VerticalAlignment.Center;
            header.Children.Add(icon);

            var titleStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            titleStack.Children.Add(new TextBlock
            {
                Text = L10n.T(title),
                FontSize = 13.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            if (!string.IsNullOrWhiteSpace(description))
            {
                titleStack.Children.Add(new TextBlock
                {
                    Text = L10n.T(description),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });
            }
            Grid.SetColumn(titleStack, 1);
            header.Children.Add(titleStack);

            _activeLabel = new TextBlock
            {
                Text = library.Fonts.GetDisplayName(_activeId),
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 160,
            };
            Grid.SetColumn(_activeLabel, 2);
            header.Children.Add(_activeLabel);

            rootStack.Children.Add(header);

            _gridHost = new Border { HorizontalAlignment = HorizontalAlignment.Stretch };
            rootStack.Children.Add(_gridHost);
            Root.Child = rootStack;

            RebuildGrid(ComputeTileIds(_activeId), applyTree: false);
        }

        private static string NormalizeActiveId(string? selectedId) =>
            string.IsNullOrWhiteSpace(selectedId) ? "system" : selectedId.Trim();

        private List<string> ComputeTileIds(string activeId)
        {
            var ids = new List<string>(_isUiFont ? FontShelfService.UiBuiltInIds : FontShelfService.BuiltInIds);
            foreach (string rowId in _isUiFont ? FontShelfService.GetUiFontRowIds(_library.Prefs) : FontShelfService.GetFontRowIds(_library.Prefs))
            {
                if (!ids.Any(x => string.Equals(x, rowId, StringComparison.OrdinalIgnoreCase)))
                    ids.Add(rowId);
            }
            if (!ids.Any(x => string.Equals(x, activeId, StringComparison.OrdinalIgnoreCase)))
                ids.Add(activeId);
            return ids;
        }

        private bool SameIdSequence(List<string> nextIds)
        {
            if (nextIds.Count != _renderedIds.Count) return false;
            for (int i = 0; i < nextIds.Count; i++)
            {
                if (!string.Equals(nextIds[i], _renderedIds[i], StringComparison.OrdinalIgnoreCase))
                    return false;
            }
            return true;
        }

        private FontTileEntry CreateTileEntry(string faceId, FontTileVisualKey key)
        {
            bool builtIn = _isUiFont ? FontShelfService.IsUiBuiltIn(faceId) : FontShelfService.IsBuiltIn(faceId);
            return BuildFontTile(
                _library,
                faceId,
                key,
                _dark,
                onPick: () => _onChoose(faceId),
                onRemove: builtIn ? null : () => _onRemoveFromRow(faceId),
                onDelete: key.CanDelete ? () => _onDeleteFont(faceId) : null);
        }

        private void RebuildGrid(List<string> ids, bool applyTree)
        {
            int totalCells = ids.Count + 1; // +1 for 更多字体
            int columns = _isUiFont ? Math.Min(5, totalCells) : 5;
            int rowCount = (totalCells + columns - 1) / columns;

            var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8, HorizontalAlignment = HorizontalAlignment.Stretch };
            for (int c = 0; c < columns; c++)
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            for (int r = 0; r < rowCount; r++)
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            _entries.Clear();
            for (int i = 0; i < ids.Count; i++)
            {
                string faceId = ids[i];
                bool selected = string.Equals(_activeId, faceId, StringComparison.OrdinalIgnoreCase);
                var key = ComputeTileVisualKey(_library, faceId, selected);
                var entry = CreateTileEntry(faceId, key);
                Grid.SetColumn(entry.Element, i % columns);
                Grid.SetRow(entry.Element, i / columns);
                grid.Children.Add(entry.Element);
                _entries.Add(entry);
            }

            int moreIdx = ids.Count;
            var moreTile = BuildMoreFontsTile(_library, _dark, onOpen: () =>
            {
                _ = ShowFontBookDialogAsync(
                    _ownerWindow,
                    _library,
                    _getXamlRoot,
                    _activeId,
                    _dark,
                    onChoose: pickedId =>
                    {
                        bool added = _isUiFont
                            ? FontShelfService.AddToUiFontRow(_library.Prefs, pickedId)
                            : FontShelfService.AddToFontRow(_library.Prefs, pickedId);
                        if (added) _library.SavePrefs();
                        _onChoose(pickedId);
                    },
                    onDeleteFont: _onDeleteFont,
                    onRefreshPage: _onRefreshPage,
                    isUiFont: _isUiFont);
            });
            Grid.SetColumn(moreTile, moreIdx % columns);
            Grid.SetRow(moreTile, moreIdx / columns);
            grid.Children.Add(moreTile);

            _grid = grid;
            _columns = columns;
            _renderedIds = ids;

            if (_isUiFont)
            {
                // Keep Appearance tiles the same compact width (~94px) as Reading's 5-column inspector-narrowed card.
                double targetWidth = columns * 94 + Math.Max(0, columns - 1) * 8;
                var widthCap = new Grid { HorizontalAlignment = HorizontalAlignment.Stretch };
                widthCap.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MaxWidth = targetWidth });
                widthCap.Children.Add(grid);
                _gridHost.Child = widthCap;
            }
            else
            {
                _gridHost.Child = grid;
            }

            if (applyTree)
            {
                UiTypography.ApplyTree(_gridHost);
                L10n.ApplyTree(_gridHost);
            }
        }

        public void Refresh(string selectedId)
        {
            _activeId = NormalizeActiveId(selectedId);
            _activeLabel.Text = _library.Fonts.GetDisplayName(_activeId);

            var nextIds = ComputeTileIds(_activeId);
            if (_grid is null || !SameIdSequence(nextIds))
            {
                RebuildGrid(nextIds, applyTree: true);
                return;
            }

            for (int i = 0; i < nextIds.Count; i++)
            {
                string faceId = nextIds[i];
                bool selected = string.Equals(_activeId, faceId, StringComparison.OrdinalIgnoreCase);
                var nextKey = ComputeTileVisualKey(_library, faceId, selected);
                var existing = _entries[i];

                if (existing.Key == nextKey)
                {
                    if (CanUpdateTileProgressInPlace(existing.Key, nextKey))
                        existing.UpdateProgress(_library.Fonts.GetProgress(faceId));
                    continue;
                }

                var replacement = CreateTileEntry(faceId, nextKey);
                Grid.SetColumn(replacement.Element, i % _columns);
                Grid.SetRow(replacement.Element, i / _columns);
                int childIdx = _grid.Children.IndexOf(existing.Element);
                if (childIdx >= 0)
                {
                    _grid.Children.RemoveAt(childIdx);
                    _grid.Children.Insert(childIdx, replacement.Element);
                }
                else
                {
                    _grid.Children.Add(replacement.Element);
                }
                _entries[i] = replacement;
                UiTypography.ApplyTree(replacement.Element);
                L10n.ApplyTree(replacement.Element);
            }
        }
    }

    private sealed class FontTileEntry
    {
        public required Border Element;
        public required FontTileVisualKey Key;
        public TextBlock? PctBadge;
        public RectangleGeometry? InkClip;
        public FrameworkElement? InkFillTarget;
        public double Progress;

        public void UpdateProgress(double progress)
        {
            double clamped = Math.Clamp(progress, 0.0, 1.0);
            Progress = clamped;
            if (PctBadge is not null)
                PctBadge.Text = $"{(int)Math.Round(clamped * 100)}%";
            if (InkClip is not null && InkFillTarget is { ActualWidth: > 0, ActualHeight: > 0 } target)
                ApplyInkClip(InkClip, target.ActualWidth, target.ActualHeight, clamped);
        }
    }

    /// <summary>
    /// Builds a Fluent 2 Settings card containing a 5-column row of <c>永</c> font preview tiles
    /// (built-in faces, pinned/chosen faces, and a fanned <c>更多字体</c> tile opening <c>字样册</c>),
    /// returning a handle that supports flicker-free in-place updates during font downloads.
    /// </summary>
    public static FontTilesCardHandle BuildFontTilesCardHandle(
        MainWindow ownerWindow,
        LibraryService library,
        Func<XamlRoot?> getXamlRoot,
        string title,
        string description,
        string selectedId,
        bool dark,
        Action<string> onChoose,
        Action<string> onRemoveFromRow,
        Action<string> onDeleteFont,
        Action onRefreshPage,
        bool isUiFont = false) =>
        new(
            ownerWindow,
            library,
            getXamlRoot,
            title,
            description,
            selectedId,
            dark,
            onChoose,
            onRemoveFromRow,
            onDeleteFont,
            onRefreshPage,
            isUiFont);

    /// <summary>
    /// Builds a Fluent 2 Settings card containing a 5-column row of <c>永</c> font preview tiles
    /// (built-in faces, pinned/chosen faces, and a fanned <c>更多字体</c> tile opening <c>字样册</c>).
    /// </summary>
    public static Border BuildFontTilesCard(
        MainWindow ownerWindow,
        LibraryService library,
        Func<XamlRoot?> getXamlRoot,
        string title,
        string description,
        string selectedId,
        bool dark,
        Action<string> onChoose,
        Action<string> onRemoveFromRow,
        Action<string> onDeleteFont,
        Action onRefreshPage,
        bool isUiFont = false) =>
        BuildFontTilesCardHandle(
            ownerWindow,
            library,
            getXamlRoot,
            title,
            description,
            selectedId,
            dark,
            onChoose,
            onRemoveFromRow,
            onDeleteFont,
            onRefreshPage,
            isUiFont).Root;

    internal static FontTileVisualKey ComputeTileVisualKey(LibraryService library, string faceId, bool selected)
    {
        bool ready = library.Fonts.IsReady(faceId);
        bool downloading = library.Fonts.IsDownloading(faceId);
        string? failure = !downloading ? library.Fonts.GetFailure(faceId) : null;
        string? dlSize = !downloading && failure is null ? library.Fonts.GetDownloadSizeLabel(faceId) : null;
        return new FontTileVisualKey(
            FaceId: faceId,
            Selected: selected,
            Ready: ready,
            Downloading: downloading,
            Failure: failure,
            DownloadSize: dlSize,
            CanDelete: CanDeleteFont(library, faceId),
            DisplayName: library.Fonts.GetDisplayName(faceId));
    }

    private static bool CanDeleteFont(LibraryService library, string id)
    {
        if (id.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
            return library.Fonts.IsReady(id);
        return library.Fonts.FindPack(id) is not null && library.Fonts.IsPackInstalled(id);
    }

    private static void ApplyInkClip(RectangleGeometry clip, double width, double height, double progress)
    {
        double clamped = Math.Clamp(progress, 0.0, 1.0);
        double fillH = height * clamped;
        clip.Rect = new Rect(0, Math.Max(0, height - fillH), width, fillH);
    }

    private static FontTileEntry BuildFontTile(
        LibraryService library,
        string faceId,
        FontTileVisualKey key,
        bool dark,
        Action onPick,
        Action? onRemove,
        Action? onDelete)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        bool selected = key.Selected;
        bool ready = key.Ready;
        bool downloading = key.Downloading;
        double progress = downloading ? library.Fonts.GetProgress(faceId) : 0.0;
        string? failure = key.Failure;
        string? dlSize = key.DownloadSize;

        Color normalBg = dark ? Color.FromArgb(255, 42, 40, 38) : Color.FromArgb(255, 252, 251, 249);
        Color hoverBg = dark ? Color.FromArgb(255, 50, 47, 44) : Color.FromArgb(255, 245, 242, 236);
        Color activeBg = tc.Soft;
        Color hoverBorder = dark ? Color.FromArgb(255, 78, 74, 69) : Color.FromArgb(255, 204, 198, 189);

        var tile = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(selected ? activeBg : normalBg),
            BorderBrush = ThemeHelper.Brush(selected ? tc.Accent : p.Line),
            BorderThickness = new Thickness(selected ? 1.5 : 1),
            Padding = new Thickness(6, 11, 6, 9),
            MinHeight = 76,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };

        var entry = new FontTileEntry
        {
            Element = tile,
            Key = key,
            Progress = Math.Clamp(progress, 0.0, 1.0),
        };

        var overlayGrid = new Grid();

        // Top-right badge (progress / hover cancel × / retry / ↓ size)
        UIElement? badgeEl = null;
        TextBlock? pctBadge = null;
        Button? cancelBadgeBtn = null;

        if (downloading)
        {
            var dlBadgeHost = new Grid
            {
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -5, -1, 0),
            };
            pctBadge = UiTypography.PreserveSize(new TextBlock
            {
                Text = $"{(int)Math.Round(progress * 100)}%",
                FontSize = 10,
                Foreground = ThemeHelper.Brush(p.T3),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
            });
            entry.PctBadge = pctBadge;
            cancelBadgeBtn = new Button
            {
                Width = 17,
                Height = 17,
                MinWidth = 17,
                MinHeight = 17,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(9),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Content = YYIcons.Make("xmark", 8, ThemeHelper.Brush(p.T2)),
                UseSystemFocusVisuals = false,
                Visibility = Visibility.Collapsed,
            };
            ToolTipService.SetToolTip(cancelBadgeBtn, L10n.T("停止"));
            cancelBadgeBtn.Click += (_, _) => library.Fonts.CancelDownload(faceId);
            dlBadgeHost.Children.Add(pctBadge);
            dlBadgeHost.Children.Add(cancelBadgeBtn);
            badgeEl = dlBadgeHost;
        }
        else if (failure is not null)
        {
            badgeEl = UiTypography.PreserveSize(new TextBlock
            {
                Text = L10n.T("重试"),
                FontSize = 10,
                Foreground = ThemeHelper.Brush(p.Danger),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -5, -1, 0),
            });
        }
        else if (dlSize is not null)
        {
            var dlStack = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 2,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -5, -1, 0),
            };
            dlStack.Children.Add(YYIcons.Make("arrow-down", 8.5, ThemeHelper.Brush(p.T3)));
            dlStack.Children.Add(UiTypography.PreserveSize(new TextBlock
            {
                Text = dlSize,
                FontSize = 9.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            badgeEl = dlStack;
        }

        // Center content: 永 glyph + name
        var contentStack = new StackPanel
        {
            Spacing = 5,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        contentStack.Children.Add(BuildInkGlyph(library, faceId, ready, downloading, entry, glyphSize: 24, boxHeight: 30, dark: dark));

        var nameTb = L10n.Skip(new TextBlock
        {
            Text = key.DisplayName,
            FontSize = 11.5,
            FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = ThemeHelper.Brush(selected ? p.T1 : p.T2),
            HorizontalAlignment = HorizontalAlignment.Center,
            TextAlignment = TextAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        contentStack.Children.Add(nameTb);

        overlayGrid.Children.Add(contentStack);
        if (badgeEl is not null) overlayGrid.Children.Add(badgeEl);
        tile.Child = overlayGrid;

        tile.PointerEntered += (_, _) =>
        {
            if (!selected)
            {
                tile.Background = ThemeHelper.Brush(hoverBg);
                tile.BorderBrush = ThemeHelper.Brush(hoverBorder);
            }
            if (pctBadge is not null && cancelBadgeBtn is not null)
            {
                pctBadge.Visibility = Visibility.Collapsed;
                cancelBadgeBtn.Visibility = Visibility.Visible;
            }
        };
        tile.PointerExited += (_, _) =>
        {
            tile.Background = ThemeHelper.Brush(selected ? activeBg : normalBg);
            tile.BorderBrush = ThemeHelper.Brush(selected ? tc.Accent : p.Line);
            if (pctBadge is not null && cancelBadgeBtn is not null)
            {
                pctBadge.Visibility = Visibility.Visible;
                cancelBadgeBtn.Visibility = Visibility.Collapsed;
            }
        };
        tile.PointerPressed += (_, e) =>
        {
            if (e.GetCurrentPoint(tile).Properties.IsLeftButtonPressed)
            {
                onPick();
                e.Handled = true;
            }
        };

        if (onRemove is not null || onDelete is not null)
        {
            var menu = new MenuFlyout();
            if (onRemove is not null)
            {
                var rmItem = new MenuFlyoutItem { Text = L10n.T("从列表中移除") };
                rmItem.Click += (_, _) => onRemove();
                menu.Items.Add(rmItem);
            }
            if (onDelete is not null)
            {
                if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
                var delItem = new MenuFlyoutItem
                {
                    Text = L10n.T("删除字体文件"),
                    Foreground = ThemeHelper.Brush(p.Danger),
                };
                delItem.Click += (_, _) => onDelete();
                menu.Items.Add(delItem);
            }
            tile.ContextFlyout = menu;
        }

        string tip = failure is not null
            ? $"{key.DisplayName} · {failure}"
            : key.DisplayName;
        ToolTipService.SetToolTip(tile, tip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(tile, key.DisplayName);
        return entry;
    }

    private static Grid BuildInkGlyph(
        LibraryService library,
        string faceId,
        bool ready,
        bool downloading,
        FontTileEntry entry,
        double glyphSize,
        double boxHeight,
        bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var faceFont = new FontFamily(library.Fonts.ResolveDisplayFontSource(faceId));

        var host = UiTypography.PreserveAll(new Grid
        {
            Height = boxHeight,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });

        if (string.Equals(faceId, "publisher", StringComparison.OrdinalIgnoreCase))
        {
            host.Children.Add(YYIcons.Make("book.closed", Math.Round(glyphSize * 0.85), ThemeHelper.Brush(p.T1)));
            return host;
        }

        if (ready)
        {
            host.Children.Add(L10n.Skip(new TextBlock
            {
                Text = "永",
                FontFamily = faceFont,
                FontSize = glyphSize,
                Foreground = ThemeHelper.Brush(p.T1),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }));
        }
        else
        {
            host.Children.Add(L10n.Skip(new TextBlock
            {
                Text = "永",
                FontFamily = faceFont,
                FontSize = glyphSize,
                Foreground = ThemeHelper.Brush(p.T1),
                Opacity = 0.18,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }));
            if (downloading || entry.Progress > 0.0)
            {
                var inkClip = new RectangleGeometry();
                var fillTb = L10n.Skip(new TextBlock
                {
                    Text = "永",
                    FontFamily = faceFont,
                    FontSize = glyphSize,
                    Foreground = ThemeHelper.Brush(p.T1),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Clip = inkClip,
                });
                entry.InkClip = inkClip;
                entry.InkFillTarget = fillTb;
                fillTb.SizeChanged += (_, args) => ApplyInkClip(inkClip, args.NewSize.Width, args.NewSize.Height, entry.Progress);
                host.Children.Add(fillTb);
            }
        }
        return host;
    }

    private static Border BuildMoreFontsTile(LibraryService library, bool dark, Action onOpen)
    {
        var p = ThemeHelper.Palette(dark);
        Color normalBg = dark ? Color.FromArgb(255, 42, 40, 38) : Color.FromArgb(255, 252, 251, 249);
        Color hoverBg = dark ? Color.FromArgb(255, 50, 47, 44) : Color.FromArgb(255, 245, 242, 236);
        Color hoverBorder = dark ? Color.FromArgb(255, 78, 74, 69) : Color.FromArgb(255, 204, 198, 189);
        Color miniCardBg = dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White;

        var tile = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(normalBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(6, 11, 6, 9),
            MinHeight = 76,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };

        var leftTx = new CompositeTransform { Rotation = -10, TranslateX = -5 };
        var rightTx = new CompositeTransform { Rotation = 8, TranslateX = 5 };

        Border MakeMiniCard(string fontSource, CompositeTransform? tx = null) => UiTypography.PreserveAll(new Border
        {
            Width = 22,
            Height = 25,
            CornerRadius = new CornerRadius(3),
            Background = ThemeHelper.Brush(miniCardBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = tx,
            Child = L10n.Skip(new TextBlock
            {
                Text = "永",
                FontFamily = new FontFamily(fontSource),
                FontSize = 13,
                Foreground = ThemeHelper.Brush(p.T2),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }),
        });

        var fanHost = new Grid
        {
            Height = 30,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        fanHost.Children.Add(MakeMiniCard(YYFontFamily.Kaiti.WindowsFamily(), leftTx));
        fanHost.Children.Add(MakeMiniCard(YYFontFamily.Sans.WindowsFamily(), rightTx));
        fanHost.Children.Add(MakeMiniCard(YYFontFamily.Serif.WindowsFamily()));

        var stack = new StackPanel
        {
            Spacing = 5,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        stack.Children.Add(fanHost);
        stack.Children.Add(new TextBlock
        {
            Text = L10n.T("更多字体"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            HorizontalAlignment = HorizontalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        tile.Child = stack;

        bool tilePressed = false;
        tile.PointerEntered += (_, _) =>
        {
            tile.Background = ThemeHelper.Brush(hoverBg);
            tile.BorderBrush = ThemeHelper.Brush(hoverBorder);
            if (!YYMotion.IsReducedMotion(library.Prefs.GlobalEinkMode))
            {
                leftTx.Rotation = -16;
                leftTx.TranslateX = -9;
                rightTx.Rotation = 14;
                rightTx.TranslateX = 9;
            }
        };
        tile.PointerExited += (_, _) =>
        {
            if (tilePressed)
            {
                tilePressed = false;
                YYMotion.AnimatePressScale(tile, pressed: false, reduced: YYMotion.IsReducedMotion(library.Prefs.GlobalEinkMode));
            }
            tile.Background = ThemeHelper.Brush(normalBg);
            tile.BorderBrush = ThemeHelper.Brush(p.Line);
            leftTx.Rotation = -10;
            leftTx.TranslateX = -5;
            rightTx.Rotation = 8;
            rightTx.TranslateX = 5;
        };
        tile.PointerPressed += (_, e) =>
        {
            if (e.GetCurrentPoint(tile).Properties.IsLeftButtonPressed)
            {
                tilePressed = true;
                YYMotion.AnimatePressScale(tile, pressed: true, reduced: YYMotion.IsReducedMotion(library.Prefs.GlobalEinkMode));
                e.Handled = true;
            }
        };
        tile.PointerReleased += (_, e) =>
        {
            if (!tilePressed) return;
            tilePressed = false;
            YYMotion.AnimatePressScale(tile, pressed: false, reduced: YYMotion.IsReducedMotion(library.Prefs.GlobalEinkMode));
            onOpen();
            e.Handled = true;
        };
        tile.PointerCaptureLost += (_, _) =>
        {
            if (!tilePressed) return;
            tilePressed = false;
            YYMotion.AnimatePressScale(tile, pressed: false, reduced: YYMotion.IsReducedMotion(library.Prefs.GlobalEinkMode));
        };

        ToolTipService.SetToolTip(tile, L10n.T("更多字体"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(tile, L10n.T("更多字体"));
        return tile;
    }

    // ---------- 3-Column Fluent 2 FontBook Dialog (字样册) ----------

    public static async Task ShowFontBookDialogAsync(
        MainWindow ownerWindow,
        LibraryService library,
        Func<XamlRoot?> getXamlRoot,
        string currentId,
        bool dark,
        Action<string> onChoose,
        Action<string> onDeleteFont,
        Action onRefreshPage,
        bool isUiFont = false)
    {
        if (getXamlRoot() is not { } xr) return;

        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var uiQueue = ownerWindow.DispatcherQueue;

        ContentDialog? dlgRef = null;
        bool closed = false;
        FontGroup activeGroup = FontGroup.All;
        string pickedId = string.IsNullOrWhiteSpace(currentId) ? "system" : currentId.Trim();
        string searchQuery = "";
        string specimenText = L10n.T(DefaultPassage);
        List<string> localFaces = (library.Fonts.CachedSystemCjkFonts ?? [])
            .Select(e => $"local:{e.FamilyName}")
            .ToList();

        Color sidebarBg = dark ? Color.FromArgb(255, 22, 21, 20) : Color.FromArgb(255, 242, 239, 234);
        Color listBg = dark ? Color.FromArgb(255, 28, 26, 24) : Color.FromArgb(255, 249, 247, 243);
        Color selBg = dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(16, 42, 43, 46);
        Color hoverBg = dark ? Color.FromArgb(14, 255, 255, 255) : Color.FromArgb(11, 42, 43, 46);

        // Warm 纸本 paper specimen palette (identical to macOS FontBook paper specimen)
        Color paperBg = Color.FromArgb(255, 245, 244, 237);
        Color paperInk = Color.FromArgb(255, 35, 36, 31);
        Color paperInk2 = Color.FromArgb(255, 138, 133, 119);
        Color paperRule = Color.FromArgb(255, 226, 223, 211);

        var groupsStack = new StackPanel { Spacing = 2 };
        var listStack = new StackPanel { Spacing = 2, Padding = new Thickness(8, 4, 8, 10) };
        var paperHost = new Border { Background = ThemeHelper.Brush(paperBg) };
        var primaryBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Height = 32,
            MinHeight = 32,
        };

        string[] dialogBuiltIn = isUiFont
            ? FontShelfService.BuiltInIds.Where(id => !string.Equals(id, "publisher", StringComparison.OrdinalIgnoreCase)).ToArray()
            : FontShelfService.BuiltInIds;

        List<string> AllIds()
        {
            var res = new List<string>(dialogBuiltIn);
            foreach (var pk in library.Fonts.Catalog) res.Add(pk.Id);
            foreach (var fn in library.Fonts.GetCustomFontFiles()) res.Add($"file:{fn}");
            foreach (var lf in localFaces) res.Add(lf);
            return res;
        }

        List<string> IdsInGroup(FontGroup g)
        {
            var all = AllIds();
            return g switch
            {
                FontGroup.All => all,
                FontGroup.Local => localFaces,
                FontGroup.Song => all.Where(id => library.Fonts.GetFontKind(id) == FontKind.Song).ToList(),
                FontGroup.Kai => all.Where(id => library.Fonts.GetFontKind(id) == FontKind.Kai).ToList(),
                FontGroup.Hei => all.Where(id => library.Fonts.GetFontKind(id) == FontKind.Hei).ToList(),
                FontGroup.Fang => all.Where(id => library.Fonts.GetFontKind(id) == FontKind.Fang).ToList(),
                FontGroup.Hand => all.Where(id => library.Fonts.GetFontKind(id) == FontKind.Hand).ToList(),
                _ => all,
            };
        }

        string GroupTitle(FontGroup g) => g switch
        {
            FontGroup.All => L10n.T("全部"),
            FontGroup.Song => L10n.T("宋"),
            FontGroup.Kai => L10n.T("楷"),
            FontGroup.Hei => L10n.T("黑"),
            FontGroup.Fang => L10n.T("仿宋"),
            FontGroup.Hand => L10n.T("手写"),
            FontGroup.Local => L10n.T("这台电脑"),
            _ => L10n.T("全部"),
        };

        string KindLabel(FontKind k) => k switch
        {
            FontKind.Song => L10n.T("宋"),
            FontKind.Kai => L10n.T("楷"),
            FontKind.Hei => L10n.T("黑"),
            FontKind.Fang => L10n.T("仿宋"),
            FontKind.Hand => L10n.T("手写"),
            _ => L10n.T("黑"),
        };

        string MetaLine(string id)
        {
            if (string.Equals(id, "publisher", StringComparison.OrdinalIgnoreCase)) return L10n.T("随书自带 · 多字体");
            string kind = KindLabel(library.Fonts.GetFontKind(id));
            if (library.Fonts.FindPack(id) is not null) return $"{L10n.T("开源")} · {kind}";
            if (id.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return $"{L10n.T("手动导入")} · {kind}";
            if (id.StartsWith("local:", StringComparison.OrdinalIgnoreCase)) return $"{L10n.T("这台电脑")} · {kind}";
            return $"{L10n.T("自带")} · {kind}";
        }

        string AboutLine(string id)
        {
            if (string.Equals(id, "publisher", StringComparison.OrdinalIgnoreCase)) return L10n.T("保留精排书内置字体（正文、注释、批注等）");
            string kind = KindLabel(library.Fonts.GetFontKind(id));
            if (library.Fonts.FindPack(id) is { } pack)
            {
                ulong totalBytes = 0;
                foreach (var f in pack.Files) totalBytes += f.Bytes;
                int mb = Math.Max(1, (int)Math.Round(totalBytes / 1_000_000.0));
                return $"{kind} · {L10n.T("开源")}（{pack.License}）· {mb} MB";
            }
            if (id.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return $"{kind} · {L10n.T("手动导入")}";
            if (id.StartsWith("local:", StringComparison.OrdinalIgnoreCase)) return $"{kind} · {L10n.T("这台电脑上的")}";
            return $"{kind} · {L10n.T("语阅自带")}";
        }

        void ApplyPickedAndClose()
        {
            if (string.Equals(pickedId, currentId, StringComparison.OrdinalIgnoreCase) && library.Fonts.IsReady(pickedId))
                return;
            dlgRef?.Hide();
            onChoose(pickedId);
        }

        void UpdatePrimaryButton()
        {
            bool usingNow = string.Equals(pickedId, currentId, StringComparison.OrdinalIgnoreCase) && library.Fonts.IsReady(pickedId);
            string? dlSize = library.Fonts.GetDownloadSizeLabel(pickedId);
            bool downloading = library.Fonts.IsDownloading(pickedId);
            if (usingNow)
            {
                primaryBtn.Content = L10n.T("正在用");
                primaryBtn.IsEnabled = false;
            }
            else if (downloading)
            {
                int pct = (int)Math.Round(library.Fonts.GetProgress(pickedId) * 100);
                primaryBtn.Content = $"{L10n.T("下载中")} {pct}%";
                primaryBtn.IsEnabled = false;
            }
            else if (dlSize is not null)
            {
                primaryBtn.Content = $"{L10n.T("下载并选用")} · {dlSize}";
                primaryBtn.IsEnabled = true;
            }
            else
            {
                primaryBtn.Content = L10n.T("选用");
                primaryBtn.IsEnabled = true;
            }
        }

        bool pickedReady = library.Fonts.IsReady(pickedId);
        void RebuildPaper()
        {
            pickedReady = library.Fonts.IsReady(pickedId);
            var faceFont = new FontFamily(library.Fonts.ResolveDisplayFontSource(pickedId));
            string faceName = library.Fonts.GetDisplayName(pickedId);

            var paperGrid = new Grid
            {
                Padding = new Thickness(24, 22, 24, 16),
                RowSpacing = 0,
            };
            paperGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            paperGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            paperGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            paperGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            paperGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            // Top: 米字格 + face title & metadata
            var topGrid = new Grid { ColumnSpacing = 16 };
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var mzg = BuildMiZiGe(faceFont);
            topGrid.Children.Add(mzg);

            var nameStack = new StackPanel
            {
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 2),
            };
            nameStack.Children.Add(UiTypography.PreserveAll(L10n.Skip(new TextBlock
            {
                Text = faceName,
                FontFamily = faceFont,
                FontSize = 23,
                Foreground = ThemeHelper.Brush(paperInk),
                MaxLines = 2,
                TextTrimming = TextTrimming.CharacterEllipsis,
            })));
            nameStack.Children.Add(UiTypography.PreserveFont(new TextBlock
            {
                Text = AboutLine(pickedId),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(paperInk2),
                TextWrapping = TextWrapping.Wrap,
            }));
            Grid.SetColumn(nameStack, 1);
            topGrid.Children.Add(nameStack);

            Grid.SetRow(topGrid, 0);
            paperGrid.Children.Add(topGrid);

            var rule = new Border
            {
                Height = 1,
                Background = ThemeHelper.Brush(paperRule),
                Margin = new Thickness(0, 16, 0, 14),
            };
            Grid.SetRow(rule, 1);
            paperGrid.Children.Add(rule);

            // Editable passage box in the inspected font
            var passageBox = UiTypography.PreserveAll(L10n.Skip(new TextBox
            {
                AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap,
                Text = YYChrome.NormalizeNewlines(specimenText),
                FontFamily = faceFont,
                FontSize = 15.5,
                Foreground = ThemeHelper.Brush(paperInk),
                Padding = new Thickness(0),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Stretch,
            }));
            YYChrome.StripTextBoxChrome(passageBox);
            passageBox.Resources["TextControlForeground"] = ThemeHelper.Brush(paperInk);
            passageBox.Resources["TextControlForegroundPointerOver"] = ThemeHelper.Brush(paperInk);
            passageBox.Resources["TextControlForegroundFocused"] = ThemeHelper.Brush(paperInk);
            passageBox.TextChanged += (_, _) => specimenText = YYChrome.GetNormalizedText(passageBox);
            Grid.SetRow(passageBox, 2);
            paperGrid.Children.Add(passageBox);

            var sampleLine = UiTypography.PreserveAll(L10n.Skip(new TextBlock
            {
                Text = "春眠不觉晓 · 天地玄黄 · 0123456789 · Aa Bb",
                FontFamily = faceFont,
                FontSize = 13,
                Foreground = ThemeHelper.Brush(paperInk2),
                Margin = new Thickness(0, 8, 0, 0),
                TextWrapping = TextWrapping.Wrap,
            }));
            Grid.SetRow(sampleLine, 3);
            paperGrid.Children.Add(sampleLine);

            var hintLine = UiTypography.PreserveFont(new TextBlock
            {
                Text = L10n.T("点击上方文字可自定义预览内容，切换字体时将实时更新"),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(paperInk2),
                Opacity = 0.78,
                Margin = new Thickness(0, 5, 0, 0),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetRow(hintLine, 4);
            paperGrid.Children.Add(hintLine);

            paperHost.Child = paperGrid;
            UpdatePrimaryButton();
        }

        void RebuildGroups()
        {
            groupsStack.Children.Clear();
            groupsStack.Children.Add(new TextBlock
            {
                Text = L10n.T("字样册"),
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                Margin = new Thickness(10, 4, 8, 10),
            });

            foreach (var g in AllGroups)
            {
                var ids = IdsInGroup(g);
                if (g != FontGroup.All && ids.Count == 0) continue;

                if (g == FontGroup.Local)
                {
                    groupsStack.Children.Add(new Border
                    {
                        Height = 1,
                        Background = ThemeHelper.Brush(p.Line),
                        Margin = new Thickness(8, 6, 8, 6),
                    });
                }

                bool on = activeGroup == g;
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var ind = new Border
                {
                    Width = 3,
                    Height = 16,
                    CornerRadius = new CornerRadius(1.5),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(-8, 0, 0, 0),
                    Background = ThemeHelper.Brush(tc.Accent),
                    Opacity = on ? 1.0 : 0.0,
                };

                var markBadge = BuildGroupMarkBadge(g, dark);
                row.Children.Add(markBadge);

                var lbl = new TextBlock
                {
                    Text = GroupTitle(g),
                    FontSize = 12.5,
                    FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(lbl, 1);
                row.Children.Add(lbl);

                var cnt = new TextBlock
                {
                    Text = ids.Count.ToString(),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(cnt, 2);
                row.Children.Add(cnt);

                var host = new Grid();
                host.Children.Add(ind);
                host.Children.Add(row);

                var capG = g;
                var btn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYSidebarItemStyle"],
                    MinHeight = 32,
                    Background = on ? ThemeHelper.Brush(selBg) : new SolidColorBrush(Colors.Transparent),
                    Padding = new Thickness(10, 5, 10, 5),
                    Content = host,
                };
                btn.Click += (_, _) =>
                {
                    activeGroup = capG;
                    RebuildGroups();
                    RebuildList();
                };
                groupsStack.Children.Add(btn);
            }
            UiTypography.ApplyTree(groupsStack);
        }

        var downloadingRings = new Dictionary<string, ProgressRing>(StringComparer.OrdinalIgnoreCase);
        List<(string Id, bool Ready, bool Downloading, string? Failure)> listStateSnapshot = [];

        List<(string Id, bool Ready, bool Downloading, string? Failure)> CaptureListStateSnapshot() =>
            AllIds()
                .Select(id =>
                {
                    bool dl = library.Fonts.IsDownloading(id);
                    return (id, library.Fonts.IsReady(id), dl, dl ? null : library.Fonts.GetFailure(id));
                })
                .ToList();

        void RebuildList()
        {
            listStack.Children.Clear();
            downloadingRings.Clear();
            listStateSnapshot = CaptureListStateSnapshot();
            var inRow = new HashSet<string>(
                isUiFont ? FontShelfService.GetUiFontRowIds(library.Prefs) : FontShelfService.GetFontRowIds(library.Prefs),
                StringComparer.OrdinalIgnoreCase);
            string q = searchQuery.Trim();

            bool Matches(string id)
            {
                if (string.IsNullOrEmpty(q)) return true;
                string disp = library.Fonts.GetDisplayName(id);
                return disp.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || id.Contains(q, StringComparison.OrdinalIgnoreCase);
            }

            void AddSection(string? headerTitle, IEnumerable<string> sectionIds)
            {
                var filtered = sectionIds.Where(Matches).ToList();
                if (filtered.Count == 0) return;

                if (!string.IsNullOrEmpty(headerTitle))
                {
                    listStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T(headerTitle),
                        FontSize = 11,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T3),
                        Margin = new Thickness(10, 8, 8, 4),
                    });
                }

                foreach (string id in filtered)
                {
                    string capId = id;
                    bool on = string.Equals(pickedId, capId, StringComparison.OrdinalIgnoreCase);
                    bool ready = library.Fonts.IsReady(capId);
                    bool downloading = library.Fonts.IsDownloading(capId);
                    string? failure = !downloading ? library.Fonts.GetFailure(capId) : null;
                    string? dlSize = !downloading && failure is null ? library.Fonts.GetDownloadSizeLabel(capId) : null;

                    var rowGrid = new Grid { ColumnSpacing = 8 };
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var metaStack = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                    metaStack.Children.Add(UiTypography.PreserveAll(L10n.Skip(new TextBlock
                    {
                        Text = library.Fonts.GetDisplayName(capId),
                        FontFamily = new FontFamily(library.Fonts.ResolveDisplayFontSource(capId)),
                        FontSize = 16,
                        Foreground = ThemeHelper.Brush(on ? tc.Accent : p.T1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    })));
                    metaStack.Children.Add(new TextBlock
                    {
                        Text = MetaLine(capId),
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    });
                    rowGrid.Children.Add(metaStack);

                    FrameworkElement? statusEl = null;
                    if (downloading)
                    {
                        var ring = new ProgressRing
                        {
                            IsActive = true,
                            IsIndeterminate = false,
                            Minimum = 0,
                            Maximum = 1,
                            Value = library.Fonts.GetProgress(capId),
                            Width = 15,
                            Height = 15,
                            Foreground = ThemeHelper.Brush(tc.Accent),
                            VerticalAlignment = VerticalAlignment.Center,
                        };
                        downloadingRings[capId] = ring;
                        statusEl = ring;
                    }
                    else if ((inRow.Contains(capId) || (isUiFont ? FontShelfService.IsUiBuiltIn(capId) : FontShelfService.IsBuiltIn(capId))) && ready)
                    {
                        statusEl = YYIcons.Make("checkmark", 12, ThemeHelper.Brush(tc.Accent));
                        statusEl.VerticalAlignment = VerticalAlignment.Center;
                    }
                    else if (failure is not null)
                    {
                        statusEl = new TextBlock
                        {
                            Text = L10n.T("下载未完成"),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.Danger),
                            VerticalAlignment = VerticalAlignment.Center,
                        };
                    }
                    else if (dlSize is not null)
                    {
                        var dlStack = new StackPanel
                        {
                            Orientation = Orientation.Horizontal,
                            Spacing = 3,
                            VerticalAlignment = VerticalAlignment.Center,
                        };
                        dlStack.Children.Add(YYIcons.Make("arrow-down", 10, ThemeHelper.Brush(p.T3)));
                        dlStack.Children.Add(new TextBlock
                        {
                            Text = dlSize,
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            VerticalAlignment = VerticalAlignment.Center,
                        });
                        statusEl = dlStack;
                    }
                    if (statusEl is not null)
                    {
                        Grid.SetColumn(statusEl, 1);
                        rowGrid.Children.Add(statusEl);
                    }

                    var ind = new Border
                    {
                        Width = 3,
                        Height = 18,
                        CornerRadius = new CornerRadius(1.5),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        VerticalAlignment = VerticalAlignment.Center,
                        Margin = new Thickness(-8, 0, 0, 0),
                        Background = ThemeHelper.Brush(tc.Accent),
                        Opacity = on ? 1.0 : 0.0,
                    };

                    var host = new Grid();
                    host.Children.Add(ind);
                    host.Children.Add(rowGrid);

                    var itemBorder = new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = on ? ThemeHelper.Brush(selBg) : new SolidColorBrush(Colors.Transparent),
                        Padding = new Thickness(10, 7, 10, 7),
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Child = host,
                    };
                    itemBorder.PointerEntered += (_, _) =>
                    {
                        if (!on) itemBorder.Background = ThemeHelper.Brush(hoverBg);
                    };
                    itemBorder.PointerExited += (_, _) =>
                    {
                        itemBorder.Background = on ? ThemeHelper.Brush(selBg) : new SolidColorBrush(Colors.Transparent);
                    };
                    itemBorder.PointerPressed += (_, e) =>
                    {
                        if (e.GetCurrentPoint(itemBorder).Properties.IsLeftButtonPressed)
                        {
                            pickedId = capId;
                            RebuildList();
                            RebuildPaper();
                        }
                    };
                    itemBorder.DoubleTapped += (_, _) =>
                    {
                        pickedId = capId;
                        ApplyPickedAndClose();
                    };

                    if (CanDeleteFont(library, capId))
                    {
                        var menu = new MenuFlyout();
                        var delItem = new MenuFlyoutItem
                        {
                            Text = L10n.T("删除字体文件"),
                            Foreground = ThemeHelper.Brush(p.Danger),
                        };
                        delItem.Click += (_, _) =>
                        {
                            onDeleteFont(capId);
                            RebuildGroups();
                            RebuildList();
                            RebuildPaper();
                        };
                        menu.Items.Add(delItem);
                        itemBorder.ContextFlyout = menu;
                    }

                    listStack.Children.Add(itemBorder);
                }
            }

            if (activeGroup == FontGroup.All && string.IsNullOrEmpty(q))
            {
                AddSection("可以下载", library.Fonts.Catalog.Select(pk => pk.Id));
                AddSection("手动导入", library.Fonts.GetCustomFontFiles().Select(fn => $"file:{fn}"));
                AddSection("这台电脑", localFaces);
                AddSection("自带", dialogBuiltIn);
            }
            else
            {
                AddSection(null, IdsInGroup(activeGroup));
            }

            if (listStack.Children.Count == 0)
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("没有匹配的字体"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(10, 16, 10, 12),
                });
            }
            UiTypography.ApplyTree(listStack);
        }

        var searchBox = YYChrome.MakeSearchBox("筛选字体…", height: 30, fontSize: 12);
        searchBox.Margin = new Thickness(8, 10, 8, 6);
        searchBox.TextChanged += (_, _) =>
        {
            searchQuery = searchBox.Text ?? "";
            RebuildList();
        };

        var leftPane = new Border
        {
            Width = 158,
            Background = ThemeHelper.Brush(sidebarBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 0, 1, 0),
            Padding = new Thickness(8, 12, 8, 10),
            Child = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = groupsStack,
            },
        };

        var middleGrid = new Grid { Background = ThemeHelper.Brush(listBg) };
        middleGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        middleGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        middleGrid.Children.Add(searchBox);
        var listScroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listStack,
        };
        Grid.SetRow(listScroller, 1);
        middleGrid.Children.Add(listScroller);

        var middlePane = new Border
        {
            Width = 272,
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 0, 1, 0),
            Child = middleGrid,
        };

        var bodyGrid = new Grid { Height = 480 };
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(leftPane, 0);
        Grid.SetColumn(middlePane, 1);
        Grid.SetColumn(paperHost, 2);
        bodyGrid.Children.Add(leftPane);
        bodyGrid.Children.Add(middlePane);
        bodyGrid.Children.Add(paperHost);

        // Footer bar: 从文件添加… on left, 取消 & 选用 on right
        var importBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Content = YYChrome.MakeOpenContent("从文件添加", ThemeHelper.Brush(p.T1)),
        };
        importBtn.Click += async (_, _) =>
        {
            string? file = await NativePickerHelper.PickSingleFileAsync(ownerWindow, [".ttf", ".otf", ".ttc", ".woff2"]);
            if (string.IsNullOrEmpty(file) || closed) return;
            try
            {
                string imported = library.Fonts.ImportFontFile(file);
                pickedId = $"file:{imported}";
                activeGroup = FontGroup.All;
                searchQuery = "";
                searchBox.Text = "";
                RebuildGroups();
                RebuildList();
                RebuildPaper();
                onRefreshPage();
                ownerWindow.ShowToast($"已导入字体 {imported}");
            }
            catch (Exception ex)
            {
                ownerWindow.ShowToast(UserErrorFormatter.Format(ex, "导入字体失败，请确认字体文件完整后重试"));
            }
        };

        var cancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Content = L10n.T("取消"),
        };
        cancelBtn.Click += (_, _) => dlgRef?.Hide();

        primaryBtn.Click += (_, _) => ApplyPickedAndClose();

        var footerGrid = new Grid
        {
            Padding = new Thickness(16, 11, 16, 11),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
        };
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footerGrid.Children.Add(importBtn);
        var rightActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        rightActions.Children.Add(cancelBtn);
        rightActions.Children.Add(primaryBtn);
        Grid.SetColumn(rightActions, 2);
        footerGrid.Children.Add(rightActions);

        var rootGrid = new Grid();
        rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rootGrid.Children.Add(bodyGrid);
        Grid.SetRow(footerGrid, 1);
        rootGrid.Children.Add(footerGrid);

        RebuildGroups();
        RebuildList();
        RebuildPaper();

        void OnFontsChanged()
        {
            if (closed) return;
            uiQueue.TryEnqueue(() =>
            {
                if (closed) return;
                var nextSnapshot = CaptureListStateSnapshot();
                if (nextSnapshot.SequenceEqual(listStateSnapshot))
                {
                    foreach (var (id, ring) in downloadingRings)
                        ring.Value = library.Fonts.GetProgress(id);
                    UpdatePrimaryButton();
                    return;
                }
                RebuildGroups();
                RebuildList();
                if (library.Fonts.IsReady(pickedId) != pickedReady)
                    RebuildPaper();
                else
                    UpdatePrimaryButton();
            });
        }
        library.Fonts.Changed += OnFontsChanged;

        _ = Task.Run(async () =>
        {
            var discovered = await library.Fonts.LoadSystemCjkFontsAsync();
            if (closed) return;
            uiQueue.TryEnqueue(() =>
            {
                if (closed) return;
                var next = discovered.Select(e => $"local:{e.FamilyName}").ToList();
                if (next.Count != localFaces.Count)
                {
                    localFaces = next;
                    RebuildGroups();
                    RebuildList();
                }
            });
        });

        try
        {
            dlgRef = YYChrome.CreateFluentDialog(xr, dark, 820, rootGrid, maxHeight: 620, tint: library.Prefs.Tint);
            await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        }
        finally
        {
            closed = true;
            library.Fonts.Changed -= OnFontsChanged;
        }
    }

    private static Border BuildGroupMarkBadge(FontGroup g, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        Color cardBg = dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White;

        UIElement inner = g == FontGroup.Local
            ? YYIcons.Make("laptop", 11, ThemeHelper.Brush(p.T1))
            : UiTypography.PreserveAll(L10n.Skip(new TextBlock
            {
                Text = g switch
                {
                    FontGroup.Song => "宋",
                    FontGroup.Kai => "楷",
                    FontGroup.Hei => "黑",
                    FontGroup.Fang => "仿",
                    FontGroup.Hand => "手",
                    _ => "字",
                },
                FontFamily = new FontFamily(g switch
                {
                    FontGroup.Song or FontGroup.Fang => YYFontFamily.Serif.WindowsFamily(),
                    FontGroup.Kai or FontGroup.Hand => YYFontFamily.Kaiti.WindowsFamily(),
                    _ => YYFontFamily.Sans.WindowsFamily(),
                }),
                FontSize = 11.5,
                FontWeight = g is FontGroup.All or FontGroup.Hei ? FontWeights.Medium : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(p.T1),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }));

        return new Border
        {
            Width = 20,
            Height = 20,
            CornerRadius = new CornerRadius(4),
            Background = ThemeHelper.Brush(cardBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = inner,
        };
    }

    /// <summary>
    /// Classic vermilion <c>米字格</c> calligraphy practice square holding <c>永</c> in the inspected font.
    /// </summary>
    private static Border BuildMiZiGe(FontFamily faceFont)
    {
        const double size = 104;
        Color ink = Color.FromArgb(255, 35, 36, 31);
        Color redFrame = Color.FromArgb(82, 194, 69, 58);
        Color redCross = Color.FromArgb(46, 194, 69, 58);
        Color redDiag = Color.FromArgb(28, 194, 69, 58);

        var canvas = new Canvas { Width = size, Height = size, IsHitTestVisible = false };
        canvas.Children.Add(new Line { X1 = size / 2, Y1 = 0, X2 = size / 2, Y2 = size, Stroke = ThemeHelper.Brush(redCross), StrokeThickness = 1 });
        canvas.Children.Add(new Line { X1 = 0, Y1 = size / 2, X2 = size, Y2 = size / 2, Stroke = ThemeHelper.Brush(redCross), StrokeThickness = 1 });
        canvas.Children.Add(new Line
        {
            X1 = 0,
            Y1 = 0,
            X2 = size,
            Y2 = size,
            Stroke = ThemeHelper.Brush(redDiag),
            StrokeThickness = 0.8,
            StrokeDashArray = new DoubleCollection { 3, 3 },
        });
        canvas.Children.Add(new Line
        {
            X1 = size,
            Y1 = 0,
            X2 = 0,
            Y2 = size,
            Stroke = ThemeHelper.Brush(redDiag),
            StrokeThickness = 0.8,
            StrokeDashArray = new DoubleCollection { 3, 3 },
        });

        var glyph = UiTypography.PreserveAll(L10n.Skip(new TextBlock
        {
            Text = "永",
            FontFamily = faceFont,
            FontSize = 74,
            Foreground = ThemeHelper.Brush(ink),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, -4, 0, 0),
        }));

        var grid = new Grid { Width = size, Height = size };
        grid.Children.Add(canvas);
        grid.Children.Add(glyph);

        return new Border
        {
            Width = size,
            Height = size,
            BorderBrush = ThemeHelper.Brush(redFrame),
            BorderThickness = new Thickness(1),
            Child = grid,
        };
    }
}
