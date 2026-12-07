using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Yuyue.Reader;

/// <summary>A visual chapter segment along the 0–1 whole-book scrubber.</summary>
public sealed record ProgressSegment(
    int Id,
    string Title,
    double StartFraction,
    double EndFraction,
    double Weight)
{
    /// <summary>Fill ratio (0–1) of this segment for a given whole-book fraction.</summary>
    public double FillRatio(double fraction)
    {
        double span = EndFraction - StartFraction;
        if (span <= 0.00001) return fraction >= EndFraction ? 1.0 : 0.0;
        return Math.Clamp((fraction - StartFraction) / span, 0.0, 1.0);
    }
}

public enum ProgressJumpUnit
{
    Page,
    Percent,
}

public enum ProgressJumpErrorKind
{
    None,
    InvalidFormat,
    PageOutOfRange,
    PercentOutOfRange,
    ChapterOutOfRange,
}

public enum ProgressJumpResolutionKind
{
    Empty,
    Page,
    Percent,
    Chapter,
    Invalid,
}

public readonly record struct ProgressJumpResolution(
    ProgressJumpResolutionKind Kind,
    int Value,
    double Fraction,
    ProgressJumpErrorKind Error = ProgressJumpErrorKind.None,
    int Limit = 0)
{
    public bool IsValid =>
        Kind is ProgressJumpResolutionKind.Page or ProgressJumpResolutionKind.Percent or ProgressJumpResolutionKind.Chapter;
}

public enum ProgressReturnDirection
{
    Up,
    Down,
}

/// <summary>What the quiet reading footer / idle badge displays (shared across all four platforms).</summary>
public enum ReaderFooterMode
{
    BookPage,
    ChapterRemain,
    BookRemain,
}

public static class ReaderFooterModeHelper
{
    public static ReaderFooterMode Parse(string? raw) => raw switch
    {
        "chapterRemain" => ReaderFooterMode.ChapterRemain,
        "bookRemain" => ReaderFooterMode.BookRemain,
        _ => ReaderFooterMode.BookPage,
    };

    public static string ToKey(this ReaderFooterMode mode) => mode switch
    {
        ReaderFooterMode.ChapterRemain => "chapterRemain",
        ReaderFooterMode.BookRemain => "bookRemain",
        _ => "bookPage",
    };

    public static ReaderFooterMode Next(this ReaderFooterMode mode) => mode switch
    {
        ReaderFooterMode.BookPage => ReaderFooterMode.ChapterRemain,
        ReaderFooterMode.ChapterRemain => ReaderFooterMode.BookRemain,
        ReaderFooterMode.BookRemain => ReaderFooterMode.BookPage,
        _ => ReaderFooterMode.BookPage,
    };
}

/// <summary>
/// Pure, deterministic math for book-wide scrubbing, segmented tracks, and page/%/chapter jump parsing.
/// Mirrors Apple's ReaderProgressNav and Android's ReaderProgressNav 1:1.
/// </summary>
public static partial class ReaderProgressNavigation
{
    public const int MaxVisualSegments = 24;
    public const double FallbackUnitsPerPage = 450.0;

    public readonly record struct SectionSpan(uint Index, uint Units, uint Sentences, bool IsCounted);
    public readonly record struct ChapterSpan(int Id, string Title, double StartFraction, double EndFraction);

