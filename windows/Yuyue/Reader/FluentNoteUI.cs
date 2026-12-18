using System.Numerics;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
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
    public static bool IsLongNote(string? note)
    {
        if (string.IsNullOrEmpty(note)) return false;
        string norm = YYChrome.NormalizeNewlines(note);
        return norm.Length > 120 || norm.Count(c => c == '\n') >= 3;
    }

    public static string FormatLocationLabel(string? chapterTitle, BookFormat? format, uint section, uint startSentence = 0)
    {
        if (!string.IsNullOrWhiteSpace(chapterTitle))
            return chapterTitle.Trim();
        if (format == BookFormat.Pdf)
            return L10n.T($"第 {startSentence + 1} 页");
        return L10n.T($"第 {section + 1} 节");
    }

    public static (MarkStyle? Style, MarkNoteFilter NoteFilter) ParseStyleFilter(string? filterKey) => filterKey switch
    {
        "plain" => (null, MarkNoteFilter.WithoutNote),
        "thought" => (null, MarkNoteFilter.WithNote),
        "yellow" => (MarkStyle.Yellow, MarkNoteFilter.All),
        "blue" => (MarkStyle.Blue, MarkNoteFilter.All),
        "pink" => (MarkStyle.Pink, MarkNoteFilter.All),
        "wave" => (MarkStyle.Wave, MarkNoteFilter.All),
        "underline" => (MarkStyle.Underline, MarkNoteFilter.All),
        "dotted" => (MarkStyle.Dotted, MarkNoteFilter.All),
        _ => (null, MarkNoteFilter.All),
    };

    public static string FormatQuoteAndNote(
        string quote,
        string? note,
        string? bookTitle = null,
        uint? section = null,
        string? chapterTitle = null)
    {
        var sb = new System.Text.StringBuilder();
        sb.Append("> ").Append(quote);
        if (!string.IsNullOrWhiteSpace(note))
            sb.Append("\n\n").Append(note.Trim());
        if (!string.IsNullOrWhiteSpace(bookTitle))
        {
            sb.Append("\n\n——《").Append(bookTitle).Append('》');
            if (!string.IsNullOrWhiteSpace(chapterTitle))
                sb.Append(" · ").Append(chapterTitle.Trim());
            else if (section.HasValue)
                sb.Append(L10n.T($"第 {section.Value + 1} 节"));
        }
        return sb.ToString();
    }

    public static Color MarkStyleColor(MarkStyle style, YYTintColors tc) => style switch
    {
        MarkStyle.Yellow => Color.FromArgb(255, 217, 166, 54),
        MarkStyle.Blue => Color.FromArgb(255, 79, 143, 194),
        MarkStyle.Pink => Color.FromArgb(255, 212, 107, 110),
        MarkStyle.Wave => Color.FromArgb(255, 222, 114, 98),
        MarkStyle.Underline => tc.Accent,
        MarkStyle.Dotted => Color.FromArgb(255, 132, 114, 168),
        _ => tc.Accent,
    };

    public static bool IsLineMarkStyle(MarkStyle style) =>
        style is MarkStyle.Wave or MarkStyle.Underline or MarkStyle.Dotted;

    /// <summary>
    /// Crisp Windows 11 Fluent mark-style indicator (vertical 3px bar for fill marks, tailored line/dot glyphs for line marks).
    /// </summary>
    public static UIElement BuildMarkStyleIndicator(MarkStyle style, YYTintColors tc)
    {
        var brush = ThemeHelper.Brush(MarkStyleColor(style, tc));
        if (style == MarkStyle.Dotted)
        {
            var dots = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            for (int i = 0; i < 3; i++)
                dots.Children.Add(new Ellipse { Width = 3, Height = 3, Fill = brush });
            return dots;
        }
        if (style == MarkStyle.Underline)
        {
            var lines = new StackPanel { Spacing = 1.5, VerticalAlignment = VerticalAlignment.Center };
            lines.Children.Add(new Border { Width = 12, Height = 1.6, CornerRadius = new CornerRadius(0.8), Background = brush });
            lines.Children.Add(new Border { Width = 10, Height = 1.0, CornerRadius = new CornerRadius(0.5), Background = brush, Opacity = 0.55, HorizontalAlignment = HorizontalAlignment.Center });
            return lines;
        }
        bool line = IsLineMarkStyle(style);
        return new Border
        {
            Width = line ? 11 : 3,
            Height = line ? 2.5 : 12,
            CornerRadius = new CornerRadius(line ? 1.25 : 1.5),
            Background = brush,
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
        if (dt.Year != today.Year) return L10n.T($"{dt.Year} 年 {dt.Month} 月 {dt.Day} 日");
        return L10n.T($"{dt.Month} 月 {dt.Day} 日");
    }

    public static string FormatMarkGroupDayKey(long unixMs)
    {
        if (unixMs <= 0) return "unknown";
        return DateTimeOffset.FromUnixTimeMilliseconds(unixMs).ToLocalTime().ToString("yyyy-MM-dd");
    }

    public static string FormatMarkGroupDayHeader(long unixMs)
    {
        if (unixMs <= 0) return L10n.T("更早");
        return FormatMarkShortDay(unixMs);
    }

    /// <summary>
    /// Renders a highlighted quote with optional search-keyword emphasis (when searching the global or in-book index).
    /// </summary>
    public static UIElement BuildSearchHighlightedQuote(
        Mark mark,
        string? query,
        YYPalette p,
        YYTintColors tc,
        bool dark,
        double fontSize = 13.5)
    {
        if (string.IsNullOrWhiteSpace(query))
            return BookVisuals.BuildHighlightedQuote(mark, p, dark, fontSize);

        var tb = global::Yuyue.Shelf.QuickSearchDialog.BuildHighlightedBlock(
            mark.Text,
            query,
            fontSize,
            FontWeights.Normal,
            p.T1,
            tc.Accent);
        tb.FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        tb.LineHeight = Math.Round(fontSize * 1.65);
        tb.MaxLines = 0;
        tb.TextTrimming = TextTrimming.None;
        L10n.Skip(tb);

        if (IsLineMarkStyle(mark.Style))
        {
            Color lineColor = MarkStyleColor(mark.Style, tc);
            return new Border
            {
                BorderBrush = ThemeHelper.Brush(Color.FromArgb(175, lineColor.R, lineColor.G, lineColor.B)),
                BorderThickness = new Thickness(0, 0, 0, 2),
                Padding = new Thickness(0, 0, 0, 3),
                HorizontalAlignment = HorizontalAlignment.Left,
                Child = tb,
            };
        }

        Color hlColor = mark.Style switch
        {
            MarkStyle.Blue => p.MkB,
            MarkStyle.Pink => p.MkP,
            _ => p.MkY,
        };
        if (!dark) hlColor = Color.FromArgb(145, hlColor.R, hlColor.G, hlColor.B);
        return new Border
        {
            Background = ThemeHelper.Brush(hlColor),
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(4, 1.5, 4, 1.5),
            HorizontalAlignment = HorizontalAlignment.Left,
            Child = tb,
        };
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

    private readonly record struct InlineStyleState
    {
        public bool Bold { get; init; }
        public bool Italic { get; init; }
        public bool Strike { get; init; }
        public bool Underline { get; init; }
        public bool Highlight { get; init; }
        public bool Muted { get; init; }
        public bool InLink { get; init; }
    }

    public static FrameworkElement BuildNoteRichView(string rawText, YYPalette p, YYTintColors tc, bool clamped, double baseFontSize = 12.8)
    {
        var bodyFg = Color.FromArgb(238, p.T1.R, p.T1.G, p.T1.B);
        var blocks = NoteMarkdown.Parse(rawText);
        double baseLineHeight = Math.Round(baseFontSize * 1.6, 1);

        if (blocks.Count == 0)
        {
            return L10n.Skip(new TextBlock
            {
                Text = YYChrome.NormalizeNewlines(rawText),
                FontSize = baseFontSize,
                LineHeight = baseLineHeight,
                Foreground = ThemeHelper.Brush(bodyFg),
                TextWrapping = TextWrapping.Wrap,
                MaxLines = clamped ? 4 : 0,
                TextTrimming = clamped ? TextTrimming.CharacterEllipsis : TextTrimming.None,
                IsTextSelectionEnabled = true,
            });
        }

        if (clamped)
            return BuildClampedRichView(blocks, p, tc, bodyFg, baseFontSize, baseLineHeight);

        return BuildBlocksStack(blocks, p, tc, bodyFg, baseFontSize, baseLineHeight);
    }

    private static StackPanel BuildBlocksStack(
        IReadOnlyList<NoteMarkdown.Block> blocks,
        YYPalette p,
        YYTintColors tc,
        Color bodyFg,
        double baseFontSize,
        double baseLineHeight)
    {
        var container = new StackPanel { Spacing = 6 };
        L10n.Skip(container);

        for (int bi = 0; bi < blocks.Count; bi++)
        {
            var block = blocks[bi];
            switch (block)
            {
                case NoteMarkdown.HeadingBlock heading:
                {
                    double hSize = heading.Level switch
                    {
                        1 => baseFontSize + 3.4,
                        2 => baseFontSize + 2.0,
                        3 => baseFontSize + 1.0,
                        4 => baseFontSize + 0.3,
                        _ => baseFontSize,
                    };
                    var hFg = heading.Level >= 5 ? p.T2 : p.T1;
                    var hView = BuildInlineElement(
                        heading.Inlines,
                        p,
                        tc,
                        hFg,
                        hSize,
                        Math.Round(hSize * 1.48, 1),
                        baseBold: true,
                        useHeavyBold: heading.Level <= 1);
                    hView.Margin = new Thickness(0, bi > 0 ? (heading.Level <= 2 ? 4 : 2) : 0, 0, 0);
                    container.Children.Add(hView);
                    break;
                }

                case NoteMarkdown.ParagraphBlock para:
                    container.Children.Add(BuildInlineElement(para.Inlines, p, tc, bodyFg, baseFontSize, baseLineHeight));
                    break;

                case NoteMarkdown.ListItemBlock item:
                {
                    var row = new Grid
                    {
                        ColumnSpacing = 6,
                        Margin = new Thickness(item.IndentLevel * 16, 0, 0, 0),
                    };
                    if (item.Kind == NoteMarkdown.ListKind.Task)
                    {
                        bool done = item.Checked == true;
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        var box = new Border
                        {
                            Width = 13,
                            Height = 13,
                            CornerRadius = new CornerRadius(3),
                            Margin = new Thickness(0, 3.5, 0, 0),
                            VerticalAlignment = VerticalAlignment.Top,
                            Background = done ? ThemeHelper.Brush(tc.Accent) : new SolidColorBrush(Colors.Transparent),
                            BorderBrush = ThemeHelper.Brush(done ? tc.Accent : p.T3),
                            BorderThickness = new Thickness(1.25),
                            Child = done
                                ? YYIcons.Make("checkmark", 8.5, ThemeHelper.Brush(Colors.White))
                                : null,
                        };
                        row.Children.Add(box);
                        var body = BuildInlineElement(
                            item.Inlines,
                            p,
                            tc,
                            done ? p.T3 : bodyFg,
                            baseFontSize,
                            baseLineHeight,
                            baseStrike: done,
                            baseMuted: done);
                        Grid.SetColumn(body, 1);
                        row.Children.Add(body);
                    }
                    else if (item.Kind == NoteMarkdown.ListKind.Ordered)
                    {
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        row.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = item.Marker,
                            FontSize = Math.Max(11, baseFontSize - 0.3),
                            LineHeight = baseLineHeight,
                            FontWeight = FontWeights.SemiBold,
                            Foreground = ThemeHelper.Brush(tc.Accent),
                            MinWidth = 16,
                            TextAlignment = TextAlignment.Right,
                        }));
                        var body = BuildInlineElement(item.Inlines, p, tc, bodyFg, baseFontSize, baseLineHeight);
                        Grid.SetColumn(body, 1);
                        row.Children.Add(body);
                    }
                    else
                    {
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        row.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = item.Marker,
                            FontSize = baseFontSize,
                            LineHeight = baseLineHeight,
                            FontWeight = FontWeights.Bold,
                            Foreground = ThemeHelper.Brush(item.IndentLevel == 0 ? tc.Accent : p.T2),
                            HorizontalAlignment = HorizontalAlignment.Center,
                        }));
                        var body = BuildInlineElement(item.Inlines, p, tc, bodyFg, baseFontSize, baseLineHeight);
                        Grid.SetColumn(body, 1);
                        row.Children.Add(body);
                    }
                    container.Children.Add(row);
                    break;
                }

                case NoteMarkdown.BlockQuoteBlock quote:
                {
                    if (!string.IsNullOrEmpty(quote.CalloutType))
                    {
                        Color accentCol = quote.CalloutType switch
                        {
                            "TIP" => p.Ok,
                            "WARNING" => p.Warn,
                            "CAUTION" or "DANGER" => p.Danger,
                            _ => tc.Accent,
                        };
                        var calloutStack = new StackPanel { Spacing = 4 };
                        calloutStack.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = string.IsNullOrWhiteSpace(quote.CalloutTitle) ? quote.CalloutType : quote.CalloutTitle,
                            FontSize = Math.Max(11.5, baseFontSize - 0.6),
                            FontWeight = FontWeights.SemiBold,
                            Foreground = ThemeHelper.Brush(accentCol),
                            TextWrapping = TextWrapping.Wrap,
                        }));
                        if (quote.Children.Count > 0)
                            calloutStack.Children.Add(BuildBlocksStack(quote.Children, p, tc, p.T2, baseFontSize, baseLineHeight));
                        container.Children.Add(new Border
                        {
                            CornerRadius = new CornerRadius(6),
                            Background = ThemeHelper.Brush(Color.FromArgb(20, accentCol.R, accentCol.G, accentCol.B)),
                            BorderBrush = ThemeHelper.Brush(Color.FromArgb(72, accentCol.R, accentCol.G, accentCol.B)),
                            BorderThickness = new Thickness(3, 1, 1, 1),
                            Padding = new Thickness(10, 7, 10, 7),
                            Child = calloutStack,
                        });
                    }
                    else
                    {
                        var row = new Grid { ColumnSpacing = 9, Margin = new Thickness(0, 1, 0, 1) };
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.5) });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        row.Children.Add(new Border
                        {
                            Background = ThemeHelper.Brush(tc.Edge),
                            CornerRadius = new CornerRadius(1.25),
                            Margin = new Thickness(0, 2, 0, 2),
                        });
                        var inner = BuildBlocksStack(quote.Children, p, tc, p.T2, baseFontSize, baseLineHeight);
                        Grid.SetColumn(inner, 1);
                        row.Children.Add(inner);
                        container.Children.Add(row);
                    }
                    break;
                }

                case NoteMarkdown.CodeBlock code:
                {
                    var codeStack = new StackPanel { Spacing = 4 };
                    if (!string.IsNullOrWhiteSpace(code.Language))
                    {
                        codeStack.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = code.Language,
                            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                        }));
                    }
                    var codeTb = L10n.Skip(new TextBlock
                    {
                        Text = code.Code,
                        FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                        FontSize = Math.Max(11, baseFontSize - 1.1),
                        LineHeight = Math.Round((baseFontSize - 1.1) * 1.55, 1),
                        Foreground = ThemeHelper.Brush(p.T1),
                        TextWrapping = TextWrapping.NoWrap,
                        IsTextSelectionEnabled = true,
                    });
                    codeStack.Children.Add(new ScrollViewer
                    {
                        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                        VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                        Content = codeTb,
                    });
                    container.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Inset),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        Padding = new Thickness(10, 7, 10, 8),
                        Child = codeStack,
                    });
                    break;
                }

                case NoteMarkdown.TableBlock table:
                    container.Children.Add(BuildTableElement(table, p, tc, bodyFg, baseFontSize, baseLineHeight));
                    break;

                case NoteMarkdown.HorizontalRuleBlock:
                    container.Children.Add(new Border
                    {
                        Height = 1,
                        Background = ThemeHelper.Brush(p.Line),
                        Margin = new Thickness(0, 3, 0, 3),
                    });
                    break;

                case NoteMarkdown.FootnoteDefBlock fn:
                {
                    var row = new Grid { ColumnSpacing = 6 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = $"[{fn.Label}]",
                        FontSize = Math.Max(10.5, baseFontSize - 1.5),
                        LineHeight = Math.Round((baseFontSize - 1.0) * 1.55, 1),
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    }));
                    var body = BuildInlineElement(fn.Inlines, p, tc, p.T2, Math.Max(11.5, baseFontSize - 1.0), Math.Round((baseFontSize - 1.0) * 1.55, 1));
                    Grid.SetColumn(body, 1);
                    row.Children.Add(body);
                    container.Children.Add(row);
                    break;
                }
            }
        }

        return container;
    }

    private static FrameworkElement BuildTableElement(
        NoteMarkdown.TableBlock table,
        YYPalette p,
        YYTintColors tc,
        Color bodyFg,
        double baseFontSize,
        double baseLineHeight)
    {
        int colCount = table.Alignments.Count;
        int rowCount = 1 + table.Rows.Count;
        var grid = new Grid();
        for (int c = 0; c < colCount; c++)
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 56 });
        for (int r = 0; r < rowCount; r++)
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        double cellSize = Math.Max(11.5, baseFontSize - 0.8);
        double cellLh = Math.Round(cellSize * 1.5, 1);

        void AddCell(int r, int c, IReadOnlyList<NoteMarkdown.Inline> inlines, bool isHeader)
        {
            var align = c < table.Alignments.Count ? table.Alignments[c] : NoteMarkdown.TableAlign.Left;
            var cellContent = BuildInlineElement(
                inlines,
                p,
                tc,
                isHeader ? p.T1 : bodyFg,
                cellSize,
                cellLh,
                baseBold: isHeader,
                textAlignment: align switch
                {
                    NoteMarkdown.TableAlign.Center => TextAlignment.Center,
                    NoteMarkdown.TableAlign.Right => TextAlignment.Right,
                    _ => TextAlignment.Left,
                });
            var cellBorder = new Border
            {
                Background = isHeader ? ThemeHelper.Brush(p.Inset) : new SolidColorBrush(Colors.Transparent),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(c > 0 ? 1 : 0, r > 0 ? 1 : 0, 0, 0),
                Padding = new Thickness(9, 5, 9, 5),
                Child = cellContent,
            };
            Grid.SetRow(cellBorder, r);
            Grid.SetColumn(cellBorder, c);
            grid.Children.Add(cellBorder);
        }

        for (int c = 0; c < colCount; c++)
            AddCell(0, c, c < table.Headers.Count ? table.Headers[c] : Array.Empty<NoteMarkdown.Inline>(), isHeader: true);

        for (int r = 0; r < table.Rows.Count; r++)
        {
            var rowCells = table.Rows[r];
            for (int c = 0; c < colCount; c++)
                AddCell(r + 1, c, c < rowCells.Count ? rowCells[c] : Array.Empty<NoteMarkdown.Inline>(), isHeader: false);
        }

        return new Border
        {
            CornerRadius = new CornerRadius(6),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = new ScrollViewer
            {
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = grid,
            },
        };
    }

    private static bool ContainsBackgroundSpan(IReadOnlyList<NoteMarkdown.Inline> inlines)
    {
        foreach (var node in inlines)
        {
            switch (node)
            {
                case NoteMarkdown.HighlightInline:
                case NoteMarkdown.CodeSpanInline:
                    return true;
                case NoteMarkdown.StrongInline s when ContainsBackgroundSpan(s.Children):
                case NoteMarkdown.EmphasisInline e when ContainsBackgroundSpan(e.Children):
                case NoteMarkdown.StrikeInline st when ContainsBackgroundSpan(st.Children):
                case NoteMarkdown.UnderlineInline u when ContainsBackgroundSpan(u.Children):
                case NoteMarkdown.LinkInline l when ContainsBackgroundSpan(l.Label):
                    return true;
            }
        }
        return false;
    }

    private static bool ContainsSoftBreak(IReadOnlyList<NoteMarkdown.Inline> inlines) =>
        inlines.Any(n => n is NoteMarkdown.SoftBreakInline);

    private static FrameworkElement BuildInlineElement(
        IReadOnlyList<NoteMarkdown.Inline> inlines,
        YYPalette p,
        YYTintColors tc,
        Color fg,
        double fontSize,
        double lineHeight,
        bool baseBold = false,
        bool baseStrike = false,
        bool baseMuted = false,
        bool useHeavyBold = false,
        TextAlignment textAlignment = TextAlignment.Left)
    {
        // When a multi-line paragraph has `==highlight==` or `` `code` `` background spans, render each
        // soft-broken line in its own RichTextBlock so TextHighlighter UTF-16 character offsets are exact.
        if (ContainsSoftBreak(inlines) && ContainsBackgroundSpan(inlines))
        {
            var lineStack = new StackPanel { Spacing = 0 };
            L10n.Skip(lineStack);
            var cur = new List<NoteMarkdown.Inline>();
            foreach (var node in inlines)
            {
                if (node is NoteMarkdown.SoftBreakInline)
                {
                    lineStack.Children.Add(BuildSingleParagraphRtb(cur, p, tc, fg, fontSize, lineHeight, baseBold, baseStrike, baseMuted, useHeavyBold, textAlignment, allowHighlighters: true));
                    cur = [];
                }
                else
                {
                    cur.Add(node);
                }
            }
            if (cur.Count > 0)
                lineStack.Children.Add(BuildSingleParagraphRtb(cur, p, tc, fg, fontSize, lineHeight, baseBold, baseStrike, baseMuted, useHeavyBold, textAlignment, allowHighlighters: true));
            return lineStack;
        }

        return BuildSingleParagraphRtb(inlines, p, tc, fg, fontSize, lineHeight, baseBold, baseStrike, baseMuted, useHeavyBold, textAlignment, allowHighlighters: !ContainsSoftBreak(inlines));
    }

    private static RichTextBlock BuildSingleParagraphRtb(
        IReadOnlyList<NoteMarkdown.Inline> inlines,
        YYPalette p,
        YYTintColors tc,
        Color fg,
        double fontSize,
        double lineHeight,
        bool baseBold,
        bool baseStrike,
        bool baseMuted,
        bool useHeavyBold,
        TextAlignment textAlignment,
        bool allowHighlighters)
    {
        var rtb = L10n.Skip(new RichTextBlock
        {
            FontSize = fontSize,
            LineHeight = lineHeight,
            Foreground = ThemeHelper.Brush(fg),
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = textAlignment,
            IsTextSelectionEnabled = true,
        });
        var para = new Paragraph();
        var hlRanges = new List<Microsoft.UI.Xaml.Documents.TextRange>();
        var codeRanges = new List<Microsoft.UI.Xaml.Documents.TextRange>();
        int charOffset = 0;

        var initialStyle = new InlineStyleState { Bold = baseBold, Strike = baseStrike, Muted = baseMuted };
        AppendInlinesToCollection(
            para.Inlines,
            inlines,
            initialStyle,
            p,
            tc,
            fg,
            fontSize,
            useHeavyBold,
            allowHighlighters ? hlRanges : null,
            allowHighlighters ? codeRanges : null,
            ref charOffset);

        rtb.Blocks.Add(para);

        if (allowHighlighters && hlRanges.Count > 0)
        {
            var markHl = new TextHighlighter
            {
                Background = ThemeHelper.Brush(p.MkY),
                Foreground = ThemeHelper.Brush(p.T1),
            };
            foreach (var r in hlRanges) markHl.Ranges.Add(r);
            rtb.TextHighlighters.Add(markHl);
        }

        if (allowHighlighters && codeRanges.Count > 0)
        {
            var codeHl = new TextHighlighter
            {
                Background = ThemeHelper.Brush(p.Inset),
                Foreground = ThemeHelper.Brush(tc.Accent),
            };
            foreach (var r in codeRanges) codeHl.Ranges.Add(r);
            rtb.TextHighlighters.Add(codeHl);
        }

        return rtb;
    }

    private static RichTextBlock BuildClampedRichView(
        IReadOnlyList<NoteMarkdown.Block> blocks,
        YYPalette p,
        YYTintColors tc,
        Color bodyFg,
        double baseFontSize,
        double baseLineHeight)
    {
        var rtb = L10n.Skip(new RichTextBlock
        {
            FontSize = baseFontSize,
            LineHeight = baseLineHeight,
            Foreground = ThemeHelper.Brush(bodyFg),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 4,
            TextTrimming = TextTrimming.CharacterEllipsis,
            IsTextSelectionEnabled = true,
        });
        var para = new Paragraph();
        int dummyOffset = 0;

        void AppendBlockClamped(NoteMarkdown.Block block, ref bool needBreak)
        {
            if (block is NoteMarkdown.HorizontalRuleBlock) return;
            if (needBreak) para.Inlines.Add(new LineBreak());
            needBreak = true;

            switch (block)
            {
                case NoteMarkdown.HeadingBlock h:
                    AppendInlinesToCollection(para.Inlines, h.Inlines, new InlineStyleState { Bold = true }, p, tc, p.T1, baseFontSize + 0.6, false, null, null, ref dummyOffset);
                    break;
                case NoteMarkdown.ParagraphBlock pr:
                    AppendInlinesToCollection(para.Inlines, pr.Inlines, default, p, tc, bodyFg, baseFontSize, false, null, null, ref dummyOffset);
                    break;
                case NoteMarkdown.ListItemBlock li:
                {
                    string indent = li.IndentLevel > 0 ? new string(' ', li.IndentLevel * 2) : "";
                    para.Inlines.Add(new Run
                    {
                        Text = $"{indent}{li.Marker}\u00A0",
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    });
                    bool done = li.Kind == NoteMarkdown.ListKind.Task && li.Checked == true;
                    AppendInlinesToCollection(para.Inlines, li.Inlines, new InlineStyleState { Strike = done, Muted = done }, p, tc, done ? p.T3 : bodyFg, baseFontSize, false, null, null, ref dummyOffset);
                    break;
                }
                case NoteMarkdown.BlockQuoteBlock q:
                {
                    para.Inlines.Add(new Run { Text = "▎\u00A0", Foreground = ThemeHelper.Brush(p.T3) });
                    bool innerBreak = false;
                    foreach (var child in q.Children)
                        AppendBlockClamped(child, ref innerBreak);
                    break;
                }
                case NoteMarkdown.CodeBlock c:
                    para.Inlines.Add(new Run
                    {
                        Text = c.Code.Replace('\n', ' '),
                        FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                        FontSize = Math.Max(11, baseFontSize - 1.2),
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    });
                    break;
                case NoteMarkdown.TableBlock t:
                {
                    for (int c = 0; c < t.Headers.Count; c++)
                    {
                        if (c > 0) para.Inlines.Add(new Run { Text = " · ", Foreground = ThemeHelper.Brush(p.T3) });
                        AppendInlinesToCollection(para.Inlines, t.Headers[c], new InlineStyleState { Bold = true }, p, tc, p.T1, baseFontSize, false, null, null, ref dummyOffset);
                    }
                    break;
                }
                case NoteMarkdown.FootnoteDefBlock fn:
                    para.Inlines.Add(new Run { Text = $"[{fn.Label}] ", FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(tc.Accent) });
                    AppendInlinesToCollection(para.Inlines, fn.Inlines, new InlineStyleState { Muted = true }, p, tc, p.T2, baseFontSize, false, null, null, ref dummyOffset);
                    break;
            }
        }

        bool needLineBreak = false;
        foreach (var b in blocks)
            AppendBlockClamped(b, ref needLineBreak);

        rtb.Blocks.Add(para);
        return rtb;
    }

    private static void AppendInlinesToCollection(
        InlineCollection target,
        IReadOnlyList<NoteMarkdown.Inline> inlines,
        InlineStyleState style,
        YYPalette p,
        YYTintColors tc,
        Color baseFg,
        double fontSize,
        bool useHeavyBold,
        List<Microsoft.UI.Xaml.Documents.TextRange>? hlRanges,
        List<Microsoft.UI.Xaml.Documents.TextRange>? codeRanges,
        ref int charOffset)
    {
        foreach (var node in inlines)
        {
            switch (node)
            {
                case NoteMarkdown.TextInline t:
                {
                    if (string.IsNullOrEmpty(t.Value)) break;
                    var run = BuildStyledRun(t.Value, style, p, tc, baseFg, useHeavyBold, hasBackgroundHl: hlRanges is not null);
                    target.Add(run);
                    if (style.Highlight && hlRanges is not null)
                        hlRanges.Add(new Microsoft.UI.Xaml.Documents.TextRange { StartIndex = charOffset, Length = t.Value.Length });
                    charOffset += t.Value.Length;
                    break;
                }

                case NoteMarkdown.StrongInline s:
                    AppendInlinesToCollection(target, s.Children, style with { Bold = true }, p, tc, baseFg, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    break;

                case NoteMarkdown.EmphasisInline e:
                    AppendInlinesToCollection(target, e.Children, style with { Italic = true }, p, tc, baseFg, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    break;

                case NoteMarkdown.StrikeInline st:
                    AppendInlinesToCollection(target, st.Children, style with { Strike = true }, p, tc, baseFg, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    break;

                case NoteMarkdown.UnderlineInline u:
                    AppendInlinesToCollection(target, u.Children, style with { Underline = true }, p, tc, baseFg, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    break;

                case NoteMarkdown.HighlightInline h:
                    AppendInlinesToCollection(target, h.Children, style with { Highlight = true }, p, tc, baseFg, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    break;

                case NoteMarkdown.CodeSpanInline c:
                {
                    string codeText = $"\u00A0{c.Code}\u00A0";
                    var run = new Run
                    {
                        Text = codeText,
                        FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                        FontSize = Math.Max(11, fontSize - 1.2),
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    };
                    if (style.Strike) run.TextDecorations = TextDecorations.Strikethrough;
                    target.Add(run);
                    if (codeRanges is not null)
                        codeRanges.Add(new Microsoft.UI.Xaml.Documents.TextRange { StartIndex = charOffset, Length = codeText.Length });
                    charOffset += codeText.Length;
                    break;
                }

                case NoteMarkdown.LinkInline link:
                {
                    if (!style.InLink && NoteMarkdown.IsSafeLinkUri(link.Url, out var safeUri) && safeUri is not null)
                    {
                        var hl = new Hyperlink
                        {
                            Foreground = ThemeHelper.Brush(tc.Accent),
                            UnderlineStyle = UnderlineStyle.Single,
                        };
                        var uriCap = safeUri;
                        hl.Click += (_, _) => { try { _ = Launcher.LaunchUriAsync(uriCap); } catch { } };
                        AppendInlinesToCollection(hl.Inlines, link.Label, style with { Underline = false, InLink = true }, p, tc, tc.Accent, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                        target.Add(hl);
                    }
                    else
                    {
                        AppendInlinesToCollection(target, link.Label, style with { Underline = true }, p, tc, tc.Accent, fontSize, useHeavyBold, hlRanges, codeRanges, ref charOffset);
                    }
                    break;
                }

                case NoteMarkdown.ImageInline img:
                {
                    string label = string.IsNullOrWhiteSpace(img.Alt) ? "[图片]" : $"[图片: {img.Alt}]";
                    if (!style.InLink && NoteMarkdown.IsSafeLinkUri(img.Url, out var imgUri) && imgUri is not null)
                    {
                        var hl = new Hyperlink { Foreground = ThemeHelper.Brush(tc.Accent) };
                        var uriCap = imgUri;
                        hl.Click += (_, _) => { try { _ = Launcher.LaunchUriAsync(uriCap); } catch { } };
                        hl.Inlines.Add(new Run { Text = label, FontSize = Math.Max(11, fontSize - 0.8) });
                        target.Add(hl);
                    }
                    else
                    {
                        target.Add(new Run { Text = label, FontSize = Math.Max(11, fontSize - 0.8), Foreground = ThemeHelper.Brush(p.T3) });
                    }
                    charOffset += label.Length;
                    break;
                }

                case NoteMarkdown.FootnoteRefInline fn:
                {
                    string refText = $"[{fn.Label}]";
                    target.Add(new Run
                    {
                        Text = refText,
                        FontSize = Math.Max(10, fontSize - 2.0),
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    });
                    charOffset += refText.Length;
                    break;
                }

                case NoteMarkdown.SuperInline sup:
                {
                    target.Add(new Run
                    {
                        Text = sup.Value,
                        FontSize = Math.Max(9.5, fontSize - 2.5),
                    });
                    charOffset += sup.Value.Length;
                    break;
                }

                case NoteMarkdown.SubInline sub:
                {
                    target.Add(new Run
                    {
                        Text = sub.Value,
                        FontSize = Math.Max(9.5, fontSize - 2.5),
                    });
                    charOffset += sub.Value.Length;
                    break;
                }

                case NoteMarkdown.SoftBreakInline:
                    target.Add(new LineBreak());
                    charOffset += 1;
                    break;
            }
        }
    }

    private static Run BuildStyledRun(
        string text,
        InlineStyleState style,
        YYPalette p,
        YYTintColors tc,
        Color baseFg,
        bool useHeavyBold,
        bool hasBackgroundHl)
    {
        var run = new Run { Text = text };
        if (style.Bold)
            run.FontWeight = useHeavyBold ? FontWeights.Bold : FontWeights.SemiBold;
        if (style.Italic)
            run.FontStyle = FontStyle.Italic;

        var dec = TextDecorations.None;
        if (style.Strike) dec |= TextDecorations.Strikethrough;
        if (style.Underline) dec |= TextDecorations.Underline;
        if (dec != TextDecorations.None)
            run.TextDecorations = dec;

        if (style.Highlight && !hasBackgroundHl)
            run.Foreground = ThemeHelper.Brush(p.Warn);
        else if (style.Strike || style.Muted)
            run.Foreground = ThemeHelper.Brush(p.T3);
        else if (baseFg != p.T1)
            run.Foreground = ThemeHelper.Brush(baseFg);

        return run;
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

    public static MenuFlyout BuildCopyFlyout(string quote, string? note, Action<string, string> onCopy, string? bookTitle = null, uint? section = null, string? chapterTitle = null)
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
            copyBoth.Click += (_, _) => onCopy(FormatQuoteAndNote(quote, note, bookTitle, section, chapterTitle), "已复制原文与想法");
            menu.Items.Add(copyBoth);
        }
        UiTypography.ApplyFlyout(menu);
        return menu;
    }

    /// <summary>
    /// Native Windows 11 <see cref="MenuFlyout"/> for Note card「…」and right-click context menus.
    /// </summary>
    public static MenuFlyout BuildNoteMenuFlyout(
        Mark mark,
        bool dark,
        YYTint tint,
        Action onEdit,
        Action<string, string> onCopy,
        Action<MarkStyle> onChangeStyle,
        Action onShare,
        Action onClearThought,
        Action onDelete,
        string? bookTitle = null,
        Action? onJumpToBook = null,
        Action? onAdjustRange = null,
        string? chapterTitle = null,
        Action? onStartMultiSelect = null,
        FrameworkElement? styleAnchor = null,
        Func<Point?>? stylePositionProvider = null,
        FlyoutPlacementMode stylePlacement = FlyoutPlacementMode.BottomEdgeAlignedRight)
    {
        var menu = new MenuFlyout();
        bool populated = false;
        menu.Opening += (_, _) =>
        {
            if (populated) return;
            populated = true;
            var p = ThemeHelper.Palette(dark);

            var editItem = new MenuFlyoutItem { Text = L10n.T(string.IsNullOrWhiteSpace(mark.Note) ? "写想法…" : "编辑想法…") };
            editItem.Click += (_, _) => onEdit();
            menu.Items.Add(editItem);

            if (onStartMultiSelect is not null)
            {
                var multiItem = new MenuFlyoutItem { Text = L10n.T("多选…") };
                multiItem.Click += (_, _) => onStartMultiSelect();
                menu.Items.Add(multiItem);
            }

            if (onJumpToBook is not null)
            {
                var jumpItem = new MenuFlyoutItem { Text = L10n.T("跳转至原书页面") };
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
                copyBoth.Click += (_, _) => onCopy(FormatQuoteAndNote(mark.Text, mark.Note, bookTitle, mark.Section, chapterTitle), "已复制原文与想法");
                menu.Items.Add(copyBoth);
            }

            AddStylePickerMenuItem(
                menu,
                mark.Style,
                dark,
                tint,
                onChangeStyle,
                anchor: styleAnchor,
                positionProvider: stylePositionProvider,
                placement: stylePlacement);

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

            UiTypography.ApplyFlyout(menu);
        };
        return menu;
    }

    public static string MarkStyleLabel(MarkStyle style) => style switch
    {
        MarkStyle.Yellow => L10n.T("黄色"),
        MarkStyle.Blue => L10n.T("蓝色"),
        MarkStyle.Pink => L10n.T("粉色"),
        MarkStyle.Wave => L10n.T("波浪线"),
        MarkStyle.Underline => L10n.T("下划线"),
        MarkStyle.Dotted => L10n.T("点线"),
        _ => L10n.T("黄色"),
    };

    public static Color MarkStyleSwatchFill(MarkStyle style, bool dark) => style switch
    {
        MarkStyle.Yellow => dark ? Color.FromArgb(255, 222, 192, 107) : Color.FromArgb(255, 245, 214, 120),
        MarkStyle.Blue => dark ? Color.FromArgb(255, 133, 184, 212) : Color.FromArgb(255, 166, 212, 238),
        MarkStyle.Pink => dark ? Color.FromArgb(255, 217, 148, 138) : Color.FromArgb(255, 238, 172, 162),
        _ => Colors.Transparent,
    };

    /// <summary>
    /// Visual 3×2 highlight style picker Flyout matching the prototype and reader swatches:
    /// top row = 3 watercolor fill circles, bottom row = 3 editorial line glyphs (wave / underline / dotted).
    /// When <paramref name="currentStyle"/> is specified, highlights the currently active style.
    /// </summary>
    public static Flyout BuildStylePickerFlyout(
        bool dark,
        YYTint tint,
        Action<MarkStyle> onSelect,
        MarkStyle? currentStyle = null,
        string? title = null,
        FlyoutPlacementMode placement = FlyoutPlacementMode.Top)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var flyoutTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        Flyout? flyout = null;

        var root = new StackPanel
        {
            Spacing = 10,
            Width = 282,
            RequestedTheme = flyoutTheme,
        };
        root.Children.Add(new TextBlock
        {
            Text = title ?? L10n.T(currentStyle.HasValue ? "更改划线样式" : "批量更改划线样式"),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        });

        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        for (int c = 0; c < 3; c++)
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var styles = new (MarkStyle Style, int Row, int Col)[]
        {
            (MarkStyle.Yellow, 0, 0),
            (MarkStyle.Blue, 0, 1),
            (MarkStyle.Pink, 0, 2),
            (MarkStyle.Wave, 1, 0),
            (MarkStyle.Underline, 1, 1),
            (MarkStyle.Dotted, 1, 2),
        };

        foreach (var (st, r, c) in styles)
        {
            var captured = st;
            bool isCurrent = currentStyle == st;
            var content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            if (IsLineMarkStyle(st))
            {
                content.Children.Add(BuildMarkLineGlyph(st, selected: isCurrent, dark, p.T1, tc.Accent, width: 17, height: 14));
            }
            else
            {
                content.Children.Add(new Border
                {
                    Width = 12,
                    Height = 12,
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(MarkStyleSwatchFill(st, dark)),
                    BorderBrush = ThemeHelper.Brush(isCurrent
                        ? tc.Accent
                        : (dark ? Color.FromArgb(46, 255, 255, 255) : Color.FromArgb(34, 0, 0, 0))),
                    BorderThickness = new Thickness(isCurrent ? 1.25 : 0.75),
                    VerticalAlignment = VerticalAlignment.Center,
                });
            }
            content.Children.Add(new TextBlock
            {
                Text = MarkStyleLabel(st),
                FontSize = 12,
                FontWeight = isCurrent ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(isCurrent ? tc.Accent : p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });

            var btn = new Button
            {
                Content = content,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Height = 34,
                MinHeight = 34,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(isCurrent ? tc.AccentSoft : p.Bg),
                BorderBrush = ThemeHelper.Brush(isCurrent ? tc.Accent : p.Line),
                BorderThickness = new Thickness(isCurrent ? 1.5 : 1),
                UseSystemFocusVisuals = false,
            };
            AutomationProperties.SetName(btn, MarkStyleLabel(st));
            btn.Click += (_, _) =>
            {
                flyout?.Hide();
                onSelect(captured);
            };
            Grid.SetRow(btn, r);
            Grid.SetColumn(btn, c);
            grid.Children.Add(btn);
        }

        root.Children.Add(grid);
        UiTypography.ApplyTree(root);

        var presenterStyle = new Style(typeof(FlyoutPresenter));
        presenterStyle.Setters.Add(new Setter(FrameworkElement.RequestedThemeProperty, flyoutTheme));
        presenterStyle.Setters.Add(new Setter(Control.BackgroundProperty, ThemeHelper.Brush(p.Card)));
        presenterStyle.Setters.Add(new Setter(Control.BorderBrushProperty, ThemeHelper.Brush(p.Line)));
        presenterStyle.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(1)));
        presenterStyle.Setters.Add(new Setter(Control.CornerRadiusProperty, new CornerRadius(12)));
        presenterStyle.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(14, 12, 14, 14)));
        presenterStyle.Setters.Add(new Setter(FrameworkElement.MinWidthProperty, 0.0));
        presenterStyle.Setters.Add(new Setter(FrameworkElement.MinHeightProperty, 0.0));

        flyout = new Flyout
        {
            Placement = placement,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = presenterStyle,
            Content = root,
        };
        return flyout;
    }

    public static Flyout BuildBatchStylePickerFlyout(bool dark, YYTint tint, Action<MarkStyle> onSelect) =>
        BuildStylePickerFlyout(
            dark,
            tint,
            onSelect,
            currentStyle: null,
            title: L10n.T("批量更改划线样式"),
            placement: FlyoutPlacementMode.Top);

    /// <summary>
    /// Adds a unified「更改样式…」item to a <see cref="MenuFlyout"/> that opens the visual 3×2 style picker
    /// after the menu finishes closing so WinUI 3 light-dismiss layers never race.
    /// </summary>
    public static MenuFlyoutItem AddStylePickerMenuItem(
        MenuFlyout menu,
        MarkStyle currentStyle,
        bool dark,
        YYTint tint,
        Action<MarkStyle> onChangeStyle,
        FrameworkElement? anchor = null,
        Func<Point?>? positionProvider = null,
        FlyoutPlacementMode placement = FlyoutPlacementMode.BottomEdgeAlignedRight)
    {
        MarkStyle activeStyle = currentStyle;
        bool openPicker = false;
        FrameworkElement? capturedTarget = null;

        void OpenPicker(FrameworkElement target)
        {
            var pos = positionProvider?.Invoke();
            ShowStylePickerFlyoutDeferred(
                target,
                dark,
                tint,
                activeStyle,
                nextStyle =>
                {
                    activeStyle = nextStyle;
                    onChangeStyle(nextStyle);
                },
                position: pos,
                placement: placement);
        }

        var styleItem = new MenuFlyoutItem { Text = L10n.T("更改样式…") };
        styleItem.Click += (_, _) =>
        {
            capturedTarget = anchor ?? menu.Target;
            if (menu.IsOpen)
            {
                openPicker = true;
            }
            else if (capturedTarget is not null)
            {
                OpenPicker(capturedTarget);
            }
        };
        menu.Closed += (_, _) =>
        {
            if (!openPicker) return;
            openPicker = false;
            var target = capturedTarget ?? anchor;
            if (target is null) return;
            OpenPicker(target);
        };
        menu.Items.Add(styleItem);
        return styleItem;
    }

    public static void ShowStylePickerFlyoutDeferred(
        FrameworkElement target,
        bool dark,
        YYTint tint,
        MarkStyle? currentStyle,
        Action<MarkStyle> onSelect,
        Point? position = null,
        FlyoutPlacementMode placement = FlyoutPlacementMode.BottomEdgeAlignedRight,
        string? title = null)
    {
        void Open()
        {
            if (!target.IsLoaded || target.XamlRoot is null) return;
            var flyout = BuildStylePickerFlyout(dark, tint, onSelect, currentStyle, title, placement);
            try
            {
                var opts = new FlyoutShowOptions { Placement = placement };
                if (position is { } pt)
                    opts.Position = pt;
                flyout.ShowAt(target, opts);
            }
            catch
            {
                // Anchor detached before deferred Flyout could open.
            }
        }

        if (target.DispatcherQueue is { } dq)
            dq.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Open);
        else
            Open();
    }

    /// <summary>
    /// Standard centered Win11 Fluent 2 two-button confirmation dialog matching the prototype:
    /// left [取消], right destructive red [删除 (N)]. Quietly notes thought count in the subtitle when present.
    /// </summary>
    public static async Task<bool> ShowBatchDeleteConfirmAsync(
        XamlRoot? xamlRoot,
        bool dark,
        YYTint tint,
        int totalCount,
        int thoughtCount)
    {
        if (xamlRoot is null) return false;
        var p = ThemeHelper.Palette(dark);
        bool confirmed = false;
        ContentDialog? dlgRef = null;

        string title = totalCount == 1
            ? L10n.T("删除这条标注？")
            : L10n.Tr($"删除选中的 {totalCount} 条标注？", $"Delete {totalCount} selected notes?");
        string msg = thoughtCount > 0
            ? L10n.Tr($"其中包含 {thoughtCount} 条想法，删除后短时间内可撤销。", $"Includes {thoughtCount} thoughts. You can undo right after.")
            : L10n.T("删除后短时间内可撤销。");

        var root = new StackPanel { Spacing = 0 };
        var body = new StackPanel { Spacing = 8, Padding = new Thickness(24, 22, 24, 20) };
        body.Children.Add(L10n.Skip(new TextBlock
        {
            Text = title,
            FontSize = 16.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        }));
        body.Children.Add(L10n.Skip(new TextBlock
        {
            Text = msg,
            FontSize = 13,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 20,
        }));
        root.Children.Add(body);

        var footerBand = new Border
        {
            Background = ThemeHelper.Brush(dark ? Color.FromArgb(255, 25, 24, 22) : Color.FromArgb(255, 242, 239, 234)),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(24, 13, 24, 13),
        };
        var btnRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
        };

        var cancelBtn = YYChrome.MakeDialogButton("取消", () => dlgRef?.Hide(), dark, tint, kind: "secondary", height: 32, horizontalPadding: 16);
        cancelBtn.MinWidth = 76;

        var deleteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            MinWidth = 88,
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(16, 0, 16, 0),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            Background = ThemeHelper.Brush(p.Danger),
            Foreground = ThemeHelper.Brush(Colors.White),
            Content = L10n.Skip(new TextBlock
            {
                Text = L10n.Tr($"删除 ({totalCount})", $"Delete ({totalCount})"),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(Colors.White),
            }),
        };
        deleteBtn.Click += (_, _) => { confirmed = true; dlgRef?.Hide(); };

        // Prototype order: left [取消], right red [删除 (N)]
        btnRow.Children.Add(cancelBtn);
        btnRow.Children.Add(deleteBtn);
        footerBand.Child = btnRow;
        root.Children.Add(footerBand);

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, width: 396, body: root, tint: tint);
        dlgRef.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                if (ReferenceEquals(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(xamlRoot), cancelBtn))
                    return;
                confirmed = true;
                dlgRef.Hide();
                e.Handled = true;
            }
        };
        await dlgRef.ShowSafeAsync(tint);
        return confirmed;
    }

    /// <summary>
    /// Builds the in-place morphing bottom Undo / Info capsule (matching the prototype's dock-morph + shrinking progress bar).
    /// </summary>
    public static Border BuildMorphingUndoBar(
        string text,
        string? undoLabel,
        Action? onUndo,
        bool dark,
        YYTintColors tc,
        bool compact,
        double durationSeconds = 6.5)
    {
        var p = ThemeHelper.Palette(dark);
        var host = new Grid();

        var contentGrid = new Grid
        {
            ColumnSpacing = 12,
            Padding = compact ? new Thickness(12, 9, 10, 10) : new Thickness(16, 9, 12, 10),
        };
        contentGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        contentGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var label = L10n.Skip(new TextBlock
        {
            Text = text,
            FontSize = compact ? 11.5 : 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 1,
        });
        contentGrid.Children.Add(label);

        if (onUndo is not null)
        {
            var undoBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                Height = compact ? 24 : 26,
                MinHeight = compact ? 24 : 26,
                Padding = new Thickness(compact ? 9 : 11, 0, compact ? 9 : 11, 0),
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                Background = ThemeHelper.Brush(dark ? Color.FromArgb(14, 255, 255, 255) : Color.FromArgb(200, 255, 255, 255)),
                BorderBrush = ThemeHelper.Brush(tc.Edge),
                Foreground = ThemeHelper.Brush(tc.Accent),
                Content = L10n.Skip(new TextBlock
                {
                    Text = undoLabel ?? L10n.T("撤销"),
                    FontSize = compact ? 11 : 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                }),
            };
            undoBtn.Click += (_, _) => onUndo();
            Grid.SetColumn(undoBtn, 1);
            contentGrid.Children.Add(undoBtn);
        }

        host.Children.Add(contentGrid);

        if (onUndo is not null)
        {
            var scale = new ScaleTransform { ScaleX = 1.0, ScaleY = 1.0 };
            var progressLine = new Border
            {
                Height = 2.5,
                Background = ThemeHelper.Brush(tc.Accent),
                VerticalAlignment = VerticalAlignment.Bottom,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                RenderTransformOrigin = new Point(0, 0.5),
                RenderTransform = scale,
                IsHitTestVisible = false,
            };
            progressLine.Loaded += (_, _) =>
            {
                var anim = new DoubleAnimation
                {
                    From = 1.0,
                    To = 0.0,
                    Duration = new Duration(System.TimeSpan.FromSeconds(durationSeconds)),
                    EnableDependentAnimation = true,
                };
                Storyboard.SetTarget(anim, scale);
                Storyboard.SetTargetProperty(anim, "ScaleX");
                var sb = new Storyboard();
                sb.Children.Add(anim);
                sb.Begin();
            };
            host.Children.Add(progressLine);
        }

        var border = new Border
        {
            CornerRadius = compact ? new CornerRadius(0) : new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = compact ? new Thickness(0, 1, 0, 0) : new Thickness(1),
            Child = host,
        };
        if (!compact)
        {
            border.Shadow = new ThemeShadow();
            border.Translation = new Vector3(0, 0, 24);
        }
        UiTypography.ApplyTree(border);
        return border;
    }

    public static FrameworkElement BuildSelectionIndicator(bool selected, bool? indeterminate, YYPalette p, YYTintColors tc)
    {
        bool filled = selected || indeterminate == true;
        var box = new Border
        {
            Width = 17,
            Height = 17,
            CornerRadius = new CornerRadius(5),
            Background = ThemeHelper.Brush(filled ? tc.Accent : Colors.Transparent),
            BorderBrush = ThemeHelper.Brush(filled ? tc.Accent : p.T3),
            BorderThickness = new Thickness(filled ? 0 : 1.4),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        if (indeterminate == true)
        {
            box.Child = new Border
            {
                Width = 8,
                Height = 1.8,
                CornerRadius = new CornerRadius(0.9),
                Background = ThemeHelper.Brush(Colors.White),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
        }
        else if (selected)
        {
            box.Child = YYIcons.Make("checkmark", 10, ThemeHelper.Brush(Colors.White));
        }
        return box;
    }

    public sealed record ThoughtEditorResult(bool Saved, string? Note, MarkStyle Style);

    /// <summary>
    /// Shared Windows 11 Fluent 2 spacious Thought Writing dialog using <see cref="YYChrome.CreateFluentDialog"/>
    /// (716px calm writing canvas, 10px overlay radius, recessed Fluent command footer, Ctrl+Enter to save).
    /// </summary>
    public static async Task<ThoughtEditorResult> ShowThoughtEditorDialogAsync(
        XamlRoot xamlRoot,
        bool dark,
        YYTint tint,
        string quote,
        string? initialNote,
        MarkStyle initialStyle,
        string? subtitle = null,
        bool allowStyleSwitch = false,
        Action<MarkStyle>? onStyleChangedLive = null,
        Action<string, string>? onCopyText = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var clearBrush = new SolidColorBrush(Colors.Transparent);

        string origNote = YYChrome.NormalizeNewlines(initialNote);
        bool committed = false;
        bool quoteCollapsed = false;
        bool allowDiscard = false;
        MarkStyle activeStyle = initialStyle;
        ContentDialog dlg = null!;
        TextBox noteBox = null!;
        Border unsavedBar = null!;
        bool IsDirty() => YYChrome.GetNormalizedText(noteBox).Trim() != origNote.Trim();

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
            Text = L10n.T(string.IsNullOrWhiteSpace(origNote) ? "写想法" : "编辑想法"),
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
                MaxWidth = 340,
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

        var headerGrid = new Grid { Height = 50, Padding = new Thickness(24, 0, 14, 0), ColumnSpacing = 8 };
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        headerGrid.Children.Add(headerLeft);
        Grid.SetColumn(closeBtn, 1);
        headerGrid.Children.Add(closeBtn);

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
            int lines = quoteCollapsed ? 1 : 4;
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

        // 3. Writing Area (spacious borderless calm paper writing canvas directly by default)
        // AcceptsReturn MUST be set before Text; otherwise WinUI 3 truncates everything after the first newline.
        noteBox = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Text = origNote,
            PlaceholderText = L10n.T("写下你的想法，支持分段、列表与 Markdown…"),
            MinHeight = 320,
            MaxHeight = 420,
            FontSize = 15,
            Padding = new Thickness(0, 2, 0, 2),
        };
        YYChrome.StripTextBoxChrome(noteBox);
        ScrollViewer.SetVerticalScrollBarVisibility(noteBox, ScrollBarVisibility.Auto);

        bool imeComposing = false;
        noteBox.TextCompositionStarted += (_, _) => imeComposing = true;
        noteBox.TextCompositionEnded += (_, _) => imeComposing = false;
        noteBox.PreviewKeyDown += (_, e) =>
        {
            if (imeComposing) return;
            bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
            bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
            bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
            if (ctrl || alt) return;

            if (e.Key == VirtualKey.Enter && !shift)
            {
                string raw = noteBox.Text ?? "";
                string nl = raw.Contains('\n') && !raw.Contains('\r') ? "\n" : "\r";
                if (NoteMarkdown.TryHandleEditorEnter(raw, noteBox.SelectionStart, noteBox.SelectionLength, nl) is { } res)
                {
                    noteBox.Text = res.Text;
                    noteBox.SelectionStart = res.SelectionStart;
                    noteBox.SelectionLength = res.SelectionLength;
                    e.Handled = true;
                }
            }
            else if (e.Key == VirtualKey.Tab)
            {
                string raw = noteBox.Text ?? "";
                if (NoteMarkdown.TryHandleEditorTab(raw, noteBox.SelectionStart, noteBox.SelectionLength, shift) is { } res)
                {
                    noteBox.Text = res.Text;
                    noteBox.SelectionStart = res.SelectionStart;
                    noteBox.SelectionLength = res.SelectionLength;
                    e.Handled = true;
                }
            }
        };

        var writingBoxBorder = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(RulesStudioChrome.ContentBg(dark)),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(16, 14, 16, 14),
            Child = noteBox,
        };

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

        var bodyStack = new StackPanel { Spacing = 12, Padding = new Thickness(32, 16, 32, 16) };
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
            var cur = YYChrome.GetNormalizedText(noteBox).Trim();
            if (cur.Length == 0 || onCopyText is null) return;
            onCopyText(cur, L10n.T($"已复制想法（{cur.Length} 字）"));
            SetCopyNoteVisual(true);
            _ = Task.Delay(1400).ContinueWith(_ => copyNoteBtn.DispatcherQueue?.TryEnqueue(() => SetCopyNoteVisual(false)));
        };

        var voiceNoteBtn = Speech.OfflineVoiceControls.CreateMicButton(
            App.CurrentApp?.Library,
            "auto",
            dark,
            spoken =>
            {
                string cur = YYChrome.GetNormalizedText(noteBox);
                noteBox.Text = string.IsNullOrWhiteSpace(cur)
                    ? spoken
                    : (cur.EndsWith('\n') || cur.EndsWith(' ') ? cur + spoken : $"{cur} {spoken}");
                noteBox.SelectionStart = noteBox.Text.Length;
            },
            size: 26);

        var countText = new TextBlock
        {
            Text = L10n.T($"{origNote.Length} 字"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        leftBar.Children.Add(copyNoteBtn);
        leftBar.Children.Add(voiceNoteBtn);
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

        var rootStack = new StackPanel { Spacing = 0, Width = 716 };
        rootStack.Children.Add(headerGrid);
        rootStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        rootStack.Children.Add(bodyStack);
        rootStack.Children.Add(footerBand);

        noteBox.TextChanged += (_, _) =>
        {
            string curNorm = YYChrome.GetNormalizedText(noteBox);
            countText.Text = L10n.T($"{curNorm.Length} 字");
            copyNoteBtn.Visibility = (onCopyText is not null && !string.IsNullOrWhiteSpace(curNorm))
                ? Visibility.Visible
                : Visibility.Collapsed;
            unsavedTag.Visibility = IsDirty() ? Visibility.Visible : Visibility.Collapsed;
            if (unsavedBar.Visibility == Visibility.Visible) unsavedBar.Visibility = Visibility.Collapsed;
        };

        dlg = YYChrome.CreateFluentDialog(xamlRoot, dark, width: 716, body: rootStack, maxHeight: 760, tint: tint, handleEscape: false);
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
        string trimmed = YYChrome.GetNormalizedText(noteBox).Trim();
        return new ThoughtEditorResult(true, trimmed.Length == 0 ? null : trimmed, activeStyle);
    }
}
