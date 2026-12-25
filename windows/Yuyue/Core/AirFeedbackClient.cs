using System.Net.Http;
using System.Net.Http.Headers;
using System.Reflection;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace Yuyue.Core;

/// <summary>
/// Pure .NET 8 client for single-channel AirFeedback submission (<c>POST /v1/ingest/feedback</c>).
/// Intentionally has no WinUI XAML dependencies so it can be unit-tested headlessly in <c>Yuyue.Tests</c>.
/// </summary>
public static class AirFeedbackClient
{
    public const string Endpoint = "https://apps.air.build/v1/ingest/feedback";
    public static string AppKey => ReadBuildTimeAppKey();
    public const string SupportEmail = "yuyue.app@icloud.com";
    public const int MaxMessageLength = 4000;
    public const int MailBodyMaxLength = 1500;
    public const int MaxImages = 4;
    public const uint MaxImageLongSide = 2048;
    public const int MaxImageBytes = 8_000_000;

    public const string OfflineRetryMessage = "当前未连接网络或服务暂时不可用，内容和图片已保存为草稿，请稍后重试。";
    public const string EmptySubmissionMessage = "请先填写内容或添加图片。";
    public const string UnconfiguredMessage = "当前版本暂未开通应用内反馈，请通过邮件联系开发者。";

    private static string ReadBuildTimeAppKey()
    {
        foreach (var attr in typeof(AirFeedbackClient).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>())
        {
            if (string.Equals(attr.Key, "YuyueAirAppKey", StringComparison.Ordinal))
                return (attr.Value ?? "").Trim();
        }
        return "";
    }

    public sealed record DeviceInfo(
        string AppVersion,
        string AppBuild,
        string DeviceModel,
        string OsVersion,
        string Locale);

    public sealed record SendResult(
        bool Success,
        int StatusCode,
        string? ErrorMessage);

    private static readonly HttpClient DefaultHttp = CreateDefaultHttpClient();

    private static HttpClient CreateDefaultHttpClient()
    {
        var client = new HttpClient { Timeout = System.TimeSpan.FromSeconds(60) };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Yuyue-Windows");
        return client;
    }

    /// <summary>
    /// Counts Unicode scalar values (<see cref="Rune"/>) in <paramref name="text"/>.
    /// </summary>
    public static int CodePointLength(string? text)
    {
        if (string.IsNullOrEmpty(text)) return 0;
        int count = 0;
        foreach (var _ in text.EnumerateRunes())
            count++;
        return count;
    }

