using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Windows.UI.Text;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// Unified Windows 11 Fluent 2 UI helpers for Notes cards, rich Markdown thought blocks,
/// native <see cref="MenuFlyout"/> note menus, and the shared Thought / Focus Writing dialog.
/// Shared across the Reader Notes inspector, Library Notes view, and Book Record view.
/// </summary>
internal static class FluentNoteUI
{
    public static bool IsLongNote(string? note) =>
        note is not null && (note.Length > 120 || note.Count(c => c == '\n') >= 3);

    public static string FormatQuoteAndNote(string quote, string? note, string? bookTitle = null, uint? section = null)
    {
        var sb = new System.Text.StringBuilder();
        sb.Append("> ").Append(quote);
        if (!string.IsNullOrWhiteSpace(note))
            sb.Append("\n\n").Append(note.Trim());
        if (!string.IsNullOrWhiteSpace(bookTitle))
        {
            sb.Append("\n\n——《").Append(bookTitle).Append('》');
            if (section.HasValue) sb.Append(L10n.T($"第 {section.Value + 1} 节"));
        }
        return sb.ToString();
    }

    public static Color MarkStyleColor(MarkStyle style, YYTintColors tc) => style switch
    {
        MarkStyle.Yellow => Color.FromArgb(255, 217, 166, 54),
        MarkStyle.Blue => Color.FromArgb(255, 79, 143, 194),
        MarkStyle.Pink => Color.FromArgb(255, 212, 107, 110),
        MarkStyle.Wave => Color.FromArgb(255, 222, 114, 98),
        _ => tc.Accent,
    };

    public static bool IsLineMarkStyle(MarkStyle style) =>
        style is MarkStyle.Wave or MarkStyle.Underline or MarkStyle.Dotted;

