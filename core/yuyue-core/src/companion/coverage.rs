//! Text revision hashing, conservative read-coverage persistence, CRDT DAG generation
//! calibration with concurrent branch intersection, legacy breakpoint detection, and
//! spoiler-safe section labeling.
//!
//! Storage layout:
//! - Synced (`SyncPart::Reading`):
//!   - `coverage_node/<book>/<rev_digest>/<gen_id>` · `node` =
//!     `{"gen": "<id>", "parents": ["..."], "device": "<dev>", "createdAt": ms, "baseline": [[sec, spans], ...]}`
//!   - `coverage/<book>/<rev_digest>/<gen>/<device>/<section>` · `spans` = `[[s0,o0,s1,o1], ...]`
//!   - (Legacy single-register `coverage_gen/<book>/<rev_digest>` is still read if no DAG nodes exist.)
//! - Strictly device-local (`local_kv`, never synced — spec §7):
//!   - `companion_scope/<book>` = `bool` ("本书总是查全书" per-device, per-book)

use std::collections::{BTreeMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{Position, YuyueCore, lock, now_ms};
use crate::book::{self, Format, Manifest};
use crate::companion::index::invalidate_book_term_index;
use crate::companion::span::{
    TextSpan, decode_spans_json, encode_spans_json, full_section_span, intersect_section_maps,
    normalize_spans, slice_span, span_char_count, union_spans, utf16_len,
};
use crate::companion::structure::{SectionStructure, compact_norm, extract_section_structure};
use crate::epub::Kind;
use crate::error::Result;
use crate::notes::TextPoint;

/// Bump when companion text normalization or coordinate semantics change.
pub const COMPANION_NORM_VERSION: u32 = book::FORMAT_VERSION * 10 + 1;

/// Identifies a stable version of a book's readable text coordinate space.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Record)]
pub struct TextRevision {
    pub book_id: String,
    pub norm_version: u32,
    pub digest: String,
}

/// Summary of authorized reading coverage within a single section.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReadSectionCoverage {
    pub section: u32,
    pub label: String,
    pub spans: Vec<TextSpan>,
    pub full: bool,
    pub char_count: u32,
}

/// Summary of a single concurrent calibration branch when two devices narrowed/reset offline.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CoverageBranchSummary {
    pub generation: String,
    pub device_id: String,
    pub device_name: String,
    pub scope_label: String,
    pub covered_sections: u32,
    pub char_count: u32,
    pub created_at: i64,
}

/// Summary of a book's reading coverage, legacy breakpoint status, conflict branches, and
/// device-local persistent scope preference.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ReadCoverageSummary {
    pub revision: TextRevision,
    pub generation: String,
    pub has_readable_text: bool,
    pub whole_book_pref: bool,
    pub scope_label: String,
    pub sections: Vec<ReadSectionCoverage>,
    pub total_sections: u32,
    pub covered_sections: u32,
    pub needs_legacy_confirm: bool,
    pub legacy_breakpoint: Option<Position>,
    pub legacy_fraction: Option<f64>,
    pub has_conflict: bool,
    pub conflict_branches: Vec<CoverageBranchSummary>,
}

/// Cached lightweight revision metadata persisted in `local_kv` so `book_text_revision`,
/// `record_spans_internal`, and `delete_book` never have to re-read every section on disk.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub(crate) struct CachedBookRevision {
    pub cache_key: String,
    pub revision: TextRevision,
    pub has_readable_text: bool,
}

/// Cached normalized sentences & text revision for a book under its current visual rules/script.
#[derive(Clone)]
pub(crate) struct BookTextSnapshot {
    pub revision: TextRevision,
    pub manifest: Arc<Manifest>,
    pub has_readable_text: bool,
    pub sentences: Vec<Vec<String>>,
    /// Book directory for lazy per-section HTML structure extraction.
    book_dir: Option<PathBuf>,
    /// Lazy per-section block metadata, table coordinates, code fence langs, and sparse inline emphasis runs.
    section_structures: Arc<Mutex<Vec<Option<Arc<SectionStructure>>>>>,
    /// Cache invalidation fingerprint of manifest + store stamps that alter visual text.
    pub cache_key: String,
}

impl BookTextSnapshot {
    /// Lazily loads and caches `SectionStructure` for a single section only when Book Companion
    /// actually needs block/heading/table formatting for that section.
    pub(crate) fn section_structure(&self, section: usize) -> Arc<SectionStructure> {
        static EMPTY: std::sync::LazyLock<Arc<SectionStructure>> =
            std::sync::LazyLock::new(|| Arc::new(SectionStructure::default()));
        let Some(sents) = self.sentences.get(section) else {
            return EMPTY.clone();
        };
        if sents.is_empty() {
            return EMPTY.clone();
        }
        {
            let guard = lock(&self.section_structures);
            if let Some(Some(existing)) = guard.get(section) {
                return existing.clone();
            }
        }
        let parsed = Arc::new(
            self.book_dir
                .as_ref()
                .and_then(|dir| book::section_html(dir, section as u32).ok())
                .map(|html| extract_section_structure(&html, sents))
                .unwrap_or_default(),
        );
        let mut guard = lock(&self.section_structures);
        if let Some(slot) = guard.get_mut(section) {
            if let Some(existing) = slot {
                return existing.clone();
            }
            *slot = Some(parsed.clone());
        }
        parsed
    }
}

/// Resolved per-branch coverage for an active DAG head.
pub(crate) struct ResolvedBranch {
    pub node: GenerationNode,
    pub by_section: BTreeMap<u32, Vec<TextSpan>>,
}

