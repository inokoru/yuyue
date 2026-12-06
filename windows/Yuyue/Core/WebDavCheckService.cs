using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Windows.System;
using Windows.UI;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Yuyue.Design;

namespace Yuyue.Core;

public enum WebDavStepState
{
    Ok,
    Warn,
    Bad,
    Running,
    Untested,
}

public sealed record PinnedCertInfo(
    string HostPort,
    string Subject,
    string Issuer,
    DateTimeOffset NotBefore,
    DateTimeOffset NotAfter,
    string Sha256)
{
    public string FormattedFingerprint => WebDavCheckService.FormatFingerprint(Sha256);
    public string ShortFingerprint => WebDavCheckService.ShortFingerprint(Sha256);
}

public sealed record WebDavCheckStep(
    string Title,
    WebDavStepState State,
    string Detail,
    string? FixHint = null,
    string? FixLinkLabel = null,
    string? FixLinkUrl = null,
    string? ServerDetail = null,
    PinnedCertInfo? UntrustedCert = null);

public sealed record WebDavCheckReport(
    bool AllPassed,
    double ElapsedSeconds,
    IReadOnlyList<WebDavCheckStep> Steps);

/// <summary>
/// 1:1 port of <c>apple/Yuyue/App/WebDAVCheck.swift</c> + <c>WebDAVCheckCard.swift</c>:
/// Sequential 4-step diagnostic (<c>能连上服务器</c> → <c>证书有效</c> → <c>账号和密码对</c> → <c>文件夹能读写</c>),
/// streaming live step transitions via <c>onProgress</c>, stopping at the first failing step while leaving
/// remaining steps as <c>Untested</c>, disposing TLS certificates deterministically, and distinguishing
/// user cancellation from network timeouts.
/// </summary>
public static class WebDavCheckService
{
    public static string? NormalizeSha256(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string cleaned = raw.Trim().Replace(":", "").Replace(" ", "").ToLowerInvariant();
        if (cleaned.Length != 64) return null;
        foreach (char c in cleaned)
        {
            bool hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
            if (!hex) return null;
        }
        return cleaned;
    }

    public static string FormatFingerprint(string sha256)
    {
        string norm = (NormalizeSha256(sha256) ?? sha256).ToUpperInvariant();
        var sb = new StringBuilder(norm.Length + norm.Length / 2);
        for (int i = 0; i < norm.Length; i += 2)
        {
            if (i > 0) sb.Append(':');
            sb.Append(norm.AsSpan(i, Math.Min(2, norm.Length - i)));
        }
        return sb.ToString();
    }

    public static string ShortFingerprint(string sha256)
    {
        string full = FormatFingerprint(sha256);
        return full.Length > 23 ? full[..23] + "…" : full;
    }

    public static string? CanonicalHostPort(Uri? uri)
    {
        if (uri is null || !uri.IsAbsoluteUri) return null;
        string scheme = uri.Scheme.ToLowerInvariant();
        if (scheme is not ("http" or "https")) return null;
        string host = uri.Host.TrimEnd('.').ToLowerInvariant();
        if (string.IsNullOrEmpty(host)) return null;
        int port = uri.Port > 0 ? uri.Port : (scheme == "https" ? 443 : 80);
        string formattedHost = host.Contains(':') && !host.StartsWith('[') ? $"[{host}]" : host;
        return $"{formattedHost}:{port}";
    }

