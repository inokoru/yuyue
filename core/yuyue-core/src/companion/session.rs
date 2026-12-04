//! Scoped TurnScope lifecycle, tool execution (`search_book`, `read_passage`, `list_sections`),
//! budget enforcement, branch isolation, and UniFFI exports for Book Companion.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};

use crate::api::{Position, YuyueCore, lock};
use crate::companion::coverage::{
    BookTextSnapshot, ReadCoverageSummary, TextRevision, build_coverage_summary,
    calibrate_coverage_internal, confirm_read_up_to_internal, format_scope_label,
    is_book_deleted, load_book_text, load_effective_coverage, merge_coverage_branches_internal,
    safe_section_label, set_whole_book_pref, whole_book_pref,
};
use crate::companion::index::{TermIndex, load_or_build_term_index};
use crate::companion::prompt::{
    build_system_prompt, build_user_prompt, choose_presentation_mode, choose_route,
    question_needs_book_lookup, resolve_strict_text_only, tool_specs, validate_answer_text,
    validate_segment_text,
};
use crate::companion::search::{
    ReadDirection, ScopedSearchSummary, query_tokens, read_authorized_passage, search_authorized,
    search_authorized_detailed,
};
use crate::companion::span::{
    TextSpan, clamp_span, full_section_span, intersect_section_maps, normalize_spans,
    sentence_span, slice_span, span_char_count, span_contains_span, span_covered_by_map,
    union_spans,
};
use crate::companion::structure::{
    SectionStructure, build_book_outline_block, build_section_skeleton, format_span_markdown,
};
use crate::companion::summary::load_authorized_chapter_summaries;
use crate::epub::Kind;
use crate::error::{CoreError, Result};
use crate::notes::{Mark, TextPoint};

/// Default budgets & dynamic tier bounds (BCAS 3-step sweet spot + BATS Budget Tracker + A-RAG model scaling).
pub const DEFAULT_MAX_TOOL_ROUNDS: u32 = 3;
pub const DEFAULT_MAX_TOOL_CALLS: u32 = 6;
pub const DEFAULT_MAX_MODEL_GENERATIONS: u32 = 5;
pub const DEFAULT_CLOUD_IDLE_TIMEOUT_MS: u32 = 30_000;
pub const DEFAULT_CLOUD_TOTAL_TIMEOUT_MS: u32 = 120_000;
pub const DEFAULT_LOCAL_IDLE_TIMEOUT_MS: u32 = 90_000;
pub const DEFAULT_LOCAL_TOTAL_TIMEOUT_MS: u32 = 240_000;
pub const DEFAULT_NORMAL_CHAR_BUDGET: u32 = 4_200;
pub const DEFAULT_DEEP_CHAR_BUDGET: u32 = 6_800;
pub const DEFAULT_LOCAL_CHAR_BUDGET: u32 = 3_600;
pub const DEFAULT_MICRO_CHAR_BUDGET: u32 = 3_500;
pub const DEFAULT_CHAPTER_CHAR_BUDGET: u32 = 8_000;
const MICRO_SCOPE_CHAR_THRESHOLD: u32 = 3_500;
const SINGLE_PASSAGE_SLICE_CHARS: usize = 1_400;
const CHAPTER_SLICE_CHARS: usize = 1_600;
const MIN_USEFUL_REMAINING_CHARS: u32 = 120;
const MAX_ACTIVE_TURNS: usize = 24;
const MAX_SCOPE_HISTORY: usize = 64;
const MAX_SEARCH_CACHE_ENTRIES: usize = 128;

/// Objective physical budget tier (zero keyword guessing; `Standard` may promote to `Deep`
/// mid-turn on genuine cross-section foraging gain).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum BudgetTier {
    Micro,
    Local,
    Standard,
    Deep,
}

impl BudgetTier {
    fn as_str(self) -> &'static str {
        match self {
            BudgetTier::Micro => "micro",
            BudgetTier::Local => "local",
            BudgetTier::Standard => "standard",
            BudgetTier::Deep => "deep",
        }
    }
}

#[derive(Clone, Copy, Debug)]
struct TurnBudgetSpec {
    tier: BudgetTier,
    soft_max_rounds: u32,
    ceil_max_rounds: u32,
    soft_max_calls: u32,
    ceil_max_calls: u32,
    soft_max_chars: u32,
    ceil_max_chars: u32,
    max_model_generations: u32,
}

fn resolve_turn_budget(
    route: CompanionRoute,
    is_cloud_model: bool,
    action_kind: Option<&str>,
    authorized_sections: usize,
    authorized_chars: u32,
    caller_char_cap: Option<u32>,
) -> TurnBudgetSpec {
    let mut spec = if route == CompanionRoute::ChapterRecap {
        TurnBudgetSpec {
            tier: if is_cloud_model { BudgetTier::Standard } else { BudgetTier::Local },
            soft_max_rounds: DEFAULT_MAX_TOOL_ROUNDS,
            ceil_max_rounds: DEFAULT_MAX_TOOL_ROUNDS,
            soft_max_calls: DEFAULT_MAX_TOOL_CALLS,
            ceil_max_calls: DEFAULT_MAX_TOOL_CALLS,
            soft_max_chars: DEFAULT_CHAPTER_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_CHAPTER_CHAR_BUDGET,
            max_model_generations: DEFAULT_MAX_TOOL_ROUNDS + 2,
        }
    } else if authorized_sections <= 2 && authorized_chars <= MICRO_SCOPE_CHAR_THRESHOLD {
        // Tiny authorized scope: 2 tool rounds (up to 6 parallel tool calls / 3,500 chars) physically covers everything.
        TurnBudgetSpec {
            tier: BudgetTier::Micro,
            soft_max_rounds: 2,
            ceil_max_rounds: 2,
            soft_max_calls: 6,
            ceil_max_calls: 6,
            soft_max_chars: DEFAULT_MICRO_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_MICRO_CHAR_BUDGET,
            max_model_generations: 4, // 2 tool rounds + 1 synthesis + 1 repair
        }
    } else if !is_cloud_model {
        // Local/on-device models degrade on long tool trajectories (A-RAG) and have higher latency.
        TurnBudgetSpec {
            tier: BudgetTier::Local,
            soft_max_rounds: 3,
            ceil_max_rounds: 3,
            soft_max_calls: 6,
            ceil_max_calls: 6,
            soft_max_chars: DEFAULT_LOCAL_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_LOCAL_CHAR_BUDGET,
            max_model_generations: 5, // 3 tool rounds + 1 synthesis + 1 repair
        }
    } else if authorized_sections >= 3 && matches!(action_kind, Some("characters" | "recap" | "quiz")) {
        // Explicit cross-book UI action with >= 3 authorized chapters starts directly in Deep tier.
        TurnBudgetSpec {
            tier: BudgetTier::Deep,
            soft_max_rounds: 5,
            ceil_max_rounds: 5,
            soft_max_calls: 10,
            ceil_max_calls: 10,
            soft_max_chars: DEFAULT_DEEP_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_DEEP_CHAR_BUDGET,
            max_model_generations: 7, // 5 tool rounds + 1 synthesis + 1 repair
        }
    } else if authorized_sections >= 3 {
        // Cloud standard baseline (3 rounds / 6 calls), promotable to Deep (5 / 10) on cross-section gain.
        TurnBudgetSpec {
            tier: BudgetTier::Standard,
            soft_max_rounds: 3,
            ceil_max_rounds: 5,
            soft_max_calls: 6,
            ceil_max_calls: 10,
            soft_max_chars: DEFAULT_NORMAL_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_DEEP_CHAR_BUDGET,
            max_model_generations: 7, // up to 5 tool rounds + 1 synthesis + 1 repair
        }
    } else {
        // Cloud with 1-2 large sections: stays in Standard (3 rounds / 6 calls / 4,200 chars).
        TurnBudgetSpec {
            tier: BudgetTier::Standard,
            soft_max_rounds: 3,
            ceil_max_rounds: 3,
            soft_max_calls: 6,
            ceil_max_calls: 6,
            soft_max_chars: DEFAULT_NORMAL_CHAR_BUDGET,
            ceil_max_chars: DEFAULT_NORMAL_CHAR_BUDGET,
            max_model_generations: 5, // 3 tool rounds + 1 synthesis + 1 repair
        }
    };

    if let Some(cap) = caller_char_cap {
        let clamped_soft = cap.clamp(400, spec.soft_max_chars);
        let clamped_ceil = cap.clamp(400, spec.ceil_max_chars);
        spec.soft_max_chars = clamped_soft;
        spec.ceil_max_chars = clamped_ceil;
    }
    spec
}

/// Scope authorization choice for a companion turn.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionScope {
    ReadOnly,
    WholeOnce,
    WholeBook,
}

/// Model execution capability tier.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionCapability {
    ToolCalling,
    PlainText,
}

/// Selected execution route for a turn.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionRoute {
    DirectSelection,
    ChapterRecap,
    ToolLoop,
    PlainTextGuided,
    NeedClarification,
}

/// Status of a single companion tool invocation.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionToolStatus {
    Ok,
    NoHits,
    BudgetExhausted,
    Cancelled,
    Unreadable,
    InvalidArgs,
    ProtocolError,
}

/// How the UI should buffer/present streaming tokens for this turn (spec §4.5 & §6).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionPresentationMode {
    /// Background/translation/concept explanation: stream directly as tokens arrive.
    StreamDirect,
    /// In-book fact or mixed task: buffer per paragraph and validate citations/fingerprints.
    BufferedFactCheck,
    /// ReadOnly spoiler-bait / outcome probe: hold until final verification / conservative guard.
    ConservativeSpoilerGuard,
}

/// Result of pre-send real-time intersection & budget gate (spec §6).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionPreflightResult {
    pub allowed: bool,
    pub reason: Option<String>,
    pub generations_used: u32,
    pub max_generations: u32,
    pub remaining_generations: u32,
}

/// Result of validating one buffered paragraph during streaming (spec §6).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionSegmentCheck {
    pub safe_text: String,
    pub cited_ids: Vec<String>,
    pub invalid_ids: Vec<String>,
    pub has_invalid_citation: bool,
}

/// Verified evidence item issued strictly from an authorized span in the current turn.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionEvidence {
    pub turn_id: String,
    pub evidence_id: String,
    pub revision: TextRevision,
    pub span: TextSpan,
    pub section_label: String,
    pub text: String,
    pub fingerprint: String,
}

/// Tool schema specification exposed to native LLM adapters.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionToolSpec {
    pub name: String,
    pub description: String,
    pub parameters_json: String,
}

/// Sanitized historical conversation message safe for the current turn's scope.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionHistoryMessage {
    pub role: String,
    pub content: String,
}

/// Lightweight summary of a prior turn passed from native state for branch isolation & follow-ups.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionPriorTurn {
    pub turn_id: String,
    pub scope_is_whole: bool,
    pub completed: bool,
    pub strict_text_only: bool,
    pub question: String,
    pub answer: String,
    pub selection_text: Option<String>,
    pub selection_span: Option<TextSpan>,
    pub cited_spans: Vec<TextSpan>,
}

/// Input parameters to begin a new frozen Book Companion turn.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CompanionTurnRequest {
    pub book_id: String,
    pub attempt_id: String,
    pub question: String,
    pub action_kind: Option<String>,
    pub scope: CompanionScope,
    pub capability: CompanionCapability,
    pub selection_span: Option<TextSpan>,
    pub selection_text: Option<String>,
    pub anchor: Option<Position>,
    pub strict_text_only_inherited: bool,
    pub prior_turns: Vec<CompanionPriorTurn>,
    pub ui_lang: String,
    pub global_prompt: Option<String>,
    pub context_char_budget: Option<u32>,
    pub is_cloud_model: bool,
    /// Optional previous `turn_id` when retrying: intersects current effective authorization
    /// with the original turn's authorization so retries never silently widen scope (spec §4).
    pub retry_of_turn_id: Option<String>,
}

