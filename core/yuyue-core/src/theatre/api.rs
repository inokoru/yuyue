//! UniFFI API surface on `YuyueCore` for the `theatre` (有声剧) engine.

use std::path::Path;

use serde_json::Value;

use crate::api::{YuyueCore, lock, now_ms};
use crate::audio::AudioMark;
use crate::cast::CastVoiceSlot;
use crate::error::{CoreError, Result};
use crate::m4b::{self, Meta};

use super::compile;
use super::director;
use super::mix;
use super::{
    TheatreCompiledPayload, TheatreEngine, TheatreEpisode, TheatreEventTiming, TheatreMixClip,
    TheatreMixOutput, TheatreScriptPrompt, TheatreStatus,
};

fn theatre_entity(book_id: &str) -> String {
    format!("theatre/{book_id}")
}

fn sec_field(section: u32) -> String {
    format!("sec_{section}")
}

impl YuyueCore {
    pub(crate) fn load_all_theatre_episodes(&self, book_id: &str) -> Vec<TheatreEpisode> {
        let Ok(store) = self.read_store() else {
            return Vec::new();
        };
        let Ok(fields) = store.fields(&theatre_entity(book_id)) else {
            return Vec::new();
        };
        let mut out: Vec<TheatreEpisode> = fields
            .into_iter()
            .filter(|(k, _)| k.starts_with("sec_"))
            .filter_map(|(_, v)| serde_json::from_value::<TheatreEpisode>(v).ok())
            .collect();
        out.sort_by_key(|ep| ep.section);
        out
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Loads a chapter's audio-drama episode metadata if one has been created.
    pub fn theatre_episode(&self, book_id: String, section: u32) -> Result<Option<TheatreEpisode>> {
        self.book_dir(&book_id)?;
        let loaded = self
            .read_store()?
            .get(&theatre_entity(&book_id), &sec_field(section))?
            .and_then(|v| serde_json::from_value::<TheatreEpisode>(v).ok());
        Ok(loaded)
    }

    /// Persists a chapter's audio-drama episode metadata (synced across devices).
    pub fn theatre_save_episode(&self, book_id: String, mut episode: TheatreEpisode) -> Result<()> {
        self.book_dir(&book_id)?;
        episode.updated_at = now_ms();
        episode.total_duration_ms = episode.scenes.iter().map(|s| s.duration_ms).sum();
        lock(&self.store).set(
            &theatre_entity(&book_id),
            &sec_field(episode.section),
            serde_json::to_value(&episode).unwrap_or(Value::Null),
        )?;
        Ok(())
    }

    /// Deletes a chapter's audio-drama episode metadata (and local scene audio folder).
    pub fn theatre_delete_episode(&self, book_id: String, section: u32) -> Result<()> {
        let dir = self.book_dir(&book_id)?;
        lock(&self.store).set(&theatre_entity(&book_id), &sec_field(section), Value::Null)?;
        let audio_dir = dir.join("theatre").join(format!("sec_{section}"));
        if audio_dir.exists() {
            let _ = std::fs::remove_dir_all(&audio_dir);
        }
        Ok(())
    }

    /// Builds the Sound Director LLM prompt for scripting `section` into audio-drama scenes.
    pub fn theatre_script_prompt(
        &self,
        book_id: String,
        section: u32,
        engine: TheatreEngine,
        director_note: Option<String>,
    ) -> Result<TheatreScriptPrompt> {
        let detail = self.book(book_id.clone())?;
        let title = detail
            .sections
            .get(section as usize)
            .and_then(|s| s.title.clone())
            .unwrap_or_default();
        let sentences = self.sentences(book_id.clone(), section)?;
        if sentences.is_empty() {
            return Err(CoreError::Empty);
        }
        let cast = self.load_book_cast(&book_id);
        Ok(director::build_episode_prompt(
            section,
            &title,
            &sentences,
            &cast,
            engine,
            director_note.as_deref(),
        ))
    }

    /// Parses Sound Director LLM output, resolves cast voices, persists `TheatreEpisode`, and returns it.
    pub fn theatre_apply_script(
        &self,
        book_id: String,
        section: u32,
        engine: TheatreEngine,
        llm_output: String,
        voices: Vec<CastVoiceSlot>,
        default_narrator_voice: String,
    ) -> Result<TheatreEpisode> {
        let detail = self.book(book_id.clone())?;
        let chapter_title = detail
            .sections
            .get(section as usize)
            .and_then(|s| s.title.clone())
            .unwrap_or_else(|| format!("第 {} 章", section + 1));
        let sentences = self.sentences(book_id.clone(), section)?;
        let cast = self.load_book_cast(&book_id);
        let scenes = director::parse_director_scenes(
            &llm_output,
            &sentences,
            &cast,
            &voices,
            &default_narrator_voice,
        )?;

        let episode = TheatreEpisode {
            book_id: book_id.clone(),
            section,
            chapter_title,
            status: TheatreStatus::Rendering,
            engine,
            error_message: None,
            scenes,
            total_duration_ms: 0,
            updated_at: now_ms(),
        };
        self.theatre_save_episode(book_id, episode.clone())?;
        Ok(episode)
    }

    /// Builds a single-scene Retake prompt with the user's director revision note.
    pub fn theatre_retake_scene_prompt(
        &self,
        book_id: String,
        section: u32,
        scene_index: u32,
        user_note: String,
    ) -> Result<TheatreScriptPrompt> {
        let episode = self
            .theatre_episode(book_id.clone(), section)?
            .ok_or_else(|| CoreError::Invalid {
                detail: "尚未生成本章有声剧分镜".into(),
            })?;
        let scene = episode
            .scenes
            .get(scene_index as usize)
            .ok_or_else(|| CoreError::Invalid {
                detail: "找不到指定场次".into(),
            })?;
        let sentences = self.sentences(book_id, section)?;
        Ok(director::build_retake_prompt(
            section,
            scene,
            &sentences,
            &user_note,
        ))
    }

    /// Applies single-scene Retake LLM output in-place and resets that scene's rendered audio path.
    pub fn theatre_apply_retake_scene(
        &self,
        book_id: String,
        section: u32,
        scene_index: u32,
        llm_output: String,
        voices: Vec<CastVoiceSlot>,
        default_narrator_voice: String,
    ) -> Result<TheatreEpisode> {
        let mut episode = self
            .theatre_episode(book_id.clone(), section)?
            .ok_or_else(|| CoreError::Invalid {
                detail: "尚未生成本章有声剧分镜".into(),
            })?;
        let prev = episode
            .scenes
            .get(scene_index as usize)
            .cloned()
            .ok_or_else(|| CoreError::Invalid {
                detail: "找不到指定场次".into(),
            })?;
        let sentences = self.sentences(book_id.clone(), section)?;
        let cast = self.load_book_cast(&book_id);
        let next = director::parse_retake_scene(
            &llm_output,
            &prev,
            &sentences,
            &cast,
            &voices,
            &default_narrator_voice,
        )?;
        episode.scenes[scene_index as usize] = next;
        episode.status = TheatreStatus::Rendering;
        episode.error_message = None;
        episode.updated_at = now_ms();
        self.theatre_save_episode(book_id, episode.clone())?;
        Ok(episode)
    }

    /// Compiles one scene into an engine-ready payload (script, JSON body, and L2 sequential lines).
    pub fn theatre_compile_scene(
        &self,
        book_id: String,
        section: u32,
        scene_index: u32,
        engine: TheatreEngine,
    ) -> Result<TheatreCompiledPayload> {
        let episode = self
            .theatre_episode(book_id, section)?
            .ok_or_else(|| CoreError::Invalid {
                detail: "尚未生成本章有声剧分镜".into(),
            })?;
        let scene = episode
            .scenes
            .get(scene_index as usize)
            .ok_or_else(|| CoreError::Invalid {
                detail: "找不到指定场次".into(),
            })?;
        Ok(compile::compile_scene(scene, engine))
    }

    /// Deterministic lightweight Rust mixer for scene PCM clips (-18 LUFS, InnerOs EQ, overlap, timings).
    pub fn theatre_mix_scene_pcm(
        &self,
        clips: Vec<TheatreMixClip>,
        target_rate: u32,
    ) -> TheatreMixOutput {
        mix::mix_scene_clips(&clips, target_rate)
    }

    /// Records a rendered scene's audio file path, duration, and per-event timings, marking the
    /// episode `Ready` once all scenes have rendered audio.
    pub fn theatre_record_scene_audio(
        &self,
        book_id: String,
        section: u32,
        scene_index: u32,
        audio_rel_path: String,
        duration_ms: u32,
        timings: Vec<TheatreEventTiming>,
        engine_used: TheatreEngine,
    ) -> Result<TheatreEpisode> {
        let mut episode = self
            .theatre_episode(book_id.clone(), section)?
            .ok_or_else(|| CoreError::Invalid {
                detail: "尚未生成本章有声剧分镜".into(),
            })?;
        let scene = episode
            .scenes
            .get_mut(scene_index as usize)
            .ok_or_else(|| CoreError::Invalid {
                detail: "找不到指定场次".into(),
            })?;
        scene.audio_rel_path = Some(audio_rel_path);
        scene.duration_ms = duration_ms;
        scene.engine_used = Some(engine_used);

        for t in timings {
            if let Some(ev) = scene.events.iter_mut().find(|e| e.event_index == t.event_index) {
                ev.start_ms = t.start_ms;
                ev.end_ms = t.end_ms;
            }
        }

        episode.total_duration_ms = episode.scenes.iter().map(|s| s.duration_ms).sum();
        if episode
            .scenes
            .iter()
            .all(|s| s.audio_rel_path.as_deref().is_some_and(|p| !p.is_empty()))
        {
            episode.status = TheatreStatus::Ready;
            episode.error_message = None;
        }
        episode.updated_at = now_ms();
        self.theatre_save_episode(book_id, episode.clone())?;
        Ok(episode)
    }

    /// Stamps scene chapter marks and book metadata (title, author, cover) into an exported `.m4b`.
    pub fn theatre_stamp_m4b(
        &self,
        book_id: String,
        section: u32,
        m4b_path: String,
    ) -> Result<()> {
        let episode = self
            .theatre_episode(book_id.clone(), section)?
            .ok_or_else(|| CoreError::Invalid {
                detail: "尚未生成本章有声剧".into(),
            })?;
        let detail = self.book(book_id.clone())?;
        let dir = self.book_dir(&book_id)?;

        let mut marks = Vec::with_capacity(episode.scenes.len());
        let mut cursor_ms: u64 = 0;
        for sc in &episode.scenes {
            marks.push(AudioMark {
                title: Some(sc.title.clone()),
                start: cursor_ms as f64 / 1000.0,
            });
            cursor_ms += sc.duration_ms as u64;
        }

        let cover = ["cover.jpg", "cover.png"]
            .into_iter()
            .find_map(|name| std::fs::read(dir.join(name)).ok());
        let author = if detail.summary.authors.is_empty() {
            None
        } else {
            Some(detail.summary.authors.join(" / "))
        };
        let meta = Meta {
            title: Some(format!("{} · {}", detail.summary.title, episode.chapter_title)),
            author,
            cover,
        };
        m4b::add_chapters_and_meta(Path::new(&m4b_path), &marks, Some(&meta))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cast::{CharacterAge, CharacterGender};

    #[test]
    fn end_to_end_theatre_script_compile_mix_retake_and_persist() {
        let tmp = std::env::temp_dir().join(format!("yy-theatre-e2e-{}", getrandom::u64().unwrap()));
        std::fs::create_dir_all(&tmp).unwrap();
        let txt = tmp.join("night.txt");
        std::fs::write(
            &txt,
            "夜雨听剑\n\n第一章 夜雨客栈\n\n深夜客栈外雷声隆隆。少年低声道：“别出声，有人来了。”他心里暗想，今晚怕是走不掉了。\n",
        )
        .unwrap();

        let core = YuyueCore::open(
            tmp.join("lib").to_string_lossy().into_owned(),
            "Mac".into(),
            "macos".into(),
        )
        .unwrap();
        let book = core.import_book(txt.to_string_lossy().into_owned()).unwrap();
        let n_secs = core.book(book.id.clone()).unwrap().sections.len() as u32;
        let sec = (0..n_secs)
            .find(|&s| !core.sentences(book.id.clone(), s).unwrap().is_empty())
            .unwrap();

        let prompt = core
            .theatre_script_prompt(book.id.clone(), sec, TheatreEngine::Gemini38Multi, None)
            .unwrap();
        assert!(prompt.system_prompt.contains("统一声学空间"));

        let llm_json = r#"{
          "scenes": [{
            "title": "夜雨客栈",
            "acoustic_space": "木质客栈大堂，窗外暴雨闷雷",
            "ambience_cue": "雨滴敲窗",
            "bgm_cue": null,
            "speakers": [
              { "id": "narrator", "name": "旁白", "gender": "M", "age": "middle", "voice_persona": "沉稳低沉" },
              { "id": "s1", "name": "少年", "gender": "M", "age": "teen", "voice_persona": "清亮紧张" }
            ],
            "events": [
              { "kind": "narration", "speaker_id": "narrator", "text": "深夜客栈外雷声隆隆。", "direction": "低沉缓慢", "mood": "tense", "source_sentence": 0 },
              { "kind": "dialogue", "speaker_id": "s1", "text": "别出声，有人来了。", "direction": "压低气声", "mood": "whisper", "source_sentence": 1 }
            ]
          }]
        }"#;
        let slots = vec![CastVoiceSlot {
            id: "cloud.gemini.Puck".into(),
            gender: CharacterGender::M,
            age: CharacterAge::Teen,
        }];
        let ep = core
            .theatre_apply_script(
                book.id.clone(),
                sec,
                TheatreEngine::Gemini38Multi,
                llm_json.into(),
                slots.clone(),
                "cloud.gemini.Charon".into(),
            )
            .unwrap();
        assert_eq!(ep.status, TheatreStatus::Rendering);
        assert_eq!(ep.scenes.len(), 1);

        let compiled = core
            .theatre_compile_scene(book.id.clone(), sec, 0, TheatreEngine::Gemini38Multi)
            .unwrap();
        assert!(compiled.json_body.contains("multiSpeakerVoiceConfig"));
        assert_eq!(compiled.lines.len(), 2);

        // Mix dummy clips & record rendered audio -> episode becomes Ready.
        let mixed = core.theatre_mix_scene_pcm(
            vec![
                TheatreMixClip {
                    event_index: 0,
                    kind: super::super::TheatreEventKind::Narration,
                    samples: vec![0.1; 4800],
                    rate: 24_000,
                    pause_after_ms: 200,
                    overlap_prev_ms: 0,
                    source_sentence: 0,
                },
                TheatreMixClip {
                    event_index: 1,
                    kind: super::super::TheatreEventKind::Dialogue,
                    samples: vec![0.1; 4800],
                    rate: 24_000,
                    pause_after_ms: 0,
                    overlap_prev_ms: 0,
                    source_sentence: 1,
                },
            ],
            24_000,
        );
        let ready = core
            .theatre_record_scene_audio(
                book.id.clone(),
                sec,
                0,
                "scene_0.wav".into(),
                mixed.duration_ms,
                mixed.timings,
                TheatreEngine::L2Sequential,
            )
            .unwrap();
        assert_eq!(ready.status, TheatreStatus::Ready);
        assert!(ready.total_duration_ms > 0);
        assert!(ready.scenes[0].events[1].start_ms > 0);

        // Single-scene Retake.
        let retake_p = core
            .theatre_retake_scene_prompt(book.id.clone(), sec, 0, "语气更冷峻一些".into())
            .unwrap();
        assert!(retake_p.user_prompt.contains("语气更冷峻一些"));
        let retaken = core
            .theatre_apply_retake_scene(
                book.id.clone(),
                sec,
                0,
                llm_json.into(),
                slots,
                "cloud.gemini.Charon".into(),
            )
            .unwrap();
        assert_eq!(retaken.status, TheatreStatus::Rendering);
        assert!(retaken.scenes[0].audio_rel_path.is_none());

        core.theatre_delete_episode(book.id.clone(), sec).unwrap();
        assert!(core.theatre_episode(book.id, sec).unwrap().is_none());

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
