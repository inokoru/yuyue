using Microsoft.UI.Dispatching;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.UI.Shell;

/// <summary>
/// Headless background read-aloud session launched from Desktop Book-Lyrics when no reader tab is open.
/// Drives <see cref="AudioPlayer"/> directly from the book's saved progress, saves progress as sentences
/// advance, publishes live lines to <see cref="DesktopCaptionService"/>, and hands off seamlessly when
/// the user later clicks "回原书" to open the reader tab.
/// </summary>
public sealed class HeadlessBookAudioSession : IMiniPlayerSource, IDisposable
{
    private readonly LibraryService _library;
    private readonly DispatcherQueue? _uiQueue;
    private readonly BookDetail _detail;
    private readonly AudioPlayer _audio;

    private uint _currentSection;
    private IReadOnlyList<string> _currentSentences = [];
    private int _speakingSentence = -1;
    private bool _disposed;

    public string BookId { get; }
    public uint CurrentSection => _currentSection;
    public int CurrentSentence => Math.Max(0, _speakingSentence);

    // IMiniPlayerSource
    string IMiniPlayerSource.SourceId => $"headless:{BookId}";
    string IMiniPlayerSource.Title => _detail.Summary.Title;
    string IMiniPlayerSource.Subtitle =>
        _speakingSentence >= 0 && _speakingSentence < _currentSentences.Count
            ? _currentSentences[_speakingSentence]
            : ResolveChapterTitle(_currentSection);
    string? IMiniPlayerSource.CoverPath => _detail.Summary.CoverPath;
    public bool IsPlaying => !_disposed && _audio.IsPlaying;
    double IMiniPlayerSource.ProgressRatio =>
        _currentSentences.Count > 0
            ? Math.Clamp((double)(_speakingSentence + 1) / _currentSentences.Count, 0.0, 1.0)
            : 0.0;
    double IMiniPlayerSource.PlaybackRate => _audio.Rate;

    public event Action? StateChanged;

    private HeadlessBookAudioSession(LibraryService library, BookDetail detail, DispatcherQueue? uiQueue)
    {
        _library = library;
        _detail = detail;
        BookId = detail.Summary.Id;
        _uiQueue = uiQueue;

        _audio = new AudioPlayer(library);
        _audio.SetBookContext(BookId, detail.Summary.Language);
        _audio.SetVoice(library.Prefs.GetVoiceForLanguage(detail.Summary.Language));
        _audio.SetRate(library.Prefs.SpeechRate);
        _audio.StepBySentence = library.Prefs.StepBySentence;
        App.CurrentApp?.BindAudioClaimOwner(_audio, this);

        _audio.SentenceStarted += OnSentenceStarted;
        _audio.SentenceProgressSynced += OnSentenceProgressSynced;
        _audio.PlayStateChanged += OnPlayStateChanged;
        _audio.SectionFinished += OnSectionFinished;
        _audio.PreviousSectionRequested += OnPreviousSectionRequested;
        _audio.MarkHeardRequested += OnMarkHeardRequested;
    }

    /// <summary>Creates and starts a headless background playback session at the book's saved progress.</summary>
    public static HeadlessBookAudioSession? TryStart(LibraryService library, string bookId, DispatcherQueue? uiQueue)
    {
        BookDetail detail;
        try { detail = library.GetBookDetail(bookId); }
        catch { return null; }

        Progress? prog = null;
        try { prog = library.GetProgress(bookId); } catch { }
        uint startSection = prog?.Position.Section ?? detail.Start;
        int startSentence = (int)(prog?.Position.Sentence ?? 0u);

        var session = new HeadlessBookAudioSession(library, detail, uiQueue);
        if (!session.StartAt(startSection, startSentence))
        {
            session.Dispose();
            return null;
        }
        return session;
    }

    private bool StartAt(uint section, int requestedIndex)
    {
        if (_disposed) return false;
        uint sec = section;
        IReadOnlyList<string> sentences = LoadSpokenSentences(sec);
        int idx = FindPlayableIndex(sentences, requestedIndex);

        if (idx < 0)
        {
            for (int hop = 0; hop < 6; hop++)
            {
                uint? next = null;
                try { next = _library.NextSection(BookId, sec, speech: true); } catch { }
                if (next is null || next.Value == sec) break;
                sec = next.Value;
                sentences = LoadSpokenSentences(sec);
                idx = FindPlayableIndex(sentences, 0);
                if (idx >= 0) break;
            }
        }
        if (idx < 0) return false;

        _currentSection = sec;
        _currentSentences = sentences;
        _speakingSentence = idx;
        _audio.SetSectionContext(_currentSection, dramaMode: false);
        _audio.SetMetadata(_detail.Summary.Title, ResolveChapterTitle(_currentSection), _detail.Summary.CoverPath);
        App.CurrentApp?.ClaimAudioPlayback(this, () => _audio.Pause());
        App.CurrentApp?.SetActiveMiniPlayerSource(this);
        _audio.Start(_currentSentences, idx);
        return true;
    }

