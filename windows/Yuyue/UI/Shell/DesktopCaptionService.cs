using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.UI.Shell;

public enum CaptionSourceKind
{
    Book,
    Audiobook,
    Podcast,
    Pdf,
}

public enum CaptionPresentationMode
{
    Card,
    Island,
}

public enum CaptionIslandShape
{
    Notch,
    Floating,
}

public enum CaptionIslandCompactMode
{
    Lyrics,
    Minimal,
}

public enum CaptionBackdropPreset
{
    Frost,
    Obsidian,
    Paper,
    Pine,
    Indigo,
    Custom,
}

public sealed record CaptionStyleMeta(
    CaptionStyleId Id,
    string JsKey,
    string Name,
    string Tag,
    bool IsVertical = false,
    uint Signature = 0xFF5B7E9E);

public sealed record CaptionPresetMeta(
    string Id,
    string Name,
    string Subtitle,
    Func<CaptionSettings, CaptionSettings> Apply);

public enum CaptionBookFilterKind
{
    All,
    Reading,
    Audiobook,
    Collection,
}

public sealed record CaptionBookFilter(CaptionBookFilterKind Kind, string? CollectionId = null)
{
    public static CaptionBookFilter All { get; } = new(CaptionBookFilterKind.All);
    public static CaptionBookFilter Reading { get; } = new(CaptionBookFilterKind.Reading);
    public static CaptionBookFilter Audiobook { get; } = new(CaptionBookFilterKind.Audiobook);
    public static CaptionBookFilter ForCollection(string id) => new(CaptionBookFilterKind.Collection, id);
}

public sealed record CaptionBookCollection(string Id, string Name, int Count);

public sealed record CaptionBookItem(
    string Id,
    string Title,
    string Author,
    string? CoverPath,
    BookFormat Format,
    ReadingStatus Status,
    double Progress,
    uint Page,
    long? OpenedAt,
    long AddedAt,
    IReadOnlyList<string> Collections)
{
    public string MetaLabel()
    {
        int pct = (int)Math.Round(Math.Clamp(Progress, 0.0, 1.0) * 100.0);
        string statusText = Format switch
        {
            BookFormat.Audio => pct > 0 ? $"{L10n.T("有声书")} · {pct}%" : L10n.T("有声书"),
            BookFormat.Pdf => Page > 0 ? $"PDF · {L10n.T($"第 {Page} 页")}" : (pct > 0 ? $"PDF · {pct}%" : "PDF"),
            _ => Status == ReadingStatus.Finished
                ? L10n.T("已读完")
                : (pct > 0 ? $"{L10n.T("已读")} {pct}%" : L10n.T("未读")),
        };
        return string.IsNullOrWhiteSpace(Author) ? statusText : $"{Author} · {statusText}";
    }
}

public sealed record CaptionLiveLine(
    CaptionSourceKind Source,
    string? BookId,
    string BookTitle,
    string ChapterTitle,
    string Text,
    string PrevText = "",
    string NextText = "",
    string Translation = "",
    string Speaker = "",
    string SpeakerSide = "left",
    string TimeLabel = "",
    string SeqLabel = "",
    int LineIndex = 0,
    string Author = "",
    string? CoverPath = null,
    int TotalLines = 0,
    int? RemainingSeconds = null,
    bool IsUnpairedAudiobook = false,
    IReadOnlyList<double>? ChapterWeights = null,
    double ChapterProgress = 0.0);

/// <summary>
/// Cross-window coordinator for Windows 11 Desktop Book-Lyrics.
/// Bridges synced <see cref="CaptionSettings"/>, Rust <c>caption_token_timings</c> /
/// <c>caption_clamp_frame</c> / <c>caption_speaker_color_hex</c>, and <see cref="IMiniPlayerSource"/>
/// to <see cref="DesktopCaptionWindow"/> and <see cref="UI.Settings.DesktopCaptionDialog"/>.
/// </summary>
public sealed class DesktopCaptionService
{
    public static DesktopCaptionService Shared { get; } = new();

    public static readonly IReadOnlyList<CaptionStyleMeta> AllStyles =
    [
        new(CaptionStyleId.Classic, "classic", "歌行", "渐层扫色", Signature: 0xFF31C27C),
        new(CaptionStyleId.Glow, "glow", "浮光", "流体辉光", Signature: 0xFFF3C969),
        new(CaptionStyleId.Depth, "depth", "景深", "景深三行", Signature: 0xFF94A3B8),
        new(CaptionStyleId.Stagger, "stagger", "对行", "左右双行", Signature: 0xFF7DD3FC),
        new(CaptionStyleId.Quote, "quote", "留白", "书页引语", Signature: 0xFF5B7E9E),
        new(CaptionStyleId.Cinema, "cinema", "胶片", "35mm 电影", Signature: 0xFFFB923C),
        new(CaptionStyleId.Typewriter, "typewriter", "打字机", "复古光标", Signature: 0xFF5B7E9E),
        new(CaptionStyleId.Marker, "marker", "荧光", "书页荧光笔", Signature: 0xFFF3C969),
        new(CaptionStyleId.Wave, "wave", "声潮", "声波基线", Signature: 0xFF7DD3FC),
        new(CaptionStyleId.Swiss, "swiss", "焦段", "粗细对比", Signature: 0xFF5B7E9E),
        new(CaptionStyleId.Matrix, "matrix", "点阵", "像素点阵", Signature: 0xFF4ADE80),
        new(CaptionStyleId.Mist, "mist", "雾现", "日系破雾", Signature: 0xFF94A3B8),
        new(CaptionStyleId.Verse, "verse", "诗行", "宽距诗笺", Signature: 0xFFF3C969),
        new(CaptionStyleId.Ink, "ink", "墨光", "书卷柔光", Signature: 0xFFF3C969),
        new(CaptionStyleId.Prism, "prism", "双语镜", "悬停破雾", Signature: 0xFF5B7E9E),
        new(CaptionStyleId.Stage, "stage", "声剧", "角色声纹", Signature: 0xFF7DD3FC),
        new(CaptionStyleId.Margin, "margin", "竖笺", "侧边竖排", IsVertical: true, Signature: 0xFF5B7E9E),
    ];

    public static readonly IReadOnlyList<CaptionPresetMeta> Presets =
    [
        new("quiet-desk", "案头静听", "留白引语 · 楷体单行 · 切出浮现", s => s with
        {
            Style = CaptionStyleId.Quote,
            FontId = "kai",
            FontSize = 24,
            Rows = 1,
            SubMode = CaptionSubMode.Auto,
            AccentHex = "",
            AutoContrast = true,
            TriggerMode = CaptionTriggerMode.WhenReaderBackground,
            StyleParamsJson = """{"mistReveal":true,"eyebrow":true}""",
        }),
        new("bilingual-ear", "外语磨耳", "双语镜 · 译文柔焦 · 按 Alt 破雾", s => s with
        {
            Style = CaptionStyleId.Prism,
            FontId = "system",
            FontSize = 24,
            Rows = 2,
            SubMode = CaptionSubMode.Translation,
            AccentHex = "",
            AutoContrast = true,
            StyleParamsJson = """{"blurPeek":true,"slantSub":true,"langBadge":true}""",
        }),
        new("night-drama", "深夜声剧", "声剧 · 角色头像 · 实时声纹", s => s with
        {
            Style = CaptionStyleId.Stage,
            FontId = "system",
            FontSize = 24,
            Rows = 2,
            SubMode = CaptionSubMode.Auto,
            AccentHex = "",
            StyleParamsJson = """{"waveform":true,"shimmer":true}""",
        }),
        new("vertical-margin", "屏边竖笺", "竖笺 · 宋体竖排 · 贴右留白", s => s with
        {
            Style = CaptionStyleId.Margin,
            FontId = "serif",
            FontSize = 21,
            Rows = 2,
            SubMode = CaptionSubMode.Meta,
            AccentHex = "",
            StyleParamsJson = """{"dockSide":"right","metaTag":true,"progressThread":true}""",
        }),
    ];