/// Frozen turn execution plan returned by `companion_begin_turn`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CompanionTurnPlan {
    pub turn_id: String,
    pub attempt_id: String,
    pub revision: TextRevision,
    pub effective_scope: CompanionScope,
    pub scope_label: String,
    pub strict_text_only: bool,
    pub route: CompanionRoute,
    pub presentation_mode: CompanionPresentationMode,
    pub clarification_prompt: Option<String>,
    pub needs_legacy_confirm: bool,
    pub legacy_breakpoint: Option<Position>,
    pub has_coverage_conflict: bool,
    pub has_readable_text: bool,
    pub system_prompt: String,
    pub user_prompt: String,
    pub history_messages: Vec<CompanionHistoryMessage>,
    pub tools: Vec<CompanionToolSpec>,
    pub initial_evidence: Vec<CompanionEvidence>,
    pub max_tool_rounds: u32,
    pub max_tool_calls: u32,
    pub max_model_generations: u32,
    pub idle_timeout_ms: u32,
    pub total_timeout_ms: u32,
    pub max_output_tokens: u32,
    pub coverage_note: Option<String>,
    pub covered_ranges_summary: String,
}

/// Result of executing a single model tool call inside an active turn.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionToolResult {
    pub call_id: String,
    pub tool_name: String,
    pub status: CompanionToolStatus,
    pub result_json: String,
    pub status_label: String,
    pub new_evidence: Vec<CompanionEvidence>,
    pub budget_exhausted: bool,
}

/// Result of validating a model response against this turn's verified evidence.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionValidatedAnswer {
    pub clean_text: String,
    pub follow_ups: Vec<String>,
    pub cited_evidence: Vec<CompanionEvidence>,
    pub invalid_citations: Vec<String>,
    pub needs_repair: bool,
    pub repair_prompt: Option<String>,
    pub offer_whole_once: bool,
    pub has_in_book_claims_without_evidence: bool,
}

/// Final immutable report returned by `companion_finish_turn`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionTurnReport {
    pub turn_id: String,
    pub effective_scope: CompanionScope,
    pub scope_label: String,
    pub tool_calls_used: u32,
    pub chars_read: u32,
    pub evidence: Vec<CompanionEvidence>,
    pub coverage_note: Option<String>,
}

#[derive(Clone)]
struct FrozenTurnScope {
    revision: TextRevision,
    scope: CompanionScope,
    authorized: BTreeMap<u32, Vec<TextSpan>>,
}

/// Per-`YuyueCore` companion runtime state.
#[derive(Default)]
pub(crate) struct CompanionState {
    pub(crate) text_cache: Mutex<HashMap<String, Arc<BookTextSnapshot>>>,
    pub(crate) turns: Mutex<HashMap<String, ActiveTurn>>,
    turn_scope_history: Mutex<HashMap<String, FrozenTurnScope>>,
    pub(crate) search_cache: Mutex<HashMap<String, ScopedSearchSummary>>,
    pub(crate) term_index_cache: Mutex<HashMap<String, Arc<TermIndex>>>,
    pub(crate) research_sessions: Mutex<HashMap<String, crate::companion::research::ActiveResearchSession>>,
}

impl CompanionState {
    pub(crate) fn clear_caches(&self) {
        lock(&self.text_cache).clear();
        lock(&self.search_cache).clear();
        lock(&self.term_index_cache).clear();
    }

    pub(crate) fn clear_book_caches(&self, book_id: &str) {
        lock(&self.text_cache).remove(book_id);
        let prefix = format!("{book_id}|");
        lock(&self.search_cache).retain(|k, _| !k.starts_with(&prefix));
        let idx_prefix = format!("term_index/{book_id}/");
        lock(&self.term_index_cache).retain(|k, _| !k.starts_with(&idx_prefix));
        lock(&self.turn_scope_history).retain(|_, frozen| frozen.revision.book_id != book_id);
        let mut sessions = lock(&self.research_sessions);
        for sess in sessions.values_mut() {
            sess.revoke_book(book_id);
        }
    }

    /// Spec §6: Immediately invalidates any active companion turn whose book was deleted,
    /// whose text revision changed, or whose effective coverage narrowed below its frozen scope
    /// after syncing remote changes. (Never holds `turns` while locking `store`.)
    pub(crate) fn revalidate_active_turns_after_sync(&self, core: &YuyueCore) {
        let snapshots: Vec<(String, String, String, bool, CompanionScope, Option<TextSpan>, BTreeMap<u32, Vec<TextSpan>>)> = {
            let turns = lock(&self.turns);
            turns
                .values()
                .filter(|t| !t.cancelled && !t.finished)
                .map(|t| {
                    (
                        t.turn_id.clone(),
                        t.book_id.clone(),
                        t.text.revision.digest.clone(),
                        t.is_whole(),
                        t.scope,
                        t.selection_span,
                        t.authorized.clone(),
                    )
                })
                .collect()
        };

        let mut to_cancel: Vec<String> = Vec::new();
        for (tid, book_id, rev_digest, is_whole, scope, sel_span, frozen_auth) in snapshots {
            if is_book_deleted(core, &book_id) {
                to_cancel.push(tid);
                continue;
            }
            let Ok(cur_text) = load_book_text(core, &book_id) else {
                to_cancel.push(tid);
                continue;
            };
            if cur_text.revision.digest != rev_digest {
                to_cancel.push(tid);
                continue;
            }
            if scope == CompanionScope::WholeBook && !whole_book_pref(core, &book_id).unwrap_or(false) {
                to_cancel.push(tid);
                continue;
            }
            if !is_whole {
                if let Ok(cov) = load_effective_coverage(core, &cur_text) {
                    let mut live = cov.by_section;
                    if let Some(sel) = sel_span {
                        if let Some(sents) = cur_text.sentences.get(sel.section as usize) {
                            let merged = match live.get(&sel.section) {
                                Some(ex) => union_spans(sel.section, ex, &[sel], sents),
                                None => normalize_spans(sel.section, vec![sel], sents),
                            };
                            if !merged.is_empty() {
                                live.insert(sel.section, merged);
                            }
                        }
                    }
                    let inter = intersect_section_maps(&frozen_auth, &live);
                    if inter != frozen_auth {
                        to_cancel.push(tid);
                    }
                }
            }
        }

        if !to_cancel.is_empty() {
            let mut turns = lock(&self.turns);
            for tid in to_cancel {
                if let Some(turn) = turns.get_mut(&tid) {
                    turn.cancelled = true;
                    turn.cursors.clear();
                    turn.passages.clear();
                }
            }
        }
    }
}

#[derive(Clone)]
struct CursorTarget {
    section: u32,
    point: TextPoint,
    direction: ReadDirection,
}

pub(crate) struct ActiveTurn {
    pub(crate) turn_id: String,
    pub(crate) book_id: String,
    pub(crate) text: Arc<BookTextSnapshot>,
    pub(crate) scope: CompanionScope,
    pub(crate) scope_label: String,
    pub(crate) scope_fingerprint: String,
    pub(crate) question: String,
    pub(crate) ui_lang: String,
    pub(crate) anchor: Option<Position>,
    pub(crate) selection_span: Option<TextSpan>,
    /// Frozen map of section -> canonical authorized spans for this turn.
    pub(crate) authorized: BTreeMap<u32, Vec<TextSpan>>,
    /// Reader highlights/notes snapshot for this book (always filtered strictly by `authorized`).
    marks: Vec<Mark>,
    /// Spoiler-verified per-chapter summaries frozen strictly within `authorized`.
    chapter_summaries: HashMap<u32, String>,
    /// Passages indexed by `p1`, `p2`, ... issued by `search_book` / `list_sections`.
    passages: HashMap<String, TextSpan>,
    next_passage_seq: u32,
    /// Continuation cursors issued by `read_passage`, bound strictly to this turn & revision.
    cursors: HashMap<String, CursorTarget>,
    next_cursor_seq: u32,
    /// Verified evidence issued by this turn (`e1`, `e2`, ...).
    pub(crate) evidences: Vec<CompanionEvidence>,
    /// Deduplicated tool results keyed by `call_id` -> `(tool_name, canonical_args, result)`.
    call_cache: HashMap<String, (String, Value, CompanionToolResult)>,
    tier: BudgetTier,
    soft_max_rounds: u32,
    ceil_max_rounds: u32,
    pub(crate) tool_calls_used: u32,
    pub(crate) max_tool_calls: u32,
    ceil_max_calls: u32,
    pub(crate) model_generations_used: u32,
    pub(crate) max_model_generations: u32,
    pub(crate) chars_read: u32,
    pub(crate) max_chars: u32,
    ceil_max_chars: u32,
    consecutive_no_hits: u32,
    consecutive_zero_gain_reads: u32,
    last_read_was_duplicate: bool,
    pub(crate) coverage_note: Option<String>,
    pub(crate) protocol_error: bool,
    pub(crate) cancelled: bool,
    pub(crate) finished: bool,
    created_seq: u64,
}

impl ActiveTurn {
    pub(crate) fn is_whole(&self) -> bool {
        matches!(self.scope, CompanionScope::WholeOnce | CompanionScope::WholeBook)
    }

    fn register_passage(&mut self, span: TextSpan) -> String {
        self.next_passage_seq += 1;
        let id = format!("p{}", self.next_passage_seq);
        self.passages.insert(id.clone(), span);
        id
    }

    fn register_cursor(&mut self, target: CursorTarget) -> String {
        self.next_cursor_seq += 1;
        let id = format!("c{}_{}", self.turn_id, self.next_cursor_seq);
        self.cursors.insert(id.clone(), target);
        id
    }

    fn register_evidence(&mut self, span: TextSpan, section_label: String, text: String) -> CompanionEvidence {
        self.register_evidence_tracked(span, section_label, text).0
    }

    fn register_evidence_tracked(
        &mut self,
        span: TextSpan,
        section_label: String,
        text: String,
    ) -> (CompanionEvidence, bool) {
        // Compute fingerprint strictly from canonical raw span text so live revision verification
        // stays invariant regardless of Markdown paragraph/heading formatting.
        let raw_canonical = self
            .text
            .sentences
            .get(span.section as usize)
            .map(|sents| slice_span(sents, &span))
            .unwrap_or_else(|| text.clone());
        let fingerprint = blake3::hash(raw_canonical.as_bytes()).to_hex()[..12].to_string();
        // Deduplicate identical spans already registered in this turn.
        if let Some(existing) = self.evidences.iter().find(|e| e.span == span && e.fingerprint == fingerprint) {
            return (existing.clone(), false);
        }
        let evidence_id = format!("e{}", self.evidences.len() + 1);
        let ev = CompanionEvidence {
            turn_id: self.turn_id.clone(),
            evidence_id,
            revision: self.text.revision.clone(),
            span,
            section_label,
            text,
            fingerprint,
        };
        self.evidences.push(ev.clone());
        (ev, true)
    }

    fn distinct_evidence_sections(&self) -> usize {
        self.evidences
            .iter()
            .map(|e| e.span.section)
            .collect::<HashSet<_>>()
            .len()
    }