    private IReadOnlyList<string> LoadSpokenSentences(uint section)
    {
        try { return _library.GetSpokenSentences(BookId, section); }
        catch { return []; }
    }

    private static int FindPlayableIndex(IReadOnlyList<string> sentences, int startIndex)
    {
        if (sentences.Count == 0) return -1;
        int from = Math.Clamp(startIndex, 0, sentences.Count - 1);
        for (int i = from; i < sentences.Count; i++)
        {
            if (!string.IsNullOrWhiteSpace(sentences[i])) return i;
        }
        for (int i = 0; i < from; i++)
        {
            if (!string.IsNullOrWhiteSpace(sentences[i])) return i;
        }
        return -1;
    }

    private string ResolveChapterTitle(uint section) =>
        _detail.Toc.LastOrDefault(t => t.Section <= section)?.Title ?? "";

    private void Enqueue(Action work)
    {
        if (_disposed) return;
        if (_uiQueue is not null && !_uiQueue.HasThreadAccess)
            _uiQueue.TryEnqueue(() => { if (!_disposed) work(); });
        else
            work();
    }

    private void OnSentenceStarted(int idx, int durMs, bool playing)
    {
        Enqueue(() =>
        {
            if (_disposed || idx != _audio.CurrentSentence) return;
            _speakingSentence = idx;
            try { _library.SaveProgress(BookId, _currentSection, (uint)Math.Max(0, idx)); } catch { }

            if (idx >= 0 && idx < _currentSentences.Count)
            {
                string text = _currentSentences[idx];
                string prevTxt = idx > 0 ? _currentSentences[idx - 1] : "";
                string nextTxt = idx + 1 < _currentSentences.Count ? _currentSentences[idx + 1] : "";
                var cap = DesktopCaptionService.Shared;
                cap.ClearSourceActions();
                cap.OnTogglePlayPause = TogglePlayPause;
                cap.OnSkipPrevious = SkipPrevious;
                cap.OnSkipNext = SkipNext;
                cap.OnSetRate = SetRate;
                cap.OnJumpToSource = JumpToSource;
                cap.OnMarkHeard = () => { if (!_disposed) MarkHeardSentence(idx); };
                cap.OnSeekLine = targetIdx =>
                {
                    if (_disposed || targetIdx < 0 || targetIdx >= _currentSentences.Count) return;
                    _audio.Start(_currentSentences, targetIdx);
                };
                double effRate = Math.Max(0.5, _audio.Rate);
                int remChars = 0;
                for (int ri = idx; ri < _currentSentences.Count; ri++)
                    remChars += Math.Max(4, _currentSentences[ri].Length);
                int remSec = Math.Max(1, (int)Math.Round(remChars * 0.21 / effRate));
                cap.UpdatePlayback(
                    new CaptionLiveLine(
                        Source: CaptionSourceKind.Book,
                        BookId: BookId,
                        BookTitle: _detail.Summary.Title,
                        ChapterTitle: ResolveChapterTitle(_currentSection),
                        Text: text,
                        PrevText: prevTxt,
                        NextText: nextTxt,
                        SeqLabel: $"{idx + 1:00} / {Math.Max(1, _currentSentences.Count):00}",
                        LineIndex: idx,
                        Author: _detail.Summary.Authors.FirstOrDefault() ?? "",
                        CoverPath: _detail.Summary.CoverPath,
                        TotalLines: _currentSentences.Count,
                        RemainingSeconds: remSec),
                    durationMs: durMs > 0 ? durMs : Math.Max(1200.0, text.Length * 210.0),
                    elapsedMs: 0,
                    playing: playing,
                    rate: effRate);
            }
            StateChanged?.Invoke();
        });
    }

    private void OnSentenceProgressSynced(int idx, int durMs, int elapsedMs, bool playing)
    {
        Enqueue(() =>
        {
            if (_disposed || idx != _audio.CurrentSentence) return;
            _speakingSentence = idx;
            double fallbackDur = idx >= 0 && idx < _currentSentences.Count
                ? Math.Max(1200.0, _currentSentences[idx].Length * 210.0)
                : 1500.0;
            DesktopCaptionService.Shared.SyncProgress(
                CaptionSourceKind.Book,
                durationMs: durMs > 0 ? durMs : fallbackDur,
                elapsedMs: elapsedMs,
                playing: playing,
                rate: _audio.Rate);
        });
    }

