using System.Diagnostics;
using System.Net.Http;
using System.Text;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

public sealed record TranslateSingleOutcome(
    bool Ok,
    string[] Translations,
    string? DetectedLang,
    string? Phonetic,
    TranslateDictSense[] Dict,
    int LatencyMs,
    string? ErrorMessage);

/// <summary>
/// Windows 多引擎翻译 HTTP 客户端（含 Microsoft Edge JWT 缓存、批量并发调度与结构化错误分流）。
/// </summary>
public sealed class MultiTranslateClient
{
    public static readonly MultiTranslateClient Shared = new();

    private static readonly HttpClient Http = new() { Timeout = System.TimeSpan.FromSeconds(14) };
    private readonly SemaphoreSlim _tokenLock = new(1, 1);
    private string? _edgeToken;
    private DateTimeOffset _edgeTokenExpiry = DateTimeOffset.MinValue;

    private async Task<string> FetchEdgeTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        await _tokenLock.WaitAsync(ct);
        try
        {
            if (!forceRefresh && !string.IsNullOrEmpty(_edgeToken) && _edgeTokenExpiry > DateTimeOffset.UtcNow)
                return _edgeToken;

            var spec = YuyueCoreMethods.TranslateEdgeAuthRequest();
            using var req = BuildHttpMessage(spec);
            using var resp = await Http.SendAsync(req, ct);
            string raw = await resp.Content.ReadAsStringAsync(ct);
            if (!resp.IsSuccessStatusCode || string.IsNullOrWhiteSpace(raw))
                throw new UserFacingException(L10n.Tr(
                    $"连接微软翻译服务失败（状态码 {(int)resp.StatusCode}），请稍后重试",
                    $"Unable to connect to Microsoft Translator (status {(int)resp.StatusCode}). Please try again."));

            string finalUrl = resp.RequestMessage?.RequestUri?.ToString() ?? spec.Url;
            string sessionToken = YuyueCoreMethods.TranslateParseEdgeAuthResponse(raw, finalUrl);
            _edgeToken = sessionToken;
            _edgeTokenExpiry = DateTimeOffset.UtcNow.AddMinutes(50);
            return sessionToken;
        }
        finally
        {
            _tokenLock.Release();
        }
    }

    private static HttpRequestMessage BuildHttpMessage(TranslateHttpRequest spec)
    {
        var msg = new HttpRequestMessage(new HttpMethod(spec.Method), spec.Url);
        string? contentType = null;
        foreach (var h in spec.Headers)
        {
            if (h.Name.Equals("Host", StringComparison.OrdinalIgnoreCase)) continue;
            if (h.Name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))
            {
                contentType = h.Value;
                continue;
            }
            msg.Headers.TryAddWithoutValidation(h.Name, h.Value);
        }
        if (!string.IsNullOrEmpty(spec.Body) && !spec.Method.Equals("GET", StringComparison.OrdinalIgnoreCase))
        {
            var content = new StringContent(spec.Body, Encoding.UTF8);
            if (!string.IsNullOrWhiteSpace(contentType))
            {
                content.Headers.Remove("Content-Type");
                content.Headers.TryAddWithoutValidation("Content-Type", contentType);
            }
            msg.Content = content;
        }
        return msg;
    }

    public async Task<TranslateSingleOutcome> ExecuteAsync(
        TranslateProviderConfig provider,
        TranslateCredentials credentials,
        string[] texts,
        string sourceLang,
        string targetLang,
        CancellationToken ct = default)
    {
        var sw = Stopwatch.StartNew();
        var first = await ExecuteOnceAsync(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken: false, ct);
        if (!first.Ok && provider.Kind == TranslateProviderKind.MicrosoftEdge && first.RetriableAuth)
        {
            var retried = await ExecuteOnceAsync(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken: true, ct);
            return retried.ToOutcome((int)Math.Max(1, sw.ElapsedMilliseconds));
        }
        return first.ToOutcome((int)Math.Max(1, sw.ElapsedMilliseconds));
    }

    private readonly record struct Attempt(bool Ok, TranslateParseResult? Parsed, string? ErrorMessage, bool RetriableAuth)
    {
        public TranslateSingleOutcome ToOutcome(int ms) => new(
            Ok,
            Parsed?.Translations ?? [],
            Parsed?.DetectedLang,
            Parsed?.Phonetic,
            Parsed?.Dict ?? [],
            ms,
            ErrorMessage);
    }

    private async Task<Attempt> ExecuteOnceAsync(
        TranslateProviderConfig provider,
        TranslateCredentials credentials,
        string[] texts,
        string sourceLang,
        string targetLang,
        bool forceRefreshToken,
        CancellationToken ct)
    {
        var creds = credentials;
        if (provider.Kind == TranslateProviderKind.MicrosoftEdge)
        {
            try
            {
                string token = await FetchEdgeTokenAsync(forceRefreshToken, ct);
                creds = creds with { BearerToken = token };
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                return new(false, null, UserErrorFormatter.Format(ex, "连接微软翻译服务失败，请检查网络后重试"), false);
            }
        }

        TranslateHttpRequest spec;
        try
        {
            spec = YuyueCoreMethods.TranslateBuildRequest(
                provider,
                creds,
                texts,
                sourceLang,
                targetLang,
                DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }
        catch (Exception ex)
        {
            return new(false, null, UserErrorFormatter.Format(ex, "翻译请求配置有误，请检查后重试"), false);
        }

        try
        {
            using var msg = BuildHttpMessage(spec);
            using var resp = await Http.SendAsync(msg, ct);
            ushort status = (ushort)Math.Clamp((int)resp.StatusCode, 0, 65535);
            string body = await resp.Content.ReadAsStringAsync(ct);
            var parsed = YuyueCoreMethods.TranslateParseResponse(
                provider.Kind,
                provider.ResultJsonPath,
                status,
                body,
                (uint)texts.Length);
            if (parsed.Ok)
                return new(true, parsed, null, false);
            return new(false, parsed, FormatError(parsed, status), parsed.ErrorKind == TranslateErrorKind.AuthFailed);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex)
        {
            return new(false, null, UserErrorFormatter.Format(ex, "翻译请求失败，请检查网络后重试"), false);
        }
    }

    public static string FormatError(TranslateParseResult parsed, ushort status)
    {
        string kindMsg = parsed.ErrorKind switch
        {
            TranslateErrorKind.AuthFailed => L10n.T("鉴权失败，请检查密钥配置"),
            TranslateErrorKind.RateLimited => L10n.T("请求过于频繁，请稍后重试"),
            TranslateErrorKind.QuotaExceeded => L10n.T("免费额度或账户配额已用尽"),
            TranslateErrorKind.UnsupportedLanguage => L10n.T("当前引擎不支持此语言方向"),
            TranslateErrorKind.BadRequest => L10n.T("请求参数或规则模板有误"),
            TranslateErrorKind.ServerError => L10n.T("翻译服务端暂时不可用"),
            TranslateErrorKind.InvalidResponse => L10n.T("返回格式解析失败"),
            _ => L10n.Tr($"翻译请求失败，请稍后重试（状态码 {status}）", $"Translation request failed (status {status}). Please try again."),
        };
        string? raw = parsed.ErrorMessage?.Trim();
        return string.IsNullOrEmpty(raw) ? kindMsg : $"{kindMsg}：{raw}";
    }

    public static bool SupportsNativeBatch(TranslateProviderKind kind) =>
        // Only true structured-array batch APIs belong here. `MicrosoftEdge` uses Bing Web v3
        // (`ttranslatev3`), which concatenates lines into a single URL-encoded `text` parameter
        // with a strict character limit and an LLM backend that may alter line breaks.
        kind is TranslateProviderKind.TencentTmt
            or TranslateProviderKind.VolcengineMt
            or TranslateProviderKind.DeepLFree;

    public async Task<(string?[] Results, string? Error)> TranslateBatchAsync(
        TranslateProviderConfig provider,
        TranslateCredentials creds,
        string[] texts,
        string targetLang,
        CancellationToken ct = default,
        Func<string?[], Task>? onBatch = null)
    {
        var results = new string?[texts.Length];
        if (texts.Length == 0) return (results, null);
        string? lastErr = null;

        if (SupportsNativeBatch(provider.Kind))
        {
            const int maxBatchItems = 12;
            const int maxBatchChars = 1800;
            int offset = 0;
            while (offset < texts.Length)
            {
                ct.ThrowIfCancellationRequested();
                int end = offset;
                int charCount = 0;
                while (end < texts.Length && end - offset < maxBatchItems)
                {
                    int len = texts[end]?.Length ?? 0;
                    if (end > offset && charCount + len > maxBatchChars) break;
                    charCount += len;
                    end++;
                }
                var slice = texts[offset..end];
                var res = await ExecuteAsync(provider, creds, slice, "auto", targetLang, ct);
                if (res.Ok)
                {
                    bool wrote = false;
                    for (int i = 0; i < res.Translations.Length && offset + i < results.Length; i++)
                    {
                        if (!string.IsNullOrWhiteSpace(res.Translations[i]))
                        {
                            results[offset + i] = res.Translations[i];
                            wrote = true;
                        }
                    }
                    if (wrote && onBatch is not null) await onBatch((string?[])results.Clone());
                }
                else
                {
                    lastErr = res.ErrorMessage;
                    break;
                }
                offset = end;
            }
        }
        else
        {
            for (int offset = 0; offset < texts.Length; offset += 4)
            {
                ct.ThrowIfCancellationRequested();
                var slice = texts.Skip(offset).Take(4).ToArray();
                var tasks = slice.Select(t => ExecuteAsync(provider, creds, [t], "auto", targetLang, ct)).ToArray();
                var batch = await Task.WhenAll(tasks);
                bool anyOk = false;
                for (int i = 0; i < batch.Length; i++)
                {
                    if (batch[i].Ok && batch[i].Translations.Length > 0 && !string.IsNullOrWhiteSpace(batch[i].Translations[0]))
                    {
                        results[offset + i] = batch[i].Translations[0];
                        anyOk = true;
                    }
                    else if (lastErr is null)
                    {
                        lastErr = batch[i].ErrorMessage;
                    }
                }
                if (!anyOk) break;
                if (onBatch is not null) await onBatch((string?[])results.Clone());
            }
        }
        return (results, lastErr);
    }
}

