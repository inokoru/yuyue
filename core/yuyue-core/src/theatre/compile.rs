//! Compiles one `TheatreScene` into engine-native payloads for all 6 backends:
//! - `SeedAudio15`: `[整体要求] + [Speakers] + [Timeline]` with anti-misread & unified space rules
//! - `FishDrama3`: `<|speaker:N|>` tagged multi-speaker script
//! - `ElevenDialogue`: ElevenLabs v3 `/v1/text-to-dialogue/with-timestamps` JSON body
//! - `Gemini38Multi`: Gemini 3.8 Flash TTS `multiSpeakerVoiceConfig` JSON body
//! - `QwenAudioNext`: single-pass scene script with ambience/SFX cues
//! - `L2Sequential`: ordered `TheatreCompiledLine` list with `prev_context`, `direction`, and overlap hints

use std::collections::HashMap;

use serde_json::{Value, json};

use super::{
    TheatreCompiledLine, TheatreCompiledPayload, TheatreEngine, TheatreEventKind, TheatreScene,
    TheatreSpeaker,
};

const GEMINI_FEMALE_VOICES: &[&str] = &["Kore", "Aoede", "Leda", "Zephyr"];
const GEMINI_MALE_VOICES: &[&str] = &["Charon", "Puck", "Fenrir", "Orus"];

fn fmt_mmss(ms: u64) -> String {
    let total_secs = ms / 1000;
    format!("{:02}:{:02}", total_secs / 60, total_secs % 60)
}

fn build_l2_lines(scene: &TheatreScene) -> Vec<TheatreCompiledLine> {
    let sp_map: HashMap<&str, &TheatreSpeaker> =
        scene.speakers.iter().map(|s| (s.id.as_str(), s)).collect();
    let default_voice = scene
        .speakers
        .first()
        .and_then(|s| s.voice_id.as_deref())
        .unwrap_or("");

    let mut out: Vec<TheatreCompiledLine> = Vec::new();
    let mut prev_text: Option<String> = None;
    let mut prev_speaker: Option<String> = None;
    let mut prev_was_dialogue = false;

    let mut i = 0usize;
    while i < scene.events.len() {
        let ev = &scene.events[i];
        match ev.kind {
            TheatreEventKind::Pause => {
                // Fold explicit pause duration onto the preceding spoken line when possible.
                if let Some(last) = out.last_mut() {
                    last.pause_after_ms = last.pause_after_ms.saturating_add(ev.duration_hint_ms).min(2_500);
                } else {
                    out.push(TheatreCompiledLine {
                        event_index: ev.event_index,
                        kind: TheatreEventKind::Pause,
                        speaker_id: None,
                        voice_id: String::new(),
                        voice_persona: String::new(),
                        text: String::new(),
                        direction: String::new(),
                        mood: ev.mood,
                        prev_context: None,
                        pause_after_ms: ev.duration_hint_ms.clamp(300, 2_500),
                        overlap_prev_ms: 0,
                        source_sentence: ev.source_sentence,
                    });
                }
                prev_was_dialogue = false;
            }
            TheatreEventKind::Sfx => {
                // L2 TTS engines cannot synthesize foley; preserve dramatic pacing pause instead.
                if let Some(last) = out.last_mut() {
                    last.pause_after_ms = last.pause_after_ms.max(450).min(2_000);
                }
                prev_was_dialogue = false;
            }
            TheatreEventKind::Narration | TheatreEventKind::Dialogue | TheatreEventKind::InnerOs => {
                let sp = ev
                    .speaker_id
                    .as_deref()
                    .and_then(|id| sp_map.get(id).copied());
                let voice_id = sp
                    .and_then(|s| s.voice_id.as_deref())
                    .filter(|s| !s.is_empty())
                    .unwrap_or(default_voice)
                    .to_string();
                let voice_persona = sp.map(|s| s.voice_persona.clone()).unwrap_or_default();

                // Rapid back-and-forth dialogue between two different speakers gets a gentle -120ms overlap.
                // Clear the preceding line's trailing pause so the overlap lands on real speech tail instead of silence.
                let rapid_handoff = ev.kind == TheatreEventKind::Dialogue
                    && prev_was_dialogue
                    && ev.speaker_id != prev_speaker
                    && ev.text.chars().count() <= 30;
                let overlap_prev_ms = if rapid_handoff {
                    if let Some(prev_line) = out.last_mut() {
                        prev_line.pause_after_ms = 0;
                    }
                    120
                } else {
                    0
                };

                let base_pause = match ev.kind {
                    TheatreEventKind::InnerOs => 320,
                    TheatreEventKind::Dialogue => 160,
                    _ => 240,
                };
                out.push(TheatreCompiledLine {
                    event_index: ev.event_index,
                    kind: ev.kind,
                    speaker_id: ev.speaker_id.clone(),
                    voice_id,
                    voice_persona,
                    text: ev.text.clone(),
                    direction: ev.direction.clone(),
                    mood: ev.mood,
                    prev_context: prev_text.clone(),
                    pause_after_ms: base_pause,
                    overlap_prev_ms,
                    source_sentence: ev.source_sentence,
                });

                let ctx: String = ev.text.chars().take(120).collect();
                prev_text = Some(ctx);
                prev_speaker = ev.speaker_id.clone();
                prev_was_dialogue = ev.kind == TheatreEventKind::Dialogue;
            }
        }
        i += 1;
    }

    out
}

