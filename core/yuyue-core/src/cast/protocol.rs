//! Whole-chapter streaming 5-line speaker & acting attribution protocol
//! (`NEW` / `ALIAS` / `Q` / `FIX` / `SCENE`).
//!
//! Designed for high literary accuracy, natural-language voice direction, and zero whole-chunk
//! rejection:
//! - Default chunk spans up to ~5500 chars / 75 quotes (whole chapter in 1 call for typical novels)
//!   with Top-35 rolling `BookCast` (including 5-dimension voice personas) and 6-sentence `<prev>`.
//! - Supports `FIX | Q编号 | 说话人` backtracking when delayed attribution reveals an earlier speaker.
//! - Carries both structured `mood` (fallback for enum TTS) and concise natural-language `direction`
//!   (<= 14 chars, passed straight to L2/L3 expressive TTS models).

use std::collections::HashMap;

use super::chunk::{OVERLAP_SENTENCES, SectionChunk, SectionLayout};
use super::{
    CastApplyResult, CastChunkPrompt, CastMood, CharacterAge, CharacterGender, SpeakerRef,
    StoredBookCast, StoredCharacter, StoredQuoteLabel, StoredSectionScript, UtteranceKind,
    age_code, gender_code, names_match, norm_name, parse_age, parse_gender,
};
use crate::drama::spans::seg_text;
use crate::drama::SegKind;

/// Maximum active/frequent characters included in `<cast>` prompt block.
const MAX_CAST_IN_PROMPT: usize = 35;

/// Static system instruction (constant across every chunk for prompt-cache hits).
pub const SYSTEM_PROMPT: &str = "\
你是小说分角色朗读的声音导演与对白标注员。请阅读角色表 <cast>、上文衔接 <prev> 和正文 <chunk>，为每个标号引号 [Q0]、[Q1]… 标注说话人、听话人、语态、情绪档位与自然语言演播指令。

严格按以下 5 种单行格式输出，每行一条，不要输出解释、不要使用 Markdown 代码块：
1. 发现 <cast> 中尚未登记的新具名角色时：
   NEW | c编号 | 常用名 | 别名1,别名2 | 性别(M/F/U) | 年龄(child/teen/young/middle/old/unknown) | 声线画像(年龄感+性别+音域+质感+语速，如“40岁男性低沉微哑、语速稳重”)
2. 发现已有角色的新称呼或别名时：
   ALIAS | c编号 | 新称呼
3. 每个标号引号输出一行（必须覆盖片段中所有 [Q编号]）：
   Q | 编号 | 说话人 | 听话人 | 语态 | 语气 | 演播指令
   - 说话人：已有/新建的 c编号；无名路人写 NPC:M:young 或 NPC:F:old；多人齐声写 GROUP；引号内并非开口说话（书名、牌匾、书面引文、强调词）写 NOT。
   - 听话人：c编号，不确定或对众人写 -。
   - 语态：dialogue（开口对白）/ thought（内心独白OS）/ system（系统提示/广播/书信）。
   - 语气：neutral / calm / warm / happy / angry / sad / tense / soft / whisper / shout / mocking / tender。
   - 演播指令：≤14字具体自然语言演播指导（如“压低声音，带着克制的冷笑”、“哽咽微颤，语尾停顿”）；平铺直叙写 -。
4. 若后文揭晓了前面某句无主语引号的真正说话人，可追加回溯修正：
   FIX | Q编号 | 说话人
5. 片段末尾输出当前在场的主要角色列表：
   SCENE | c1,c2,...

规则：
- 同一人出现不同称呼（如“贾宝玉”“宝玉”“二爷”）务必复用到同一个 c编号，并用 ALIAS 补充，切勿拆成两个角色。
- 简繁体写法不同（如“寶玉”与“宝玉”）视为同一角色。
- 声线画像禁止使用“好听”“高级”“有磁性”等虚词，必须写出具象声学维度。
- 无名小角色若只出现一两句可直接标 NPC:性别:年龄，不必新建 c编号。";

