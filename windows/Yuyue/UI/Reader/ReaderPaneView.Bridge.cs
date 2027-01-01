using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    private (ReaderPoint Start, ReaderPoint End, string Text, ReaderRect Rect)? _activeSelection;
    private Mark? _editingMark;
    private ReaderWord? _editingMarkWord;
    private ReaderRect? _editingMarkRect;
    private Mark? _overlappingSelectionMark;
    private Action? _lastMarkUndoAction;
    private WordLookupResult? _activeWordLookup;
    private ReaderWord? _activeWordMsg;
    private uint? _activeWordSection;
    private Task? _dictEntryInitialization;
    private ulong _dictEntryNavigationId;
    private int _dictEntryVersion;
    private double _dictContentHeight;
    private bool _dictResizing;
    private double _dictResizeStartY;
    private double _dictResizeStartHeight;
    private bool _wordAlreadySaved;
    private int _wheelAccum;
    private bool _ttsFollowPage = true;
    private int? _autoTurnTargetPage;
    private readonly ReaderLivePageTracker _livePageTracker = new();

    partial void TocProbeOnJumpStart(uint section, string? anchor);
    partial void TocProbeOnLoadSectionReturned();
    partial void TocProbeOnReady();
    partial void TocProbeOnNeighborsDone();
    partial void TocProbeOnLanded();
    partial void TocProbeOnDecorated();
    partial void TocProbeOnInitialReady();

    private bool SupportsWritingDirection =>
        _detail is null || _detail.Summary.Format is not (BookFormat.Pdf or BookFormat.Audio or BookFormat.Podcast);

    private bool IsVertical =>
        SupportsWritingDirection && (_settings?.Writing ?? WritingDirection.Auto) switch
        {
            WritingDirection.Vertical => true,
            WritingDirection.Horizontal => false,
            _ => _detail?.Vertical == true,
        };

    private LayoutMode EffectiveLayoutMode =>
        IsVertical ? LayoutMode.Paginated : (_autoLayout ?? _settings?.Mode ?? LayoutMode.Paginated);

    private bool IsPageTurnReducedMotion =>
        YYMotion.IsReducedMotion(_library.Prefs.GlobalEinkMode) || _library.Prefs.EffectivePageTurnStyle() == PageTurnStyle.None;

    /// <summary>
    /// Side margin matching reader.css (<c>column-gap = 2 * --yy-margin</c>, pitch <c>W / cols</c>).
    /// At <c>bodyWidth = 0.5</c> (适中), keeps single-column lines around 46 chars and each spread
    /// column around 31 chars; <c>1.0</c> (窄) widens text to the minimum margin, and <c>0.0</c> (宽)
    /// widens margins / shortens lines.
    /// </summary>
    public static double SideMargin(double width, double fontSize, byte columns, double bodyWidth = 0.5)
    {
        int cols = Math.Max(1, (int)columns);
        double bw = Math.Clamp(bodyWidth, 0.0, 1.0);
        double minMargin = cols == 2
            ? Math.Max(16.0, 38.0 + (0.5 - bw) * 24.0)
            : (width < 520 ? (34.0 - 22.0 * bw) : (54.0 - 32.0 * bw));
        if (bw >= 0.99)
            return Math.Round(minMargin);
        double defaultChars = cols == 2 ? 31.0 : 46.0;
        double narrowChars = cols == 2 ? 24.0 : 34.0;
        double wideChars = cols == 2 ? 46.0 : 62.0;
        double chars = bw <= 0.5
            ? narrowChars + (bw / 0.5) * (defaultChars - narrowChars)
            : defaultChars + ((bw - 0.5) / 0.5) * (wideChars - defaultChars);
        double measure = fontSize * chars;
        return Math.Round(Math.Max(minMargin, (width / cols - measure) / 2.0));
    }

    private PageGeometry BuildGeometry() => BuildGeometry(_settings);

    private PageGeometry BuildGeometry(ReaderSettings settings)
    {
        double width = BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 940;
        byte cols = EffectiveColumnCount();
        double bw = Math.Clamp(settings.BodyWidth, 0.0, 1.0);
        bool scrolledCustom = EffectiveLayoutMode == LayoutMode.Scrolled && _library.Prefs.ReaderScrollWidth is > 0 and <= 100;
        if (EffectiveLayoutMode == LayoutMode.Scrolled)
            cols = 1;
        double margin;
        if (scrolledCustom)
        {
            double minMargin = width < 520 ? (34.0 - 22.0 * bw) : (54.0 - 32.0 * bw);
            double measure = width * _library.Prefs.ReaderScrollWidth / 100.0;
            margin = Math.Round(Math.Max(minMargin, (width - measure) / 2.0));
        }
        else
        {
            margin = SideMargin(width, settings.FontSize, cols, bw);
        }
        var page = new PageGeometry(
            Paging: Paging.Snap,
            Margin: margin,
            Top: 28,
            Bottom: ResolveBaseBottomInset(IsFloatingBottomBar, IsFloatingBarPinned),
            Columns: cols,
            ReducedMotion: IsPageTurnReducedMotion);
        var resolved = YuyueCoreMethods.ResolveReaderGeometry(page, settings.Insets, width,
            BookStage.ActualHeight > 0 ? BookStage.ActualHeight : 720, 0);
        double minBottom = ResolveMinBottomInset(IsFloatingBottomBar, IsFloatingBarPinned);
        return resolved.Bottom < minBottom ? resolved with { Bottom = minBottom } : resolved;
    }

    private void LoadSection(uint section, bool forceReload = false, int? continuousCarry = null, bool syncAudio = false, bool keepPageTurnOverlay = false)
    {
        ResetAutoPage();
        if (forceReload)
        {
            Interlocked.Increment(ref _textRevisionEpoch);
            _revisionWarmTask = null;
            _deferredReadSpans.Clear();
            FlushReadCoverage();
            _textRevisionDigest = null;
            _pendingReadGeneration = null;
            _lastHeardSpot = null;
        }
        else if (section != _currentSection)
        {
            FlushReadCoverage();
        }
        ++_sectionNavigation;
        if (!keepPageTurnOverlay)
        {
            ++_pageTurnToken;
            _pageTurnOverlay.Cancel();
        }
        if (forceReload)
            _pageTurnOverlay.InvalidateSnapshots();
        if (_pendingTocTarget is { } target && target.Section != section)
            _pendingTocTarget = null;
        _pendingContinuousCarry = continuousCarry;
        _preloadedContinuousCarryApplied = false;
        _currentSection = section;
        if (section > _furthestSection) _furthestSection = section;
        _autoTurnTargetPage = null;
        _livePageTracker.Reset();
        _currentSentences = [];
        if (!forceReload && _pager.TryGetPreloadedLayout(section, out var preloadedLayout) && preloadedLayout is not null)
        {
            _layout = preloadedLayout;
            RecordSectionPageSample(section, preloadedLayout.PageCount, preloadedLayout.PageWidth, preloadedLayout.PageHeight);
            if (EffectiveLayoutMode == LayoutMode.Scrolled)
            {
                _currentPage = _pendingEndOfSection ? Math.Max(0, preloadedLayout.PageCount - 1) : 0;
                _scrollProgress = _pendingEndOfSection ? 1.0 : 0.0;
                _currentSentence = _pendingEndOfSection
                    ? Math.Max(0, preloadedLayout.FirstSentenceOn(_currentPage))
                    : (_pendingJumpSentence is int sj && sj > 0 && _pendingTocTarget is null ? sj : 0);
            }
            else if (_pendingEndOfSection)
            {
                _currentPage = Math.Max(0, preloadedLayout.PageCount - 1);
                _scrollProgress = 0;
                _currentSentence = preloadedLayout.FirstSentenceOn(_currentPage);
            }
            else if (_pendingJumpSentence is int jumpSent && jumpSent > 0 && _pendingTocTarget is null)
            {
                _currentPage = Math.Clamp(preloadedLayout.PageOf(jumpSent), 0, Math.Max(0, preloadedLayout.PageCount - 1));
                _scrollProgress = 0;
                _currentSentence = jumpSent;
            }
            else
            {
                _currentPage = 0;
                _scrollProgress = 0;
                _currentSentence = preloadedLayout.FirstSentenceOn(0);
            }
        }
        else
        {
            _currentPage = 0;
            _currentSentence = 0;
            _scrollProgress = 0;
            _layout = null;
        }
        _ = LoadSpokenSentencesAsync(section, _sectionNavigation, syncAudio);

        DismissOverlays();
        UpdateHeaderAndStatus();
        bool activatedPreloaded = _pager.OpenSection(section, forceReload, joinAtEnd: _pendingEndOfSection, continuousCarry: continuousCarry);
        _preloadedContinuousCarryApplied = activatedPreloaded && continuousCarry is not null;
        // Rebuilding the whole TOC tree here froze the UI on large books. Just move the current mark.
        SyncPinnedTocOnLocationChanged();
        if (_leftPaneOpen && _leftPaneTab == "toc") UpdateTocCurrentHighlight();
    }

    private async Task LoadSpokenSentencesAsync(uint section, long navigation, bool syncAudio = false)
    {
        try
        {
            var sentences = await Task.Run(() => _library.GetSpokenSentences(_bookId, section));
            if (!_disposed && navigation == _sectionNavigation)
            {
                _currentSentences = sentences;
                if (syncAudio && _speakingSentence >= 0)
                {
                    _audio.UpdateSentences(sentences);
                    if (_speakingSentence < sentences.Count)
                        TtsLiveSentenceText.Text = sentences[_speakingSentence];
                    StateChanged?.Invoke();
                }
            }
        }
        catch { }
    }

    private async Task JumpToTocAsync(uint section, string? anchor)
    {
        if (!_pager.IsInitialized) return;
        TocProbeOnJumpStart(section, anchor);
        _pendingJumpSentence = null;
        _pendingSearchHighlight = null;
        _pendingEndOfSection = false;
        _pendingTocTarget = (section, anchor);
        long target = ++_tocNavigation;
        if (section != _currentSection || _pager.CurrentSection != section || !_pager.CurrentIsReady)
        {
            if (section != _currentSection)
                LoadSection(section);
            TocProbeOnLoadSectionReturned();
            return;
        }

        long navigation = _sectionNavigation;
        var host = _pager.Current;
        _pendingTocTarget = null;
        DismissOverlays();
        await ScrollToTocTargetAsync(host, anchor, navigation, target);
        TocProbeOnLanded();
    }

    private async Task ScrollToTocTargetAsync(ReaderWebViewHost host, string? anchor, long navigation, long target)
    {
        bool StillCurrent() => !_disposed && navigation == _sectionNavigation && target == _tocNavigation && host == _pager.Current;

        bool found = !string.IsNullOrEmpty(anchor) && await host.ScrollToAnchorAsync(anchor, align: "top");
        if (!StillCurrent()) return;
        if (!found)
            await host.ScrollToStartOfSectionAsync();
        if (!StillCurrent()) return;
        int page = EffectiveLayoutMode == LayoutMode.Paginated ? await host.CurrentPageAsync() : 0;
        int? sentence = await host.CurrentSentenceAsync();
        if (!StillCurrent()) return;
        _currentPage = page;
        _currentSentence = sentence ?? _layout?.FirstSentenceOn(page) ?? 0;
        _livePageTracker.Reset();
        UpdateHeaderAndStatus();
        SaveCurrentProgress();
    }

    private void PushGeometryToReader()
    {
        _pageTurnOverlay.InvalidateSnapshots();
        if (!_pager.IsInitialized) return;
        // The pager also reuses the last payload for new and preloaded sections.
        if (_autoLayout is not null) { PushSettingsToReader(save: false); return; }
        var g = BuildGeometry();
        _ = _pager.ApplySettingsAllAsync(new
        {
            margin = g.Margin,
            marginShift = g.MarginShift,
            top = g.Top,
            bottom = g.Bottom,
            cols = g.Columns,
            motion = g.ReducedMotion ? "reduced" : "full",
        });
    }

    private void PushSettingsToReader(bool save) => _ = PushSettingsToReaderAsync(save);

    private Task PushSettingsToReaderAsync(bool save)
    {
        if (IsVertical) _autoPage.Stop();
        ResetAutoPage();
        if (save)
        {
            if (_ownSettings) _library.SetBookReaderSettings(_bookId, _settings);
            else
            {
                _library.SaveReaderSettings(_settings);
                App.CurrentApp.BroadcastReaderSettingsChanged(this);
            }
        }

        ApplyPaperAndChrome();
        if (!_pager.IsInitialized) return Task.CompletedTask;

        var resolved = PaperAppearance.Resolve(_library, _settings);
        Paper effectivePreset = resolved.Preset;
        string? paperStyle = null;
        string? texture = null;
        string? bgImage = null;
        string? bgImageMode = null;
        double? bgImageOpacity = null;
        if (resolved.Custom is { } cp)
        {
            try
            {
                effectivePreset = YuyueCoreMethods.PaperColors(cp).Preset;
                paperStyle = YuyueCoreMethods.PaperStyle(cp);
                texture = cp.Texture == PaperTexture.None ? null : cp.Texture.ToString().ToLowerInvariant();
                bgImage = _library.PaperImageUrl(cp);
                if (!string.IsNullOrEmpty(bgImage))
                {
                    bgImageMode = PaperAppearance.PaperImageModeCss(cp.BgImageMode);
                    bgImageOpacity = cp.BgImageOpacity ?? 1.0;
                }
            }
            catch { }
        }

        var g = BuildGeometry();
        var readerTint = ThemeHelper.TintReaderArgs(_library.Prefs.TintId);
        return _pager.ApplySettingsAllAsync(new
        {
            paper = PaperAppearance.PaperCssId(effectivePreset),
            paperStyle,
            texture,
            bgImage,
            bgImageMode,
            bgImageOpacity,
            tint = readerTint.TintAttr,
            tintStyle = readerTint.TintStyle,
            eink = _library.Prefs.GlobalEinkMode,
            einkGray = _library.Prefs.GlobalEinkMode && _library.Prefs.GlobalEinkGray,
            mode = EffectiveLayoutMode == LayoutMode.Scrolled ? "scrolled" : "paginated",
            writing = IsVertical ? "vertical" : null,
            paging = "snap",
            fontSize = _settings.FontSize,
            fontWeight = _settings.FontWeight,
            spacingGuide = "",
            lineHeight = _settings.LineHeight,
            paragraphSpacing = _settings.ParagraphSpacing,
            justify = _settings.Justify,
            indent = _settings.Indent,
            font = ResolveFontCssValue(_settings.Font, _settings.FontFace),
            compress = !IsVertical && _settings.Compress,
            inkStyle = ColorRulesDialog.ReadHighlightCss(_settings.ReadHighlight),
            inkColors = ColorRulesDialog.InkColorsCss(_settings.ReadHighlightColor),
            glossSize = ColorRulesDialog.GlossSizeCss(_library.Prefs.GlossSize),
            glossColors = ColorRulesDialog.GlossColorsCss(_library.Prefs.GlossColor),
            hideChapterMeta = _library.Prefs.HideChapterMeta,
            motion = g.ReducedMotion ? "reduced" : "full",
            margin = g.Margin,
            marginShift = g.MarginShift,
            top = g.Top,
            bottom = g.Bottom,
            cols = g.Columns,
        });
    }

    private void PreviewCustomPaper(CustomPaper? draft)
    {
        if (!_pager.IsInitialized) return;
        if (draft is null)
        {
            PushSettingsToReader(save: false);
            return;
        }
        try
        {
            var cols = YuyueCoreMethods.PaperColors(draft);
            string? bgImage = _library.PaperImageUrl(draft);
            _ = _pager.ApplySettingsAllAsync(new
            {
                paper = PaperAppearance.PaperCssId(cols.Preset),
                paperStyle = YuyueCoreMethods.PaperStyle(draft),
                texture = draft.Texture == PaperTexture.None ? null : draft.Texture.ToString().ToLowerInvariant(),
                bgImage,
                bgImageMode = !string.IsNullOrEmpty(bgImage) ? PaperAppearance.PaperImageModeCss(draft.BgImageMode) : null,
                bgImageOpacity = !string.IsNullOrEmpty(bgImage) ? (draft.BgImageOpacity ?? 1.0) : (double?)null,
            });
        }
        catch { }
    }

    private static string QuoteCssFontFamily(string raw)
    {
        var sb = new StringBuilder(raw.Length + 2);
        sb.Append('"');
        foreach (char ch in raw)
        {
            if (ch is '"' or '\\' or '<' or '>' or ';' or '{' or '}') continue;
            sb.Append(ch);
        }
        sb.Append('"');
        return sb.ToString();
    }

    private static string? ResolveFontCssValue(Font? font, string? face)
    {
        static string FallbackVar(Font? f) => f switch
        {
            Font.Sans => "var(--yy-sans)",
            Font.Serif => "var(--yy-serif)",
            Font.Kai => "var(--yy-kaiti)",
            Font.WenKai => "var(--yy-wenkai)",
            Font.Publisher or _ => "var(--yy-p-font)",
        };

        if (!string.IsNullOrWhiteSpace(face))
        {
            string trimmed = face.Trim();
            if (trimmed.StartsWith("local:", StringComparison.OrdinalIgnoreCase))
            {
                string localFamily = trimmed[6..].Trim();
                if (!string.IsNullOrEmpty(localFamily))
                    return $"{QuoteCssFontFamily(localFamily)}, {FallbackVar(font)}";
            }
            if (trimmed.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
            {
                string fileName = trimmed[5..].Trim();
                if (!string.IsNullOrEmpty(fileName) &&
                    !fileName.StartsWith('.') &&
                    !fileName.Contains('/') &&
                    !fileName.Contains('\\') &&
                    !fileName.Contains('"') &&
                    !fileName.Contains('\''))
                {
                    return $"{QuoteCssFontFamily($"yy-file:{fileName}")}, {FallbackVar(font)}";
                }
            }
            if (string.Equals(trimmed, "wenkai", StringComparison.OrdinalIgnoreCase))
                return "wenkai";
            if (string.Equals(trimmed, "notoserif", StringComparison.OrdinalIgnoreCase))
                return $"\"yy-notoserif\", {FallbackVar(font ?? Font.Serif)}";
            if (string.Equals(trimmed, "notosans", StringComparison.OrdinalIgnoreCase))
                return $"\"yy-notosans\", {FallbackVar(font ?? Font.Sans)}";

            var pack = YuyueCoreMethods.FontCatalog()
                .FirstOrDefault(p => string.Equals(p.Id, trimmed, StringComparison.OrdinalIgnoreCase));
            if (pack is not null)
            {
                Font packFb = font ?? pack.Kind switch
                {
                    FontKind.Hei => Font.Sans,
                    FontKind.Kai or FontKind.Hand => Font.Kai,
                    _ => Font.Serif,
                };
                return $"{QuoteCssFontFamily($"yy-{pack.Id}")}, {FallbackVar(packFb)}";
            }
        }
        return font switch
        {
            Font.Sans => "sans",
            Font.Serif => "serif",
            Font.Kai => "kai",
            Font.WenKai => "wenkai",
            Font.Publisher => "publisher",
            _ => null,
        };
    }

    private async Task ApplySectionBubblesAsync()
    {
        _pageTurnOverlay.InvalidateSnapshots();
        uint targetSection = _currentSection;
        try
        {
            if (_bubblesOn)
            {
                var lines = await Task.Run(() => _library.Core.SectionBubbles(_bookId, targetSection));
                if (_disposed || _currentSection != targetSection) return;
                _sectionBubbles = lines;
                if (_pager.IsInitialized) await _pager.Current.SetBubblesAsync(lines);
                if (lines.Length > 0 && _library.Companion.IsConfigured)
                    CastScriptWorker.EnsureAttributed(_library, _bookId, targetSection, prefetchNext: false);
            }
            else
            {
                _sectionBubbles = [];
                if (_pager.IsInitialized) await _pager.Current.SetBubblesAsync(null);
            }
        }
        catch { }
    }

    private int _colorLayersRevision;

    private async Task DecorateSectionHostAsync(ReaderWebViewHost host, uint section)
    {
        try
        {
            int colorRev = _colorLayersRevision;
            bool bubblesOn = _bubblesOn;
            bool isForeign = IsForeignBook();
            bool markVocab = (isForeign || _translationsActive) && _library.Prefs.ForeignMarkVocab;
            bool glossEnabled = isForeign && _library.Prefs.ForeignGlossEnabled;
            byte glossLevel = Math.Clamp(_library.Prefs.GlossLevel, (byte)2, (byte)6);
            bool glossVocabOnly = _library.Prefs.GlossVocabOnly;
            string bookId = _bookId;

            // Fetch all SQLite/Rust section decorations in one background task (zero UI-thread SQLite lock).
            var fetched = await Task.Run(() =>
            {
                BubbleLine[]? bubbles = null;
                if (bubblesOn)
                {
                    try { bubbles = _library.Core.SectionBubbles(bookId, section); }
                    catch { bubbles = []; }
                }
                List<Mark> marks;
                try { marks = _library.GetMarks(bookId).Where(m => m.Section == section).ToList(); }
                catch { marks = []; }

                SectionColorLayer[] colorLayers;
                try { colorLayers = _library.Core.SectionColorLayers(bookId, section); }
                catch { colorLayers = []; }

                string[]? vocabWords = null;
                if (markVocab)
                {
                    try { vocabWords = _library.GetWords().Where(w => !w.Known).Select(w => w.Word).ToArray(); }
                    catch { vocabWords = []; }
                }

                Gloss[]? glosses = null;
                if (glossEnabled)
                {
                    try { glosses = _library.GetGlosses(bookId, section, glossLevel, glossVocabOnly).ToArray(); }
                    catch { glosses = []; }
                }

                return (bubbles, marks, colorLayers, vocabWords, glosses);
            });
            if (_disposed) return;

            var tasks = new List<Task>(10)
            {
                host.SetUiAsync(L10n.IsEnglish ? "en" : L10n.IsTraditional ? "zh-Hant" : "zh"),
                host.SetStepModeAsync(_audio.StepBySentence && _ttsSessionActive),
            };

            if (bubblesOn)
            {
                var lines = fetched.bubbles ?? [];
                if (section == _currentSection) _sectionBubbles = lines;
                tasks.Add(host.SetBubblesAsync(lines));
            }
            else
            {
                if (section == _currentSection) _sectionBubbles = [];
                tasks.Add(host.SetBubblesAsync(null));
            }

            if (_pairedMap is not null)
            {
                try
                {
                    var secRows = _pairedMap.Rows.Where(r => r.Section == section).ToArray();
                    var unread = secRows.Where(r => r.By == SyncBy.Unread).Select(r => (int)r.Sentence).ToArray();
                    tasks.Add(host.SetUnreadAsync(unread.Length > 0 ? unread : null, unread.Length > 0 ? L10n.Tr("录音略过", "Unread in audio") : null));
                    var unsure = secRows.Where(r => r.By == SyncBy.Spread || r.Conf < 90).Select(r => (int)r.Sentence).OrderBy(x => x).ToArray();
                    if (unsure.Length > 0) tasks.Add(host.SetFlagAsync(unsure[0], unsure[^1]));
                    else tasks.Add(host.SetFlagAsync(null));
                }
                catch { }
            }

            tasks.Add(host.SetMarksAsync(fetched.marks));
            tasks.Add(PushChapterSummaryToHostAsync(host, section));
            if (colorRev == _colorLayersRevision)
                tasks.Add(host.SetColorLayersAsync(fetched.colorLayers));
            tasks.Add(host.SetLookupAsync(
                on: isForeign && _library.Prefs.ForeignLookup,
                translate: isForeign && _library.Prefs.ForeignLookup,
                translationLookup: _library.Prefs.ForeignLookup));
            tasks.Add(host.SetVocabAsync(markVocab ? (fetched.vocabWords ?? []) : []));
            if (isForeign)
            {
                tasks.Add(host.SetGlossesAsync(fetched.glosses ?? []));
            }

            await Task.WhenAll(tasks);
            if (_disposed) return;

            if (_translationsActive)
            {
                var paragraphs = await host.GetForeignParagraphsAsync();
                if (paragraphs.Count > 0 && !_disposed)
                {
                    string preferred = _library.Prefs.TranslateBilingualEngine;
                    var providers = _library.GetTranslateProviders().Where(x => x.Enabled).ToArray();
                    var chosenProvider = providers.FirstOrDefault(x => x.Id == preferred);
                    bool useChineseMt = UsesChineseMt(providers, chosenProvider, preferred);
                    bool effectiveBaihua = IsChineseBaihuaMode() && !useChineseMt;
                    string targetLang = ResolveSectionTargetLang(useChineseMt);

                    var cache = await Task.Run(LoadTranslationCache);
                    var cachedItems = new List<(int Last, string Text)>();
                    foreach (var para in paragraphs)
                    {
                        if (string.IsNullOrWhiteSpace(para.text)) continue;
                        string key = TranslationCacheKey(section, para.last, para.text, effectiveBaihua, targetLang);
                        if (cache.TryGetValue(key, out var cached) && !string.IsNullOrWhiteSpace(cached))
                            cachedItems.Add((para.last, cached));
                    }
                    if (cachedItems.Count > 0 && !_disposed)
                    {
                        CacheSectionTranslationsForCaption(section, cachedItems);
                        await host.SetTranslationsAsync(cachedItems, _translateOnly, targetLang);
                    }
                }
            }
        }
        catch { }
    }

    private async Task RefreshSectionOverlaysAsync()
    {
        if (!_pager.IsInitialized) return;
        _pageTurnOverlay.InvalidateSnapshots();
        await DecorateSectionHostAsync(_pager.Current, _currentSection);
    }

    public async Task RefreshColorLayersAsync()
    {
        if (_disposed || !_pager.IsInitialized) return;
        int rev = ++_colorLayersRevision;
        _pageTurnOverlay.InvalidateSnapshots();
        await _pager.ForEachReadySlotAsync(async (host, sec) =>
        {
            try
            {
                var layers = await Task.Run(() => _library.Core.SectionColorLayers(_bookId, sec));
                if (!_disposed && rev == _colorLayersRevision) await host.SetColorLayersAsync(layers);
            }
            catch { }
        });
    }

    private bool IsForeignBook()
    {
        string lang = _detail.Summary.Language ?? "";
        return !string.IsNullOrWhiteSpace(lang) && !lang.StartsWith("zh", StringComparison.OrdinalIgnoreCase);
    }

    private async Task<bool> TryOpenMarkCardAsync(string? markId, ReaderRect? fallbackRect, bool pulseHandles = false, ReaderWord? tappedWord = null)
    {
        if (string.IsNullOrEmpty(markId)) return false;
        var found = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == markId);
        if (found is null) return false;
        _editingMark = found;
        _editingMarkWord = tappedWord is { } tw && !string.IsNullOrWhiteSpace(tw.Text) ? tw : null;
        _overlappingSelectionMark = null;
        _activeSelection = null;
        if (_pager.IsInitialized)
            _ = _pager.Current.SetActiveMarkAsync(found.Id, pulseHandles);
        var rect = fallbackRect
            ?? await _pager.Current.MarkRectAsync(found.Id)
            ?? new ReaderRect { X = 260, Y = 180, Width = 80, Height = 24 };
        if (_disposed) return true;
        ShowSelectionCard(rect, existingMark: found, tappedWord: _editingMarkWord);
        return true;
    }

    private long _settlingInitialNavigation = -1;

    private bool IsSettlingInitialTarget =>
        _settlingInitialNavigation == _sectionNavigation
        || _pendingTocTarget is not null
        || _pendingContinuousCarry is not null
        || _pendingEndOfSection
        || _pendingJumpSentence is not null;

    private async void OnReaderMessage(ReaderMessage msg)
    {
        if (_disposed || _pager.CurrentSection != _currentSection) return;

        try
        {
            if (msg.Type is "tap" or "selection" or "wheel" or "winKey")
                PaneActivated?.Invoke();

            switch (msg.Type)
            {
                case "ready":
                case "layout":
                    ResetAutoPage();
                    _layout = new SectionLayout(msg.PageCount ?? 1, msg.SentencePages, msg.PageFirstSentence, msg.PageWidth ?? 0, msg.PageHeight ?? 0);
                    RecordSectionPageSample(_currentSection, _layout.PageCount, _layout.PageWidth, _layout.PageHeight);
                    _livePageTracker.Reset();
                    if (msg.Type == "ready")
                    {
                        uint sectionAtStart = _currentSection;
                        long navigation = _sectionNavigation;
                        var host = _pager.Current;
                        if (msg.Section != sectionAtStart) return;
                        // Do not re-apply typography here: core already wrote it into the HTML, and
                        // applySettings used to force a full relayout before the TOC/search jump.
                        _settlingInitialNavigation = navigation;
                        try
                        {
                            TocProbeOnReady();
                            await _pager.SyncContinuousNeighborsAsync();
                            TocProbeOnNeighborsDone();
                            if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
                            if (_pendingTocTarget is { } target && target.Section == sectionAtStart)
                            {
                                _pendingTocTarget = null;
                                _pendingContinuousCarry = null;
                                await ScrollToTocTargetAsync(host, target.Anchor, navigation, _tocNavigation);
                                TocProbeOnLanded();
                                if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
                            }
                            else if (_pendingContinuousCarry is int carry)
                            {
                                _pendingContinuousCarry = null;
                                bool alreadyApplied = _preloadedContinuousCarryApplied;
                                _preloadedContinuousCarryApplied = false;
                                bool fromEnd = _pendingEndOfSection;
                                _pendingEndOfSection = false;
                                if (!alreadyApplied)
                                {
                                    await host.ScrollToSectionEdgeAsync(fromEnd, carry);
                                    if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
                                }
                                _currentSentence = await host.CurrentSentenceAsync() ?? 0;
                            }
                            else if (_pendingEndOfSection)
                            {
                                _pendingEndOfSection = false;
                                int pageCount = _layout?.PageCount ?? 1;
                                _currentPage = Math.Max(0, pageCount - 1);
                                await _pager.Current.ScrollToSectionEdgeAsync(atEnd: true);
                                if (_disposed || _currentSection != sectionAtStart) return;
                                _currentSentence = _layout?.FirstSentenceOn(_currentPage) ?? Math.Max(0, _currentSentences.Count - 1);
                                if (EffectiveLayoutMode == LayoutMode.Scrolled) _scrollProgress = 1.0;
                            }
                            else if (_pendingJumpSentence is int jumpS)
                            {
                                _pendingJumpSentence = null;
                                int clampedS = Math.Max(0, jumpS);
                                if (clampedS > 0)
                                {
                                    await _pager.Current.ScrollToSentenceAsync(clampedS, animated: false, align: "top");
                                    if (_disposed || _currentSection != sectionAtStart) return;
                                    _currentSentence = clampedS;
                                    _currentPage = EffectiveLayoutMode == LayoutMode.Paginated
                                        ? await _pager.Current.CurrentPageAsync()
                                        : (_layout?.PageOf(clampedS) ?? 0);
                                }
                                else
                                {
                                    // Sentence 0 opens at the very start of the section (matching Apple/Android `.start`)
                                    // so an opening cover/hero image on Page 0 is never skipped.
                                    await _pager.Current.ScrollToSectionEdgeAsync(atEnd: false);
                                    if (_disposed || _currentSection != sectionAtStart) return;
                                    _currentSentence = 0;
                                    _currentPage = 0;
                                }
                            }
                        }
                        finally
                        {
                            if (_settlingInitialNavigation == navigation)
                                _settlingInitialNavigation = -1;
                        }

                        UpdateHeaderAndStatus();
                        await DecorateSectionHostAsync(host, sectionAtStart);
                        TocProbeOnDecorated();
                        TocProbeOnInitialReady();
                        if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;

                        if (!string.IsNullOrWhiteSpace(_pendingSearchHighlight))
                        {
                            string q = _pendingSearchHighlight;
                            _pendingSearchHighlight = null;
                            await _pager.Current.SetHitsAsync(q);
                            if (_disposed || _currentSection != sectionAtStart) return;
                        }

                        if (_pendingSourceSpan is { } srcSpan && srcSpan.Section == sectionAtStart)
                        {
                            _pendingSourceSpan = null;
                            await _pager.Current.SetSourceSpanAsync(srcSpan);
                            if (_disposed || _currentSection != sectionAtStart) return;
                        }

                        if (_pendingPairedActive is { } paired && paired.Section == _currentSection)
                        {
                            _pendingPairedActive = null;
                            _speakingSentence = paired.Sentence;
                            await _pager.Current.SetActiveAsync(paired.Sentence, paired.DurMs, paired.ElapsedMs, paired.Playing, paired.Words);
                            if (_disposed || _currentSection != sectionAtStart) return;
                            if (paired.Sentence >= 0 && paired.Sentence < _currentSentences.Count)
                                TtsLiveSentenceText.Text = _currentSentences[paired.Sentence];
                            UpdateTtsBarVisuals();
                        }

                        if (navigation == _sectionNavigation && host == _pager.Current) _bookOpening.Stop();
                        // Defer preloading neighbor sections until after the active chapter is decorated and revealed.
                        _ = _pager.PreloadNeighborsAsync(_currentSection);

                        if (_autoListenOnReady)
                        {
                            _autoListenOnReady = false;
                            StartListenFromCurrentPage();
                        }

                        if (_translationsActive && CanTranslateBook())
                        {
                            _ = ApplyCurrentSectionTranslationsAsync();
                        }

                    }
                    UpdateHeaderAndStatus();
                    break;

                case "page":
                {
                    int settledPage = Math.Max(0, msg.Page ?? 0);
                    if (_layout is not null)
                        settledPage = Math.Clamp(settledPage, 0, Math.Max(0, _layout.PageCount - 1));

                    var decision = _livePageTracker.EvaluateSettledPage(settledPage);
                    if (decision.Action == SettledPageAction.VerifyWithWebView)
                    {
                        long navAtCheck = _sectionNavigation;
                        var hostAtCheck = _pager.Current;
                        int livePage = await hostAtCheck.CurrentPageAsync();
                        if (_disposed || navAtCheck != _sectionNavigation || hostAtCheck != _pager.Current) return;
                        if (!_livePageTracker.ConfirmVerifiedSettledPage(settledPage, livePage))
                            break;
                    }

                    if (_currentPage != settledPage) ResetAutoPage();
                    _currentPage = settledPage;
                    _currentSentence = _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence;
                    RecordRestReminderActivity();
                    SyncPinnedTocOnLocationChanged();
                    if (_autoTurnTargetPage == _currentPage)
                    {
                        _autoTurnTargetPage = null;
                    }
                    else if (decision.ShouldApplyTurnSideEffects)
                    {
                        TickReturnPillTurn();
                        if (_audio.IsPlaying && _speakingSentence >= 0 && _layout is not null)
                        {
                            _autoTurnTargetPage = null;
                            _ttsFollowPage = _currentPage == _layout.PageOf(_speakingSentence);
                        }
                    }
                    UpdateHeaderAndStatus();
                    if (_leftPaneOpen && _leftPaneTab == "toc") UpdateTocCurrentHighlight();
                    SaveCurrentProgress();
                    break;
                }

                case "winPage":
                {
                    if (EffectiveLayoutMode == LayoutMode.Paginated && msg.Page is int livePg && livePg >= 0)
                    {
                        int clamped = _layout is not null
                            ? Math.Clamp(livePg, 0, Math.Max(0, _layout.PageCount - 1))
                            : livePg;
                        if (_livePageTracker.ShouldAcceptLivePage(clamped, msg.Seq ?? 0) && clamped != _currentPage)
                        {
                            ResetAutoPage();
                            _currentPage = clamped;
                            _currentSentence = _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence;
                            RecordRestReminderActivity();
                            SyncPinnedTocOnLocationChanged();
                            UpdateHeaderAndStatus();
                            if (_leftPaneOpen && _leftPaneTab == "toc") UpdateTocCurrentHighlight();
                        }
                    }
                    break;
                }

                case "winScroll":
                {
                    if (EffectiveLayoutMode == LayoutMode.Scrolled
                        && msg.Progress is double liveProg
                        && _livePageTracker.ShouldAcceptLiveScroll(msg.Seq ?? 0))
                    {
                        double clamped = Math.Clamp(liveProg, 0.0, 1.0);
                        if (Math.Abs(clamped - _scrollProgress) >= 0.0005)
                        {
                            _scrollProgress = clamped;
                            if (_layout is not null)
                            {
                                _currentPage = Math.Clamp(
                                    (int)Math.Round(clamped * Math.Max(0, _layout.PageCount - 1)),
                                    0,
                                    Math.Max(0, _layout.PageCount - 1));
                            }
                            UpdateHeaderAndStatus();
                        }
                    }
                    break;
                }

                case "scroll":
                    if (IsSettlingInitialTarget) break;
                    RecordRestReminderActivity();
                    if (msg.Sentence is int scrollSent && scrollSent >= 0)
                        _currentSentence = scrollSent;
                    if (msg.Progress is double scrollProg)
                        _scrollProgress = Math.Clamp(scrollProg, 0.0, 1.0);
                    if (_layout is not null)
                    {
                        if (msg.Sentence is int sIdx && sIdx >= 0)
                            _currentPage = _layout.PageOf(sIdx);
                        else if (msg.Progress is double sp2)
                            _currentPage = Math.Clamp((int)Math.Round(sp2 * Math.Max(0, _layout.PageCount - 1)), 0, Math.Max(0, _layout.PageCount - 1));
                    }
                    SyncPinnedTocOnLocationChanged();
                    UpdateHeaderAndStatus();
                    if (_leftPaneOpen && _leftPaneTab == "toc") UpdateTocCurrentHighlight();
                    SaveCurrentProgress();
                    if (EffectiveLayoutMode == LayoutMode.Scrolled && _autoPage.Mode == AutoPageMode.Off
                        && _library.NextSection(_bookId, _currentSection) is null
                        && _currentSentences.Count > 0
                        && _currentSentence >= Math.Max(0, _currentSentences.Count - 2))
                    {
                        _ = MaybeOfferFinishedSheetAsync();
                    }
                    break;

                case "activePage":
                    if (msg.Page is int pg && pg >= 0 && EffectiveLayoutMode == LayoutMode.Paginated && (_audio.IsPlaying || _ttsSessionActive) && _ttsFollowPage && pg != _currentPage)
                    {
                        await JumpToPageAsync(pg);
                    }
                    break;

                case "selection":
                    if (msg.Start is not null && msg.End is not null && !string.IsNullOrWhiteSpace(msg.Text) && msg.Rect is not null)
                    {
                        PauseAutoPage();
                        string trimmedText = msg.Text.Trim();
                        var selStart = new TextPoint((uint)Math.Max(0, msg.Start.S), (uint)Math.Max(0, msg.Start.O));
                        var selEnd = new TextPoint((uint)Math.Max(0, msg.End.S), (uint)Math.Max(0, msg.End.O));
                        var match = MarkLookup.FindSelectionMarkMatch(_library.GetMarks(_bookId), _currentSection, selStart, selEnd, trimmedText);
                        if (match.ExactOrContained is { } matchedMark)
                        {
                            _activeSelection = null;
                            _overlappingSelectionMark = null;
                            _editingMark = matchedMark;
                            if (_pager.IsInitialized)
                                _ = _pager.Current.SetActiveMarkAsync(matchedMark.Id);
                            ShowSelectionCard(msg.Rect, existingMark: matchedMark);
                        }
                        else
                        {
                            if (_editingMark is not null && _pager.IsInitialized)
                                _ = _pager.Current.SetActiveMarkAsync(null);
                            _editingMark = null;
                            _overlappingSelectionMark = match.Overlapping;
                            _activeSelection = (msg.Start, msg.End, trimmedText, msg.Rect);
                            ShowSelectionCard(msg.Rect, existingMark: null, overlappingMark: match.Overlapping);
                        }
                    }
                    else
                    {
                        DismissOverlays();
                    }
                    break;

                case "mark":
                    await TryOpenMarkCardAsync(msg.Mark, msg.Rect);
                    break;

                case "markDrag":
                    if (SelectionCard.Visibility == Visibility.Visible)
                    {
                        bool dragging = msg.Dragging == true;
                        SelectionCard.Opacity = dragging ? 0 : 1;
                        SelectionCard.IsHitTestVisible = !dragging;
                    }
                    break;

                case "markRange":
                    if (!string.IsNullOrEmpty(msg.Id) && msg.Start is not null && msg.End is not null && !string.IsNullOrWhiteSpace(msg.Text))
                    {
                        ApplyMarkRangeFromReader(msg.Id, msg.Start, msg.End, msg.Text.Trim(), msg.Rect);
                    }
                    break;

                case "chapterSummary":
                    if (!string.IsNullOrWhiteSpace(msg.Action))
                    {
                        HandleChapterSummaryWebAction(msg.Action, msg.Section ?? _currentSection);
                    }
                    break;

                case "visibleTextRanges":
                    // Spec §2: Record read coverage ONLY after 1-second foreground dwell confirmation.
                    if (_companionReturnSpot is null
                        && msg.Confirmed == true
                        && msg.Section is uint visSec
                        && visSec == _currentSection
                        && _pager.IsInitialized
                        && _pager.CurrentSection == visSec
                        && (msg.LayoutGeneration is not int lg || _pager.Current.LayoutGeneration == 0 || lg == _pager.Current.LayoutGeneration)
                        && msg.Spans is { Length: > 0 } visSpans)
                    {
                        if (_pendingCoverageReturn is { } target)
                        {
                            if (visSec != target.Section || !visSpans.Any(sp => sp.Start.S <= target.Sentence && target.Sentence <= sp.End.S)) break;
                            _pendingCoverageReturn = null;
                        }
                        var spansToAdd = new List<TextSpan>(visSpans.Length);
                        foreach (var sp in visSpans)
                        {
                            if (sp.Start.S < 0 || sp.Start.O < 0 || sp.End.S < 0 || sp.End.O < 0) continue;
                            spansToAdd.Add(new TextSpan(
                                visSec,
                                new TextPoint((uint)sp.Start.S, (uint)sp.Start.O),
                                new TextPoint((uint)sp.End.S, (uint)sp.End.O)));
                        }
                        if (spansToAdd.Count == 0) break;
                        if (!string.IsNullOrEmpty(_textRevisionDigest))
                        {
                            string bookId = _bookId;
                            string rev = _textRevisionDigest;
                            int expectedEpoch = Volatile.Read(ref _textRevisionEpoch);
                            var uiQueue = DispatcherQueue;
                            _ = Task.Run(() =>
                            {
                                string? generation = null;
                                try
                                {
                                    if (Volatile.Read(ref _textRevisionEpoch) == expectedEpoch)
                                        generation = _library.Core.ReadCoverageGeneration(bookId, rev);
                                }
                                catch { }
                                if (generation is null) return;
                                uiQueue.TryEnqueue(() =>
                                {
                                    if (_disposed || Volatile.Read(ref _textRevisionEpoch) != expectedEpoch) return;
                                    EnqueueReadSpans(spansToAdd, generation);
                                });
                            });
                        }
                        else
                        {
                            if (_deferredReadSpans.Count < 128)
                                _deferredReadSpans.AddRange(spansToAdd);
                            WarmTextRevisionIfNeeded();
                        }
                    }
                    break;

                case "word":
                    if (msg.Word is { } w && !string.IsNullOrWhiteSpace(w.Text))
                    {
                        ShowWordLookupCard(w);
                    }
                    break;

                case "link":
                    if (msg.Link is { } link)
                    {
                        HandleReaderLink(link, msg.Rect);
                    }
                    break;

                case "tap":
                {
                    DismissFloatingPeekOnPageInteraction();
                    if (_autoPage.ShouldPauseForTap(msg))
                    {
                        ShowMoreCard(showingAutoPage: true);
                        break;
                    }
                    ReaderRect? tapRect = msg.Rect ?? (msg.X is double rx && msg.Y is double ry
                        ? new ReaderRect { X = rx - 20, Y = ry - 10, Width = 40, Height = 20 }
                        : null);
                    if (WordCard.Visibility == Visibility.Visible || SentenceCard.Visibility == Visibility.Visible)
                    {
                        if (ResolveWordLookupTap(
                            WordCard.Visibility == Visibility.Visible,
                            _activeWordMsg,
                            _activeWordSection,
                            msg.Word,
                            _currentSection,
                            hasLink: msg.Link is not null,
                            hasMark: !string.IsNullOrEmpty(msg.Mark)) == WordLookupTapAction.LookUp
                            && msg.Word is { } nextWord)
                        {
                            ShowWordLookupCard(nextWord);
                        }
                        else
                        {
                            DismissOverlays();
                        }
                        break;
                    }
                    if (msg.Link is { } tapLink)
                    {
                        HandleReaderLink(tapLink, tapRect);
                        break;
                    }
                    if (!string.IsNullOrEmpty(msg.Mark))
                    {
                        var markRect = msg.Rect ?? await _pager.Current.MarkRectAsync(msg.Mark) ?? tapRect;
                        if (_disposed) return;
                        if (await TryOpenMarkCardAsync(msg.Mark, markRect, tappedWord: msg.Word))
                            break;
                    }
                    if (HasOpenOverlay())
                    {
                        DismissOverlays();
                        break;
                    }
                    if (msg.Word is { } tapWord && !string.IsNullOrWhiteSpace(tapWord.Text))
                    {
                        ShowWordLookupCard(tapWord);
                        break;
                    }
                    if (msg.Image is { } tapImage && !string.IsNullOrWhiteSpace(tapImage.Src))
                    {
                        ShowImageLightbox(tapImage);
                        break;
                    }
                    if (_audio is not null && _audio.StepBySentence && msg.Sentence is int stepTapSentence && stepTapSentence >= 0)
                    {
                        StartListenFromSentence(stepTapSentence);
                        break;
                    }
                    if (msg.X is double tx && EffectiveLayoutMode == LayoutMode.Paginated)
                    {
                        double stageW = msg.Width is double mw && mw > 0 ? mw : BookStage.ActualWidth;
                        double stageH = msg.Height is double mh && mh > 0 ? mh : BookStage.ActualHeight;
                        double ty = msg.Y ?? stageH * 0.5;
                        switch (TapTurnZoneHelper.ResolveAction(
                            _library.Prefs.EffectiveTapTurnZone(),
                            tx,
                            ty,
                            stageW,
                            stageH,
                            rtl: IsVertical,
                            swapHorizontal: _library.Prefs.TapTurnSwap))
                        {
                            case TapTurnAction.Prev:
                                await PrevPageOrSectionAsync();
                                break;
                            case TapTurnAction.Next:
                                await NextPageOrSectionAsync();
                                break;
                        }
                    }
                    break;
                }

                case "wheel":
                    if (msg.Ctrl == true && msg.DeltaY is double dy)
                    {
                        // Native Windows Ctrl+Wheel real-time reading font size zoom!
                        AdjustFontSize(dy < 0 ? +1 : -1, debounced: true);
                    }
                    else if (EffectiveLayoutMode == LayoutMode.Paginated && msg.DeltaY is double pdy)
                    {
                        _wheelAccum += pdy > 0 ? 1 : -1;
                        if (Math.Abs(_wheelAccum) >= 1)
                        {
                            bool forward = _wheelAccum > 0;
                            _wheelAccum = 0;
                            if (forward) await NextPageOrSectionAsync();
                            else await PrevPageOrSectionAsync();
                        }
                    }
                    break;

                case "continuousEdge":
                {
                    if (IsSettlingInitialTarget || EffectiveLayoutMode != LayoutMode.Scrolled || msg.DeltaY is not double direction) break;
                    bool backward = direction < 0;
                    uint? target = backward ? _library.PreviousSection(_bookId, _currentSection) : _library.NextSection(_bookId, _currentSection);
                    if (target is uint chapter)
                    {
                        if (!backward && _autoPage.Mode == AutoPageMode.Running && IsAutoChapterBoundary(chapter))
                        {
                            _autoPage.Stop();
                            break;
                        }
                        _pendingTocTarget = null;
                        _pendingJumpSentence = null;
                        _pendingEndOfSection = backward;
                        LoadSection(chapter, continuousCarry: msg.Offset ?? 0);
                    }
                    break;
                }
                case "doubleTap":
                    if (IsForeignBook() && msg.Sentence is int tappedSentence)
                    {
                        DismissOverlays();
                        await ShowSentenceTranslationCardAsync(tappedSentence, msg.X, msg.Y);
                    }
                    break;

                case "bubble":
                    if (msg.Line is int lineIdx && msg.X is double bx && msg.Y is double by)
                    {
                        if (lineIdx >= 0 && lineIdx < _sectionBubbles.Length)
                        {
                            ShowBubbleSpeakerFlyout(_sectionBubbles[lineIdx], msg.Choice, new Point(bx, by));
                        }
                    }
                    break;

                case "context":
                case "winContext":
                    if (msg.X is double rcx && msg.Y is double rcy)
                        ShowPageContextMenu(new Point(rcx, rcy), targetSentence: msg.Sentence, targetOffset: msg.Offset, targetMarkId: msg.Mark, targetWord: msg.Word);
                    break;

                case "winKey":
                    HandleForwardedWebViewKey(msg);
                    break;

                case "winEdgeHover":
                    OnWebViewEdgeHover(msg.Bottom == true);
                    break;
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"[ReaderPaneView] OnReaderMessage({msg.Type}) error: {ex}");
        }
    }

    private void HandleForwardedWebViewKey(ReaderMessage msg)
    {
        if (ShadowingOverlayHost.Visibility == Visibility.Visible)
        {
            if (msg.Key == "Escape") CloseShadowingOverlay();
            return;
        }
        if (ImageLightboxHost.Visibility == Visibility.Visible)
        {
            if (msg.Key == "Escape") CloseImageLightbox();
            else if (msg.Key is "+" or "=") _activeImageLightbox?.StepZoomBy(zoomIn: true);
            else if (msg.Key == "-") _activeImageLightbox?.StepZoomBy(zoomIn: false);
            else if (msg.Key == "0") _activeImageLightbox?.ResetZoom();
            return;
        }
        bool ctrl = msg.Ctrl == true;
        bool shift = msg.Shift == true;
        bool alt = msg.Alt == true;
        string k = msg.Key ?? "";
        string c = msg.Code ?? "";

        if (k == "Escape")
        {
            if (ListenOnlyCover.Visibility == Visibility.Visible)
                ExitListenOnly_Click(this, new RoutedEventArgs());
            else if (HasOpenOverlay())
                DismissOverlays();
            else if (_rightPaneOpen)
            {
                _rightPaneOpen = false;
                ApplyDockedPanesLayout();
            }
            else if (_isFullScreen)
                _ownerWindow.SetFullScreen(false);
            return;
        }
        if (ctrl && !alt && !shift && (k == "z" || k == "Z"))
        {
            TryUndoLastMarkAction();
            return;
        }
        if (!ctrl && !alt && !shift && (k == "Delete" || k == "Backspace") && (_editingMark ?? _overlappingSelectionMark) is { } keyDelMark)
        {
            DeleteMarkWithUndo(keyDelMark);
            return;
        }
        if (!ctrl && !alt && (_activeSelection is not null || _editingMark is not null))
        {
            if (k == "1" || c == "Numpad1") { ApplySelectionStyle(MarkStyle.Yellow); return; }
            if (k == "2" || c == "Numpad2") { ApplySelectionStyle(MarkStyle.Blue); return; }
            if (k == "3" || c == "Numpad3") { ApplySelectionStyle(MarkStyle.Pink); return; }
            if (k == "4" || c == "Numpad4") { ApplySelectionStyle(MarkStyle.Wave); return; }
        }
        if (!ctrl && !alt && !shift && (k == "h" || k == "H") && TryHandleStepModeHighlightKey()) return;
        if (!ctrl && !alt && k == "ArrowRight" && TryHandleStepModeArrowKey("right")) return;
        if (!ctrl && !alt && k == "ArrowLeft" && TryHandleStepModeArrowKey("left")) return;
        if (!ctrl && !alt && k == "ArrowDown" && TryHandleStepModeArrowKey("down")) return;
        if (!ctrl && !alt && k == "ArrowUp" && TryHandleStepModeArrowKey("up")) return;

        string? customAction = _library.Shortcuts.ResolveWebAction(k, c, ctrl, shift, alt);
        if (customAction is not null && TryHandleCustomizableShortcut(customAction, shift))
            return;

        if (!ctrl && !alt && k == "PageDown") { _ = NextPageOrSectionAsync(); return; }
        if (!ctrl && !alt && k == "PageUp") { _ = PrevPageOrSectionAsync(); return; }
        if (!ctrl && !alt && k == "ArrowDown")
        {
            if (EffectiveLayoutMode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: true);
            else _ = NextPageOrSectionAsync();
            return;
        }
        if (!ctrl && !alt && k == "ArrowUp")
        {
            if (EffectiveLayoutMode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: false);
            else _ = PrevPageOrSectionAsync();
            return;
        }
        if (alt && !ctrl && k == "ArrowLeft") { NavigateHistory(isBack: true); return; }
        if (alt && !ctrl && k == "ArrowRight") { NavigateHistory(isBack: false); return; }
        if (ctrl && !alt && shift && (k == "t" || k == "T")) { _ownerWindow.ReopenLastClosedTab(); return; }
        if (ctrl && !alt && k == "Tab")
        {
            if (_ownerWindow.Tabs.Count > 1)
            {
                int cur = _ownerWindow.ActiveTab is not null
                    ? _ownerWindow.Tabs.ToList().IndexOf(_ownerWindow.ActiveTab)
                    : 0;
                if (cur < 0) cur = 0;
                int next = shift
                    ? (cur - 1 + _ownerWindow.Tabs.Count) % _ownerWindow.Tabs.Count
                    : (cur + 1) % _ownerWindow.Tabs.Count;
                _ownerWindow.SelectTab(_ownerWindow.Tabs[next]);
            }
            return;
        }
        if (ctrl && !alt && !shift && (k == "i" || k == "I")) { OpenBookInfo(); return; }
        if (ctrl && !alt && !shift && (k == "w" || k == "W")) { if (_ownerWindow.ActiveTab is { } tab && !tab.IsPinned) _ = _ownerWindow.CloseTabAsync(tab); return; }
        if (ctrl && !alt && k == ",") { _ownerWindow.ShowSettings("reading"); return; }
        if (ctrl && !alt && (k == "0" || c is "Digit0" or "Numpad0")) { SetFontSize(18); return; }
        if (ctrl && !alt && !shift)
        {
            char digit = k.Length == 1 && k[0] >= '1' && k[0] <= '9'
                ? k[0]
                : (c.Length == 6 && c.StartsWith("Digit", StringComparison.Ordinal) && c[5] >= '1' && c[5] <= '9'
                    ? c[5]
                    : (c.Length == 7 && c.StartsWith("Numpad", StringComparison.Ordinal) && c[6] >= '1' && c[6] <= '9' ? c[6] : '\0'));
            if (digit >= '1' && digit <= '9')
            {
                int idx = digit - '1';
                if (digit == '9' && _ownerWindow.Tabs.Count > 0) _ownerWindow.SelectTab(_ownerWindow.Tabs[^1]);
                else if (idx < _ownerWindow.Tabs.Count) _ownerWindow.SelectTab(_ownerWindow.Tabs[idx]);
            }
        }
    }

    private bool TryHandleCustomizableShortcut(string actionId, bool shift)
    {
        switch (actionId)
        {
            case "next_page":
                _ = (IsVertical && _library.Shortcuts.GetChord("next_page") == "right")
                    ? PrevPageOrSectionAsync()
                    : NextPageOrSectionAsync();
                return true;
            case "prev_page":
                _ = (IsVertical && _library.Shortcuts.GetChord("prev_page") == "left")
                    ? NextPageOrSectionAsync()
                    : PrevPageOrSectionAsync();
                return true;
            case "next_chapter":
                MoveToNextSection();
                return true;
            case "prev_chapter":
                MoveToPreviousSection(joinAtEnd: false);
                return true;
            case "jump_progress":
                OpenProgressJump(initialEditing: true);
                return true;
            case "book_search":
                OpenLeftPane("search");
                FocusLeftSearchBox();
                return true;
            case "search_next":
                StepSearchHit(forward: true);
                return true;
            case "search_prev":
                StepSearchHit(forward: false);
                return true;
            case "toggle_bookmark":
                ToggleBookmarkAtCurrentPosition();
                return true;
            case "font_increase":
                AdjustFontSize(+1);
                return true;
            case "font_decrease":
                AdjustFontSize(-1);
                return true;
            case "toggle_translate":
                if (CanTranslateBook())
                    _ = SetTranslateModeAsync(_translationsActive ? "off" : "bilingual", persist: true);
                return true;
            case "toggle_play":
                HandleSpaceKey(shift);
                return true;
            case "prev_sentence":
                if (_audio.IsPlaying || _ttsSessionActive)
                {
                    _audio.Previous();
                    return true;
                }
                return false;
            case "next_sentence":
                if (_audio.IsPlaying || _ttsSessionActive)
                {
                    _audio.Next();
                    return true;
                }
                return false;
            case "replay_sentence":
                if (_audio.IsPlaying || _ttsSessionActive)
                {
                    _audio.ReplayCurrent();
                    return true;
                }
                return false;
            case "quick_search":
                if (_ownerWindow.WindowXamlRoot is { } xr)
                    _ = Yuyue.Shelf.QuickSearchDialog.ShowAsync(xr, _library, _bookId);
                return true;
            case "toggle_toc":
                ToggleLeftPaneTab("toc");
                return true;
            case "toggle_sidebar":
                ToggleRightPaneTab("notes");
                return true;
            case "toggle_companion":
                ToggleRightPaneTab("companion");
                return true;
            case "toggle_immersive":
                _ownerWindow.ToggleFullScreen();
                return true;
            default:
                return false;
        }
    }

    private Task ScrollLinesAsync(bool down)
    {
        _pendingCoverageReturn = null;
        if (!_pager.IsInitialized) return Task.CompletedTask;
        string behavior = IsPageTurnReducedMotion ? "auto" : "smooth";
        int delta = down ? 120 : -120;
        return _pager.Current.CallAsync($"window.scrollBy({{ top: {delta}, behavior: '{behavior}' }});");
    }

    private async Task JumpToPageAsync(int page)
    {
        ResetAutoPage();
        _pendingCoverageReturn = null;
        if (!_pager.IsInitialized || _disposed) return;
        ++_pageTurnToken;
        _pageTurnOverlay.Cancel();
        int clamped = Math.Clamp(page, 0, Math.Max(0, (_layout?.PageCount ?? 1) - 1));
        _autoTurnTargetPage = clamped;
        _currentPage = clamped;
        _currentSentence = _layout?.FirstSentenceOn(clamped) ?? _currentSentence;
        UpdateHeaderAndStatus();
        bool smoothJump = !IsVertical && !IsPageTurnReducedMotion && _library.Prefs.EffectivePageTurnStyle() == PageTurnStyle.Slide;
        long navAtJump = _sectionNavigation;
        var host = _pager.Current;
        long seq = await host.ScrollToPageAsync(clamped, animated: smoothJump);
        if (_disposed || navAtJump != _sectionNavigation || host != _pager.Current) return;
        _livePageTracker.RecordProgrammaticTurn(clamped, seq, appliedTurnSideEffects: true);
        UpdateHeaderAndStatus();
        SaveCurrentProgress();
    }

    private void ApplyImmediatePageTurn(TurnPageResult turn)
    {
        if (!turn.Moved) return;
        ResetAutoPage();

        if (EffectiveLayoutMode == LayoutMode.Scrolled)
        {
            if (turn.ScrollProgress is double sp)
            {
                _scrollProgress = Math.Clamp(sp, 0.0, 1.0);
                _currentPage = Math.Max(0, turn.Page);
                UpdateHeaderAndStatus();
            }
            return;
        }

        int clamped = _layout is not null
            ? Math.Clamp(turn.Page, 0, Math.Max(0, _layout.PageCount - 1))
            : Math.Max(0, turn.Page);
        if (!_livePageTracker.RecordProgrammaticTurn(clamped, turn.Seq, appliedTurnSideEffects: true))
            return;

        _currentPage = clamped;
        _currentSentence = _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence;
        SyncPinnedTocOnLocationChanged();
        _autoTurnTargetPage = null;
        TickReturnPillTurn();
        if (_audio.IsPlaying && _speakingSentence >= 0 && _layout is not null)
        {
            _ttsFollowPage = _currentPage == _layout.PageOf(_speakingSentence);
        }
        UpdateHeaderAndStatus();
        if (_leftPaneOpen && _leftPaneTab == "toc") UpdateTocCurrentHighlight();
    }

    private Task NextPageOrSectionAsync() => TurnPageOrSectionAsync(forward: true);

    private Task PrevPageOrSectionAsync() => TurnPageOrSectionAsync(forward: false);

    private async Task TurnPageOrSectionAsync(bool forward, bool silent = false)
    {
        _pendingCoverageReturn = null;
        if (_disposed || !_pager.CurrentIsReady || _pager.CurrentSection != _currentSection) return;
        if (!silent) ResetAutoPage();
        long generation = _autoPage.Generation;
        long navigation = _sectionNavigation;
        var host = _pager.Current;
        if (!silent) DismissOverlays(clearReaderSelection: false);
        bool readingAloud = _audio.IsPlaying;
        if (readingAloud)
        {
            _autoTurnTargetPage = null;
            _ttsFollowPage = false;
        }

        PageTurnStyle turnStyle = _library.Prefs.EffectivePageTurnStyle();
        bool verticalAnimated = IsVertical
            && !_library.Prefs.GlobalEinkMode
            && turnStyle != PageTurnStyle.None;
        bool useOverlay = !silent && EffectiveLayoutMode == LayoutMode.Paginated
            && !_library.Prefs.GlobalEinkMode
            && (verticalAnimated || turnStyle is PageTurnStyle.Cover or PageTurnStyle.Curl);
        if (useOverlay)
        {
            PageTurnStyle effectiveStyle = IsVertical ? PageTurnStyle.Cover : turnStyle;
            await TurnWithOverlayAsync(forward, effectiveStyle, readingAloud, host, navigation);
            return;
        }

        ++_pageTurnToken;
        _pageTurnOverlay.Cancel();
        if (silent && _layout is not null && _currentPage + 1 >= _layout.PageCount)
        {
            if (!_autoLastSection && await host.CallAsync(AutoPageWeb.CanTurn) == "true" && CanRunAutoPage(generation))
                MoveToNextSection();
            return;
        }
        var turn = await host.TurnPageAsync(forward, animated: !silent && !IsPageTurnReducedMotion && !IsVertical, silent: silent);
        if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
        if (silent && !_autoPage.IsCurrent(generation)) return;
        if (turn.Moved)
        {
            ApplyImmediatePageTurn(turn);
            if (!silent) _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
        }
        else if (silent) PauseAutoPage(); // A missing/blocked WebView reply is not a section boundary.
        else if (forward)
        {
            if (_library.NextSection(_bookId, _currentSection) is not null)
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            MoveToNextSection();
        }
        else if (_library.PreviousSection(_bookId, _currentSection) is not null)
        {
            _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            MoveToPreviousSection(joinAtEnd: true);
        }
    }

    private async Task TurnWithOverlayAsync(
        bool forward,
        PageTurnStyle style,
        bool readingAloud,
        ReaderWebViewHost host,
        long navigation)
    {
        // Rapid-flip curl feel: if a same-direction turn is already preparing or curling,
        // queue up to 2 follow-up flips and smoothly accelerate the in-flight curl across the spine
        // ("哗—哗—哗") instead of cutting it flat mid-animation.
        if (_overlayTurnLoopActive && _overlayTurnLoopOwnerToken == _pageTurnToken && forward == _overlayTurnForward)
        {
            int delta = forward ? 1 : -1;
            _queuedOverlaySteps = Math.Clamp(_queuedOverlaySteps + delta, -2, 2);
            _pageTurnOverlay.AccelerateToFinish(
                maxRemainingSec: Math.Abs(_queuedOverlaySteps) >= 2 ? 0.065 : 0.095);
            return;
        }

        _queuedOverlaySteps = 0;
        long token = ++_pageTurnToken;
        _pageTurnOverlay.Cancel();
        _overlayTurnLoopOwnerToken = token;
        _overlayTurnLoopActive = true;
        _overlayTurnForward = forward;

        int chainIndex = (Environment.TickCount64 - _lastOverlayTurnEndTick) < 260 ? 1 : 0;
        bool stepForward = forward;
        try
        {
            while (!_disposed && token == _pageTurnToken && _pager.IsInitialized)
            {
                var curHost = _pager.Current;
                long curNav = _sectionNavigation;
                bool completed = await ExecuteSingleOverlayStepAsync(
                    stepForward,
                    style,
                    readingAloud,
                    curHost,
                    curNav,
                    token,
                    isChained: chainIndex > 0);
                if (!completed || _disposed || token != _pageTurnToken || _queuedOverlaySteps == 0)
                    break;

                stepForward = _queuedOverlaySteps > 0;
                _queuedOverlaySteps += stepForward ? -1 : 1;
                _overlayTurnForward = stepForward;
                chainIndex++;
            }
        }
        finally
        {
            if (_overlayTurnLoopOwnerToken == token)
            {
                _overlayTurnLoopActive = false;
                _queuedOverlaySteps = 0;
                _lastOverlayTurnEndTick = Environment.TickCount64;
                if (token == _pageTurnToken && !_disposed && _pageTurnOverlay.Visibility == Visibility.Visible && !_pageTurnOverlay.IsAnimating)
                    _pageTurnOverlay.Cancel();
            }
        }
    }

    private async Task<bool> ExecuteSingleOverlayStepAsync(
        bool forward,
        PageTurnStyle style,
        bool readingAloud,
        ReaderWebViewHost host,
        long navigation,
        long token,
        bool isChained)
    {
        double w = BookStage.ActualWidth;
        double h = BookStage.ActualHeight;
        if (w <= 1 || h <= 1)
        {
            var fallbackTurn = await host.TurnPageAsync(forward, animated: false);
            if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return false;
            if (fallbackTurn.Moved)
            {
                ApplyImmediatePageTurn(fallbackTurn);
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            }
            else if (forward)
            {
                if (_library.NextSection(_bookId, _currentSection) is not null)
                    _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                MoveToNextSection();
            }
            else if (_library.PreviousSection(_bookId, _currentSection) is not null)
            {
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                MoveToPreviousSection(joinAtEnd: true);
            }
            return false;
        }

        int totalPages = Math.Max(1, _layout?.PageCount ?? 1);
        int fromPage = Math.Clamp(_currentPage, 0, totalPages - 1);
        uint fromSection = _currentSection;
        int candidatePage = fromPage + (forward ? 1 : -1);
        bool sameSection = candidatePage >= 0 && candidatePage < totalPages;

        uint? neighborSection = null;
        int neighborPageCount = 0;
        if (!sameSection)
        {
            neighborSection = forward
                ? _library.NextSection(_bookId, fromSection)
                : _library.PreviousSection(_bookId, fromSection);
            if (neighborSection is null)
            {
                _pageTurnOverlay.Cancel();
                if (forward) _ = MaybeOfferFinishedSheetAsync();
                return false;
            }
            if (!_pager.TryGetPreloadedPageCount(neighborSection.Value, out neighborPageCount))
            {
                _pageTurnOverlay.Cancel();
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                if (forward) MoveToNextSection();
                else MoveToPreviousSection(joinAtEnd: true);
                return false;
            }
        }

        bool canReuseOutgoing = !_audio.IsPlaying
            && !_ttsSessionActive
            && _activeSelection is null
            && _editingMark is null;
        var outgoing = (canReuseOutgoing ? _pageTurnOverlay.TryGetSnapshot(fromSection, fromPage, w, h) : null)
            ?? await host.CapturePreviewBitmapAsync();
        if (_disposed || token != _pageTurnToken || navigation != _sectionNavigation || host != _pager.Current)
            return false;

        if (outgoing is null)
        {
            _pageTurnOverlay.Cancel();
            var noShotTurn = await host.TurnPageAsync(forward, animated: false);
            if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return false;
            if (noShotTurn.Moved)
            {
                ApplyImmediatePageTurn(noShotTurn);
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            }
            else if (forward)
            {
                if (_library.NextSection(_bookId, _currentSection) is not null)
                    _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                MoveToNextSection();
            }
            else if (_library.PreviousSection(_bookId, _currentSection) is not null)
            {
                _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                MoveToPreviousSection(joinAtEnd: true);
            }
            return false;
        }

        _pageTurnOverlay.StoreSnapshot(fromSection, fromPage, w, h, outgoing);
        Color paperBg = CurrentPaperChrome?.PaperBg ?? Color.FromArgb(255, 250, 248, 244);
        bool twoPage = EffectiveColumnCount() == 2;

        if (forward)
        {
            uint forwardTargetSection = sameSection ? fromSection : neighborSection!.Value;
            int forwardTargetPage = sameSection ? candidatePage : 0;
            bool needSpreadBack = style == PageTurnStyle.Curl && twoPage;
            BitmapImage? cachedForward = needSpreadBack
                ? _pageTurnOverlay.TryGetSnapshot(forwardTargetSection, forwardTargetPage, w, h)
                : null;
            // Freeze viewport on outgoing page and wait for DWM commit before advancing WebView2
            // so Chromium's independent composition surface never flashes the destination spread early.
            await _pageTurnOverlay.FreezeAndWaitAsync(outgoing, w, h, prepareCurl: style == PageTurnStyle.Curl);
            if (_disposed || token != _pageTurnToken || navigation != _sectionNavigation || host != _pager.Current)
            {
                if (!_disposed && token == _pageTurnToken) _pageTurnOverlay.Cancel();
                return false;
            }

            bool crossedForwardSection = !sameSection;
            if (sameSection)
            {
                var turn = await host.TurnPageAsync(forward: true, animated: false);
                if (_disposed || token != _pageTurnToken || navigation != _sectionNavigation || host != _pager.Current)
                {
                    if (!_disposed && token == _pageTurnToken) _pageTurnOverlay.Cancel();
                    return false;
                }
                if (!turn.Moved)
                {
                    if (_library.NextSection(_bookId, fromSection) is uint nextSec && _pager.TryGetPreloadedPageCount(nextSec, out _))
                    {
                        crossedForwardSection = true;
                        forwardTargetSection = nextSec;
                        forwardTargetPage = 0;
                        if (needSpreadBack)
                            cachedForward = _pageTurnOverlay.TryGetSnapshot(forwardTargetSection, forwardTargetPage, w, h);
                        _pendingEndOfSection = false;
                        LoadSection(nextSec, keepPageTurnOverlay: true);
                    }
                    else
                    {
                        _pageTurnOverlay.Cancel();
                        if (_library.NextSection(_bookId, fromSection) is not null)
                            _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                        MoveToNextSection();
                        return false;
                    }
                }
                else
                {
                    forwardTargetPage = turn.Page;
                    ApplyImmediatePageTurn(turn);
                }
            }
            else if (neighborSection is uint nextSec)
            {
                _pendingEndOfSection = false;
                LoadSection(nextSec, keepPageTurnOverlay: true);
            }

            BitmapImage? forwardBack = cachedForward;
            if (needSpreadBack && forwardBack is null)
            {
                try
                {
                    if (crossedForwardSection)
                    {
                        for (int attempt = 0; attempt < 8; attempt++)
                        {
                            if (_disposed || token != _pageTurnToken) return false;
                            if (_pager.CurrentSection == forwardTargetSection && _pager.CurrentIsReady) break;
                            await Task.Delay(16);
                        }
                    }
                    if (_disposed || token != _pageTurnToken) return false;
                    if (!_pager.IsInitialized) { _pageTurnOverlay.Cancel(); return false; }
                    await _pager.Current.WaitForPaintAsync(frames: 2);
                    if (_disposed || token != _pageTurnToken) return false;
                    if (!_pager.IsInitialized) { _pageTurnOverlay.Cancel(); return false; }
                    forwardBack = await _pager.Current.CapturePreviewBitmapAsync();
                    if (_disposed || token != _pageTurnToken) return false;
                    if (forwardBack is not null)
                        _pageTurnOverlay.StoreSnapshot(forwardTargetSection, forwardTargetPage, w, h, forwardBack);
                }
                catch
                {
                    forwardBack = null;
                }
            }
            else if (!needSpreadBack && _pager.IsInitialized)
            {
                // Single-page Curl/Cover reveals live WebView2 underneath: wait for Chromium to commit
                // the new page before lifting the frozen outgoing layer so old text never flashes through.
                try { await _pager.Current.WaitForPaintAsync(frames: 2); } catch { }
            }

            if (_disposed || token != _pageTurnToken) return false;
            var (durFwd, initProgFwd) = ResolveOverlayTiming(style, twoPage, isChained);
            _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            if (style == PageTurnStyle.Curl)
            {
                return await _pageTurnOverlay.PlayCurlAsync(
                    forward: true,
                    curlImage: outgoing,
                    underImage: forwardBack,
                    paperBackground: paperBg,
                    width: w,
                    height: h,
                    twoPage: twoPage,
                    backImage: forwardBack,
                    durationOverrideSec: durFwd,
                    initialProgress: initProgFwd);
            }
            return await _pageTurnOverlay.PlayCoverAsync(
                forward: true,
                movingImage: outgoing,
                underImage: null,
                width: w,
                height: h,
                durationOverrideSec: durFwd,
                initialProgress: initProgFwd,
                rtl: IsVertical);
        }

        // Backward turn: freeze viewport on outgoing page before jumping WebView2 backward (zero flash).
        uint targetSection = sameSection ? fromSection : neighborSection!.Value;
        int targetPage = sameSection ? candidatePage : Math.Max(0, neighborPageCount - 1);
        var cachedIncoming = _pageTurnOverlay.TryGetSnapshot(targetSection, targetPage, w, h);
        await _pageTurnOverlay.FreezeAndWaitAsync(outgoing, w, h, prepareCurl: false);
        if (_disposed || token != _pageTurnToken || navigation != _sectionNavigation || host != _pager.Current)
        {
            if (!_disposed && token == _pageTurnToken) _pageTurnOverlay.Cancel();
            return false;
        }

        bool crossedSection = !sameSection;
        if (sameSection)
        {
            var turn = await host.TurnPageAsync(forward: false, animated: false);
            if (_disposed || token != _pageTurnToken || navigation != _sectionNavigation || host != _pager.Current)
            {
                if (!_disposed && token == _pageTurnToken) _pageTurnOverlay.Cancel();
                return false;
            }
            if (!turn.Moved)
            {
                if (_library.PreviousSection(_bookId, fromSection) is uint prevSec && _pager.TryGetPreloadedPageCount(prevSec, out int prevCount))
                {
                    crossedSection = true;
                    targetSection = prevSec;
                    targetPage = Math.Max(0, prevCount - 1);
                    cachedIncoming = _pageTurnOverlay.TryGetSnapshot(targetSection, targetPage, w, h);
                    _pendingEndOfSection = true;
                    LoadSection(prevSec, keepPageTurnOverlay: true);
                }
                else
                {
                    _pageTurnOverlay.Cancel();
                    if (_library.PreviousSection(_bookId, fromSection) is not null)
                        _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
                    MoveToPreviousSection(joinAtEnd: true);
                    return false;
                }
            }
            else
            {
                targetPage = turn.Page;
                ApplyImmediatePageTurn(turn);
            }
        }
        else if (neighborSection is uint prevSec)
        {
            _pendingEndOfSection = true;
            LoadSection(prevSec, keepPageTurnOverlay: true);
        }

        BitmapImage? incoming = cachedIncoming;
        if (incoming is null)
        {
            try
            {
                if (crossedSection)
                {
                    for (int attempt = 0; attempt < 8; attempt++)
                    {
                        if (_disposed || token != _pageTurnToken) return false;
                        if (_pager.CurrentSection == targetSection && _pager.CurrentIsReady) break;
                        await Task.Delay(16);
                    }
                }
                if (_disposed || token != _pageTurnToken) return false;
                if (!_pager.IsInitialized) { _pageTurnOverlay.Cancel(); return false; }
                await _pager.Current.WaitForPaintAsync(frames: 2);
                if (_disposed || token != _pageTurnToken) return false;
                if (!_pager.IsInitialized) { _pageTurnOverlay.Cancel(); return false; }
                incoming = await _pager.Current.CapturePreviewBitmapAsync();
                if (_disposed || token != _pageTurnToken) return false;
                if (incoming is not null)
                    _pageTurnOverlay.StoreSnapshot(targetSection, targetPage, w, h, incoming);
            }
            catch
            {
                incoming = null;
            }
        }

        if (_disposed || token != _pageTurnToken) return false;
        if (incoming is null)
        {
            _pageTurnOverlay.Cancel();
            _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
            return false;
        }

        var (durBack, initProgBack) = ResolveOverlayTiming(style, twoPage, isChained);
        _library.PageTurnSounds.PlayManualTurn(isReadingAloud: readingAloud);
        if (style == PageTurnStyle.Curl)
        {
            return await _pageTurnOverlay.PlayCurlAsync(
                forward: false,
                curlImage: incoming,
                underImage: outgoing,
                paperBackground: paperBg,
                width: w,
                height: h,
                twoPage: twoPage,
                backImage: twoPage ? outgoing : null,
                durationOverrideSec: durBack,
                initialProgress: initProgBack);
        }
        return await _pageTurnOverlay.PlayCoverAsync(
            forward: false,
            movingImage: incoming,
            underImage: outgoing,
            width: w,
            height: h,
            durationOverrideSec: durBack,
            initialProgress: initProgBack,
            rtl: IsVertical);
    }

    private (double DurationSec, double InitialProgress) ResolveOverlayTiming(
        PageTurnStyle style,
        bool twoPage,
        bool isChained)
    {
        int pending = Math.Abs(_queuedOverlaySteps);
        if (style == PageTurnStyle.Cover)
        {
            if (pending > 0) return (pending >= 2 ? 0.085 : 0.11, isChained ? 0.05 : 0.02);
            if (isChained) return (0.16, 0.04);
            return (0.25, 0.0);
        }
        if (pending > 0)
            return (pending >= 2 ? 0.095 : 0.125, isChained ? 0.06 : 0.03);
        if (isChained)
            return (twoPage ? 0.22 : 0.20, 0.05);
        return (twoPage ? 0.38 : 0.36, 0.0);
    }

    private void MoveToNextSection()
    {
        if (_library.NextSection(_bookId, _currentSection) is uint next)
        {
            _pendingEndOfSection = false;
            LoadSection(next);
        }
        else
        {
            _ = MaybeOfferFinishedSheetAsync();
        }
    }

    private async Task MaybeOfferFinishedSheetAsync()
    {
        if (_disposed) return;
        if (!_finishedPrompted
            && _detail.Summary.Status != ReadingStatus.Finished
            && !_library.Prefs.FinishedPromptedBooks.Contains(_bookId)
            && RootGrid.XamlRoot is { } xr)
        {
            _finishedPrompted = true;
            _library.Prefs.FinishedPromptedBooks.Add(_bookId);
            _library.SavePrefs();
            await ReaderRecapAndSleepHelper.ShowFinishedSheetAsync(xr, _library, _detail);
            if (_disposed) return;
            try { _detail = _library.GetBookDetail(_bookId); } catch { }
            return;
        }
        ShowReaderAlert("已读完本书最后一页", "标为读完", () =>
        {
            _library.SetStatus(_bookId, ReadingStatus.Finished);
            App.CurrentApp.NotifyShelfRefresh();
            ShowReaderAlert("已标记为读完");
        });
    }

    private void MoveToPreviousSection(bool joinAtEnd)
    {
        if (_library.PreviousSection(_bookId, _currentSection) is uint prev)
        {
            _pendingEndOfSection = joinAtEnd;
            LoadSection(prev);
        }
    }

    private int CurrentReadingSentence() =>
        EffectiveLayoutMode == LayoutMode.Scrolled
            ? Math.Max(0, _currentSentence)
            : Math.Max(0, _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence);

    private void SaveCurrentProgress(bool synchronous = false)
    {
        int sent = Math.Max(0, CurrentReadingSentence());
        uint sec = _currentSection;
        string bookId = _bookId;
        if (synchronous)
        {
            try { _library.SaveProgress(bookId, sec, (uint)sent); }
            catch { }
            return;
        }
        ChainFlushWork(() => _library.SaveProgress(bookId, sec, (uint)sent));
    }

    private void EnqueueReadSpans(IEnumerable<TextSpan> spans, string generation)
    {
        if (generation != _pendingReadGeneration)
        {
            FlushReadCoverage();
            _pendingReadGeneration = generation;
        }
        _pendingReadSpans.AddRange(spans);
        if (_pendingReadSpans.Count >= 24)
            FlushReadCoverage();
    }

    private void WarmTextRevisionIfNeeded()
    {
        if (_disposed || !string.IsNullOrEmpty(_textRevisionDigest) || _revisionWarmTask is not null) return;
        int epoch = Volatile.Read(ref _textRevisionEpoch);
        string bookId = _bookId;
        var uiQueue = DispatcherQueue;
        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _revisionWarmTask = tcs.Task;
        _ = Task.Run(() =>
        {
            string? rev = null;
            string? gen = null;
            try
            {
                if (Volatile.Read(ref _textRevisionEpoch) == epoch)
                {
                    rev = _library.Core.BookTextRevision(bookId).Digest;
                    if (!string.IsNullOrEmpty(rev))
                        gen = _library.Core.ReadCoverageGeneration(bookId, rev);
                }
            }
            catch { }
            bool queued = uiQueue.TryEnqueue(() =>
            {
                try
                {
                    if (Volatile.Read(ref _textRevisionEpoch) == epoch)
                        _revisionWarmTask = null;
                    if (_disposed || Volatile.Read(ref _textRevisionEpoch) != epoch || string.IsNullOrEmpty(rev) || gen is null)
                        return;
                    _textRevisionDigest = rev;
                    if (_deferredReadSpans.Count > 0)
                    {
                        var deferred = _deferredReadSpans.ToArray();
                        _deferredReadSpans.Clear();
                        EnqueueReadSpans(deferred, gen);
                    }
                }
                finally
                {
                    tcs.TrySetResult();
                }
            });
            if (!queued) tcs.TrySetResult();
        });
    }

    private void DiscardPendingReadSpans()
    {
        Interlocked.Increment(ref _textRevisionEpoch);
        _revisionWarmTask = null;
        _deferredReadSpans.Clear();
        _pendingReadSpans.Clear();
        _pendingReadGeneration = null;
    }

    private void ChainFlushWork(Action work)
    {
        var prev = _pendingFlushTask;
        _pendingFlushTask = Task.Run(async () =>
        {
            try { await prev.ConfigureAwait(false); } catch { }
            try { work(); } catch { }
        });
    }

    private void FlushReadCoverage()
    {
        if (_pendingReadSpans.Count > 0)
        {
            var batch = _pendingReadSpans.ToArray();
            _pendingReadSpans.Clear();
            string? rev = _textRevisionDigest;
            string? gen = _pendingReadGeneration;
            if (rev is null || gen is null) return;
            string bookId = _bookId;
            ChainFlushWork(() => _library.Core.RecordBufferedReadSpans(bookId, rev, gen, batch));
            return;
        }
        if (_deferredReadSpans.Count > 0)
        {
            var deferred = _deferredReadSpans.ToArray();
            _deferredReadSpans.Clear();
            int expectedEpoch = Volatile.Read(ref _textRevisionEpoch);
            string bookId = _bookId;
            ChainFlushWork(() =>
            {
                if (Volatile.Read(ref _textRevisionEpoch) != expectedEpoch) return;
                string rev = _library.Core.BookTextRevision(bookId).Digest;
                if (string.IsNullOrEmpty(rev)) return;
                string gen = _library.Core.ReadCoverageGeneration(bookId, rev);
                if (Volatile.Read(ref _textRevisionEpoch) != expectedEpoch) return;
                _library.Core.RecordBufferedReadSpans(bookId, rev, gen, deferred);
            });
        }
    }

    private async Task FlushReadCoverageAsync()
    {
        if (_disposed) return;
        int epoch = Volatile.Read(ref _textRevisionEpoch);
        if (string.IsNullOrEmpty(_textRevisionDigest) && _deferredReadSpans.Count > 0)
        {
            WarmTextRevisionIfNeeded();
            if (_revisionWarmTask is { } warm)
                await warm;
            if (_disposed || Volatile.Read(ref _textRevisionEpoch) != epoch) return;
        }
        if (_pendingReadSpans.Count > 0)
            FlushReadCoverage();
        await _pendingFlushTask;
    }

    private void JumpToCompanionSource(uint section, uint sentence, TextSpan? span)
    {
        _companionReturnSpot ??= new Position(_currentSection, (uint)Math.Max(0, CurrentReadingSentence()));
        if (span is null)
        {
            _pendingSourceSpan = null;
            JumpTo(section, (int)sentence, recordHistory: false);
        }
        else if (span.Section == _currentSection && _pager.IsInitialized)
        {
            JumpTo(span.Section, (int)span.Start.Sentence, recordHistory: false);
            _ = _pager.Current.SetSourceSpanAsync(span);
        }
        else
        {
            _pendingSourceSpan = span;
            JumpTo(span.Section, (int)span.Start.Sentence, recordHistory: false);
        }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void ReturnFromCompanionSource()
    {
        if (_companionReturnSpot is not { } spot) return;
        _companionReturnSpot = null;
        _pendingSourceSpan = null;
        if (_pager.IsInitialized) _ = _pager.Current.SetSourceSpanAsync(null);
        JumpTo(spot.Section, (int)spot.Sentence, recordHistory: false);
        _pendingCoverageReturn = spot;
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private ReaderImageLightbox? _activeImageLightbox;

    private void ShowImageLightbox(ReaderImage image)
    {
        DismissOverlays();
        var lightbox = new ReaderImageLightbox(_library, image, CloseImageLightbox);
        _activeImageLightbox = lightbox;
        ImageLightboxHost.Children.Clear();
        ImageLightboxHost.Children.Add(lightbox);
        ImageLightboxHost.Visibility = Visibility.Visible;
        YYMotion.AnimatePopoverEnter(
            lightbox,
            anchorX: 0.5f,
            anchorY: 0.5f,
            fromY: 0f,
            reduced: YYMotion.IsReducedMotion(_library.Prefs.GlobalEinkMode),
            durationMs: YYDuration.StandardMs);
    }

    private void CloseImageLightbox()
    {
        _activeImageLightbox = null;
        ImageLightboxHost.Children.Clear();
        ImageLightboxHost.Visibility = Visibility.Collapsed;
    }

    // ---------- Overlays: Selection / Word / Sentence / Footnote / Translation ----------
    private bool HasOpenOverlay() =>
        ImageLightboxHost.Visibility == Visibility.Visible
        || SelectionCard.Visibility == Visibility.Visible
        || WordCard.Visibility == Visibility.Visible
        || SentenceCard.Visibility == Visibility.Visible
        || InfoPopupCard.Visibility == Visibility.Visible;

    internal enum WordLookupTapAction
    {
        LookUp,
        Dismiss,
    }

    internal static bool IsSameWordLookup(
        ReaderWord? current,
        uint? currentSection,
        ReaderWord? tapped,
        uint tappedSection)
    {
        if (current is null || tapped is null || currentSection != tappedSection) return false;
        return current.Start.S == tapped.Start.S
            && current.Start.O == tapped.Start.O
            && current.Start.Tr == tapped.Start.Tr
            && current.End.S == tapped.End.S
            && current.End.O == tapped.End.O
            && current.End.Tr == tapped.End.Tr;
    }

    internal static WordLookupTapAction ResolveWordLookupTap(
        bool wordCardVisible,
        ReaderWord? currentWord,
        uint? currentSection,
        ReaderWord? tappedWord,
        uint tappedSection,
        bool hasLink,
        bool hasMark)
    {
        _ = hasMark;
        if (tappedWord is null || string.IsNullOrWhiteSpace(tappedWord.Text) || hasLink)
            return WordLookupTapAction.Dismiss;
        if (wordCardVisible && IsSameWordLookup(currentWord, currentSection, tappedWord, tappedSection))
            return WordLookupTapAction.Dismiss;
        return WordLookupTapAction.LookUp;
    }

    private static readonly char[] LookupEdgeTrimChars =
        " \t\n\r.,;:!?()[]{}<>\"'“”‘’«»—–…·、。，；：！？（）【】《》「」『』".ToCharArray();

    /// <summary>Cleans a selected word or short phrase for dictionary lookup, or returns null for multi-line/long sentences.</summary>
    internal static string? NormalizeLookupQuery(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (raw.IndexOfAny(['\n', '\r']) >= 0) return null;
        string[] rawTokens = raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (rawTokens.Length == 0) return null;
        string collapsed = string.Join(" ", rawTokens).Trim(LookupEdgeTrimChars).Replace('’', '\'');
        if (collapsed.Length == 0) return null;
        if (!collapsed.Any(char.IsLetterOrDigit)) return null;

        string[] words = collapsed.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length > 1)
        {
            return words.Length <= 6 && collapsed.Length <= 80 ? collapsed : null;
        }

        bool hasLatinOrEuropean = collapsed.Any(ch =>
            (ch >= '\u0041' && ch <= '\u024F')
            || (ch >= '\u0370' && ch <= '\u04FF')
            || (ch >= '\u1E00' && ch <= '\u1EFF'));
        int maxSingleLen = hasLatinOrEuropean ? 48 : 16;
        return collapsed.Length <= maxSingleLen ? collapsed : null;
    }

    private void DismissOverlays(bool clearReaderSelection = true)
    {
        bool hadActiveMark = _editingMark is not null;
        bool hadWordLookup = _activeWordLookup is not null || _activeWordMsg is not null;
        bool hadSelection = _activeSelection is not null;

        if (ImageLightboxHost.Visibility != Visibility.Collapsed) CloseImageLightbox();
        if (SelectionCard.Visibility != Visibility.Collapsed) SelectionCard.Visibility = Visibility.Collapsed;
        SelectionCard.Opacity = 1;
        SelectionCard.IsHitTestVisible = true;
        if (WordCard.Visibility != Visibility.Collapsed) WordCard.Visibility = Visibility.Collapsed;
        if (SentenceCard.Visibility != Visibility.Collapsed) SentenceCard.Visibility = Visibility.Collapsed;
        if (InfoPopupCard.Visibility != Visibility.Collapsed) InfoPopupCard.Visibility = Visibility.Collapsed;
        if (DictEntryWebView.Visibility != Visibility.Collapsed) DictEntryWebView.Visibility = Visibility.Collapsed;
        if (DictResizeGrip.Visibility != Visibility.Collapsed) DictResizeGrip.Visibility = Visibility.Collapsed;
        _dictFullExpanded = false;
        _dictResizing = false;
        _dictContentHeight = 0;
        _activeSelection = null;
        _editingMark = null;
        _editingMarkWord = null;
        _editingMarkRect = null;
        _overlappingSelectionMark = null;
        _activeWordMsg = null;
        _activeWordLookup = null;
        _activeWordSection = null;
        try { _sentenceTransCts?.Cancel(); } catch { }
        if (_pager.IsInitialized)
        {
            if (hadActiveMark)
                _ = _pager.Current.SetActiveMarkAsync(null);
            if (hadWordLookup)
                _ = _pager.Current.SetLookingAsync(null, null);
            if (clearReaderSelection && (hadSelection || hadActiveMark || hadWordLookup))
                _ = _pager.Current.ClearReaderSelectionAsync();
        }
    }

    internal static (double X, double Y) ComputeOverlayCardPosition(
        double rectX,
        double rectY,
        double rectWidth,
        double rectHeight,
        double cardWidth,
        double cardHeight,
        double stageWidth,
        double stageHeight)
    {
        double safeStageW = Math.Max(400, stageWidth);
        double safeStageH = Math.Max(300, stageHeight);
        double maxX = Math.Max(14, safeStageW - cardWidth - 14);
        double maxY = Math.Max(10, safeStageH - cardHeight - 12);
        double x = Math.Clamp(rectX + rectWidth / 2.0 - cardWidth / 2.0, 14, maxX);
        double y = rectY - cardHeight - 10;
        if (y < 10)
            y = Math.Min(maxY, rectY + rectHeight + 10);
        y = Math.Clamp(y, 10, maxY);
        return (Math.Round(x), Math.Round(y));
    }

    internal static (double X, double Y) ClampOverlayCardPosition(
        double currentX,
        double currentY,
        double cardWidth,
        double cardHeight,
        double stageWidth,
        double stageHeight)
    {
        double safeStageW = Math.Max(400, stageWidth);
        double safeStageH = Math.Max(300, stageHeight);
        double maxX = Math.Max(14, safeStageW - cardWidth - 14);
        double maxY = Math.Max(10, safeStageH - cardHeight - 12);
        double nextX = Math.Clamp(currentX, 14, maxX);
        double nextY = Math.Clamp(currentY, 10, maxY);
        return (Math.Round(nextX), Math.Round(nextY));
    }

    private static (double Width, double Height) MeasureOverlayCardSize(
        Border card,
        double maxW,
        double maxH,
        double minWidth,
        double minHeight)
    {
        // WinUI's DesiredSize includes FrameworkElement.Margin; clear Margin while measuring
        // so previously positioned cards do not inflate subsequent measurements.
        var savedMargin = card.Margin;
        Size measured = default;
        try
        {
            if (savedMargin != default)
                card.Margin = default;
            card.Measure(new Size(maxW, maxH));
            measured = card.DesiredSize;
        }
        catch { }
        finally
        {
            if (card.Margin != savedMargin)
                card.Margin = savedMargin;
        }

        double width = Math.Min(maxW, Math.Max(minWidth, double.IsFinite(measured.Width) && measured.Width > 0 ? measured.Width : minWidth));
        double height = Math.Max(minHeight, double.IsFinite(measured.Height) && measured.Height > 0 ? measured.Height : minHeight);
        return (width, height);
    }

    private void PositionOverlayCard(Border card, ReaderRect rect, double minWidth, double minHeight)
    {
        double stageW = Math.Max(400, BookStage.ActualWidth);
        double stageH = Math.Max(300, BookStage.ActualHeight);
        double maxW = Math.Max(260, stageW - 28);
        if (double.IsNaN(card.Width))
            card.MaxWidth = Math.Min(520, maxW);

        card.Visibility = Visibility.Visible;
        var (cardWidth, estHeight) = MeasureOverlayCardSize(card, maxW, Math.Max(160, stageH - 24), minWidth, minHeight);
        var (x, y) = ComputeOverlayCardPosition(rect.X, rect.Y, rect.Width, rect.Height, cardWidth, estHeight, stageW, stageH);
        card.Margin = new Thickness(x, y, 0, 0);
    }

    private void KeepOverlayCardInBounds(Border card, double minWidth, double minHeight)
    {
        double stageW = Math.Max(400, BookStage.ActualWidth);
        double stageH = Math.Max(300, BookStage.ActualHeight);
        double maxW = Math.Max(260, stageW - 28);
        if (double.IsNaN(card.Width))
            card.MaxWidth = Math.Min(520, maxW);

        var (cardWidth, estHeight) = MeasureOverlayCardSize(card, maxW, Math.Max(160, stageH - 24), minWidth, minHeight);
        double curX = card.Margin.Left;
        double curY = card.Margin.Top;
        var (nextX, nextY) = ClampOverlayCardPosition(curX, curY, cardWidth, estHeight, stageW, stageH);
        if (Math.Abs(nextX - curX) > 0.5 || Math.Abs(nextY - curY) > 0.5)
            card.Margin = new Thickness(nextX, nextY, 0, 0);
    }

    private void RefreshDeleteMarkButtonVisual(bool dark, bool overlappingOnly = false)
    {
        var p = ThemeHelper.Palette(dark);
        var dangerBrush = ThemeHelper.Brush(p.Danger);
        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            VerticalAlignment = VerticalAlignment.Center,
        };
        row.Children.Add(YYIcons.Make("trash", 12, dangerBrush));
        row.Children.Add(new TextBlock
        {
            Text = L10n.T("取消"),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = dangerBrush,
            VerticalAlignment = VerticalAlignment.Center,
        });
        DeleteMarkBtn.Content = row;
        DeleteMarkBtn.Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)34 : (byte)20, p.Danger.R, p.Danger.G, p.Danger.B));
        string tip = overlappingOnly
            ? L10n.Tr("取消已有划线 (Delete)", "Remove existing highlight (Delete)")
            : L10n.Tr("取消划线 (Delete)", "Remove highlight (Delete)");
        ToolTipService.SetToolTip(DeleteMarkBtn, tip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(DeleteMarkBtn, L10n.T("取消划线"));
    }

    private bool _selectionCardHasNote;
    private bool _selectionCardExpanded;

    private void RefreshSelectionExpandVisual()
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var p = ThemeHelper.Palette(dark);
        SelectionExpandBtn.Background = ThemeHelper.Brush(p.Inset);
        SelectionExpandBtn.Content = YYIcons.Make(
            _selectionCardExpanded ? "chevron-up" : "chevron-down",
            11,
            ThemeHelper.Brush(_selectionCardExpanded ? p.T1 : p.T2));
        string tip = L10n.T(_selectionCardExpanded ? "收起" : "更多操作");
        ToolTipService.SetToolTip(SelectionExpandBtn, tip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(SelectionExpandBtn, tip);
        SelectionExtraRow.Visibility = _selectionCardExpanded ? Visibility.Visible : Visibility.Collapsed;
    }

    private static void SetSelectionActionTile(Button btn, string iconName, string label, SolidColorBrush fg)
    {
        string text = L10n.T(label);
        var tile = new StackPanel
        {
            Orientation = Orientation.Vertical,
            Spacing = 3,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        tile.Children.Add(new Border
        {
            Height = 16,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Child = YYIcons.Make(iconName, 14, fg),
        });
        tile.Children.Add(L10n.Skip(new TextBlock
        {
            Text = text,
            FontSize = 11,
            Foreground = fg,
            HorizontalAlignment = HorizontalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        btn.Foreground = fg;
        btn.Content = tile;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(btn, text);
    }

    private void ShowSelectionCard(ReaderRect rect, Mark? existingMark, Mark? overlappingMark = null, ReaderWord? tappedWord = null)
    {
        WordCard.Visibility = Visibility.Collapsed;
        SentenceCard.Visibility = Visibility.Collapsed;
        InfoPopupCard.Visibility = Visibility.Collapsed;
        _activeWordMsg = null;
        _activeWordLookup = null;
        _activeWordSection = null;
        _editingMarkWord = existingMark is not null && tappedWord is { } tw && !string.IsNullOrWhiteSpace(tw.Text) ? tw : null;
        _editingMarkRect = existingMark is not null ? rect : null;
        if (_pager.IsInitialized)
            _ = _pager.Current.SetLookingAsync(null, null);

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var p = ThemeHelper.Palette(dark);
        bool hasNote = existingMark is not null && !string.IsNullOrWhiteSpace(existingMark.Note);
        bool canQuickColor = existingMark is null && !string.IsNullOrWhiteSpace(_activeSelection?.Text);
        _selectionCardHasNote = hasNote;
        _selectionCardExpanded = false;

        // Highlight active fill swatch or elevated line capsule inside the native stone rail
        var activeStyle = existingMark?.Style;
        var ringBrush = ThemeHelper.Brush(tc.Accent);
        var clearBrush = new SolidColorBrush(Colors.Transparent);
        var activePillBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 69, 67, 61) : Color.FromArgb(255, 255, 255, 255));
        var activePillRim = ThemeHelper.Brush(dark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(14, 0, 0, 0));

        MarkSwatchYellow.BorderBrush = activeStyle == MarkStyle.Yellow ? ringBrush : clearBrush;
        MarkSwatchBlue.BorderBrush = activeStyle == MarkStyle.Blue ? ringBrush : clearBrush;
        MarkSwatchPink.BorderBrush = activeStyle == MarkStyle.Pink ? ringBrush : clearBrush;

        ToolTipService.SetToolTip(MarkSwatchYellow, activeStyle == MarkStyle.Yellow ? L10n.Tr("黄色 · 再次点击取消划线", "Yellow · Click again to remove") : L10n.T("黄色 · 按 1"));
        ToolTipService.SetToolTip(MarkSwatchBlue, activeStyle == MarkStyle.Blue ? L10n.Tr("蓝色 · 再次点击取消划线", "Blue · Click again to remove") : L10n.T("蓝色 · 按 2"));
        ToolTipService.SetToolTip(MarkSwatchPink, activeStyle == MarkStyle.Pink ? L10n.Tr("粉色 · 再次点击取消划线", "Pink · Click again to remove") : L10n.T("粉色 · 按 3"));

        foreach (var (btn, st, baseTip) in new[]
        {
            (MarkSwatchWave, MarkStyle.Wave, "波浪线 · 按 4"),
            (MarkSwatchUnderline, MarkStyle.Underline, "下划线"),
            (MarkSwatchDotted, MarkStyle.Dotted, "点线"),
        })
        {
            bool on = activeStyle == st;
            btn.Background = on ? activePillBg : clearBrush;
            btn.BorderBrush = on ? activePillRim : clearBrush;
            btn.BorderThickness = new Thickness(on ? 1 : 0);
            btn.Content = FluentNoteUI.BuildMarkLineGlyph(st, on, dark, p.T1, tc.Accent, 22, 18);
            ToolTipService.SetToolTip(btn, on ? L10n.Tr("再次点击取消划线", "Click again to remove highlight") : L10n.T(baseTip));
        }

        Mark? cancelTarget = existingMark ?? overlappingMark;
        if (cancelTarget is not null)
        {
            RefreshDeleteMarkButtonVisual(dark, overlappingOnly: existingMark is null);
            DeleteMarkBtn.Visibility = Visibility.Visible;
        }
        else
        {
            DeleteMarkBtn.Visibility = Visibility.Collapsed;
        }
        var actionFg = ThemeHelper.Brush(p.T1);
        SetSelectionActionTile(SelectionThoughtBtn, "notes-edit", hasNote ? "编辑想法" : "想法", actionFg);
        SetSelectionActionTile(SelectionSpeakBtn, "speaker", "从此处朗读", actionFg);
        SetSelectionActionTile(SelectionAskBtn, "sparkle", "问书伴", actionFg);
        SetSelectionActionTile(SelectionTranslateBtn, "translate", "翻译", actionFg);
        SetSelectionActionTile(SelectionCopyBtn, "copy", "复制", actionFg);
        SetSelectionActionTile(SelectionLookupBtn, "char-book", "查词典", actionFg);
        SetSelectionActionTile(SelectionColorBtn, "drop.halffull", "着色", actionFg);
        SetSelectionActionTile(SelectionShareBtn, "share", "分享", actionFg);
        SetSelectionActionTile(SelectionShadowBtn, "waveform", "跟读", actionFg);

        if (hasNote && existingMark is not null)
        {
            SelectionNotePreviewText.Text = existingMark.Note!;
            SelectionNoteSection.Visibility = Visibility.Visible;
        }
        else
        {
            SelectionNoteSection.Visibility = Visibility.Collapsed;
        }

        bool hasTappedBanner = _editingMarkWord is { } bannerWord && !string.IsNullOrWhiteSpace(bannerWord.Text);
        if (hasTappedBanner && _editingMarkWord is { } bw)
        {
            SelectionLookupBannerIcon.Content = YYIcons.Make("char-book", 13, ThemeHelper.Brush(tc.Accent));
            SelectionLookupBannerLabel.Text = L10n.T("查词典");
            SelectionLookupBannerWord.Text = bw.Text;
            SelectionLookupBannerChevron.Content = YYIcons.Make("chevron-right", 11, ThemeHelper.Brush(p.T3));
            SelectionLookupBanner.Visibility = Visibility.Visible;
        }
        else
        {
            SelectionLookupBanner.Visibility = Visibility.Collapsed;
        }

        string selectedText = (existingMark?.Text ?? _activeSelection?.Text ?? "").Trim();
        bool canLookupSelection = !hasTappedBanner && NormalizeLookupQuery(selectedText) is not null;
        string webPlacement = _library.Prefs.WebSearchPlacement;
        int webRows = 0;
        UIElement? webStrip = !string.IsNullOrEmpty(selectedText) && !string.Equals(webPlacement, "off", StringComparison.OrdinalIgnoreCase)
            ? WebSearchUI.BuildSelectionOrbsStrip(_library, selectedText, dark, eng =>
            {
                DismissOverlays();
                if (RootGrid.XamlRoot is { } xr)
                    _ = WebSearchUI.OpenAsync(xr, _library, eng, selectedText, dark, msg => ShowReaderAlert(msg));
            }, out webRows)
            : null;
        bool webInDrawer = webStrip is not null && string.Equals(webPlacement, "drawer", StringComparison.OrdinalIgnoreCase);
        bool webInRail = webStrip is not null && !webInDrawer;

        SelectionWebSearchRail.Content = webInRail ? webStrip : null;
        SelectionWebSearchRail.Visibility = webInRail ? Visibility.Visible : Visibility.Collapsed;
        SelectionWebSearchDrawer.Content = webInDrawer ? webStrip : null;
        SelectionWebSearchDrawer.Visibility = webInDrawer ? Visibility.Visible : Visibility.Collapsed;

        int extraCol = 0;
        SelectionLookupBtn.Visibility = canLookupSelection ? Visibility.Visible : Visibility.Collapsed;
        if (canLookupSelection) Grid.SetColumn(SelectionLookupBtn, extraCol++);
        SelectionColorBtn.Visibility = canQuickColor ? Visibility.Visible : Visibility.Collapsed;
        if (canQuickColor) Grid.SetColumn(SelectionColorBtn, extraCol++);
        Grid.SetColumn(SelectionShareBtn, extraCol++);
        bool showShadow = OfflineVoiceControls.ShadowingFeatureEnabled && selectedText.Length > 0;
        SelectionShadowBtn.Visibility = showShadow ? Visibility.Visible : Visibility.Collapsed;
        if (showShadow) Grid.SetColumn(SelectionShadowBtn, extraCol++);
        SelectionCopyBtn.Visibility = Visibility.Visible;
        SelectionExpandBtn.Visibility = Visibility.Visible;
        RefreshSelectionExpandVisual();

        SelectionCard.Opacity = 1;
        SelectionCard.IsHitTestVisible = true;
        UiTypography.ApplyTree(SelectionCard);
        int visibleWebRows = webInRail ? Math.Min(3, webRows) : 0;
        double baseH = (hasNote ? 156 : 112) + (hasTappedBanner ? 38 : 0) + (visibleWebRows > 0 ? 12 + visibleWebRows * 44 : 0);
        PositionOverlayCard(SelectionCard, rect, 368, baseH);
        SelectionCard.Visibility = Visibility.Visible;
        YYMotion.AnimatePopoverEnter(
            SelectionCard,
            anchorX: 0.5f,
            anchorY: 0.0f,
            fromY: 4f,
            reduced: YYMotion.IsReducedMotion(_library.Prefs.GlobalEinkMode));
    }

    private void ApplyMarkRangeFromReader(string markId, ReaderPoint start, ReaderPoint end, string text, ReaderRect? rect)
    {
        var existing = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == markId);
        if (existing is null) return;
        var prevStart = existing.Start;
        var prevEnd = existing.End;
        var prevText = existing.Text;
        var nextStart = new TextPoint((uint)start.S, (uint)start.O);
        var nextEnd = new TextPoint((uint)end.S, (uint)end.O);

        try
        {
            _library.SetMarkRange(_bookId, markId, nextStart, nextEnd, text);
            var fresh = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == markId);
            if (fresh is not null && _editingMark?.Id == markId)
            {
                _editingMark = fresh;
                if (rect is not null && SelectionCard.Visibility == Visibility.Visible)
                    ShowSelectionCard(rect, existingMark: fresh);
            }
            RefreshMarkViews();
            ShowUndoableMarkAlert("已调整划线范围", () =>
            {
                try
                {
                    _library.SetMarkRange(_bookId, markId, prevStart, prevEnd, prevText);
                    if (_editingMark?.Id == markId)
                        _editingMark = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == markId);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复原划线范围");
                }
                catch { }
            });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
        }
    }

    private void ShowWordLookupCard(ReaderWord w)
    {
        SelectionCard.Visibility = Visibility.Collapsed;
        SentenceCard.Visibility = Visibility.Collapsed;
        InfoPopupCard.Visibility = Visibility.Collapsed;
        DictEntryWebView.Visibility = Visibility.Collapsed;
        DictResizeGrip.Visibility = Visibility.Collapsed;
        _dictFullExpanded = false;
        _dictResizing = false;
        _dictContentHeight = 0;
        _activeSelection = null;
        _editingMark = null;
        _editingMarkWord = null;
        _editingMarkRect = null;
        _overlappingSelectionMark = null;
        try { _sentenceTransCts?.Cancel(); } catch { }
        if (_pager.IsInitialized)
            _ = _pager.Current.SetActiveMarkAsync(null);
        _activeWordMsg = w;
        _activeWordSection = _currentSection;
        _activeWordLookup = _library.LookUpWordRich(w.Text);

        string headword = _activeWordLookup?.Headword ?? w.Text;
        WordHeadwordText.Text = headword;
        WordPhoneticText.Text = _activeWordLookup?.Phonetic ?? "";
        WordPhoneticText.Visibility = string.IsNullOrWhiteSpace(WordPhoneticText.Text) ? Visibility.Collapsed : Visibility.Visible;
        WordMeaningText.MaxLines = 5;
        WordMeaningText.Text = _activeWordLookup?.Summary ?? L10n.T("本地词典未收录该词，可划选后点击「翻译」或「问书伴」。");
        string sourceText = _activeWordLookup?.Source ?? "";
        WordSourceText.Text = sourceText;

        bool hasRichHtml = !string.IsNullOrWhiteSpace(_activeWordLookup?.Html);
        FullDictEntryBtn.Content = L10n.T("完整释义");
        FullDictEntryBtn.Visibility = hasRichHtml ? Visibility.Visible : Visibility.Collapsed;

        var existingWord = _library.GetWords().FirstOrDefault(x =>
            string.Equals(x.Word, headword, StringComparison.OrdinalIgnoreCase)
            || string.Equals(x.Word, w.Text, StringComparison.OrdinalIgnoreCase));
        _wordAlreadySaved = existingWord is not null && !existingWord.Known;
        WordSaveBtn.Content = L10n.T(_wordAlreadySaved ? "已加入生词本" : "加入生词本");

        PositionOverlayCard(WordCard, w.Rect, 356, 165);
        WordCard.Visibility = Visibility.Visible;
        YYMotion.AnimatePopoverEnter(
            WordCard,
            anchorX: 0.5f,
            anchorY: 0.0f,
            fromY: 4f,
            reduced: YYMotion.IsReducedMotion(_library.Prefs.GlobalEinkMode));
        _ = UpdateWordCountAsync(w, headword, sourceText);
        _ = SetFullDictEntryAsync(hasRichHtml && _library.Prefs.ForeignExpandDefinition);
        _ = _pager.Current.SetLookingAsync(w.Start, w.End);

        if (_library.Prefs.ForeignSpeakOnLookup && !string.IsNullOrWhiteSpace(headword))
            _ = SpeakForeignWordSafeAsync(headword, w.Lang);
    }

    private async Task UpdateWordCountAsync(ReaderWord word, string headword, string source)
    {
        uint count;
        try { count = await Task.Run(() => _library.GetBookWordCount(_bookId, headword)); }
        catch { return; }
        if (count == 0 || _disposed || _activeWordMsg != word || WordCard.Visibility != Visibility.Visible) return;
        string note = L10n.T($"本书出现 {count} 次");
        WordSourceText.Text = string.IsNullOrEmpty(source) ? note : $"{source} · {note}";
    }

    private async void ToggleFullDictEntry_Click(object sender, RoutedEventArgs e) =>
        await SetFullDictEntryAsync(!_dictFullExpanded);

    private async Task SetFullDictEntryAsync(bool expanded)
    {
        int version = ++_dictEntryVersion;
        string? html = _activeWordLookup?.Html;
        _dictFullExpanded = expanded && !string.IsNullOrWhiteSpace(html);
        FullDictEntryBtn.Content = L10n.T(_dictFullExpanded ? "收起释义" : "完整释义");
        WordMeaningText.Visibility = _dictFullExpanded ? Visibility.Collapsed : Visibility.Visible;

        if (!_dictFullExpanded || html is null)
        {
            DictEntryWebView.Visibility = Visibility.Collapsed;
            DictResizeGrip.Visibility = Visibility.Collapsed;
            _dictContentHeight = 0;
            if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 165);
            return;
        }

        _dictContentHeight = 0;
        DictResizeGrip.Visibility = Visibility.Collapsed;
        DictEntryWebView.Height = Math.Min(96, MaxDictEntryHeight());
        _dictEntryNavigationId = 0;
        DictEntryWebView.Opacity = 0;
        DictEntryWebView.Visibility = Visibility.Visible;
        if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 100 + DictEntryWebView.Height);
        try
        {
            await (_dictEntryInitialization ??= InitializeDictEntryWebViewAsync());
            if (version != _dictEntryVersion || !IsFullDictEntryVisible) return;
            bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            DictEntryWebView.NavigateToString(BuildDictEntryHtml(html, dark));
        }
        catch
        {
            if (_dictEntryInitialization?.IsFaulted == true) _dictEntryInitialization = null;
            if (version == _dictEntryVersion) await SetFullDictEntryAsync(false);
        }
    }

    private bool IsFullDictEntryVisible => _dictFullExpanded && WordCard.Visibility == Visibility.Visible;

    private double MaxDictEntryHeight()
    {
        double stageH = Math.Max(300, BookStage.ActualHeight);
        double hardMax = Math.Max(160, stageH - 125);
        int savedPx = _library.Prefs.ForeignDefinitionHeightPx;
        if (savedPx > 0)
            return Math.Clamp(savedPx, 160, hardMax);
        double autoH = Math.Clamp(Math.Round(stageH * 0.45), 240, 480);
        return Math.Min(autoH, hardMax);
    }

    private void UpdateDictResizeGripVisibility()
    {
        bool show = IsFullDictEntryVisible && (_dictContentHeight > 180 || _library.Prefs.ForeignDefinitionHeightPx > 0);
        DictResizeGrip.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
    }

    private void DictResizeGrip_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        if (!_dictResizing) DictResizePill.Opacity = 0.72;
    }

    private void DictResizeGrip_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        if (!_dictResizing) DictResizePill.Opacity = 0.35;
    }

    private void DictResizeGrip_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (!IsFullDictEntryVisible) return;
        _dictResizing = true;
        _dictResizeStartY = e.GetCurrentPoint(BookStage).Position.Y;
        _dictResizeStartHeight = DictEntryWebView.Height;
        DictResizeGrip.CapturePointer(e.Pointer);
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        DictResizePill.Background = ThemeHelper.Brush(tc.Accent);
        DictResizePill.Opacity = 0.92;
        e.Handled = true;
    }

    private void DictResizeGrip_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dictResizing || !IsFullDictEntryVisible) return;
        double stageH = Math.Max(300, BookStage.ActualHeight);
        double hardMax = Math.Max(160, stageH - 125);
        double delta = e.GetCurrentPoint(BookStage).Position.Y - _dictResizeStartY;
        double nextH = Math.Clamp(Math.Round(_dictResizeStartHeight + delta), 160, hardMax);
        DictEntryWebView.Height = nextH;

        // Keep the card inside BookStage vertically without flipping sides mid-drag
        double estCardH = 112 + nextH;
        double curTop = WordCard.Margin.Top;
        double clampedTop = Math.Max(10, Math.Min(curTop, stageH - estCardH - 12));
        if (Math.Abs(clampedTop - curTop) > 0.5)
            WordCard.Margin = new Thickness(WordCard.Margin.Left, Math.Round(clampedTop), 0, 0);
        e.Handled = true;
    }

    private void FinishDictResize(Pointer? pointer)
    {
        if (!_dictResizing) return;
        _dictResizing = false;
        if (pointer is not null)
        {
            try { DictResizeGrip.ReleasePointerCapture(pointer); } catch { }
        }
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        DictResizePill.Background = ThemeHelper.Brush(p.T3);
        DictResizePill.Opacity = 0.35;
        _library.Prefs.ForeignDefinitionHeightPx = (int)Math.Round(DictEntryWebView.Height);
        _library.SavePrefs();
    }

    private void DictResizeGrip_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        FinishDictResize(e.Pointer);
        e.Handled = true;
    }

    private void DictResizeGrip_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        FinishDictResize(null);
    }

    private void DictResizeGrip_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (!IsFullDictEntryVisible) return;
        _library.Prefs.ForeignDefinitionHeightPx = 0;
        _library.SavePrefs();
        double maxH = MaxDictEntryHeight();
        double targetH = _dictContentHeight > 0 ? Math.Min(_dictContentHeight, maxH) : maxH;
        DictEntryWebView.Height = targetH;
        UpdateDictResizeGripVisibility();
        if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 112 + targetH);
        e.Handled = true;
    }

    private async Task InitializeDictEntryWebViewAsync()
    {
        var web = await ReaderWebViewHost.EnsureInitializedCoreWebView2Async(DictEntryWebView, _library.DataDir);
        if (web.Settings is { } settings)
        {
            settings.IsScriptEnabled = false;
            settings.AreDefaultContextMenusEnabled = false;
            settings.IsStatusBarEnabled = false;
            settings.IsWebMessageEnabled = false;
        }
        web.NewWindowRequested += (_, ev) => ev.Handled = true;
        web.NavigationStarting += (_, ev) => _dictEntryNavigationId = ev.NavigationId;
        web.NavigationCompleted += async (_, ev) =>
        {
            if (!IsFullDictEntryVisible || ev.NavigationId != _dictEntryNavigationId) return;
            int version = _dictEntryVersion;
            if (!ev.IsSuccess)
            {
                await SetFullDictEntryAsync(false);
                return;
            }

            double maxH = MaxDictEntryHeight();
            double height = maxH;
            double measuredHeight = 0;
            try
            {
                string measured = await web.ExecuteScriptAsync(
                    "Math.ceil(Math.max(document.body.getBoundingClientRect().height, document.body.scrollHeight))");
                if (JsonSerializer.Deserialize<double?>(measured) is double contentHeight && contentHeight > 0)
                {
                    measuredHeight = contentHeight;
                    height = Math.Min(contentHeight, maxH);
                }
            }
            catch { }
            if (version != _dictEntryVersion || !IsFullDictEntryVisible || ev.NavigationId != _dictEntryNavigationId) return;
            _dictContentHeight = measuredHeight;
            DictEntryWebView.Height = height;
            DictEntryWebView.Opacity = 1;
            UpdateDictResizeGripVisibility();
            if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 112 + height);
        };
    }

    private static string BuildDictEntryHtml(string rawHtml, bool dark)
    {
        string fg = dark ? "#E8E6E1" : "#2A2B2E";
        string link = dark ? "#8FB0E0" : "#2B4C7E";
        return $$"""
            <!doctype html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
            :root { color-scheme: {{(dark ? "dark" : "light")}}; }
            body { margin: 0; padding: 2px 4px 12px; font: 13px/1.6 "Segoe UI", "Microsoft YaHei UI", sans-serif; color: {{fg}}; background: transparent; overflow-wrap: anywhere; }
            img { max-width: 100%; height: auto; }
            a { color: {{link}}; pointer-events: none; text-decoration: none; }
            </style></head><body>{{rawHtml}}<style>html,body{height:auto!important;max-height:none!important;min-height:0!important;overflow:visible!important;position:static!important}body *{max-height:none!important;overflow:visible!important;-webkit-overflow-scrolling:auto!important}</style></body></html>
            """;
    }

    private async Task SpeakForeignWordSafeAsync(string word, string? languageOverride = null)
    {
        try
        {
            string lang = !string.IsNullOrWhiteSpace(languageOverride)
                ? languageOverride.Trim()
                : (IsForeignBook() ? (_detail.Summary.Language ?? "en") : "en");
            await AudioPlayer.SpeakForeignWordAsync(
                _library,
                word,
                lang,
                onError: msg => DispatcherQueue?.TryEnqueue(() =>
                    ShowReaderAlert(msg, "去设置", () => _ownerWindow.ShowSettings("foreign"), seconds: 6)));
        }
        catch { }
    }

    private void HandleReaderLink(ReaderLink link, ReaderRect? rect)
    {
        if (!string.IsNullOrWhiteSpace(link.External))
        {
            try { Process.Start(new ProcessStartInfo(link.External) { UseShellExecute = true }); } catch { }
            return;
        }
        if (link.Note is not null && !string.IsNullOrWhiteSpace(link.Target))
        {
            var fn = _library.GetFootnote(_bookId, _currentSection, link.Target);
            if (fn is not null)
            {
                ShowInfoPopup(fn.Index is uint idx ? $"注释 {idx} / {fn.Count}" : "注释", fn.Text, rect ?? new ReaderRect { X = 280, Y = 180, Width = 60, Height = 20 });
                return;
            }
        }
        if (!string.IsNullOrWhiteSpace(link.Target))
        {
            string[] parts = link.Target.Split('#', 2);
            if (uint.TryParse(parts[0], out uint sec))
            {
                PushHistoryPoint();
                RecordReturnOrigin();
                string? anchor = parts.Length > 1 ? parts[1] : null;
                _ = JumpToTocAsync(sec, anchor);
            }
        }
    }

    private void ShowInfoPopup(string title, string body, ReaderRect rect)
    {
        SelectionCard.Visibility = Visibility.Collapsed;
        WordCard.Visibility = Visibility.Collapsed;
        _activeWordMsg = null;
        _activeWordLookup = null;
        _activeWordSection = null;
        if (_pager.IsInitialized)
            _ = _pager.Current.SetLookingAsync(null, null);
        InfoPopupTitle.Text = L10n.T(title);
        InfoPopupBody.Text = body;
        PositionOverlayCard(InfoPopupCard, rect, 356, 165);
        InfoPopupCard.Visibility = Visibility.Visible;
    }

    // Selection card actions
    private void MarkColor_Click(object sender, RoutedEventArgs e)
    {
        string tag = (sender as FrameworkElement)?.Tag as string ?? "yellow";
        MarkStyle style = tag switch
        {
            "blue" => MarkStyle.Blue,
            "pink" => MarkStyle.Pink,
            "wave" => MarkStyle.Wave,
            "underline" => MarkStyle.Underline,
            "dotted" => MarkStyle.Dotted,
            _ => MarkStyle.Yellow,
        };

        ApplySelectionStyle(style);
    }

    private void ShowUndoableMarkAlert(string message, Action undoWork, int seconds = 6)
    {
        bool executed = false;
        Action? wrapped = null;
        wrapped = () =>
        {
            if (executed) return;
            executed = true;
            if (ReferenceEquals(_lastMarkUndoAction, wrapped))
                _lastMarkUndoAction = null;
            undoWork();
        };
        _lastMarkUndoAction = wrapped;
        ShowReaderAlert(message, "撤销", wrapped, seconds: seconds);
    }

    private bool TryUndoLastMarkAction()
    {
        if (_lastMarkUndoAction is not { } undo)
            return false;
        _lastMarkUndoAction = null;
        if (ReferenceEquals(_alertAction, undo))
        {
            ReaderAlertBanner.Visibility = Visibility.Collapsed;
            _alertTimer?.Stop();
            _alertAction = null;
        }
        undo();
        return true;
    }

    private void ChangeMarkStyleWithUndo(Mark mark, MarkStyle nextStyle)
    {
        if (mark.Style == nextStyle)
        {
            DeleteMarkWithUndo(mark);
            return;
        }
        var prevStyle = mark.Style;
        string markId = mark.Id;
        try
        {
            _library.SetMarkStyle(_bookId, markId, nextStyle);
            DismissOverlays();
            RefreshMarkViews();
            ShowUndoableMarkAlert("已更换划线样式", () =>
            {
                try
                {
                    _library.SetMarkStyle(_bookId, markId, prevStyle);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复原划线样式");
                }
                catch { }
            });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
        }
    }

    private void ApplySelectionStyle(MarkStyle style)
    {
        if (_editingMark is { } existing)
        {
            ChangeMarkStyleWithUndo(existing, style);
            return;
        }
        else if (_activeSelection is { } sel)
        {
            try
            {
                var created = _library.AddMark(
                    _bookId, _currentSection,
                    new TextPoint((uint)sel.Start.S, (uint)sel.Start.O),
                    new TextPoint((uint)sel.End.S, (uint)sel.End.O),
                    sel.Text, style);
                DismissOverlays();
                RefreshMarkViews();
                string createdId = created.Id;
                ShowUndoableMarkAlert("已添加划线", () =>
                {
                    try
                    {
                        _library.DeleteMark(_bookId, createdId);
                        if (_editingMark?.Id == createdId) DismissOverlays();
                        RefreshMarkViews();
                        ShowReaderAlert("已撤销划线");
                    }
                    catch { }
                });
                return;
            }
            catch (Exception ex)
            {
                ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
                return;
            }
        }

        DismissOverlays();
        RefreshMarkViews();
    }

    private void CopyTextToClipboard(string text, string toast)
    {
        var dp = new DataPackage();
        dp.SetText(text);
        Clipboard.SetContent(dp);
        ShowReaderAlert(toast);
    }

    private async void AddThought_Click(object sender, RoutedEventArgs e) => await OpenThoughtEditorAsync();

    private async void SelectionNote_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
        => await OpenThoughtEditorAsync();

    private void ClearThoughtWithUndo(Mark mark)
    {
        if (string.IsNullOrWhiteSpace(mark.Note)) return;
        string prevNote = mark.Note;
        try
        {
            _library.SetMarkNote(_bookId, mark.Id, null);
            RefreshMarkViews();
            ShowUndoableMarkAlert("已清空想法，原划线已保留", () =>
            {
                try
                {
                    _library.SetMarkNote(_bookId, mark.Id, prevNote);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复想法");
                }
                catch { }
            });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
        }
    }

    private void DeleteMarkWithUndo(Mark mark)
    {
        bool hadNote = !string.IsNullOrWhiteSpace(mark.Note);
        try
        {
            _library.DeleteMark(_bookId, mark.Id);
            if (_editingMark?.Id == mark.Id || _overlappingSelectionMark?.Id == mark.Id) DismissOverlays();
            RefreshMarkViews();
            ShowUndoableMarkAlert(hadNote ? "已删除划线与想法" : "已删除划线", () =>
            {
                try
                {
                    _library.RestoreMark(_bookId, mark.Id);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复该条笔记");
                }
                catch { }
            });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "删除失败，请重试"));
        }
    }

    private async Task AdjustMarkRangeFromSidebarAsync(Mark mark)
    {
        JumpTo(mark.Section, (int)mark.Start.Sentence);
        await Task.Delay(220);
        if (_disposed) return;
        var rect = _pager.IsInitialized ? await _pager.Current.MarkRectAsync(mark.Id) : null;
        if (_disposed) return;
        await TryOpenMarkCardAsync(mark.Id, rect, pulseHandles: true);
        ShowReaderAlert("拖动正文两侧圆点即可调整划线范围");
    }

    private async Task OpenThoughtEditorAsync(Mark? mark = null)
    {
        try { await PromptEditThoughtAsync(mark); }
        catch (Exception ex) { ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试")); }
    }

    private async Task PromptEditThoughtAsync(Mark? mark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var capturedMark = mark ?? _editingMark;
        var capturedSelection = _activeSelection;
        uint capturedSection = capturedMark?.Section ?? _currentSection;
        string initialNote = capturedMark?.Note ?? "";
        string quote = capturedMark?.Text ?? capturedSelection?.Text ?? "";
        if (capturedMark is null && string.IsNullOrWhiteSpace(quote)) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        MarkStyle initialStyle = capturedMark?.Style ?? PreferredHighlightStyle();

        var result = await FluentNoteUI.ShowThoughtEditorDialogAsync(
            xamlRoot: xr,
            dark: dark,
            tint: _library.Prefs.Tint,
            quote: quote,
            initialNote: initialNote,
            initialStyle: initialStyle,
            subtitle: L10n.T($"第 {capturedSection + 1} 节"),
            allowStyleSwitch: capturedMark is not null,
            onStyleChangedLive: capturedMark is { } styleMark
                ? st =>
                {
                    try
                    {
                        _library.SetMarkStyle(_bookId, styleMark.Id, st);
                        RefreshMarkViews();
                    }
                    catch (Exception ex)
                    {
                        ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
                    }
                }
                : null,
            onCopyText: CopyTextToClipboard);

        if (_disposed || !result.Saved) return;
        try
        {
            if (capturedMark is { } existing)
            {
                if (result.Note != existing.Note)
                {
                    string? prevNote = existing.Note;
                    _library.SetMarkNote(_bookId, existing.Id, result.Note);
                    DismissOverlays();
                    RefreshMarkViews();
                    if (!string.IsNullOrWhiteSpace(prevNote) && string.IsNullOrWhiteSpace(result.Note))
                    {
                        ShowUndoableMarkAlert("已清空想法，原划线已保留", () =>
                        {
                            try
                            {
                                _library.SetMarkNote(_bookId, existing.Id, prevNote);
                                RefreshMarkViews();
                                ShowReaderAlert("已恢复想法");
                            }
                            catch { }
                        });
                    }
                    return;
                }
            }
            else if (capturedSelection is { } sel)
            {
                var created = _library.AddMark(
                    _bookId, capturedSection,
                    new TextPoint((uint)sel.Start.S, (uint)sel.Start.O),
                    new TextPoint((uint)sel.End.S, (uint)sel.End.O),
                    sel.Text, result.Style, result.Note);
                DismissOverlays();
                RefreshMarkViews();
                string createdId = created.Id;
                ShowUndoableMarkAlert(string.IsNullOrWhiteSpace(result.Note) ? "已添加划线" : "已添加想法", () =>
                {
                    try
                    {
                        _library.DeleteMark(_bookId, createdId);
                        if (_editingMark?.Id == createdId) DismissOverlays();
                        RefreshMarkViews();
                        ShowReaderAlert("已撤销标注");
                    }
                    catch { }
                });
                return;
            }
            DismissOverlays();
            RefreshMarkViews();
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
        }
    }

    private void DeleteOpenMark_Click(object sender, RoutedEventArgs e)
    {
        if ((_editingMark ?? _overlappingSelectionMark) is { } mk)
            DeleteMarkWithUndo(mk);
    }

    private Action? _disposeShadowingOverlay;

    private void ShadowSelection_Click(object sender, RoutedEventArgs e)
    {
        string text = _editingMark?.Text ?? _activeSelection?.Text ?? "";
        uint sec = _editingMark?.Section ?? _currentSection;
        DismissOverlays();
        if (!string.IsNullOrWhiteSpace(text))
            OpenSelectionShadowing(text, contextSentence: null, initialWordInfo: null, forceWord: false, section: sec);
    }

    private void WordShadow_Click(object sender, RoutedEventArgs e)
    {
        string word = WordHeadwordText.Text;
        if (string.IsNullOrWhiteSpace(word)) return;
        var info = _activeWordLookup is not null
            ? new ShadowingWordInfo(_activeWordLookup.Phonetic, _activeWordLookup.Summary)
            : null;
        string? ctx = _activeWordMsg?.Sentence;
        string? lang = _activeWordMsg?.Lang;
        uint sec = _activeWordSection ?? _currentSection;
        DismissOverlays();
        OpenSelectionShadowing(word, contextSentence: ctx, initialWordInfo: info, forceWord: true, section: sec, languageOverride: lang);
    }

    private void OpenBookShadowingStream()
    {
        DismissOverlays();
        var raw = _currentSentences is { Count: > 0 } ? _currentSentences : _library.GetSpokenSentences(_bookId, _currentSection);
        var items = new List<ShadowingPracticeItem>();
        int targetRaw = Math.Max(0, CurrentReadingSentence());
        var translations = new Dictionary<int, string>();
        if (_captionTransSection == _currentSection)
        {
            int previous = -1;
            foreach (var (last, text) in _captionSectionTranslations)
            {
                if (last == previous + 1) translations[last] = text;
                previous = last;
            }
        }
        int mappedIdx = 0;
        for (int i = 0; i < raw.Count; i++)
        {
            string trimmed = (raw[i] ?? "").Trim();
            if (trimmed.Length == 0 || !trimmed.Any(char.IsLetterOrDigit)) continue;
            if (i <= targetRaw) mappedIdx = items.Count;
            items.Add(new ShadowingPracticeItem($"sec-{_currentSection}-{i}", trimmed, Translation: translations.GetValueOrDefault(i)));
        }
        if (items.Count == 0)
        {
            ShowReaderAlert(L10n.T("当前章节暂无可跟读的句子"));
            return;
        }
        _audio?.Pause();
        int startIdx = Math.Clamp(mappedIdx, 0, items.Count - 1);
        string lang = _detail?.Summary.Language ?? "auto";
        ShowShadowingPractice(BuildBookShadowingRequest(ShadowingPracticeMode.Stream, items, startIdx, items[startIdx].Text, null, null, lang, _currentSection));
    }

    private void OpenSelectionShadowing(
        string rawText,
        string? contextSentence,
        ShadowingWordInfo? initialWordInfo,
        bool forceWord,
        uint section,
        string? languageOverride = null)
    {
        var (mode, items, fullText) = ShadowingTextSplitter.Classify(rawText, forceWord);
        if (items.Count == 0) return;
        _audio?.Pause();
        string lang = !string.IsNullOrWhiteSpace(languageOverride)
            ? languageOverride.Trim()
            : (_detail?.Summary.Language ?? "auto");
        string? usableCtx = string.IsNullOrWhiteSpace(contextSentence) || string.Equals(contextSentence.Trim(), fullText, StringComparison.Ordinal)
            ? null
            : contextSentence.Trim();
        ShowShadowingPractice(BuildBookShadowingRequest(mode, items, 0, fullText, usableCtx, initialWordInfo, lang, section));
    }

    private ShadowingPracticeRequest BuildBookShadowingRequest(
        ShadowingPracticeMode mode,
        IReadOnlyList<ShadowingPracticeItem> items,
        int initialIndex,
        string fullText,
        string? contextSentence,
        ShadowingWordInfo? initialWordInfo,
        string language,
        uint section)
    {
        return new ShadowingPracticeRequest
        {
            Library = _library,
            Mode = mode,
            Items = items,
            InitialIndex = initialIndex,
            FullText = fullText,
            ContextSentence = contextSentence,
            InitialWordInfo = initialWordInfo,
            Language = language,
            ReadOriginalProgress = (_, _) => AudioPlayer.PreviewProgress,
            OnPlayOriginal = (item, rate, inDrill, onFinish) =>
            {
                _audio?.Pause();
                string effLang = ShadowingTextSplitter.EffectiveLanguage(language, item.Text);
                string? voiceId = _library.Prefs.GetVoiceForLanguage(effLang);
                _ = Task.Run(async () =>
                {
                    bool completed = false;
                    try { completed = await AudioPlayer.PlayPreviewToEndAsync(_library, voiceId, rate, item.Text); }
                    catch { }
                    finally { onFinish(completed); }
                });
            },
            OnStopOriginal = AudioPlayer.StopActivePreview,
            OnLookupWord = word =>
            {
                string clean = ShadowingTextSplitter.CleanLookupToken(word);
                if (string.IsNullOrEmpty(clean)) return null;
                var hit = _library.LookUpWordRich(clean);
                return hit is null ? null : new ShadowingWordInfo(hit.Phonetic, hit.Summary);
            },
            IsWordSaved = word =>
            {
                string clean = ShadowingTextSplitter.CleanLookupToken(word);
                if (string.IsNullOrEmpty(clean)) return false;
                return _library.GetWords().Any(w => !w.Known && string.Equals(w.Word, clean, StringComparison.OrdinalIgnoreCase));
            },
            OnToggleVocab = (word, info, ctx, save) =>
            {
                string clean = ShadowingTextSplitter.CleanLookupToken(word);
                if (string.IsNullOrEmpty(clean)) return false;
                try
                {
                    if (save)
                    {
                        _library.AddWord(
                            clean,
                            info?.Phonetic,
                            info?.Meaning,
                            _bookId,
                            section,
                            (uint)Math.Max(0, CurrentReadingSentence()),
                            ctx ?? "");
                    }
                    else
                    {
                        _library.DeleteWord(clean);
                    }
                    _ = RefreshSectionOverlaysAsync();
                    App.CurrentApp.NotifyShelfRefresh();
                    return save;
                }
                catch
                {
                    return !save;
                }
            },
        };
    }

    private void ShowShadowingPractice(ShadowingPracticeRequest request)
    {
        CloseShadowingOverlay();
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var (overlay, dispose) = OfflineVoiceControls.CreateShadowingPracticeOverlay(request, dark, CloseShadowingOverlay);
        _disposeShadowingOverlay = dispose;
        ShadowingOverlayHost.Children.Clear();
        ShadowingOverlayHost.Children.Add(overlay);
        ShadowingOverlayHost.Visibility = Visibility.Visible;
    }

    private void CloseShadowingOverlay()
    {
        var dispose = _disposeShadowingOverlay;
        _disposeShadowingOverlay = null;
        try { dispose?.Invoke(); } catch { }
        ShadowingOverlayHost.Children.Clear();
        ShadowingOverlayHost.Visibility = Visibility.Collapsed;
    }

    private void SpeakFromSelection_Click(object sender, RoutedEventArgs e)
    {
        int startSent = _editingMark is not null
            ? (int)_editingMark.Start.Sentence
            : (_activeSelection?.Start.S ?? 0);
        DismissOverlays();
        StartListenFromSentence(startSent);
    }

    private void AskSelection_Click(object sender, RoutedEventArgs e)
    {
        var capturedMark = _editingMark;
        var capturedSelection = _activeSelection;
        uint capturedSection = _currentSection;
        string text = capturedMark?.Text ?? capturedSelection?.Text ?? "";
        CompanionAnchor? anchor = capturedMark is not null
            ? new CompanionAnchor
            {
                MarkId = capturedMark.Id,
                Section = capturedMark.Section,
                Start = capturedMark.Start,
                End = capturedMark.End,
                Text = capturedMark.Text,
            }
            : capturedSelection is { } sel
                ? new CompanionAnchor
                {
                    MarkId = null,
                    Section = capturedSection,
                    Start = new TextPoint((uint)sel.Start.S, (uint)sel.Start.O),
                    End = new TextPoint((uint)sel.End.S, (uint)sel.End.O),
                    Text = sel.Text,
                }
                : null;
        DismissOverlays();
        if (!string.IsNullOrWhiteSpace(text))
        {
            var auto = CompanionPromptsHelper.ResolvedSelectionPrompt(_library.Prefs);
            if (auto is { } a)
            {
                _companionQuote = null;
                _companionQuoteAnchor = null;
                OpenRightPane("companion");
                _ = SendCompanionQuestionAsync(a.Question, anchor, displayQuestion: a.DisplayTitle);
            }
            else
            {
                _companionQuote = text;
                _companionQuoteAnchor = anchor;
                OpenRightPane("companion");
            }
        }
    }

    private async void TranslateSelection_Click(object sender, RoutedEventArgs e)
    {
        string text = _editingMark?.Text ?? _activeSelection?.Text ?? "";
        DismissOverlays();
        if (string.IsNullOrWhiteSpace(text) || RootGrid.XamlRoot is not { } xr) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        await TranslateUI.ShowMultiTranslateDialogAsync(
            xr,
            _library,
            text,
            _detail?.Summary.Language,
            _bookId,
            _currentSection,
            dark,
            showFeedback: msg => ShowReaderAlert(msg),
            openSettings: () => _ownerWindow.ShowSettings("tools/translate"));
    }

    private void SelectionExpand_Click(object sender, RoutedEventArgs e)
    {
        _selectionCardExpanded = !_selectionCardExpanded;
        RefreshSelectionExpandVisual();
        if (_selectionCardExpanded)
        {
            double estH = (_selectionCardHasNote ? 140 : 96) + 42;
            KeepOverlayCardInBounds(SelectionCard, 336, estH);
        }
    }

    private async void ColorSelection_Click(object sender, RoutedEventArgs e)
    {
        string text = _activeSelection?.Text ?? "";
        DismissOverlays();
        if (string.IsNullOrWhiteSpace(text) || RootGrid.XamlRoot is not { } xr) return;
        await ColorRulesDialog.ShowQuickColorSelectionDialogAsync(
            xr,
            _library,
            _bookId,
            _detail.Summary.Title,
            text,
            onChanged: () => _ = RefreshColorLayersAsync(),
            showFeedback: (msg, undo) =>
            {
                if (undo is not null) ShowUndoableMarkAlert(msg, undo);
                else ShowReaderAlert(msg);
            },
            onOpenFullEditor: async draft =>
            {
                if (RootGrid.XamlRoot is { } xr2)
                {
                    await ColorRulesDialog.ShowColorRulesDialogAsync(
                        xr2,
                        _library,
                        _bookId,
                        _detail.Summary.Title,
                        () => _ = RefreshColorLayersAsync(),
                        initialDraft: draft);
                }
            });
    }

    private async void ShareSelection_Click(object sender, RoutedEventArgs e)
    {
        string quote = _editingMark?.Text ?? _activeSelection?.Text ?? "";
        string? note = _editingMark?.Note;
        DismissOverlays();
        if (string.IsNullOrWhiteSpace(quote) || RootGrid.XamlRoot is not { } xr) return;
        await QuoteShareDialog.ShowAsync(
            _ownerWindow,
            xr,
            quote,
            note,
            _detail.Summary.Title,
            _detail.Summary.Authors.FirstOrDefault(),
            _detail.Summary.CoverPath,
            library: _library);
    }

    private void CopySelection_Click(object sender, RoutedEventArgs e)
    {
        if (_editingMark is { } mk && !string.IsNullOrWhiteSpace(mk.Note) && sender is FrameworkElement anchor)
        {
            BuildCopyFlyout(mk, dismissAfter: true).ShowAt(anchor);
            return;
        }
        string text = _editingMark?.Text ?? _activeSelection?.Text ?? "";
        if (!string.IsNullOrEmpty(text))
            CopyTextToClipboard(text, "已复制选定文字");
        DismissOverlays();
    }

    private async void WordSpeak_Click(object sender, RoutedEventArgs e)
    {
        string word = WordHeadwordText.Text;
        if (!string.IsNullOrWhiteSpace(word))
            await SpeakForeignWordSafeAsync(word, _activeWordMsg?.Lang);
    }

    private void WordSave_Click(object sender, RoutedEventArgs e)
    {
        if (_activeWordMsg is null) return;
        string hw = WordHeadwordText.Text;
        var existing = _library.GetWords().FirstOrDefault(w =>
            string.Equals(w.Word, hw, StringComparison.OrdinalIgnoreCase)
            || string.Equals(w.Word, _activeWordMsg.Text, StringComparison.OrdinalIgnoreCase));

        if (existing is not null && !existing.Known)
        {
            _library.DeleteWord(existing.Word);
            _wordAlreadySaved = false;
            WordSaveBtn.Content = L10n.T("加入生词本");
            ShowReaderAlert($"已从生词本移除：{existing.Word}");
        }
        else if (existing is not null && existing.Known)
        {
            _library.Core.SetWordKnown(existing.Word, false);
            _wordAlreadySaved = true;
            WordSaveBtn.Content = L10n.T("已加入生词本");
            ShowReaderAlert($"已重新加入生词本：{existing.Word}");
        }
        else
        {
            _library.AddWord(
                hw,
                _activeWordLookup?.Phonetic,
                _activeWordLookup?.Summary,
                _bookId,
                _currentSection,
                (uint)Math.Max(0, _activeWordMsg.Start.S),
                _activeWordMsg.Sentence);
            _wordAlreadySaved = true;
            WordSaveBtn.Content = L10n.T("已加入生词本");
        }
        _ = RefreshSectionOverlaysAsync();
        App.CurrentApp.NotifyShelfRefresh();
    }

    private void CloseInfoPopup_Click(object sender, RoutedEventArgs e) => InfoPopupCard.Visibility = Visibility.Collapsed;

    private void CloseSentenceCard_Click(object sender, RoutedEventArgs e)
    {
        try { _sentenceTransCts?.Cancel(); } catch { }
        _lastSentenceTranslation = null;
        SentenceCard.Visibility = Visibility.Collapsed;
    }

    private async Task ShowSentenceTranslationCardAsync(int sentenceIdx, double? anchorX = null, double? anchorY = null)
    {
        IReadOnlyList<string> sents;
        try { sents = _library.GetSentences(_bookId, _currentSection); }
        catch { return; }
        if (sentenceIdx < 0 || sentenceIdx >= sents.Count) return;
        await ShowTranslationForStringAsync(sents[sentenceIdx], anchorX, anchorY);
    }

    private async Task ShowTranslationForStringAsync(string orig, double? anchorX = null, double? anchorY = null)
    {
        try { _sentenceTransCts?.Cancel(); _sentenceTransCts?.Dispose(); } catch { }
        var cts = new CancellationTokenSource();
        _sentenceTransCts = cts;
        var ct = cts.Token;

        var rect = new ReaderRect
        {
            X = anchorX ?? Math.Max(220, BookStage.ActualWidth * 0.5),
            Y = anchorY ?? Math.Max(140, BookStage.ActualHeight * 0.3),
            Width = 2,
            Height = 20,
        };

        SentenceOrigText.Text = orig;
        _lastSentenceTranslation = null;
        CopySentenceTransBtn.Content = L10n.T("复制译文");
        var enabledProviders = _library.GetTranslateProviders().Where(x => x.Enabled).ToArray();
        bool aiAllowed = _library.Companion.IsConfigured
            && !string.Equals(_library.Prefs.TranslateAiMode, "off", StringComparison.OrdinalIgnoreCase);
        if (enabledProviders.Length == 0 && !aiAllowed)
        {
            SentenceLoadingRow.Visibility = Visibility.Collapsed;
            SentenceTransText.Text = L10n.T("未启用翻译引擎。可在「设置 · 工具」中开启免费翻译或配置书伴。");
            SentenceTransText.Visibility = Visibility.Visible;
            PositionOverlayCard(SentenceCard, rect, 360, 195);
            SentenceCard.Visibility = Visibility.Visible;
            return;
        }

        SentenceLoadingRow.Visibility = Visibility.Visible;
        SentenceTransText.Text = "";
        SentenceTransText.Visibility = Visibility.Collapsed;
        PositionOverlayCard(SentenceCard, rect, 360, 185);
        SentenceCard.Visibility = Visibility.Visible;

        string targetLang = TranslateUI.ResolveTargetLang(_library, orig, _detail?.Summary.Language);
        string? translated = null;
        string? lastErr = null;
        foreach (var prov in enabledProviders)
        {
            TranslateSingleOutcome res;
            try
            {
                res = await MultiTranslateClient.Shared.ExecuteAsync(_library.Core, prov, _library.GetTranslateCredentials(prov.Id), [orig], "auto", targetLang, ct);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex)
            {
                lastErr ??= UserErrorFormatter.Format(ex, "翻译请求失败，请检查网络后重试");
                continue;
            }
            if (_disposed || ct.IsCancellationRequested || SentenceCard.Visibility != Visibility.Visible) return;
            if (res.Ok && res.Translations.Length > 0 && !string.IsNullOrWhiteSpace(res.Translations[0]))
            {
                translated = res.Translations[0].Trim();
                break;
            }
            lastErr ??= res.ErrorMessage;
        }

        if (translated is null && aiAllowed)
        {
            string targetLabel = targetLang switch
            {
                "zh-Hant" => "繁體中文",
                "zh-Hans" => "简体中文",
                "en" => "English",
                "ja" => "日本語",
                "ko" => "한국어",
                "fr" => "Français",
                "de" => "Deutsch",
                "es" => "Español",
                _ => targetLang,
            };
            try
            {
                string tr = await _library.Companion.ChatAsync(
                    $"Translate the following sentence naturally and accurately into {targetLabel}. Output only the translation:\n\n{orig}",
                    "You are a professional literary translator. Output only the translation text without any commentary.",
                    fast: true,
                    ct: ct);
                if (_disposed || ct.IsCancellationRequested || SentenceCard.Visibility != Visibility.Visible) return;
                var (visible, _) = CompanionClient.StripThinking(tr);
                string clean = visible.Trim();
                if (!string.IsNullOrEmpty(clean)) translated = clean;
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex)
            {
                lastErr = CompanionClient.FormatErrorMessage(ex);
            }
        }

        if (_disposed || ct.IsCancellationRequested || SentenceCard.Visibility != Visibility.Visible) return;
        SentenceLoadingRow.Visibility = Visibility.Collapsed;
        if (translated is not null)
        {
            _lastSentenceTranslation = translated;
            SentenceTransText.Text = translated;
            SentenceTransText.Visibility = Visibility.Visible;
            PositionOverlayCard(SentenceCard, rect, 360, 220);
        }
        else
        {
            _lastSentenceTranslation = null;
            SentenceTransText.Text = $"{L10n.T("翻译失败：")}{lastErr ?? L10n.T("请检查网络连接")}";
            SentenceTransText.Visibility = Visibility.Visible;
            PositionOverlayCard(SentenceCard, rect, 360, 210);
        }
    }

    private void CopySentenceTrans_Click(object sender, RoutedEventArgs e)
    {
        if (SentenceLoadingRow.Visibility == Visibility.Visible
            || string.IsNullOrEmpty(_lastSentenceTranslation))
        {
            ShowReaderAlert("译文尚未就绪");
            return;
        }
        var dp = new DataPackage();
        dp.SetText(_lastSentenceTranslation);
        Clipboard.SetContent(dp);
        CopySentenceTransBtn.Content = L10n.T("已复制译文");
        ShowReaderAlert("已复制译文");
    }

    // ---------- Full-Section Inline Translation (原文 / 双语对照 / 仅译文) ----------
    private sealed record TranslateProgressState(
        uint Section,
        string TargetLabel,
        string EngineName,
        int Completed,
        int Total,
        string? FallbackFrom);

    private TranslateProgressState? _translateProgress;

    private void ToggleTranslate_Click(object sender, RoutedEventArgs e) => ShowTranslateModeFlyout();

    private void UpdateTranslateProgressUi(TranslateProgressState? state)
    {
        _translateProgress = state;
        bool busy = state is not null;
        TranslateBtnSpinner.IsActive = busy;
        TranslateBtnSpinner.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;

        if (state is null)
        {
            TranslateBtnLabel.Text = "译";
            TranslateBtnLabel.FontSize = 13.5;
            ToolTipService.SetToolTip(TranslateBtn, L10n.T("原文 / 双语对照 / 仅译文（外文译中、文言译白话）"));
        }
        else
        {
            TranslateBtnLabel.Text = state.Total > 0 ? $"{state.Completed}/{state.Total}" : L10n.T("翻译中");
            TranslateBtnLabel.FontSize = 11.5;

            string headline;
            if (!string.IsNullOrEmpty(state.FallbackFrom))
            {
                string tpl = L10n.T("改用 %@ 翻译为 %@");
                int first = tpl.IndexOf("%@", StringComparison.Ordinal);
                if (first >= 0)
                {
                    string step1 = tpl[..first] + state.EngineName + tpl[(first + 2)..];
                    int second = step1.IndexOf("%@", StringComparison.Ordinal);
                    headline = second >= 0 ? step1[..second] + state.TargetLabel + step1[(second + 2)..] : step1;
                }
                else
                {
                    headline = $"{state.EngineName} → {state.TargetLabel}";
                }
            }
            else
            {
                headline = L10n.T("正在翻译为 %@").Replace("%@", state.TargetLabel, StringComparison.Ordinal);
                if (!string.IsNullOrEmpty(state.EngineName))
                    headline = $"{headline} · {state.EngineName}";
            }

            ToolTipService.SetToolTip(TranslateBtn, state.Total > 0 ? $"{headline} ({state.Completed}/{state.Total})" : headline);
        }

        if (CurrentPaperChrome is { } chrome)
        {
            bool trHighlight = _translationsActive || busy;
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, chrome.IsDark);
            TranslateBtnLabel.Foreground = ThemeHelper.Brush(trHighlight ? tc.Accent : chrome.Ink2);
            TranslateBtn.Background = trHighlight
                ? ThemeHelper.Brush(tc.Soft)
                : new SolidColorBrush(Colors.Transparent);
        }
    }

    private string GetTranslationCachePath()
    {
        string dir = Path.Combine(_library.DataDir, "companion");
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, $"{_bookId}.trans.json");
    }

    private string ResolveChineseMtTargetLang()
    {
        var sec = _library.GetTranslateLanguagePrefs(!L10n.IsEnglish, L10n.IsTraditional).SecondaryTarget?.Trim();
        return string.IsNullOrEmpty(sec) || sec.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "en" : sec;
    }

    /// <summary>
    /// On Chinese books in Chinese UI: Companion AI (when explicitly chosen, or in "auto" when ready) performs 白话译解;
    /// an explicit HTTP MT engine (or "auto" without Companion AI) translates to the user's secondary target language (default English).
    /// </summary>
    private bool IsChineseBaihuaMode() => !IsForeignBook() && !L10n.IsEnglish;

    private bool UsesChineseMt(TranslateProviderConfig[] providers, TranslateProviderConfig? chosenProvider, string preferred) =>
        IsChineseBaihuaMode()
        && !string.Equals(preferred, "companion_ai", StringComparison.OrdinalIgnoreCase)
        && (chosenProvider is not null || (!_library.Companion.IsConfigured && providers.Length > 0));

    private string GetBookTranslateTargetLang()
    {
        if (_library.Prefs.BookTranslateTargets.TryGetValue(_bookId, out var raw))
        {
            var trimmed = raw?.Trim();
            if (!string.IsNullOrEmpty(trimmed)) return trimmed;
        }
        return "auto";
    }

    private (string LangCode, bool ToBaihua, string DefaultLabel, string ActiveLabel, string HeaderTitle) ResolveBilingualTarget(
        TranslateProviderConfig[] providers,
        TranslateProviderConfig? chosenProvider,
        string preferred)
    {
        var langs = YuyueCoreMethods.TranslateSupportedLanguages();
        bool defaultUseChineseMt = UsesChineseMt(providers, chosenProvider, preferred);
        bool defaultToBaihua = IsChineseBaihuaMode() && !defaultUseChineseMt;
        string defaultLang = ResolveSectionTargetLang(defaultUseChineseMt);
        string defaultLabel = defaultToBaihua
            ? L10n.T("现代白话文")
            : TranslateUI.ResolveLanguageLabel(defaultLang, langs);

        string rawOverride = GetBookTranslateTargetLang();
        if (string.Equals(rawOverride, "zh-baihua", StringComparison.OrdinalIgnoreCase))
        {
            return ("zh-baihua", true, defaultLabel, L10n.T("现代白话文"), L10n.T("中文书籍 · 书伴 AI 白话译解"));
        }
        if (!string.Equals(rawOverride, "auto", StringComparison.OrdinalIgnoreCase))
        {
            string label = TranslateUI.ResolveLanguageLabel(rawOverride, langs);
            string header = (IsForeignBook() ? L10n.T("外文书籍 · 译为 %@") : L10n.T("中文书籍 · 译为 %@")).Replace("%@", label);
            return (rawOverride, false, defaultLabel, label, header);
        }

        string defaultHeader = defaultToBaihua
            ? L10n.T("中文书籍 · 书伴 AI 白话译解")
            : (IsForeignBook() ? L10n.T("外文书籍 · 译为 %@") : L10n.T("中文书籍 · 译为 %@")).Replace("%@", defaultLabel);
        return (defaultLang, defaultToBaihua, defaultLabel, defaultLabel, defaultHeader);
    }

    private string ResolveSectionTargetLang(bool useChineseMt = false) =>
        IsForeignBook()
            ? (L10n.IsEnglish ? "en" : (L10n.IsTraditional ? "zh-Hant" : "zh-Hans"))
            : (L10n.IsEnglish ? "en" : (useChineseMt ? ResolveChineseMtTargetLang() : "zh-baihua"));

    private string TranslationCacheKey(uint section, int last, string text, bool effectiveBaihua, string target)
    {
        string eng = _library.Prefs.TranslateBilingualEngine;
        string engPrefix = effectiveBaihua || string.IsNullOrWhiteSpace(eng) || eng == "auto" ? "" : $"eng:{eng}|";
        return target switch
        {
            "zh-Hans" => $"{engPrefix}{section}|{last}|{HashText32(text):X8}",
            _ => $"{engPrefix}{target}|{section}|{last}|{HashText32(text):X8}",
        };
    }

    private Dictionary<string, string> LoadTranslationCache()
    {
        try
        {
            string path = GetTranslationCachePath();
            if (File.Exists(path))
                return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path)) ?? new();
        }
        catch { }
        return new();
    }

    private void SaveTranslationCache(Dictionary<string, string> cache)
    {
        try { File.WriteAllText(GetTranslationCachePath(), JsonSerializer.Serialize(cache)); }
        catch { }
    }

    private async Task ApplyCurrentSectionTranslationsAsync()
    {
        if (!_pager.IsInitialized || _disposed) return;
        try { _translateCts?.Cancel(); _translateCts?.Dispose(); } catch { }
        var cts = new CancellationTokenSource();
        _translateCts = cts;
        uint targetSec = _currentSection;
        string preferred = _library.Prefs.TranslateBilingualEngine;
        var providers = _library.GetTranslateProviders().Where(x => x.Enabled).ToArray();
        var chosenProvider = providers.FirstOrDefault(x => x.Id == preferred);
        var resolvedTarget = ResolveBilingualTarget(providers, chosenProvider, preferred);
        bool toBaihua = resolvedTarget.ToBaihua;
        string targetLang = resolvedTarget.LangCode;
        string targetDisplayLabel = resolvedTarget.ActiveLabel;
        string initialEngine = toBaihua || string.Equals(preferred, "companion_ai", StringComparison.OrdinalIgnoreCase)
            ? L10n.T("书伴 AI")
            : (chosenProvider?.Name ?? providers.FirstOrDefault()?.Name ?? L10n.T("书伴 AI"));

        UpdateTranslateProgressUi(new TranslateProgressState(targetSec, targetDisplayLabel, initialEngine, 0, 0, null));

        try
        {
        var paragraphs = await _pager.Current.GetForeignParagraphsAsync();
        if (cts.IsCancellationRequested || _disposed) return;
        if (paragraphs.Count == 0)
        {
            ShowReaderAlert("当前页暂无可翻译的正文");
            return;
        }

        var cache = await Task.Run(LoadTranslationCache);
        var results = new List<(int Last, string Text)>();
        var uncached = new List<(int Last, string Key, string Text)>();

        foreach (var para in paragraphs)
        {
            if (string.IsNullOrWhiteSpace(para.text)) continue;
            string key = TranslationCacheKey(targetSec, para.last, para.text, toBaihua, targetLang);
            if (cache.TryGetValue(key, out var cached) && !string.IsNullOrWhiteSpace(cached))
                results.Add((para.last, cached));
            else
                uncached.Add((para.last, key, para.text));
        }

        if (results.Count > 0 && !cts.IsCancellationRequested && !_disposed && _currentSection == targetSec && _translationsActive)
        {
            CacheSectionTranslationsForCaption(targetSec, results);
            _pageTurnOverlay.InvalidateSnapshots();
            await _pager.Current.SetTranslationsAsync(results, _translateOnly, targetLang);
        }

        if (uncached.Count == 0) return;

        int totalCount = results.Count + uncached.Count;
        string? failedEngine = null;

        // Prioritize paragraphs at/after the reader's current sentence so the active view receives
        // translations in the very first batch instead of waiting for the entire chapter.
        int pivotIdx = uncached.FindIndex(u => u.Last >= _currentSentence);
        if (pivotIdx > 0)
        {
            var reordered = new List<(int Last, string Key, string Text)>(uncached.Count);
            reordered.AddRange(uncached.Skip(pivotIdx));
            reordered.AddRange(uncached.Take(pivotIdx));
            uncached = reordered;
        }

        bool useHttpFirst = !toBaihua
            && !string.Equals(preferred, "companion_ai", StringComparison.OrdinalIgnoreCase)
            && (chosenProvider is not null || (string.Equals(preferred, "auto", StringComparison.OrdinalIgnoreCase) && providers.Length > 0));
        if (useHttpFirst)
        {
            var chain = chosenProvider is not null ? [chosenProvider] : providers;
            string? lastErr = null;
            bool anyHttpOk = false;
            var emittedLasts = new HashSet<int>(results.Select(r => r.Last));
            foreach (var prov in chain)
            {
                if (cts.IsCancellationRequested || _disposed || !_translationsActive || _currentSection != targetSec) return;
                UpdateTranslateProgressUi(new TranslateProgressState(targetSec, targetDisplayLabel, prov.Name, results.Count, totalCount, failedEngine));
                string?[] batchOut;
                string? err;
                try
                {
                    (batchOut, err) = await MultiTranslateClient.Shared.TranslateBatchAsync(
                        _library.Core,
                        prov,
                        _library.GetTranslateCredentials(prov.Id),
                        uncached.Select(u => u.Text).ToArray(),
                        targetLang,
                        cts.Token,
                        onBatch: async partial =>
                        {
                            if (cts.IsCancellationRequested || _disposed || !_translationsActive || _currentSection != targetSec) return;
                            bool batchWrote = false;
                            for (int i = 0; i < uncached.Count && i < partial.Length; i++)
                            {
                                if (!string.IsNullOrWhiteSpace(partial[i]) && emittedLasts.Add(uncached[i].Last))
                                {
                                    cache[uncached[i].Key] = partial[i]!;
                                    results.Add((uncached[i].Last, partial[i]!));
                                    anyHttpOk = true;
                                    batchWrote = true;
                                }
                            }
                            if (batchWrote)
                            {
                                UpdateTranslateProgressUi(new TranslateProgressState(targetSec, targetDisplayLabel, prov.Name, results.Count, totalCount, null));
                                var ordered = results.OrderBy(x => x.Last).ToList();
                                CacheSectionTranslationsForCaption(targetSec, ordered);
                                _pageTurnOverlay.InvalidateSnapshots();
                                await _pager.Current.SetTranslationsAsync(ordered, _translateOnly, targetLang);
                            }
                        });
                }
                catch (OperationCanceledException) { return; }
                catch (Exception ex)
                {
                    failedEngine = prov.Name;
                    lastErr = UserErrorFormatter.Format(ex, "翻译请求失败，请检查网络后重试");
                    continue;
                }
                for (int i = 0; i < uncached.Count; i++)
                {
                    if (!string.IsNullOrWhiteSpace(batchOut[i]))
                    {
                        cache[uncached[i].Key] = batchOut[i]!;
                        if (emittedLasts.Add(uncached[i].Last))
                            results.Add((uncached[i].Last, batchOut[i]!));
                        anyHttpOk = true;
                    }
                }
                if (anyHttpOk)
                {
                    SaveTranslationCache(cache);
                    if (!cts.IsCancellationRequested && !_disposed && _translationsActive && _currentSection == targetSec)
                    {
                        var ordered = results.OrderBy(x => x.Last).ToList();
                        CacheSectionTranslationsForCaption(targetSec, ordered);
                        _pageTurnOverlay.InvalidateSnapshots();
                        await _pager.Current.SetTranslationsAsync(ordered, _translateOnly, targetLang);
                    }
                    return;
                }
                failedEngine = prov.Name;
                lastErr = err;
            }
            if (chosenProvider is not null || !_library.Companion.IsConfigured)
            {
                string errMsg = string.IsNullOrEmpty(lastErr) ? "翻译暂不可用，请检查网络连接" : $"翻译失败：{lastErr}";
                await SetTranslateModeAsync("off", persist: true);
                ShowReaderAlert(errMsg, "去设置", () => _ownerWindow.ShowSettings("tools/translate"), seconds: 6);
                return;
            }
        }

        if (!_library.Companion.IsConfigured)
        {
            string errMsg = toBaihua ? "文言译白话需要先在「设置 · 书伴」中配置模型服务" : "请先在「设置 · 工具」中启用翻译引擎或配置书伴";
            await SetTranslateModeAsync("off", persist: true);
            ShowReaderAlert(errMsg, "去配置", () => _ownerWindow.ShowSettings(toBaihua ? "companion" : "tools/translate"), seconds: 6);
            return;
        }

        string aiEngineLabel = L10n.T("书伴 AI");
        UpdateTranslateProgressUi(new TranslateProgressState(targetSec, targetDisplayLabel, aiEngineLabel, results.Count, totalCount, failedEngine));

        string targetLabel = string.IsNullOrEmpty(targetDisplayLabel) ? targetLang : targetDisplayLabel;
        string singlePrompt = toBaihua
            ? "把下面这段原文译为通顺自然的现代简体白话文（若已是明白晓畅的现代汉语，则简明释义或保持通顺直译），只输出译文，不要加任何解释：\n\n"
            : $"请把下面这段原文准确自然地译为{targetLabel}，只输出译文正文，不要加任何解释：\n\n";
        string singleSystem = toBaihua
            ? "你是精通古今汉语的学者，译文准确、通顺、贴合原意。"
            : "你是专业的文学翻译家，译文信达雅、贴合原文语境。";
        string batchPrompt = toBaihua
            ? "把下面按编号排列的原文逐段译为通顺自然的现代简体白话文（若某段已是明白晓畅的现代汉语，则简明释义或保持通顺直译）。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明："
            : $"请将以下按 [1]、[2]… 编号的段落逐段准确自然地译为{targetLabel}。严格按相同编号 `[1] 译文`、`[2] 译文` 分段输出，不要遗漏或合并，不要加解释：";
        string batchSystem = toBaihua
            ? "你是精通古今汉语的学者，严格保持对应编号输出现代白话译文。"
            : $"你是专业的文学翻译家，严格保持对应编号输出{targetLabel}译文。";

        for (int offset = 0; offset < uncached.Count; offset += 4)
        {
            if (cts.IsCancellationRequested || _disposed || !_translationsActive || _currentSection != targetSec) return;
            var chunk = uncached.Skip(offset).Take(4).ToArray();
            try
            {
                if (chunk.Length == 1)
                {
                    string tr = await _library.Companion.ChatAsync(singlePrompt + chunk[0].Text, singleSystem, fast: true, ct: cts.Token);
                    var (visible, _) = CompanionClient.StripThinking(tr);
                    string clean = visible.Trim();
                    if (!string.IsNullOrEmpty(clean))
                    {
                        cache[chunk[0].Key] = clean;
                        results.Add((chunk[0].Last, clean));
                    }
                }
                else
                {
                    var sb = new StringBuilder();
                    sb.AppendLine(batchPrompt);
                    for (int i = 0; i < chunk.Length; i++)
                        sb.AppendLine($"\n[{i + 1}] {chunk[i].Text}");

                    string reply = await _library.Companion.ChatAsync(sb.ToString(), batchSystem, fast: true, ct: cts.Token);
                    var (visibleReply, _) = CompanionClient.StripThinking(reply);
                    var parsed = ParseNumberedTranslations(visibleReply, chunk.Length);
                    for (int i = 0; i < chunk.Length; i++)
                    {
                        if (!string.IsNullOrWhiteSpace(parsed[i]))
                        {
                            cache[chunk[i].Key] = parsed[i]!;
                            results.Add((chunk[i].Last, parsed[i]!));
                        }
                    }
                }

                SaveTranslationCache(cache);
                if (!cts.IsCancellationRequested && !_disposed && _translationsActive && _currentSection == targetSec)
                {
                    UpdateTranslateProgressUi(new TranslateProgressState(targetSec, targetDisplayLabel, aiEngineLabel, results.Count, totalCount, null));
                    CacheSectionTranslationsForCaption(targetSec, results);
                    _pageTurnOverlay.InvalidateSnapshots();
                    await _pager.Current.SetTranslationsAsync(results.OrderBy(x => x.Last), _translateOnly, targetLang);
                }
            }
            catch (OperationCanceledException) { break; }
            catch
            {
                if (!cts.IsCancellationRequested && !_disposed)
                {
                    await SetTranslateModeAsync("off", persist: true);
                    ShowReaderAlert("翻译暂不可用");
                }
                break;
            }
        }
        }
        finally
        {
            if (ReferenceEquals(_translateCts, cts) && !_disposed)
            {
                UpdateTranslateProgressUi(null);
            }
        }
    }

    private static uint HashText32(string text)
    {
        uint h = 2_166_136_261u;
        foreach (byte b in Encoding.UTF8.GetBytes(text))
        {
            h ^= b;
            h *= 16_777_619u;
        }
        return h;
    }

    private static string?[] ParseNumberedTranslations(string reply, int expectedCount)
    {
        var arr = new string?[expectedCount];
        var matches = Regex.Matches(reply, @"\[(\d+)\]\s*([\s\S]*?)(?=\n\s*\[\d+\]|\z)");
        foreach (Match m in matches)
        {
            if (int.TryParse(m.Groups[1].Value, out int n) && n >= 1 && n <= expectedCount)
                arr[n - 1] = m.Groups[2].Value.Trim();
        }
        if (arr.All(x => x is null))
        {
            var lines = reply.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < Math.Min(expectedCount, lines.Length); i++)
                arr[i] = Regex.Replace(lines[i].Trim(), @"^\d+[\.\、\)]\s*", "");
        }
        return arr;
    }

    // ---------- 03 Anchored Bubble Flyout: [说话人 | 语气] (Invalidates ONLY This Line) ----------
    private void ShowBubbleSpeakerFlyout(BubbleLine line, string? quickChoice, Point pos)
    {
        void RefreshAfterSpeakerEdit()
        {
            _audio.InvalidateRolesAndSpeakers();
            CastScriptWorker.NotifyUpdated(_bookId);
            _ = ApplySectionBubblesAsync();
            UpdateTtsBarVisuals();
            UpdateFloatingBarContent();
        }

        if (!string.IsNullOrEmpty(quickChoice))
        {
            try
            {
                _library.Core.CastSetLineSpeaker(_bookId, _currentSection, line.QuoteIndex,
                    new CastLinePick.NewCharacter(quickChoice, CharacterGender.Unknown));
                RefreshAfterSpeakerEdit();
            }
            catch { }
            return;
        }

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        string lang = string.IsNullOrWhiteSpace(_detail?.Summary.Language) ? "zh-Hans" : _detail!.Summary.Language;

        CastCharacter[] allChars;
        try { allChars = _library.Core.CastCharacters(_bookId, _currentSection); }
        catch { allChars = []; }

        CastConfig castCfg;
        try { castCfg = _library.Core.CastConfig(_bookId); }
        catch { castCfg = new CastConfig(false, CastMode.Off, "cloud_director", null, null, false); }

        var allVoices = AudioPlayer.GetAllVoiceOptions(_library, _bookId);
        string resolveCharId = !string.IsNullOrWhiteSpace(line.RoleId) ? line.RoleId! : "nar";
        var resolvedVoice = CastUiHelper.ResolveVoice(_library, allVoices, resolveCharId, lang, castCfg, allChars);
        var voiceCap = CastUiHelper.GetCapability(resolvedVoice?.Id);
        string voiceName = CastUiHelper.CleanVoiceTitle(resolvedVoice);

        string activeTab = "who"; // who | tone
        bool searchOpen = false;
        string searchQuery = "";
        CharacterGender newGender = CharacterGender.Unknown;
        string directionDraft = line.Direction ?? "";
        CastMood moodDraft = line.Mood;
        UtteranceKind kindDraft = line.UtteranceKind == UtteranceKind.InnerThought
            ? UtteranceKind.InnerThought
            : UtteranceKind.Dialogue;

        Flyout? flyoutRef = null;
        var host = new StackPanel
        {
            Width = 368,
            Spacing = 10,
            Padding = new Thickness(14, 12, 14, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, dark, _library.Prefs.Tint);
        AutomationProperties.SetAutomationId(host, "yy.bubble.flyout");

        void CommitSpeaker(CastLinePick pick)
        {
            try
            {
                _library.Core.CastSetLineSpeaker(_bookId, _currentSection, line.QuoteIndex, pick);
                RefreshAfterSpeakerEdit();
                flyoutRef?.Hide();
            }
            catch { }
        }

        void CommitDelivery(bool closeAfter = false)
        {
            try
            {
                string trimmed = directionDraft.Trim();
                if (trimmed.Length > 14) trimmed = trimmed[..14];
                _library.Core.CastSetLineDelivery(
                    _bookId,
                    _currentSection,
                    line.QuoteIndex,
                    kindDraft,
                    moodDraft,
                    trimmed);
                RefreshAfterSpeakerEdit();
                if (closeAfter) flyoutRef?.Hide();
            }
            catch { }
        }

        void PreviewThisLine()
        {
            if (resolvedVoice is null) return;
            string sample = "";
            if ((int)line.First >= 0 && (int)line.First < _currentSentences.Count)
                sample = _currentSentences[(int)line.First];
            if (string.IsNullOrWhiteSpace(sample)) sample = L10n.T("你好，这一段由我来读。");
            var acting = CloudVoiceActing.FromParts(directionDraft, moodDraft, kindDraft);
            _ = AudioPlayer.PreviewVoiceWithActingAsync(_library, resolvedVoice.Id, lang, _library.Prefs.SpeechRate, sample, acting);
        }

        void RebuildFlyout()
        {
            host.Children.Clear();
            if (searchOpen)
            {
                // Inline search & create character view
                var sHead = new Grid();
                sHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                sHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var backInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                backInner.Children.Add(YYIcons.Make("chevron-left", 11, ThemeHelper.Brush(p.T1)));
                backInner.Children.Add(new TextBlock { Text = L10n.T("返回说话人"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                var backBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = backInner,
                    Padding = new Thickness(4, 2, 8, 2),
                    HorizontalAlignment = HorizontalAlignment.Left,
                };
                backBtn.Click += (_, _) => { searchOpen = false; RebuildFlyout(); };
                sHead.Children.Add(backBtn);

                var xBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Width = 24,
                    Height = 24,
                    MinWidth = 24,
                    MinHeight = 24,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Inset),
                    Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(p.T2)),
                };
                xBtn.Click += (_, _) => flyoutRef?.Hide();
                Grid.SetColumn(xBtn, 1);
                sHead.Children.Add(xBtn);
                host.Children.Add(sHead);

                var searchBox = YYChrome.MakeSearchBox("搜索角色名，或直接输入新名字", searchQuery, height: 30, fontSize: 12);
                var listStack = new StackPanel { Spacing = 0 };

                void PopulateSearchResults()
                {
                    listStack.Children.Clear();
                    string q = searchQuery.Trim();
                    var matches = string.IsNullOrEmpty(q)
                        ? allChars
                        : allChars.Where(c =>
                            c.Name.Contains(q, StringComparison.OrdinalIgnoreCase)
                            || c.Aliases.Any(a => a.Contains(q, StringComparison.OrdinalIgnoreCase))).ToArray();

                    foreach (var ch in matches)
                    {
                        var chCap = ch;
                        var rG = new Grid { ColumnSpacing = 8 };
                        rG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        rG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        rG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        rG.Children.Add(CastUiHelper.CreateAvatarCircle(chCap.Avatar, chCap.Color, 24, false, dark));
                        var nTb = L10n.Skip(new TextBlock { Text = chCap.Name, FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
                        Grid.SetColumn(nTb, 1);
                        rG.Children.Add(nTb);
                        if (chCap.LinesHere > 0)
                        {
                            var cTb = L10n.Skip(new TextBlock { Text = L10n.Tr($"{chCap.LinesHere} 句", $"{chCap.LinesHere}"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
                            Grid.SetColumn(cTb, 2);
                            rG.Children.Add(cTb);
                        }
                        var rowBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Stretch,
                            Padding = new Thickness(10, 6, 10, 6),
                            Content = rG,
                        };
                        rowBtn.Click += (_, _) => CommitSpeaker(new CastLinePick.Character(chCap.Id));
                        listStack.Children.Add(rowBtn);
                    }

                    if (!string.IsNullOrEmpty(q) && !allChars.Any(c => string.Equals(c.Name, q, StringComparison.Ordinal)))
                    {
                        var addRow = new Grid { ColumnSpacing = 8, Padding = new Thickness(8, 6, 8, 6) };
                        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        var gSeg = YYChrome.MakeSegmentedBar(
                            [("u", "未定"), ("m", "男"), ("f", "女")],
                            newGender == CharacterGender.M ? "m" : newGender == CharacterGender.F ? "f" : "u",
                            g => newGender = g == "m" ? CharacterGender.M : g == "f" ? CharacterGender.F : CharacterGender.Unknown,
                            dark,
                            fontSize: 10.5,
                            height: 24,
                            stretch: false);
                        addRow.Children.Add(gSeg);

                        var createBtn = CastUiHelper.CreateLiftedWhitePillButton(
                            L10n.Skip(new TextBlock { Text = L10n.Tr($"新建「{q}」", $"Create \"{q}\""), FontSize = 11.5, FontWeight = FontWeights.SemiBold }),
                            26, false, dark, false);
                        createBtn.HorizontalAlignment = HorizontalAlignment.Right;
                        createBtn.Click += (_, _) => CommitSpeaker(new CastLinePick.NewCharacter(q, newGender));
                        Grid.SetColumn(createBtn, 1);
                        addRow.Children.Add(createBtn);
                        listStack.Children.Add(addRow);
                    }
                }

                searchBox.TextChanged += (_, _) =>
                {
                    searchQuery = searchBox.Text ?? "";
                    PopulateSearchResults();
                };
                PopulateSearchResults();
                host.Children.Add(searchBox);
                host.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = new ScrollViewer { MaxHeight = 168, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = listStack },
                });
                return;
            }

            // Header: ALWAYS show [说话人 | 语气] (or 情绪) segmented tabs for every dialogue bubble
            var header = new Grid { ColumnSpacing = 6 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var tabSeg = YYChrome.MakeSegmentedBar(
                [("who", "说话人"), ("tone", voiceCap == CastActingCapability.EnumMood ? "情绪" : "语气")],
                activeTab,
                t => { activeTab = t; RebuildFlyout(); },
                dark,
                fontSize: 11.5,
                height: 26,
                stretch: false);
            AutomationProperties.SetAutomationId(tabSeg, "yy.bubble.tabs");
            header.Children.Add(tabSeg);

            var tools = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            var previewInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            previewInner.Children.Add(YYIcons.Make("play", 9, ThemeHelper.Brush(p.T2), filled: true));
            previewInner.Children.Add(new TextBlock { Text = L10n.T("试听"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) });
            var previewBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(7, 0, 7, 0),
                Content = previewInner,
            };
            AutomationProperties.SetAutomationId(previewBtn, "yy.bubble.preview");
            previewBtn.Click += (_, _) => PreviewThisLine();
            tools.Children.Add(previewBtn);

            var castJumpBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Width = 26,
                Height = 26,
                MinWidth = 26,
                MinHeight = 26,
                Padding = new Thickness(0),
                Content = YYIcons.Make("people", 13, ThemeHelper.Brush(p.T2)),
            };
            AutomationProperties.SetAutomationId(castJumpBtn, "yy.bubble.openCast");
            ToolTipService.SetToolTip(castJumpBtn, L10n.T("演员表"));
            castJumpBtn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                OpenRightPane("cast", line.RoleId);
            };
            tools.Children.Add(castJumpBtn);

            var closeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Inset),
                Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(p.T2)),
            };
            closeBtn.Click += (_, _) => flyoutRef?.Hide();
            tools.Children.Add(closeBtn);
            Grid.SetColumn(tools, 2);
            header.Children.Add(tools);
            host.Children.Add(header);

            if (activeTab == "who")
            {
                // Quick actor strip: top 3 active + 众人 + 旁白 + 更多
                var topActors = allChars.OrderByDescending(c => c.LinesHere).Take(3).ToList();
                if (!string.IsNullOrEmpty(line.RoleId) &&
                    !topActors.Any(c => c.Id == line.RoleId) &&
                    allChars.FirstOrDefault(c => c.Id == line.RoleId) is { } curActor)
                {
                    topActors = [curActor, .. topActors.Take(2)];
                }

                var strip = new Grid { ColumnSpacing = 4 };
                int colCount = topActors.Count + 3;
                for (int c = 0; c < colCount; c++)
                    strip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                int colIdx = 0;
                Button MakeQuickTile(FrameworkElement avatar, string label, bool selected, Action onTap)
                {
                    var sp = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
                    sp.Children.Add(avatar);
                    sp.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = label,
                        FontSize = 10.5,
                        FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(selected ? p.T1 : p.T2),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    var b = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(2, 4, 2, 4),
                        Content = sp,
                    };
                    b.Click += (_, _) => onTap();
                    return b;
                }

                foreach (var ch in topActors)
                {
                    string cid = ch.Id;
                    bool sel = line.RoleId == cid;
                    var tile = MakeQuickTile(CastUiHelper.CreateAvatarCircle(ch.Avatar, ch.Color, 30, sel, dark), ch.Name, sel, () => CommitSpeaker(new CastLinePick.Character(cid)));
                    Grid.SetColumn(tile, colIdx++);
                    strip.Children.Add(tile);
                }

                bool isGroup = line.Who is not null && line.RoleId is null;
                var grpTile = MakeQuickTile(CastUiHelper.CreateGhostAvatar("众", 30, isGroup, p), L10n.T("众人"), isGroup, () => CommitSpeaker(new CastLinePick.Group()));
                Grid.SetColumn(grpTile, colIdx++);
                strip.Children.Add(grpTile);

                bool isNar = line.Who is null;
                var narTile = MakeQuickTile(CastUiHelper.CreateGhostAvatar("旁", 30, isNar, p), L10n.T("旁白"), isNar, () => CommitSpeaker(new CastLinePick.NotSpeech()));
                Grid.SetColumn(narTile, colIdx++);
                strip.Children.Add(narTile);

                var moreCircle = new Border
                {
                    Width = 30,
                    Height = 30,
                    CornerRadius = new CornerRadius(15),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = YYIcons.Make("plus", 12, ThemeHelper.Brush(p.T2)),
                };
                var moreTile = MakeQuickTile(moreCircle, L10n.T("更多"), false, () => { searchOpen = true; RebuildFlyout(); });
                Grid.SetColumn(moreTile, colIdx);
                strip.Children.Add(moreTile);

                host.Children.Add(strip);
            }
            else
            {
                // Tone / Delivery tab
                if (voiceCap == CastActingCapability.EnumMood)
                {
                    var chipGrid = new Grid { ColumnSpacing = 5, RowSpacing = 5 };
                    for (int c = 0; c < 3; c++)
                        chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    for (int i = 0; i < CastUiHelper.MoodChoices.Length; i++)
                    {
                        if (i % 3 == 0) chipGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                        var (mVal, mLbl) = CastUiHelper.MoodChoices[i];
                        bool on = moodDraft == mVal;
                        var chip = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            Height = 26,
                            MinHeight = 26,
                            Padding = new Thickness(4, 0, 4, 0),
                            CornerRadius = new CornerRadius(13),
                            Background = ThemeHelper.Brush(on ? p.Inset : Colors.Transparent),
                            BorderBrush = ThemeHelper.Brush(on ? CastUiHelper.WithAlpha(p.T1, 90) : p.Line),
                            BorderThickness = new Thickness(1),
                            UseSystemFocusVisuals = false,
                            Content = new TextBlock
                            {
                                Text = L10n.T(mLbl),
                                FontSize = 11.5,
                                FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal,
                                Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2),
                            },
                        };
                        var mCap = mVal;
                        chip.Click += (_, _) =>
                        {
                            moodDraft = mCap;
                            CommitDelivery(closeAfter: false);
                            RebuildFlyout();
                        };
                        Grid.SetRow(chip, i / 3);
                        Grid.SetColumn(chip, i % 3);
                        chipGrid.Children.Add(chip);
                    }
                    host.Children.Add(chipGrid);
                }
                else
                {
                    // Quick direction presets
                    var presetRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                    foreach (string preset in CastUiHelper.DirectionPresets)
                    {
                        string preCap = preset;
                        bool on = string.Equals(directionDraft.Trim(), preCap, StringComparison.Ordinal);
                        var pb = new Button
                        {
                            Height = 24,
                            MinHeight = 24,
                            Padding = new Thickness(8, 0, 8, 0),
                            CornerRadius = new CornerRadius(12),
                            Background = ThemeHelper.Brush(on ? p.Inset : Colors.Transparent),
                            BorderBrush = ThemeHelper.Brush(on ? CastUiHelper.WithAlpha(p.T1, 90) : p.Line),
                            BorderThickness = new Thickness(1),
                            UseSystemFocusVisuals = false,
                            Content = new TextBlock { Text = L10n.T(preCap), FontSize = 11, Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2) },
                        };
                        pb.Click += (_, _) =>
                        {
                            directionDraft = preCap;
                            CommitDelivery(closeAfter: false);
                            RebuildFlyout();
                        };
                        presetRow.Children.Add(pb);
                    }
                    host.Children.Add(new ScrollViewer
                    {
                        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                        VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                        Content = presetRow,
                    });

                    // <= 14-char natural-language direction input
                    var dirRow = new Grid { ColumnSpacing = 6 };
                    dirRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    dirRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var countTb = L10n.Skip(new TextBlock
                    {
                        Text = $"{directionDraft.Length}/14",
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var dirBox = new TextBox
                    {
                        Text = directionDraft,
                        MaxLength = 14,
                        PlaceholderText = L10n.T("描述这句的语气与神态（14 字内）"),
                        FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                        FontSize = 13,
                    };
                    dirBox.TextChanged += (_, _) =>
                    {
                        string next = dirBox.Text ?? "";
                        if (next.Length > 14) next = next[..14];
                        directionDraft = next;
                        countTb.Text = $"{directionDraft.Length}/14";
                    };
                    dirBox.KeyDown += (_, ke) =>
                    {
                        if (ke.Key == VirtualKey.Enter)
                        {
                            ke.Handled = true;
                            CommitDelivery(closeAfter: true);
                        }
                    };
                    dirRow.Children.Add(dirBox);
                    Grid.SetColumn(countTb, 1);
                    dirRow.Children.Add(countTb);
                    host.Children.Add(dirRow);
                }

                // 开口说 | 心里想 + 恢复自然 + 应用
                var actRow = new Grid { ColumnSpacing = 8 };
                actRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                actRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                actRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var kindSeg = YYChrome.MakeSegmentedBar(
                    [("dlg", "开口说"), ("inner", "心里想")],
                    kindDraft == UtteranceKind.InnerThought ? "inner" : "dlg",
                    k =>
                    {
                        kindDraft = k == "inner" ? UtteranceKind.InnerThought : UtteranceKind.Dialogue;
                        CommitDelivery(closeAfter: false);
                    },
                    dark,
                    fontSize: 11,
                    height: 26,
                    stretch: false);
                actRow.Children.Add(kindSeg);

                if (voiceCap != CastActingCapability.EnumMood)
                {
                    var rightAct = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                    if (!string.IsNullOrWhiteSpace(directionDraft))
                    {
                        var resetBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            Content = L10n.T("恢复自然"),
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(p.T3),
                        };
                        resetBtn.Click += (_, _) =>
                        {
                            directionDraft = "";
                            moodDraft = CastMood.Neutral;
                            CommitDelivery(closeAfter: false);
                            RebuildFlyout();
                        };
                        rightAct.Children.Add(resetBtn);
                    }
                    var applyBtn = CastUiHelper.CreateLiftedWhitePillButton(
                        new TextBlock { Text = L10n.T("应用"), FontSize = 11.5, FontWeight = FontWeights.SemiBold },
                        26, false, dark, false);
                    applyBtn.Padding = new Thickness(10, 0, 10, 0);
                    applyBtn.Click += (_, _) => CommitDelivery(closeAfter: true);
                    rightAct.Children.Add(applyBtn);
                    Grid.SetColumn(rightAct, 2);
                    actRow.Children.Add(rightAct);
                }
                else
                {
                    var fixedLbl = new TextBlock { Text = L10n.T("固定情绪"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                    Grid.SetColumn(fixedLbl, 2);
                    actRow.Children.Add(fixedLbl);
                }
                host.Children.Add(actRow);

                // Plain voice calm hint + 更换声音
                if (voiceCap == CastActingCapability.Plain)
                {
                    var hintG = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 2, 0, 0) };
                    hintG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    hintG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    hintG.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = L10n.Tr(
                            $"当前「{voiceName}」为平调，语气提示将在声剧或换用带情绪声音后生效",
                            $"\"{voiceName}\" is flat; tone cues apply in Audio Drama or with an expressive voice"),
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                        MaxLines = 2,
                    }));
                    var swapVoiceBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("更换声音"),
                        FontSize = 11,
                        FontWeight = FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    };
                    swapVoiceBtn.Click += (_, _) =>
                    {
                        flyoutRef?.Hide();
                        OpenRightPane("cast", line.RoleId);
                    };
                    Grid.SetColumn(swapVoiceBtn, 1);
                    hintG.Children.Add(swapVoiceBtn);
                    host.Children.Add(hintG);
                }
            }
        }

        RebuildFlyout();

        flyoutRef = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        flyoutRef.Closed += (_, _) => AudioPlayer.StopActivePreview();
        flyoutRef.ShowAt(BookStage, new FlyoutShowOptions { Position = pos, Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft });
    }

    private Mark? ResolveContextMark(string? targetMarkId, int? targetSentence, int? targetOffset)
    {
        var marks = _library.GetMarks(_bookId);
        if (!string.IsNullOrEmpty(targetMarkId))
        {
            var byId = marks.FirstOrDefault(m => m.Id == targetMarkId);
            if (byId is not null) return byId;
        }
        if (targetSentence is int ts && ts >= 0)
        {
            uint? off = targetOffset is int to && to >= 0 ? (uint?)to : null;
            return MarkLookup.FindMarkAtPoint(marks, _currentSection, (uint)ts, off);
        }
        return null;
    }

    private void LookupTappedWord_Click(object sender, RoutedEventArgs e)
    {
        if (_editingMarkWord is not { } w || string.IsNullOrWhiteSpace(w.Text)) return;
        DismissOverlays(clearReaderSelection: true);
        ShowWordLookupCard(w);
    }

    private void LookupSelection_Click(object sender, RoutedEventArgs e)
    {
        if (_editingMarkWord is { } hw && !string.IsNullOrWhiteSpace(hw.Text))
        {
            DismissOverlays(clearReaderSelection: true);
            ShowWordLookupCard(hw);
            return;
        }
        if (_activeSelection is { } sel)
        {
            LookupTextRange(sel.Text, sel.Start, sel.End, sel.Rect);
            return;
        }
        if (_editingMark is { } mk)
        {
            LookupMarkText(mk, fallbackPos: null);
        }
    }

    private void LookupMarkText(Mark mark, Point? fallbackPos)
    {
        var rect = _editingMarkRect
            ?? (fallbackPos is { } fp
                ? new ReaderRect { X = fp.X - 20, Y = fp.Y - 10, Width = 40, Height = 20 }
                : new ReaderRect { X = 260, Y = 180, Width = 80, Height = 24 });
        LookupTextRange(
            mark.Text,
            new ReaderPoint { S = (int)mark.Start.Sentence, O = (int)mark.Start.Offset },
            new ReaderPoint { S = (int)mark.End.Sentence, O = (int)mark.End.Offset },
            rect);
    }

    private void LookupTextRange(string rawText, ReaderPoint start, ReaderPoint end, ReaderRect rect)
    {
        string? query = NormalizeLookupQuery(rawText);
        if (query is null) return;
        string sentence = query;
        try
        {
            var sentences = _library.GetSentences(_bookId, _currentSection);
            if (start.S >= 0 && start.S < sentences.Count)
            {
                string s = sentences[start.S].Trim();
                if (!string.IsNullOrEmpty(s)) sentence = s;
            }
        }
        catch { }

        DismissOverlays(clearReaderSelection: true);
        ShowWordLookupCard(new ReaderWord
        {
            Text = query,
            Start = start,
            End = end,
            Sentence = sentence,
            Rect = rect,
        });
    }

    private void ShowPageContextMenu(Point pos, int? targetSentence = null, int? targetOffset = null, string? targetMarkId = null, ReaderWord? targetWord = null)
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        Mark? contextMark = _editingMark ?? (_activeSelection is null ? ResolveContextMark(targetMarkId, targetSentence, targetOffset) : null);

        var menu = YYContextMenu.BuildIfNonEmpty(dark, _library.Prefs.Tint, m =>
        {
            if (contextMark is { } existingMark)
            {
                ReaderWord? hitWord = (targetWord is { } tw && !string.IsNullOrWhiteSpace(tw.Text)) ? tw : _editingMarkWord;
                if (hitWord is { } hw)
                {
                    m.AddItem($"{L10n.T("查词典")} 「{hw.Text}」", "char-book", () =>
                    {
                        DismissOverlays(clearReaderSelection: true);
                        ShowWordLookupCard(hw);
                    }, rawText: true);
                    m.AddSeparator();
                }
                else if (NormalizeLookupQuery(existingMark.Text) is not null)
                {
                    m.AddItem("查词典", "char-book", () => LookupMarkText(existingMark, pos));
                    m.AddSeparator();
                }

                m.AddItem(string.IsNullOrWhiteSpace(existingMark.Note) ? "写想法…" : "编辑想法…", "pencil", () => _ = OpenThoughtEditorAsync(existingMark));
                if (OfflineVoiceControls.ShadowingFeatureEnabled && !string.IsNullOrWhiteSpace(existingMark.Text))
                {
                    m.AddItem("跟读", "waveform", () =>
                    {
                        string quote = existingMark.Text;
                        uint sec = existingMark.Section;
                        DismissOverlays();
                        OpenSelectionShadowing(quote, contextSentence: null, initialWordInfo: null, forceWord: false, section: sec);
                    });
                }

                FluentNoteUI.AddStylePickerMenuItem(
                    m,
                    existingMark.Style,
                    dark,
                    _library.Prefs.Tint,
                    st =>
                    {
                        if (existingMark.Style == st) return;
                        ChangeMarkStyleWithUndo(existingMark, st);
                    },
                    anchor: BookStage,
                    positionProvider: () => pos,
                    placement: FlyoutPlacementMode.BottomEdgeAlignedLeft);

                m.AddItem("复制原文", "copy", () =>
                {
                    CopyTextToClipboard(existingMark.Text, "已复制原文");
                    DismissOverlays();
                });
                if (!string.IsNullOrWhiteSpace(existingMark.Note))
                {
                    string trimmedNote = existingMark.Note.Trim();
                    m.AddItem("复制想法", "copy", () =>
                    {
                        CopyTextToClipboard(trimmedNote, L10n.T($"已复制想法（{trimmedNote.Length} 字）"));
                        DismissOverlays();
                    });
                    m.AddItem("原文 + 想法", "note-card", () =>
                    {
                        CopyTextToClipboard(FluentNoteUI.FormatQuoteAndNote(existingMark.Text, existingMark.Note, _detail.Summary.Title, existingMark.Section), "已复制原文与想法");
                        DismissOverlays();
                    });
                }
                m.AddItem("分享…", "share-up", async () =>
                {
                    if (RootGrid.XamlRoot is { } xr)
                        await QuoteShareDialog.ShowAsync(_ownerWindow, xr, existingMark.Text, existingMark.Note, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
                });
                m.AddSeparator();
                if (!string.IsNullOrWhiteSpace(existingMark.Note))
                    m.AddItem("仅清空想法（留划线）", "arrow-undo", () => ClearThoughtWithUndo(existingMark));
                m.AddItem("取消划线", "trash", () => DeleteMarkWithUndo(existingMark), danger: true);
            }
            else if (_activeSelection is { } sel && !string.IsNullOrWhiteSpace(sel.Text))
            {
                m.AddItem("划黄色", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Yellow, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Yellow));
                m.AddItem("划蓝色", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Blue, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Blue));
                m.AddItem("划粉色", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Pink, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Pink));
                m.AddItem("划波浪线", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Wave, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Wave));
                m.AddItem("划下划线", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Underline, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Underline));
                m.AddItem("划点线", FluentNoteUI.BuildMarkStyleMenuIcon(MarkStyle.Dotted, dark, p, tc), () => ApplySelectionStyle(MarkStyle.Dotted));
                if (_overlappingSelectionMark is { } overlapMark)
                {
                    m.AddSeparator();
                    m.AddItem("取消已有划线", "trash", () => DeleteMarkWithUndo(overlapMark), danger: true);
                }
                m.AddSeparator();
                m.AddItem("想法…", "notes-edit", () => _ = OpenThoughtEditorAsync());
                m.AddItem("从此处朗读", "speaker", () => SpeakFromSelection_Click(this, new RoutedEventArgs()));
                if (OfflineVoiceControls.ShadowingFeatureEnabled && !string.IsNullOrWhiteSpace(sel.Text))
                    m.AddItem("跟读", "waveform", () => ShadowSelection_Click(this, new RoutedEventArgs()));
                m.AddItem("问书伴", "sparkle", () => AskSelection_Click(this, new RoutedEventArgs()));
                if (NormalizeLookupQuery(sel.Text) is not null)
                    m.AddItem("查词典", "char-book", () => LookupSelection_Click(this, new RoutedEventArgs()));
                m.AddItem("翻译", "translate", () => TranslateSelection_Click(this, new RoutedEventArgs()));
                m.AddItem("着色…", "drop.halffull", () => ColorSelection_Click(this, new RoutedEventArgs()));
                m.AddItem("复制", "copy", () => CopySelection_Click(this, new RoutedEventArgs()));
                m.AddItem("分享…", "share-up", async () =>
                {
                    string quote = sel.Text;
                    DismissOverlays();
                    if (RootGrid.XamlRoot is { } xr)
                        await QuoteShareDialog.ShowAsync(_ownerWindow, xr, quote, null, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
                });
            }
            else
            {
                if (targetWord is { } pageWord && !string.IsNullOrWhiteSpace(pageWord.Text))
                {
                    m.AddItem($"{L10n.T("查词典")} 「{pageWord.Text}」", "char-book", () =>
                    {
                        DismissOverlays(clearReaderSelection: true);
                        ShowWordLookupCard(pageWord);
                    }, rawText: true);
                    m.AddSeparator();
                }
                if (targetSentence is int ts && ts >= 0)
                {
                    m.AddItem("从此处朗读", "speaker", () => StartListenFromSentence(ts));
                    if (_bubblesOn || _dramaModeOn)
                    {
                        var matchLine = _sectionBubbles.FirstOrDefault(b => ts >= b.First && ts <= b.Last);
                        if (matchLine is not null)
                            m.AddItem("设置说话人…", "person-circle", () => ShowBubbleSpeakerFlyout(matchLine, null, pos), runAfterClose: true);
                    }
                    m.AddSeparator();
                }

                bool hasBookmark = false;
                try
                {
                    int curSent = CurrentReadingSentence();
                    hasBookmark = _library.GetBookmarks(_bookId).Any(b => b.Section == _currentSection && Math.Abs((int)b.Sentence - curSent) <= 2);
                }
                catch { }

                m.AddItem(_audio.IsPlaying ? "暂停朗读" : "从这页读", _audio.IsPlaying ? "pause" : "headphones", ToggleListenPlayback);
                m.AddItem("添加 / 取消书签", "bookmark", ToggleBookmarkAtCurrentPosition, iconFilled: hasBookmark);
                m.AddSeparator();
                m.AddItem("书内搜索", "search", () => { OpenLeftPane("search"); FocusLeftSearchBox(); });
                m.AddItem("目录", "list", () => OpenLeftPane("toc"));
                m.AddItem("笔记", "notes-edit", () => OpenRightPane("notes"));
                m.AddItem("书伴", "sparkle", () => OpenRightPane("companion"));
                m.AddSeparator();
                m.AddItem(_isFullScreen ? "退出沉浸阅读" : "沉浸阅读", "fullscreen", () => _ownerWindow.ToggleFullScreen());
            }
        });

        menu?.ShowAt(BookStage, new FlyoutShowOptions { Position = pos, Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft });
    }
}
