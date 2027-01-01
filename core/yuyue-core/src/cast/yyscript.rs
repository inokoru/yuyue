//! Text-free `.yyscript` shared script export & edition-resilient import.
//!
//! Contains ZERO book text (zero copyright risk): only character metadata (with 5-dim voice
//! personas) and per-quote 6-character BLAKE3 anchor hashes (`anchor_hash`) + chapter fingerprints
//! (`chapter_hash`) + acting directions (`direction`, `mood`, `utterance_kind`).

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use super::chunk::SectionLayout;
use super::{
    CastMood, CastScriptSource, CharacterAge, CharacterGender, SpeakerRef, StoredBookCast,
    StoredCharacter, StoredQuoteLabel, StoredSectionScript, UtteranceKind, names_match,
};
use crate::error::{CoreError, Result};
use crate::theatre::{
    TheatreEngine, TheatreEpisode, TheatreEvent, TheatreEventKind, TheatreScene, TheatreSpeaker,
    TheatreStatus,
};

pub const YYSCRIPT_VERSION: u32 = 1;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptFile {
    pub version: u32,
    pub book_fingerprint: String,
    pub characters: Vec<YyScriptCharacter>,
    pub sections: Vec<YyScriptSection>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub theatre_episodes: Vec<YyScriptTheatreEpisode>,
}

