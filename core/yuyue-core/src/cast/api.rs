//! UniFFI API surface on `YuyueCore` for the clean-slate `cast` engine.
//!
//! Every method here is thin, deterministic, synced via `store` (`cast/<book>/...`),
//! and shared identically across macOS, iOS, Android, and Windows.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};

use super::audio;
use super::caster;
use super::chunk::{SectionLayout, analyze_section};
use super::protocol;
use super::yyscript;
use super::{
    BubbleLine, CastApplyResult, CastAudioPolish, CastCharacter, CastChunkPrompt, CastConfig,
    CastEditOp, CastLinePick, CastPlaySegment, CastScriptSource, CastSectionStatus, CastVoiceSlot,
    CharacterAge, CharacterGender, SpeakerRef, StoredBookCast, StoredCharacter, StoredQuoteLabel,
    StoredSectionScript, UtteranceKind, avatar, color, names_match,
};
use crate::api::{YuyueCore, lock};
use crate::error::Result;

/// In-memory cache of analyzed section layouts & paragraph boundaries for fast UI/playback queries.
#[derive(Default)]
pub struct CastRuntime {
    layouts: HashMap<(String, u32), Arc<SectionLayout>>,
    paragraph_starts: HashMap<(String, u32), Arc<Vec<u32>>>,
    has_dialogue: HashMap<String, bool>,
}

pub type CastState = Mutex<CastRuntime>;

fn cast_entity(book_id: &str) -> String {
    format!("cast/{book_id}")
}

fn sec_field(section: u32) -> String {
    format!("sec_{section}")
}

fn paragraph_starts_in(html: &str) -> Vec<u32> {
    let mut out = Vec::new();
    let mut fresh = true;
    let mut rest = html;
    while let Some(k) = rest.find('<') {
        rest = &rest[k + 1..];
        let name: String = rest
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric())
            .collect::<String>()
            .to_ascii_lowercase();
        if matches!(
            name.as_str(),
            "p" | "div" | "li" | "blockquote" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "br" | "tr" | "dd" | "dt"
        ) {
            fresh = true;
        }
        if name == "span"
            && let Some(end) = rest.find('>')
            && let Some(at) = rest[..end].find("data-s=\"")
        {
            let n: String = rest[at + 8..]
                .chars()
                .take_while(char::is_ascii_digit)
                .collect();
            if let Ok(n) = n.parse::<u32>() {
                if fresh && n > 0 {
                    out.push(n);
                }
                fresh = false;
            }
        }
    }
    out
}

impl YuyueCore {
    pub(crate) fn forget_cast(&self, book_id: &str) {
        let mut st = lock(&self.cast);
        st.layouts.retain(|(b, _), _| b != book_id);
        st.paragraph_starts.retain(|(b, _), _| b != book_id);
        st.has_dialogue.remove(book_id);
    }

    pub(crate) fn forget_all_cast(&self) {
        let mut st = lock(&self.cast);
        st.layouts.clear();
        st.paragraph_starts.clear();
        st.has_dialogue.clear();
    }

    fn section_layout(&self, book_id: &str, section: u32) -> Result<(Vec<String>, Arc<SectionLayout>)> {
        let sentences = self.sentences(book_id.to_string(), section)?;
        if let Some(cached) = lock(&self.cast).layouts.get(&(book_id.to_string(), section)) {
            return Ok((sentences, cached.clone()));
        }
        let analyzed = Arc::new(analyze_section(&sentences));
        lock(&self.cast)
            .layouts
            .insert((book_id.to_string(), section), analyzed.clone());
        Ok((sentences, analyzed))
    }

    fn section_paragraph_starts(&self, book_id: &str, section: u32) -> Arc<Vec<u32>> {
        if let Some(p) = lock(&self.cast)
            .paragraph_starts
            .get(&(book_id.to_string(), section))
        {
            return p.clone();
        }
        let Ok(html) = self
            .book_dir(book_id)
            .and_then(|d| crate::book::section_html(&d, section))
        else {
            return Arc::new(Vec::new());
        };
        let parsed = Arc::new(paragraph_starts_in(&html));
        lock(&self.cast)
            .paragraph_starts
            .insert((book_id.to_string(), section), parsed.clone());
        parsed
    }

    pub(crate) fn load_book_cast(&self, book_id: &str) -> StoredBookCast {
        self.read_store()
            .ok()
            .and_then(|s| s.get(&cast_entity(book_id), "cast").ok().flatten())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    }

    fn save_book_cast(&self, book_id: &str, cast: &StoredBookCast) -> Result<()> {
        lock(&self.store).set(
            &cast_entity(book_id),
            "cast",
            serde_json::to_value(cast).unwrap_or(Value::Null),
        )?;
        Ok(())
    }