/// <summary>
/// 并发多引擎翻译浮窗与引擎配置对话框（品牌圆点 + 极简纯图标底栏）。
/// </summary>
public static class TranslateUI
{
    public static bool IsFreeLlm(TranslateProviderKind kind) =>
        kind is TranslateProviderKind.ZhipuFree
            or TranslateProviderKind.SiliconFlowFree
            or TranslateProviderKind.XiaomiMimo;

    public static bool HasModel(TranslateProviderKind kind) =>
        kind == TranslateProviderKind.BilibiliTranslate || IsFreeLlm(kind);

    public static string ResolveLanguageLabel(string code, TranslateLanguageOption[] languages)
    {
        if (string.Equals(code, "auto", StringComparison.OrdinalIgnoreCase))
            return L10n.T("自动检测");
        foreach (var lang in languages)
        {
            if (string.Equals(lang.Code, code, StringComparison.OrdinalIgnoreCase))
                return lang.NativeName;
        }
        string lower = (code ?? "").Trim().ToLowerInvariant();
        if (lower is "zh" or "zh-cn" or "zh-sg")
            return languages.FirstOrDefault(x => x.Code == "zh-Hans")?.NativeName ?? "简体中文";
        if (lower is "zh-tw" or "zh-hk" or "zh-mo")
            return languages.FirstOrDefault(x => x.Code == "zh-Hant")?.NativeName ?? "繁體中文";
        string prefix = lower.Split('-')[0];
        return languages.FirstOrDefault(x => string.Equals(x.Code, prefix, StringComparison.OrdinalIgnoreCase))?.NativeName ?? code;
    }

    public static string ResolveTargetLang(LibraryService library, string text, string? bookLanguage)
    {
        TranslateLanguagePrefs prefs;
        try
        {
            prefs = library.GetTranslateLanguagePrefs(!L10n.IsEnglish, L10n.IsTraditional);
        }
        catch
        {
            string primary = !L10n.IsEnglish ? (L10n.IsTraditional ? "zh-Hant" : "zh-Hans") : "en";
            string secondary = !L10n.IsEnglish ? "en" : (L10n.IsTraditional ? "zh-Hant" : "zh-Hans");
            prefs = new TranslateLanguagePrefs(primary, secondary);
        }
        return YuyueCoreMethods.TranslateResolveTargetLang(text, bookLanguage, prefs.PrimaryTarget, prefs.SecondaryTarget);
    }

