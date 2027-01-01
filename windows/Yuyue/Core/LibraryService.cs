using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.UI.Xaml;
using Yuyue.Audiobook;
using Yuyue.Design;
using Yuyue.Pdf;
using Yuyue.Podcast;
using Yuyue.Settings;
using Yuyue.Speech;

namespace Yuyue.Core;

public sealed record WordLookupResult(string Headword, string? Phonetic, string Summary, string Source, string? Html = null);

public sealed class FishCatalogPaginationMeta
{
    public int PageNumber { get; set; } = 1;
    public bool HasMore { get; set; } = false;
    public int Total { get; set; } = 0;
    public string SortBy { get; set; } = "score";
}

/// <summary>
/// Device-local UI &amp; connection preferences (never synced; secrets stay in <see cref="SecretStore"/>).
/// </summary>
public sealed class DevicePrefs
{
    public string ThemeMode { get; set; } = "system"; // light | dark | system
    private string _tintId = YYTints.Default.Id;
    public string TintId
    {
        get => _tintId;
        // 旧版「系统蓝」已移除：读到存过的 winblue 时改回默认主题色；自定义十六进制颜色统一规范为大写 #RRGGBB。
        set
        {
            string trimmed = (value ?? "").Trim();
            if (string.Equals(trimmed, "winblue", StringComparison.OrdinalIgnoreCase))
                _tintId = YYTints.Default.Id;
            else if (ThemeHelper.IsCustomTint(trimmed))
                _tintId = trimmed.ToUpperInvariant();
            else
                _tintId = string.IsNullOrEmpty(trimmed) ? YYTints.Default.Id : trimmed;
        }
    }
    public string LastCustomTintHex { get; set; } = "#3B6EA5";
    public string AppIconId { get; set; } = ThemeHelper.DefaultAppIconId;
    public string UiFont { get; set; } = "system"; // system | serif | kai | wenkai | notoserif | notosans | hanrounded | file:<name> | local:<family>
    public double UiTextScale { get; set; } = 1.0; // 0.85 .. 1.30 (step 0.05)
    public bool FontRowCustomized { get; set; } = false;
    public List<string> UiPinnedFontIds { get; set; } = [];
    public bool UiFontRowCustomized { get; set; } = false;
    public bool PaperFollowAppearance { get; set; } = true;
    public string PaperLightId { get; set; } = "";
    public string PaperDarkId { get; set; } = "";
    public double CoverWidth { get; set; } = 118.0;
    public bool ShowProgress { get; set; } = true;
    public bool TwoColumns { get; set; } = true;
    public bool KeepAwakeWhileListening { get; set; } = true;
    public bool AutoCheckUpdates { get; set; } = true;
    public string UiLanguage { get; set; } = "system"; // system | zh-Hans | zh-Hant | en
    public string WatchedFolder { get; set; } = "";
    public bool WatchedFolderLinkSource { get; set; } = false;
    public string ObsidianFolder { get; set; } = "";
    public List<string> PinnedCollectionIds { get; set; } = [];

    // 外文阅读偏好（对齐 MacForeignSettings 默认值）
    public bool ForeignLookup { get; set; } = true;
    public bool ForeignSpeakOnLookup { get; set; } = true;
    public string ForeignVoiceId { get; set; } = ""; // "" = follow reading voice | "system" = OS system TTS | explicit voice ID
    public bool ForeignExpandDefinition { get; set; } = true;
    public int ForeignDefinitionHeightPx { get; set; } = 0; // 0 = adaptive default clamp(240, 45%, 480)
    public string ForeignAccent { get; set; } = "uk"; // uk | us
    public bool ForeignMarkVocab { get; set; } = true;
    public bool ForeignGlossEnabled { get; set; } = true;
    public byte GlossLevel { get; set; } = 3; // 2=四级, 3=六级, 4=考研, 5=雅思, 6=GRE
    public bool GlossVocabOnly { get; set; } = false;
    public string GlossSize { get; set; } = "md"; // sm | md | lg | xl | xxl
    public string GlossColor { get; set; } = ""; // "" = paper default | palette id | #RRGGBB
    public Dictionary<string, string> BookTranslateModes { get; set; } = new(); // off | bilingual | only（对齐 macOS TranslateMode）
    public Dictionary<string, string> BookTranslateTargets { get; set; } = new(); // auto | zh-baihua | zh-Hans | zh-Hant | en | ja | ...

    // 自定义搜索引擎查词偏好（引擎列表存储在 Rust Core CRDT 跨端同步）
    public string WebSearchPlacement { get; set; } = "off"; // rail | drawer | off
    public string WebSearchLastActivePlacement { get; set; } = "rail"; // rail | drawer
    public string WebSearchOpenMode { get; set; } = "inApp"; // inApp | external
    public bool WebSearchSmartLang { get; set; } = true;

    // 多引擎翻译本机偏好（API 密钥统一加密存储于 SecretStore / DPAPI，绝不写入 prefs.json 或同步日志）
    public string TranslateAiMode { get; set; } = "onDemand"; // onDemand | auto | off
    public string TranslateBilingualEngine { get; set; } = "auto";
    // Legacy plaintext dictionaries kept read-only for automatic one-time migration into DPAPI SecretStore.
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, string>? TranslateApiKeys { get; set; }
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, string>? TranslateApiSecrets { get; set; }

    // 阅读窗口亮度与护眼柔光（对齐 MacReaderBrightness）
    public bool ReaderBrightnessFollow { get; set; } = true;
    public double ReaderBrightness { get; set; } = 0.72;
    public bool ReaderEyeCare { get; set; } = false;

    // 休息提醒偏好（对齐 Apple / Android RestReminderPrefs）
    public bool RestReminderEnabled { get; set; } = false;
    public int RestReminderIntervalMinutes { get; set; } = 45;
    public bool RestReminderSkipDuringSleep { get; set; } = true;
    public bool RestReminderPauseAudio { get; set; } = true;

    // 翻页动画、点击翻页区域与翻页音效偏好（对齐 macOS / iOS / Android PageTurnPrefs）
    public string PageTurnAnimation { get; set; } = "slide"; // slide | cover | curl | none
    public string TapTurnZone { get; set; } = "horizontal"; // horizontal | vertical | both
    public bool TapTurnSwap { get; set; } = false;
    public bool PageTurnSound { get; set; } = false;
    public string PageTurnSoundStyle { get; set; } = "softPaper";
    public double PageTurnSoundVolume { get; set; } = 0.60;

    public Yuyue.Reader.PageTurnStyle EffectivePageTurnStyle() =>
        Yuyue.Reader.PageTurnStyleHelper.Parse(PageTurnAnimation);

    public void SetPageTurnStyle(Yuyue.Reader.PageTurnStyle style) =>
        PageTurnAnimation = Yuyue.Reader.PageTurnStyleHelper.Key(style);

    public Yuyue.Reader.TapTurnZone EffectiveTapTurnZone() =>
        Yuyue.Reader.TapTurnZoneHelper.Parse(TapTurnZone);

    public void SetTapTurnZone(Yuyue.Reader.TapTurnZone zone) =>
        TapTurnZone = Yuyue.Reader.TapTurnZoneHelper.Key(zone);

    // PDF 阅读偏好（按书保存对齐 PdfModel.swift）
    public Dictionary<string, string> PdfBookLayouts { get; set; } = new();
    public Dictionary<string, string> PdfBookFits { get; set; } = new();
    public HashSet<string> PdfNightBooks { get; set; } = new();
    public HashSet<string> PdfCropBooks { get; set; } = new();

    // 系统偏好
    public bool AutoLaunchOnLogin { get; set; } = false;
    public string UpdateChannel { get; set; } = "stable"; // stable | beta