    /// Auto-promotes `Standard -> Deep` mid-turn when genuine cross-section foraging gain is
    /// observed (never promotes while stagnating; zero extra LLM call).
    fn maybe_promote_tier(&mut self, cross_section_hits: usize, added_new_evidence: bool) {
        if self.tier != BudgetTier::Standard || self.ceil_max_rounds <= self.soft_max_rounds {
            return;
        }
        if self.consecutive_no_hits >= 2 || self.consecutive_zero_gain_reads >= 2 {
            return;
        }
        let cross_section_signal =
            cross_section_hits >= 3 || (added_new_evidence && self.distinct_evidence_sections() >= 2);
        if cross_section_signal {
            self.tier = BudgetTier::Deep;
            self.soft_max_rounds = self.ceil_max_rounds;
            self.max_tool_calls = self.ceil_max_calls;
            self.max_chars = self.ceil_max_chars;
        }
    }

    fn rounds_left(&self) -> u32 {
        if self.model_generations_used > 0 {
            self.soft_max_rounds.saturating_sub(self.model_generations_used)
        } else {
            self.soft_max_rounds
        }
    }

    fn is_budget_exhausted(&self) -> bool {
        let chars_left = self.max_chars.saturating_sub(self.chars_read);
        let calls_done = self.tool_calls_used >= self.max_tool_calls;
        let rounds_done = self.model_generations_used > 0
            && self.model_generations_used >= self.soft_max_rounds;
        let chars_done = chars_left == 0
            || (chars_left < MIN_USEFUL_REMAINING_CHARS
                && self.chars_read > 0
                && !self.evidences.is_empty());
        calls_done || rounds_done || chars_done
    }

    fn budget_json(&self) -> Value {
        let calls_left = self.max_tool_calls.saturating_sub(self.tool_calls_used);
        let chars_left = self.max_chars.saturating_sub(self.chars_read);
        let rounds_left = self.rounds_left();
        let mut obj = serde_json::Map::new();
        obj.insert("tier".into(), json!(self.tier.as_str()));
        obj.insert("roundsLeft".into(), json!(rounds_left));
        obj.insert("callsLeft".into(), json!(calls_left));
        obj.insert("charsLeft".into(), json!(chars_left));
        if calls_left == 1 {
            obj.insert("hint".into(), json!("last_call"));
        } else if self.model_generations_used > 0 && rounds_left == 1 {
            obj.insert("hint".into(), json!("last_round"));
        } else if self.last_read_was_duplicate {
            obj.insert("hint".into(), json!("duplicate_excerpt_expand_or_answer"));
        } else if self.consecutive_no_hits >= 2 {
            obj.insert("hint".into(), json!("no_hits_pivot_or_answer"));
        }
        Value::Object(obj)
    }

    fn span_is_authorized(&self, span: &TextSpan) -> bool {
        self.authorized
            .get(&span.section)
            .is_some_and(|list| list.iter().any(|outer| span_contains_span(outer, span)))
    }
}

fn new_turn_id() -> String {
    let n = getrandom::u64().unwrap_or(1);
    format!("t{n:012x}")
}

fn compute_scope_fingerprint(scope: CompanionScope, authorized: &BTreeMap<u32, Vec<TextSpan>>) -> String {
    let mut hasher = blake3::Hasher::new();
    hasher.update(&[scope as u8]);
    for (sec, spans) in authorized {
        hasher.update(&sec.to_le_bytes());
        for sp in spans {
            hasher.update(&sp.start.sentence.to_le_bytes());
            hasher.update(&sp.start.offset.to_le_bytes());
            hasher.update(&sp.end.sentence.to_le_bytes());
            hasher.update(&sp.end.offset.to_le_bytes());
        }
    }
    hasher.finalize().to_hex()[..16].to_string()
}

fn full_book_authorized(text: &BookTextSnapshot) -> BTreeMap<u32, Vec<TextSpan>> {
    let mut out = BTreeMap::new();
    for (idx, sents) in text.sentences.iter().enumerate() {
        if let Some(full) = full_section_span(idx as u32, sents) {
            out.insert(idx as u32, vec![full]);
        }
    }
    out
}

fn format_covered_ranges_detail(text: &BookTextSnapshot, authorized: &BTreeMap<u32, Vec<TextSpan>>, is_whole: bool, ui_lang: &str) -> String {
    if is_whole {
        return match ui_lang {
            "en" => "All sections of this book".into(),
            "zh-Hant" => "本書全部章節".into(),
            _ => "本书全部章节".into(),
        };
    }
    if authorized.is_empty() {
        return match ui_lang {
            "en" => "No authorized text spans".into(),
            "zh-Hant" => "無已授權正文區間".into(),
            _ => "无已授权正文区间".into(),
        };
    }
    let labels: Vec<String> = authorized
        .iter()
        .map(|(&sec, spans)| safe_section_label(text, sec, spans, false, ui_lang))
        .collect();
    let sep = if ui_lang == "en" { ", " } else { "、" };
    if labels.len() > 6 {
        let head = labels[..4].join(sep);
        let tail = &labels[labels.len() - 1];
        match ui_lang {
            "en" => format!("{head} … {tail} ({} sections)", labels.len()),
            "zh-Hant" => format!("{head} 等 {} 處（至 {tail}）", labels.len()),
            _ => format!("{head} 等 {} 处（至 {tail}）", labels.len()),
        }
    } else {
        labels.join(sep)
    }
}

fn status_label_searching(scope: CompanionScope, ui_lang: &str) -> String {
    match (scope, ui_lang) {
        (CompanionScope::ReadOnly, "en") => "Checking read passages…".into(),
        (_, "en") => "Searching the book…".into(),
        (CompanionScope::ReadOnly, "zh-Hant") => "正在翻閱已讀段落…".into(),
        (_, "zh-Hant") => "正在翻閱全書段落…".into(),
        (CompanionScope::ReadOnly, _) => "正在翻阅已读段落…".into(),
        (_, _) => "正在翻阅全书段落…".into(),
    }
}

fn status_label_reading(section_label: &str, ui_lang: &str) -> String {
    match ui_lang {
        "en" => format!("Reading {section_label}…"),
        "zh-Hant" => format!("正在閱讀{section_label}…"),
        _ => format!("正在阅读{section_label}…"),
    }
}

fn status_label_sections(scope: CompanionScope, ui_lang: &str) -> String {
    match (scope, ui_lang) {
        (CompanionScope::ReadOnly, "en") => "Listing readable sections…".into(),
        (_, "en") => "Checking book sections…".into(),
        (CompanionScope::ReadOnly, "zh-Hant") => "正在查看已讀目錄…".into(),
        (_, "zh-Hant") => "正在查看全書目錄…".into(),
        (CompanionScope::ReadOnly, _) => "正在查看已读目录…".into(),
        (_, _) => "正在查看全书目录…".into(),
    }
}

fn clamp_anchor_point(_text: &BookTextSnapshot, authorized: &BTreeMap<u32, Vec<TextSpan>>, anchor: Position) -> Option<(u32, TextPoint)> {
    let spans = authorized.get(&anchor.section)?;
    let pt = TextPoint { sentence: anchor.sentence, offset: 0 };
    if spans.iter().any(|sp| pt >= sp.start && pt < sp.end) {
        return Some((anchor.section, pt));
    }
    // Check if the sentence starts partway through an authorized span (e.g. mid-sentence span).
    if let Some(sp) = spans.iter().find(|sp| sp.start.sentence == anchor.sentence || (sp.start.sentence <= anchor.sentence && sp.end.sentence >= anchor.sentence)) {
        return Some((anchor.section, sp.start));
    }
    None
}

/// Core UniFFI API for Book Companion.
#[uniffi::export]
impl YuyueCore {
    /// Returns the book's current stable `TextRevision` (computes & caches lazily).
    pub fn book_text_revision(&self, book_id: String) -> Result<TextRevision> {
        Ok(load_book_text(self, &book_id)?.revision.clone())
    }

    /// Records visually confirmed read spans for this device in the active coverage generation.
    /// Returns `true` if coverage changed, `false` if spans were empty, already covered, or revision mismatched.
    pub fn record_read_spans(&self, book_id: String, revision: String, spans: Vec<TextSpan>) -> Result<bool> {
        crate::companion::coverage::record_spans_internal(self, &book_id, &revision, None, spans)
    }

    /// Captures the calibration generation when a confirmed viewport enters a native buffer.
    pub fn read_coverage_generation(&self, book_id: String, revision: String) -> Result<String> {
        crate::companion::coverage::current_write_generation(self, &book_id, &revision)
    }

    pub fn record_buffered_read_spans(&self, book_id: String, revision: String, generation: String, spans: Vec<TextSpan>) -> Result<bool> {
        crate::companion::coverage::record_spans_internal(self, &book_id, &revision, Some(&generation), spans)
    }

    /// Records aligned audiobook / TTS spans that actually finished playing (idempotent).
    pub fn record_heard_spans(&self, book_id: String, revision: String, spans: Vec<TextSpan>) -> Result<bool> {
        crate::companion::coverage::record_spans_internal(self, &book_id, &revision, None, spans)
    }

    /// Explicitly confirms reading from the book start up to `position` (for legacy books).
    pub fn confirm_read_up_to(&self, book_id: String, position: Position, ui_lang: String) -> Result<ReadCoverageSummary> {
        confirm_read_up_to_internal(self, &book_id, position, &ui_lang)
    }

    /// Actively calibrates/narrows read coverage by creating a new generation with `spans` as baseline.
    pub fn set_read_coverage(&self, book_id: String, spans: Vec<TextSpan>, ui_lang: String) -> Result<ReadCoverageSummary> {
        calibrate_coverage_internal(self, &book_id, spans, &ui_lang)
    }

    /// Clears all confirmed read coverage for this book (creates an empty new generation).
    pub fn clear_read_coverage(&self, book_id: String, ui_lang: String) -> Result<ReadCoverageSummary> {
        calibrate_coverage_internal(self, &book_id, Vec::new(), &ui_lang)
    }

    /// Explicitly resolves concurrent cross-device read coverage calibration branches by committing
    /// a new DAG merge node referencing all active parent heads (`mode`: `"union"`, `"intersection"`,
    /// or `"branch"` with `preferred_generation`).
    pub fn merge_read_coverage_branches(
        &self,
        book_id: String,
        mode: String,
        preferred_generation: Option<String>,
        ui_lang: String,
    ) -> Result<ReadCoverageSummary> {
        merge_coverage_branches_internal(self, &book_id, &mode, preferred_generation.as_deref(), &ui_lang)
    }

    /// Returns a complete summary of confirmed read coverage, legacy breakpoint status, conflict branches, and device-local persistent whole-book preference.
    pub fn read_coverage_summary(&self, book_id: String, ui_lang: String) -> Result<ReadCoverageSummary> {
        build_coverage_summary(self, &book_id, &ui_lang)
    }

    /// Returns whether the user has persisted "always search whole book" for `book_id` on this device.
    pub fn companion_whole_book(&self, book_id: String) -> Result<bool> {
        whole_book_pref(self, &book_id)
    }

    /// Persists or revokes "always search whole book" for `book_id` on this device (never synced).
    /// Setting `whole = false` also cancels any active whole-book turns for this book.
    pub fn set_companion_whole_book(&self, book_id: String, whole: bool) -> Result<()> {
        set_whole_book_pref(self, &book_id, whole)
    }

