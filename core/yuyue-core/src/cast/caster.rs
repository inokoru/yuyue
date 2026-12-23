//! Deterministic native multi-voice caster + playback segment planner.
//!
//! Guarantees:
//! - Narration always uses the Narrator voice.
//! - Any Yuyue voice (Edge, Cloud, Kokoro, Cloned, System) works natively as Narrator or Troupe actor.
//! - Top leads lock distinct same-gender slots deterministically across the book (FNV-1a ordering).
//! - Co-present characters in the same section avoid colliding on the same voice.
//! - Strict gender guardrail: NEVER flip a male character to a female voice or vice versa.
//! - Preserves full acting metadata (`utterance_kind`, `mood`, `direction`, `voice_persona`,
//!   `prev_context`) for L2/L3 expressive TTS backends.

use std::collections::{HashMap, HashSet};

use super::chunk::SectionLayout;
use super::{
    CastConfig, CastMode, CastMood, CastPlaySegment, CastVoiceSlot, CharacterGender, SpeakerRef,
    StoredBookCast, StoredCharacter, StoredQuoteLabel, StoredSectionScript, UtteranceKind, fnv1a_64,
};
use crate::drama::spans::seg_text;
use crate::drama::SegKind;

/// Natural pause durations (milliseconds).
pub const PAUSE_TURN_MS: u32 = 140;
pub const PAUSE_MODE_SWITCH_MS: u32 = 280;
pub const PAUSE_PARAGRAPH_MS: u32 = 520;

/// Checks whether a narration segment right before a quote is a short speech tag (`宝玉道：`).
fn is_pure_speech_tag(text: &str) -> bool {
    let t = text.trim();
    let chars = t.chars().count();
    if chars == 0 || chars > 14 {
        return false;
    }
    let ends_delim = t.ends_with(['：', ':', '，', ',']);
    let has_sent_end = t.chars().any(|c| matches!(c, '。' | '！' | '？' | '.' | '!' | '?'));
    ends_delim && !has_sent_end
}

/// Computes deterministic cache key for a single speakable segment (includes direction & register).
pub fn segment_cache_key(
    voice_id: &str,
    utterance_kind: UtteranceKind,
    mood: CastMood,
    direction: &str,
    text: &str,
) -> String {
    let mut h = blake3::Hasher::new();
    h.update(voice_id.as_bytes());
    h.update(b"\x1f");
    h.update(utterance_kind.as_str().as_bytes());
    h.update(b"\x1f");
    h.update(mood.as_str().as_bytes());
    h.update(b"\x1f");
    h.update(direction.as_bytes());
    h.update(b"\x1f");
    h.update(text.as_bytes());
    h.finalize().to_hex()[..24].to_string()
}

