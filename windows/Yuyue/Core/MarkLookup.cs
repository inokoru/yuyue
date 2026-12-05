namespace Yuyue.Core;

/// <summary>
/// Pure-logic hit-testing and overlap helpers for matching reader points and text selections
/// against existing highlights (<see cref="Mark"/>), shared by the Windows reader UI and unit tests.
/// </summary>
public static class MarkLookup
{
    public readonly record struct SelectionMatch(Mark? ExactOrContained, Mark? Overlapping);

    public static int ComparePoints(TextPoint a, TextPoint b)
    {
        int sentenceCmp = a.Sentence.CompareTo(b.Sentence);
        return sentenceCmp != 0 ? sentenceCmp : a.Offset.CompareTo(b.Offset);
    }

    public static (TextPoint Start, TextPoint End) NormalizeRange(TextPoint a, TextPoint b) =>
        ComparePoints(a, b) <= 0 ? (a, b) : (b, a);

    public static bool RangesOverlap(TextPoint aStart, TextPoint aEnd, TextPoint bStart, TextPoint bEnd)
    {
        var (a0, a1) = NormalizeRange(aStart, aEnd);
        var (b0, b1) = NormalizeRange(bStart, bEnd);
        bool aCollapsed = ComparePoints(a0, a1) == 0;
        bool bCollapsed = ComparePoints(b0, b1) == 0;
        if (aCollapsed && bCollapsed)
            return ComparePoints(a0, b0) == 0;
        if (aCollapsed)
            return ComparePoints(b0, a0) <= 0 && ComparePoints(a0, b1) <= 0;
        if (bCollapsed)
            return ComparePoints(a0, b0) <= 0 && ComparePoints(b0, a1) <= 0;
        return ComparePoints(a0, b1) < 0 && ComparePoints(b0, a1) < 0;
    }

    /// <summary>
    /// Finds the newest mark on <paramref name="section"/> containing <paramref name="sentence"/>
    /// (and optional character <paramref name="offset"/>). Prefers strict interior matches and
    /// falls back to end-boundary matches so right-clicking the trailing edge of a highlight still hits.
    /// </summary>
    public static Mark? FindMarkAtPoint(IReadOnlyList<Mark> marks, uint section, uint sentence, uint? offset)
    {
        if (marks.Count == 0) return null;

        if (offset is uint off)
        {
            var pt = new TextPoint(sentence, off);
            Mark? boundaryHit = null;
            for (int i = marks.Count - 1; i >= 0; i--)
            {
                var m = marks[i];
                if (m.Section != section) continue;
                var (mStart, mEnd) = NormalizeRange(m.Start, m.End);
                if (ComparePoints(mStart, pt) <= 0 && ComparePoints(pt, mEnd) < 0)
                    return m;
                if (boundaryHit is null && ComparePoints(mStart, pt) <= 0 && ComparePoints(pt, mEnd) <= 0)
                    boundaryHit = m;
            }
            return boundaryHit;
        }

        for (int i = marks.Count - 1; i >= 0; i--)
        {
            var m = marks[i];
            if (m.Section != section) continue;
            var (mStart, mEnd) = NormalizeRange(m.Start, m.End);
            if (mStart.Sentence <= sentence && sentence <= mEnd.Sentence)
                return m;
        }
        return null;
    }

    /// <summary>
    /// Matches a newly dragged text selection against existing highlights on <paramref name="section"/>.
    /// Exact range matches (or identical trimmed text contained inside a mark) are returned as
    /// <see cref="SelectionMatch.ExactOrContained"/>; partial overlaps are returned as
    /// <see cref="SelectionMatch.Overlapping"/> so the toolbar can still offer a one-click cancel button.
    /// </summary>
    public static SelectionMatch FindSelectionMarkMatch(
        IReadOnlyList<Mark> marks,
        uint section,
        TextPoint start,
        TextPoint end,
        string? selectedText = null)
    {
        if (marks.Count == 0) return default;

        var (selStart, selEnd) = NormalizeRange(start, end);
        string trimmedSel = (selectedText ?? "").Trim();
        Mark? overlapping = null;

        for (int i = marks.Count - 1; i >= 0; i--)
        {
            var m = marks[i];
            if (m.Section != section) continue;
            var (mStart, mEnd) = NormalizeRange(m.Start, m.End);
            if (!RangesOverlap(selStart, selEnd, mStart, mEnd)) continue;

            bool exactRange = ComparePoints(mStart, selStart) == 0 && ComparePoints(mEnd, selEnd) == 0;
            bool containedSameText = !string.IsNullOrEmpty(trimmedSel)
                && ComparePoints(mStart, selStart) <= 0
                && ComparePoints(selEnd, mEnd) <= 0
                && string.Equals(m.Text.Trim(), trimmedSel, StringComparison.Ordinal);

            if (exactRange || containedSameText)
                return new SelectionMatch(m, m);

            overlapping ??= m;
        }

        return new SelectionMatch(null, overlapping);
    }
}
