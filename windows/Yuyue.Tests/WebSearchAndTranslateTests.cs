using Xunit;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class WebSearchAndTranslateTests
{
    [Fact]
    public void WebSearchBrandHashAndHostExtractionAreDeterministic()
    {
        ulong a = WebSearchUI.Fnv1a64("custom-1");
        ulong b = WebSearchUI.Fnv1a64("custom-1");
        Assert.Equal(a, b);
        Assert.NotEqual(a, WebSearchUI.Fnv1a64("custom-2"));
        Assert.Equal("www.bing.com", WebSearchUI.TryGetHost("https://www.bing.com/search?q={q}"));
    }

    [Fact]
    public void MultiTranslateBatchCapabilitiesAndErrorFormatting()
    {
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.MicrosoftEdge));
        Assert.True(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.TencentTmt));
        Assert.True(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.VolcengineMt));
        Assert.True(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.DeepLFree));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.GoogleFree));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.BilibiliTranslate));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.MyMemory));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.Lingva));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.ZhipuFree));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.SiliconFlowFree));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.XiaomiMimo));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.BaiduFanyi));
        Assert.False(MultiTranslateClient.SupportsNativeBatch(TranslateProviderKind.CustomHttp));

        var parsed = new TranslateParseResult(
            Ok: false,
            Translations: [],
            DetectedLang: null,
            Phonetic: null,
            Dict: [],
            ErrorKind: TranslateErrorKind.QuotaExceeded,
            ErrorCode: "FailedOperation.NoFreeAmount",
            ErrorMessage: "Monthly free quota exhausted");
        string msg = MultiTranslateClient.FormatError(parsed, 200);
        Assert.Contains("Monthly free quota exhausted", msg);
    }
}