fn compile_seed_audio_15(scene: &TheatreScene) -> (String, String) {
    let mut script = String::with_capacity(2048);
    script.push_str("[整体要求]\n");
    script.push_str("- 防误读铁律：只朗读台词与旁白正文，严禁读出角色名、时间码、方括号或括号内的表演/音效说明。\n");
    script.push_str(&format!(
        "- 统一声学空间：所有说话人处于同一声学空间（{}），自然共享房间混响。\n",
        scene.acoustic_space
    ));
    script.push_str(&format!("- 贯穿环境底噪：[Background] {}\n", scene.ambience_cue));
    if let Some(bgm) = &scene.bgm_cue {
        script.push_str(&format!("- 背景配乐：{bgm}，人声始终清晰居中，禁止喧宾夺主。\n"));
    } else {
        script.push_str("- 背景配乐：无（纯人声与环境氛围）。\n");
    }
    script.push_str("- 节奏要求：中文约 3.2-3.5 字/秒，保留自然呼吸与显式停顿。\n\n");

    script.push_str("[Speakers]\n");
    let mut name_by_id: HashMap<&str, &str> = HashMap::new();
    for (idx, sp) in scene.speakers.iter().take(6).enumerate() {
        name_by_id.insert(sp.id.as_str(), sp.name.as_str());
        script.push_str(&format!(
            "- Speaker {}: {} ({}) — {}\n",
            idx + 1,
            sp.name,
            sp.id,
            if sp.voice_persona.is_empty() { "自然清晰" } else { &sp.voice_persona }
        ));
    }

    script.push_str("\n[Timeline]\n");
    let mut cursor_ms: u64 = 0;
    for ev in &scene.events {
        let start = cursor_ms;
        let end = start + ev.duration_hint_ms.max(400) as u64;
        cursor_ms = end;
        let span = format!("[{} - {}]", fmt_mmss(start), fmt_mmss(end));
        match ev.kind {
            TheatreEventKind::Pause => {
                script.push_str(&format!("{span} [Pause {}ms]\n", ev.duration_hint_ms));
            }
            TheatreEventKind::Sfx => {
                script.push_str(&format!("{span} [SFX] {}\n", ev.text));
            }
            TheatreEventKind::InnerOs => {
                let who = ev
                    .speaker_id
                    .as_deref()
                    .and_then(|id| name_by_id.get(id).copied())
                    .unwrap_or("旁白");
                let dir = if ev.direction.is_empty() {
                    "内心独白、贴耳轻声".to_string()
                } else {
                    format!("内心独白、{}", ev.direction)
                };
                script.push_str(&format!("{span} {who} ({dir}): {}\n", ev.text));
            }
            _ => {
                let who = ev
                    .speaker_id
                    .as_deref()
                    .and_then(|id| name_by_id.get(id).copied())
                    .unwrap_or("旁白");
                if ev.direction.is_empty() {
                    script.push_str(&format!("{span} {who}: {}\n", ev.text));
                } else {
                    script.push_str(&format!("{span} {who} ({}): {}\n", ev.direction, ev.text));
                }
            }
        }
    }

    let body = json!({
        "prompt": script,
        "output_format": "wav",
        "speed": 1.0,
        "volume": 1.0,
        "pitch": 0,
    });
    (script, body.to_string())
}