/// Assigns deterministic native TTS voice IDs to every character in `cast` for a given section.
fn resolve_character_assignments(
    book_id: &str,
    cast: &StoredBookCast,
    script: &StoredSectionScript,
    config: &CastConfig,
    slots: &[CastVoiceSlot],
    narrator_voice: &str,
    dialogue_voice: &str,
) -> HashMap<String, String> {
    let mut out: HashMap<String, String> = HashMap::new();

    let mut tts_m: Vec<&CastVoiceSlot> = Vec::new();
    let mut tts_f: Vec<&CastVoiceSlot> = Vec::new();
    for s in slots {
        match s.gender {
            CharacterGender::M => tts_m.push(s),
            CharacterGender::F => tts_f.push(s),
            CharacterGender::Unknown => {}
        }
    }
    let filter_narr = |list: &mut Vec<&CastVoiceSlot>| {
        if list.len() > 1 {
            list.retain(|v| v.id != narrator_voice);
        }
    };
    filter_narr(&mut tts_m);
    filter_narr(&mut tts_f);

    let male_fallback = tts_m.first().map(|v| v.id.as_str()).unwrap_or(dialogue_voice);
    let female_fallback = tts_f.first().map(|v| v.id.as_str()).unwrap_or(dialogue_voice);

    let mut section_present: HashSet<&str> = script.scene_chars.iter().map(String::as_str).collect();
    for lbl in &script.labels {
        if let SpeakerRef::Character { id } = &lbl.speaker {
            section_present.insert(id.as_str());
        }
    }

    let mut ordered: Vec<&StoredCharacter> = cast.characters.iter().collect();
    ordered.sort_by(|a, b| {
        b.total_lines
            .cmp(&a.total_lines)
            .then_with(|| a.first_section.cmp(&b.first_section))
            .then_with(|| a.id.cmp(&b.id))
    });

    let mut used_in_section: HashSet<String> = HashSet::new();
    for ch in &ordered {
        if section_present.contains(ch.id.as_str())
            && let Some(v) = &ch.voice_override
            && !v.is_empty()
        {
            used_in_section.insert(v.clone());
        }
    }

    let mut lead_idx_m = 0usize;
    let mut lead_idx_f = 0usize;
    let max_leads = 4usize;

    for ch in ordered {
        if let Some(v_override) = ch.voice_override.as_deref().filter(|s| !s.is_empty()) {
            out.insert(ch.id.clone(), v_override.to_string());
            continue;
        }
        if config.mode == CastMode::DualVoice {
            out.insert(ch.id.clone(), dialogue_voice.to_string());
            continue;
        }

        let is_present = section_present.contains(ch.id.as_str());
        let seed = fnv1a_64(format!("{book_id}\x1f{}", ch.id).as_bytes()) as usize;

        let (tts_pool, fallback_voice, lead_counter) = match ch.gender {
            CharacterGender::M => (&tts_m, male_fallback, &mut lead_idx_m),
            CharacterGender::F => (&tts_f, female_fallback, &mut lead_idx_f),
            CharacterGender::Unknown => {
                out.insert(ch.id.clone(), dialogue_voice.to_string());
                continue;
            }
        };
        let picked = pick_slot(
            tts_pool,
            ch.age,
            *lead_counter,
            max_leads,
            seed,
            is_present,
            &mut used_in_section,
        )
        .unwrap_or_else(|| fallback_voice.to_string());
        *lead_counter += 1;
        out.insert(ch.id.clone(), picked);
    }

    out
}

fn pick_slot(
    pool: &[&CastVoiceSlot],
    age: super::CharacterAge,
    lead_rank: usize,
    max_leads: usize,
    seed: usize,
    in_section: bool,
    used_in_section: &mut HashSet<String>,
) -> Option<String> {
    if pool.is_empty() {
        return None;
    }
    if lead_rank < max_leads {
        if let Some(slot) = pool
            .iter()
            .find(|s| s.age == age && !used_in_section.contains(&s.id))
        {
            if in_section {
                used_in_section.insert(slot.id.clone());
            }
            return Some(slot.id.clone());
        }
        let candidate = &pool[lead_rank % pool.len()];
        if !in_section || !used_in_section.contains(&candidate.id) {
            if in_section {
                used_in_section.insert(candidate.id.clone());
            }
            return Some(candidate.id.clone());
        }
    }
    if let Some(slot) = pool
        .iter()
        .find(|s| s.age == age && !used_in_section.contains(&s.id))
    {
        if in_section {
            used_in_section.insert(slot.id.clone());
        }
        return Some(slot.id.clone());
    }
    if let Some(slot) = pool.iter().find(|s| !used_in_section.contains(&s.id)) {
        if in_section {
            used_in_section.insert(slot.id.clone());
        }
        return Some(slot.id.clone());
    }
    Some(pool[seed % pool.len()].id.clone())
}

fn truncate_context(text: &str) -> Option<String> {
    let clean = text.trim();
    if clean.is_empty() {
        return None;
    }
    let chars: Vec<char> = clean.chars().collect();
    if chars.len() <= 120 {
        Some(clean.to_string())
    } else {
        Some(chars[chars.len() - 120..].iter().collect())
    }
}

