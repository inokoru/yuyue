using System.Text;
using System.Text.Json;
using Xunit;
using Yuyue.Core;
using Yuyue.Reader;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class CohereAndOfflineVoiceTests
{
    [Fact]
    public void ShadowingPracticeIsAvailableWithOptionalTranslation()
    {
        Assert.True(OfflineVoiceControls.ShadowingFeatureEnabled);
        var item = new ShadowingPracticeItem("1", "Hello.", Subtitle: "0:05", Translation: "你好。");
        Assert.Equal("你好。", item.Translation);
        Assert.Equal("0:05", item.Subtitle);
        Assert.Null(new ShadowingPracticeItem("2", "Hello.").Translation);
    }

    [Fact]
    public void ShadowingDotsStayOnSecondOccurrenceAfterEmojiAndPunctuation()
    {
        var report = new ShadowingReport(50, 1, 2, 0, null, 1.0,
            [new ShadowToken("你", "你", ShadowTokenKind.Matched, 0.0, 0.3),
             new ShadowToken("你", null, ShadowTokenKind.Missed, null, null)], []);
        var aligned = ShadowingTextSplitter.AlignTokens("🌱你，你。", report);
        Assert.Equal(2, aligned.Count);
        var missed = Assert.Single(aligned.Where(a => a.Token.Kind == ShadowTokenKind.Missed));
        Assert.Equal((4, 5), (missed.Start, missed.End));
    }

    [Fact]
    public void ShadowingTextSplitterDistinguishesHanKanaHangulAndLatin()
    {
        Assert.True(ShadowingTextSplitter.ContainsHan("天下真有这样标致的人物"));
        Assert.True(ShadowingTextSplitter.ContainsKana("こんにちは世界"));
        Assert.True(ShadowingTextSplitter.ContainsHangul("안녕하세요 반갑습니다"));

        // Unspaced CJK excludes space-separated Korean Hangul
        Assert.True(ShadowingTextSplitter.ContainsCjk("你好世界"));
        Assert.True(ShadowingTextSplitter.ContainsCjk("こんにちは"));
        Assert.False(ShadowingTextSplitter.ContainsCjk("안녕하세요 반갑습니다"));

        Assert.True(ShadowingTextSplitter.IsUnspacedLanguage("auto", "你好世界"));
        Assert.True(ShadowingTextSplitter.IsUnspacedLanguage("auto", "日本語です"));
        Assert.False(ShadowingTextSplitter.IsUnspacedLanguage("auto", "안녕하세요 반갑습니다"));
        Assert.False(ShadowingTextSplitter.IsUnspacedLanguage("ko", "한국어"));

        Assert.Equal("ja", ShadowingTextSplitter.EffectiveLanguage("auto", "こんにちは世界"));
        Assert.Equal("ko", ShadowingTextSplitter.EffectiveLanguage("auto", "안녕하세요"));
        Assert.Equal("zh", ShadowingTextSplitter.EffectiveLanguage("auto", "天下真有这样标致的人物"));
        Assert.Equal("en", ShadowingTextSplitter.EffectiveLanguage("auto", "Hello world"));
        Assert.Equal("fr", ShadowingTextSplitter.EffectiveLanguage("fr-FR", "你好"));

        Assert.True(ShadowingTextSplitter.IsSingleWord("안녕하세요"));
        Assert.False(ShadowingTextSplitter.IsSingleWord("안녕하세요 반갑습니다"));
        Assert.True(ShadowingTextSplitter.IsSingleWord("书词"));
        Assert.True(ShadowingTextSplitter.IsSingleWord("Hello"));
        Assert.False(ShadowingTextSplitter.IsSingleWord("Hello world"));
    }

    [Fact]
    public void WinRtSpeechTagResolvesMultiLanguageCodes()
    {
        Assert.Equal("ja-JP", WindowsTranscriber.ResolveWinRtSpeechTag("ja"));
        Assert.Equal("ko-KR", WindowsTranscriber.ResolveWinRtSpeechTag("ko"));
        Assert.Equal("fr-FR", WindowsTranscriber.ResolveWinRtSpeechTag("fr"));
        Assert.Equal("de-DE", WindowsTranscriber.ResolveWinRtSpeechTag("de"));
        Assert.Equal("zh-HK", WindowsTranscriber.ResolveWinRtSpeechTag("yue"));
        Assert.Equal("en-GB", WindowsTranscriber.ResolveWinRtSpeechTag("en-GB"));
    }

    [Fact]
    public void WebSearchDefaultsToOffUsesGenericFallbackAndValidatesRasterMagic()
    {
        var prefs = new DevicePrefs();
        Assert.Equal("off", prefs.WebSearchPlacement);

        var wiki = new WebSearchEngine("wiki", "维基百科", "https://zh.wikipedia.org/w/index.php?search={q}", WebSearchScope.All, true);
        Assert.Equal("维", WebSearchUI.StyleFor(wiki, dark: false).Glyph);

        var emojiEngine = new WebSearchEngine("custom-emoji", "🔍百科", "https://example.com/?q={q}", WebSearchScope.All, true);
        Assert.Equal("🔍", WebSearchUI.StyleFor(emojiEngine, dark: false).Glyph);

        Assert.True(WebSearchUI.LooksLikeRasterImage([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
        Assert.True(WebSearchUI.LooksLikeRasterImage([0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x10, 0x10]));
        Assert.False(WebSearchUI.LooksLikeRasterImage(Encoding.UTF8.GetBytes("<html>404</html>")));
    }

    [Fact]
    public void LegacyTranslateSecretsMigrateToDpapiSecretStoreAndClearPrefs()
    {
        string dir = Path.Combine(Path.GetTempPath(), $"yuyue-tr-secret-mig-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var secrets = new SecretStore(dir);
            var prefs = new DevicePrefs
            {
                TranslateApiKeys = new Dictionary<string, string> { ["tencent"] = "ak-legacy-123" },
                TranslateApiSecrets = new Dictionary<string, string> { ["tencent"] = "sk-legacy-456" },
            };

            bool migrated = LibraryService.MigrateLegacyTranslateSecrets(prefs, secrets);
            Assert.True(migrated);
            Assert.Null(prefs.TranslateApiKeys);
            Assert.Null(prefs.TranslateApiSecrets);
            Assert.Equal("ak-legacy-123", secrets.Get(LibraryService.TranslateApiKeySecretKey("tencent")));
            Assert.Equal("sk-legacy-456", secrets.Get(LibraryService.TranslateApiSecretSecretKey("tencent")));

            // Re-serialized prefs JSON must contain zero plaintext keys/secrets
            string prefsJson = JsonSerializer.Serialize(prefs);
            Assert.DoesNotContain("ak-legacy-123", prefsJson);
            Assert.DoesNotContain("sk-legacy-456", prefsJson);

            // Second pass is a no-op
            Assert.False(LibraryService.MigrateLegacyTranslateSecrets(prefs, secrets));

            // Fresh SecretStore instance decrypts migrated credentials
            var reloaded = new SecretStore(dir);
            Assert.Equal("ak-legacy-123", reloaded.Get(LibraryService.TranslateApiKeySecretKey("tencent")));
            Assert.Equal("sk-legacy-456", reloaded.Get(LibraryService.TranslateApiSecretSecretKey("tencent")));
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void CohereTierRawSpecAndInstalledBytesAreExact()
    {
        Assert.Equal(CohereListener.FullSpec.FileName, CohereListener.RawSpec(AsrModelTier.Full).FileName);
        Assert.Equal(CohereListener.NanoSpec.FileName, CohereListener.RawSpec(AsrModelTier.Nano).FileName);

        string dir = Path.Combine(Path.GetTempPath(), $"yuyue-cohere-size-{Guid.NewGuid():N}");
        string modelsDir = Path.Combine(dir, "models");
        Directory.CreateDirectory(modelsDir);
        try
        {
            File.WriteAllBytes(Path.Combine(modelsDir, CohereListener.NanoSpec.FileName), new byte[2048]);
            File.WriteAllBytes(Path.Combine(modelsDir, CohereListener.VadFileName), new byte[512]);
            Assert.Equal(2560L, CohereListener.InstalledTotalBytes(dir));
            Assert.True(CohereListener.IsInstalled(dir, AsrModelTier.Nano));
            Assert.False(CohereListener.IsInstalled(dir, AsrModelTier.Full));
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void HuggingFaceFallbackUrlsPrependMirrorForChinaAndKeepOrigin()
    {
        const string hf = "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf";
        var cn = ModelDownload.HuggingFaceFallbackUrls(hf, preferChina: true);
        Assert.Equal(2, cn.Count);
        Assert.Equal("https://hf-mirror.com/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf", cn[0]);
        Assert.Equal(hf, cn[1]);

        var global = ModelDownload.HuggingFaceFallbackUrls(hf, preferChina: false);
        Assert.Single(global);
        Assert.Equal(hf, global[0]);
    }
}