/// Text-free Audio Drama storyboard anchors for one chapter (zero copyrighted prose).
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptTheatreEpisode {
    pub section: u32,
    #[serde(default)]
    pub chapter_hash: String,
    pub engine: TheatreEngine,
    pub scenes: Vec<YyScriptTheatreScene>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptTheatreScene {
    pub scene_index: u32,
    pub title: String,
    pub first_sentence: u32,
    pub last_sentence: u32,
    pub acoustic_space: String,
    pub ambience_cue: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bgm_cue: Option<String>,
    pub speakers: Vec<YyScriptTheatreSpeaker>,
    pub events: Vec<YyScriptTheatreEvent>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptTheatreSpeaker {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub char_id: Option<String>,
    pub gender: CharacterGender,
    pub age: CharacterAge,
    #[serde(default)]
    pub voice_persona: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptTheatreEvent {
    pub event_index: u32,
    pub kind: TheatreEventKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speaker_id: Option<String>,
    #[serde(default)]
    pub direction: String,
    #[serde(default)]
    pub mood: CastMood,
    pub source_sentence: u32,
    #[serde(default)]
    pub duration_hint_ms: u32,
    /// Only populated for `TheatreEventKind::Sfx` cues; never carries copyrighted book prose.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sfx_cue: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptCharacter {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub aliases: Vec<String>,
    pub gender: CharacterGender,
    pub age: CharacterAge,
    #[serde(default)]
    pub voice_persona: String,
    #[serde(default)]
    pub first_section: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptSection {
    pub section: u32,
    pub chapter_hash: String,
    pub quotes: Vec<YyScriptQuote>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct YyScriptQuote {
    pub quote_index: u32,
    pub anchor_hash: String,
    pub speaker: SpeakerRef,
    #[serde(default)]
    pub addressee: Option<String>,
    #[serde(default)]
    pub utterance_kind: UtteranceKind,
    #[serde(default)]
    pub mood: CastMood,
    #[serde(default)]
    pub direction: String,
}

/// Serializes the book's cast, attributed section scripts, and optional text-free theatre
/// storyboard anchors into a `.yyscript` JSON string (zero copyrighted book prose).
pub fn export_yyscript(
    book_fingerprint: &str,
    cast: &StoredBookCast,
    sections: &[StoredSectionScript],
    theatre_episodes: &[(&str, &TheatreEpisode)],
) -> Result<String> {
    let characters = cast
        .characters
        .iter()
        .map(|c| YyScriptCharacter {
            id: c.id.clone(),
            name: c.name.clone(),
            aliases: c.aliases.clone(),
            gender: c.gender,
            age: c.age,
            voice_persona: c.voice_persona.clone(),
            first_section: c.first_section,
        })
        .collect();

    let mut out_sections: Vec<YyScriptSection> = sections
        .iter()
        .filter(|s| !s.labels.is_empty())
        .map(|s| YyScriptSection {
            section: s.section,
            chapter_hash: s.chapter_hash.clone(),
            quotes: s
                .labels
                .iter()
                .filter(|l| !matches!(l.speaker, SpeakerRef::Unattributed))
                .map(|l| YyScriptQuote {
                    quote_index: l.quote_index,
                    anchor_hash: l.anchor_hash.clone(),
                    speaker: l.speaker.clone(),
                    addressee: l.addressee.clone(),
                    utterance_kind: l.utterance_kind,
                    mood: l.mood,
                    direction: l.direction.clone(),
                })
                .collect(),
        })
        .filter(|s| !s.quotes.is_empty())
        .collect();
    out_sections.sort_by_key(|s| s.section);

    let mut out_theatre: Vec<YyScriptTheatreEpisode> = theatre_episodes
        .iter()
        .filter(|(_, ep)| !ep.scenes.is_empty())
        .map(|(ch_hash, ep)| YyScriptTheatreEpisode {
            section: ep.section,
            chapter_hash: (*ch_hash).to_string(),
            engine: ep.engine,
            scenes: ep
                .scenes
                .iter()
                .map(|sc| YyScriptTheatreScene {
                    scene_index: sc.scene_index,
                    title: sc.title.clone(),
                    first_sentence: sc.first_sentence,
                    last_sentence: sc.last_sentence,
                    acoustic_space: sc.acoustic_space.clone(),
                    ambience_cue: sc.ambience_cue.clone(),
                    bgm_cue: sc.bgm_cue.clone(),
                    speakers: sc
                        .speakers
                        .iter()
                        .map(|sp| YyScriptTheatreSpeaker {
                            id: sp.id.clone(),
                            name: sp.name.clone(),
                            char_id: sp.char_id.clone(),
                            gender: sp.gender,
                            age: sp.age,
                            voice_persona: sp.voice_persona.clone(),
                        })
                        .collect(),
                    events: sc
                        .events
                        .iter()
                        .map(|ev| YyScriptTheatreEvent {
                            event_index: ev.event_index,
                            kind: ev.kind,
                            speaker_id: ev.speaker_id.clone(),
                            direction: ev.direction.clone(),
                            mood: ev.mood,
                            source_sentence: ev.source_sentence,
                            duration_hint_ms: ev.duration_hint_ms,
                            sfx_cue: if ev.kind == TheatreEventKind::Sfx {
                                Some(ev.text.clone())
                            } else {
                                None
                            },
                        })
                        .collect(),
                })
                .collect(),
        })
        .collect();
    out_theatre.sort_by_key(|ep| ep.section);

    let file = YyScriptFile {
        version: YYSCRIPT_VERSION,
        book_fingerprint: book_fingerprint.to_string(),
        characters,
        sections: out_sections,
        theatre_episodes: out_theatre,
    };

    serde_json::to_string_pretty(&file).map_err(|_| CoreError::Invalid {
        detail: crate::i18n::tr("导出剧本文件失败，请重试", "Couldn't export script file. Try again."),
    })
}

/// Parses a `.yyscript` JSON payload and merges characters, anchor-matched section labels,
/// and optional theatre storyboard anchors (hydrating spoken prose locally from `sentences_by_section`).
pub fn import_yyscript(
    book_id: &str,
    json: &str,
    cast: &mut StoredBookCast,
    layouts: &[(u32, SectionLayout)],
    existing_scripts: &HashMap<u32, StoredSectionScript>,
    sentences_by_section: &HashMap<u32, (String, Vec<String>)>,
) -> Result<(Vec<StoredSectionScript>, Vec<TheatreEpisode>, u32)> {
    let parsed: YyScriptFile = serde_json::from_str(json).map_err(|_| CoreError::Invalid {
        detail: crate::i18n::tr("剧本文件格式无效，无法导入", "Invalid .yyscript file format."),
    })?;
    if parsed.version != YYSCRIPT_VERSION {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("不支持的剧本文件版本", "Unsupported .yyscript version."),
        });
    }

    let mut id_map: HashMap<String, String> = HashMap::new();
    for ic in &parsed.characters {
        let existing = cast.characters.iter().position(|c| {
            names_match(&c.name, &ic.name)
                || c.aliases.iter().any(|a| names_match(a, &ic.name))
                || ic.aliases.iter().any(|a| names_match(&c.name, a))
        });
        if let Some(idx) = existing {
            let ch = &mut cast.characters[idx];
            for a in &ic.aliases {
                if !names_match(&ch.name, a) && !ch.aliases.iter().any(|x| names_match(x, a)) {
                    ch.aliases.push(a.clone());
                }
            }
            if ch.gender == CharacterGender::Unknown {
                ch.gender = ic.gender;
            }
            if ch.age == CharacterAge::Unknown {
                ch.age = ic.age;
            }
            if ch.voice_persona.is_empty() && !ic.voice_persona.is_empty() {
                ch.voice_persona = ic.voice_persona.clone();
            }
            id_map.insert(ic.id.clone(), ch.id.clone());
        } else {
            let new_id = format!("c{}", cast.next_id);
            cast.next_id += 1;
            cast.characters.push(StoredCharacter {
                id: new_id.clone(),
                name: ic.name.clone(),
                aliases: ic.aliases.clone(),
                gender: ic.gender,
                age: ic.age,
                voice_persona: ic.voice_persona.clone(),
                first_section: ic.first_section,
                last_seen_section: ic.first_section,
                total_lines: 0,
                voice_override: None,
                bubble_right: false,
            });
            id_map.insert(ic.id.clone(), new_id);
        }
    }

    let remap_speaker = |sp: &SpeakerRef| -> SpeakerRef {
        match sp {
            SpeakerRef::Character { id } => SpeakerRef::Character {
                id: id_map.get(id).cloned().unwrap_or_else(|| id.clone()),
            },
            other => other.clone(),
        }
    };

    let mut by_hash: HashMap<&str, (u32, &SectionLayout)> = HashMap::new();
    let mut by_sec: HashMap<u32, &SectionLayout> = HashMap::new();
    for (sec, lay) in layouts {
        by_hash.insert(lay.chapter_hash.as_str(), (*sec, lay));
        by_sec.insert(*sec, lay);
    }

    let mut updated: Vec<StoredSectionScript> = Vec::new();
    let mut total_imported = 0u32;

    for imp_sec in &parsed.sections {
        let Some((target_sec, lay)) = by_hash
            .get(imp_sec.chapter_hash.as_str())
            .copied()
            .or_else(|| by_sec.get(&imp_sec.section).map(|l| (imp_sec.section, *l)))
        else {
            continue;
        };

        let mut script = existing_scripts
            .get(&target_sec)
            .cloned()
            .unwrap_or_else(|| StoredSectionScript {
                section: target_sec,
                chapter_hash: lay.chapter_hash.clone(),
                ..Default::default()
            });

        let mut cursor = 0usize;
        let same_count = imp_sec.quotes.len() == lay.quotes.len();
        let mut matched_any = false;

        for iq in &imp_sec.quotes {
            let local_idx = lay.quotes[cursor..]
                .iter()
                .position(|lq| lq.anchor_hash == iq.anchor_hash)
                .map(|off| cursor + off)
                .or_else(|| {
                    if same_count {
                        Some(iq.quote_index as usize)
                    } else {
                        None
                    }
                });
            let Some(li) = local_idx.filter(|&i| i < lay.quotes.len()) else {
                continue;
            };
            cursor = li + 1;
            let q_idx = lay.quotes[li].quote_index;
            if script.labels.iter().any(|l| l.quote_index == q_idx && l.manual) {
                continue;
            }
            let speaker = remap_speaker(&iq.speaker);
            let addressee = iq
                .addressee
                .as_ref()
                .map(|a| id_map.get(a).cloned().unwrap_or_else(|| a.clone()));
            if let SpeakerRef::Character { id } = &speaker {
                if !script.scene_chars.contains(id) {
                    script.scene_chars.push(id.clone());
                }
                if let Some(ch) = cast.characters.iter_mut().find(|c| &c.id == id) {
                    ch.total_lines += 1;
                    ch.last_seen_section = ch.last_seen_section.max(target_sec);
                }
            }
            let lbl = StoredQuoteLabel {
                quote_index: q_idx,
                anchor_hash: lay.quotes[li].anchor_hash.clone(),
                speaker,
                addressee,
                utterance_kind: iq.utterance_kind,
                mood: iq.mood,
                direction: iq.direction.clone(),
                manual: false,
            };
            if let Some(slot) = script.labels.iter_mut().find(|l| l.quote_index == q_idx) {
                *slot = lbl;
            } else {
                script.labels.push(lbl);
            }
            total_imported += 1;
            matched_any = true;
        }

        if matched_any {
            script.source = CastScriptSource::Imported;
            script.done_chunks = (0..lay.chunks.len() as u32).collect();
            script.labels.sort_by_key(|l| l.quote_index);
            updated.push(script);
        }
    }

    let mut imported_episodes: Vec<TheatreEpisode> = Vec::new();
    for imp_ep in &parsed.theatre_episodes {
        let target_sec = by_hash
            .get(imp_ep.chapter_hash.as_str())
            .map(|(sec, _)| *sec)
            .or_else(|| by_sec.get(&imp_ep.section).map(|_| imp_ep.section));
        let Some(target_sec) = target_sec else {
            continue;
        };
        let (chapter_title, sents) = sentences_by_section
            .get(&target_sec)
            .cloned()
            .unwrap_or_else(|| (format!("第 {} 章", target_sec + 1), Vec::new()));

        let scenes: Vec<TheatreScene> = imp_ep
            .scenes
            .iter()
            .map(|sc| TheatreScene {
                scene_index: sc.scene_index,
                title: sc.title.clone(),
                first_sentence: sc.first_sentence,
                last_sentence: sc.last_sentence,
                acoustic_space: sc.acoustic_space.clone(),
                ambience_cue: sc.ambience_cue.clone(),
                bgm_cue: sc.bgm_cue.clone(),
                speakers: sc
                    .speakers
                    .iter()
                    .map(|sp| TheatreSpeaker {
                        id: sp.id.clone(),
                        name: sp.name.clone(),
                        char_id: sp
                            .char_id
                            .as_ref()
                            .map(|cid| id_map.get(cid).cloned().unwrap_or_else(|| cid.clone())),
                        gender: sp.gender,
                        age: sp.age,
                        voice_persona: sp.voice_persona.clone(),
                        voice_id: None,
                        voice_card_id: None,
                    })
                    .collect(),
                events: sc
                    .events
                    .iter()
                    .map(|ev| {
                        let text = match ev.kind {
                            TheatreEventKind::Pause => String::new(),
                            TheatreEventKind::Sfx => ev.sfx_cue.clone().unwrap_or_default(),
                            _ => sents
                                .get(ev.source_sentence as usize)
                                .cloned()
                                .unwrap_or_default(),
                        };
                        TheatreEvent {
                            event_index: ev.event_index,
                            kind: ev.kind,
                            speaker_id: ev.speaker_id.clone(),
                            text,
                            direction: ev.direction.clone(),
                            mood: ev.mood,
                            source_sentence: ev.source_sentence,
                            duration_hint_ms: ev.duration_hint_ms,
                            start_ms: 0,
                            end_ms: 0,
                        }
                    })
                    .collect(),
                audio_rel_path: None,
                stems_rel_dir: None,
                duration_ms: 0,
                estimated_secs: sc.events.iter().map(|e| e.duration_hint_ms).sum::<u32>() / 1000,
                engine_used: None,
                prev_audio_rel_path: None,
                prev_duration_ms: 0,
                prev_events: Vec::new(),
                prev_engine_used: None,
                retake_note: None,
            })
            .collect();

        if !scenes.is_empty() {
            imported_episodes.push(TheatreEpisode {
                book_id: book_id.to_string(),
                section: target_sec,
                chapter_title,
                status: TheatreStatus::Draft,
                engine: imp_ep.engine,
                scenes,
                total_duration_ms: 0,
                error_message: None,
                updated_at: 0,
            });
        }
    }

    Ok((updated, imported_episodes, total_imported))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cast::chunk::analyze_section;

    #[test]
    fn yyscript_roundtrip_preserves_persona_direction_across_trad_simp_editions() {
        let trad_sents = vec!["寶玉笑道：“過日他還來拜老祖宗。”".to_string(), "黛玉道：“早來了。”".to_string()];
        let simp_sents = vec!["宝玉笑道：“过日他还来拜老祖宗！”".to_string(), "黛玉道：“早来了。”".to_string()];
        let trad_layout = analyze_section(&trad_sents);
        let simp_layout = analyze_section(&simp_sents);

        let cast1 = StoredBookCast {
            next_id: 3,
            characters: vec![
                StoredCharacter {
                    id: "c1".into(), name: "寶玉".into(), aliases: vec![], gender: CharacterGender::M,
                    age: CharacterAge::Teen, voice_persona: "清亮温润少年".into(), first_section: 0,
                    last_seen_section: 0, total_lines: 1, voice_override: None, bubble_right: false,
                },
                StoredCharacter {
                    id: "c2".into(), name: "黛玉".into(), aliases: vec![], gender: CharacterGender::F,
                    age: CharacterAge::Teen, voice_persona: "清冷纤细少女".into(), first_section: 0,
                    last_seen_section: 0, total_lines: 1, voice_override: None, bubble_right: false,
                },
            ],
            last_scene_chars: vec![],
        };
        let sec1 = StoredSectionScript {
            section: 0,
            chapter_hash: trad_layout.chapter_hash.clone(),
            source: CastScriptSource::Llm,
            done_chunks: vec![0],
            scene_chars: vec!["c1".into(), "c2".into()],
            labels: vec![
                StoredQuoteLabel {
                    quote_index: 0, anchor_hash: trad_layout.quotes[0].anchor_hash.clone(),
                    speaker: SpeakerRef::Character { id: "c1".into() }, addressee: Some("c2".into()),
                    utterance_kind: UtteranceKind::Dialogue, mood: CastMood::Happy,
                    direction: "轻快带笑".into(), manual: false,
                },
                StoredQuoteLabel {
                    quote_index: 1, anchor_hash: trad_layout.quotes[1].anchor_hash.clone(),
                    speaker: SpeakerRef::Character { id: "c2".into() }, addressee: Some("c1".into()),
                    utterance_kind: UtteranceKind::InnerThought, mood: CastMood::Soft,
                    direction: "轻声暗叹".into(), manual: false,
                },
            ],
        };

        let ep = TheatreEpisode {
            book_id: "b1".into(),
            section: 0,
            chapter_title: "第一回".into(),
            status: TheatreStatus::Ready,
            engine: TheatreEngine::SeedAudio15,
            scenes: vec![TheatreScene {
                scene_index: 0,
                title: "庭院对话".into(),
                first_sentence: 0,
                last_sentence: 1,
                acoustic_space: "午后庭院微风".into(),
                ambience_cue: "蝉鸣".into(),
                bgm_cue: None,
                speakers: vec![TheatreSpeaker {
                    id: "s1".into(),
                    name: "寶玉".into(),
                    char_id: Some("c1".into()),
                    gender: CharacterGender::M,
                    age: CharacterAge::Teen,
                    voice_persona: "清亮温润少年".into(),
                    voice_id: None,
                    voice_card_id: None,
                }],
                events: vec![
                    TheatreEvent {
                        event_index: 0,
                        kind: TheatreEventKind::Dialogue,
                        speaker_id: Some("s1".into()),
                        text: "寶玉笑道：“過日他還來拜老祖宗。”".into(),
                        direction: "轻快带笑".into(),
                        mood: CastMood::Happy,
                        source_sentence: 0,
                        duration_hint_ms: 2000,
                        start_ms: 0,
                        end_ms: 2000,
                    },
                    TheatreEvent {
                        event_index: 1,
                        kind: TheatreEventKind::Sfx,
                        speaker_id: None,
                        text: "茶杯轻放".into(),
                        direction: String::new(),
                        mood: CastMood::Neutral,
                        source_sentence: 0,
                        duration_hint_ms: 500,
                        start_ms: 2000,
                        end_ms: 2500,
                    },
                ],
                audio_rel_path: Some("scene_0.wav".into()),
                stems_rel_dir: None,
                duration_ms: 2500,
                estimated_secs: 3,
                engine_used: Some(TheatreEngine::SeedAudio15),
                prev_audio_rel_path: None,
                prev_duration_ms: 0,
                prev_events: Vec::new(),
                prev_engine_used: None,
                retake_note: None,
            }],
            total_duration_ms: 2500,
            error_message: None,
            updated_at: 1,
        };

        let exported = export_yyscript(
            "fp-test",
            &cast1,
            &[sec1],
            &[(trad_layout.chapter_hash.as_str(), &ep)],
        )
        .unwrap();
        assert!(!exported.contains("老祖宗"));
        assert!(!exported.contains("早來了"));
        assert!(exported.contains("庭院对话"));
        assert!(exported.contains("茶杯轻放"));

        let mut cast2 = StoredBookCast::default();
        let mut sents_map = HashMap::new();
        sents_map.insert(0u32, ("第一回".to_string(), simp_sents.clone()));
        let (scripts, episodes, count) = import_yyscript(
            "b2",
            &exported,
            &mut cast2,
            &[(0, simp_layout)],
            &HashMap::new(),
            &sents_map,
        )
        .unwrap();
        assert_eq!(count, 2);
        assert_eq!(cast2.characters[0].voice_persona, "清亮温润少年");
        assert_eq!(scripts[0].labels[0].direction, "轻快带笑");
        assert_eq!(scripts[0].labels[1].utterance_kind, UtteranceKind::InnerThought);
        assert_eq!(episodes.len(), 1);
        assert_eq!(episodes[0].scenes[0].title, "庭院对话");
        assert_eq!(episodes[0].scenes[0].events[0].text, simp_sents[0]);
        assert_eq!(episodes[0].scenes[0].events[1].text, "茶杯轻放");
    }
}
