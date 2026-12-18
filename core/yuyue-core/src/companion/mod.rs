//! Book Companion core module: coordinates, text revisions, conservative read coverage with
//! CRDT DAG generation sync, persistent per-revision term indexing, strictly scoped in-book
//! search/passage reading, live preflight & evidence verification, shared turn planning, and
//! multi-book comparative reading ("对照阅读").

pub mod coverage;
pub mod index;
pub mod notes;
pub mod prompt;
pub mod providers;
pub mod research;
pub mod search;
pub mod session;
pub mod span;
pub mod structure;
pub mod summary;

pub use coverage::{CoverageBranchSummary, ReadCoverageSummary, ReadSectionCoverage, TextRevision};
pub use providers::{
    companion_classify_http_error, companion_completion_limit_key, companion_parse_model_list,
    companion_provider_catalog, companion_resolve_fast_model, companion_resolve_saved_models,
    CompanionHttpErrorInfo, CompanionHttpErrorKind, CompanionModelListResult,
    CompanionProviderGroup, CompanionProviderKind, CompanionProviderSpec, CompanionResolvedModels,
};
pub use research::{
    ResearchBookHitGroup, ResearchBookSpec, ResearchBookStatus, ResearchComparisonNote,
    ResearchEvidence, ResearchNoteCitation, ResearchSearchHit, ResearchSearchResponse,
    ResearchSessionPlan,
};
pub use session::{
    CompanionCapability, CompanionEvidence, CompanionHistoryMessage, CompanionPreflightResult,
    CompanionPresentationMode, CompanionPriorTurn, CompanionRoute, CompanionScope,
    CompanionSegmentCheck, CompanionToolResult, CompanionToolSpec, CompanionToolStatus,
    CompanionTurnPlan, CompanionTurnReport, CompanionTurnRequest, CompanionValidatedAnswer,
};
pub use span::TextSpan;
pub use summary::{ChapterSummaryPromptPlan, ChapterSummaryRecord, ChapterSummarySource};
