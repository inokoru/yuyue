using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Yuyue.Core;

namespace Yuyue.Reader;

public enum MediaReaderKind
{
    Audiobook,
    Podcast,
}

public enum MediaDetachDirection
{
    Above,
    Below,
}

/// <summary>
/// One timestamped spoken sentence produced by live chapter transcription or paired e-book alignment.
/// JSON property names match Apple's <c>AudiobookTranscriptLine</c> disk cache (<c>live_transcript_v2_ch{N}.json</c>).
/// </summary>
public sealed record AudiobookTranscriptLine(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("startSec")] double StartSec,
    [property: JsonPropertyName("endSec")] double EndSec,
    [property: JsonPropertyName("text")] string Text);

/// <summary>
/// One time-aligned spoken sentence rendered inside <c>reader/dist/reader.js</c> as <c>&lt;span class="s" data-s="index"&gt;</c>.
/// </summary>
public sealed record MediaReaderLine(
    int Index,
    string Id,
    double StartSec,
    double EndSec,
    string Text,
    string? Speaker = null,
    int? SpeakerSlot = null,
    string? SpeakerRole = null,
    string? SectionTitle = null,
    bool ParagraphBreakBefore = false,
    string? AdNoticeBefore = null,
    bool MarkFillers = false,
    string? TranslationText = null,
    string? CoachNote = null,
    string? BookRefTitle = null);

/// <summary>
/// Complete section/episode document served into <c>MediaReaderWebViewHost</c>.
/// Changing <see cref="DocKey"/> loads a fresh page; keeping <see cref="DocKey"/> while updating
/// <see cref="Lines"/> patches <c>#yy-content</c> in-place without flashing or resetting scroll.
/// </summary>
public sealed record MediaReaderDocument(
    string DocKey,
    MediaReaderKind Kind,
    uint Section,
    string Lang,
    string Kicker,
    string Title,
    string Subtitle,
    bool IsSoloPodcast,
    IReadOnlyList<MediaReaderLine> Lines,
    string? ShowMonogram = null,
    string? ChapterNumber = null,
    IReadOnlyList<string>? MetaBadges = null)
{
    public bool IsEmpty => Lines.Count == 0;
}

/// <summary>
/// Unified audio-bound highlight rendered via <c>yy.setMarks(...)</c> and shown in the Notes/Bookmarks pane.
/// </summary>
public sealed record MediaReaderMark(
    string Id,
    uint Section,
    TextPoint Start,
    TextPoint End,
    string Text,
    MarkStyle Style,
    string? Note,
    double? StartSec,
    double? EndSec,
    long CreatedAt)
{
    public Mark ToCoreMark() =>
        new(Id, Section, Start, End, Text, Style, Note, CreatedAt, Heard: true);
}

public sealed record MediaReaderSearchHit(
    string Id,
    int LineIndex,
    int Nth,
    double StartSec,
    string Snippet,
    string Matched);

/// <summary>
/// Pure C# HTML builder, search, Markdown export, scroll-detach math, and standalone mark JSON codec
/// matching Apple's <c>MediaReaderHTMLBuilder</c> contract 1:1.
/// Zero WinUI UI dependencies so <c>Yuyue.Tests</c> can unit-test every method directly.
/// </summary>
public static class MediaReaderHTMLBuilder
{
    public const string Csp =
        "default-src 'none'; script-src 'self' https://yuyue.test; style-src 'self' 'unsafe-inline' https://yuyue.test; img-src 'self' data: https://yuyue.test; font-src 'self' data: https://yuyue.test; media-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'";

    private static readonly Regex[] FillerPatterns =
    [
        new("(呃[，,、]?)", RegexOptions.Compiled | RegexOptions.CultureInvariant),
        new("(嗯[，,、]?)", RegexOptions.Compiled | RegexOptions.CultureInvariant),
        new("(那个[，,、])", RegexOptions.Compiled | RegexOptions.CultureInvariant),
        new("(就是说[，,、]?)", RegexOptions.Compiled | RegexOptions.CultureInvariant),
        new("(怎么说呢[，,、]?)", RegexOptions.Compiled | RegexOptions.CultureInvariant),
        new(@"(\b(?:um|uh|you know|like),?\s+)", RegexOptions.Compiled | RegexOptions.IgnoreCase | RegexOptions.CultureInvariant),
    ];