    // 朗读偏好
    public string VoiceId { get; set; } = "";
    public string VoiceIdEn { get; set; } = "";
    public double SpeechRate { get; set; } = 1.0;
    public string AsrEngine { get; set; } = "cohere"; // legacy JSON field kept for prefs compatibility
    public string AsrModelTier { get; set; } = "nano"; // nano | full
    public string PokkaModelTier { get; set; } = "mini"; // mini | standard
    public bool AsrCleanMode { get; set; } = true;
    public bool AsrDiarizeEnabled { get; set; } = true;
    public HashSet<string> BookListenCustomVolumeBooks { get; set; } = new();
    public Dictionary<string, float> BookListenVolumes { get; set; } = new();
    public bool StepBySentence { get; set; } = false;
    public bool SmartRewind { get; set; } = true;
    public bool StepGuideSeen { get; set; } = false;
    public double CaptionXRatio { get; set; } = 0.5;
    public double CaptionYRatio { get; set; } = 0.78;
    public bool CaptionLocked { get; set; } = false;
    public bool CaptionShowCover { get; set; } = true;
    public string CaptionBackdrop { get; set; } = "frost";
    public double CaptionBackdropOpacity { get; set; } = 0.72;
    public string CloudVoiceAzureRegion { get; set; } = "eastasia";
    public Dictionary<string, List<string[]>> CachedCloudVoices { get; set; } = new();
    public Dictionary<string, List<string[]>> CustomCloudVoices { get; set; } = new();
    public Dictionary<string, FishCatalogPaginationMeta> FishCatalogMeta { get; set; } = new();
    public Dictionary<string, List<string>> CachedCloudModels { get; set; } = new();
    public Dictionary<string, string> ClonedElevenLabsVoiceIds { get; set; } = new();
    public HashSet<string> ClonedUseElevenLabs { get; set; } = new();
    public Dictionary<string, string> CloudVoiceBaseUrls { get; set; } = new();
    public Dictionary<string, string> CloudVoiceModels { get; set; } = new();
    public Dictionary<string, string> CloudVoiceCustomNames { get; set; } = new();
    public Dictionary<string, CustomTtsAdvancedParams> CloudVoiceAdvancedParams { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    public HashSet<string> CloudVoiceEnabled { get; set; } = new();
    public HashSet<string> CloudVoiceDismissed { get; set; } = new();
    public bool AiTierRoutingEnabled { get; set; } = true;
    public long AiDailyLlmTokenCap { get; set; } = 0; // 0 = unlimited
    public long AiDailyTtsCharCap { get; set; } = 0;  // 0 = unlimited
    public Dictionary<string, string> AiProviderFastModels { get; set; } = new();
    public List<string> PinnedFontIds { get; set; } = [];
    public string LastHighlightStyle { get; set; } = "Yellow";
    public bool GlobalEinkMode { get; set; } = false;
    public bool GlobalEinkGray { get; set; } = true;
    public double ReaderPanelWidth { get; set; } = 320.0;
    public string BooksSort { get; set; } = "recent";
    public string CollectionSort { get; set; } = "custom";
    public string NotesViewMode { get; set; } = "book"; // book | timeline
    public double AudiobookRate { get; set; } = 1.0;
    public bool AudiobookAudioFocus { get; set; } = false;
    public Dictionary<string, string> AudiobookTranscriptLangOverrides { get; set; } = new();
    public bool PodcastAudioFocus { get; set; } = false;
    public bool PodcastCleanFillers { get; set; } = false;
    public string QuoteShareLook { get; set; } = "cover";
    public string QuoteShareShape { get; set; } = "tall";
    public bool QuoteShareIncludeThought { get; set; } = true;
    public string TheatreSurface { get; set; } = "ambient"; // ambient | mist
    public HashSet<string> FinishedPromptedBooks { get; set; } = new();
    public bool FeedbackAttachInfo { get; set; } = true;
    public List<string> FeedbackDraftFiles { get; set; } = [];
    public Dictionary<string, string> RemoteAcquiredBooks { get; set; } = new();
    public Dictionary<string, float> AudiobookLoudnessGain { get; set; } = new();
    public Dictionary<string, string> SyncCompanionSeenTags { get; set; } = new();
    public Dictionary<string, string> SyncCompanionSentStamps { get; set; } = new();
    public Dictionary<string, string> SyncAudioSeenTags { get; set; } = new();
    public Dictionary<string, string> SyncAudioSentStamps { get; set; } = new();

    public Dictionary<string, string> VoiceIdsByLanguage { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    public List<string> ExtraVoiceLanguages { get; set; } = [];
    public string VoiceIdJa { get; set; } = "";
    public string VoiceIdFr { get; set; } = "";

    internal static string VoiceLanguage(string? language)
    {
        string raw = (language ?? "").Trim().Replace('_', '-');
        if (string.IsNullOrEmpty(raw)) return "zh";
        string primary = raw.Split('-')[0].ToLowerInvariant();
        if (string.IsNullOrEmpty(primary) || primary is "und" or "mul" or "zxx")
            return "zh";
        if (primary is "cmn" or "yue" or "wuu" or "nan" or "hak" or "zh")
            return "zh";
        return primary;
    }

    public string GetVoiceForLanguage(string? language)
    {
        string key = VoiceLanguage(language);
        if (VoiceIdsByLanguage is not null
            && VoiceIdsByLanguage.TryGetValue(key, out string? mapped)
            && !string.IsNullOrWhiteSpace(mapped))
        {
            return mapped;
        }
        return key switch
        {
            "zh" => VoiceId,
            "en" => VoiceIdEn,
            "ja" => VoiceIdJa,
            "fr" => VoiceIdFr,
            _ => "",
        };
    }

    public void SetVoiceForLanguage(string? language, string voiceId)
    {
        string key = VoiceLanguage(language);
        string clean = voiceId ?? "";
        VoiceIdsByLanguage ??= new(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrWhiteSpace(clean))
            VoiceIdsByLanguage.Remove(key);
        else
            VoiceIdsByLanguage[key] = clean;

        switch (key)
        {
            case "zh": VoiceId = clean; break;
            case "en": VoiceIdEn = clean; break;
            case "ja": VoiceIdJa = clean; break;
            case "fr": VoiceIdFr = clean; break;
        }
    }

    public void ClearVoicesMatching(Func<string, bool> predicate)
    {
        if (predicate(VoiceId)) VoiceId = "";
        if (predicate(VoiceIdEn)) VoiceIdEn = "";
        if (predicate(VoiceIdJa)) VoiceIdJa = "";
        if (predicate(VoiceIdFr)) VoiceIdFr = "";
        if (VoiceIdsByLanguage is null || VoiceIdsByLanguage.Count == 0) return;
        foreach (string k in VoiceIdsByLanguage.Keys.ToArray())
        {
            if (VoiceIdsByLanguage.TryGetValue(k, out string? v) && predicate(v ?? ""))
                VoiceIdsByLanguage.Remove(k);
        }
    }

    // 笔记导出目标偏好（Obsidian / Notion / flomo / 新枝）
    public string NotionPageId { get; set; } = "";
    public string NotionPageTitle { get; set; } = "";
    public Dictionary<string, string> NotionBookPageIds { get; set; } = new();
    public Dictionary<string, Dictionary<string, int>> ExportSentHashes { get; set; } = new();
    public Dictionary<string, string> ExportLastSummary { get; set; } = new();

    // 更新、反馈、阅读续接与远程书库偏好
    public string UpdateSkippedVersion { get; set; } = "";
    public string UpdateRemindVersion { get; set; } = "";
    public long UpdateRemindUntilMs { get; set; }
    public long? UpdateLastCheckedMs { get; set; }
    public ulong? UpdateCheckedBuild { get; set; }
    public bool UpdateLastWasCurrent { get; set; } = true;
    public string FeedbackDraftText { get; set; } = "";
    public Dictionary<string, long[]> SleepReturnSpots { get; set; } = new();
    public string RemoteSourcesJson { get; set; } = "";
    public string PodcastStudioVoiceStyle { get; set; } = "studio-duo-zh";
    public Dictionary<string, bool> PodcastRememberedVoices { get; set; } = new();
    public double PodcastRate { get; set; } = 1.0;
    public bool PodcastStepBySentence { get; set; } = false;
    public bool PodcastStepGuideSeen { get; set; } = false;

    // 同步配置
    public string SyncMethod { get; set; } = "none"; // none | webdav | s3 | folder | gdrive | onedrive
    public string WebDavUrl { get; set; } = "https://dav.jianguoyun.com/dav/";
    public string WebDavUser { get; set; } = "";
    public string WebDavFolder { get; set; } = "yuyue";
    public string WebDavCertSha256 { get; set; } = "";
    public string WebDavCertHost { get; set; } = "";
    public string S3Endpoint { get; set; } = "";
    public string S3Bucket { get; set; } = "";
    public string S3AccessKeyId { get; set; } = "";
    public string S3Region { get; set; } = "";
    public string S3Prefix { get; set; } = "yuyue";
    public string S3Addressing { get; set; } = "auto"; // auto | path | virtual
    public string S3UserAgent { get; set; } = "";
    public string SyncLocalFolder { get; set; } = "";
    public string GoogleClientId { get; set; } = "";
    public string GoogleEmail { get; set; } = "";
    public string OneDriveEmail { get; set; } = "";
    public bool SyncReading { get; set; } = true;
    public bool SyncNotes { get; set; } = true;
    public bool SyncSettings { get; set; } = true;
    public bool SyncFiles { get; set; } = true;
    public bool SyncRecordings { get; set; } = false;
    public long? LastSyncedUnixMs { get; set; }
    public string SyncWrittenVersion { get; set; } = "";
    public List<string> SyncPreviousLeftOut { get; set; } = [];
    public Dictionary<string, string> SyncSeenTags { get; set; } = new();

    // 外部进度同步 · KOReader Progress Sync (KOSync API v1)
    public bool KosyncEnabled { get; set; } = false;
    public string KosyncServerUrl { get; set; } = "";
    public string KosyncUsername { get; set; } = "";
    public string KosyncDeviceName { get; set; } = "";
    public string KosyncMatchMode { get; set; } = "binary"; // binary | filename
    public long? KosyncLastSyncedUnixMs { get; set; }

    // AI 书伴配置（支持多服务商独立存储 Key / Model / URL）
    public string AiProvider { get; set; } = "deepseek";
    public string AiBaseUrl { get; set; } = "https://api.deepseek.com/v1";
    public string AiModel { get; set; } = "deepseek-chat";
    public List<string> ConfiguredAiProviders { get; set; } = ["deepseek"];
    public Dictionary<string, string> AiProviderModels { get; set; } = new();
    public Dictionary<string, List<string>> AiRecentModels { get; set; } = new();
    public Dictionary<string, List<string>> CachedAiProviderModels { get; set; } = new();
    public List<string> StarredAiModels { get; set; } = [];
    public List<string> GlobalRecentAiModels { get; set; } = [];
    public Dictionary<string, string> AiProviderUrls { get; set; } = new();
    public Dictionary<string, string> AiCustomProviderNames { get; set; } = new();
    public List<CompanionPromptItem>? CompanionQuickPrompts { get; set; }
    public string CompanionGlobalPrompt { get; set; } = "";
    public string CompanionSelectionAction { get; set; } = "";
    public bool CompanionIncludeNotes { get; set; } = true;
    public bool CompanionCloudDisclosed { get; set; } = false;
    public Dictionary<string, string> CompanionEndpointToolCaps { get; set; } = new();
    public string CompanionDisplayMode { get; set; } = "sidebar"; // sidebar | floating
    public double CompanionFloatWidth { get; set; } = 404.0;
    public double CompanionFloatHeight { get; set; } = 600.0;
    public double? CompanionFloatX { get; set; }
    public double? CompanionFloatY { get; set; }
    public int? CompanionFloatScreenX { get; set; }
    public int? CompanionFloatScreenY { get; set; }

    // 背景白噪音偏好（对齐 SoundLibrary）
    public string AmbientSoundId { get; set; } = ""; // "" | rain | fire | stream | night | cafe | wind
    public double AmbientSoundVolume { get; set; } = 0.25;

    // 匿名使用统计偏好（默认开启，可随时在「关于」关闭）
    public bool AnalyticsEnabled { get; set; } = true;
    public string AnalyticsDistinctId { get; set; } = "";
    public string AnalyticsLastVersion { get; set; } = "";

    // Windows 11 原生交互与窗口壳层偏好
    public bool OpenBookInTab { get; set; } = true;
    public bool RestoreLastTabs { get; set; } = true;
    public List<SavedTabEntry> LastOpenTabs { get; set; } = [];
    public string CloseWindowBehavior { get; set; } = "tray_when_playing"; // tray_when_playing | always_tray | exit
    public bool ShelfSingleClickOpen { get; set; } = false; // false = 单击选中 + 双击打开 (Win11默认); true = 单击直开
    public string ShelfViewMode { get; set; } = "grid"; // grid | list
    public string ShelfSortDirection { get; set; } = "desc"; // asc | desc
    public string LastShelfSection { get; set; } = "all"; // all | progress | podcasts | audio | notes | words | collections | col:<id>
    public bool NavPaneCompact { get; set; } = false;
    public string ReaderSpaceAction { get; set; } = "smart"; // smart (静读翻页/听书暂停) | listen (始终朗读暂停)
    public string CustomShortcutsJson { get; set; } = "";
    public string ReaderBottomBarMode { get; set; } = "floating"; // floating (悬浮胶囊) | docked (经典固定底栏)
    public bool ReaderFloatingBarPinned { get; set; } = false; // 悬浮胶囊是否常驻显示
    public string ReaderFooterMode { get; set; } = "bookPage"; // bookPage | chapterRemain | bookRemain
    public bool HideReaderFooter { get; set; } = false;
    public bool KeepProgressHairline { get; set; } = true;
    public bool ShowProgressHairline { get; set; } = false;
    public bool HideChapterMeta { get; set; } = false;
    public bool ReaderChapterSummaryAtTop { get; set; } = true;
    public bool UseWarmMica { get; set; } = true;
    public double ReaderLeftPaneWidth { get; set; } = 260.0;
    public double ReaderScrollWidth { get; set; } = 0;
    public Yuyue.Reader.AutoPageOptions? ReaderAutoPage { get; set; }
    public bool ReaderLeftPaneOpen { get; set; } = false;
    public string ReaderLeftPaneTab { get; set; } = "toc"; // toc | bookmarks | search
    public int MainWindowWidth { get; set; } = WindowPlacementMath.DefaultMainWidthDip;
    public int MainWindowHeight { get; set; } = WindowPlacementMath.DefaultMainHeightDip;
    public int? MainWindowX { get; set; }
    public int? MainWindowY { get; set; }
    public int? MainWindowPhysicalWidth { get; set; }
    public int? MainWindowPhysicalHeight { get; set; }
    public uint? MainWindowDpi { get; set; }
    public bool MainWindowMaximized { get; set; } = false;
    public int? MiniPlayerX { get; set; }
    public int? MiniPlayerY { get; set; }

    public ElementTheme ToElementTheme() => ThemeMode switch
    {
        "light" => ElementTheme.Light,
        "dark" => ElementTheme.Dark,
        _ => ElementTheme.Default,
    };

    public YYTint Tint => ThemeHelper.ResolveTint(TintId);
}

public sealed record SavedTabEntry(string BookId, string Kind, string? SplitBookId = null);

public sealed class CustomTtsAdvancedParams
{
    public string ModelOverride { get; set; } = "";
    public string ResponseFormat { get; set; } = "auto"; // auto | mp3 | wav | opus | aac
    public string LanguageParamMode { get; set; } = "off"; // off | auto | custom
    public string CustomLanguageTag { get; set; } = "";
    public string DefaultInstructions { get; set; } = "";
    public string ExtraBodyJson { get; set; } = "";
    public string CustomHeadersJson { get; set; } = "";

    [JsonIgnore]
    public bool IsDefault =>
        string.IsNullOrWhiteSpace(ModelOverride)
        && (string.IsNullOrWhiteSpace(ResponseFormat) || string.Equals(ResponseFormat.Trim(), "auto", StringComparison.OrdinalIgnoreCase))
        && (string.IsNullOrWhiteSpace(LanguageParamMode) || string.Equals(LanguageParamMode.Trim(), "off", StringComparison.OrdinalIgnoreCase))
        && string.IsNullOrWhiteSpace(CustomLanguageTag)
        && string.IsNullOrWhiteSpace(DefaultInstructions)
        && string.IsNullOrWhiteSpace(ExtraBodyJson)
        && string.IsNullOrWhiteSpace(CustomHeadersJson);
}

public sealed class CompanionPromptItem
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Command { get; set; } = "";
    public string Prompt { get; set; } = "";
    public string Title { get; set; } = "";

    [JsonIgnore]
    public string DisplayTitle
    {
        get
        {
            string cleanTitle = (Title ?? "").Trim();
            if (!string.IsNullOrEmpty(cleanTitle)) return cleanTitle;
            string raw = (Prompt ?? "").Trim();
            int nl = raw.IndexOfAny(['\r', '\n']);
            string firstLine = (nl >= 0 ? raw[..nl] : raw).Trim();
            return firstLine.Length > 24 ? firstLine[..24] + "…" : firstLine;
        }
    }
}

/// <summary>
/// 1:1 port of macOS <c>CompanionPrompts</c> (<c>BookCompanion.swift</c>):
/// user-saved quick prompts (max 8, optional short title, generous body length), global system prompt,
/// and customizable selection "问书伴" behavior.
/// </summary>
public static class CompanionPromptsHelper
{
    public const int MaxCount = 8;
    public const int MaxLength = 30_000;
    public const int MaxTitleLength = 30;
    public const int MaxCommandLength = 20;
    public const string SelectionActionExplain = "explain";
    public const string SelectionActionPromptPrefix = "prompt:";