    fn load_section_script(&self, book_id: &str, section: u32, chapter_hash: &str) -> StoredSectionScript {
        let loaded: Option<StoredSectionScript> = self
            .read_store()
            .ok()
            .and_then(|s| s.get(&cast_entity(book_id), &sec_field(section)).ok().flatten())
            .and_then(|v| serde_json::from_value(v).ok());
        match loaded {
            Some(sc) if sc.chapter_hash.is_empty() || sc.chapter_hash == chapter_hash => sc,
            _ => StoredSectionScript {
                section,
                chapter_hash: chapter_hash.to_string(),
                ..Default::default()
            },
        }
    }

    fn save_section_script(&self, book_id: &str, script: &StoredSectionScript) -> Result<()> {
        lock(&self.store).set(
            &cast_entity(book_id),
            &sec_field(script.section),
            serde_json::to_value(script).unwrap_or(Value::Null),
        )?;
        Ok(())
    }

    fn load_all_section_scripts(&self, book_id: &str) -> HashMap<u32, StoredSectionScript> {
        let mut out = HashMap::new();
        let Ok(store) = self.read_store() else {
            return out;
        };
        let Ok(fields) = store.fields(&cast_entity(book_id)) else {
            return out;
        };
        for (k, v) in fields {
            if let Some(rest) = k.strip_prefix("sec_")
                && let Ok(sec) = rest.parse::<u32>()
                && let Ok(sc) = serde_json::from_value::<StoredSectionScript>(v)
            {
                out.insert(sec, sc);
            }
        }
        out
    }

    fn book_fingerprint(&self, book_id: &str) -> String {
        let mut h = blake3::Hasher::new();
        if let Ok(detail) = self.book(book_id.to_string()) {
            h.update(detail.summary.title.as_bytes());
            let total = detail.sections.len().min(5);
            for s in 0..total {
                if let Ok((_, lay)) = self.section_layout(book_id, s as u32) {
                    h.update(lay.chapter_hash.as_bytes());
                }
            }
        }
        h.finalize().to_hex()[..16].to_string()
    }
}

#[uniffi::export]
impl YuyueCore {
    // ── Configuration & dialogue detection ────────────────────────────────────

    /// Returns per-book multi-voice configuration (defaults to Off).
    pub fn cast_config(&self, book_id: String) -> Result<CastConfig> {
        self.book_dir(&book_id)?;
        let cfg = self
            .read_store()?
            .get(&cast_entity(&book_id), "config")?
            .and_then(|v| serde_json::from_value::<CastConfig>(v).ok())
            .unwrap_or_default();
        Ok(cfg)
    }

    /// Saves per-book multi-voice configuration (synced across devices).
    pub fn cast_set_config(&self, book_id: String, config: CastConfig) -> Result<()> {
        self.book_dir(&book_id)?;
        lock(&self.store).set(
            &cast_entity(&book_id),
            "config",
            serde_json::to_value(&config).unwrap_or(Value::Null),
        )?;
        Ok(())
    }

    /// Whether the book contains enough spoken dialogue to surface multi-voice / bubble controls.
    /// Samples up to 8 sections across the book; cached in memory.
    pub fn book_has_dialogue(&self, book_id: String) -> Result<bool> {
        if let Some(&cached) = lock(&self.cast).has_dialogue.get(&book_id) {
            return Ok(cached);
        }
        let detail = self.book(book_id.clone())?;
        let n = detail.sections.len();
        if n == 0 {
            return Ok(false);
        }
        let step = (n / 8).max(1);
        let mut quote_total = 0usize;
        let mut sec = 0usize;
        while sec < n && quote_total < 3 {
            if let Ok((_, lay)) = self.section_layout(&book_id, sec as u32) {
                quote_total += lay.quotes.len();
            }
            sec += step;
        }
        let has = quote_total >= 3;
        lock(&self.cast).has_dialogue.insert(book_id, has);
        Ok(has)
    }

    // ── Decoupled Dialogue Bubbles (reads directly from ChapterScript) ────────

    pub fn book_bubbles(&self, book_id: String) -> Result<bool> {
        self.book_dir(&book_id)?;
        Ok(self
            .read_store()?
            .get(&cast_entity(&book_id), "bubbles")?
            .and_then(|v| v.as_bool())
            .unwrap_or(false))
    }

    pub fn set_book_bubbles(&self, book_id: String, on: bool) -> Result<()> {
        self.book_dir(&book_id)?;
        lock(&self.store).set(&cast_entity(&book_id), "bubbles", json!(on))?;
        Ok(())
    }