/// Effective resolved coverage across active DAG head(s) (intersected when concurrent branches exist).
pub(crate) struct EffectiveCoverage {
    /// Active head generation ID for this device to write new reads under.
    pub generation: String,
    /// All active head generation IDs (len > 1 iff concurrent calibration branches exist).
    pub active_heads: Vec<String>,
    /// Effective authorized coverage: single branch or exact intersection of all concurrent branches.
    pub by_section: BTreeMap<u32, Vec<TextSpan>>,
    pub needs_legacy_confirm: bool,
    pub legacy_breakpoint: Option<Position>,
    pub legacy_fraction: Option<f64>,
    pub has_conflict: bool,
    pub branches: Vec<ResolvedBranch>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct LegacyGenerationState {
    #[serde(rename = "gen")]
    generation: String,
    #[serde(default)]
    baseline: Vec<(u32, Value)>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub(crate) struct GenerationNode {
    #[serde(rename = "gen")]
    pub generation: String,
    #[serde(default)]
    pub parents: Vec<String>,
    #[serde(default)]
    pub device: String,
    #[serde(default, rename = "createdAt")]
    pub created_at: i64,
    #[serde(default)]
    pub baseline: Vec<(u32, Value)>,
}

const INITIAL_GEN: &str = "0";

fn legacy_gen_entity(book_id: &str, digest: &str) -> String {
    format!("coverage_gen/{book_id}/{digest}")
}

fn node_prefix(book_id: &str, digest: &str) -> String {
    format!("coverage_node/{book_id}/{digest}/")
}

fn node_entity(book_id: &str, digest: &str, generation: &str) -> String {
    format!("coverage_node/{book_id}/{digest}/{generation}")
}

fn coverage_prefix(book_id: &str, digest: &str, generation: &str) -> String {
    format!("coverage/{book_id}/{digest}/{generation}/")
}

fn coverage_entity(book_id: &str, digest: &str, generation: &str, device: &str, section: u32) -> String {
    format!("coverage/{book_id}/{digest}/{generation}/{device}/{section}")
}

fn scope_local_key(book_id: &str) -> String {
    format!("companion_scope/{book_id}")
}

pub(crate) fn rev_local_key(book_id: &str) -> String {
    format!("companion_rev/{book_id}")
}

fn new_generation_id(device: &str, existing: &[String]) -> String {
    let mut ms = now_ms().max(0) as u64;
    let rand = getrandom::u32().unwrap_or(0);
    loop {
        let candidate = format!("{ms:013x}.{rand:08x}.{device}");
        if !existing.iter().any(|e| e == &candidate) {
            return candidate;
        }
        ms = ms.saturating_add(1);
    }
}

/// Returns true if `book_id` is currently marked deleted in the library store.
pub(crate) fn is_book_deleted(core: &YuyueCore, book_id: &str) -> bool {
    let Ok(store) = core.read_store() else {
        return false;
    };
    store
        .get(&format!("book/{book_id}"), "deleted")
        .ok()
        .flatten()
        == Some(json!(true))
}

/// Builds a lightweight cache key capturing ONLY what can change visible book text
/// (manifest format/version/sections, book script, TXT layout choice, global script, replace rules).
/// Deliberately excludes reading progress / `openedAt` / `startedAt` / status fields so
/// `save_progress()` never invalidates the cache on page turns or TTS sentences.
fn text_cache_key(core: &YuyueCore, book_id: &str, manifest: &Manifest) -> Result<String> {
    let gen_sig = (
        core.rules_gen(),
        core.script_gen(),
        manifest.version,
        manifest.format as u8,
        manifest.sections.len(),
        manifest.units as u64,
    );
    {
        let cache = lock(&core.companion.text_key_cache);
        if let Some((sig, key)) = cache.get(book_id) {
            if *sig == gen_sig {
                return Ok(key.clone());
            }
        }
    }
    let store = core.read_store()?;
    let book_entity = format!("book/{book_id}");
    let book_script_stamp = store.stamp_of(&book_entity, "script")?.unwrap_or_default();
    let txt_enc_stamp = store.stamp_of(&book_entity, "txtEncoding")?.unwrap_or_default();
    let txt_rule_stamp = store.stamp_of(&book_entity, "txtRule")?.unwrap_or_default();
    let script_stamp = store.stamp_of("settings/script", "default")?.unwrap_or_default();
    let mut hasher = blake3::Hasher::new();
    hasher.update(book_id.as_bytes());
    hasher.update(&COMPANION_NORM_VERSION.to_le_bytes());
    hasher.update(&manifest.version.to_le_bytes());
    hasher.update(&[manifest.format as u8]);
    hasher.update(&(manifest.sections.len() as u32).to_le_bytes());
    hasher.update(&(manifest.units).to_le_bytes());
    hasher.update(book_script_stamp.as_bytes());
    hasher.update(b"|");
    hasher.update(txt_enc_stamp.as_bytes());
    hasher.update(b"|");
    hasher.update(txt_rule_stamp.as_bytes());
    hasher.update(b"|");
    hasher.update(script_stamp.as_bytes());
    hasher.update(b"|");
    // Single prefix scan yielding both `book` target and max HLC per rule entity (eliminates N+1 `last_stamp`).
    let mut cur_entity = String::new();
    let mut cur_target = String::new();
    let mut cur_max_hlc = String::new();
    let flush = |hasher: &mut blake3::Hasher, entity: &str, target: &str, max_hlc: &str| {
        if !entity.is_empty() && (target.is_empty() || target == book_id) && !max_hlc.is_empty() {
            hasher.update(entity.as_bytes());
            hasher.update(max_hlc.as_bytes());
        }
    };
    store.visit_prefix_rows("rule/", |entity, field, value, hlc| {
        if entity != cur_entity {
            flush(&mut hasher, &cur_entity, &cur_target, &cur_max_hlc);
            cur_entity.clear();
            cur_entity.push_str(entity);
            cur_target.clear();
            cur_max_hlc.clear();
        }
        if field == "book" {
            if let Some(s) = value.as_str() {
                cur_target.clear();
                cur_target.push_str(s);
            }
        }
        if hlc > cur_max_hlc.as_str() {
            cur_max_hlc.clear();
            cur_max_hlc.push_str(hlc);
        }
    })?;
    flush(&mut hasher, &cur_entity, &cur_target, &cur_max_hlc);
    let key = hasher.finalize().to_hex()[..16].to_string();
    {
        let mut cache = lock(&core.companion.text_key_cache);
        if cache.len() >= 64 && !cache.contains_key(book_id) {
            cache.clear();
        }
        cache.insert(book_id.to_string(), (gen_sig, key.clone()));
    }
    Ok(key)
}

fn load_section_sentences_fast(
    reader: &mut Option<book::SectionReader>,
    manifest: &Manifest,
    rules: &crate::rules::Rules,
    idx: usize,
) -> Result<Vec<String>> {
    let Some(sec) = manifest.sections.get(idx) else {
        return Ok(Vec::new());
    };
    if matches!(manifest.format, Format::Audio | Format::Podcast | Format::Pdf) || sec.sentences == 0 {
        return Ok(Vec::new());
    }
    let Some(r) = reader.as_mut() else {
        return Ok(Vec::new());
    };
    let out = r.sentences(idx as u32)?;
    if rules.is_empty() {
        return Ok(out);
    }
    Ok(out
        .into_iter()
        .enumerate()
        .map(|(i, s)| {
            if sec.is_speech_skipped(i as u32) {
                s
            } else {
                rules.apply(&s)
            }
        })
        .collect())
}

fn hash_section_sentences(hasher: &mut blake3::Hasher, idx: usize, sents: &[String]) {
    hasher.update(&(idx as u32).to_le_bytes());
    hasher.update(&(sents.len() as u32).to_le_bytes());
    for s in sents {
        hasher.update(&(s.len() as u32).to_le_bytes());
        hasher.update(s.as_bytes());
    }
}

fn finish_revision_digest(book_id: &str, hasher: blake3::Hasher, has_readable_text: bool) -> TextRevision {
    let digest = if has_readable_text {
        hasher.finalize().to_hex()[..16].to_string()
    } else {
        format!("notext-{}", &hasher.finalize().to_hex()[..12])
    };
    TextRevision {
        book_id: book_id.to_string(),
        norm_version: COMPANION_NORM_VERSION,
        digest,
    }
}

fn store_cached_revision(core: &YuyueCore, book_id: &str, entry: &CachedBookRevision) {
    {
        let mut cache = lock(&core.companion.rev_cache);
        if cache.len() >= 64 && !cache.contains_key(book_id) {
            cache.clear();
        }
        cache.insert(book_id.to_string(), entry.clone());
    }
    if let Ok(val) = serde_json::to_value(entry) {
        let _ = lock(&core.store).local_set(&rev_local_key(book_id), &val);
    }
}

/// Fast path returning `(TextRevision, has_readable_text, manifest, cache_key)` without loading
/// every section into RAM or parsing any HTML. Persists across launches in `local_kv`.
pub(crate) fn load_book_revision(core: &YuyueCore, book_id: &str) -> Result<(TextRevision, bool, Arc<Manifest>, String)> {
    let manifest = core.manifest(book_id)?;
    let cache_key = text_cache_key(core, book_id, &manifest)?;
    {
        let cache = lock(&core.companion.text_cache);
        if let Some(hit) = cache.get(book_id) {
            if hit.cache_key == cache_key {
                return Ok((hit.revision.clone(), hit.has_readable_text, hit.manifest.clone(), cache_key));
            }
        }
    }
    {
        let cache = lock(&core.companion.rev_cache);
        if let Some(hit) = cache.get(book_id) {
            if hit.cache_key == cache_key && hit.revision.norm_version == COMPANION_NORM_VERSION {
                return Ok((hit.revision.clone(), hit.has_readable_text, manifest, cache_key));
            }
        }
    }
    if let Ok(Some(val)) = core.read_store().and_then(|s| s.local_get(&rev_local_key(book_id))) {
        if let Ok(hit) = serde_json::from_value::<CachedBookRevision>(val) {
            if hit.cache_key == cache_key
                && hit.revision.book_id == book_id
                && hit.revision.norm_version == COMPANION_NORM_VERSION
            {
                let mut cache = lock(&core.companion.rev_cache);
                cache.insert(book_id.to_string(), hit.clone());
                return Ok((hit.revision, hit.has_readable_text, manifest, cache_key));
            }
        }
    }

    let rules = core.rules_for(book_id, false)?;
    let has_text_sections = !matches!(manifest.format, Format::Audio | Format::Podcast | Format::Pdf)
        && manifest.sections.iter().any(|s| s.sentences > 0);
    let mut reader = if has_text_sections {
        match core.book_dir(book_id) {
            Ok(dir) => Some(book::SectionReader::open(&dir)?),
            Err(_) => None,
        }
    } else {
        None
    };
    let mut has_readable_text = false;
    let mut hasher = blake3::Hasher::new();
    hasher.update(book_id.as_bytes());
    hasher.update(&COMPANION_NORM_VERSION.to_le_bytes());
    hasher.update(&[manifest.format as u8]);
    for idx in 0..manifest.sections.len() {
        let sents = load_section_sentences_fast(&mut reader, &manifest, &rules, idx)?;
        if !has_readable_text && sents.iter().any(|s| !s.trim().is_empty()) {
            has_readable_text = true;
        }
        hash_section_sentences(&mut hasher, idx, &sents);
    }
    let revision = finish_revision_digest(book_id, hasher, has_readable_text);
    let entry = CachedBookRevision {
        cache_key: cache_key.clone(),
        revision: revision.clone(),
        has_readable_text,
    };
    store_cached_revision(core, book_id, &entry);
    Ok((revision, has_readable_text, manifest, cache_key))
}

/// Loads (or returns cached) normalized sentences and `TextRevision` for `book_id`.
/// Section HTML structures are parsed lazily on demand via `BookTextSnapshot::section_structure`.
pub(crate) fn load_book_text(core: &YuyueCore, book_id: &str) -> Result<Arc<BookTextSnapshot>> {
    let manifest = core.manifest(book_id)?;
    let cache_key = text_cache_key(core, book_id, &manifest)?;
    {
        let cache = lock(&core.companion.text_cache);
        if let Some(hit) = cache.get(book_id) {
            if hit.cache_key == cache_key {
                return Ok(hit.clone());
            }
        }
    }

    let rules = core.rules_for(book_id, false)?;
    let mut sentences = Vec::with_capacity(manifest.sections.len());
    let mut has_readable_text = false;
    let mut hasher = blake3::Hasher::new();
    hasher.update(book_id.as_bytes());
    hasher.update(&COMPANION_NORM_VERSION.to_le_bytes());
    hasher.update(&[manifest.format as u8]);

    let book_dir = core.book_dir(book_id).ok();
    let has_text_sections = !matches!(manifest.format, Format::Audio | Format::Podcast | Format::Pdf)
        && manifest.sections.iter().any(|s| s.sentences > 0);
    let mut reader = if has_text_sections {
        match &book_dir {
            Some(dir) => Some(book::SectionReader::open(dir)?),
            None => None,
        }
    } else {
        None
    };
    for idx in 0..manifest.sections.len() {
        let sents = load_section_sentences_fast(&mut reader, &manifest, &rules, idx)?;
        if !has_readable_text && sents.iter().any(|s| !s.trim().is_empty()) {
            has_readable_text = true;
        }
        hash_section_sentences(&mut hasher, idx, &sents);
        sentences.push(sents);
    }

    let revision = finish_revision_digest(book_id, hasher, has_readable_text);
    let rev_entry = CachedBookRevision {
        cache_key: cache_key.clone(),
        revision: revision.clone(),
        has_readable_text,
    };
    store_cached_revision(core, book_id, &rev_entry);

    let lazy_structures = Arc::new(Mutex::new(vec![None; manifest.sections.len()]));
    let snap = Arc::new(BookTextSnapshot {
        revision,
        manifest,
        has_readable_text,
        sentences,
        book_dir,
        section_structures: lazy_structures,
        cache_key,
    });
    const MAX_CACHED_BOOKS: usize = 8;
    let mut cache = lock(&core.companion.text_cache);
    if cache.len() >= MAX_CACHED_BOOKS && !cache.contains_key(book_id) {
        if let Some(key) = cache.keys().next().cloned() {
            cache.remove(&key);
        }
    }
    cache.insert(book_id.to_string(), snap.clone());
    Ok(snap)
}

fn write_generation(heads: &[GenerationNode], this_device: &str) -> String {
    heads
        .iter()
        .rev()
        .find(|h| h.device == this_device)
        .or_else(|| heads.last())
        .map(|h| h.generation.clone())
        .unwrap_or_else(|| INITIAL_GEN.to_string())
}

pub(crate) fn current_write_generation(core: &YuyueCore, book_id: &str, revision: &str) -> Result<String> {
    let store = core.read_store()?;
    let heads = read_active_head_nodes(&store, book_id, revision)?;
    Ok(write_generation(&heads, &core.device_id))
}

/// Reads all DAG calibration nodes and returns the active heads (nodes with no successor).
fn read_active_head_nodes(
    store: &crate::store::StoreReader,
    book_id: &str,
    digest: &str,
) -> Result<Vec<GenerationNode>> {
    let prefix = node_prefix(book_id, digest);
    let node_ents = store.entities(&prefix)?;
    let mut nodes: Vec<GenerationNode> = Vec::new();
    for (_ent, fields) in node_ents {
        if let Some(val) = fields.get("node") {
            if let Ok(n) = serde_json::from_value::<GenerationNode>(val.clone()) {
                if !n.generation.is_empty() {
                    nodes.push(n);
                }
            }
        }
    }

    if nodes.is_empty() {
        // Fallback: read legacy single-register `coverage_gen/<book>/<rev>` if present.
        if let Some(val) = store.get(&legacy_gen_entity(book_id, digest), "state")? {
            if let Ok(legacy) = serde_json::from_value::<LegacyGenerationState>(val) {
                if !legacy.generation.is_empty() {
                    return Ok(vec![GenerationNode {
                        generation: legacy.generation,
                        parents: vec![INITIAL_GEN.to_string()],
                        device: String::new(),
                        created_at: 0,
                        baseline: legacy.baseline,
                    }]);
                }
            }
        }
        return Ok(vec![GenerationNode {
            generation: INITIAL_GEN.to_string(),
            parents: Vec::new(),
            device: String::new(),
            created_at: 0,
            baseline: Vec::new(),
        }]);
    }

    let mut referenced: HashSet<String> = HashSet::new();
    for n in &nodes {
        for p in &n.parents {
            referenced.insert(p.clone());
        }
    }

    let fallback = nodes
        .iter()
        .max_by(|a, b| a.created_at.cmp(&b.created_at).then_with(|| a.generation.cmp(&b.generation)))
        .cloned();
    let mut heads: Vec<GenerationNode> = nodes
        .into_iter()
        .filter(|n| !referenced.contains(&n.generation))
        .collect();
    heads.sort_by(|a, b| a.created_at.cmp(&b.created_at).then_with(|| a.generation.cmp(&b.generation)));
    if heads.is_empty() {
        // Never resurrect INITIAL_GEN ("0") if malformed synced nodes form a cycle; pin to the newest node.
        heads.push(fallback.unwrap_or(GenerationNode {
            generation: INITIAL_GEN.to_string(),
            parents: Vec::new(),
            device: String::new(),
            created_at: 0,
            baseline: Vec::new(),
        }));
    }
    Ok(heads)
}

fn resolve_branch_spans(
    store: &crate::store::StoreReader,
    text: &BookTextSnapshot,
    node: &GenerationNode,
) -> Result<BTreeMap<u32, Vec<TextSpan>>> {
    let book_id = &text.revision.book_id;
    let digest = &text.revision.digest;
    let prefix = coverage_prefix(book_id, digest, &node.generation);
    let raw_device_entities = store.entities(&prefix)?;

    let mut per_section_raw: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    for (sec, val) in &node.baseline {
        if let Some(sents) = text.sentences.get(*sec as usize) {
            let decoded = decode_spans_json(*sec, val);
            let norm = normalize_spans(*sec, decoded, sents);
            if !norm.is_empty() {
                per_section_raw.entry(*sec).or_default().extend(norm);
            }
        }
    }
    for (entity, fields) in raw_device_entities {
        let Some(sec_str) = entity.rsplit('/').next() else { continue };
        let Ok(sec) = sec_str.parse::<u32>() else { continue };
        let Some(val) = fields.get("spans") else { continue };
        per_section_raw.entry(sec).or_default().extend(decode_spans_json(sec, val));
    }

    let mut by_section: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    for (sec, spans) in per_section_raw {
        if let Some(sents) = text.sentences.get(sec as usize) {
            let norm = normalize_spans(sec, spans, sents);
            if !norm.is_empty() {
                by_section.insert(sec, norm);
            }
        }
    }
    Ok(by_section)
}

/// Resolves effective coverage from the DAG active heads.
/// When 2+ concurrent calibration branches exist, opens ONLY their exact UTF-16 intersection!
pub(crate) fn load_effective_coverage(core: &YuyueCore, text: &BookTextSnapshot) -> Result<EffectiveCoverage> {
    let book_id = &text.revision.book_id;
    let digest = &text.revision.digest;

    let (heads, branches, this_device, legacy_pos) = {
        let store = core.read_store()?;
        let me = core.device_id.clone();
        let heads = read_active_head_nodes(&store, book_id, digest)?;
        let mut resolved = Vec::with_capacity(heads.len());
        for h in &heads {
            let map = resolve_branch_spans(&store, text, h)?;
            resolved.push(ResolvedBranch { node: h.clone(), by_section: map });
        }
        drop(store);
        let latest = core.latest_progress(book_id.clone())?;
        (heads, resolved, me, latest)
    };

    let has_conflict = branches.len() > 1;
    let active_heads: Vec<String> = heads.iter().map(|h| h.generation.clone()).collect();

    // Choose this device's own branch for writing new local reads if in conflict, else the sole head.
    let write_generation = write_generation(&heads, &this_device);

    let by_section = if branches.is_empty() {
        BTreeMap::new()
    } else if branches.len() == 1 {
        branches[0].by_section.clone()
    } else {
        // Spec §2: Concurrent calibrations from the same parent MUST only open the intersection
        // of all active branches until the reader explicitly merges them.
        let mut inter = branches[0].by_section.clone();
        for b in &branches[1..] {
            inter = intersect_section_maps(&inter, &b.by_section);
            if inter.is_empty() {
                break;
            }
        }
        inter
    };

    let is_initial_only = !has_conflict && active_heads.len() == 1 && active_heads[0] == INITIAL_GEN;
    let (needs_legacy_confirm, legacy_breakpoint, legacy_fraction) = if is_initial_only
        && text.has_readable_text
        && by_section.is_empty()
    {
        if let Some(prog) = legacy_pos {
            let start_sec = text.manifest.start;
            let past_start = prog.position.section > start_sec
                || (prog.position.section == start_sec && prog.position.sentence > 0);
            if past_start {
                (true, Some(prog.position), Some(prog.fraction))
            } else {
                (false, None, None)
            }
        } else {
            (false, None, None)
        }
    } else {
        (false, None, None)
    };

    Ok(EffectiveCoverage {
        generation: write_generation,
        active_heads,
        by_section,
        needs_legacy_confirm,
        legacy_breakpoint,
        legacy_fraction,
        has_conflict,
        branches,
    })
}

/// Loads normalized sentences ONLY for the requested `sections`, reusing `text_cache` when warm
/// and avoiding decompressing/hashing untouched sections of the book.
pub(crate) fn load_section_sentences_subset(
    core: &YuyueCore,
    book_id: &str,
    manifest: &Manifest,
    cache_key: &str,
    sections: &[u32],
) -> Result<BTreeMap<u32, Vec<String>>> {
    let cached_snap = {
        let cache = lock(&core.companion.text_cache);
        cache.get(book_id).filter(|s| s.cache_key == cache_key).cloned()
    };
    let mut out: BTreeMap<u32, Vec<String>> = BTreeMap::new();
    if let Some(snap) = cached_snap {
        for &sec in sections {
            if let Some(sents) = snap.sentences.get(sec as usize) {
                out.insert(sec, sents.clone());
            }
        }
        return Ok(out);
    }
    let rules = core.rules_for(book_id, false)?;
    let mut reader = match core.book_dir(book_id) {
        Ok(dir) => Some(book::SectionReader::open(&dir)?),
        Err(_) => None,
    };
    for &sec in sections {
        if out.contains_key(&sec) {
            continue;
        }
        let sents = load_section_sentences_fast(&mut reader, manifest, &rules, sec as usize)?;
        out.insert(sec, sents);
    }
    Ok(out)
}

/// Resolves effective read coverage ONLY for sections present in `section_sents`, without loading
/// the full book text into RAM.
pub(crate) fn load_effective_coverage_subset(
    core: &YuyueCore,
    book_id: &str,
    digest: &str,
    section_sents: &BTreeMap<u32, Vec<String>>,
) -> Result<BTreeMap<u32, Vec<TextSpan>>> {
    let store = core.read_store()?;
    let heads = read_active_head_nodes(&store, book_id, digest)?;
    let mut branch_maps: Vec<BTreeMap<u32, Vec<TextSpan>>> = Vec::with_capacity(heads.len());
    for h in &heads {
        let prefix = coverage_prefix(book_id, digest, &h.generation);
        let raw_device_entities = store.entities(&prefix)?;
        let mut per_section_raw: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
        for (sec, val) in &h.baseline {
            if let Some(sents) = section_sents.get(sec) {
                let norm = normalize_spans(*sec, decode_spans_json(*sec, val), sents);
                if !norm.is_empty() {
                    per_section_raw.entry(*sec).or_default().extend(norm);
                }
            }
        }
        for (entity, fields) in raw_device_entities {
            let Some(sec_str) = entity.rsplit('/').next() else { continue };
            let Ok(sec) = sec_str.parse::<u32>() else { continue };
            if !section_sents.contains_key(&sec) {
                continue;
            }
            let Some(val) = fields.get("spans") else { continue };
            per_section_raw.entry(sec).or_default().extend(decode_spans_json(sec, val));
        }
        let mut by_sec = BTreeMap::new();
        for (sec, spans) in per_section_raw {
            if let Some(sents) = section_sents.get(&sec) {
                let norm = normalize_spans(sec, spans, sents);
                if !norm.is_empty() {
                    by_sec.insert(sec, norm);
                }
            }
        }
        branch_maps.push(by_sec);
    }
    if branch_maps.is_empty() {
        return Ok(BTreeMap::new());
    }
    let mut inter = branch_maps.remove(0);
    for map in &branch_maps {
        inter = intersect_section_maps(&inter, map);
        if inter.is_empty() {
            break;
        }
    }
    Ok(inter)
}

/// Records read or heard spans for this device under the active generation.
/// Returns `Ok(false)` (ignoring the write safely) if the book is deleted, `revision_digest` does
/// not match the book's current text revision, or `expected_generation` is no longer an active head.
pub(crate) fn record_spans_internal(
    core: &YuyueCore,
    book_id: &str,
    revision_digest: &str,
    expected_generation: Option<&str>,
    spans: Vec<TextSpan>,
) -> Result<bool> {
    if spans.is_empty() || is_book_deleted(core, book_id) {
        return Ok(false);
    }
    let (revision, has_readable_text, manifest, cache_key) = load_book_revision(core, book_id)?;
    if !has_readable_text || revision.digest != revision_digest {
        return Ok(false);
    }

    // Group incoming spans by section first so we only ever inspect the 1–2 sections touched.
    let mut grouped: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    for sp in spans {
        if let Some(sec_info) = manifest.sections.get(sp.section as usize) {
            if sec_info.sentences > 0 {
                grouped.entry(sp.section).or_default().push(sp);
            }
        }
    }
    if grouped.is_empty() {
        return Ok(false);
    }

    // Reuse cached in-memory snapshot sentences if warm; otherwise load ONLY the touched section(s).
    let cached_snap = {
        let cache = lock(&core.companion.text_cache);
        cache.get(book_id).filter(|s| s.cache_key == cache_key).cloned()
    };
    let mut section_sents: BTreeMap<u32, Vec<String>> = BTreeMap::new();
    if cached_snap.is_none() {
        let rules = core.rules_for(book_id, false)?;
        let mut reader = match core.book_dir(book_id) {
            Ok(dir) => Some(book::SectionReader::open(&dir)?),
            Err(_) => None,
        };
        for &sec in grouped.keys() {
            let sents = load_section_sentences_fast(&mut reader, &manifest, &rules, sec as usize)?;
            if !sents.is_empty() {
                section_sents.insert(sec, sents);
            }
        }
    }

    let mut store = lock(&core.store);
    let heads = read_active_head_nodes(&store, book_id, &revision.digest)?;
    let device = store.device().to_string();
    let target_gen = if let Some(expected) = expected_generation {
        if heads.iter().any(|h| h.generation == expected) {
            expected.to_string()
        } else {
            return Ok(false);
        }
    } else {
        write_generation(&heads, &device)
    };

    let mut writes: Vec<(String, &'static str, Value)> = Vec::new();
    for (sec, new_spans) in grouped {
        let sents_slice: &[String] = if let Some(snap) = &cached_snap {
            match snap.sentences.get(sec as usize) {
                Some(v) if !v.is_empty() => v.as_slice(),
                _ => continue,
            }
        } else {
            match section_sents.get(&sec) {
                Some(v) if !v.is_empty() => v.as_slice(),
                _ => continue,
            }
        };
        let ent = coverage_entity(book_id, &revision.digest, &target_gen, &device, sec);
        let existing = store
            .get(&ent, "spans")?
            .map(|v| decode_spans_json(sec, &v))
            .unwrap_or_default();
        let existing_norm = normalize_spans(sec, existing, sents_slice);
        let merged = union_spans(sec, &existing_norm, &new_spans, sents_slice);
        if merged != existing_norm && !merged.is_empty() {
            writes.push((ent, "spans", encode_spans_json(&merged)));
        }
    }

    if writes.is_empty() {
        return Ok(false);
    }
    let refs: Vec<(&str, &str, Value)> = writes.iter().map(|(e, f, v)| (e.as_str(), *f, v.clone())).collect();
    store.set_many(&refs)?;
    Ok(true)
}

fn encode_baseline(
    text: &BookTextSnapshot,
    grouped: BTreeMap<u32, Vec<TextSpan>>,
) -> Vec<(u32, Value)> {
    let mut baseline = Vec::new();
    for (sec, raw) in grouped {
        if let Some(sents) = text.sentences.get(sec as usize) {
            let norm = normalize_spans(sec, raw, sents);
            if !norm.is_empty() {
                baseline.push((sec, encode_spans_json(&norm)));
            }
        }
    }
    baseline
}

/// Actively calibrates (narrows, replaces, or clears) read coverage by minting a new DAG node
/// whose `parents` reference all currently active heads and committing its baseline atomically.
pub(crate) fn calibrate_coverage_internal(
    core: &YuyueCore,
    book_id: &str,
    spans: Vec<TextSpan>,
    ui_lang: &str,
) -> Result<ReadCoverageSummary> {
    let text = load_book_text(core, book_id)?;
    let mut grouped: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    for sp in spans {
        grouped.entry(sp.section).or_default().push(sp);
    }
    let baseline = encode_baseline(&text, grouped);

    {
        let mut store = lock(&core.store);
        let heads = read_active_head_nodes(&store, book_id, &text.revision.digest)?;
        let parents: Vec<String> = heads.into_iter().map(|h| h.generation).collect();
        let device = store.device().to_string();
        let next_gen = new_generation_id(&device, &parents);
        let node = GenerationNode {
            generation: next_gen.clone(),
            parents,
            device,
            created_at: now_ms(),
            baseline,
        };
        store.set(
            &node_entity(book_id, &text.revision.digest, &next_gen),
            "node",
            serde_json::to_value(node)?,
        )?;
    }

    cancel_book_turns(core, book_id, false);
    core.refresh_research_scopes(Some(book_id));
    build_coverage_summary(core, book_id, ui_lang)
}

/// Explicitly resolves concurrent calibration branches by atomically committing a new DAG merge
/// node referencing ALL current active heads.
///
/// `mode`:
/// - `"union"`: merges all active branches' read spans (default merge)
/// - `"intersection"`: commits only the common intersection across branches
/// - `"branch"`: selects `preferred_generation`'s exact spans (falls back to union if missing)
pub(crate) fn merge_coverage_branches_internal(
    core: &YuyueCore,
    book_id: &str,
    mode: &str,
    preferred_generation: Option<&str>,
    ui_lang: &str,
) -> Result<ReadCoverageSummary> {
    let text = load_book_text(core, book_id)?;
    let cov = load_effective_coverage(core, &text)?;

    let merged_map: BTreeMap<u32, Vec<TextSpan>> = match mode {
        "intersection" => cov.by_section.clone(),
        "branch" => {
            if let Some(pref) = preferred_generation {
                cov.branches
                    .iter()
                    .find(|b| b.node.generation == pref)
                    .map(|b| b.by_section.clone())
                    .unwrap_or_else(|| union_all_branches(&text, &cov.branches))
            } else {
                union_all_branches(&text, &cov.branches)
            }
        }
        _ => union_all_branches(&text, &cov.branches),
    };

    let baseline = encode_baseline(&text, merged_map);
    {
        let mut store = lock(&core.store);
        let device = store.device().to_string();
        let next_gen = new_generation_id(&device, &cov.active_heads);
        let node = GenerationNode {
            generation: next_gen.clone(),
            parents: cov.active_heads,
            device,
            created_at: now_ms(),
            baseline,
        };
        store.set(
            &node_entity(book_id, &text.revision.digest, &next_gen),
            "node",
            serde_json::to_value(node)?,
        )?;
    }

    cancel_book_turns(core, book_id, false);
    core.refresh_research_scopes(Some(book_id));
    build_coverage_summary(core, book_id, ui_lang)
}

fn union_all_branches(
    text: &BookTextSnapshot,
    branches: &[ResolvedBranch],
) -> BTreeMap<u32, Vec<TextSpan>> {
    let mut grouped: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    for b in branches {
        for (&sec, spans) in &b.by_section {
            grouped.entry(sec).or_default().extend(spans.iter().copied());
        }
    }
    let mut out = BTreeMap::new();
    for (sec, raw) in grouped {
        if let Some(sents) = text.sentences.get(sec as usize) {
            let norm = normalize_spans(sec, raw, sents);
            if !norm.is_empty() {
                out.insert(sec, norm);
            }
        }
    }
    out
}

/// Explicitly confirms reading from the book's start up to `position` (inclusive of sentence
/// `position.sentence` in `position.section`) and records those spans as confirmed coverage.
pub(crate) fn confirm_read_up_to_internal(
    core: &YuyueCore,
    book_id: &str,
    position: Position,
    ui_lang: &str,
) -> Result<ReadCoverageSummary> {
    let text = load_book_text(core, book_id)?;
    let start_sec = text.manifest.start.min(position.section);
    let mut spans = Vec::new();

    for sec in start_sec..=position.section {
        let Some(info) = text.manifest.sections.get(sec as usize) else { break };
        if !info.linear || info.kind != Kind::Text {
            continue;
        }
        let Some(sents) = text.sentences.get(sec as usize) else { continue };
        if sents.is_empty() {
            continue;
        }
        if sec < position.section {
            if let Some(full) = full_section_span(sec, sents) {
                spans.push(full);
            }
        } else {
            let last_s = (position.sentence as usize).min(sents.len() - 1);
            let end_offset = utf16_len(&sents[last_s]);
            let sp = TextSpan {
                section: sec,
                start: TextPoint { sentence: 0, offset: 0 },
                end: TextPoint { sentence: last_s as u32, offset: end_offset },
            };
            spans.push(sp);
        }
    }

    let _ = record_spans_internal(core, book_id, &text.revision.digest, None, spans)?;
    build_coverage_summary(core, book_id, ui_lang)
}

/// Reads the device-local persistent per-book "always search whole book" preference.
/// Spec §7: stored per-device, per-book — switching devices always starts in ReadOnly.
pub(crate) fn whole_book_pref(core: &YuyueCore, book_id: &str) -> Result<bool> {
    let store = lock(&core.store);
    Ok(store
        .local_get(&scope_local_key(book_id))?
        .and_then(|v| v.as_bool())
        .unwrap_or(false))
}

/// Sets the device-local persistent per-book "always search whole book" preference.
/// Revoking it (`whole == false`) immediately cancels any active whole-book turns for this book.
pub(crate) fn set_whole_book_pref(core: &YuyueCore, book_id: &str, whole: bool) -> Result<()> {
    lock(&core.store).local_set(&scope_local_key(book_id), &json!(whole))?;
    if !whole {
        cancel_book_turns(core, book_id, true);
        for session in lock(&core.companion.research_sessions).values_mut() {
            if session.slots.iter().any(|slot| slot.book_id == book_id && slot.scope != super::CompanionScope::ReadOnly) {
                session.revoke_book(book_id);
            }
        }
    }
    Ok(())
}

/// Invalidates all Book Companion authorizations, active turns, local indexes, materials,
/// jobs, and consents for `book_id` when the book is deleted. Writes an empty-baseline DAG
/// calibration node in the same library store so re-importing the same file hash can never
/// resurrect old coverage or whole-book authorization (spec §7 & migration).
pub(crate) fn invalidate_book_on_delete_internal(core: &YuyueCore, book_id: &str) {
    cancel_book_turns(core, book_id, false);
    invalidate_book_term_index(core, book_id);

    // Write an empty-baseline calibration node superseding all active heads for every revision
    // digest known locally OR synced in CRDT registers, so deleting even a non-local book revokes
    // prior coverage and re-importing the same file hash can never resurrect old authorization.
    let mut digests: HashSet<String> = HashSet::new();
    if let Ok((revision, _, _, _)) = load_book_revision(core, book_id) {
        digests.insert(revision.digest);
    }
    {
        let mut store = lock(&core.store);
        for prefix in [format!("coverage/{book_id}/"), format!("coverage_node/{book_id}/")] {
            if let Ok(ents) = store.entities(&prefix) {
                for entity in ents.keys() {
                    if let Some(digest) = entity.strip_prefix(&prefix).and_then(|r| r.split('/').next())
                        && !digest.is_empty()
                    {
                        digests.insert(digest.to_string());
                    }
                }
            }
        }
        let device = store.device().to_string();
        for digest in digests {
            if let Ok(heads) = read_active_head_nodes(&store, book_id, &digest) {
                let parents: Vec<String> = heads.into_iter().map(|h| h.generation).collect();
                let next_gen = new_generation_id(&device, &parents);
                let node = GenerationNode {
                    generation: next_gen.clone(),
                    parents,
                    device: device.clone(),
                    created_at: now_ms(),
                    baseline: Vec::new(),
                };
                if let Ok(val) = serde_json::to_value(node) {
                    let _ = store.set(&node_entity(book_id, &digest, &next_gen), "node", val);
                }
            }
        }
    }

    // Clear device-local companion scope & cached revision for this book. Multi-book research notes
    // are kept with dead citations marked as "来源已移除" when rendered.
    {
        let mut store = lock(&core.store);
        let _ = store.local_delete(&scope_local_key(book_id));
        let _ = store.local_delete(&rev_local_key(book_id));
    }
    core.companion.clear_book_caches(book_id);
}

/// Ensures re-importing a previously deleted file starts cleanly without resurrecting local scope.
pub(crate) fn reset_local_scope_on_reimport(core: &YuyueCore, book_id: &str) {
    let mut store = lock(&core.store);
    let _ = store.local_delete(&scope_local_key(book_id));
    let _ = store.local_delete(&rev_local_key(book_id));
    drop(store);
    core.companion.clear_book_caches(book_id);
}

pub(crate) fn cancel_book_turns(core: &YuyueCore, book_id: &str, only_whole: bool) {
    let mut turns = lock(&core.companion.turns);
    for turn in turns.values_mut() {
        if turn.book_id == book_id && (!only_whole || turn.is_whole()) {
            turn.cancelled = true;
        }
    }
}

/// Builds a full `ReadCoverageSummary` for UI display, conflict resolution, & scope inspection.
pub(crate) fn build_coverage_summary(core: &YuyueCore, book_id: &str, ui_lang: &str) -> Result<ReadCoverageSummary> {
    let text = load_book_text(core, book_id)?;
    let cov = load_effective_coverage(core, &text)?;
    let whole_pref = whole_book_pref(core, book_id)?;

    let mut sections = Vec::new();
    let total_sections = text
        .manifest
        .sections
        .iter()
        .enumerate()
        .filter(|(i, s)| s.linear && s.kind == Kind::Text && !text.sentences.get(*i).is_none_or(Vec::is_empty))
        .count() as u32;

    for (&sec, spans) in &cov.by_section {
        let Some(sents) = text.sentences.get(sec as usize) else { continue };
        let full = full_section_span(sec, sents)
            .map(|f| spans.len() == 1 && spans[0] == f)
            .unwrap_or(false);
        let char_count: u32 = spans.iter().map(|sp| span_char_count(sents, sp)).sum();
        let label = safe_section_label(&text, sec, spans, false, ui_lang);
        sections.push(ReadSectionCoverage {
            section: sec,
            label,
            spans: spans.clone(),
            full,
            char_count,
        });
    }

    let conflict_branches = if cov.has_conflict {
        let store = lock(&core.store);
        let me = store.device().to_string();
        let mut out = Vec::with_capacity(cov.branches.len());
        for b in &cov.branches {
            let dev_name = if b.node.device.is_empty() {
                match ui_lang {
                    "en" => "Unknown device".into(),
                    "zh-Hant" => "未知裝置".into(),
                    _ => "未知设备".into(),
                }
            } else {
                store
                    .get(&format!("device/{}", b.node.device), "name")
                    .ok()
                    .flatten()
                    .and_then(|v| v.as_str().map(str::to_string))
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| {
                        if b.node.device == me {
                            match ui_lang {
                                "en" => "This device".into(),
                                "zh-Hant" => "本裝置".into(),
                                _ => "本设备".into(),
                            }
                        } else {
                            b.node.device.clone()
                        }
                    })
            };
            let mut chars = 0u32;
            for (&sec, spans) in &b.by_section {
                if let Some(sents) = text.sentences.get(sec as usize) {
                    chars += spans.iter().map(|sp| span_char_count(sents, sp)).sum::<u32>();
                }
            }
            let lbl = format_scope_label(&text, &b.by_section, false, false, ui_lang);
            out.push(CoverageBranchSummary {
                generation: b.node.generation.clone(),
                device_id: b.node.device.clone(),
                device_name: dev_name,
                scope_label: lbl,
                covered_sections: b.by_section.len() as u32,
                char_count: chars,
                created_at: b.node.created_at,
            });
        }
        out
    } else {
        Vec::new()
    };

    let scope_label = format_scope_label(&text, &cov.by_section, whole_pref, false, ui_lang);

    Ok(ReadCoverageSummary {
        revision: text.revision.clone(),
        generation: cov.generation,
        has_readable_text: text.has_readable_text,
        whole_book_pref: whole_pref,
        scope_label,
        covered_sections: sections.len() as u32,
        sections,
        total_sections,
        needs_legacy_confirm: cov.needs_legacy_confirm,
        legacy_breakpoint: cov.legacy_breakpoint,
        legacy_fraction: cov.legacy_fraction,
        has_conflict: cov.has_conflict,
        conflict_branches,
    })
}

/// Neutral section label when the chapter title is unavailable or not yet authorized.
pub(crate) fn neutral_section_label(text: &BookTextSnapshot, section: u32, ui_lang: &str) -> String {
    let display_num = section_display_ordinal(&text.manifest, section);
    match ui_lang {
        "en" => format!("Section {display_num}"),
        "zh-Hant" => format!("第 {display_num} 節"),
        _ => format!("第 {display_num} 节"),
    }
}

fn section_display_ordinal(manifest: &Manifest, section: u32) -> u32 {
    let mut n = 0u32;
    for (idx, info) in manifest.sections.iter().enumerate() {
        if info.linear && info.kind == Kind::Text && info.sentences > 0 {
            n += 1;
        }
        if idx as u32 == section {
            return n.max(1);
        }
    }
    section + 1
}

/// Returns a spoiler-safe display label for `section`.
///
/// Rule (design spec §3): When `is_whole` is false, a section's title is NEVER revealed unless
/// the title's text itself appears inside the section's authorized text spans; otherwise a
/// neutral label (`第 N 节` / `Section N`) is returned.
pub(crate) fn safe_section_label(
    text: &BookTextSnapshot,
    section: u32,
    authorized_spans: &[TextSpan],
    is_whole: bool,
    ui_lang: &str,
) -> String {
    let candidate = text
        .manifest
        .sections
        .get(section as usize)
        .and_then(|s| s.title.as_deref())
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .or_else(|| {
            text.manifest
                .toc
                .iter()
                .find(|t| t.section == section && !t.title.trim().is_empty())
                .map(|t| t.title.trim())
        });

    let Some(title) = candidate else {
        return neutral_section_label(text, section, ui_lang);
    };

    if is_whole {
        return title.to_string();
    }

    if authorized_spans.is_empty() {
        return neutral_section_label(text, section, ui_lang);
    }

    let Some(sents) = text.sentences.get(section as usize) else {
        return neutral_section_label(text, section, ui_lang);
    };
    let needle = compact_norm(title);
    if needle.is_empty() {
        return neutral_section_label(text, section, ui_lang);
    }
    for sp in authorized_spans {
        let hay = compact_norm(&slice_span(sents, sp));
        if hay.contains(&needle) {
            return title.to_string();
        }
    }
    neutral_section_label(text, section, ui_lang)
}

/// Formats a concise human-readable scope summary (e.g., `"已读 · 第 1–3 节，第 8 节部分"`).
pub(crate) fn format_scope_label(
    text: &BookTextSnapshot,
    by_section: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    is_once: bool,
    ui_lang: &str,
) -> String {
    if is_whole {
        return match (is_once, ui_lang) {
            (true, "en") => "Whole book (this question)".into(),
            (true, "zh-Hant") => "本次全書".into(),
            (true, _) => "本次全书".into(),
            (false, "en") => "Whole book".into(),
            (false, "zh-Hant") => "全書".into(),
            (false, _) => "全书".into(),
        };
    }

    if !text.has_readable_text {
        return match ui_lang {
            "en" => "Background only (no text)".into(),
            "zh-Hant" => "僅背景說明（無對齊正文）".into(),
            _ => "仅背景说明（无对齐正文）".into(),
        };
    }

    if by_section.is_empty() {
        return match ui_lang {
            "en" => "Read only · no confirmed passages yet".into(),
            "zh-Hant" => "僅限已讀 · 尚無已確認正文".into(),
            _ => "仅限已读 · 尚无已确认正文".into(),
        };
    }

    let mut entries: Vec<(u32, bool)> = Vec::new();
    for (&sec, spans) in by_section {
        let Some(sents) = text.sentences.get(sec as usize) else { continue };
        let full = full_section_span(sec, sents)
            .map(|f| spans.len() == 1 && spans[0] == f)
            .unwrap_or(false);
        entries.push((section_display_ordinal(&text.manifest, sec), full));
    }

    let mut parts: Vec<String> = Vec::new();
    let mut i = 0;
    while i < entries.len() {
        let (ord, full) = entries[i];
        if full {
            let mut end_ord = ord;
            while i + 1 < entries.len() && entries[i + 1].1 && entries[i + 1].0 == end_ord + 1 {
                i += 1;
                end_ord = entries[i].0;
            }
            let part = match ui_lang {
                "en" => {
                    if end_ord > ord { format!("Sec. {ord}–{end_ord}") } else { format!("Sec. {ord}") }
                }
                "zh-Hant" => {
                    if end_ord > ord { format!("第 {ord}–{end_ord} 節") } else { format!("第 {ord} 節") }
                }
                _ => {
                    if end_ord > ord { format!("第 {ord}–{end_ord} 节") } else { format!("第 {ord} 节") }
                }
            };
            parts.push(part);
        } else {
            let part = match ui_lang {
                "en" => format!("Sec. {ord} (partial)"),
                "zh-Hant" => format!("第 {ord} 節部分"),
                _ => format!("第 {ord} 节部分"),
            };
            parts.push(part);
        }
        i += 1;
    }

    if parts.len() > 3 {
        let head = parts[..2].join(if ui_lang == "en" { ", " } else { "，" });
        let tail = &parts[parts.len() - 1];
        let rest = parts.len() - 3;
        return match ui_lang {
            "en" => format!("Read · {head}, +{rest} more, {tail}"),
            "zh-Hant" => format!("已讀 · {head} 等 {total} 處，{tail}", total = parts.len()),
            _ => format!("已读 · {head} 等 {total} 处，{tail}", total = parts.len()),
        };
    }

    let joined = parts.join(if ui_lang == "en" { ", " } else { "，" });
    match ui_lang {
        "en" => format!("Read · {joined}"),
        "zh-Hant" => format!("已讀 · {joined}"),
        _ => format!("已读 · {joined}"),
    }
}