    public static Border CreateProviderOrb(TranslateProviderKind? kind, bool dark, double size = 20, bool companionAi = false)
    {
        (string glyph, Color tint) = companionAi
            ? ("✦", Color.FromArgb(255, 124, 58, 237))
            : kind switch
            {
                TranslateProviderKind.MicrosoftEdge => ("M", Color.FromArgb(255, 0, 131, 115)),
                TranslateProviderKind.GoogleFree => ("G", Color.FromArgb(255, 66, 133, 244)),
                TranslateProviderKind.BilibiliTranslate => ("B", Color.FromArgb(255, 251, 114, 153)),
                TranslateProviderKind.MyMemory => ("MM", Color.FromArgb(255, 13, 148, 136)),
                TranslateProviderKind.Lingva => ("L", Color.FromArgb(255, 99, 102, 241)),
                TranslateProviderKind.ZhipuFree => ("智", Color.FromArgb(255, 37, 99, 235)),
                TranslateProviderKind.SiliconFlowFree => ("硅", Color.FromArgb(255, 124, 58, 237)),
                TranslateProviderKind.XiaomiMimo => ("米", Color.FromArgb(255, 255, 105, 0)),
                TranslateProviderKind.TencentTmt => ("腾", Color.FromArgb(255, 0, 110, 255)),
                TranslateProviderKind.VolcengineMt => ("火", Color.FromArgb(255, 234, 88, 12)),
                TranslateProviderKind.BaiduFanyi => ("百", Color.FromArgb(255, 41, 50, 225)),
                TranslateProviderKind.DeepLFree => ("D", dark ? Color.FromArgb(255, 96, 165, 250) : Color.FromArgb(255, 15, 43, 70)),
                TranslateProviderKind.CustomHttp => ("{}", Color.FromArgb(255, 5, 150, 105)),
                _ => ("译", Color.FromArgb(255, 71, 85, 105)),
            };

        var bg = Color.FromArgb(dark ? (byte)56 : (byte)30, tint.R, tint.G, tint.B);
        var stroke = Color.FromArgb(dark ? (byte)92 : (byte)54, tint.R, tint.G, tint.B);
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 2),
            Background = new SolidColorBrush(bg),
            BorderBrush = new SolidColorBrush(stroke),
            BorderThickness = new Thickness(0.75),
            Child = new TextBlock
            {
                Text = glyph,
                FontSize = glyph.Length > 1 ? Math.Round(size * 0.36) : Math.Round(size * 0.48),
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(tint),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            },
        };
    }

    public static Border CreatePricingBadge(TranslatePricingInfo info, bool dark, bool compact = false)
    {
        var p = ThemeHelper.Palette(dark);
        Color tint = info.Tier switch
        {
            TranslatePricingTier.FreeNoKey or TranslatePricingTier.OfficialFree => p.Ok,
            TranslatePricingTier.LimitedFree => dark ? Color.FromArgb(255, 245, 158, 11) : Color.FromArgb(255, 217, 119, 6),
            TranslatePricingTier.FreeQuota => dark ? Color.FromArgb(255, 96, 165, 250) : Color.FromArgb(255, 37, 99, 235),
            _ => p.T2,
        };
        var bg = Color.FromArgb(dark ? (byte)52 : (byte)28, tint.R, tint.G, tint.B);
        return new Border
        {
            CornerRadius = new CornerRadius(4),
            Background = new SolidColorBrush(bg),
            Padding = compact ? new Thickness(6, 1.5, 6, 1.5) : new Thickness(7, 2, 7, 2),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = compact ? info.ShortBadge : info.Badge,
                FontSize = compact ? 9.5 : 10,
                FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(tint),
            },
        };
    }

    public static string ProviderSubtitle(LibraryService library, TranslateProviderConfig p)
    {
        var pricing = YuyueCoreMethods.TranslateProviderPricing(p.Kind);
        bool hasKey = library.GetTranslateCredentials(p.Id).ApiKey.Length > 0;
        return p.Kind switch
        {
            TranslateProviderKind.MicrosoftEdge => string.IsNullOrWhiteSpace(p.Endpoint) ? pricing.Detail : p.Endpoint,
            TranslateProviderKind.GoogleFree => string.IsNullOrWhiteSpace(p.Endpoint) ? pricing.Detail : p.Endpoint,
            TranslateProviderKind.BilibiliTranslate =>
                !string.IsNullOrWhiteSpace(p.BodyTemplate)
                    ? $"{pricing.Badge} · {p.BodyTemplate.Trim()}"
                    : (string.IsNullOrWhiteSpace(p.Endpoint) ? pricing.Detail : p.Endpoint),
            TranslateProviderKind.MyMemory => hasKey ? L10n.T("已填邮箱 · 每日 5 万字免费") : pricing.Detail,
            TranslateProviderKind.Lingva => string.IsNullOrWhiteSpace(p.Endpoint) ? "https://lingva.ml" : p.Endpoint,
            TranslateProviderKind.ZhipuFree or TranslateProviderKind.SiliconFlowFree or TranslateProviderKind.XiaomiMimo =>
                hasKey
                    ? $"{L10n.T("已填本机密钥")} · {(string.IsNullOrWhiteSpace(p.BodyTemplate) ? pricing.DefaultModel : p.BodyTemplate.Trim())}"
                    : $"{pricing.Badge} · {L10n.T("未填密钥")}",
            TranslateProviderKind.TencentTmt => hasKey ? L10n.T("腾讯云 TMT · 已配置本机密钥") : $"{pricing.Badge} · {L10n.T("未填密钥")}",
            TranslateProviderKind.VolcengineMt => hasKey ? L10n.T("火山翻译 · 已配置本机密钥") : $"{pricing.Badge} · {L10n.T("未填密钥")}",
            TranslateProviderKind.BaiduFanyi => hasKey ? L10n.T("百度翻译 · 已配置本机密钥") : $"{pricing.Badge} · {L10n.T("未填密钥")}",
            TranslateProviderKind.DeepLFree => hasKey ? L10n.T("DeepL API · 已配置本机密钥") : $"{pricing.Badge} · {L10n.T("未填密钥")}",
            TranslateProviderKind.CustomHttp => string.IsNullOrWhiteSpace(p.Endpoint) ? pricing.Detail : p.Endpoint,
            _ => pricing.Detail,
        };
    }

    public static async Task ShowMultiTranslateDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string initialText,
        string? bookLanguage,
        string bookId,
        uint currentSection,
        bool dark,
        Action<string>? showFeedback = null,
        Action? openSettings = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var languages = YuyueCoreMethods.TranslateSupportedLanguages();
        string initialTrimmed = initialText.Trim();
        string autoResolvedTarget = ResolveTargetLang(library, initialTrimmed, bookLanguage);
        string? detectedSourceLang = YuyueCoreMethods.TranslateDetectSourceLang(initialTrimmed);
        if (string.Equals(detectedSourceLang, "auto", StringComparison.OrdinalIgnoreCase))
            detectedSourceLang = null;

        var autoSourceItem = new ComboBoxItem
        {
            Content = string.IsNullOrEmpty(detectedSourceLang)
                ? L10n.T("自动检测")
                : $"{L10n.T("自动")} · {ResolveLanguageLabel(detectedSourceLang, languages)}",
        };
        var sourceCombo = new ComboBox { MinWidth = 112 };
        sourceCombo.Items.Add(autoSourceItem);
        foreach (var lang in languages) sourceCombo.Items.Add(new ComboBoxItem { Content = lang.NativeName });
        sourceCombo.SelectedIndex = 0;

        var autoTargetItem = new ComboBoxItem
        {
            Content = $"{L10n.T("自动")} · {ResolveLanguageLabel(autoResolvedTarget, languages)}",
        };
        var targetCombo = new ComboBox { MinWidth = 118 };
        targetCombo.Items.Add(autoTargetItem);
        foreach (var lang in languages) targetCombo.Items.Add(new ComboBoxItem { Content = lang.NativeName });
        targetCombo.SelectedIndex = 0;

        bool suppressComboEvents = false;
        string GetSelectedSourceLang() => sourceCombo.SelectedIndex <= 0
            ? "auto"
            : languages[Math.Clamp(sourceCombo.SelectedIndex - 1, 0, languages.Length - 1)].Code;
        string GetResolvedTargetLang(string query) => targetCombo.SelectedIndex <= 0
            ? ResolveTargetLang(library, query, bookLanguage)
            : languages[Math.Clamp(targetCombo.SelectedIndex - 1, 0, languages.Length - 1)].Code;

        var sourceBox = new TextBox
        {
            Text = initialTrimmed,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxHeight = 88,
            FontSize = 13,
        };
        var resultsStack = new StackPanel { Spacing = 0 };
        string? primaryTranslation = null;
        CancellationTokenSource? runCts = null;
        int runGen = 0;

        void CopyText(string txt, string notice)
        {
            var dp = new DataPackage();
            dp.SetText(txt);
            Clipboard.SetContent(dp);
            showFeedback?.Invoke(notice);
        }

        async Task RunAllAsync()
        {
            int myGen = ++runGen;
            var prevCts = runCts;
            var cts = new CancellationTokenSource();
            runCts = cts;
            try { prevCts?.Cancel(); prevCts?.Dispose(); } catch { }
            var ct = cts.Token;

            string query = sourceBox.Text.Trim();
            if (string.IsNullOrEmpty(query)) return;
            string sourceLang = GetSelectedSourceLang();
            string targetLang = GetResolvedTargetLang(query);
            string targetLabel = ResolveLanguageLabel(targetLang, languages);
            if (targetCombo.SelectedIndex <= 0)
                autoTargetItem.Content = $"{L10n.T("自动")} · {targetLabel}";
            if (sourceLang == "auto")
            {
                string det = YuyueCoreMethods.TranslateDetectSourceLang(query);
                detectedSourceLang = string.Equals(det, "auto", StringComparison.OrdinalIgnoreCase) ? null : det;
                autoSourceItem.Content = string.IsNullOrEmpty(detectedSourceLang)
                    ? L10n.T("自动检测")
                    : $"{L10n.T("自动")} · {ResolveLanguageLabel(detectedSourceLang, languages)}";
            }
            else
            {
                detectedSourceLang = null;
            }

            primaryTranslation = null;
            resultsStack.Children.Clear();

            // 1. Optional local MDict hit for short phrases
            if (query.Length <= 48 && query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Length <= 2)
            {
                string cleaned = query.Trim('“', '”', '"', '\'', '‘', '’', ',', '.', ';', ':', '!', '?', '(', ')');
                var hit = library.LookUpWordRich(cleaned);
                if (hit is not null && !string.IsNullOrWhiteSpace(hit.Summary))
                {
                    var dictCard = new StackPanel
                    {
                        Spacing = 4,
                        Padding = new Thickness(12, 8, 12, 8),
                        Background = ThemeHelper.Brush(p.Inset),
                    };
                    dictCard.Children.Add(new TextBlock
                    {
                        Text = $"{hit.Headword}  ·  {hit.Source}",
                        FontSize = 12,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                    });
                    dictCard.Children.Add(new TextBlock
                    {
                        Text = hit.Summary,
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T2),
                        TextWrapping = TextWrapping.Wrap,
                        MaxLines = 3,
                    });
                    resultsStack.Children.Add(dictCard);
                    resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
                }
            }

            var providers = library.GetTranslateProviders().Where(x => x.Enabled).ToArray();
            string aiMode = library.Prefs.TranslateAiMode;
            bool showAi = library.Companion.IsConfigured && !string.Equals(aiMode, "off", StringComparison.OrdinalIgnoreCase);

            if (providers.Length == 0 && !showAi)
            {
                resultsStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("尚未启用任何翻译引擎，点击右下角设置图标可开启免费翻译或配置书伴。"),
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(6, 20, 6, 20),
                });
                return;
            }

            string?[] orderedResults = new string?[providers.Length];
            string? aiResult = null;
            void RefreshPrimaryByPriority()
            {
                for (int k = 0; k < orderedResults.Length; k++)
                {
                    if (!string.IsNullOrWhiteSpace(orderedResults[k]))
                    {
                        primaryTranslation = orderedResults[k];
                        return;
                    }
                }
                primaryTranslation = !string.IsNullOrWhiteSpace(aiResult) ? aiResult : null;
            }

            for (int i = 0; i < providers.Length; i++)
            {
                if (i > 0) resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
                int provIndex = i;
                var prov = providers[i];
                var bodyPanel = new StackPanel { Spacing = 4 };
                var bodyText = new TextBlock
                {
                    Text = L10n.T("翻译中…"),
                    FontSize = 13,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                };
                var phoneticText = new TextBlock
                {
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Visibility = Visibility.Collapsed,
                    IsTextSelectionEnabled = true,
                };
                var dictPanel = new StackPanel { Spacing = 2, Visibility = Visibility.Collapsed };
                bodyPanel.Children.Add(bodyText);
                bodyPanel.Children.Add(phoneticText);
                bodyPanel.Children.Add(dictPanel);

                var metaText = new TextBlock { FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                var copyBtn = new Button
                {
                    Visibility = Visibility.Collapsed,
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = YYIcons.Make("copy", 12, ThemeHelper.Brush(p.T2)),
                };
                ToolTipService.SetToolTip(copyBtn, L10n.T("复制译文"));
                string? rowResult = null;
                copyBtn.Click += (_, _) => { if (!string.IsNullOrEmpty(rowResult)) CopyText(rowResult, L10n.T("已复制译文")); };

                var retryBtn = new Button
                {
                    Visibility = Visibility.Collapsed,
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = YYIcons.Make("refresh", 11.5, ThemeHelper.Brush(p.T2)),
                };
                ToolTipService.SetToolTip(retryBtn, L10n.T("重试此引擎"));

                bool collapsed = false;
                var collapseBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = YYIcons.Make("chevron-up", 11, ThemeHelper.Brush(p.T3)),
                };
                ToolTipService.SetToolTip(collapseBtn, L10n.T("折叠 / 展开"));
                collapseBtn.Click += (_, _) =>
                {
                    collapsed = !collapsed;
                    bodyPanel.Visibility = collapsed ? Visibility.Collapsed : Visibility.Visible;
                    collapseBtn.Content = YYIcons.Make(collapsed ? "chevron-down" : "chevron-up", 11, ThemeHelper.Brush(p.T3));
                };

                var rowHeader = new Grid { ColumnSpacing = 5 };
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.Children.Add(CreateProviderOrb(prov.Kind, dark, size: 20));
                var nameTb = new TextBlock { Text = prov.Name, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(nameTb, 1);
                rowHeader.Children.Add(nameTb);
                var pricingBadge = CreatePricingBadge(YuyueCoreMethods.TranslateProviderPricing(prov.Kind), dark, compact: true);
                Grid.SetColumn(pricingBadge, 2);
                rowHeader.Children.Add(pricingBadge);
                Grid.SetColumn(metaText, 3);
                rowHeader.Children.Add(metaText);
                Grid.SetColumn(retryBtn, 4);
                rowHeader.Children.Add(retryBtn);
                Grid.SetColumn(copyBtn, 5);
                rowHeader.Children.Add(copyBtn);
                Grid.SetColumn(collapseBtn, 6);
                rowHeader.Children.Add(collapseBtn);

                var section = new StackPanel { Spacing = 6, Padding = new Thickness(4, 10, 4, 10) };
                section.Children.Add(rowHeader);
                section.Children.Add(bodyPanel);
                resultsStack.Children.Add(section);

                void RunRow()
                {
                    rowResult = null;
                    orderedResults[provIndex] = null;
                    RefreshPrimaryByPriority();
                    bodyText.Text = L10n.T("翻译中…");
                    bodyText.Foreground = ThemeHelper.Brush(p.T3);
                    phoneticText.Visibility = Visibility.Collapsed;
                    dictPanel.Children.Clear();
                    dictPanel.Visibility = Visibility.Collapsed;
                    metaText.Text = "";
                    copyBtn.Visibility = Visibility.Collapsed;
                    retryBtn.Visibility = Visibility.Collapsed;

                    _ = Task.Run(async () =>
                    {
                        TranslateSingleOutcome outcome;
                        try
                        {
                            outcome = await MultiTranslateClient.Shared.ExecuteAsync(
                                prov,
                                library.GetTranslateCredentials(prov.Id),
                                [query],
                                sourceLang,
                                targetLang,
                                ct);
                        }
                        catch (OperationCanceledException) { return; }
                        catch (Exception ex)
                        {
                            outcome = new TranslateSingleOutcome(false, [], null, null, [], 0, UserErrorFormatter.Format(ex, "翻译失败，请稍后重试"));
                        }
                        if (ct.IsCancellationRequested || myGen != runGen) return;
                        resultsStack.DispatcherQueue.TryEnqueue(() =>
                        {
                            if (ct.IsCancellationRequested || myGen != runGen) return;
                            if (outcome.Ok && outcome.Translations.Length > 0)
                            {
                                if (sourceLang == "auto" && !string.IsNullOrWhiteSpace(outcome.DetectedLang) && !string.Equals(outcome.DetectedLang, "auto", StringComparison.OrdinalIgnoreCase))
                                {
                                    detectedSourceLang = outcome.DetectedLang;
                                    autoSourceItem.Content = $"{L10n.T("自动")} · {ResolveLanguageLabel(detectedSourceLang, languages)}";
                                }
                                rowResult = outcome.Translations[0];
                                orderedResults[provIndex] = rowResult;
                                RefreshPrimaryByPriority();
                                bodyText.Text = rowResult;
                                bodyText.Foreground = ThemeHelper.Brush(p.T1);
                                metaText.Text = $"{outcome.LatencyMs} ms";
                                copyBtn.Visibility = Visibility.Visible;
                                retryBtn.Visibility = Visibility.Visible;

                                if (!string.IsNullOrWhiteSpace(outcome.Phonetic))
                                {
                                    phoneticText.Text = $"/{outcome.Phonetic.Trim().Trim('/')}/";
                                    phoneticText.Visibility = Visibility.Visible;
                                }
                                dictPanel.Children.Clear();
                                if (outcome.Dict.Length > 0)
                                {
                                    foreach (var sense in outcome.Dict.Take(4))
                                    {
                                        string joinedTerms = string.Join("；", sense.Terms.Where(t => !string.IsNullOrWhiteSpace(t)).Take(6));
                                        if (string.IsNullOrEmpty(joinedTerms)) continue;
                                        string line = string.IsNullOrWhiteSpace(sense.Pos) ? joinedTerms : $"{sense.Pos}  {joinedTerms}";
                                        dictPanel.Children.Add(new TextBlock
                                        {
                                            Text = line,
                                            FontSize = 11.5,
                                            Foreground = ThemeHelper.Brush(p.T2),
                                            TextWrapping = TextWrapping.Wrap,
                                            IsTextSelectionEnabled = true,
                                        });
                                    }
                                    if (dictPanel.Children.Count > 0)
                                        dictPanel.Visibility = Visibility.Visible;
                                }
                            }
                            else
                            {
                                bodyText.Text = outcome.ErrorMessage ?? L10n.T("翻译失败");
                                bodyText.Foreground = ThemeHelper.Brush(p.Danger);
                                retryBtn.Visibility = Visibility.Visible;
                            }
                        });
                    }, ct);
                }

                retryBtn.Click += (_, _) => RunRow();
                RunRow();
            }

            // Optional Companion AI section (onDemand / auto)
            if (showAi)
            {
                if (providers.Length > 0)
                    resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });

                var aiBody = new TextBlock { FontSize = 13, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
                var aiCopyBtn = new Button
                {
                    Visibility = Visibility.Collapsed,
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = YYIcons.Make("copy", 12, ThemeHelper.Brush(p.T2)),
                };
                ToolTipService.SetToolTip(aiCopyBtn, L10n.T("复制译文"));
                aiCopyBtn.Click += (_, _) => { if (!string.IsNullOrEmpty(aiResult)) CopyText(aiResult, L10n.T("已复制译文")); };

                var aiTriggerBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = L10n.T("调用书伴 AI 精翻"),
                    FontSize = 11.5,
                    Height = 28,
                };
                async Task RunAiAsync()
                {
                    aiTriggerBtn.Visibility = Visibility.Collapsed;
                    aiCopyBtn.Visibility = Visibility.Collapsed;
                    aiBody.Text = L10n.T("翻译中…");
                    aiBody.Foreground = ThemeHelper.Brush(p.T3);
                    aiBody.Visibility = Visibility.Visible;
                    try
                    {
                        string sourceClause = sourceLang == "auto" ? "" : $" from {ResolveLanguageLabel(sourceLang, languages)}";
                        string tr = await library.Companion.ChatAsync(
                            query,
                            $"Translate the following excerpt{sourceClause} naturally and accurately into {targetLabel}. Output only the translation.",
                            fast: true,
                            ct: ct);
                        if (ct.IsCancellationRequested || myGen != runGen) return;
                        var (visible, _) = CompanionClient.StripThinking(tr);
                        string clean = visible.Trim();
                        aiResult = clean;
                        RefreshPrimaryByPriority();
                        aiBody.Text = clean;
                        aiBody.Foreground = ThemeHelper.Brush(p.T1);
                        if (!string.IsNullOrEmpty(clean)) aiCopyBtn.Visibility = Visibility.Visible;
                    }
                    catch (OperationCanceledException) { }
                    catch (Exception ex)
                    {
                        if (ct.IsCancellationRequested || myGen != runGen) return;
                        aiBody.Text = CompanionClient.FormatErrorMessage(ex);
                        aiBody.Foreground = ThemeHelper.Brush(p.Danger);
                    }
                }
                aiTriggerBtn.Click += async (_, _) => await RunAiAsync();

                var aiRow = new StackPanel { Spacing = 6, Padding = new Thickness(4, 10, 4, 10) };
                var aiHead = new Grid { ColumnSpacing = 7 };
                aiHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                aiHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                aiHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                aiHead.Children.Add(CreateProviderOrb(null, dark, size: 20, companionAi: true));
                var aiTitle = new TextBlock { Text = L10n.T("书伴 AI 精翻"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(aiTitle, 1);
                aiHead.Children.Add(aiTitle);
                Grid.SetColumn(aiCopyBtn, 2);
                aiHead.Children.Add(aiCopyBtn);
                aiRow.Children.Add(aiHead);
                if (string.Equals(aiMode, "auto", StringComparison.OrdinalIgnoreCase))
                {
                    aiRow.Children.Add(aiBody);
                    _ = RunAiAsync();
                }
                else
                {
                    aiBody.Visibility = Visibility.Collapsed;
                    aiRow.Children.Add(aiTriggerBtn);
                    aiRow.Children.Add(aiBody);
                }
                resultsStack.Children.Add(aiRow);
            }
            await Task.CompletedTask;
        }

        var swapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = new TextBlock { Text = "⇄", FontSize = 13, Foreground = ThemeHelper.Brush(p.T2) },
        };
        ToolTipService.SetToolTip(swapBtn, L10n.T("互换源语言与目标语言"));
        swapBtn.Click += async (_, _) =>
        {
            string query = sourceBox.Text.Trim();
            string curSrc = GetSelectedSourceLang();
            if (curSrc == "auto")
                curSrc = detectedSourceLang ?? YuyueCoreMethods.TranslateDetectSourceLang(query);
            string curDst = GetResolvedTargetLang(query);
            if (string.IsNullOrWhiteSpace(curSrc) || curSrc == "auto" || string.Equals(curSrc, curDst, StringComparison.OrdinalIgnoreCase))
                return;
            int newSrcIdx = Array.FindIndex(languages, x => string.Equals(x.Code, curDst, StringComparison.OrdinalIgnoreCase));
            int newDstIdx = Array.FindIndex(languages, x => string.Equals(x.Code, curSrc, StringComparison.OrdinalIgnoreCase));
            if (newSrcIdx < 0 || newDstIdx < 0) return;
            suppressComboEvents = true;
            sourceCombo.SelectedIndex = newSrcIdx + 1;
            targetCombo.SelectedIndex = newDstIdx + 1;
            detectedSourceLang = null;
            suppressComboEvents = false;
            try { await RunAllAsync(); } catch (OperationCanceledException) { } catch { }
        };

        var reRunBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("sync-arrows", 13, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(reRunBtn, L10n.T("重新翻译"));
        reRunBtn.Click += async (_, _) => { try { await RunAllAsync(); } catch (OperationCanceledException) { } catch { } };
        sourceCombo.SelectionChanged += async (_, _) =>
        {
            if (suppressComboEvents) return;
            try { await RunAllAsync(); } catch (OperationCanceledException) { } catch { }
        };
        targetCombo.SelectionChanged += async (_, _) =>
        {
            if (suppressComboEvents) return;
            try { await RunAllAsync(); } catch (OperationCanceledException) { } catch { }
        };

        var topBar = new Grid { ColumnSpacing = 6 };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sourceCombo.HorizontalAlignment = HorizontalAlignment.Stretch;
        targetCombo.HorizontalAlignment = HorizontalAlignment.Stretch;
        topBar.Children.Add(sourceCombo);
        Grid.SetColumn(swapBtn, 1);
        topBar.Children.Add(swapBtn);
        Grid.SetColumn(targetCombo, 2);
        topBar.Children.Add(targetCombo);
        Grid.SetColumn(reRunBtn, 3);
        topBar.Children.Add(reRunBtn);

        // Pure-icon footer actions (Direction ①)
        var copyPrimaryBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("copy", 13, ThemeHelper.Brush(p.T1)),
        };
        ToolTipService.SetToolTip(copyPrimaryBtn, L10n.T("复制译文"));
        copyPrimaryBtn.Click += (_, _) =>
        {
            if (!string.IsNullOrEmpty(primaryTranslation))
                CopyText(primaryTranslation, L10n.T("已复制译文"));
        };

        var vocabBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("vocab", 13, ThemeHelper.Brush(p.T1)),
        };
        ToolTipService.SetToolTip(vocabBtn, L10n.T("加入生词本"));
        vocabBtn.Click += (_, _) =>
        {
            string word = sourceBox.Text.Trim();
            if (string.IsNullOrEmpty(word)) return;
            try
            {
                library.AddWord(word, null, primaryTranslation ?? "", bookId, currentSection, 0, word);
                showFeedback?.Invoke(L10n.T("已加入生词本"));
            }
            catch { }
        };

        var settingsBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("sliders", 13, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(settingsBtn, L10n.T("翻译引擎设置"));

        var footer = new Grid();
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.Children.Add(copyPrimaryBtn);
        Grid.SetColumn(vocabBtn, 1);
        footer.Children.Add(vocabBtn);
        Grid.SetColumn(settingsBtn, 3);
        footer.Children.Add(settingsBtn);

        var body = new StackPanel { Spacing = 10, Width = 430 };
        body.Children.Add(topBar);
        body.Children.Add(sourceBox);
        body.Children.Add(new ScrollViewer { MaxHeight = 330, Content = resultsStack });
        body.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        body.Children.Add(footer);

        var dlg = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            CloseButtonText = L10n.T("关闭"),
            Content = body,
        };
        settingsBtn.Click += (_, _) =>
        {
            dlg.Hide();
            openSettings?.Invoke();
        };
        dlg.Opened += async (_, _) => { try { await RunAllAsync(); } catch (OperationCanceledException) { } catch { } };
        dlg.Closed += (_, _) =>
        {
            runGen++;
            try { runCts?.Cancel(); runCts?.Dispose(); } catch { }
            runCts = null;
        };
        await dlg.ShowAsync();
    }

    public static async Task<bool> ShowProviderEditorDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        TranslateProviderConfig? existing,
        bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var chromeBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 22, 23, 25) : Color.FromArgb(255, 251, 250, 250));
        var cardBrush = ThemeHelper.Brush(p.Card);
        var insetBrush = ThemeHelper.Brush(p.Inset);
        var lineBrush = ThemeHelper.Brush(p.Line);
        var t1Brush = ThemeHelper.Brush(p.T1);
        var t2Brush = ThemeHelper.Brush(p.T2);
        var t3Brush = ThemeHelper.Brush(p.T3);
        var okBrush = ThemeHelper.Brush(p.Ok);
        var dangerBrush = ThemeHelper.Brush(p.Danger);

        bool changed = false;
        bool editorClosed = false;
        int checkGen = 0;
        CancellationTokenSource? checkCts = null;
        void CancelPendingCheck()
        {
            checkGen++;
            var old = checkCts;
            checkCts = null;
            try { old?.Cancel(); } catch { }
        }
        var host = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, Width = 446 };

        var dlg = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Background = chromeBg,
            BorderBrush = lineBrush,
            CornerRadius = new CornerRadius(8),
            CloseButtonText = L10n.T("关闭"),
            Content = host,
        };
        dlg.Closed += (_, _) =>
        {
            editorClosed = true;
            CancelPendingCheck();
        };

        static string KindTitle(TranslateProviderKind k) => k switch
        {
            TranslateProviderKind.MicrosoftEdge => L10n.T("微软翻译"),
            TranslateProviderKind.GoogleFree => L10n.T("Google 翻译"),
            TranslateProviderKind.BilibiliTranslate => L10n.T("bilibili 翻译"),
            TranslateProviderKind.MyMemory => "MyMemory",
            TranslateProviderKind.Lingva => "Lingva",
            TranslateProviderKind.ZhipuFree => L10n.T("智谱 GLM-4-Flash"),
            TranslateProviderKind.SiliconFlowFree => L10n.T("硅基流动免费模型"),
            TranslateProviderKind.XiaomiMimo => L10n.T("小米 MiMo"),
            TranslateProviderKind.TencentTmt => L10n.T("腾讯云翻译"),
            TranslateProviderKind.VolcengineMt => L10n.T("火山翻译"),
            TranslateProviderKind.BaiduFanyi => L10n.T("百度翻译"),
            TranslateProviderKind.DeepLFree => "DeepL",
            _ => L10n.T("自定义添加"),
        };

        static string KindHint(TranslateProviderKind k) => k switch
        {
            TranslateProviderKind.MicrosoftEdge => L10n.T("开箱免配置免费使用（必应 Web v3 接口，支持批量翻译）；仅网络受限时填写自建镜像地址。"),
            TranslateProviderKind.GoogleFree => L10n.T("默认直连 Google 翻译，也可填入自建反向代理镜像地址。"),
            TranslateProviderKind.BilibiliTranslate => L10n.T("B 站开源 Index-Translate 免费公网接口，免密钥开箱即用；默认 Index-Translate-35B-A3B，也可改填 Index-Translate-9B / Index-Translate-2B。"),
            TranslateProviderKind.MyMemory => L10n.T("免密钥每日 5,000 字免费；选填邮箱可将免费额度提升至每日 50,000 字。"),
            TranslateProviderKind.Lingva => L10n.T("开源 Google 翻译前端代理；公共节点偶发限流，建议替换为你自己的实例地址。"),
            TranslateProviderKind.ZhipuFree => L10n.T("智谱开放平台官方永久免费模型（默认 glm-4-flash）；API 密钥仅保存在当前设备，不同步、不上传。"),
            TranslateProviderKind.SiliconFlowFree => L10n.T("硅基流动官方永久免费模型（默认 Qwen/Qwen2.5-7B-Instruct，也可填 Qwen/Qwen3-8B 等）；密钥仅存本机。"),
            TranslateProviderKind.XiaomiMimo => L10n.T("小米 MiMo 开放平台限时免费模型（默认 mimo-v2-flash）；密钥仅存本机，限时活动以官方公告为准。"),
            TranslateProviderKind.TencentTmt => L10n.T("每月 500 万字符免费额度；SecretId 与 SecretKey 仅保存在当前设备，不同步、不上传。"),
            TranslateProviderKind.VolcengineMt => L10n.T("每月 200 万字符免费额度，支持批量；AccessKeyId 与 SecretAccessKey 仅存本机。"),
            TranslateProviderKind.BaiduFanyi => L10n.T("百度翻译开放平台每月免费字符额度；APP ID 与密钥仅保存在当前设备。"),
            TranslateProviderKind.DeepLFree => L10n.T("每月 50 万字符免费，自动识别免费版（以 :fx 结尾）与专业版密钥；密钥仅存本机。"),
            _ => L10n.T("支持模板变量 {{text}}、{{from}}、{{to_upper}}、{{key}}，兼容 DeepLX 与 LibreTranslate。"),
        };

        Button MakeCardAction(string text, SolidColorBrush foreground)
        {
            return new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Height = 36,
                MinHeight = 36,
                Padding = new Thickness(12, 0, 12, 0),
                CornerRadius = new CornerRadius(6),
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(1),
                Foreground = foreground,
                Content = new TextBlock { Text = text, FontSize = 12.5, Foreground = foreground, VerticalAlignment = VerticalAlignment.Center },
            };
        }

        UIElement BuildForm(TranslateProviderKind k, bool isAdd)
        {
            dlg.Title = isAdd ? (k == TranslateProviderKind.CustomHttp ? L10n.T("自定义翻译接口") : KindTitle(k)) : existing!.Name;
            var pricing = YuyueCoreMethods.TranslateProviderPricing(k);
            var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
            var credsInit = existing is not null ? library.GetTranslateCredentials(existing.Id) : new TranslateCredentials("", "", "");
            string defName = k == TranslateProviderKind.CustomHttp ? "" : KindTitle(k);
            string defEndpoint = k switch
            {
                TranslateProviderKind.TencentTmt => "ap-guangzhou",
                TranslateProviderKind.Lingva => "https://lingva.ml",
                _ => "",
            };
            var nameBox = new TextBox
            {
                Header = L10n.T("名称"),
                PlaceholderText = k == TranslateProviderKind.CustomHttp ? L10n.T("如「我的 DeepLX」") : L10n.T("显示名称"),
                Text = isAdd ? defName : existing!.Name,
            };
            string endpointLabel = k switch
            {
                TranslateProviderKind.TencentTmt => L10n.T("地域"),
                TranslateProviderKind.DeepLFree => L10n.T("代理地址（选填）"),
                TranslateProviderKind.Lingva => L10n.T("实例地址"),
                TranslateProviderKind.CustomHttp => L10n.T("接口地址"),
                TranslateProviderKind.BilibiliTranslate or TranslateProviderKind.ZhipuFree or TranslateProviderKind.SiliconFlowFree or TranslateProviderKind.XiaomiMimo
                    or TranslateProviderKind.VolcengineMt or TranslateProviderKind.BaiduFanyi => L10n.T("接口地址（选填）"),
                _ => L10n.T("镜像地址（选填）"),
            };
            var endpointBox = new TextBox
            {
                Header = endpointLabel,
                PlaceholderText = k == TranslateProviderKind.CustomHttp ? "http://127.0.0.1:1188/translate" : "",
                Text = isAdd ? defEndpoint : existing!.Endpoint,
            };
            string keyHeader = k switch
            {
                TranslateProviderKind.TencentTmt => "SecretId",
                TranslateProviderKind.VolcengineMt => "AccessKeyId",
                TranslateProviderKind.BaiduFanyi => "APP ID",
                TranslateProviderKind.MyMemory => L10n.T("邮箱（选填，提额至 5 万字/日）"),
                TranslateProviderKind.CustomHttp => L10n.T("访问密钥（选填）"),
                _ => L10n.T("API 密钥"),
            };
            string secretHeader = k switch
            {
                TranslateProviderKind.VolcengineMt => "SecretAccessKey",
                TranslateProviderKind.BaiduFanyi => L10n.T("密钥"),
                _ => "SecretKey",
            };
            var keyBox = new PasswordBox
            {
                Header = keyHeader,
                Password = isAdd ? "" : credsInit.ApiKey,
            };
            var plainKeyBox = new TextBox
            {
                Header = keyHeader,
                Text = isAdd ? "" : credsInit.ApiKey,
            };
            bool usePlainKey = k is TranslateProviderKind.MyMemory or TranslateProviderKind.TencentTmt or TranslateProviderKind.VolcengineMt or TranslateProviderKind.BaiduFanyi;
            string CurrentApiKey() => (usePlainKey ? plainKeyBox.Text : keyBox.Password).Trim();

            var secretBox = new PasswordBox { Header = secretHeader, Password = isAdd ? "" : credsInit.ApiSecret };
            var modelBox = new TextBox
            {
                Header = L10n.T("模型（留空使用默认免费模型）"),
                PlaceholderText = pricing.DefaultModel,
                Text = isAdd ? "" : existing!.BodyTemplate,
            };
            string method = !isAdd && string.Equals(existing!.HttpMethod, "GET", StringComparison.OrdinalIgnoreCase) ? "GET" : "POST";
            var headersBox = new TextBox
            {
                Header = L10n.T("请求头（选填 JSON）"),
                Text = isAdd ? (k == TranslateProviderKind.CustomHttp ? "{\"Authorization\":\"Bearer {{key}}\"}" : "") : existing!.HeadersJson,
            };
            var bodyBox = new TextBox
            {
                Header = L10n.T("请求体模板（{{text}} {{from}} {{to_upper}}）"),
                Text = isAdd ? "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}" : existing!.BodyTemplate,
                AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap,
            };
            var jsonPathBox = new TextBox
            {
                Header = L10n.T("译文路径"),
                Text = isAdd ? "$.data" : existing!.ResultJsonPath,
            };
            var errText = new TextBlock { FontSize = 11.5, Foreground = dangerBrush, Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };
            var statusText = new TextBlock { FontSize = 11.5, Foreground = okBrush, Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };

            var pricingRow = new Grid { ColumnSpacing = 8 };
            pricingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            pricingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pricingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            pricingRow.Children.Add(new TextBlock { Text = L10n.T("资费类型"), FontSize = 12, Foreground = t2Brush, VerticalAlignment = VerticalAlignment.Center });
            var badgePill = CreatePricingBadge(pricing, dark, compact: false);
            badgePill.HorizontalAlignment = HorizontalAlignment.Left;
            Grid.SetColumn(badgePill, 1);
            pricingRow.Children.Add(badgePill);
            if (!string.IsNullOrWhiteSpace(pricing.KeyUrl))
            {
                var getKeyBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Padding = new Thickness(6, 2, 6, 2),
                    MinHeight = 0,
                    Content = YYChrome.MakeOpenContent("免费获取密钥", ThemeHelper.Brush(tc.Accent), iconSize: 8.5, fontSize: 11.5, explicitTextBrush: true),
                };
                string keyUrlCap = pricing.KeyUrl;
                getKeyBtn.Click += (_, _) => { try { _ = Launcher.LaunchUriAsync(new Uri(keyUrlCap)); } catch { } };
                Grid.SetColumn(getKeyBtn, 2);
                pricingRow.Children.Add(getKeyBtn);
            }

            var cardInner = new StackPanel { Spacing = 9 };
            if (k != TranslateProviderKind.CustomHttp)
                cardInner.Children.Add(pricingRow);
            if (k == TranslateProviderKind.CustomHttp)
            {
                const string deeplxHeaders = "{\"Authorization\":\"Bearer {{key}}\"}";
                const string deeplxBody = "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}";
                const string libreBody = "{\"q\":\"{{text}}\",\"source\":\"{{from_short}}\",\"target\":\"{{to_short}}\",\"api_key\":\"{{key}}\"}";
                string customFormat = isAdd
                    ? "deeplx"
                    : (method != "GET" && jsonPathBox.Text.Trim() == "$.data" && (string.IsNullOrWhiteSpace(bodyBox.Text) || bodyBox.Text.Trim() == deeplxBody) && (string.IsNullOrWhiteSpace(headersBox.Text) || headersBox.Text.Trim() == deeplxHeaders)
                        ? "deeplx"
                        : (method != "GET" && jsonPathBox.Text.Trim() == "$.translatedText" && bodyBox.Text.Trim() == libreBody && string.IsNullOrWhiteSpace(headersBox.Text)
                            ? "libre"
                            : "advanced"));

                var formatHost = new ContentControl();
                var methodHost = new ContentControl();
                var advancedPanel = new StackPanel { Spacing = 9 };
                void RebuildMethodSeg()
                {
                    methodHost.Content = YYChrome.MakeSegmentedBar(
                        [("POST", "POST"), ("GET", "GET")],
                        method,
                        val =>
                        {
                            method = val;
                            bodyBox.Visibility = method == "POST" ? Visibility.Visible : Visibility.Collapsed;
                        },
                        dark,
                        fontSize: 11.5,
                        height: 28);
                    bodyBox.Visibility = method == "POST" ? Visibility.Visible : Visibility.Collapsed;
                }
                void ApplyCustomFormat(string next)
                {
                    customFormat = next;
                    if (next == "deeplx")
                    {
                        method = "POST";
                        headersBox.Text = deeplxHeaders;
                        bodyBox.Text = deeplxBody;
                        jsonPathBox.Text = "$.data";
                        nameBox.PlaceholderText = L10n.T("如「我的 DeepLX」");
                        endpointBox.PlaceholderText = "http://127.0.0.1:1188/translate";
                    }
                    else if (next == "libre")
                    {
                        method = "POST";
                        headersBox.Text = "";
                        bodyBox.Text = libreBody;
                        jsonPathBox.Text = "$.translatedText";
                        nameBox.PlaceholderText = L10n.T("如「我的 LibreTranslate」");
                        endpointBox.PlaceholderText = "https://libretranslate.com/translate";
                    }
                    else
                    {
                        nameBox.PlaceholderText = L10n.T("如「自建翻译接口」");
                        endpointBox.PlaceholderText = "https://example.com/translate";
                    }
                    advancedPanel.Visibility = next == "advanced" ? Visibility.Visible : Visibility.Collapsed;
                    RebuildMethodSeg();
                    formatHost.Content = YYChrome.MakeSegmentedBar(
                        [("deeplx", "DeepLX"), ("libre", "LibreTranslate"), ("advanced", L10n.T("自定义 JSON"))],
                        customFormat,
                        ApplyCustomFormat,
                        dark,
                        fontSize: 11.5,
                        height: 28);
                }

                var fRow = new Grid();
                fRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                fRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                fRow.Children.Add(new TextBlock { Text = L10n.T("接口格式"), FontSize = 12.5, Foreground = t1Brush, VerticalAlignment = VerticalAlignment.Center });
                Grid.SetColumn(formatHost, 1);
                fRow.Children.Add(formatHost);

                var mRow = new Grid();
                mRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                mRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                mRow.Children.Add(new TextBlock { Text = L10n.T("方式"), FontSize = 12.5, Foreground = t1Brush, VerticalAlignment = VerticalAlignment.Center });
                Grid.SetColumn(methodHost, 1);
                mRow.Children.Add(methodHost);
                advancedPanel.Children.Add(mRow);
                advancedPanel.Children.Add(headersBox);
                advancedPanel.Children.Add(bodyBox);
                advancedPanel.Children.Add(jsonPathBox);

                cardInner.Children.Add(fRow);
                cardInner.Children.Add(nameBox);
                cardInner.Children.Add(endpointBox);
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(advancedPanel);
                ApplyCustomFormat(customFormat);
            }
            else
            {
                cardInner.Children.Add(nameBox);
            }

            if (k == TranslateProviderKind.BilibiliTranslate)
            {
                cardInner.Children.Add(modelBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (IsFreeLlm(k))
            {
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(modelBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k is TranslateProviderKind.TencentTmt or TranslateProviderKind.VolcengineMt or TranslateProviderKind.BaiduFanyi)
            {
                cardInner.Children.Add(plainKeyBox);
                cardInner.Children.Add(secretBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k == TranslateProviderKind.DeepLFree)
            {
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k == TranslateProviderKind.MyMemory)
            {
                cardInner.Children.Add(plainKeyBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k != TranslateProviderKind.CustomHttp)
            {
                cardInner.Children.Add(endpointBox);
            }

            TranslateProviderConfig BuildDraft() => new(
                existing?.Id ?? "",
                nameBox.Text.Trim(),
                k,
                existing?.Enabled ?? true,
                endpointBox.Text,
                k == TranslateProviderKind.CustomHttp ? method : "",
                k == TranslateProviderKind.CustomHttp ? headersBox.Text : "",
                k == TranslateProviderKind.CustomHttp ? bodyBox.Text : (HasModel(k) ? modelBox.Text.Trim() : ""),
                k == TranslateProviderKind.CustomHttp ? jsonPathBox.Text : "");

            bool SaveNow()
            {
                try
                {
                    var saved = library.SaveTranslateProvider(BuildDraft());
                    library.SetTranslateCredentials(saved.Id, CurrentApiKey(), secretBox.Password.Trim());
                    changed = true;
                    return true;
                }
                catch (Exception ex)
                {
                    errText.Text = UserErrorFormatter.Format(ex, "保存配置失败，请检查填写内容后重试");
                    errText.Visibility = Visibility.Visible;
                    return false;
                }
            }

            var panel = new StackPanel { Spacing = 10 };
            if (isAdd)
            {
                var backBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = $"‹ {L10n.T("返回服务列表")}",
                    Padding = new Thickness(0, 2, 6, 2),
                };
                backBtn.Click += (_, _) =>
                {
                    CancelPendingCheck();
                    ShowPicker();
                };
                panel.Children.Add(backBtn);
            }
            panel.Children.Add(new Border
            {
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(12),
                Child = cardInner,
            });
            panel.Children.Add(new TextBlock { Text = KindHint(k), FontSize = 11, Foreground = t3Brush, TextWrapping = TextWrapping.Wrap });

            if (isAdd)
            {
                var checkAddBtn = MakeCardAction(L10n.T("检查并添加"), okBrush);
                var skipBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("跳过检查，直接添加"),
                    Foreground = t2Brush,
                    Padding = new Thickness(2, 2, 6, 2),
                };
                void SyncAddState()
                {
                    bool hasName = !string.IsNullOrWhiteSpace(nameBox.Text);
                    bool filled = hasName
                        && (!pricing.NeedsKey || !string.IsNullOrWhiteSpace(CurrentApiKey()))
                        && (!pricing.NeedsSecret || !string.IsNullOrWhiteSpace(secretBox.Password))
                        && (k != TranslateProviderKind.CustomHttp || !string.IsNullOrWhiteSpace(endpointBox.Text));
                    checkAddBtn.IsEnabled = filled;
                    skipBtn.Visibility = hasName ? Visibility.Visible : Visibility.Collapsed;
                }
                nameBox.TextChanged += (_, _) => SyncAddState();
                endpointBox.TextChanged += (_, _) => SyncAddState();
                keyBox.PasswordChanged += (_, _) => SyncAddState();
                plainKeyBox.TextChanged += (_, _) => SyncAddState();
                secretBox.PasswordChanged += (_, _) => SyncAddState();
                SyncAddState();

                checkAddBtn.Click += async (_, _) =>
                {
                    CancelPendingCheck();
                    int myCheckGen = ++checkGen;
                    using var localCts = new CancellationTokenSource();
                    checkCts = localCts;
                    checkAddBtn.IsEnabled = false;
                    skipBtn.IsEnabled = false;
                    errText.Visibility = Visibility.Collapsed;
                    checkAddBtn.Content = new TextBlock { Text = L10n.T("正在检查连接…"), FontSize = 12.5, Foreground = okBrush };
                    try
                    {
                        var creds = new TranslateCredentials(CurrentApiKey(), secretBox.Password.Trim(), "");
                        var res = await MultiTranslateClient.Shared.ExecuteAsync(BuildDraft(), creds, ["Hello world"], "en", "zh-Hans", localCts.Token);
                        if (editorClosed || myCheckGen != checkGen || localCts.IsCancellationRequested) return;
                        checkAddBtn.Content = new TextBlock { Text = L10n.T("检查并添加"), FontSize = 12.5, Foreground = okBrush };
                        skipBtn.IsEnabled = true;
                        SyncAddState();
                        if (res.Ok && res.Translations.Length > 0)
                        {
                            if (SaveNow()) dlg.Hide();
                        }
                        else
                        {
                            errText.Text = res.ErrorMessage ?? L10n.T("连接失败");
                            errText.Visibility = Visibility.Visible;
                        }
                    }
                    catch (OperationCanceledException) { }
                    catch (Exception ex)
                    {
                        if (editorClosed || myCheckGen != checkGen) return;
                        checkAddBtn.Content = new TextBlock { Text = L10n.T("检查并添加"), FontSize = 12.5, Foreground = okBrush };
                        skipBtn.IsEnabled = true;
                        SyncAddState();
                        errText.Text = UserErrorFormatter.Format(ex, "检查连接失败，请检查网络或配置后重试");
                        errText.Visibility = Visibility.Visible;
                    }
                    finally
                    {
                        if (ReferenceEquals(checkCts, localCts)) checkCts = null;
                    }
                };
                skipBtn.Click += (_, _) =>
                {
                    CancelPendingCheck();
                    if (SaveNow()) dlg.Hide();
                };
                panel.Children.Add(checkAddBtn);
                panel.Children.Add(errText);
                panel.Children.Add(skipBtn);
            }
            else
            {
                var checkBtn = MakeCardAction(L10n.T("检查连接"), okBrush);
                checkBtn.Click += async (_, _) =>
                {
                    CancelPendingCheck();
                    int myCheckGen = ++checkGen;
                    using var localCts = new CancellationTokenSource();
                    checkCts = localCts;
                    checkBtn.IsEnabled = false;
                    errText.Visibility = Visibility.Collapsed;
                    statusText.Visibility = Visibility.Collapsed;
                    try
                    {
                        var creds = new TranslateCredentials(CurrentApiKey(), secretBox.Password.Trim(), "");
                        var res = await MultiTranslateClient.Shared.ExecuteAsync(BuildDraft(), creds, ["Hello world"], "en", "zh-Hans", localCts.Token);
                        if (editorClosed || myCheckGen != checkGen || localCts.IsCancellationRequested) return;
                        checkBtn.IsEnabled = true;
                        if (res.Ok && res.Translations.Length > 0)
                        {
                            statusText.Text = $"{L10n.T("正常")} · {res.LatencyMs} ms";
                            statusText.Visibility = Visibility.Visible;
                        }
                        else
                        {
                            errText.Text = res.ErrorMessage ?? L10n.T("连接失败");
                            errText.Visibility = Visibility.Visible;
                        }
                    }
                    catch (OperationCanceledException) { }
                    catch (Exception ex)
                    {
                        if (editorClosed || myCheckGen != checkGen) return;
                        checkBtn.IsEnabled = true;
                        errText.Text = UserErrorFormatter.Format(ex, "检查连接失败，请检查网络或配置后重试");
                        errText.Visibility = Visibility.Visible;
                    }
                    finally
                    {
                        if (ReferenceEquals(checkCts, localCts)) checkCts = null;
                    }
                };
                var saveBtn = MakeCardAction(L10n.T("保存更改"), okBrush);
                saveBtn.Click += (_, _) =>
                {
                    if (SaveNow()) dlg.Hide();
                };
                var removeBtn = MakeCardAction($"{L10n.T("移除")} {existing!.Name}", dangerBrush);
                removeBtn.Click += (_, _) =>
                {
                    library.RemoveTranslateProvider(existing.Id);
                    changed = true;
                    dlg.Hide();
                };
                panel.Children.Add(checkBtn);
                panel.Children.Add(statusText);
                panel.Children.Add(errText);
                panel.Children.Add(saveBtn);
                panel.Children.Add(removeBtn);
            }
            return new ScrollViewer { MaxHeight = 460, Content = panel };
        }

        void ShowPicker()
        {
            dlg.Title = L10n.T("添加翻译引擎");
            var groupsPanel = new StackPanel { Spacing = 12 };
            var groups = new (string Title, TranslateProviderKind[] Kinds)[]
            {
                (L10n.T("免密钥免费"), [TranslateProviderKind.MicrosoftEdge, TranslateProviderKind.GoogleFree, TranslateProviderKind.BilibiliTranslate, TranslateProviderKind.MyMemory, TranslateProviderKind.Lingva]),
                (L10n.T("免费 / 限时免费大模型"), [TranslateProviderKind.ZhipuFree, TranslateProviderKind.SiliconFlowFree, TranslateProviderKind.XiaomiMimo]),
                (L10n.T("官方免费额度"), [TranslateProviderKind.TencentTmt, TranslateProviderKind.VolcengineMt, TranslateProviderKind.BaiduFanyi, TranslateProviderKind.DeepLFree]),
            };
            foreach (var (gTitle, gKinds) in groups)
            {
                groupsPanel.Children.Add(new TextBlock
                {
                    Text = gTitle,
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = t3Brush,
                    Margin = new Thickness(4, 0, 0, -6),
                });
                var grid = new Grid { ColumnSpacing = 6, RowSpacing = 6 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int rows = (gKinds.Length + 2) / 3;
                for (int r = 0; r < rows; r++)
                    grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                for (int i = 0; i < gKinds.Length; i++)
                {
                    var kCap = gKinds[i];
                    var tilePricing = YuyueCoreMethods.TranslateProviderPricing(kCap);
                    var inner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
                    inner.Children.Add(CreateProviderOrb(kCap, dark, size: 18));
                    inner.Children.Add(new TextBlock { Text = KindTitle(kCap), FontSize = 11.5, Foreground = t1Brush, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
                    var tile = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        Padding = new Thickness(9, 8, 9, 8),
                        CornerRadius = new CornerRadius(8),
                        Background = cardBrush,
                        BorderBrush = lineBrush,
                        BorderThickness = new Thickness(1),
                        Content = inner,
                    };
                    ToolTipService.SetToolTip(tile, $"{KindTitle(kCap)} · {tilePricing.Badge}");
                    tile.Click += (_, _) => host.Content = BuildForm(kCap, isAdd: true);
                    Grid.SetRow(tile, i / 3);
                    Grid.SetColumn(tile, i % 3);
                    grid.Children.Add(tile);
                }
                groupsPanel.Children.Add(grid);
            }

            var footerInner = new StackPanel { Spacing = 1 };
            footerInner.Children.Add(new TextBlock { Text = $"+  {L10n.T("自定义翻译接口")}", FontSize = 12, Foreground = t1Brush });
            footerInner.Children.Add(new TextBlock { Text = L10n.T("兼容 DeepLX、LibreTranslate 或任意 HTTP JSON 翻译接口"), FontSize = 10.5, Foreground = t3Brush });
            var customFooter = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(12, 9, 12, 9),
                CornerRadius = new CornerRadius(6),
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(1),
                Content = footerInner,
            };
            customFooter.Click += (_, _) => host.Content = BuildForm(TranslateProviderKind.CustomHttp, isAdd: true);

            var root = new StackPanel { Spacing = 12 };
            root.Children.Add(groupsPanel);
            root.Children.Add(customFooter);
            host.Content = new ScrollViewer { MaxHeight = 470, Content = root };
        }

        if (existing is null)
            ShowPicker();
        else
            host.Content = BuildForm(existing.Kind, isAdd: false);

        await dlg.ShowAsync();
        return changed;
    }
}
