//! Sound Director prompt construction & tolerant JSON storyboard parser enforcing all 6
//! research-validated constraints:
//! 1. Fidelity acoustic translation (convert speech tags into `direction`, preserve prose beauty).
//! 2. Unified acoustic space (`acoustic_space` + persistent `ambience_cue`).
//! 3. Golden duration & speech rate (3.2-3.5 zh chars/s or 2.2-2.5 en words/s; <= 4.5 min/scene).
//! 4. Short dramatic blocks (5-14s per 1-2 sentences) + explicit 0.8-2.0s pauses.
//! 5. Restrained BGM (`low volume under voice`) + anti-misread directive.
//! 6. Mandatory `source_sentence` anchor on every spoken event for exact prose jump-back.

use std::collections::HashMap;

use serde::Deserialize;

use crate::cast::{CastMood, CastVoiceSlot, CharacterAge, CharacterGender, StoredBookCast};
use crate::error::{CoreError, Result};

use super::{
    TheatreEngine, TheatreEvent, TheatreEventKind, TheatreScene, TheatreScriptPrompt,
    TheatreSpeaker,
};

const MAX_SPEAKERS_PER_SCENE: usize = 6;
const MAX_SCENE_SECS: u32 = 270; // 4.5 minutes safety cap under Seed Audio 1.5's 6-min ceiling.
const MAX_WINDOW_CHARS: usize = 6_500;
const OVERLAP_PREV_SENTENCES: usize = 3;

/// Whether `voice_id` points to a local/cloned `VoiceCard` (`cloned.*` or `card.*`).
pub fn is_voice_card_id(voice_id: &str) -> bool {
    voice_id.starts_with("cloned.") || voice_id.starts_with("card.")
}

/// Deterministically partitions `sentences` into contiguous inclusive ranges `(first, last)` so
/// chapters of any length are scripted completely without truncation. Typical chapters (<= 6500
/// chars) stay in a single window (`len == 1`).
pub fn plan_chapter_windows(sentences: &[String]) -> Vec<(usize, usize)> {
    if sentences.is_empty() {
        return Vec::new();
    }
    let mut windows: Vec<(usize, usize)> = Vec::new();
    let mut start = 0usize;
    let mut chars = 0usize;
    let mut has_non_empty = false;

    for (idx, sent) in sentences.iter().enumerate() {
        let len = sent.trim().chars().count();
        if len == 0 {
            continue;
        }
        let line_cost = len + 10;
        if has_non_empty && chars + line_cost > MAX_WINDOW_CHARS {
            windows.push((start, idx - 1));
            start = idx;
            chars = 0;
        }
        chars += line_cost;
        has_non_empty = true;
    }

    if has_non_empty {
        windows.push((start, sentences.len() - 1));
    }
    windows
}

