//! Voice cards (`VoiceCard`), speaker prints, and offline Kokoro narrator APIs on `YuyueCore`.

use std::collections::HashMap;
use std::path::PathBuf;

use serde_json::Value;

use crate::api::{YuyueCore, lock};
use crate::error::{CoreError, Result};

impl YuyueCore {
    pub(super) fn clones_dir(&self) -> PathBuf {
        let d = self.books_dir.parent().map(|p| p.join("clones")).unwrap_or_else(|| self.books_dir.join("clones"));
        let _ = std::fs::create_dir_all(&d);
        d
    }

    pub(super) fn book_cards_dir(&self, book: &str) -> Result<PathBuf> {
        let d = self.book_dir(book)?.join("drama").join("cards");
        std::fs::create_dir_all(&d)?;
        Ok(d)
    }

    fn materialize_cards_from(&self, dir: &std::path::Path, namespace: &str) -> Vec<super::card::VoiceCard> {
        let fields = lock(&self.store).fields(namespace).unwrap_or_default();
        let mut by_id: HashMap<String, super::card::VoiceCard> = HashMap::new();
        for (id, val) in fields {
            if let Ok(packed) = serde_json::from_value::<super::card::PackedCard>(val)
                && let Some(c) = packed.materialize(&dir.join(&id))
            {
                by_id.insert(c.id.clone(), c);
            }
        }
        if let Ok(entries) = std::fs::read_dir(dir) {
            for e in entries.flatten() {
                let p = e.path();
                if !p.is_dir() {
                    continue;
                }
                if let Some(raw) = std::fs::read(p.join("card.json")).ok().and_then(|b| serde_json::from_slice::<super::card::VoiceCard>(&b).ok())
                    && !by_id.contains_key(&raw.id)
                    && let Some(c) = super::card::validate_in_dir(raw, &p)
                {
                    by_id.insert(c.id.clone(), c);
                }
            }
        }
        let mut out: Vec<_> = by_id.into_values().collect();
        out.sort_by(|a, b| a.id.cmp(&b.id));
        out
    }

    pub(super) fn materialize_book_cards(&self, book: &str) -> Result<Vec<super::card::VoiceCard>> {
        let dir = self.book_cards_dir(book)?;
        Ok(self.materialize_cards_from(&dir, &format!("drama/{book}/cards")))
    }

    pub(super) fn materialize_cloned_cards(&self) -> Vec<super::card::VoiceCard> {
        let dir = self.clones_dir();
        self.materialize_cards_from(&dir, "clones")
    }

    pub(super) fn all_known_cards(&self, book: Option<&str>) -> HashMap<String, super::card::VoiceCard> {
        let mut map: HashMap<String, super::card::VoiceCard> = HashMap::new();
        for c in self.materialize_cloned_cards() {
            map.insert(c.id.clone(), c);
        }
        if let Some(b) = book
            && let Ok(designed) = self.materialize_book_cards(b)
        {
            for c in designed {
                map.insert(c.id.clone(), c);
            }
        }
        map
    }
}

/// A piece of spoken text; `reading` (pinyin with tone) when annotated as `{词|读音}`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SpokenPart {
    pub text: String,
    pub reading: Option<String>,
}

#[uniffi::export]
impl YuyueCore {
    // ── 声纹与性别估计 ────────────────────────────────────────────────────────

    /// Estimates a voice's gender from its sample's voiced pitch when the engine doesn't report it.
    pub fn speaker_voice_gender(&self, samples: Vec<f32>, rate: u32) -> crate::drama::CharacterGender {
        super::speaker::voice_gender(&samples, rate)
    }

    /// Splits inline pronunciation annotations (`{字|pīn}`) into structured `SpokenPart` spans.
    pub fn card_spoken_parts(&self, text: String) -> Vec<SpokenPart> {
        super::phoneme::split_spoken_parts(&text)
            .into_iter()
            .map(|(text, reading)| SpokenPart { text, reading })
            .collect()
    }

    // ── 声音卡 (`VoiceCard`) ─────────────────────────────

    /// Speaking instruction for generating a reference clip of `style`.
    pub fn card_style_instruction(&self, style: super::card::CardStyle, chinese: bool) -> String {
        style.instruction(chinese).to_string()
    }

    /// Canonical sentence read when recording or generating a reference clip.
    pub fn card_script(&self, lang: String, style: super::card::CardStyle) -> String {
        super::card::script_for(&lang, style)
    }