    private readonly object _stateLock = new();
    private LibraryService? _library;
    private DispatcherQueue? _uiQueue;
    private CaptionSettings _settings = YuyueCoreMethods.CaptionDefaultSettings();
    private CaptionTokenSpan[] _cachedSpans = [];
    private string _lastSpeaker = "";
    private string _lastSide = "left";
    private bool _isOverlayOpen;
    private double _lineDurationMs = 1500.0;
    private double _anchorElapsedMs;
    private long _anchorTimestamp;
    private System.Threading.Timer? _progressTimer;

    public CaptionSettings Settings => _settings;
    public CaptionLiveLine Line { get; private set; } = new(CaptionSourceKind.Book, null, "", "", "");
    public IReadOnlyList<CaptionBookItem> CatalogBooks { get; private set; } = [];
    public IReadOnlyList<CaptionBookCollection> CatalogCollections { get; private set; } = [];
    public string? ActiveBookId => IsSessionActive ? Line.BookId : null;
    public bool HasPlayableBooks => CatalogBooks.Count > 0;
    public bool HasBookCoverContext => IsSessionActive;
    public bool EffectiveShowCover => ShowCover && IsSessionActive;
    public bool CanMarkHeard => IsSessionActive && OnMarkHeard is not null;
    public string JumpActionLabel => IsSessionActive ? L10n.T("回原书") : L10n.T("打开书架");
    public string ShortJumpLabel => IsSessionActive ? L10n.T("原书") : L10n.T("书架");
    public CaptionLiveLine DisplayLine => IsSessionActive && !string.IsNullOrEmpty(Line.Text)
        ? Line
        : EmptyStandbyLine();
    public bool IsSessionActive { get; private set; }
    public bool IsPlaying { get; private set; }
    public bool IsOverlayOpen => _isOverlayOpen;
    public double Progress { get; private set; }
    public double PlaybackRate { get; private set; } = 1.0;
    public bool Locked { get; private set; }
    public bool ShowCover { get; private set; } = true;
    public CaptionBackdropPreset Backdrop { get; private set; } = CaptionBackdropPreset.Frost;
    public double BackdropOpacity { get; private set; } = 0.72;
    public double XRatio { get; private set; } = 0.5;
    public double YRatio { get; private set; } = 0.78;
    public bool AltPeek { get; private set; }

    public Action? OnMarkHeard { get; set; }
    public Action? OnOpenSettings { get; set; }
    public Action? OnPlaybackBecameActive { get; set; }
    public Action? OnTogglePlayPause { get; set; }
    public Func<string, bool, bool>? OnPlayBook { get; set; }
    public Action? OnRequestBookPicker { get; set; }
    public Action? OnSkipPrevious { get; set; }
    public Action? OnSkipNext { get; set; }
    public Action? OnJumpToSource { get; set; }
    public Action<double>? OnSetRate { get; set; }
    public Action<int>? OnSeekLine { get; set; }
    public IReadOnlyList<CaptionTokenSpan> CurrentTokenSpans => _cachedSpans;

    public event Action<bool>? StateUpdated;
    public event Action? CatalogUpdated;
    public event Action<double>? ProgressUpdated;
    public event Action<bool>? LockChanged;
    public event Action<bool>? AltPeekChanged;

    public void Attach(LibraryService library, DispatcherQueue? uiQueue = null)
    {
        _library = library;
        if (uiQueue is not null) _uiQueue = uiQueue;
        else
        {
            try { _uiQueue = DispatcherQueue.GetForCurrentThread(); } catch { }
        }
        XRatio = Math.Clamp(library.Prefs.CaptionXRatio, 0.0, 1.0);
        YRatio = Math.Clamp(library.Prefs.CaptionYRatio, 0.0, 1.0);
        Locked = library.Prefs.CaptionLocked;
        ShowCover = library.Prefs.CaptionShowCover;
        Backdrop = ParseBackdrop(library.Prefs.CaptionBackdrop);
        BackdropOpacity = Math.Clamp(library.Prefs.CaptionBackdropOpacity, 0.45, 0.96);
        ReloadSettings();
        RefreshCatalogInBackground();
    }

    public void RefreshCatalogInBackground()
    {
        var core = _library?.Core;
        if (core is null) return;
        string? activeId = ActiveBookId;
        _ = Task.Run(() =>
        {
            var (books, cols) = LoadCatalog(core, activeId);
            var q = _uiQueue;
            if (q is not null && !q.HasThreadAccess)
                q.TryEnqueue(() => ApplyCatalog(books, cols));
            else
                ApplyCatalog(books, cols);
        });
    }

    public void RefreshCatalog()
    {
        var (books, cols) = LoadCatalog(_library?.Core, ActiveBookId);
        ApplyCatalog(books, cols);
    }

    private void ApplyCatalog(List<CaptionBookItem> books, List<CaptionBookCollection> cols)
    {
        bool changed = !CatalogEquals(CatalogBooks, books) || !CatalogCollections.SequenceEqual(cols);
        if (!changed) return;
        bool hadBooks = CatalogBooks.Count > 0;
        CatalogBooks = books;
        CatalogCollections = cols;
        CatalogUpdated?.Invoke();
        if (hadBooks != (books.Count > 0) && !IsSessionActive)
            StateUpdated?.Invoke(false);
    }

    private static bool CatalogEquals(IReadOnlyList<CaptionBookItem> a, IReadOnlyList<CaptionBookItem> b)
    {
        if (a.Count != b.Count) return false;
        for (int i = 0; i < a.Count; i++)
        {
            var x = a[i];
            var y = b[i];
            if (!string.Equals(x.Id, y.Id, StringComparison.Ordinal) ||
                !string.Equals(x.Title, y.Title, StringComparison.Ordinal) ||
                !string.Equals(x.Author, y.Author, StringComparison.Ordinal) ||
                !string.Equals(x.CoverPath, y.CoverPath, StringComparison.Ordinal) ||
                x.Format != y.Format ||
                x.Status != y.Status ||
                Math.Abs(x.Progress - y.Progress) > 1e-6 ||
                x.Page != y.Page ||
                x.OpenedAt != y.OpenedAt ||
                x.AddedAt != y.AddedAt ||
                !x.Collections.SequenceEqual(y.Collections, StringComparer.Ordinal))
                return false;
        }
        return true;
    }

