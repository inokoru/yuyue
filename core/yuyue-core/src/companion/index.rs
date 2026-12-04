//! Persistent per-revision local term index for fast scoped search on long books.
//!
//! Security & spoiler-fence invariant:
//! The index ONLY narrows candidate sections/sentences *inside* already-authorized spans;
//! every returned hit, count, and preview is still verified strictly against the authorized
//! `TextSpan` slices in `search.rs`. No unauthorized section or sentence is ever surfaced.
//!
//! Partitioned by `(book_id, revision.digest)` in `local_kv` so text revisions or book deletion
//! invalidate stale indexes automatically.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::api::{YuyueCore, lock};
use crate::companion::coverage::BookTextSnapshot;
use crate::companion::span::TextSpan;

const INDEX_VERSION: u32 = 2;
/// Build and persist a disk-backed term index when a book has at least this many sentences.
const PERSIST_THRESHOLD_SENTENCES: usize = 60;
const MAX_CACHED_INDEXES: usize = 8;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub(crate) struct TermIndex {
    pub version: u32,
    pub revision_digest: String,
    /// term -> sorted list of `(section, sentence)` pairs where the term occurs.
    pub postings: HashMap<String, Vec<(u32, u32)>>,
}

fn index_key(book_id: &str, digest: &str) -> String {
    format!("term_index/{book_id}/{digest}")
}

fn is_cjk(ch: char) -> bool {
    matches!(
        ch as u32,
        0x4E00..=0x9FFF | 0x3400..=0x4DBF | 0x3040..=0x30FF | 0xAC00..=0xD7AF
    )
}

/// Extracts normalized index terms from a sentence or query:
/// - CJK bigrams (2-char overlapping windows) for fast CJK substring lookup
/// - Lowercased Latin/alphanumeric trigrams (3-char overlapping windows) so English stems,
///   plurals, and substrings (e.g. `betray` -> `betrayal`, `key` -> `keys`) never miss.
pub(crate) fn extract_index_terms(text: &str) -> Vec<String> {
    let mut terms = BTreeSet::new();
    let mut cjk_run: Vec<char> = Vec::new();
    let mut latin_run: Vec<char> = Vec::new();

    let flush_cjk = |run: &mut Vec<char>, out: &mut BTreeSet<String>| {
        if run.len() >= 2 {
            for w in run.windows(2) {
                let mut s = String::with_capacity(8);
                s.push(w[0]);
                s.push(w[1]);
                out.insert(s);
            }
        }
        run.clear();
    };
    let flush_latin = |run: &mut Vec<char>, out: &mut BTreeSet<String>| {
        if run.len() >= 3 {
            for w in run.windows(3) {
                let mut s = String::with_capacity(6);
                s.push(w[0]);
                s.push(w[1]);
                s.push(w[2]);
                out.insert(s);
            }
        }
        run.clear();
    };

    for ch in text.chars() {
        if is_cjk(ch) {
            flush_latin(&mut latin_run, &mut terms);
            cjk_run.push(ch);
        } else if ch.is_alphanumeric() {
            flush_cjk(&mut cjk_run, &mut terms);
            for lc in ch.to_lowercase() {
                latin_run.push(lc);
            }
        } else {
            flush_cjk(&mut cjk_run, &mut terms);
            flush_latin(&mut latin_run, &mut terms);
        }
    }
    flush_cjk(&mut cjk_run, &mut terms);
    flush_latin(&mut latin_run, &mut terms);

    terms.into_iter().collect()
}

/// Builds a fresh `TermIndex` from `text`.
pub(crate) fn build_term_index(text: &BookTextSnapshot) -> TermIndex {
    let mut postings: HashMap<String, Vec<(u32, u32)>> = HashMap::new();
    for (sec_idx, sents) in text.sentences.iter().enumerate() {
        let sec = sec_idx as u32;
        for (sent_idx, sent) in sents.iter().enumerate() {
            if sent.is_empty() {
                continue;
            }
            let loc = (sec, sent_idx as u32);
            for term in extract_index_terms(sent) {
                let list = postings.entry(term).or_default();
                if list.last() != Some(&loc) {
                    list.push(loc);
                }
            }
        }
    }
    TermIndex {
        version: INDEX_VERSION,
        revision_digest: text.revision.digest.clone(),
        postings,
    }
}