/// Builds the Sound Director prompt for one window (`part_index`) of a chapter, inheriting
/// speakers and acoustic space from `prior_scenes` when scripting multi-window chapters.
pub fn build_episode_part_prompt(
    section: u32,
    chapter_title: &str,
    sentences: &[String],
    cast: &StoredBookCast,
    prior_scenes: &[TheatreScene],
    part_index: u32,
    engine: TheatreEngine,
    director_note: Option<&str>,
) -> Option<TheatreScriptPrompt> {
    let windows = plan_chapter_windows(sentences);
    let total_parts = windows.len() as u32;
    let &(first_s, last_s) = windows.get(part_index as usize)?;

    let engine_hint = match engine {
        TheatreEngine::SeedAudio15 => "Seed Audio 1.5（单场≤4.5分钟、≤6说话人、支持原生声学空间与分轨）",
        TheatreEngine::ElevenDialogue => "ElevenLabs v3 Text-to-Dialogue（多角色连续演播+毫秒对齐）",
        TheatreEngine::FishDrama3 => "Fish Audio Drama 3（多说话人连贯演绎）",
        TheatreEngine::Gemini38Multi => "Gemini 3.8 Flash TTS（自然语言导演控情多角色演播）",
        TheatreEngine::QwenAudioNext => "Qwen-Audio-3.1-TTS-Next（单次人声+音效+环境音）",
        TheatreEngine::L2Sequential => "导演级多音色逐行演播 + 轻混音",
    };

    let system_prompt = format!(
        "\
你是资深广播剧声音导演。请把给定章节原文编排为可直接渲染的有声剧分镜 JSON（目标引擎：{engine_hint}）。

必须严格遵守以下 6 条声音导演硬约束：
1. 【保真声学转译】忠实保留原著核心文采与剧情，禁止魔改。把显性说话提示词（如“他压低声音咬牙切齿地说：”）转译进 `direction` 并在朗读 `text` 中剔除；把心理独白标为 `inner_os`；只保留自然可听的表演。
2. 【统一声学空间】每场必须先声明 `acoustic_space`（统一房间/室外声学底色，如“深夜木质客栈大堂，窗外暴雨闷雷，轻微室内混响”）与贯穿 `ambience_cue`，确保所有角色处于同一声学空间，杜绝多隔音棚拼贴感。
3. 【黄金语速与时长】按中文 3.2-3.5 字/秒（英文 2.2-2.5 词/秒）切分场景：每场 450-900 字（约 2.5-4.5 分钟），绝不超过 4.5 分钟；每场角色不超过 6 人（含 narrator）。
4. 【短块节奏与显式留白】每 1-2 句为一个短戏剧块（5-14 秒），在场景切换、情绪急转或金句前后显式插入 `pause` 事件（`duration_hint_ms`: 800-2000），避免赶字数吞气口。
5. 【配乐克制与防误读】`bgm_cue` 仅在情绪转折或高潮处填写真实配乐指令，且必须标明 `low volume under voice`；平时填 null。`text` 字段内只放纯朗读正文，严禁混入角色名、时间码或括号动作说明。
6. 【强制原文锚点】每条 `events` 必须带准确的 `source_sentence`（对应输入 `[S<idx>]` 的整数编号），以便听众随时一键跳回原文。

输出格式：只输出一个合法 JSON 对象，不要解释，不要 markdown 前后缀：
{{
  \"scenes\": [
    {{
      \"title\": \"场次短标题（<=12字）\",
      \"acoustic_space\": \"统一声学空间描述\",
      \"ambience_cue\": \"贯穿低电平环境底噪\",
      \"bgm_cue\": null,
      \"speakers\": [
        {{ \"id\": \"narrator\", \"char_id\": null, \"name\": \"旁白\", \"gender\": \"M|F|U\", \"age\": \"child|teen|young|middle|old\", \"voice_persona\": \"五维声线画像（年龄+性别+音域+质感+语速）\" }}
      ],
      \"events\": [
        {{ \"kind\": \"narration|dialogue|inner_os|sfx|pause\", \"speaker_id\": \"narrator\", \"text\": \"纯朗读正文或SFX简述\", \"direction\": \"<=16字具体表演指令\", \"mood\": \"neutral|calm|warm|happy|angry|sad|tense|soft|whisper|shout|mocking|tender\", \"source_sentence\": 0, \"duration_hint_ms\": 1000 }}
      ]
    }}
  ]
}}"
    );

    let mut user = String::with_capacity(4096);
    if !chapter_title.trim().is_empty() {
        if total_parts > 1 {
            user.push_str(&format!(
                "【章节】{}（长章第 {}/{} 段，仅编排本段 [S{first_s}]–[S{last_s}]）\n",
                chapter_title.trim(),
                part_index + 1,
                total_parts
            ));
        } else {
            user.push_str(&format!("【章节】{}\n", chapter_title.trim()));
        }
    }

    // Merge BookCast + speakers discovered in earlier parts of the same chapter for strict continuity.
    let mut listed_names: Vec<String> = Vec::new();
    let mut cast_lines: Vec<String> = Vec::new();
    for ch in cast.characters.iter().take(25) {
        let g = match ch.gender {
            CharacterGender::M => "M",
            CharacterGender::F => "F",
            CharacterGender::Unknown => "U",
        };
        let persona = if ch.voice_persona.is_empty() {
            "待补全五维声线画像"
        } else {
            ch.voice_persona.as_str()
        };
        listed_names.push(ch.name.clone());
        cast_lines.push(format!("- {} | {} | {} | {}\n", ch.id, ch.name, g, persona));
    }
    for sc in prior_scenes {
        for sp in &sc.speakers {
            if sp.id == "narrator" || sp.name == "旁白" {
                continue;
            }
            if listed_names.iter().any(|n| n == &sp.name) {
                continue;
            }
            let g = match sp.gender {
                CharacterGender::M => "M",
                CharacterGender::F => "F",
                CharacterGender::Unknown => "U",
            };
            let persona = if sp.voice_persona.is_empty() {
                "自然清晰"
            } else {
                sp.voice_persona.as_str()
            };
            let tag = sp.char_id.as_deref().unwrap_or(&sp.id);
            listed_names.push(sp.name.clone());
            cast_lines.push(format!("- {} | {} | {} | {}\n", tag, sp.name, g, persona));
        }
    }
    if !cast_lines.is_empty() {
        user.push_str("【已登记人物声线档案（请优先复用 char_id、姓名与 voice_persona）】\n");
        for l in cast_lines.into_iter().take(35) {
            user.push_str(&l);
        }
        user.push('\n');
    }

    if let Some(last_sc) = prior_scenes.last() {
        user.push_str(&format!(
            "【前段衔接】上一场「{}」声学空间：{}；环境底噪：{}\n",
            last_sc.title, last_sc.acoustic_space, last_sc.ambience_cue
        ));
        let prev_lo = first_s.saturating_sub(OVERLAP_PREV_SENTENCES);
        if prev_lo < first_s {
            user.push_str("【前文衔接句（仅供参考，不要重复编排）】\n");
            for (offset, sent) in sentences[prev_lo..first_s].iter().enumerate() {
                let t = sent.trim();
                if !t.is_empty() {
                    user.push_str(&format!("[S{}] {t}\n", prev_lo + offset));
                }
            }
        }
        user.push('\n');
    }

    if let Some(note) = director_note.map(str::trim).filter(|s| !s.is_empty()) {
        user.push_str(&format!("【听众导演要求】{note}\n\n"));
    }

    user.push_str("【本段原文带句号索引】\n");
    for (offset, sent) in sentences[first_s..=last_s].iter().enumerate() {
        let t = sent.trim();
        if !t.is_empty() {
            user.push_str(&format!("[S{}] {t}\n", first_s + offset));
        }
    }

    Some(TheatreScriptPrompt {
        section,
        part_index,
        total_parts,
        first_sentence: first_s as u32,
        last_sentence: last_s as u32,
        system_prompt,
        user_prompt: user,
        max_output_tokens: 4_096,
    })
}

/// Builds the Sound Director prompt for the first window of a chapter (convenience wrapper).
pub fn build_episode_prompt(
    section: u32,
    chapter_title: &str,
    sentences: &[String],
    cast: &StoredBookCast,
    engine: TheatreEngine,
    director_note: Option<&str>,
) -> TheatreScriptPrompt {
    build_episode_part_prompt(
        section,
        chapter_title,
        sentences,
        cast,
        &[],
        0,
        engine,
        director_note,
    )
    .unwrap_or(TheatreScriptPrompt {
        section,
        part_index: 0,
        total_parts: 1,
        first_sentence: 0,
        last_sentence: 0,
        system_prompt: String::new(),
        user_prompt: String::new(),
        max_output_tokens: 4_096,
    })
}

/// Builds a targeted single-scene Retake prompt with the user's revision note.
pub fn build_retake_prompt(
    section: u32,
    scene: &TheatreScene,
    sentences: &[String],
    user_note: &str,
) -> TheatreScriptPrompt {
    let system_prompt = "\
你是广播剧声音导演，现在只重排指定单场（Retake），严格落实听众的修改意见。
规则：
1. 保持同一声学空间与原文核心文采，保留 `source_sentence` 句号锚点。
2. `text` 仅包含纯朗读正文（不含角色名、时间码、括号动作）。
3. `bgm_cue` 如被要求去掉必须填 null；如保留必须标注 `low volume under voice`。
4. 只输出单个合法 JSON 对象（单场 `scene` 结构，含 `title`, `acoustic_space`, `ambience_cue`, `bgm_cue`, `speakers`, `events`），不要额外解释。".to_string();

    let lo = (scene.first_sentence as usize).min(sentences.len());
    let hi = ((scene.last_sentence as usize) + 1).min(sentences.len());
    let mut user = String::with_capacity(2048);
    user.push_str(&format!(
        "【重演场次】第 {} 场「{}」（原声学空间：{}）\n",
        scene.scene_index + 1,
        scene.title,
        scene.acoustic_space
    ));
    user.push_str(&format!(
        "【用户修改意见】{}\n\n",
        if user_note.trim().is_empty() {
            "优化情绪层次与气口停顿，增强沉浸感"
        } else {
            user_note.trim()
        }
    ));
    user.push_str("【本场人物】\n");
    for sp in &scene.speakers {
        user.push_str(&format!(
            "- {} | {} | {}\n",
            sp.id,
            sp.name,
            if sp.voice_persona.is_empty() { "自然清晰" } else { &sp.voice_persona }
        ));
    }
    user.push_str("\n【本场原文】\n");
    for (offset, sent) in sentences[lo..hi].iter().enumerate() {
        let t = sent.trim();
        if !t.is_empty() {
            user.push_str(&format!("[S{}] {t}\n", lo + offset));
        }
    }

    TheatreScriptPrompt {
        section,
        part_index: 0,
        total_parts: 1,
        first_sentence: scene.first_sentence,
        last_sentence: scene.last_sentence,
        system_prompt,
        user_prompt: user,
        max_output_tokens: 2_400,
    }
}

#[derive(Deserialize)]
struct RawEpisode {
    #[serde(default)]
    scenes: Vec<RawScene>,
}

#[derive(Deserialize)]
struct RawScene {
    #[serde(default)]
    title: String,
    #[serde(default)]
    acoustic_space: String,
    #[serde(default)]
    ambience_cue: String,
    #[serde(default)]
    bgm_cue: Option<String>,
    #[serde(default)]
    speakers: Vec<RawSpeaker>,
    #[serde(default)]
    events: Vec<RawEvent>,
}

#[derive(Deserialize)]
struct RawSpeaker {
    #[serde(default)]
    id: String,
    #[serde(default)]
    char_id: Option<String>,
    #[serde(default)]
    name: String,
    #[serde(default)]
    gender: String,
    #[serde(default)]
    age: String,
    #[serde(default)]
    voice_persona: String,
}

#[derive(Deserialize)]
struct RawEvent {
    #[serde(default)]
    kind: String,
    #[serde(default)]
    speaker_id: Option<String>,
    #[serde(default)]
    text: String,
    #[serde(default)]
    direction: String,
    #[serde(default)]
    mood: String,
    #[serde(default)]
    source_sentence: u32,
    #[serde(default)]
    duration_hint_ms: Option<u32>,
}

fn extract_json_slice(raw: &str) -> &str {
    let trimmed = raw.trim();
    if let Some(start) = trimmed.find('{')
        && let Some(end) = trimmed.rfind('}')
        && end >= start
    {
        return &trimmed[start..=end];
    }
    trimmed
}

fn parse_gender(raw: &str) -> CharacterGender {
    match raw.trim().to_ascii_lowercase().as_str() {
        "m" | "male" | "男" => CharacterGender::M,
        "f" | "female" | "女" => CharacterGender::F,
        _ => CharacterGender::Unknown,
    }
}

fn parse_age(raw: &str) -> CharacterAge {
    match raw.trim().to_ascii_lowercase().as_str() {
        "child" | "儿童" | "孩童" => CharacterAge::Child,
        "teen" | "少年" | "少女" => CharacterAge::Teen,
        "middle" | "middle_aged" | "中年" => CharacterAge::Middle,
        "old" | "elder" | "elderly" | "老年" | "长者" => CharacterAge::Old,
        _ => CharacterAge::Young,
    }
}

/// Estimates spoken duration in milliseconds using the research golden pacing:
/// Chinese ~3.35 chars/s (~298 ms/char), English ~2.35 words/s (~425 ms/word).
pub fn estimate_speech_ms(text: &str) -> u32 {
    let cjk = text
        .chars()
        .filter(|&c| ('\u{4E00}'..='\u{9FFF}').contains(&c) || ('\u{3400}'..='\u{4DBF}').contains(&c))
        .count();
    if cjk > 0 {
        let non_punct = text.chars().filter(|c| !c.is_whitespace()).count();
        ((non_punct as f64 / 3.35) * 1000.0).round().max(450.0) as u32
    } else {
        let words = text.split_whitespace().count().max(1);
        ((words as f64 / 2.35) * 1000.0).round().max(450.0) as u32
    }
}

fn deterministic_hash_index(seed: &str, len: usize) -> usize {
    if len == 0 {
        return 0;
    }
    let digest = blake3::hash(seed.as_bytes());
    let b = digest.as_bytes();
    let v = u64::from_le_bytes([b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]]);
    (v as usize) % len
}