    public static (List<CaptionBookItem> Books, List<CaptionBookCollection> Collections) LoadCatalog(
        YuyueCore? core,
        string? activeBookId = null)
    {
        if (core is null) return ([], []);
        IReadOnlyList<BookSummary> rawBooks;
        try { rawBooks = core.Books(); }
        catch { return ([], []); }

        var items = rawBooks
            .Where(b => !b.Record && b.Available && b.Format != BookFormat.Podcast)
            .Select(b => new CaptionBookItem(
                Id: b.Id,
                Title: b.Title,
                Author: b.Authors.FirstOrDefault() ?? "",
                CoverPath: string.IsNullOrWhiteSpace(b.CoverPath) ? null : b.CoverPath,
                Format: b.Format,
                Status: b.Status,
                Progress: b.Progress,
                Page: b.Page,
                OpenedAt: b.OpenedAt,
                AddedAt: b.AddedAt,
                Collections: b.Collections?.ToArray() ?? []))
            .OrderByDescending(b => !string.IsNullOrEmpty(activeBookId) && string.Equals(b.Id, activeBookId, StringComparison.Ordinal))
            .ThenByDescending(b => b.OpenedAt.HasValue)
            .ThenByDescending(b => b.OpenedAt ?? b.AddedAt)
            .ThenBy(b => b.Id, StringComparer.Ordinal)
            .ToList();

        var counts = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var item in items)
        {
            foreach (string cid in item.Collections)
            {
                counts[cid] = counts.TryGetValue(cid, out int c) ? c + 1 : 1;
            }
        }

        var collections = new List<CaptionBookCollection>();
        try
        {
            foreach (var col in core.Collections())
            {
                if (counts.TryGetValue(col.Id, out int cnt) && cnt > 0)
                    collections.Add(new CaptionBookCollection(col.Id, col.Name, cnt));
            }
        }
        catch { }