    public static string? ExtractServerDetail(string? body, string? mediaType)
    {
        if (string.IsNullOrWhiteSpace(body)) return null;
        if (!string.IsNullOrEmpty(mediaType) && mediaType.Contains("html", StringComparison.OrdinalIgnoreCase))
            return null;
        string trimmed = body.Trim();
        if (trimmed.StartsWith("<!doctype", StringComparison.OrdinalIgnoreCase) ||
            trimmed.StartsWith("<html", StringComparison.OrdinalIgnoreCase))
            return null;
        string collapsed = string.Join(' ', trimmed.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (string.IsNullOrEmpty(collapsed)) return null;
        return collapsed.Length > 140 ? collapsed[..140] + "…" : collapsed;
    }

    /// <summary>
    /// Validates TLS certificates using standard OS verification first, and only permits a
    /// non-system certificate when its leaf SHA-256 strictly matches the user-approved pin for
    /// the exact target <c>host:port</c>.
    /// </summary>
    public static bool ValidateCertificate(
        X509Certificate? cert,
        SslPolicyErrors errors,
        Uri targetUri,
        string? pinnedHostPort,
        string? pinnedSha256,
        out bool matchedPin)
    {
        matchedPin = false;
        if (errors == SslPolicyErrors.None) return true;
        if (cert is null) return false;
        if (!string.Equals(targetUri.Scheme, "https", StringComparison.OrdinalIgnoreCase)) return false;

        string? normPin = NormalizeSha256(pinnedSha256);
        string? targetHostPort = CanonicalHostPort(targetUri);
        if (normPin is null || string.IsNullOrWhiteSpace(pinnedHostPort) || targetHostPort is null)
            return false;
        if (!string.Equals(targetHostPort, pinnedHostPort.Trim(), StringComparison.OrdinalIgnoreCase))
            return false;

        using var x509 = new X509Certificate2(cert);
        string actual = x509.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant();
        if (actual.Length != normPin.Length) return false;
        bool equal = CryptographicOperations.FixedTimeEquals(
            Encoding.ASCII.GetBytes(actual),
            Encoding.ASCII.GetBytes(normPin));
        if (equal) matchedPin = true;
        return equal;
    }

    private static PinnedCertInfo ToCertInfo(X509Certificate2 cert, string hostPort)
    {
        string subject = cert.GetNameInfo(X509NameType.SimpleName, false);
        if (string.IsNullOrWhiteSpace(subject)) subject = cert.Subject;
        string issuer = cert.GetNameInfo(X509NameType.SimpleName, true);
        if (string.IsNullOrWhiteSpace(issuer)) issuer = cert.Issuer;
        return new PinnedCertInfo(
            hostPort,
            subject,
            issuer,
            new DateTimeOffset(cert.NotBefore.ToUniversalTime()),
            new DateTimeOffset(cert.NotAfter.ToUniversalTime()),
            cert.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant());
    }

    public static async Task<WebDavCheckReport> RunAsync(
        string rawUrl,
        string username,
        string password,
        string rawFolder,
        CancellationToken ct = default,
        Action<IReadOnlyList<WebDavCheckStep>>? onProgress = null,
        string? trustedCertSha256 = null,
        string? trustedCertHost = null)
    {
        var sw = Stopwatch.StartNew();
        var steps = new WebDavCheckStep[4]
        {
            new("服务器连接", WebDavStepState.Untested, "待检测…"),
            new("证书有效", WebDavStepState.Untested, "待检测…"),
            new("账号验证", WebDavStepState.Untested, "待检测…"),
            new("目录读写权限", WebDavStepState.Untested, "待检测…"),
        };

        void Emit() => onProgress?.Invoke((WebDavCheckStep[])steps.Clone());

        string url = rawUrl.Trim();
        if (!url.EndsWith('/')) url += "/";
        if (!Uri.TryCreate(url, UriKind.Absolute, out var baseUri) ||
            (baseUri.Scheme != "https" && baseUri.Scheme != "http"))
        {
            steps[0] = new("服务器连接", WebDavStepState.Bad, "地址格式不正确", "请填写完整的 https:// 或 http:// WebDAV 服务器地址。");
            steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
            steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
            steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
            Emit();
            return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
        }

        string hostPort = CanonicalHostPort(baseUri) ?? baseUri.Host;
        bool hadPinForHost = !string.IsNullOrWhiteSpace(trustedCertHost)
            && NormalizeSha256(trustedCertSha256) is not null
            && string.Equals(trustedCertHost.Trim(), hostPort, StringComparison.OrdinalIgnoreCase);

        X509Certificate2? leafCert = null;
        SslPolicyErrors sslErrors = SslPolicyErrors.None;
        bool matchedPin = false;

        try
        {
            using var handler = new SocketsHttpHandler
            {
                ConnectTimeout = System.TimeSpan.FromSeconds(15),
                SslOptions = new SslClientAuthenticationOptions
                {
                    RemoteCertificateValidationCallback = (_, cert, _, errors) =>
                    {
                        leafCert?.Dispose();
                        leafCert = cert is not null ? new X509Certificate2(cert) : null;
                        sslErrors = errors;
                        bool ok = ValidateCertificate(cert, errors, baseUri, trustedCertHost, trustedCertSha256, out bool pinHit);
                        if (pinHit) matchedPin = true;
                        return ok;
                    },
                },
            };
            using var client = new HttpClient(handler) { Timeout = System.TimeSpan.FromSeconds(20) };
            client.DefaultRequestHeaders.UserAgent.ParseAdd("Yuyue/0.1");

            // Step 1 & 2: OPTIONS + TLS Certificate
            steps[0] = new("服务器连接", WebDavStepState.Running, "正在连接…");
            Emit();

            var stepSw = Stopwatch.StartNew();
            try
            {
                using var optReq = new HttpRequestMessage(HttpMethod.Options, baseUri);
                using var optResp = await client.SendAsync(optReq, ct);
                steps[0] = new("服务器连接", WebDavStepState.Ok, $"{Math.Max(1, stepSw.ElapsedMilliseconds)} ms");
                Emit();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[0] = new("服务器连接", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (HttpRequestException) when (sslErrors != SslPolicyErrors.None)
            {
                steps[0] = new("服务器连接", WebDavStepState.Ok, $"{Math.Max(1, stepSw.ElapsedMilliseconds)} ms");
                var certInfo = leafCert is not null ? ToCertInfo(leafCert, hostPort) : null;
                string certDetail = hadPinForHost
                    ? "证书已变更（指纹不一致）"
                    : (sslErrors.HasFlag(SslPolicyErrors.RemoteCertificateNameMismatch) ? "证书域名不匹配" : "证书不受信任");
                string certHint = hadPinForHost
                    ? $"这台服务器的证书和之前信任的指纹不一致；核对下方 SHA-256 指纹无误后再重新信任 {hostPort}。"
                    : (certInfo is not null
                        ? $"服务器的 HTTPS 证书不受系统信任。若这是你自建的内网服务，核对下方 SHA-256 指纹后，可仅对 {hostPort} 信任这张证书。"
                        : "服务器的 HTTPS 证书过期或为自签名证书；建议使用 Let's Encrypt 等受系统信任的证书，或在局域网使用 http:// 地址。");
                steps[1] = new("证书有效", WebDavStepState.Bad, certDetail, certHint, UntrustedCert: certInfo);
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (TaskCanceledException)
            {
                steps[0] = new("服务器连接", WebDavStepState.Bad, "连接超时", "15 秒内没有收到响应，请检查服务器地址、端口或网络连接。");
                steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (Exception ex)
            {
                steps[0] = new("服务器连接", WebDavStepState.Bad, "无法连接", $"无法连接 {baseUri.Host}：{ex.Message}");
                steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }

            if (baseUri.Scheme == "http")
            {
                steps[1] = new("未加密（http）", WebDavStepState.Warn, "局域网可用 · 明文传输");
            }
            else if (matchedPin)
            {
                string fp = leafCert is not null
                    ? ShortFingerprint(leafCert.GetCertHashString(HashAlgorithmName.SHA256))
                    : "已钉扎";
                steps[1] = new("已信任自定义证书", WebDavStepState.Ok, fp);
            }
            else
            {
                string expiry = leafCert is not null
                    ? $"到 {leafCert.NotAfter:yyyy 年 M 月}"
                    : "已验证";
                steps[1] = new("证书有效", WebDavStepState.Ok, expiry);
            }
            steps[2] = new("账号验证", WebDavStepState.Running, "正在验证…");
            Emit();

            AuthenticationHeaderValue? authHeader = !string.IsNullOrEmpty(username)
                ? new AuthenticationHeaderValue("Basic", Convert.ToBase64String(Encoding.UTF8.GetBytes($"{username}:{password}")))
                : null;

            const string propBodyXml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>";

            // Step 3: PROPFIND Depth: 0
            try
            {
                using var propReq = new HttpRequestMessage(new HttpMethod("PROPFIND"), baseUri);
                if (authHeader is not null) propReq.Headers.Authorization = authHeader;
                propReq.Headers.Add("Depth", "0");
                propReq.Content = new StringContent(propBodyXml, Encoding.UTF8, "application/xml");
                using var propResp = await client.SendAsync(propReq, ct);
                int code = (int)propResp.StatusCode;
                string? propDetail = code >= 400
                    ? ExtractServerDetail(await propResp.Content.ReadAsStringAsync(ct), propResp.Content.Headers.ContentType?.MediaType)
                    : null;

                if (code is 401 or 403)
                {
                    bool jgy = baseUri.Host.Contains("jianguoyun", StringComparison.OrdinalIgnoreCase);
                    steps[2] = new(
                        "账号验证",
                        WebDavStepState.Bad,
                        $"认证被拒绝 ({code})",
                        jgy
                            ? "坚果云第三方 WebDAV 必须使用「应用密码」，不能直接填写登录密码。"
                            : "请检查用户名与密码；若开启了两步验证请生成「应用密码」；OpenList / AList 需勾选「WebDAV 读取」与「WebDAV 管理」。",
                        jgy ? "打开坚果云安全设置 ↗" : null,
                        jgy ? "https://www.jianguoyun.com/d/account#safe" : null,
                        ServerDetail: propDetail);
                    steps[3] = steps[3] with { Detail = "跳过（需先验证账号）" };
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }
                if (code is 404 or 405)
                {
                    steps[2] = new(
                        "账号验证",
                        WebDavStepState.Bad,
                        $"不是 WebDAV 入口 (PROPFIND {code})",
                        "地址路径多半不对，或反代拦截了 PROPFIND。坚果云填 …/dav/；OpenList / AList 填到具体网盘目录（如 http://地址:5244/dav/百度网盘/）；Nextcloud 填 …/remote.php/dav/files/用户名/。",
                        ServerDetail: propDetail);
                    steps[3] = steps[3] with { Detail = "跳过（需先验证账号）" };
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }
                if (code >= 400)
                {
                    steps[2] = new("账号验证", WebDavStepState.Bad, $"服务器返回 HTTP {code}", "请检查服务器 WebDAV 服务是否正常运行。", ServerDetail: propDetail);
                    steps[3] = steps[3] with { Detail = "跳过（需先验证账号）" };
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }

                steps[2] = new("账号验证", WebDavStepState.Ok, "已通过");
                steps[3] = new("目录读写权限", WebDavStepState.Running, "正在测试读写…");
                Emit();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[2] = new("账号验证", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (TaskCanceledException)
            {
                steps[2] = new("账号验证", WebDavStepState.Bad, "验证超时", "服务器在验证账号时响应超时，请稍后再试。");
                steps[3] = steps[3] with { Detail = "跳过（需先验证账号）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (Exception ex)
            {
                steps[2] = new("账号验证", WebDavStepState.Bad, "校验出错", ex.Message);
                steps[3] = steps[3] with { Detail = "跳过（需先验证账号）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }

            // Step 4: Nested segment-by-segment MKCOL + 405 disambiguation + PUT + DELETE
            string folderName = string.IsNullOrWhiteSpace(rawFolder) ? "yuyue" : rawFolder.Trim().Replace('\\', '/').Trim('/');
            string[] segs = folderName.Split('/', StringSplitOptions.RemoveEmptyEntries);
            string escapedRel = string.Join("/", segs.Select(Uri.EscapeDataString));
            var folderUri = segs.Length == 0 ? baseUri : new Uri(baseUri, escapedRel + "/");
            string probeFile = $".yuyue-check-{Guid.NewGuid().ToString("N")[..8]}";
            var probeUri = new Uri(folderUri, probeFile);

            try
            {
                string acc = "";
                bool sawFinalMkcol405 = false;
                string? mkcolDetail = null;
                for (int i = 0; i < segs.Length; i++)
                {
                    string seg = segs[i];
                    bool isLast = i == segs.Length - 1;
                    acc = string.IsNullOrEmpty(acc) ? Uri.EscapeDataString(seg) : $"{acc}/{Uri.EscapeDataString(seg)}";
                    var segUri = new Uri(baseUri, acc + "/");
                    using var mkReq = new HttpRequestMessage(new HttpMethod("MKCOL"), segUri);
                    if (authHeader is not null) mkReq.Headers.Authorization = authHeader;
                    using var mkResp = await client.SendAsync(mkReq, ct);
                    int mkCode = (int)mkResp.StatusCode;
                    string? detail = mkCode >= 400
                        ? ExtractServerDetail(await mkResp.Content.ReadAsStringAsync(ct), mkResp.Content.Headers.ContentType?.MediaType)
                        : null;
                    if (mkCode is >= 200 and < 300) continue;
                    if (mkCode == 405)
                    {
                        if (isLast) { sawFinalMkcol405 = true; mkcolDetail = detail; }
                        continue;
                    }
                    if (!isLast && mkCode is 301 or 403) continue;
                    if (mkCode == 507)
                    {
                        steps[3] = new("目录读写权限", WebDavStepState.Bad, "网盘空间不足 (507)", "云盘剩余空间不足，请清理后再开启同步。");
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                    if (mkCode == 409)
                    {
                        steps[3] = new("目录读写权限", WebDavStepState.Bad, "上级路径不存在 (MKCOL 409)", $"无法创建目录「/{folderName}/」，请检查文件夹层级。", ServerDetail: detail);
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                    if (mkCode is 401 or 403)
                    {
                        steps[3] = new("目录读写权限", WebDavStepState.Bad, $"没有创建目录权限 (MKCOL {mkCode})", "请在网盘或 OpenList / AList 后台开启「WebDAV 管理」和创建目录权限，或先手动创建目标目录。", ServerDetail: detail);
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                    steps[3] = new("目录读写权限", WebDavStepState.Bad, $"无法创建目录 (MKCOL {mkCode})", "服务器拒绝创建同步目录，请检查路径权限或查看服务端日志。", ServerDetail: detail);
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }

                // Disambiguate MKCOL 405 ("already exists" vs "MKCOL not allowed on this path")
                if (sawFinalMkcol405)
                {
                    using var vReq = new HttpRequestMessage(new HttpMethod("PROPFIND"), folderUri);
                    if (authHeader is not null) vReq.Headers.Authorization = authHeader;
                    vReq.Headers.Add("Depth", "0");
                    vReq.Content = new StringContent(propBodyXml, Encoding.UTF8, "application/xml");
                    using var vResp = await client.SendAsync(vReq, ct);
                    int vCode = (int)vResp.StatusCode;
                    if (vCode < 200 || vCode >= 300)
                    {
                        string? vDetail = ExtractServerDetail(await vResp.Content.ReadAsStringAsync(ct), vResp.Content.Headers.ContentType?.MediaType);
                        steps[3] = new(
                            "目录读写权限",
                            WebDavStepState.Bad,
                            "无法创建目录 (MKCOL 405)",
                            "服务器拒绝在此路径创建文件夹（HTTP 405）。若用 OpenList / AList，不能直接建在虚拟根目录 /dav/ 下，请把地址填到具体挂载的网盘子目录（如 …/dav/百度网盘/），并开启「WebDAV 管理」和「创建目录」权限。",
                            ServerDetail: mkcolDetail ?? vDetail);
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                }

                using (var putReq = new HttpRequestMessage(HttpMethod.Put, probeUri))
                {
                    if (authHeader is not null) putReq.Headers.Authorization = authHeader;
                    putReq.Content = new ByteArrayContent("ok"u8.ToArray());
                    using var putResp = await client.SendAsync(putReq, ct);
                    int pCode = (int)putResp.StatusCode;
                    if (pCode == 507)
                    {
                        steps[3] = new("目录读写权限", WebDavStepState.Bad, "网盘空间不足 (507)", "云盘剩余空间不足，请清理后再试。");
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                    if (pCode < 200 || pCode >= 300)
                    {
                        string? pDetail = ExtractServerDetail(await putResp.Content.ReadAsStringAsync(ct), putResp.Content.Headers.ContentType?.MediaType);
                        if (pCode == 405)
                        {
                            steps[3] = new(
                                "目录读写权限",
                                WebDavStepState.Bad,
                                "无法写入文件 (PUT 405)",
                                "服务器拒绝写入文件（HTTP 405）。若用 OpenList / AList：① 地址需指向具体挂载的网盘子目录（不能直接写进 /dav/ 虚拟根）；② 账号需开启「WebDAV 管理」和上传权限；③ 若后端为百度网盘等，查看 OpenList 日志确认底层写入是否受限；④ 若有反代，请放行 PUT。",
                                ServerDetail: pDetail);
                        }
                        else
                        {
                            steps[3] = new("目录读写权限", WebDavStepState.Bad, $"无法写入 (PUT {pCode})", $"账号对「/{folderName}/」没有写入权限，请在网盘或 OpenList 后台开启读写与「WebDAV 管理」权限。", ServerDetail: pDetail);
                        }
                        Emit();
                        return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                    }
                }

                using (var delReq = new HttpRequestMessage(HttpMethod.Delete, probeUri))
                {
                    if (authHeader is not null) delReq.Headers.Authorization = authHeader;
                    using var _ = await client.SendAsync(delReq, ct);
                }

                steps[3] = new("目录读写权限", WebDavStepState.Ok, $"/{folderName}/ 可正常读写");
                Emit();
                return new WebDavCheckReport(true, sw.Elapsed.TotalSeconds, steps);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[3] = new("目录读写权限", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (TaskCanceledException)
            {
                steps[3] = new("目录读写权限", WebDavStepState.Bad, "读写测试超时", "写入探测文件超时，请检查网络连接或服务器负载。");
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (Exception ex)
            {
                steps[3] = new("目录读写权限", WebDavStepState.Bad, "读写测试失败", ex.Message);
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
        }
        finally
        {
            leafCert?.Dispose();
        }
    }

    public static async Task<WebDavCheckReport> RunS3Async(
        S3Config config,
        CancellationToken ct = default,
        Action<IReadOnlyList<WebDavCheckStep>>? onProgress = null)
    {
        var sw = Stopwatch.StartNew();
        var steps = new WebDavCheckStep[4]
        {
            new("接入点连接", WebDavStepState.Untested, "待检测…"),
            new("证书有效", WebDavStepState.Untested, "待检测…"),
            new("凭证和存储桶有效", WebDavStepState.Untested, "待检测…"),
            new("目录读写权限", WebDavStepState.Untested, "待检测…"),
        };

        void Emit() => onProgress?.Invoke((WebDavCheckStep[])steps.Clone());

        S3ResolvedEndpoint resolved;
        try
        {
            resolved = YuyueCoreMethods.S3ResolveEndpoint(config);
        }
        catch (Exception ex)
        {
            steps[0] = new("接入点连接", WebDavStepState.Bad, "配置格式有误", $"请检查接入点地址（需以 https:// 或 http:// 开头）和存储桶名：{ex.Message}");
            steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
            steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
            steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
            Emit();
            return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
        }

        string scheme = resolved.Endpoint.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ? "http" : "https";
        var probeUri = new Uri($"{scheme}://{resolved.Host}/");

        X509Certificate2? leafCert = null;
        System.Net.Security.SslPolicyErrors sslErrors = System.Net.Security.SslPolicyErrors.None;

        try
        {
            using var handler = new SocketsHttpHandler
            {
                ConnectTimeout = System.TimeSpan.FromSeconds(15),
                SslOptions = new System.Net.Security.SslClientAuthenticationOptions
                {
                    RemoteCertificateValidationCallback = (_, cert, _, errors) =>
                    {
                        leafCert?.Dispose();
                        leafCert = cert is not null ? new X509Certificate2(cert) : null;
                        sslErrors = errors;
                        return errors == System.Net.Security.SslPolicyErrors.None;
                    },
                },
            };
            using var client = new HttpClient(handler) { Timeout = System.TimeSpan.FromSeconds(20) };

            // Step 1 & 2: HEAD reachability + TLS certificate
            steps[0] = new("接入点连接", WebDavStepState.Running, "正在连接…");
            Emit();

            var stepSw = Stopwatch.StartNew();
            try
            {
                using var headReq = new HttpRequestMessage(HttpMethod.Head, probeUri);
                headReq.Headers.TryAddWithoutValidation("User-Agent", resolved.UserAgent);
                using var headResp = await client.SendAsync(headReq, ct);
                steps[0] = new("接入点连接", WebDavStepState.Ok, $"{Math.Max(1, stepSw.ElapsedMilliseconds)} ms");
                Emit();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[0] = new("接入点连接", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (HttpRequestException) when (sslErrors != System.Net.Security.SslPolicyErrors.None)
            {
                steps[0] = new("接入点连接", WebDavStepState.Ok, $"{Math.Max(1, stepSw.ElapsedMilliseconds)} ms");
                steps[1] = new("证书有效", WebDavStepState.Bad, "证书不受信任", "服务器的 HTTPS 证书过期或为自签名证书；建议使用受系统信任的证书，或局域网改用 http:// 地址。");
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (TaskCanceledException)
            {
                steps[0] = new("接入点连接", WebDavStepState.Bad, "连接超时", "15 秒内没有收到响应，请检查接入点地址、端口或网络连接。");
                steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
            catch (Exception ex)
            {
                steps[0] = new("接入点连接", WebDavStepState.Bad, "无法连接", $"无法连接 {resolved.Host}：{ex.Message}");
                steps[1] = steps[1] with { Detail = "跳过（需先连接服务器）" };
                steps[2] = steps[2] with { Detail = "跳过（需先连接服务器）" };
                steps[3] = steps[3] with { Detail = "跳过（需先连接服务器）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }

            if (scheme == "http")
            {
                steps[1] = new("证书有效", WebDavStepState.Warn, "没有加密 · http，传输未加密");
            }
            else
            {
                string expiry = leafCert is not null ? $"到 {leafCert.NotAfter:yyyy 年 M 月}" : "已验证";
                steps[1] = new("证书有效", WebDavStepState.Ok, expiry);
            }
            steps[2] = new("凭证和存储桶有效", WebDavStepState.Running, "正在验证…");
            Emit();

            // Step 3: Signed ListObjectsV2 (max-keys=1)
            try
            {
                var listSigned = YuyueCoreMethods.S3SignList(config, null, 1u, 0L);
                using var listReq = SyncService.S3SyncFolder.BuildRequest(listSigned);
                using var listResp = await client.SendAsync(listReq, ct);
                if (!listResp.IsSuccessStatusCode)
                {
                    int code = (int)listResp.StatusCode;
                    string errBody = await listResp.Content.ReadAsStringAsync(ct);
                    var s3Err = YuyueCoreMethods.S3ParseError(errBody);
                    steps[2] = new(
                        "凭证和存储桶有效",
                        WebDavStepState.Bad,
                        s3Err?.Code ?? $"HTTP {code}",
                        SyncService.FormatS3Error(code, s3Err?.Code, s3Err?.Message));
                    steps[3] = steps[3] with { Detail = "跳过（需先通过校验）" };
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }

                steps[2] = new("凭证和存储桶有效", WebDavStepState.Ok, $"{config.Bucket} · {resolved.Region}");
                steps[3] = new("目录读写权限", WebDavStepState.Running, "正在测试读写…");
                Emit();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[2] = new("凭证和存储桶有效", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (Exception ex)
            {
                steps[2] = new("凭证和存储桶有效", WebDavStepState.Bad, "校验出错", ex.Message);
                steps[3] = steps[3] with { Detail = "跳过（需先通过校验）" };
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }

            // Step 4: Signed PutObject + DeleteObject probe
            string probeName = $".yuyue-check-{Guid.NewGuid().ToString("N")[..8]}";
            try
            {
                byte[] okBytes = "ok"u8.ToArray();
                string sha = YuyueCoreMethods.S3Sha256Hex(okBytes);
                var putSigned = YuyueCoreMethods.S3SignObject(config, "PUT", probeName, sha, 0L);
                using var putContent = new ByteArrayContent(okBytes);
                putContent.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
                using var putReq = SyncService.S3SyncFolder.BuildRequest(putSigned, putContent);
                using var putResp = await client.SendAsync(putReq, ct);
                if (!putResp.IsSuccessStatusCode)
                {
                    int code = (int)putResp.StatusCode;
                    string errBody = await putResp.Content.ReadAsStringAsync(ct);
                    var s3Err = YuyueCoreMethods.S3ParseError(errBody);
                    steps[3] = new(
                        "目录读写权限",
                        WebDavStepState.Bad,
                        s3Err?.Code ?? $"无法写入 ({code})",
                        "密钥缺少 PutObject 写入权限，请在云存储控制台开启读写权限。");
                    Emit();
                    return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
                }

                try
                {
                    var delSigned = YuyueCoreMethods.S3SignObject(config, "DELETE", probeName, "", 0L);
                    using var delReq = SyncService.S3SyncFolder.BuildRequest(delSigned);
                    using var delResp = await client.SendAsync(delReq, ct);
                }
                catch { }

                string pathLabel = string.IsNullOrEmpty(resolved.Prefix) ? $"/{config.Bucket}" : $"/{config.Bucket}/{resolved.Prefix}";
                steps[3] = new("目录读写权限", WebDavStepState.Ok, $"{pathLabel} 可正常读写");
                Emit();
                return new WebDavCheckReport(true, sw.Elapsed.TotalSeconds, steps);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                steps[3] = new("目录读写权限", WebDavStepState.Untested, "已取消");
                Emit();
                throw;
            }
            catch (Exception ex)
            {
                steps[3] = new("目录读写权限", WebDavStepState.Bad, "读写测试失败", ex.Message);
                Emit();
                return new WebDavCheckReport(false, sw.Elapsed.TotalSeconds, steps);
            }
        }
        finally
        {
            leafCert?.Dispose();
        }
    }

    public static UIElement BuildCheckCard(
        WebDavCheckReport report,
        YYPalette p,
        YYTintColors tint,
        Action<PinnedCertInfo>? onTrustCert = null) =>
        BuildCheckCard(report.Steps, p, tint, isRunning: false, allPassed: report.AllPassed, elapsedSeconds: report.ElapsedSeconds, onTrustCert: onTrustCert);

    public static UIElement BuildCheckCard(
        IReadOnlyList<WebDavCheckStep> steps,
        YYPalette p,
        YYTintColors tint,
        bool isRunning = true,
        bool allPassed = false,
        double elapsedSeconds = 0,
        Action<PinnedCertInfo>? onTrustCert = null)
    {
        var outer = new StackPanel { Spacing = 10 };

        var head = new Grid();
        string headline = isRunning
            ? "正在检查连接…"
            : (allPassed ? "连接检查通过" : "连接检查未通过");
        Color headFg = isRunning
            ? p.T1
            : (allPassed ? p.Ok : p.Danger);
        head.Children.Add(new TextBlock
        {
            Text = headline,
            FontSize = 12.5,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(headFg),
        });
        if (!isRunning)
        {
            head.Children.Add(new TextBlock
            {
                Text = $"刚刚 · 用了 {elapsedSeconds:0.0} 秒",
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                HorizontalAlignment = HorizontalAlignment.Right,
            });
        }
        outer.Children.Add(head);

        var timeline = new StackPanel { Spacing = 0 };
        for (int i = 0; i < steps.Count; i++)
        {
            var s = steps[i];
            bool isLast = i == steps.Count - 1;

            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var leftCol = new Grid();
            leftCol.RowDefinitions.Add(new RowDefinition { Height = new GridLength(20) });
            leftCol.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            Color badgeBg = s.State switch
            {
                WebDavStepState.Ok => Color.FromArgb(32, p.Ok.R, p.Ok.G, p.Ok.B),
                WebDavStepState.Warn => Color.FromArgb(38, 210, 145, 32),
                WebDavStepState.Bad => Color.FromArgb(32, p.Danger.R, p.Danger.G, p.Danger.B),
                WebDavStepState.Running => tint.Soft,
                _ => p.Inset,
            };
            Color badgeFg = s.State switch
            {
                WebDavStepState.Ok => p.Ok,
                WebDavStepState.Warn => Color.FromArgb(255, 196, 128, 24),
                WebDavStepState.Bad => p.Danger,
                WebDavStepState.Running => tint.Accent,
                _ => p.T3,
            };
            string badgeSym = s.State switch
            {
                WebDavStepState.Ok => "✓",
                WebDavStepState.Warn => "!",
                WebDavStepState.Bad => "✕",
                _ => "·",
            };

            UIElement badgeChild = s.State == WebDavStepState.Running
                ? new ProgressRing
                {
                    Width = 12,
                    Height = 12,
                    IsActive = true,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                }
                : new TextBlock
                {
                    Text = badgeSym,
                    FontSize = 10.5,
                    FontWeight = Microsoft.UI.Text.FontWeights.Bold,
                    Foreground = ThemeHelper.Brush(badgeFg),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                };

            var badge = new Border
            {
                Width = 19,
                Height = 19,
                CornerRadius = new CornerRadius(9.5),
                Background = ThemeHelper.Brush(badgeBg),
                BorderBrush = s.State == WebDavStepState.Untested ? ThemeHelper.Brush(p.Line) : new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(s.State == WebDavStepState.Untested ? 1 : 0),
                Child = badgeChild,
            };
            leftCol.Children.Add(badge);

            if (!isLast)
            {
                var line = new Border
                {
                    Width = 1,
                    MinHeight = 12,
                    Background = ThemeHelper.Brush(p.Line),
                    HorizontalAlignment = HorizontalAlignment.Center,
                };
                Grid.SetRow(line, 1);
                leftCol.Children.Add(line);
            }
            rowGrid.Children.Add(leftCol);

            var rightStack = new StackPanel { Spacing = 4, Padding = new Thickness(0, 1, 0, isLast ? 2 : 10) };
            var titleLine = new Grid();
            titleLine.Children.Add(new TextBlock
            {
                Text = s.Title,
                FontSize = 12,
                FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                Foreground = ThemeHelper.Brush(s.State == WebDavStepState.Untested ? p.T3 : p.T1),
            });
            titleLine.Children.Add(new TextBlock
            {
                Text = s.Detail,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(s.State == WebDavStepState.Bad ? p.Danger : (s.State == WebDavStepState.Running ? tint.Accent : p.T3)),
                HorizontalAlignment = HorizontalAlignment.Right,
            });
            rightStack.Children.Add(titleLine);

            if (!string.IsNullOrEmpty(s.FixHint))
            {
                var fixStack = new StackPanel { Spacing = 6 };
                fixStack.Children.Add(new TextBlock
                {
                    Text = s.FixHint,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });
                if (!string.IsNullOrEmpty(s.ServerDetail))
                {
                    fixStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Card),
                        Padding = new Thickness(8, 5, 8, 5),
                        Child = new TextBlock
                        {
                            Text = s.ServerDetail,
                            FontSize = 10,
                            FontFamily = new FontFamily("Consolas"),
                            Foreground = ThemeHelper.Brush(p.T3),
                            TextWrapping = TextWrapping.Wrap,
                        },
                    });
                }
                if (!string.IsNullOrEmpty(s.FixLinkLabel) && !string.IsNullOrEmpty(s.FixLinkUrl))
                {
                    var linkBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Height = 24,
                        MinHeight = 24,
                        FontSize = 11,
                        Content = s.FixLinkLabel,
                    };
                    string targetUrl = s.FixLinkUrl!;
                    linkBtn.Click += (_, _) => _ = Launcher.LaunchUriAsync(new Uri(targetUrl));
                    fixStack.Children.Add(linkBtn);
                }
                if (s.UntrustedCert is { } cert && onTrustCert is not null)
                {
                    var certBox = new StackPanel { Spacing = 3 };
                    certBox.Children.Add(new TextBlock { Text = $"主机：{cert.HostPort}", FontSize = 10.5, FontFamily = new FontFamily("Consolas"), Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap });
                    certBox.Children.Add(new TextBlock { Text = $"主题：{cert.Subject}", FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap });
                    certBox.Children.Add(new TextBlock { Text = $"颁发者：{cert.Issuer}", FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T2), TextWrapping = TextWrapping.Wrap });
                    certBox.Children.Add(new TextBlock { Text = $"有效期：{cert.NotBefore:yyyy-MM-dd} – {cert.NotAfter:yyyy-MM-dd}", FontSize = 10.5, FontFamily = new FontFamily("Consolas"), Foreground = ThemeHelper.Brush(p.T2) });
                    certBox.Children.Add(new TextBlock { Text = $"SHA-256：{cert.FormattedFingerprint}", FontSize = 10, FontFamily = new FontFamily("Consolas"), Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
                    fixStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Card),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        Padding = new Thickness(8, 6, 8, 6),
                        Child = certBox,
                    });
                    var trustBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Height = 28,
                        MinHeight = 28,
                        FontSize = 11,
                        Content = L10n.T("信任这张证书并重试"),
                    };
                    var capturedCert = cert;
                    trustBtn.Click += (_, _) => onTrustCert(capturedCert);
                    fixStack.Children.Add(trustBtn);
                }
                rightStack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(10, 8, 10, 8),
                    Margin = new Thickness(0, 2, 0, 0),
                    Child = fixStack,
                });
            }

            Grid.SetColumn(rightStack, 1);
            rowGrid.Children.Add(rightStack);
            timeline.Children.Add(rowGrid);
        }

        outer.Children.Add(timeline);
        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 10, 12, 10),
            Child = outer,
        };
    }
}