fn compile_fish_drama_3(scene: &TheatreScene) -> (String, String) {
    let mut idx_by_id: HashMap<&str, usize> = HashMap::new();
    for (i, sp) in scene.speakers.iter().enumerate() {
        idx_by_id.insert(sp.id.as_str(), i);
    }

    let mut script = String::with_capacity(1024);
    for ev in &scene.events {
        match ev.kind {
            TheatreEventKind::Pause | TheatreEventKind::Sfx => continue,
            _ => {
                let sp_idx = ev
                    .speaker_id
                    .as_deref()
                    .and_then(|id| idx_by_id.get(id).copied())
                    .unwrap_or(0);
                let tag = if !ev.direction.is_empty() {
                    format!("[{}] ", ev.direction)
                } else if ev.kind == TheatreEventKind::InnerOs {
                    "[whispering] ".to_string()
                } else {
                    String::new()
                };
                script.push_str(&format!("<|speaker:{sp_idx}|>{tag}{}\n", ev.text));
            }
        }
    }

    let ref_ids: Vec<String> = scene
        .speakers
        .iter()
        .filter_map(|sp| {
            sp.voice_id
                .as_deref()
                .and_then(|v| v.strip_prefix("cloud.fish."))
                .filter(|s| !s.is_empty())
                .map(str::to_string)
        })
        .collect();
    let mut body_obj = serde_json::Map::new();
    body_obj.insert("text".into(), json!(script));
    body_obj.insert("format".into(), json!("wav"));
    body_obj.insert("sample_rate".into(), json!(24000));
    if ref_ids.len() == scene.speakers.len() && !ref_ids.is_empty() {
        body_obj.insert("reference_id".into(), json!(ref_ids));
    }
    let body = Value::Object(body_obj);
    (script, body.to_string())
}

fn compile_eleven_dialogue(scene: &TheatreScene) -> (String, String) {
    let sp_map: HashMap<&str, &TheatreSpeaker> =
        scene.speakers.iter().map(|s| (s.id.as_str(), s)).collect();
    let mut inputs = Vec::new();
    let mut preview = String::new();

    for ev in &scene.events {
        if matches!(ev.kind, TheatreEventKind::Pause | TheatreEventKind::Sfx) {
            continue;
        }
        let sp = ev
            .speaker_id
            .as_deref()
            .and_then(|id| sp_map.get(id).copied());
        let raw_vid = sp.and_then(|s| s.voice_id.as_deref()).unwrap_or("");
        let voice_id = raw_vid
            .strip_prefix("cloud.elevenlabs.")
            .unwrap_or(raw_vid);
        let text = if !ev.direction.is_empty() {
            format!("[{}] {}", ev.direction, ev.text)
        } else if ev.kind == TheatreEventKind::InnerOs {
            format!("[whispering] {}", ev.text)
        } else {
            ev.text.clone()
        };
        preview.push_str(&format!("{}: {}\n", sp.map(|s| s.name.as_str()).unwrap_or("旁白"), text));
        inputs.push(json!({
            "text": text,
            "voice_id": voice_id,
        }));
    }

    let body = json!({
        "model_id": "eleven_v3",
        "inputs": inputs,
    });
    (preview, body.to_string())
}

fn resolve_gemini_voice(sp: &TheatreSpeaker, idx: usize) -> String {
    if let Some(vid) = sp.voice_id.as_deref()
        && let Some(stripped) = vid.strip_prefix("cloud.gemini.")
        && !stripped.is_empty()
    {
        return stripped.to_string();
    }
    match sp.gender {
        crate::cast::CharacterGender::F => GEMINI_FEMALE_VOICES[idx % GEMINI_FEMALE_VOICES.len()].to_string(),
        _ => GEMINI_MALE_VOICES[idx % GEMINI_MALE_VOICES.len()].to_string(),
    }
}