    /// Dialogue bubbles for `section`, reading directly from `ChapterScript` (independent of audio).
    pub fn section_bubbles(&self, book_id: String, section: u32) -> Result<Vec<BubbleLine>> {
        let (_, lay) = self.section_layout(&book_id, section)?;
        if lay.quotes.is_empty() {
            return Ok(Vec::new());
        }
        let cast = self.load_book_cast(&book_id);
        let script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        let label_by_quote: HashMap<u32, &StoredQuoteLabel> =
            script.labels.iter().map(|l| (l.quote_index, l)).collect();
        let char_by_id: HashMap<&str, &StoredCharacter> =
            cast.characters.iter().map(|c| (c.id.as_str(), c)).collect();
        let all_names: Vec<String> = cast.characters.iter().map(|c| c.name.clone()).collect();

        let mut out = Vec::with_capacity(lay.quotes.len());
        for q in &lay.quotes {
            let lbl = label_by_quote.get(&q.quote_index).copied();
            let utterance_kind = lbl.map(|l| l.utterance_kind).unwrap_or(UtteranceKind::Dialogue);
            let mood = lbl.map(|l| l.mood).unwrap_or(super::CastMood::Neutral);
            let direction = lbl.map(|l| l.direction.clone()).unwrap_or_default();
            match lbl.map(|l| &l.speaker) {
                Some(SpeakerRef::NotSpeech) => continue,
                Some(SpeakerRef::Character { id }) => {
                    if let Some(ch) = char_by_id.get(id.as_str()) {
                        out.push(BubbleLine {
                            first: q.first_sentence,
                            last: q.last_sentence,
                            start: q.inner_start,
                            end: q.inner_end,
                            who: Some(ch.name.clone()),
                            role_id: Some(ch.id.clone()),
                            avatar: avatar(&ch.name, &all_names),
                            color: color(&ch.name).to_string(),
                            right: ch.bubble_right,
                            quote_index: q.quote_index,
                            utterance_kind,
                            mood,
                            direction,
                        });
                    }
                }
                Some(SpeakerRef::Group) => {
                    let group_name = crate::i18n::tr("众人", "Crowd");
                    out.push(BubbleLine {
                        first: q.first_sentence,
                        last: q.last_sentence,
                        start: q.inner_start,
                        end: q.inner_end,
                        who: Some(group_name.clone()),
                        role_id: None,
                        avatar: avatar(&group_name, &all_names),
                        color: color(&group_name).to_string(),
                        right: false,
                        quote_index: q.quote_index,
                        utterance_kind,
                        mood,
                        direction,
                    });
                }
                _ => {
                    // Unattributed quotes stay clean normal prose in Reader (`who: None`),
                    // while preserving array entry for optional passive lookup.
                    out.push(BubbleLine {
                        first: q.first_sentence,
                        last: q.last_sentence,
                        start: q.inner_start,
                        end: q.inner_end,
                        who: None,
                        role_id: None,
                        avatar: "?".into(),
                        color: "#7A7A7A".into(),
                        right: false,
                        quote_index: q.quote_index,
                        utterance_kind,
                        mood,
                        direction,
                    });
                }
            }
        }
        Ok(out)
    }

    // ── 1-Pass Streaming Attribution Engine ───────────────────────────────────

    /// Returns attribution progress & dialogue stats for `section`.
    pub fn cast_section_status(&self, book_id: String, section: u32) -> Result<CastSectionStatus> {
        let (_, lay) = self.section_layout(&book_id, section)?;
        let script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        let attributed = script
            .labels
            .iter()
            .filter(|l| !matches!(l.speaker, SpeakerRef::Unattributed))
            .count() as u32;
        Ok(CastSectionStatus {
            total_chunks: lay.chunks.len() as u32,
            done_chunks: script
                .done_chunks
                .iter()
                .filter(|&&c| (c as usize) < lay.chunks.len())
                .count() as u32,
            total_quotes: lay.quotes.len() as u32,
            attributed_quotes: attributed,
            has_dialogue: !lay.quotes.is_empty(),
            script_source: script.source,
        })
    }

    /// Returns the next unfinished chunk prompt for `section`, or `None` once attributed.
    pub fn cast_next_chunk_prompt(&self, book_id: String, section: u32) -> Result<Option<CastChunkPrompt>> {
        let (sentences, lay) = self.section_layout(&book_id, section)?;
        if lay.chunks.is_empty() {
            return Ok(None);
        }
        let cast = self.load_book_cast(&book_id);
        let script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        let Some(chunk) = lay
            .chunks
            .iter()
            .find(|c| !script.done_chunks.contains(&c.chunk_index))
        else {
            return Ok(None);
        };
        Ok(Some(protocol::build_chunk_prompt(
            &cast, &script, &sentences, &lay, chunk, section,
        )))
    }

    /// Applies streamed or final 5-line protocol text for `(section, chunk_index)`.
    pub fn cast_apply_chunk_lines(
        &self,
        book_id: String,
        section: u32,
        chunk_index: u32,
        text: String,
        is_final: bool,
    ) -> Result<CastApplyResult> {
        let (_, lay) = self.section_layout(&book_id, section)?;
        let mut cast = self.load_book_cast(&book_id);
        let mut script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        let res = protocol::parse_and_apply_chunk(
            &mut cast,
            &mut script,
            &lay,
            chunk_index,
            &text,
            is_final,
        );
        self.save_book_cast(&book_id, &cast)?;
        self.save_section_script(&book_id, &script)?;
        Ok(res)
    }