        return (items, collections);
    }

    public static List<CaptionBookItem> FilterCatalog(
        IEnumerable<CaptionBookItem> books,
        CaptionBookFilter filter,
        string query)
    {
        IEnumerable<CaptionBookItem> seq = filter.Kind switch
        {
            CaptionBookFilterKind.Reading => books.Where(b => b.Status == ReadingStatus.Reading),
            CaptionBookFilterKind.Audiobook => books.Where(b => b.Format == BookFormat.Audio),
            CaptionBookFilterKind.Collection => books.Where(b => !string.IsNullOrEmpty(filter.CollectionId) && b.Collections.Contains(filter.CollectionId, StringComparer.Ordinal)),
            _ => books,
        };
        string needle = (query ?? "").Trim();
        if (needle.Length > 0)
        {
            seq = seq.Where(b =>
                b.Title.Contains(needle, StringComparison.OrdinalIgnoreCase) ||
                b.Author.Contains(needle, StringComparison.OrdinalIgnoreCase));
        }
        return seq.ToList();
    }

    public static CaptionLiveLine EmptyStandbyLine() => new(
        Source: CaptionSourceKind.Book,
        BookId: null,
        BookTitle: L10n.T("语阅"),
        ChapterTitle: L10n.T("桌面书词"),
        Text: L10n.T("暂未朗读"),
        NextText: L10n.T("选一本书，直接开始后台伴听"),
        Translation: "Pick a book to start background listening.",
        LineIndex: 0);

    public CaptionLiveLine PreviewLine(CaptionStyleId style)
    {
        if (IsSessionActive && !string.IsNullOrEmpty(Line.Text)) return Line;
        return SampleLine(style);
    }

    public bool SwitchToBook(string bookId)
    {
        if (string.IsNullOrEmpty(bookId)) return false;
        if (IsSessionActive && string.Equals(Line.BookId, bookId, StringComparison.Ordinal))
        {
            TriggerTogglePlayPause();
            return true;
        }
        var found = CatalogBooks.FirstOrDefault(b => string.Equals(b.Id, bookId, StringComparison.Ordinal));
        if (found is not null) EnsureSourceEnabled(found.Format);
        ClearPauseFade();
        if (OnPlayBook is { } playBook && playBook(bookId, true))
            return true;
        App.CurrentApp?.OpenBook(bookId, autoListen: true);
        return false;
    }

    private void EnsureSourceEnabled(BookFormat format)
    {
        switch (format)
        {
            case BookFormat.Audio:
                if (!_settings.SourceAudiobook) UpdateSettings(s => s with { SourceAudiobook = true });
                break;
            case BookFormat.Pdf:
                if (!_settings.SourcePdf) UpdateSettings(s => s with { SourcePdf = true });
                break;
            default:
                if (!_settings.SourceBook) UpdateSettings(s => s with { SourceBook = true });
                break;
        }
    }

    public bool TriggerMarkHeard()
    {
        if (!IsSessionActive || OnMarkHeard is null) return false;
        OnMarkHeard();
        return true;
    }

    public void SetOverlayOpen(bool open)
    {
        lock (_stateLock)
        {
            if (_isOverlayOpen == open) return;
            _isOverlayOpen = open;
            SyncProgressTimerLocked();
        }
    }

    public void ClearSourceActions()
    {
        OnTogglePlayPause = null;
        OnSkipPrevious = null;
        OnSkipNext = null;
        OnJumpToSource = null;
        OnSetRate = null;
        OnSeekLine = null;
    }

    public void TriggerTogglePlayPause()
    {
        if (!IsSessionActive)
        {
            if (HasPlayableBooks && OnRequestBookPicker is { } openPicker)
            {
                openPicker();
                return;
            }
            TriggerJumpToSource();
            return;
        }
        if (OnTogglePlayPause is { } fn) { fn(); return; }
        App.CurrentApp?.ActiveMiniPlayerSource?.TogglePlayPause();
    }

    public void TriggerSkipPrevious()
    {
        if (!IsSessionActive) return;
        if (OnSkipPrevious is { } fn) { fn(); return; }
        App.CurrentApp?.ActiveMiniPlayerSource?.SkipPrevious();
    }

    public void TriggerSkipNext()
    {
        if (!IsSessionActive) return;
        if (OnSkipNext is { } fn) { fn(); return; }
        App.CurrentApp?.ActiveMiniPlayerSource?.SkipNext();
    }

    public void TriggerJumpToSource()
    {
        if (IsSessionActive)
        {
            if (OnJumpToSource is { } fn) { fn(); return; }
            if (App.CurrentApp?.ActiveMiniPlayerSource is { } src) { src.JumpToSource(); return; }
            App.CurrentApp?.ActivateActiveAudioSurface();
            return;
        }
        App.CurrentApp?.ShowShelf();
    }

    public void ReloadSettings()
    {
        if (_library is null) return;
        try
        {
            _settings = _library.GetCaptionSettings();
            StateUpdated?.Invoke(false);
        }
        catch { }
    }

    public void UpdateSettings(Func<CaptionSettings, CaptionSettings> mutate)
    {
        var next = mutate(_settings);
        _settings = next;
        if (!next.HideOnPause && PausedAutoFaded) ClearPauseFade();
        if (_library is not null)
        {
            try
            {
                _library.SaveCaptionSettings(next);
                _settings = _library.GetCaptionSettings();
            }
            catch { }
        }
        StateUpdated?.Invoke(false);
    }

    /// <summary>The app's 主题色 accent (selected style card stroke).</summary>
    public Color AppAccent(bool dark) =>
        ThemeHelper.TintColors(_library?.Prefs.Tint ?? ThemeHelper.ResolveTint(null), dark).Accent;

    /// <summary>The speeds the caption's speed menu offers (same list as Apple's YYPlaybackRate.presets).</summary>
    public static readonly double[] RatePresets = [0.8, 1.0, 1.2, 1.5, 1.8, 2.0, 2.5, 3.0];

    /// <summary>"1×", "1.2×".</summary>
    public static string RateLabel(double rate) =>
        Math.Round(rate, 2).ToString("0.##", System.Globalization.CultureInfo.InvariantCulture) + "×";

    public static bool RateMatches(double a, double b) => Math.Abs(a - b) < 0.04;

    /// <summary>Sets the read-aloud rate from the caption's speed menu or inline speed strip.</summary>
    public void SetRate(double rate)
    {
        double next = Math.Round(Math.Clamp(rate, 0.5, 3.0), 2);
        PlaybackRate = next;
        if (OnSetRate is { } fn) fn(next);
        else App.CurrentApp?.ActiveMiniPlayerSource?.SetRate(next);
        StateUpdated?.Invoke(false);
    }

    public void StepRate(int delta)
    {
        if (delta == 0) return;
        double? next = delta > 0
            ? RatePresets.Where(r => r > PlaybackRate + 0.04).Cast<double?>().FirstOrDefault()
            : RatePresets.Where(r => r < PlaybackRate - 0.04).Cast<double?>().LastOrDefault();
        if (next is double v) SetRate(v);
    }

    public void NudgeRate(double delta)
    {
        double next = Math.Round(PlaybackRate + delta, 1);
        SetRate(next);
    }

    public void CycleRate()
    {
        double next = RatePresets.Where(r => r > PlaybackRate + 0.04).Cast<double?>().FirstOrDefault()
            ?? RatePresets[0];
        SetRate(next);
    }

    public void SeekLine(int index)
    {
        if (!IsSessionActive) return;
        OnSeekLine?.Invoke(index);
    }

    // 暂停 8 秒淡隐 (HideOnPause), as CaptionEngine.handlePauseAutoFade on Apple.
    private static readonly System.TimeSpan PauseFadeDelay = System.TimeSpan.FromSeconds(8);
    private CancellationTokenSource? _pauseFadeCts;

    /// <summary>True once playback has been paused continuously for 8s with HideOnPause on.</summary>
    public bool PausedAutoFaded { get; private set; }

    private void RaiseStateUpdated(bool animateLine)
    {
        var q = _uiQueue;
        if (q is not null && !q.HasThreadAccess)
            q.TryEnqueue(() => StateUpdated?.Invoke(animateLine));
        else
            StateUpdated?.Invoke(animateLine);
    }

    private void HandlePauseAutoFade(bool playing)
    {
        CancellationTokenSource? oldCts;
        CancellationTokenSource? newCts = null;
        bool clearedFade = false;
        lock (_stateLock)
        {
            oldCts = _pauseFadeCts;
            _pauseFadeCts = null;
            if (playing)
            {
                if (PausedAutoFaded)
                {
                    PausedAutoFaded = false;
                    clearedFade = true;
                }
            }
            else if (_settings.HideOnPause)
            {
                newCts = new CancellationTokenSource();
                _pauseFadeCts = newCts;
            }
        }
        DisposeCtsSafe(oldCts);
        if (clearedFade)
        {
            RaiseStateUpdated(false);
            return;
        }
        if (newCts is null) return;
        var token = newCts.Token;
        _ = Task.Delay(PauseFadeDelay, token).ContinueWith(t =>
        {
            if (t.IsCanceled) return;
            bool shouldNotify = false;
            lock (_stateLock)
            {
                if (!ReferenceEquals(_pauseFadeCts, newCts) || newCts.IsCancellationRequested) return;
                if (IsPlaying || !IsSessionActive || !_settings.HideOnPause) return;
                PausedAutoFaded = true;
                shouldNotify = true;
            }
            if (shouldNotify)
                RaiseStateUpdated(false);
        }, TaskScheduler.Default);
    }

    private void ClearPauseFade()
    {
        CancellationTokenSource? oldCts;
        lock (_stateLock)
        {
            oldCts = _pauseFadeCts;
            _pauseFadeCts = null;
            PausedAutoFaded = false;
        }
        DisposeCtsSafe(oldCts);
    }

    private static void DisposeCtsSafe(CancellationTokenSource? cts)
    {
        if (cts is null) return;
        try { cts.Cancel(); } catch { }
        try { cts.Dispose(); } catch { }
    }

    private void SyncProgressTimerLocked()
    {
        if (IsSessionActive && IsPlaying && _isOverlayOpen)
        {
            _progressTimer ??= new System.Threading.Timer(_ => OnProgressTimerTick(), null, 30, 30);
        }
        else
        {
            var old = _progressTimer;
            _progressTimer = null;
            try { old?.Dispose(); } catch { }
        }
    }

    private void OnProgressTimerTick()
    {
        double nextProgress;
        lock (_stateLock)
        {
            if (!IsSessionActive || !IsPlaying || !_isOverlayOpen)
            {
                SyncProgressTimerLocked();
                return;
            }
            double dtMs = _anchorTimestamp > 0 ? Stopwatch.GetElapsedTime(_anchorTimestamp).TotalMilliseconds : 0.0;
            double safeDur = Math.Max(600.0, _lineDurationMs);
            nextProgress = Math.Clamp((_anchorElapsedMs + Math.Max(0.0, dtMs)) / safeDur, 0.0, 1.0);
            if (Math.Abs(nextProgress - Progress) < 0.0005) return;
            Progress = nextProgress;
        }
        ProgressUpdated?.Invoke(nextProgress);
    }

    public void SetLocked(bool locked)
    {
        if (Locked == locked) return;
        Locked = locked;
        if (_library is not null)
        {
            _library.Prefs.CaptionLocked = locked;
            _library.SavePrefs();
        }
        LockChanged?.Invoke(locked);
    }

    public static CaptionBackdropPreset ParseBackdrop(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "obsidian" => CaptionBackdropPreset.Obsidian,
        "paper" => CaptionBackdropPreset.Paper,
        "pine" => CaptionBackdropPreset.Pine,
        "indigo" => CaptionBackdropPreset.Indigo,
        "custom" => CaptionBackdropPreset.Custom,
        _ => CaptionBackdropPreset.Frost,
    };

    public static string BackdropKey(CaptionBackdropPreset preset) => preset switch
    {
        CaptionBackdropPreset.Obsidian => "obsidian",
        CaptionBackdropPreset.Paper => "paper",
        CaptionBackdropPreset.Pine => "pine",
        CaptionBackdropPreset.Indigo => "indigo",
        CaptionBackdropPreset.Custom => "custom",
        _ => "frost",
    };

    public static string BackdropName(CaptionBackdropPreset preset) => preset switch
    {
        CaptionBackdropPreset.Obsidian => L10n.T("墨玻"),
        CaptionBackdropPreset.Paper => L10n.T("素笺"),
        CaptionBackdropPreset.Pine => L10n.T("松烟"),
        CaptionBackdropPreset.Indigo => L10n.T("暮靛"),
        CaptionBackdropPreset.Custom => L10n.T("自选"),
        _ => L10n.T("冰雾"),
    };

    private static readonly string[] CustomBackdropParamKeys =
    [
        "bgColor", "bgImage", "bgImageMode", "bgImageOpacity", "bgTextTheme",
        "presentationMode", "islandShape", "islandCompact", "islandHoverExpand", "islandMaxDodge",
    ];

    public CaptionPresentationMode PresentationMode =>
        string.Equals(GetStyleParamString("presentationMode", "card").Trim(), "island", StringComparison.OrdinalIgnoreCase)
            ? CaptionPresentationMode.Island
            : CaptionPresentationMode.Card;

    public CaptionIslandShape IslandShape =>
        string.Equals(GetStyleParamString("islandShape", "notch").Trim(), "floating", StringComparison.OrdinalIgnoreCase)
            ? CaptionIslandShape.Floating
            : CaptionIslandShape.Notch;

    public CaptionIslandCompactMode IslandCompact =>
        string.Equals(GetStyleParamString("islandCompact", "lyrics").Trim(), "minimal", StringComparison.OrdinalIgnoreCase)
            ? CaptionIslandCompactMode.Minimal
            : CaptionIslandCompactMode.Lyrics;

    public bool IslandHoverExpand => GetStyleParamBool("islandHoverExpand", true);

    public bool IslandMaxDodge => GetStyleParamBool("islandMaxDodge", true);

    public void SetPresentationMode(CaptionPresentationMode mode) =>
        SetStyleParam("presentationMode", mode == CaptionPresentationMode.Island ? JsonValue.Create("island") : null);

    public void SetIslandShape(CaptionIslandShape shape) =>
        SetStyleParam("islandShape", shape == CaptionIslandShape.Floating ? JsonValue.Create("floating") : null);

    public void SetIslandCompact(CaptionIslandCompactMode compact) =>
        SetStyleParam("islandCompact", compact == CaptionIslandCompactMode.Minimal ? JsonValue.Create("minimal") : null);

    public void SetIslandHoverExpand(bool on) =>
        SetStyleParam("islandHoverExpand", on ? null : JsonValue.Create(false));

    public void SetIslandMaxDodge(bool on) =>
        SetStyleParam("islandMaxDodge", on ? null : JsonValue.Create(false));

    public void ApplyPresetPreservingShell(CaptionPresetMeta preset)
    {
        var curObj = ParseStyleParams();
        var preserved = new JsonObject();
        foreach (var k in CustomBackdropParamKeys)
        {
            if (curObj[k] is { } node) preserved[k] = node.DeepClone();
        }
        UpdateSettings(s =>
        {
            var next = preset.Apply(s);
            if (preserved.Count == 0) return next;
            JsonObject merged;
            try { merged = JsonNode.Parse(next.StyleParamsJson) as JsonObject ?? new JsonObject(); }
            catch { merged = new JsonObject(); }
            foreach (var kv in preserved)
            {
                if (kv.Value is not null) merged[kv.Key] = kv.Value.DeepClone();
            }
            return next with { StyleParamsJson = merged.ToJsonString() };
        });
    }

    private JsonObject ParseStyleParams()
    {
        try { return JsonNode.Parse(_settings.StyleParamsJson) as JsonObject ?? new JsonObject(); }
        catch { return new JsonObject(); }
    }

    public bool GetStyleParamBool(string key, bool defaultValue)
    {
        var obj = ParseStyleParams();
        if (obj[key] is JsonValue v && v.TryGetValue<bool>(out var b)) return b;
        return defaultValue;
    }

    public string GetStyleParamString(string key, string defaultValue)
    {
        var obj = ParseStyleParams();
        if (obj[key] is JsonValue v && v.TryGetValue<string>(out var s) && !string.IsNullOrEmpty(s)) return s;
        return defaultValue;
    }

    public void SetStyleParam(string key, JsonNode? value)
    {
        UpdateSettings(s =>
        {
            JsonObject obj;
            try { obj = JsonNode.Parse(s.StyleParamsJson) as JsonObject ?? new JsonObject(); }
            catch { obj = new JsonObject(); }
            if (value is null) obj.Remove(key);
            else obj[key] = value;
            return s with { StyleParamsJson = obj.ToJsonString() };
        });
    }

    public string CustomBgColorHex
    {
        get
        {
            var raw = GetStyleParamString("bgColor", "#243242").Trim();
            return IsValidHexColor(raw) ? NormalizeHexColor(raw) : "#243242";
        }
    }

    public string? BgImage
    {
        get
        {
            var obj = ParseStyleParams();
            if (obj["bgImage"] is JsonValue v && v.TryGetValue<string>(out var s) && !string.IsNullOrWhiteSpace(s))
                return s.Trim();
            return null;
        }
    }

    public bool HasBgImage => !string.IsNullOrEmpty(BgImage) && !string.IsNullOrEmpty(ResolveBgImagePath());

    public PaperImageMode BgImageMode => GetStyleParamString("bgImageMode", "cover").ToLowerInvariant() switch
    {
        "stretch" => PaperImageMode.Stretch,
        "tile" => PaperImageMode.Tile,
        _ => PaperImageMode.Cover,
    };

    public double BgImageOpacity
    {
        get
        {
            var obj = ParseStyleParams();
            if (obj["bgImageOpacity"] is JsonValue v && v.TryGetValue<double>(out var d) && double.IsFinite(d))
                return Math.Clamp(d, 0.10, 1.0);
            return 0.85;
        }
    }

    /// <summary>"auto" | "light" (light text on dark surface) | "dark" (dark text on light surface).</summary>
    public string BgTextTheme
    {
        get
        {
            var t = GetStyleParamString("bgTextTheme", "auto").ToLowerInvariant();
            return t is "light" or "dark" ? t : "auto";
        }
    }

    public string? ResolveBgImagePath() => _library?.PaperImagePath(BgImage);

    public static bool IsValidHexColor(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        string s = raw.Trim().TrimStart('#');
        if (s.Length != 6) return false;
        foreach (char ch in s)
        {
            if (!Uri.IsHexDigit(ch)) return false;
        }
        return true;
    }

    public static string NormalizeHexColor(string raw, string fallback = "#243242")
    {
        if (!IsValidHexColor(raw)) return fallback;
        return "#" + raw.Trim().TrimStart('#').ToUpperInvariant();
    }

    public static Color ParseHexColor(string? raw, Color fallback)
    {
        if (!IsValidHexColor(raw)) return fallback;
        string s = raw!.Trim().TrimStart('#');
        byte r = Convert.ToByte(s[..2], 16);
        byte g = Convert.ToByte(s.Substring(2, 2), 16);
        byte b = Convert.ToByte(s.Substring(4, 2), 16);
        return Color.FromArgb(255, r, g, b);
    }

    public static bool IsDarkColor(Color c) => (0.299 * c.R + 0.587 * c.G + 0.114 * c.B) < 140.0;

    public void SetCustomBgColor(string hex)
    {
        string clean = NormalizeHexColor(hex);
        bool switchedPreset = Backdrop != CaptionBackdropPreset.Custom;
        if (switchedPreset)
        {
            Backdrop = CaptionBackdropPreset.Custom;
            if (_library is not null)
            {
                _library.Prefs.CaptionBackdrop = "custom";
                _library.SavePrefs();
            }
        }
        SetStyleParam("bgColor", JsonValue.Create(clean));
    }

    public void SetBgImage(string? file, PaperImageMode? mode = null, double? opacity = null)
    {
        UpdateSettings(s =>
        {
            JsonObject obj;
            try { obj = JsonNode.Parse(s.StyleParamsJson) as JsonObject ?? new JsonObject(); }
            catch { obj = new JsonObject(); }
            if (string.IsNullOrWhiteSpace(file))
            {
                obj.Remove("bgImage");
                obj.Remove("bgImageMode");
                obj.Remove("bgImageOpacity");
            }
            else
            {
                obj["bgImage"] = file.Trim();
                var m = mode ?? BgImageMode;
                obj["bgImageMode"] = m switch
                {
                    PaperImageMode.Stretch => "stretch",
                    PaperImageMode.Tile => "tile",
                    _ => "cover",
                };
                double op = Math.Round(Math.Clamp(opacity ?? BgImageOpacity, 0.10, 1.0), 2);
                obj["bgImageOpacity"] = op;
            }
            return s with { StyleParamsJson = obj.ToJsonString() };
        });
    }

    public void SetBgImageMode(PaperImageMode mode)
    {
        if (string.IsNullOrEmpty(BgImage)) return;
        SetBgImage(BgImage, mode: mode, opacity: BgImageOpacity);
    }

    public void SetBgImageOpacity(double opacity)
    {
        if (string.IsNullOrEmpty(BgImage)) return;
        SetBgImage(BgImage, mode: BgImageMode, opacity: opacity);
    }

    public void SetBgTextTheme(string theme)
    {
        string clean = (theme ?? "auto").Trim().ToLowerInvariant();
        if (clean is "light" or "dark") SetStyleParam("bgTextTheme", JsonValue.Create(clean));
        else SetStyleParam("bgTextTheme", null);
    }

    public void ResetCurrentStyleDefaults()
    {
        var def = YuyueCoreMethods.CaptionDefaultSettings();
        var preserved = new JsonObject();
        var curObj = ParseStyleParams();
        foreach (var k in CustomBackdropParamKeys)
        {
            if (curObj[k] is { } node) preserved[k] = node.DeepClone();
        }
        UpdateSettings(s => s with
        {
            FontId = def.FontId,
            FontSize = def.FontSize,
            WeightMode = def.WeightMode,
            Tracking = def.Tracking,
            WidthPx = def.WidthPx,
            Rows = def.Rows,
            SubMode = def.SubMode,
            UnreadOpacity = def.UnreadOpacity,
            AccentHex = def.AccentHex,
            StyleParamsJson = preserved.ToJsonString(),
        });
    }

    public static bool IsBackdropDark(CaptionBackdropPreset preset, bool systemDark, string? customHex = null, string? textTheme = null)
    {
        if (string.Equals(textTheme, "light", StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(textTheme, "dark", StringComparison.OrdinalIgnoreCase)) return false;
        return preset switch
        {
            CaptionBackdropPreset.Frost => systemDark,
            CaptionBackdropPreset.Paper => false,
            CaptionBackdropPreset.Custom => IsDarkColor(ParseHexColor(customHex, Color.FromArgb(255, 36, 50, 66))),
            _ => true,
        };
    }

    public bool IsEffectiveBackdropDark(bool systemDark) =>
        IsBackdropDark(Backdrop, systemDark, CustomBgColorHex, BgTextTheme);

    public static Color BackdropSwatchColor(CaptionBackdropPreset preset, string? customHex = null) => preset switch
    {
        CaptionBackdropPreset.Obsidian => Color.FromArgb(255, 24, 27, 36),
        CaptionBackdropPreset.Paper => Color.FromArgb(255, 244, 237, 224),
        CaptionBackdropPreset.Pine => Color.FromArgb(255, 26, 44, 36),
        CaptionBackdropPreset.Indigo => Color.FromArgb(255, 26, 36, 54),
        CaptionBackdropPreset.Custom => ParseHexColor(customHex, Color.FromArgb(255, 36, 50, 66)),
        _ => Color.FromArgb(255, 236, 240, 246),
    };

    public static Color BackdropSurfaceColor(CaptionBackdropPreset preset, bool systemDark, double opacity, string? customHex = null)
    {
        byte a = (byte)Math.Round(Math.Clamp(opacity, 0.45, 0.96) * 255.0);
        if (preset == CaptionBackdropPreset.Custom)
        {
            var c = ParseHexColor(customHex, Color.FromArgb(255, 36, 50, 66));
            return Color.FromArgb(a, c.R, c.G, c.B);
        }
        return preset switch
        {
            CaptionBackdropPreset.Obsidian => Color.FromArgb(a, 18, 20, 26),
            CaptionBackdropPreset.Paper => Color.FromArgb(a, 248, 243, 233),
            CaptionBackdropPreset.Pine => Color.FromArgb(a, 21, 35, 29),
            CaptionBackdropPreset.Indigo => Color.FromArgb(a, 22, 31, 47),
            _ => systemDark ? Color.FromArgb(a, 26, 28, 35) : Color.FromArgb(a, 246, 246, 249),
        };
    }

    public void SetShowCover(bool showCover)
    {
        if (ShowCover == showCover) return;
        ShowCover = showCover;
        if (_library is not null)
        {
            _library.Prefs.CaptionShowCover = showCover;
            _library.SavePrefs();
        }
        StateUpdated?.Invoke(false);
    }

    public void SetBackdrop(CaptionBackdropPreset preset)
    {
        if (Backdrop == preset) return;
        Backdrop = preset;
        if (_library is not null)
        {
            _library.Prefs.CaptionBackdrop = BackdropKey(preset);
            _library.SavePrefs();
        }
        StateUpdated?.Invoke(false);
    }

    public void SetBackdropOpacity(double opacity)
    {
        double clamped = Math.Clamp(opacity, 0.45, 0.96);
        if (Math.Abs(BackdropOpacity - clamped) < 0.005) return;
        BackdropOpacity = clamped;
        if (_library is not null)
        {
            _library.Prefs.CaptionBackdropOpacity = clamped;
            _library.SavePrefs();
        }
        StateUpdated?.Invoke(false);
    }

    public void SetAltPeek(bool peek)
    {
        if (AltPeek == peek) return;
        AltPeek = peek;
        AltPeekChanged?.Invoke(peek);
    }

    public void SavePosition(double xRatio, double yRatio)
    {
        XRatio = Math.Clamp(xRatio, 0.0, 1.0);
        YRatio = Math.Clamp(yRatio, 0.0, 1.0);
        if (_library is not null)
        {
            _library.Prefs.CaptionXRatio = XRatio;
            _library.Prefs.CaptionYRatio = YRatio;
            _library.SavePrefs();
        }
    }

    public CaptionFrame ClampFrame(
        double width,
        double height,
        double screenW,
        double screenH,
        double insetTop,
        double insetBottom,
        bool snapCenter) =>
        YuyueCoreMethods.CaptionClampFrame(
            XRatio, YRatio, width, height, screenW, screenH, insetTop, insetBottom, snapCenter);

    public void UpdatePlayback(
        CaptionLiveLine nextLine,
        double durationMs,
        double elapsedMs,
        bool playing,
        double rate)
    {
        if (!IsSourceEnabled(nextLine.Source)) return;
        bool changed = !string.Equals(nextLine.Text, Line.Text, StringComparison.Ordinal)
            || nextLine.LineIndex != Line.LineIndex
            || !string.Equals(nextLine.BookId, Line.BookId, StringComparison.Ordinal);

        if (!string.IsNullOrWhiteSpace(nextLine.Speaker))
        {
            if (!string.Equals(nextLine.Speaker, _lastSpeaker, StringComparison.Ordinal))
            {
                _lastSide = _lastSide == "left" ? "right" : "left";
                _lastSpeaker = nextLine.Speaker;
            }
            nextLine = nextLine with { SpeakerSide = _lastSide };
        }

        bool wasActive;
        bool wasPlaying;
        bool lineMetaChanged;
        double safeDur = Math.Max(600.0, durationMs);
        double clampedElapsed = Math.Clamp(elapsedMs, 0.0, safeDur);
        double nextProgress = Math.Clamp(clampedElapsed / safeDur, 0.0, 1.0);

        lock (_stateLock)
        {
            wasActive = IsSessionActive;
            wasPlaying = IsPlaying;
            lineMetaChanged = changed
                || !string.Equals(nextLine.CoverPath, Line.CoverPath, StringComparison.Ordinal)
                || !string.Equals(nextLine.Translation, Line.Translation, StringComparison.Ordinal)
                || !string.Equals(nextLine.ChapterTitle, Line.ChapterTitle, StringComparison.Ordinal)
                || nextLine.Source != Line.Source
                || nextLine.TotalLines != Line.TotalLines
                || nextLine.RemainingSeconds != Line.RemainingSeconds
                || nextLine.IsUnpairedAudiobook != Line.IsUnpairedAudiobook
                || Math.Abs(nextLine.ChapterProgress - Line.ChapterProgress) > 0.005;
            IsSessionActive = true;
            IsPlaying = playing;
            PlaybackRate = Math.Clamp(rate, 0.5, 3.0);
            _lineDurationMs = safeDur;
            _anchorElapsedMs = clampedElapsed;
            _anchorTimestamp = Stopwatch.GetTimestamp();
            Progress = nextProgress;
            if (lineMetaChanged)
            {
                Line = nextLine;
                if (changed) _cachedSpans = YuyueCoreMethods.CaptionTokenTimings(nextLine.Text);
            }
            SyncProgressTimerLocked();
        }

        if (!wasActive || playing != wasPlaying) HandlePauseAutoFade(playing);
        if (playing && (!wasActive || !wasPlaying)) OnPlaybackBecameActive?.Invoke();

        if (lineMetaChanged || playing != wasPlaying)
        {
            StateUpdated?.Invoke(changed);
        }
        else
        {
            ProgressUpdated?.Invoke(nextProgress);
        }
    }

    public void SyncProgress(
        CaptionSourceKind source,
        double durationMs,
        double elapsedMs,
        bool playing,
        double? rate = null)
    {
        bool playStateChanged;
        double nextProgress;
        lock (_stateLock)
        {
            if (!IsSessionActive || Line.Source != source) return;
            double safeDur = Math.Max(600.0, durationMs);
            double clampedElapsed = Math.Clamp(elapsedMs, 0.0, safeDur);
            nextProgress = Math.Clamp(clampedElapsed / safeDur, 0.0, 1.0);
            playStateChanged = IsPlaying != playing;
            IsPlaying = playing;
            if (rate is double r) PlaybackRate = Math.Clamp(r, 0.5, 3.0);
            _lineDurationMs = safeDur;
            _anchorElapsedMs = clampedElapsed;
            _anchorTimestamp = Stopwatch.GetTimestamp();
            Progress = nextProgress;
            SyncProgressTimerLocked();
        }
        if (playStateChanged)
        {
            HandlePauseAutoFade(playing);
            StateUpdated?.Invoke(false);
        }
        else
        {
            ProgressUpdated?.Invoke(nextProgress);
        }
    }

    public void SetPlaying(bool playing, CaptionSourceKind? source = null)
    {
        bool becamePlaying;
        lock (_stateLock)
        {
            if (!IsSessionActive) return;
            if (source is not null && Line.Source != source.Value) return;
            if (IsPlaying == playing) return;
            if (IsPlaying && !playing && _anchorTimestamp > 0)
            {
                double dtMs = Stopwatch.GetElapsedTime(_anchorTimestamp).TotalMilliseconds;
                _anchorElapsedMs = Math.Clamp(_anchorElapsedMs + Math.Max(0.0, dtMs), 0.0, Math.Max(600.0, _lineDurationMs));
                Progress = Math.Clamp(_anchorElapsedMs / Math.Max(600.0, _lineDurationMs), 0.0, 1.0);
            }
            IsPlaying = playing;
            _anchorTimestamp = Stopwatch.GetTimestamp();
            becamePlaying = playing;
            SyncProgressTimerLocked();
        }
        HandlePauseAutoFade(playing);
        if (becamePlaying) OnPlaybackBecameActive?.Invoke();
        StateUpdated?.Invoke(false);
    }

    public void UpdateFromMiniPlayerSource(IMiniPlayerSource? source)
    {
        if (source is null)
        {
            EndPlayback();
            return;
        }
        if (string.IsNullOrWhiteSpace(source.Subtitle) && string.IsNullOrWhiteSpace(source.Title))
            return;
        var kind = source.SourceId.StartsWith("pdf:", StringComparison.OrdinalIgnoreCase)
            ? CaptionSourceKind.Pdf
            : source.SourceId.StartsWith("audio:", StringComparison.OrdinalIgnoreCase)
                ? CaptionSourceKind.Audiobook
                : source.SourceId.StartsWith("podcast:", StringComparison.OrdinalIgnoreCase)
                    ? CaptionSourceKind.Podcast
                    : CaptionSourceKind.Book;
        string text = string.IsNullOrWhiteSpace(source.Subtitle) ? source.Title : source.Subtitle;
        ClearSourceActions();
        UpdatePlayback(
            new CaptionLiveLine(
                Source: kind,
                BookId: source.SourceId,
                BookTitle: source.Title,
                ChapterTitle: "",
                Text: text,
                CoverPath: source.CoverPath),
            durationMs: Math.Max(1500.0, text.Length * 210.0),
            elapsedMs: source.ProgressRatio * Math.Max(1500.0, text.Length * 210.0),
            playing: source.IsPlaying,
            rate: source.PlaybackRate);
    }

    public void EndPlayback(CaptionSourceKind? source = null, string? bookId = null)
    {
        lock (_stateLock)
        {
            if (source is not null && Line.Source != source.Value) return;
            if (!string.IsNullOrEmpty(bookId) && !string.IsNullOrEmpty(Line.BookId) &&
                !string.Equals(Line.BookId, bookId, StringComparison.Ordinal))
                return;
            IsSessionActive = false;
            IsPlaying = false;
            Line = new CaptionLiveLine(CaptionSourceKind.Book, null, "", "", "");
            _cachedSpans = [];
            SyncProgressTimerLocked();
        }
        OnMarkHeard = null;
        ClearSourceActions();
        ClearPauseFade();
        var (books, cols) = LoadCatalog(_library?.Core, null);
        CatalogBooks = books;
        CatalogCollections = cols;
        StateUpdated?.Invoke(false);
    }

    public bool IsSourceEnabled(CaptionSourceKind kind) => kind switch
    {
        CaptionSourceKind.Book => _settings.SourceBook,
        CaptionSourceKind.Audiobook => _settings.SourceAudiobook,
        CaptionSourceKind.Podcast => _settings.SourcePodcast,
        CaptionSourceKind.Pdf => _settings.SourcePdf,
        _ => true,
    };

    public static CaptionStyleMeta GetStyleMeta(CaptionStyleId id) =>
        AllStyles.FirstOrDefault(s => s.Id == id) ?? AllStyles[0];

    public static string SubModeJsKey(CaptionSubMode m) => m switch
    {
        CaptionSubMode.Translation => "translation",
        CaptionSubMode.NextLine => "next_line",
        CaptionSubMode.Meta => "meta",
        _ => "auto",
    };

    public static string WeightModeJsKey(CaptionWeightMode m) => m switch
    {
        CaptionWeightMode.Regular => "regular",
        CaptionWeightMode.Medium => "medium",
        CaptionWeightMode.Semibold => "semibold",
        CaptionWeightMode.Bold => "bold",
        _ => "auto",
    };

    public static CaptionLiveLine SampleLine(CaptionStyleId style) =>
        style == CaptionStyleId.Prism
            ? new CaptionLiveLine(
                CaptionSourceKind.Book, null, L10n.T("双语样张"), L10n.T("双语对照"),
                "It is only with the heart that one can see rightly.",
                PrevText: "Here is my secret. It is very simple.",
                NextText: "What is essential is invisible to the eye.",
                Translation: L10n.T("只有用心才能看得清。"),
                Speaker: "Speaker", SpeakerSide: "left", TimeLabel: "02:04", SeqLabel: "02 / 03", LineIndex: 1)
            : new CaptionLiveLine(
                CaptionSourceKind.Book, null, L10n.T("语阅样张"), L10n.T("朗读预览"),
                L10n.T("字句随声轻盈流淌，在案头留下一段安静的陪伴。"),
                PrevText: L10n.T("翻开书页，让声音带着思绪缓缓前行。"),
                NextText: L10n.T("切换任意窗口工作时，当前朗读句都会清晰浮现。"),
                Speaker: L10n.T("旁白"), SpeakerSide: "left", TimeLabel: "01:30", SeqLabel: "01 / 03", LineIndex: 0);

    internal static string SafeFirstTextElement(string? text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        string trimmed = text.Trim();
        return trimmed.Length == 0 ? "" : StringInfo.GetNextTextElement(trimmed, 0);
    }

    internal static string SafeFirstTextElements(string? text, int maxElements)
    {
        if (string.IsNullOrEmpty(text) || maxElements <= 0) return "";
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        var sb = new System.Text.StringBuilder();
        int count = 0;
        while (count < maxElements && enumerator.MoveNext())
        {
            sb.Append(enumerator.GetTextElement());
            count++;
        }
        return sb.ToString();
    }

    public string BuildBridgeJson(
        bool lightBg,
        bool lit,
        bool altPeek = false,
        bool animateLine = false,
        bool previewMode = false,
        bool compact = false,
        bool centered = false,
        CaptionSettings? overrideSettings = null,
        CaptionLiveLine? overrideLine = null,
        double? overrideProgress = null,
        bool? overridePlaying = null)
    {
        var cfg = overrideSettings ?? _settings;
        var activeLine = overrideLine ?? (previewMode ? PreviewLine(cfg.Style) : DisplayLine);
        var spans = string.Equals(activeLine.Text, Line.Text, StringComparison.Ordinal) && _cachedSpans.Length > 0
            ? _cachedSpans
            : YuyueCoreMethods.CaptionTokenTimings(activeLine.Text);
        string speakerKey = !string.IsNullOrWhiteSpace(activeLine.Speaker)
            ? activeLine.Speaker
            : !string.IsNullOrWhiteSpace(activeLine.ChapterTitle) ? activeLine.ChapterTitle : activeLine.BookTitle;
        string speakerColor = YuyueCoreMethods.CaptionSpeakerColorHex(speakerKey);

        JsonObject styleParams;
        try
        {
            styleParams = JsonNode.Parse(cfg.StyleParamsJson) as JsonObject ?? new JsonObject();
        }
        catch
        {
            styleParams = new JsonObject();
        }

        var tokensArray = new JsonArray();
        foreach (var sp in spans)
        {
            tokensArray.Add(new JsonObject
            {
                ["text"] = sp.Text,
                ["startRatio"] = sp.StartRatio,
                ["endRatio"] = sp.EndRatio,
                ["isWhitespace"] = sp.IsWhitespace,
            });
        }

        var root = new JsonObject
        {
            ["style"] = GetStyleMeta(cfg.Style).JsKey,
            ["playing"] = overridePlaying ?? (previewMode || IsPlaying),
            ["progress"] = overrideProgress ?? (previewMode ? 0.44 : Progress),
            ["lightBg"] = lightBg,
            ["lit"] = lit,
            ["altPeek"] = altPeek,
            ["animateLine"] = animateLine,
            ["previewMode"] = previewMode,
            ["compact"] = compact,
            ["centered"] = centered,
            ["labels"] = new JsonObject
            {
                ["prismPeek"] = L10n.T("译 · 悬停破雾"),
                ["prismBilingual"] = L10n.T("双语对照"),
                ["nextLine"] = L10n.T("下句预告"),
                ["reading"] = L10n.T("朗读"),
                ["prevLine"] = L10n.T("上一句"),
                ["brand"] = L10n.T("语阅"),
            },
            ["config"] = new JsonObject
            {
                ["fontId"] = cfg.FontId,
                ["fontSize"] = cfg.FontSize,
                ["weightMode"] = WeightModeJsKey(cfg.WeightMode),
                ["tracking"] = cfg.Tracking,
                ["rows"] = cfg.Rows,
                ["subMode"] = SubModeJsKey(cfg.SubMode),
                ["unreadOpacity"] = cfg.UnreadOpacity,
                ["accentHex"] = cfg.AccentHex,
                ["styleParams"] = styleParams,
            },
            ["line"] = new JsonObject
            {
                ["text"] = activeLine.Text,
                ["prevText"] = activeLine.PrevText,
                ["nextText"] = activeLine.NextText,
                ["trans"] = activeLine.Translation,
                ["speaker"] = activeLine.Speaker,
                ["speakerSide"] = activeLine.SpeakerSide,
                ["speakerAvatar"] = SafeFirstTextElement(activeLine.Speaker),
                ["speakerColor"] = speakerColor,
                ["bookTitle"] = activeLine.BookTitle,
                ["chapter"] = activeLine.ChapterTitle,
                ["timeLabel"] = activeLine.TimeLabel,
                ["seqLabel"] = activeLine.SeqLabel,
                ["lineIndex"] = activeLine.LineIndex,
                ["tokens"] = tokensArray,
            },
        };

        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = false });
    }
}