    /// <summary>
    /// Crisp Windows 11 Fluent mark-style indicator (vertical 3px bar for fill marks, horizontal bar for line marks).
    /// </summary>
    public static Border BuildMarkStyleIndicator(MarkStyle style, YYTintColors tc)
    {
        bool line = IsLineMarkStyle(style);
        return new Border
        {
            Width = line ? 11 : 3,
            Height = line ? 2.5 : 12,
            CornerRadius = new CornerRadius(line ? 1.25 : 1.5),
            Background = ThemeHelper.Brush(MarkStyleColor(style, tc)),
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    public static string FormatMarkShortDay(long unixMs)
    {
        if (unixMs <= 0) return "";
        var dt = DateTimeOffset.FromUnixTimeMilliseconds(unixMs).ToLocalTime().Date;
        var today = DateTimeOffset.Now.Date;
        if (dt == today) return L10n.T("今天");
        if (dt == today.AddDays(-1)) return L10n.T("昨天");
        return L10n.T($"{dt.Month} 月 {dt.Day} 日");
    }

    public static UIElement BuildMarkLineGlyph(
        MarkStyle style,
        bool selected,
        bool dark,
        Color textInk,
        Color accent,
        double width = 20,
        double height = 16)
    {
        Color letterColor = selected
            ? (dark
                ? Color.FromArgb(255, 242, 236, 224)
                : (style == MarkStyle.Wave ? textInk : accent))
            : Color.FromArgb((byte)(dark ? 189 : 204), textInk.R, textInk.G, textInk.B);

        Color waveInk = dark ? Color.FromArgb(255, 227, 130, 117) : Color.FromArgb(255, 222, 114, 98);
        Color markColor = style == MarkStyle.Wave
            ? waveInk
            : (selected ? accent : Color.FromArgb((byte)(dark ? 209 : 199), accent.R, accent.G, accent.B));

        var canvas = new Canvas { Width = 26, Height = 21 };

        var aGeo = new PathGeometry { FillRule = FillRule.EvenOdd };
        var outer = new PathFigure { StartPoint = new Point(12.88, 1.55), IsClosed = true, IsFilled = true };
        foreach (var pt in new[]
        {
            new Point(8.24, 13.45), new Point(7.22, 13.56), new Point(7.22, 14.10),
            new Point(9.74, 14.10), new Point(9.74, 13.56), new Point(8.84, 13.45),
            new Point(10.08, 10.22), new Point(15.52, 10.22), new Point(16.78, 13.45),
            new Point(15.82, 13.56), new Point(15.82, 14.10), new Point(18.92, 14.10),
            new Point(18.92, 13.56), new Point(17.92, 13.45), new Point(13.34, 1.55),
        })
        {
            outer.Segments.Add(new LineSegment { Point = pt });
        }
        var inner = new PathFigure { StartPoint = new Point(12.74, 3.35), IsClosed = true, IsFilled = true };
        inner.Segments.Add(new LineSegment { Point = new Point(15.16, 9.52) });
        inner.Segments.Add(new LineSegment { Point = new Point(10.36, 9.52) });
        aGeo.Figures.Add(outer);
        aGeo.Figures.Add(inner);
        canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = aGeo,
            Fill = ThemeHelper.Brush(letterColor),
        });

        if (style == MarkStyle.Wave)
        {
            var waveGeo = new PathGeometry();
            var fig = new PathFigure { StartPoint = new Point(3.2, 17.5), IsClosed = false };
            fig.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(5.65, 15.6), Point2 = new Point(8.1, 17.5) });
            fig.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(10.55, 19.4), Point2 = new Point(13.0, 17.5) });
            fig.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(15.45, 15.6), Point2 = new Point(17.9, 17.5) });
            fig.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(20.35, 19.4), Point2 = new Point(22.8, 17.5) });
            waveGeo.Figures.Add(fig);
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
            {
                Data = waveGeo,
                Stroke = ThemeHelper.Brush(markColor),
                StrokeThickness = 1.45,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round,
            });
        }
        else if (style == MarkStyle.Underline)
        {
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Line
            {
                X1 = 3.4, Y1 = 16.75, X2 = 22.6, Y2 = 16.75,
                Stroke = ThemeHelper.Brush(markColor),
                StrokeThickness = 1.3,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
            });
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Line
            {
                X1 = 4.5, Y1 = 19.15, X2 = 21.5, Y2 = 19.15,
                Stroke = ThemeHelper.Brush(Color.FromArgb((byte)(markColor.A * 0.52), markColor.R, markColor.G, markColor.B)),
                StrokeThickness = 0.82,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
            });
        }
        else if (style == MarkStyle.Dotted)
        {
            var dotBrush = ThemeHelper.Brush(markColor);
            foreach (double cx in new[] { 4.6, 10.2, 15.8, 21.4 })
            {
                var dot = new Ellipse { Width = 2.56, Height = 2.56, Fill = dotBrush };
                Canvas.SetLeft(dot, cx - 1.28);
                Canvas.SetTop(dot, 17.5 - 1.28);
                canvas.Children.Add(dot);
            }
        }

        return new Viewbox
        {
            Width = width,
            Height = height,
            Stretch = Stretch.Uniform,
            Child = canvas,
            IsHitTestVisible = false,
        };
    }

    public static FrameworkElement BuildNoteRichView(string rawText, YYPalette p, YYTintColors tc, bool clamped)
    {
        var bodyFg = Color.FromArgb(238, p.T1.R, p.T1.G, p.T1.B);
        var segments = CompanionClient.ParseRichSegments(rawText, streaming: false);

        void AppendInline(Paragraph para, CompanionClient.CompanionRichSegment seg)
        {
            switch (seg.Kind)
            {
                case CompanionClient.CompanionRichKind.Text:
                    para.Inlines.Add(new Run { Text = seg.Text });
                    break;
                case CompanionClient.CompanionRichKind.Bold:
                    para.Inlines.Add(new Run { Text = seg.Text, FontWeight = FontWeights.SemiBold });
                    break;
                case CompanionClient.CompanionRichKind.Italic:
                    para.Inlines.Add(new Run { Text = seg.Text, FontStyle = FontStyle.Italic });
                    break;
                case CompanionClient.CompanionRichKind.Strike:
                    para.Inlines.Add(new Run
                    {
                        Text = seg.Text,
                        TextDecorations = TextDecorations.Strikethrough,
                        Foreground = ThemeHelper.Brush(p.T3),
                    });
                    break;
                case CompanionClient.CompanionRichKind.Code:
                    para.Inlines.Add(new Run
                    {
                        Text = $" {seg.Text} ",
                        FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    });
                    break;
                case CompanionClient.CompanionRichKind.Bullet:
                    para.Inlines.Add(new Run { Text = "•\u00A0", FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(tc.Accent) });
                    break;
                case CompanionClient.CompanionRichKind.QuoteBar:
                    para.Inlines.Add(new Run { Text = "▎\u00A0", Foreground = ThemeHelper.Brush(p.T3) });
                    break;
                case CompanionClient.CompanionRichKind.Heading:
                    para.Inlines.Add(new Run { Text = seg.Text, FontWeight = FontWeights.SemiBold, FontSize = 13.5 });
                    break;
                case CompanionClient.CompanionRichKind.Citation:
                    para.Inlines.Add(new Run { Text = $"[{seg.CitationIndex}]" });
                    break;
                case CompanionClient.CompanionRichKind.Newline:
                    para.Inlines.Add(new LineBreak());
                    break;
            }
        }

        if (clamped || segments.Count == 0)
        {
            var rtb = L10n.Skip(new RichTextBlock
            {
                FontSize = 12.8,
                LineHeight = 20.5,
                Foreground = ThemeHelper.Brush(bodyFg),
                TextWrapping = TextWrapping.Wrap,
                MaxLines = clamped ? 4 : 0,
                TextTrimming = clamped ? TextTrimming.CharacterEllipsis : TextTrimming.None,
                IsTextSelectionEnabled = true,
            });
            var para = new Paragraph();
            if (segments.Count == 0)
                para.Inlines.Add(new Run { Text = rawText });
            else
                foreach (var seg in segments) AppendInline(para, seg);
            rtb.Blocks.Add(para);
            return rtb;
        }

        var lines = new List<List<CompanionClient.CompanionRichSegment>>();
        var cur = new List<CompanionClient.CompanionRichSegment>();
        foreach (var seg in segments)
        {
            if (seg.Kind == CompanionClient.CompanionRichKind.Newline)
            {
                lines.Add(cur);
                cur = [];
            }
            else
            {
                cur.Add(seg);
            }
        }
        lines.Add(cur);

        RichTextBlock BuildLineRtb(IReadOnlyList<CompanionClient.CompanionRichSegment> inlineSegs, Color fg)
        {
            var rtb = L10n.Skip(new RichTextBlock
            {
                FontSize = 12.8,
                LineHeight = 20.5,
                Foreground = ThemeHelper.Brush(fg),
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
            });
            var para = new Paragraph();
            foreach (var seg in inlineSegs) AppendInline(para, seg);
            rtb.Blocks.Add(para);
            return rtb;
        }

        var container = new StackPanel { Spacing = 5 };
        foreach (var lineSegs in lines)
        {
            if (lineSegs.Count == 0)
            {
                if (container.Children.Count > 0)
                    container.Children.Add(new Border { Height = 2 });
                continue;
            }
            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.Heading)
            {
                container.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = lineSegs[0].Text,
                    FontSize = 13.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, container.Children.Count > 0 ? 3 : 0, 0, 0),
                    IsTextSelectionEnabled = true,
                }));
                continue;
            }
            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.Bullet)
            {
                var row = new Grid { ColumnSpacing = 6 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(new TextBlock
                {
                    Text = "•",
                    FontSize = 12.8,
                    LineHeight = 20.5,
                    FontWeight = FontWeights.Bold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
                var body = BuildLineRtb(lineSegs.Skip(1).ToList(), bodyFg);
                Grid.SetColumn(body, 1);
                row.Children.Add(body);
                container.Children.Add(row);
                continue;
            }
            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.QuoteBar)
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(tc.Edge),
                    CornerRadius = new CornerRadius(1),
                });
                var body = BuildLineRtb(lineSegs.Skip(1).ToList(), p.T2);
                Grid.SetColumn(body, 1);
                row.Children.Add(body);
                container.Children.Add(row);
                continue;
            }
            container.Children.Add(BuildLineRtb(lineSegs, bodyFg));
        }
        return container;
    }

    /// <summary>
    /// Windows 11 Fluent 2 thought block inside a Note card: clean 2px left accent bar + rich body + optional expand toggle.
    /// No dashed scrapbook fold seam or boxed nested card.
    /// </summary>
    public static Grid BuildFluentThoughtBlock(
        string note,
        YYPalette p,
        YYTintColors tc,
        bool expanded,
        Action? onToggleExpand,
        Action? onDoubleTapEdit)
    {
        bool longNote = IsLongNote(note);
        var grid = new Grid { ColumnSpacing = 9, Margin = new Thickness(0, 2, 0, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var accentBar = new Border
        {
            Background = ThemeHelper.Brush(tc.Accent),
            CornerRadius = new CornerRadius(1),
            Margin = new Thickness(0, 2, 0, 2),
        };
        grid.Children.Add(accentBar);

        var bodyStack = new StackPanel { Spacing = 4 };
        var noteView = BuildNoteRichView(note, p, tc, clamped: longNote && !expanded);
        if (onDoubleTapEdit is not null)
            noteView.DoubleTapped += (_, _) => onDoubleTapEdit();
        bodyStack.Children.Add(noteView);

        if (longNote && onToggleExpand is not null)
        {
            var expandBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = expanded ? L10n.T("收起") : L10n.T($"展开全文 · {note.Trim().Length} 字"),
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(tc.Accent),
                MinHeight = 20,
                Padding = new Thickness(0, 1, 4, 0),
                HorizontalAlignment = HorizontalAlignment.Left,
            };
            expandBtn.Click += (_, _) => onToggleExpand();
            bodyStack.Children.Add(expandBtn);
        }

        Grid.SetColumn(bodyStack, 1);
        grid.Children.Add(bodyStack);
        return grid;
    }

    public static MenuFlyout BuildCopyFlyout(string quote, string? note, Action<string, string> onCopy, string? bookTitle = null, uint? section = null)
    {
        var menu = new MenuFlyout();
        if (!string.IsNullOrWhiteSpace(note))
        {
            string trimmed = note.Trim();
            var copyNote = new MenuFlyoutItem { Text = L10n.T($"复制想法（{trimmed.Length} 字）") };
            copyNote.Click += (_, _) => onCopy(trimmed, L10n.T($"已复制想法（{trimmed.Length} 字）"));
            menu.Items.Add(copyNote);
        }

        var copyQuote = new MenuFlyoutItem { Text = L10n.T("复制原文") };
        copyQuote.Click += (_, _) => onCopy(quote, "已复制原文");
        menu.Items.Add(copyQuote);

        if (!string.IsNullOrWhiteSpace(note))
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            var copyBoth = new MenuFlyoutItem { Text = L10n.T("原文 + 想法") };
            copyBoth.Click += (_, _) => onCopy(FormatQuoteAndNote(quote, note, bookTitle, section), "已复制原文与想法");
            menu.Items.Add(copyBoth);
        }
        return menu;
    }

    /// <summary>
    /// Native Windows 11 <see cref="MenuFlyout"/> for Note card「…」and right-click context menus.
    /// </summary>
    public static MenuFlyout BuildNoteMenuFlyout(
        Mark mark,
        bool dark,
        Action onEdit,
        Action onFocusWrite,
        Action<string, string> onCopy,
        Action<MarkStyle> onChangeStyle,
        Action onShare,
        Action onClearThought,
        Action onDelete,
        string? bookTitle = null,
        Action? onJumpToBook = null,
        Action? onAdjustRange = null)
    {
        var p = ThemeHelper.Palette(dark);
        var menu = new MenuFlyout();

        var editItem = new MenuFlyoutItem { Text = L10n.T(string.IsNullOrWhiteSpace(mark.Note) ? "写想法…" : "改想法…") };
        editItem.Click += (_, _) => onEdit();
        menu.Items.Add(editItem);

        var focusItem = new MenuFlyoutItem
        {
            Text = L10n.T("专注写作室…"),
            KeyboardAcceleratorTextOverride = "Ctrl+Shift+F",
        };
        focusItem.Click += (_, _) => onFocusWrite();
        menu.Items.Add(focusItem);

        if (onJumpToBook is not null)
        {
            var jumpItem = new MenuFlyoutItem { Text = L10n.T("回到书里这一页") };
            jumpItem.Click += (_, _) => onJumpToBook();
            menu.Items.Add(jumpItem);
        }

        if (onAdjustRange is not null)
        {
            var rangeItem = new MenuFlyoutItem { Text = L10n.T("在正文调整划线范围") };
            rangeItem.Click += (_, _) => onAdjustRange();
            menu.Items.Add(rangeItem);
        }

        var shareItem = new MenuFlyoutItem { Text = L10n.T("分享书摘…") };
        shareItem.Click += (_, _) => onShare();
        menu.Items.Add(shareItem);

        menu.Items.Add(new MenuFlyoutSeparator());

        var copyQuote = new MenuFlyoutItem { Text = L10n.T("复制原文") };
        copyQuote.Click += (_, _) => onCopy(mark.Text, "已复制原文");
        menu.Items.Add(copyQuote);

        if (!string.IsNullOrWhiteSpace(mark.Note))
        {
            string trimmed = mark.Note.Trim();
            var copyNote = new MenuFlyoutItem { Text = L10n.T("复制想法") };
            copyNote.Click += (_, _) => onCopy(trimmed, L10n.T($"已复制想法（{trimmed.Length} 字）"));
            menu.Items.Add(copyNote);

            var copyBoth = new MenuFlyoutItem { Text = L10n.T("原文 + 想法") };
            copyBoth.Click += (_, _) => onCopy(FormatQuoteAndNote(mark.Text, mark.Note, bookTitle, mark.Section), "已复制原文与想法");
            menu.Items.Add(copyBoth);
        }

        var styles = new MenuFlyoutSubItem { Text = L10n.T("换个样子") };
        foreach (var (style, label) in new[]
        {
            (MarkStyle.Yellow, "黄色"),
            (MarkStyle.Blue, "蓝色"),
            (MarkStyle.Pink, "粉色"),
            (MarkStyle.Wave, "波浪线"),
            (MarkStyle.Underline, "下划线"),
            (MarkStyle.Dotted, "点线"),
        })
        {
            var captured = style;
            var item = new RadioMenuFlyoutItem { Text = L10n.T(label), IsChecked = mark.Style == style };
            item.Click += (_, _) => onChangeStyle(captured);
            styles.Items.Add(item);
        }
        menu.Items.Add(styles);

        menu.Items.Add(new MenuFlyoutSeparator());

        if (!string.IsNullOrWhiteSpace(mark.Note))
        {
            var clearItem = new MenuFlyoutItem { Text = L10n.T("仅清空想法（留划线）") };
            clearItem.Click += (_, _) => onClearThought();
            menu.Items.Add(clearItem);
        }

        var deleteItem = new MenuFlyoutItem
        {
            Text = L10n.T("删除划线"),
            Foreground = ThemeHelper.Brush(p.Danger),
        };
        deleteItem.Click += (_, _) => onDelete();
        menu.Items.Add(deleteItem);

        return menu;
    }

    public sealed record ThoughtEditorResult(bool Saved, string? Note, MarkStyle Style);

    /// <summary>
    /// Shared Windows 11 Fluent 2 Thought &amp; Focus Writing dialog using <see cref="YYChrome.CreateFluentDialog"/>
    /// (10px overlay radius, 6px controls, recessed Fluent command footer, Ctrl+Enter to save, Ctrl+Shift+F focus toggle).
    /// </summary>
    public static async Task<ThoughtEditorResult> ShowThoughtEditorDialogAsync(
        XamlRoot xamlRoot,
        bool dark,
        YYTint tint,
        string quote,
        string? initialNote,
        MarkStyle initialStyle,
        string? subtitle = null,
        bool focusMode = false,
        bool allowStyleSwitch = false,
        Action<MarkStyle>? onStyleChangedLive = null,
        Action<string, string>? onCopyText = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var clearBrush = new SolidColorBrush(Colors.Transparent);

        string origNote = initialNote ?? "";
        bool committed = false;
        bool inFocus = focusMode;
        bool quoteCollapsed = false;
        bool allowDiscard = false;
        MarkStyle activeStyle = initialStyle;
        ContentDialog dlg = null!;
        TextBox noteBox = null!;
        Border unsavedBar = null!;
        bool IsDirty() => (noteBox.Text ?? "").Trim() != origNote.Trim();

        // 1. Fluent Header Band (50px, 1px bottom hairline)
        var headerBar = new Border
        {
            Width = 3,
            Height = 14,
            CornerRadius = new CornerRadius(1.5),
            Background = ThemeHelper.Brush(MarkStyleColor(activeStyle, tc)),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var titleText = new TextBlock
        {
            Text = L10n.T(inFocus ? "专注写作室" : (string.IsNullOrWhiteSpace(origNote) ? "写想法" : "改想法")),
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var subtitleText = string.IsNullOrWhiteSpace(subtitle)
            ? null
            : L10n.Skip(new TextBlock
            {
                Text = subtitle,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                MaxWidth = 220,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
        var unsavedTag = new TextBlock
        {
            Text = L10n.T("· 未保存"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(tc.Accent),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
        };

        var headerLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        headerLeft.Children.Add(headerBar);
        headerLeft.Children.Add(titleText);
        if (subtitleText is not null) headerLeft.Children.Add(subtitleText);
        headerLeft.Children.Add(unsavedTag);

        var focusToggleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T(inFocus ? "退出专注" : "专注写作"),
            FontSize = 12,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(focusToggleBtn, "Ctrl+Shift+F");

        var headerRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        headerRight.Children.Add(focusToggleBtn);

        void RequestClose()
        {
            if (!allowDiscard && IsDirty() && unsavedBar.Visibility != Visibility.Visible)
            {
                unsavedBar.Visibility = Visibility.Visible;
                return;
            }
            allowDiscard = true;
            dlg.Hide();
        }

        var closeBtn = YYChrome.MakeDialogCloseButton(RequestClose, dark, size: 28);
        headerRight.Children.Add(closeBtn);

        var headerGrid = new Grid { Height = 50, Padding = new Thickness(20, 0, 14, 0), ColumnSpacing = 8 };
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        headerGrid.Children.Add(headerLeft);
        Grid.SetColumn(headerRight, 1);
        headerGrid.Children.Add(headerRight);

        // 2. Quote Context Band (6px Fluent recessed quote card with 3px left style bar)
        var quoteBar = new Border
        {
            Width = 3,
            CornerRadius = new CornerRadius(1.5),
            Background = ThemeHelper.Brush(MarkStyleColor(activeStyle, tc)),
            Margin = new Thickness(0, 2, 0, 2),
        };
        var quoteHost = new Border();
        void RefreshQuoteVisual()
        {
            int lines = quoteCollapsed ? 1 : (inFocus ? 4 : 3);
            quoteHost.Child = BookVisuals.BuildHighlightedQuote(quote, activeStyle, p, dark, 13.5, lines);
        }
        RefreshQuoteVisual();

        var copyQuoteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("复制原文"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MinHeight = 20,
            Padding = new Thickness(4, 0, 4, 0),
        };
        copyQuoteBtn.Click += (_, _) =>
        {
            onCopyText?.Invoke(quote, "已复制原文");
            copyQuoteBtn.Content = L10n.T("✓ 已复制");
            copyQuoteBtn.Foreground = ThemeHelper.Brush(p.Ok);
            _ = Task.Delay(1400).ContinueWith(_ => copyQuoteBtn.DispatcherQueue?.TryEnqueue(() =>
            {
                copyQuoteBtn.Content = L10n.T("复制原文");
                copyQuoteBtn.Foreground = ThemeHelper.Brush(p.T3);
            }));
        };

        var toggleQuoteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("收起原文"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MinHeight = 20,
            Padding = new Thickness(4, 0, 4, 0),
            Visibility = quote.Length > 48 ? Visibility.Visible : Visibility.Collapsed,
        };
        toggleQuoteBtn.Click += (_, _) =>
        {
            quoteCollapsed = !quoteCollapsed;
            RefreshQuoteVisual();
            toggleQuoteBtn.Content = L10n.T(quoteCollapsed ? "展开原文" : "收起原文");
        };

        var quoteBodyStack = new StackPanel { Spacing = 5 };
        quoteBodyStack.Children.Add(quoteHost);
        var quoteActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (onCopyText is not null) quoteActions.Children.Add(copyQuoteBtn);
        quoteActions.Children.Add(toggleQuoteBtn);
        if (quoteActions.Children.Count > 0) quoteBodyStack.Children.Add(quoteActions);

        var quoteInner = new Grid { ColumnSpacing = 10 };
        quoteInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
        quoteInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        quoteInner.Children.Add(quoteBar);
        Grid.SetColumn(quoteBodyStack, 1);
        quoteInner.Children.Add(quoteBodyStack);

        var quoteCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 10, 12, 9),
            Child = quoteInner,
        };

        // 3. Writing Area (Fluent 6px framed card in normal mode; spacious calm paper canvas in focus mode)
        noteBox = new TextBox
        {
            Text = origNote,
            PlaceholderText = L10n.T("写下你的想法，支持分段、列表与 Markdown…"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Padding = new Thickness(0, 2, 0, 2),
        };
        YYChrome.StripTextBoxChrome(noteBox);
        ScrollViewer.SetVerticalScrollBarVisibility(noteBox, ScrollBarVisibility.Auto);

        var writingBoxBorder = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 10, 12, 10),
            Child = noteBox,
        };
        Color noteFocusBorder = Color.FromArgb(dark ? (byte)195 : (byte)170, tc.Accent.R, tc.Accent.G, tc.Accent.B);
        noteBox.GotFocus += (_, _) => writingBoxBorder.BorderBrush = ThemeHelper.Brush(noteFocusBorder);
        noteBox.LostFocus += (_, _) => writingBoxBorder.BorderBrush = ThemeHelper.Brush(p.Line);

        unsavedBar = new Border
        {
            Background = ThemeHelper.Brush(Color.FromArgb(24, p.Danger.R, p.Danger.G, p.Danger.B)),
            BorderBrush = ThemeHelper.Brush(Color.FromArgb(64, p.Danger.R, p.Danger.G, p.Danger.B)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(12, 7, 10, 7),
            Visibility = Visibility.Collapsed,
        };

        void TrySaveAndClose()
        {
            committed = true;
            allowDiscard = true;
            dlg.Hide();
        }

        var unsavedGrid = new Grid { ColumnSpacing = 8 };
        unsavedGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        unsavedGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        unsavedGrid.Children.Add(new TextBlock
        {
            Text = L10n.T("想法有未保存的改动"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var keepWritingBtn = YYChrome.MakeSettingsActionButton("继续写", () => unsavedBar.Visibility = Visibility.Collapsed, dark);
        var discardBtn = YYChrome.MakeSettingsActionButton("不保存", () => { allowDiscard = true; dlg.Hide(); }, dark, destructive: true);
        var saveNowBtn = YYChrome.MakeSettingsActionButton("保存", TrySaveAndClose, dark);
        saveNowBtn.Foreground = ThemeHelper.Brush(tc.Accent);
        saveNowBtn.FontWeight = FontWeights.SemiBold;
        var unsavedBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { keepWritingBtn, discardBtn, saveNowBtn } };
        Grid.SetColumn(unsavedBtns, 1);
        unsavedGrid.Children.Add(unsavedBtns);
        unsavedBar.Child = unsavedGrid;

        var bodyStack = new StackPanel { Spacing = 12, Padding = new Thickness(20, 14, 20, 14) };
        bodyStack.Children.Add(quoteCard);
        bodyStack.Children.Add(writingBoxBorder);
        bodyStack.Children.Add(unsavedBar);

        // 4. Recessed Fluent 2 Command Footer Band
        var leftBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };

        if (allowStyleSwitch)
        {
            var fillButtons = new List<(MarkStyle Style, Button Btn)>();
            var lineButtons = new List<(MarkStyle Style, Button Btn)>();
            var activeThumbBg = ThemeHelper.Brush(p.Card);
            var activeThumbRim = ThemeHelper.Brush(dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(22, 42, 43, 46));

            void SyncStyleButtons()
            {
                var indBrush = ThemeHelper.Brush(MarkStyleColor(activeStyle, tc));
                headerBar.Background = indBrush;
                quoteBar.Background = indBrush;
                RefreshQuoteVisual();
                foreach (var (s, b) in fillButtons)
                {
                    bool on = s == activeStyle;
                    b.BorderBrush = on ? ThemeHelper.Brush(tc.Accent) : clearBrush;
                    b.Background = on ? ThemeHelper.Brush(tc.Soft) : clearBrush;
                }
                foreach (var (s, b) in lineButtons)
                {
                    bool on = s == activeStyle;
                    b.Background = on ? activeThumbBg : clearBrush;
                    b.BorderBrush = on ? activeThumbRim : clearBrush;
                    b.BorderThickness = new Thickness(on ? 1 : 0);
                    b.Content = BuildMarkLineGlyph(s, on, dark, p.T1, tc.Accent, 16, 14);
                }
            }

            void PickStyle(MarkStyle st)
            {
                if (activeStyle == st) return;
                activeStyle = st;
                onStyleChangedLive?.Invoke(st);
                SyncStyleButtons();
            }

            var fillGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            foreach (var (st, label, hex) in new[]
            {
                (MarkStyle.Yellow, "黄色", dark ? Color.FromArgb(255, 222, 192, 107) : Color.FromArgb(255, 245, 214, 120)),
                (MarkStyle.Blue, "蓝色", dark ? Color.FromArgb(255, 133, 184, 212) : Color.FromArgb(255, 166, 212, 238)),
                (MarkStyle.Pink, "粉色", dark ? Color.FromArgb(255, 217, 148, 138) : Color.FromArgb(255, 238, 172, 162)),
            })
            {
                var stCap = st;
                var dot = new Border
                {
                    Width = 14,
                    Height = 14,
                    CornerRadius = new CornerRadius(7),
                    Background = ThemeHelper.Brush(hex),
                    BorderBrush = ThemeHelper.Brush(dark ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(30, 0, 0, 0)),
                    BorderThickness = new Thickness(0.75),
                };
                var stBtn = new Button
                {
                    Width = 24,
                    Height = 24,
                    MinWidth = 24,
                    MinHeight = 24,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Background = clearBrush,
                    BorderThickness = new Thickness(1.5),
                    UseSystemFocusVisuals = false,
                    Content = dot,
                };
                ToolTipService.SetToolTip(stBtn, L10n.T(label));
                stBtn.Click += (_, _) => PickStyle(stCap);
                fillButtons.Add((st, stBtn));
                fillGroup.Children.Add(stBtn);
            }
            leftBar.Children.Add(fillGroup);

            var railPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
            foreach (var (st, label) in new[]
            {
                (MarkStyle.Wave, "波浪线"),
                (MarkStyle.Underline, "下划线"),
                (MarkStyle.Dotted, "点线"),
            })
            {
                var stCap = st;
                var stBtn = new Button
                {
                    Width = 26,
                    Height = 22,
                    MinWidth = 26,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(4),
                    UseSystemFocusVisuals = false,
                };
                ToolTipService.SetToolTip(stBtn, L10n.T(label));
                stBtn.Click += (_, _) => PickStyle(stCap);
                lineButtons.Add((st, stBtn));
                railPanel.Children.Add(stBtn);
            }
            leftBar.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(2),
                Child = railPanel,
            });
            leftBar.Children.Add(new Border
            {
                Width = 1,
                Height = 14,
                Background = ThemeHelper.Brush(p.Line),
                VerticalAlignment = VerticalAlignment.Center,
            });
            SyncStyleButtons();
        }

        var copyNoteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            MinHeight = 24,
            Padding = new Thickness(4, 0, 4, 0),
            Visibility = (onCopyText is not null && !string.IsNullOrWhiteSpace(origNote)) ? Visibility.Visible : Visibility.Collapsed,
        };
        void SetCopyNoteVisual(bool copied)
        {
            var r = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            r.Children.Add(YYIcons.Make(copied ? "checkmark" : "copy", 10.5, ThemeHelper.Brush(copied ? p.Ok : p.T2)));
            r.Children.Add(new TextBlock
            {
                Text = L10n.T(copied ? "已复制" : "复制"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(copied ? p.Ok : p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            copyNoteBtn.Content = r;
        }
        SetCopyNoteVisual(false);
        copyNoteBtn.Click += (_, _) =>
        {
            var cur = noteBox.Text.Trim();
            if (cur.Length == 0 || onCopyText is null) return;
            onCopyText(cur, L10n.T($"已复制想法（{cur.Length} 字）"));
            SetCopyNoteVisual(true);
            _ = Task.Delay(1400).ContinueWith(_ => copyNoteBtn.DispatcherQueue?.TryEnqueue(() => SetCopyNoteVisual(false)));
        };

        var countText = new TextBlock
        {
            Text = L10n.T($"{origNote.Length} 字"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        leftBar.Children.Add(copyNoteBtn);
        leftBar.Children.Add(countText);

        var cancelBtn = YYChrome.MakeDialogButton("取消", RequestClose, dark, tint, kind: "secondary", height: 32, horizontalPadding: 14);
        var saveBtn = YYChrome.MakeDialogButton("保存", TrySaveAndClose, dark, tint, kind: "primary", height: 32, horizontalPadding: 18);
        ToolTipService.SetToolTip(saveBtn, "Ctrl+Enter");

        var rightBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Children = { cancelBtn, saveBtn } };
        var barGrid = new Grid { ColumnSpacing = 8 };
        barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        barGrid.Children.Add(leftBar);
        Grid.SetColumn(rightBar, 1);
        barGrid.Children.Add(rightBar);

        var footerBand = new Border
        {
            Background = ThemeHelper.Brush(RulesStudioChrome.FooterBg(dark)),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(18, 11, 18, 11),
            Child = barGrid,
        };

        var rootStack = new StackPanel { Spacing = 0 };
        rootStack.Children.Add(headerGrid);
        rootStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        rootStack.Children.Add(bodyStack);
        rootStack.Children.Add(footerBand);

        void ApplyFocusLayout()
        {
            titleText.Text = L10n.T(inFocus ? "专注写作室" : (string.IsNullOrWhiteSpace(origNote) ? "写想法" : "改想法"));
            focusToggleBtn.Content = L10n.T(inFocus ? "退出专注" : "专注写作");
            focusToggleBtn.Style = (Style)Application.Current.Resources[inFocus ? "YYFluentSoftAccentButtonStyle" : "YYFluentButtonStyle"];

            rootStack.Width = inFocus ? 716 : 556;
            bodyStack.Padding = inFocus ? new Thickness(32, 16, 32, 16) : new Thickness(20, 14, 20, 14);
            writingBoxBorder.Padding = inFocus ? new Thickness(16, 14, 16, 14) : new Thickness(12, 10, 12, 10);
            writingBoxBorder.BorderThickness = new Thickness(inFocus ? 0 : 1);
            writingBoxBorder.Background = ThemeHelper.Brush(inFocus ? RulesStudioChrome.ContentBg(dark) : p.Card);
            noteBox.MinHeight = inFocus ? 320 : 186;
            noteBox.MaxHeight = inFocus ? 420 : 280;
            noteBox.FontSize = inFocus ? 15 : 14;

            if (!inFocus)
            {
                quoteCollapsed = false;
                toggleQuoteBtn.Content = L10n.T("收起原文");
            }
            RefreshQuoteVisual();
        }

        focusToggleBtn.Click += (_, _) =>
        {
            inFocus = !inFocus;
            ApplyFocusLayout();
        };
        noteBox.TextChanged += (_, _) =>
        {
            countText.Text = L10n.T($"{noteBox.Text.Length} 字");
            copyNoteBtn.Visibility = (onCopyText is not null && !string.IsNullOrWhiteSpace(noteBox.Text))
                ? Visibility.Visible
                : Visibility.Collapsed;
            unsavedTag.Visibility = IsDirty() ? Visibility.Visible : Visibility.Collapsed;
            if (unsavedBar.Visibility == Visibility.Visible) unsavedBar.Visibility = Visibility.Collapsed;
        };

        ApplyFocusLayout();

        dlg = YYChrome.CreateFluentDialog(xamlRoot, dark, width: 556, body: rootStack, maxHeight: 760, tint: tint, maxWidth: 740, handleEscape: false);
        dlg.Opened += (_, _) =>
        {
            noteBox.Focus(FocusState.Programmatic);
            noteBox.SelectionStart = noteBox.Text.Length;
        };
        dlg.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                RequestClose();
                e.Handled = true;
                return;
            }
            bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
            if (ctrl && e.Key == VirtualKey.Enter)
            {
                TrySaveAndClose();
                e.Handled = true;
                return;
            }
            bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
            if (ctrl && shift && e.Key == VirtualKey.F)
            {
                inFocus = !inFocus;
                ApplyFocusLayout();
                e.Handled = true;
            }
        };
        dlg.Closing += (_, args) =>
        {
            if (committed || allowDiscard) return;
            if (IsDirty())
            {
                args.Cancel = true;
                unsavedBar.Visibility = Visibility.Visible;
            }
        };

        await dlg.ShowSafeAsync(tint);
        if (!committed) return new ThoughtEditorResult(false, null, activeStyle);
        string trimmed = noteBox.Text.Trim();
        return new ThoughtEditorResult(true, trimmed.Length == 0 ? null : trimmed, activeStyle);
    }
}