fn bind_voice_to_speaker(sp: &mut TheatreSpeaker, voice_id: String) {
    if is_voice_card_id(&voice_id) {
        sp.voice_card_id = Some(voice_id.clone());
    }
    sp.voice_id = Some(voice_id);
}

/// Resolves missing speaker voice IDs and `voice_card_id`s deterministically, preserving any
/// existing bindings (including voices inherited from prior scenes in the same chapter).
pub fn assign_speaker_voices(
    speakers: &mut [TheatreSpeaker],
    cast: &StoredBookCast,
    prior_speakers: &[TheatreSpeaker],
    voices: &[CastVoiceSlot],
    default_narrator_voice: &str,
) {
    let cast_by_id: HashMap<&str, _> = cast.characters.iter().map(|c| (c.id.as_str(), c)).collect();
    let cast_by_name: HashMap<&str, _> =
        cast.characters.iter().map(|c| (c.name.as_str(), c)).collect();
    let prior_by_name: HashMap<&str, &TheatreSpeaker> = prior_speakers
        .iter()
        .filter(|s| s.voice_id.as_deref().is_some_and(|v| !v.is_empty()))
        .map(|s| (s.name.as_str(), s))
        .collect();

    let mut used: Vec<String> = Vec::new();
    if !default_narrator_voice.is_empty() {
        used.push(default_narrator_voice.to_string());
    }

    for sp in speakers.iter_mut() {
        if sp.id == "narrator" || sp.name == "旁白" {
            if sp.voice_id.as_deref().is_none_or(str::is_empty) && !default_narrator_voice.is_empty() {
                bind_voice_to_speaker(sp, default_narrator_voice.to_string());
            } else if let Some(vid) = sp.voice_id.clone()
                && sp.voice_card_id.is_none()
                && is_voice_card_id(&vid)
            {
                sp.voice_card_id = Some(vid);
            }
            continue;
        }
        // Reuse BookCast override / persona when matched by char_id or name.
        let matched = sp
            .char_id
            .as_deref()
            .and_then(|cid| cast_by_id.get(cid).copied())
            .or_else(|| cast_by_name.get(sp.name.as_str()).copied());
        if let Some(ch) = matched {
            if sp.char_id.is_none() {
                sp.char_id = Some(ch.id.clone());
            }
            if sp.voice_persona.is_empty() && !ch.voice_persona.is_empty() {
                sp.voice_persona = ch.voice_persona.clone();
            }
            if sp.gender == CharacterGender::Unknown {
                sp.gender = ch.gender;
            }
            if sp.voice_id.as_deref().is_none_or(str::is_empty)
                && let Some(ov) = ch.voice_override.as_ref().filter(|s| !s.is_empty())
            {
                bind_voice_to_speaker(sp, ov.clone());
                used.push(ov.clone());
                continue;
            }
        }

        // Reuse voice assigned in an earlier scene of the same chapter for cross-scene consistency.
        if sp.voice_id.as_deref().is_none_or(str::is_empty)
            && let Some(prev) = prior_by_name.get(sp.name.as_str())
            && let Some(prev_vid) = prev.voice_id.as_ref().filter(|s| !s.is_empty())
        {
            bind_voice_to_speaker(sp, prev_vid.clone());
            if sp.voice_card_id.is_none() {
                sp.voice_card_id = prev.voice_card_id.clone();
            }
            used.push(prev_vid.clone());
            continue;
        }

        if let Some(existing) = sp.voice_id.clone().filter(|s| !s.is_empty()) {
            if sp.voice_card_id.is_none() && is_voice_card_id(&existing) {
                sp.voice_card_id = Some(existing.clone());
            }
            used.push(existing);
            continue;
        }

        // Deterministic voice slot selection matching gender (preferring unused voices).
        let candidates: Vec<&CastVoiceSlot> = voices
            .iter()
            .filter(|v| {
                sp.gender == CharacterGender::Unknown
                    || v.gender == CharacterGender::Unknown
                    || v.gender == sp.gender
            })
            .collect();
        let pool = if candidates.is_empty() {
            voices.iter().collect::<Vec<_>>()
        } else {
            candidates
        };
        let fresh: Vec<&CastVoiceSlot> = pool
            .iter()
            .copied()
            .filter(|v| !used.iter().any(|u| u == &v.id))
            .collect();
        let pick_from = if fresh.is_empty() { &pool } else { &fresh };
        if !pick_from.is_empty() {
            let key = sp.char_id.as_deref().unwrap_or(&sp.name);
            let idx = deterministic_hash_index(key, pick_from.len());
            let vid = pick_from[idx].id.clone();
            used.push(vid.clone());
            bind_voice_to_speaker(sp, vid);
        } else if !default_narrator_voice.is_empty() {
            bind_voice_to_speaker(sp, default_narrator_voice.to_string());
        }
    }
}