/// Builds the full playback plan for a section with native voices, acting directions, and pauses.
pub fn build_section_plan(
    book_id: &str,
    sentences: &[String],
    paragraph_starts: &[u32],
    layout: &SectionLayout,
    cast: &StoredBookCast,
    script: &StoredSectionScript,
    config: &CastConfig,
    slots: &[CastVoiceSlot],
    default_narrator_voice: &str,
) -> Vec<CastPlaySegment> {
    let narrator_voice = config
        .narrator_voice
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or(default_narrator_voice);
    let para_set: HashSet<u32> = paragraph_starts.iter().copied().collect();

    if !config.enabled || config.mode == CastMode::Off {
        return sentences
            .iter()
            .enumerate()
            .filter(|(_, s)| !s.trim().is_empty())
            .map(|(i, s)| {
                let s_idx = i as u32;
                let pause = if para_set.contains(&(s_idx + 1)) {
                    PAUSE_PARAGRAPH_MS
                } else {
                    0
                };
                CastPlaySegment {
                    sentence: s_idx,
                    start: 0,
                    end: s.chars().count() as u32,
                    text: s.clone(),
                    is_dialogue: false,
                    utterance_kind: UtteranceKind::Dialogue,
                    role_id: None,
                    role_name: None,
                    gender: CharacterGender::Unknown,
                    voice_id: narrator_voice.to_string(),
                    voice_persona: String::new(),
                    mood: CastMood::Neutral,
                    direction: String::new(),
                    prev_context: None,
                    pause_after_ms: pause,
                    cache_key: segment_cache_key(
                        narrator_voice,
                        UtteranceKind::Dialogue,
                        CastMood::Neutral,
                        "",
                        s,
                    ),
                }
            })
            .collect();
    }

    let dialogue_voice = config
        .dialogue_voice
        .as_deref()
        .filter(|s| !s.is_empty())
        .or_else(|| slots.iter().find(|s| s.id != narrator_voice).map(|s| s.id.as_str()))
        .unwrap_or(narrator_voice);

    let assignments = resolve_character_assignments(
        book_id,
        cast,
        script,
        config,
        slots,
        narrator_voice,
        dialogue_voice,
    );
    let char_by_id: HashMap<&str, &StoredCharacter> =
        cast.characters.iter().map(|c| (c.id.as_str(), c)).collect();
    let label_by_quote: HashMap<u32, &StoredQuoteLabel> =
        script.labels.iter().map(|l| (l.quote_index, l)).collect();

    let mut utt_to_quote: HashMap<u32, u32> = HashMap::new();
    let mut seen_utts: Vec<u32> = Vec::new();
    for seg in &layout.raw_segs {
        if matches!(seg.kind, SegKind::Speech | SegKind::Thought)
            && let Some(u) = seg.utterance
            && !seen_utts.contains(&u)
        {
            let qi = seen_utts.len() as u32;
            seen_utts.push(u);
            utt_to_quote.insert(u, qi);
        }
    }

    let npc_male = slots
        .iter()
        .rev()
        .find(|s| s.gender == CharacterGender::M && s.id != narrator_voice)
        .map(|s| s.id.as_str())
        .unwrap_or(dialogue_voice);
    let npc_female = slots
        .iter()
        .rev()
        .find(|s| s.gender == CharacterGender::F && s.id != narrator_voice)
        .map(|s| s.id.as_str())
        .unwrap_or(dialogue_voice);

    let mut raw_plan: Vec<CastPlaySegment> = Vec::with_capacity(layout.raw_segs.len());
    let seg_count = layout.raw_segs.len();

    for (idx, seg) in layout.raw_segs.iter().enumerate() {
        let text = seg_text(sentences, seg);
        if text.trim().is_empty() {
            continue;
        }
        let is_speech_seg = matches!(seg.kind, SegKind::Speech | SegKind::Thought);

        if !is_speech_seg
            && config.skip_speech_tags
            && is_pure_speech_tag(&text)
            && idx + 1 < seg_count
            && layout.raw_segs[idx + 1].sentence == seg.sentence
            && matches!(layout.raw_segs[idx + 1].kind, SegKind::Speech | SegKind::Thought)
            && let Some(next_u) = layout.raw_segs[idx + 1].utterance
            && let Some(&next_qi) = utt_to_quote.get(&next_u)
            && let Some(lbl) = label_by_quote.get(&next_qi)
            && matches!(lbl.speaker, SpeakerRef::Character { .. } | SpeakerRef::Npc { .. })
        {
            continue;
        }

        if !is_speech_seg {
            raw_plan.push(CastPlaySegment {
                sentence: seg.sentence,
                start: seg.start,
                end: seg.end,
                cache_key: segment_cache_key(
                    narrator_voice,
                    UtteranceKind::Dialogue,
                    CastMood::Neutral,
                    "",
                    &text,
                ),
                text,
                is_dialogue: false,
                utterance_kind: UtteranceKind::Dialogue,
                role_id: None,
                role_name: None,
                gender: CharacterGender::Unknown,
                voice_id: narrator_voice.to_string(),
                voice_persona: String::new(),
                mood: CastMood::Neutral,
                direction: String::new(),
                prev_context: None,
                pause_after_ms: 0,
            });
            continue;
        }

        let qi = seg.utterance.and_then(|u| utt_to_quote.get(&u).copied());
        let label = qi.and_then(|q| label_by_quote.get(&q).copied());
        let mood = label.map(|l| l.mood).unwrap_or(CastMood::Neutral);
        let direction = label.map(|l| l.direction.clone()).unwrap_or_default();
        let utterance_kind = label
            .map(|l| l.utterance_kind)
            .unwrap_or(if seg.kind == SegKind::Thought {
                UtteranceKind::InnerThought
            } else {
                UtteranceKind::Dialogue
            });

        match label.map(|l| &l.speaker) {
            Some(SpeakerRef::NotSpeech) => {
                raw_plan.push(CastPlaySegment {
                    sentence: seg.sentence,
                    start: seg.start,
                    end: seg.end,
                    cache_key: segment_cache_key(
                        narrator_voice,
                        UtteranceKind::Dialogue,
                        CastMood::Neutral,
                        "",
                        &text,
                    ),
                    text,
                    is_dialogue: false,
                    utterance_kind: UtteranceKind::Dialogue,
                    role_id: None,
                    role_name: None,
                    gender: CharacterGender::Unknown,
                    voice_id: narrator_voice.to_string(),
                    voice_persona: String::new(),
                    mood: CastMood::Neutral,
                    direction: String::new(),
                    prev_context: None,
                    pause_after_ms: 0,
                });
            }
            Some(SpeakerRef::Character { id }) => {
                let ch = char_by_id.get(id.as_str()).copied();
                let voice_id = assignments
                    .get(id)
                    .cloned()
                    .unwrap_or_else(|| dialogue_voice.to_string());
                let gender = ch.map(|c| c.gender).unwrap_or(CharacterGender::Unknown);
                let role_name = ch.map(|c| c.name.clone());
                let voice_persona = ch.map(|c| c.voice_persona.clone()).unwrap_or_default();
                raw_plan.push(CastPlaySegment {
                    sentence: seg.sentence,
                    start: seg.start,
                    end: seg.end,
                    cache_key: segment_cache_key(&voice_id, utterance_kind, mood, &direction, &text),
                    text,
                    is_dialogue: true,
                    utterance_kind,
                    role_id: Some(id.clone()),
                    role_name,
                    gender,
                    voice_id,
                    voice_persona,
                    mood,
                    direction,
                    prev_context: None,
                    pause_after_ms: 0,
                });
            }
            Some(SpeakerRef::Npc { gender, age }) => {
                let voice_id = slots
                    .iter()
                    .rev()
                    .find(|s| s.gender == *gender && s.age == *age && s.id != narrator_voice)
                    .map(|s| s.id.clone())
                    .unwrap_or_else(|| match gender {
                        CharacterGender::M => npc_male.to_string(),
                        CharacterGender::F => npc_female.to_string(),
                        CharacterGender::Unknown => dialogue_voice.to_string(),
                    });
                raw_plan.push(CastPlaySegment {
                    sentence: seg.sentence,
                    start: seg.start,
                    end: seg.end,
                    cache_key: segment_cache_key(&voice_id, utterance_kind, mood, &direction, &text),
                    text,
                    is_dialogue: true,
                    utterance_kind,
                    role_id: None,
                    role_name: None,
                    gender: *gender,
                    voice_id,
                    voice_persona: String::new(),
                    mood,
                    direction,
                    prev_context: None,
                    pause_after_ms: 0,
                });
            }
            Some(SpeakerRef::Group) | Some(SpeakerRef::Unattributed) | None => {
                raw_plan.push(CastPlaySegment {
                    sentence: seg.sentence,
                    start: seg.start,
                    end: seg.end,
                    cache_key: segment_cache_key(
                        dialogue_voice,
                        utterance_kind,
                        mood,
                        &direction,
                        &text,
                    ),
                    text,
                    is_dialogue: true,
                    utterance_kind,
                    role_id: None,
                    role_name: None,
                    gender: CharacterGender::Unknown,
                    voice_id: dialogue_voice.to_string(),
                    voice_persona: String::new(),
                    mood,
                    direction,
                    prev_context: None,
                    pause_after_ms: 0,
                });
            }
        }
    }

    // Coalesce adjacent segments within the same sentence sharing voice, role, register, mood & direction.
    let mut coalesced: Vec<CastPlaySegment> = Vec::with_capacity(raw_plan.len());
    for seg in raw_plan {
        if let Some(prev) = coalesced.last_mut()
            && prev.sentence == seg.sentence
            && prev.voice_id == seg.voice_id
            && prev.role_id == seg.role_id
            && prev.utterance_kind == seg.utterance_kind
            && prev.mood == seg.mood
            && prev.direction == seg.direction
        {
            prev.end = seg.end;
            prev.text.push_str(&seg.text);
            prev.cache_key = segment_cache_key(
                &prev.voice_id,
                prev.utterance_kind,
                prev.mood,
                &prev.direction,
                &prev.text,
            );
        } else {
            coalesced.push(seg);
        }
    }

    // Attach preceding spoken context and compute natural pause gaps.
    let n = coalesced.len();
    for i in 0..n {
        if i > 0 {
            coalesced[i].prev_context = truncate_context(&coalesced[i - 1].text);
        }
        if i + 1 >= n {
            coalesced[i].pause_after_ms = PAUSE_MODE_SWITCH_MS;
            continue;
        }
        let cur_s = coalesced[i].sentence;
        let next_s = coalesced[i + 1].sentence;
        let cur_dlg = coalesced[i].is_dialogue;
        let next_dlg = coalesced[i + 1].is_dialogue;
        let same_speaker = coalesced[i].voice_id == coalesced[i + 1].voice_id;

        coalesced[i].pause_after_ms = if next_s > cur_s && para_set.contains(&next_s) {
            PAUSE_PARAGRAPH_MS
        } else if cur_dlg != next_dlg {
            PAUSE_MODE_SWITCH_MS
        } else if cur_dlg && next_dlg && !same_speaker {
            PAUSE_TURN_MS
        } else {
            0
        };
    }

    coalesced
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cast::chunk::analyze_section;
    use crate::cast::CharacterAge;

    fn sample_slots() -> Vec<CastVoiceSlot> {
        vec![
            CastVoiceSlot { id: "edge.m1".into(), gender: CharacterGender::M, age: CharacterAge::Young },
            CastVoiceSlot { id: "edge.m2".into(), gender: CharacterGender::M, age: CharacterAge::Middle },
            CastVoiceSlot { id: "edge.f1".into(), gender: CharacterGender::F, age: CharacterAge::Young },
            CastVoiceSlot { id: "edge.f2".into(), gender: CharacterGender::F, age: CharacterAge::Old },
        ]
    }

    #[test]
    fn strict_gender_guardrail_anti_collision_and_direction_passthrough() {
        let sentences = vec![
            "黛玉道：“你来了。”".to_string(),
            "宝钗道：“我也来了。”".to_string(),
            "宝玉道：“好！”".to_string(),
        ];
        let layout = analyze_section(&sentences);
        let cast = StoredBookCast {
            next_id: 4,
            characters: vec![
                StoredCharacter {
                    id: "c1".into(), name: "黛玉".into(), aliases: vec![], gender: CharacterGender::F,
                    age: CharacterAge::Young, voice_persona: "清冷少女".into(), first_section: 0,
                    last_seen_section: 0, total_lines: 10, voice_override: None, bubble_right: false,
                },
                StoredCharacter {
                    id: "c2".into(), name: "宝钗".into(), aliases: vec![], gender: CharacterGender::F,
                    age: CharacterAge::Young, voice_persona: "温婉少女".into(), first_section: 0,
                    last_seen_section: 0, total_lines: 9, voice_override: None, bubble_right: false,
                },
                StoredCharacter {
                    id: "c3".into(), name: "宝玉".into(), aliases: vec![], gender: CharacterGender::M,
                    age: CharacterAge::Young, voice_persona: "清亮少年".into(), first_section: 0,
                    last_seen_section: 0, total_lines: 12, voice_override: None, bubble_right: false,
                },
            ],
            last_scene_chars: vec!["c1".into(), "c2".into(), "c3".into()],
        };
        let script = StoredSectionScript {
            section: 0,
            chapter_hash: layout.chapter_hash.clone(),
            scene_chars: vec!["c1".into(), "c2".into(), "c3".into()],
            labels: vec![
                StoredQuoteLabel {
                    quote_index: 0, anchor_hash: layout.quotes[0].anchor_hash.clone(),
                    speaker: SpeakerRef::Character { id: "c1".into() }, addressee: None,
                    utterance_kind: UtteranceKind::Dialogue, mood: CastMood::Soft,
                    direction: "轻声带笑".into(), manual: false,
                },
                StoredQuoteLabel {
                    quote_index: 1, anchor_hash: layout.quotes[1].anchor_hash.clone(),
                    speaker: SpeakerRef::Character { id: "c2".into() }, addressee: None,
                    utterance_kind: UtteranceKind::InnerThought, mood: CastMood::Warm,
                    direction: "温和轻语".into(), manual: false,
                },
                StoredQuoteLabel {
                    quote_index: 2, anchor_hash: layout.quotes[2].anchor_hash.clone(),
                    speaker: SpeakerRef::Character { id: "c3".into() }, addressee: None,
                    utterance_kind: UtteranceKind::Dialogue, mood: CastMood::Happy,
                    direction: "爽朗开心".into(), manual: false,
                },
            ],
            ..Default::default()
        };

        let cfg = CastConfig {
            enabled: true,
            mode: CastMode::Troupe,
            troupe_preset: "edge_free".into(),
            narrator_voice: Some("cloud.mimo.narr".into()),
            dialogue_voice: None,
            skip_speech_tags: true,
        };
        let plan = build_section_plan("book1", &sentences, &[], &layout, &cast, &script, &cfg, &sample_slots(), "edge.m2");
        assert_eq!(plan.len(), 3);
        assert_ne!(plan[0].voice_id, plan[1].voice_id, "co-present female leads must not collide");
        assert!(plan[0].voice_id.starts_with("edge.f") && plan[1].voice_id.starts_with("edge.f"));
        assert!(plan[2].voice_id.starts_with("edge.m"));
        assert_eq!(plan[0].direction, "轻声带笑");
        assert_eq!(plan[0].voice_persona, "清冷少女");
        assert_eq!(plan[1].utterance_kind, UtteranceKind::InnerThought);
        assert!(plan[1].prev_context.as_deref().unwrap_or("").contains("你来了"));
        assert_eq!(plan[0].pause_after_ms, PAUSE_TURN_MS);
    }
}
