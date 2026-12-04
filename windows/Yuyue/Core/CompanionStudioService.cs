namespace Yuyue.Core;

/// <summary>
/// Windows Book Companion service wrapping Rust Core UniFFI APIs for:
/// - Coverage DAG branch conflict resolution
/// - Multi-Book Comparative Reading ("对照阅读") sessions, scoped search, passage reading, revocation &amp; notes
/// </summary>
public sealed class CompanionStudioService
{
    private readonly YuyueCore _core;
    private readonly string _bookId;
    private readonly string _uiLang;

    public CompanionStudioService(YuyueCore core, string bookId, string uiLang = "zh")
    {
        _core = core;
        _bookId = bookId;
        _uiLang = uiLang;
    }

    // --- Coverage Conflict Resolution ---

    /// <summary>
    /// Value equality for <see cref="ReadCoverageSummary"/> (C# record equality compares array
    /// fields <see cref="ReadCoverageSummary.Sections"/> and <see cref="ReadCoverageSummary.ConflictBranches"/>
    /// by reference, which caused every UniFFI reload to look changed).
    /// </summary>
    public static bool CoverageSummariesEqual(ReadCoverageSummary? a, ReadCoverageSummary? b)
    {
        if (ReferenceEquals(a, b)) return true;
        if (a is null || b is null) return false;
        if (a.Revision != b.Revision
            || a.Generation != b.Generation
            || a.HasReadableText != b.HasReadableText
            || a.WholeBookPref != b.WholeBookPref
            || a.ScopeLabel != b.ScopeLabel
            || a.TotalSections != b.TotalSections
            || a.CoveredSections != b.CoveredSections
            || a.NeedsLegacyConfirm != b.NeedsLegacyConfirm
            || a.LegacyBreakpoint != b.LegacyBreakpoint
            || a.LegacyFraction != b.LegacyFraction
            || a.HasConflict != b.HasConflict)
            return false;

        if (a.Sections.Length != b.Sections.Length) return false;
        for (int i = 0; i < a.Sections.Length; i++)
        {
            var sa = a.Sections[i];
            var sb = b.Sections[i];
            if (sa.Section != sb.Section
                || sa.Label != sb.Label
                || sa.Full != sb.Full
                || sa.CharCount != sb.CharCount
                || !sa.Spans.SequenceEqual(sb.Spans))
                return false;
        }

        return a.ConflictBranches.SequenceEqual(b.ConflictBranches);
    }

    public ReadCoverageSummary MergeCoverageBranches(string mode, string? preferredGeneration = null) =>
        _core.MergeReadCoverageBranches(_bookId, mode, preferredGeneration, _uiLang);

    // --- Multi-Book Comparative Reading ("对照阅读") ---

    public ResearchSessionPlan BeginResearch(ResearchBookSpec[] books, string question) =>
        _core.CompanionResearchBegin(books, question, _uiLang);

    public ResearchSearchResponse SearchResearch(string sessionId, string query) =>
        _core.CompanionResearchSearch(sessionId, query);

    public ResearchEvidence ReadResearchPassage(string sessionId, string passageId) =>
        _core.CompanionResearchReadPassage(sessionId, passageId);

    public ResearchBookStatus[] RevokeResearchBook(string sessionId, string bookId) =>
        _core.CompanionResearchRevokeBook(sessionId, bookId);

    public ResearchComparisonNote SaveResearchNote(string? noteId, string title, string content, ResearchNoteCitation[] citations) =>
        _core.CompanionResearchSaveNote(noteId, title, content, citations);

    public ResearchComparisonNote[] ListResearchNotes() =>
        _core.CompanionResearchListNotes(_uiLang);

    public string ExportResearchNoteMarkdown(string noteId) =>
        _core.CompanionResearchExportNoteMarkdown(noteId, _uiLang);
}