/// Builds the rolling prompt for `chunk` inside `section`.
pub fn build_chunk_prompt(
    cast: &StoredBookCast,
    script: &StoredSectionScript,
    sentences: &[String],
    layout: &SectionLayout,
    chunk: &SectionChunk,
    section: u32,
) -> CastChunkPrompt {
    let mut user = String::with_capacity(6400);

    // 1. Rolling Top-35 BookCast (prioritize last_scene_chars + recently seen + most lines).
    user.push_str("<cast>\n");
    let mut ranked: Vec<&StoredCharacter> = cast.characters.iter().collect();
    ranked.sort_by(|a, b| {
        let a_in_scene = cast.last_scene_chars.contains(&a.id) || script.scene_chars.contains(&a.id);
        let b_in_scene = cast.last_scene_chars.contains(&b.id) || script.scene_chars.contains(&b.id);
        b_in_scene
            .cmp(&a_in_scene)
            .then_with(|| b.last_seen_section.cmp(&a.last_seen_section))
            .then_with(|| b.total_lines.cmp(&a.total_lines))
            .then_with(|| a.id.cmp(&b.id))
    });
    if ranked.is_empty() {
        user.push_str("(暂无，请从 c1 开始用 NEW 登记)\n");
    } else {
        for c in ranked.into_iter().take(MAX_CAST_IN_PROMPT) {
            let aliases = if c.aliases.is_empty() {
                "-".to_string()
            } else {
                c.aliases.iter().take(6).cloned().collect::<Vec<_>>().join(",")
            };
            let persona = if c.voice_persona.trim().is_empty() {
                "-"
            } else {
                c.voice_persona.trim()
            };
            user.push_str(&format!(
                "{} | {} | {} | {} | {} | {}\n",
                c.id,
                c.name,
                aliases,
                gender_code(c.gender),
                age_code(c.age),
                persona
            ));
        }
        user.push_str(&format!("下一个可用新编号: c{}\n", cast.next_id));
    }
    let scene_ids = if !script.scene_chars.is_empty() {
        &script.scene_chars
    } else {
        &cast.last_scene_chars
    };
    if !scene_ids.is_empty() {
        user.push_str(&format!("上一场在场: {}\n", scene_ids.join(",")));
    }
    user.push_str("</cast>\n");
    let cache_prefix_len = user.len() as u32;

    // 2. Last 6 sentences labeled `<prev>` overlap.
    let prev_end = chunk.first_sentence;
    let prev_start = prev_end.saturating_sub(OVERLAP_SENTENCES as u32);
    if prev_start < prev_end {
        user.push_str("\n<prev>\n");
        let label_by_quote: HashMap<u32, &StoredQuoteLabel> =
            script.labels.iter().map(|l| (l.quote_index, l)).collect();
        let name_by_id: HashMap<&str, &str> =
            cast.characters.iter().map(|c| (c.id.as_str(), c.name.as_str())).collect();
        for s_idx in prev_start..prev_end {
            if let Some(s) = sentences.get(s_idx as usize) {
                let hint = layout
                    .quotes
                    .iter()
                    .find(|q| q.first_sentence == s_idx)
                    .and_then(|q| label_by_quote.get(&q.quote_index))
                    .map(|lbl| match &lbl.speaker {
                        SpeakerRef::Character { id } => {
                            let nm = name_by_id.get(id.as_str()).copied().unwrap_or(id.as_str());
                            format!("[Q{}:{id}:{nm}] ", lbl.quote_index)
                        }
                        SpeakerRef::Group => format!("[Q{}:GROUP] ", lbl.quote_index),
                        SpeakerRef::Npc { gender, .. } => {
                            format!("[Q{}:NPC:{}] ", lbl.quote_index, gender_code(*gender))
                        }
                        SpeakerRef::NotSpeech | SpeakerRef::Unattributed => String::new(),
                    })
                    .unwrap_or_default();
                user.push_str(&hint);
                user.push_str(s);
                user.push('\n');
            }
        }
        user.push_str("</prev>\n");
    }

    // 3. Numbered `<chunk>` text with inline `[Q0]` markers before each quote's opening.
    user.push_str(&format!(
        "\n<chunk section=\"{section}\" part=\"{}/{}\">\n",
        chunk.chunk_index + 1,
        layout.chunks.len()
    ));
    let chunk_quotes: HashMap<(u32, u32), u32> = chunk
        .quote_indices
        .iter()
        .filter_map(|&qi| {
            let q = layout.quotes.get(qi as usize)?;
            Some(((q.first_sentence, q.raw_start), qi))
        })
        .collect();

    for s_idx in chunk.first_sentence..=chunk.last_sentence {
        let segs: Vec<_> = layout.raw_segs.iter().filter(|r| r.sentence == s_idx).collect();
        if segs.is_empty() {
            if let Some(t) = sentences.get(s_idx as usize) {
                user.push_str(t);
            }
        } else {
            for seg in segs {
                if matches!(seg.kind, SegKind::Speech | SegKind::Thought)
                    && let Some(&qi) = chunk_quotes.get(&(seg.sentence, seg.start))
                {
                    user.push_str(&format!("[Q{qi}]"));
                }
                user.push_str(&seg_text(sentences, seg));
            }
        }
        user.push('\n');
    }
    user.push_str("</chunk>\n");

    let max_output_tokens = (chunk.quote_indices.len() as u32 * 52 + 384).clamp(512, 4096);
    CastChunkPrompt {
        chunk_index: chunk.chunk_index,
        total_chunks: layout.chunks.len() as u32,
        quote_count: chunk.quote_indices.len() as u32,
        system_prompt: SYSTEM_PROMPT.to_string(),
        user_prompt: user,
        cache_prefix_len,
        max_output_tokens,
    }
}