    public static readonly HashSet<string> ReservedCommands = new(StringComparer.OrdinalIgnoreCase)
    {
        "recap", "chapter", "characters", "explain", "quote", "quiz", "notes",
        "read", "whole", "model", "clear", "settings",
    };

    public static List<CompanionPromptItem> CreateDefaults() =>
    [
        new() { Id = "default-grammar", Command = "grammar", Prompt = L10n.T("拆解这句语法与长难句") },
        new() { Id = "default-baihua", Command = "baihua", Prompt = L10n.T("把这段古文译成现代白话") },
        new() { Id = "default-logic", Command = "logic", Prompt = L10n.T("提炼核心论点与逻辑") },
    ];

    public static List<CompanionPromptItem> GetItems(DevicePrefs prefs) =>
        prefs.CompanionQuickPrompts is null
            ? CreateDefaults()
            : Normalize(prefs.CompanionQuickPrompts);

    public static string GetGlobalPrompt(DevicePrefs prefs)
    {
        string raw = (prefs.CompanionGlobalPrompt ?? "").Trim();
        return raw.Length > MaxLength ? raw[..MaxLength] : raw;
    }

    public static void SetGlobalPrompt(DevicePrefs prefs, string? value)
    {
        string clean = (value ?? "").Trim();
        if (clean.Length > MaxLength) clean = clean[..MaxLength];
        prefs.CompanionGlobalPrompt = clean;
    }