fn convert_raw_scene(
    raw: RawScene,
    scene_index: u32,
    max_sentence: u32,
    cast: &StoredBookCast,
    prior_speakers: &[TheatreSpeaker],
    voices: &[CastVoiceSlot],
    default_narrator_voice: &str,
) -> TheatreScene {
    let mut speakers: Vec<TheatreSpeaker> = Vec::new();
    let mut has_narrator = false;
    for (i, rs) in raw.speakers.into_iter().take(MAX_SPEAKERS_PER_SCENE).enumerate() {
        let id = if rs.id.trim().is_empty() {
            format!("s{}", i + 1)
        } else {
            rs.id.trim().to_string()
        };
        if id == "narrator" {
            has_narrator = true;
        }
        speakers.push(TheatreSpeaker {
            id: id.clone(),
            char_id: rs.char_id.filter(|s| !s.trim().is_empty()),
            name: if rs.name.trim().is_empty() { id } else { rs.name.trim().to_string() },
            gender: parse_gender(&rs.gender),
            age: parse_age(&rs.age),
            voice_persona: rs.voice_persona.trim().to_string(),
            voice_id: None,
            voice_card_id: None,
        });
    }
    if !has_narrator {
        if speakers.len() >= MAX_SPEAKERS_PER_SCENE {
            speakers.truncate(MAX_SPEAKERS_PER_SCENE - 1);
        }
        let narrator_card = if is_voice_card_id(default_narrator_voice) {
            Some(default_narrator_voice.to_string())
        } else {
            None
        };
        speakers.insert(
            0,
            TheatreSpeaker {
                id: "narrator".into(),
                char_id: None,
                name: "旁白".into(),
                gender: CharacterGender::Unknown,
                age: CharacterAge::Middle,
                voice_persona: "沉稳克制、咬字清晰、自然叙事".into(),
                voice_id: if default_narrator_voice.is_empty() {
                    None
                } else {
                    Some(default_narrator_voice.to_string())
                },
                voice_card_id: narrator_card,
            },
        );
    }

    assign_speaker_voices(&mut speakers, cast, prior_speakers, voices, default_narrator_voice);

    let mut events = Vec::new();
    let mut first_s = u32::MAX;
    let mut last_s = 0u32;
    let mut est_ms: u64 = 0;

    for (idx, re) in raw.events.into_iter().enumerate() {
        let kind = TheatreEventKind::parse(&re.kind);
        let text = re.text.trim().to_string();
        if text.is_empty() && !matches!(kind, TheatreEventKind::Pause) {
            continue;
        }
        let src = re.source_sentence.min(max_sentence);
        first_s = first_s.min(src);
        last_s = last_s.max(src);

        let dur = match kind {
            TheatreEventKind::Pause => re.duration_hint_ms.unwrap_or(1000).clamp(300, 2500),
            TheatreEventKind::Sfx => re.duration_hint_ms.unwrap_or(1200).clamp(300, 4000),
            _ => re
                .duration_hint_ms
                .filter(|&d| d >= 300 && d <= 25_000)
                .unwrap_or_else(|| estimate_speech_ms(&text)),
        };
        est_ms += dur as u64;

        let speaker_id = match kind {
            TheatreEventKind::Pause | TheatreEventKind::Sfx => None,
            TheatreEventKind::Narration => re
                .speaker_id
                .filter(|s| !s.trim().is_empty())
                .or_else(|| Some("narrator".into())),
            TheatreEventKind::Dialogue | TheatreEventKind::InnerOs => re
                .speaker_id
                .filter(|s| !s.trim().is_empty())
                .or_else(|| speakers.get(1).map(|s| s.id.clone()))
                .or_else(|| Some("narrator".into())),
        };

        events.push(TheatreEvent {
            event_index: idx as u32,
            kind,
            speaker_id,
            text,
            direction: re.direction.trim().to_string(),
            mood: CastMood::parse(&re.mood),
            source_sentence: src,
            duration_hint_ms: dur,
            start_ms: 0,
            end_ms: 0,
        });
    }

    if first_s == u32::MAX {
        first_s = 0;
    }
    let estimated_secs = ((est_ms / 1000) as u32).clamp(1, MAX_SCENE_SECS);
    let bgm_cue = raw
        .bgm_cue
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("null") && !s.eq_ignore_ascii_case("none"))
        .map(|s| {
            if s.to_ascii_lowercase().contains("low volume") {
                s
            } else {
                format!("{s} (low volume under voice)")
            }
        });

    TheatreScene {
        scene_index,
        title: if raw.title.trim().is_empty() {
            format!("第 {} 场", scene_index + 1)
        } else {
            raw.title.trim().to_string()
        },
        first_sentence: first_s,
        last_sentence: last_s.max(first_s),
        acoustic_space: if raw.acoustic_space.trim().is_empty() {
            "统一安静室内声学空间，自然轻微房间混响".into()
        } else {
            raw.acoustic_space.trim().to_string()
        },
        ambience_cue: if raw.ambience_cue.trim().is_empty() {
            "极低电平室内环境底噪".into()
        } else {
            raw.ambience_cue.trim().to_string()
        },
        bgm_cue,
        speakers,
        events,
        estimated_secs,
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

/// Parses a full-chapter or single-part Sound Director JSON response into validated `TheatreScene`s,
/// numbering scenes starting at `scene_offset` and inheriting voice bindings from `prior_scenes`.
pub fn parse_director_scenes_with_context(
    llm_output: &str,
    sentences: &[String],
    cast: &StoredBookCast,
    prior_scenes: &[TheatreScene],
    scene_offset: u32,
    voices: &[CastVoiceSlot],
    default_narrator_voice: &str,
) -> Result<Vec<TheatreScene>> {
    let slice = extract_json_slice(llm_output);
    let max_s = sentences.len().saturating_sub(1) as u32;

    let raw_scenes: Vec<RawScene> = if let Ok(ep) = serde_json::from_str::<RawEpisode>(slice)
        && !ep.scenes.is_empty()
    {
        ep.scenes
    } else if let Ok(single) = serde_json::from_str::<RawScene>(slice)
        && !single.events.is_empty()
    {
        vec![single]
    } else {
        return Err(CoreError::Invalid {
            detail: "声音导演返回的分镜 JSON 无法解析，请重试".into(),
        });
    };

    let mut inherited: Vec<TheatreSpeaker> = prior_scenes
        .iter()
        .flat_map(|sc| sc.speakers.iter().cloned())
        .collect();
    let mut out = Vec::new();
    for raw in raw_scenes {
        let sc = convert_raw_scene(
            raw,
            scene_offset + out.len() as u32,
            max_s,
            cast,
            &inherited,
            voices,
            default_narrator_voice,
        );
        if !sc.events.is_empty() {
            inherited.extend(sc.speakers.iter().cloned());
            out.push(sc);
        }
    }

    if out.is_empty() {
        return Err(CoreError::Empty);
    }
    Ok(out)
}

/// Parses a full-chapter Sound Director JSON response into validated `TheatreScene`s.
pub fn parse_director_scenes(
    llm_output: &str,
    sentences: &[String],
    cast: &StoredBookCast,
    voices: &[CastVoiceSlot],
    default_narrator_voice: &str,
) -> Result<Vec<TheatreScene>> {
    parse_director_scenes_with_context(
        llm_output,
        sentences,
        cast,
        &[],
        0,
        voices,
        default_narrator_voice,
    )
}

/// Parses a single-scene Retake JSON response while keeping its `scene_index` anchor and prior voices.
pub fn parse_retake_scene(
    llm_output: &str,
    prev: &TheatreScene,
    sentences: &[String],
    cast: &StoredBookCast,
    voices: &[CastVoiceSlot],
    default_narrator_voice: &str,
) -> Result<TheatreScene> {
    let slice = extract_json_slice(llm_output);
    let max_s = sentences.len().saturating_sub(1) as u32;
    let raw: RawScene = if let Ok(single) = serde_json::from_str::<RawScene>(slice)
        && !single.events.is_empty()
    {
        single
    } else if let Ok(mut ep) = serde_json::from_str::<RawEpisode>(slice)
        && !ep.scenes.is_empty()
    {
        ep.scenes.remove(0)
    } else {
        return Err(CoreError::Invalid {
            detail: "重演分镜 JSON 无法解析，请重试".into(),
        });
    };

    let mut next = convert_raw_scene(
        raw,
        prev.scene_index,
        max_s,
        cast,
        &prev.speakers,
        voices,
        default_narrator_voice,
    );
    if next.events.is_empty() {
        return Err(CoreError::Empty);
    }
    next.first_sentence = next.first_sentence.min(prev.first_sentence);
    next.last_sentence = next.last_sentence.max(prev.last_sentence);
    Ok(next)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prompt_enforces_six_director_rules_and_parses_fenced_json() {
        let sents = vec![
            "深夜客栈外雷声隆隆。".into(),
            "少年低声道：“别出声，有人来了。”".into(),
            "他心里暗想，今晚怕是走不掉了。".into(),
        ];
        let prompt = build_episode_prompt(
            0,
            "第一章 夜雨客栈",
            &sents,
            &StoredBookCast::default(),
            TheatreEngine::SeedAudio15,
            Some("节奏偏悬疑克制"),
        );
        assert!(prompt.system_prompt.contains("统一声学空间"));
        assert!(prompt.system_prompt.contains("low volume under voice"));
        assert!(prompt.system_prompt.contains("source_sentence"));
        assert!(prompt.user_prompt.contains("[S1]"));
        assert!(prompt.user_prompt.contains("节奏偏悬疑克制"));

        let reply = r#"```json
{
  "scenes": [
    {
      "title": "夜雨惊变",
      "acoustic_space": "木质客栈大堂，窗外暴雨闷雷",
      "ambience_cue": "持续细雨敲窗与木楼微响",
      "bgm_cue": "低沉大提琴铺底",
      "speakers": [
        { "id": "narrator", "name": "旁白", "gender": "M", "age": "middle", "voice_persona": "沉稳低沉、叙事从容" },
        { "id": "s1", "name": "少年", "gender": "M", "age": "teen", "voice_persona": "清亮少年、略带紧张" }
      ],
      "events": [
        { "kind": "narration", "speaker_id": "narrator", "text": "深夜客栈外雷声隆隆。", "direction": "压低语速铺陈氛围", "mood": "tense", "source_sentence": 0 },
        { "kind": "pause", "duration_hint_ms": 900, "source_sentence": 0 },
        { "kind": "dialogue", "speaker_id": "s1", "text": "别出声，有人来了。", "direction": "贴耳压低气声警告", "mood": "whisper", "source_sentence": 1 },
        { "kind": "inner_os", "speaker_id": "s1", "text": "今晚怕是走不掉了。", "direction": "内心暗忖沉重", "mood": "tense", "source_sentence": 2 }
      ]
    }
  ]
}
```"#;

        let slots = vec![
            CastVoiceSlot { id: "cloud.mimo.m1".into(), gender: CharacterGender::M, age: CharacterAge::Teen },
        ];
        let scenes = parse_director_scenes(reply, &sents, &StoredBookCast::default(), &slots, "cloud.mimo.narr").unwrap();
        assert_eq!(scenes.len(), 1);
        let sc = &scenes[0];
        assert_eq!(sc.title, "夜雨惊变");
        assert!(sc.bgm_cue.as_deref().unwrap().contains("low volume under voice"));
        assert_eq!(sc.events.len(), 4);
        assert_eq!(sc.events[2].kind, TheatreEventKind::Dialogue);
        assert_eq!(sc.events[3].kind, TheatreEventKind::InnerOs);
        assert_eq!(sc.speakers[0].voice_id.as_deref(), Some("cloud.mimo.narr"));
        assert_eq!(sc.speakers[1].voice_id.as_deref(), Some("cloud.mimo.m1"));
    }

    #[test]
    fn long_chapter_splits_into_multiple_windows_and_binds_voice_cards() {
        let mut sents = Vec::new();
        for i in 0..90 {
            sents.push(format!("第{i}句：{}", "夜雨敲打着古旧客栈的窗棂，少年静静听着楼下传来的脚步声，心中暗暗盘算退路。".repeat(3)));
        }
        let windows = plan_chapter_windows(&sents);
        assert!(windows.len() >= 2, "expected multi-window split, got {:?}", windows);
        assert_eq!(windows.first().unwrap().0, 0);
        assert_eq!(windows.last().unwrap().1, sents.len() - 1);
        for pair in windows.windows(2) {
            assert_eq!(pair[0].1 + 1, pair[1].0, "windows must be contiguous without gaps");
        }

        let cast = StoredBookCast {
            next_id: 2,
            characters: vec![crate::cast::StoredCharacter {
                id: "c1".into(),
                name: "少年".into(),
                aliases: vec![],
                gender: CharacterGender::M,
                age: CharacterAge::Teen,
                voice_persona: "清亮少年".into(),
                first_section: 0,
                last_seen_section: 0,
                total_lines: 5,
                voice_override: Some("cloned.hero01".into()),
                bubble_right: false,
            }],
            last_scene_chars: vec![],
        };
        let p0 = build_episode_part_prompt(0, "长章", &sents, &cast, &[], 0, TheatreEngine::SeedAudio15, None).unwrap();
        assert_eq!(p0.part_index, 0);
        assert_eq!(p0.total_parts, windows.len() as u32);
        let reply0 = r#"{"scenes":[{"title":"初遇","acoustic_space":"客栈二楼走廊","ambience_cue":"雨声","bgm_cue":null,"speakers":[{"id":"narrator","name":"旁白","gender":"M","age":"middle","voice_persona":"沉稳"},{"id":"s1","char_id":"c1","name":"少年","gender":"M","age":"teen","voice_persona":"清亮"}],"events":[{"kind":"dialogue","speaker_id":"s1","text":"别动。","direction":"低声","mood":"tense","source_sentence":0}]}]}"#;
        let sc0 = parse_director_scenes_with_context(reply0, &sents, &cast, &[], 0, &[], "card.narr01").unwrap();
        assert_eq!(sc0[0].speakers[0].voice_card_id.as_deref(), Some("card.narr01"));
        assert_eq!(sc0[0].speakers[1].voice_id.as_deref(), Some("cloned.hero01"));
        assert_eq!(sc0[0].speakers[1].voice_card_id.as_deref(), Some("cloned.hero01"));

        let p1 = build_episode_part_prompt(0, "长章", &sents, &cast, &sc0, 1, TheatreEngine::SeedAudio15, None).unwrap();
        assert_eq!(p1.part_index, 1);
        assert!(p1.user_prompt.contains("客栈二楼走廊"));
        assert!(p1.user_prompt.contains("前文衔接句"));
    }
}
