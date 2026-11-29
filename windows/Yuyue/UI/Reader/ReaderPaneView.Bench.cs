#if DEBUG
using System.Diagnostics;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    private sealed class TocJumpSample
    {
        public string Label { get; set; } = "";
        public string Mode { get; set; } = "";
        public uint FromSection { get; set; }
        public uint ToSection { get; set; }
        public string? Anchor { get; set; }
        public bool CrossChapter { get; set; }
        public long ClickToLoadSectionMs { get; set; }
        public long ClickToReadyMs { get; set; }
        public long NeighborsMs { get; set; }
        public long ScrollMs { get; set; }
        public long DecorateMs { get; set; }
        public long ClickToLandedMs { get; set; }
        public long ClickToDecoratedMs { get; set; }
        public long HtmlServeMs { get; set; }
        public string? NavigationTrace { get; set; }
        public bool Landed { get; set; }
        public string? Error { get; set; }
    }

    private TocJumpSample? _tocProbe;
    private Stopwatch? _tocProbeWatch;
    private long _tocProbeReadyMs;
    private long _tocProbeNeighborsEndMs;
    private TaskCompletionSource<bool>? _tocProbeLanded;
    private TaskCompletionSource<bool>? _tocProbeDecorated;

    partial void TocProbeOnJumpStart(uint section, string? anchor)
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        _tocProbe.ToSection = section;
        _tocProbe.Anchor = anchor;
        _tocProbe.CrossChapter = section != _currentSection;
        _tocProbe.FromSection = _currentSection;
        _tocProbe.HtmlServeMs = 0;
        _tocProbeReadyMs = 0;
        _tocProbeNeighborsEndMs = 0;
        _tocProbeLanded = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _tocProbeDecorated = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _tocProbeWatch.Restart();
    }

    partial void TocProbeOnLoadSectionReturned()
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        _tocProbe.ClickToLoadSectionMs = _tocProbeWatch.ElapsedMilliseconds;
    }

    partial void TocProbeOnReady()
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        _tocProbeReadyMs = _tocProbeWatch.ElapsedMilliseconds;
        _tocProbe.ClickToReadyMs = _tocProbeReadyMs;
        if (ReaderWebViewHost.LastSectionHtmlMs > 0)
            _tocProbe.HtmlServeMs = ReaderWebViewHost.LastSectionHtmlMs;
        _tocProbe.NavigationTrace = ReaderWebViewHost.LastNavigationTrace;
    }

    partial void TocProbeOnNeighborsDone()
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        _tocProbeNeighborsEndMs = _tocProbeWatch.ElapsedMilliseconds;
        _tocProbe.NeighborsMs = Math.Max(0, _tocProbeNeighborsEndMs - _tocProbeReadyMs);
    }

    partial void TocProbeOnLanded()
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        long now = _tocProbeWatch.ElapsedMilliseconds;
        _tocProbe.ScrollMs = Math.Max(0, now - (_tocProbeNeighborsEndMs > 0 ? _tocProbeNeighborsEndMs : _tocProbeReadyMs));
        _tocProbe.ClickToLandedMs = now;
        _tocProbe.Landed = true;
        if (string.IsNullOrEmpty(_tocProbe.NavigationTrace))
            _tocProbe.NavigationTrace = ReaderWebViewHost.LastNavigationTrace;
        _tocProbeLanded?.TrySetResult(true);
        // Same-chapter jumps never enter the ready/decorate path.
        if (!_tocProbe.CrossChapter)
        {
            _tocProbe.ClickToDecoratedMs = now;
            _tocProbeDecorated?.TrySetResult(true);
        }
    }

    partial void TocProbeOnDecorated()
    {
        if (_tocProbe is null || _tocProbeWatch is null) return;
        long now = _tocProbeWatch.ElapsedMilliseconds;
        _tocProbe.DecorateMs = Math.Max(0, now - _tocProbe.ClickToLandedMs);
        _tocProbe.ClickToDecoratedMs = now;
        _tocProbeDecorated?.TrySetResult(true);
    }

    partial void TocProbeOnInitialReady()
    {
    }

    public async Task RunTocBenchAsync(string outputPath)
    {
        var report = new Dictionary<string, object?>();
        var samples = new List<TocJumpSample>();
        try
        {
            await WaitUntilPagerReadyAsync(30_000);
            report["bookTitle"] = _detail.Summary.Title;
            report["sectionCount"] = _detail.Sections.Length;
            report["tocCount"] = _detail.Toc.Length;
            report["build"] =
#if DEBUG
                "Debug";
#else
                "Release";
#endif

            // First-open of the TOC tree (close first so this is a real rebuild).
            if (_leftPaneOpen)
            {
                _leftPaneOpen = false;
                ApplyDockedPanesLayout();
            }
            var tocOpen = Stopwatch.StartNew();
            OpenLeftPane("toc");
            tocOpen.Stop();
            report["firstTocOpenMs"] = tocOpen.ElapsedMilliseconds;

            uint sectionOf(int index)
            {
                if (_detail.Toc.Length > 0) return _detail.Toc[Math.Clamp(index, 0, _detail.Toc.Length - 1)].Section;
                return (uint)Math.Clamp(index, 0, Math.Max(0, _detail.Sections.Length - 1));
            }
            string? anchorOf(int index)
            {
                if (_detail.Toc.Length == 0) return null;
                var item = _detail.Toc[Math.Clamp(index, 0, _detail.Toc.Length - 1)];
                return string.IsNullOrEmpty(item.Anchor) ? null : item.Anchor;
            }

            int midIdx = FindTocIndex(wantAnchor: false, preferSection: (uint)(_detail.Sections.Length / 4));
            int sameAnchorIdx = FindTocIndex(wantAnchor: true, preferSection: 0, sameSectionAs: 0);
            int farIdx = FindTocIndex(wantAnchor: false, preferSection: (uint)Math.Max(0, _detail.Sections.Length - 1));
            int farAnchorIdx = FindTocIndex(wantAnchor: true, preferSection: (uint)(_detail.Sections.Length / 2));

            // Start from section 0.
            if (_currentSection != 0)
            {
                await MeasuredJumpAsync("reset-to-start", 0, null);
                await Task.Delay(400);
            }

            samples.Add(await MeasuredJumpAsync("near-chapter", sectionOf(midIdx), null));
            await Task.Delay(800); // allow neighbor preload to start

            if (sameAnchorIdx >= 0)
            {
                // Jump to that chapter first if needed, then the named anchor.
                uint aSec = sectionOf(sameAnchorIdx);
                string? a = anchorOf(sameAnchorIdx);
                if (aSec != _currentSection)
                {
                    samples.Add(await MeasuredJumpAsync("to-anchor-chapter", aSec, null));
                    await Task.Delay(400);
                }
                samples.Add(await MeasuredJumpAsync("same-chapter-anchor", aSec, a));
            }

            samples.Add(await MeasuredJumpAsync("far-chapter", sectionOf(farIdx), null));
            await Task.Delay(400);

            if (farAnchorIdx >= 0 && !string.IsNullOrEmpty(anchorOf(farAnchorIdx)))
            {
                samples.Add(await MeasuredJumpAsync("far-chapter-with-anchor", sectionOf(farAnchorIdx), anchorOf(farAnchorIdx)));
                await Task.Delay(400);
            }

            // Adjacent jump (may hit a preloaded neighbor) vs another cold far jump.
            uint cur = _currentSection;
            uint? next = _library.NextSection(_bookId, cur) ?? _library.PreviousSection(_bookId, cur);
            if (next is uint n)
            {
                await Task.Delay(1200); // wait for PreloadNeighbors
                samples.Add(await MeasuredJumpAsync("adjacent-maybe-preloaded", n, null));
            }

            // Repeat far jump in scrolled mode.
            _settings = _settings with { Mode = LayoutMode.Scrolled };
            await PushSettingsToReaderAsync(save: false);
            await Task.Delay(600);
            // go back to start then far
            await MeasuredJumpAsync("scrolled-reset", 0, null);
            await Task.Delay(600);
            samples.Add(await MeasuredJumpAsync("scrolled-far-chapter", sectionOf(farIdx), null));
            if (sameAnchorIdx >= 0 && !string.IsNullOrEmpty(anchorOf(sameAnchorIdx)))
            {
                uint aSec = sectionOf(sameAnchorIdx);
                samples.Add(await MeasuredJumpAsync("scrolled-same-chapter-anchor", aSec, anchorOf(sameAnchorIdx)));
            }
        }
        catch (Exception ex)
        {
            report["error"] = ex.ToString();
        }

        report["samples"] = samples;
        report["measuredAt"] = DateTimeOffset.Now.ToString("o");
        var opts = new JsonSerializerOptions { WriteIndented = true };
        Directory.CreateDirectory(Path.GetDirectoryName(outputPath)!);
        await File.WriteAllTextAsync(outputPath, JsonSerializer.Serialize(report, opts));
    }

    private int FindTocIndex(bool wantAnchor, uint preferSection, uint? sameSectionAs = null)
    {
        if (_detail.Toc.Length == 0)
            return wantAnchor ? -1 : (int)preferSection;
        int best = -1;
        int bestDist = int.MaxValue;
        for (int i = 0; i < _detail.Toc.Length; i++)
        {
            var it = _detail.Toc[i];
            bool hasAnchor = !string.IsNullOrEmpty(it.Anchor);
            if (wantAnchor != hasAnchor) continue;
            if (sameSectionAs is uint sec && it.Section != sec && i != 0) { /* allow later */ }
            int dist = Math.Abs((int)it.Section - (int)preferSection);
            if (sameSectionAs is uint only && it.Section != only) continue;
            if (dist < bestDist)
            {
                bestDist = dist;
                best = i;
            }
        }
        return best;
    }

    private async Task WaitUntilPagerReadyAsync(int timeoutMs)
    {
        var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < deadline)
        {
            if (_pager.IsInitialized && _pager.CurrentIsReady) return;
            await Task.Delay(50);
        }
        throw new TimeoutException("reader pager did not become ready");
    }

    private async Task<TocJumpSample> MeasuredJumpAsync(string label, uint section, string? anchor)
    {
        var sample = new TocJumpSample
        {
            Label = label,
            Mode = _settings.Mode == LayoutMode.Scrolled ? "scrolled" : "paginated",
            FromSection = _currentSection,
            ToSection = section,
            Anchor = anchor,
            CrossChapter = section != _currentSection,
        };
        _tocProbe = sample;
        _tocProbeWatch = new Stopwatch();
        try
        {
            await JumpToTocAsync(section, anchor);
            var landed = _tocProbeLanded;
            var decorated = _tocProbeDecorated;
            if (landed is not null)
            {
                using var cts = new CancellationTokenSource(20_000);
                await landed.Task.WaitAsync(cts.Token);
            }
            if (decorated is not null)
            {
                try
                {
                    using var cts = new CancellationTokenSource(10_000);
                    await decorated.Task.WaitAsync(cts.Token);
                }
                catch (OperationCanceledException)
                {
                    // Decorate can lag; landing is the user-facing metric.
                }
            }
        }
        catch (Exception ex)
        {
            sample.Error = ex.Message;
        }
        return sample;
    }
}
#endif