    public static string SanitizeTitle(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        int nl = raw.IndexOfAny(['\r', '\n']);
        string first = (nl >= 0 ? raw[..nl] : raw).Trim();
        return first.Length > MaxTitleLength ? first[..MaxTitleLength] : first;
    }

    public static string SelectionActionLabel(DevicePrefs prefs) =>
        SelectionActionLabel(prefs.CompanionSelectionAction, GetItems(prefs));

    public static string SelectionActionLabel(string? action, IReadOnlyList<CompanionPromptItem> items)
    {
        string act = (action ?? "").Trim();
        if (string.Equals(act, SelectionActionExplain, StringComparison.Ordinal))
            return L10n.T("一键：结合前文解读");
        if (act.StartsWith(SelectionActionPromptPrefix, StringComparison.Ordinal))
        {
            string pid = act[SelectionActionPromptPrefix.Length..];
            var hit = items.FirstOrDefault(x => string.Equals(x.Id, pid, StringComparison.Ordinal));
            if (hit is not null)
                return L10n.T($"一键：/{hit.Command} · {hit.DisplayTitle}");
        }
        return L10n.T("先放入输入框（默认）");
    }

    public static (string Question, string? DisplayTitle)? ResolvedSelectionPrompt(DevicePrefs prefs) =>
        ResolvedSelectionPrompt(prefs.CompanionSelectionAction, GetItems(prefs));

    public static (string Question, string? DisplayTitle)? ResolvedSelectionPrompt(string? action, IReadOnlyList<CompanionPromptItem> items)
    {
        string act = (action ?? "").Trim();
        if (string.Equals(act, SelectionActionExplain, StringComparison.Ordinal))
            return (L10n.T("请结合前文解读这段话。"), L10n.T("结合前文解读"));
        if (act.StartsWith(SelectionActionPromptPrefix, StringComparison.Ordinal))
        {
            string pid = act[SelectionActionPromptPrefix.Length..];
            var hit = items.FirstOrDefault(x => string.Equals(x.Id, pid, StringComparison.Ordinal));
            if (hit is not null)
                return (hit.Prompt, hit.DisplayTitle);
        }
        return null;
    }

    public static bool IsDefault(DevicePrefs prefs)
    {
        if (prefs.CompanionQuickPrompts is null) return true;
        var cur = Normalize(prefs.CompanionQuickPrompts);
        var def = CreateDefaults();
        if (cur.Count != def.Count) return false;
        for (int i = 0; i < cur.Count; i++)
        {
            if (!string.Equals(cur[i].Id, def[i].Id, StringComparison.Ordinal)
                || !string.Equals(cur[i].Command, def[i].Command, StringComparison.OrdinalIgnoreCase)
                || !string.Equals(cur[i].Prompt, def[i].Prompt, StringComparison.Ordinal)
                || !string.Equals(cur[i].Title, def[i].Title, StringComparison.Ordinal))
                return false;
        }
        return true;
    }

    public static string NextDefaultCommand(IEnumerable<CompanionPromptItem> existing)
    {
        var used = new HashSet<string>(ReservedCommands, StringComparer.OrdinalIgnoreCase);
        foreach (var it in existing)
            if (!string.IsNullOrWhiteSpace(it.Command)) used.Add(it.Command);
        int n = 1;
        while (used.Contains($"ask{n}")) n++;
        return $"ask{n}";
    }

    public static string SanitizeCommand(
        string? raw,
        string fallback,
        IEnumerable<CompanionPromptItem> existing,
        string? excludingId = null)
    {
        static string CleanToken(string? s)
        {
            if (string.IsNullOrWhiteSpace(s)) return "";
            var trimmed = s.Trim().TrimStart('/', '／');
            var chars = trimmed.Where(c => !char.IsWhiteSpace(c)).ToArray();
            return new string(chars).ToLowerInvariant();
        }

        string stripped = CleanToken(raw);
        string cleanFallback = CleanToken(fallback);
        string baseCmd = string.IsNullOrEmpty(stripped)
            ? (string.IsNullOrEmpty(cleanFallback) ? "ask1" : cleanFallback)
            : stripped;
        if (baseCmd.Length > MaxCommandLength) baseCmd = baseCmd[..MaxCommandLength];

        var used = new HashSet<string>(ReservedCommands, StringComparer.OrdinalIgnoreCase);
        foreach (var it in existing)
        {
            if (excludingId is not null && string.Equals(it.Id, excludingId, StringComparison.Ordinal)) continue;
            if (!string.IsNullOrWhiteSpace(it.Command)) used.Add(it.Command);
        }
        if (!used.Contains(baseCmd)) return baseCmd;

        int n = 2;
        while (true)
        {
            string suffix = n.ToString();
            int prefixLen = Math.Max(1, MaxCommandLength - suffix.Length);
            string candidate = (baseCmd.Length > prefixLen ? baseCmd[..prefixLen] : baseCmd) + suffix;
            if (!used.Contains(candidate)) return candidate;
            n++;
        }
    }

    public static List<CompanionPromptItem> Normalize(IEnumerable<CompanionPromptItem> rawItems)
    {
        var seenPrompts = new HashSet<string>(StringComparer.Ordinal);
        var seenIds = new HashSet<string>(StringComparer.Ordinal);
        var outList = new List<CompanionPromptItem>();
        foreach (var raw in rawItems)
        {
            if (raw is null) continue;
            string p = (raw.Prompt ?? "").Trim();
            if (p.Length > MaxLength) p = p[..MaxLength];
            if (string.IsNullOrEmpty(p) || !seenPrompts.Add(p)) continue;

            string id = (raw.Id ?? "").Trim();
            if (string.IsNullOrEmpty(id) || !seenIds.Add(id))
            {
                id = Guid.NewGuid().ToString("N");
                seenIds.Add(id);
            }
            string fb = NextDefaultCommand(outList);
            string cmd = SanitizeCommand(raw.Command, fb, outList, excludingId: id);
            string title = SanitizeTitle(raw.Title);
            outList.Add(new CompanionPromptItem { Id = id, Command = cmd, Prompt = p, Title = title });
            if (outList.Count >= MaxCount) break;
        }
        return outList;
    }

