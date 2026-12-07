using System.Text.Json;

namespace Yuyue.Reader;

/// <summary>
/// Result returned synchronously from <c>ReaderWebViewHost.TurnPageAsync</c>, including the
/// logical destination page (<c>window.yy.currentPage()</c>) so native chrome updates immediately
/// without waiting for smooth scrolling or settle timers.
/// </summary>
public readonly record struct TurnPageResult(bool Moved, int Page, double? ScrollProgress, long Seq)
{
    public static readonly TurnPageResult NotMoved = new(false, -1, null, 0);

    public static TurnPageResult Parse(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
            return NotMoved;

        string trimmed = raw.Trim();
        if (trimmed == "null" || trimmed == "false")
            return NotMoved;

        try
        {
            using var doc = JsonDocument.Parse(trimmed);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                return NotMoved;
            if (!root.TryGetProperty("moved", out var movedProp) || movedProp.ValueKind != JsonValueKind.True)
                return NotMoved;

            int page = root.TryGetProperty("page", out var pageProp) && pageProp.TryGetInt32(out int p) && p >= 0
                ? p
                : 0;
            double? progress = root.TryGetProperty("progress", out var progProp)
                && progProp.ValueKind == JsonValueKind.Number
                && progProp.TryGetDouble(out double pr)
                && double.IsFinite(pr)
                ? Math.Clamp(pr, 0.0, 1.0)
                : null;
            long seq = root.TryGetProperty("seq", out var seqProp) && seqProp.TryGetInt64(out long s) && s > 0
                ? s
                : 0;
            return new TurnPageResult(true, page, progress, seq);
        }
        catch
        {
            return NotMoved;
        }
    }
}

public enum SettledPageAction
{
    Accept,
    VerifyWithWebView,
}

public readonly record struct SettledPageDecision(SettledPageAction Action, bool ShouldApplyTurnSideEffects);

/// <summary>
/// Coordinates immediate programmatic page-turn updates (<c>TurnPageAsync</c> / <c>ScrollToPageAsync</c>)
/// with asynchronous <c>winPage</c> (live scroll) and <c>page</c> (settled) bridge messages from WebView2,
/// preventing backward page-number flicker during rapid flips and duplicate return-pill ticks on settle.
/// </summary>
internal sealed class ReaderLivePageTracker
{
    private int? _pendingTargetPage;
    private long _latestTurnSeq;
    private int? _sideEffectsAppliedForPage;

    public int? PendingTargetPage => _pendingTargetPage;
    public long LatestTurnSeq => _latestTurnSeq;

    public void Reset()
    {
        _pendingTargetPage = null;
        _latestTurnSeq = 0;
        _sideEffectsAppliedForPage = null;
    }

    /// <summary>
    /// Records an immediate programmatic page turn. Returns <c>false</c> if <paramref name="seq"/>
    /// is older than an already-recorded turn so out-of-order continuations never regress UI state.
    /// </summary>
    public bool RecordProgrammaticTurn(int targetPage, long seq, bool appliedTurnSideEffects)
    {
        if (seq > 0 && seq < _latestTurnSeq)
            return false;
        if (seq > _latestTurnSeq)
            _latestTurnSeq = seq;

        int normalized = Math.Max(0, targetPage);
        _pendingTargetPage = normalized;
        _sideEffectsAppliedForPage = appliedTurnSideEffects ? normalized : null;
        return true;
    }

    /// <summary>
    /// Evaluates a live <c>winPage</c> message emitted during scrolling/swiping.
    /// Returns <c>true</c> when the message is not superseded by a newer programmatic turn.
    /// </summary>
    public bool ShouldAcceptLivePage(int page, long seq)
    {
        if (seq < _latestTurnSeq)
            return false;

        int normalized = Math.Max(0, page);
        if (_pendingTargetPage is int pending && normalized != pending)
        {
            // seq >= _latestTurnSeq while logicalPage() moved away from pending means
            // the programmatic turn already settled and the user scrolled manually.
            _pendingTargetPage = null;
            _sideEffectsAppliedForPage = null;
        }
        return true;
    }

    /// <summary>
    /// Evaluates a live <c>winScroll</c> message emitted in scrolled mode.
    /// </summary>
    public bool ShouldAcceptLiveScroll(long seq) => seq >= _latestTurnSeq;

    /// <summary>
    /// Evaluates a settled <c>page</c> message from <c>reader.js</c>.
    /// </summary>
    public SettledPageDecision EvaluateSettledPage(int settledPage)
    {
        int normalized = Math.Max(0, settledPage);
        if (_pendingTargetPage is int pending)
        {
            if (normalized == pending)
            {
                bool alreadyApplied = _sideEffectsAppliedForPage == normalized;
                _pendingTargetPage = null;
                _sideEffectsAppliedForPage = null;
                return new SettledPageDecision(
                    SettledPageAction.Accept,
                    ShouldApplyTurnSideEffects: !alreadyApplied);
            }

            // Disagrees with the pending programmatic target: could be a stale pre-turn settle
            // message racing across IPC, or a genuine manual scroll/clamp. Verify against WebView2.
            return new SettledPageDecision(
                SettledPageAction.VerifyWithWebView,
                ShouldApplyTurnSideEffects: true);
        }

        bool done = _sideEffectsAppliedForPage == normalized;
        _sideEffectsAppliedForPage = null;
        return new SettledPageDecision(
            SettledPageAction.Accept,
            ShouldApplyTurnSideEffects: !done);
    }

    /// <summary>
    /// Resolves a <see cref="SettledPageAction.VerifyWithWebView"/> decision once WebView2 reports
    /// its authoritative <c>window.yy.currentPage()</c>.
    /// </summary>
    public bool ConfirmVerifiedSettledPage(int settledPage, int webViewCurrentPage)
    {
        int normalized = Math.Max(0, settledPage);
        if (webViewCurrentPage != normalized)
            return false;

        _pendingTargetPage = null;
        _sideEffectsAppliedForPage = null;
        return true;
    }
}
