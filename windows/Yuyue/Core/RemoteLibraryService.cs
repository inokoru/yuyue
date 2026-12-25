using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Xml.Linq;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Yuyue.Audiobook;
using Yuyue.Design;

namespace Yuyue.Core;

public sealed record RemoteSourceConfig(
    string Id,
    string Name,
    string Kind, // "opds" | "webdav"
    string Url,
    string Username,
    string? TrustedCertSha256 = null,
    string? TrustedCertHost = null);

public sealed record RemoteEntryItem(
    string Title,
    string Subtitle,
    string Url,
    bool IsFolder,
    string? FormatExt,
    long? SizeBytes,
    string? CoverUrl = null,
    string? Author = null);

public sealed class ShareStreamManifest
{
    public string SourceId { get; set; } = "";
    public string BookId { get; set; } = "";
    public bool AutoClear { get; set; }
    public HashSet<int> PassedFiles { get; set; } = [];
    public Dictionary<int, long> PassedAtUnixSec { get; set; } = new();
    public List<ShareStreamTrack> Tracks { get; set; } = [];
}

public sealed class ShareStreamTrack
{
    public int Index { get; set; }
    public string Url { get; set; } = "";
    public string FileName { get; set; } = "";
    public long SizeBytes { get; set; }
    public long LastPlayedUnixSec { get; set; }
}

/// <summary>
/// 1:1 port of <c>apple/Yuyue/App/RemoteLibrary.swift</c>:
/// OPDS 1.x Atom catalogue browser (with OpenSearch description XML resolution, cover thumbnails,
/// pagination &amp; format ranking), WebDAV remote book/audiobook folder browser,
/// WebDAV <c>ShareStream</c> ("边下边听" via HTTP Range head+tail 1 MB hash → <c>Core.AudiobookReserve</c>
/// → on-demand track download → <c>Core.AudiobookFileArrived</c> + 24h auto-cleanup),
/// persistent <c>已在书架</c> tracking, download progress %, and edit-source UI.
/// </summary>
public sealed class RemoteLibraryService
{
    private static readonly string[] FormatPriority =
        ["epub", "azw3", "mobi", "azw", "pdf", "txt", "md", "markdown", "m4b", "m4a", "mp3", "aac", "flac", "ogg", "opus", "wav"];

    private const int HashSliceBytes = 1024 * 1024; // 1 MB head & tail for AudioIdParts

    private readonly LibraryService _library;
    private readonly object _streamGate = new();
    private readonly Dictionary<(string BookId, int TrackIndex), Task<bool>> _inflightTracks = new();
    private readonly ConcurrentDictionary<string, Task> _bgStreamLoops = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, int> _wantedTrack = new(StringComparer.Ordinal);

    public RemoteLibraryService(LibraryService library)
    {
        _library = library;
    }

    public List<RemoteSourceConfig> GetSources()
    {
        if (string.IsNullOrWhiteSpace(_library.Prefs.RemoteSourcesJson)) return [];
        try { return JsonSerializer.Deserialize<List<RemoteSourceConfig>>(_library.Prefs.RemoteSourcesJson) ?? []; }
        catch { return []; }
    }

    public void SaveSources(List<RemoteSourceConfig> sources)
    {
        _library.Prefs.RemoteSourcesJson = JsonSerializer.Serialize(sources);
        _library.SavePrefs();
    }

    public void RemoveSource(string id)
    {
        var list = GetSources();
        list.RemoveAll(s => s.Id == id);
        _library.Secrets.Set($"source.{id}.password", "");
        SaveSources(list);
    }

    /// <summary>
    /// Creates an HTTP client supporting HTTP Digest Auth challenges (e.g. Calibre Content Server) via
    /// <c>PreAuthenticate = false</c> + <see cref="NetworkCredential"/>, while falling back to an explicit
    /// <c>Basic</c> header if a WebDAV/OPDS server rejects unauthenticated requests without a Digest challenge.
    /// </summary>
    private HttpClient CreateClient(RemoteSourceConfig src, int timeoutSec = 30, string? passwordOverride = null)
    {
        string pwd = passwordOverride ?? _library.Secrets.Get($"source.{src.Id}.password");
        var inner = new HttpClientHandler
        {
            AutomaticDecompression = DecompressionMethods.All,
            PreAuthenticate = false,
        };
        if (Uri.TryCreate(src.Url, UriKind.Absolute, out var srcUri)
            && string.Equals(srcUri.Scheme, "https", StringComparison.OrdinalIgnoreCase)
            && WebDavCheckService.NormalizeSha256(src.TrustedCertSha256) is not null
            && !string.IsNullOrWhiteSpace(src.TrustedCertHost))
        {
            inner.ServerCertificateCustomValidationCallback = (_, cert, _, errors) =>
                WebDavCheckService.ValidateCertificate(cert, errors, srcUri, src.TrustedCertHost, src.TrustedCertSha256, out _);
        }
        bool hasCreds = !string.IsNullOrEmpty(src.Username) || !string.IsNullOrEmpty(pwd);
        if (hasCreds)
        {
            inner.Credentials = new NetworkCredential(src.Username, pwd);
        }

        HttpMessageHandler pipeline = !string.IsNullOrEmpty(src.Username)
            ? new BasicFallbackAuthHandler(inner, src.Username, pwd)
            : inner;

        var client = new HttpClient(pipeline, disposeHandler: true)
        {
            Timeout = System.TimeSpan.FromSeconds(timeoutSec),
        };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Yuyue/0.1");
        return client;
    }

    private sealed class BasicFallbackAuthHandler : DelegatingHandler
    {
        private readonly string _basicToken;

        public BasicFallbackAuthHandler(HttpMessageHandler innerHandler, string username, string password)
            : base(innerHandler)
        {
            _basicToken = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{username}:{password}"));
        }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var resp = await base.SendAsync(request, cancellationToken);
            if (resp.StatusCode is not (HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden) ||
                request.Headers.Authorization is not null)
            {
                return resp;
            }

            // If server issued a Digest challenge, HttpClientHandler.Credentials already attempted Digest auth;
            // a 401 here means credentials were rejected — do not clobber with Basic.
            bool isDigest = resp.Headers.WwwAuthenticate.Any(h =>
                string.Equals(h.Scheme, "Digest", StringComparison.OrdinalIgnoreCase));
            if (isDigest)
                return resp;

            var retryReq = await CloneRequestAsync(request, cancellationToken);
            retryReq.Headers.Authorization = new AuthenticationHeaderValue("Basic", _basicToken);
            resp.Dispose();
            return await base.SendAsync(retryReq, cancellationToken);
        }