    /// Freezes a `TurnScope` snapshot and produces the complete execution plan for a Book Companion turn.
    pub fn companion_begin_turn(&self, request: CompanionTurnRequest) -> Result<CompanionTurnPlan> {
        if is_book_deleted(self, &request.book_id) {
            return Err(CoreError::not_found("book"));
        }
        let text = load_book_text(self, &request.book_id)?;
        let cov = load_effective_coverage(self, &text)?;

        let mut request = request;
        let resume = request.action_kind.as_deref() == Some("recap")
            && request.selection_span.is_none() && request.selection_text.is_none();
        if resume {
            request.scope = CompanionScope::ReadOnly;
        }
        let retry_scope = if let Some(id) = &request.retry_of_turn_id {
            let live = lock(&self.companion.turns).get(id).map(|turn| FrozenTurnScope {
                revision: turn.text.revision.clone(),
                scope: turn.scope,
                authorized: turn.authorized.clone(),
            });
            let original = live.or_else(|| lock(&self.companion.turn_scope_history).get(id).cloned())
                .filter(|frozen| frozen.revision == text.revision)
                .ok_or_else(|| CoreError::not_found("original reading scope expired; send a new question"))?;
            if original.scope == CompanionScope::ReadOnly {
                request.scope = CompanionScope::ReadOnly;
            }
            Some(original)
        } else {
            None
        };
        let is_whole = matches!(request.scope, CompanionScope::WholeOnce | CompanionScope::WholeBook);
        let is_once = request.scope == CompanionScope::WholeOnce;
        let mut authorized = if is_whole {
            full_book_authorized(&text)
        } else {
            cov.by_section.clone()
        };

        // A resume brief follows the saved reading position, even when the reader previously
        // visited later pages. Keep the holes in coverage when clipping the tool scope.
        if resume {
            authorized.retain(|section, spans| {
                let Some(anchor) = request.anchor else { return false };
                if *section == anchor.section {
                    let length = text.sentences.get(*section as usize)
                        .and_then(|sentences| sentences.get(anchor.sentence as usize))
                        .map_or(0, |sentence| super::span::utf16_len(sentence));
                    let end = TextPoint { sentence: anchor.sentence, offset: length };
                    for span in spans.iter_mut() {
                        span.end = span.end.min(end);
                    }
                    spans.retain(|span| !span.is_empty());
                }
                *section <= anchor.section && !spans.is_empty()
            });
        }

        // Explicit reader selection authorizes ONLY the selected span itself (never unlocks
        // surrounding unread text). Pasted/typed text without `selection_span` authorizes nothing.
        let clamped_selection: Option<TextSpan> = request.selection_span.and_then(|sp| {
            let sents = text.sentences.get(sp.section as usize)?;
            clamp_span(sp.section, sp, sents)
        });
        if let Some(sel_span) = clamped_selection {
            if let Some(sents) = text.sentences.get(sel_span.section as usize) {
                let merged = match authorized.get(&sel_span.section) {
                    Some(existing) => union_spans(sel_span.section, existing, &[sel_span], sents),
                    None => normalize_spans(sel_span.section, vec![sel_span], sents),
                };
                if !merged.is_empty() {
                    authorized.insert(sel_span.section, merged);
                }
            }
        }

        // Spec §4: Retry binds to the intersection of current authorization and original turn's
        // authorization so retrying a failed/cancelled attempt never silently widens scope.
        if let Some(original) = retry_scope {
            authorized = intersect_section_maps(&authorized, &original.authorized);
            if clamped_selection.is_some_and(|span| !span_covered_by_map(&authorized, &span)) {
                return Err(CoreError::not_found("original selection is no longer authorized"));
            }
        }

        let strict_text_only = resolve_strict_text_only(&request.question, request.strict_text_only_inherited);

        // Branch-isolated conversation history:
        // - Incomplete turns are NEVER fed into next turn context.
        // - ReadOnly turns NEVER inherit WholeOnce / WholeBook turns (questions, answers, summaries).
        // A reply can repeat any preview, uncited passage or inherited message seen by
        // its model. Its original frozen scope bounds all of those dependencies.
        let kept_priors: Vec<&CompanionPriorTurn> = {
            let turns = lock(&self.companion.turns);
            request.prior_turns.iter().rev().filter(|prior| {
                !resume && prior.completed && (is_whole || !prior.scope_is_whole)
                    && turns.get(&prior.turn_id).is_some_and(|previous| {
                        previous.finished
                            && previous.book_id == request.book_id
                            && previous.text.revision == text.revision
                            && (is_whole || !previous.is_whole())
                            && previous.authorized.values().flatten()
                                .all(|span| span_covered_by_map(&authorized, span))
                    })
            }).take(4).collect::<Vec<_>>().into_iter().rev().collect()
        };

        let history_messages: Vec<CompanionHistoryMessage> = kept_priors
            .iter()
            .flat_map(|t| {
                let mut u = String::new();
                let selection = match t.selection_span {
                    Some(span) if span_covered_by_map(&authorized, &span) => {
                        text.sentences.get(span.section as usize).map(|sents| slice_span(sents, &span))
                    }
                    Some(_) => None,
                    None => t.selection_text.clone(),
                };
                if let Some(sel) = selection.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                    u.push_str(&format!("[Selection: {sel}]\n"));
                }
                u.push_str(t.question.trim());
                [
                    CompanionHistoryMessage { role: "user".into(), content: u },
                    CompanionHistoryMessage { role: "assistant".into(), content: t.answer.trim().to_string() },
                ]
            })
            .collect();

        let has_selection = clamped_selection.is_some()
            || request.selection_text.as_deref().is_some_and(|s| !s.trim().is_empty());
        let has_valid_anchor = request
            .anchor
            .and_then(|a| clamp_anchor_point(&text, &authorized, a))
            .is_some();

        let route = if resume && authorized.is_empty() {
            CompanionRoute::NeedClarification
        } else {
            choose_route(
                &request.question,
                request.action_kind.as_deref(),
                request.capability,
                has_selection,
                text.has_readable_text,
                !authorized.is_empty(),
                has_valid_anchor,
                !kept_priors.is_empty(),
                strict_text_only,
            )
        };
        let authorized_chars: u32 = authorized
            .iter()
            .map(|(&sec, spans)| {
                let sents = text.sentences.get(sec as usize).map(Vec::as_slice).unwrap_or(&[]);
                spans.iter().map(|sp| span_char_count(sents, sp)).sum::<u32>()
            })
            .sum();
        let budget_spec = resolve_turn_budget(
            route,
            request.is_cloud_model,
            request.action_kind.as_deref(),
            authorized.len(),
            authorized_chars,
            request.context_char_budget,
        );

        let scope_label = format_scope_label(&text, &authorized, is_whole, is_once, &request.ui_lang);
        let covered_ranges_summary = format_covered_ranges_detail(&text, &authorized, is_whole, &request.ui_lang);
        let scope_fingerprint = compute_scope_fingerprint(request.scope, &authorized);
        let turn_id = new_turn_id();

        let created_seq = lock(&self.companion.turns)
            .values()
            .map(|t| t.created_seq)
            .max()
            .unwrap_or(0)
            + 1;

        let book_marks = self.marks(request.book_id.clone()).unwrap_or_default();
        let chapter_summaries = load_authorized_chapter_summaries(self, &text, &authorized, is_whole);

        let mut turn = ActiveTurn {
            turn_id: turn_id.clone(),
            book_id: request.book_id.clone(),
            text: text.clone(),
            scope: request.scope,
            scope_label: scope_label.clone(),
            scope_fingerprint,
            question: request.question.clone(),
            ui_lang: request.ui_lang.clone(),
            anchor: request.anchor,
            selection_span: clamped_selection,
            authorized: authorized.clone(),
            marks: book_marks,
            chapter_summaries,
            passages: HashMap::new(),
            next_passage_seq: 0,
            cursors: HashMap::new(),
            next_cursor_seq: 0,
            evidences: Vec::new(),
            call_cache: HashMap::new(),
            tier: budget_spec.tier,
            soft_max_rounds: budget_spec.soft_max_rounds,
            ceil_max_rounds: budget_spec.ceil_max_rounds,
            tool_calls_used: 0,
            max_tool_calls: budget_spec.soft_max_calls,
            ceil_max_calls: budget_spec.ceil_max_calls,
            model_generations_used: 0,
            max_model_generations: budget_spec.max_model_generations,
            chars_read: 0,
            max_chars: budget_spec.soft_max_chars,
            ceil_max_chars: budget_spec.ceil_max_chars,
            consecutive_no_hits: 0,
            consecutive_zero_gain_reads: 0,
            last_read_was_duplicate: false,
            coverage_note: None,
            protocol_error: false,
            cancelled: false,
            finished: false,
            created_seq,
        };

        // Record this turn's frozen authorized map for retry-intersection safety.
        {
            let mut hist = lock(&self.companion.turn_scope_history);
            if hist.len() >= MAX_SCOPE_HISTORY {
                if let Some(first_key) = hist.keys().next().cloned() {
                    hist.remove(&first_key);
                }
            }
            hist.insert(turn_id.clone(), FrozenTurnScope {
                revision: text.revision.clone(),
                scope: request.scope,
                authorized,
            });
        }

        // 1. Register explicit selection evidence (+ small authorized context around it if covered).
        let empty_structure = SectionStructure::default();
        if let Some(sel_span) = clamped_selection {
            if let Some(sents) = text.sentences.get(sel_span.section as usize) {
                let structure = text
                    .section_structures
                    .get(sel_span.section as usize)
                    .unwrap_or(&empty_structure);
                let sel_text = format_span_markdown(sents, structure, &sel_span);
                if !sel_text.is_empty() {
                    let spans_for_sec = turn.authorized.get(&sel_span.section).map(Vec::as_slice).unwrap_or(&[]);
                    let label = safe_section_label(&text, sel_span.section, spans_for_sec, is_whole, &request.ui_lang);
                    turn.register_evidence(sel_span, label, sel_text);
                }
                // Include a compact surrounding context slice strictly inside the SAME contiguous authorized span.
                if let Some(ctx) = read_authorized_passage(
                    &text,
                    &turn.authorized,
                    is_whole,
                    sel_span.section,
                    sel_span.start,
                    ReadDirection::Around,
                    560.min(turn.max_chars as usize),
                    &request.ui_lang,
                ) {
                    if ctx.span != sel_span {
                        turn.chars_read = turn.chars_read.saturating_add(ctx.char_count);
                        turn.register_evidence(ctx.span, ctx.section_label, ctx.text);
                    }
                }
            }
        }

        // 2. Carry forward valid prior-turn selection & cited evidence still inside THIS turn's frozen scope
        //    (re-mapped to fresh eN IDs for follow-up continuity!).
        if let Some(prev) = kept_priors.last() {
            let mut reusable: Vec<TextSpan> = Vec::new();
            if let Some(sp) = prev.selection_span {
                reusable.push(sp);
            }
            for &sp in prev.cited_spans.iter().take(2) {
                reusable.push(sp);
            }
            for sp in reusable {
                if turn.span_is_authorized(&sp) {
                    if let Some(sents) = text.sentences.get(sp.section as usize) {
                        let structure = text
                            .section_structures
                            .get(sp.section as usize)
                            .unwrap_or(&empty_structure);
                        let txt = format_span_markdown(sents, structure, &sp);
                        let raw_chars = slice_span(sents, &sp).chars().count() as u32;
                        if !txt.is_empty() && turn.chars_read + raw_chars <= turn.max_chars {
                            let spans_for_sec = turn.authorized.get(&sp.section).map(Vec::as_slice).unwrap_or(&[]);
                            let label = safe_section_label(&text, sp.section, spans_for_sec, is_whole, &request.ui_lang);
                            turn.chars_read = turn.chars_read.saturating_add(raw_chars);
                            turn.register_evidence(sp, label, txt);
                        }
                    }
                }
            }
        }