    /// <summary>
    /// Clips <paramref name="text"/> to at most <paramref name="max"/> Unicode scalar values without splitting surrogate pairs.
    /// </summary>
    public static string ClipMessage(string? text, int max = MaxMessageLength)
    {
        if (string.IsNullOrEmpty(text) || max <= 0) return "";
        int count = 0;
        int utf16Index = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            if (count >= max)
                return text[..Math.Min(utf16Index, text.Length)];
            count++;
            utf16Index += rune.Utf16SequenceLength;
        }
        return text;
    }

    /// <summary>
    /// Returns true when the form can be submitted: not currently sending, and has non-whitespace text or at least one image.
    /// </summary>
    public static bool CanSubmit(string? text, int imageCount, bool sending) =>
        !sending && (!string.IsNullOrWhiteSpace(text) || imageCount > 0);

    /// <summary>
    /// Builds a <c>mailto:</c> URI prefilled with subject, trimmed user message (capped at <see cref="MailBodyMaxLength"/>),
    /// and optional device summary so users who want a reply can switch to email in one click.
    /// </summary>
    public static string BuildMailtoUri(string? subject, string? message, string? deviceSummary = null)
    {
        var parts = new List<string>(2);
        string trimmed = (message ?? "").Trim();
        if (!string.IsNullOrEmpty(trimmed))
            parts.Add(ClipMessage(trimmed, MailBodyMaxLength));
        string info = (deviceSummary ?? "").Trim();
        if (!string.IsNullOrEmpty(info))
            parts.Add("---\n" + info);

        var query = new List<string>(2);
        if (!string.IsNullOrEmpty(subject))
            query.Add("subject=" + Uri.EscapeDataString(subject));
        if (parts.Count > 0)
            query.Add("body=" + Uri.EscapeDataString(string.Join("\n\n", parts)));

        return query.Count == 0
            ? $"mailto:{SupportEmail}"
            : $"mailto:{SupportEmail}?{string.Join("&", query)}";
    }

    /// <summary>
    /// Formats support email + optional trimmed message for clipboard fallback when no mail client is installed.
    /// </summary>
    public static string BuildClipboardFollowUpText(string? message)
    {
        string trimmed = (message ?? "").Trim();
        return string.IsNullOrEmpty(trimmed)
            ? SupportEmail
            : $"{SupportEmail}\n\n{ClipMessage(trimmed, MailBodyMaxLength)}";
    }

    /// <summary>
    /// Builds the AirFeedback JSON payload with message, optional device info fields, and up to <see cref="MaxImages"/> JPEG images.
    /// </summary>
    public static string BuildPayloadJson(string? message, DeviceInfo? deviceInfo, IReadOnlyList<byte[]> jpegImages)
    {
        using var ms = new MemoryStream();
        using (var writer = new Utf8JsonWriter(ms, new JsonWriterOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
        {
            writer.WriteStartObject();
            writer.WriteString("message", ClipMessage((message ?? "").Trim()));
            writer.WriteString("appVersion", deviceInfo?.AppVersion ?? "");
            writer.WriteString("appBuild", deviceInfo?.AppBuild ?? "");
            writer.WriteString("deviceModel", deviceInfo?.DeviceModel ?? "");
            writer.WriteString("osVersion", deviceInfo?.OsVersion ?? "");
            writer.WriteString("locale", deviceInfo?.Locale ?? "");

            writer.WriteStartArray("images");
            if (jpegImages is not null)
            {
                int written = 0;
                foreach (var bytes in jpegImages)
                {
                    if (bytes is not { Length: > 0 }) continue;
                    if (written >= MaxImages) break;
                    writer.WriteStartObject();
                    writer.WriteString("mediaType", "image/jpeg");
                    writer.WriteString("data", Convert.ToBase64String(bytes));
                    writer.WriteEndObject();
                    written++;
                }
            }
            writer.WriteEndArray();

            writer.WriteEndObject();
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    /// <summary>
    /// Sends feedback via HTTP POST to AirFeedback using Bearer authentication.
    /// </summary>
    public static async Task<SendResult> SendAsync(
        string? message,
        DeviceInfo? deviceInfo,
        IReadOnlyList<byte[]> jpegImages,
        HttpClient? httpClient = null,
        string endpoint = Endpoint,
        string? appKey = null,
        CancellationToken cancellationToken = default)
    {
        int validImages = 0;
        if (jpegImages is not null)
        {
            foreach (var bytes in jpegImages)
            {
                if (bytes is { Length: > 0 }) validImages++;
            }
        }

        if (!CanSubmit(message, validImages, sending: false))
            return new SendResult(false, 0, EmptySubmissionMessage);

        string effectiveKey = (appKey ?? AppKey).Trim();
        if (string.IsNullOrEmpty(effectiveKey))
            return new SendResult(false, 0, UnconfiguredMessage);

        string payload = BuildPayloadJson(message, deviceInfo, jpegImages ?? Array.Empty<byte[]>());
        var client = httpClient ?? DefaultHttp;
        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint)
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json"),
        };
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", effectiveKey);

        try
        {
            using var resp = await client.SendAsync(req, cancellationToken).ConfigureAwait(false);
            int code = (int)resp.StatusCode;
            if (resp.IsSuccessStatusCode)
                return new SendResult(true, code, null);

            string? reason = null;
            try
            {
                string body = await resp.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
                reason = TryParseErrorReason(body);
            }
            catch { }

            return new SendResult(false, code, string.IsNullOrWhiteSpace(reason) ? OfflineRetryMessage : reason);
        }
        catch (HttpRequestException)
        {
            return new SendResult(false, 0, OfflineRetryMessage);
        }
        catch (TaskCanceledException)
        {
            return new SendResult(false, 0, OfflineRetryMessage);
        }
    }

    private static string? TryParseErrorReason(string? body)
    {
        if (string.IsNullOrWhiteSpace(body)) return null;
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                doc.RootElement.TryGetProperty("reason", out var reasonProp) &&
                reasonProp.ValueKind == JsonValueKind.String)
            {
                string? reason = reasonProp.GetString()?.Trim();
                if (!string.IsNullOrEmpty(reason)) return reason;
            }
        }
        catch { }
        return null;
    }
}
