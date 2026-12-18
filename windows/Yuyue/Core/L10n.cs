using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace Yuyue.Core;

/// <summary>
/// Full zh-Hans ↔ English localization engine backed by <c>Assets/L10n/en.json</c>
/// (merged from Apple <c>Localizable.xcstrings</c>, Android <c>extra-en.json</c>, and Windows overrides),
/// plus compiled regex templates for dynamic counters/progress strings and bi-directional live visual-tree switching.
/// </summary>
public static partial class L10n
{
    private static bool s_isEnglish;
    private static bool s_isTraditional;

    public static int Revision { get; private set; }

    public static bool IsEnglish
    {
        get => s_isEnglish;
        set
        {
            if (s_isEnglish == value) return;
            s_isEnglish = value;
            Revision++;
        }
    }

    public static bool IsTraditional
    {
        get => s_isTraditional;
        set
        {
            if (s_isTraditional == value) return;
            s_isTraditional = value;
            Revision++;
        }
    }

    private static readonly Lazy<Dictionary<string, string>> EnDict = new(LoadDictionary);
    private static readonly Lazy<Dictionary<string, string>> HantDict = new(LoadHantDictionary);

    private static readonly ConditionalWeakTable<object, Dictionary<string, (string Original, string Applied)>> Originals = new();

    // Deferred nested holder so headless unit tests calling L10n.T() never initialize WinUI XAML DependencyProperty
    private static class XamlProps
    {
        public static readonly DependencyProperty SkipProperty = DependencyProperty.RegisterAttached(
            "Skip",
            typeof(bool),
            typeof(L10n),
            new PropertyMetadata(false));
    }

    public static int DictionaryCount => EnDict.Value.Count;

    /// <summary>
    /// Marks a visual element (and its subtree) as user data — book titles, authors, quotes, notes —
    /// so <see cref="ApplyTree"/> never rewrites it when switching UI languages.
    /// Uses a WinRT attached <see cref="DependencyProperty"/> so identity survives CsWinRT visual-tree projection.
    /// </summary>
    public static T Skip<T>(T element) where T : DependencyObject
    {
        element.SetValue(XamlProps.SkipProperty, true);
        return element;
    }

    public static string Tr(string zh, string en) => IsEnglish ? en : IsTraditional ? ToHant(zh) : zh;

    /// <summary>
    /// Translates a Chinese UI string to English when <see cref="IsEnglish"/> is true,
    /// supporting exact dictionary hits, compiled dynamic templates, and multi-segment <c> · </c> strings.
    /// </summary>
    public static string T(string? zh)
    {
        if (string.IsNullOrEmpty(zh)) return zh ?? "";
        if (IsTraditional && !IsEnglish) return ToHant(zh);
        if (!IsEnglish) return zh;
        if (!ContainsCjk(zh)) return zh;

        string trimmed = zh.Trim();
        var dict = EnDict.Value;
        if (dict.TryGetValue(zh, out var exact)) return exact;
        if (trimmed.Length != zh.Length && dict.TryGetValue(trimmed, out var trimHit))
            return zh.Replace(trimmed, trimHit, StringComparison.Ordinal);

        // Leading/trailing bullet wrappers ("· 还剩 5 分", "图书 ·", "✓ 跟随系统")
        if (trimmed.StartsWith("· ", StringComparison.Ordinal))
        {
            string inner = trimmed[2..];
            string tInner = T(inner);
            if (tInner != inner) return "· " + tInner;
        }
        if (trimmed.EndsWith(" ·", StringComparison.Ordinal))
        {
            string inner = trimmed[..^2];
            string tInner = T(inner);
            if (tInner != inner) return tInner + " ·";
        }
        if (trimmed.StartsWith("✓ ", StringComparison.Ordinal))
        {
            string inner = trimmed[2..];
            string tInner = T(inner);
            if (tInner != inner) return "✓ " + tInner;
        }

        // Strip trailing ellipsis / colon variants
        if (trimmed.EndsWith('…') && dict.TryGetValue(trimmed[..^1], out var noEllipsis))
            return noEllipsis + "…";

        // Dynamic formatted patterns
        string? dyn = TryTranslateDynamic(trimmed);
        if (dyn is not null) return dyn;

        // Multi-segment "A · B · C" translation (e.g. "纸本 · 系统 · 18", "图书 · 33% · 还剩 26 小时 54 分")
        if (trimmed.Contains(" · ", StringComparison.Ordinal))
        {
            string[] parts = trimmed.Split(" · ");
            bool changed = false;
            for (int i = 0; i < parts.Length; i++)
            {
                string p = parts[i];
                if (!ContainsCjk(p)) continue;
                string tp = TranslateSingleSegment(p);
                if (tp != p) { parts[i] = tp; changed = true; }
            }
            if (changed) return string.Join(" · ", parts);
        }

        return zh;
    }

    private static string TranslateSingleSegment(string seg)
    {
        var dict = EnDict.Value;
        if (dict.TryGetValue(seg, out var hit)) return hit;
        return TryTranslateDynamic(seg) ?? seg;
    }

    private static string? TryTranslateDynamic(string s)
    {
        var m = RxOtherBooks().Match(s);
        if (m.Success) return $"Other {m.Groups[1].Value}";

        m = RxAllBooks().Match(s);
        if (m.Success) return $"All {m.Groups[1].Value}";

        m = RxBookCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 book" : $"{m.Groups[1].Value} books";

        m = RxInProgressBooks().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} reading";