    /// User-cloned cards on this device (plus any synced from other devices).
    pub fn cards_cloned(&self) -> Vec<super::card::VoiceCard> {
        self.materialize_cloned_cards()
    }

    /// Validates `card` against Ogg files in `source_dir` (which may already be the destination
    /// folder), copies them into the canonical card folder (`drama/cards/<id>/` for a book, or
    /// `clones/<id>/` when `book_id` is `None`), and writes to the sync store when appropriate.
    pub fn card_save(&self, book_id: Option<String>, card: super::card::VoiceCard, source_dir: String) -> Result<super::card::VoiceCard> {
        if !super::card::safe_card_id(&card.id) {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("无效的音色卡标识", "Invalid voice card ID"),
            });
        }
        let src = PathBuf::from(source_dir);
        let validated = super::card::validate_in_dir(card, &src).ok_or_else(|| CoreError::Invalid {
            detail: crate::i18n::tr(
                "音色卡缺少标准情绪参考音频，请重新录制",
                "This voice card needs a valid neutral reference clip. Please record one again.",
            ),
        })?;
        let dst = match &book_id {
            Some(b) => self.book_cards_dir(b)?.join(&validated.id),
            None => self.clones_dir().join(&validated.id),
        };
        std::fs::create_dir_all(&dst)?;
        if src != dst {
            for c in &validated.clips {
                let to = dst.join(&c.file);
                if let Some(p) = to.parent() {
                    std::fs::create_dir_all(p)?;
                }
                std::fs::copy(src.join(&c.file), to)?;
            }
        }
        std::fs::write(
            dst.join("card.json"),
            serde_json::to_vec_pretty(&validated).map_err(|_| CoreError::Invalid {
                detail: crate::i18n::tr("保存音色卡信息失败，请重试", "Couldn't save voice card metadata. Try again."),
            })?,
        )?;
        match &book_id {
            Some(b) => {
                if let Some(packed) = super::card::PackedCard::pack(&validated, &dst) {
                    lock(&self.store).set(&format!("drama/{b}/cards"), &validated.id, serde_json::to_value(packed).unwrap_or(Value::Null))?;
                }
            }
            None => {
                let val = if validated.sync {
                    super::card::PackedCard::pack(&validated, &dst).and_then(|p| serde_json::to_value(p).ok()).unwrap_or(Value::Null)
                } else {
                    Value::Null
                };
                lock(&self.store).set("clones", &validated.id, val)?;
            }
        }
        Ok(validated)
    }

    /// Deletes a designed or cloned card from disk and sync store.
    pub fn card_delete(&self, book_id: Option<String>, card_id: String) -> Result<()> {
        if !super::card::safe_card_id(&card_id) {
            return Ok(());
        }
        match book_id {
            Some(b) => {
                let _ = std::fs::remove_dir_all(self.book_cards_dir(&b)?.join(&card_id));
                lock(&self.store).set(&format!("drama/{b}/cards"), &card_id, Value::Null)?;
            }
            None => {
                let _ = std::fs::remove_dir_all(self.clones_dir().join(&card_id));
                lock(&self.store).set("clones", &card_id, Value::Null)?;
            }
        }
        Ok(())
    }

    /// Finds a card by `id` among built-in, cloned, and (if `book_id` is given) book-designed cards.
    pub fn card_find(&self, book_id: Option<String>, id: String) -> Option<super::card::VoiceCard> {
        self.all_known_cards(book_id.as_deref()).remove(&id)
    }

    /// Absolute path to `id`'s reference Ogg for `style`, falling back to `Neutral` when `style`
    /// wasn't recorded.
    pub fn card_clip_path(&self, book_id: Option<String>, id: String, style: super::card::CardStyle) -> Option<String> {
        self.card_clip_resolved(book_id, id, style).map(|c| c.file)
    }

    /// Resolved `CardClip` (with `file` expanded to the absolute Ogg/WAV path and `text` matching the
    /// resolved clip, including when `style` falls back to `Neutral`).
    pub fn card_clip_resolved(&self, book_id: Option<String>, id: String, style: super::card::CardStyle) -> Option<super::card::CardClip> {
        let card = self.card_find(book_id.clone(), id.clone())?;
        let mut clip = card
            .clips
            .iter()
            .find(|c| c.style == style)
            .or_else(|| card.clips.iter().find(|c| c.style == super::card::CardStyle::Neutral))?
            .clone();
        let base = match (&card.origin, book_id) {
            (super::card::CardOrigin::Designed { book, .. }, _) => self.book_cards_dir(book).ok()?.join(&card.id),
            (_, Some(b)) if self.book_cards_dir(&b).ok().is_some_and(|d| d.join(&card.id).is_dir()) => self.book_cards_dir(&b).ok()?.join(&card.id),
            _ => self.clones_dir().join(&card.id),
        };
        let full = base.join(&clip.file);
        if !full.is_file() {
            return None;
        }
        clip.file = full.to_string_lossy().into_owned();
        Some(clip)
    }

    /// Checks a user's recorded cloning sample against the duration, level, clipping, noise & CER gates.
    pub fn card_check(&self, samples: Vec<f32>, rate: u32, text: String, heard: Option<String>) -> super::card::CardCheck {
        super::card::check_sample(&samples, rate, &text, heard.as_deref())
    }

    /// Decodes a reference clip (`.ogg` or `.wav`) at `path` into mono `f32` samples at `target_rate`
    /// (pass `0` to keep the file's sample rate).
    pub fn card_decode_clip(&self, path: String, target_rate: u32) -> Result<Vec<f32>> {
        let bytes = std::fs::read(&path)?;
        super::card::decode_clip_mono(&bytes, target_rate)
            .map(|(s, _)| s)
            .ok_or_else(|| CoreError::Invalid {
                detail: crate::i18n::tr(
                    "无法解析参考音频，请确认音频文件完整后重试",
                    "Couldn't decode the reference audio. Check that the file isn't damaged and try again.",
                ),
            })
    }

    /// Prepares `samples` (trim silence + resample to 24 kHz + −20 LUFS) and writes a 16-bit mono
    /// WAV file to `path`, returning the resulting duration in seconds.
    pub fn card_write_wav(&self, path: String, samples: Vec<f32>, rate: u32) -> Result<f32> {
        let pcm = super::card::prepare_reference_pcm(&samples, rate, super::card::CLONE_SAMPLE_RATE);
        if pcm.is_empty() {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("未检测到有效语音内容，请重新录制", "No valid speech detected. Please record again."),
            });
        }
        let dst = PathBuf::from(&path);
        if let Some(p) = dst.parent() {
            std::fs::create_dir_all(p)?;
        }
        std::fs::write(&dst, super::card::encode_wav_16bit(&pcm, super::card::CLONE_SAMPLE_RATE))?;
        Ok(pcm.len() as f32 / super::card::CLONE_SAMPLE_RATE as f32)
    }

    // ── 跨端轻量离线神经旁白 (`Kokoro-82M-v1.1-zh Int8`, Apache-2.0) ──

    /// Registers the `kokoro-v1_1-1/` directory (`tokens.txt` + `lexicon-*.txt`).
    pub fn kokoro_set_dir(&self, dir: String) -> u32 {
        super::kokoro::set_model_dir(std::path::Path::new(&dir)) as u32
    }

    /// Prepares the verified, CPU-optimized Kokoro graph in the device's local cache.
    pub fn kokoro_accelerated_model(&self, original: String, cache_dir: String) -> Option<String> {
        super::kokoro_model::prepare(std::path::Path::new(&original), std::path::Path::new(&cache_dir))?
            .into_os_string().into_string().ok()
    }

    /// Curated Mandarin & English narrator catalog for `Kokoro-82M-v1.1-zh`.
    pub fn kokoro_voices(&self) -> Vec<super::kokoro::KokoroSpeaker> {
        super::kokoro::builtin_speakers()
    }

    /// Splits a sentence into natural breath clauses within Kokoro's 510-token style window.
    pub fn kokoro_clauses(&self, text: String, lang: String) -> Vec<String> {
        super::kokoro::split_clauses(&text, &lang)
    }

    /// Tokenizes a clause into Kokoro inner phoneme IDs (caller wraps `[0, .., 0]`).
    pub fn kokoro_tokens(&self, text: String, lang: String) -> Vec<i64> {
        super::kokoro::tokenize(&text, &lang)
    }

    /// Trims leading/trailing silence and normalizes Kokoro PCM to −20 LUFS.
    pub fn kokoro_postprocess(&self, samples: Vec<f32>, rate: u32) -> Vec<f32> {
        super::kokoro::postprocess_pcm(&samples, rate)
    }
}