    public static bool Upsert(DevicePrefs prefs, CompanionPromptItem item)
    {
        var list = GetItems(prefs);
        string p = (item.Prompt ?? "").Trim();
        if (p.Length > MaxLength) p = p[..MaxLength];
        if (string.IsNullOrEmpty(p)) return false;
        string title = SanitizeTitle(item.Title);

        int idx = list.FindIndex(x => string.Equals(x.Id, item.Id, StringComparison.Ordinal));
        if (idx >= 0)
        {
            if (list.Where((_, i) => i != idx).Any(x => string.Equals(x.Prompt, p, StringComparison.Ordinal)))
                return false;
            string cmd = SanitizeCommand(item.Command, list[idx].Command, list, excludingId: item.Id);
            list[idx] = new CompanionPromptItem { Id = item.Id, Command = cmd, Prompt = p, Title = title };
            prefs.CompanionQuickPrompts = Normalize(list);
            return true;
        }

        if (list.Count >= MaxCount || list.Any(x => string.Equals(x.Prompt, p, StringComparison.Ordinal)))
            return false;
        string id = string.IsNullOrWhiteSpace(item.Id) ? Guid.NewGuid().ToString("N") : item.Id.Trim();
        string fb = NextDefaultCommand(list);
        string newCmd = SanitizeCommand(item.Command, fb, list, excludingId: id);
        list.Add(new CompanionPromptItem { Id = id, Command = newCmd, Prompt = p, Title = title });
        prefs.CompanionQuickPrompts = Normalize(list);
        return true;
    }

    public static void Remove(DevicePrefs prefs, string id)
    {
        var list = GetItems(prefs);
        list.RemoveAll(x => string.Equals(x.Id, id, StringComparison.Ordinal));
        prefs.CompanionQuickPrompts = Normalize(list);
        if (string.Equals(prefs.CompanionSelectionAction, SelectionActionPromptPrefix + id, StringComparison.Ordinal))
            prefs.CompanionSelectionAction = "";
    }

    public static void ResetDefaults(DevicePrefs prefs)
    {
        prefs.CompanionQuickPrompts = null;
        if (prefs.CompanionSelectionAction is { } selectionAction
            && selectionAction.StartsWith(SelectionActionPromptPrefix, StringComparison.Ordinal))
        {
            string pid = selectionAction[SelectionActionPromptPrefix.Length..];
            if (!CreateDefaults().Any(d => string.Equals(d.Id, pid, StringComparison.Ordinal)))
                prefs.CompanionSelectionAction = "";
        }
    }
}

/// <summary>
/// Single process-wide facade over <see cref="YuyueCore"/> (Rust).
/// All rules, parsing, progress and operation-log writes live in core; the UI only draws.
/// </summary>
public sealed class LibraryService : IDisposable
{
    public YuyueCore Core { get; }
    public LibraryLocationInfo Location { get; }
    public string DataDir { get; }
    public DevicePrefs Prefs { get; }
    public SecretStore Secrets { get; }
    public SyncService Sync { get; }
    public KosyncService Kosync { get; }
    public CompanionUsageLedger Usage { get; }
    public CompanionClient Companion { get; }
    public BuiltInEcdict Ecdict { get; }
    public MiliVoiceModel Mili { get; }
    public PokkaVoiceModel Pokka { get; }
    public NeuTtsVoiceModel NeuTts { get; }
    public KokoroVoiceModel Kokoro { get; }
    public LiveVoiceModel LiveVoice { get; }
    public AudiobookWork AudiobookWork { get; }
    public AudiobookLiveTranscriptService AudiobookLiveTranscript => AudiobookWork.LiveTranscript;
    public TheatreWorker Theatre => TheatreWorker.Shared;
    public CloudVoiceService CloudVoices { get; }
    public FontShelfService Fonts { get; }
    public PodcastService Podcasts { get; }
    public WatchedFolderService WatchedFolder { get; }
    public NoteExportService NoteExports { get; }
    public UpdateAndFeedbackService Updates { get; }
    public SystemIntegrationService SystemIntegration { get; }
    public RemoteLibraryService RemoteLibraries { get; }
    public RecordingShareServer RecordingShare { get; }
    public Yuyue.Reader.PageTurnSoundService PageTurnSounds { get; }
    public ShortcutService Shortcuts { get; }
    public SettingsHistoryStore SettingsHistory { get; }
    public AirTrafficClient Analytics { get; }

    private readonly string _prefsPath;

    public static readonly string[] SupportedExtensions = [".epub", ".txt", ".md", ".markdown", ".pdf", ".mobi", ".azw3", ".azw", ".prc"];