fn compile_gemini_38_multi(scene: &TheatreScene) -> (String, String) {
    // Gemini multi-speaker config supports clean speaker tokens mapped to prebuilt voice names.
    let mut speaker_configs = Vec::new();
    let mut token_by_id: HashMap<&str, String> = HashMap::new();
    for (i, sp) in scene.speakers.iter().take(6).enumerate() {
        let token = format!("S{}", i + 1);
        token_by_id.insert(sp.id.as_str(), token.clone());
        speaker_configs.push(json!({
            "speaker": token,
            "voiceConfig": {
                "prebuiltVoiceConfig": {
                    "voiceName": resolve_gemini_voice(sp, i),
                }
            }
        }));
    }

    let mut script = String::with_capacity(1536);
    script.push_str(&format!(
        "Perform this audio drama scene verbatim. Do not speak speaker labels or bracketed directions.\nAcoustic space: {}.\n\n",
        scene.acoustic_space
    ));
    for ev in &scene.events {
        match ev.kind {
            TheatreEventKind::Pause | TheatreEventKind::Sfx => continue,
            _ => {
                let tok = ev
                    .speaker_id
                    .as_deref()
                    .and_then(|id| token_by_id.get(id))
                    .map(String::as_str)
                    .unwrap_or("S1");
                if ev.direction.is_empty() {
                    script.push_str(&format!("{tok}: {}\n", ev.text));
                } else {
                    script.push_str(&format!("{tok} [{}]: {}\n", ev.direction, ev.text));
                }
            }
        }
    }

    let body = json!({
        "contents": [{ "parts": [{ "text": script }] }],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "multiSpeakerVoiceConfig": {
                    "speakerVoiceConfigs": speaker_configs,
                }
            }
        }
    });
    (script, body.to_string())
}

fn compile_qwen_audio_next(scene: &TheatreScene) -> (String, String) {
    let (script, _) = compile_seed_audio_15(scene);
    let body = json!({
        "model": "qwen-audio-3.1-tts-next",
        "input": {
            "text": script,
            "acoustic_space": scene.acoustic_space,
            "ambience": scene.ambience_cue,
            "bgm": scene.bgm_cue,
        }
    });
    (script, body.to_string())
}

