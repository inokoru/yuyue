using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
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
    private WordLookupResult? _activeWordLookup;
    private ReaderWord? _activeWordMsg;
    private Task? _dictEntryInitialization;
    private ulong _dictEntryNavigationId;
    private int _dictEntryVersion;
    private bool _wordAlreadySaved;
    private int _wheelAccum;
    private bool _ttsFollowPage = true;
    private int? _autoTurnTargetPage;

    partial void TocProbeOnJumpStart(uint section, string? anchor);
    partial void TocProbeOnLoadSectionReturned();
    partial void TocProbeOnReady();
    partial void TocProbeOnNeighborsDone();
    partial void TocProbeOnLanded();
    partial void TocProbeOnDecorated();
    partial void TocProbeOnInitialReady();

    private PageGeometry BuildGeometry()
    {
        double width = BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 940;
        byte cols = EffectiveColumnCount();
        double measure = _settings.FontSize * 31.0;
        if (_settings.Mode == LayoutMode.Scrolled)
        {
            cols = 1;
            if (_library.Prefs.ReaderScrollWidth is > 0 and <= 100)
                measure = width * _library.Prefs.ReaderScrollWidth / 100.0;
        }
        double margin = Math.Round(Math.Max(width < 520 ? 22 : 38, (width / cols - measure) / 2.0));
        return new PageGeometry(
            Paging: Paging.Snap,
            Margin: margin,
            Top: 28,
            Bottom: 28,
            Columns: cols,
            ReducedMotion: _library.Prefs.ImmersiveNoAnimation || _library.Prefs.GlobalEinkMode);
    }

    private void LoadSection(uint section, bool forceReload = false, int? continuousCarry = null, bool syncAudio = false)
    {
        ++_sectionNavigation;
        if (_pendingTocTarget is { } target && target.Section != section)
            _pendingTocTarget = null;
        _pendingContinuousCarry = continuousCarry;
        _currentSection = section;
        _currentPage = 0;
        _currentSentence = 0;
        _scrollProgress = 0;
        _autoTurnTargetPage = null;
        _layout = null;
        _currentSentences = [];
        _ = LoadSpokenSentencesAsync(section, _sectionNavigation, syncAudio);

        DismissOverlays();
        UpdateHeaderAndStatus();
        _pager.OpenSection(section, forceReload, joinAtEnd: _pendingEndOfSection, continuousCarry: continuousCarry);
        // Rebuilding the whole TOC tree here froze the UI on large books. Just move the current mark.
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
        int page = _settings.Mode == LayoutMode.Paginated ? await host.CurrentPageAsync() : 0;
        int? sentence = await host.CurrentSentenceAsync();
        if (!StillCurrent()) return;
        _currentPage = page;
        _currentSentence = sentence ?? _layout?.FirstSentenceOn(page) ?? 0;
        UpdateHeaderAndStatus();
        SaveCurrentProgress();
    }

    private void PushGeometryToReader()
    {
        if (!_pager.IsInitialized) return;
        var g = BuildGeometry();
        _ = _pager.ApplySettingsAllAsync(new
        {
            margin = g.Margin,
            top = g.Top,
            bottom = g.Bottom,
            cols = g.Columns,
            motion = g.ReducedMotion ? "reduced" : "full",
        });
    }

    private void PushSettingsToReader(bool save) => _ = PushSettingsToReaderAsync(save);

    private Task PushSettingsToReaderAsync(bool save)
    {
        if (save)
        {
            if (_ownSettings) _library.SetBookReaderSettings(_bookId, _settings);
            else
            {
                _library.SaveReaderSettings(_settings);
                App.CurrentApp.BroadcastReaderSettingsChanged();
            }
        }

        ApplyPaperAndChrome();
        if (!_pager.IsInitialized) return Task.CompletedTask;

        var resolved = PaperAppearance.Resolve(_library, _settings);
        Paper effectivePreset = resolved.Preset;
        string? paperStyle = null;
        string? texture = null;
        if (resolved.Custom is { } cp)
        {
            try
            {
                effectivePreset = YuyueCoreMethods.PaperColors(cp).Preset;
                paperStyle = YuyueCoreMethods.PaperStyle(cp);
                texture = cp.Texture == PaperTexture.None ? null : cp.Texture.ToString().ToLowerInvariant();
            }
            catch { }
        }

        var g = BuildGeometry();
        return _pager.ApplySettingsAllAsync(new
        {
            paper = PaperAppearance.PaperCssId(effectivePreset),
            paperStyle,
            texture,
            tint = _library.Prefs.Tint.Id,
            eink = _library.Prefs.GlobalEinkMode,
            einkGray = _library.Prefs.GlobalEinkMode && _library.Prefs.GlobalEinkGray,
            mode = _settings.Mode == LayoutMode.Scrolled ? "scrolled" : "paginated",
            paging = "snap",
            fontSize = _settings.FontSize,
            lineHeight = _settings.LineHeight,
            paragraphSpacing = _settings.ParagraphSpacing,
            justify = _settings.Justify,
            indent = _settings.Indent,
            font = ResolveFontCssValue(_settings.Font, _settings.FontFace),
            compress = _settings.Compress,
            inkStyle = ColorRulesDialog.ReadHighlightCss(_settings.ReadHighlight),
            inkColors = ColorRulesDialog.InkColorsCss(_settings.ReadHighlightColor),
            motion = g.ReducedMotion ? "reduced" : "full",
            margin = g.Margin,
            top = g.Top,
            bottom = g.Bottom,
            cols = g.Columns,
        });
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
            _ => "var(--yy-p-font)",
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
            _ => null,
        };
    }

    private async Task ApplySectionBubblesAsync()
    {
        uint targetSection = _currentSection;
        try
        {
            if (_bubblesOn)
            {
                var lines = await Task.Run(() => _library.Core.SectionBubbles(_bookId, targetSection));
                if (_disposed || _currentSection != targetSection) return;
                _sectionBubbles = lines;
                if (_pager.IsInitialized) await _pager.Current.SetBubblesAsync(lines);
            }
            else
            {
                _sectionBubbles = [];
                if (_pager.IsInitialized) await _pager.Current.SetBubblesAsync(null);
            }
        }
        catch { }
    }

    private async Task DecorateSectionHostAsync(ReaderWebViewHost host, uint section)
    {
        try
        {
            await host.SetUiAsync(L10n.IsEnglish ? "en" : L10n.IsTraditional ? "zh-Hant" : "zh");

            if (_bubblesOn)
            {
                BubbleLine[] lines;
                try { lines = await Task.Run(() => _library.Core.SectionBubbles(_bookId, section)); }
                catch { lines = []; }
                if (_disposed) return;
                if (section == _currentSection) _sectionBubbles = lines;
                await host.SetBubblesAsync(lines);
            }
            else
            {
                if (section == _currentSection) _sectionBubbles = [];
                await host.SetBubblesAsync(null);
            }

            if (_pairedMap is not null)
            {
                try
                {
                    var secRows = _pairedMap.Rows.Where(r => r.Section == section).ToArray();
                    var unread = secRows.Where(r => r.By == SyncBy.Unread).Select(r => (int)r.Sentence).ToArray();
                    await host.SetUnreadAsync(unread.Length > 0 ? unread : null, unread.Length > 0 ? L10n.Tr("原声略过", "Unread in audio") : null);
                    var unsure = secRows.Where(r => r.By == SyncBy.Spread || r.Conf < 90).Select(r => (int)r.Sentence).OrderBy(x => x).ToArray();
                    if (unsure.Length > 0) await host.SetFlagAsync(unsure[0], unsure[^1]);
                    else await host.SetFlagAsync(null);
                }
                catch { }
            }

            var marks = await Task.Run(() => _library.GetMarks(_bookId).Where(m => m.Section == section).ToList());
            await host.SetMarksAsync(marks);

            SectionColorLayer[] colorLayers;
            try { colorLayers = await Task.Run(() => _library.Core.SectionColorLayers(_bookId, section)); }
            catch { colorLayers = []; }
            if (!_disposed) await host.SetColorLayersAsync(colorLayers);

            bool isForeign = IsForeignBook();
            await host.SetLookupAsync(isForeign && _library.Prefs.ForeignLookup);
            if (isForeign)
            {
                if (_library.Prefs.ForeignMarkVocab)
                    await host.SetVocabAsync(_library.GetWords().Where(w => !w.Known).Select(w => w.Word));
                else
                    await host.SetVocabAsync([]);

                if (_library.Prefs.ForeignGlossEnabled && (_library.Prefs.GlossLevel > 0 || _library.Prefs.GlossVocabOnly))
                {
                    byte lvl = _library.Prefs.GlossLevel > 0 ? _library.Prefs.GlossLevel : (byte)3;
                    bool vocabularyOnly = _library.Prefs.GlossVocabOnly;
                    var glosses = await Task.Run(() => _library.GetGlosses(_bookId, section, lvl, vocabularyOnly));
                    await host.SetGlossesAsync(glosses);
                }
                else
                {
                    await host.SetGlossesAsync([]);
                }
            }

            if (_translationsActive)
            {
                var paragraphs = await host.GetForeignParagraphsAsync();
                if (paragraphs.Count > 0 && !_disposed)
                {
                    var cache = await Task.Run(LoadTranslationCache);
                    var cachedItems = new List<(int Last, string Text)>();
                    foreach (var para in paragraphs)
                    {
                        if (string.IsNullOrWhiteSpace(para.text)) continue;
                        string key = TranslationCacheKey(section, para.last, para.text);
                        if (cache.TryGetValue(key, out var cached) && !string.IsNullOrWhiteSpace(cached))
                            cachedItems.Add((para.last, cached));
                    }
                    if (cachedItems.Count > 0 && !_disposed)
                        await host.SetTranslationsAsync(cachedItems, _translateOnly);
                }
            }
        }
        catch { }
    }

    private async Task RefreshSectionOverlaysAsync()
    {
        if (!_pager.IsInitialized) return;
        await DecorateSectionHostAsync(_pager.Current, _currentSection);
    }

    public async Task RefreshColorLayersAsync()
    {
        if (_disposed || !_pager.IsInitialized) return;
        await _pager.ForEachReadySlotAsync(async (host, sec) =>
        {
            try
            {
                var layers = await Task.Run(() => _library.Core.SectionColorLayers(_bookId, sec));
                if (!_disposed) await host.SetColorLayersAsync(layers);
            }
            catch { }
        });
    }

    private bool IsForeignBook()
    {
        string lang = _detail.Summary.Language ?? "";
        return !string.IsNullOrWhiteSpace(lang) && !lang.StartsWith("zh", StringComparison.OrdinalIgnoreCase);
    }

    private async Task<bool> TryOpenMarkCardAsync(string? markId, ReaderRect? fallbackRect, bool pulseHandles = false)
    {
        if (string.IsNullOrEmpty(markId)) return false;
        var found = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == markId);
        if (found is null) return false;
        _editingMark = found;
        _activeSelection = null;
        if (_pager.IsInitialized)
            _ = _pager.Current.SetActiveMarkAsync(found.Id, pulseHandles);
        var rect = fallbackRect
            ?? await _pager.Current.MarkRectAsync(found.Id)
            ?? new ReaderRect { X = 260, Y = 180, Width = 80, Height = 24 };
        if (_disposed) return true;
        ShowSelectionCard(rect, existingMark: found);
        return true;
    }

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
                    _layout = new SectionLayout(msg.PageCount ?? 1, msg.SentencePages, msg.PageFirstSentence);
                    if (msg.Type == "ready")
                    {
                        uint sectionAtStart = _currentSection;
                        long navigation = _sectionNavigation;
                        var host = _pager.Current;
                        if (msg.Section != sectionAtStart) return;
                        // Do not re-apply typography here: core already wrote it into the HTML, and
                        // applySettings used to force a full relayout before the TOC/search jump.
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
                            bool fromEnd = _pendingEndOfSection;
                            _pendingEndOfSection = false;
                            await host.ScrollToSectionEdgeAsync(fromEnd, carry);
                            if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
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
                            if (_settings.Mode == LayoutMode.Scrolled) _scrollProgress = 1.0;
                        }
                        else if (_pendingJumpSentence is int jumpS)
                        {
                            _pendingJumpSentence = null;
                            int clampedS = Math.Max(0, jumpS);
                            await _pager.Current.ScrollToSentenceAsync(clampedS, animated: false, align: "top");
                            if (_disposed || _currentSection != sectionAtStart) return;
                            _currentSentence = clampedS;
                            _currentPage = _settings.Mode == LayoutMode.Paginated
                                ? await _pager.Current.CurrentPageAsync()
                                : (_layout?.PageOf(clampedS) ?? 0);
                        }

                        _ = _pager.PreloadNeighborsAsync(_currentSection);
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
                    _currentPage = Math.Max(0, msg.Page ?? 0);
                    _currentSentence = _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence;
                    if (_autoTurnTargetPage == _currentPage)
                    {
                        _autoTurnTargetPage = null;
                    }
                    else
                    {
                        TickReturnPillTurn();
                        if (_audio.IsPlaying && _speakingSentence >= 0 && _layout is not null)
                        {
                            _autoTurnTargetPage = null;
                            _ttsFollowPage = _currentPage == _layout.PageOf(_speakingSentence);
                        }
                    }
                    UpdateHeaderAndStatus();
                    SaveCurrentProgress();
                    break;

                case "scroll":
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

                    UpdateHeaderAndStatus();
                    SaveCurrentProgress();
                    if (_settings.Mode == LayoutMode.Scrolled
                        && _library.NextSection(_bookId, _currentSection) is null
                        && _currentSentences.Count > 0
                        && _currentSentence >= Math.Max(0, _currentSentences.Count - 2))
                    {
                        _ = MaybeOfferFinishedSheetAsync();
                    }
                    break;

                case "activePage":
                    if (msg.Page is int pg && pg >= 0 && _settings.Mode == LayoutMode.Paginated && (_audio.IsPlaying || TtsBarHost.Visibility == Visibility.Visible) && _ttsFollowPage && pg != _currentPage)
                    {
                        await JumpToPageAsync(pg);
                    }
                    break;

                case "selection":
                    if (msg.Start is not null && msg.End is not null && !string.IsNullOrWhiteSpace(msg.Text) && msg.Rect is not null)
                    {
                        if (_editingMark is not null && _pager.IsInitialized)
                            _ = _pager.Current.SetActiveMarkAsync(null);
                        _editingMark = null;
                        _activeSelection = (msg.Start, msg.End, msg.Text.Trim(), msg.Rect);
                        ShowSelectionCard(msg.Rect, existingMark: null);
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
                    ReaderRect? tapRect = msg.Rect ?? (msg.X is double rx && msg.Y is double ry
                        ? new ReaderRect { X = rx - 20, Y = ry - 10, Width = 40, Height = 20 }
                        : null);
                    if (msg.Link is { } tapLink)
                    {
                        HandleReaderLink(tapLink, tapRect);
                        break;
                    }
                    if (!string.IsNullOrEmpty(msg.Mark))
                    {
                        var markRect = msg.Rect ?? await _pager.Current.MarkRectAsync(msg.Mark) ?? tapRect;
                        if (_disposed) return;
                        if (await TryOpenMarkCardAsync(msg.Mark, markRect))
                            break;
                    }
                    if (msg.Word is { } tapWord && !string.IsNullOrWhiteSpace(tapWord.Text))
                    {
                        ShowWordLookupCard(tapWord);
                        break;
                    }
                    if (HasOpenOverlay())
                    {
                        DismissOverlays();
                        break;
                    }
                    if (msg.X is double tx && BookStage.ActualWidth > 0 && _settings.Mode == LayoutMode.Paginated)
                    {
                        if (tx < BookStage.ActualWidth * 0.16)
                            await PrevPageOrSectionAsync();
                        else if (tx > BookStage.ActualWidth * 0.84)
                            await NextPageOrSectionAsync();
                    }
                    break;
                }

                case "wheel":
                    if (msg.Ctrl == true && msg.DeltaY is double dy)
                    {
                        // Native Windows Ctrl+Wheel real-time reading font size zoom!
                        AdjustFontSize(dy < 0 ? +1 : -1);
                    }
                    else if (_settings.Mode == LayoutMode.Paginated && msg.DeltaY is double pdy)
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
                    if (_settings.Mode != LayoutMode.Scrolled || msg.DeltaY is not double direction) break;
                    bool backward = direction < 0;
                    uint? target = backward ? _library.PreviousSection(_bookId, _currentSection) : _library.NextSection(_bookId, _currentSection);
                    if (target is uint chapter)
                    {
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
                            var bl = _sectionBubbles[lineIdx];
                            ShowBubbleSpeakerFlyout((int)bl.First, (int)bl.LineStart, msg.Choice, new Point(bx, by));
                        }
                        else
                        {
                            ShowBubbleSpeakerFlyout(lineIdx, msg.Offset ?? 0, msg.Choice, new Point(bx, by));
                        }
                    }
                    break;

                case "context":
                case "winContext":
                    if (msg.X is double rcx && msg.Y is double rcy)
                        ShowPageContextMenu(new Point(rcx, rcy), targetSentence: msg.Sentence, targetOffset: msg.Offset);
                    break;

                case "winKey":
                    HandleForwardedWebViewKey(msg);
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
        bool ctrl = msg.Ctrl == true;
        bool shift = msg.Shift == true;
        bool alt = msg.Alt == true;
        string k = msg.Key ?? "";
        string c = msg.Code ?? "";

        if (k == "F11") { _ownerWindow.ToggleFullScreen(); return; }
        if (k == "F3") { StepSearchHit(forward: !shift); return; }
        if (k == "Escape")
        {
            if (HasOpenOverlay())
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
        if (ctrl && alt)
        {
            if (k is "t" or "T" || c == "KeyT") { ToggleLeftPaneTab("toc"); return; }
            if (k is "n" or "N" || c == "KeyN") { ToggleRightPaneTab("notes"); return; }
            if (k == "ArrowUp") { MoveToPreviousSection(joinAtEnd: false); return; }
            if (k == "ArrowDown") { MoveToNextSection(); return; }
        }
        if (k == " " || k == "Spacebar") { HandleSpaceKey(); return; }
        if (!ctrl && !alt && (_activeSelection is not null || _editingMark is not null))
        {
            if (k == "1" || c == "Numpad1") { ApplySelectionStyle(MarkStyle.Yellow); return; }
            if (k == "2" || c == "Numpad2") { ApplySelectionStyle(MarkStyle.Blue); return; }
            if (k == "3" || c == "Numpad3") { ApplySelectionStyle(MarkStyle.Pink); return; }
            if (k == "4" || c == "Numpad4") { ApplySelectionStyle(MarkStyle.Wave); return; }
        }
        if (!ctrl && !alt && k is "ArrowRight" or "PageDown") { _ = NextPageOrSectionAsync(); return; }
        if (!ctrl && !alt && k is "ArrowLeft" or "PageUp") { _ = PrevPageOrSectionAsync(); return; }
        if (!ctrl && !alt && k == "ArrowDown")
        {
            if (_settings.Mode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: true);
            else _ = NextPageOrSectionAsync();
            return;
        }
        if (!ctrl && !alt && k == "ArrowUp")
        {
            if (_settings.Mode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: false);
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
        if (ctrl && !alt && (k == "f" || k == "F")) { OpenLeftPane("search"); FocusLeftSearchBox(); return; }
        if (ctrl && !alt && (k == "d" || k == "D")) { ToggleBookmarkAtCurrentPosition(); return; }
        if (ctrl && !alt && (k == "g" || k == "G")) { StatusProgress_Click(StatusProgressBtn, new RoutedEventArgs()); return; }
        if (ctrl && !alt && !shift && (k == "i" || k == "I")) { OpenBookInfo(); return; }
        if (ctrl && !alt && (k == "[" || c == "BracketLeft"))
        {
            if (_audio.IsPlaying || TtsBarHost.Visibility == Visibility.Visible) _audio.Previous();
            return;
        }
        if (ctrl && !alt && (k == "]" || c == "BracketRight"))
        {
            if (_audio.IsPlaying || TtsBarHost.Visibility == Visibility.Visible) _audio.Next();
            return;
        }
        if (ctrl && !alt && !shift && (k == "w" || k == "W")) { if (_ownerWindow.ActiveTab is { } tab && !tab.IsPinned) _ = _ownerWindow.CloseTabAsync(tab); return; }
        if (ctrl && !alt && (k == "k" || k == "K") && _ownerWindow.WindowXamlRoot is { } xr) { _ = Yuyue.Shelf.QuickSearchDialog.ShowAsync(xr, _library, _bookId); return; }
        if (ctrl && !alt && k == ",") { _ownerWindow.ShowSettings("reading"); return; }
        if (ctrl && !alt && (k == "=" || k == "+")) { AdjustFontSize(+1); return; }
        if (ctrl && !alt && (k == "-" || k == "_")) { AdjustFontSize(-1); return; }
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

    private Task ScrollLinesAsync(bool down)
    {
        if (!_pager.IsInitialized) return Task.CompletedTask;
        string behavior = (_library.Prefs.ImmersiveNoAnimation || _library.Prefs.GlobalEinkMode) ? "auto" : "smooth";
        int delta = down ? 120 : -120;
        return _pager.Current.CallAsync($"window.scrollBy({{ top: {delta}, behavior: '{behavior}' }});");
    }

    private async Task JumpToPageAsync(int page)
    {
        if (!_pager.IsInitialized || _disposed) return;
        int clamped = Math.Clamp(page, 0, Math.Max(0, (_layout?.PageCount ?? 1) - 1));
        _autoTurnTargetPage = clamped;
        _currentPage = clamped;
        _currentSentence = _layout?.FirstSentenceOn(clamped) ?? _currentSentence;
        await _pager.Current.ScrollToPageAsync(clamped, animated: !_library.Prefs.ImmersiveNoAnimation);
        if (_disposed) return;
        UpdateHeaderAndStatus();
        SaveCurrentProgress();
    }

    private Task NextPageOrSectionAsync() => TurnPageOrSectionAsync(forward: true);

    private Task PrevPageOrSectionAsync() => TurnPageOrSectionAsync(forward: false);

    private async Task TurnPageOrSectionAsync(bool forward)
    {
        if (_disposed || !_pager.CurrentIsReady || _pager.CurrentSection != _currentSection) return;
        long navigation = _sectionNavigation;
        var host = _pager.Current;
        DismissOverlays(clearReaderSelection: false);
        bool readingAloud = _audio.IsPlaying;
        if (readingAloud)
        {
            _autoTurnTargetPage = null;
            _ttsFollowPage = false;
        }
        bool moved = await host.TurnPageAsync(forward, animated: !_library.Prefs.ImmersiveNoAnimation);
        if (_disposed || navigation != _sectionNavigation || host != _pager.Current) return;
        if (moved)
        {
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
        _settings.Mode == LayoutMode.Scrolled
            ? Math.Max(0, _currentSentence)
            : Math.Max(0, _layout?.FirstSentenceOn(_currentPage) ?? _currentSentence);

    private void SaveCurrentProgress()
    {
        try
        {
            int sent = CurrentReadingSentence();
            _library.SaveProgress(_bookId, _currentSection, (uint)Math.Max(0, sent));
        }
        catch { }
    }

    // ---------- Overlays: Selection / Word / Sentence / Footnote / Translation ----------
    private bool HasOpenOverlay() =>
        SelectionCard.Visibility == Visibility.Visible
        || WordCard.Visibility == Visibility.Visible
        || SentenceCard.Visibility == Visibility.Visible
        || InfoPopupCard.Visibility == Visibility.Visible;

    private void DismissOverlays(bool clearReaderSelection = true)
    {
        SelectionCard.Visibility = Visibility.Collapsed;
        SelectionCard.Opacity = 1;
        SelectionCard.IsHitTestVisible = true;
        WordCard.Visibility = Visibility.Collapsed;
        SentenceCard.Visibility = Visibility.Collapsed;
        InfoPopupCard.Visibility = Visibility.Collapsed;
        DictEntryWebView.Visibility = Visibility.Collapsed;
        _dictFullExpanded = false;
        _activeSelection = null;
        _editingMark = null;
        try { _sentenceTransCts?.Cancel(); } catch { }
        if (_pager.IsInitialized)
        {
            _ = _pager.Current.SetActiveMarkAsync(null);
            if (clearReaderSelection)
                _ = _pager.Current.ClearReaderSelectionAsync();
        }
    }

    private void PositionOverlayCard(Border card, ReaderRect rect, double cardWidth, double estHeight)
    {
        double stageW = Math.Max(400, BookStage.ActualWidth);
        double stageH = Math.Max(300, BookStage.ActualHeight);
        double x = Math.Clamp(rect.X + rect.Width / 2.0 - cardWidth / 2.0, 14, Math.Max(14, stageW - cardWidth - 14));
        double y = rect.Y - estHeight - 10;
        if (y < 10) y = Math.Min(stageH - estHeight - 12, rect.Y + rect.Height + 10);
        card.Margin = new Thickness(Math.Round(x), Math.Round(Math.Max(10, y)), 0, 0);
    }

    private void ShowSelectionCard(ReaderRect rect, Mark? existingMark)
    {
        WordCard.Visibility = Visibility.Collapsed;
        SentenceCard.Visibility = Visibility.Collapsed;
        InfoPopupCard.Visibility = Visibility.Collapsed;
        if (_pager.IsInitialized)
            _ = _pager.Current.SetLookingAsync(null, null);

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var p = ThemeHelper.Palette(dark);
        bool hasNote = existingMark is not null && !string.IsNullOrWhiteSpace(existingMark.Note);

        // Highlight active fill swatch or elevated line capsule inside the native stone rail
        var activeStyle = existingMark?.Style;
        var ringBrush = ThemeHelper.Brush(tc.Accent);
        var clearBrush = new SolidColorBrush(Colors.Transparent);
        var activePillBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 69, 67, 61) : Color.FromArgb(255, 255, 255, 255));
        var activePillRim = ThemeHelper.Brush(dark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(14, 0, 0, 0));

        MarkSwatchYellow.BorderBrush = activeStyle == MarkStyle.Yellow ? ringBrush : clearBrush;
        MarkSwatchBlue.BorderBrush = activeStyle == MarkStyle.Blue ? ringBrush : clearBrush;
        MarkSwatchPink.BorderBrush = activeStyle == MarkStyle.Pink ? ringBrush : clearBrush;

        foreach (var (btn, st) in new[]
        {
            (MarkSwatchWave, MarkStyle.Wave),
            (MarkSwatchUnderline, MarkStyle.Underline),
            (MarkSwatchDotted, MarkStyle.Dotted),
        })
        {
            bool on = activeStyle == st;
            btn.Background = on ? activePillBg : clearBrush;
            btn.BorderBrush = on ? activePillRim : clearBrush;
            btn.Content = BuildMarkLineGlyph(st, on, dark, p.T1, tc.Accent, 22, 18);
        }

        DeleteMarkBtn.Visibility = existingMark is not null ? Visibility.Visible : Visibility.Collapsed;
        SelectionThoughtBtn.Content = L10n.T(hasNote ? "改想法" : "想法");
        SelectionThoughtBtn.Foreground = ThemeHelper.Brush(hasNote ? tc.Accent : p.T1);

        if (hasNote && existingMark is not null)
        {
            SelectionNotePreviewText.Text = existingMark.Note!;
            SelectionNoteSection.Visibility = Visibility.Visible;
        }
        else
        {
            SelectionNoteSection.Visibility = Visibility.Collapsed;
        }

        SelectionCard.Opacity = 1;
        SelectionCard.IsHitTestVisible = true;
        PositionOverlayCard(SelectionCard, rect, 336, hasNote ? 140 : 96);
        SelectionCard.Visibility = Visibility.Visible;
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
            ShowReaderAlert("已调整划线范围", "撤销", () =>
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
            }, seconds: 6);
        }
        catch (Exception ex)
        {
            ShowReaderAlert($"{L10n.T("保存失败")} · {ex.Message}");
        }
    }

    private void ShowWordLookupCard(ReaderWord w)
    {
        SelectionCard.Visibility = Visibility.Collapsed;
        SentenceCard.Visibility = Visibility.Collapsed;
        InfoPopupCard.Visibility = Visibility.Collapsed;
        DictEntryWebView.Visibility = Visibility.Collapsed;
        _dictFullExpanded = false;
        _activeWordMsg = w;
        _activeWordLookup = _library.LookUpWordRich(w.Text);

        string headword = _activeWordLookup?.Headword ?? w.Text;
        WordHeadwordText.Text = headword;
        WordPhoneticText.Text = _activeWordLookup?.Phonetic ?? "";
        WordPhoneticText.Visibility = string.IsNullOrWhiteSpace(WordPhoneticText.Text) ? Visibility.Collapsed : Visibility.Visible;
        WordMeaningText.MaxLines = 5;
        WordMeaningText.Text = _activeWordLookup?.Summary ?? L10n.T("本地词典未收录该词，可划选后点击「翻译」或「问书伴」。");
        string sourceText = _activeWordLookup?.Source ?? "";
        try
        {
            uint bookCount = _library.GetBookWordCount(_bookId, headword);
            if (bookCount > 0)
            {
                string countNote = L10n.T($"本书出现 {bookCount} 次");
                sourceText = string.IsNullOrEmpty(sourceText) ? countNote : $"{sourceText} · {countNote}";
            }
        }
        catch { }
        WordSourceText.Text = sourceText;

        bool hasRichHtml = !string.IsNullOrWhiteSpace(_activeWordLookup?.Html);
        FullDictEntryBtn.Content = L10n.T("完整释义");
        FullDictEntryBtn.Visibility = hasRichHtml ? Visibility.Visible : Visibility.Collapsed;

        var existingWord = _library.GetWords().FirstOrDefault(x =>
            string.Equals(x.Word, headword, StringComparison.OrdinalIgnoreCase)
            || string.Equals(x.Word, w.Text, StringComparison.OrdinalIgnoreCase));
        _wordAlreadySaved = existingWord is not null && !existingWord.Known;
        WordSaveBtn.Content = L10n.T(_wordAlreadySaved ? "已在生词本" : "加入生词");

        PositionOverlayCard(WordCard, w.Rect, 356, 165);
        WordCard.Visibility = Visibility.Visible;
        _ = SetFullDictEntryAsync(hasRichHtml && _library.Prefs.ForeignExpandDefinition);
        _ = _pager.Current.SetLookingAsync(w.Start, w.End);

        if (_library.Prefs.ForeignSpeakOnLookup && !string.IsNullOrWhiteSpace(headword))
            _ = SpeakForeignWordSafeAsync(headword);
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
            if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 165);
            return;
        }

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
        double height = BookStage.ActualHeight;
        return Math.Max(1, Math.Min(height - 115, height * Math.Clamp(_library.Prefs.ForeignDefinitionHeightPercent, 20, 70) / 100));
    }

    private async Task InitializeDictEntryWebViewAsync()
    {
        var env = await ReaderWebViewHost.GetSharedEnvironmentAsync(_library.DataDir);
        await DictEntryWebView.EnsureCoreWebView2Async(env);
        var web = DictEntryWebView.CoreWebView2;
        web.Settings.IsScriptEnabled = false;
        web.Settings.AreDefaultContextMenusEnabled = false;
        web.Settings.IsStatusBarEnabled = false;
        web.Settings.IsWebMessageEnabled = false;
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

            double height = MaxDictEntryHeight();
            try
            {
                string measured = await web.ExecuteScriptAsync(
                    "Math.ceil(Math.max(document.body.getBoundingClientRect().height, document.body.scrollHeight))");
                if (JsonSerializer.Deserialize<double?>(measured) is double contentHeight && contentHeight > 0)
                    height = Math.Min(contentHeight, MaxDictEntryHeight());
            }
            catch { }
            if (version != _dictEntryVersion || !IsFullDictEntryVisible || ev.NavigationId != _dictEntryNavigationId) return;
            DictEntryWebView.Height = height;
            DictEntryWebView.Opacity = 1;
            if (_activeWordMsg is not null) PositionOverlayCard(WordCard, _activeWordMsg.Rect, 356, 100 + height);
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

    private async Task SpeakForeignWordSafeAsync(string word)
    {
        try { await AudioPlayer.SpeakForeignWordAsync(_library, word, _detail.Summary.Language); }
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

    private void ApplySelectionStyle(MarkStyle style)
    {
        if (_editingMark is { } existing)
        {
            _library.SetMarkStyle(_bookId, existing.Id, style);
        }
        else if (_activeSelection is { } sel)
        {
            _library.AddMark(
                _bookId, _currentSection,
                new TextPoint((uint)sel.Start.S, (uint)sel.Start.O),
                new TextPoint((uint)sel.End.S, (uint)sel.End.O),
                sel.Text, style);
        }

        DismissOverlays();
        RefreshMarkViews();
    }

    private static bool IsLongNote(string? note) =>
        !string.IsNullOrWhiteSpace(note) && (note.Length > 120 || note.Count(c => c == '\n') >= 3);

    private void CopyTextToClipboard(string text, string toast)
    {
        var dp = new DataPackage();
        dp.SetText(text);
        Clipboard.SetContent(dp);
        ShowReaderAlert(toast);
    }

    private string FormatQuoteAndNote(Mark mark)
    {
        var sb = new StringBuilder();
        sb.Append("> ").Append(mark.Text);
        if (!string.IsNullOrWhiteSpace(mark.Note))
            sb.Append("\n\n").Append(mark.Note.Trim());
        string title = _detail.Summary.Title ?? "";
        if (!string.IsNullOrEmpty(title))
            sb.Append("\n\n——《").Append(title).Append("》").Append(L10n.T($"第 {mark.Section + 1} 节"));
        return sb.ToString();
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
            ShowReaderAlert("已清空想法，原划线已保留", "撤销", () =>
            {
                try
                {
                    _library.SetMarkNote(_bookId, mark.Id, prevNote);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复想法");
                }
                catch { }
            }, seconds: 6);
        }
        catch (Exception ex)
        {
            ShowReaderAlert($"{L10n.T("保存失败")} · {ex.Message}");
        }
    }

    private void DeleteMarkWithUndo(Mark mark)
    {
        bool hadNote = !string.IsNullOrWhiteSpace(mark.Note);
        try
        {
            _library.DeleteMark(_bookId, mark.Id);
            if (_editingMark?.Id == mark.Id) DismissOverlays();
            RefreshMarkViews();
            ShowReaderAlert(hadNote ? "已删除划线与想法" : "已删除划线", "撤销", () =>
            {
                try
                {
                    _library.RestoreMark(_bookId, mark.Id);
                    RefreshMarkViews();
                    ShowReaderAlert("已恢复该条笔记");
                }
                catch { }
            }, seconds: 6);
        }
        catch (Exception ex)
        {
            ShowReaderAlert($"{L10n.T("删除失败")} · {ex.Message}");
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

    private async Task OpenThoughtEditorAsync(Mark? mark = null, bool focusMode = false)
    {
        try { await PromptEditThoughtAsync(mark, focusMode); }
        catch (Exception ex) { ShowReaderAlert($"{L10n.T("保存失败")} · {ex.Message}"); }
    }

    private async Task PromptEditThoughtAsync(Mark? mark, bool focusMode = false)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var capturedMark = mark ?? _editingMark;
        var capturedSelection = _activeSelection;
        uint capturedSection = capturedMark?.Section ?? _currentSection;
        string initialNote = capturedMark?.Note ?? "";
        string quote = capturedMark?.Text ?? capturedSelection?.Text ?? "";
        if (capturedMark is null && string.IsNullOrWhiteSpace(quote)) return;

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        bool committed = false;
        bool inFocus = focusMode;
        bool quoteCollapsed = false;
        bool allowDiscard = false;
        MarkStyle activeStyle = capturedMark?.Style ?? MarkStyle.Yellow;
        ContentDialog dlg = null!;

        // Header: [styleDot] 第 X 节 pill + 写想法/改想法/专注写作室 + · 未保存 | 专注写作 + ×
        var headerDot = new Border
        {
            Width = 7,
            Height = 7,
            CornerRadius = new CornerRadius(3.5),
            Background = ThemeHelper.Brush(MarkStyleDotColor(activeStyle, tc)),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var badgeInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        badgeInner.Children.Add(headerDot);
        badgeInner.Children.Add(new TextBlock
        {
            Text = L10n.T($"第 {capturedSection + 1} 节"),
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(tc.Accent),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var headerPill = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(tc.AccentSoft),
            Padding = new Thickness(8, 3, 8, 3),
            Child = badgeInner,
        };
        var titleText = new TextBlock
        {
            Text = L10n.T(inFocus ? "专注写作室" : (string.IsNullOrWhiteSpace(initialNote) ? "写想法" : "改想法")),
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var unsavedTag = new TextBlock
        {
            Text = L10n.T("· 未保存"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(tc.Accent),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
        };
        var headerLeft = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { headerPill, titleText, unsavedTag },
        };

        var focusToggleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T(inFocus ? "退出专注" : "专注写作"),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            MinHeight = 26,
            Padding = new Thickness(9, 2, 9, 2),
            CornerRadius = new CornerRadius(7),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var closeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = "×",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            Background = ThemeHelper.Brush(p.Inset),
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(13),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var headerRight = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { focusToggleBtn, closeBtn },
        };
        var titleHeader = new Grid { ColumnSpacing = 8 };
        titleHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        titleHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        titleHeader.Children.Add(headerLeft);
        Grid.SetColumn(headerRight, 1);
        titleHeader.Children.Add(headerRight);

        // Upper Quote Zone
        var quoteHost = new Border();
        void RefreshQuoteVisual()
        {
            int lines = quoteCollapsed ? 1 : (inFocus ? 5 : 4);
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
            Padding = new Thickness(0, 0, 4, 0),
        };
        copyQuoteBtn.Click += (_, _) =>
        {
            CopyTextToClipboard(quote, "已复制原文");
            copyQuoteBtn.Content = L10n.T("✓ 已复制原文");
            copyQuoteBtn.Foreground = ThemeHelper.Brush(p.Ok);
            _ = Task.Delay(1400).ContinueWith(_ => DispatcherQueue.TryEnqueue(() =>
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
        var quoteActionsRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 10,
            Children = { copyQuoteBtn, toggleQuoteBtn },
        };
        var quoteZone = new StackPanel
        {
            Spacing = 8,
            Children = { quoteHost, quoteActionsRow },
        };

        // Dashed Paper Fold Seam
        var dashedSeam = BuildDashedSeam(p.T3);

        // Lower Borderless Paper Writing Zone (NO inner box frame!)
        var clearBrush = new SolidColorBrush(Colors.Transparent);
        var noteBox = new TextBox
        {
            Text = initialNote,
            PlaceholderText = L10n.T("在纸面上自由写下你的想法，支持分段与修改…"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Background = clearBrush,
            BorderBrush = clearBrush,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0, 2, 0, 2),
            MinHeight = 180,
            MaxHeight = 360,
        };
        noteBox.Resources["TextControlBackground"] = clearBrush;
        noteBox.Resources["TextControlBackgroundPointerOver"] = clearBrush;
        noteBox.Resources["TextControlBackgroundFocused"] = clearBrush;
        noteBox.Resources["TextControlBorderBrush"] = clearBrush;
        noteBox.Resources["TextControlBorderBrushPointerOver"] = clearBrush;
        noteBox.Resources["TextControlBorderBrushFocused"] = clearBrush;
        noteBox.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        ScrollViewer.SetVerticalScrollBarVisibility(noteBox, ScrollBarVisibility.Auto);

        var writingZone = new Border
        {
            Child = noteBox,
        };

        var countText = new TextBlock
        {
            Text = L10n.T($"{initialNote.Length} 字"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var copyNoteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            MinHeight = 24,
            Padding = new Thickness(4, 0, 4, 0),
            Visibility = string.IsNullOrWhiteSpace(initialNote) ? Visibility.Collapsed : Visibility.Visible,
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
            if (cur.Length == 0) return;
            CopyTextToClipboard(cur, L10n.T($"已复制想法（{cur.Length} 字）"));
            SetCopyNoteVisual(true);
            _ = Task.Delay(1400).ContinueWith(_ => DispatcherQueue.TryEnqueue(() => SetCopyNoteVisual(false)));
        };

        var unsavedBar = new Border
        {
            Background = ThemeHelper.Brush(Color.FromArgb(22, p.Danger.R, p.Danger.G, p.Danger.B)),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(12, 7, 12, 7),
            Visibility = Visibility.Collapsed,
        };
        var errorText = L10n.Skip(new TextBlock
        {
            Foreground = ThemeHelper.Brush(p.Danger),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(24, 0, 24, 6),
            Visibility = Visibility.Collapsed,
        });

        bool IsDirty() => noteBox.Text.Trim() != initialNote.Trim();
        void TrySaveAndClose()
        {
            if (_disposed) return;
            var text = noteBox.Text.Trim();
            string? note = text.Length == 0 ? null : text;
            try
            {
                if (capturedMark is { } existing)
                {
                    if (note != existing.Note)
                        _library.SetMarkNote(_bookId, existing.Id, note);
                }
                else if (capturedSelection is { } sel)
                {
                    _library.AddMark(
                        _bookId, capturedSection,
                        new TextPoint((uint)sel.Start.S, (uint)sel.Start.O),
                        new TextPoint((uint)sel.End.S, (uint)sel.End.O),
                        sel.Text, activeStyle, note);
                }
                committed = true;
                allowDiscard = true;
                dlg.Hide();
            }
            catch (Exception ex)
            {
                errorText.Text = $"{L10n.T("保存失败")} · {ex.Message}";
                errorText.Visibility = Visibility.Visible;
            }
        }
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
        closeBtn.Click += (_, _) => RequestClose();

        noteBox.TextChanged += (_, _) =>
        {
            countText.Text = L10n.T($"{noteBox.Text.Length} 字");
            copyNoteBtn.Visibility = string.IsNullOrWhiteSpace(noteBox.Text) ? Visibility.Collapsed : Visibility.Visible;
            unsavedTag.Visibility = IsDirty() ? Visibility.Visible : Visibility.Collapsed;
            if (unsavedBar.Visibility == Visibility.Visible) unsavedBar.Visibility = Visibility.Collapsed;
        };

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
        var keepWritingBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("继续写"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T2),
            MinHeight = 22,
            Padding = new Thickness(4, 0, 4, 0),
        };
        keepWritingBtn.Click += (_, _) => unsavedBar.Visibility = Visibility.Collapsed;
        var discardBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("不保存"),
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.Danger),
            MinHeight = 22,
            Padding = new Thickness(4, 0, 4, 0),
        };
        discardBtn.Click += (_, _) =>
        {
            allowDiscard = true;
            dlg.Hide();
        };
        var unsavedDoneBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("完成"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.Ok),
            MinHeight = 22,
            Padding = new Thickness(4, 0, 4, 0),
        };
        unsavedDoneBtn.Click += (_, _) => TrySaveAndClose();
        var unsavedBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { keepWritingBtn, discardBtn, unsavedDoneBtn } };
        Grid.SetColumn(unsavedBtns, 1);
        unsavedGrid.Children.Add(unsavedBtns);
        unsavedBar.Child = unsavedGrid;

        // Style swatches (preserving MarkStyle fill swatches + line rail)
        var styleRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 7,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var fillButtons = new List<(MarkStyle Style, Button Btn)>();
        var lineButtons = new List<(MarkStyle Style, Button Btn)>();
        if (capturedMark is { } styleMark)
        {
            var activePillBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 69, 67, 61) : Color.FromArgb(255, 255, 255, 255));
            var activePillRim = ThemeHelper.Brush(dark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(14, 0, 0, 0));

            void SyncStyleButtons()
            {
                headerDot.Background = ThemeHelper.Brush(MarkStyleDotColor(activeStyle, tc));
                RefreshQuoteVisual();
                foreach (var (s, b) in fillButtons)
                    b.BorderBrush = s == activeStyle ? ThemeHelper.Brush(tc.Accent) : clearBrush;
                foreach (var (s, b) in lineButtons)
                {
                    bool on = s == activeStyle;
                    b.Background = on ? activePillBg : clearBrush;
                    b.BorderBrush = on ? activePillRim : clearBrush;
                    b.Content = BuildMarkLineGlyph(s, on, dark, p.T1, tc.Accent, 17, 14);
                }
            }

            void PickStyle(MarkStyle st)
            {
                if (activeStyle == st) return;
                try
                {
                    _library.SetMarkStyle(_bookId, styleMark.Id, st);
                    activeStyle = st;
                    SyncStyleButtons();
                    RefreshMarkViews();
                }
                catch (Exception ex)
                {
                    ShowReaderAlert($"{L10n.T("保存失败")} · {ex.Message}");
                }
            }

            var fillGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            foreach (var (st, label, hex) in new[]
            {
                (MarkStyle.Yellow, "黄色", dark ? Color.FromArgb(255, 222, 192, 107) : Color.FromArgb(255, 245, 214, 120)),
                (MarkStyle.Blue, "蓝色", dark ? Color.FromArgb(255, 133, 184, 212) : Color.FromArgb(255, 166, 212, 238)),
                (MarkStyle.Pink, "粉色", dark ? Color.FromArgb(255, 217, 148, 138) : Color.FromArgb(255, 238, 172, 162)),
            })
            {
                var dot = new Border
                {
                    Width = 15,
                    Height = 15,
                    CornerRadius = new CornerRadius(7.5),
                    Background = ThemeHelper.Brush(hex),
                };
                var stBtn = new Button
                {
                    Padding = new Thickness(2),
                    CornerRadius = new CornerRadius(10.5),
                    Background = clearBrush,
                    BorderThickness = new Thickness(1.5),
                    Content = dot,
                };
                ToolTipService.SetToolTip(stBtn, L10n.T(label));
                stBtn.Click += (_, _) => PickStyle(st);
                fillButtons.Add((st, stBtn));
                fillGroup.Children.Add(stBtn);
            }
            styleRow.Children.Add(fillGroup);

            var railPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
            foreach (var (st, label) in new[]
            {
                (MarkStyle.Wave, "波浪线"),
                (MarkStyle.Underline, "下划线"),
                (MarkStyle.Dotted, "点线"),
            })
            {
                var stBtn = new Button
                {
                    Width = 26,
                    Height = 21,
                    MinWidth = 26,
                    MinHeight = 21,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(10.5),
                    BorderThickness = new Thickness(0.5),
                };
                ToolTipService.SetToolTip(stBtn, L10n.T(label));
                stBtn.Click += (_, _) => PickStyle(st);
                lineButtons.Add((st, stBtn));
                railPanel.Children.Add(stBtn);
            }
            styleRow.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                Padding = new Thickness(2),
                Child = railPanel,
            });
            SyncStyleButtons();
        }
        else
        {
            styleRow.Visibility = Visibility.Collapsed;
        }

        // Bottom Action Bar: styles + copy + count | borderless 取消 + GREEN borderless ✓ 完成
        var leftBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (capturedMark is not null)
        {
            leftBar.Children.Add(styleRow);
            leftBar.Children.Add(new Border
            {
                Width = 1,
                Height = 14,
                Background = ThemeHelper.Brush(Color.FromArgb(62, p.T3.R, p.T3.G, p.T3.B)),
                Margin = new Thickness(2, 0, 2, 0),
                VerticalAlignment = VerticalAlignment.Center,
            });
        }
        leftBar.Children.Add(copyNoteBtn);
        leftBar.Children.Add(countText);

        var cancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            FontSize = 12.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(7),
        };
        cancelBtn.Click += (_, _) => RequestClose();

        var doneContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        doneContent.Children.Add(YYIcons.Make("checkmark", 11.5, ThemeHelper.Brush(p.Ok)));
        doneContent.Children.Add(new TextBlock
        {
            Text = L10n.T("完成"),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.Ok),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var doneBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = doneContent,
            MinHeight = 28,
            Padding = new Thickness(11, 0, 11, 0),
            CornerRadius = new CornerRadius(7),
            Background = clearBrush,
        };
        ToolTipService.SetToolTip(doneBtn, "Ctrl+Enter");
        doneBtn.Click += (_, _) => TrySaveAndClose();

        var rightBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center, Children = { cancelBtn, doneBtn } };
        var barGrid = new Grid { ColumnSpacing = 8 };
        barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        barGrid.Children.Add(leftBar);
        Grid.SetColumn(rightBar, 1);
        barGrid.Children.Add(rightBar);

        var bottomBarBorder = new Border
        {
            Background = ThemeHelper.Brush(p.Card),
            Child = barGrid,
        };

        var rootStack = new StackPanel
        {
            Spacing = 0,
            Children = { titleHeader, quoteZone, dashedSeam, writingZone, unsavedBar, errorText, bottomBarBorder },
        };
        var surface = new Border
        {
            CornerRadius = new CornerRadius(14),
            Child = rootStack,
        };

        void ApplyFocusLayout()
        {
            titleText.Text = L10n.T(inFocus ? "专注写作室" : (string.IsNullOrWhiteSpace(initialNote) ? "写想法" : "改想法"));
            focusToggleBtn.Content = L10n.T(inFocus ? "退出专注" : "专注写作");
            focusToggleBtn.Foreground = ThemeHelper.Brush(inFocus ? tc.Accent : p.T2);
            focusToggleBtn.Background = inFocus ? ThemeHelper.Brush(tc.AccentSoft) : clearBrush;

            surface.Width = inFocus ? 680 : 540;
            surface.Background = ThemeHelper.Brush(inFocus ? p.Bg : p.Card);
            titleHeader.Padding = inFocus ? new Thickness(28, 15, 22, 10) : new Thickness(22, 15, 18, 10);
            quoteZone.Padding = inFocus ? new Thickness(40, 4, 40, 15) : new Thickness(24, 4, 24, 15);
            dashedSeam.Margin = inFocus ? new Thickness(40, 0, 40, 0) : new Thickness(24, 0, 24, 0);
            writingZone.Padding = inFocus ? new Thickness(40, 16, 40, 14) : new Thickness(24, 16, 24, 14);
            writingZone.Background = inFocus
                ? clearBrush
                : ThemeHelper.Brush(Color.FromArgb(dark ? (byte)115 : (byte)166, p.Bg.R, p.Bg.G, p.Bg.B));
            noteBox.MinHeight = inFocus ? 320 : 196;
            noteBox.MaxHeight = inFocus ? 420 : 280;
            noteBox.FontSize = inFocus ? 15.5 : 14;
            unsavedBar.Margin = inFocus ? new Thickness(24, 6, 24, 2) : new Thickness(20, 6, 20, 2);

            if (inFocus)
            {
                bottomBarBorder.CornerRadius = new CornerRadius(14);
                bottomBarBorder.BorderBrush = ThemeHelper.Brush(p.Line);
                bottomBarBorder.BorderThickness = new Thickness(1);
                bottomBarBorder.Padding = new Thickness(14, 9, 14, 9);
                bottomBarBorder.Margin = new Thickness(24, 8, 24, 18);
            }
            else
            {
                bottomBarBorder.CornerRadius = new CornerRadius(0, 0, 14, 14);
                bottomBarBorder.BorderBrush = ThemeHelper.Brush(p.Line);
                bottomBarBorder.BorderThickness = new Thickness(0, 1, 0, 0);
                bottomBarBorder.Padding = new Thickness(20, 11, 20, 11);
                bottomBarBorder.Margin = new Thickness(0);
            }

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
        ApplyFocusLayout();

        Color edgeColor = dark ? Color.FromArgb(36, 255, 255, 255) : Color.FromArgb(28, 42, 43, 46);
        dlg = new ContentDialog
        {
            XamlRoot = xr,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Background = ThemeHelper.Brush(p.Card),
            Foreground = ThemeHelper.Brush(p.T1),
            BorderBrush = ThemeHelper.Brush(edgeColor),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(14),
            Content = surface,
        };
        dlg.Resources["ContentDialogPadding"] = new Thickness(0);
        dlg.Resources["ContentDialogTitleMargin"] = new Thickness(0);
        dlg.Resources["ContentDialogMinWidth"] = 540d;
        dlg.Resources["ContentDialogMaxWidth"] = 740d;
        dlg.Resources["ContentDialogMinHeight"] = 0d;
        dlg.Resources["ContentDialogMaxHeight"] = 780d;
        dlg.Resources["ContentDialogTopOverlay"] = clearBrush;
        dlg.Resources["ContentDialogSeparatorThickness"] = new Thickness(0);
        dlg.Resources["ContentDialogSeparatorBorderBrush"] = clearBrush;
        dlg.Resources["OverlayCornerRadius"] = new CornerRadius(14);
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

        await dlg.ShowSafeAsync(_library.Prefs.Tint);
        if (_disposed || !committed) return;
        DismissOverlays();
        RefreshMarkViews();
    }

    private void DeleteOpenMark_Click(object sender, RoutedEventArgs e)
    {
        if (_editingMark is { } mk)
            DeleteMarkWithUndo(mk);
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
        var rect = _activeSelection?.Rect ?? new ReaderRect { X = 260, Y = 180, Width = 80, Height = 24 };
        DismissOverlays();
        if (string.IsNullOrWhiteSpace(text)) return;

        ShowInfoPopup("翻译", L10n.T("正在翻译…"), rect);
        try
        {
            string res = await _library.Companion.ChatAsync(
                text,
                "你是一位信达雅的文学翻译。直接给出自然流畅的中文译文，不要额外寒暄。");
            if (_disposed) return;
            InfoPopupBody.Text = res.Trim();
        }
        catch (Exception ex)
        {
            if (_disposed) return;
            InfoPopupBody.Text = $"翻译失败：{CompanionClient.FormatErrorMessage(ex)}";
        }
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
            await SpeakForeignWordSafeAsync(word);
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
            WordSaveBtn.Content = L10n.T("加入生词");
            ShowReaderAlert($"已从生词本移出：{existing.Word}");
        }
        else if (existing is not null && existing.Known)
        {
            _library.Core.SetWordKnown(existing.Word, false);
            _wordAlreadySaved = true;
            WordSaveBtn.Content = L10n.T("已在生词本");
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
            WordSaveBtn.Content = L10n.T("✓ 已加入");
        }
        _ = RefreshSectionOverlaysAsync();
        App.CurrentApp.NotifyShelfRefresh();
    }

    private void CloseInfoPopup_Click(object sender, RoutedEventArgs e) => InfoPopupCard.Visibility = Visibility.Collapsed;

    private void CloseSentenceCard_Click(object sender, RoutedEventArgs e)
    {
        try { _sentenceTransCts?.Cancel(); } catch { }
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
        CopySentenceTransBtn.Content = L10n.T("拷贝");
        if (!_library.Companion.IsConfigured)
        {
            SentenceLoadingRow.Visibility = Visibility.Collapsed;
            SentenceTransText.Text = L10n.T("尚未配置书伴翻译服务。可在「设置 → 书伴」配置后即时翻译。");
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

        try
        {
            string tr = await _library.Companion.ChatAsync(
                $"请把下面这句准确自然地译为{(L10n.IsTraditional ? "繁體中文" : "简体中文")}（若是中文则译为英文），只输出译文：\n\n{orig}",
                "你是专业的文学翻译家，只输出译文正文。");
            if (_disposed || ct.IsCancellationRequested || SentenceCard.Visibility != Visibility.Visible) return;
            SentenceLoadingRow.Visibility = Visibility.Collapsed;
            SentenceTransText.Text = tr.Trim();
            SentenceTransText.Visibility = Visibility.Visible;
            PositionOverlayCard(SentenceCard, rect, 360, 220);
        }
        catch (Exception ex)
        {
            if (_disposed || ct.IsCancellationRequested || SentenceCard.Visibility != Visibility.Visible) return;
            SentenceLoadingRow.Visibility = Visibility.Collapsed;
            SentenceTransText.Text = $"{L10n.T("翻译失败：")}{CompanionClient.FormatErrorMessage(ex)}";
            SentenceTransText.Visibility = Visibility.Visible;
            PositionOverlayCard(SentenceCard, rect, 360, 210);
        }
    }

    private void CopySentenceTrans_Click(object sender, RoutedEventArgs e)
    {
        string trans = (SentenceTransText.Text ?? "").Trim();
        if (SentenceLoadingRow.Visibility == Visibility.Visible
            || string.IsNullOrEmpty(trans)
            || trans.StartsWith(L10n.T("翻译失败"))
            || trans.StartsWith(L10n.T("尚未配置")))
        {
            ShowReaderAlert("译文尚未就绪");
            return;
        }
        var dp = new DataPackage();
        dp.SetText(trans);
        Clipboard.SetContent(dp);
        CopySentenceTransBtn.Content = L10n.T("已拷贝");
        ShowReaderAlert("已拷贝译文");
    }

    // ---------- Full-Section Inline Translation (原文 / 双语对照 / 仅译文) ----------
    private void ToggleTranslate_Click(object sender, RoutedEventArgs e) => ShowTranslateModeFlyout();

    private string GetTranslationCachePath()
    {
        string dir = Path.Combine(_library.DataDir, "companion");
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, $"{_bookId}.trans.json");
    }

    /// <summary>Foreign books translate to Chinese; Chinese books (e.g. 文言) translate to modern 白话 under a separate key.</summary>
    private string TranslationCacheKey(uint section, int last, string text) =>
        IsForeignBook()
            ? (L10n.IsTraditional
                ? $"zh-Hant|{section}|{last}|{HashText32(text):X8}"
                : $"{section}|{last}|{HashText32(text):X8}")
            : $"zh-baihua|{section}|{last}|{HashText32(text):X8}";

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
        bool toBaihua = !IsForeignBook();

        var paragraphs = await _pager.Current.GetForeignParagraphsAsync();
        if (paragraphs.Count == 0 || cts.IsCancellationRequested || _disposed) return;

        var cache = await Task.Run(LoadTranslationCache);
        var results = new List<(int Last, string Text)>();
        var uncached = new List<(int Last, string Key, string Text)>();

        foreach (var para in paragraphs)
        {
            if (string.IsNullOrWhiteSpace(para.text)) continue;
            string key = TranslationCacheKey(targetSec, para.last, para.text);
            if (cache.TryGetValue(key, out var cached) && !string.IsNullOrWhiteSpace(cached))
                results.Add((para.last, cached));
            else
                uncached.Add((para.last, key, para.text));
        }

        if (results.Count > 0 && !cts.IsCancellationRequested && !_disposed && _currentSection == targetSec && _translationsActive)
            await _pager.Current.SetTranslationsAsync(results, _translateOnly);

        if (uncached.Count == 0) return;
        if (!_library.Companion.IsConfigured)
        {
            await SetTranslateModeAsync("off", persist: true);
            ShowReaderAlert("整章翻译需要先在「设置 → 书伴」配置模型服务", "去配置", () => _ownerWindow.ShowSettings("companion"), seconds: 6);
            return;
        }

        string chinese = L10n.IsTraditional ? "繁體中文" : "简体中文";
        string singlePrompt = toBaihua
            ? "把下面这段原文译为通顺自然的现代简体白话文（若已是明白晓畅的现代汉语，则简明释义或保持通顺直译），只输出译文，不要加任何解释：\n\n"
            : $"请把下面这段外文准确自然地译为{chinese}，只输出译文正文，不要加任何解释：\n\n";
        string singleSystem = toBaihua
            ? "你是精通古今汉语的学者，译文准确、通顺、贴合原意。"
            : "你是专业的文学翻译家，译文信达雅、贴合原文语境。";
        string batchPrompt = toBaihua
            ? "把下面按编号排列的原文逐段译为通顺自然的现代简体白话文（若某段已是明白晓畅的现代汉语，则简明释义或保持通顺直译）。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明："
            : $"请将以下按 [1]、[2]… 编号的外文段落逐段准确自然地译为{chinese}。严格按相同编号 `[1] 译文`、`[2] 译文` 分段输出，不要遗漏或合并，不要加解释：";
        string batchSystem = toBaihua
            ? "你是精通古今汉语的学者，严格保持对应编号输出现代白话译文。"
            : $"你是专业的文学翻译家，严格保持对应编号输出{chinese}译文。";

        for (int offset = 0; offset < uncached.Count; offset += 4)
        {
            if (cts.IsCancellationRequested || _disposed || !_translationsActive || _currentSection != targetSec) return;
            var chunk = uncached.Skip(offset).Take(4).ToArray();
            try
            {
                if (chunk.Length == 1)
                {
                    string tr = await _library.Companion.ChatAsync(singlePrompt + chunk[0].Text, singleSystem);
                    string clean = tr.Trim();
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

                    string reply = await _library.Companion.ChatAsync(sb.ToString(), batchSystem);
                    var parsed = ParseNumberedTranslations(reply, chunk.Length);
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
                    await _pager.Current.SetTranslationsAsync(results.OrderBy(x => x.Last), _translateOnly);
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

    // ---------- Bubble Speaker Assignment & Native Page Context Menu ----------
    private void ShowBubbleSpeakerFlyout(int sentenceIdx, int startOffset, string? quickChoice, Point pos)
    {
        void RefreshAfterSpeakerEdit()
        {
            DramaSynthService.InvalidateCast(_bookId);
            _audio.InvalidateRolesAndSpeakers();
            _ = ApplySectionBubblesAsync();
            if (_rightPaneOpen && _rightPaneTab == "cast") RenderRightPane();
        }

        if (!string.IsNullOrEmpty(quickChoice))
        {
            try
            {
                _library.Core.DramaSetSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset), new UserChoice.Person(quickChoice));
                RefreshAfterSpeakerEdit();
            }
            catch { }
            return;
        }

        var menu = new MenuFlyout();
        string? topPerson = null;
        try
        {
            var people = _library.Core.DramaLinePeople(_bookId, _currentSection, (uint)sentenceIdx);
            foreach (var person in people.Take(8))
            {
                topPerson ??= person.Name;
                string nameCap = person.Name;
                var mi = new MenuFlyoutItem { Text = nameCap };
                mi.Click += (_, _) =>
                {
                    try
                    {
                        _library.Core.DramaSetSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset), new UserChoice.Person(nameCap));
                        RefreshAfterSpeakerEdit();
                    }
                    catch { }
                };
                menu.Items.Add(mi);
            }
        }
        catch { }

        if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());

        var otherItem = new MenuFlyoutItem { Text = L10n.T("别的人物…") };
        otherItem.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            var picked = await VoiceCloneAndDramaDialogs.ShowPeoplePickerDialogAsync(xr, _library, _bookId, _currentSection, L10n.T("是谁说的"));
            if (picked is not null && !_disposed)
            {
                try
                {
                    _library.Core.DramaSetSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset), picked);
                    RefreshAfterSpeakerEdit();
                }
                catch { }
            }
        };
        menu.Items.Add(otherItem);

        var grpItem = new MenuFlyoutItem { Text = L10n.T("众人") };
        grpItem.Click += (_, _) =>
        {
            try
            {
                _library.Core.DramaSetSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset), new UserChoice.Group("众人"));
                RefreshAfterSpeakerEdit();
            }
            catch { }
        };
        menu.Items.Add(grpItem);

        if (!string.IsNullOrEmpty(topPerson))
        {
            string capWho = topPerson;
            var voiceOfItem = new MenuFlyoutItem { Text = $"{capWho}{L10n.T("的声音…")}" };
            voiceOfItem.Click += async (_, _) =>
            {
                if (RootGrid.XamlRoot is { } xr)
                    await VoiceCloneAndDramaDialogs.ShowRoleDetailDialogAsync(
                        _ownerWindow, xr, _library, _bookId, capWho,
                        (vt, sel, cb) => ShowVoicePickerSheetAsync(vt, sel, cb, capWho),
                        RefreshAfterSpeakerEdit);
            };
            menu.Items.Add(voiceOfItem);
        }

        menu.Items.Add(new MenuFlyoutSeparator());
        var narrItem = new MenuFlyoutItem { Text = L10n.T("不是台词") };
        narrItem.Click += (_, _) =>
        {
            try
            {
                _library.Core.DramaSetSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset), new UserChoice.NotSpeech());
                RefreshAfterSpeakerEdit();
            }
            catch { }
        };
        menu.Items.Add(narrItem);

        var clrItem = new MenuFlyoutItem { Text = L10n.T("恢复自动识别") };
        clrItem.Click += (_, _) =>
        {
            try
            {
                _library.Core.DramaClearSpeaker(_bookId, _currentSection, (uint)sentenceIdx, (uint)Math.Max(0, startOffset));
                RefreshAfterSpeakerEdit();
            }
            catch { }
        };
        menu.Items.Add(clrItem);

        menu.ShowAt(BookStage, new FlyoutShowOptions { Position = pos });
    }

    private void ShowPageContextMenu(Point pos, int? targetSentence = null, int? targetOffset = null)
    {
        var menu = new MenuFlyout();
        void AddItem(string text, Action onClick)
        {
            var mi = new MenuFlyoutItem { Text = L10n.T(text) };
            mi.Click += (_, _) => onClick();
            menu.Items.Add(mi);
        }

        if (_editingMark is { } existingMark)
        {
            AddItem(string.IsNullOrWhiteSpace(existingMark.Note) ? "写想法…" : "改想法…", () => _ = OpenThoughtEditorAsync(existingMark));
            AddItem("复制", () => CopySelection_Click(this, new RoutedEventArgs()));
            AddItem("分享…", async () =>
            {
                if (RootGrid.XamlRoot is { } xr)
                    await QuoteShareDialog.ShowAsync(_ownerWindow, xr, existingMark.Text, existingMark.Note, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
            });
            menu.Items.Add(new MenuFlyoutSeparator());
            AddItem("删除划线", () => DeleteOpenMark_Click(this, new RoutedEventArgs()));
        }
        else if (_activeSelection is { } sel && !string.IsNullOrWhiteSpace(sel.Text))
        {
            AddItem("划黄色", () => ApplySelectionStyle(MarkStyle.Yellow));
            AddItem("划蓝色", () => ApplySelectionStyle(MarkStyle.Blue));
            AddItem("划粉色", () => ApplySelectionStyle(MarkStyle.Pink));
            AddItem("划波浪线", () => ApplySelectionStyle(MarkStyle.Wave));
            AddItem("划下划线", () => ApplySelectionStyle(MarkStyle.Underline));
            menu.Items.Add(new MenuFlyoutSeparator());
            AddItem("想法…", () => _ = OpenThoughtEditorAsync());
            AddItem("从这听", () => SpeakFromSelection_Click(this, new RoutedEventArgs()));
            AddItem("问书伴", () => AskSelection_Click(this, new RoutedEventArgs()));
            AddItem("翻译", () => TranslateSelection_Click(this, new RoutedEventArgs()));
            AddItem("复制", () => CopySelection_Click(this, new RoutedEventArgs()));
            AddItem("分享…", async () =>
            {
                string quote = sel.Text;
                DismissOverlays();
                if (RootGrid.XamlRoot is { } xr)
                    await QuoteShareDialog.ShowAsync(_ownerWindow, xr, quote, null, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
            });
        }
        else
        {
            if (targetSentence is int ts && ts >= 0)
            {
                AddItem("从这句读", () => StartListenFromSentence(ts));
                if (_audio.IsPlaying && _audio.CurrentSentence >= 0 && ts > _audio.CurrentSentence)
                {
                    int a = _audio.CurrentSentence;
                    AddItem("从正在念的这句循环到这里", () =>
                    {
                        _audio.SetLoopRange(a, ts);
                        ShowReaderAlert($"已开启 A–B 循环（第 {a + 1}–{ts + 1} 句）", "取消循环", () => { _audio.ClearLoopRange(); ShowReaderAlert("已取消区间循环"); }, seconds: 6);
                    });
                }
                if (_bubblesOn || _dramaModeOn)
                    AddItem("谁说的…", () => ShowBubbleSpeakerFlyout(ts, targetOffset ?? 0, null, pos));
                menu.Items.Add(new MenuFlyoutSeparator());
            }
            AddItem(_audio.IsPlaying ? "暂停朗读" : "从这页读", ToggleListenPlayback);
            AddItem("加书签 / 拿掉书签", ToggleBookmarkAtCurrentPosition);
            menu.Items.Add(new MenuFlyoutSeparator());
            AddItem("书内搜索", () => { OpenLeftPane("search"); FocusLeftSearchBox(); });
            AddItem("目录", () => OpenLeftPane("toc"));
            AddItem("笔记", () => OpenRightPane("notes"));
            AddItem("书伴", () => OpenRightPane("companion"));
            menu.Items.Add(new MenuFlyoutSeparator());
            AddItem(_isFullScreen ? "退出沉浸阅读" : "沉浸阅读", () => _ownerWindow.ToggleFullScreen());
        }

        menu.ShowAt(BookStage, new FlyoutShowOptions { Position = pos });
    }

    private static UIElement BuildMarkLineGlyph(
        MarkStyle style,
        bool selected,
        bool dark,
        Color textInk,
        Color accent,
        double width,
        double height)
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
                var dot = new Microsoft.UI.Xaml.Shapes.Ellipse { Width = 2.56, Height = 2.56, Fill = dotBrush };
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
}