    public LibraryService(string? customDataDir = null)
    {
        Location = ResolveLocation(customDataDir);
        DataDir = Location.DataDir;
        Directory.CreateDirectory(DataDir);
        Yuyue.Reader.ReaderWebViewHost.RegisterUserDataDir(
            DataDir,
            LibraryLocation.ResolveWebView2UserDataDir(Location));
        _prefsPath = Path.Combine(DataDir, "windows-prefs.json");
        bool firstLaunch = !File.Exists(_prefsPath);
        Prefs = LoadPrefs(_prefsPath);
        CompanionClient.ResolveSavedModels(Prefs);
        Secrets = new SecretStore(DataDir);

        ApplyUiLanguage();

        var deviceName = Environment.MachineName;
        if (string.IsNullOrWhiteSpace(deviceName)) deviceName = "Windows PC";

        Core = YuyueCore.Open(DataDir, deviceName, "windows");
        if (firstLaunch)
        {
            try
            {
                var rs = Core.ReaderSettings();
                if (rs.Paper == Paper.Plain)
                {
                    Core.SetReaderSettings(rs with { Paper = Paper.Kami });
                }
            }
            catch { }
            SavePrefs();
        }
        Analytics = new AirTrafficClient(Prefs, SavePrefs);
        Usage = new CompanionUsageLedger(DataDir, () => Prefs.AiDailyLlmTokenCap, () => Prefs.AiDailyTtsCharCap);
        Ecdict = new BuiltInEcdict();
        Mili = new MiliVoiceModel(DataDir, (langKey, vid) =>
        {
            Prefs.SetVoiceForLanguage(langKey, vid);
            SavePrefs();
        });
        Pokka = new PokkaVoiceModel(
            DataDir,
            getPreferredTier: () => PokkaVoiceModel.ParseTier(Prefs.PokkaModelTier),
            setPreferredTier: tier =>
            {
                Prefs.PokkaModelTier = PokkaVoiceModel.TierKey(tier);
                SavePrefs();
            },
            applyPendingVoice: (langKey, vid) =>
            {
                Prefs.SetVoiceForLanguage(langKey, vid);
                SavePrefs();
            });
        NeuTts = new NeuTtsVoiceModel(DataDir, (langKey, vid) =>
        {
            Prefs.SetVoiceForLanguage(langKey, vid);
            SavePrefs();
        });
        Kokoro = new KokoroVoiceModel(Core, DataDir, (langKey, vid) =>
        {
            Prefs.SetVoiceForLanguage(langKey, vid);
            SavePrefs();
        });
        LiveVoice = new LiveVoiceModel(Core, DataDir);
        AudiobookWork = new AudiobookWork(Core, DataDir, () => Analytics.TrackAudioFeatureUsed("audiobook_align"), library: this);
        if (MigrateLegacyTranslateSecrets(Prefs, Secrets))
            SavePrefs();
        CloudVoices = new CloudVoiceService(this);
        Fonts = new FontShelfService(Core.FontsDir());
        Sync = new SyncService(this);
        Kosync = new KosyncService(this);
        Companion = new CompanionClient(this);
        Podcasts = new PodcastService(this);
        WatchedFolder = new WatchedFolderService(this);
        NoteExports = new NoteExportService(this);
        Updates = new UpdateAndFeedbackService(this);
        SystemIntegration = new SystemIntegrationService(this);
        RemoteLibraries = new RemoteLibraryService(this);
        RecordingShare = new RecordingShareServer(this);
        RecordingShare.Start();
        PageTurnSounds = new Yuyue.Reader.PageTurnSoundService(this);
        Shortcuts = new ShortcutService(this);
        SettingsHistory = new SettingsHistoryStore(DataDir)
        {
            PersistentActuator = ApplyPersistedHistoryRecord,
        };

        // Background purge of books deleted more than 30 days ago (1:1 Apple Library.swift)
        var coreRef = Core;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(3000).ConfigureAwait(false);
                coreRef.PurgeDeleted(30L * 24 * 3600 * 1000);
                coreRef.PruneSectionCache(50u, 300UL * 1024UL * 1024UL);
            }
            catch { }
        });
    }

    public void ApplyUiLanguage()
    {
        string uiLang = Prefs.UiLanguage switch
        {
            "en" => "en",
            "zh-Hans" => "zh-Hans",
            "zh-Hant" => "zh-Hant",
            _ => SystemUiLanguage(),
        };
        L10n.IsEnglish = uiLang == "en";
        L10n.IsTraditional = uiLang == "zh-Hant";
        YuyueCoreMethods.SetUiLanguage(uiLang);
    }

    public static string SystemUiLanguage()
    {
        var culture = CultureInfo.CurrentUICulture;
        string tag = (culture.IetfLanguageTag ?? culture.Name ?? "").Replace('_', '-');
        if (tag.StartsWith("en", StringComparison.OrdinalIgnoreCase)) return "en";
        if (tag.StartsWith("zh-Hant", StringComparison.OrdinalIgnoreCase)
            || tag.StartsWith("zh-TW", StringComparison.OrdinalIgnoreCase)
            || tag.StartsWith("zh-HK", StringComparison.OrdinalIgnoreCase)
            || tag.StartsWith("zh-MO", StringComparison.OrdinalIgnoreCase))
            return "zh-Hant";
        return "zh-Hans";
    }

    private static DevicePrefs LoadPrefs(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                return JsonSerializer.Deserialize<DevicePrefs>(File.ReadAllText(path)) ?? new DevicePrefs();
            }
        }
        catch { /* fall back to defaults */ }
        return new DevicePrefs();
    }

    private static readonly JsonSerializerOptions s_prefsJsonOptions = new() { WriteIndented = true };
    private readonly object _prefsWriteLock = new();
    private System.Threading.Timer? _prefsDebounceTimer;
    private volatile bool _prefsWritePending;

    public event Action? PrefsSaved;
    public event Action? ReaderSettingsSaved;

    public void SavePrefs()
    {
        lock (_prefsWriteLock)
        {
            _prefsWritePending = false;
            _prefsDebounceTimer?.Change(Timeout.Infinite, Timeout.Infinite);
            WritePrefsLocked();
        }
        PrefsSaved?.Invoke();
    }

    public void SavePrefsDebounced(int delayMs = 250)
    {
        lock (_prefsWriteLock)
        {
            _prefsWritePending = true;
            _prefsDebounceTimer ??= new System.Threading.Timer(_ => FlushPendingPrefs(), null, Timeout.Infinite, Timeout.Infinite);
            _prefsDebounceTimer.Change(Math.Max(50, delayMs), Timeout.Infinite);
        }
        PrefsSaved?.Invoke();
    }

    public void FlushPendingPrefs()
    {
        lock (_prefsWriteLock)
        {
            if (!_prefsWritePending) return;
            _prefsWritePending = false;
            WritePrefsLocked();
        }
    }

    private void WritePrefsLocked()
    {
        try
        {
            File.WriteAllText(_prefsPath, JsonSerializer.Serialize(Prefs, s_prefsJsonOptions));
        }
        catch { /* ignore */ }
    }

    private static LibraryLocationInfo ResolveLocation(string? customDataDir)
    {
        if (!string.IsNullOrWhiteSpace(customDataDir))
            return new LibraryLocationInfo(Path.GetFullPath(customDataDir), LibraryLocationKind.CustomLocation, customDataDir);

        return LibraryLocation.Resolve(Environment.GetCommandLineArgs());
    }

    // Books & Shelf
    public IReadOnlyList<BookSummary> GetBooks() => Core.Books();

    public IReadOnlyList<BookSummary> GetShelfBooks() =>
        Core.Books().Where(b => b.Format != BookFormat.Podcast && !b.Record).ToArray();

    public IReadOnlyList<BookSummary> GetKeptBooks() =>
        Core.Books().Where(b => b.Format != BookFormat.Podcast).ToArray();

    public (IReadOnlyList<BookSummary> ShelfBooks, IReadOnlyList<BookSummary> KeptBooks) GetShelfAndKeptBooks()
    {
        var all = Core.Books();
        var kept = all.Where(b => b.Format != BookFormat.Podcast).ToArray();
        var shelf = kept.Where(b => !b.Record).ToArray();
        return (shelf, kept);
    }

    public IReadOnlyList<BookCollection> GetCollections() => Core.Collections();
    public Dictionary<string, uint> GetMarkCounts() => Core.MarkCounts();
    public BookSummary ImportBook(string filePath) => Core.ImportBook(filePath);
    public string? TakeImportNotice(string bookId) { try { return Core.TakeImportNotice(bookId); } catch { return null; } }

    public async Task<BookSummary> ImportBookWithExtrasAsync(string filePath, string? fallbackTitle = null, string? fallbackAuthor = null, byte[]? fallbackCover = null, bool linkSource = false, string? resourceDir = null)
    {
        var summary = await Task.Run(() =>
        {
            if (!string.IsNullOrWhiteSpace(resourceDir))
                return linkSource ? Core.LinkBookInDir(filePath, resourceDir) : Core.ImportBookInDir(filePath, resourceDir);
            return linkSource ? Core.LinkBook(filePath) : Core.ImportBook(filePath);
        });
        return await ApplyImportExtrasAsync(summary, Path.GetFileNameWithoutExtension(filePath), filePath, fallbackTitle, fallbackAuthor, fallbackCover);
    }

    public async Task<BookSummary> LinkZipEntryWithExtrasAsync(string archivePath, string entryName, uint entryIndex, string? fallbackTitle = null)
    {
        var summary = await Task.Run(() => Core.LinkZipEntry(archivePath, entryName, entryIndex));
        return await ApplyImportExtrasAsync(summary, Path.GetFileNameWithoutExtension(entryName), null, fallbackTitle, null, null);
    }

    private async Task<BookSummary> ApplyImportExtrasAsync(
        BookSummary summary,
        string stem,
        string? fallbackFilePath,
        string? fallbackTitle,
        string? fallbackAuthor,
        byte[]? fallbackCover)
    {
        string? cleanTitle = string.IsNullOrWhiteSpace(fallbackTitle) ? null : fallbackTitle.Trim();
        string[] cleanAuthors = string.IsNullOrWhiteSpace(fallbackAuthor)
            ? []
            : fallbackAuthor.Split(['、', ',', '，', ';', '；', '/'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

        if (summary.Format == BookFormat.Pdf)
        {
            if (summary.ReadMinutes != 0) return summary;
            try
            {
                string? orig = TryOriginalFile(summary.Id) ?? fallbackFilePath;
                if (!string.IsNullOrEmpty(orig))
                {
                    var info = await PdfInfoReader.ReadAsync(orig);
                    string? title = string.IsNullOrWhiteSpace(info.Title) || info.Title == stem ? (cleanTitle ?? info.Title) : info.Title;
                    string[] authors = info.Authors.Length == 0 && cleanAuthors.Length > 0 ? cleanAuthors : info.Authors;
                    var merged = new PdfInfo(info.Pages, title, authors, info.Characters, info.Cover ?? fallbackCover);
                    summary = await Task.Run(() => Core.SetPdfInfo(summary.Id, merged));
                }
            }
            catch { }
            return summary;
        }
        bool needsTitle = cleanTitle is not null && (string.IsNullOrWhiteSpace(summary.Title) || summary.Title == stem);
        bool needsAuthors = cleanAuthors.Length > 0 && summary.Authors.Length == 0;
        if (needsTitle || needsAuthors)
        {
            try
            {
                summary = await Task.Run(() => Core.EditBookInfo(
                    summary.Id,
                    needsTitle ? cleanTitle! : summary.Title,
                    needsAuthors ? cleanAuthors : summary.Authors));
            }
            catch { }
        }
        if (string.IsNullOrEmpty(summary.CoverPath) && fallbackCover is { Length: > 0 })
        {
            try { summary = await Task.Run(() => Core.SetCover(summary.Id, fallbackCover)); }
            catch { }
        }
        return summary;
    }

    public BookDetail GetBookDetail(string bookId) => Core.Book(bookId);
    public BookSummary EditBookInfo(string bookId, string title, string[] authors) => Core.EditBookInfo(bookId, title, authors);
    public void SetComment(string bookId, string? comment) => Core.SetComment(bookId, comment);
    public BookSummary SetCover(string bookId, byte[] imageBytes) => Core.SetCover(bookId, imageBytes);
    public string? TryOriginalFile(string bookId) { try { return Core.OriginalFile(bookId); } catch { return null; } }
    public string? TrySourceFile(string bookId) { try { return Core.SourceFile(bookId); } catch { return null; } }
    public bool IsLinkedBook(string bookId) { try { return Core.IsLinkedBook(bookId); } catch { return false; } }
    public void DeleteBook(string bookId) => Core.DeleteBook(bookId);
    public IReadOnlyList<BookSummary> GetDeletedBooks() => Core.DeletedBooks();
    public BookSummary RestoreBook(string bookId) => Core.RestoreBook(bookId);
    public BookSummary KeepRecordOnly(string bookId) => Core.KeepRecordOnly(bookId);
    public void SetFinished(string bookId, bool finished) => Core.SetFinished(bookId, finished);
    public uint PurgeDeleted(long olderThanMs) => Core.PurgeDeleted(olderThanMs);
    public SectionCacheStats GetSectionCacheStats() => Core.SectionCacheStats();
    public SectionCacheCleanResult PruneSectionCache(uint maxBooks, ulong maxBytes) => Core.PruneSectionCache(maxBooks, maxBytes);
    public void SetStatus(string bookId, ReadingStatus status) => Core.SetStatus(bookId, status);
    public BookCollection CreateCollection(string name, string? bookId = null) => Core.CreateCollection(name, null, bookId);
    public void DeleteCollection(string collectionId) => Core.DeleteCollection(collectionId);
    public void RestoreCollection(string collectionId) => Core.RestoreCollection(collectionId);
    public void SetInCollection(string collectionId, string bookId, bool inside) => Core.SetInCollection(collectionId, bookId, inside);
    public void RestoreCustomPaper(string paperId) => Core.RestoreCustomPaper(paperId);
    public string ImportPaperImage(byte[] imageBytes) => Core.ImportPaperImage(imageBytes);
    public string? PaperImagePath(string? file) => string.IsNullOrEmpty(file) ? null : Core.PaperImagePath(file);
    public string? PaperImageUrl(CustomPaper? custom)
    {
        string? file = custom?.BgImage;
        if (string.IsNullOrEmpty(file) || PaperImagePath(file) is null) return null;
        return YuyueCoreMethods.PaperImageUrl(file);
    }

    // Reader settings & progress
    public ReaderSettings GetReaderSettings() => Core.ReaderSettings();
    public void SaveReaderSettings(ReaderSettings settings)
    {
        Core.SetReaderSettings(settings);
        ReaderSettingsSaved?.Invoke();
    }
    public CaptionSettings GetCaptionSettings()
    {
        try { return Core.CaptionSettings(); }
        catch { return YuyueCoreMethods.CaptionDefaultSettings(); }
    }
    public void SaveCaptionSettings(CaptionSettings settings)
    {
        Core.SetCaptionSettings(settings);
    }
    public ReaderSettings? GetBookReaderSettings(string bookId) => Core.BookReaderSettings(bookId);
    public void SetBookReaderSettings(string bookId, ReaderSettings? settings) => Core.SetBookReaderSettings(bookId, settings);
    public Progress? GetProgress(string bookId) => Core.Progress(bookId);
    public void SaveProgress(string bookId, uint section, uint sentence) => Core.SaveProgress(bookId, new Position(section, sentence));
    public Listening? GetListening(string recordingId) => Core.Listening(recordingId);
    public void SaveListening(Listening listening) => Core.SaveListening(listening);
    public void AddTime(string bookId, uint section, uint readSec, uint listenSec) =>
        Core.AddTime(bookId, section, readSec, listenSec, DateTime.Now.ToString("yyyy-MM-dd"));
    public IReadOnlyList<DayTime> GetDayTimes(string fromDay, string toDay) => Core.DayTimes(fromDay, toDay);

    // Marks, Bookmarks, Daily Review, Search, Footnotes
    public IReadOnlyList<Mark> GetMarks(string bookId) => Core.Marks(bookId);
    public MarkIndexPage QueryMarkIndex(
        string? query = null,
        string? bookId = null,
        MarkStyle? style = null,
        MarkNoteFilter noteFilter = MarkNoteFilter.All,
        MarkIndexSort sort = MarkIndexSort.Recent,
        uint limit = 0,
        uint offset = 0) =>
        Core.QueryMarkIndex(new MarkIndexFilter(
            Sort: sort,
            Query: string.IsNullOrWhiteSpace(query) ? null : query.Trim(),
            BookId: string.IsNullOrWhiteSpace(bookId) ? null : bookId,
            Style: style,
            NoteFilter: noteFilter,
            Limit: limit,
            Offset: offset));
    public IReadOnlyList<MarkIndexBookSummary> GetMarkIndexBooks(
        string? query = null,
        MarkStyle? style = null,
        MarkNoteFilter noteFilter = MarkNoteFilter.All) =>
        Core.MarkIndexBooks(
            string.IsNullOrWhiteSpace(query) ? null : query.Trim(),
            style,
            noteFilter);
    public uint RebuildMarkIndex() => Core.RebuildMarkIndex();
    public Mark AddMark(string bookId, uint section, TextPoint start, TextPoint end, string text, MarkStyle style, string? note = null) =>
        Core.AddMark(bookId, section, start, end, text, style, note);
    public void SetMarkNote(string bookId, string markId, string? note) => Core.SetMarkNote(bookId, markId, note);
    public void SetMarkStyle(string bookId, string markId, MarkStyle style) => Core.SetMarkStyle(bookId, markId, style);
    public uint SetMarksStyle(IEnumerable<MarkRef> refs, MarkStyle style)
    {
        var arr = refs as MarkRef[] ?? refs.ToArray();
        return arr.Length == 0 ? 0u : Core.SetMarksStyle(arr, style);
    }
    public void SetMarkRange(string bookId, string markId, TextPoint start, TextPoint end, string text) =>
        Core.SetMarkRange(bookId, markId, start, end, text);
    public void DeleteMark(string bookId, string markId) => Core.DeleteMark(bookId, markId);
    public uint DeleteMarks(IEnumerable<MarkRef> refs)
    {
        var arr = refs as MarkRef[] ?? refs.ToArray();
        return arr.Length == 0 ? 0u : Core.DeleteMarks(arr);
    }
    public void RestoreMark(string bookId, string markId) => Core.RestoreMark(bookId, markId);
    public uint RestoreMarks(IEnumerable<MarkRef> refs)
    {
        var arr = refs as MarkRef[] ?? refs.ToArray();
        return arr.Length == 0 ? 0u : Core.RestoreMarks(arr);
    }
    public ReviewDeck GetReviewToday(string? bookId = null, long? dayStartMs = null, uint count = 5) =>
        Core.ReviewToday(bookId, dayStartMs ?? ReadingHeatmapBuilder.LocalDayStartUnixMs(DateTimeOffset.Now), count);
    public void SetMarkReview(string bookId, string markId, bool keep) => Core.SetMarkReview(bookId, markId, keep);
    public IReadOnlyList<Bookmark> GetBookmarks(string bookId) => Core.Bookmarks(bookId);
    public Bookmark AddBookmark(string bookId, uint section, uint sentence) => Core.AddBookmark(bookId, section, sentence);
    public void DeleteBookmark(string bookId, string bookmarkId) => Core.DeleteBookmark(bookId, bookmarkId);
    public void RestoreBookmark(string bookId, string bookmarkId) => Core.RestoreBookmark(bookId, bookmarkId);
    public IReadOnlyList<SearchHit> SearchBook(string bookId, string query) => Core.SearchBook(bookId, query);
    public Footnote? GetFootnote(string bookId, uint fromSection, string target) => Core.Footnote(bookId, fromSection, target);

    // Foreign & Dictionaries
    public IReadOnlyList<VocabWord> GetWords() => Core.Words();
    public VocabWord AddWord(string word, string? phonetic, string? meaning, string bookId, uint section, uint sentence, string context) =>
        Core.AddWord(word, phonetic, meaning, bookId, section, sentence, context);
    public void SetWordKnown(string word, bool known) => Core.SetWordKnown(word, known);
    public void DeleteWord(string word) => Core.DeleteWord(word);
    public void RestoreWord(string word) => Core.RestoreWord(word);
    public uint GetBookWordCount(string bookId, string word) => Core.BookWordCount(bookId, word);
    public IReadOnlyList<DictionaryInfo> GetDictionaries() => Core.Dictionaries();
    public DictionaryInfo ImportDictionary(string path, string? css = null) => Core.ImportDictionaryWithCss(path, css);
    public void SetDictionaryEnabled(string id, bool enabled) => Core.SetDictionary(id, enabled);
    public void OrderDictionaries(string[] ids) => Core.OrderDictionaries(ids);
    public void RemoveDictionary(string id) => Core.RemoveDictionary(id);

    // 自定义搜索引擎查词
    public WebSearchEngine[] GetWebSearchEngines() => Core.WebSearchEngines();
    public WebSearchEngine SaveWebSearchEngine(WebSearchEngine engine) => Core.SaveWebSearchEngine(engine);
    public void RemoveWebSearchEngine(string id) => Core.RemoveWebSearchEngine(id);
    public void OrderWebSearchEngines(string[] ids) => Core.OrderWebSearchEngines(ids);

    // 多引擎翻译
    internal static string TranslateApiKeySecretKey(string providerId) => $"translate.key.{providerId}";
    internal static string TranslateApiSecretSecretKey(string providerId) => $"translate.secret.{providerId}";

    /// <summary>
    /// One-time security migration: moves any legacy plaintext translation API keys/secrets from
    /// <c>prefs.json</c> into Windows DPAPI <see cref="SecretStore"/> and clears the plaintext fields.
    /// Returns true when <paramref name="prefs"/> was modified and should be re-saved.
    /// </summary>
    internal static bool MigrateLegacyTranslateSecrets(DevicePrefs prefs, SecretStore secrets)
    {
        bool dirty = false;
        if (prefs.TranslateApiKeys is { Count: > 0 } legacyKeys)
        {
            foreach (var (pid, val) in legacyKeys)
            {
                string trimmed = (val ?? "").Trim();
                if (!string.IsNullOrEmpty(pid) && !string.IsNullOrEmpty(trimmed)
                    && string.IsNullOrEmpty(secrets.Get(TranslateApiKeySecretKey(pid))))
                {
                    secrets.Set(TranslateApiKeySecretKey(pid), trimmed);
                }
            }
            dirty = true;
        }
        if (prefs.TranslateApiKeys is not null)
        {
            prefs.TranslateApiKeys = null;
            dirty = true;
        }

        if (prefs.TranslateApiSecrets is { Count: > 0 } legacySecrets)
        {
            foreach (var (pid, val) in legacySecrets)
            {
                string trimmed = (val ?? "").Trim();
                if (!string.IsNullOrEmpty(pid) && !string.IsNullOrEmpty(trimmed)
                    && string.IsNullOrEmpty(secrets.Get(TranslateApiSecretSecretKey(pid))))
                {
                    secrets.Set(TranslateApiSecretSecretKey(pid), trimmed);
                }
            }
            dirty = true;
        }
        if (prefs.TranslateApiSecrets is not null)
        {
            prefs.TranslateApiSecrets = null;
            dirty = true;
        }

        return dirty;
    }

    public TranslateProviderConfig[] GetTranslateProviders() => Core.TranslateProviders();
    public TranslateProviderConfig SaveTranslateProvider(TranslateProviderConfig provider) => Core.SaveTranslateProvider(provider);
    public void RemoveTranslateProvider(string id)
    {
        Core.RemoveTranslateProvider(id);
        Secrets.Set(TranslateApiKeySecretKey(id), "");
        Secrets.Set(TranslateApiSecretSecretKey(id), "");
    }
    public void OrderTranslateProviders(string[] ids) => Core.OrderTranslateProviders(ids);
    public TranslateLanguagePrefs GetTranslateLanguagePrefs(bool uiChinese, bool uiTraditional) =>
        Core.TranslateLanguagePrefs(uiChinese, uiTraditional);
    public TranslateLanguagePrefs SetTranslateLanguagePrefs(TranslateLanguagePrefs prefs) =>
        Core.SetTranslateLanguagePrefs(prefs);

    public void SetTranslateCredentials(string providerId, string apiKey, string apiSecret)
    {
        if (string.IsNullOrWhiteSpace(providerId)) return;
        Secrets.Set(TranslateApiKeySecretKey(providerId), (apiKey ?? "").Trim());
        Secrets.Set(TranslateApiSecretSecretKey(providerId), (apiSecret ?? "").Trim());
    }

    public TranslateCredentials GetTranslateCredentials(string providerId, string bearerToken = "")
    {
        if (MigrateLegacyTranslateSecrets(Prefs, Secrets))
            SavePrefs();
        return new TranslateCredentials(
            Secrets.Get(TranslateApiKeySecretKey(providerId)),
            Secrets.Get(TranslateApiSecretSecretKey(providerId)),
            bearerToken);
    }

    public WordLookupResult? LookUpWordRich(string word)
    {
        try
        {
            var mdict = Core.LookUp(word);
            if (mdict is not null)
                return new WordLookupResult(mdict.Headword, null, mdict.Summary, mdict.Dictionary, mdict.Html);
        }
        catch { }

        var builtIn = Ecdict.LookUp(word);
        if (builtIn is not null)
            return new WordLookupResult(builtIn.Headword, builtIn.Phonetic, builtIn.Meaning, "内置简明英汉词典");

        return null;
    }

    public IReadOnlyList<Gloss> GetGlosses(string bookId, uint section, byte level, bool vocabOnly)
    {
        try { return Core.Glosses(bookId, section, level, vocabOnly); }
        catch { return Array.Empty<Gloss>(); }
    }

    // Sections & Serving
    public IReadOnlyList<string> GetSentences(string bookId, uint section) => Core.Sentences(bookId, section);
    public IReadOnlyList<string> GetSpokenSentences(string bookId, uint section)
    {
        try { return Core.SpokenSentences(bookId, section); }
        catch { return Core.Sentences(bookId, section); }
    }
    public uint? NextSection(string bookId, uint section, bool speech = false) => Core.NextSection(bookId, section, speech);
    public uint? PreviousSection(string bookId, uint section, bool speech = false) => Core.PreviousSection(bookId, section, speech);
    public Served Serve(string path, PageGeometry geometry) => Core.Serve(path, geometry);
    public string SectionDocument(string bookId, uint section, PageGeometry geometry) => Core.SectionDocument(bookId, section, geometry);
    public string FontsDir => Core.FontsDir();

    // Devices & Snapshots
    public IReadOnlyList<DeviceInfo> GetDevices() => Core.Devices();
    public SnapshotCounts GetSnapshotCounts() => Core.SnapshotCounts();
    public ulong MakeSnapshot(string path, SnapshotParts parts) => Core.MakeSnapshot(path, parts);
    public SnapshotAbout PeekSnapshot(string path) => Core.PeekSnapshot(path);
    public uint RestoreSnapshot(string path, bool replace) => Core.RestoreSnapshot(path, replace);
    public void ExportEpub(string bookId, bool includeNotes, string path) => Core.ExportEpub(bookId, includeNotes, path);

    private bool ApplyPersistedHistoryRecord(SettingsHistoryRecord rec, bool applyUndo)
    {
        try
        {
            string? raw = applyUndo ? rec.OldRawJson : rec.NewRawJson;
            if (string.IsNullOrEmpty(rec.PrefKey) || raw is null) return false;

            if (rec.PrefKey == "reader:settings")
            {
                var restored = JsonSerializer.Deserialize<ReaderSettings>(raw);
                if (restored is null) return false;
                Core.SetReaderSettings(restored);
                return true;
            }

            if (rec.PrefKey.StartsWith("prefs:", StringComparison.Ordinal))
            {
                string propName = rec.PrefKey["prefs:".Length..];
                var prop = typeof(DevicePrefs).GetProperty(propName);
                if (prop is null || !prop.CanWrite) return false;
                object? val = JsonSerializer.Deserialize(raw, prop.PropertyType);
                prop.SetValue(Prefs, val);
                if (propName == nameof(DevicePrefs.AnalyticsEnabled))
                    Analytics.SetEnabled(Prefs.AnalyticsEnabled);
                else
                    SavePrefs();
                return true;
            }
        }
        catch { }
        return false;
    }

    public void Dispose()
    {
        FlushPendingPrefs();
        lock (_prefsWriteLock)
        {
            _prefsDebounceTimer?.Dispose();
            _prefsDebounceTimer = null;
        }
        try { Analytics.Dispose(); } catch { }
        Mili.CancelDownload();
        MiliEngineHost.Instance.CloseSession();
        Pokka.CancelDownload();
        PokkaEngineHost.Instance.CloseSession();
        NeuTts.CancelDownload();
        NeuTtsEngineHost.Instance.CloseSession();
        Kokoro.CancelDownload();
        KokoroEngine.Instance.CloseSession();
        AudiobookWork.Dispose();
        PageTurnSounds.Dispose();
        RecordingShare.Dispose();
        SystemIntegration.Dispose();
        WatchedFolder.Dispose();
        Core.Dispose();
    }
}