/// Loads (or builds and persists for sufficiently large books) the per-revision local term index.
pub(crate) fn load_or_build_term_index(
    core: &YuyueCore,
    text: &BookTextSnapshot,
) -> Option<Arc<TermIndex>> {
    if !text.has_readable_text {
        return None;
    }
    let total_sents: usize = text.sentences.iter().map(Vec::len).sum();
    if total_sents < PERSIST_THRESHOLD_SENTENCES {
        return None;
    }
    let key = index_key(&text.revision.book_id, &text.revision.digest);
    {
        let cache = lock(&core.companion.term_index_cache);
        if let Some(hit) = cache.get(&key) {
            return Some(Arc::clone(hit));
        }
    }
    {
        let store = lock(&core.store);
        if let Ok(Some(val)) = store.local_get(&key) {
            if let Ok(idx) = serde_json::from_value::<TermIndex>(val) {
                if idx.version == INDEX_VERSION && idx.revision_digest == text.revision.digest {
                    let arc = Arc::new(idx);
                    let mut cache = lock(&core.companion.term_index_cache);
                    if cache.len() >= MAX_CACHED_INDEXES {
                        cache.clear();
                    }
                    cache.insert(key, Arc::clone(&arc));
                    return Some(arc);
                }
            }
        }
    }

    let idx = build_term_index(text);
    if let Ok(val) = serde_json::to_value(&idx) {
        let mut store = lock(&core.store);
        // Drop obsolete revision indexes for this book before writing the new revision.
        let _ = store.local_delete_prefix(&format!("term_index/{}/", text.revision.book_id));
        let _ = store.local_set(&key, &val);
    }
    let arc = Arc::new(idx);
    let mut cache = lock(&core.companion.term_index_cache);
    if cache.len() >= MAX_CACHED_INDEXES {
        cache.clear();
    }
    cache.insert(key, Arc::clone(&arc));
    Some(arc)
}

/// Given an authorized section map and search queries (including optional alias terms),
/// returns the subset of authorized sections that may contain at least one index term.
/// Returns `None` if index pruning should be bypassed (e.g., 1-character query with no bigrams).
pub(crate) fn candidate_sections_in_authorized(
    index: &TermIndex,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    queries: &[String],
) -> Option<BTreeSet<u32>> {
    let mut query_terms: Vec<String> = Vec::new();
    for q in queries {
        let trimmed = q.trim();
        if trimmed.is_empty() {
            continue;
        }
        let terms = extract_index_terms(trimmed);
        if terms.is_empty() {
            return None;
        }
        query_terms.extend(terms);
    }
    if query_terms.is_empty() {
        return None;
    }
    let mut out = BTreeSet::new();
    for term in &query_terms {
        if let Some(locs) = index.postings.get(term) {
            for &(sec, sent) in locs {
                if let Some(spans) = authorized.get(&sec) {
                    if spans.iter().any(|sp| sent >= sp.start.sentence && sent <= sp.end.sentence) {
                        out.insert(sec);
                    }
                }
            }
        }
    }
    Some(out)
}

/// Removes all persisted & cached term indexes for `book_id`.
pub(crate) fn invalidate_book_term_index(core: &YuyueCore, book_id: &str) {
    let prefix = format!("term_index/{book_id}/");
    {
        let mut cache = lock(&core.companion.term_index_cache);
        cache.retain(|k, _| !k.starts_with(&prefix));
    }
    let mut store = lock(&core.store);
    let _ = store.local_delete_prefix(&prefix);
}