fn find_character_index(cast: &StoredBookCast, token: &str) -> Option<usize> {
    let trimmed = token.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(pos) = cast
        .characters
        .iter()
        .position(|c| c.id.eq_ignore_ascii_case(trimmed))
    {
        return Some(pos);
    }
    let target = norm_name(trimmed);
    if target.is_empty() {
        return None;
    }
    cast.characters.iter().position(|c| {
        names_match(&c.name, &target) || c.aliases.iter().any(|a| names_match(a, &target))
    })
}

fn push_unique_alias(ch: &mut StoredCharacter, alias: &str) {
    let clean = alias.trim();
    if clean.is_empty() || clean == "-" || names_match(&ch.name, clean) {
        return;
    }
    if !ch.aliases.iter().any(|a| names_match(a, clean)) {
        ch.aliases.push(clean.to_string());
    }
}

fn clean_short_note(raw: Option<&String>, max_chars: usize) -> String {
    let Some(s) = raw else { return String::new() };
    let t = s.trim();
    if t.is_empty() || t == "-" || t.eq_ignore_ascii_case("none") {
        return String::new();
    }
    t.chars().take(max_chars).collect()
}

fn parse_speaker_token(
    raw: &str,
    cast: &mut StoredBookCast,
    local_id_map: &HashMap<String, String>,
    section: u32,
    new_characters: &mut u32,
) -> SpeakerRef {
    let token = raw.trim();
    if token.is_empty() || token == "-" {
        return SpeakerRef::Unattributed;
    }
    let upper = token.to_ascii_uppercase();
    if upper == "NOT" || upper == "NOT_SPEECH" || upper == "NARRATOR" || token == "旁白" {
        return SpeakerRef::NotSpeech;
    }
    if upper == "GROUP" || upper == "CROWD" || token == "众人" || token == "眾人" {
        return SpeakerRef::Group;
    }
    if let Some(rest) = upper.strip_prefix("NPC") {
        let parts: Vec<&str> = rest
            .trim_start_matches([':', '：', '|', '-', ' '])
            .split([':', '：', '-', ' '])
            .filter(|s| !s.is_empty())
            .collect();
        let gender = parts.first().map(|s| parse_gender(s)).unwrap_or(CharacterGender::Unknown);
        let age = parts.get(1).map(|s| parse_age(s)).unwrap_or(CharacterAge::Unknown);
        return SpeakerRef::Npc { gender, age };
    }

    let head = token.split([':', '：']).next().unwrap_or(token).trim();
    if let Some(mapped) = local_id_map.get(&head.to_ascii_lowercase()) {
        return SpeakerRef::Character { id: mapped.clone() };
    }
    if let Some(idx) = find_character_index(cast, head) {
        let id = cast.characters[idx].id.clone();
        cast.characters[idx].last_seen_section = cast.characters[idx].last_seen_section.max(section);
        return SpeakerRef::Character { id };
    }
    if !head.starts_with(['c', 'C']) || !head[1..].chars().all(|c| c.is_ascii_digit()) {
        let clean = head.trim();
        if clean.chars().count() >= 1 && clean.chars().count() <= 16 {
            let id = format!("c{}", cast.next_id);
            cast.next_id += 1;
            cast.characters.push(StoredCharacter {
                id: id.clone(),
                name: clean.to_string(),
                aliases: Vec::new(),
                gender: CharacterGender::Unknown,
                age: CharacterAge::Unknown,
                voice_persona: String::new(),
                first_section: section,
                last_seen_section: section,
                total_lines: 0,
                voice_override: None,
                bubble_right: false,
            });
            *new_characters += 1;
            return SpeakerRef::Character { id };
        }
    }
    SpeakerRef::Unattributed
}

