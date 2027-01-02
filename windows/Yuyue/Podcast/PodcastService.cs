using System.Net.Http;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Text.Json;
using Windows.Media.Core;
using Windows.Media.SpeechSynthesis;
using Windows.Storage;
using Windows.Storage.Streams;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Podcast;

public sealed record PodcastSearchHitDto(
    string Id,
    string Title,
    string Author,
    string FeedUrl,
    string? ArtworkUrl,
    string? Genre);

/// <summary>
/// 1:1 implementation of macOS <c>PodcastHub.swift</c> network, import, audio slicing, transcription &amp; Studio pipeline:
/// - Rust <see cref="YuyueCoreMethods.ParsePodcastRss"/> + Podcasting 2.0 <c>&lt;podcast:transcript&gt;</c> auto-fetch
/// - Single-episode webpage extraction (Xiaoyuzhou / Apple Podcasts / Substack)
/// - OPML batch import
/// - Apple iTunes public Podcast Directory search &amp; live top-charts discovery
/// - Local micro-clip audio slicing (<c>PodcastClipsDir</c>) and on-device Whisper/SAPI transcription
/// - Private Studio generation with spoiler-lock, voice style (solo/duo/English), and usage ledger tracking.
/// </summary>
public sealed class PodcastService
{
    private static readonly HttpClient Http = new() { Timeout = System.TimeSpan.FromSeconds(25) };
    private static readonly HttpClient DownloadHttp = new() { Timeout = System.TimeSpan.FromMinutes(10) };

    private readonly LibraryService _library;
    private readonly object _clipThoughtsLock = new();
    private Dictionary<string, string>? _clipThoughtsCache;
    private IReadOnlyList<PodcastSearchHitDto>? _topChartsCache;

