using System.Text.RegularExpressions;

namespace Yuyue.Core;

/// <summary>
/// Pure text normalization helpers for per-chapter AI summaries on Windows.
/// Strips accidental markdown code fences and leading label prefixes while preserving
/// structured multiline output ("lead sentence + numbered key points").
/// </summary>
public static class ChapterSummaryFormat
{
    private static readonly Regex CodeFenceStartRx = new(@"^```[a-zA-Z]*\s*", RegexOptions.Compiled);
    private static readonly Regex CodeFenceEndRx = new(@"\s*```$", RegexOptions.Compiled);
    private static readonly Regex LeadPrefixRx = new(
        @"^(?:本章摘要|章节摘要|章節摘要|一句话总结|一句話總結|核心摘要|摘要|Chapter Summary|One-sentence summary|Summary|Overview)\s*[:：]\s*",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    public static string CleanOutput(string raw)
    {
        var (visible, _) = CompanionClient.FormatStreamingPreview(raw ?? "");
        string text = string.IsNullOrEmpty(visible) ? (raw ?? "").Trim() : visible;
        text = CodeFenceStartRx.Replace(text, "");
        text = CodeFenceEndRx.Replace(text, "");
        text = LeadPrefixRx.Replace(text, "");
        return text.Trim();
    }

    public static string PreviewLine(string summary)
    {
        string cleaned = CleanOutput(summary);
        foreach (string line in cleaned.Replace("\r\n", "\n").Split('\n'))
        {
            string trimmed = line.Trim();
            if (trimmed.Length > 0)
                return trimmed.Replace("**", "");
        }
        return cleaned.Replace("**", "");
    }
}
