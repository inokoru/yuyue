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