    // ── Minimal Cast Sheet & Single-Line Tap-to-Fix ───────────────────────────

    /// Spoiler-safe character list up to and including `upto_section` (current section speakers first).
    pub fn cast_characters(&self, book_id: String, upto_section: u32) -> Result<Vec<CastCharacter>> {
        self.book_dir(&book_id)?;
        let cast = self.load_book_cast(&book_id);
        let scripts = self.load_all_section_scripts(&book_id);

        let mut lines_here: HashMap<&str, u32> = HashMap::new();
        let mut lines_so_far: HashMap<&str, u32> = HashMap::new();
        for (&sec, sc) in &scripts {
            if sec > upto_section {
                continue;
            }
            for lbl in &sc.labels {
                if let SpeakerRef::Character { id } = &lbl.speaker {
                    *lines_so_far.entry(id.as_str()).or_insert(0) += 1;
                    if sec == upto_section {
                        *lines_here.entry(id.as_str()).or_insert(0) += 1;
                    }
                }
            }
        }

        let visible: Vec<&StoredCharacter> = cast
            .characters
            .iter()
            .filter(|c| c.first_section <= upto_section || lines_so_far.contains_key(c.id.as_str()))
            .collect();
        let all_names: Vec<String> = visible.iter().map(|c| c.name.clone()).collect();

        let mut out: Vec<CastCharacter> = visible
            .into_iter()
            .map(|c| CastCharacter {
                id: c.id.clone(),
                name: c.name.clone(),
                aliases: c.aliases.clone(),
                gender: c.gender,
                age: c.age,
                voice_persona: c.voice_persona.clone(),
                lines_here: lines_here.get(c.id.as_str()).copied().unwrap_or(0),
                lines_so_far: lines_so_far
                    .get(c.id.as_str())
                    .copied()
                    .unwrap_or(c.total_lines),
                first_section: c.first_section,
                avatar: avatar(&c.name, &all_names),
                color: color(&c.name).to_string(),
                voice_override: c.voice_override.clone(),
                bubble_right: c.bubble_right,
            })
            .collect();

        out.sort_by(|a, b| {
            b.lines_here
                .cmp(&a.lines_here)
                .then_with(|| b.lines_so_far.cmp(&a.lines_so_far))
                .then_with(|| a.first_section.cmp(&b.first_section))
                .then_with(|| a.id.cmp(&b.id))
        });
        Ok(out)
    }