/// Compiles `scene` for `engine`, always attaching `lines` so hosts can cleanly fall back to
/// `L2Sequential` if a cloud L3 endpoint rejects a scene or lacks credentials.
pub fn compile_scene(scene: &TheatreScene, engine: TheatreEngine) -> TheatreCompiledPayload {
    let lines = build_l2_lines(scene);
    let (script_text, json_body) = match engine {
        TheatreEngine::SeedAudio15 => compile_seed_audio_15(scene),
        TheatreEngine::FishDrama3 => compile_fish_drama_3(scene),
        TheatreEngine::ElevenDialogue => compile_eleven_dialogue(scene),
        TheatreEngine::Gemini38Multi => compile_gemini_38_multi(scene),
        TheatreEngine::QwenAudioNext => compile_qwen_audio_next(scene),
        TheatreEngine::L2Sequential => {
            let preview: String = lines
                .iter()
                .map(|l| format!("[{}] {}", l.voice_id, l.text))
                .collect::<Vec<_>>()
                .join("\n");
            (preview, String::new())
        }
    };

    TheatreCompiledPayload {
        engine,
        scene_index: scene.scene_index,
        script_text,
        json_body,
        lines,
        speaker_refs: scene.speakers.iter().take(6).cloned().collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cast::{CastMood, CharacterAge, CharacterGender};
    use crate::theatre::TheatreEvent;

    fn sample_scene() -> TheatreScene {
        TheatreScene {
            scene_index: 0,
            title: "客栈夜话".into(),
            first_sentence: 0,
            last_sentence: 2,
            acoustic_space: "深夜木质客栈，窗外暴雨".into(),
            ambience_cue: "细雨打窗".into(),
            bgm_cue: Some("低沉古琴 (low volume under voice)".into()),
            speakers: vec![
                TheatreSpeaker {
                    id: "narrator".into(),
                    char_id: None,
                    name: "旁白".into(),
                    gender: CharacterGender::M,
                    age: CharacterAge::Middle,
                    voice_persona: "沉稳叙事".into(),
                    voice_id: Some("cloud.gemini.Charon".into()),
                    voice_card_id: None,
                },
                TheatreSpeaker {
                    id: "s1".into(),
                    char_id: Some("c1".into()),
                    name: "林清".into(),
                    gender: CharacterGender::F,
                    age: CharacterAge::Young,
                    voice_persona: "清冷女声".into(),
                    voice_id: Some("cloud.elevenlabs.v_lin".into()),
                    voice_card_id: None,
                },
                TheatreSpeaker {
                    id: "s2".into(),
                    char_id: Some("c2".into()),
                    name: "陆沉".into(),
                    gender: CharacterGender::M,
                    age: CharacterAge::Young,
                    voice_persona: "低沉青年".into(),
                    voice_id: Some("cloud.mimo.苏打".into()),
                    voice_card_id: None,
                },
            ],
            events: vec![
                TheatreEvent {
                    event_index: 0,
                    kind: TheatreEventKind::Narration,
                    speaker_id: Some("narrator".into()),
                    text: "窗外雨声渐急。".into(),
                    direction: "沉静铺垫".into(),
                    mood: CastMood::Calm,
                    source_sentence: 0,
                    duration_hint_ms: 2200,
                    start_ms: 0,
                    end_ms: 0,
                },
                TheatreEvent {
                    event_index: 1,
                    kind: TheatreEventKind::Dialogue,
                    speaker_id: Some("s1".into()),
                    text: "你听见了吗？".into(),
                    direction: "压低声音警觉".into(),
                    mood: CastMood::Whisper,
                    source_sentence: 1,
                    duration_hint_ms: 1800,
                    start_ms: 0,
                    end_ms: 0,
                },
                TheatreEvent {
                    event_index: 2,
                    kind: TheatreEventKind::Dialogue,
                    speaker_id: Some("s2".into()),
                    text: "别动！".into(),
                    direction: "急促低喝".into(),
                    mood: CastMood::Tense,
                    source_sentence: 2,
                    duration_hint_ms: 1000,
                    start_ms: 0,
                    end_ms: 0,
                },
            ],
            estimated_secs: 6,
            duration_ms: 0,
            audio_rel_path: None,
            stems_rel_dir: None,
            engine_used: None,
            prev_audio_rel_path: None,
            prev_duration_ms: 0,
            prev_events: Vec::new(),
            prev_engine_used: None,
            retake_note: None,
        }
    }

    #[test]
    fn compiles_all_six_engines_and_detects_rapid_dialogue_overlap() {
        let sc = sample_scene();

        let seed = compile_scene(&sc, TheatreEngine::SeedAudio15);
        assert!(seed.script_text.contains("[整体要求]"));
        assert!(seed.script_text.contains("[Speakers]"));
        assert!(seed.script_text.contains("[Timeline]"));
        assert!(seed.script_text.contains("防误读铁律"));

        let fish = compile_scene(&sc, TheatreEngine::FishDrama3);
        assert!(fish.script_text.contains("<|speaker:0|>"));
        assert!(fish.script_text.contains("<|speaker:1|>[压低声音警觉] 你听见了吗？"));

        let el = compile_scene(&sc, TheatreEngine::ElevenDialogue);
        assert!(el.json_body.contains("\"eleven_v3\""));
        assert!(el.json_body.contains("\"v_lin\""));

        let gem = compile_scene(&sc, TheatreEngine::Gemini38Multi);
        assert!(gem.json_body.contains("multiSpeakerVoiceConfig"));
        assert!(gem.json_body.contains("Charon"));

        let qwen = compile_scene(&sc, TheatreEngine::QwenAudioNext);
        assert!(qwen.json_body.contains("qwen-audio-3.1-tts-next"));

        let l2 = compile_scene(&sc, TheatreEngine::L2Sequential);
        assert_eq!(l2.lines.len(), 3);
        assert_eq!(l2.lines[1].pause_after_ms, 0, "preceding pause clears so overlap blends speech");
        assert_eq!(l2.lines[2].overlap_prev_ms, 120);
        assert_eq!(l2.lines[2].prev_context.as_deref(), Some("你听见了吗？"));
    }
}