        private static async Task<HttpRequestMessage> CloneRequestAsync(HttpRequestMessage req, CancellationToken ct)
        {
            var clone = new HttpRequestMessage(req.Method, req.RequestUri) { Version = req.Version };
            foreach (var h in req.Headers)
                clone.Headers.TryAddWithoutValidation(h.Key, h.Value);
            if (req.Content is not null)
            {
                byte[] bytes = await req.Content.ReadAsByteArrayAsync(ct);
                var content = new ByteArrayContent(bytes);
                foreach (var ch in req.Content.Headers)
                    content.Headers.TryAddWithoutValidation(ch.Key, ch.Value);
                clone.Content = content;
            }
            return clone;
        }
    }

    public async Task<(bool Ok, string Message)> ProbeSourceAsync(
        RemoteSourceConfig src, CancellationToken ct = default, string? passwordOverride = null)
    {
        try
        {
            var (items, _, _) = await FetchPageAsync(src, null, ct, passwordOverride);
            return (true, $"连接正常（共 {items.Count} 项）");
        }
        catch (Exception ex)
        {
            return (false, UserErrorFormatter.Format(ex, "连接失败，请检查地址与网络后重试"));
        }
    }

    public async Task<(IReadOnlyList<RemoteEntryItem> Items, string? SearchTemplate, string? NextPageUrl)> FetchPageAsync(
        RemoteSourceConfig src, string? overrideUrl = null, CancellationToken ct = default, string? passwordOverride = null)
    {
        string targetUrl = overrideUrl ?? src.Url;
        using var client = CreateClient(src, passwordOverride: passwordOverride);

        if (src.Kind == "webdav")
        {
            if (!targetUrl.EndsWith('/')) targetUrl += "/";
            var baseUri = new Uri(targetUrl);
            using var req = new HttpRequestMessage(new HttpMethod("PROPFIND"), baseUri);
            req.Headers.Add("Depth", "1");
            using var resp = await client.SendAsync(req, ct);
            if (resp.StatusCode == HttpStatusCode.MethodNotAllowed)
            {
                throw new UserFacingException("路径不是有效的 WebDAV 目录，请确认地址包含 /dav/（OpenList / AList 请填写到具体网盘目录）。");
            }
            resp.EnsureSuccessStatusCode();

            string xml = await resp.Content.ReadAsStringAsync(ct);
            var doc = XDocument.Parse(xml);
            XNamespace dav = "DAV:";

            var folders = new List<RemoteEntryItem>();
            var files = new List<RemoteEntryItem>();

            foreach (var r in doc.Descendants(dav + "response"))
            {
                string? href = r.Element(dav + "href")?.Value;
                if (string.IsNullOrEmpty(href)) continue;
                var itemUri = new Uri(baseUri, href);
                if (Uri.Compare(itemUri, baseUri, UriComponents.Path, UriFormat.Unescaped, StringComparison.OrdinalIgnoreCase) == 0)
                    continue;

                bool isDir = r.Descendants(dav + "collection").Any();
                string rawName = Uri.UnescapeDataString(itemUri.Segments.LastOrDefault()?.Trim('/') ?? "");
                if (string.IsNullOrEmpty(rawName) || rawName.StartsWith('.')) continue;

                if (isDir)
                {
                    folders.Add(new RemoteEntryItem(rawName, "文件夹", itemUri.ToString(), true, null, null));
                }
                else
                {
                    string ext = Path.GetExtension(rawName).TrimStart('.').ToLowerInvariant();
                    if (!FormatPriority.Contains(ext)) continue;
                    long? len = long.TryParse(r.Descendants(dav + "getcontentlength").FirstOrDefault()?.Value, out var l) ? l : null;
                    string sizeNote = len is > 0 ? $"{len.Value / 1024.0 / 1024.0:0.0} MB" : "";
                    files.Add(new RemoteEntryItem(
                        Path.GetFileNameWithoutExtension(rawName),
                        string.IsNullOrEmpty(sizeNote) ? ext.ToUpperInvariant() : $"{ext.ToUpperInvariant()} · {sizeNote}",
                        itemUri.ToString(),
                        false,
                        ext,
                        len));
                }
            }

            var combined = folders.OrderBy(x => x.Title).Concat(files.OrderBy(x => x.Title)).ToArray();
            return (combined, null, null);
        }
        else
        {
            var baseUri = new Uri(targetUrl);
            string xml = await client.GetStringAsync(baseUri, ct);
            var doc = XDocument.Parse(xml);
            XNamespace atom = "http://www.w3.org/2005/Atom";

            string? nextUrl = null;
            string? searchTpl = null;
            string? openSearchXmlUrl = null;
            foreach (var link in doc.Root?.Elements(atom + "link") ?? Enumerable.Empty<XElement>())
            {
                string rel = link.Attribute("rel")?.Value ?? "";
                string type = (link.Attribute("type")?.Value ?? "").ToLowerInvariant();
                string? href = link.Attribute("href")?.Value;
                if (string.IsNullOrEmpty(href)) continue;
                string resolved = UpgradeIfHttps(baseUri, new Uri(baseUri, href)).ToString();

                if (rel == "next") nextUrl = resolved;
                else if (rel == "search")
                {
                    if (resolved.Contains("{searchTerms}", StringComparison.Ordinal))
                    {
                        if (type.Contains("atom", StringComparison.OrdinalIgnoreCase) || searchTpl is null)
                            searchTpl = resolved;
                    }
                    else if (type.Contains("opensearchdescription"))
                        openSearchXmlUrl = resolved;
                }
            }

            // Resolve OpenSearch Description XML (1:1 RemoteLibrary.swift: prefer type*="atom")
            if (searchTpl is null && openSearchXmlUrl is not null)
            {
                try
                {
                    string osXml = await client.GetStringAsync(openSearchXmlUrl, ct);
                    searchTpl = ParseOpenSearchTemplate(osXml, baseUri, new Uri(openSearchXmlUrl));
                }
                catch { }
            }

            var items = new List<RemoteEntryItem>();
            foreach (var entry in doc.Descendants(atom + "entry"))
            {
                string title = entry.Element(atom + "title")?.Value.Trim() ?? "未命名条目";
                string author = entry.Element(atom + "author")?.Element(atom + "name")?.Value.Trim() ?? "";
                var links = entry.Elements(atom + "link").ToArray();

                (string Url, string Ext)? bestAcq = null;
                int bestRank = int.MaxValue;
                string? subFeedUrl = null;
                string? coverUrl = null;

                foreach (var lk in links)
                {
                    string rel = lk.Attribute("rel")?.Value ?? "";
                    string type = (lk.Attribute("type")?.Value ?? "").ToLowerInvariant();
                    string? href = lk.Attribute("href")?.Value;
                    if (string.IsNullOrEmpty(href)) continue;
                    string full = UpgradeIfHttps(baseUri, new Uri(baseUri, href)).ToString();

                    if (rel.Contains("image/thumbnail", StringComparison.OrdinalIgnoreCase) ||
                        (coverUrl is null && (rel.EndsWith("/image", StringComparison.OrdinalIgnoreCase) || type.StartsWith("image/", StringComparison.Ordinal))))
                    {
                        coverUrl = full;
                        continue;
                    }

                    if (type.Contains("application/atom+xml") && !rel.Contains("acquisition"))
                    {
                        subFeedUrl ??= full;
                        continue;
                    }

                    string? ext = InferFormatFromLink(type, full);
                    if (ext is not null && (rel.Contains("acquisition") || FormatPriority.Contains(ext)))
                    {
                        int rank = Array.IndexOf(FormatPriority, ext);
                        if (rank >= 0 && rank < bestRank)
                        {
                            bestRank = rank;
                            bestAcq = (full, ext);
                        }
                    }
                }

                if (bestAcq is var (acqUrl, acqExt))
                {
                    string sub = string.IsNullOrEmpty(author) ? acqExt.ToUpperInvariant() : $"{author} · {acqExt.ToUpperInvariant()}";
                    items.Add(new RemoteEntryItem(title, sub, acqUrl, false, acqExt, null, coverUrl, string.IsNullOrEmpty(author) ? null : author));
                }
                else if (subFeedUrl is not null)
                {
                    string sum = entry.Element(atom + "content")?.Value.Trim() ?? entry.Element(atom + "summary")?.Value.Trim() ?? "分类目录";
                    items.Add(new RemoteEntryItem(title, sum, subFeedUrl, true, null, null, coverUrl));
                }
            }

            return (items, searchTpl, nextUrl);
        }
    }

    public async Task<BookSummary> DownloadAndImportEntryAsync(
        RemoteSourceConfig src,
        RemoteEntryItem item,
        Action<double>? onProgress = null,
        CancellationToken ct = default)
    {
        using var client = CreateClient(src, timeoutSec: 180);
        string ext = "." + (item.FormatExt ?? "epub").TrimStart('.');
        string tempDir = Path.Combine(Path.GetTempPath(), "yuyue-remote-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(tempDir);
        string safeName = string.Concat(item.Title.Split(Path.GetInvalidFileNameChars())).Trim();
        if (string.IsNullOrEmpty(safeName)) safeName = "book";
        string dest = Path.Combine(tempDir, safeName + ext);

        try
        {
            using var resp = await client.GetAsync(item.Url, HttpCompletionOption.ResponseHeadersRead, ct);
            resp.EnsureSuccessStatusCode();
            long total = resp.Content.Headers.ContentLength ?? item.SizeBytes ?? 0;
            await using (var remote = await resp.Content.ReadAsStreamAsync(ct))
            await using (var local = File.Create(dest))
            {
                byte[] buf = new byte[65536];
                long done = 0;
                int read;
                while ((read = await remote.ReadAsync(buf, ct)) > 0)
                {
                    await local.WriteAsync(buf.AsMemory(0, read), ct);
                    done += read;
                    if (total > 0) onProgress?.Invoke(Math.Clamp((double)done / total, 0, 1));
                }
            }

                bool isAudio = AudiobookImporter.Extensions.Contains(ext.ToLowerInvariant());
                bool isPdf = ext.Equals(".pdf", StringComparison.OrdinalIgnoreCase);
                byte[]? coverBytes = null;
                if ((isAudio || isPdf) && !string.IsNullOrWhiteSpace(item.CoverUrl))
                {
                    try { coverBytes = await client.GetByteArrayAsync(item.CoverUrl, ct); }
                    catch { }
                }

                BookSummary imported;
                if (isAudio)
                {
                    var pending = await AudiobookImporter.PrepareImportAsync(_library, [dest]);
                    string stem = Path.GetFileNameWithoutExtension(dest);
                    string finalTitle = !string.IsNullOrWhiteSpace(item.Title) &&
                                        (string.IsNullOrWhiteSpace(pending.Title) || string.Equals(pending.Title, stem, StringComparison.OrdinalIgnoreCase))
                        ? item.Title.Trim()
                        : pending.Title;
                    string[] fallbackAuthors = SplitAuthors(item.Author);
                    string[] finalAuthors = pending.Authors.Length == 0 && fallbackAuthors.Length > 0 ? fallbackAuthors : pending.Authors;
                    byte[]? finalCover = pending.Cover ?? coverBytes;
                    var audioImport = new AudioImport(pending.Files.ToArray(), finalTitle, finalAuthors, pending.Marks, finalCover);
                    imported = await Task.Run(() => _library.Core.ImportAudiobook(audioImport), ct);
                    var matchedEbook = AudiobookImporter.FindMatchingShelfEbook(_library, finalTitle) ?? pending.MatchedEbook;
                    if (matchedEbook is not null)
                    {
                        try { _library.Core.AudiobookPair(imported.Id, matchedEbook.Id); } catch { }
                    }
                }
                else
                {
                    imported = await _library.ImportBookWithExtrasAsync(
                        dest,
                        fallbackTitle: item.Title,
                        fallbackAuthor: item.Author,
                        fallbackCover: coverBytes);
                }

                _library.Analytics.TrackBookImported(imported.Format.ToString(), src.Kind, dest);
                _library.Prefs.RemoteAcquiredBooks[item.Url] = imported.Id;
                _library.SavePrefs();
                if (string.Equals(src.Kind, "opds", StringComparison.OrdinalIgnoreCase))
                {
                    _library.Kosync.PullBookAsync(imported.Id);
                }
                return imported;
        }
        finally
        {
            try { Directory.Delete(tempDir, recursive: true); } catch { }
        }
    }

    /// <summary>
    /// 1:1 WebDAV <c>ShareStream</c> ("边下边听"): hashes head 1 MB + tail 1 MB of each WebDAV audio track via
    /// HTTP Range, calls <see cref="YuyueCore.AudioIdParts"/> + <see cref="YuyueCore.AudiobookReserve"/>
    /// (with real per-file durations from <see cref="YuyueCore.AudiobookMap"/> when available),
    /// downloads the first track so playback starts immediately, and starts a sequential background pre-downloader.
    /// </summary>
    public async Task<BookSummary> ReserveWebDavAudiobookStreamAsync(
        RemoteSourceConfig src,
        string bookTitle,
        IReadOnlyList<RemoteEntryItem> audioTracks,
        Action<string>? onStatus = null,
        CancellationToken ct = default)
    {
        if (audioTracks.Count == 0)
            throw new UserFacingException("当前文件夹中没有可播放的音频文件。");

        using var client = CreateClient(src, timeoutSec: 120);
        var parts = new List<AudioIdPart>(audioTracks.Count);
        var manifestTracks = new List<ShareStreamTrack>(audioTracks.Count);

        for (int i = 0; i < audioTracks.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            var tr = audioTracks[i];
            onStatus?.Invoke($"正在校验第 {i + 1}/{audioTracks.Count} 轨音频…");

            long size = tr.SizeBytes ?? 0;
            if (size <= 0)
            {
                using var headReq = new HttpRequestMessage(HttpMethod.Head, tr.Url);
                using var headResp = await client.SendAsync(headReq, ct);
                size = headResp.Content.Headers.ContentLength ?? 0;
            }
            if (size <= 0) throw new UserFacingException($"无法获取音频文件大小：{tr.Title}");

            byte[] headSlice = await FetchRangeBytesAsync(client, tr.Url, 0, Math.Min(size - 1, HashSliceBytes - 1), ct);
            long tailStart = Math.Max(0, size - HashSliceBytes);
            byte[] tailSlice = tailStart == 0 ? headSlice : await FetchRangeBytesAsync(client, tr.Url, tailStart, size - 1, ct);

            parts.Add(new AudioIdPart((ulong)size, headSlice, tailSlice));
            string fileName = Path.GetFileName(new Uri(tr.Url).AbsolutePath);
            fileName = Uri.UnescapeDataString(string.IsNullOrEmpty(fileName) ? $"{tr.Title}.{tr.FormatExt ?? "mp3"}" : fileName);
            manifestTracks.Add(new ShareStreamTrack
            {
                Index = i,
                Url = tr.Url,
                FileName = fileName,
                SizeBytes = size,
            });
        }

        string bookId = _library.Core.AudioIdParts(parts.ToArray());
        double[] knownDurations = [];
        try { knownDurations = _library.Core.AudiobookMap(bookId)?.Durations ?? []; } catch { }

        var files = new AudioFile[manifestTracks.Count];
        for (int i = 0; i < manifestTracks.Count; i++)
        {
            double secs = i < knownDurations.Length && knownDurations[i] > 0 ? knownDurations[i] : 0;
            files[i] = new AudioFile(manifestTracks[i].FileName, secs);
        }

        var import = new AudioImport(files, bookTitle, [], [], null);
        var summary = _library.Core.AudiobookReserve(bookId, import);

        lock (_streamGate)
        {
            var existing = LoadManifestUnlocked(bookId);
            var manifest = new ShareStreamManifest
            {
                SourceId = src.Id,
                BookId = bookId,
                AutoClear = existing?.AutoClear ?? false,
                PassedFiles = existing?.PassedFiles ?? [],
                PassedAtUnixSec = existing?.PassedAtUnixSec ?? new(),
                Tracks = manifestTracks,
            };
            SaveManifestUnlocked(manifest);
        }

        _wantedTrack[bookId] = 0;
        onStatus?.Invoke("正在缓存第 1 轨，马上就能听…");
        await EnsureStreamTrackAsync(bookId, 0, ct);
        _wantedTrack.TryAdd(bookId, 1);
        StartBackgroundStreamLoop(bookId);

        _library.Analytics.TrackBookImported("audio", src.Kind, null);
        _library.Prefs.RemoteAcquiredBooks[audioTracks[0].Url] = summary.Id;
        _library.SavePrefs();
        return summary;
    }

    public bool GetStreamAutoClear(string bookId)
    {
        lock (_streamGate)
        {
            return LoadManifestUnlocked(bookId)?.AutoClear ?? false;
        }
    }

    public void SetStreamAutoClear(string bookId, bool clear)
    {
        lock (_streamGate)
        {
            var manifest = LoadManifestUnlocked(bookId);
            if (manifest is null) return;
            manifest.AutoClear = clear;
            SaveManifestUnlocked(manifest);
            if (clear) PruneOldStreamTracksUnlocked(manifest);
        }
        if (!clear) StartBackgroundStreamLoop(bookId);
    }

    public void MarkStreamTrackPassed(string bookId, int trackIdx)
    {
        if (trackIdx < 0) return;
        lock (_streamGate)
        {
            var manifest = LoadManifestUnlocked(bookId);
            if (manifest is null) return;
            manifest.PassedFiles.Add(trackIdx);
            if (!manifest.PassedAtUnixSec.ContainsKey(trackIdx))
                manifest.PassedAtUnixSec[trackIdx] = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            SaveManifestUnlocked(manifest);
            if (manifest.AutoClear)
                PruneOldStreamTracksUnlocked(manifest);
        }
    }

    public async Task<bool> EnsureStreamTrackAsync(string bookId, int trackIndex, CancellationToken ct = default)
    {
        _wantedTrack[bookId] = trackIndex;
        lock (_streamGate)
        {
            var manifest = LoadManifestUnlocked(bookId);
            if (manifest is not null)
            {
                // Listening back to an earlier/passed chapter removes it (and later ones) from passedFiles (#38)
                bool removed = false;
                foreach (int p in manifest.PassedFiles.Where(k => k >= trackIndex).ToArray())
                {
                    manifest.PassedFiles.Remove(p);
                    manifest.PassedAtUnixSec.Remove(p);
                    removed = true;
                }
                if (removed) SaveManifestUnlocked(manifest);
            }
        }

        bool ok = await DownloadOrJoinStreamTrackAsync(bookId, trackIndex, ct);
        StartBackgroundStreamLoop(bookId);
        return ok;
    }

    private Task<bool> DownloadOrJoinStreamTrackAsync(string bookId, int trackIndex, CancellationToken callerCt)
    {
        Task<bool> sharedTask;
        lock (_streamGate)
        {
            var key = (bookId, trackIndex);
            if (!_inflightTracks.TryGetValue(key, out sharedTask!))
            {
                sharedTask = DownloadStreamTrackCoreAsync(bookId, trackIndex);
                _inflightTracks[key] = sharedTask;
            }
        }
        return callerCt.CanBeCanceled ? sharedTask.WaitAsync(callerCt) : sharedTask;
    }

    private async Task<bool> DownloadStreamTrackCoreAsync(string bookId, int trackIndex)
    {
        try
        {
            try
            {
                var rec = _library.Core.AudioRecording(bookId);
                if (trackIndex >= 0 && trackIndex < rec.Files.Length &&
                    File.Exists(rec.Files[trackIndex].Path) &&
                    new FileInfo(rec.Files[trackIndex].Path).Length > 0)
                {
                    TouchStreamTrackPlayed(bookId, trackIndex);
                    return true;
                }
            }
            catch { }

            ShareStreamTrack? track;
            RemoteSourceConfig? src;
            lock (_streamGate)
            {
                var manifest = LoadManifestUnlocked(bookId);
                if (manifest is null) return false;
                track = manifest.Tracks.FirstOrDefault(t => t.Index == trackIndex);
                src = GetSources().FirstOrDefault(s => s.Id == manifest.SourceId);
            }
            if (track is null || src is null) return false;

            string tmpDir = Path.Combine(Path.GetTempPath(), "yuyue-stream-" + Guid.NewGuid().ToString("N")[..8]);
            Directory.CreateDirectory(tmpDir);
            string tmpPath = Path.Combine(tmpDir, track.FileName);
            try
            {
                using var client = CreateClient(src, timeoutSec: 180);
                using var resp = await client.GetAsync(track.Url, HttpCompletionOption.ResponseHeadersRead);
                resp.EnsureSuccessStatusCode();
                await using (var remote = await resp.Content.ReadAsStreamAsync())
                await using (var local = File.Create(tmpPath))
                    await remote.CopyToAsync(local, 65536);

                double secs = 0;
                try { secs = await AudiobookImporter.ProbeDurationSecondsAsync(tmpPath); } catch { }
                _library.Core.AudiobookFileArrived(bookId, (uint)trackIndex, tmpPath, secs);
                TouchStreamTrackPlayed(bookId, trackIndex);
                return true;
            }
            finally
            {
                try { Directory.Delete(tmpDir, recursive: true); } catch { }
            }
        }
        catch
        {
            return false;
        }
        finally
        {
            lock (_streamGate)
            {
                _inflightTracks.Remove((bookId, trackIndex));
            }
        }
    }

    private void StartBackgroundStreamLoop(string bookId)
    {
        _bgStreamLoops.GetOrAdd(bookId, id => Task.Run(async () =>
        {
            try
            {
                while (true)
                {
                    int? nextIdx = PickNextMissingStreamTrack(id);
                    if (nextIdx is null) break;
                    bool ok = await DownloadOrJoinStreamTrackAsync(id, nextIdx.Value, CancellationToken.None);
                    if (!ok) break;
                }
            }
            finally
            {
                _bgStreamLoops.TryRemove(id, out _);
            }
        }));
    }

    private int? PickNextMissingStreamTrack(string bookId)
    {
        lock (_streamGate)
        {
            var manifest = LoadManifestUnlocked(bookId);
            if (manifest is null || manifest.Tracks.Count <= 1) return null;
            AudioRecording rec;
            try { rec = _library.Core.AudioRecording(bookId); }
            catch { return null; }

            var skip = manifest.AutoClear ? manifest.PassedFiles : [];
            var missing = new List<int>();
            for (int i = 0; i < rec.Files.Length && i < manifest.Tracks.Count; i++)
            {
                if (skip.Contains(i)) continue;
                string fp = rec.Files[i].Path;
                if (!File.Exists(fp) || new FileInfo(fp).Length == 0)
                    missing.Add(i);
            }
            if (missing.Count == 0) return null;

            int wanted = _wantedTrack.GetValueOrDefault(bookId, 1);
            foreach (int idx in missing)
            {
                if (idx >= wanted) return idx;
            }
            // Only wrap around to earlier missing tracks when AutoClear is off (1:1 RemoteLibrary.swift:752-755)
            return manifest.AutoClear ? null : missing[0];
        }
    }

    private void TouchStreamTrackPlayed(string bookId, int trackIndex)
    {
        lock (_streamGate)
        {
            var manifest = LoadManifestUnlocked(bookId);
            if (manifest is null) return;
            var tr = manifest.Tracks.FirstOrDefault(t => t.Index == trackIndex);
            if (tr is not null)
                tr.LastPlayedUnixSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            // Chapters strictly before trackIndex have been passed in sequential listening
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            for (int i = 0; i < trackIndex; i++)
            {
                if (!manifest.PassedAtUnixSec.ContainsKey(i))
                    manifest.PassedAtUnixSec[i] = now;
            }
            SaveManifestUnlocked(manifest);
            if (manifest.AutoClear)
                PruneOldStreamTracksUnlocked(manifest);
        }
    }

    private string GetManifestPath(string bookId) =>
        Path.Combine(_library.DataDir, "audiobooks", bookId, "share-stream.json");

    private ShareStreamManifest? LoadManifestUnlocked(string bookId)
    {
        string path = GetManifestPath(bookId);
        if (!File.Exists(path)) return null;
        try { return JsonSerializer.Deserialize<ShareStreamManifest>(File.ReadAllText(path)); }
        catch { return null; }
    }

    private void SaveManifestUnlocked(ShareStreamManifest manifest)
    {
        string path = GetManifestPath(manifest.BookId);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string tmp = path + ".part";
        File.WriteAllText(tmp, JsonSerializer.Serialize(manifest));
        File.Move(tmp, path, overwrite: true);
    }

    /// <summary>Auto-cleans cached stream tracks passed/listened more than 24 hours ago when AutoClear is enabled.</summary>
    private void PruneOldStreamTracksUnlocked(ShareStreamManifest manifest)
    {
        if (!manifest.AutoClear) return;
        try
        {
            long cutoff = DateTimeOffset.UtcNow.AddHours(-24).ToUnixTimeSeconds();
            int currentWanted = _wantedTrack.GetValueOrDefault(manifest.BookId, int.MaxValue);
            var rec = _library.Core.AudioRecording(manifest.BookId);
            bool changed = false;
            foreach (var tr in manifest.Tracks)
            {
                if (tr.Index >= currentWanted || tr.Index >= rec.Files.Length) continue;
                long ts = manifest.PassedAtUnixSec.TryGetValue(tr.Index, out var passedAt) && passedAt > 0
                    ? passedAt
                    : tr.LastPlayedUnixSec;
                if (ts > 0 && ts <= cutoff)
                {
                    string fp = rec.Files[tr.Index].Path;
                    if (File.Exists(fp))
                    {
                        try
                        {
                            File.Delete(fp);
                            if (manifest.PassedFiles.Add(tr.Index)) changed = true;
                        }
                        catch { }
                    }
                }
            }
            if (changed) SaveManifestUnlocked(manifest);
        }
        catch { }
    }

    private static async Task<byte[]> FetchRangeBytesAsync(HttpClient client, string url, long from, long to, CancellationToken ct)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, url);
        req.Headers.Range = new RangeHeaderValue(from, to);
        using var resp = await client.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
        return await resp.Content.ReadAsByteArrayAsync(ct);
    }

    public async Task ShowRemoteLibraryModalAsync(XamlRoot xamlRoot, Action onImported)
    {
        bool dark = ThemeHelper.IsDark(xamlRoot.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        static Style? TryStyle(string key) =>
            Application.Current?.Resources?.TryGetValue(key, out var val) == true ? val as Style : null;

        var singleLineBoxStyle = TryStyle("YYSingleLineTextBoxStyle");
        var passwordBoxStyle = TryStyle("YYCompactPasswordBoxStyle");
        var iconBtnStyle = TryStyle("YYToolbarIconButtonStyle");

        Windows.UI.Color sidebarBg = dark ? Windows.UI.Color.FromArgb(255, 25, 24, 22) : Windows.UI.Color.FromArgb(255, 244, 241, 236);
        Windows.UI.Color footerBg = dark ? Windows.UI.Color.FromArgb(255, 25, 24, 22) : Windows.UI.Color.FromArgb(255, 242, 239, 234);
        Windows.UI.Color selectedRowBg = dark ? Windows.UI.Color.FromArgb(28, 255, 255, 255) : Windows.UI.Color.FromArgb(18, 42, 43, 46);

        var sources = GetSources();
        RemoteSourceConfig? activeSrc = sources.FirstOrDefault();
        var navStack = new Stack<string>();
        string? currentSearchTpl = null;
        string? editingSourceId = null;
        bool isFormOpen = sources.Count == 0;

        IReadOnlyList<RemoteEntryItem> currentAudioItems = [];
        string currentFolderTitle = L10n.T("有声书");
        string? currentLoadedUrl = null;
        CancellationTokenSource? loadCts = null;
        int loadSeq = 0;
        bool modalClosed = false;

        // Shared footer status line
        var footerStatusText = new TextBlock
        {
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };

        void SetFooterStatus(string text, Windows.UI.Color? color = null)
        {
            footerStatusText.Text = L10n.T(text);
            footerStatusText.Foreground = ThemeHelper.Brush(color ?? p.T3);
        }

        // Left navigation pane controls
        var sidebarCountBadge = L10n.Skip(new TextBlock
        {
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var leftSourceList = new StackPanel { Spacing = 3, Padding = new Thickness(8, 0, 8, 8) };

        // Right workspace host (switches cleanly between Add/Edit Form and Browse View)
        var rightWorkspaceHost = new ContentControl
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
        };

        // Browse view reusable parts
        var browseBackBtn = new Button
        {
            Height = 30,
            MinHeight = 30,
            Padding = new Thickness(9, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            Foreground = ThemeHelper.Brush(p.T1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            FontSize = 12,
            UseSystemFocusVisuals = false,
            Visibility = Visibility.Collapsed,
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    YYIcons.Make("chevron-left", 11, ThemeHelper.Brush(p.T2)),
                    new TextBlock { Text = L10n.T("上级"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center },
                },
            },
        };

        var browseTitleText = L10n.Skip(new TextBlock
        {
            FontSize = 14.5,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        var browseKindText = L10n.Skip(new TextBlock
        {
            FontSize = 10.5,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var browseKindBadge = new Border
        {
            CornerRadius = new CornerRadius(4),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(6, 2, 6, 2),
            VerticalAlignment = VerticalAlignment.Center,
            Child = browseKindText,
        };

        var streamAllBtn = new Button
        {
            Height = 30,
            MinHeight = 30,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(tint.Soft),
            Foreground = ThemeHelper.Brush(tint.Accent),
            BorderBrush = ThemeHelper.Brush(tint.Edge),
            BorderThickness = new Thickness(1),
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            UseSystemFocusVisuals = false,
            Visibility = Visibility.Collapsed,
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    YYIcons.Make("headphones", 12, ThemeHelper.Brush(tint.Accent)),
                    new TextBlock { Text = L10n.T("边下边听整本"), FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center },
                },
            },
        };

        Button MakeSubtleToolbarBtn(string iconName, string tooltip, Action onClick)
        {
            var b = new Button();
            if (iconBtnStyle is not null) b.Style = iconBtnStyle;
            b.Width = 30;
            b.Height = 30;
            b.MinWidth = 30;
            b.MinHeight = 30;
            b.Padding = new Thickness(0);
            b.CornerRadius = new CornerRadius(6);
            b.UseSystemFocusVisuals = false;
            b.Content = YYIcons.Make(iconName, 13, ThemeHelper.Brush(p.T2));
            ToolTipService.SetToolTip(b, L10n.T(tooltip));
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(b, L10n.T(tooltip));
            b.Click += (_, _) => onClick();
            return b;
        }

        var searchBox = YYChrome.MakeSearchBox("搜索 OPDS 书目（回车）…", height: 30, fontSize: 12);
        searchBox.Visibility = Visibility.Collapsed;

        var entriesPanel = new StackPanel { Spacing = 6 };
        var entriesScroll = new ScrollViewer
        {
            Content = entriesPanel,
            Padding = new Thickness(0, 0, 4, 0),
        };

        var browseHeaderLeft = new Grid { ColumnSpacing = 8, VerticalAlignment = VerticalAlignment.Center };
        browseHeaderLeft.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        browseHeaderLeft.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        browseHeaderLeft.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        browseHeaderLeft.Children.Add(browseBackBtn);
        Grid.SetColumn(browseTitleText, 1);
        browseHeaderLeft.Children.Add(browseTitleText);
        Grid.SetColumn(browseKindBadge, 2);
        browseHeaderLeft.Children.Add(browseKindBadge);

        var browseHeaderRight = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            VerticalAlignment = VerticalAlignment.Center,
        };

        var browseHeaderRow = new Grid { ColumnSpacing = 8 };
        browseHeaderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        browseHeaderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        browseHeaderRow.Children.Add(browseHeaderLeft);
        Grid.SetColumn(browseHeaderRight, 1);
        browseHeaderRow.Children.Add(browseHeaderRight);

        var browseView = new Grid
        {
            Padding = new Thickness(20, 14, 16, 12),
            RowSpacing = 10,
        };
        browseView.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        browseView.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        browseView.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        browseView.Children.Add(browseHeaderRow);
        Grid.SetRow(searchBox, 1);
        browseView.Children.Add(searchBox);
        Grid.SetRow(entriesScroll, 2);
        browseView.Children.Add(entriesScroll);

        Action? showAddOrEditFormAction = null;
        Func<string?, string?, Task>? loadUrlAsyncRef = null;

        var refreshBtn = MakeSubtleToolbarBtn("refresh", "刷新当前目录", () =>
        {
            if (activeSrc is not null && loadUrlAsyncRef is not null)
                _ = loadUrlAsyncRef(currentLoadedUrl, null);
        });
        var editActiveBtn = MakeSubtleToolbarBtn("pencil", "编辑当前书库源", () =>
        {
            if (activeSrc is null) return;
            editingSourceId = activeSrc.Id;
            isFormOpen = true;
            showAddOrEditFormAction?.Invoke();
        });
        browseHeaderRight.Children.Add(streamAllBtn);
        browseHeaderRight.Children.Add(refreshBtn);
        browseHeaderRight.Children.Add(editActiveBtn);

        streamAllBtn.Click += async (_, _) =>
        {
            if (activeSrc is null || currentAudioItems.Count == 0) return;
            streamAllBtn.IsEnabled = false;
            try
            {
                var b = await ReserveWebDavAudiobookStreamAsync(activeSrc, currentFolderTitle, currentAudioItems, s =>
                {
                    if (!modalClosed) SetFooterStatus(s);
                });
                if (modalClosed) return;
                SetFooterStatus($"已加入《{b.Title}》（边下边听，已缓存首轨）", p.Ok);
                onImported();
            }
            catch (Exception ex)
            {
                if (!modalClosed) SetFooterStatus(UserErrorFormatter.Format(ex, "边下边听准备失败，请重试"), p.Danger);
            }
            finally { if (!modalClosed) streamAllBtn.IsEnabled = true; }
        };

        Border BuildWorkspaceStateCard(string iconName, Windows.UI.Color iconColor, string title, string? detail, Button? primaryAct = null, Button? secondaryAct = null)
        {
            var stack = new StackPanel
            {
                Spacing = 8,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                MaxWidth = 360,
            };
            stack.Children.Add(new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                HorizontalAlignment = HorizontalAlignment.Center,
                Child = YYIcons.Make(iconName, 18, ThemeHelper.Brush(iconColor)),
            });
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T(title),
                FontSize = 13.5,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                HorizontalAlignment = HorizontalAlignment.Center,
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });
            if (!string.IsNullOrWhiteSpace(detail))
            {
                stack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = detail,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    TextAlignment = TextAlignment.Center,
                    TextWrapping = TextWrapping.Wrap,
                }));
            }
            if (primaryAct is not null || secondaryAct is not null)
            {
                var btnRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 4, 0, 0),
                };
                if (primaryAct is not null) btnRow.Children.Add(primaryAct);
                if (secondaryAct is not null) btnRow.Children.Add(secondaryAct);
                stack.Children.Add(btnRow);
            }
            return new Border
            {
                MinHeight = 320,
                Padding = new Thickness(16),
                Child = stack,
            };
        }

        async Task LoadUrlAsync(string? url = null, string? folderTitle = null)
        {
            var prevCts = loadCts;
            var myCts = new CancellationTokenSource();
            loadCts = myCts;
            int mySeq = ++loadSeq;
            try { prevCts?.Cancel(); prevCts?.Dispose(); } catch { }

            currentLoadedUrl = url;
            entriesPanel.Children.Clear();
            currentAudioItems = [];
            streamAllBtn.Visibility = Visibility.Collapsed;
            if (!string.IsNullOrWhiteSpace(folderTitle)) currentFolderTitle = folderTitle;
            browseBackBtn.Visibility = navStack.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            searchBox.Visibility = currentSearchTpl is not null ? Visibility.Visible : Visibility.Collapsed;

            if (activeSrc is null)
            {
                isFormOpen = true;
                showAddOrEditFormAction?.Invoke();
                return;
            }

            var reqSrc = activeSrc;
            browseTitleText.Text = navStack.Count > 0 && !string.IsNullOrWhiteSpace(folderTitle)
                ? folderTitle
                : reqSrc.Name;
            browseKindText.Text = reqSrc.Kind == "webdav" ? "WebDAV" : "OPDS";

            SetFooterStatus($"正在读取 {reqSrc.Name}…");
            entriesPanel.Children.Add(BuildWorkspaceStateCard(
                "cloud",
                tint.Accent,
                $"正在读取 {reqSrc.Name}…",
                reqSrc.Url));
            L10n.ApplyTree(entriesPanel);

            try
            {
                var (items, searchTpl, nextUrl) = await FetchPageAsync(reqSrc, url, myCts.Token);
                if (modalClosed || mySeq != loadSeq || myCts.IsCancellationRequested) return;

                entriesPanel.Children.Clear();
                if (!string.IsNullOrEmpty(searchTpl)) currentSearchTpl = searchTpl;
                searchBox.Visibility = currentSearchTpl is not null ? Visibility.Visible : Visibility.Collapsed;
                SetFooterStatus($"{reqSrc.Name} · 共 {items.Count} 项");

                if (reqSrc.Kind == "webdav")
                {
                    var audios = items.Where(i => !i.IsFolder && !string.IsNullOrEmpty(i.FormatExt) && AudiobookImporter.Extensions.Contains("." + i.FormatExt)).ToArray();
                    if (audios.Length > 0)
                    {
                        currentAudioItems = audios;
                        streamAllBtn.Visibility = Visibility.Visible;
                    }
                }

                if (items.Count == 0)
                {
                    entriesPanel.Children.Add(BuildWorkspaceStateCard(
                        "folder",
                        p.T3,
                        "这个目录下没有可导入的书籍",
                        navStack.Count > 0 ? L10n.T("可以返回上一级目录或切换其他书库源。") : reqSrc.Url));
                    L10n.ApplyTree(entriesPanel);
                    return;
                }

                var shelfBooks = _library.GetShelfBooks();
                foreach (var it in items)
                {
                    var entry = it;
                    bool alreadyOwned = IsAlreadyOwned(entry, shelfBooks, _library.Prefs.RemoteAcquiredBooks);

                    var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(12, 8, 12, 8) };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    if (!string.IsNullOrEmpty(entry.CoverUrl))
                    {
                        var thumb = new Border
                        {
                            Width = 26,
                            Height = 36,
                            CornerRadius = new CornerRadius(3),
                            Background = ThemeHelper.Brush(p.Inset),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.5),
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center,
                        };
                        try
                        {
                            var bmp = new BitmapImage
                            {
                                DecodePixelWidth = 52,
                                UriSource = new Uri(entry.CoverUrl),
                            };
                            thumb.Child = new Image { Source = bmp, Stretch = Stretch.UniformToFill };
                        }
                        catch { }
                        row.Children.Add(thumb);
                    }
                    else
                    {
                        row.Children.Add(new Border
                        {
                            Width = 28,
                            Height = 28,
                            CornerRadius = new CornerRadius(6),
                            Background = ThemeHelper.Brush(entry.IsFolder ? tint.Soft : p.Inset),
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center,
                            Child = YYIcons.Make(entry.IsFolder ? "folder" : "book", 13.5, ThemeHelper.Brush(entry.IsFolder ? tint.Accent : p.T2)),
                        });
                    }

                    var meta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                    meta.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = entry.Title,
                        FontSize = 13,
                        FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(p.T1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    if (!string.IsNullOrWhiteSpace(entry.Subtitle))
                    {
                        meta.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = entry.Subtitle,
                            FontSize = 11.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            MaxLines = 1,
                            TextTrimming = TextTrimming.CharacterEllipsis,
                        }));
                    }
                    Grid.SetColumn(meta, 1);
                    row.Children.Add(meta);

                    bool primaryEntryAction = !entry.IsFolder && !alreadyOwned;
                    var actBtn = new Button
                    {
                        Content = L10n.T(entry.IsFolder ? "打开" : (alreadyOwned ? "✓ 已在书架" : "放入书架")),
                        Height = 28,
                        MinHeight = 28,
                        Padding = new Thickness(12, 0, 12, 0),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(primaryEntryAction ? tint.Soft : (entry.IsFolder ? p.Card : p.Inset)),
                        Foreground = ThemeHelper.Brush(primaryEntryAction ? tint.Accent : (entry.IsFolder ? p.T1 : p.T2)),
                        BorderBrush = ThemeHelper.Brush(primaryEntryAction ? tint.Edge : p.Line),
                        BorderThickness = new Thickness(1),
                        FontSize = 12,
                        FontWeight = primaryEntryAction ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
                        VerticalAlignment = VerticalAlignment.Center,
                        UseSystemFocusVisuals = false,
                        IsEnabled = !alreadyOwned,
                    };
                    actBtn.Click += async (_, _) =>
                    {
                        if (entry.IsFolder)
                        {
                            navStack.Push(url ?? reqSrc.Url);
                            await LoadUrlAsync(entry.Url, entry.Title);
                        }
                        else
                        {
                            actBtn.IsEnabled = false;
                            actBtn.Content = L10n.T("下载中…");
                            try
                            {
                                var b = await DownloadAndImportEntryAsync(reqSrc, entry, frac =>
                                {
                                    if (modalClosed) return;
                                    actBtn.DispatcherQueue.TryEnqueue(() =>
                                    {
                                        if (modalClosed) return;
                                        actBtn.Content = $"{Math.Round(frac * 100)}%";
                                    });
                                });
                                if (modalClosed) return;
                                actBtn.Content = L10n.T("✓ 已在书架");
                                actBtn.Background = ThemeHelper.Brush(p.Inset);
                                actBtn.Foreground = ThemeHelper.Brush(p.T2);
                                actBtn.BorderBrush = ThemeHelper.Brush(p.Line);
                                SetFooterStatus($"已导入《{b.Title}》", p.Ok);
                                onImported();
                            }
                            catch (Exception ex)
                            {
                                if (modalClosed) return;
                                actBtn.IsEnabled = true;
                                actBtn.Content = L10n.T("重试");
                                SetFooterStatus(UserErrorFormatter.Format(ex, "下载失败，请稍后重试"), p.Danger);
                            }
                        }
                    };
                    Grid.SetColumn(actBtn, 2);
                    row.Children.Add(actBtn);

                    entriesPanel.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Card),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        Child = row,
                    });
                }

                if (!string.IsNullOrEmpty(nextUrl))
                {
                    string nu = nextUrl!;
                    var moreBtn = YYChrome.MakeDialogButton("下一页 ›", () => { navStack.Push(url ?? reqSrc.Url); _ = LoadUrlAsync(nu); }, dark, _library.Prefs.Tint, "secondary", height: 30, horizontalPadding: 16);
                    moreBtn.HorizontalAlignment = HorizontalAlignment.Center;
                    moreBtn.Margin = new Thickness(0, 6, 0, 2);
                    entriesPanel.Children.Add(moreBtn);
                }

                L10n.ApplyTree(entriesPanel);
            }
            catch (OperationCanceledException) when (mySeq != loadSeq || myCts.IsCancellationRequested)
            {
                // Superseded by a newer navigation/search request
            }
            catch (Exception ex)
            {
                if (modalClosed || mySeq != loadSeq) return;
                // Keep discovered `currentSearchTpl` intact on transient network failure (#24)
                searchBox.Visibility = currentSearchTpl is not null ? Visibility.Visible : Visibility.Collapsed;
                SetFooterStatus(UserErrorFormatter.Format(ex, "读取失败，请检查网络或书库配置后重试"), p.Danger);

                var retryContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                retryContent.Children.Add(YYIcons.Make("refresh", 13, ThemeHelper.Brush(Microsoft.UI.Colors.White)));
                retryContent.Children.Add(new TextBlock { Text = L10n.T("重试"), FontSize = 13, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
                var retryBtn = YYChrome.MakeDialogButton(retryContent, () => _ = LoadUrlAsync(url, folderTitle), dark, _library.Prefs.Tint, "primary", height: 30, horizontalPadding: 16);

                var editContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                editContent.Children.Add(YYIcons.Make("pencil", 13, ThemeHelper.Brush(p.T1)));
                editContent.Children.Add(new TextBlock { Text = L10n.T("修改书库"), FontSize = 13, VerticalAlignment = VerticalAlignment.Center });
                var editBtn = YYChrome.MakeDialogButton(editContent, () =>
                {
                    editingSourceId = reqSrc.Id;
                    isFormOpen = true;
                    showAddOrEditFormAction?.Invoke();
                }, dark, _library.Prefs.Tint, "secondary", height: 30, horizontalPadding: 14);
                entriesPanel.Children.Clear();
                entriesPanel.Children.Add(BuildWorkspaceStateCard("alert-triangle", p.Warn, "无法连接到该远程书库", UserErrorFormatter.Format(ex, "请检查网络连接或书库地址后重试"), retryBtn, editBtn));
                L10n.ApplyTree(entriesPanel);
            }
        }
        loadUrlAsyncRef = LoadUrlAsync;

        void RebuildSourcesSidebar()
        {
            sidebarCountBadge.Text = sources.Count > 0 ? sources.Count.ToString() : "";
            leftSourceList.Children.Clear();

            if (sources.Count == 0)
            {
                leftSourceList.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(12, 20, 12, 20),
                    Child = new StackPanel
                    {
                        Spacing = 6,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Children =
                        {
                            YYIcons.Make("cloud", 20, ThemeHelper.Brush(p.T3)),
                            new TextBlock
                            {
                                Text = L10n.T("暂无远程书库"),
                                FontSize = 12.5,
                                FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                                Foreground = ThemeHelper.Brush(p.T2),
                                HorizontalAlignment = HorizontalAlignment.Center,
                            },
                            new TextBlock
                            {
                                Text = L10n.T("在右侧填写地址并检测连接"),
                                FontSize = 11.5,
                                Foreground = ThemeHelper.Brush(p.T3),
                                HorizontalAlignment = HorizontalAlignment.Center,
                                TextAlignment = TextAlignment.Center,
                                TextWrapping = TextWrapping.Wrap,
                            },
                        },
                    },
                });
                L10n.ApplyTree(leftSourceList);
                return;
            }

            foreach (var s in sources)
            {
                var src = s;
                bool sel = !isFormOpen && activeSrc?.Id == src.Id;
                bool isBeingEdited = isFormOpen && editingSourceId == src.Id;
                bool highlightRow = sel || isBeingEdited;

                MenuFlyout MakeSourceFlyout()
                {
                    var ctx = new MenuFlyout();
                    var editMi = new MenuFlyoutItem { Text = L10n.T("编辑此书库源") };
                    editMi.Click += (_, _) =>
                    {
                        editingSourceId = src.Id;
                        isFormOpen = true;
                        showAddOrEditFormAction?.Invoke();
                    };
                    var delMi = new MenuFlyoutItem { Text = L10n.T("移除此书库源"), Foreground = ThemeHelper.Brush(p.Danger) };
                    delMi.Click += (_, _) =>
                    {
                        RemoveSource(src.Id);
                        sources = GetSources();
                        if (activeSrc?.Id == src.Id) activeSrc = sources.FirstOrDefault();
                        navStack.Clear();
                        currentSearchTpl = null;
                        if (editingSourceId == src.Id) editingSourceId = null;
                        if (sources.Count == 0)
                        {
                            isFormOpen = true;
                            showAddOrEditFormAction?.Invoke();
                        }
                        else if (!isFormOpen)
                        {
                            RebuildSourcesSidebar();
                            _ = LoadUrlAsync();
                        }
                        else
                        {
                            RebuildSourcesSidebar();
                        }
                    };
                    ctx.Items.Add(editMi);
                    ctx.Items.Add(delMi);
                    return ctx;
                }

                var rowGrid = new Grid { ColumnSpacing = 8 };
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var indicator = new Border
                {
                    Width = 3,
                    Height = 18,
                    CornerRadius = new CornerRadius(1.5),
                    Background = ThemeHelper.Brush(tint.Accent),
                    VerticalAlignment = VerticalAlignment.Center,
                    Opacity = highlightRow ? 1.0 : 0.0,
                };
                rowGrid.Children.Add(indicator);

                var srcIcon = YYIcons.Make(
                    src.Kind == "webdav" ? "folder" : "globe",
                    13.5,
                    ThemeHelper.Brush(highlightRow ? tint.Accent : p.T2));
                srcIcon.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(srcIcon, 1);
                rowGrid.Children.Add(srcIcon);

                var labelStack = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                labelStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = src.Name,
                    FontSize = 12.5,
                    FontWeight = highlightRow ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                labelStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = src.Kind == "webdav" ? "WebDAV" : "OPDS",
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(highlightRow ? tint.Accent : p.T3),
                }));
                Grid.SetColumn(labelStack, 2);
                rowGrid.Children.Add(labelStack);

                var moreBtn = new Button();
                if (iconBtnStyle is not null) moreBtn.Style = iconBtnStyle;
                moreBtn.Width = 24;
                moreBtn.Height = 24;
                moreBtn.MinWidth = 24;
                moreBtn.MinHeight = 24;
                moreBtn.Padding = new Thickness(0);
                moreBtn.CornerRadius = new CornerRadius(5);
                moreBtn.UseSystemFocusVisuals = false;
                moreBtn.VerticalAlignment = VerticalAlignment.Center;
                moreBtn.Content = YYIcons.Make("ellipsis", 12, ThemeHelper.Brush(p.T3));
                ToolTipService.SetToolTip(moreBtn, L10n.T("更多操作"));
                moreBtn.Flyout = MakeSourceFlyout();

                var navBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    CornerRadius = new CornerRadius(6),
                    Background = highlightRow ? ThemeHelper.Brush(selectedRowBg) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(6, 7, 34, 7),
                    UseSystemFocusVisuals = false,
                    Content = rowGrid,
                    ContextFlyout = MakeSourceFlyout(),
                };
                navBtn.Click += async (_, _) =>
                {
                    activeSrc = src;
                    editingSourceId = null;
                    isFormOpen = false;
                    navStack.Clear();
                    currentSearchTpl = null;
                    rightWorkspaceHost.Content = browseView;
                    RebuildSourcesSidebar();
                    await LoadUrlAsync();
                };

                var rowWrap = new Grid();
                rowWrap.Children.Add(navBtn);
                moreBtn.HorizontalAlignment = HorizontalAlignment.Right;
                moreBtn.Margin = new Thickness(0, 0, 6, 0);
                rowWrap.Children.Add(moreBtn);
                leftSourceList.Children.Add(rowWrap);
            }

            L10n.ApplyTree(leftSourceList);
        }

        StackPanel MakeFormField(string label, FrameworkElement input)
        {
            return new StackPanel
            {
                Spacing = 5,
                Children =
                {
                    new TextBlock
                    {
                        Text = L10n.T(label),
                        FontSize = 12,
                        FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(p.T2),
                    },
                    input,
                },
            };
        }

        void ShowAddOrEditForm()
        {
            var editing = editingSourceId is not null ? sources.FirstOrDefault(x => x.Id == editingSourceId) : null;
            string selectedKind = editing?.Kind == "webdav" ? "webdav" : "opds";

            var nameIn = new TextBox
            {
                PlaceholderText = L10n.T("如 Calibre 书库（留空自动使用域名）"),
                Text = editing?.Name ?? "",
            };
            if (singleLineBoxStyle is not null) nameIn.Style = singleLineBoxStyle;

            var urlIn = new TextBox
            {
                PlaceholderText = selectedKind == "webdav"
                    ? "https://dav.example.com/dav/Books"
                    : "https://books.example.com/opds",
                Text = editing?.Url ?? "",
            };
            if (singleLineBoxStyle is not null) urlIn.Style = singleLineBoxStyle;
            L10n.Skip(urlIn);

            var userIn = new TextBox
            {
                PlaceholderText = L10n.T("需要登录时填写"),
                Text = editing?.Username ?? "",
            };
            if (singleLineBoxStyle is not null) userIn.Style = singleLineBoxStyle;

            var pwdIn = new PasswordBox
            {
                PlaceholderText = L10n.T("密码或应用专用密码"),
                Password = editing is not null ? _library.Secrets.Get($"source.{editing.Id}.password") : "",
            };
            if (passwordBoxStyle is not null) pwdIn.Style = passwordBoxStyle;

            var kindSegment = YYChrome.MakeSegmentedBar(
                [("opds", "OPDS 目录 (Calibre / Komga)"), ("webdav", "WebDAV 文件夹")],
                selectedKind,
                kind =>
                {
                    selectedKind = kind;
                    urlIn.PlaceholderText = kind == "webdav"
                        ? "https://dav.example.com/dav/Books"
                        : "https://books.example.com/opds";
                },
                dark,
                fontSize: 12,
                height: 34,
                stretch: true);

            // Inline Fluent InfoBar for validation & probe status
            var formInfoIcon = new ContentPresenter { VerticalAlignment = VerticalAlignment.Center };
            var formInfoText = L10n.Skip(new TextBlock
            {
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                VerticalAlignment = VerticalAlignment.Center,
            });
            var formInfoRow = new Grid { ColumnSpacing = 8 };
            formInfoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            formInfoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            formInfoRow.Children.Add(formInfoIcon);
            Grid.SetColumn(formInfoText, 1);
            formInfoRow.Children.Add(formInfoText);

            var formInfoBar = new Border
            {
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 8, 12, 8),
                Visibility = Visibility.Collapsed,
                Child = formInfoRow,
            };

            void ShowFormInfo(string message, string severity)
            {
                Windows.UI.Color fg, bg, edge;
                string icon;
                if (severity == "error")
                {
                    fg = p.Danger;
                    bg = dark ? Windows.UI.Color.FromArgb(40, 229, 128, 111) : Windows.UI.Color.FromArgb(24, 194, 71, 58);
                    edge = dark ? Windows.UI.Color.FromArgb(95, 229, 128, 111) : Windows.UI.Color.FromArgb(72, 194, 71, 58);
                    icon = "alert-triangle";
                }
                else if (severity == "ok")
                {
                    fg = p.Ok;
                    bg = dark ? Windows.UI.Color.FromArgb(40, 93, 187, 136) : Windows.UI.Color.FromArgb(24, 62, 155, 106);
                    edge = dark ? Windows.UI.Color.FromArgb(95, 93, 187, 136) : Windows.UI.Color.FromArgb(72, 62, 155, 106);
                    icon = "check-circle";
                }
                else
                {
                    fg = p.T2;
                    bg = p.Inset;
                    edge = p.Line;
                    icon = "cloud";
                }
                formInfoIcon.Content = YYIcons.Make(icon, 14, ThemeHelper.Brush(fg));
                formInfoText.Text = message;
                formInfoText.Foreground = ThemeHelper.Brush(fg);
                formInfoBar.Background = ThemeHelper.Brush(bg);
                formInfoBar.BorderBrush = ThemeHelper.Brush(edge);
                formInfoBar.Visibility = Visibility.Visible;
            }

            Button? submitBtn = null;
            async Task SubmitFormAsync()
            {
                string rawUrl = urlIn.Text.Trim();
                if (string.IsNullOrWhiteSpace(rawUrl))
                {
                    ShowFormInfo(L10n.T("请输入 OPDS 或 WebDAV 服务器地址。"), "error");
                    urlIn.Focus(FocusState.Programmatic);
                    return;
                }
                if (!rawUrl.StartsWith("http://", StringComparison.OrdinalIgnoreCase) &&
                    !rawUrl.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                    rawUrl = "https://" + rawUrl;
                if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out var parsedUri) || string.IsNullOrEmpty(parsedUri.Host))
                {
                    ShowFormInfo(L10n.T("地址格式不正确，请输入完整的 http(s) 链接。"), "error");
                    return;
                }

                string id = editing?.Id ?? Guid.NewGuid().ToString("N")[..10];
                string nm = string.IsNullOrWhiteSpace(nameIn.Text) ? parsedUri.Host : nameIn.Text.Trim();
                var cfg = new RemoteSourceConfig(id, nm, selectedKind, parsedUri.ToString(), userIn.Text.Trim());

                if (submitBtn is not null) submitBtn.IsEnabled = false;
                ShowFormInfo(L10n.T($"正在探测 {nm}…"), "info");
                SetFooterStatus($"正在探测 {nm}…");

                var (ok, msg) = await SaveSourceAsync(cfg, pwdIn.Password);
                if (modalClosed) return;
                if (submitBtn is not null) submitBtn.IsEnabled = true;

                if (!ok)
                {
                    ShowFormInfo(L10n.T(msg), "error");
                    SetFooterStatus(msg, p.Danger);
                    return;
                }

                SetFooterStatus(msg, p.Ok);
                sources = GetSources();
                editingSourceId = null;
                activeSrc = cfg;
                isFormOpen = false;
                navStack.Clear();
                currentSearchTpl = null;
                rightWorkspaceHost.Content = browseView;
                RebuildSourcesSidebar();
                await LoadUrlAsync();
            }

            submitBtn = YYChrome.MakeDialogButton(
                editing is not null ? "保存修改" : "检测并添加",
                () => _ = SubmitFormAsync(),
                dark,
                _library.Prefs.Tint,
                "primary",
                height: 32,
                horizontalPadding: 18);

            urlIn.KeyDown += (_, e) =>
            {
                if (e.Key == Windows.System.VirtualKey.Enter) { e.Handled = true; _ = SubmitFormAsync(); }
            };
            pwdIn.KeyDown += (_, e) =>
            {
                if (e.Key == Windows.System.VirtualKey.Enter) { e.Handled = true; _ = SubmitFormAsync(); }
            };

            var credGrid = new Grid { ColumnSpacing = 12 };
            credGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            credGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            credGrid.Children.Add(MakeFormField("账号（可选）", userIn));
            var pwdField = MakeFormField("密码（可选）", pwdIn);
            Grid.SetColumn(pwdField, 1);
            credGrid.Children.Add(pwdField);

            var formCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(18, 16, 18, 16),
                Child = new StackPanel
                {
                    Spacing = 12,
                    Children =
                    {
                        MakeFormField("书库类型", kindSegment),
                        MakeFormField("服务器地址", urlIn),
                        MakeFormField("书库名称（可选）", nameIn),
                        credGrid,
                    },
                },
            };

            var formHeaderIcon = new Border
            {
                Width = 36,
                Height = 36,
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(tint.Soft),
                BorderBrush = ThemeHelper.Brush(tint.Edge),
                BorderThickness = new Thickness(1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = YYIcons.Make(editing is not null ? "pencil" : "server", 16, ThemeHelper.Brush(tint.Accent)),
            };
            var formHeaderText = new StackPanel
            {
                Spacing = 2,
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    editing is not null
                        ? L10n.Skip(new TextBlock
                        {
                            Text = $"{L10n.T("编辑书库源")} · {editing.Name}",
                            FontSize = 14.5,
                            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                            Foreground = ThemeHelper.Brush(p.T1),
                            MaxLines = 1,
                            TextTrimming = TextTrimming.CharacterEllipsis,
                        })
                        : new TextBlock
                        {
                            Text = L10n.T("添加远程书库"),
                            FontSize = 14.5,
                            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                            Foreground = ThemeHelper.Brush(p.T1),
                        },
                    new TextBlock
                    {
                        Text = L10n.T("支持 Calibre-Web、Komga 等 OPDS 目录，或坚果云、群晖、Nextcloud 等 WebDAV 服务"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                    },
                },
            };
            var formHeader = new Grid { ColumnSpacing = 12 };
            formHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            formHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            formHeader.Children.Add(formHeaderIcon);
            Grid.SetColumn(formHeaderText, 1);
            formHeader.Children.Add(formHeaderText);

            var actionRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                HorizontalAlignment = HorizontalAlignment.Right,
            };
            if (sources.Count > 0)
            {
                actionRow.Children.Add(YYChrome.MakeDialogButton("取消", () =>
                {
                    editingSourceId = null;
                    isFormOpen = false;
                    activeSrc ??= sources.FirstOrDefault();
                    rightWorkspaceHost.Content = browseView;
                    RebuildSourcesSidebar();
                    _ = LoadUrlAsync();
                }, dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 16));
            }
            actionRow.Children.Add(submitBtn);

            var formStack = new StackPanel
            {
                Spacing = 14,
                Padding = new Thickness(24, 20, 24, 20),
                Children =
                {
                    formHeader,
                    formCard,
                    formInfoBar,
                    actionRow,
                },
            };

            rightWorkspaceHost.Content = new ScrollViewer { Content = formStack };
            SetFooterStatus(sources.Count == 0
                ? "添加后即可直接浏览并下载书籍到书架"
                : $"已连接 {sources.Count} 个远程书库");
            RebuildSourcesSidebar();
            L10n.ApplyTree(rightWorkspaceHost);
        }
        showAddOrEditFormAction = ShowAddOrEditForm;

        browseBackBtn.Click += async (_, _) =>
        {
            if (navStack.Count > 0) await LoadUrlAsync(navStack.Pop());
        };
        searchBox.KeyDown += async (_, e) =>
        {
            if (e.Key == Windows.System.VirtualKey.Enter && currentSearchTpl is not null && !string.IsNullOrWhiteSpace(searchBox.Text))
            {
                navStack.Push(activeSrc?.Url ?? "");
                await LoadUrlAsync(currentSearchTpl.Replace("{searchTerms}", Uri.EscapeDataString(searchBox.Text.Trim())));
            }
        };

        // Left sidebar header & footer button
        var sidebarAddIconBtn = MakeSubtleToolbarBtn("plus", "添加书库源", () =>
        {
            editingSourceId = null;
            isFormOpen = true;
            ShowAddOrEditForm();
        });
        sidebarAddIconBtn.Width = 26;
        sidebarAddIconBtn.Height = 26;
        sidebarAddIconBtn.MinWidth = 26;
        sidebarAddIconBtn.MinHeight = 26;

        var sidebarHeader = new Grid { Padding = new Thickness(14, 12, 10, 8) };
        sidebarHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sidebarHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sidebarHeader.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new TextBlock
                {
                    Text = L10n.T("远程书库"),
                    FontSize = 11.5,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                },
                sidebarCountBadge,
            },
        });
        Grid.SetColumn(sidebarAddIconBtn, 1);
        sidebarHeader.Children.Add(sidebarAddIconBtn);

        var addBottomBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            MinHeight = 32,
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            Foreground = ThemeHelper.Brush(p.T1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Margin = new Thickness(10, 8, 10, 12),
            UseSystemFocusVisuals = false,
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    YYIcons.Make("plus", 12, ThemeHelper.Brush(tint.Accent)),
                    new TextBlock { Text = L10n.T("添加书库源"), FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center },
                },
            },
        };
        addBottomBtn.Click += (_, _) =>
        {
            editingSourceId = null;
            isFormOpen = true;
            ShowAddOrEditForm();
        };

        var sidebarGrid = new Grid();
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        sidebarGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sidebarGrid.Children.Add(sidebarHeader);
        var leftScroll = new ScrollViewer { Content = leftSourceList };
        Grid.SetRow(leftScroll, 1);
        sidebarGrid.Children.Add(leftScroll);
        Grid.SetRow(addBottomBtn, 2);
        sidebarGrid.Children.Add(addBottomBtn);

        var sidebarSurface = new Border
        {
            Background = ThemeHelper.Brush(sidebarBg),
            Child = sidebarGrid,
        };

        var splitWorkspace = new Grid { Height = 468 };
        splitWorkspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(224) });
        splitWorkspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        splitWorkspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        splitWorkspace.Children.Add(sidebarSurface);
        var splitDivider = new Border { Width = 1, Background = ThemeHelper.Brush(p.Line) };
        Grid.SetColumn(splitDivider, 1);
        splitWorkspace.Children.Add(splitDivider);
        Grid.SetColumn(rightWorkspaceHost, 2);
        splitWorkspace.Children.Add(rightWorkspaceHost);

        if (isFormOpen)
        {
            ShowAddOrEditForm();
        }
        else
        {
            rightWorkspaceHost.Content = browseView;
            RebuildSourcesSidebar();
            _ = LoadUrlAsync();
        }

        ContentDialog? dlgRef = null;
        var doneBtn = YYChrome.MakeDialogButton("完成", () => dlgRef?.Hide(), dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 20);
        doneBtn.MinWidth = 84;
        doneBtn.HorizontalAlignment = HorizontalAlignment.Right;

        var footerGrid = new Grid { ColumnSpacing = 12 };
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footerGrid.Children.Add(footerStatusText);
        Grid.SetColumn(doneBtn, 1);
        footerGrid.Children.Add(doneBtn);

        var footerBand = new Border
        {
            Background = ThemeHelper.Brush(footerBg),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(22, 12, 22, 12),
            Child = footerGrid,
        };

        var headerWrap = new Border
        {
            Padding = new Thickness(22, 18, 22, 14),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 0, 0, 1),
            Child = YYChrome.MakeDialogHeader(
                "OPDS 与 WebDAV 远程书库",
                "连接 Calibre-Web、Komga 或 WebDAV 云端书库",
                () => dlgRef?.Hide(),
                dark,
                titleSize: 17),
        };

        var sheetBody = new StackPanel
        {
            Spacing = 0,
            Children =
            {
                headerWrap,
                splitWorkspace,
                footerBand,
            },
        };

        try
        {
            dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 760, sheetBody, maxHeight: 740, tint: _library.Prefs.Tint);
            await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
        }
        finally
        {
            modalClosed = true;
            try { loadCts?.Cancel(); loadCts?.Dispose(); } catch { }
        }
    }

    /// <summary>
    /// Probes <paramref name="cfg"/> first and only persists credentials &amp; source config when probing succeeds (#24).
    /// </summary>
    public async Task<(bool Ok, string Message)> SaveSourceAsync(
        RemoteSourceConfig cfg, string? password = null, CancellationToken ct = default)
    {
        var (ok, msg) = await ProbeSourceAsync(cfg, ct, passwordOverride: password);
        if (!ok) return (false, msg);

        if (password is not null)
            _library.Secrets.Set($"source.{cfg.Id}.password", password);

        var list = GetSources();
        int idx = list.FindIndex(x => x.Id == cfg.Id);
        if (idx >= 0) list[idx] = cfg;
        else list.Add(cfg);
        SaveSources(list);
        return (true, msg);
    }

    internal static string? ParseOpenSearchTemplate(string osXml, Uri feedBaseUri, Uri osDocUri)
    {
        var osDoc = XDocument.Parse(osXml);
        var urlEls = osDoc.Descendants()
            .Where(e => e.Name.LocalName.Equals("Url", StringComparison.OrdinalIgnoreCase) &&
                        (e.Attribute("template")?.Value.Contains("{searchTerms}", StringComparison.Ordinal) == true))
            .ToArray();
        var chosen = urlEls.FirstOrDefault(e =>
            (e.Attribute("type")?.Value ?? "").Contains("atom", StringComparison.OrdinalIgnoreCase))
            ?? urlEls.FirstOrDefault();

        if (chosen?.Attribute("template")?.Value is not string tpl || string.IsNullOrWhiteSpace(tpl))
            return null;

        string cleanTpl = tpl.Replace("&amp;", "&", StringComparison.Ordinal);
        string safePlaceholder = cleanTpl.Replace("{searchTerms}", "YYSEARCHTERMS", StringComparison.Ordinal);
        var resolved = UpgradeIfHttps(feedBaseUri, new Uri(osDocUri, safePlaceholder));
        return resolved.ToString().Replace("YYSEARCHTERMS", "{searchTerms}", StringComparison.Ordinal);
    }

    internal static bool IsAlreadyOwned(
        RemoteEntryItem entry,
        IReadOnlyList<BookSummary> shelfBooks,
        IReadOnlyDictionary<string, string>? acquiredBooks = null)
    {
        if (entry.IsFolder) return false;
        var present = shelfBooks.Where(b => b.Available && !b.Record).ToArray();
        if (acquiredBooks is not null && acquiredBooks.TryGetValue(entry.Url, out string? bookId) && present.Any(b => b.Id == bookId))
            return true;

        string entryTitle = NormalizePlain(entry.Title);
        if (string.IsNullOrEmpty(entryTitle)) return false;

        string[] entryAuthors = SplitAuthors(entry.Author)
            .Select(NormalizePlain)
            .Where(a => a.Length > 0)
            .ToArray();

        foreach (var b in present)
        {
            if (!string.Equals(NormalizePlain(b.Title), entryTitle, StringComparison.Ordinal))
                continue;

            if (entryAuthors.Length == 0 || b.Authors.Length == 0)
                return true;

            foreach (var ba in b.Authors)
            {
                string normBookAuthor = NormalizePlain(ba);
                if (normBookAuthor.Length == 0) continue;
                if (entryAuthors.Any(ea => ea == normBookAuthor || normBookAuthor.Contains(ea, StringComparison.Ordinal) || ea.Contains(normBookAuthor, StringComparison.Ordinal)))
                    return true;
            }
        }
        return false;
    }

    private static string[] SplitAuthors(string? raw) =>
        string.IsNullOrWhiteSpace(raw)
            ? []
            : raw.Split(['、', ',', '，', ';', '；', '/'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private static string NormalizePlain(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var sb = new StringBuilder(raw.Length);
        foreach (char c in raw)
        {
            if (char.IsWhiteSpace(c) || char.IsPunctuation(c) || char.IsSymbol(c)) continue;
            sb.Append(char.ToLowerInvariant(c));
        }
        return sb.ToString();
    }

    private static Uri UpgradeIfHttps(Uri baseUri, Uri target)
    {
        if (baseUri.Scheme == "https" && target.Scheme == "http" && string.Equals(baseUri.Host, target.Host, StringComparison.OrdinalIgnoreCase))
        {
            var ub = new UriBuilder(target) { Scheme = "https", Port = -1 };
            return ub.Uri;
        }
        return target;
    }

    private static string? InferFormatFromLink(string mime, string url)
    {
        if (mime.Contains("epub")) return "epub";
        if (mime.Split(';')[0].Trim() is "text/markdown" or "text/x-markdown") return "md";
        if (mime.Contains("pdf")) return "pdf";
        if (mime.Contains("mobipocket") || mime.Contains("x-mobi")) return "mobi";
        if (mime.Contains("audiobook") || mime.Contains("mp4")) return "m4b";
        if (mime.Contains("mpeg")) return "mp3";

        try
        {
            string ext = Path.GetExtension(new Uri(url).AbsolutePath).TrimStart('.').ToLowerInvariant();
            if (FormatPriority.Contains(ext)) return ext;
        }
        catch { }
        return null;
    }
}