    private static readonly JsonSerializerOptions MarksJsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = false,
    };

    private sealed class StoredMediaMarkDto
    {
        public string Id { get; set; } = "";
        public uint Section { get; set; }
        public uint StartSentence { get; set; }
        public uint StartOffset { get; set; }
        public uint EndSentence { get; set; }
        public uint EndOffset { get; set; }
        public string Text { get; set; } = "";
        public string Style { get; set; } = "yellow";
        public string? Note { get; set; }
        public double? StartSec { get; set; }
        public double? EndSec { get; set; }
        public long CreatedAt { get; set; }
    }

    public static string EscapeHtml(string? text)
    {
        if (string.IsNullOrEmpty(text)) return string.Empty;
        var sb = new StringBuilder(text.Length + 8);
        foreach (char ch in text)
        {
            switch (ch)
            {
                case '&': sb.Append("&amp;"); break;
                case '<': sb.Append("&lt;"); break;
                case '>': sb.Append("&gt;"); break;
                case '"': sb.Append("&quot;"); break;
                case '\'': sb.Append("&#39;"); break;
                default: sb.Append(ch); break;
            }
        }
        return sb.ToString();
    }

    public static string FormatClock(double sec)
    {
        if (double.IsNaN(sec) || double.IsInfinity(sec) || sec <= 0.0)
            return "00:00";
        int total = Math.Max(0, (int)Math.Floor(sec));
        int h = total / 3600;
        int m = (total % 3600) / 60;
        int s = total % 60;
        return h > 0
            ? string.Create(CultureInfo.InvariantCulture, $"{h}:{m:D2}:{s:D2}")
            : string.Create(CultureInfo.InvariantCulture, $"{m:D2}:{s:D2}");
    }

    public static string KindCssName(MediaReaderKind kind) =>
        kind == MediaReaderKind.Podcast ? "podcast" : "audiobook";

    public static string MarkStyleToCss(MarkStyle style) => style switch
    {
        MarkStyle.Blue => "blue",
        MarkStyle.Pink => "pink",
        MarkStyle.Wave => "wave",
        MarkStyle.Underline => "underline",
        MarkStyle.Dotted => "dotted",
        _ => "yellow",
    };

    public static MarkStyle ParseMarkStyle(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "blue" => MarkStyle.Blue,
        "pink" => MarkStyle.Pink,
        "wave" => MarkStyle.Wave,
        "underline" => MarkStyle.Underline,
        "dotted" => MarkStyle.Dotted,
        _ => MarkStyle.Yellow,
    };

    /// <summary>
    /// Groups flat audiobook lines into natural editorial paragraphs (~3-4 sentences or ~130 CJK chars)
    /// so raw ASR and aligned lines read like a real typeset book rather than ragged one-line fragments.
    /// </summary>
    public static List<MediaReaderLine> BuildAudiobookLines(
        IReadOnlyList<AudiobookTranscriptLine> raw,
        int forceParagraphEvery = 3)
    {
        int step = Math.Max(1, forceParagraphEvery);
        var result = new List<MediaReaderLine>(raw.Count);
        int paraSentences = 0;
        int paraChars = 0;
        double? prevEnd = null;

        for (int idx = 0; idx < raw.Count; idx++)
        {
            var line = raw[idx];
            string trimmed = (line.Text ?? "").Trim();
            double gap = prevEnd.HasValue ? line.StartSec - prevEnd.Value : 0.0;
            bool breakBefore = idx == 0
                || gap >= 1.35
                || (paraSentences >= step && paraChars >= 95)
                || paraChars >= 165;

            if (breakBefore)
            {
                paraSentences = 0;
                paraChars = 0;
            }

            result.Add(new MediaReaderLine(
                Index: idx,
                Id: line.Id,
                StartSec: line.StartSec,
                EndSec: line.EndSec,
                Text: trimmed.Length == 0 ? (line.Text ?? "") : trimmed,
                ParagraphBreakBefore: breakBefore));

            paraSentences++;
            paraChars += trimmed.Length;
            prevEnd = line.EndSec;
        }
        return result;
    }

    /// <summary>
    /// Wraps common spoken verbal fillers in <c>&lt;span class="yy-filler"&gt;...&lt;/span&gt;</c>
    /// for Podcast "去口水顺读" mode while keeping exact character offsets intact when the toggle is off.
    /// </summary>
    public static string RenderSentenceInnerHtml(string raw, bool markFillers)
    {
        string escaped = EscapeHtml(raw);
        if (!markFillers || string.IsNullOrEmpty(escaped)) return escaped;

        string result = escaped;
        for (int i = 0; i < FillerPatterns.Length; i++)
        {
            result = FillerPatterns[i].Replace(result, "<span class=\"yy-filler\">$1</span>");
        }
        return result;
    }

    public static string BuildBodyInnerHtml(MediaReaderDocument doc)
    {
        var html = new StringBuilder(Math.Max(1024, doc.Lines.Count * 120));

        if (doc.Kind == MediaReaderKind.Podcast)
        {
            html.Append("<header class=\"yy-media-head\">");
            string badgeSource = !string.IsNullOrEmpty(doc.ShowMonogram)
                ? doc.ShowMonogram
                : (doc.Kicker.Split('·', 2)[0].Trim());
            bool isCjkBadge = ContainsCjk(badgeSource);
            string shortBadge = TakeRunes(badgeSource, isCjkBadge ? 2 : 10);
            html.Append("<div class=\"yy-pod-head-row\">");
            if (!string.IsNullOrEmpty(shortBadge))
            {
                string badgeClass = isCjkBadge ? "yy-pod-emblem-t is-cjk" : "yy-pod-emblem-t";
                html.Append("<div class=\"yy-pod-emblem\" aria-hidden=\"true\"><span class=\"yy-pod-emblem-k\">POD</span><span class=\"")
                    .Append(badgeClass)
                    .Append("\">")
                    .Append(EscapeHtml(shortBadge))
                    .Append("</span></div>");
            }
            html.Append("<div class=\"yy-pod-head-meta\">");
            if (!string.IsNullOrEmpty(doc.Title))
                html.Append("<h1 class=\"yy-media-title\">").Append(EscapeHtml(doc.Title)).Append("</h1>");
            if (!string.IsNullOrEmpty(doc.Kicker))
                html.Append("<p class=\"yy-media-kicker\">").Append(EscapeHtml(doc.Kicker)).Append("</p>");
            if (!string.IsNullOrEmpty(doc.Subtitle))
                html.Append("<p class=\"yy-media-sub\">").Append(EscapeHtml(doc.Subtitle)).Append("</p>");
            html.Append("</div></div></header>");
        }
        else
        {
            html.Append("<header class=\"yy-media-head yy-ab-head\">");
            if (!string.IsNullOrEmpty(doc.ChapterNumber))
                html.Append("<span class=\"yy-ab-num\">").Append(EscapeHtml(doc.ChapterNumber)).Append("</span>");
            if (!string.IsNullOrEmpty(doc.Title))
                html.Append("<h1 class=\"yy-media-title\">").Append(EscapeHtml(doc.Title)).Append("</h1>");
            if (!string.IsNullOrEmpty(doc.Kicker))
                html.Append("<span class=\"yy-ab-credit\">").Append(EscapeHtml(doc.Kicker)).Append("</span>");
            if (!string.IsNullOrEmpty(doc.Subtitle))
                html.Append("<p class=\"yy-media-sub\" style=\"flex-basis:100%\">").Append(EscapeHtml(doc.Subtitle)).Append("</p>");
            html.Append("</header>");
        }

        if (doc.Lines.Count == 0)
            return html.ToString();

        if (doc.Kind == MediaReaderKind.Audiobook)
        {
            html.Append("<div class=\"yy-ab-prose\">\n");
            bool inPara = false;
            for (int i = 0; i < doc.Lines.Count; i++)
            {
                var line = doc.Lines[i];
                if (line.ParagraphBreakBefore || !inPara)
                {
                    if (inPara) html.Append("</p>\n");
                    html.Append("<p class=\"yy-media-block\"><span class=\"yy-ab-breath\" aria-hidden=\"true\"><i></i><i></i><i></i></span>");
                    inPara = true;
                }
                string inner = RenderSentenceInnerHtml(line.Text, markFillers: false);
                html.Append("<span class=\"s\" data-s=\"")
                    .Append(line.Index.ToString(CultureInfo.InvariantCulture))
                    .Append("\">")
                    .Append(inner)
                    .Append("</span>");
            }
            if (inPara) html.Append("</p>\n");
            html.Append("</div>\n");
            return html.ToString();
        }

        // Podcast body
        static void AppendPodcastTurnExtras(
            StringBuilder sb,
            List<string> bookRefs,
            List<string> translations,
            List<string> coachNotes)
        {
            if (bookRefs.Count > 0)
            {
                sb.Append("<div class=\"yy-pod-bookref-row\">");
                foreach (string title in bookRefs)
                {
                    sb.Append("<span class=\"yy-pod-bookref\">《").Append(EscapeHtml(title)).Append("》</span>");
                }
                sb.Append("</div>");
            }
            if (translations.Count > 0 || coachNotes.Count > 0)
            {
                sb.Append("<div class=\"yy-pod-coach-card\">");
                if (translations.Count > 0)
                    sb.Append("<div>").Append(EscapeHtml(string.Join(" ", translations))).Append("</div>");
                if (coachNotes.Count > 0)
                    sb.Append("<div class=\"yy-pod-coach-note\">").Append(EscapeHtml(string.Join(" · ", coachNotes))).Append("</div>");
                sb.Append("</div>");
            }
        }

        if (doc.IsSoloPodcast)
        {
            bool inBlock = false;
            var blockBooks = new List<string>();
            var blockTrans = new List<string>();
            var blockCoach = new List<string>();

            void CloseSoloBlock()
            {
                if (!inBlock) return;
                html.Append("</p>");
                AppendPodcastTurnExtras(html, blockBooks, blockTrans, blockCoach);
                html.Append("</div>\n");
                inBlock = false;
                blockBooks.Clear();
                blockTrans.Clear();
                blockCoach.Clear();
            }

            for (int i = 0; i < doc.Lines.Count; i++)
            {
                var line = doc.Lines[i];
                if (!string.IsNullOrEmpty(line.AdNoticeBefore))
                {
                    CloseSoloBlock();
                    html.Append("<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">")
                        .Append(EscapeHtml(line.AdNoticeBefore))
                        .Append("</span></div>\n");
                }
                bool startNew = i == 0 || line.ParagraphBreakBefore || !string.IsNullOrEmpty(line.SectionTitle);
                if (startNew)
                {
                    CloseSoloBlock();
                    html.Append("<div class=\"yy-media-block yy-pod-solo\">")
                        .Append("<div class=\"yy-pod-speaker-row\">")
                        .Append("<span class=\"yy-pod-solo-dot\" aria-hidden=\"true\"></span>")
                        .Append("<span class=\"yy-pod-time\">").Append(FormatClock(line.StartSec)).Append("</span>");
                    if (!string.IsNullOrEmpty(line.SectionTitle))
                        html.Append("<span class=\"yy-pod-speaker-role\">").Append(EscapeHtml(line.SectionTitle)).Append("</span>");
                    html.Append("<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>")
                        .Append("</div><p class=\"yy-pod-body\">");
                    inBlock = true;
                }
                string inner = RenderSentenceInnerHtml(line.Text, line.MarkFillers);
                if (inBlock && !startNew && i > 0 && NeedsSpaceBetween(doc.Lines[i - 1].Text, line.Text))
                    html.Append(' ');
                html.Append("<span class=\"s\" data-s=\"")
                    .Append(line.Index.ToString(CultureInfo.InvariantCulture))
                    .Append("\">")
                    .Append(inner)
                    .Append("</span>");
                if (!string.IsNullOrEmpty(line.BookRefTitle) && !blockBooks.Contains(line.BookRefTitle, StringComparer.Ordinal))
                    blockBooks.Add(line.BookRefTitle);
                if (!string.IsNullOrEmpty(line.TranslationText))
                    blockTrans.Add(line.TranslationText);
                if (!string.IsNullOrEmpty(line.CoachNote))
                    blockCoach.Add(line.CoachNote);
            }
            CloseSoloBlock();
        }
        else
        {
            bool inTurn = false;
            string? currentSpeaker = null;
            var turnBooks = new List<string>();
            var turnTrans = new List<string>();
            var turnCoach = new List<string>();

            void CloseTurn()
            {
                if (!inTurn) return;
                html.Append("</p>");
                AppendPodcastTurnExtras(html, turnBooks, turnTrans, turnCoach);
                html.Append("</div>\n");
                inTurn = false;
                currentSpeaker = null;
                turnBooks.Clear();
                turnTrans.Clear();
                turnCoach.Clear();
            }

            for (int i = 0; i < doc.Lines.Count; i++)
            {
                var line = doc.Lines[i];
                if (!string.IsNullOrEmpty(line.AdNoticeBefore))
                {
                    CloseTurn();
                    html.Append("<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">")
                        .Append(EscapeHtml(line.AdNoticeBefore))
                        .Append("</span></div>\n");
                }
                string speaker = line.Speaker ?? "";
                bool startNew = !inTurn || !string.Equals(speaker, currentSpeaker, StringComparison.Ordinal) || line.ParagraphBreakBefore;
                if (startNew)
                {
                    CloseTurn();
                    int slot = Math.Abs(line.SpeakerSlot ?? 0) % 4;
                    html.Append("<div class=\"yy-media-block yy-pod-turn\" data-speaker-slot=\"")
                        .Append(slot.ToString(CultureInfo.InvariantCulture))
                        .Append("\"><div class=\"yy-pod-speaker-row\">");
                    if (!string.IsNullOrEmpty(speaker))
                        html.Append("<span class=\"yy-pod-speaker-pill\">").Append(EscapeHtml(speaker)).Append("</span>");
                    if (!string.IsNullOrEmpty(line.SpeakerRole))
                        html.Append("<span class=\"yy-pod-speaker-role\">").Append(EscapeHtml(line.SpeakerRole)).Append("</span>");
                    html.Append("<span class=\"yy-pod-time\">").Append(FormatClock(line.StartSec)).Append("</span>")
                        .Append("<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>")
                        .Append("</div><p class=\"yy-pod-body\">");
                    inTurn = true;
                    currentSpeaker = speaker;
                }
                string inner = RenderSentenceInnerHtml(line.Text, line.MarkFillers);
                if (!startNew && i > 0 && NeedsSpaceBetween(doc.Lines[i - 1].Text, line.Text))
                    html.Append(' ');
                html.Append("<span class=\"s\" data-s=\"")
                    .Append(line.Index.ToString(CultureInfo.InvariantCulture))
                    .Append("\">")
                    .Append(inner)
                    .Append("</span>");
                if (!string.IsNullOrEmpty(line.BookRefTitle) && !turnBooks.Contains(line.BookRefTitle, StringComparer.Ordinal))
                    turnBooks.Add(line.BookRefTitle);
                if (!string.IsNullOrEmpty(line.TranslationText))
                    turnTrans.Add(line.TranslationText);
                if (!string.IsNullOrEmpty(line.CoachNote))
                    turnCoach.Add(line.CoachNote);
            }
            CloseTurn();
        }

        return html.ToString();
    }

    public static string BuildFullDocument(
        MediaReaderDocument doc,
        string paperId = "kami",
        double fontSizePx = 18.0,
        double topInset = 24.0,
        double bottomInset = 96.0,
        double sideMargin = 48.0,
        string? readHighlightCss = null,
        bool einkOn = false,
        bool einkGray = true,
        bool hasCustomFont = false,
        string? installedFontsCss = null,
        string? customPaperStyle = null,
        string? customTexture = null,
        string? bgImageUrl = null,
        string? bgImageMode = null,
        double? bgImageOpacity = null,
        bool audioFocus = false,
        bool cleanFillers = false,
        bool blindBlur = false)
    {
        string effectivePaper = einkOn ? "eink" : (string.IsNullOrWhiteSpace(paperId) ? "kami" : paperId.Trim());
        string kindAttr = KindCssName(doc.Kind);
        var htmlAttrs = new StringBuilder();
        htmlAttrs.Append("lang=\"").Append(EscapeHtml(string.IsNullOrWhiteSpace(doc.Lang) ? "zh-CN" : doc.Lang)).Append('"');
        htmlAttrs.Append(" data-yy-paper=\"").Append(EscapeHtml(effectivePaper)).Append('"');
        htmlAttrs.Append(" data-yy-mode=\"scrolled\" data-yy-paging=\"native\" data-yy-justify=\"auto\" data-yy-indent=\"auto\" data-yy-compress=\"1\" data-yy-motion=\"full\"");
        htmlAttrs.Append(" data-yy-kind=\"").Append(kindAttr).Append('"');

        if (hasCustomFont)
            htmlAttrs.Append(" data-yy-font=\"1\"");
        if (!string.IsNullOrWhiteSpace(readHighlightCss) && !string.Equals(readHighlightCss, "text", StringComparison.OrdinalIgnoreCase))
            htmlAttrs.Append(" data-yy-ink-style=\"").Append(EscapeHtml(readHighlightCss)).Append('"');
        if (einkOn)
            htmlAttrs.Append(" data-yy-eink=\"1\" data-yy-eink-gray=\"").Append(einkGray ? "1" : "0").Append('"');
        if (audioFocus)
            htmlAttrs.Append(" data-yy-audio-focus=\"1\"");
        if (cleanFillers)
            htmlAttrs.Append(" data-yy-clean-fillers=\"1\"");
        if (blindBlur)
            htmlAttrs.Append(" data-yy-blind=\"1\"");
        if (!einkOn && !string.IsNullOrWhiteSpace(customTexture))
            htmlAttrs.Append(" data-yy-texture=\"").Append(EscapeHtml(customTexture)).Append('"');
        if (!einkOn && !string.IsNullOrWhiteSpace(bgImageUrl))
        {
            string mode = string.IsNullOrWhiteSpace(bgImageMode) ? "cover" : bgImageMode.Trim();
            htmlAttrs.Append(" data-yy-bg-img=\"1\" data-yy-bg-mode=\"").Append(EscapeHtml(mode)).Append('"');
        }

        int fs = Math.Clamp((int)Math.Round(fontSizePx), 12, 38);
        int marginPx = Math.Max(20, (int)Math.Round(sideMargin));
        int topPx = Math.Max(0, (int)Math.Round(topInset));
        int bottomPx = Math.Max(0, (int)Math.Round(bottomInset));

        var style = new StringBuilder();
        style.Append(string.Create(CultureInfo.InvariantCulture,
            $"--yy-fs:{fs}px;--yy-margin:{marginPx}px;--yy-top:{topPx}px;--yy-bottom:{bottomPx}px;--yy-cols:1"));
        if (!einkOn && !string.IsNullOrWhiteSpace(customPaperStyle))
            style.Append(';').Append(customPaperStyle);
        if (!einkOn && !string.IsNullOrWhiteSpace(bgImageUrl))
        {
            style.Append(";--yy-p-bg-img:url(").Append(bgImageUrl).Append(')');
            if (bgImageOpacity is double op && double.IsFinite(op))
            {
                double clamped = Math.Round(Math.Clamp(op, 0.05, 1.0) * 100.0) / 100.0;
                style.Append(";--yy-p-bg-alpha:").Append(clamped.ToString("0.##", CultureInfo.InvariantCulture));
            }
        }
        htmlAttrs.Append(" style=\"").Append(style).Append('"');

        string fontStyleTag = string.IsNullOrWhiteSpace(installedFontsCss)
            ? ""
            : $"\n<style id=\"yy-fonts\">{installedFontsCss}</style>";
        string body = BuildBodyInnerHtml(doc);

        return $"<!DOCTYPE html>\n" +
               $"<html {htmlAttrs}>\n" +
               "<head>\n" +
               "<meta charset=\"utf-8\">\n" +
               $"<meta http-equiv=\"Content-Security-Policy\" content=\"{Csp}\">\n" +
               "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">\n" +
               $"<link rel=\"stylesheet\" href=\"/app/reader.css\">{fontStyleTag}\n" +
               "</head>\n" +
               "<body>\n" +
               "<yy-bg></yy-bg>\n" +
               $"<main id=\"yy-content\" class=\"yy-section\" data-section=\"{doc.Section.ToString(CultureInfo.InvariantCulture)}\" data-kind=\"{kindAttr}\">{body}</main>\n" +
               "<script src=\"/app/reader.js\"></script>\n" +
               "</body>\n" +
               "</html>";
    }

    public static List<MediaReaderSearchHit> FindSearchHits(IReadOnlyList<MediaReaderLine> lines, string? query)
    {
        var hits = new List<MediaReaderSearchHit>();
        string q = (query ?? "").Trim();
        if (q.Length == 0 || lines.Count == 0) return hits;

        for (int i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            string text = line.Text ?? "";
            if (text.Length == 0) continue;

            int searchFrom = 0;
            int nth = 0;
            while (searchFrom < text.Length)
            {
                int found = text.IndexOf(q, searchFrom, StringComparison.OrdinalIgnoreCase);
                if (found < 0) break;
                hits.Add(new MediaReaderSearchHit(
                    Id: $"{line.Index}-{nth}",
                    LineIndex: line.Index,
                    Nth: nth,
                    StartSec: line.StartSec,
                    Snippet: text,
                    Matched: text.Substring(found, q.Length)));
                nth++;
                searchFrom = found + q.Length;
            }
        }
        return hits;
    }

    public static string FormatNotesMarkdown(string title, string? subtitle, IReadOnlyList<MediaReaderMark> marks)
    {
        var lines = new List<string>(marks.Count * 4 + 4)
        {
            $"# {title}",
        };
        if (!string.IsNullOrWhiteSpace(subtitle))
            lines.Add($"_{subtitle.Trim()}_");
        lines.Add("");

        foreach (var m in marks)
        {
            string clock = m.StartSec is double sec ? $"[{FormatClock(sec)}] " : "";
            lines.Add($"> {clock}{m.Text}");
            if (!string.IsNullOrWhiteSpace(m.Note))
            {
                lines.Add("");
                lines.Add(m.Note.Trim());
            }
            lines.Add("");
        }

        return string.Join("\n", lines);
    }

    public static string SerializeMarksJson(IReadOnlyList<MediaReaderMark> marks)
    {
        var dtos = new List<StoredMediaMarkDto>(marks.Count);
        foreach (var m in marks)
        {
            dtos.Add(new StoredMediaMarkDto
            {
                Id = m.Id,
                Section = m.Section,
                StartSentence = m.Start.Sentence,
                StartOffset = m.Start.Offset,
                EndSentence = m.End.Sentence,
                EndOffset = m.End.Offset,
                Text = m.Text,
                Style = MarkStyleToCss(m.Style),
                Note = m.Note,
                StartSec = m.StartSec,
                EndSec = m.EndSec,
                CreatedAt = m.CreatedAt,
            });
        }
        return JsonSerializer.Serialize(dtos, MarksJsonOptions);
    }

    public static List<MediaReaderMark> DeserializeMarksJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            var dtos = JsonSerializer.Deserialize<List<StoredMediaMarkDto>>(json, MarksJsonOptions);
            if (dtos is null || dtos.Count == 0) return [];
            var result = new List<MediaReaderMark>(dtos.Count);
            foreach (var d in dtos)
            {
                if (string.IsNullOrWhiteSpace(d.Id)) continue;
                result.Add(new MediaReaderMark(
                    Id: d.Id,
                    Section: d.Section,
                    Start: new TextPoint(d.StartSentence, d.StartOffset),
                    End: new TextPoint(d.EndSentence, d.EndOffset),
                    Text: d.Text ?? "",
                    Style: ParseMarkStyle(d.Style),
                    Note: string.IsNullOrWhiteSpace(d.Note) ? null : d.Note,
                    StartSec: d.StartSec,
                    EndSec: d.EndSec,
                    CreatedAt: d.CreatedAt));
            }
            return result;
        }
        catch
        {
            return [];
        }
    }

    public static bool LooksMostlyChinese(string? text)
    {
        if (string.IsNullOrEmpty(text)) return false;
        int cjk = 0;
        int letters = 0;
        foreach (char ch in text)
        {
            if (ch is >= '\u4E00' and <= '\u9FFF') cjk++;
            else if (char.IsLetter(ch)) letters++;
        }
        return cjk >= Math.Max(2, letters);
    }

    /// <summary>
    /// Computes smart scroll-detach state: detaches when the user scrolls >= 12 sentences away from the active voice,
    /// and re-attaches smoothly when within 4 sentences.
    /// </summary>
    public static bool ShouldDetachScroll(
        int visibleSentence,
        int activeIndex,
        bool currentlyDetached,
        out MediaDetachDirection direction)
    {
        int delta = visibleSentence - activeIndex;
        direction = delta > 0 ? MediaDetachDirection.Above : MediaDetachDirection.Below;
        if (Math.Abs(delta) >= 12) return true;
        if (Math.Abs(delta) <= 4) return false;
        return currentlyDetached;
    }

    /// <summary>
    /// Computes balanced side margin matching Apple's <c>MediaReaderController.computeSideMargin</c>.
    /// Audiobook preserves >= 44px gutter for its left resonance thread + breath hairs;
    /// Podcast keeps a calm focused measure (500 / 596 / 740 px) responding to <c>bodyWidth</c>.
    /// </summary>
    public static double ComputeSideMargin(double viewportWidth, double fontSize, double bodyWidth, MediaReaderKind kind)
    {
        double w = Math.Max(320.0, viewportWidth);
        double norm = Math.Clamp(bodyWidth, 0.0, 1.0);
        double baseMeasure = kind == MediaReaderKind.Podcast
            ? (norm >= 0.75 ? 740.0 : (norm <= 0.25 ? 500.0 : 596.0))
            : (norm >= 0.75 ? 780.0 : (norm <= 0.25 ? 520.0 : Math.Clamp(fontSize * 34.0, 560.0, 680.0)));
        double margin = Math.Round(Math.Max(24.0, (w - baseMeasure) / 2.0));
        if (w >= 560.0)
            margin = Math.Max(44.0, margin);
        return Math.Clamp(margin, 20.0, Math.Round(w * 0.35));
    }

    /// <summary>
    /// Detects whether an existing saved podcast clip already captures the same sentence/moment
    /// so repeated clicks on Clip/Highlight never produce duplicate entries in 「原声书摘」.
    /// </summary>
    public static bool IsDuplicatePodcastClip(
        double existingT0,
        double existingT1,
        string? existingQuote,
        double newT0,
        double newT1,
        string? newQuote)
    {
        if (Math.Abs(existingT0 - newT0) <= 1.0 && Math.Abs(existingT1 - newT1) <= 1.5)
            return true;
        string a = (existingQuote ?? "").Trim();
        string b = (newQuote ?? "").Trim();
        if (a.Length > 0 && b.Length > 0
            && Math.Abs(existingT0 - newT0) <= 2.5
            && string.Equals(a, b, StringComparison.Ordinal))
            return true;
        return false;
    }

    private static bool NeedsSpaceBetween(string? a, string? b)
    {
        if (string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b)) return false;
        char last = a[^1];
        char first = b[0];
        return last <= 0x7F && first <= 0x7F && !char.IsWhiteSpace(last) && !char.IsWhiteSpace(first);
    }

    private static bool ContainsCjk(string text)
    {
        foreach (char ch in text)
        {
            if (ch is >= '\u4E00' and <= '\u9FFF') return true;
        }
        return false;
    }

    private static string TakeRunes(string text, int maxRunes)
    {
        if (string.IsNullOrEmpty(text) || maxRunes <= 0) return string.Empty;
        var sb = new StringBuilder();
        int count = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            if (count >= maxRunes) break;
            sb.Append(rune.ToString());
            count++;
        }
        return sb.ToString();
    }
}
