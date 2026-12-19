using Xunit;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class ForeignAndCompanionTests
{
    [Fact]
    public void GlossSize_NormalizesAndMapsCssStops()
    {
        Assert.Equal("md", ColorRulesDialog.NormalizeGlossSize(null));
        Assert.Equal("md", ColorRulesDialog.NormalizeGlossSize("unknown"));
        Assert.Null(ColorRulesDialog.GlossSizeCss("md"));
        Assert.Equal("sm", ColorRulesDialog.GlossSizeCss("SM"));
        Assert.Equal("lg", ColorRulesDialog.GlossSizeCss("lg"));
        Assert.Equal("xl", ColorRulesDialog.GlossSizeCss("xl"));
        Assert.Equal("xxl", ColorRulesDialog.GlossSizeCss("xxl"));

        Assert.True(ColorRulesDialog.GlossPreviewFontSize("sm") < ColorRulesDialog.GlossPreviewFontSize("md"));
        Assert.True(ColorRulesDialog.GlossPreviewFontSize("md") < ColorRulesDialog.GlossPreviewFontSize("lg"));
        Assert.True(ColorRulesDialog.GlossPreviewFontSize("lg") < ColorRulesDialog.GlossPreviewFontSize("xl"));
        Assert.True(ColorRulesDialog.GlossPreviewFontSize("xl") < ColorRulesDialog.GlossPreviewFontSize("xxl"));

        Assert.Equal(100, ColorRulesDialog.GlossPercent(null));
        Assert.Equal(145, ColorRulesDialog.GlossPercent("xxl"));
        Assert.Equal(120, ColorRulesDialog.GlossPercent("120%"));
        Assert.Equal(70, ColorRulesDialog.GlossPercent("40%"));
        Assert.Equal(160, ColorRulesDialog.GlossPercent("200%"));
        Assert.Equal("", ColorRulesDialog.GlossPresetKey("120%"));
        Assert.Equal("lg", ColorRulesDialog.GlossPresetKey("115%"));
        Assert.Equal("lg", ColorRulesDialog.FormatGlossStorage(115));
        Assert.Equal("120%", ColorRulesDialog.FormatGlossStorage(120));
        Assert.Null(ColorRulesDialog.GlossSizeCss("100%"));
        Assert.Equal("120%", ColorRulesDialog.GlossSizeCss("120%"));
        Assert.Equal("xxl", ColorRulesDialog.GlossSizeCss("145%"));
        Assert.True(ColorRulesDialog.GlossPreviewFontSize("xxl") < ColorRulesDialog.GlossPreviewFontSize("160%"));
    }

    [Fact]
    public void GlossColorsCss_ResolvesPaletteAndHexSpecs()
    {
        Assert.Null(ColorRulesDialog.GlossColorsCss(""));
        Assert.Null(ColorRulesDialog.GlossColorsCss("   "));

        string? paletteCss = ColorRulesDialog.GlossColorsCss("cobalt");
        Assert.NotNull(paletteCss);
        Assert.Contains("--yy-gl-l:#", paletteCss, StringComparison.Ordinal);
        Assert.Contains("--yy-gl-d:#", paletteCss, StringComparison.Ordinal);

        string? customCss = ColorRulesDialog.GlossColorsCss("#c04020");
        Assert.NotNull(customCss);
        Assert.Contains("--yy-gl-l:#", customCss, StringComparison.Ordinal);
        Assert.Contains("--yy-gl-d:#", customCss, StringComparison.Ordinal);
    }

    [Fact]
    public void ForeignWordVoice_ClassifiesPrefsAndResolvesAccent()
    {
        Assert.Equal(AudioPlayer.ForeignWordVoiceMode.FollowReading, AudioPlayer.ClassifyForeignWordVoicePref(""));
        Assert.Equal(AudioPlayer.ForeignWordVoiceMode.FollowReading, AudioPlayer.ClassifyForeignWordVoicePref("   "));
        Assert.Equal(AudioPlayer.ForeignWordVoiceMode.System, AudioPlayer.ClassifyForeignWordVoicePref(AudioPlayer.ForeignVoiceSystemSentinel));
        Assert.Equal(AudioPlayer.ForeignWordVoiceMode.Explicit, AudioPlayer.ClassifyForeignWordVoicePref("kokoro.bf_emma"));
        Assert.Equal(AudioPlayer.ForeignWordVoiceMode.Explicit, AudioPlayer.ClassifyForeignWordVoicePref("cloud.edge.en-GB-SoniaNeural"));

        Assert.Equal("en-GB", AudioPlayer.EffectiveForeignWordLanguage("en", "uk"));
        Assert.Equal("en-US", AudioPlayer.EffectiveForeignWordLanguage("en", "us"));
        Assert.Equal("en-US", AudioPlayer.EffectiveForeignWordLanguage(null, "us"));
        Assert.Equal("fr-FR", AudioPlayer.EffectiveForeignWordLanguage("fr-FR", "uk"));
    }

    [Fact]
    public void CompanionTypography_UsesExplicitCjkFirstFontAndLanguageTags()
    {
        Assert.Equal("zh-Hans", UiTypography.ResolveWindowLanguageTag(isTraditional: false, isEnglish: false));
        Assert.Equal("zh-Hant", UiTypography.ResolveWindowLanguageTag(isTraditional: true, isEnglish: false));
        Assert.Equal("en-US", UiTypography.ResolveWindowLanguageTag(isTraditional: false, isEnglish: true));

        Assert.StartsWith("Microsoft YaHei UI", UiTypography.ResolveCompanionFontFamily(isTraditional: false), StringComparison.Ordinal);
        Assert.StartsWith("Microsoft JhengHei UI", UiTypography.ResolveCompanionFontFamily(isTraditional: true), StringComparison.Ordinal);
        Assert.Equal("zh-Hans", UiTypography.ResolveCompanionLanguageTag(isTraditional: false));
        Assert.Equal("zh-Hant", UiTypography.ResolveCompanionLanguageTag(isTraditional: true));
    }

    [Fact]
    public void CompanionMarkdown_ParsesCjkBoldBoldItalicAndUnderscoreBoldSafely()
    {
        var boldSegs = CompanionClient.ParseRichSegments("它把**电子理论**称为**为什么不是“假说”**？");
        Assert.Contains(boldSegs, s => s.Kind == CompanionClient.CompanionRichKind.Bold && s.Text == "电子理论");
        Assert.Contains(boldSegs, s => s.Kind == CompanionClient.CompanionRichKind.Bold && s.Text == "为什么不是“假说”");

        var biSegs = CompanionClient.ParseRichSegments("重点是***核心定律***和__补充说明__，不破坏 foo__bar__baz。");
        Assert.Contains(biSegs, s => s.Kind == CompanionClient.CompanionRichKind.BoldItalic && s.Text == "核心定律");
        Assert.Contains(biSegs, s => s.Kind == CompanionClient.CompanionRichKind.Bold && s.Text == "补充说明");
        Assert.Contains(biSegs, s => s.Kind == CompanionClient.CompanionRichKind.Text && s.Text.Contains("foo__bar__baz", StringComparison.Ordinal));
    }
}
