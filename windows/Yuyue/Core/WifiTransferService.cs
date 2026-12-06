using System.Collections.Concurrent;
using System.IO.Compression;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using Yuyue.Audiobook;

namespace Yuyue.Core;

public enum WifiTransferEventKind
{
    Queued,
    Progress,
    Imported,
    Failed,
}

public sealed record WifiTransferEvent(
    WifiTransferEventKind Kind,
    string FileName,
    int ProgressPercent = 0,
    double MegabytesPerSec = 0,
    int EtaSeconds = 0,
    string? Title = null,
    string? Error = null);

/// <summary>
/// Local LAN HTTP server serving <c>Assets/Shared/wifi-page.html</c> and its resumable
/// <c>/queue</c> + <c>/chunk</c> upload endpoints without requiring administrator URL ACLs.
/// </summary>
public sealed class WifiTransferService : IDisposable
{
    private sealed class UploadEntry
    {
        public required string Id { get; init; }
        public required string Name { get; init; }
        public required long Size { get; init; }
        public required string TempPath { get; init; }
        public DateTimeOffset StartedAt { get; init; } = DateTimeOffset.UtcNow;
        public long Received;
        public long LastLoggedBytes;
        public bool Imported;
    }

    private readonly LibraryService _library;
    private readonly ConcurrentDictionary<string, UploadEntry> _uploads = new();
    private readonly string _tempDir;
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;

    public string Url { get; private set; } = "";
    public event Action<WifiTransferEvent>? TransferEvent;
    public event Action? BookImported;

    public WifiTransferService(LibraryService library)
    {
        _library = library;
        _tempDir = Path.Combine(library.DataDir, "cache", "wifi-upload");
        Directory.CreateDirectory(_tempDir);
    }

    public string Start()
    {
        Stop();
        _cts = new CancellationTokenSource();
        TcpListener? listener = null;
        try
        {
            bool port8080Busy = IPGlobalProperties.GetIPGlobalProperties()
                .GetActiveTcpListeners()
                .Any(ep => ep.Port == 8080);
            if (port8080Busy)
                throw new SocketException((int)SocketError.AddressAlreadyInUse);

            listener = new TcpListener(IPAddress.Any, 8080);
            listener.ExclusiveAddressUse = true;
            listener.Start();
        }
        catch
        {
            try { listener?.Stop(); } catch { }
            listener = new TcpListener(IPAddress.Any, 0);
            listener.ExclusiveAddressUse = true;
            listener.Start();
        }
        _listener = listener;
        int port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        string ip = GetLanIpAddress();
        Url = $"http://{ip}:{port}";
        _ = AcceptLoopAsync(_listener, _cts.Token);
        return Url;
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { }
        try { _listener?.Stop(); } catch { }
        _listener = null;
        _cts?.Dispose();
        _cts = null;
    }