        m = RxSelectedBooks().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} selected";

        m = RxSelectedItems().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} selected";

        m = RxReadPct().Match(s);
        if (m.Success) return $"Read {m.Groups[1].Value}%";

        m = RxSectionSingle().Match(s);
        if (m.Success) return $"Section {m.Groups[1].Value}";

        m = RxMatchIndexOf().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} / {m.Groups[2].Value} matches";

        m = RxHighlightCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 highlight" : $"{m.Groups[1].Value} highlights";

        m = RxTabHighlights().Match(s);
        if (m.Success) return $"Highlights {m.Groups[1].Value}";

        m = RxTabNotes().Match(s);
        if (m.Success) return $"Notes {m.Groups[1].Value}";

        m = RxTabWords().Match(s);
        if (m.Success) return $"Words {m.Groups[1].Value}";

        m = RxPageThis().Match(s);
        if (m.Success) return $"Page {m.Groups[1].Value} · This page";

        m = RxPageRangeOf().Match(s);
        if (m.Success) return $"Pages {m.Groups[1].Value}–{m.Groups[2].Value} / {m.Groups[3].Value}";

        m = RxPageOf().Match(s);
        if (m.Success) return $"Page {m.Groups[1].Value} / {m.Groups[2].Value}";

        m = RxPageSingle().Match(s);
        if (m.Success) return $"Page {m.Groups[1].Value}";

        m = RxEdition().Match(s);
        if (m.Success) return $"Edition {m.Groups[1].Value}";

        m = RxPagesTotal().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 page" : $"{m.Groups[1].Value} pages";

        m = RxSentenceOf().Match(s);
        if (m.Success) return $"Sentence {m.Groups[1].Value} / {m.Groups[2].Value}";

        m = RxPageRemainingMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min left on this page";

        m = RxChapterRemainingMin().Match(s);
        if (m.Success) return $"Chapter: {m.Groups[1].Value} min left";

        m = RxRemainingHoursMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h {m.Groups[2].Value}m left";

        m = RxRemainingHours().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h left";

        m = RxRemainingMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min left";

        m = RxNoSpoilersPage().Match(s);
        if (m.Success) return $"Up to page {m.Groups[1].Value} · No spoilers";

        m = RxStorageLegend().Match(s);
        if (m.Success)
        {
            string lbl = m.Groups[1].Value switch
            {
                "书文件" => "Books",
                "有声书录音" => "Audio",
                "语音模型" => "Models",
                "排版缓存" => "Layout cache",
                "已删除" => "Deleted",
                _ => "Other",
            };
            return $"{lbl} {m.Groups[2].Value}";
        }

        m = RxDiskAvailable().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} free";

        m = RxSnapshotEst().Match(s);
        if (m.Success) return $"Estimated snapshot size {m.Groups[1].Value}";

        m = RxDownloadingPct().Match(s);
        if (m.Success) return $"Downloading {m.Groups[1].Value}%";

        m = RxMatchesCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 match" : $"{m.Groups[1].Value} matches";

        m = RxQaCache().Match(s);
        if (m.Success) return $"Companion Q&A Cache ({m.Groups[1].Value})";

        m = RxSyncFilesSub().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} · Uses your cloud storage; podcast episodes are tiny and always sync";

        m = RxSyncFilesLoading().Match(s);
        if (m.Success) return "Calculating book file size… · Uses your cloud storage; podcast episodes always sync";

        m = RxLangSub().Match(s);
        if (m.Success) return $"Current: {m.Groups[1].Value} · Switching restarts the app and returns here";

        m = RxLangSysSub().Match(s);
        if (m.Success) return $"Follow System (Current: {m.Groups[1].Value}) · Switching restarts the app and returns here";

        m = RxSwitchToLang().Match(s);
        if (m.Success) return $"Switch to {m.Groups[1].Value}?";

        m = RxDiscoveredBook().Match(s);
        if (m.Success) return $"Found ebook \"{m.Groups[1].Value}\"";

        m = RxFullDateYmd().Match(s);
        if (m.Success)
        {
            if (int.TryParse(m.Groups[1].Value, out int yr) &&
                int.TryParse(m.Groups[2].Value, out int mo) &&
                int.TryParse(m.Groups[3].Value, out int dy) &&
                mo is >= 1 and <= 12 && dy is >= 1 and <= 31)
            {
                try { return new DateTime(yr, mo, dy).ToString("MMM d, yyyy", CultureInfo.InvariantCulture); }
                catch { }
            }
            return $"{m.Groups[1].Value}-{m.Groups[2].Value}-{m.Groups[3].Value}";
        }

        m = RxYearMonth().Match(s);
        if (m.Success)
        {
            if (int.TryParse(m.Groups[1].Value, out int yr) &&
                int.TryParse(m.Groups[2].Value, out int mo) &&
                mo is >= 1 and <= 12)
            {
                try { return new DateTime(yr, mo, 1).ToString("MMM yyyy", CultureInfo.InvariantCulture); }
                catch { }
            }
            return $"{m.Groups[1].Value}-{m.Groups[2].Value}";
        }

        m = RxMonthDay().Match(s);
        if (m.Success)
        {
            if (int.TryParse(m.Groups[1].Value, out int mo) &&
                int.TryParse(m.Groups[2].Value, out int dy) &&
                mo is >= 1 and <= 12 && dy is >= 1 and <= 31)
            {
                try { return new DateTime(2026, mo, dy).ToString("MMM d", CultureInfo.InvariantCulture); }
                catch { }
            }
            return $"{m.Groups[1].Value}/{m.Groups[2].Value}";
        }

        m = RxNotesSummary().Match(s);
        if (m.Success)
        {
            string n = m.Groups[1].Value;
            string b = m.Groups[2].Value;
            return $"{n} {(n == "1" ? "note" : "notes")} · from {b} {(b == "1" ? "book" : "books")}";
        }

        m = RxItemsCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 note" : $"{m.Groups[1].Value} notes";

        m = RxFromBooksCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "from 1 book" : $"from {m.Groups[1].Value} books";

        m = RxReadUpToChapter().Match(s);
        if (m.Success) return $"At Ch. {m.Groups[1].Value}";

        m = RxChapterPct().Match(s);
        if (m.Success) return $"Ch. {m.Groups[1].Value}%";

        m = RxStatusChipCount().Match(s);
        if (m.Success) return $"{T(m.Groups[1].Value)} {m.Groups[2].Value}";

        m = RxWeekday().Match(s);
        if (m.Success)
        {
            return m.Groups[1].Value switch
            {
                "一" => "Monday",
                "二" => "Tuesday",
                "三" => "Wednesday",
                "四" => "Thursday",
                "五" => "Friday",
                _ => "Sunday",
            };
        }
        if (s == "星期六" || s == "周六") return "Saturday";

        // Sync & relative time
        m = RxSyncMinutesAgo().Match(s);
        if (m.Success) return $"Synced {m.Groups[1].Value} min ago";

        m = RxSyncTodayAt().Match(s);
        if (m.Success) return $"Synced today at {m.Groups[1].Value}";

        m = RxSyncDateAt().Match(s);
        if (m.Success) return $"Synced {m.Groups[1].Value}";

        m = RxPlacePendingSync().Match(s);
        if (m.Success) return $"{T(m.Groups[1].Value)} · Pending sync";

        m = RxPlaceJustSynced().Match(s);
        if (m.Success) return $"{T(m.Groups[1].Value)} · Just synced";

        m = RxMinutesAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min ago";

        m = RxHoursAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h ago";

        m = RxDaysAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}d ago";

        m = RxDevicesCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 device" : $"{m.Groups[1].Value} devices";

        // Shelf & Review
        m = RxKeptItems().Match(s);
        if (m.Success) return $"Kept {m.Groups[1].Value}";

        m = RxAddedToCollection().Match(s);
        if (m.Success) return $"Added to \"{m.Groups[1].Value}\"";

        m = RxPutIntoCollection().Match(s);
        if (m.Success) return $"Add to \"{m.Groups[1].Value}\"";

        m = RxImportedBooks().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "Imported 1 book" : $"Imported {m.Groups[1].Value} books";

        m = RxTotalBooks().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 book total" : $"{m.Groups[1].Value} books total";

        m = RxImportingProgress().Match(s);
        if (m.Success) return $"Importing {m.Groups[1].Value} / {m.Groups[2].Value}…";

        m = RxDropToImportFiles().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "Drop to import 1 file" : $"Drop to import {m.Groups[1].Value} files";

        m = RxDropToImportCollection().Match(s);
        if (m.Success) return $"Drop to import into \"{m.Groups[1].Value}\"";

        m = RxDropIntoCollectionSubtitle().Match(s);
        if (m.Success) return $"Into \"{m.Groups[1].Value}\" · Title, author, and cover are read from the file and can be edited later";

        // Progress & Reading
        m = RxReadDays().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "Read 1 day" : $"Read {m.Groups[1].Value} days";

        m = RxReadHours().Match(s);
        if (m.Success) return $"Read {m.Groups[1].Value}h";

        m = RxStartMonthDay().Match(s);
        if (m.Success) return $"Started {m.Groups[1].Value}/{m.Groups[2].Value}";

        m = RxDaysAgoRecap().Match(s);
        if (m.Success) return $"Recap · {m.Groups[1].Value}d ago";

        m = RxListenedHoursMin().Match(s);
        if (m.Success) return $"Listened {m.Groups[1].Value}h {m.Groups[2].Value}m";

        m = RxListenedHours().Match(s);
        if (m.Success) return $"Listened {m.Groups[1].Value}h";

        m = RxListenedMinutes().Match(s);
        if (m.Success) return $"Listened {m.Groups[1].Value} min";

        m = RxChapterOf().Match(s);
        if (m.Success) return $"Chapter {m.Groups[1].Value} / {m.Groups[2].Value}";

        m = RxChapterSingle().Match(s);
        if (m.Success) return $"Chapter {m.Groups[1].Value}";

        m = RxEpisodeSingle().Match(s);
        if (m.Success) return $"Episode {m.Groups[1].Value}";

        m = RxApproxHoursMin().Match(s);
        if (m.Success) return $"~{m.Groups[1].Value}h {m.Groups[2].Value}m";

        m = RxApproxHours().Match(s);
        if (m.Success) return $"~{m.Groups[1].Value}h";

        m = RxApproxMinutes().Match(s);
        if (m.Success) return $"~{m.Groups[1].Value} min";

        m = RxDurationHoursMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h {m.Groups[2].Value}m";

        m = RxDurationHours().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h";

        m = RxDurationMinutes().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min";

        m = RxBookRemainingHoursMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h {m.Groups[2].Value}m left in book";

        m = RxBookRemainingHours().Match(s);
        if (m.Success) return $"{m.Groups[1].Value}h left in book";

        m = RxBookRemainingMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min left in book";

        m = RxEpisodeRemainingMin().Match(s);
        if (m.Success) return $"~{m.Groups[1].Value} min left in episode";

        m = RxRemainingTimerMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} min · {m.Groups[2].Value}m left";

        m = RxRestReminderCountdown().Match(s);
        if (m.Success) return $"Read {m.Groups[1].Value}m · reminder in ~{m.Groups[2].Value}m";

        m = RxRestReminderAlert().Match(s);
        if (m.Success) return $"You've been reading for {m.Groups[1].Value} min — time to rest your eyes";

        m = RxSyncedModelsCount().Match(s);
        if (m.Success) return $"Synced {m.Groups[1].Value} available models";

        m = RxAllModelsCount().Match(s);
        if (m.Success) return $"All models ({m.Groups[1].Value})";

        m = RxOnlineSearchQuery().Match(s);
        if (m.Success) return $"Search \"{m.Groups[1].Value}\"";

        m = RxAddedVoiceName().Match(s);
        if (m.Success) return $"Added \"{m.Groups[1].Value}\"";

        m = RxCopiedTextChars().Match(s);
        if (m.Success) return $"Copy note ({m.Groups[1].Value} chars)";

        m = RxExpandFullChars().Match(s);
        if (m.Success) return $"Show full text · {m.Groups[1].Value} chars";

        m = RxRemainingClock().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} left";

        m = RxSleepCountdown().Match(s);
        if (m.Success) return $"Sleep in {m.Groups[1].Value}";

        m = RxSleepFading().Match(s);
        if (m.Success) return $"Fading out in {m.Groups[1].Value}s (Space +10m)";

        m = RxCharCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 char" : $"{m.Groups[1].Value} chars";

        // Settings, Downloads, Streaming & Audio
        m = RxDownloadAndUseMb().Match(s);
        if (m.Success) return $"Download & Use · {m.Groups[1].Value}";

        m = RxResumeDownloadPct().Match(s);
        if (m.Success) return $"Resume ({m.Groups[1].Value}%)";

        m = RxCancelDownloadPct().Match(s);
        if (m.Success) return $"Cancel ({m.Groups[1].Value}%)";

        m = RxOneClickDownloadMb().Match(s);
        if (m.Success) return $"Download ({m.Groups[1].Value})";

        m = RxIncludesBookFilesSize().Match(s);
        if (m.Success) return $"Includes book files · ~{m.Groups[1].Value}";

        m = RxDownloadedEpisodes().Match(s);
        if (m.Success) return $"Downloaded {m.Groups[1].Value} / {m.Groups[2].Value}";

        m = RxEpisodeDownloadingWait().Match(s);
        if (m.Success)
        {
            string ep = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return $"Downloading Ep. {ep} — playback will resume automatically";
        }

        m = RxTrackSwitchedSeamless().Match(s);
        if (m.Success) return $"Switched track seamlessly: {T(m.Groups[1].Value)}";

        m = RxSkippedIntroSec().Match(s);
        if (m.Success) return $"Skipped intro ({m.Groups[1].Value}s)";

        m = RxUnreadSentencesCount().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return $"Narrator skipped {cnt} sentences";
        }

        m = RxSavedPauseTime().Match(s);
        if (m.Success) return $"Saved {T(m.Groups[1].Value)} on this book";

        m = RxRecordingSkippedSentences().Match(s);
        if (m.Success) return $"Recording skipped {m.Groups[1].Value} sentences";

        m = RxAllChaptersReady().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return $"All {cnt} chapters ready";
        }

        m = RxListenReadyChapters().Match(s);
        if (m.Success) return $"Listen to {m.Groups[1].Value} ready chapters";

        m = RxChaptersAlreadyReady().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return $"{cnt} chapters ready";
        }

        m = RxChaptersCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 chapter" : $"{m.Groups[1].Value} chapters";

        m = RxHerePct().Match(s);
        if (m.Success) return $"Here {m.Groups[1].Value}%";

        m = RxChangelogItemsCount().Match(s);
        if (m.Success) return m.Groups[1].Value == "1" ? "1 item" : $"{m.Groups[1].Value} items";

        m = RxYuyueVer().Match(s);
        if (m.Success) return $"Yuyue {m.Groups[1].Value}";

        m = RxCheckedTodayAt().Match(s);
        if (m.Success) return $"Checked today at {m.Groups[1].Value}";

        m = RxCheckedMonthDayAt().Match(s);
        if (m.Success && int.TryParse(m.Groups[1].Value, out int cm) && cm >= 1 && cm <= 12)
        {
            string[] months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
            return $"Checked {months[cm - 1]} {m.Groups[2].Value} at {m.Groups[3].Value}";
        }

        return null;
    }

    /// <summary>
    /// Recursively applies the current <see cref="IsEnglish"/> language to a WinUI 3 visual tree,
    /// preserving original Chinese strings in a <see cref="ConditionalWeakTable{TKey,TValue}"/> so
    /// switching Chinese ↔ English ↔ Chinese live works cleanly without restarting windows.
    /// </summary>
    private static int s_autoIdSeq;
    private static bool s_everTranslatedTree;

    public static void ApplyTree(DependencyObject? root)
    {
        if (root is null) return;
        if (IsEnglish || IsTraditional)
        {
            s_everTranslatedTree = true;
            ApplyNode(root);
        }
        else if (s_everTranslatedTree)
        {
            ApplyNode(root);
        }
        Yuyue.Design.UiTypography.ApplyTree(root);
    }

    private static void ApplyNode(DependencyObject node)
    {
        if (node is Microsoft.UI.Xaml.Shapes.Shape or Image or IconElement) return;
        if (node.GetValue(XamlProps.SkipProperty) is true) return;

        if (node is TextBlock tb)
        {
            if (tb.Inlines.Count == 0 || (tb.Inlines.Count == 1 && tb.Inlines[0] is Run))
            {
                string next = TranslateTracked(tb, "Text", tb.Text);
                if (tb.Text != next) tb.Text = next;
            }
            else
            {
                foreach (var inl in tb.Inlines)
                {
                    if (inl is Run run)
                    {
                        string next = TranslateTracked(run, "Text", run.Text);
                        if (run.Text != next) run.Text = next;
                    }
                }
            }
        }
        else if (node is TextBox tbox)
        {
            if (string.IsNullOrEmpty(AutomationProperties.GetAutomationId(tbox)))
                AutomationProperties.SetAutomationId(tbox, $"yy-tb-{Interlocked.Increment(ref s_autoIdSeq)}");
            if (!string.IsNullOrEmpty(tbox.PlaceholderText))
            {
                string next = TranslateTracked(tbox, "PlaceholderText", tbox.PlaceholderText);
                if (tbox.PlaceholderText != next) tbox.PlaceholderText = next;
                if (string.IsNullOrEmpty(AutomationProperties.GetName(tbox)))
                    AutomationProperties.SetName(tbox, next);
            }
            if (tbox.Header is string hdr)
            {
                string next = TranslateTracked(tbox, "Header", hdr);
                if (hdr != next) tbox.Header = next;
                AutomationProperties.SetName(tbox, next);
            }
        }
        else if (node is PasswordBox pbox)
        {
            if (string.IsNullOrEmpty(AutomationProperties.GetAutomationId(pbox)))
                AutomationProperties.SetAutomationId(pbox, $"yy-pb-{Interlocked.Increment(ref s_autoIdSeq)}");
            if (!string.IsNullOrEmpty(pbox.PlaceholderText))
            {
                string next = TranslateTracked(pbox, "PlaceholderText", pbox.PlaceholderText);
                if (pbox.PlaceholderText != next) pbox.PlaceholderText = next;
            }
            if (pbox.Header is string hdr)
            {
                string next = TranslateTracked(pbox, "Header", hdr);
                if (hdr != next) pbox.Header = next;
                AutomationProperties.SetName(pbox, next);
            }
        }
        else if (node is AutoSuggestBox asb)
        {
            if (!string.IsNullOrEmpty(asb.PlaceholderText))
            {
                string next = TranslateTracked(asb, "PlaceholderText", asb.PlaceholderText);
                if (asb.PlaceholderText != next) asb.PlaceholderText = next;
            }
            if (asb.Header is string hdr)
            {
                string next = TranslateTracked(asb, "Header", hdr);
                if (hdr != next) asb.Header = next;
            }
        }
        else if (node is ComboBox cb)
        {
            if (!string.IsNullOrEmpty(cb.PlaceholderText))
            {
                string next = TranslateTracked(cb, "PlaceholderText", cb.PlaceholderText);
                if (cb.PlaceholderText != next) cb.PlaceholderText = next;
            }
            if (cb.Header is string hdr)
            {
                string next = TranslateTracked(cb, "Header", hdr);
                if (hdr != next) cb.Header = next;
            }
            foreach (object item in cb.Items)
            {
                if (item is DependencyObject itemDep) ApplyNode(itemDep);
            }
        }
        else if (node is ToggleSwitch ts)
        {
            if (ts.Header is string hdr)
            {
                string next = TranslateTracked(ts, "Header", hdr);
                if (hdr != next) ts.Header = next;
            }
            if (ts.OnContent is string onStr && !string.IsNullOrEmpty(onStr))
            {
                string next = TranslateTracked(ts, "OnContent", onStr);
                if (onStr != next) ts.OnContent = next;
            }
            if (ts.OffContent is string offStr && !string.IsNullOrEmpty(offStr))
            {
                string next = TranslateTracked(ts, "OffContent", offStr);
                if (offStr != next) ts.OffContent = next;
            }
        }
        else if (node is ContentControl cc)
        {
            if (cc.Content is string str)
            {
                string next = TranslateTracked(cc, "Content", str);
                if (str != next) cc.Content = next;
            }
            else if (cc.Content is DependencyObject childObj && VisualTreeHelper.GetChildrenCount(cc) == 0)
            {
                ApplyNode(childObj);
            }
        }

        if (node is FrameworkElement fe)
        {
            if (ToolTipService.GetToolTip(fe) is string tip && !string.IsNullOrEmpty(tip))
            {
                string next = TranslateTracked(fe, "ToolTip", tip);
                if (tip != next) ToolTipService.SetToolTip(fe, next);
            }
            string autoName = Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(fe);
            if (!string.IsNullOrEmpty(autoName))
            {
                string nextAuto = TranslateTracked(fe, "AutomationName", autoName);
                if (autoName != nextAuto) Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(fe, nextAuto);
            }
            if (fe.ContextFlyout is FlyoutBase ctx) ApplyFlyout(ctx);
        }

        if (node is Button btn && btn.Flyout is FlyoutBase fly)
            ApplyFlyout(fly);

        if (node is ItemsRepeater ir && ir.ItemsSource is System.Collections.IEnumerable items)
        {
            foreach (object item in items)
            {
                if (item is DependencyObject itemDep) ApplyNode(itemDep);
            }
        }

        // Walk logical children first when visual tree is not yet realized (e.g. collapsed panels)
        int vCount = VisualTreeHelper.GetChildrenCount(node);
        if (vCount > 0)
        {
            for (int i = 0; i < vCount; i++)
                ApplyNode(VisualTreeHelper.GetChild(node, i));
        }
        else if (node is Panel panel)
        {
            foreach (var child in panel.Children) ApplyNode(child);
        }
        else if (node is Border border && border.Child is not null)
        {
            ApplyNode(border.Child);
        }
        else if (node is ContentPresenter cp && cp.Content is DependencyObject cpChild)
        {
            ApplyNode(cpChild);
        }
        else if (node is ScrollViewer sv && sv.Content is DependencyObject svChild)
        {
            ApplyNode(svChild);
        }
        else if (node is UserControl uc && uc.Content is DependencyObject ucChild)
        {
            ApplyNode(ucChild);
        }

        // Ensure every Button/ToggleButton whose Content is a Panel/Border/Icon exposes a non-empty UIA name
        // (WinUI 3 ButtonAutomationPeer returns "" when Content is a Grid/StackPanel rather than a string).
        if (node is Microsoft.UI.Xaml.Controls.Primitives.ButtonBase btnBase &&
            string.IsNullOrEmpty(Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(btnBase)))
        {
            var parts = new List<string>(3);
            CollectReadableText(btnBase.Content, parts);
            string derived = parts.Count > 0
                ? string.Join(" ", parts)
                : (ToolTipService.GetToolTip(btnBase) as string ?? "");
            if (!string.IsNullOrWhiteSpace(derived))
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(btnBase, derived.Trim());
        }
    }

    private static void CollectReadableText(object? current, List<string> parts)
    {
        if (current is null || parts.Count >= 4) return;
        if (current is string s)
        {
            if (!string.IsNullOrWhiteSpace(s)) parts.Add(s.Trim());
            return;
        }
        if (current is TextBlock tb)
        {
            if (!string.IsNullOrWhiteSpace(tb.Text))
            {
                parts.Add(tb.Text.Trim());
            }
            else if (tb.Inlines.Count > 0)
            {
                var sb = new System.Text.StringBuilder();
                foreach (var inl in tb.Inlines)
                {
                    if (inl is Run r && !string.IsNullOrEmpty(r.Text)) sb.Append(r.Text);
                }
                if (sb.Length > 0) parts.Add(sb.ToString().Trim());
            }
            return;
        }
        if (current is Panel panel)
        {
            foreach (var child in panel.Children)
            {
                CollectReadableText(child, parts);
                if (parts.Count >= 4) break;
            }
            return;
        }
        if (current is Border b)
        {
            CollectReadableText(b.Child, parts);
            return;
        }
        if (current is ContentPresenter cp)
        {
            CollectReadableText(cp.Content, parts);
        }
    }

    private static void ApplyFlyout(FlyoutBase flyout)
    {
        if (flyout is MenuFlyout mf)
        {
            foreach (var item in mf.Items) ApplyMenuItem(item);
        }
        else if (flyout is Flyout f && f.Content is DependencyObject content)
        {
            ApplyNode(content);
        }
    }

    private static void ApplyMenuItem(MenuFlyoutItemBase item)
    {
        if (item is MenuFlyoutItem mi)
        {
            string next = TranslateTracked(mi, "Text", mi.Text);
            if (mi.Text != next) mi.Text = next;
        }
        else if (item is MenuFlyoutSubItem sub)
        {
            string next = TranslateTracked(sub, "Text", sub.Text);
            if (sub.Text != next) sub.Text = next;
            foreach (var child in sub.Items) ApplyMenuItem(child);
        }
    }

    private static string TranslateTracked(object target, string prop, string current)
    {
        var map = Originals.GetOrCreateValue(target);
        if (string.IsNullOrEmpty(current))
        {
            map.Remove(prop);
            return "";
        }
        string orig;
        if (!map.TryGetValue(prop, out var entry) || string.IsNullOrEmpty(entry.Original))
        {
            orig = current;
        }
        else if (current == entry.Applied || current == entry.Original)
        {
            // Keep the Simplified original when the control still holds our last translation
            // (including zh-Hant), so switching zh-Hans <-> zh-Hant <-> en always works live.
            orig = entry.Original;
        }
        else if (ContainsCjk(current) || (!ContainsCjk(entry.Original) && !ContainsCjk(current)))
        {
            // Code explicitly wrote a brand-new Chinese string OR updated a non-CJK counter/symbol.
            orig = current;
        }
        else
        {
            orig = entry.Original;
        }
        string next = T(orig);
        map[prop] = (orig, next);
        return next;
    }

    private static bool ContainsCjk(string s)
    {
        foreach (char ch in s)
        {
            if ((ch >= '\u4E00' && ch <= '\u9FFF') || (ch >= '\u3400' && ch <= '\u4DBF'))
                return true;
        }
        return false;
    }

    private static string ToHant(string zh)
    {
        if (!ContainsCjk(zh)) return zh;
        var dict = HantDict.Value;
        if (dict.TryGetValue(zh, out var exact)) return exact;
        string trimmed = zh.Trim();
        if (trimmed.Length != zh.Length && dict.TryGetValue(trimmed, out var trimHit))
            return zh.Replace(trimmed, trimHit, StringComparison.Ordinal);

        // Leading/trailing bullet wrappers ("· 还剩 5 分", "图书 ·", "✓ 跟随系统")
        if (trimmed.StartsWith("· ", StringComparison.Ordinal))
        {
            string inner = trimmed[2..];
            string tInner = ToHant(inner);
            if (tInner != inner) return zh.Replace(trimmed, "· " + tInner, StringComparison.Ordinal);
        }
        if (trimmed.EndsWith(" ·", StringComparison.Ordinal))
        {
            string inner = trimmed[..^2];
            string tInner = ToHant(inner);
            if (tInner != inner) return zh.Replace(trimmed, tInner + " ·", StringComparison.Ordinal);
        }
        if (trimmed.StartsWith("✓ ", StringComparison.Ordinal))
        {
            string inner = trimmed[2..];
            string tInner = ToHant(inner);
            if (tInner != inner) return zh.Replace(trimmed, "✓ " + tInner, StringComparison.Ordinal);
        }

        // Strip trailing ellipsis variants
        if (trimmed.EndsWith('…') && dict.TryGetValue(trimmed[..^1], out var noEllipsis))
            return zh.Replace(trimmed, noEllipsis + "…", StringComparison.Ordinal);

        // Dynamic formatted patterns (mirroring TryTranslateDynamic so user data stays untouched)
        string? dyn = TryConvertDynamicToHant(trimmed);
        if (dyn is not null)
            return trimmed.Length == zh.Length ? dyn : zh.Replace(trimmed, dyn, StringComparison.Ordinal);

        // Multi-segment "A · B · C" translation (e.g. "纸本 · 系统 · 18", "图书 · 33% · 还剩 26 小时 54 分")
        if (trimmed.Contains(" · ", StringComparison.Ordinal))
        {
            string[] parts = trimmed.Split(" · ");
            bool changed = false;
            for (int i = 0; i < parts.Length; i++)
            {
                string p = parts[i];
                if (!ContainsCjk(p)) continue;
                string tp = ToHant(p);
                if (tp != p) { parts[i] = tp; changed = true; }
            }
            if (changed)
            {
                string joined = string.Join(" · ", parts);
                return trimmed.Length == zh.Length ? joined : zh.Replace(trimmed, joined, StringComparison.Ordinal);
            }
        }

        return zh;
    }

    private static string? TryConvertDynamicToHant(string s)
    {
        var m = RxOtherBooks().Match(s);
        if (m.Success) return $"其餘 {m.Groups[1].Value} {m.Groups[2].Value}";

        m = RxInProgressBooks().Match(s);
        if (m.Success) return $"在讀 {m.Groups[1].Value} 本";

        m = RxSelectedBooks().Match(s);
        if (m.Success) return $"已選 {m.Groups[1].Value} 本";

        m = RxSelectedItems().Match(s);
        if (m.Success) return $"已選 {m.Groups[1].Value} 條";

        m = RxReadPct().Match(s);
        if (m.Success) return $"已讀 {m.Groups[1].Value}%";

        m = RxSectionSingle().Match(s);
        if (m.Success) return $"第 {m.Groups[1].Value} 節";

        m = RxMatchIndexOf().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} / {m.Groups[2].Value} 處匹配";

        m = RxTotalBooks().Match(s);
        if (m.Success) return s.EndsWith('书') ? $"共 {m.Groups[1].Value} 本書" : $"共 {m.Groups[1].Value} 本";

        m = RxHighlightCount().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 條劃線";

        m = RxTabHighlights().Match(s);
        if (m.Success) return $"劃線 {m.Groups[1].Value}";

        m = RxTabWords().Match(s);
        if (m.Success) return $"生詞 {m.Groups[1].Value}";

        m = RxPageThis().Match(s);
        if (m.Success) return $"第 {m.Groups[1].Value} 頁 · 這一頁";

        m = RxPageRangeOf().Match(s);
        if (m.Success) return $"第 {m.Groups[1].Value}–{m.Groups[2].Value} / {m.Groups[3].Value} 頁";

        m = RxPageOf().Match(s);
        if (m.Success) return $"第 {m.Groups[1].Value} / {m.Groups[2].Value} 頁";

        m = RxPageSingle().Match(s);
        if (m.Success) return $"第 {m.Groups[1].Value} 頁";

        m = RxPagesTotal().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 頁";

        m = RxPageRemainingMin().Match(s);
        if (m.Success) return $"這一頁還剩 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxChapterRemainingMin().Match(s);
        if (m.Success) return $"本章還剩 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxRemainingHoursMin().Match(s);
        if (m.Success) return $"還剩 {m.Groups[1].Value} 小時 {m.Groups[2].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxRemainingHours().Match(s);
        if (m.Success) return $"還剩 {m.Groups[1].Value} 小時";

        m = RxRemainingMin().Match(s);
        if (m.Success) return $"還剩 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxNoSpoilersPage().Match(s);
        if (m.Success) return $"截至第 {m.Groups[1].Value} 頁，不涉及後續情節";

        m = RxStorageLegend().Match(s);
        if (m.Success)
        {
            string lbl = m.Groups[1].Value switch
            {
                "书文件" => "書籍檔案",
                "有声书录音" => "有聲書錄音",
                "语音模型" => "語音模型",
                "排版缓存" => "排版快取",
                "已删除" => "已刪除",
                _ => m.Groups[1].Value,
            };
            return $"{lbl} {m.Groups[2].Value}";
        }

        m = RxDiskAvailable().Match(s);
        if (m.Success) return $"本機可用 {m.Groups[1].Value}";

        m = RxSnapshotEst().Match(s);
        if (m.Success) return $"預計快照大小 {m.Groups[1].Value}";

        m = RxDownloadingPct().Match(s);
        if (m.Success) return $"下載中 {m.Groups[1].Value}%";

        m = RxMatchesCount().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 處";

        m = RxQaCache().Match(s);
        if (m.Success) return $"書伴問答快取（{m.Groups[1].Value}）";

        m = RxSyncFilesSub().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} · 佔用你的雲端硬碟空間；播客單集體積很小，始終同步";

        m = RxSyncFilesLoading().Match(s);
        if (m.Success) return "正在計算書籍檔案大小… · 佔用你的雲端硬碟空間；播客單集體積很小，始終同步";

        m = RxLangSub().Match(s);
        if (m.Success) return $"目前：{m.Groups[1].Value} · 切換需確認重開，並回到目前頁面";

        m = RxLangSysSub().Match(s);
        if (m.Success) return $"跟隨系統（目前：{m.Groups[1].Value}） · 切換需確認重開，並回到目前頁面";

        m = RxSwitchToLang().Match(s);
        if (m.Success) return $"切換為「{m.Groups[1].Value}」？";

        m = RxDiscoveredBook().Match(s);
        if (m.Success) return $"發現《{m.Groups[1].Value}》電子書";

        m = RxNotesSummary().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 條 · 來自 {m.Groups[2].Value} 本書";

        m = RxItemsCount().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 條";

        m = RxFromBooksCount().Match(s);
        if (m.Success) return $"來自 {m.Groups[1].Value} 本書";

        m = RxReadUpToChapter().Match(s);
        if (m.Success) return $"讀到第 {m.Groups[1].Value} 章";

        m = RxStatusChipCount().Match(s);
        if (m.Success) return $"{ToHant(m.Groups[1].Value)} {m.Groups[2].Value}";

        m = RxWeekday().Match(s);
        if (m.Success && s.StartsWith('周')) return $"週{m.Groups[1].Value}";
        if (s == "周六") return "週六";

        m = RxSyncMinutesAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 分鐘前同步";

        m = RxPlacePendingSync().Match(s);
        if (m.Success) return $"{ToHant(m.Groups[1].Value)} · 待同步";

        m = RxPlaceJustSynced().Match(s);
        if (m.Success) return $"{ToHant(m.Groups[1].Value)} · 剛剛同步";

        m = RxMinutesAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 分鐘前";

        m = RxHoursAgo().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 小時前";

        m = RxDevicesCount().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 台裝置";

        m = RxKeptItems().Match(s);
        if (m.Success) return s.StartsWith("保留", StringComparison.Ordinal) ? $"保留回顧 {m.Groups[1].Value} 條" : $"留下 {m.Groups[1].Value} 條";

        m = RxAddedToCollection().Match(s);
        if (m.Success) return s.StartsWith("已加入", StringComparison.Ordinal) ? $"已加入「{m.Groups[1].Value}」" : $"已放進合集「{m.Groups[1].Value}」";

        m = RxPutIntoCollection().Match(s);
        if (m.Success) return s.StartsWith("加入", StringComparison.Ordinal) ? $"加入「{m.Groups[1].Value}」" : $"放進「{m.Groups[1].Value}」";

        m = RxImportedBooks().Match(s);
        if (m.Success) return $"已匯入 {m.Groups[1].Value} 本";

        m = RxImportingProgress().Match(s);
        if (m.Success) return $"正在匯入 {m.Groups[1].Value} / {m.Groups[2].Value}…";

        m = RxDropToImportFiles().Match(s);
        if (m.Success) return $"鬆開即可匯入這 {m.Groups[1].Value} 個檔案";

        m = RxDropToImportCollection().Match(s);
        if (m.Success) return $"放開即可匯入「{m.Groups[1].Value}」";

        m = RxDropIntoCollectionSubtitle().Match(s);
        if (m.Success) return $"放進「{m.Groups[1].Value}」· 書名、作者和封面從檔案裡讀出來，之後都能改";

        m = RxReadDays().Match(s);
        if (m.Success) return $"讀了 {m.Groups[1].Value} 天";

        m = RxReadHours().Match(s);
        if (m.Success) return $"讀了 {m.Groups[1].Value} 小時";

        m = RxStartMonthDay().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 月 {m.Groups[2].Value} 日開始";

        m = RxDaysAgoRecap().Match(s);
        if (m.Success) return $"前情提要 · {m.Groups[1].Value} 天前";

        m = RxListenedHoursMin().Match(s);
        if (m.Success) return $"聽了 {m.Groups[1].Value} 小時 {m.Groups[2].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxListenedHours().Match(s);
        if (m.Success) return $"聽了 {m.Groups[1].Value} 小時";

        m = RxListenedMinutes().Match(s);
        if (m.Success) return $"聽了 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxApproxHoursMin().Match(s);
        if (m.Success) return $"約 {m.Groups[1].Value} 小時 {m.Groups[2].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxApproxHours().Match(s);
        if (m.Success) return $"約 {m.Groups[1].Value} 小時";

        m = RxApproxMinutes().Match(s);
        if (m.Success) return $"約 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxDurationHoursMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 小時 {m.Groups[2].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxDurationHours().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 小時";

        m = RxDurationMinutes().Match(s);
        if (m.Success && s.EndsWith('钟')) return $"{m.Groups[1].Value} 分鐘";

        m = RxBookRemainingHoursMin().Match(s);
        if (m.Success) return $"全書還剩 {m.Groups[1].Value} 小時 {m.Groups[2].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxBookRemainingHours().Match(s);
        if (m.Success) return $"全書還剩 {m.Groups[1].Value} 小時";

        m = RxBookRemainingMin().Match(s);
        if (m.Success) return $"全書還剩 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxEpisodeRemainingMin().Match(s);
        if (m.Success) return $"本集約剩 {m.Groups[1].Value} 分{(s.EndsWith('钟') ? "鐘" : "")}";

        m = RxRemainingTimerMin().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 分鐘 · 還剩 {m.Groups[2].Value} 分";

        m = RxRestReminderCountdown().Match(s);
        if (m.Success) return $"本次已讀 {m.Groups[1].Value} 分 · 約 {m.Groups[2].Value} 分後提醒";

        m = RxRestReminderAlert().Match(s);
        if (m.Success) return $"已連續閱讀 {m.Groups[1].Value} 分鐘，休息一下眼睛吧";

        m = RxSyncedModelsCount().Match(s);
        if (m.Success) return $"已同步 {m.Groups[1].Value} 個可用模型";

        m = RxAllModelsCount().Match(s);
        if (m.Success) return $"全部模型 ({m.Groups[1].Value})";

        m = RxOnlineSearchQuery().Match(s);
        if (m.Success) return $"搜尋「{m.Groups[1].Value}」";

        m = RxAddedVoiceName().Match(s);
        if (m.Success) return $"已新增「{m.Groups[1].Value}」";

        m = RxCopiedTextChars().Match(s);
        if (m.Success) return $"複製想法（{m.Groups[1].Value} 字）";

        m = RxExpandFullChars().Match(s);
        if (m.Success) return $"展開全文 · {m.Groups[1].Value} 字";

        m = RxRemainingClock().Match(s);
        if (m.Success) return $"還剩 {m.Groups[1].Value}";

        m = RxSleepCountdown().Match(s);
        if (m.Success) return $"定時還剩 {m.Groups[1].Value}";

        m = RxSleepFading().Match(s);
        if (m.Success) return $"即將漸弱暫停 {m.Groups[1].Value}s（按空格延 10 分）";

        m = RxDownloadAndUseMb().Match(s);
        if (m.Success) return $"下載並選用 · {m.Groups[1].Value}";

        m = RxResumeDownloadPct().Match(s);
        if (m.Success) return $"繼續下載 ({m.Groups[1].Value}%)";

        m = RxCancelDownloadPct().Match(s);
        if (m.Success) return $"取消下載 ({m.Groups[1].Value}%)";

        m = RxOneClickDownloadMb().Match(s);
        if (m.Success) return $"一鍵下載 ({m.Groups[1].Value})";

        m = RxIncludesBookFilesSize().Match(s);
        if (m.Success) return $"含書籍檔案 · 約 {m.Groups[1].Value}";

        m = RxEpisodeDownloadingWait().Match(s);
        if (m.Success)
        {
            string ep = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return s.StartsWith("正在下载", StringComparison.Ordinal)
                ? $"正在下載第 {ep} 集，完成後自動繼續播放"
                : $"第 {ep} 集還在下，下好就接著放";
        }

        m = RxTrackSwitchedSeamless().Match(s);
        if (m.Success) return $"同句無縫切換：{ToHant(m.Groups[1].Value)}";

        m = RxSkippedIntroSec().Match(s);
        if (m.Success) return $"跳過了片頭（{m.Groups[1].Value} 秒）";

        m = RxUnreadSentencesCount().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return s.StartsWith("本书", StringComparison.Ordinal)
                ? $"本書有 {cnt} 句錄音跳過"
                : $"這本有 {cnt} 句沒唸";
        }

        m = RxSavedPauseTime().Match(s);
        if (m.Success) return s.StartsWith("本书", StringComparison.Ordinal)
            ? $"本書已累計節省 {ToHant(m.Groups[1].Value)}"
            : $"這本已經省了 {ToHant(m.Groups[1].Value)}";

        m = RxRecordingSkippedSentences().Match(s);
        if (m.Success) return s.Contains("略过", StringComparison.Ordinal)
            ? $"錄音略過了 {m.Groups[1].Value} 句"
            : $"錄音裡跳過了 {m.Groups[1].Value} 句";

        m = RxAllChaptersReady().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return s.StartsWith("全部", StringComparison.Ordinal)
                ? $"全部 {cnt} 章已就緒"
                : $"{cnt} 章都準備好了";
        }

        m = RxListenReadyChapters().Match(s);
        if (m.Success) return s.Contains("已就绪", StringComparison.Ordinal)
            ? $"先聽已就緒的 {m.Groups[1].Value} 章"
            : $"先聽對好的 {m.Groups[1].Value} 章";

        m = RxChaptersAlreadyReady().Match(s);
        if (m.Success)
        {
            string cnt = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
            return s.StartsWith("已有", StringComparison.Ordinal)
                ? $"已有 {cnt} 章可聽"
                : $"{cnt} 章已經能聽";
        }

        m = RxHerePct().Match(s);
        if (m.Success) return $"這台在 {m.Groups[1].Value}%";

        m = RxChangelogItemsCount().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 項";

        m = RxYuyueVer().Match(s);
        if (m.Success) return $"語閱 {m.Groups[1].Value}";

        m = RxCheckedTodayAt().Match(s);
        if (m.Success) return $"今天 {m.Groups[1].Value} 檢查過";

        m = RxCheckedMonthDayAt().Match(s);
        if (m.Success) return $"{m.Groups[1].Value} 月 {m.Groups[2].Value} 日 {m.Groups[3].Value} 檢查過";

        return null;
    }

    private static Dictionary<string, string> LoadHantDictionary()
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        string[] candidates =
        [
            Path.Combine(AppContext.BaseDirectory, "Assets", "L10n", "zh-Hant.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "windows", "Yuyue", "Assets", "L10n", "zh-Hant.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "Assets", "L10n", "zh-Hant.json"),
        ];
        foreach (string path in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path));
                if (parsed is not null)
                {
                    foreach (var kv in parsed) map[kv.Key] = kv.Value;
                    break;
                }
            }
            catch { }
        }
        return map;
    }

    private static Dictionary<string, string> LoadDictionary()
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        string[] candidates =
        [
            Path.Combine(AppContext.BaseDirectory, "Assets", "L10n", "en.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "windows", "Yuyue", "Assets", "L10n", "en.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "Assets", "L10n", "en.json"),
        ];

        foreach (string path in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path));
                if (parsed is not null)
                {
                    foreach (var kv in parsed) map[kv.Key] = kv.Value;
                    break;
                }
            }
            catch { }
        }

        // Overlay windows-en.json directly so runtime never misses Windows-specific keys even if en.json wasn't rebuilt
        string[] winOverrideCandidates =
        [
            Path.Combine(AppContext.BaseDirectory, "Assets", "L10n", "windows-en.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "windows", "Yuyue", "Assets", "L10n", "windows-en.json"),
            Path.Combine(Directory.GetCurrentDirectory(), "Assets", "L10n", "windows-en.json"),
        ];

        foreach (string path in winOverrideCandidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path));
                if (parsed is not null)
                {
                    foreach (var kv in parsed) map[kv.Key] = kv.Value;
                    break;
                }
            }
            catch { }
        }

        return map;
    }

    [GeneratedRegex(@"^其余\s*(\d+)\s*(本|期)$")]
    private static partial Regex RxOtherBooks();

    [GeneratedRegex(@"^全部\s*(\d+)\s*本$")]
    private static partial Regex RxAllBooks();

    [GeneratedRegex(@"^(\d+)\s*本$")]
    private static partial Regex RxBookCount();

    [GeneratedRegex(@"^(\d+)\s*条划线$")]
    private static partial Regex RxHighlightCount();

    [GeneratedRegex(@"^划线\s*(\d+)$")]
    private static partial Regex RxTabHighlights();

    [GeneratedRegex(@"^想法\s*(\d+)$")]
    private static partial Regex RxTabNotes();

    [GeneratedRegex(@"^生词\s*(\d+)$")]
    private static partial Regex RxTabWords();

    [GeneratedRegex(@"^第\s*(\d+)\s*页\s*·\s*这一页$")]
    private static partial Regex RxPageThis();

    [GeneratedRegex(@"^第\s*(\d+)[–\-](\d+)\s*/\s*(\d+)\s*页$")]
    private static partial Regex RxPageRangeOf();

    [GeneratedRegex(@"^第\s*(\d+)\s*/\s*(\d+)\s*页$")]
    private static partial Regex RxPageOf();

    [GeneratedRegex(@"^第\s*(\d+)\s*页$")]
    private static partial Regex RxPageSingle();

    [GeneratedRegex(@"^第\s*(\d+)\s*版$")]
    private static partial Regex RxEdition();

    [GeneratedRegex(@"^(\d+)\s*页$")]
    private static partial Regex RxPagesTotal();

    [GeneratedRegex(@"^第\s*(\d+)\s*/\s*(\d+)\s*句$")]
    private static partial Regex RxSentenceOf();

    [GeneratedRegex(@"^这一页还剩\s*(\d+)\s*分钟?$")]
    private static partial Regex RxPageRemainingMin();

    [GeneratedRegex(@"^本章还剩\s*(\d+)\s*分钟?$")]
    private static partial Regex RxChapterRemainingMin();

    [GeneratedRegex(@"^还剩\s*(\d+)\s*小时\s*(\d+)\s*分钟?$")]
    private static partial Regex RxRemainingHoursMin();

    [GeneratedRegex(@"^还剩\s*(\d+)\s*小时$")]
    private static partial Regex RxRemainingHours();

    [GeneratedRegex(@"^还剩\s*(\d+)\s*分钟?$")]
    private static partial Regex RxRemainingMin();

    [GeneratedRegex(@"^截至第\s*(\d+)\s*页，不涉及后续情节$")]
    private static partial Regex RxNoSpoilersPage();

    [GeneratedRegex(@"^(书文件|有声书录音|语音模型|排版缓存|已删除|其他)\s+(.+)$")]
    private static partial Regex RxStorageLegend();

    [GeneratedRegex(@"^本机可用\s+(.+)$")]
    private static partial Regex RxDiskAvailable();

    [GeneratedRegex(@"^预计快照大小\s+(.+)$")]
    private static partial Regex RxSnapshotEst();

    [GeneratedRegex(@"^下载中\s*(\d+)%$")]
    private static partial Regex RxDownloadingPct();

    [GeneratedRegex(@"^(\d+)\s*处$")]
    private static partial Regex RxMatchesCount();

    [GeneratedRegex(@"^书伴问答缓存（(.+)）$")]
    private static partial Regex RxQaCache();

    [GeneratedRegex(@"^(.+?)\s*·\s*占用你的.+空间；播客单集体积很小，始终同步$")]
    private static partial Regex RxSyncFilesSub();

    [GeneratedRegex(@"^正在计算书文件大小.*始终同步$")]
    private static partial Regex RxSyncFilesLoading();

    [GeneratedRegex(@"^当前：(.+?)\s*·\s*切换需确认重开，并回到当前页$")]
    private static partial Regex RxLangSub();

    [GeneratedRegex(@"^跟随系统（当前：(.+?)）\s*·\s*切换需确认重开，并回到当前页$")]
    private static partial Regex RxLangSysSub();

    [GeneratedRegex(@"^切换为「(.+?)」？$")]
    private static partial Regex RxSwitchToLang();

    [GeneratedRegex(@"^发现《(.+?)》电子书$")]
    private static partial Regex RxDiscoveredBook();

    [GeneratedRegex(@"^(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日$")]
    private static partial Regex RxFullDateYmd();

    [GeneratedRegex(@"^(\d{4})年(\d{1,2})月$")]
    private static partial Regex RxYearMonth();

    [GeneratedRegex(@"^(\d{1,2})\s*月\s*(\d{1,2})\s*日$")]
    private static partial Regex RxMonthDay();

    [GeneratedRegex(@"^(\d+)\s*条\s*·\s*来自\s*(\d+)\s*本书$")]
    private static partial Regex RxNotesSummary();

    [GeneratedRegex(@"^(\d+)\s*条$")]
    private static partial Regex RxItemsCount();

    [GeneratedRegex(@"^来自\s*(\d+)\s*本书$")]
    private static partial Regex RxFromBooksCount();

    [GeneratedRegex(@"^读到\s*第\s*(\d+)\s*章$")]
    private static partial Regex RxReadUpToChapter();

    [GeneratedRegex(@"^本章\s*(\d+)%$")]
    private static partial Regex RxChapterPct();

    [GeneratedRegex(@"^(在读|想读|读过|搁置|弃读)\s+(\d+)$")]
    private static partial Regex RxStatusChipCount();

    [GeneratedRegex(@"^(?:星期|周)([一二三四五日天])$")]
    private static partial Regex RxWeekday();

    [GeneratedRegex(@"^(\d+)\s*分钟前同步$")]
    private static partial Regex RxSyncMinutesAgo();

    [GeneratedRegex(@"^今天\s*(\d{1,2}:\d{2})\s*同步$")]
    private static partial Regex RxSyncTodayAt();

    [GeneratedRegex(@"^(\d{1,2}/\d{1,2}\s+\d{1,2}:\d{2})\s*同步$")]
    private static partial Regex RxSyncDateAt();

    [GeneratedRegex(@"^(.+?)\s*·\s*待同步$")]
    private static partial Regex RxPlacePendingSync();

    [GeneratedRegex(@"^(.+?)\s*·\s*刚刚同步$")]
    private static partial Regex RxPlaceJustSynced();

    [GeneratedRegex(@"^(\d+)\s*分钟前$")]
    private static partial Regex RxMinutesAgo();

    [GeneratedRegex(@"^(\d+)\s*小时前$")]
    private static partial Regex RxHoursAgo();

    [GeneratedRegex(@"^(\d+)\s*天前$")]
    private static partial Regex RxDaysAgo();

    [GeneratedRegex(@"^(\d+)\s*台设备$")]
    private static partial Regex RxDevicesCount();

    [GeneratedRegex(@"^(?:留下|保留回顾)\s*(\d+)\s*条$")]
    private static partial Regex RxKeptItems();

    [GeneratedRegex(@"^已(?:放进合集|加入)[“""「](.+?)[”""」]$")]
    private static partial Regex RxAddedToCollection();

    [GeneratedRegex(@"^(?:放进|加入)[「“""](.+?)[」”""]$")]
    private static partial Regex RxPutIntoCollection();

    [GeneratedRegex(@"^已导入\s*(\d+)\s*本$")]
    private static partial Regex RxImportedBooks();

    [GeneratedRegex(@"^共\s*(\d+)\s*本书?$")]
    private static partial Regex RxTotalBooks();

    [GeneratedRegex(@"^正在导入\s*(\d+)\s*/\s*(\d+)[…\.]{0,3}$")]
    private static partial Regex RxImportingProgress();

    [GeneratedRegex(@"^松开即可导入这\s*(\d+)\s*个文件$")]
    private static partial Regex RxDropToImportFiles();

    [GeneratedRegex(@"^松开即可导入[「“""](.+?)[」”""]$")]
    private static partial Regex RxDropToImportCollection();

    [GeneratedRegex(@"^放进[「“""](.+?)[」”""]\s*·\s*书名、作者和封面从文件里读出来，之后都能改$")]
    private static partial Regex RxDropIntoCollectionSubtitle();

    [GeneratedRegex(@"^读了\s*(\d+)\s*天$")]
    private static partial Regex RxReadDays();

    [GeneratedRegex(@"^听了\s*(\d+)\s*小时\s*(\d+)\s*分钟?$")]
    private static partial Regex RxListenedHoursMin();

    [GeneratedRegex(@"^听了\s*(\d+)\s*小时$")]
    private static partial Regex RxListenedHours();

    [GeneratedRegex(@"^听了\s*(\d+)\s*分钟?$")]
    private static partial Regex RxListenedMinutes();

    [GeneratedRegex(@"^第\s*(\d+)\s*/\s*(\d+)\s*章$")]
    private static partial Regex RxChapterOf();

    [GeneratedRegex(@"^第\s*(\d+)\s*章$")]
    private static partial Regex RxChapterSingle();

    [GeneratedRegex(@"^第\s*(\d+)\s*集$")]
    private static partial Regex RxEpisodeSingle();

    [GeneratedRegex(@"^约\s*(\d+)\s*小时\s*(\d+)\s*分钟?$")]
    private static partial Regex RxApproxHoursMin();

    [GeneratedRegex(@"^约\s*(\d+)\s*分钟?$")]
    private static partial Regex RxApproxMinutes();

    [GeneratedRegex(@"^(\d+)\s*小时\s*(\d+)\s*分钟?$")]
    private static partial Regex RxDurationHoursMin();

    [GeneratedRegex(@"^(\d+)\s*分钟?$")]
    private static partial Regex RxDurationMinutes();

    [GeneratedRegex(@"^全书还剩\s*(\d+)\s*小时\s*(\d+)\s*分钟?$")]
    private static partial Regex RxBookRemainingHoursMin();

    [GeneratedRegex(@"^全书还剩\s*(\d+)\s*分钟?$")]
    private static partial Regex RxBookRemainingMin();

    [GeneratedRegex(@"^还剩\s*(\d{1,2}:\d{2}(?::\d{2})?)$")]
    private static partial Regex RxRemainingClock();

    [GeneratedRegex(@"^定时还剩\s*(\d+:\d{2})$")]
    private static partial Regex RxSleepCountdown();

    [GeneratedRegex(@"^即将渐弱暂停\s*(\d+)s（按空格延\s*10\s*分）$")]
    private static partial Regex RxSleepFading();

    [GeneratedRegex(@"^(\d+)\s*字$")]
    private static partial Regex RxCharCount();

    [GeneratedRegex(@"^下载并选用\s*·\s*(.+)$")]
    private static partial Regex RxDownloadAndUseMb();

    [GeneratedRegex(@"^继续下载\s*\((\d+)%\)$")]
    private static partial Regex RxResumeDownloadPct();

    [GeneratedRegex(@"^取消下载\s*\((\d+)%\)$")]
    private static partial Regex RxCancelDownloadPct();

    [GeneratedRegex(@"^一键下载\s*\((.+?)\)$")]
    private static partial Regex RxOneClickDownloadMb();

    [GeneratedRegex(@"^含书文件\s*·\s*约\s*(.+)$")]
    private static partial Regex RxIncludesBookFilesSize();

    [GeneratedRegex(@"^已下\s*(\d+)\s*/\s*(\d+)\s*集$")]
    private static partial Regex RxDownloadedEpisodes();

    [GeneratedRegex(@"^(?:第\s*(\d+)\s*集还在下，下好就接着放|正在下载第\s*(\d+)\s*集，完成后自动继续播放)$")]
    private static partial Regex RxEpisodeDownloadingWait();

    [GeneratedRegex(@"^同句无缝切换：(.+)$")]
    private static partial Regex RxTrackSwitchedSeamless();

    [GeneratedRegex(@"^跳过了片头（(\d+)\s*秒）$")]
    private static partial Regex RxSkippedIntroSec();

    [GeneratedRegex(@"^(?:这本有\s*(\d+)\s*句没念|本书有\s*(\d+)\s*句录音跳过)$")]
    private static partial Regex RxUnreadSentencesCount();

    [GeneratedRegex(@"^(?:这本已经省了|本书已累计节省)\s*(.+)$")]
    private static partial Regex RxSavedPauseTime();

    [GeneratedRegex(@"^录音(?:里跳过了|略过了)\s*(\d+)\s*句$")]
    private static partial Regex RxRecordingSkippedSentences();

    [GeneratedRegex(@"^(?:(\d+)\s*章都准备好了|全部\s*(\d+)\s*章已就绪)$")]
    private static partial Regex RxAllChaptersReady();

    [GeneratedRegex(@"^先听(?:对好的|已就绪的)\s*(\d+)\s*章$")]
    private static partial Regex RxListenReadyChapters();

    [GeneratedRegex(@"^(?:(\d+)\s*章已经能听|已有\s*(\d+)\s*章可听)$")]
    private static partial Regex RxChaptersAlreadyReady();

    [GeneratedRegex(@"^(\d+)\s*章$")]
    private static partial Regex RxChaptersCount();

    [GeneratedRegex(@"^这台在\s*(\d+)%$")]
    private static partial Regex RxHerePct();

    [GeneratedRegex(@"^(\d+)\s*项$")]
    private static partial Regex RxChangelogItemsCount();

    [GeneratedRegex(@"^语阅\s+(.+)$")]
    private static partial Regex RxYuyueVer();

    [GeneratedRegex(@"^今天\s*(\d{1,2}:\d{2})\s*检查过$")]
    private static partial Regex RxCheckedTodayAt();

    [GeneratedRegex(@"^(\d{1,2})\s*月\s*(\d{1,2})\s*日\s*(\d{1,2}:\d{2})\s*检查过$")]
    private static partial Regex RxCheckedMonthDayAt();

    [GeneratedRegex(@"^在读\s*(\d+)\s*本$")]
    private static partial Regex RxInProgressBooks();

    [GeneratedRegex(@"^已选\s*(\d+)\s*本$")]
    private static partial Regex RxSelectedBooks();

    [GeneratedRegex(@"^已选\s*(\d+)\s*条$")]
    private static partial Regex RxSelectedItems();

    [GeneratedRegex(@"^已读\s*(\d+)%$")]
    private static partial Regex RxReadPct();

    [GeneratedRegex(@"^第\s*(\d+)\s*节$")]
    private static partial Regex RxSectionSingle();

    [GeneratedRegex(@"^(\d+)\s*/\s*(\d+)\s*处匹配$")]
    private static partial Regex RxMatchIndexOf();

    [GeneratedRegex(@"^读了\s*(\d+)\s*小时$")]
    private static partial Regex RxReadHours();

    [GeneratedRegex(@"^(\d{1,2})\s*月\s*(\d{1,2})\s*日开始$")]
    private static partial Regex RxStartMonthDay();

    [GeneratedRegex(@"^前情提要\s*·\s*(\d+)\s*天前$")]
    private static partial Regex RxDaysAgoRecap();

    [GeneratedRegex(@"^约\s*(\d+)\s*小时$")]
    private static partial Regex RxApproxHours();

    [GeneratedRegex(@"^(\d+)\s*小时$")]
    private static partial Regex RxDurationHours();

    [GeneratedRegex(@"^全书还剩\s*(\d+)\s*小时$")]
    private static partial Regex RxBookRemainingHours();

    [GeneratedRegex(@"^本集约剩\s*(\d+)\s*分钟?$")]
    private static partial Regex RxEpisodeRemainingMin();

    [GeneratedRegex(@"^(\d+)\s*分钟\s*·\s*还剩\s*(\d+)\s*分$")]
    private static partial Regex RxRemainingTimerMin();

    [GeneratedRegex(@"^本次已读\s*(\d+)\s*分\s*·\s*约\s*(\d+)\s*分后提醒$")]
    private static partial Regex RxRestReminderCountdown();

    [GeneratedRegex(@"^已连续阅读\s*(\d+)\s*分钟，(?:歇歇眼睛吧|休息一下眼睛吧)$")]
    private static partial Regex RxRestReminderAlert();

    [GeneratedRegex(@"^已同步\s*(\d+)\s*个可用模型$")]
    private static partial Regex RxSyncedModelsCount();

    [GeneratedRegex(@"^全部模型\s*\((\d+)\)$")]
    private static partial Regex RxAllModelsCount();

    [GeneratedRegex(@"^(?:在线)?搜索「(.+?)」$")]
    private static partial Regex RxOnlineSearchQuery();

    [GeneratedRegex(@"^已添加「(.+?)」$")]
    private static partial Regex RxAddedVoiceName();

    [GeneratedRegex(@"^复制想法（(\d+)\s*字）$")]
    private static partial Regex RxCopiedTextChars();

    [GeneratedRegex(@"^展开全文\s*·\s*(\d+)\s*字$")]
    private static partial Regex RxExpandFullChars();
}