    public PodcastService(LibraryService library)
    {
        _library = library;
        if (!Http.DefaultRequestHeaders.UserAgent.Any())
            Http.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) Yuyue/0.1");
        if (!DownloadHttp.DefaultRequestHeaders.UserAgent.Any())
            DownloadHttp.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) Yuyue/0.1");
    }

    public string CacheDir => Path.Combine(_library.DataDir, "podcast_hub", "cache");
    public string LegacyCacheDir => Path.Combine(_library.DataDir, "podcast-cache");
    private static readonly string[] KnownAudioExts = [".mp3", ".m4a", ".wav", ".ogg", ".opus", ".flac", ".aac"];
    private string ClipThoughtsPath => Path.Combine(_library.DataDir, "podcast-clip-thoughts.json");

    public sealed record DownloadedPodcastEpisode(
        PodcastIssue Issue,
        string? AudioPath,
        long Bytes,
        bool HasTranscript,
        bool IsCachedCopy,
        bool HasRemoteAudio)
    {
        public bool HasAudio => !string.IsNullOrEmpty(AudioPath);
    }

    public string? GetDownloadedAudioPath(PodcastIssue issue)
    {
        if (!string.IsNullOrWhiteSpace(issue.LocalAudioPath) && File.Exists(issue.LocalAudioPath))
            return issue.LocalAudioPath;

        return FindCachedAudioFile(issue.Id);
    }

    public string? FindCachedAudioFile(string issueId)
    {
        if (string.IsNullOrWhiteSpace(issueId)) return null;
        foreach (string dir in new[] { CacheDir, LegacyCacheDir })
        {
            if (!Directory.Exists(dir)) continue;
            foreach (string ext in KnownAudioExts)
            {
                string cand = Path.Combine(dir, issueId + ext);
                if (File.Exists(cand) && new FileInfo(cand).Length > 1024)
                    return cand;
            }
        }
        return null;
    }

    public bool IsAudioDownloaded(PodcastIssue issue) => GetDownloadedAudioPath(issue) is not null;

    public bool HasCachedAudioCopy(string issueId) => FindCachedAudioFile(issueId) is not null;

    public bool RemoveDownloadedAudio(string issueId)
    {
        if (string.IsNullOrWhiteSpace(issueId)) return false;
        bool removed = false;
        foreach (string dir in new[] { CacheDir, LegacyCacheDir })
        {
            if (!Directory.Exists(dir)) continue;
            foreach (string ext in KnownAudioExts)
            {
                string cand = Path.Combine(dir, issueId + ext);
                if (File.Exists(cand))
                {
                    try { File.Delete(cand); removed = true; } catch { }
                }
            }
            string partPrefix = issueId + ".";
            try
            {
                foreach (string f in Directory.EnumerateFiles(dir, partPrefix + "*.part"))
                {
                    try { File.Delete(f); } catch { }
                }
            }
            catch { }
        }
        return removed;
    }

    public async Task<string> DownloadEpisodeAudioAsync(
        PodcastIssue issue,
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        if (GetDownloadedAudioPath(issue) is { } existing)
        {
            progress?.Report(1.0);
            return existing;
        }
        if (string.IsNullOrWhiteSpace(issue.AudioUrl))
            throw new UserFacingException("该单集没有可下载的音频链接");

        Directory.CreateDirectory(CacheDir);
        string ext = GuessAudioExtension(issue.AudioUrl);
        string cachedPath = Path.Combine(CacheDir, $"{issue.Id}{ext}");
        string tmp = cachedPath + $".{Guid.NewGuid():N}.part";
        try
        {
            using var resp = await DownloadHttp.GetAsync(issue.AudioUrl, HttpCompletionOption.ResponseHeadersRead, ct);
            resp.EnsureSuccessStatusCode();
            long? totalBytes = resp.Content.Headers.ContentLength;
            await using (var src = await resp.Content.ReadAsStreamAsync(ct))
            await using (var dst = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                byte[] buf = new byte[64 * 1024];
                long copied = 0;
                int n;
                while ((n = await src.ReadAsync(buf, ct)) > 0)
                {
                    await dst.WriteAsync(buf.AsMemory(0, n), ct);
                    copied += n;
                    if (totalBytes is > 0)
                        progress?.Report(Math.Clamp((double)copied / totalBytes.Value, 0.0, 1.0));
                }
            }
            if (File.Exists(cachedPath)) File.Delete(cachedPath);
            File.Move(tmp, cachedPath);
            progress?.Report(1.0);
            return cachedPath;
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            throw;
        }
    }

    public IReadOnlyList<DownloadedPodcastEpisode> ListDownloadedEpisodes()
    {
        var list = new List<DownloadedPodcastEpisode>();
        foreach (var issue in GetIssues())
        {
            string? path = GetDownloadedAudioPath(issue);
            bool hasAudio = !string.IsNullOrEmpty(path) && File.Exists(path);
            bool hasTranscript = false;
            try { hasTranscript = _library.Core.PodcastTranscript(issue.Id).Length > 0; } catch { }
            if (!hasAudio && !hasTranscript) continue;

            long size = 0;
            bool isCached = false;
            if (hasAudio && path is not null)
            {
                try { size = new FileInfo(path).Length; } catch { }
                isCached = path.StartsWith(CacheDir, StringComparison.OrdinalIgnoreCase)
                    || path.StartsWith(LegacyCacheDir, StringComparison.OrdinalIgnoreCase);
            }
            bool hasRemoteAudio = !string.IsNullOrWhiteSpace(issue.AudioUrl);
            list.Add(new DownloadedPodcastEpisode(
                issue,
                hasAudio ? path : null,
                size,
                hasTranscript,
                isCached,
                hasRemoteAudio));
        }
        return list
            .OrderByDescending(x => x.HasAudio)
            .ThenByDescending(x => x.Bytes)
            .ThenByDescending(x => x.Issue.AddedAt)
            .ToArray();
    }

    public string ResolveAudioExtension(PodcastIssue issue)
    {
        if (GetDownloadedAudioPath(issue) is { } local)
        {
            string ext = Path.GetExtension(local).ToLowerInvariant();
            if (!string.IsNullOrWhiteSpace(ext)) return ext;
        }
        return GuessAudioExtension(issue.AudioUrl);
    }

    public string ExportEpisodeLrc(
        string issueId,
        bool includeSpeaker = true,
        bool includeTranslation = true,
        bool enhanced = false) =>
        _library.Core.PodcastExportLrc(issueId, includeSpeaker, includeTranslation, enhanced);

    public async Task<(string? AudioPath, string? LrcPath)> ExportEpisodeToFolderAsync(
        PodcastIssue issue,
        string folder,
        bool exportAudio,
        bool exportLrc,
        bool includeSpeaker = true,
        bool includeTranslation = true,
        bool enhanced = false,
        IProgress<double>? downloadProgress = null,
        CancellationToken ct = default)
    {
        Directory.CreateDirectory(folder);
        string baseName = ChapterAudioExporter.SanitizeFileName(issue.Title, issue.Id);
        string? outAudio = null;
        string? outLrc = null;

        if (exportAudio)
        {
            string localSrc = GetDownloadedAudioPath(issue) ?? await DownloadEpisodeAudioAsync(issue, downloadProgress, ct);
            string ext = Path.GetExtension(localSrc);
            if (string.IsNullOrWhiteSpace(ext)) ext = ".mp3";
            outAudio = Path.Combine(folder, baseName + ext);
            await Task.Run(() => File.Copy(localSrc, outAudio, overwrite: true), ct);
        }

        if (exportLrc)
        {
            string lrc = await Task.Run(() => ExportEpisodeLrc(issue.Id, includeSpeaker, includeTranslation, enhanced), ct);
            outLrc = Path.Combine(folder, baseName + ".lrc");
            await File.WriteAllTextAsync(outLrc, lrc, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false), ct);
        }

        return (outAudio, outLrc);
    }

    private static string GuessAudioExtension(string? audioUrl)
    {
        if (!string.IsNullOrWhiteSpace(audioUrl))
        {
            string urlPath = audioUrl.Split('?')[0];
            string cand = Path.GetExtension(urlPath).ToLowerInvariant();
            if (KnownAudioExts.Contains(cand, StringComparer.OrdinalIgnoreCase))
                return cand;
        }
        return ".mp3";
    }

    /// <summary>
    /// Returns the non-destructively edited clip thought if present, falling back to <see cref="PodcastClip.Thought"/>.
    /// Avoids destructive <c>PodcastDeleteClip</c> + <c>PodcastAddClip</c> cycles so clip IDs, timestamps, and audio slices stay intact.
    /// </summary>
    public string GetClipThought(PodcastClip clip)
    {
        lock (_clipThoughtsLock)
        {
            EnsureClipThoughtsLoadedLocked();
            if (_clipThoughtsCache!.TryGetValue(clip.Id, out var note))
                return note;
            return clip.Thought ?? "";
        }
    }

    public void SetClipThought(string clipId, string? thought)
    {
        if (string.IsNullOrWhiteSpace(clipId)) return;
        string normalized = string.IsNullOrWhiteSpace(thought) ? "" : thought.Trim();
        lock (_clipThoughtsLock)
        {
            EnsureClipThoughtsLoadedLocked();
            if (_clipThoughtsCache!.TryGetValue(clipId, out var prev) && prev == normalized)
                return;
            _clipThoughtsCache[clipId] = normalized;
            SaveClipThoughtsLocked();
        }
    }

    private void EnsureClipThoughtsLoadedLocked()
    {
        if (_clipThoughtsCache is not null) return;
        _clipThoughtsCache = new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            if (File.Exists(ClipThoughtsPath))
            {
                string raw = File.ReadAllText(ClipThoughtsPath, Encoding.UTF8);
                var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(raw);
                if (parsed is not null)
                {
                    foreach (var kv in parsed)
                        _clipThoughtsCache[kv.Key] = kv.Value ?? "";
                }
            }
        }
        catch { }
    }

    private void SaveClipThoughtsLocked()
    {
        if (_clipThoughtsCache is null) return;
        try
        {
            Directory.CreateDirectory(_library.DataDir);
            string tmp = ClipThoughtsPath + ".tmp";
            string json = JsonSerializer.Serialize(_clipThoughtsCache);
            File.WriteAllText(tmp, json, Encoding.UTF8);
            File.Move(tmp, ClipThoughtsPath, overwrite: true);
        }
        catch { }
    }

    public IReadOnlyList<PodcastChannel> GetChannels()
    {
        try { return _library.Core.PodcastChannels(); }
        catch { return []; }
    }

    public PodcastUnsubscribeImpact GetUnsubscribeImpact(string channelId)
    {
        try { return _library.Core.PodcastUnsubscribeImpact(channelId); }
        catch { return new PodcastUnsubscribeImpact(0u, 0u, 0u, 0u); }
    }

    public PodcastUnsubscribeReceipt UnsubscribeChannel(string channelId, bool keepSaved) =>
        _library.Core.PodcastUnsubscribeChannel(channelId, keepSaved);

    public void RestoreChannel(string channelId, string[] removedIssueIds) =>
        _library.Core.PodcastRestoreChannel(channelId, removedIssueIds);

    public IReadOnlyList<PodcastIssue> GetIssues(PodcastPlacement? placement = null)
    {
        try { return _library.Core.PodcastIssues(placement); }
        catch { return []; }
    }

    /// <summary>
    /// Searches Apple's public iTunes Podcast Directory (zero self-hosted backend, 1:1 <c>PodcastHub.searchITunes</c>).
    /// </summary>
    public async Task<IReadOnlyList<PodcastSearchHitDto>> SearchItunesAsync(string query)
    {
        string q = query.Trim();
        if (string.IsNullOrEmpty(q)) return [];

        bool hasCjk = q.Any(ch => ch >= 0x4E00 && ch <= 0x9FFF);
        string[] urls = hasCjk
            ? [
                $"https://itunes.apple.com/search?media=podcast&entity=podcast&country=CN&limit=14&term={Uri.EscapeDataString(q)}",
                $"https://itunes.apple.com/search?media=podcast&entity=podcast&limit=14&term={Uri.EscapeDataString(q)}",
            ]
            : [
                $"https://itunes.apple.com/search?media=podcast&entity=podcast&limit=14&term={Uri.EscapeDataString(q)}",
            ];

        var results = new List<PodcastSearchHitDto>();
        var seenFeeds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var apiUrl in urls)
        {
            try
            {
                string json = await Http.GetStringAsync(apiUrl);
                using var doc = JsonDocument.Parse(json);
                if (!doc.RootElement.TryGetProperty("results", out var arr) || arr.ValueKind != JsonValueKind.Array)
                    continue;

                foreach (var el in arr.EnumerateArray())
                {
                    string? feedUrl = el.TryGetProperty("feedUrl", out var fu) ? fu.GetString() : null;
                    if (string.IsNullOrWhiteSpace(feedUrl) || !seenFeeds.Add(feedUrl)) continue;

                    string id = el.TryGetProperty("collectionId", out var cid) ? cid.ToString() : feedUrl;
                    string title = (el.TryGetProperty("collectionName", out var cn) ? cn.GetString() : null) ?? "播客节目";
                    string author = (el.TryGetProperty("artistName", out var an) ? an.GetString() : null) ?? "";
                    string? art = (el.TryGetProperty("artworkUrl600", out var a6) ? a6.GetString() : null)
                        ?? (el.TryGetProperty("artworkUrl100", out var a1) ? a1.GetString() : null);
                    string? genre = el.TryGetProperty("primaryGenreName", out var gn) ? gn.GetString() : null;

                    results.Add(new PodcastSearchHitDto(id, title, author, feedUrl, art, genre));
                }

                if (results.Count >= 6) break;
            }
            catch { }
        }

        return results;
    }

    /// <summary>
    /// Live Apple Podcasts public top charts (CN + fallback curated picks) so discovery &amp; Add-Podcast sheet stay fresh.
    /// </summary>
    public async Task<IReadOnlyList<PodcastSearchHitDto>> FetchItunesTopChartsAsync()
    {
        if (_topChartsCache is { Count: > 0 }) return _topChartsCache;

        var fallback = new PodcastSearchHitDto[]
        {
            new("storyfm", "故事FM", "爱哲", "https://storyfm.cn/feed/episodes/", null, "社会与文化"),
            new("leftright", "忽左忽右", "JustPod", "https://feeds.fireside.fm/left-right/rss", null, "历史与文化"),
            new("lex", "Lex Fridman Podcast", "Lex Fridman", "https://lexfridman.com/feed/podcast/", null, "科技与哲学"),
            new("huberman", "Huberman Lab", "Andrew Huberman", "https://feeds.megaphone.fm/hubermanlab", null, "健康与科学"),
            new("dwarkesh", "Dwarkesh Podcast", "Dwarkesh Patel", "https://apple.dwarkesh-patel.com/feed.xml", null, "深度访谈"),
        };

        try
        {
            string chartJson = await Http.GetStringAsync("https://rss.applemarketingtools.com/api/v2/cn/podcasts/top/10/podcasts.json");
            using var doc = JsonDocument.Parse(chartJson);
            if (doc.RootElement.TryGetProperty("feed", out var feedEl)
                && feedEl.TryGetProperty("results", out var resArr)
                && resArr.ValueKind == JsonValueKind.Array)
            {
                var ids = new List<string>();
                foreach (var item in resArr.EnumerateArray())
                {
                    if (item.TryGetProperty("id", out var idEl) && idEl.GetString() is { Length: > 0 } id)
                        ids.Add(id);
                }

                if (ids.Count > 0)
                {
                    string lookupJson = await Http.GetStringAsync($"https://itunes.apple.com/lookup?id={string.Join(",", ids.Take(10))}&country=CN");
                    using var ldoc = JsonDocument.Parse(lookupJson);
                    var resolved = new List<PodcastSearchHitDto>();
                    var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    if (ldoc.RootElement.TryGetProperty("results", out var larr) && larr.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in larr.EnumerateArray())
                        {
                            string? feedUrl = el.TryGetProperty("feedUrl", out var fu) ? fu.GetString() : null;
                            if (string.IsNullOrWhiteSpace(feedUrl) || !seen.Add(feedUrl)) continue;
                            string id = el.TryGetProperty("collectionId", out var cid) ? cid.ToString() : feedUrl;
                            string title = (el.TryGetProperty("collectionName", out var cn) ? cn.GetString() : null) ?? "播客节目";
                            string author = (el.TryGetProperty("artistName", out var an) ? an.GetString() : null) ?? "";
                            string? art = (el.TryGetProperty("artworkUrl600", out var a6) ? a6.GetString() : null)
                                ?? (el.TryGetProperty("artworkUrl100", out var a1) ? a1.GetString() : null);
                            string? genre = el.TryGetProperty("primaryGenreName", out var gn) ? gn.GetString() : null;
                            resolved.Add(new PodcastSearchHitDto(id, title, author, feedUrl, art, genre));
                        }
                    }
                    if (resolved.Count >= 3)
                    {
                        _topChartsCache = resolved;
                        return resolved;
                    }
                }
            }
        }
        catch { }

        return fallback;
    }

    /// <summary>
    /// Subscribes to an RSS/Atom feed, or extracts a single episode from a webpage / direct audio URL (1:1 <c>PodcastHub.subscribeRSS</c>).
    /// </summary>
    public async Task<(PodcastChannel? Channel, PodcastIssue? SingleIssue)> AddUrlOrFeedAsync(string rawUrl, bool putLatestOnDesk = true, bool isRefresh = false)
    {
        string url = rawUrl.Trim();
        if (!url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) &&
            !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            url = "https://" + url;
        }

        string lowerPath = url.Split('?')[0].ToLowerInvariant();
        if (lowerPath.EndsWith(".mp3") || lowerPath.EndsWith(".m4a") || lowerPath.EndsWith(".ogg") || lowerPath.EndsWith(".opus") || lowerPath.EndsWith(".wav"))
        {
            string fileName = Uri.UnescapeDataString(Path.GetFileNameWithoutExtension(lowerPath));
            if (string.IsNullOrWhiteSpace(fileName)) fileName = "外部音频单集";
            var single = await Task.Run(() => _library.Core.PodcastImportSingleIssue(
                fileName, "单集直听", "从音频直链放入收听台", "", url, null, null, 900, "auto", PodcastSourceKind.SingleImport));
            if (!isRefresh) _library.Analytics.TrackAudioFeatureUsed("podcast_added");
            return (null, single);
        }

        using var resp = await Http.GetAsync(url);
        resp.EnsureSuccessStatusCode();
        string body = await resp.Content.ReadAsStringAsync();
        string contentType = resp.Content.Headers.ContentType?.MediaType?.ToLowerInvariant() ?? "";

        bool looksXml = body.TrimStart().StartsWith("<?xml", StringComparison.OrdinalIgnoreCase)
            || body.Contains("<rss", StringComparison.OrdinalIgnoreCase)
            || body.Contains("<feed", StringComparison.OrdinalIgnoreCase)
            || contentType.Contains("xml")
            || contentType.Contains("rss");

        if (looksXml)
        {
            try
            {
                var parsed = await Task.Run(() => YuyueCoreMethods.ParsePodcastRss(body));
                var channel = await Task.Run(() => _library.Core.PodcastUpsertChannelFromFeed(url, parsed, putLatestOnDesk));
                _ = PrefetchPodcast20TranscriptsAsync(channel.Id, parsed);
                if (!isRefresh) _library.Analytics.TrackAudioFeatureUsed("podcast_added");
                return (channel, null);
            }
            catch when (!contentType.Contains("xml"))
            {
                // Fall through to webpage parser if HTML disguised with XML doctype
            }
        }

        // Try single-episode webpage extraction (Xiaoyuzhou, Apple Podcasts, Substack, etc.)
        var webEp = await Task.Run(() => YuyueCoreMethods.ParseEpisodeWebpage(body, url));
        if (!string.IsNullOrWhiteSpace(webEp.AudioUrl))
        {
            var single = await Task.Run(() => _library.Core.PodcastImportSingleIssue(
                string.IsNullOrWhiteSpace(webEp.Title) ? "网页单集" : webEp.Title,
                string.IsNullOrWhiteSpace(webEp.ShowTitle) ? "单集直达" : webEp.ShowTitle,
                webEp.Summary ?? "",
                webEp.Summary ?? "",
                webEp.AudioUrl,
                null,
                webEp.ArtworkUrl,
                webEp.DurationSec > 0 ? webEp.DurationSec : 1200u,
                "auto",
                PodcastSourceKind.SingleImport));
            if (!isRefresh) _library.Analytics.TrackAudioFeatureUsed("podcast_added");
            return (null, single);
        }

        if (!string.IsNullOrWhiteSpace(webEp.RssUrl) && !string.Equals(webEp.RssUrl, url, StringComparison.OrdinalIgnoreCase))
        {
            return await AddUrlOrFeedAsync(webEp.RssUrl, putLatestOnDesk, isRefresh);
        }

        // Final attempt as RSS so Rust gives a clear parse error
        var rssParsed = await Task.Run(() => YuyueCoreMethods.ParsePodcastRss(body));
        var ch = await Task.Run(() => _library.Core.PodcastUpsertChannelFromFeed(url, rssParsed, putLatestOnDesk));
        _ = PrefetchPodcast20TranscriptsAsync(ch.Id, rssParsed);
        if (!isRefresh) _library.Analytics.TrackAudioFeatureUsed("podcast_added");
        return (ch, null);
    }

    public async Task<PodcastChannel> SubscribeRssAsync(string feedUrl)
    {
        var (ch, iss) = await AddUrlOrFeedAsync(feedUrl, putLatestOnDesk: true);
        if (ch is not null) return ch;
        if (iss is not null)
        {
            return new PodcastChannel(
                Id: iss.ChannelId ?? iss.Id,
                FeedUrl: feedUrl,
                Title: iss.ShowTitle,
                Author: "",
                Summary: iss.Summary,
                Language: iss.Language,
                ArtworkUrl: iss.ArtworkUrl,
                AddedAt: iss.AddedAt,
                RefreshedAt: iss.AddedAt);
        }
        throw new UserFacingException("未能识别该链接中的播客订阅或音频单集");
    }

    public async Task<(int Added, bool Exhausted)> LoadMoreEpisodesAsync(PodcastChannel channel)
    {
        using var resp = await Http.GetAsync(channel.FeedUrl);
        resp.EnsureSuccessStatusCode();
        string body = await resp.Content.ReadAsStringAsync();
        var parsed = await Task.Run(() => YuyueCoreMethods.ParsePodcastRss(body));

        var existing = GetIssues().Where(i => i.ChannelId == channel.Id).ToArray();
        var existingAudio = existing
            .Where(i => !string.IsNullOrWhiteSpace(i.AudioUrl))
            .Select(i => i.AudioUrl!)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var existingTitles = existing
            .Select(i => i.Title)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        int lastIdx = -1;
        for (int i = 0; i < parsed.Episodes.Length; i++)
        {
            var ep = parsed.Episodes[i];
            if (existingAudio.Contains(ep.AudioUrl) || existingTitles.Contains(ep.Title))
                lastIdx = i;
        }

        var remaining = parsed.Episodes.Skip(lastIdx + 1).ToArray();
        var batch = remaining.Take(20).ToArray();
        if (batch.Length == 0)
            return (0, true);

        int beforeCount = GetIssues().Count;
        var batchFeed = new ParsedPodcastFeed(
            parsed.Title,
            parsed.Author,
            parsed.Summary,
            parsed.Language,
            parsed.Link,
            parsed.ArtworkUrl,
            batch);
        await Task.Run(() => _library.Core.PodcastUpsertChannelFromFeed(channel.FeedUrl, batchFeed, false));
        int afterCount = GetIssues().Count;
        int added = Math.Max(0, afterCount - beforeCount);
        bool exhausted = remaining.Length <= batch.Length || added == 0;
        return (added, exhausted);
    }

    /// <summary>
    /// Automatically downloads Podcasting 2.0 <c>&lt;podcast:transcript&gt;</c> (SRT / VTT / JSON) for newly imported episodes.
    /// </summary>
    private async Task PrefetchPodcast20TranscriptsAsync(string channelId, ParsedPodcastFeed feed)
    {
        try
        {
            var storedIssues = GetIssues().Where(i => i.ChannelId == channelId).ToArray();
            foreach (var ep in feed.Episodes.Where(e => e.Transcripts.Length > 0).Take(4))
            {
                var match = storedIssues.FirstOrDefault(i =>
                    (!string.IsNullOrEmpty(ep.AudioUrl) && i.AudioUrl == ep.AudioUrl) ||
                    string.Equals(i.Title, ep.Title, StringComparison.OrdinalIgnoreCase));
                if (match is null) continue;
                if (_library.Core.PodcastTranscript(match.Id).Length > 0) continue;

                var link = ep.Transcripts
                    .OrderBy(t => t.MimeType.Contains("json", StringComparison.OrdinalIgnoreCase) ? 0 :
                                  t.MimeType.Contains("vtt", StringComparison.OrdinalIgnoreCase) ? 1 :
                                  t.MimeType.Contains("srt", StringComparison.OrdinalIgnoreCase) ? 2 :
                                  t.MimeType.Contains("lrc", StringComparison.OrdinalIgnoreCase) ? 3 : 4)
                    .First();

                try
                {
                    byte[] rawBytes = await Http.GetByteArrayAsync(link.Url);
                    string hint = string.IsNullOrWhiteSpace(link.MimeType) ? link.Url : link.MimeType;
                    await Task.Run(() => _library.Core.PodcastImportSubtitleBytes(match.Id, rawBytes, hint));
                }
                catch { }
            }
        }
        catch { }
    }

    /// <summary>
    /// Fetches a remote Podcasting 2.0 transcript URL on demand and persists it (with word timings) into Core.
    /// </summary>
    public async Task<int> FetchRemoteTranscriptAsync(string issueId, string url, string? mime = null, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(url)) return 0;
        byte[] rawBytes = await Http.GetByteArrayAsync(url, ct);
        string hint = string.IsNullOrWhiteSpace(mime) ? url : mime;
        uint count = await Task.Run(() => _library.Core.PodcastImportSubtitleBytes(issueId, rawBytes, hint), ct);
        return (int)count;
    }

    /// <summary>
    /// Imports an external subtitle file (<c>.srt</c> / <c>.vtt</c> / <c>.lrc</c> / <c>.json</c>) for an episode,
    /// auto-detecting text encoding (UTF-8 / UTF-16 / GBK / Big5) and populating word-level timings in Core.
    /// </summary>
    public async Task<int> ImportSubtitleFileAsync(string issueId, string filePath, CancellationToken ct = default)
    {
        byte[] bytes = await File.ReadAllBytesAsync(filePath, ct);
        string hint = Path.GetFileName(filePath);
        uint count = await Task.Run(() => _library.Core.PodcastImportSubtitleBytes(issueId, bytes, hint), ct);
        if (count == 0)
            throw new UserFacingException("未在字幕文件中解析出带时间轴的字幕（支持 .srt / .vtt / .lrc / .json）。");
        return (int)count;
    }

    public async Task<int> ImportOpmlAsync(string filePath)
    {
        string xml = await File.ReadAllTextAsync(filePath);
        var feeds = await Task.Run(() => YuyueCoreMethods.ParsePodcastOpml(xml));
        if (feeds.Length == 0) return 0;

        int importedCount = 0;
        using var gate = new SemaphoreSlim(4, 4);
        var tasks = feeds.Take(30).Select(async f =>
        {
            if (string.IsNullOrWhiteSpace(f.XmlUrl)) return;
            await gate.WaitAsync();
            try
            {
                var (ch, _) = await AddUrlOrFeedAsync(f.XmlUrl, putLatestOnDesk: false, isRefresh: true);
                if (ch is not null) Interlocked.Increment(ref importedCount);
            }
            catch { }
            finally { gate.Release(); }
        });
        await Task.WhenAll(tasks);
        if (importedCount > 0) _library.Analytics.TrackAudioFeatureUsed("podcast_added");
        return importedCount;
    }

    public async Task<PodcastIssue> ImportLocalAudioAsync(string filePath)
    {
        uint durSec = 600;
        string title = Path.GetFileNameWithoutExtension(filePath);
        string author = "本地音频";
        try
        {
            var sf = await StorageFile.GetFileFromPathAsync(filePath);
            var music = await sf.Properties.GetMusicPropertiesAsync();
            if (music.Duration.TotalSeconds > 1) durSec = (uint)Math.Round(music.Duration.TotalSeconds);
            if (!string.IsNullOrWhiteSpace(music.Title)) title = music.Title.Trim();
            if (!string.IsNullOrWhiteSpace(music.Artist)) author = music.Artist.Trim();
            if (durSec == 600)
            {
                using var ms = MediaSource.CreateFromStorageFile(sf);
                await ms.OpenAsync();
                if (ms.Duration is { } d && d.TotalSeconds > 1) durSec = (uint)Math.Round(d.TotalSeconds);
            }
        }
        catch { }

        string storedPath = filePath;
        try
        {
            string localDir = Path.Combine(_library.DataDir, "podcasts", "local");
            Directory.CreateDirectory(localDir);
            string fullSrc = Path.GetFullPath(filePath);
            string fullLocalDir = Path.GetFullPath(localDir);
            if (!fullSrc.StartsWith(fullLocalDir + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            {
                string ext = Path.GetExtension(filePath);
                if (string.IsNullOrWhiteSpace(ext)) ext = ".mp3";
                string rawBase = Path.GetFileNameWithoutExtension(filePath);
                var invalid = Path.GetInvalidFileNameChars();
                string safeBase = new string(rawBase.Select(ch => invalid.Contains(ch) ? '_' : ch).ToArray()).Trim();
                if (string.IsNullOrWhiteSpace(safeBase)) safeBase = "audio";
                if (safeBase.Length > 48) safeBase = safeBase[..48];
                string dst = Path.Combine(localDir, $"{safeBase}-{Guid.NewGuid().ToString("N")[..8]}{ext}");
                await Task.Run(() => File.Copy(fullSrc, dst, overwrite: true));
                if (File.Exists(dst)) storedPath = dst;
            }
        }
        catch { }

        var issue = await Task.Run(() => _library.Core.PodcastImportSingleIssue(
            title, author, "从本机音频文件直接放入收听台", "", null, storedPath, null, durSec, "auto", PodcastSourceKind.LocalAudio));
        // Auto-attach a same-stem sidecar subtitle (.srt / .vtt / .lrc / .json) next to the imported audio file.
        try
        {
            string? srcDir = Path.GetDirectoryName(filePath);
            string stem = Path.GetFileNameWithoutExtension(filePath);
            if (!string.IsNullOrWhiteSpace(srcDir) && !string.IsNullOrWhiteSpace(stem))
            {
                string[] exts = [".srt", ".vtt", ".lrc", ".json"];
                foreach (string ext in exts)
                {
                    string sidecar = Path.Combine(srcDir, stem + ext);
                    if (!File.Exists(sidecar)) continue;
                    byte[] bytes = await File.ReadAllBytesAsync(sidecar);
                    uint imported = await Task.Run(() => _library.Core.PodcastImportSubtitleBytes(issue.Id, bytes, Path.GetFileName(sidecar)));
                    if (imported > 0)
                    {
                        try { issue = _library.Core.PodcastIssue(issue.Id); } catch { }
                        break;
                    }
                }
            }
        }
        catch { }
        _library.Analytics.TrackAudioFeatureUsed("podcast_added");
        return issue;
    }

    /// <summary>
    /// Ensures a local copy of an issue's audio file exists (either its <see cref="PodcastIssue.LocalAudioPath"/>
    /// or cached in <see cref="CacheDir"/>) for clip slicing and on-device transcription.
    /// </summary>
    public async Task<string?> EnsureLocalAudioPathAsync(PodcastIssue issue, bool downloadIfRemote, CancellationToken ct)
    {
        if (GetDownloadedAudioPath(issue) is { } existing)
            return existing;

        if (!downloadIfRemote || string.IsNullOrWhiteSpace(issue.AudioUrl)) return null;
        return await DownloadEpisodeAudioAsync(issue, null, ct);
    }

    /// <summary>
    /// Slices <c>[t0, t1]</c> from a local/cached podcast audio file into a standalone WAV inside <c>Core.PodcastClipsDir()</c>
    /// so saved <see cref="PodcastClip"/> items can replay original audio offline even if the feed disappears.
    /// For Studio TTS episodes without an audio stream, synthesizes the turn's audio directly into the WAV clip.
    /// </summary>
    public async Task<string?> SliceLocalAudioClipAsync(
        PodcastIssue issue,
        double t0,
        double t1,
        CancellationToken ct = default,
        string? fallbackText = null,
        string? voiceId = null)
    {
        try
        {
            double start = Math.Max(0, t0);
            double end = Math.Max(start + 1.0, t1);
            string clipsDir = _library.Core.PodcastClipsDir();
            Directory.CreateDirectory(clipsDir);
            string relName = $"clip-{issue.Id[..Math.Min(8, issue.Id.Length)]}-{(int)start}-{Guid.NewGuid().ToString("N")[..6]}.wav";
            string dstPath = Path.Combine(clipsDir, relName);

            string? localPath = await EnsureLocalAudioPathAsync(issue, downloadIfRemote: true, ct);
            if (!string.IsNullOrWhiteSpace(localPath) && File.Exists(localPath))
            {
                string scratchDir = Path.Combine(CacheDir, "pcm-work", issue.Id);
                Directory.CreateDirectory(scratchDir);

                string wavPath = await Aligner.EnsurePcm16kWavAsync(localPath, scratchDir, 0, ct);
                if (Aligner.TryReadWavInfo(wavPath, out var info) && info.SampleCount > 0)
                {
                    await Task.Run(() => WindowsTranscriber.WriteWavSlice(wavPath, info, start, end, dstPath), ct);
                    if (File.Exists(dstPath) && new FileInfo(dstPath).Length > 64)
                        return relName;
                }
            }

            string textToSpeak = fallbackText?.Trim() ?? "";
            if (string.IsNullOrWhiteSpace(textToSpeak))
            {
                try
                {
                    var sents = _library.Core.PodcastTranscript(issue.Id);
                    var matched = sents.Where(s => s.T1 > start + 0.05 && s.T0 < end - 0.05).ToArray();
                    if (matched.Length > 0)
                    {
                        textToSpeak = string.Join(" ", matched.Select(s => s.TextOrig)).Trim();
                    }
                    else if (sents.Length > 0)
                    {
                        var nearest = sents.OrderBy(s => Math.Abs(s.T0 - start)).First();
                        textToSpeak = nearest.TextOrig.Trim();
                    }
                }
                catch { }
            }

            if (!string.IsNullOrWhiteSpace(textToSpeak))
            {
                byte[]? synthWav = await SynthesizeClipWavBytesAsync(textToSpeak, voiceId, issue.Language, ct);
                if (synthWav is { Length: > 64 })
                {
                    await File.WriteAllBytesAsync(dstPath, synthWav, ct);
                    return File.Exists(dstPath) && new FileInfo(dstPath).Length > 64 ? relName : null;
                }
            }

            return null;
        }
        catch
        {
            return null;
        }
    }

    private async Task<byte[]?> SynthesizeClipWavBytesAsync(string text, string? voiceId, string? issueLang, CancellationToken ct)
    {
        string plain = CardVoiceEngine.PlainSpokenText(text);
        if (string.IsNullOrWhiteSpace(plain)) return null;

        bool isEn = (issueLang ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase);
        string lang = isEn ? "en-US" : "zh-Hans";
        string langPrefix = isEn ? "en" : "zh";
        string? norm = CastScriptWorker.NormalizeVoiceId(voiceId);

        if (string.IsNullOrWhiteSpace(norm))
        {
            if (_library.Kokoro.IsInstalled)
            {
                var spk = _library.Kokoro.GetSpeakers(langPrefix).FirstOrDefault();
                if (spk is not null) norm = spk.Id;
            }
            if (string.IsNullOrWhiteSpace(norm) && _library.CloudVoices.IsConfigured(CloudTtsProvider.Edge))
            {
                norm = isEn ? "cloud.edge.en-US-AndrewMultilingualNeural" : "cloud.edge.zh-CN-YunxiNeural";
            }
        }

        if (!string.IsNullOrWhiteSpace(norm))
        {
            if (norm.StartsWith("kokoro.", StringComparison.Ordinal) && _library.Kokoro.IsInstalled)
            {
                var spk = _library.Kokoro.FindSpeaker(norm);
                if (spk is not null)
                {
                    try
                    {
                        var wav = await KokoroEngine.Instance.SynthesizeWavAsync(
                            _library.Core, _library.Kokoro, _library.DataDir, spk, text, lang, ct);
                        if (wav is { Length: > 64 }) return wav;
                    }
                    catch (OperationCanceledException) { throw; }
                    catch { return null; }
                }
                return null;
            }
            else if (CloudVoiceService.TryParseFullId(norm, out _, out _))
            {
                try
                {
                    var wav = await _library.CloudVoices.SynthesizeWavAsync(norm, text, lang, null, ct);
                    if (wav is { Length: > 64 }) return wav;
                }
                catch (OperationCanceledException) { throw; }
                catch { return null; }
                return null;
            }
            else if (norm.StartsWith("card.", StringComparison.Ordinal) || norm.StartsWith("cloned.", StringComparison.Ordinal))
            {
                if (norm.StartsWith("cloned.", StringComparison.Ordinal) &&
                    _library.Prefs.ClonedElevenLabsVoiceIds.TryGetValue(norm, out var elId) &&
                    !string.IsNullOrEmpty(elId) &&
                    _library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
                {
                    try
                    {
                        var wav = await _library.CloudVoices.SynthesizeWavAsync($"cloud.elevenlabs.{elId}", text, lang, null, ct);
                        if (wav is { Length: > 64 }) return wav;
                    }
                    catch (OperationCanceledException) { throw; }
                    catch { return null; }
                }
                return null;
            }
        }

        if (!string.IsNullOrWhiteSpace(norm) && !norm.StartsWith("sys:", StringComparison.Ordinal))
            return null;

        try
        {
            using var synth = new SpeechSynthesizer();
            string? sysId = norm is not null && norm.StartsWith("sys:", StringComparison.Ordinal) ? norm[4..] : null;
            var voices = AudioPlayer.GetSystemVoicesForLanguage(lang);
            var matchedVoice = sysId is not null
                ? SpeechSynthesizer.AllVoices.FirstOrDefault(v => v.Id == sysId)
                : voices.FirstOrDefault();
            if (matchedVoice is not null) synth.Voice = matchedVoice;
            using var stream = await synth.SynthesizeTextToStreamAsync(plain).AsTask(ct);
            var bytes = new byte[stream.Size];
            await stream.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None).AsTask(ct);
            return bytes.Length > 64 ? bytes : null;
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    /// <summary>
    /// True when opening an episode without subtitles can auto-start offline ASR immediately
    /// without kicking off an unprompted model download.
    /// </summary>
    public bool CanAutoTranscribe(PodcastIssue issue)
    {
        if (issue.StudioKind is not null) return false;
        if (string.IsNullOrWhiteSpace(issue.LocalAudioPath) && string.IsNullOrWhiteSpace(issue.AudioUrl))
            return false;
        string lang = CohereListener.NormalizeRequestLanguage(issue.Language);
        return CohereListener.ShouldUse(_library, lang);
    }

    /// <summary>
    /// On-device transcription for an external/local podcast issue.
    /// When Cohere 2.0 is active, uses focus-first progressive slicing (30 s around current playback position first,
    /// then 60 s chunks) with live <c>PodcastMergeTranscriptChunk</c> updates followed by a single full-episode
    /// streaming Sortformer pass so speaker labels stay consistent across chunk boundaries.
    /// </summary>
    public async Task<int> TranscribeIssueOnDeviceAsync(
        string issueId,
        Action<string>? onStatus = null,
        CancellationToken ct = default,
        double? focusSec = null,
        Action<int>? onChunkUpdated = null)
    {
        var issue = _library.Core.PodcastIssue(issueId);
        onStatus?.Invoke(L10n.T("正在准备单集音频…"));
        string? localPath = await EnsureLocalAudioPathAsync(issue, downloadIfRemote: true, ct);
        if (string.IsNullOrWhiteSpace(localPath))
            throw new UserFacingException(L10n.T("该单集没有可用的音频文件或直链，无法转写。"));

        string scratchDir = Path.Combine(CacheDir, "transcribe", $"{issueId}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(scratchDir);
        string lang = CohereListener.NormalizeRequestLanguage(issue.Language);

        try
        {
            string? asrPrepareError = null;
            if (!CohereListener.ShouldUse(_library, lang))
            {
                if (CohereListener.WillDownloadCohere(_library, lang))
                {
                    try
                    {
                        var tierSpec = CohereListener.SpecFor(CohereListener.ActiveTier(_library));
                        onStatus?.Invoke(L10n.Tr(
                            $"正在准备 Cohere 2.0 离线识别模型 (~{tierSpec.TotalMb} MB)…",
                            $"Preparing Cohere 2.0 offline speech model (~{tierSpec.TotalMb} MB)…"));
                        await CohereListener.EnsureAsync(
                            _library.DataDir,
                            frac => onStatus?.Invoke(L10n.Tr(
                                $"正在下载 Cohere 2.0 离线识别模型 {(int)Math.Round(frac * 100)}%…",
                                $"Downloading Cohere 2.0 offline speech model {(int)Math.Round(frac * 100)}%…")),
                            ct,
                            tierSpec.Tier);
                    }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception ex)
                    {
                        asrPrepareError = UserErrorFormatter.Format(ex, "离线语音识别模型准备失败");
                    }
                }
            }

            // Focus-first progressive transcription when Cohere 2.0 is ready:
            if (CohereListener.ShouldUse(_library, lang))
            {
                string wavPath = await Aligner.EnsurePcm16kWavAsync(localPath, scratchDir, 0, ct);
                if (Aligner.TryReadWavInfo(wavPath, out var wavInfo) && wavInfo.SampleCount > 0)
                {
                    double totalDur = Math.Max(issue.DurationSec, wavInfo.SampleCount / (double)wavInfo.SampleRate);
                    double anchorSec = Math.Clamp(focusSec ?? issue.PositionSec, 0.0, Math.Max(0.0, totalDur));
                    var slices = new List<(double Start, double End)>();
                    if (totalDur > 35.0)
                    {
                        double firstStart = Math.Max(0.0, anchorSec - 2.0);
                        double firstEnd = Math.Min(totalDur, firstStart + 30.0);
                        slices.Add((firstStart, firstEnd));
                        for (double c = firstEnd; c < totalDur - 0.5; c += 60.0)
                            slices.Add((c, Math.Min(totalDur, c + 60.0)));
                        if (firstStart > 0.5)
                        {
                            for (double b = 0.0; b < firstStart - 0.5; b += 60.0)
                                slices.Add((b, Math.Min(firstStart, b + 60.0)));
                        }
                    }
                    else
                    {
                        slices.Add((0.0, totalDur));
                    }

                    bool useDiarize = _library.Prefs.AsrDiarizeEnabled && CohereListener.IsDiarizeInstalled(_library.DataDir);
                    string speakerPrefix = L10n.T("说话人");
                    double covered = 0.0;
                    int mergedTotal = 0;

                    for (int idx = 0; idx < slices.Count; idx++)
                    {
                        ct.ThrowIfCancellationRequested();
                        var (s0, s1) = slices[idx];
                        double span = Math.Max(1.0, s1 - s0);
                        onStatus?.Invoke(idx == 0
                            ? L10n.T("正在优先转写当前位置字幕…")
                            : L10n.Tr(
                                $"正在后台转写其余段落 {(int)Math.Clamp(Math.Round(covered / Math.Max(1.0, totalDur) * 100.0), 1, 99)}%…",
                                $"Transcribing remaining segments {(int)Math.Clamp(Math.Round(covered / Math.Max(1.0, totalDur) * 100.0), 1, 99)}%…"));

                        var res = await CohereListener.TranscribePcm16kWavRangeDetailedAsync(
                            _library.DataDir,
                            wavPath,
                            wavInfo,
                            s0,
                            s1,
                            lang,
                            globalOffsetSec: 0.0,
                            cleanMode: _library.Prefs.AsrCleanMode,
                            vadSplit: true,
                            onLocalSecondsDone: null,
                            ct: ct);

                        string effLang = !string.IsNullOrWhiteSpace(res?.DetectedLanguage) ? res!.DetectedLanguage! : lang;
                        string defaultSpeaker = useDiarize ? "" : issue.ShowTitle;
                        MagazineSentence[] built = res is not null && res.Words.Length > 0
                            ? await Task.Run(() => GroupWordsIntoMagazineSentences(res.Words, defaultSpeaker, effLang), ct)
                            : [];
                        double rangeEnd = s1 > s0 ? s1 : (built.Length > 0 ? built[^1].T1 : s0);
                        var merged = await Task.Run(() => _library.Core.PodcastMergeTranscriptChunk(
                            issueId,
                            s0,
                            rangeEnd,
                            built,
                            res?.DetectedLanguage,
                            PodcastFidelity.L2Magazine), ct);
                        mergedTotal = merged.Length;
                        onChunkUpdated?.Invoke(mergedTotal);
                        covered += span;
                    }

                    if (mergedTotal == 0)
                        throw new UserFacingException(L10n.T("转写未识别出有效文字，请确认音频包含清晰人声。"));

                    // Full-episode streaming Sortformer pass after all slices finish so speaker IDs never flip across chunk boundaries.
                    if (useDiarize)
                    {
                        ct.ThrowIfCancellationRequested();
                        onStatus?.Invoke(L10n.T("正在分析说话人角色…"));
                        var turns = await CohereListener.DiarizePcm16kWavRangeAsync(
                            _library.DataDir, wavPath, wavInfo, 0.0, 0.0, globalOffsetSec: 0.0, ct);
                        if (turns.Length > 0)
                        {
                            var current = await Task.Run(() => _library.Core.PodcastTranscript(issueId), ct);
                            if (current.Length > 0)
                            {
                                var assigned = await Task.Run(() => YuyueCoreMethods.PodcastAssignSpeakers(current, turns, speakerPrefix), ct);
                                await Task.Run(() => _library.Core.PodcastSetTranscript(issueId, assigned, PodcastFidelity.L2Magazine), ct);
                                mergedTotal = assigned.Length;
                                onChunkUpdated?.Invoke(mergedTotal);
                            }
                        }
                    }

                    _library.Analytics.TrackAudioFeatureUsed("podcast_transcribe");
                    return mergedTotal;
                }
            }

            onStatus?.Invoke("正在本机识别语音并生成时间轴文稿…");
            HeardWord[] words;
            try
            {
                words = await WindowsTranscriber.TranscribeFileAsync(
                    _library,
                    localPath,
                    scratchDir,
                    fileIndex: 0,
                    globalOffsetSec: 0,
                    durationSec: Math.Max(1.0, issue.DurationSec),
                    lang: lang,
                    onLocalSecondsDone: sec => onStatus?.Invoke($"已转写 {System.TimeSpan.FromSeconds(sec):mm\\:ss}…"),
                    ct: ct);
            }
            catch (Exception ex) when (ex is not OperationCanceledException && !string.IsNullOrWhiteSpace(asrPrepareError))
            {
                throw new UserFacingException($"离线语音识别模型未就绪（{asrPrepareError}），且备选转写失败：{UserErrorFormatter.Format(ex, "请检查网络或离线语音识别模型后重试")}", ex);
            }

            if (words.Length == 0)
            {
                string detail = !string.IsNullOrWhiteSpace(asrPrepareError)
                    ? $"（{asrPrepareError}）"
                    : "";
                throw new UserFacingException($"转写未识别出有效文字{detail}，请确认离线语音识别模型或系统语音识别服务可用。");
            }

            var sentences = GroupWordsIntoMagazineSentences(words, issue.ShowTitle, lang);
            await Task.Run(() => _library.Core.PodcastSetTranscript(issueId, sentences, PodcastFidelity.L2Magazine), ct);
            if (sentences.Length > 0)
                _library.Analytics.TrackAudioFeatureUsed("podcast_transcribe");
            return sentences.Length;
        }
        finally
        {
            CohereListener.Unload();
            try { if (Directory.Exists(scratchDir)) Directory.Delete(scratchDir, recursive: true); } catch { }
        }
    }

    internal static MagazineSentence[] GroupWordsIntoMagazineSentences(HeardWord[] words, string defaultSpeaker, string lang)
    {
        if (words.Length == 0) return [];
        string? speaker = string.IsNullOrWhiteSpace(defaultSpeaker) ? null : defaultSpeaker;
        return YuyueCoreMethods.PodcastSentencesFromWords(words, speaker, lang);
    }

    public (int AudioFiles, long AudioBytes, int ClipFiles, long ClipBytes) GetStorageStats()
    {
        int aFiles = 0;
        long aBytes = 0;
        if (Directory.Exists(CacheDir))
        {
            foreach (var f in Directory.EnumerateFiles(CacheDir, "*.*", SearchOption.AllDirectories))
            {
                try { aFiles++; aBytes += new FileInfo(f).Length; } catch { }
            }
        }
        int cFiles = 0;
        long cBytes = 0;
        try
        {
            string clipsDir = _library.Core.PodcastClipsDir();
            if (Directory.Exists(clipsDir))
            {
                foreach (var f in Directory.EnumerateFiles(clipsDir, "*.*", SearchOption.TopDirectoryOnly))
                {
                    try { cFiles++; cBytes += new FileInfo(f).Length; } catch { }
                }
            }
        }
        catch { }
        return (aFiles, aBytes, cFiles, cBytes);
    }

    public long ClearAudioCache()
    {
        long freed = 0;
        if (!Directory.Exists(CacheDir)) return 0;
        foreach (var f in Directory.EnumerateFiles(CacheDir, "*.*", SearchOption.AllDirectories))
        {
            try
            {
                freed += new FileInfo(f).Length;
                File.Delete(f);
            }
            catch { }
        }
        return freed;
    }

    public async Task<PodcastIssue> GenerateStudioIssueAsync(
        StudioKind kind,
        string[] bookIds,
        uint minutes = 10,
        string? topic = null,
        bool noSpoiler = true,
        string? voiceStyle = null)
    {
        string style = voiceStyle ?? _library.Prefs.PodcastStudioVoiceStyle;
        var brief = await Task.Run(() => _library.Core.BuildStudioBrief(kind, bookIds, minutes, topic));
        string rawReply = "";
        if (_library.Companion.IsConfigured)
        {
            var sysSb = new StringBuilder(brief.SystemPrompt);
            if (!noSpoiler)
            {
                sysSb.Append("\n（补充说明：用户已主动开启「全书范围」讨论权限，可结合全书脉络深入剖析。）");
            }
            if (style == "studio-solo-zh")
            {
                sysSb.Append("\n（主播形式：请以单一主理人「林深」独白导读的形式撰写逐段讲稿，不要切分第二位主播。）");
            }
            else if (style == "studio-duo-en" && kind != StudioKind.VocabRadio)
            {
                sysSb.Append("\n(Voice format: Write a natural English two-host podcast conversation between Clara and David.)");
            }
            rawReply = await _library.Companion.ChatAsync(
                brief.UserPrompt,
                sysSb.ToString(),
                source: UsageSource.Podcast);
        }
        var draft = await Task.Run(() => _library.Core.FinalizeStudioScript(brief, rawReply));
        string lang = (kind == StudioKind.VocabRadio || style == "studio-duo-en") ? "en" : "zh-Hans";
        var created = await Task.Run(() => _library.Core.PodcastSaveStudioIssue(kind, draft, bookIds, lang));
        _library.Analytics.TrackAudioFeatureUsed("podcast_added");
        return created;
    }
}
