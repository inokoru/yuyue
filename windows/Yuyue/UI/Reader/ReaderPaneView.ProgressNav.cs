using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    private readonly record struct NavigableChapter(
        int Index,
        int TocIndex,
        string Title,
        uint Section,
        string? Anchor,
        int Sentence,
        double StartFraction,
        double EndFraction);

    // Lightweight TOC header progress refs updated in-place (never rebuilds _tocListStack)
    private Action<double, double?>? _tocProgressRefresh;
    private TextBlock? _tocProgressReadoutText;
    private TextBlock? _tocProgressPageText;
    private Border? _tocScrubPill;
    private TextBlock? _tocScrubTitleText;
    private TextBlock? _tocScrubStatText;
    private double? _tocScrubbingFraction;

    // Scrolled-mode pure native right-edge hairline scrubber state (Option 3)
    private bool _edgeScrubAwake;
    private bool _edgeScrubHovered;
    private bool _edgeScrubDragging;
    private double? _edgeScrubFraction;
    private double _edgeScrubGrabOffsetY;
    private double _lastObservedEdgeFraction = -1;
    private DispatcherTimer? _edgeScrubHideTimer;

    // MARK: - Unit-Weighted Progress Math & Chapter Resolution

    private double CalculateCurrentBookFraction()
    {
        if (_detail is null) return 0;
        if (_settings?.Mode == LayoutMode.Scrolled && _currentSection < _detail.Sections.Length)
        {
            var cur = _detail.Sections[_currentSection];
            if (cur.Linear && cur.Kind == SectionKind.Text && cur.Sentences > 0)
            {
                int estSent = Math.Clamp(
                    (int)Math.Round(Math.Clamp(_scrollProgress, 0.0, 1.0) * cur.Sentences),
                    0,
                    (int)cur.Sentences);
                return CalculateBookFraction(_currentSection, estSent);
            }
        }
        return CalculateBookFraction(_currentSection, CurrentReadingSentence());
    }

    private int TotalEstimatedBookPages()
    {
        if (_detail is null) return 1;
        double totalUnits = 0;
        for (int i = 0; i < _detail.Sections.Length; i++)
        {
            var s = _detail.Sections[i];
            if (s.Linear && s.Kind == SectionKind.Text)
                totalUnits += s.Units;
        }
        double? perPage = null;
        if (_currentSection < _detail.Sections.Length)
        {
            var cur = _detail.Sections[_currentSection];
            int pc = Math.Max(1, _layout?.PageCount ?? 1);
            if (cur.Units > 0 && _settings?.Mode != LayoutMode.Scrolled)
                perPage = (double)cur.Units / pc;
        }
        return ReaderProgressNavigation.TotalEstimatedPages(totalUnits, perPage);
    }

    private int CurrentEstimatedBookPage(double? fractionOverride = null)
    {
        double f = fractionOverride ?? CalculateCurrentBookFraction();
        return ReaderProgressNavigation.EstimatedPage(f, TotalEstimatedBookPages());
    }

    private List<NavigableChapter> BuildNavigableChapters()
    {
        var list = new List<NavigableChapter>();
        if (_detail is null) return list;

        var items = _detail.Toc;
        if (items.Length == 0)
        {
            var textSections = new List<uint>();
            for (uint i = 0; i < _detail.Sections.Length; i++)
            {
                var s = _detail.Sections[i];
                if (s.Linear && s.Kind == SectionKind.Text) textSections.Add(i);
            }
            if (textSections.Count == 0)
            {
                for (uint i = 0; i < _detail.Sections.Length; i++) textSections.Add(i);
            }
            for (int idx = 0; idx < textSections.Count; idx++)
            {
                uint sec = textSections[idx];
                string title = _detail.Sections[sec].Title ?? L10n.Tr($"第 {sec + 1} 节", $"Section {sec + 1}");
                double start = CalculateBookFraction(sec, 0);
                double end = idx + 1 < textSections.Count
                    ? Math.Max(start, CalculateBookFraction(textSections[idx + 1], 0))
                    : 1.0;
                list.Add(new NavigableChapter(idx, -1, title, sec, null, 0, start, end));
            }
            return list;
        }

        // Filter out pure boilerplate TOC entries when main chapters exist
        var raw = new List<(int TocIndex, TocItem Item, bool IsBoilerplate)>(items.Length);
        for (int i = 0; i < items.Length; i++)
        {
            var item = items[i];
            int start = (int)item.Section;
            int end = _detail.Sections.Length;
            for (int j = i + 1; j < items.Length; j++)
            {
                if (items[j].Section > item.Section) { end = (int)items[j].Section; break; }
            }
            bool anySection = false;
            bool allBoilerplate = true;
            for (int s = start; s < Math.Max(start + 1, end) && s < _detail.Sections.Length; s++)
            {
                anySection = true;
                if (_detail.Sections[s].Kind != SectionKind.Boilerplate)
                {
                    allBoilerplate = false;
                    break;
                }
            }
            raw.Add((i, item, anySection && allBoilerplate));
        }

        var filtered = raw.Where(x => !x.IsBoilerplate).ToList();
        if (filtered.Count == 0) filtered = raw;

        for (int idx = 0; idx < filtered.Count; idx++)
        {
            var (tocIdx, item, _) = filtered[idx];
            int sent = item.Sentence is uint sv ? (int)sv : 0;
            double start = CalculateBookFraction(item.Section, sent);
            double end = idx + 1 < filtered.Count
                ? Math.Max(
                    start,
                    CalculateBookFraction(
                        filtered[idx + 1].Item.Section,
                        filtered[idx + 1].Item.Sentence is uint nsv ? (int)nsv : 0))
                : 1.0;
            list.Add(new NavigableChapter(idx, tocIdx, item.Title, item.Section, item.Anchor, sent, start, end));
        }
        return list;
    }

    private IReadOnlyList<ProgressSegment> BuildProgressSegments(IReadOnlyList<NavigableChapter>? chapters = null)
    {
        chapters ??= BuildNavigableChapters();
        var spans = new List<ReaderProgressNavigation.ChapterSpan>(chapters.Count);
        for (int i = 0; i < chapters.Count; i++)
        {
            var c = chapters[i];
            spans.Add(new ReaderProgressNavigation.ChapterSpan(c.Index, c.Title, c.StartFraction, c.EndFraction));
        }
        return ReaderProgressNavigation.BuildSegments(spans);
    }

    private NavigableChapter? ChapterAtFraction(double rawFraction, IReadOnlyList<NavigableChapter>? chapters = null)
    {
        chapters ??= BuildNavigableChapters();
        if (chapters.Count == 0) return null;
        double f = Math.Clamp(rawFraction, 0.0, 1.0);
        NavigableChapter best = chapters[0];
        for (int i = 0; i < chapters.Count; i++)
        {
            if (chapters[i].StartFraction <= f + 0.0005)
                best = chapters[i];
            else
                break;
        }
        return best;
    }

    private double? ReturnOriginFraction() =>
        _returnFrom is var (sec, sent) ? CalculateBookFraction(sec, sent) : null;

    private ProgressReturnDirection CurrentReturnDirection()
    {
        double? origin = ReturnOriginFraction();
        if (origin is null) return ProgressReturnDirection.Up;
        return ReaderProgressNavigation.ReturnDirection(origin.Value, CalculateCurrentBookFraction());
    }

    // MARK: - Unified Seeking & Chapter Stepping

    private void SeekToFraction(double rawFraction)
    {
        if (_disposed || _detail is null) return;
        var spans = new List<ReaderProgressNavigation.SectionSpan>(_detail.Sections.Length);
        for (uint i = 0; i < _detail.Sections.Length; i++)
        {
            var s = _detail.Sections[i];
            spans.Add(new ReaderProgressNavigation.SectionSpan(
                i,
                s.Units,
                s.Sentences,
                s.Linear && s.Kind == SectionKind.Text));
        }
        var target = ReaderProgressNavigation.ResolvePosition(rawFraction, spans);
        if (target is null) return;

        PushHistoryPoint();
        RecordReturnOrigin();
        _pinnedTocIndex = null;
        _pendingPinnedTocIndex = null;
        _pinnedTocOrigin = null;

        if (_audio?.IsPlaying == true)
        {
            _autoTurnTargetPage = null;
            _ttsFollowPage = false;
        }

        if (_settings?.Mode == LayoutMode.Scrolled && target.Value.Section < _detail.Sections.Length)
        {
            uint totalSents = _detail.Sections[target.Value.Section].Sentences;
            _scrollProgress = totalSents > 1
                ? Math.Clamp((double)target.Value.Sentence / (totalSents - 1), 0.0, 1.0)
                : 0.0;
        }

        JumpTo(target.Value.Section, target.Value.Sentence, recordHistory: false);
        UpdateHeaderAndStatus();
        UpdateTocCurrentHighlight();
    }

    private void StepNavigableChapter(bool forward)
    {
        if (_disposed || _detail is null) return;
        var chapters = BuildNavigableChapters();
        if (chapters.Count == 0)
        {
            RecordReturnOrigin();
            if (forward) MoveToNextSection();
            else MoveToPreviousSection(joinAtEnd: false);
            return;
        }

        int curTocIdx = ResolveCurrentTocIndex();
        int curIdx = -1;
        if (curTocIdx >= 0)
            curIdx = chapters.FindIndex(c => c.TocIndex == curTocIdx);
        if (curIdx < 0)
        {
            for (int i = 0; i < chapters.Count; i++)
            {
                if (chapters[i].Section <= _currentSection) curIdx = i;
                else break;
            }
        }
        curIdx = Math.Max(0, curIdx);

        double curFrac = CalculateCurrentBookFraction();
        var curChap = chapters[curIdx];
        double chapSpan = Math.Max(0.0001, curChap.EndFraction - curChap.StartFraction);
        double withinChap = Math.Clamp((curFrac - curChap.StartFraction) / chapSpan, 0.0, 1.0);

        int targetIdx = (!forward && withinChap > 0.08)
            ? curIdx
            : Math.Clamp(curIdx + (forward ? 1 : -1), 0, chapters.Count - 1);

        if (targetIdx == curIdx && (forward || withinChap <= 0.08)) return;
        var target = chapters[targetIdx];

        PushHistoryPoint();
        RecordReturnOrigin();
        if (target.TocIndex >= 0)
        {
            _pinnedTocIndex = target.TocIndex;
            _pendingPinnedTocIndex = target.TocIndex;
            _pinnedTocOrigin = null;
            UpdateTocCurrentHighlight();
        }
        _ = JumpToTocAsync(target.Section, target.Anchor);
    }

    private void ApplyJumpResolution(ProgressJumpResolution resolution, IReadOnlyList<NavigableChapter> chapters)
    {
        switch (resolution.Kind)
        {
            case ProgressJumpResolutionKind.Page:
            case ProgressJumpResolutionKind.Percent:
                SeekToFraction(resolution.Fraction);
                break;
            case ProgressJumpResolutionKind.Chapter:
                if (resolution.Value >= 0 && resolution.Value < chapters.Count)
                {
                    var ch = chapters[resolution.Value];
                    PushHistoryPoint();
                    RecordReturnOrigin();
                    if (ch.TocIndex >= 0)
                    {
                        _pinnedTocIndex = ch.TocIndex;
                        _pendingPinnedTocIndex = ch.TocIndex;
                        _pinnedTocOrigin = null;
                        UpdateTocCurrentHighlight();
                    }
                    _ = JumpToTocAsync(ch.Section, ch.Anchor);
                }
                break;
        }
    }

    // MARK: - Directional Return Pill UI

    private void UpdateReturnPillUI()
    {
        if (_disposed) return;
        if (_returnFrom is not var (sec, sent))
        {
            ReturnPillHost.Visibility = Visibility.Collapsed;
            return;
        }

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings?.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color bg = CurrentPaperChrome?.PaperBg ?? ThemeHelper.Palette(dark).Card;
        Color ink1 = CurrentPaperChrome?.Ink1 ?? ThemeHelper.Palette(dark).T1;
        Color ink2 = CurrentPaperChrome?.Ink2 ?? ThemeHelper.Palette(dark).T2;
        Color line = CurrentPaperChrome?.Line ?? ThemeHelper.Palette(dark).Line;
        var accentBrush = ThemeHelper.Brush(eink ? ink1 : tc.Accent);

        double originFrac = CalculateBookFraction(sec, sent);
        int estPage = ReaderProgressNavigation.EstimatedPage(originFrac, TotalEstimatedBookPages());
        var dir = CurrentReturnDirection();

        ReturnPillArrow.Content = YYIcons.Make(
            dir == ProgressReturnDirection.Up ? "arrow-up" : "arrow-down-plain",
            12.5,
            accentBrush);
        ReturnPillText.Text = estPage > 0
            ? L10n.Tr($"回到第 {estPage} 页", $"Back to p. {estPage}")
            : L10n.Tr("回到原处", "Back to origin");
        L10n.Skip(ReturnPillText);
        ReturnPillText.Foreground = ThemeHelper.Brush(ink1);
        ReturnPillSep.Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)36 : (byte)32, ink1.R, ink1.G, ink1.B));
        ReturnPillDismissBtn.Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(ink2));
        ReturnPillHost.Background = ThemeHelper.Brush(
            eink ? bg : Color.FromArgb(dark ? (byte)242 : (byte)246, bg.R, bg.G, bg.B));
        ReturnPillHost.BorderBrush = ThemeHelper.Brush(
            eink ? ink1 : (dark ? Color.FromArgb(44, 255, 255, 255) : line));
        ReturnPillHost.Visibility = Visibility.Visible;
    }

    private void ReturnPillDismiss_Click(object sender, RoutedEventArgs e)
    {
        _returnFrom = null;
        _returnTurnsRemaining = 0;
        ReturnPillHost.Visibility = Visibility.Collapsed;
        UpdateTocProgressHeader();
    }

    private void TopTitleBtn_Click(object sender, RoutedEventArgs e)
    {
        ShowJumpProgressFlyout(TopTitleBtn, FlyoutPlacementMode.Bottom, initialEditing: false);
    }

    // MARK: - Reusable Micro-Gapped Segmented Progress Bar (TOC Header & Jump Flyout)

    private (Grid Host, Action<double, double?> Refresh) BuildSegmentedProgressBar(
        IReadOnlyList<ProgressSegment> segments,
        double initialFraction,
        double? initialOriginFraction,
        Color accentColor,
        Color trackColor,
        Color surfaceColor,
        Action<double?>? onScrubbingChanged,
        Action<double> onCommit)
    {
        double currentFraction = Math.Clamp(initialFraction, 0.0, 1.0);
        double? currentOrigin = initialOriginFraction;
        double? draggingFraction = null;
        double? hoveredFraction = null;
        bool pointerCaptured = false;

        double totalWeight = 0;
        for (int i = 0; i < segments.Count; i++) totalWeight += Math.Max(0.015, segments[i].Weight);
        if (totalWeight <= 0) totalWeight = 1.0;

        var host = new Grid
        {
            Height = 24,
            Background = new SolidColorBrush(Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetName(host, L10n.Tr("全书阅读进度", "Book reading progress"));

        var segGrid = new Grid
        {
            ColumnSpacing = segments.Count > 1 ? 2.5 : 0,
            VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false,
        };

        var trackBorders = new List<Border>(segments.Count);
        var fillBorders = new List<Border>(segments.Count);
        var accentBrush = ThemeHelper.Brush(accentColor);
        var hotTrackBrush = ThemeHelper.Brush(Color.FromArgb(62, accentColor.R, accentColor.G, accentColor.B));
        var idleTrackBrush = ThemeHelper.Brush(trackColor);

        for (int i = 0; i < segments.Count; i++)
        {
            double w = Math.Max(0.015, segments[i].Weight);
            segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(w, GridUnitType.Star) });

            var fill = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Stretch,
                Background = accentBrush,
                CornerRadius = new CornerRadius(4.5),
                Width = 0,
            };
            var track = new Border
            {
                Height = 4,
                CornerRadius = new CornerRadius(4.5),
                Background = idleTrackBrush,
                VerticalAlignment = VerticalAlignment.Center,
                Child = fill,
            };
            Grid.SetColumn(track, i);
            segGrid.Children.Add(track);
            trackBorders.Add(track);
            fillBorders.Add(fill);
        }
        host.Children.Add(segGrid);

        // Hollow origin anchor ring when returnTo is active
        var originDot = new Ellipse
        {
            Width = 8,
            Height = 8,
            Fill = ThemeHelper.Brush(surfaceColor),
            Stroke = accentBrush,
            StrokeThickness = 2,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false,
        };
        var originTranslate = new TranslateTransform();
        originDot.RenderTransform = originTranslate;
        host.Children.Add(originDot);

        int SegmentIndexAt(double f)
        {
            for (int i = 0; i < segments.Count; i++)
            {
                if (f >= segments[i].StartFraction && f <= segments[i].EndFraction) return i;
            }
            return segments.Count - 1;
        }

        void Render()
        {
            double activeFrac = draggingFraction ?? currentFraction;
            int? hotIdx = draggingFraction is double d
                ? SegmentIndexAt(d)
                : (hoveredFraction is double h ? SegmentIndexAt(h) : null);
            bool engaged = draggingFraction is not null || hoveredFraction is not null;

            double hostWidth = host.ActualWidth;
            double gapTotal = segments.Count > 1 ? 2.5 * (segments.Count - 1) : 0;
            double usable = Math.Max(1.0, hostWidth - gapTotal);

            for (int i = 0; i < segments.Count; i++)
            {
                bool isHot = hotIdx == i;
                double barH = isHot ? 9.0 : (engaged ? 5.5 : 4.0);
                trackBorders[i].Height = barH;
                trackBorders[i].CornerRadius = new CornerRadius(barH / 2.0);
                trackBorders[i].Background = isHot ? hotTrackBrush : idleTrackBrush;

                double segW = Math.Max(2.0, usable * (Math.Max(0.015, segments[i].Weight) / totalWeight));
                double ratio = segments[i].FillRatio(activeFrac);
                fillBorders[i].Width = hostWidth > 0 ? Math.Round(segW * ratio, 1) : 0;
                fillBorders[i].CornerRadius = new CornerRadius(barH / 2.0);
            }

            if (currentOrigin is double orig && Math.Abs(orig - activeFrac) > 0.015 && hostWidth > 8)
            {
                originDot.Visibility = Visibility.Visible;
                originTranslate.X = Math.Clamp(hostWidth * orig - 4.0, 0.0, hostWidth - 8.0);
            }
            else
            {
                originDot.Visibility = Visibility.Collapsed;
            }
        }

        double PointerToFraction(PointerRoutedEventArgs e)
        {
            double w = Math.Max(1.0, host.ActualWidth);
            double x = e.GetCurrentPoint(host).Position.X;
            return Math.Clamp(x / w, 0.0, 1.0);
        }

        host.SizeChanged += (_, _) => Render();
        host.PointerEntered += (_, e) =>
        {
            if (!pointerCaptured)
            {
                hoveredFraction = PointerToFraction(e);
                Render();
            }
        };
        host.PointerMoved += (_, e) =>
        {
            double f = PointerToFraction(e);
            if (pointerCaptured)
            {
                draggingFraction = f;
                Render();
                onScrubbingChanged?.Invoke(f);
            }
            else
            {
                hoveredFraction = f;
                Render();
            }
        };
        host.PointerExited += (_, _) =>
        {
            if (!pointerCaptured)
            {
                hoveredFraction = null;
                Render();
            }
        };
        host.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(host).Properties.IsLeftButtonPressed) return;
            pointerCaptured = host.CapturePointer(e.Pointer);
            double f = PointerToFraction(e);
            draggingFraction = f;
            Render();
            onScrubbingChanged?.Invoke(f);
            e.Handled = true;
        };
        host.PointerReleased += (_, e) =>
        {
            if (!pointerCaptured) return;
            double f = PointerToFraction(e);
            pointerCaptured = false;
            try { host.ReleasePointerCapture(e.Pointer); } catch { }
            draggingFraction = null;
            currentFraction = f;
            Render();
            onScrubbingChanged?.Invoke(null);
            onCommit(f);
            e.Handled = true;
        };
        host.PointerCaptureLost += (_, _) =>
        {
            if (!pointerCaptured) return;
            pointerCaptured = false;
            draggingFraction = null;
            Render();
            onScrubbingChanged?.Invoke(null);
        };

        void Refresh(double newFraction, double? newOrigin)
        {
            currentFraction = Math.Clamp(newFraction, 0.0, 1.0);
            currentOrigin = newOrigin;
            Render();
        }

        return (host, Refresh);
    }

    // MARK: - Minimal 3-Row Progress Jump Flyout

    private void ShowJumpProgressFlyout(FrameworkElement anchor, FlyoutPlacementMode placement, bool initialEditing = false)
    {
        if (_disposed || _detail is null || _settings is null) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color accentCol = eink ? p.T1 : tc.Accent;
        Color trackCol = Color.FromArgb(dark ? (byte)36 : (byte)28, p.T1.R, p.T1.G, p.T1.B);

        var chapters = BuildNavigableChapters();
        var segments = BuildProgressSegments(chapters);
        int totalPages = TotalEstimatedBookPages();
        double bookFrac = CalculateCurrentBookFraction();
        double? scrubbingFrac = null;
        bool editing = initialEditing;
        ProgressJumpUnit unit = ProgressJumpUnit.Page;
        Flyout? flyoutRef = null;

        var root = new StackPanel
        {
            Spacing = 9,
            Width = 316,
            Padding = new Thickness(15, 13, 15, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);

        // Row 1: Chapter title (left) + live page/percent readout or parse preview (right)
        var header = new Grid { ColumnSpacing = 10 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var chapTb = L10n.Skip(new TextBlock
        {
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(chapTb, 0);
        header.Children.Add(chapTb);

        var statTb = L10n.Skip(new TextBlock
        {
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(statTb, 1);
        header.Children.Add(statTb);
        root.Children.Add(header);

        // Row 3 widgets declared before wiring updates
        var actionHost = new Grid { Height = 34 };

        // Nav row: ‹ 上一章 | 跳至 X 页 · Y% | 下一章 ›
        var navRow = new Grid { ColumnSpacing = 6 };
        navRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        navRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        navRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var prevChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(10),
            Content = MakeChapterStepLabel(L10n.Tr("上一章", "Prev"), leadingChevron: true, ThemeHelper.Brush(p.T2)),
        };
        Grid.SetColumn(prevChapBtn, 0);
        navRow.Children.Add(prevChapBtn);

        var jumpPillLabel = L10n.Skip(new TextBlock
        {
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var jumpPillContent = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        jumpPillContent.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr("跳至", "Go to"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        }));
        jumpPillContent.Children.Add(jumpPillLabel);

        var jumpPillBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            MinHeight = 32,
            CornerRadius = new CornerRadius(16),
            Padding = new Thickness(10, 0, 10, 0),
            Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)22 : (byte)13, p.T1.R, p.T1.G, p.T1.B)),
            BorderBrush = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)28 : (byte)18, p.T1.R, p.T1.G, p.T1.B)),
            BorderThickness = new Thickness(1),
            Content = jumpPillContent,
            UseSystemFocusVisuals = false,
        };
        Grid.SetColumn(jumpPillBtn, 1);
        navRow.Children.Add(jumpPillBtn);

        var nextChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(10),
            Content = MakeChapterStepLabel(L10n.Tr("下一章", "Next"), leadingChevron: false, ThemeHelper.Brush(p.T2)),
        };
        Grid.SetColumn(nextChapBtn, 2);
        navRow.Children.Add(nextChapBtn);

        // Edit row: borderless pill input + 页/% chips + circular accent submit + cancel
        var editShell = new Border
        {
            Height = 34,
            CornerRadius = new CornerRadius(17),
            Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)22 : (byte)13, p.T1.R, p.T1.G, p.T1.B)),
            BorderBrush = ThemeHelper.Brush(Color.FromArgb(120, accentCol.R, accentCol.G, accentCol.B)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(11, 0, 4, 0),
            Visibility = Visibility.Collapsed,
        };
        var editGrid = new Grid { ColumnSpacing = 5 };
        editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var inputBox = new TextBox
        {
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            FontSize = 12.5,
            Padding = new Thickness(0, 4, 0, 4),
            MinHeight = 26,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeHelper.Brush(p.T1),
        };
        Grid.SetColumn(inputBox, 0);
        editGrid.Children.Add(inputBox);

        var unitSwitch = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
            Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)26 : (byte)16, p.T1.R, p.T1.G, p.T1.B)),
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(2),
        };
        var pageUnitBtn = new Button
        {
            Content = L10n.Tr("页", "p"),
            FontSize = 11,
            Height = 22,
            MinHeight = 22,
            MinWidth = 0,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(11),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
        };
        var pctUnitBtn = new Button
        {
            Content = "%",
            FontSize = 11,
            Height = 22,
            MinHeight = 22,
            MinWidth = 0,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(11),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
        };
        unitSwitch.Children.Add(pageUnitBtn);
        unitSwitch.Children.Add(pctUnitBtn);
        Grid.SetColumn(unitSwitch, 1);
        editGrid.Children.Add(unitSwitch);

        double lum = 0.2126 * accentCol.R + 0.7152 * accentCol.G + 0.0722 * accentCol.B;
        Color onAccent = lum > 175 ? Color.FromArgb(255, 11, 17, 23) : Colors.White;
        var submitBtn = new Button
        {
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(13),
            BorderThickness = new Thickness(0),
            Background = ThemeHelper.Brush(accentCol),
            Content = YYIcons.Make("arrow-right", 11.5, ThemeHelper.Brush(onAccent)),
            Opacity = 0.30,
            IsEnabled = false,
            UseSystemFocusVisuals = false,
        };
        AutomationProperties.SetName(submitBtn, L10n.Tr("前往", "Go"));
        Grid.SetColumn(submitBtn, 2);
        editGrid.Children.Add(submitBtn);

        var cancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Width = 24,
            Height = 24,
            MinWidth = 24,
            MinHeight = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(12),
            Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(p.T2)),
        };
        AutomationProperties.SetName(cancelBtn, L10n.Tr("取消", "Cancel"));
        Grid.SetColumn(cancelBtn, 3);
        editGrid.Children.Add(cancelBtn);

        editShell.Child = editGrid;
        actionHost.Children.Add(navRow);
        actionHost.Children.Add(editShell);

        Action<double, double?>? segRefresh = null;

        void RefreshView()
        {
            double activeFrac = scrubbingFrac ?? bookFrac;
            int activePage = ReaderProgressNavigation.EstimatedPage(activeFrac, totalPages);
            int activePct = (int)Math.Round(activeFrac * 100.0);
            string baseTitle = scrubbingFrac is double sf
                ? (ChapterAtFraction(sf, chapters)?.Title ?? ResolveCurrentChapterTitle())
                : ResolveCurrentChapterTitle();

            jumpPillLabel.Text = L10n.Tr($"{activePage} 页 · {activePct}%", $"p. {activePage} · {activePct}%");

            bool onPage = unit == ProgressJumpUnit.Page;
            pageUnitBtn.Background = onPage ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent);
            pageUnitBtn.Foreground = ThemeHelper.Brush(onPage ? p.T1 : p.T2);
            pageUnitBtn.FontWeight = onPage ? FontWeights.SemiBold : FontWeights.Normal;
            pctUnitBtn.Background = !onPage ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent);
            pctUnitBtn.Foreground = ThemeHelper.Brush(!onPage ? p.T1 : p.T2);
            pctUnitBtn.FontWeight = !onPage ? FontWeights.SemiBold : FontWeights.Normal;
            inputBox.PlaceholderText = onPage
                ? L10n.Tr($"输入 1–{totalPages} 页", $"Page 1–{totalPages}")
                : L10n.Tr("输入 0–100%", "0–100%");

            navRow.Visibility = editing ? Visibility.Collapsed : Visibility.Visible;
            editShell.Visibility = editing ? Visibility.Visible : Visibility.Collapsed;

            if (!editing)
            {
                chapTb.Text = baseTitle;
                statTb.Text = L10n.Tr($"第 {activePage} / {totalPages} 页 · {activePct}%", $"Page {activePage} / {totalPages} · {activePct}%");
                return;
            }

            var res = ReaderProgressNavigation.ParseJump(inputBox.Text, unit, totalPages, chapters.Count);
            submitBtn.IsEnabled = res.IsValid;
            submitBtn.Opacity = res.IsValid ? 1.0 : 0.30;

            switch (res.Kind)
            {
                case ProgressJumpResolutionKind.Page:
                    chapTb.Text = ChapterAtFraction(res.Fraction, chapters)?.Title ?? baseTitle;
                    statTb.Text = L10n.Tr($"→ 第 {res.Value} 页 · {(int)Math.Round(res.Fraction * 100)}%", $"→ p. {res.Value} · {(int)Math.Round(res.Fraction * 100)}%");
                    break;
                case ProgressJumpResolutionKind.Percent:
                    chapTb.Text = ChapterAtFraction(res.Fraction, chapters)?.Title ?? baseTitle;
                    statTb.Text = L10n.Tr($"→ {res.Value}% · 约 {ReaderProgressNavigation.EstimatedPage(res.Fraction, totalPages)} 页", $"→ {res.Value}% · ~p. {ReaderProgressNavigation.EstimatedPage(res.Fraction, totalPages)}");
                    break;
                case ProgressJumpResolutionKind.Chapter:
                    var ch = res.Value >= 0 && res.Value < chapters.Count ? chapters[res.Value] : (NavigableChapter?)null;
                    double cf = ch?.StartFraction ?? 0;
                    int cp = ReaderProgressNavigation.EstimatedPage(cf, totalPages);
                    chapTb.Text = ch?.Title ?? baseTitle;
                    statTb.Text = L10n.Tr($"→ 第 {cp} 页 · {(int)Math.Round(cf * 100)}%", $"→ p. {cp} · {(int)Math.Round(cf * 100)}%");
                    break;
                case ProgressJumpResolutionKind.Empty:
                    chapTb.Text = baseTitle;
                    statTb.Text = L10n.Tr($"第 {activePage} / {totalPages} 页 · {activePct}%", $"Page {activePage} / {totalPages} · {activePct}%");
                    break;
                case ProgressJumpResolutionKind.Invalid:
                    chapTb.Text = baseTitle;
                    statTb.Text = res.Error switch
                    {
                        ProgressJumpErrorKind.PageOutOfRange => L10n.Tr($"估算共 {res.Limit} 页", $"Est. {res.Limit} pages"),
                        ProgressJumpErrorKind.PercentOutOfRange => L10n.Tr("请输入 0–100%", "Enter 0–100%"),
                        ProgressJumpErrorKind.ChapterOutOfRange => L10n.Tr($"共 {res.Limit} 章", $"{res.Limit} chapters"),
                        _ => L10n.Tr("输入页码或 %", "Enter page or %"),
                    };
                    break;
            }
        }

        void Submit()
        {
            var res = ReaderProgressNavigation.ParseJump(inputBox.Text, unit, totalPages, chapters.Count);
            if (!res.IsValid) return;
            editing = false;
            inputBox.Text = "";
            ApplyJumpResolution(res, chapters);
            flyoutRef?.Hide();
        }

        // Row 2: Segmented chapter progress bar
        var (segBar, refreshBar) = BuildSegmentedProgressBar(
            segments,
            bookFrac,
            ReturnOriginFraction(),
            accentCol,
            trackCol,
            p.Card,
            onScrubbingChanged: f =>
            {
                if (f is not null && editing) editing = false;
                scrubbingFrac = f;
                RefreshView();
            },
            onCommit: f =>
            {
                scrubbingFrac = null;
                bookFrac = f;
                SeekToFraction(f);
                segRefresh?.Invoke(f, ReturnOriginFraction());
                RefreshView();
            });
        segRefresh = refreshBar;
        root.Children.Add(segBar);
        root.Children.Add(actionHost);

        prevChapBtn.Click += (_, _) =>
        {
            StepNavigableChapter(forward: false);
            bookFrac = CalculateCurrentBookFraction();
            segRefresh?.Invoke(bookFrac, ReturnOriginFraction());
            RefreshView();
        };
        nextChapBtn.Click += (_, _) =>
        {
            StepNavigableChapter(forward: true);
            bookFrac = CalculateCurrentBookFraction();
            segRefresh?.Invoke(bookFrac, ReturnOriginFraction());
            RefreshView();
        };
        jumpPillBtn.Click += (_, _) =>
        {
            inputBox.Text = "";
            editing = true;
            RefreshView();
            inputBox.Focus(FocusState.Programmatic);
        };
        pageUnitBtn.Click += (_, _) => { unit = ProgressJumpUnit.Page; RefreshView(); inputBox.Focus(FocusState.Programmatic); };
        pctUnitBtn.Click += (_, _) => { unit = ProgressJumpUnit.Percent; RefreshView(); inputBox.Focus(FocusState.Programmatic); };
        inputBox.TextChanged += (_, _) => RefreshView();
        inputBox.KeyDown += (_, args) =>
        {
            if (args.Key == VirtualKey.Enter) { Submit(); args.Handled = true; }
            else if (args.Key == VirtualKey.Escape) { editing = false; inputBox.Text = ""; RefreshView(); args.Handled = true; }
        };
        submitBtn.Click += (_, _) => Submit();
        cancelBtn.Click += (_, _) => { editing = false; inputBox.Text = ""; RefreshView(); };

        RefreshView();

        flyoutRef = new Flyout
        {
            Placement = placement,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = root,
        };
        if (initialEditing)
        {
            flyoutRef.Opened += (_, _) => inputBox.Focus(FocusState.Programmatic);
        }
        TrackFloatingFlyout(flyoutRef);
        UiTypography.ApplyTree(root);
        flyoutRef.ShowAt(anchor);
    }

    private static StackPanel MakeChapterStepLabel(string text, bool leadingChevron, Brush fg)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        if (leadingChevron) sp.Children.Add(YYIcons.Make("chevron-left", 11, fg));
        sp.Children.Add(L10n.Skip(new TextBlock { Text = text, FontSize = 12, Foreground = fg, VerticalAlignment = VerticalAlignment.Center }));
        if (!leadingChevron) sp.Children.Add(YYIcons.Make("chevron-right", 11, fg));
        return sp;
    }

    // MARK: - TOC Header Live Segmented Progress Track

    private void ResetTocProgressHeaderRefs()
    {
        _tocProgressRefresh = null;
        _tocProgressReadoutText = null;
        _tocProgressPageText = null;
        _tocScrubPill = null;
        _tocScrubTitleText = null;
        _tocScrubStatText = null;
        _tocScrubbingFraction = null;
    }

    private FrameworkElement BuildTocProgressHeader(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        bool eink = _settings?.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        Color accentCol = eink ? p.T1 : tc.Accent;
        Color trackCol = Color.FromArgb(dark ? (byte)36 : (byte)28, p.T1.R, p.T1.G, p.T1.B);

        var chapters = BuildNavigableChapters();
        var segments = BuildProgressSegments(chapters);

        var host = new StackPanel
        {
            Spacing = 4,
            Margin = new Thickness(12, 2, 12, 8),
        };

        // Compact floating preview badge visible above track ONLY while dragging
        var scrubTitle = L10n.Skip(new TextBlock
        {
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        var scrubStat = L10n.Skip(new TextBlock
        {
            FontSize = 10.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
        });
        var scrubRow = new Grid { ColumnSpacing = 6 };
        scrubRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        scrubRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(scrubTitle, 0);
        Grid.SetColumn(scrubStat, 1);
        scrubRow.Children.Add(scrubTitle);
        scrubRow.Children.Add(scrubStat);

        var scrubPill = new Border
        {
            Visibility = Visibility.Collapsed,
            CornerRadius = new CornerRadius(11),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(9, 4, 9, 4),
            Child = scrubRow,
        };
        _tocScrubPill = scrubPill;
        _tocScrubTitleText = scrubTitle;
        _tocScrubStatText = scrubStat;
        host.Children.Add(scrubPill);

        var (segBar, refreshSeg) = BuildSegmentedProgressBar(
            segments,
            CalculateCurrentBookFraction(),
            ReturnOriginFraction(),
            accentCol,
            trackCol,
            CurrentPaperChrome?.PaperBg ?? p.Bg,
            onScrubbingChanged: f =>
            {
                _tocScrubbingFraction = f;
                UpdateTocProgressHeader();
                HighlightTocChapterForFraction(f);
            },
            onCommit: f =>
            {
                _tocScrubbingFraction = null;
                SeekToFraction(f);
                UpdateTocProgressHeader();
            });
        _tocProgressRefresh = refreshSeg;
        host.Children.Add(segBar);

        // Clickable readout row: "读到第X章 · Y% ›" (left) + "第 X / Y 页" (right)
        var readoutRow = new Grid { ColumnSpacing = 6 };
        readoutRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        readoutRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var readoutText = L10n.Skip(new TextBlock
        {
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        _tocProgressReadoutText = readoutText;

        var jumpTriggerContent = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 3,
            VerticalAlignment = VerticalAlignment.Center,
        };
        jumpTriggerContent.Children.Add(readoutText);
        jumpTriggerContent.Children.Add(YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(accentCol)));

        var jumpTriggerBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(2, 1, 4, 1),
            MinHeight = 20,
            Content = jumpTriggerContent,
        };
        ToolTipService.SetToolTip(jumpTriggerBtn, L10n.Tr("点击输入页码或百分比跳页 (Ctrl+G)", "Jump to page or percentage (Ctrl+G)"));
        jumpTriggerBtn.Click += (_, _) =>
        {
            ShowJumpProgressFlyout(jumpTriggerBtn, FlyoutPlacementMode.RightEdgeAlignedTop, initialEditing: true);
        };
        Grid.SetColumn(jumpTriggerBtn, 0);
        readoutRow.Children.Add(jumpTriggerBtn);

        var pageText = L10n.Skip(new TextBlock
        {
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        _tocProgressPageText = pageText;
        Grid.SetColumn(pageText, 1);
        readoutRow.Children.Add(pageText);

        host.Children.Add(readoutRow);
        UpdateTocProgressHeader();
        return host;
    }

    private void UpdateTocProgressHeader()
    {
        if (_disposed || _detail is null) return;
        double activeFrac = _tocScrubbingFraction ?? CalculateCurrentBookFraction();
        int totalPages = TotalEstimatedBookPages();
        int pageNum = ReaderProgressNavigation.EstimatedPage(activeFrac, totalPages);
        int pct = (int)Math.Round(activeFrac * 100.0);

        if (_tocScrubbingFraction is null)
            _tocProgressRefresh?.Invoke(activeFrac, ReturnOriginFraction());

        string? chapTitle = _tocScrubbingFraction is double sf
            ? ChapterAtFraction(sf)?.Title
            : ResolveCurrentChapterTitle();
        string? compact = ReaderProgressNavigation.ExtractChapterNumber(chapTitle) ?? chapTitle;

        if (_tocProgressReadoutText is not null)
        {
            _tocProgressReadoutText.Text = string.IsNullOrWhiteSpace(compact)
                ? $"{pct}%"
                : L10n.Tr($"读到{compact} · {pct}%", $"{compact} · {pct}%");
        }
        if (_tocProgressPageText is not null)
        {
            _tocProgressPageText.Text = L10n.Tr($"第 {pageNum} / {totalPages} 页", $"p. {pageNum}/{totalPages}");
        }
        if (_tocScrubPill is not null && _tocScrubTitleText is not null && _tocScrubStatText is not null)
        {
            if (_tocScrubbingFraction is not null)
            {
                _tocScrubTitleText.Text = chapTitle ?? _detail.Summary.Title;
                _tocScrubStatText.Text = L10n.Tr($"{pageNum} 页 · {pct}%", $"p. {pageNum} · {pct}%");
                _tocScrubPill.Visibility = Visibility.Visible;
            }
            else
            {
                _tocScrubPill.Visibility = Visibility.Collapsed;
            }
        }
    }

    private void HighlightTocChapterForFraction(double? scrubFraction)
    {
        if (_tocListStack is null || _tocListStack.Parent is null) return;
        if (scrubFraction is null)
        {
            UpdateTocCurrentHighlight();
            return;
        }
        var ch = ChapterAtFraction(scrubFraction.Value);
        if (ch is null) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Button? activeBtn = null;
        foreach (var child in _tocListStack.Children)
        {
            if (child is not Button btn || btn.Tag is not TocRowState state) continue;
            bool isCur = state.TocIndex >= 0 ? state.TocIndex == ch.Value.TocIndex : state.Section == ch.Value.Section;
            if (state.IsCurrent != isCur)
            {
                state.IsCurrent = isCur;
                ApplyTocButtonStyle(btn, isCur, p, tc);
            }
            if (isCur && activeBtn is null) activeBtn = btn;
        }
        BringTocButtonIntoView(activeBtn);
    }

    // MARK: - Scrolled-Mode Right-Edge Pure Native Interactive Hairline Scrubber (Option 3)

    private void UpdateScrolledEdgeScrubberVisibility()
    {
        if (_disposed || _detail is null || _settings is null) return;
        bool allowed = _settings.Mode == LayoutMode.Scrolled
            && _detail.Summary.Format != BookFormat.Podcast
            && ListenOnlyCover.Visibility != Visibility.Visible;

        ScrolledEdgeScrubberHost.Visibility = allowed ? Visibility.Visible : Visibility.Collapsed;
        if (!allowed)
        {
            _edgeScrubDragging = false;
            _edgeScrubHovered = false;
            _edgeScrubAwake = false;
            _edgeScrubFraction = null;
            _edgeScrubHideTimer?.Stop();
            EdgeScrubBubble.Visibility = Visibility.Collapsed;
            return;
        }

        double curFrac = CalculateCurrentBookFraction();
        if (!_edgeScrubDragging && _lastObservedEdgeFraction >= 0 && Math.Abs(curFrac - _lastObservedEdgeFraction) > 0.0002)
        {
            WakeScrolledEdgeScrubber(1800);
        }
        _lastObservedEdgeFraction = curFrac;
        UpdateScrolledEdgeScrubberVisuals();
    }

    private void WakeScrolledEdgeScrubber(int delayMs)
    {
        _edgeScrubAwake = true;
        if (_edgeScrubHideTimer is null)
        {
            _edgeScrubHideTimer = new DispatcherTimer();
            _edgeScrubHideTimer.Tick += (_, _) =>
            {
                _edgeScrubHideTimer.Stop();
                if (!_edgeScrubDragging && !_edgeScrubHovered)
                {
                    _edgeScrubAwake = false;
                    UpdateScrolledEdgeScrubberVisuals();
                }
            };
        }
        _edgeScrubHideTimer.Stop();
        _edgeScrubHideTimer.Interval = System.TimeSpan.FromMilliseconds(delayMs);
        _edgeScrubHideTimer.Start();
        UpdateScrolledEdgeScrubberVisuals();
    }

    private void ApplyScrolledEdgeScrubberTheme()
    {
        if (_disposed) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings?.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        Color bg = CurrentPaperChrome?.PaperBg ?? ThemeHelper.Palette(dark).Card;
        Color ink1 = CurrentPaperChrome?.Ink1 ?? ThemeHelper.Palette(dark).T1;
        Color line = CurrentPaperChrome?.Line ?? ThemeHelper.Palette(dark).Line;
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color accentCol = eink ? ink1 : tc.Accent;

        EdgeScrubBubble.Background = ThemeHelper.Brush(
            eink ? bg : Color.FromArgb(dark ? (byte)242 : (byte)248, bg.R, bg.G, bg.B));
        EdgeScrubBubble.BorderBrush = ThemeHelper.Brush(
            eink ? ink1 : (dark ? Color.FromArgb(40, 255, 255, 255) : line));
        EdgeScrubBubbleTitle.Foreground = ThemeHelper.Brush(ink1);
        EdgeScrubBubbleStat.Foreground = ThemeHelper.Brush(accentCol);
        UpdateScrolledEdgeScrubberVisuals();
    }

    private (double RailTop, double RailHeight) GetEdgeScrubberRailMetrics()
    {
        double h = ScrolledEdgeScrubberHost.ActualHeight;
        if (h <= 0) h = BookStage.ActualHeight;
        double top = 28.0;
        double bottom = Math.Max(top + 80.0, h - 76.0);
        return (top, Math.Max(80.0, bottom - top));
    }

    private void UpdateScrolledEdgeScrubberVisuals()
    {
        if (_disposed || ScrolledEdgeScrubberHost.Visibility != Visibility.Visible) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings?.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        Color ink1 = CurrentPaperChrome?.Ink1 ?? ThemeHelper.Palette(dark).T1;
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color accentCol = eink ? ink1 : tc.Accent;

        double visibleFrac = Math.Clamp(_edgeScrubFraction ?? CalculateCurrentBookFraction(), 0.0, 1.0);
        var (railTop, railHeight) = GetEdgeScrubberRailMetrics();
        double thumbCenterY = railTop + visibleFrac * railHeight;
        EdgeScrubThumbTranslate.Y = Math.Max(0, thumbCenterY - 32.0);

        bool showBar = _edgeScrubDragging || _edgeScrubHovered || _edgeScrubAwake;
        double barW = _edgeScrubDragging ? 8.0 : (_edgeScrubHovered ? 5.5 : 3.0);
        double barH = _edgeScrubDragging ? 56.0 : (_edgeScrubHovered ? 46.0 : 42.0);
        Color barCol = _edgeScrubDragging
            ? accentCol
            : (_edgeScrubHovered
                ? Color.FromArgb(dark ? (byte)112 : (byte)96, ink1.R, ink1.G, ink1.B)
                : Color.FromArgb(dark ? (byte)74 : (byte)64, ink1.R, ink1.G, ink1.B));

        EdgeScrubBar.Width = barW;
        EdgeScrubBar.Height = barH;
        EdgeScrubBar.CornerRadius = new CornerRadius(barW / 2.0);
        EdgeScrubBar.Background = ThemeHelper.Brush(barCol);
        EdgeScrubBar.Opacity = showBar ? 1.0 : 0.0;

        if (_edgeScrubDragging && _edgeScrubFraction is double d)
        {
            string chTitle = ChapterAtFraction(d)?.Title ?? _detail?.Summary.Title ?? "";
            int pageNum = CurrentEstimatedBookPage(d);
            int pct = (int)Math.Round(d * 100.0);
            EdgeScrubBubbleTitle.Text = chTitle;
            L10n.Skip(EdgeScrubBubbleTitle);
            EdgeScrubBubbleStat.Text = L10n.Tr($"约第 {pageNum} 页 · {pct}%", $"~p. {pageNum} · {pct}%");
            L10n.Skip(EdgeScrubBubbleStat);
            double bubbleY = Math.Clamp(thumbCenterY - 22.0, railTop, Math.Max(railTop, railTop + railHeight - 44.0));
            EdgeScrubBubbleTranslate.Y = bubbleY;
            EdgeScrubBubble.Visibility = Visibility.Visible;
        }
        else
        {
            EdgeScrubBubble.Visibility = Visibility.Collapsed;
        }
    }

    private void ScrolledEdgeScrubberHost_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateScrolledEdgeScrubberVisuals();

    private void EdgeScrubThumbHit_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        _edgeScrubHovered = true;
        _edgeScrubHideTimer?.Stop();
        UpdateScrolledEdgeScrubberVisuals();
    }

    private void EdgeScrubThumbHit_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        _edgeScrubHovered = false;
        if (!_edgeScrubDragging) WakeScrolledEdgeScrubber(1400);
        else UpdateScrolledEdgeScrubberVisuals();
    }

    private void EdgeScrubThumbHit_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (!e.GetCurrentPoint(EdgeScrubThumbHit).Properties.IsLeftButtonPressed) return;
        _edgeScrubDragging = EdgeScrubThumbHit.CapturePointer(e.Pointer);
        if (!_edgeScrubDragging) return;

        _edgeScrubHideTimer?.Stop();
        var (railTop, railHeight) = GetEdgeScrubberRailMetrics();
        double curFrac = CalculateCurrentBookFraction();
        double thumbCenterY = railTop + curFrac * railHeight;
        double pointerY = e.GetCurrentPoint(ScrolledEdgeScrubberHost).Position.Y;
        _edgeScrubGrabOffsetY = pointerY - thumbCenterY;
        _edgeScrubFraction = curFrac;
        UpdateScrolledEdgeScrubberVisuals();
        e.Handled = true;
    }

    private void EdgeScrubThumbHit_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_edgeScrubDragging) return;
        var (railTop, railHeight) = GetEdgeScrubberRailMetrics();
        double pointerY = e.GetCurrentPoint(ScrolledEdgeScrubberHost).Position.Y;
        double rawY = pointerY - _edgeScrubGrabOffsetY - railTop;
        _edgeScrubFraction = Math.Clamp(rawY / railHeight, 0.0, 1.0);
        UpdateScrolledEdgeScrubberVisuals();
        e.Handled = true;
    }

    private void EdgeScrubThumbHit_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_edgeScrubDragging) return;
        double? target = _edgeScrubFraction;
        _edgeScrubDragging = false;
        _edgeScrubFraction = null;
        try { EdgeScrubThumbHit.ReleasePointerCapture(e.Pointer); } catch { }
        if (target is double f)
        {
            _lastObservedEdgeFraction = f;
            SeekToFraction(f);
        }
        WakeScrolledEdgeScrubber(1800);
        e.Handled = true;
    }

    private void EdgeScrubThumbHit_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        if (!_edgeScrubDragging) return;
        _edgeScrubDragging = false;
        _edgeScrubFraction = null;
        WakeScrolledEdgeScrubber(1400);
    }

    private void DisposeProgressNav()
    {
        _edgeScrubHideTimer?.Stop();
        _edgeScrubHideTimer = null;
        ResetTocProgressHeaderRefs();
    }
}