        // 3. Route-specific pre-gathering (ChapterRecap & PlainTextGuided).
        let mut clarification_prompt = None;
        if resume {
            gather_resume_evidence(&mut turn);
        }

        match route {
            CompanionRoute::NeedClarification => {
                clarification_prompt = Some(match (resume, request.ui_lang.as_str()) {
                    (true, "en") => "There are no confirmed passages up to this position yet. Select a passage you remember to start there.".into(),
                    (true, "zh-Hant") => "這個位置之前還沒有已確認的閱讀片段。可以選一段記得的原文，從那裡接著問。".into(),
                    (true, _) => "这个位置之前还没有已确认的阅读片段。可以选一段记得的原文，从那里接着问。".into(),
                    (false, "en") => "Which sentence or passage are you referring to? Select it on the page or mention a name or phrase.".into(),
                    (false, "zh-Hant") => "你想問哪一句或哪一段？可以在書頁上劃選，或直接說出詞句、人名。".into(),
                    (false, _) => "你想问哪一句或哪一段？可以在书页上划选，或直接说出词句、人名。".into(),
                });
            }
            CompanionRoute::ChapterRecap => {
                gather_chapter_recap_evidence(&mut turn);
            }
            CompanionRoute::PlainTextGuided => {
                if !text.has_readable_text {
                    turn.coverage_note = Some(match request.ui_lang.as_str() {
                        "en" => "Current material has no aligned text; citations are unavailable.".into(),
                        "zh-Hant" => "目前材料尚無對齊正文，僅提供背景說明。".into(),
                        _ => "当前材料暂无对齐正文，仅提供背景说明。".into(),
                    });
                } else if !resume && question_needs_book_lookup(
                    &request.question,
                    request.action_kind.as_deref(),
                    has_selection,
                    strict_text_only,
                ) {
                    gather_plain_text_evidence(&mut turn, &kept_priors);
                }
            }
            CompanionRoute::DirectSelection | CompanionRoute::ToolLoop => {}
        }

        let book_title = self
            .summary(&request.book_id)
            .map(|s| s.title)
            .unwrap_or_else(|_| text.manifest.title.clone());

        let mut system_prompt = build_system_prompt(
            &book_title,
            request.scope,
            &scope_label,
            strict_text_only,
            route,
            text.has_readable_text,
            &request.ui_lang,
            request.global_prompt.as_deref(),
        );

        if resume {
            system_prompt.push_str(if request.ui_lang == "en" {
                "\nHelp the reader resume. In one to three short points, recall the last supported event or argument. Cite each point. Use the recent excerpts first. Look up earlier passages only when needed to understand a reference. Respect any topic specified by the reader."
            } else {
                "\n帮读者接回上次的思路。优先用最近读过的片段，小说讲人物正在做什么，非虚构讲正在讨论的问题和论点。用一到三条短句，每条附出处。遇到确实影响理解的指代才查更早的原文。读者点名的话题优先。"
            });
        }

        let display_selection = clamped_selection
            .and_then(|sp| {
                let sents = text.sentences.get(sp.section as usize)?;
                let structure = text.section_structures.get(sp.section as usize).unwrap_or(&empty_structure);
                Some(format_span_markdown(sents, structure, &sp))
            })
            .or_else(|| request.selection_text.clone());

        let outline_block = if route == CompanionRoute::ToolLoop && !turn.authorized.is_empty() {
            build_book_outline_block(
                &text,
                &turn.authorized,
                is_whole,
                request.anchor.map(|a| a.section),
                &turn.marks,
                &turn.chapter_summaries,
                &request.ui_lang,
            )
        } else {
            None
        };

        let user_prompt = build_user_prompt(
            &request.question,
            outline_block.as_deref(),
            display_selection.as_deref(),
            &turn.evidences,
            turn.coverage_note.as_deref(),
            &request.ui_lang,
        );

        let tools = if route == CompanionRoute::ToolLoop {
            tool_specs(&request.ui_lang)
        } else {
            Vec::new()
        };

        let max_output_tokens = match route {
            CompanionRoute::ChapterRecap => 2048,
            _ if matches!(request.action_kind.as_deref(), Some("recap" | "characters" | "quiz")) => 1536,
            _ => 1024,
        };

        let presentation_mode = choose_presentation_mode(
            &request.question,
            request.action_kind.as_deref(),
            request.scope,
            route,
            has_selection,
            strict_text_only,
        );
        let (idle_timeout_ms, total_timeout_ms) = if request.is_cloud_model {
            (DEFAULT_CLOUD_IDLE_TIMEOUT_MS, DEFAULT_CLOUD_TOTAL_TIMEOUT_MS)
        } else {
            (DEFAULT_LOCAL_IDLE_TIMEOUT_MS, DEFAULT_LOCAL_TOTAL_TIMEOUT_MS)
        };

        let initial_evidence = turn.evidences.clone();
        let coverage_note = turn.coverage_note.clone();

        // Store active turn (evicting oldest if table grows beyond MAX_ACTIVE_TURNS).
        {
            let mut turns = lock(&self.companion.turns);
            if turns.len() >= MAX_ACTIVE_TURNS {
                if let Some(oldest_id) = turns
                    .iter()
                    .min_by_key(|(_, t)| t.created_seq)
                    .map(|(k, _)| k.clone())
                {
                    turns.remove(&oldest_id);
                }
            }
            turns.insert(turn_id.clone(), turn);
        }

