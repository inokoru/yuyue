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
    private Grid? _tocProgressReadoutRow;
    private TextBlock? _tocProgressReadoutText;
    private TextBlock? _tocProgressPageText;
    private Grid? _tocScrubRow;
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

    // Cached unit prefix sums, navigable chapters & progress segments (invalidated when _detail reference changes)
    private BookDetail? _progressCacheDetail;
    private double[] _sectionUnitPrefix = [];
    private double _totalTextUnits;
    private List<NavigableChapter>? _cachedNavigableChapters;
    private IReadOnlyList<ProgressSegment>? _cachedProgressSegments;
    private readonly Dictionary<uint, SectionPageSample> _sectionPageSamples = [];
    private string _sectionPageSampleSignature = "";
    private double _activePageWidth;
    private double _activePageHeight;
    private int _lastScrubTocChapterIdx = int.MinValue;
    private (uint Sec, int Sent, ProgressReturnDirection Dir, int Page, bool Dark, bool Eink, string TintId, Color Bg, Color Ink1)? _lastReturnPillKey;

    private void EnsureProgressCache()
    {
        if (_detail is null)
        {
            _progressCacheDetail = null;
            _sectionUnitPrefix = [];
            _totalTextUnits = 0;
            _cachedNavigableChapters = null;
            _cachedProgressSegments = null;
            return;
        }
        if (ReferenceEquals(_progressCacheDetail, _detail)) return;

        int n = _detail.Sections.Length;
        var prefix = new double[n + 1];
        double acc = 0;
        for (int i = 0; i < n; i++)
        {
            prefix[i] = acc;
            var s = _detail.Sections[i];
            if (s.Linear && s.Kind == SectionKind.Text)
                acc += s.Units;
        }
        prefix[n] = acc;
        _sectionUnitPrefix = prefix;
        _totalTextUnits = acc;
        _progressCacheDetail = _detail;
        _cachedNavigableChapters = null;
        _cachedProgressSegments = null;
        _lastScrubTocChapterIdx = int.MinValue;
    }

    // MARK: - Unit-Weighted Progress Math & Chapter Resolution

    private double CalculateCurrentBookFraction()
    {
        if (_detail is null) return 0;
        if (EffectiveLayoutMode == LayoutMode.Scrolled && _currentSection < _detail.Sections.Length)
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

    private void RecordSectionPageSample(uint section, int pageCount, double pageWidth, double pageHeight)
    {
        if (pageWidth > 0) _activePageWidth = pageWidth;
        if (pageHeight > 0) _activePageHeight = pageHeight;
        if (_detail is null || _settings is null) return;

        var geom = BuildGeometry();
        double vw = _activePageWidth > 0 ? _activePageWidth : (BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 940.0);
        double vh = _activePageHeight > 0 ? _activePageHeight : (BookStage.ActualHeight > 0 ? BookStage.ActualHeight : 720.0);
        double effLh = _settings.LineHeight ?? 1.9;
        string sig = $"{(int)Math.Round(_settings.FontSize * 10)}|{(int)Math.Round(effLh * 100)}|{(int)Math.Round(_settings.BodyWidth * 100)}|{EffectiveLayoutMode}|{IsVertical}|{geom.Columns}|{(int)Math.Round(geom.Margin)}|{(int)Math.Round(vw)}x{(int)Math.Round(vh)}|{_settings.Paper}|{_bubblesOn}";
        if (!string.Equals(sig, _sectionPageSampleSignature, StringComparison.Ordinal))
        {
            _sectionPageSampleSignature = sig;
            _sectionPageSamples.Clear();
        }
        if (section >= _detail.Sections.Length || pageCount <= 0) return;
        var s = _detail.Sections[section];
        if (!s.Linear || s.Kind != SectionKind.Text || s.Units == 0) return;
        _sectionPageSamples[section] = new SectionPageSample(s.Units, (uint)pageCount);
    }

    private BookPageEstimate EstimateWholeBookPages(double? fractionOverride = null)
    {
        if (_detail is null)
            return new BookPageEstimate(1u, 1u, ReaderProgressNavigation.FallbackUnitsPerPage, 0u);
        EnsureProgressCache();
        double f = Math.Clamp(fractionOverride ?? CalculateCurrentBookFraction(), 0.0, 1.0);
        ulong totalUnits = (ulong)Math.Max(0L, (long)Math.Round(_totalTextUnits));
        var geom = BuildGeometry();
        double vw = _activePageWidth > 0 ? _activePageWidth : (BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 940.0);
        double vh = _activePageHeight > 0 ? _activePageHeight : (BookStage.ActualHeight > 0 ? BookStage.ActualHeight : 720.0);
        double fontSize = _settings?.FontSize ?? 18.0;
        double lineHeight = _settings?.LineHeight ?? 1.9;
        return YuyueCoreMethods.BookPageEstimate(
            totalUnits,
            f,
            _detail.Summary.ReadMinutes,
            fontSize,
            lineHeight,
            vw,
            vh,
            geom.Margin,
            (uint)Math.Max(1, (int)geom.Columns),
            [.. _sectionPageSamples.Values]);
    }

    private static string FormatWholeBookDuration(uint minutes)
    {
        int total = Math.Max(1, (int)minutes);
        int h = total / 60;
        int m = total % 60;
        if (h == 0) return L10n.Tr($"{m} 分钟", $"{m} min");
        if (m == 0) return L10n.Tr($"{h} 小时", $"{h} hr");
        return L10n.Tr($"{h} 小时 {m} 分", $"{h}h {m}m");
    }

    private string FormatFooterProgress(double bookFrac, int chapterPageNum, int chapterPageTotal, int chapterRemMin)
    {
        var est = EstimateWholeBookPages(bookFrac);
        double bookPct = Math.Clamp(bookFrac * 100.0, 0.0, 100.0);
        int pctInt = (int)Math.Round(bookPct);
        var mode = ReaderFooterModeHelper.Parse(_library.Prefs.ReaderFooterMode);
        if (_detail?.Summary.Format == BookFormat.Podcast)
        {
            double secPct = EffectiveLayoutMode == LayoutMode.Scrolled
                ? Math.Clamp(_scrollProgress, 0.0, 1.0)
                : Math.Clamp((double)chapterPageNum / Math.Max(1, chapterPageTotal), 0.0, 1.0);
            return L10n.Tr($"本集 {(int)Math.Round(secPct * 100)}% · 还剩 {chapterRemMin} 分钟", $"Episode {(int)Math.Round(secPct * 100)}% · {chapterRemMin} min left");
        }
        return mode switch
        {
            ReaderFooterMode.ChapterRemain => EffectiveLayoutMode == LayoutMode.Scrolled
                ? L10n.Tr($"本章 {(int)Math.Round(Math.Clamp(_scrollProgress, 0.0, 1.0) * 100)}% · 还剩 {chapterRemMin} 分钟", $"Chapter {(int)Math.Round(Math.Clamp(_scrollProgress, 0.0, 1.0) * 100)}% · {chapterRemMin} min left")
                : L10n.Tr($"本章 {chapterPageNum}/{chapterPageTotal} 页 · 还剩 {chapterRemMin} 分钟", $"Ch. {chapterPageNum}/{chapterPageTotal} · {chapterRemMin} min left"),
            ReaderFooterMode.BookRemain => est.RemainingMinutes > 0
                ? L10n.Tr($"{pctInt}% · 全书剩 {FormatWholeBookDuration(est.RemainingMinutes)}", $"{pctInt}% · {FormatWholeBookDuration(est.RemainingMinutes)} left")
                : L10n.Tr($"{pctInt}% · 已读完", $"{pctInt}% · Finished"),
            _ => L10n.Tr($"第 {est.CurrentPage} / {est.TotalPages} 页 · {bookPct:0.#}%", $"p. {est.CurrentPage}/{est.TotalPages} · {bookPct:0.#}%"),
        };
    }

    private int TotalEstimatedBookPages() => Math.Max(1, (int)EstimateWholeBookPages().TotalPages);

    private int CurrentEstimatedBookPage(double? fractionOverride = null) =>
        Math.Max(1, (int)EstimateWholeBookPages(fractionOverride).CurrentPage);

    private List<NavigableChapter> BuildNavigableChapters()
    {
        if (_detail is null) return [];
        EnsureProgressCache();
        if (_cachedNavigableChapters is not null) return _cachedNavigableChapters;

        var list = new List<NavigableChapter>();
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
            _cachedNavigableChapters = list;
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
        _cachedNavigableChapters = list;
        return list;
    }

    private IReadOnlyList<ProgressSegment> BuildProgressSegments(IReadOnlyList<NavigableChapter>? chapters = null)
    {
        EnsureProgressCache();
        if (chapters is null && _cachedProgressSegments is not null)
            return _cachedProgressSegments;

        var src = chapters ?? BuildNavigableChapters();
        var spans = new List<ReaderProgressNavigation.ChapterSpan>(src.Count);
        for (int i = 0; i < src.Count; i++)
        {
            var c = src[i];
            spans.Add(new ReaderProgressNavigation.ChapterSpan(c.Index, c.Title, c.StartFraction, c.EndFraction));
        }
        var segments = ReaderProgressNavigation.BuildSegments(spans);
        if (chapters is null)
            _cachedProgressSegments = segments;
        return segments;
    }

    private NavigableChapter? ChapterAtFraction(double rawFraction, IReadOnlyList<NavigableChapter>? chapters = null)
    {
        chapters ??= BuildNavigableChapters();
        if (chapters.Count == 0) return null;
        double f = Math.Clamp(rawFraction, 0.0, 1.0);
        double limit = f + 0.0005;
        int lo = 0;
        int hi = chapters.Count - 1;
        int bestIdx = 0;
        while (lo <= hi)
        {
            int mid = lo + ((hi - lo) >> 1);
            if (chapters[mid].StartFraction <= limit)
            {
                bestIdx = mid;
                lo = mid + 1;
            }
            else
            {
                hi = mid - 1;
            }
        }
        return chapters[bestIdx];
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

        if (EffectiveLayoutMode == LayoutMode.Scrolled && target.Value.Section < _detail.Sections.Length)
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

    private (bool CanPrev, bool CanNext) ResolveChapterStepAvailability(IReadOnlyList<NavigableChapter> chapters)
    {
        if (_disposed || _detail is null) return (false, false);
        if (chapters.Count == 0)
        {
            return (
                _library.PreviousSection(_bookId, _currentSection) is not null,
                _library.NextSection(_bookId, _currentSection) is not null);
        }

        int curTocIdx = ResolveCurrentTocIndex();
        int curIdx = -1;
        if (curTocIdx >= 0)
            curIdx = FindChapterIndexByToc(chapters, curTocIdx);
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

        return (curIdx > 0 || withinChap > 0.08, curIdx < chapters.Count - 1);
    }

    private static int FindChapterIndexByToc(IReadOnlyList<NavigableChapter> chapters, int tocIdx)
    {
        for (int i = 0; i < chapters.Count; i++)
        {
            if (chapters[i].TocIndex == tocIdx) return i;
        }
        return -1;
    }

    private double? StepNavigableChapter(bool forward)
    {
        if (_disposed || _detail is null) return null;
        var chapters = BuildNavigableChapters();
        if (chapters.Count == 0)
        {
            RecordReturnOrigin();
            if (forward) MoveToNextSection();
            else MoveToPreviousSection(joinAtEnd: false);
            return CalculateCurrentBookFraction();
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

        if (targetIdx == curIdx && (forward || withinChap <= 0.08)) return null;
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
        return target.StartFraction;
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

    private void UpdateReturnPillUI(double? bookFracOverride = null)
    {
        if (_disposed) return;
        if (_returnFrom is not var (sec, sent))
        {
            _lastReturnPillKey = null;
            if (ReturnPillHost.Visibility != Visibility.Collapsed)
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

        double originFrac = CalculateBookFraction(sec, sent);
        int estPage = ReaderProgressNavigation.EstimatedPage(originFrac, TotalEstimatedBookPages());
        double curFrac = bookFracOverride ?? CalculateCurrentBookFraction();
        var dir = ReaderProgressNavigation.ReturnDirection(originFrac, curFrac);

        var key = (sec, sent, dir, estPage, dark, eink, _library.Prefs.Tint.Id, bg, ink1);
        if (_lastReturnPillKey == key && ReturnPillHost.Visibility == Visibility.Visible)
            return;
        _lastReturnPillKey = key;

        var accentBrush = ThemeHelper.Brush(eink ? ink1 : tc.Accent);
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
        if (eink)
        {
            ReturnPillHost.Shadow = null;
            ReturnPillHost.Translation = System.Numerics.Vector3.Zero;
        }
        else if (ReturnPillHost.Shadow is null)
        {
            try
            {
                var shadow = new ThemeShadow();
                shadow.Receivers.Add(WebViewSlotHost);
                shadow.Receivers.Add(ListenOnlyCover);
                ReturnPillHost.Shadow = shadow;
                ReturnPillHost.Translation = new System.Numerics.Vector3(0, 0, 16f);
            }
            catch { }
        }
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

    // MARK: - Windows 11 Fluent 2 Segmented Progress Scrubber (TOC Header & Jump Flyout)

    private (Grid Host, Action<double, double?> Refresh) BuildSegmentedProgressBar(
        IReadOnlyList<ProgressSegment> segments,
        double initialFraction,
        double? initialOriginFraction,
        Color accentColor,
        Color trackColor,
        Color surfaceColor,
        bool dark,
        bool eink,
        bool compactThumb,
        Action<double?>? onScrubbingChanged,
        Action<double> onCommit)
    {
        double currentFraction = Math.Clamp(initialFraction, 0.0, 1.0);
        double? currentOrigin = initialOriginFraction;
        double? draggingFraction = null;
        double? hoveredFraction = null;
        bool pointerCaptured = false;

        double thumbSize = compactThumb ? 12.0 : 16.0;
        double thumbHalf = thumbSize / 2.0;
        double gap = segments.Count > 1 ? 2.0 : 0.0;
        const double trackHeight = 4.0;

        double totalWeight = 0;
        for (int i = 0; i < segments.Count; i++) totalWeight += Math.Max(0.015, segments[i].Weight);
        if (totalWeight <= 0) totalWeight = 1.0;

        var host = new Grid
        {
            Height = compactThumb ? 20 : 24,
            Background = new SolidColorBrush(Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetName(host, L10n.Tr("全书阅读进度", "Book reading progress"));

        var segGrid = new Grid
        {
            ColumnSpacing = gap,
            Margin = new Thickness(thumbHalf, 0, thumbHalf, 0),
            VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false,
        };

        var trackBorders = new List<Border>(segments.Count);
        var fillBorders = new List<Border>(segments.Count);
        var accentBrush = ThemeHelper.Brush(accentColor);
        var hotTrackBrush = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)76 : (byte)64, accentColor.R, accentColor.G, accentColor.B));
        var idleTrackBrush = ThemeHelper.Brush(trackColor);

        CornerRadius SegmentCorner(int idx, bool partialFill = false)
        {
            if (segments.Count <= 1) return new CornerRadius(2);
            double leftR = idx == 0 ? 2.0 : 0.5;
            double rightR = (!partialFill && idx == segments.Count - 1) ? 2.0 : 0.5;
            return new CornerRadius(leftR, rightR, rightR, leftR);
        }

        for (int i = 0; i < segments.Count; i++)
        {
            double w = Math.Max(0.015, segments[i].Weight);
            segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(w, GridUnitType.Star) });

            var fill = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Stretch,
                Background = accentBrush,
                CornerRadius = SegmentCorner(i),
                Width = 0,
            };
            var track = new Border
            {
                Height = trackHeight,
                CornerRadius = SegmentCorner(i),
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

        // Hollow origin anchor ring when returnTo is active (renders beneath Fluent thumb)
        var originDot = new Ellipse
        {
            Width = 8,
            Height = 8,
            Fill = ThemeHelper.Brush(surfaceColor),
            Stroke = accentBrush,
            StrokeThickness = 1.75,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false,
        };
        var originTranslate = new TranslateTransform();
        originDot.RenderTransform = originTranslate;
        host.Children.Add(originDot);

        // Native Windows 11 Fluent 2 circular slider thumb (surface ring + 1px border + accent inner dot)
        double restDot = compactThumb ? 6.0 : 8.0;
        double hoverDot = compactThumb ? 7.5 : 10.0;
        double pressDot = compactThumb ? 5.0 : 6.5;

        var thumbDot = new Ellipse
        {
            Width = restDot,
            Height = restDot,
            Fill = accentBrush,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var thumbBorder = new Border
        {
            Width = thumbSize,
            Height = thumbSize,
            CornerRadius = new CornerRadius(thumbHalf),
            Background = ThemeHelper.Brush(eink ? surfaceColor : (dark ? Color.FromArgb(255, 58, 55, 52) : Colors.White)),
            BorderBrush = ThemeHelper.Brush(eink ? accentColor : (dark ? Color.FromArgb(255, 84, 80, 75) : Color.FromArgb(255, 202, 196, 188))),
            BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false,
            Child = thumbDot,
        };
        var thumbTranslate = new TranslateTransform();
        thumbBorder.RenderTransform = thumbTranslate;
        host.Children.Add(thumbBorder);

        int SegmentIndexAt(double f)
        {
            for (int i = 0; i < segments.Count; i++)
            {
                if (f >= segments[i].StartFraction && f <= segments[i].EndFraction) return i;
            }
            return Math.Max(0, segments.Count - 1);
        }

        void Render()
        {
            double activeFrac = draggingFraction ?? currentFraction;
            int? hotIdx = draggingFraction is double d
                ? SegmentIndexAt(d)
                : (hoveredFraction is double h ? SegmentIndexAt(h) : null);

            double hostWidth = host.ActualWidth;
            double trackAreaWidth = Math.Max(0.0, hostWidth - thumbSize);
            double gapTotal = segments.Count > 1 ? gap * (segments.Count - 1) : 0.0;
            double usable = Math.Max(0.0, trackAreaWidth - gapTotal);

            for (int i = 0; i < segments.Count; i++)
            {
                bool isHot = hotIdx == i;
                trackBorders[i].Background = isHot ? hotTrackBrush : idleTrackBrush;

                double segW = usable * (Math.Max(0.015, segments[i].Weight) / totalWeight);
                double ratio = segments[i].FillRatio(activeFrac);
                fillBorders[i].Width = usable > 0 ? Math.Round(segW * ratio, 1) : 0;
                fillBorders[i].CornerRadius = SegmentCorner(i, partialFill: ratio > 0 && ratio < 0.999);
            }

            if (trackAreaWidth > 0)
            {
                double thumbTrackX = ReaderProgressNavigation.FractionToTrackPosition(activeFrac, segments, trackAreaWidth, gap);
                thumbTranslate.X = Math.Clamp(thumbTrackX, 0.0, trackAreaWidth);
                thumbBorder.Visibility = Visibility.Visible;

                double dotSize = draggingFraction is not null
                    ? pressDot
                    : (hoveredFraction is not null ? hoverDot : restDot);
                thumbDot.Width = dotSize;
                thumbDot.Height = dotSize;
            }
            else
            {
                thumbBorder.Visibility = Visibility.Collapsed;
            }

            if (currentOrigin is double orig && Math.Abs(orig - activeFrac) > 0.015 && trackAreaWidth > 8)
            {
                double origX = ReaderProgressNavigation.FractionToTrackPosition(orig, segments, trackAreaWidth, gap);
                originDot.Visibility = Visibility.Visible;
                originTranslate.X = Math.Clamp(thumbHalf + origX - 4.0, 0.0, Math.Max(0.0, hostWidth - 8.0));
            }
            else
            {
                originDot.Visibility = Visibility.Collapsed;
            }
        }

        double PointerToFraction(PointerRoutedEventArgs e)
        {
            double hostWidth = host.ActualWidth;
            double trackAreaWidth = hostWidth - thumbSize;
            double x = e.GetCurrentPoint(host).Position.X;
            if (trackAreaWidth <= 1.0)
                return hostWidth > 1.0 ? Math.Clamp(x / hostWidth, 0.0, 1.0) : 0.0;
            return ReaderProgressNavigation.TrackPositionToFraction(x - thumbHalf, segments, trackAreaWidth, gap);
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

    // MARK: - Windows 11 Fluent 2 Progress & Chapter Jump Flyout

    private void ShowJumpProgressFlyout(FrameworkElement anchor, FlyoutPlacementMode placement, bool initialEditing = false)
    {
        if (_disposed || _detail is null || _settings is null) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color accentCol = eink ? p.T1 : tc.Accent;
        Color trackCol = eink
            ? Color.FromArgb(42, p.T1.R, p.T1.G, p.T1.B)
            : (dark ? Color.FromArgb(255, 52, 50, 47) : Color.FromArgb(255, 224, 220, 213));
        Color footerBg = eink
            ? p.Card
            : (dark ? Color.FromArgb(255, 25, 24, 22) : Color.FromArgb(255, 242, 239, 234));

        var chapters = BuildNavigableChapters();
        var segments = BuildProgressSegments(chapters);
        int totalPages = TotalEstimatedBookPages();
        double bookFrac = CalculateCurrentBookFraction();
        double? scrubbingFrac = null;
        ProgressJumpUnit unit = ProgressJumpUnit.Page;
        Flyout? flyoutRef = null;

        var root = new StackPanel
        {
            Spacing = 0,
            Width = 348,
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);
        if (eink)
        {
            root.Resources["TextControlBorderBrushFocused"] = ThemeHelper.Brush(p.T1);
        }

        var body = new StackPanel
        {
            Spacing = 12,
            Padding = new Thickness(16, 14, 16, 14),
        };

        // Row 1: Chapter title (left) + live page/percent readout or jump preview (right)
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
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(statTb, 1);
        header.Children.Add(statTb);
        body.Children.Add(header);

        // Row 3 widgets declared before wiring scrubber callbacks:
        // Native Fluent 2 single-line input + 6px segmented unit switch + 6px accent Go button
        var jumpRow = new Grid { ColumnSpacing = 6 };
        jumpRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        jumpRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        jumpRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var inputBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            Height = 32,
            MinHeight = 32,
            FontSize = 12.5,
            CornerRadius = new CornerRadius(6),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Foreground = ThemeHelper.Brush(p.T1),
            Background = ThemeHelper.Brush(p.Card),
        };
        AutomationProperties.SetName(inputBox, L10n.Tr("输入页码、百分比或章节", "Enter page, percentage, or chapter"));
        Grid.SetColumn(inputBox, 0);
        jumpRow.Children.Add(inputBox);

        Action? refreshViewRef = null;
        var unitSeg = YYChrome.MakeSegmentedBar(
            [("page", L10n.Tr("页", "p")), ("percent", "%")],
            "page",
            selected =>
            {
                unit = selected == "percent" ? ProgressJumpUnit.Percent : ProgressJumpUnit.Page;
                refreshViewRef?.Invoke();
                inputBox.Focus(FocusState.Programmatic);
            },
            dark,
            fontSize: 12,
            height: 32,
            stretch: true);
        unitSeg.Width = 76;
        Grid.SetColumn(unitSeg, 1);
        jumpRow.Children.Add(unitSeg);

        double lum = 0.2126 * accentCol.R + 0.7152 * accentCol.G + 0.0722 * accentCol.B;
        Color onAccent = lum > 175 ? Color.FromArgb(255, 11, 17, 23) : Colors.White;
        var submitBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Content = L10n.Tr("前往", "Go"),
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            Background = ThemeHelper.Brush(accentCol),
            Foreground = ThemeHelper.Brush(onAccent),
            IsEnabled = false,
        };
        AutomationProperties.SetName(submitBtn, L10n.Tr("前往", "Go"));
        Grid.SetColumn(submitBtn, 2);
        jumpRow.Children.Add(submitBtn);

        // Recessed Windows 11 Fluent 2 footer command band: ‹ 上一章 | 下一章 ›   |   目录
        var footerGrid = new Grid { ColumnSpacing = 8 };
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var chapStepRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };

        var prevChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(9, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            Content = MakeChapterStepLabel(L10n.Tr("上一章", "Prev"), leadingChevron: true, ThemeHelper.Brush(p.T1)),
        };
        chapStepRow.Children.Add(prevChapBtn);

        var nextChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 9, 0),
            CornerRadius = new CornerRadius(6),
            Content = MakeChapterStepLabel(L10n.Tr("下一章", "Next"), leadingChevron: false, ThemeHelper.Brush(p.T1)),
        };
        chapStepRow.Children.Add(nextChapBtn);
        Grid.SetColumn(chapStepRow, 0);
        footerGrid.Children.Add(chapStepRow);

        if (!(_leftPaneOpen && _leftPaneTab == "toc"))
        {
            var tocBtnContent = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                VerticalAlignment = VerticalAlignment.Center,
            };
            tocBtnContent.Children.Add(YYIcons.Make("list", 12.5, ThemeHelper.Brush(p.T2)));
            tocBtnContent.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.Tr("目录", "TOC"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            var tocBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(8, 0, 8, 0),
                CornerRadius = new CornerRadius(6),
                Content = tocBtnContent,
            };
            ToolTipService.SetToolTip(tocBtn, L10n.Tr("打开目录栏", "Open table of contents"));
            tocBtn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                OpenLeftPane("toc");
            };
            Grid.SetColumn(tocBtn, 1);
            footerGrid.Children.Add(tocBtn);
        }

        var footerBand = new Border
        {
            Background = ThemeHelper.Brush(footerBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(16, 10, 16, 10),
            Child = footerGrid,
        };

        Action<double, double?>? segRefresh = null;

        void RefreshView()
        {
            double activeFrac = scrubbingFrac ?? bookFrac;
            int activePage = ReaderProgressNavigation.EstimatedPage(activeFrac, totalPages);
            int activePct = (int)Math.Round(activeFrac * 100.0);
            string baseTitle = scrubbingFrac is double sf
                ? (ChapterAtFraction(sf, chapters)?.Title ?? ResolveCurrentChapterTitle())
                : ResolveCurrentChapterTitle();

            var (canPrev, canNext) = ResolveChapterStepAvailability(chapters);
            prevChapBtn.IsEnabled = canPrev;
            nextChapBtn.IsEnabled = canNext;

            inputBox.PlaceholderText = unit == ProgressJumpUnit.Page
                ? L10n.Tr($"输入 1–{totalPages} 页", $"Page 1–{totalPages}")
                : L10n.Tr("输入 0–100%", "0–100%");

            var res = ReaderProgressNavigation.ParseJump(inputBox.Text, unit, totalPages, chapters.Count);
            submitBtn.IsEnabled = res.IsValid;

            if (scrubbingFrac is not null || res.Kind == ProgressJumpResolutionKind.Empty)
            {
                chapTb.Text = baseTitle;
                statTb.Foreground = ThemeHelper.Brush(accentCol);
                statTb.Text = L10n.Tr($"第 {activePage} / {totalPages} 页 · {activePct}%", $"Page {activePage} / {totalPages} · {activePct}%");
                return;
            }

            switch (res.Kind)
            {
                case ProgressJumpResolutionKind.Page:
                    chapTb.Text = ChapterAtFraction(res.Fraction, chapters)?.Title ?? baseTitle;
                    statTb.Foreground = ThemeHelper.Brush(accentCol);
                    statTb.Text = L10n.Tr($"→ 第 {res.Value} 页 · {(int)Math.Round(res.Fraction * 100)}%", $"→ p. {res.Value} · {(int)Math.Round(res.Fraction * 100)}%");
                    break;
                case ProgressJumpResolutionKind.Percent:
                    chapTb.Text = ChapterAtFraction(res.Fraction, chapters)?.Title ?? baseTitle;
                    statTb.Foreground = ThemeHelper.Brush(accentCol);
                    statTb.Text = L10n.Tr($"→ {res.Value}% · 约 {ReaderProgressNavigation.EstimatedPage(res.Fraction, totalPages)} 页", $"→ {res.Value}% · ~p. {ReaderProgressNavigation.EstimatedPage(res.Fraction, totalPages)}");
                    break;
                case ProgressJumpResolutionKind.Chapter:
                    var ch = res.Value >= 0 && res.Value < chapters.Count ? chapters[res.Value] : (NavigableChapter?)null;
                    double cf = ch?.StartFraction ?? 0;
                    int cp = ReaderProgressNavigation.EstimatedPage(cf, totalPages);
                    chapTb.Text = ch?.Title ?? baseTitle;
                    statTb.Foreground = ThemeHelper.Brush(accentCol);
                    statTb.Text = L10n.Tr($"→ 第 {cp} 页 · {(int)Math.Round(cf * 100)}%", $"→ p. {cp} · {(int)Math.Round(cf * 100)}%");
                    break;
                case ProgressJumpResolutionKind.Invalid:
                    chapTb.Text = baseTitle;
                    statTb.Foreground = ThemeHelper.Brush(eink ? p.T1 : p.Danger);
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
        refreshViewRef = RefreshView;

        void Submit()
        {
            var res = ReaderProgressNavigation.ParseJump(inputBox.Text, unit, totalPages, chapters.Count);
            if (!res.IsValid) return;
            inputBox.Text = "";
            ApplyJumpResolution(res, chapters);
            flyoutRef?.Hide();
        }

        // Row 2: Fluent 2 segmented chapter scrubber (negative 8px side margin aligns track flush with header & input)
        var (segBar, refreshBar) = BuildSegmentedProgressBar(
            segments,
            bookFrac,
            ReturnOriginFraction(),
            accentCol,
            trackCol,
            p.Card,
            dark,
            eink,
            compactThumb: false,
            onScrubbingChanged: f =>
            {
                scrubbingFrac = f;
                RefreshView();
            },
            onCommit: f =>
            {
                scrubbingFrac = null;
                bookFrac = f;
                if (!string.IsNullOrEmpty(inputBox.Text)) inputBox.Text = "";
                SeekToFraction(f);
                segRefresh?.Invoke(f, ReturnOriginFraction());
                RefreshView();
            });
        segBar.Margin = new Thickness(-8, -2, -8, -2);
        segRefresh = refreshBar;
        body.Children.Add(segBar);
        body.Children.Add(jumpRow);

        root.Children.Add(body);
        root.Children.Add(footerBand);

        prevChapBtn.Click += (_, _) =>
        {
            double? landed = StepNavigableChapter(forward: false);
            bookFrac = landed ?? CalculateCurrentBookFraction();
            segRefresh?.Invoke(bookFrac, ReturnOriginFraction());
            RefreshView();
        };
        nextChapBtn.Click += (_, _) =>
        {
            double? landed = StepNavigableChapter(forward: true);
            bookFrac = landed ?? CalculateCurrentBookFraction();
            segRefresh?.Invoke(bookFrac, ReturnOriginFraction());
            RefreshView();
        };
        inputBox.TextChanged += (_, _) => RefreshView();
        inputBox.KeyDown += (_, args) =>
        {
            if (args.Key == VirtualKey.Enter) { Submit(); args.Handled = true; }
            else if (args.Key == VirtualKey.Escape) { flyoutRef?.Hide(); args.Handled = true; }
        };
        submitBtn.Click += (_, _) => Submit();

        RefreshView();

        flyoutRef = new Flyout
        {
            Placement = placement,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = root,
        };

        void SyncPresenterTheme()
        {
            if (VisualTreeHelper.GetParent(root) is FlyoutPresenter fp)
            {
                fp.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
                fp.Background = ThemeHelper.Brush(p.Card);
                fp.BorderBrush = ThemeHelper.Brush(eink ? p.T1 : p.Line);
            }
        }

        flyoutRef.Opening += (_, _) => SyncPresenterTheme();
        flyoutRef.Opened += (_, _) =>
        {
            SyncPresenterTheme();
            if (initialEditing) inputBox.Focus(FocusState.Programmatic);
        };

        TrackFloatingFlyout(flyoutRef);
        UiTypography.ApplyTree(root);
        flyoutRef.ShowAt(anchor);
    }

    private static StackPanel MakeChapterStepLabel(string text, bool leadingChevron, Brush fg)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (leadingChevron) sp.Children.Add(YYIcons.Make("chevron-left", 10.5, fg));
        sp.Children.Add(L10n.Skip(new TextBlock { Text = text, FontSize = 12, Foreground = fg, VerticalAlignment = VerticalAlignment.Center }));
        if (!leadingChevron) sp.Children.Add(YYIcons.Make("chevron-right", 10.5, fg));
        return sp;
    }

    // MARK: - TOC Header Live Segmented Progress Track

    private void ResetTocProgressHeaderRefs()
    {
        _tocProgressRefresh = null;
        _tocProgressReadoutRow = null;
        _tocProgressReadoutText = null;
        _tocProgressPageText = null;
        _tocScrubRow = null;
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
            Margin = new Thickness(12, 4, 12, 8),
        };

        var (segBar, refreshSeg) = BuildSegmentedProgressBar(
            segments,
            CalculateCurrentBookFraction(),
            ReturnOriginFraction(),
            accentCol,
            trackCol,
            CurrentPaperChrome?.PaperBg ?? p.Bg,
            dark,
            eink,
            compactThumb: true,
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
        segBar.Margin = new Thickness(-6, 0, -6, 0);
        _tocProgressRefresh = refreshSeg;
        host.Children.Add(segBar);

        // Fixed-height status slot below the scrubber so dragging swaps the live preview in-place
        // without ever inserting content above segBar or shifting the thumb under the cursor.
        var statusHost = new Grid { MinHeight = 20 };

        // Resting clickable readout row: "读到第X章 · Y% ›" (left) + "第 X / Y 页" (right)
        var readoutRow = new Grid
        {
            ColumnSpacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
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

        var jumpTriggerContent = new Grid
        {
            ColumnSpacing = 3,
            VerticalAlignment = VerticalAlignment.Center,
        };
        jumpTriggerContent.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        jumpTriggerContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(readoutText, 0);
        jumpTriggerContent.Children.Add(readoutText);
        var jumpChevron = YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(accentCol));
        jumpChevron.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(jumpChevron, 1);
        jumpTriggerContent.Children.Add(jumpChevron);

        var jumpTriggerBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            HorizontalContentAlignment = HorizontalAlignment.Left,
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
        _tocProgressReadoutRow = readoutRow;
        statusHost.Children.Add(readoutRow);

        // Live scrub readout layer sharing the exact same slot (toggled via Opacity for 0px layout shift)
        var scrubTitle = L10n.Skip(new TextBlock
        {
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var scrubStat = L10n.Skip(new TextBlock
        {
            FontSize = 10.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(accentCol),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var scrubRow = new Grid
        {
            ColumnSpacing = 6,
            Margin = new Thickness(2, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Opacity = 0.0,
            IsHitTestVisible = false,
        };
        scrubRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        scrubRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(scrubTitle, 0);
        Grid.SetColumn(scrubStat, 1);
        scrubRow.Children.Add(scrubTitle);
        scrubRow.Children.Add(scrubStat);
        _tocScrubRow = scrubRow;
        _tocScrubTitleText = scrubTitle;
        _tocScrubStatText = scrubStat;
        statusHost.Children.Add(scrubRow);

        host.Children.Add(statusHost);
        UpdateTocProgressHeader();
        return host;
    }

    private void UpdateTocProgressHeader(double? bookFracOverride = null, string? chapTitleOverride = null)
    {
        if (_disposed || _detail is null) return;
        if ((!_leftPaneOpen || _leftPaneTab != "toc") && _tocScrubbingFraction is null) return;
        if (_tocProgressReadoutText is null && _tocProgressPageText is null && _tocProgressRefresh is null && _tocScrubRow is null) return;

        double activeFrac = _tocScrubbingFraction ?? bookFracOverride ?? CalculateCurrentBookFraction();
        int totalPages = TotalEstimatedBookPages();
        int pageNum = ReaderProgressNavigation.EstimatedPage(activeFrac, totalPages);
        int pct = (int)Math.Round(activeFrac * 100.0);

        bool isScrubbing = _tocScrubbingFraction is not null;
        if (!isScrubbing)
            _tocProgressRefresh?.Invoke(activeFrac, ReturnOriginFraction());

        string? chapTitle = _tocScrubbingFraction is double sf
            ? ChapterAtFraction(sf)?.Title
            : (chapTitleOverride ?? ResolveCurrentChapterTitle());

        if (isScrubbing)
        {
            if (_tocScrubTitleText is not null && _tocScrubStatText is not null)
            {
                string scrubTitle = chapTitle ?? _detail.Summary.Title;
                string scrubStat = L10n.Tr($"{pageNum} 页 · {pct}%", $"p. {pageNum} · {pct}%");
                if (_tocScrubTitleText.Text != scrubTitle) _tocScrubTitleText.Text = scrubTitle;
                if (_tocScrubStatText.Text != scrubStat) _tocScrubStatText.Text = scrubStat;
            }
            if (_tocScrubRow is not null && _tocScrubRow.Opacity != 1.0)
                _tocScrubRow.Opacity = 1.0;
            if (_tocProgressReadoutRow is not null)
            {
                if (_tocProgressReadoutRow.Opacity != 0.0) _tocProgressReadoutRow.Opacity = 0.0;
                if (_tocProgressReadoutRow.IsHitTestVisible) _tocProgressReadoutRow.IsHitTestVisible = false;
            }
            return;
        }

        string? compact = ReaderProgressNavigation.ExtractChapterNumber(chapTitle) ?? chapTitle;

        if (_tocProgressReadoutText is not null)
        {
            string readout;
            if (string.IsNullOrWhiteSpace(compact))
            {
                readout = $"{pct}%";
            }
            else
            {
                string zhLabel = char.IsAsciiLetterOrDigit(compact[0])
                    ? $"读到 {compact} · {pct}%"
                    : $"读到{compact} · {pct}%";
                readout = L10n.Tr(zhLabel, $"{compact} · {pct}%");
            }
            if (_tocProgressReadoutText.Text != readout)
                _tocProgressReadoutText.Text = readout;
        }
        if (_tocProgressPageText is not null)
        {
            string pageText = L10n.Tr($"第 {pageNum} / {totalPages} 页", $"p. {pageNum}/{totalPages}");
            if (_tocProgressPageText.Text != pageText)
                _tocProgressPageText.Text = pageText;
        }
        if (_tocScrubRow is not null && _tocScrubRow.Opacity != 0.0)
            _tocScrubRow.Opacity = 0.0;
        if (_tocProgressReadoutRow is not null)
        {
            if (_tocProgressReadoutRow.Opacity != 1.0) _tocProgressReadoutRow.Opacity = 1.0;
            if (!_tocProgressReadoutRow.IsHitTestVisible) _tocProgressReadoutRow.IsHitTestVisible = true;
        }
    }

    private void HighlightTocChapterForFraction(double? scrubFraction)
    {
        if (_tocListStack is null || _tocListStack.Parent is null) return;
        if (scrubFraction is null)
        {
            _lastScrubTocChapterIdx = int.MinValue;
            UpdateTocCurrentHighlight();
            return;
        }
        var ch = ChapterAtFraction(scrubFraction.Value);
        if (ch is null) return;
        if (ch.Value.Index == _lastScrubTocChapterIdx) return;
        _lastScrubTocChapterIdx = ch.Value.Index;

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

    private void UpdateScrolledEdgeScrubberVisibility(double? bookFracOverride = null)
    {
        if (_disposed || _detail is null || _settings is null) return;
        bool allowed = EffectiveLayoutMode == LayoutMode.Scrolled
            && _detail.Summary.Format != BookFormat.Podcast
            && ListenOnlyCover.Visibility != Visibility.Visible;

        var targetVis = allowed ? Visibility.Visible : Visibility.Collapsed;
        if (ScrolledEdgeScrubberHost.Visibility != targetVis)
            ScrolledEdgeScrubberHost.Visibility = targetVis;
        if (!allowed)
        {
            _edgeScrubDragging = false;
            _edgeScrubHovered = false;
            _edgeScrubAwake = false;
            _edgeScrubFraction = null;
            _edgeScrubHideTimer?.Stop();
            if (EdgeScrubBubble.Visibility != Visibility.Collapsed)
                EdgeScrubBubble.Visibility = Visibility.Collapsed;
            return;
        }

        double curFrac = bookFracOverride ?? CalculateCurrentBookFraction();
        bool woke = false;
        if (!_edgeScrubDragging && _lastObservedEdgeFraction >= 0 && Math.Abs(curFrac - _lastObservedEdgeFraction) > 0.0002)
        {
            WakeScrolledEdgeScrubber(1800, curFrac);
            woke = true;
        }
        _lastObservedEdgeFraction = curFrac;
        if (!woke)
            UpdateScrolledEdgeScrubberVisuals(curFrac);
    }

    private void WakeScrolledEdgeScrubber(int delayMs, double? fracOverride = null)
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
        UpdateScrolledEdgeScrubberVisuals(fracOverride);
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

    private void UpdateScrolledEdgeScrubberVisuals(double? fracOverride = null)
    {
        if (_disposed || ScrolledEdgeScrubberHost.Visibility != Visibility.Visible) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = _settings?.Paper == Paper.Eink || _library.Prefs.GlobalEinkMode;
        Color ink1 = CurrentPaperChrome?.Ink1 ?? ThemeHelper.Palette(dark).T1;
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color accentCol = eink ? ink1 : tc.Accent;

        double visibleFrac = Math.Clamp(_edgeScrubFraction ?? fracOverride ?? CalculateCurrentBookFraction(), 0.0, 1.0);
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