    [GeneratedRegex(
        @"^(?:第\s*(\d{1,5})\s*[章回节卷部篇集话]?|(\d{1,5})\s*[章回节卷部篇集话]|(?:ch|chapter)\.?\s*(\d{1,5}))$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ChapterJumpRegex();

    [GeneratedRegex(
        @"^(?:(第[〇零一二三四五六七八九十百千两\d]+[回章节卷部篇集])[\s　:：、.\-]*|((?:Chapter|Ch\.?|Part|Section)\s*\d{1,5})[\s　:：、.\-]+)(.+)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ChapterNumberPrefixRegex();

    /// <summary>Maps a 0–1 whole-book fraction to (section, sentence) using unit-weighted progression.</summary>
    public static (uint Section, int Sentence)? ResolvePosition(double rawFraction, IReadOnlyList<SectionSpan> sections)
    {
        if (sections.Count == 0) return null;

        var counted = new List<SectionSpan>(sections.Count);
        for (int i = 0; i < sections.Count; i++)
        {
            if (sections[i].IsCounted) counted.Add(sections[i]);
        }

        if (counted.Count == 0) return (sections[0].Index, 0);

        double f = Math.Clamp(rawFraction, 0.0, 1.0);
        double total = 0;
        for (int i = 0; i < counted.Count; i++) total += counted[i].Units;

        var firstCounted = counted[0];
        var lastCounted = counted[^1];

        if (total <= 0)
        {
            int idx = Math.Clamp((int)Math.Floor(f * counted.Count), 0, counted.Count - 1);
            return (counted[idx].Index, 0);
        }

        if (f <= 0) return (firstCounted.Index, 0);
        if (f >= 1) return (lastCounted.Index, Math.Max(0, (int)lastCounted.Sentences - 1));

        double targetUnits = f * total;
        double running = 0;
        for (int i = 0; i < counted.Count; i++)
        {
            var s = counted[i];
            double u = s.Units;
            if (targetUnits <= running + u || s.Index == lastCounted.Index)
            {
                double within = u > 0 ? Math.Clamp((targetUnits - running) / u, 0.0, 1.0) : 0.0;
                int count = (int)s.Sentences;
                int sent = count > 1 ? Math.Clamp((int)Math.Floor(within * count), 0, count - 1) : 0;
                return (s.Index, sent);
            }
            running += u;
        }

        return (lastCounted.Index, Math.Max(0, (int)lastCounted.Sentences - 1));
    }

    /// <summary>
    /// Builds visual segments for the segmented whole-book track.
    /// Keeps individual chapters when &lt;= 24; coalesces long books into balanced buckets.
    /// </summary>
    public static IReadOnlyList<ProgressSegment> BuildSegments(IReadOnlyList<ChapterSpan> chapters)
    {
        if (chapters.Count == 0)
        {
            return [new ProgressSegment(0, "", 0.0, 1.0, 1.0)];
        }

        if (chapters.Count <= MaxVisualSegments)
        {
            var list = new List<ProgressSegment>(chapters.Count);
            for (int i = 0; i < chapters.Count; i++)
            {
                var c = chapters[i];
                double start = Math.Clamp(c.StartFraction, 0.0, 1.0);
                double end = Math.Clamp(c.EndFraction, start, 1.0);
                double w = Math.Max(0.015, end - start);
                list.Add(new ProgressSegment(i, c.Title, start, end, w));
            }
            return list;
        }

        var result = new List<ProgressSegment>(MaxVisualSegments);
        int total = chapters.Count;
        for (int bucket = 0; bucket < MaxVisualSegments; bucket++)
        {
            int lo = (bucket * total) / MaxVisualSegments;
            int hi = Math.Max(lo + 1, ((bucket + 1) * total) / MaxVisualSegments);
            double start = Math.Clamp(chapters[lo].StartFraction, 0.0, 1.0);
            double end = Math.Clamp(chapters[Math.Min(total - 1, hi - 1)].EndFraction, start, 1.0);
            double w = Math.Max(0.015, end - start);
            result.Add(new ProgressSegment(bucket, chapters[lo].Title, start, end, w));
        }
        return result;
    }

    /// <summary>Normalizes full-width ASCII digits and percent/decimal symbols typed with CJK IMEs.</summary>
    public static string NormalizeQuery(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return string.Empty;
        var sb = new StringBuilder(raw.Length);
        foreach (char ch in raw)
        {
            if (ch is >= '\uFF10' and <= '\uFF19')
                sb.Append((char)(ch - '\uFF10' + '0'));
            else if (ch == '\uFF05')
                sb.Append('%');
            else if (ch is '\uFF0E' or '\u3002')
                sb.Append('.');
            else
                sb.Append(ch);
        }
        return sb.ToString().Trim();
    }

    /// <summary>Parses user jump input (e.g. 180, 45%, 第8章, ch 8) into a typed resolution.</summary>
    public static ProgressJumpResolution ParseJump(
        string? raw,
        ProgressJumpUnit unit,
        int totalPages,
        int chapterCount)
    {
        string s = NormalizeQuery(raw);
        if (s.Length == 0)
            return new ProgressJumpResolution(ProgressJumpResolutionKind.Empty, 0, 0);

        var chapterMatch = ChapterJumpRegex().Match(s);
        if (chapterMatch.Success)
        {
            string digits = chapterMatch.Groups[1].Success
                ? chapterMatch.Groups[1].Value
                : (chapterMatch.Groups[2].Success ? chapterMatch.Groups[2].Value : chapterMatch.Groups[3].Value);
            if (int.TryParse(digits, NumberStyles.Integer, CultureInfo.InvariantCulture, out int num))
            {
                if (chapterCount <= 0 || num < 1 || num > chapterCount)
                {
                    return new ProgressJumpResolution(
                        ProgressJumpResolutionKind.Invalid,
                        0,
                        0,
                        ProgressJumpErrorKind.ChapterOutOfRange,
                        Math.Max(0, chapterCount));
                }
                return new ProgressJumpResolution(ProgressJumpResolutionKind.Chapter, num - 1, 0);
            }
        }

        bool explicitPercent = s.Contains('%');
        if (explicitPercent || unit == ProgressJumpUnit.Percent)
        {
            string cleaned = s.Replace("%", "", StringComparison.Ordinal).Trim();
            if (double.TryParse(cleaned, NumberStyles.Float, CultureInfo.InvariantCulture, out double val)
                && double.IsFinite(val))
            {
                if (val < 0.0 || val > 100.0)
                {
                    return new ProgressJumpResolution(
                        ProgressJumpResolutionKind.Invalid,
                        0,
                        0,
                        ProgressJumpErrorKind.PercentOutOfRange,
                        100);
                }
                double clamped = Math.Clamp(val / 100.0, 0.0, 1.0);
                return new ProgressJumpResolution(ProgressJumpResolutionKind.Percent, (int)Math.Round(val), clamped);
            }
            return new ProgressJumpResolution(ProgressJumpResolutionKind.Invalid, 0, 0, ProgressJumpErrorKind.InvalidFormat);
        }

        bool allAsciiDigits = true;
        foreach (char c in s)
        {
            if (c is < '0' or > '9') { allAsciiDigits = false; break; }
        }
        if (allAsciiDigits && int.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out int page))
        {
            int maxP = Math.Max(1, totalPages);
            if (page < 1 || page > maxP)
            {
                return new ProgressJumpResolution(
                    ProgressJumpResolutionKind.Invalid,
                    0,
                    0,
                    ProgressJumpErrorKind.PageOutOfRange,
                    maxP);
            }
            double frac = maxP <= 1 ? 0.0 : Math.Clamp((double)(page - 1) / (maxP - 1), 0.0, 1.0);
            return new ProgressJumpResolution(ProgressJumpResolutionKind.Page, page, frac);
        }

        return new ProgressJumpResolution(ProgressJumpResolutionKind.Invalid, 0, 0, ProgressJumpErrorKind.InvalidFormat);
    }

    /// <summary>Estimated total book pages given unit total and current units-per-page estimate.</summary>
    public static int TotalEstimatedPages(double totalUnits, double? unitsPerPage)
    {
        if (totalUnits <= 0) return 1;
        double perPage = unitsPerPage is > 0 ? unitsPerPage.Value : FallbackUnitsPerPage;
        return Math.Max(1, (int)Math.Ceiling(totalUnits / perPage));
    }

    /// <summary>Estimated 1-based page number at a given 0–1 whole-book fraction.</summary>
    public static int EstimatedPage(double fraction, int totalPages)
    {
        int maxP = Math.Max(1, totalPages);
        double f = Math.Clamp(fraction, 0.0, 1.0);
        return Math.Clamp((int)Math.Round(f * (maxP - 1)) + 1, 1, maxP);
    }

    /// <summary>Direction from current reading position back to the saved return origin.</summary>
    public static ProgressReturnDirection ReturnDirection(double originFraction, double currentFraction) =>
        originFraction <= currentFraction ? ProgressReturnDirection.Up : ProgressReturnDirection.Down;

    /// <summary>Extracts a compact chapter number prefix like "第五回" or "Chapter 05" when present.</summary>
    public static string? ExtractChapterNumber(string? title)
    {
        if (string.IsNullOrWhiteSpace(title)) return null;
        var m = ChapterNumberPrefixRegex().Match(title.Trim());
        if (m.Success && !string.IsNullOrWhiteSpace(m.Groups[3].Value))
            return !string.IsNullOrEmpty(m.Groups[1].Value) ? m.Groups[1].Value : m.Groups[2].Value;
        return null;
    }

    /// <summary>
    /// Maps a 0–1 whole-book fraction to its exact X offset along a weighted segmented track
    /// so a Fluent thumb and return-origin marker stay aligned with filled chapter segments
    /// even when short front-matter chapters are clamped to minimum visual weight.
    /// </summary>
    public static double FractionToTrackPosition(
        double rawFraction,
        IReadOnlyList<ProgressSegment> segments,
        double trackWidth,
        double gap)
    {
        if (trackWidth <= 0) return 0.0;
        double f = Math.Clamp(rawFraction, 0.0, 1.0);
        if (segments.Count == 0) return f * trackWidth;

        double totalWeight = 0;
        for (int i = 0; i < segments.Count; i++) totalWeight += Math.Max(0.015, segments[i].Weight);
        if (totalWeight <= 0) return f * trackWidth;

        double effGap = segments.Count > 1 ? Math.Max(0.0, gap) : 0.0;
        double gapTotal = effGap * Math.Max(0, segments.Count - 1);
        double usable = Math.Max(0.0, trackWidth - gapTotal);
        if (usable <= 0) return f * trackWidth;

        double x = 0.0;
        for (int i = 0; i < segments.Count; i++)
        {
            double segW = usable * (Math.Max(0.015, segments[i].Weight) / totalWeight);
            if (i == segments.Count - 1 || f <= segments[i].EndFraction)
            {
                return Math.Clamp(x + segW * segments[i].FillRatio(f), 0.0, trackWidth);
            }
            x += segW + effGap;
        }
        return trackWidth;
    }

    /// <summary>
    /// Inverse of <see cref="FractionToTrackPosition"/>: maps a local X offset along a weighted
    /// segmented track back to the exact 0–1 whole-book fraction under the pointer.
    /// </summary>
    public static double TrackPositionToFraction(
        double localX,
        IReadOnlyList<ProgressSegment> segments,
        double trackWidth,
        double gap)
    {
        if (trackWidth <= 0) return 0.0;
        double clampedX = Math.Clamp(localX, 0.0, trackWidth);
        if (clampedX <= 0.0) return 0.0;
        if (clampedX >= trackWidth) return 1.0;
        if (segments.Count == 0) return clampedX / trackWidth;

        double totalWeight = 0;
        for (int i = 0; i < segments.Count; i++) totalWeight += Math.Max(0.015, segments[i].Weight);
        if (totalWeight <= 0) return clampedX / trackWidth;

        double effGap = segments.Count > 1 ? Math.Max(0.0, gap) : 0.0;
        double gapTotal = effGap * Math.Max(0, segments.Count - 1);
        double usable = Math.Max(0.0, trackWidth - gapTotal);
        if (usable <= 0) return clampedX / trackWidth;

        double x = 0.0;
        for (int i = 0; i < segments.Count; i++)
        {
            double segW = usable * (Math.Max(0.015, segments[i].Weight) / totalWeight);
            if (clampedX <= x + segW || i == segments.Count - 1)
            {
                double ratio = segW > 0.001 ? Math.Clamp((clampedX - x) / segW, 0.0, 1.0) : 0.0;
                return Math.Clamp(
                    segments[i].StartFraction + ratio * (segments[i].EndFraction - segments[i].StartFraction),
                    0.0,
                    1.0);
            }
            if (clampedX < x + segW + effGap)
            {
                return Math.Clamp(segments[i].EndFraction, 0.0, 1.0);
            }
            x += segW + effGap;
        }
        return 1.0;
    }
}