        Ok(CompanionTurnPlan {
            turn_id,
            attempt_id: request.attempt_id,
            revision: text.revision.clone(),
            effective_scope: request.scope,
            scope_label,
            strict_text_only,
            route,
            presentation_mode,
            clarification_prompt,
            needs_legacy_confirm: !is_whole && cov.needs_legacy_confirm,
            legacy_breakpoint: if is_whole { None } else { cov.legacy_breakpoint },
            has_coverage_conflict: !is_whole && cov.has_conflict,
            has_readable_text: text.has_readable_text,
            system_prompt,
            user_prompt,
            history_messages,
            tools,
            initial_evidence,
            max_tool_rounds: budget_spec.ceil_max_rounds,
            max_tool_calls: budget_spec.soft_max_calls,
            max_model_generations: budget_spec.max_model_generations,
            idle_timeout_ms,
            total_timeout_ms,
            max_output_tokens,
            coverage_note,
            covered_ranges_summary,
        })
    }

    /// Pre-send real-time intersection & generation-budget gate (spec §6).
    ///
    /// Computes `frozen_turn_scope ∩ current_effective_scope`, checks book existence, text
    /// revision match, live evidence coverage & text fingerprints, and the hard 4-generation cap.
    /// When `consume_generation` is true and allowed, increments `model_generations_used`.
    pub fn companion_preflight_turn(
        &self,
        turn_id: String,
        consume_generation: bool,
    ) -> Result<CompanionPreflightResult> {
        let live_check = self.verify_turn_live_intersection(&turn_id);
        let mut turns = lock(&self.companion.turns);
        let Some(turn) = turns.get_mut(&turn_id) else {
            return Ok(CompanionPreflightResult {
                allowed: false,
                reason: Some("turn_not_found".into()),
                generations_used: 0,
                max_generations: DEFAULT_MAX_MODEL_GENERATIONS,
                remaining_generations: 0,
            });
        };

        let live_check = if turn.cancelled || turn.finished { Err("cancelled") } else { live_check };
        if let Err(reason) = live_check {
            turn.cancelled = true;
            turn.cursors.clear();
            turn.passages.clear();
            return Ok(CompanionPreflightResult {
                allowed: false,
                reason: Some(reason.into()),
                generations_used: turn.model_generations_used,
                max_generations: turn.max_model_generations,
                remaining_generations: turn.max_model_generations.saturating_sub(turn.model_generations_used),
            });
        }

        if turn.protocol_error {
            return Ok(CompanionPreflightResult {
                allowed: false,
                reason: Some("protocol_error".into()),
                generations_used: turn.model_generations_used,
                max_generations: turn.max_model_generations,
                remaining_generations: turn.max_model_generations.saturating_sub(turn.model_generations_used),
            });
        }

        if consume_generation && turn.model_generations_used >= turn.max_model_generations {
            return Ok(CompanionPreflightResult {
                allowed: false,
                reason: Some("generation_limit_reached".into()),
                generations_used: turn.model_generations_used,
                max_generations: turn.max_model_generations,
                remaining_generations: 0,
            });
        }

        if consume_generation {
            turn.model_generations_used += 1;
        }
        Ok(CompanionPreflightResult {
            allowed: true,
            reason: None,
            generations_used: turn.model_generations_used,
            max_generations: turn.max_model_generations,
            remaining_generations: turn.max_model_generations.saturating_sub(turn.model_generations_used),
        })
    }

    /// Validates a single buffered streaming paragraph against live-verified evidence in `turn_id` (spec §6).
    pub fn companion_validate_segment(
        &self,
        turn_id: String,
        segment_text: String,
    ) -> Result<CompanionSegmentCheck> {
        self.verify_turn_live_intersection(&turn_id).map_err(CoreError::not_found)?;
        let turns = lock(&self.companion.turns);
        let Some(turn) = turns.get(&turn_id) else {
            return Err(CoreError::not_found("companion turn"));
        };
        if turn.cancelled || turn.finished {
            return Err(CoreError::not_found("inactive companion turn"));
        }
        let live_ids = turn.evidences.iter().map(|ev| ev.evidence_id.clone()).collect();
        Ok(validate_segment_text(&segment_text, &turn.evidences, &live_ids))
    }

    /// Executes a read-only companion tool (`search_book`, `read_passage`, `list_sections`)
    /// strictly inside the live intersection of `turn_id`'s frozen `TurnScope` and current scope.
    ///
    /// - Duplicate `call_id` with identical `(tool_name, args)` reuses cached result without consuming budget.
    /// - Duplicate `call_id` with DIFFERENT `(tool_name, args)` triggers `ProtocolError` and terminates loop (spec §6).
    /// - Cancelled, deleted, revision-changed, or narrowed turns reject all tool calls immediately.
    pub fn companion_run_tool(
        &self,
        turn_id: String,
        call_id: String,
        tool_name: String,
        args_json: String,
    ) -> Result<CompanionToolResult> {
        // Real-time intersection check BEFORE tool execution (never locks `store` while holding `turns`).
        let live_inter = self.verify_turn_live_intersection(&turn_id);
        let term_index_opt: Option<Arc<TermIndex>> = if tool_name == "search_book" && live_inter.is_ok() {
            let text_opt = lock(&self.companion.turns).get(&turn_id).map(|t| t.text.clone());
            text_opt.and_then(|t| load_or_build_term_index(self, &t))
        } else {
            None
        };
        let alias_queries: Vec<String> = Vec::new();

        let mut turns = lock(&self.companion.turns);
        let Some(turn) = turns.get_mut(&turn_id) else {
            return Ok(CompanionToolResult {
                call_id,
                tool_name,
                status: CompanionToolStatus::Cancelled,
                result_json: json!({ "error": "turn_not_found_or_expired" }).to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: false,
            });
        };

        if let Err(reason) = live_inter {
            turn.cancelled = true;
            turn.cursors.clear();
            turn.passages.clear();
            return Ok(CompanionToolResult {
                call_id,
                tool_name,
                status: CompanionToolStatus::Cancelled,
                result_json: json!({ "error": reason }).to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: false,
            });
        }

        if turn.cancelled || turn.finished {
            return Ok(CompanionToolResult {
                call_id,
                tool_name,
                status: CompanionToolStatus::Cancelled,
                result_json: json!({ "error": "turn_cancelled" }).to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: false,
            });
        }

        let args: Value = match serde_json::from_str(if args_json.trim().is_empty() { "{}" } else { &args_json }) {
            Ok(v) => v,
            Err(_) => {
                return Ok(CompanionToolResult {
                    call_id,
                    tool_name,
                    status: CompanionToolStatus::InvalidArgs,
                    result_json: json!({ "error": "invalid_json_arguments" }).to_string(),
                    status_label: String::new(),
                    new_evidence: Vec::new(),
                    budget_exhausted: false,
                });
            }
        };

        // Spec §6: Duplicate callId with IDENTICAL tool & args reuses cached result;
        // duplicate callId with DIFFERENT tool or args is a protocol error ending the tool loop!
        if !call_id.is_empty() {
            if let Some((cached_tool, cached_args, cached_res)) = turn.call_cache.get(&call_id) {
                if cached_tool == &tool_name && cached_args == &args {
                    return Ok(cached_res.clone());
                } else {
                    turn.protocol_error = true;
                    return Ok(CompanionToolResult {
                        call_id,
                        tool_name,
                        status: CompanionToolStatus::ProtocolError,
                        result_json: json!({
                            "error": "duplicate_call_id_with_different_arguments",
                            "message": "Protocol error: callId reused with mismatched tool or arguments."
                        })
                        .to_string(),
                        status_label: String::new(),
                        new_evidence: Vec::new(),
                        budget_exhausted: true,
                    });
                }
            }
        }

        if turn.tool_calls_used >= turn.max_tool_calls {
            let res = CompanionToolResult {
                call_id: call_id.clone(),
                tool_name: tool_name.clone(),
                status: CompanionToolStatus::BudgetExhausted,
                result_json: json!({
                    "error": "tool_budget_exhausted",
                    "message": "Tool call budget reached; answer using the evidence already collected."
                })
                .to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: true,
            };
            if !call_id.is_empty() {
                turn.call_cache.insert(call_id, (tool_name, args, res.clone()));
            }
            return Ok(res);
        }

        turn.tool_calls_used += 1;

        let res = match tool_name.as_str() {
            "search_book" => self.exec_search_book(turn, &call_id, &args, &alias_queries, term_index_opt.as_deref()),
            "read_passage" => self.exec_read_passage(turn, &call_id, &args),
            "list_sections" => self.exec_list_sections(turn, &call_id, &args),
            _ => CompanionToolResult {
                call_id: call_id.clone(),
                tool_name: tool_name.clone(),
                status: CompanionToolStatus::InvalidArgs,
                result_json: json!({ "error": "unknown_tool" }).to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: false,
            },
        };

        if !call_id.is_empty() {
            turn.call_cache.insert(call_id, (tool_name, args, res.clone()));
        }
        Ok(res)
    }

    /// Validates a model reply against the live-verified evidence registered in `turn_id`.
    pub fn companion_validate_answer(&self, turn_id: String, raw_answer: String) -> Result<CompanionValidatedAnswer> {
        self.verify_turn_live_intersection(&turn_id).map_err(CoreError::not_found)?;
        let turns = lock(&self.companion.turns);
        let Some(turn) = turns.get(&turn_id) else {
            return Err(CoreError::not_found("companion turn"));
        };
        if turn.cancelled || turn.finished {
            return Err(CoreError::not_found("inactive companion turn"));
        }
        let live_ids = turn.evidences.iter().map(|ev| ev.evidence_id.clone()).collect();
        let mut answer = validate_answer_text(
            &raw_answer,
            &turn.evidences,
            &live_ids,
            turn.scope,
            &turn.scope_label,
            &turn.question,
            &turn.ui_lang,
        );
        let repair_budget_spent = answer.needs_repair && turn.model_generations_used >= turn.max_model_generations;
        if turn.tool_calls_used > 0 && (answer.clean_text.is_empty() || repair_budget_spent) {
            // A final tool request can have no prose, and an invalid citation may arrive
            // after the last repair opportunity. Return only independently verified sources.
            answer.needs_repair = false;
            answer.repair_prompt = None;
            answer.follow_ups.clear();
            let has_sources = !turn.evidences.is_empty();
            answer.clean_text = match (turn.ui_lang.as_str(), has_sources) {
                ("en", true) => "I found passages but couldn't verify a full answer. You can check the sources or narrow the question.",
                ("en", false) => "I couldn't verify this in the passages searched. Try a name or select a nearby sentence.",
                ("zh-Hant", true) => "找到了一些原文，但還不足以確認完整答案。可以先核對出處，或縮小問題再查。",
                ("zh-Hant", false) => "這次查過的片段裡還沒找到依據。可以換個人名，或選中附近的一句接著問。",
                (_, true) => "找到了一些原文，但还不足以确认完整答案。可以先核对出处，或缩小问题再查。",
                (_, false) => "这次查过的片段里还没找到依据。可以换个人名，或选中附近的一句接着问。",
            }.into();
            answer.cited_evidence = turn.evidences.iter().take(3).cloned().collect();
            for evidence in &answer.cited_evidence {
                answer.clean_text.push_str(&format!(" [{}]", evidence.evidence_id));
            }
        }
        Ok(answer)
    }

    /// Marks `turn_id` finished, invalidates continuation cursors, and returns the final report.
    pub fn companion_finish_turn(&self, turn_id: String) -> Result<CompanionTurnReport> {
        self.verify_turn_live_intersection(&turn_id).map_err(CoreError::not_found)?;
        let mut turns = lock(&self.companion.turns);
        let Some(turn) = turns.get_mut(&turn_id) else {
            return Err(CoreError::not_found("companion turn"));
        };
        if turn.cancelled || turn.finished {
            return Err(CoreError::not_found("inactive companion turn"));
        }
        turn.finished = true;
        turn.cursors.clear();
        Ok(CompanionTurnReport {
            turn_id: turn.turn_id.clone(),
            effective_scope: turn.scope,
            scope_label: turn.scope_label.clone(),
            tool_calls_used: turn.tool_calls_used,
            chars_read: turn.chars_read,
            evidence: turn.evidences.clone(),
            coverage_note: turn.coverage_note.clone(),
        })
    }

    /// Cancels `turn_id` immediately and invalidates all cursors so late responses cannot revive it.
    pub fn companion_cancel_turn(&self, turn_id: String) -> Result<()> {
        let mut turns = lock(&self.companion.turns);
        if let Some(turn) = turns.get_mut(&turn_id) {
            turn.cancelled = true;
            turn.cursors.clear();
            turn.passages.clear();
        }
        Ok(())
    }
}