    /// Applies an edit from the minimal `角色` sheet (voice override, gender, rename, alias, merge).
    pub fn cast_edit_character(&self, book_id: String, op: CastEditOp) -> Result<()> {
        self.book_dir(&book_id)?;
        let mut cast = self.load_book_cast(&book_id);
        match op {
            CastEditOp::SetVoice { char_id, voice_id } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id) {
                    ch.voice_override = voice_id.filter(|s| !s.trim().is_empty());
                }
            }
            CastEditOp::SetPersona { char_id, persona } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id) {
                    ch.voice_persona = persona.trim().to_string();
                }
            }
            CastEditOp::SetGender { char_id, gender } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id) {
                    ch.gender = gender;
                }
            }
            CastEditOp::SetAge { char_id, age } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id) {
                    ch.age = age;
                }
            }
            CastEditOp::SetBubbleRight { char_id, right } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id) {
                    ch.bubble_right = right;
                }
            }
            CastEditOp::Rename { char_id, name } => {
                let clean = name.trim();
                if !clean.is_empty()
                    && let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id)
                {
                    let old = ch.name.clone();
                    if !names_match(&old, clean) && !ch.aliases.iter().any(|a| names_match(a, &old)) {
                        ch.aliases.push(old);
                    }
                    ch.aliases.retain(|a| !names_match(a, clean));
                    ch.name = clean.to_string();
                }
            }
            CastEditOp::AddAlias { char_id, alias } => {
                let clean = alias.trim();
                if !clean.is_empty()
                    && let Some(ch) = cast.characters.iter_mut().find(|c| c.id == char_id)
                    && !names_match(&ch.name, clean)
                    && !ch.aliases.iter().any(|a| names_match(a, clean))
                {
                    ch.aliases.push(clean.to_string());
                }
            }
            CastEditOp::Merge { source_id, target_id } => {
                if source_id == target_id {
                    return Ok(());
                }
                let Some(src_pos) = cast.characters.iter().position(|c| c.id == source_id) else {
                    return Ok(());
                };
                if !cast.characters.iter().any(|c| c.id == target_id) {
                    return Ok(());
                }
                let src = cast.characters.remove(src_pos);
                if let Some(dst) = cast.characters.iter_mut().find(|c| c.id == target_id) {
                    if !names_match(&dst.name, &src.name)
                        && !dst.aliases.iter().any(|a| names_match(a, &src.name))
                    {
                        dst.aliases.push(src.name.clone());
                    }
                    for a in src.aliases {
                        if !names_match(&dst.name, &a)
                            && !dst.aliases.iter().any(|x| names_match(x, &a))
                        {
                            dst.aliases.push(a);
                        }
                    }
                    dst.first_section = dst.first_section.min(src.first_section);
                    dst.last_seen_section = dst.last_seen_section.max(src.last_seen_section);
                    dst.total_lines += src.total_lines;
                    if dst.gender == CharacterGender::Unknown {
                        dst.gender = src.gender;
                    }
                    if dst.age == CharacterAge::Unknown {
                        dst.age = src.age;
                    }
                    if dst.voice_persona.is_empty() && !src.voice_persona.is_empty() {
                        dst.voice_persona = src.voice_persona;
                    }
                }
                // Re-point every saved section label from `source_id` -> `target_id`.
                let mut scripts = self.load_all_section_scripts(&book_id);
                for sc in scripts.values_mut() {
                    let mut touched = false;
                    for lbl in &mut sc.labels {
                        if matches!(&lbl.speaker, SpeakerRef::Character { id } if id == &source_id) {
                            lbl.speaker = SpeakerRef::Character { id: target_id.clone() };
                            touched = true;
                        }
                        if lbl.addressee.as_deref() == Some(source_id.as_str()) {
                            lbl.addressee = Some(target_id.clone());
                            touched = true;
                        }
                    }
                    if sc.scene_chars.iter().any(|id| id == &source_id) {
                        sc.scene_chars.retain(|id| id != &source_id);
                        if !sc.scene_chars.contains(&target_id) {
                            sc.scene_chars.push(target_id.clone());
                        }
                        touched = true;
                    }
                    if touched {
                        self.save_section_script(&book_id, sc)?;
                    }
                }
                cast.last_scene_chars.retain(|id| id != &source_id);
            }
            CastEditOp::RemoveCharacter { char_id } => {
                let before = cast.characters.len();
                cast.characters.retain(|c| c.id != char_id);
                if cast.characters.len() == before {
                    return Ok(());
                }
                let mut scripts = self.load_all_section_scripts(&book_id);
                for sc in scripts.values_mut() {
                    let mut touched = false;
                    for lbl in &mut sc.labels {
                        if matches!(&lbl.speaker, SpeakerRef::Character { id } if id == &char_id) {
                            lbl.speaker = SpeakerRef::NotSpeech;
                            lbl.manual = true;
                            touched = true;
                        }
                        if lbl.addressee.as_deref() == Some(char_id.as_str()) {
                            lbl.addressee = None;
                            touched = true;
                        }
                    }
                    if sc.scene_chars.iter().any(|id| id == &char_id) {
                        sc.scene_chars.retain(|id| id != &char_id);
                        touched = true;
                    }
                    if touched {
                        self.save_section_script(&book_id, sc)?;
                    }
                }
                cast.last_scene_chars.retain(|id| id != &char_id);
            }
        }
        self.save_book_cast(&book_id, &cast)
    }

    /// Single-line in-place correction: updates ONLY `quote_index` and returns its invalidated key.
    pub fn cast_set_line_speaker(
        &self,
        book_id: String,
        section: u32,
        quote_index: u32,
        pick: CastLinePick,
    ) -> Result<String> {
        let (_, lay) = self.section_layout(&book_id, section)?;
        let Some(q) = lay.quotes.get(quote_index as usize) else {
            return Ok(String::new());
        };
        let mut cast = self.load_book_cast(&book_id);
        let mut script = self.load_section_script(&book_id, section, &lay.chapter_hash);

        let speaker = match pick {
            CastLinePick::Character { id } => {
                if let Some(ch) = cast.characters.iter_mut().find(|c| c.id == id) {
                    ch.last_seen_section = ch.last_seen_section.max(section);
                    ch.total_lines += 1;
                }
                SpeakerRef::Character { id }
            }
            CastLinePick::NewCharacter { name, gender } => {
                let clean = name.trim();
                let id = if let Some(existing) = cast
                    .characters
                    .iter()
                    .find(|c| names_match(&c.name, clean) || c.aliases.iter().any(|a| names_match(a, clean)))
                {
                    existing.id.clone()
                } else {
                    let new_id = format!("c{}", cast.next_id);
                    cast.next_id += 1;
                    cast.characters.push(StoredCharacter {
                        id: new_id.clone(),
                        name: clean.to_string(),
                        aliases: Vec::new(),
                        gender,
                        age: CharacterAge::Unknown,
                        voice_persona: String::new(),
                        first_section: section,
                        last_seen_section: section,
                        total_lines: 1,
                        voice_override: None,
                        bubble_right: false,
                    });
                    new_id
                };
                SpeakerRef::Character { id }
            }
            CastLinePick::Group => SpeakerRef::Group,
            CastLinePick::NotSpeech => SpeakerRef::NotSpeech,
            CastLinePick::Clear => SpeakerRef::Unattributed,
        };

        let is_manual = !matches!(speaker, SpeakerRef::Unattributed);
        if let Some(slot) = script.labels.iter_mut().find(|l| l.quote_index == quote_index) {
            slot.speaker = speaker;
            slot.manual = is_manual;
        } else {
            script.labels.push(StoredQuoteLabel {
                quote_index,
                anchor_hash: q.anchor_hash.clone(),
                speaker,
                addressee: None,
                utterance_kind: UtteranceKind::Dialogue,
                mood: super::CastMood::Neutral,
                direction: String::new(),
                manual: is_manual,
            });
            script.labels.sort_by_key(|l| l.quote_index);
        }
        if script.source == CastScriptSource::None {
            script.source = CastScriptSource::Manual;
        }

        self.save_book_cast(&book_id, &cast)?;
        self.save_section_script(&book_id, &script)?;
        Ok(format!("{section}:{}:{quote_index}", q.first_sentence))
    }

    /// Single-line delivery override: updates ONLY utterance kind, mood, and natural-language direction.
    pub fn cast_set_line_delivery(
        &self,
        book_id: String,
        section: u32,
        quote_index: u32,
        utterance_kind: UtteranceKind,
        mood: super::CastMood,
        direction: String,
    ) -> Result<String> {
        let (_, lay) = self.section_layout(&book_id, section)?;
        let Some(q) = lay.quotes.get(quote_index as usize) else {
            return Ok(String::new());
        };
        let mut script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        let clean_dir: String = direction.trim().chars().take(24).collect();

        if let Some(slot) = script.labels.iter_mut().find(|l| l.quote_index == quote_index) {
            slot.utterance_kind = utterance_kind;
            slot.mood = mood;
            slot.direction = clean_dir;
            slot.manual = true;
        } else {
            script.labels.push(StoredQuoteLabel {
                quote_index,
                anchor_hash: q.anchor_hash.clone(),
                speaker: SpeakerRef::Unattributed,
                addressee: None,
                utterance_kind,
                mood,
                direction: clean_dir,
                manual: true,
            });
            script.labels.sort_by_key(|l| l.quote_index);
        }
        if script.source == CastScriptSource::None {
            script.source = CastScriptSource::Manual;
        }
        self.save_section_script(&book_id, &script)?;
        Ok(format!("{section}:{}:{quote_index}", q.first_sentence))
    }

    // ── Deterministic Casting & Playback Plan ─────────────────────────────────

    /// Builds the complete coalesced playback plan for `section` using native Yuyue voices.
    pub fn cast_section_plan(
        &self,
        book_id: String,
        section: u32,
        voices: Vec<CastVoiceSlot>,
        default_narrator_voice: String,
    ) -> Result<Vec<CastPlaySegment>> {
        let (sentences, lay) = self.section_layout(&book_id, section)?;
        let para_starts = self.section_paragraph_starts(&book_id, section);
        let cfg = self.cast_config(book_id.clone())?;
        let cast = self.load_book_cast(&book_id);
        let script = self.load_section_script(&book_id, section, &lay.chapter_hash);
        Ok(caster::build_section_plan(
            &book_id,
            &sentences,
            &para_starts,
            &lay,
            &cast,
            &script,
            &cfg,
            &voices,
            &default_narrator_voice,
        ))
    }

    // ── `.yyscript` Shared Script Export / Import & Book Reset ────────────────

    /// Exports a text-free `.yyscript` JSON string for sharing (zero copyrighted prose),
    /// including cast attributions and optional theatre storyboard anchors.
    pub fn cast_export_script(&self, book_id: String) -> Result<String> {
        self.book_dir(&book_id)?;
        let cast = self.load_book_cast(&book_id);
        let scripts: Vec<StoredSectionScript> =
            self.load_all_section_scripts(&book_id).into_values().collect();
        let episodes = self.load_all_theatre_episodes(&book_id);
        let mut hashes: Vec<(String, usize)> = Vec::with_capacity(episodes.len());
        for (idx, ep) in episodes.iter().enumerate() {
            let h = self
                .section_layout(&book_id, ep.section)
                .map(|(_, lay)| lay.chapter_hash.clone())
                .unwrap_or_default();
            hashes.push((h, idx));
        }
        let ep_refs: Vec<(&str, &crate::theatre::TheatreEpisode)> = hashes
            .iter()
            .map(|(h, idx)| (h.as_str(), &episodes[*idx]))
            .collect();
        let fp = self.book_fingerprint(&book_id);
        yyscript::export_yyscript(&fp, &cast, &scripts, &ep_refs)
    }

    /// Imports a `.yyscript` JSON string via BLAKE3 anchor matching, returning imported quote count.
    pub fn cast_import_script(&self, book_id: String, json: String) -> Result<u32> {
        let detail = self.book(book_id.clone())?;
        let mut layouts = Vec::with_capacity(detail.sections.len());
        let mut sents_by_sec = HashMap::new();
        for s in 0..detail.sections.len() as u32 {
            if let Ok((_, lay)) = self.section_layout(&book_id, s) {
                layouts.push((s, (*lay).clone()));
            }
            if let Ok(sents) = self.sentences(book_id.clone(), s) {
                let title = detail
                    .sections
                    .get(s as usize)
                    .and_then(|sec| sec.title.clone())
                    .unwrap_or_else(|| format!("第 {} 章", s + 1));
                sents_by_sec.insert(s, (title, sents));
            }
        }
        let mut cast = self.load_book_cast(&book_id);
        let existing = self.load_all_section_scripts(&book_id);
        let (updated, imported_episodes, imported_count) =
            yyscript::import_yyscript(&book_id, &json, &mut cast, &layouts, &existing, &sents_by_sec)?;
        self.save_book_cast(&book_id, &cast)?;
        for sc in &updated {
            self.save_section_script(&book_id, sc)?;
        }
        for ep in imported_episodes {
            // Only seed imported storyboards when the local device doesn't already have rendered audio.
            let has_audio = self
                .theatre_episode(book_id.clone(), ep.section)
                .ok()
                .flatten()
                .is_some_and(|cur| cur.scenes.iter().any(|s| s.audio_rel_path.is_some()));
            if !has_audio {
                let _ = self.theatre_save_episode(book_id.clone(), ep);
            }
        }
        Ok(imported_count)
    }

    /// Clears all attributed scripts & characters for `book_id` (keeps config intact).
    pub fn cast_clear_book(&self, book_id: String) -> Result<()> {
        self.book_dir(&book_id)?;
        let entity = cast_entity(&book_id);
        let fields = self.read_store()?.fields(&entity)?;
        let mut store = lock(&self.store);
        for (k, _) in fields {
            if k == "cast" || k.starts_with("sec_") {
                store.set(&entity, &k, Value::Null)?;
            }
        }
        drop(store);
        self.forget_cast(&book_id);
        Ok(())
    }

    // ── 1ms DSP Audio Polish ──────────────────────────────────────────────────

    /// Trims excess silence, normalizes speech loudness to -18 LUFS, applies optional
    /// inner-thought intimacy EQ, and appends pause silence.
    pub fn cast_polish_pcm(
        &self,
        samples: Vec<f32>,
        rate: u32,
        pause_after_ms: u32,
        utterance_kind: UtteranceKind,
    ) -> CastAudioPolish {
        audio::polish_pcm_for_utterance(&samples, rate, pause_after_ms, utterance_kind)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn end_to_end_streaming_attribution_bubbles_edit_yyscript_and_plan() {
        let tmp = std::env::temp_dir().join(format!("yy-cast-e2e-{}", getrandom::u64().unwrap()));
        std::fs::create_dir_all(&tmp).unwrap();
        let book_txt = tmp.join("hlm.txt");
        std::fs::write(
            &book_txt,
            "红楼梦试读\n\n第一回\n\n寶玉笑道：“妹妹來了。”黛玉道：“早來了。”眾人笑道：“好熱鬧。”寶玉又道：“坐罷。”\n",
        )
        .unwrap();

        let core = YuyueCore::open(tmp.join("d1").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(book_txt.to_string_lossy().into_owned()).unwrap();
        let n_secs = core.book(book.id.clone()).unwrap().sections.len() as u32;
        let sec = (0..n_secs)
            .find(|&s| core.cast_section_status(book.id.clone(), s).unwrap().has_dialogue)
            .expect("section with dialogue");

        assert!(core.book_has_dialogue(book.id.clone()).unwrap());

        // 1. Prompt generation.
        let prompt = core.cast_next_chunk_prompt(book.id.clone(), sec).unwrap().expect("chunk 0");
        assert_eq!(prompt.chunk_index, 0);
        assert_eq!(prompt.quote_count, 4);
        assert!(prompt.user_prompt.contains("[Q0]"));
        assert!(prompt.user_prompt.contains("[Q3]"));

        // 2. Apply 1-Pass 5-line output with voice_persona, UtteranceKind, direction & FIX.
        let ans = "\
NEW | c1 | 宝玉 | 寶玉,贾宝玉 | M | teen | 少年男声、清朗温润、语速自然
NEW | c2 | 黛玉 | 林黛玉 | F | teen | 少女女声、轻柔清冷、尾音略轻
Q | 0 | c1 | c2 | dialogue | happy | 惊喜带笑迎上去
Q | 1 | c2 | c1 | thought | soft | 暗自思忖轻声回应
Q | 2 | GROUP | - | dialogue | happy | 众人起哄附和
Q | 3 | c1 | c2 | dialogue | warm | 温和招呼落座
SCENE | c1,c2
";
        let applied = core.cast_apply_chunk_lines(book.id.clone(), sec, 0, ans.into(), true).unwrap();
        assert_eq!(applied.applied_quotes, 4);
        assert_eq!(applied.new_characters, 2);
        assert!(applied.section_done);
        assert!(core.cast_next_chunk_prompt(book.id.clone(), sec).unwrap().is_none());

        // 3. Decoupled Bubbles & spoiler-filtered characters with voice_persona work immediately!
        assert!(!core.cast_config(book.id.clone()).unwrap().enabled);
        let bubbles = core.section_bubbles(book.id.clone(), sec).unwrap();
        assert_eq!(bubbles.len(), 4);
        assert_eq!(bubbles[0].who.as_deref(), Some("宝玉"));
        assert_eq!(bubbles[1].who.as_deref(), Some("黛玉"));
        let chars = core.cast_characters(book.id.clone(), sec).unwrap();
        assert_eq!(chars.len(), 2);
        assert!(chars.iter().any(|c| c.name == "宝玉" && c.voice_persona.contains("清朗")));

        // 4. Enable pure native Troupe mode and verify voice slots, direction & UtteranceKind.
        let cfg = CastConfig {
            enabled: true,
            mode: super::super::CastMode::Troupe,
            troupe_preset: "cloud_director".into(),
            narrator_voice: Some("cloud.mimo.narr".into()),
            dialogue_voice: Some("cloud.edge.zh-CN-XiaoxiaoNeural".into()),
            skip_speech_tags: true,
        };
        core.cast_set_config(book.id.clone(), cfg).unwrap();
        let slots = vec![
            CastVoiceSlot { id: "cloud.mimo.m1".into(), gender: CharacterGender::M, age: CharacterAge::Teen },
            CastVoiceSlot { id: "cloud.mimo.f1".into(), gender: CharacterGender::F, age: CharacterAge::Teen },
        ];
        let plan = core.cast_section_plan(book.id.clone(), sec, slots, "kokoro.zf_001".into()).unwrap();
        assert!(plan.iter().any(|s| {
            s.role_name.as_deref() == Some("宝玉")
                && s.voice_id == "cloud.mimo.m1"
                && s.direction == "惊喜带笑迎上去"
                && s.utterance_kind == UtteranceKind::Dialogue
        }));
        assert!(plan.iter().any(|s| {
            s.role_name.as_deref() == Some("黛玉")
                && s.voice_id == "cloud.mimo.f1"
                && s.utterance_kind == UtteranceKind::InnerThought
        }));

        // 5. Single-line tap-to-fix updates ONLY quote 2 + delivery edit + remove character.
        let inv = core.cast_set_line_speaker(book.id.clone(), sec, 2, CastLinePick::Character { id: "c2".into() }).unwrap();
        assert!(!inv.is_empty());
        let inv_del = core.cast_set_line_delivery(
            book.id.clone(),
            sec,
            2,
            UtteranceKind::InnerThought,
            super::super::CastMood::Soft,
            "轻声暗想".into(),
        ).unwrap();
        assert!(!inv_del.is_empty());
        let bubbles_after = core.section_bubbles(book.id.clone(), sec).unwrap();
        assert_eq!(bubbles_after[2].who.as_deref(), Some("黛玉"));
        assert_eq!(bubbles_after[2].utterance_kind, UtteranceKind::InnerThought);
        assert_eq!(bubbles_after[2].mood, super::super::CastMood::Soft);
        assert_eq!(bubbles_after[2].direction, "轻声暗想");

        // 6. Export `.yyscript`, clear book, re-import `.yyscript` -> zero LLM needed!
        let exported = core.cast_export_script(book.id.clone()).unwrap();
        assert!(!exported.contains("妹妹"));
        assert!(exported.contains("惊喜带笑迎上去"));
        core.cast_clear_book(book.id.clone()).unwrap();
        assert_eq!(core.cast_section_status(book.id.clone(), sec).unwrap().attributed_quotes, 0);
        let imported_n = core.cast_import_script(book.id.clone(), exported).unwrap();
        assert_eq!(imported_n, 4);
        assert_eq!(core.cast_section_status(book.id.clone(), sec).unwrap().script_source, CastScriptSource::Imported);

        // 7. Remove character reverts its lines to narrator (`NotSpeech`).
        let before_remove = core.cast_characters(book.id.clone(), sec).unwrap();
        let daiyu_id = before_remove.iter().find(|c| c.name == "黛玉").unwrap().id.clone();
        core.cast_edit_character(book.id.clone(), CastEditOp::RemoveCharacter { char_id: daiyu_id }).unwrap();
        assert!(core.cast_characters(book.id.clone(), sec).unwrap().iter().all(|c| c.name != "黛玉"));
        assert!(core.section_bubbles(book.id.clone(), sec).unwrap().iter().all(|b| b.who.as_deref() != Some("黛玉")));

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