    private async Task AcceptLoopAsync(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(ct); }
            catch { break; }
            _ = HandleClientAsync(client, ct);
        }
    }

    private async Task HandleClientAsync(TcpClient client, CancellationToken ct)
    {
        using (client)
        {
            try
            {
                client.ReceiveTimeout = 30_000;
                client.SendTimeout = 30_000;
                await using var stream = client.GetStream();
                var (method, target, contentLen, badContentLen, bodyPrefix) = await ReadHttpHeaderAsync(stream, ct);
                if (string.IsNullOrEmpty(method)) return;

                if (badContentLen || contentLen < 0)
                {
                    await WriteHttpResponseAsync(stream, "400 Bad Request", "text/plain", "Bad Request"u8.ToArray(), ct);
                    return;
                }

                if (!Uri.TryCreate("http://localhost" + (target.StartsWith('/') ? target : "/" + target), UriKind.Absolute, out var uri))
                {
                    await WriteHttpResponseAsync(stream, "400 Bad Request", "text/plain", "Bad Request"u8.ToArray(), ct);
                    return;
                }
                string path = uri.AbsolutePath;

                if (method == "GET" && path == "/")
                {
                    byte[] html = Encoding.UTF8.GetBytes(BuildRenderedWifiPage());
                    await WriteHttpResponseAsync(stream, "200 OK", "text/html; charset=utf-8", html, ct);
                    return;
                }

                if (contentLen > MaxBodyBytes)
                {
                    await WriteHttpResponseAsync(stream, "413 Payload Too Large", "text/plain", "Payload Too Large"u8.ToArray(), ct);
                    return;
                }

                byte[] body = await ReadBodyExactAsync(stream, contentLen, bodyPrefix, ct);

                if (method == "POST" && path == "/queue")
                {
                    using var doc = JsonDocument.Parse(body);
                    var have = new Dictionary<string, long>();
                    foreach (var el in doc.RootElement.EnumerateArray())
                    {
                        string id = el.GetProperty("id").GetString() ?? "";
                        string name = SanitizeFileName(el.GetProperty("name").GetString() ?? "book.epub");
                        long size = el.GetProperty("size").GetInt64();
                        if (!IsSafeUploadId(id) || size < 0) continue;

                        string uploadPath = ResolveUploadPath(_tempDir, id, name);
                        var entry = _uploads.GetOrAdd(id, _ => new UploadEntry
                        {
                            Id = id,
                            Name = name,
                            Size = size,
                            TempPath = uploadPath,
                        });
                        if (File.Exists(entry.TempPath)) entry.Received = new FileInfo(entry.TempPath).Length;
                        have[id] = entry.Received;
                        TransferEvent?.Invoke(new WifiTransferEvent(WifiTransferEventKind.Queued, name));
                    }
                    byte[] json = JsonSerializer.SerializeToUtf8Bytes(have);
                    await WriteHttpResponseAsync(stream, "200 OK", "application/json", json, ct);
                    return;
                }

                if (method == "PUT" && path == "/chunk")
                {
                    if (!TryParseQuery(uri.Query, out var query))
                    {
                        await WriteHttpResponseAsync(stream, "400 Bad Request", "text/plain", "Bad Request"u8.ToArray(), ct);
                        return;
                    }
                    string id = query.GetValueOrDefault("id", "");
                    if (!long.TryParse(query.GetValueOrDefault("offset", ""), out var offset) || offset < 0)
                    {
                        await WriteHttpResponseAsync(stream, "400 Bad Request", "text/plain", "Bad Request"u8.ToArray(), ct);
                        return;
                    }

                    if (!IsSafeUploadId(id) || !_uploads.TryGetValue(id, out var entry))
                    {
                        byte[] err = JsonSerializer.SerializeToUtf8Bytes(new { error = "未注册的文件队列" });
                        await WriteHttpResponseAsync(stream, "404 Not Found", "application/json", err, ct);
                        return;
                    }

                    if (entry.Imported && entry.Received >= entry.Size)
                    {
                        byte[] alreadyDone = JsonSerializer.SerializeToUtf8Bytes(new { ok = true, received = entry.Size, done = true });
                        await WriteHttpResponseAsync(stream, "200 OK", "application/json", alreadyDone, ct);
                        return;
                    }

                    if (offset != entry.Received)
                    {
                        byte[] mismatch = JsonSerializer.SerializeToUtf8Bytes(new
                        {
                            ok = false,
                            received = entry.Received,
                        });
                        await WriteHttpResponseAsync(stream, "200 OK", "application/json", mismatch, ct);
                        return;
                    }

                    string? parentDir = Path.GetDirectoryName(entry.TempPath);
                    if (!string.IsNullOrEmpty(parentDir)) Directory.CreateDirectory(parentDir);

                    await using (var fs = new FileStream(entry.TempPath, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
                    {
                        fs.Seek(offset, SeekOrigin.Begin);
                        await fs.WriteAsync(body, ct);
                        entry.Received = fs.Length;
                    }

                    double elapsedSec = Math.Max(0.05, (DateTimeOffset.UtcNow - entry.StartedAt).TotalSeconds);
                    long bytesPerSec = (long)(entry.Received / elapsedSec);
                    long remainingBytes = Math.Max(0, entry.Size - entry.Received);
                    int etaSec = bytesPerSec > 0 ? (int)Math.Ceiling((double)remainingBytes / bytesPerSec) : 0;

                    bool done = entry.Received >= entry.Size;
                    if (!done && entry.Size > 0 && entry.Received - entry.LastLoggedBytes >= 4L * 1024 * 1024)
                    {
                        entry.LastLoggedBytes = entry.Received;
                        int pct = (int)Math.Clamp(entry.Received * 100 / entry.Size, 0, 99);
                        double mbps = bytesPerSec / (1024.0 * 1024.0);
                        TransferEvent?.Invoke(new WifiTransferEvent(
                            WifiTransferEventKind.Progress,
                            entry.Name,
                            ProgressPercent: pct,
                            MegabytesPerSec: mbps,
                            EtaSeconds: etaSec));
                    }

                    string? importError = null;
                    if (done && !entry.Imported)
                    {
                        entry.Imported = true;
                        try
                        {
                            string ext = Path.GetExtension(entry.Name).ToLowerInvariant();
                            BookSummary summary;
                            if (ext == ".zip")
                            {
                                summary = await ImportZipArchiveAsync(entry.Id, entry.Name, entry.TempPath);
                            }
                            else if (AudiobookImporter.Extensions.Contains(ext))
                            {
                                summary = await AudiobookImporter.ImportFilesAsync(_library, [entry.TempPath]);
                                _library.Analytics.TrackBookImported(summary.Format.ToString(), "wifi", entry.Name);
                            }
                            else if (LibraryService.SupportedExtensions.Contains(ext))
                            {
                                summary = await _library.ImportBookWithExtrasAsync(entry.TempPath);
                                _library.Analytics.TrackBookImported(summary.Format.ToString(), "wifi", entry.Name);
                            }
                            else
                            {
                                throw new InvalidOperationException($"不支持的文件格式：{ext}");
                            }

                            TryCleanupUploadEntry(entry.TempPath);
                            TransferEvent?.Invoke(new WifiTransferEvent(
                                WifiTransferEventKind.Imported,
                                entry.Name,
                                Title: summary.Title));
                            BookImported?.Invoke();
                        }
                        catch (Exception ex)
                        {
                            importError = ex.Message;
                            TryCleanupUploadEntry(entry.TempPath);
                            TransferEvent?.Invoke(new WifiTransferEvent(
                                WifiTransferEventKind.Failed,
                                entry.Name,
                                Error: ex.Message));
                        }
                    }

                    byte[] resp = importError is not null
                        ? JsonSerializer.SerializeToUtf8Bytes(new { ok = false, received = entry.Received, error = importError })
                        : JsonSerializer.SerializeToUtf8Bytes(new { ok = true, received = entry.Received, done, bytesPerSec, etaSec });
                    await WriteHttpResponseAsync(stream, "200 OK", "application/json", resp, ct);
                    return;
                }

                await WriteHttpResponseAsync(stream, "404 Not Found", "text/plain", "Not Found"u8.ToArray(), ct);
            }
            catch { }
        }
    }

    private const long MaxBodyBytes = 16L * 1024L * 1024L;

    internal static bool IsSafeUploadId(string id)
    {
        if (string.IsNullOrEmpty(id) || id.Length > 40) return false;
        foreach (char c in id)
        {
            bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
            if (!ok) return false;
        }
        return true;
    }

    internal static string SanitizeFileName(string raw)
    {
        string name = Path.GetFileName(raw).Trim();
        if (string.IsNullOrEmpty(name)) name = "book.epub";
        foreach (char bad in Path.GetInvalidFileNameChars())
            name = name.Replace(bad, '_');
        name = name.TrimStart('.');
        return string.IsNullOrEmpty(name) ? "book.epub" : name;
    }

    internal static string ResolveUploadPath(string tempDir, string id, string rawName)
    {
        if (!IsSafeUploadId(id)) throw new ArgumentException("Invalid upload id", nameof(id));
        string safeName = SanitizeFileName(rawName);
        string rootFull = Path.GetFullPath(tempDir);
        string folder = Path.GetFullPath(Path.Combine(rootFull, id));
        string full = Path.GetFullPath(Path.Combine(folder, safeName));
        if (!full.StartsWith(rootFull + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Upload path escaped sandbox");
        return full;
    }

    internal static (bool Accepted, int StatusCode, long ExpectedOffset) ValidateChunkOffset(long offset, long received)
    {
        if (offset < 0 || offset > received)
            return (false, 409, received);
        // offset == received -> normal write; offset < received -> duplicate retry, resync client without rewriting
        return (true, 200, received);
    }

    private static void TryCleanupUploadEntry(string filePath)
    {
        try { if (File.Exists(filePath)) File.Delete(filePath); } catch { }
        try
        {
            string? dir = Path.GetDirectoryName(filePath);
            if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir) && !Directory.EnumerateFileSystemEntries(dir).Any())
                Directory.Delete(dir);
        }
        catch { }
    }

    private static string BuildRenderedWifiPage()
    {
        string templatePath = Path.Combine(AppContext.BaseDirectory, "Assets", "Shared", "wifi-page.html");
        bool en = L10n.IsEnglish;
        string dev = Environment.MachineName;
        string html = File.Exists(templatePath)
            ? File.ReadAllText(templatePath)
            : $"<!doctype html><html><body><h1>{(en ? "Yuyue · Wi-Fi Transfer" : "语阅 · Wi‑Fi 传书")}</h1></body></html>";

        return html
            .Replace("{{lang}}", en ? "en" : "zh-Hans")
            .Replace("{{title}}", en ? "Yuyue · Wi-Fi Transfer" : "语阅 · Wi‑Fi 传书")
            .Replace("{{heading}}", en ? $"Send books to {dev}" : $"传书到「{dev}」")
            .Replace("{{formats}}", en ? "EPUB, PDF, TXT, MD, MOBI, AZW3, M4B, MP3. Added straight to your shelf." : "支持 EPUB、PDF、TXT、MD、MOBI、AZW3、M4B、MP3，传输完成后自动加入书架。")
            .Replace("{{drop}}", en ? "Drop books here, or click to choose files" : "将文件拖拽到此处，或点击选择文件")
            .Replace("{{many}}", en ? "You can pick several files at once" : "支持一次选择多个文件")
            .Replace("{{sending}}", en ? "Sending" : "正在传输")
            .Replace("{{files}}", en ? "\"%d files\"" : "\"%d 个文件\"")
            .Replace("{{done}}", en ? "\"Added to shelf\"" : "\"已加入书架\"")
            .Replace("{{queued}}", en ? "\"Queued\"" : "\"排队中\"")
            .Replace("{{importing}}", en ? "\"Adding to shelf…\"" : "\"正在加入书架…\"")
            .Replace("{{gone}}", en ? $"Lost connection to {dev}. Return to Wi-Fi Transfer in Yuyue to resume." : $"与 {dev} 的连接已断开。请回到语阅的「Wi‑Fi 传书」页面，传输将自动从断点继续。")
            .Replace("{{awake}}", en ? $"Keep the Wi-Fi Transfer window open on {dev} while sending." : $"传输过程中请保持 {dev} 上的传书页面处于打开状态。");
    }

    private static async Task<(string Method, string Target, long ContentLength, bool BadContentLength, byte[] BodyPrefix)> ReadHttpHeaderAsync(
        NetworkStream stream, CancellationToken ct)
    {
        using var ms = new MemoryStream();
        byte[] buf = new byte[4096];
        int headerEnd = -1;
        while (headerEnd < 0 && ms.Length < 65536)
        {
            int r = await stream.ReadAsync(buf, ct);
            if (r <= 0) return ("", "", 0, false, Array.Empty<byte>());
            ms.Write(buf, 0, r);
            headerEnd = FindDoubleCrlf(ms.GetBuffer(), (int)ms.Length);
        }
        if (headerEnd < 0) return ("", "", 0, false, Array.Empty<byte>());

        byte[] all = ms.ToArray();
        string headerText = Encoding.ASCII.GetString(all, 0, headerEnd);
        string[] lines = headerText.Split("\r\n", StringSplitOptions.RemoveEmptyEntries);
        if (lines.Length == 0) return ("", "", 0, false, Array.Empty<byte>());

        string[] reqParts = lines[0].Split(' ');
        if (reqParts.Length < 2) return ("", "", 0, false, Array.Empty<byte>());

        long contentLen = 0;
        bool badContentLen = false;
        for (int i = 1; i < lines.Length; i++)
        {
            int colon = lines[i].IndexOf(':');
            if (colon > 0 && lines[i][..colon].Trim().Equals("Content-Length", StringComparison.OrdinalIgnoreCase))
            {
                if (!long.TryParse(lines[i][(colon + 1)..].Trim(), out contentLen) || contentLen < 0)
                    badContentLen = true;
            }
        }

        int bodyStart = headerEnd + 4;
        byte[] prefix = bodyStart < all.Length ? all[bodyStart..] : Array.Empty<byte>();
        return (reqParts[0].ToUpperInvariant(), reqParts[1], contentLen, badContentLen, prefix);
    }

    private static int FindDoubleCrlf(byte[] data, int len)
    {
        for (int i = 0; i <= len - 4; i++)
        {
            if (data[i] == '\r' && data[i + 1] == '\n' && data[i + 2] == '\r' && data[i + 3] == '\n')
                return i;
        }
        return -1;
    }

    private static async Task<byte[]> ReadBodyExactAsync(NetworkStream stream, long contentLen, byte[] prefix, CancellationToken ct)
    {
        if (contentLen <= 0) return Array.Empty<byte>();
        byte[] result = new byte[contentLen];
        int copied = (int)Math.Min(prefix.Length, contentLen);
        Array.Copy(prefix, 0, result, 0, copied);
        int offset = copied;
        while (offset < contentLen)
        {
            int r = await stream.ReadAsync(result.AsMemory(offset, (int)(contentLen - offset)), ct);
            if (r <= 0) break;
            offset += r;
        }
        return result;
    }

    private static async Task WriteHttpResponseAsync(NetworkStream stream, string status, string contentType, byte[] body, CancellationToken ct)
    {
        string hdr = $"HTTP/1.1 {status}\r\nContent-Type: {contentType}\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n";
        byte[] hdrBytes = Encoding.ASCII.GetBytes(hdr);
        await stream.WriteAsync(hdrBytes, ct);
        if (body.Length > 0) await stream.WriteAsync(body, ct);
    }

    internal static bool TryParseQuery(string query, out Dictionary<string, string> dict)
    {
        dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            foreach (var part in query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                int eq = part.IndexOf('=');
                if (eq > 0)
                {
                    string rawK = part[..eq];
                    string rawV = part[(eq + 1)..];
                    if (HasMalformedPercentEscape(rawK) || HasMalformedPercentEscape(rawV))
                        return false;
                    dict[Uri.UnescapeDataString(rawK)] = Uri.UnescapeDataString(rawV);
                }
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static bool HasMalformedPercentEscape(string s)
    {
        for (int i = 0; i < s.Length; i++)
        {
            if (s[i] == '%')
            {
                if (i + 2 >= s.Length || !Uri.IsHexDigit(s[i + 1]) || !Uri.IsHexDigit(s[i + 2]))
                    return true;
                i += 2;
            }
        }
        return false;
    }

    private async Task<BookSummary> ImportZipArchiveAsync(string uploadId, string zipFileName, string zipPath)
    {
        string stem = SanitizeFileName(Path.GetFileNameWithoutExtension(zipFileName));
        if (string.IsNullOrWhiteSpace(stem)) stem = "audiobook";
        string unzipRoot = Path.GetFullPath(Path.Combine(_tempDir, $"unzip-{uploadId}"));
        string extractDir = Path.GetFullPath(Path.Combine(unzipRoot, stem));
        Directory.CreateDirectory(extractDir);

        try
        {
            string[] audioExtracted = [];
            try { audioExtracted = await Task.Run(() => _library.Core.AudiobookUnzip(zipPath, extractDir)); }
            catch { }

            if (audioExtracted.Length > 0)
                return await AudiobookImporter.ImportFilesAsync(_library, audioExtracted);

            var extractedBooks = new List<string>();
            var extractedAudios = new List<string>();
            using (var archive = ZipFile.OpenRead(zipPath))
            {
                foreach (var zae in archive.Entries)
                {
                    if (string.IsNullOrEmpty(zae.Name) || zae.Name.StartsWith('.')) continue;
                    string ext = Path.GetExtension(zae.Name).ToLowerInvariant();
                    bool isEbook = LibraryService.SupportedExtensions.Contains(ext);
                    bool isAudio = AudiobookImporter.Extensions.Contains(ext);
                    if (!isEbook && !isAudio) continue;

                    string safeEntry = SanitizeFileName(zae.Name);
                    string dest = Path.GetFullPath(Path.Combine(extractDir, safeEntry));
                    if (!dest.StartsWith(extractDir + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                        continue;
                    if (File.Exists(dest))
                        dest = Path.Combine(extractDir, $"{Path.GetFileNameWithoutExtension(safeEntry)}-{extractedBooks.Count + extractedAudios.Count + 1}{ext}");

                    zae.ExtractToFile(dest, overwrite: true);
                    if (isEbook) extractedBooks.Add(dest);
                    else extractedAudios.Add(dest);
                }
            }

            if (extractedBooks.Count > 0)
            {
                BookSummary? first = null;
                foreach (string bp in extractedBooks)
                {
                    var imported = await _library.ImportBookWithExtrasAsync(bp);
                    _library.Analytics.TrackBookImported(imported.Format.ToString(), "wifi", bp);
                    first ??= imported;
                }
                return first!;
            }

            if (extractedAudios.Count > 0)
            {
                var audioBook = await AudiobookImporter.ImportFilesAsync(_library, extractedAudios);
                _library.Analytics.TrackBookImported(audioBook.Format.ToString(), "wifi", extractedAudios[0]);
                return audioBook;
            }

            throw new InvalidOperationException("压缩包中未找到受支持的电子书或有声书文件。");
        }
        finally
        {
            try { if (Directory.Exists(unzipRoot)) Directory.Delete(unzipRoot, recursive: true); } catch { }
        }
    }

    internal static int ScoreLanCandidate(
        string adapterName,
        string adapterDescription,
        NetworkInterfaceType type,
        bool hasGateway,
        IPAddress ip)
    {
        if (ip.AddressFamily != AddressFamily.InterNetwork || IPAddress.IsLoopback(ip))
            return int.MinValue;

        byte[] b = ip.GetAddressBytes();
        // APIPA link-local 169.254.x.x
        if (b[0] == 169 && b[1] == 254)
            return -1000;

        int score = 0;
        string meta = $"{adapterName} {adapterDescription}";
        string[] virtualTokens =
        [
            "vEthernet", "WSL", "Hyper-V", "Docker", "VMware", "VirtualBox",
            "Virtual", "ZeroTier", "Tailscale", "Loopback", "Npcap", "Bluetooth",
        ];
        if (virtualTokens.Any(tok => meta.Contains(tok, StringComparison.OrdinalIgnoreCase))
            || System.Text.RegularExpressions.Regex.IsMatch(
                meta,
                @"(?<![A-Za-z0-9])(TUN|VPN|TAP)(?![A-Za-z0-9])",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase))
            score -= 500;

        score += type switch
        {
            NetworkInterfaceType.Wireless80211 => 200,
            NetworkInterfaceType.Ethernet or NetworkInterfaceType.GigabitEthernet
                or NetworkInterfaceType.FastEthernetFx or NetworkInterfaceType.FastEthernetT => 160,
            _ => 20,
        };

        if (hasGateway)
            score += 120;

        if (b[0] == 192 && b[1] == 168)
            score += 150;
        else if (b[0] == 10)
            score += 130;
        else if (b[0] == 172 && b[1] >= 16 && b[1] <= 31)
            score += 30;
        else if (b[0] == 100 && b[1] >= 64 && b[1] <= 127)
            score -= 100;

        return score;
    }

    private static string GetLanIpAddress()
    {
        try
        {
            string? bestIp = null;
            int bestScore = int.MinValue;

            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up ||
                    ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel)
                    continue;

                var props = ni.GetIPProperties();
                bool hasGateway = props.GatewayAddresses.Any(g =>
                    g.Address.AddressFamily == AddressFamily.InterNetwork &&
                    !g.Address.Equals(IPAddress.Any));

                foreach (var ua in props.UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork || IPAddress.IsLoopback(ua.Address))
                        continue;

                    int sc = ScoreLanCandidate(ni.Name, ni.Description, ni.NetworkInterfaceType, hasGateway, ua.Address);
                    if (sc > bestScore)
                    {
                        bestScore = sc;
                        bestIp = ua.Address.ToString();
                    }
                }
            }

            if (!string.IsNullOrEmpty(bestIp))
                return bestIp;
        }
        catch { }
        return "127.0.0.1";
    }

    public void Dispose() => Stop();
}