impl YuyueCore {
    /// Computes the live intersection `frozen_turn_scope ∩ current_effective_scope` and validates
    /// that the book still exists, its text revision matches, persistent whole-book wasn't revoked,
    /// and every already-attached evidence span + text fingerprint remains strictly inside the
    /// intersection (spec §6). Never holds `turns` lock while accessing `store`.
    fn verify_turn_live_intersection(&self, turn_id: &str) -> std::result::Result<BTreeMap<u32, Vec<TextSpan>>, &'static str> {
        let snap = {
            let turns = lock(&self.companion.turns);
            let Some(turn) = turns.get(turn_id) else {
                return Err("turn_not_found");
            };
            if turn.cancelled || turn.finished {
                return Err("cancelled");
            }
            (
                turn.book_id.clone(),
                turn.text.revision.digest.clone(),
                turn.scope,
                turn.is_whole(),
                turn.selection_span,
                turn.authorized.clone(),
                turn.evidences.clone(),
            )
        };
        let (book_id, rev_digest, scope, is_whole, sel_span, frozen_auth, evidences) = snap;
        if is_book_deleted(self, &book_id) {
            return Err("book_deleted");
        }
        let Ok(cur_text) = load_book_text(self, &book_id) else {
            return Err("unreadable");
        };
        if cur_text.revision.digest != rev_digest {
            return Err("revision_changed");
        }
        if scope == CompanionScope::WholeBook && !whole_book_pref(self, &book_id).unwrap_or(false) {
            return Err("scope_narrowed");
        }
        let current_eff = if is_whole {
            full_book_authorized(&cur_text)
        } else {
            let Ok(cov) = load_effective_coverage(self, &cur_text) else {
                return Err("unreadable");
            };
            let mut m = cov.by_section;
            if let Some(sel) = sel_span {
                if let Some(sents) = cur_text.sentences.get(sel.section as usize) {
                    let merged = match m.get(&sel.section) {
                        Some(ex) => union_spans(sel.section, ex, &[sel], sents),
                        None => normalize_spans(sel.section, vec![sel], sents),
                    };
                    if !merged.is_empty() {
                        m.insert(sel.section, merged);
                    }
                }
            }
            m
        };
        let inter = intersect_section_maps(&frozen_auth, &current_eff);
        // Messages can contain prior answers and search previews without citation IDs.
        if inter != frozen_auth {
            return Err("scope_narrowed");
        }
        for ev in &evidences {
            if !span_covered_by_map(&inter, &ev.span) {
                return Err("scope_narrowed");
            }
            let Some(sents) = cur_text.sentences.get(ev.span.section as usize) else {
                return Err("revision_changed");
            };
            let live_txt = slice_span(sents, &ev.span);
            let live_fp = blake3::hash(live_txt.as_bytes()).to_hex()[..12].to_string();
            if live_fp != ev.fingerprint {
                return Err("revision_changed");
            }
        }
        Ok(inter)
    }

    fn exec_search_book(
        &self,
        turn: &mut ActiveTurn,
        call_id: &str,
        args: &Value,
        alias_queries: &[String],
        term_index: Option<&TermIndex>,
    ) -> CompanionToolResult {
        let mut requested_queries: Vec<String> = Vec::new();
        if let Some(q) = args.get("query").and_then(Value::as_str).map(str::trim).filter(|s| !s.is_empty()) {
            requested_queries.push(q.to_string());
        }
        if let Some(arr) = args.get("queries").and_then(Value::as_array) {
            for item in arr {
                if let Some(s) = item.as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    if !requested_queries.iter().any(|x| x.eq_ignore_ascii_case(s)) {
                        requested_queries.push(s.to_string());
                    }
                    if requested_queries.len() >= 4 {
                        break;
                    }
                }
            }
        }
        let status_label = status_label_searching(turn.scope, &turn.ui_lang);
        if requested_queries.is_empty() {
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "search_book".into(),
                status: CompanionToolStatus::InvalidArgs,
                result_json: json!({ "error": "empty_query" }).to_string(),
                status_label,
                new_evidence: Vec::new(),
                budget_exhausted: false,
            };
        }
        if !turn.text.has_readable_text {
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "search_book".into(),
                status: CompanionToolStatus::Unreadable,
                result_json: json!({ "error": "no_readable_text", "hits": [] }).to_string(),
                status_label,
                new_evidence: Vec::new(),
                budget_exhausted: false,
            };
        }

        let primary_query = requested_queries[0].as_str();
        let mut combined_aliases: Vec<String> = requested_queries[1..].to_vec();
        for a in alias_queries {
            let t = a.trim();
            if !t.is_empty() && !combined_aliases.iter().any(|x| x.eq_ignore_ascii_case(t)) {
                combined_aliases.push(t.to_string());
            }
        }

        let section_limit = args.get("section").and_then(Value::as_u64).map(|v| v as u32);
        let alias_key = combined_aliases.join(",");
        let cache_key = format!(
            "{}|{}|{}|{}|{}|{}",
            turn.book_id,
            turn.text.revision.digest,
            turn.scope_fingerprint,
            section_limit.map(|s| s.to_string()).unwrap_or_default(),
            primary_query.to_lowercase(),
            alias_key.to_lowercase()
        );

        let summary = {
            let cached = lock(&self.companion.search_cache).get(&cache_key).cloned();
            if let Some(s) = cached {
                s
            } else {
                let computed = search_authorized_detailed(
                    &turn.text,
                    &turn.authorized,
                    turn.is_whole(),
                    primary_query,
                    &combined_aliases,
                    term_index,
                    section_limit,
                    turn.anchor,
                    &turn.ui_lang,
                );
                let mut cache = lock(&self.companion.search_cache);
                if cache.len() >= MAX_SEARCH_CACHE_ENTRIES {
                    cache.clear();
                }
                cache.insert(cache_key, computed.clone());
                computed
            }
        };

        if summary.hits.is_empty() {
            turn.consecutive_no_hits = turn.consecutive_no_hits.saturating_add(1);
            turn.last_read_was_duplicate = false;
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "search_book".into(),
                status: CompanionToolStatus::NoHits,
                // Never reveal count of hits outside the authorized scope!
                result_json: json!({ "hits": [], "budget": turn.budget_json() }).to_string(),
                status_label,
                new_evidence: Vec::new(),
                budget_exhausted: turn.is_budget_exhausted(),
            };
        }

        turn.consecutive_no_hits = 0;
        turn.last_read_was_duplicate = false;
        turn.maybe_promote_tier(summary.by_section.len(), false);

        let mut json_hits = Vec::with_capacity(summary.hits.len());
        for hit in summary.hits {
            let passage_id = turn.register_passage(hit.span);
            let mut obj = serde_json::Map::new();
            obj.insert("passageId".into(), json!(passage_id));
            obj.insert("section".into(), json!(hit.section));
            obj.insert("sectionLabel".into(), json!(hit.section_label));
            if let Some(sub) = hit.subheading {
                obj.insert("subheading".into(), json!(sub));
            }
            obj.insert("preview".into(), json!(hit.preview));
            json_hits.push(Value::Object(obj));
        }

        let mut payload = serde_json::Map::new();
        payload.insert("hits".into(), Value::Array(json_hits));
        if summary.by_section.len() > 1 {
            let dist: Vec<Value> = summary
                .by_section
                .iter()
                .map(|b| {
                    json!({
                        "section": b.section,
                        "label": b.section_label,
                        "count": b.count
                    })
                })
                .collect();
            payload.insert("bySection".into(), Value::Array(dist));
        }
        payload.insert("budget".into(), turn.budget_json());

        CompanionToolResult {
            call_id: call_id.to_string(),
            tool_name: "search_book".into(),
            status: CompanionToolStatus::Ok,
            result_json: Value::Object(payload).to_string(),
            status_label,
            new_evidence: Vec::new(),
            budget_exhausted: turn.is_budget_exhausted(),
        }
    }

    fn exec_read_passage(&self, turn: &mut ActiveTurn, call_id: &str, args: &Value) -> CompanionToolResult {
        if !turn.text.has_readable_text {
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "read_passage".into(),
                status: CompanionToolStatus::Unreadable,
                result_json: json!({ "error": "no_readable_text" }).to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: false,
            };
        }

        let remaining_chars = turn.max_chars.saturating_sub(turn.chars_read) as usize;
        if remaining_chars == 0 {
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "read_passage".into(),
                status: CompanionToolStatus::BudgetExhausted,
                result_json: json!({
                    "error": "char_budget_exhausted",
                    "message": "Character budget reached; answer using the evidence already read."
                })
                .to_string(),
                status_label: String::new(),
                new_evidence: Vec::new(),
                budget_exhausted: true,
            };
        }

        let requested_dir = match args.get("direction").and_then(Value::as_str) {
            Some("forward") => ReadDirection::Forward,
            Some("backward") => ReadDirection::Backward,
            _ => ReadDirection::Around,
        };

        // Batch passage reading (`passageIds: ["p1", "p3"]`, up to 4 in one call).
        if let Some(pid_arr) = args.get("passageIds").and_then(Value::as_array) {
            let mut seen_pids: HashSet<&str> = HashSet::new();
            let pids: Vec<&str> = pid_arr
                .iter()
                .filter_map(Value::as_str)
                .filter(|s| !s.is_empty() && seen_pids.insert(*s))
                .take(4)
                .collect();
            if !pids.is_empty() {
                let mut items = Vec::with_capacity(pids.len());
                let mut new_ev = Vec::new();
                let mut newly_added_count = 0usize;
                let mut emitted_spans: Vec<TextSpan> = Vec::new();
                let mut last_label = String::new();
                for pid in pids {
                    let rem = turn.max_chars.saturating_sub(turn.chars_read) as usize;
                    if rem == 0 {
                        break;
                    }
                    let Some(sp) = turn.passages.get(pid).copied() else { continue };
                    let focus = match requested_dir {
                        ReadDirection::Backward => sp.end,
                        _ => sp.start,
                    };
                    let slice_budget = rem.min(SINGLE_PASSAGE_SLICE_CHARS);
                    let Some(slice) = read_authorized_passage(
                        &turn.text,
                        &turn.authorized,
                        turn.is_whole(),
                        sp.section,
                        focus,
                        requested_dir,
                        slice_budget,
                        &turn.ui_lang,
                    ) else {
                        continue;
                    };
                    if emitted_spans.iter().any(|prev| span_contains_span(prev, &slice.span)) {
                        continue;
                    }
                    emitted_spans.push(slice.span);
                    turn.chars_read = turn.chars_read.saturating_add(slice.char_count);
                    let budget_left = turn.max_chars > turn.chars_read;
                    let next_cursor = if budget_left {
                        slice.next_point.map(|pt| {
                            turn.register_cursor(CursorTarget { section: slice.section, point: pt, direction: ReadDirection::Forward })
                        })
                    } else {
                        None
                    };
                    let prev_cursor = if budget_left {
                        slice.prev_point.map(|pt| {
                            turn.register_cursor(CursorTarget { section: slice.section, point: pt, direction: ReadDirection::Backward })
                        })
                    } else {
                        None
                    };
                    last_label = slice.section_label.clone();
                    let (ev, is_new) = turn.register_evidence_tracked(
                        slice.span,
                        slice.section_label.clone(),
                        slice.text.clone(),
                    );
                    if is_new {
                        newly_added_count += 1;
                    }
                    items.push(Self::concise_passage_json(
                        &ev,
                        next_cursor,
                        prev_cursor,
                        slice.truncated_by_hole,
                        !budget_left || slice.truncated_by_budget,
                        None,
                    ));
                    new_ev.push(ev);
                }
                if items.is_empty() {
                    turn.last_read_was_duplicate = false;
                    return CompanionToolResult {
                        call_id: call_id.to_string(),
                        tool_name: "read_passage".into(),
                        status: CompanionToolStatus::NoHits,
                        result_json: json!({ "error": "target_unavailable_in_scope", "budget": turn.budget_json() }).to_string(),
                        status_label: status_label_searching(turn.scope, &turn.ui_lang),
                        new_evidence: Vec::new(),
                        budget_exhausted: turn.is_budget_exhausted(),
                    };
                }
                if newly_added_count > 0 {
                    turn.consecutive_no_hits = 0;
                    turn.consecutive_zero_gain_reads = 0;
                    turn.last_read_was_duplicate = false;
                    turn.maybe_promote_tier(0, true);
                } else {
                    turn.consecutive_zero_gain_reads = turn.consecutive_zero_gain_reads.saturating_add(1);
                    turn.last_read_was_duplicate = true;
                }
                let status_label = status_label_reading(&last_label, &turn.ui_lang);
                return CompanionToolResult {
                    call_id: call_id.to_string(),
                    tool_name: "read_passage".into(),
                    status: CompanionToolStatus::Ok,
                    result_json: json!({ "passages": items, "budget": turn.budget_json() }).to_string(),
                    status_label,
                    new_evidence: new_ev,
                    budget_exhausted: turn.is_budget_exhausted(),
                };
            }
        }

        // Resolve single target (cursor > passageId > anchor > section).
        let resolved: Option<(u32, TextPoint, ReadDirection)> = if let Some(cur_id) = args.get("cursor").and_then(Value::as_str) {
            turn.cursors.get(cur_id).map(|c| (c.section, c.point, c.direction))
        } else if let Some(pid) = args.get("passageId").and_then(Value::as_str) {
            turn.passages.get(pid).map(|sp| {
                let pt = match requested_dir {
                    ReadDirection::Backward => sp.end,
                    _ => sp.start,
                };
                (sp.section, pt, requested_dir)
            })
        } else if let Some(anchor_kind) = args.get("anchor").and_then(Value::as_str) {
            match anchor_kind {
                "selection" => turn.selection_span.map(|sp| (sp.section, sp.start, requested_dir)),
                "current" => turn
                    .anchor
                    .and_then(|pos| clamp_anchor_point(&turn.text, &turn.authorized, pos))
                    .map(|(sec, pt)| (sec, pt, requested_dir)),
                _ => None,
            }
        } else if let Some(sec) = args.get("section").and_then(Value::as_u64).map(|v| v as u32) {
            turn.authorized
                .get(&sec)
                .and_then(|spans| spans.first())
                .map(|sp| (sec, sp.start, ReadDirection::Forward))
        } else {
            None
        };

        let Some((section, focus, dir)) = resolved else {
            turn.last_read_was_duplicate = false;
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "read_passage".into(),
                status: CompanionToolStatus::NoHits,
                result_json: json!({ "error": "target_unavailable_in_scope", "budget": turn.budget_json() }).to_string(),
                status_label: status_label_searching(turn.scope, &turn.ui_lang),
                new_evidence: Vec::new(),
                budget_exhausted: turn.is_budget_exhausted(),
            };
        };

        let slice_budget = remaining_chars.min(SINGLE_PASSAGE_SLICE_CHARS);
        let Some(slice) = read_authorized_passage(
            &turn.text,
            &turn.authorized,
            turn.is_whole(),
            section,
            focus,
            dir,
            slice_budget,
            &turn.ui_lang,
        ) else {
            turn.last_read_was_duplicate = false;
            return CompanionToolResult {
                call_id: call_id.to_string(),
                tool_name: "read_passage".into(),
                status: CompanionToolStatus::NoHits,
                result_json: json!({ "error": "passage_empty_or_unauthorized", "budget": turn.budget_json() }).to_string(),
                status_label: status_label_searching(turn.scope, &turn.ui_lang),
                new_evidence: Vec::new(),
                budget_exhausted: turn.is_budget_exhausted(),
            };
        };

        turn.chars_read = turn.chars_read.saturating_add(slice.char_count);
        let status_label = status_label_reading(&slice.section_label, &turn.ui_lang);
        let (ev, is_new) = turn.register_evidence_tracked(slice.span, slice.section_label.clone(), slice.text.clone());
        if is_new {
            turn.consecutive_no_hits = 0;
            turn.consecutive_zero_gain_reads = 0;
            turn.last_read_was_duplicate = false;
            turn.maybe_promote_tier(0, true);
        } else {
            turn.consecutive_zero_gain_reads = turn.consecutive_zero_gain_reads.saturating_add(1);
            turn.last_read_was_duplicate = true;
        }
        let budget_left = turn.max_chars > turn.chars_read;

        let next_cursor = if budget_left {
            slice.next_point.map(|pt| {
                turn.register_cursor(CursorTarget { section: slice.section, point: pt, direction: ReadDirection::Forward })
            })
        } else {
            None
        };
        let prev_cursor = if budget_left {
            slice.prev_point.map(|pt| {
                turn.register_cursor(CursorTarget { section: slice.section, point: pt, direction: ReadDirection::Backward })
            })
        } else {
            None
        };

        let result_json = Self::concise_passage_json(
            &ev,
            next_cursor,
            prev_cursor,
            slice.truncated_by_hole,
            !budget_left || slice.truncated_by_budget,
            Some(turn.budget_json()),
        )
        .to_string();

        CompanionToolResult {
            call_id: call_id.to_string(),
            tool_name: "read_passage".into(),
            status: CompanionToolStatus::Ok,
            result_json,
            status_label,
            new_evidence: vec![ev],
            budget_exhausted: turn.is_budget_exhausted(),
        }
    }

    /// Formats one passage result concisely (omitting machine coordinates and empty optional flags).
    fn concise_passage_json(
        ev: &CompanionEvidence,
        next_cursor: Option<String>,
        prev_cursor: Option<String>,
        truncated_by_hole: bool,
        truncated_by_budget: bool,
        budget: Option<Value>,
    ) -> Value {
        let mut obj = serde_json::Map::new();
        obj.insert("evidenceId".into(), json!(ev.evidence_id));
        obj.insert("sectionLabel".into(), json!(ev.section_label));
        obj.insert("text".into(), json!(ev.text));
        if let Some(nc) = next_cursor {
            obj.insert("nextCursor".into(), json!(nc));
        }
        if let Some(pc) = prev_cursor {
            obj.insert("prevCursor".into(), json!(pc));
        }
        obj.insert("truncatedByHole".into(), json!(truncated_by_hole));
        if truncated_by_budget {
            obj.insert("truncatedByBudget".into(), json!(true));
        }
        if let Some(b) = budget {
            obj.insert("budget".into(), b);
        }
        Value::Object(obj)
    }

    fn exec_list_sections(&self, turn: &mut ActiveTurn, call_id: &str, args: &Value) -> CompanionToolResult {
        let status_label = status_label_sections(turn.scope, &turn.ui_lang);
        let offset = args
            .get("cursor")
            .and_then(Value::as_str)
            .and_then(|c| c.parse::<usize>().ok())
            .unwrap_or(0);

        let all_entries: Vec<(u32, Vec<TextSpan>)> = turn
            .authorized
            .iter()
            .map(|(&sec, spans)| (sec, spans.clone()))
            .collect();

        const PAGE_SIZE: usize = 12;
        let current_sec = turn.anchor.map(|a| a.section);
        turn.last_read_was_duplicate = false;
        let page = all_entries.iter().skip(offset).take(PAGE_SIZE);
        let mut items = Vec::new();
        for (sec, spans) in page {
            let sk = build_section_skeleton(
                &turn.text,
                *sec,
                spans,
                turn.is_whole(),
                current_sec,
                &turn.marks,
                &turn.chapter_summaries,
                &turn.ui_lang,
            );
            let mut passage_ids = Vec::new();
            for sp in spans.iter().take(4) {
                passage_ids.push(turn.register_passage(*sp));
            }
            let mut obj = serde_json::Map::new();
            obj.insert("section".into(), json!(sk.section));
            obj.insert("sectionLabel".into(), json!(sk.label));
            obj.insert("coverage".into(), json!(if sk.full { "full" } else { "partial" }));
            obj.insert("readChars".into(), json!(sk.read_chars));
            if sk.is_current {
                obj.insert("current".into(), json!(true));
            }
            if let Some(summary) = sk.summary {
                obj.insert("summary".into(), json!(summary));
            }
            if !sk.subheadings.is_empty() {
                obj.insert("subheadings".into(), json!(sk.subheadings));
            }
            if !sk.keywords.is_empty() {
                obj.insert("keywords".into(), json!(sk.keywords));
            }
            if sk.mark_count > 0 {
                obj.insert("markCount".into(), json!(sk.mark_count));
            }
            obj.insert("passageIds".into(), json!(passage_ids));
            items.push(Value::Object(obj));
        }

        let mut payload = serde_json::Map::new();
        payload.insert("sections".into(), Value::Array(items));
        if offset + PAGE_SIZE < all_entries.len() {
            payload.insert("nextCursor".into(), json!((offset + PAGE_SIZE).to_string()));
        }
        payload.insert("budget".into(), turn.budget_json());

        CompanionToolResult {
            call_id: call_id.to_string(),
            tool_name: "list_sections".into(),
            status: CompanionToolStatus::Ok,
            result_json: Value::Object(payload).to_string(),
            status_label,
            new_evidence: Vec::new(),
            budget_exhausted: turn.is_budget_exhausted(),
        }
    }
}