    private void OnPlayStateChanged(bool playing)
    {
        Enqueue(() =>
        {
            if (_disposed) return;
            if (playing)
            {
                App.CurrentApp?.ClaimAudioPlayback(this, () => _audio.Pause());
                App.CurrentApp?.SetActiveMiniPlayerSource(this);
            }
            _library.SystemIntegration.SetAudioPlaying(this, playing, _detail.Summary.Title, TogglePlayPause);
            DesktopCaptionService.Shared.SetPlaying(playing, CaptionSourceKind.Book);
            StateChanged?.Invoke();
        });
    }

    private void OnSectionFinished()
    {
        Enqueue(() =>
        {
            if (_disposed) return;
            uint? next = null;
            try { next = _library.NextSection(BookId, _currentSection, speech: true); } catch { }
            if (next is uint nextSec && nextSec != _currentSection && StartAt(nextSec, 0))
                return;
            DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Book, BookId);
            StateChanged?.Invoke();
        });
    }

    private void OnPreviousSectionRequested()
    {
        Enqueue(() =>
        {
            if (_disposed) return;
            uint? prev = null;
            try { prev = _library.PreviousSection(BookId, _currentSection, speech: true); } catch { }
            if (prev is uint prevSec && prevSec != _currentSection)
            {
                var sentences = LoadSpokenSentences(prevSec);
                int lastIdx = Math.Max(0, sentences.Count - 1);
                StartAt(prevSec, lastIdx);
            }
        });
    }

    private void OnMarkHeardRequested(int sentenceIdx) => Enqueue(() => MarkHeardSentence(sentenceIdx));

    private void MarkHeardSentence(int sentenceIdx)
    {
        if (_disposed || sentenceIdx < 0 || sentenceIdx >= _currentSentences.Count) return;
        string raw = _currentSentences[sentenceIdx];
        string trimmed = raw.Trim();
        if (string.IsNullOrEmpty(trimmed)) return;
        int startOff = raw.IndexOf(trimmed, StringComparison.Ordinal);
        if (startOff < 0) startOff = 0;
        int endOff = startOff + trimmed.Length;
        try
        {
            _library.Core.MarkHeard(
                BookId,
                _currentSection,
                new TextPoint((uint)sentenceIdx, (uint)startOff),
                new TextPoint((uint)sentenceIdx, (uint)endOff),
                trimmed,
                MarkStyle.Yellow);
        }
        catch { }
    }

    public void TogglePlayPause()
    {
        if (_disposed) return;
        if (_audio.IsPlaying)
        {
            _audio.Pause();
        }
        else if (_speakingSentence >= 0 && _currentSentences.Count > 0)
        {
            App.CurrentApp?.ClaimAudioPlayback(this, () => _audio.Pause());
            _audio.Resume();
        }
        else
        {
            StartAt(_currentSection, Math.Max(0, _speakingSentence));
        }
    }

    public void SkipPrevious()
    {
        if (_disposed) return;
        _audio.Previous(forcePlay: _audio.IsPlaying);
    }

    public void SkipNext()
    {
        if (_disposed) return;
        _audio.Next(forcePlay: _audio.IsPlaying);
    }

    public void CycleRate()
    {
        if (_disposed) return;
        var presets = DesktopCaptionService.RatePresets;
        int cur = Array.FindIndex(presets, r => DesktopCaptionService.RateMatches(r, _audio.Rate));
        double next = presets[(cur + 1) % presets.Length];
        SetRate(next);
    }

    public void SetRate(double rate)
    {
        if (_disposed) return;
        double clamped = Math.Clamp(rate, 0.5, 3.0);
        _audio.SetRate(clamped);
        _library.Prefs.SpeechRate = clamped;
        _library.SavePrefs();
        StateChanged?.Invoke();
    }

    public void JumpToSource()
    {
        if (_disposed) return;
        App.CurrentApp?.OpenBook(BookId, autoListen: IsPlaying, section: _currentSection, sentence: Math.Max(0, _speakingSentence));
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try { _audio.Stop(); } catch { }
        try { _audio.Dispose(); } catch { }
        _library.SystemIntegration.ClearAudioSource(this);
        App.CurrentApp?.ReleaseAudioClaim(this);
        if (ReferenceEquals(App.CurrentApp?.ActiveMiniPlayerSource, this))
            App.CurrentApp?.SetActiveMiniPlayerSource(null);
    }
}