fn parse_quote_index(raw: &str) -> Option<u32> {
    raw.trim()
        .trim_start_matches(['[', 'Q', 'q', '#'])
        .trim_end_matches(']')
        .parse::<u32>()
        .ok()
}

/// Parses streamed or final 5-line LLM output for `chunk_index` and merges into `cast` + `script`.
pub fn parse_and_apply_chunk(
    cast: &mut StoredBookCast,
    script: &mut StoredSectionScript,
    layout: &SectionLayout,
    chunk_index: u32,
    raw_text: &str,
    is_final: bool,
) -> CastApplyResult {
    let Some(chunk) = layout.chunks.get(chunk_index as usize) else {
        return CastApplyResult {
            applied_quotes: 0,
            total_quotes: layout.quotes.len() as u32,
            new_characters: 0,
            chunk_done: true,
            section_done: script.done_chunks.len() >= layout.chunks.len(),
        };
    };

    let mut local_id_map: HashMap<String, String> = HashMap::new();
    let mut new_characters = 0u32;
    let mut applied_quotes = 0u32;
    let section = script.section;

    for raw_line in raw_text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with("```") {
            continue;
        }
        let fields: Vec<String> = line
            .replace('｜', "|")
            .split('|')
            .map(|s| s.trim().to_string())
            .collect();
        if fields.len() < 2 {
            continue;
        }
        let kind = fields[0].to_ascii_uppercase();
        match kind.as_str() {
            "NEW" if fields.len() >= 3 => {
                let raw_id = fields[1].trim().to_ascii_lowercase();
                let name = fields[2].trim();
                if name.is_empty() || name == "-" {
                    continue;
                }
                let aliases_raw: Vec<String> = fields
                    .get(3)
                    .map(|s| {
                        s.split([',', '，', '、', '/'])
                            .map(|a| a.trim().to_string())
                            .filter(|a| !a.is_empty() && a != "-")
                            .collect()
                    })
                    .unwrap_or_default();
                let gender = fields.get(4).map(|s| parse_gender(s)).unwrap_or(CharacterGender::Unknown);
                let age = fields.get(5).map(|s| parse_age(s)).unwrap_or(CharacterAge::Unknown);
                let persona = clean_short_note(fields.get(6), 48);

                let existing = find_character_index(cast, name)
                    .or_else(|| aliases_raw.iter().find_map(|a| find_character_index(cast, a)));
                if let Some(idx) = existing {
                    let ch = &mut cast.characters[idx];
                    push_unique_alias(ch, name);
                    for a in &aliases_raw {
                        push_unique_alias(ch, a);
                    }
                    if ch.gender == CharacterGender::Unknown && gender != CharacterGender::Unknown {
                        ch.gender = gender;
                    }
                    if ch.age == CharacterAge::Unknown && age != CharacterAge::Unknown {
                        ch.age = age;
                    }
                    if ch.voice_persona.is_empty() && !persona.is_empty() {
                        ch.voice_persona = persona;
                    }
                    ch.last_seen_section = ch.last_seen_section.max(section);
                    if !raw_id.is_empty() {
                        local_id_map.insert(raw_id, ch.id.clone());
                    }
                } else {
                    let id = format!("c{}", cast.next_id);
                    cast.next_id += 1;
                    let mut ch = StoredCharacter {
                        id: id.clone(),
                        name: name.to_string(),
                        aliases: Vec::new(),
                        gender,
                        age,
                        voice_persona: persona,
                        first_section: section,
                        last_seen_section: section,
                        total_lines: 0,
                        voice_override: None,
                        bubble_right: false,
                    };
                    for a in &aliases_raw {
                        push_unique_alias(&mut ch, a);
                    }
                    cast.characters.push(ch);
                    new_characters += 1;
                    if !raw_id.is_empty() {
                        local_id_map.insert(raw_id, id);
                    }
                }
            }
            "ALIAS" if fields.len() >= 3 => {
                let target_tok = fields[1].trim();
                let resolved_tok = local_id_map
                    .get(&target_tok.to_ascii_lowercase())
                    .map(String::as_str)
                    .unwrap_or(target_tok);
                if let Some(idx) = find_character_index(cast, resolved_tok) {
                    for a in fields[2].split([',', '，', '、', '/']) {
                        push_unique_alias(&mut cast.characters[idx], a);
                    }
                }
            }
            "Q" if fields.len() >= 3 => {
                let Some(q_idx) = parse_quote_index(&fields[1]) else {
                    continue;
                };
                if !chunk.quote_indices.contains(&q_idx) {
                    continue;
                }
                let Some(extracted) = layout.quotes.get(q_idx as usize) else {
                    continue;
                };
                if let Some(existing) = script.labels.iter().find(|l| l.quote_index == q_idx)
                    && existing.manual
                {
                    continue;
                }
                let speaker = parse_speaker_token(
                    &fields[2],
                    cast,
                    &local_id_map,
                    section,
                    &mut new_characters,
                );
                let addressee = fields.get(3).and_then(|raw_addr| {
                    let t = raw_addr.trim();
                    if t.is_empty() || t == "-" {
                        return None;
                    }
                    let head = t.split([':', '：']).next().unwrap_or(t).trim();
                    if let Some(mapped) = local_id_map.get(&head.to_ascii_lowercase()) {
                        return Some(mapped.clone());
                    }
                    find_character_index(cast, head).map(|i| cast.characters[i].id.clone())
                });

                // 7-field format: Q | idx | speaker | addressee | utterance_kind | mood | direction
                // Also tolerates 5-field shorthand: Q | idx | speaker | addressee | mood
                let (utterance_kind, mood, direction) = if fields.len() >= 6 {
                    let uk = UtteranceKind::parse(&fields[4]);
                    let m = CastMood::parse(&fields[5]);
                    let dir = clean_short_note(fields.get(6), 24);
                    (uk, m, dir)
                } else {
                    let m = fields
                        .get(4)
                        .map(|s| CastMood::parse(s))
                        .unwrap_or(CastMood::Neutral);
                    (UtteranceKind::Dialogue, m, String::new())
                };

                let new_label = StoredQuoteLabel {
                    quote_index: q_idx,
                    anchor_hash: extracted.anchor_hash.clone(),
                    speaker,
                    addressee,
                    utterance_kind,
                    mood,
                    direction,
                    manual: false,
                };
                if let Some(slot) = script.labels.iter_mut().find(|l| l.quote_index == q_idx) {
                    *slot = new_label;
                } else {
                    script.labels.push(new_label);
                }
                applied_quotes += 1;
            }
            "FIX" if fields.len() >= 3 => {
                // Backtracking fix for an earlier quote in this section (never overrides manual edits).
                let Some(q_idx) = parse_quote_index(&fields[1]) else {
                    continue;
                };
                let Some(extracted) = layout.quotes.get(q_idx as usize) else {
                    continue;
                };
                if let Some(existing) = script.labels.iter().find(|l| l.quote_index == q_idx)
                    && existing.manual
                {
                    continue;
                }
                let speaker = parse_speaker_token(
                    &fields[2],
                    cast,
                    &local_id_map,
                    section,
                    &mut new_characters,
                );
                if matches!(speaker, SpeakerRef::Unattributed) {
                    continue;
                }
                if let Some(slot) = script.labels.iter_mut().find(|l| l.quote_index == q_idx) {
                    slot.speaker = speaker;
                } else {
                    script.labels.push(StoredQuoteLabel {
                        quote_index: q_idx,
                        anchor_hash: extracted.anchor_hash.clone(),
                        speaker,
                        addressee: None,
                        utterance_kind: UtteranceKind::Dialogue,
                        mood: CastMood::Neutral,
                        direction: String::new(),
                        manual: false,
                    });
                }
            }
            "SCENE" if fields.len() >= 2 => {
                let mut present = Vec::new();
                for tok in fields[1].split([',', '，', '、', ' ']) {
                    let t = tok.trim();
                    if t.is_empty() || t == "-" {
                        continue;
                    }
                    let resolved = local_id_map
                        .get(&t.to_ascii_lowercase())
                        .cloned()
                        .or_else(|| find_character_index(cast, t).map(|i| cast.characters[i].id.clone()));
                    if let Some(id) = resolved
                        && !present.contains(&id)
                    {
                        present.push(id);
                    }
                }
                if !present.is_empty() {
                    for id in &present {
                        if !script.scene_chars.contains(id) {
                            script.scene_chars.push(id.clone());
                        }
                    }
                    cast.last_scene_chars = present;
                }
            }
            _ => {}
        }
    }

    if is_final {
        for &qi in &chunk.quote_indices {
            if !script.labels.iter().any(|l| l.quote_index == qi)
                && let Some(ex) = layout.quotes.get(qi as usize)
            {
                script.labels.push(StoredQuoteLabel {
                    quote_index: qi,
                    anchor_hash: ex.anchor_hash.clone(),
                    speaker: SpeakerRef::Unattributed,
                    addressee: None,
                    utterance_kind: UtteranceKind::Dialogue,
                    mood: CastMood::Neutral,
                    direction: String::new(),
                    manual: false,
                });
            }
        }
        if !script.done_chunks.contains(&chunk_index) {
            script.done_chunks.push(chunk_index);
            script.done_chunks.sort_unstable();
        }
        if script.source == super::CastScriptSource::None {
            script.source = super::CastScriptSource::Llm;
        }
    }

    script.labels.sort_by_key(|l| l.quote_index);

    let mut counts_here: HashMap<&str, u32> = HashMap::new();
    for l in &script.labels {
        if let SpeakerRef::Character { id } = &l.speaker {
            *counts_here.entry(id.as_str()).or_insert(0) += 1;
        }
    }
    for ch in &mut cast.characters {
        if let Some(&n) = counts_here.get(ch.id.as_str()) {
            ch.total_lines = ch.total_lines.max(n);
            ch.last_seen_section = ch.last_seen_section.max(section);
        }
    }

    let section_done = script.done_chunks.len() >= layout.chunks.len();
    CastApplyResult {
        applied_quotes,
        total_quotes: layout.quotes.len() as u32,
        new_characters,
        chunk_done: is_final,
        section_done,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cast::chunk::analyze_section;

    #[test]
    fn parses_5line_protocol_with_persona_direction_fix_and_trad_simp_dedup() {
        let sentences: Vec<String> = [
            "寶玉笑道：“妹妹來了。”",
            "黛玉心想：“莫非他早等着我？”",
            "眾人笑道：“好熱鬧！”",
            "門上寫著：“絳云軒。”",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        let layout = analyze_section(&sentences);
        assert_eq!(layout.quotes.len(), 4);

        let mut cast = StoredBookCast::default();
        cast.characters.push(StoredCharacter {
            id: "c1".into(),
            name: "宝玉".into(),
            aliases: vec!["贾宝玉".into()],
            gender: CharacterGender::M,
            age: CharacterAge::Teen,
            voice_persona: String::new(),
            first_section: 0,
            last_seen_section: 0,
            total_lines: 5,
            voice_override: None,
            bubble_right: false,
        });
        cast.next_id = 2;

        let mut script = StoredSectionScript {
            section: 1,
            chapter_hash: layout.chapter_hash.clone(),
            ..Default::default()
        };

        let llm_out = "\
NEW | c9 | 寶玉 | 二爺 | M | teen | 少年清亮温润、略带娇气
NEW | c10 | 林黛玉 | 黛玉 | F | teen | 少女清冷纤细、语速偏慢
Q | 0 | c9 | c10 | dialogue | happy | 带着笑意热情迎上去
Q | 1 | c9 | - | thought | soft | 轻声自语，略有疑虑
Q | 3 | NOT | - | dialogue | neutral | -
FIX | Q1 | c10
SCENE | c9,c10
";
        let res = parse_and_apply_chunk(&mut cast, &mut script, &layout, 0, llm_out, true);
        assert_eq!(res.applied_quotes, 3);
        assert_eq!(res.new_characters, 1);
        assert!(res.section_done);
        assert_eq!(cast.characters.len(), 2);
        assert_eq!(cast.characters[0].voice_persona, "少年清亮温润、略带娇气");
        assert_eq!(cast.characters[1].voice_persona, "少女清冷纤细、语速偏慢");
        assert_eq!(script.labels[0].direction, "带着笑意热情迎上去");
        assert_eq!(script.labels[1].utterance_kind, UtteranceKind::InnerThought);
        // FIX backtracked Q1 from c9 -> c10 (canonical c2)!
        assert_eq!(script.labels[1].speaker, SpeakerRef::Character { id: "c2".into() });
        assert_eq!(script.labels[2].speaker, SpeakerRef::Unattributed);
        assert_eq!(script.labels[3].speaker, SpeakerRef::NotSpeech);
    }

    #[test]
    fn manual_override_is_preserved_across_llm_and_fix_updates() {
        let sentences = vec!["“你好。”".to_string()];
        let layout = analyze_section(&sentences);
        let mut cast = StoredBookCast::default();
        let mut script = StoredSectionScript {
            section: 0,
            chapter_hash: layout.chapter_hash.clone(),
            labels: vec![StoredQuoteLabel {
                quote_index: 0,
                anchor_hash: layout.quotes[0].anchor_hash.clone(),
                speaker: SpeakerRef::Group,
                addressee: None,
                utterance_kind: UtteranceKind::Dialogue,
                mood: CastMood::Neutral,
                direction: String::new(),
                manual: true,
            }],
            ..Default::default()
        };
        let _ = parse_and_apply_chunk(
            &mut cast,
            &mut script,
            &layout,
            0,
            "Q | 0 | NOT | - | dialogue | neutral | -\nFIX | Q0 | NOT",
            true,
        );
        assert_eq!(script.labels[0].speaker, SpeakerRef::Group);
        assert!(script.labels[0].manual);
    }
}