/// Seed the answer with recent excerpts, leaving room for optional earlier lookups.
fn gather_resume_evidence(turn: &mut ActiveTurn) {
    let recent = turn.authorized.values().rev().flat_map(|spans| spans.iter().rev()).take(3);
    let mut slices = Vec::new();
    let mut remaining = (turn.max_chars as usize / 2).min(1000);
    for span in recent {
        if remaining == 0 {
            break;
        }
        if let Some(slice) = read_authorized_passage(
            &turn.text, &turn.authorized, false, span.section, span.end,
            ReadDirection::Backward, remaining.min(SINGLE_PASSAGE_SLICE_CHARS), &turn.ui_lang,
        ) {
            remaining = remaining.saturating_sub(slice.char_count as usize);
            slices.push(slice);
        }
    }
    for slice in slices.into_iter().rev() {
        turn.chars_read += slice.char_count;
        turn.register_evidence(slice.span, slice.section_label, slice.text);
    }
}

/// Gathers ordered authorized spans of the active chapter for `ChapterRecap` route,
/// honoring the turn's character budget and noting partial coverage when truncated.
fn gather_chapter_recap_evidence(turn: &mut ActiveTurn) {
    let target_sec = turn
        .anchor
        .map(|a| a.section)
        .filter(|s| turn.authorized.contains_key(s))
        .or_else(|| turn.authorized.keys().next_back().copied());

    let Some(sec) = target_sec else { return };
    let Some(spans) = turn.authorized.get(&sec).cloned() else { return };

    let mut segments_read = 0u32;
    let mut hit_budget = false;
    let mut hit_hole = false;

    for sp in &spans {
        let mut cursor_pt = sp.start;
        loop {
            let remaining = turn.max_chars.saturating_sub(turn.chars_read) as usize;
            if remaining < 80 {
                hit_budget = true;
                break;
            }
            let slice_limit = remaining.min(CHAPTER_SLICE_CHARS);
            let Some(slice) = read_authorized_passage(
                &turn.text,
                &turn.authorized,
                turn.is_whole(),
                sec,
                cursor_pt,
                ReadDirection::Forward,
                slice_limit,
                &turn.ui_lang,
            ) else {
                break;
            };
            turn.chars_read = turn.chars_read.saturating_add(slice.char_count);
            turn.register_evidence(slice.span, slice.section_label, slice.text);
            segments_read += 1;
            if slice.truncated_by_hole {
                hit_hole = true;
            }
            if let Some(next_pt) = slice.next_point {
                cursor_pt = next_pt;
            } else {
                break;
            }
        }
        if hit_budget {
            break;
        }
    }

    // Check whether the section itself is only partially read.
    let sents = turn.text.sentences.get(sec as usize).map(Vec::as_slice).unwrap_or(&[]);
    let is_partial_chapter = full_section_span(sec, sents)
        .map(|full| !(spans.len() == 1 && spans[0] == full))
        .unwrap_or(false);

    if hit_budget {
        turn.coverage_note = Some(match turn.ui_lang.as_str() {
            "en" => format!("Based on the first {segments_read} segments within budget; ask to continue for later parts."),
            "zh-Hant" => format!("根據預算內已查看的 {segments_read} 段整理，如需後半段可繼續追問。"),
            _ => format!("根据已查看的 {segments_read} 段整理，如需后半段可继续追问。"),
        });
    } else if is_partial_chapter || hit_hole {
        turn.coverage_note = Some(match turn.ui_lang.as_str() {
            "en" => "Based on the portions of this section read so far.".into(),
            "zh-Hant" => "僅回顧這一章目前讀到的部分。".into(),
            _ => "仅回顾这一章目前读到的部分。".into(),
        });
    }
}

/// Runs the exact same scoped search + read_passage primitives locally for `PlainText` models
/// (local LLMs, Apple Foundation Models, or downgraded tool-less endpoints).
fn gather_plain_text_evidence(turn: &mut ActiveTurn, priors: &[&CompanionPriorTurn]) {
    if turn.authorized.is_empty() {
        return;
    }

    // Build focused search query from current question + last turn's subject if short follow-up.
    let mut query = turn.question.trim().to_string();
    if query.chars().count() <= 14 {
        if let Some(prev) = priors.last() {
            if let Some(sel) = prev.selection_text.as_deref().filter(|s| !s.trim().is_empty()) {
                query = format!("{sel} {query}");
            } else {
                let prev_toks = query_tokens(&prev.question);
                if !prev_toks.is_empty() {
                    query = format!("{} {query}", prev_toks.into_iter().take(2).collect::<Vec<_>>().join(" "));
                }
            }
        }
    }

    let hits = search_authorized(
        &turn.text,
        &turn.authorized,
        turn.is_whole(),
        &query,
        None,
        turn.anchor,
        &turn.ui_lang,
    );

    for hit in hits.into_iter().take(4) {
        let remaining = turn.max_chars.saturating_sub(turn.chars_read) as usize;
        if remaining < 80 {
            break;
        }
        if let Some(slice) = read_authorized_passage(
            &turn.text,
            &turn.authorized,
            turn.is_whole(),
            hit.section,
            hit.span.start,
            ReadDirection::Around,
            remaining.min(480),
            &turn.ui_lang,
        ) {
            turn.chars_read = turn.chars_read.saturating_add(slice.char_count);
            turn.register_evidence(slice.span, slice.section_label, slice.text);
        }
    }

    // If no keyword hits and we have a valid authorized anchor, read a small local window around anchor.
    if turn.evidences.is_empty() {
        if let Some((sec, pt)) = turn.anchor.and_then(|a| clamp_anchor_point(&turn.text, &turn.authorized, a)) {
            let remaining = turn.max_chars.saturating_sub(turn.chars_read) as usize;
            if remaining >= 80 {
                if let Some(slice) = read_authorized_passage(
                    &turn.text,
                    &turn.authorized,
                    turn.is_whole(),
                    sec,
                    pt,
                    ReadDirection::Around,
                    remaining.min(520),
                    &turn.ui_lang,
                ) {
                    turn.chars_read = turn.chars_read.saturating_add(slice.char_count);
                    turn.register_evidence(slice.span, slice.section_label, slice.text);
                }
            }
        }
    }
}

/// Helper to build a single-sentence span (useful for TTS/audiobook completion).
pub fn sentence_span_for_book(core: &YuyueCore, book_id: &str, section: u32, sentence: u32) -> Result<Option<TextSpan>> {
    let text = load_book_text(core, book_id)?;
    let Some(sents) = text.sentences.get(section as usize) else { return Ok(None) };
    Ok(sentence_span(section, sentence, sents))
}

/// Returns true if a section in `manifest` is a linear text section.
#[allow(dead_code)]
pub(crate) fn is_linear_text(kind: Kind, linear: bool) -> bool {
    linear && kind == Kind::Text
}
