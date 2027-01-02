//! Persistent Audio-Magazine & Private Studio store on `YuyueCore`.
//!
//! Uses the existing CRDT operation-log `Store` (`pod_channel/`, `pod_issue/`, `pod_clip/`,
//! `pod_interrupt/`) so subscriptions, Desk/Newsstand/Archive placement, playback position,
//! highlights/clips, and cut-in Q&A side notes survive restarts and sync cleanly across devices.
//!
//! Large transcripts are stored in `<data>/podcast_hub/issues/<id>.json` alongside the SQLite
//! registers so sync batches stay lean.

use std::collections::{BTreeMap, HashSet};
use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

static TRANSCRIPT_IO_LOCK: Mutex<()> = Mutex::new(());
static TRANSCRIPT_TMP_SEQ: AtomicU64 = AtomicU64::new(0);

use serde_json::{Value, json};

use crate::api::{YuyueCore, lock, now_ms};
use crate::error::{CoreError, Result};
use crate::podcast_hub::parse::{
    MagazineSentence, ParsedPodcastFeed, PodcastChapter, PodcastPerson, PodcastTranscriptLink,
    estimate_subtitle_words, parse_podcast_subtitle_bytes,
};
use crate::podcast_hub::studio::{ParsedStudioDraft, StudioKind};

/// Three-state desk placement: never piles up unread counts.
macro_rules! string_key_enum {
    ($ty:ident, default = $def:ident, $($variant:ident => $key:literal),+ $(,)?) => {
        impl $ty {
            fn key(self) -> &'static str {
                match self {
                    $($ty::$variant => $key,)+
                }
            }
            fn from_key(s: &str) -> $ty {
                match s {
                    $($key => $ty::$variant,)+
                    _ => $ty::$def,
                }
            }
        }
    };
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Enum)]
pub enum PodcastPlacement {
    /// 书桌待听 / 正在听
    Desk,
    /// 报刊栏 (rolling 14-day window, no unread badges)
    Newsstand,
    /// 已留档 (kept in the study permanently)
    Archive,
}

string_key_enum!(PodcastPlacement, default = Newsstand,
    Desk => "desk",
    Newsstand => "newsstand",
    Archive => "archive",
);

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Enum)]
pub enum PodcastSourceKind {
    Rss,
    SingleImport,
    LocalAudio,
    Studio,
}

string_key_enum!(PodcastSourceKind, default = Rss,
    Rss => "rss",
    SingleImport => "single",
    LocalAudio => "local",
    Studio => "studio",
);

/// Progressive fidelity levels (L0 audio-only -> L1 live transcript -> L2 structured magazine -> L3 cross-lingual).
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Enum)]
pub enum PodcastFidelity {
    L0AudioOnly,
    L1LiveTranscript,
    L2Magazine,
    L3CrossLingual,
}

string_key_enum!(PodcastFidelity, default = L0AudioOnly,
    L0AudioOnly => "L0",
    L1LiveTranscript => "L1",
    L2Magazine => "L2",
    L3CrossLingual => "L3",
);

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Enum)]
pub enum PodcastEdition {
    Full,
    Highlights,
}

string_key_enum!(PodcastEdition, default = Full,
    Full => "full",
    Highlights => "highlights",
);

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Enum)]
pub enum PodcastTrack {
    Original,
    Dub,
    Coach,
}

string_key_enum!(PodcastTrack, default = Original,
    Original => "orig",
    Dub => "dub",
    Coach => "coach",
);

/// A subscribed external podcast channel (RSS feed).
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastChannel {
    pub id: String,
    pub feed_url: String,
    pub title: String,
    pub author: String,
    pub summary: String,
    pub language: String,
    pub artwork_url: Option<String>,
    pub added_at: i64,
    pub refreshed_at: i64,
}

/// One Audio-Magazine issue / episode (external RSS, single import, local audio, or Private Studio).
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastIssue {
    pub id: String,
    pub channel_id: Option<String>,
    pub show_title: String,
    pub episode_number: Option<String>,
    pub title: String,
    pub summary: String,
    pub shownotes: String,
    pub source: PodcastSourceKind,
    pub studio_kind: Option<StudioKind>,
    pub placement: PodcastPlacement,
    pub fidelity: PodcastFidelity,
    pub edition: PodcastEdition,
    pub track: PodcastTrack,
    pub language: String,
    pub audio_url: Option<String>,
    pub local_audio_path: Option<String>,
    pub artwork_url: Option<String>,
    pub duration_sec: u32,
    pub highlight_sec: u32,
    pub position_sec: f64,
    pub published_at: i64,
    pub added_at: i64,
    pub last_played_at: Option<i64>,
    pub anchor_count: u32,
    pub chapters: Vec<PodcastChapter>,
    pub people: Vec<PodcastPerson>,
    pub book_ids: Vec<String>,
    /// Best `<podcast:transcript>` URL advertised by the RSS feed (if any), enabling on-demand
    /// subtitle fetch when opening any back-catalog episode.
    #[uniffi(default = None)]
    pub transcript_url: Option<String>,
    #[uniffi(default = None)]
    pub transcript_mime: Option<String>,
}

/// A saved highlight / audio micro-clip ("原声摘" / "记这句 H").
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastClip {
    pub id: String,
    pub issue_id: String,
    pub issue_title: String,
    pub show_title: String,
    pub t0: f64,
    pub t1: f64,
    pub speaker: Option<String>,
    pub quote_text: String,
    pub thought: Option<String>,
    pub audio_rel_path: Option<String>,
    pub created_at: i64,
}

/// A cut-in voice/text Q&A side note ("插话") recorded while listening.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastInterrupt {
    pub id: String,
    pub issue_id: String,
    pub at_sec: f64,
    pub question: String,
    pub answer: String,
    pub created_at: i64,
}

/// Cross-reference from a book on the shelf to podcast episodes that discussed or anchored it.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct BookPodcastMention {
    pub issue_id: String,
    pub issue_title: String,
    pub show_title: String,
    pub snippet: String,
    pub at_sec: f64,
    pub studio_kind: Option<StudioKind>,
}

/// Preview of what unsubscribing from a podcast channel will remove vs. preserve.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastUnsubscribeImpact {
    pub total_episodes: u32,
    pub kept_saved_episodes: u32,
    pub removable_episodes: u32,
    pub preserved_clips: u32,
}

/// Receipt returned by `podcast_unsubscribe_channel` so the action can be atomically undone.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastUnsubscribeReceipt {
    pub channel_id: String,
    pub channel_title: String,
    pub removed_issue_ids: Vec<String>,
    pub kept_episode_count: u32,
    pub preserved_clip_count: u32,
}

/// Payload persisted on disk per issue for full transcript sentences.
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
struct IssueTranscriptFile {
    sentences: Vec<MagazineSentence>,
    highlight_ids: Vec<String>,
}

fn stable_id(prefix: &str, seed: &str) -> String {
    let hash = blake3::hash(format!("{prefix}:{seed}").as_bytes());
    let hex = hash.to_hex();
    format!("{prefix}_{}", &hex[..16])
}

fn fresh_id(prefix: &str) -> String {
    let n = getrandom::u64().unwrap_or_else(|_| now_ms() as u64 ^ (std::process::id() as u64) << 32);
    format!("{prefix}_{n:016x}")
}

fn str_field(f: &BTreeMap<String, Value>, k: &str) -> String {
    f.get(k).and_then(Value::as_str).unwrap_or("").to_string()
}

fn opt_str(f: &BTreeMap<String, Value>, k: &str) -> Option<String> {
    f.get(k).and_then(Value::as_str).filter(|s| !s.is_empty()).map(str::to_string)
}

fn i64_field(f: &BTreeMap<String, Value>, k: &str) -> i64 {
    f.get(k).and_then(Value::as_i64).unwrap_or(0)
}

fn f64_field(f: &BTreeMap<String, Value>, k: &str) -> f64 {
    f.get(k).and_then(Value::as_f64).unwrap_or(0.0)
}

fn u32_field(f: &BTreeMap<String, Value>, k: &str) -> u32 {
    f.get(k).and_then(Value::as_u64).unwrap_or(0) as u32
}

impl YuyueCore {
    pub(crate) fn podcast_hub_dir(&self) -> PathBuf {
        self.books_dir.parent().unwrap_or(&self.books_dir).join("podcast_hub")
    }

    fn cached_audio_issue_ids(&self) -> HashSet<String> {
        let mut out = HashSet::new();
        let cache_dir = self.podcast_hub_dir().join("cache");
        let Ok(rd) = std::fs::read_dir(cache_dir) else { return out };
        for entry in rd.flatten() {
            let path = entry.path();
            if !path.is_file() {
                continue;
            }
            if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                if !stem.is_empty() {
                    out.insert(stem.to_string());
                }
            }
        }
        out
    }

    fn is_saved_channel_issue(issue: &PodcastIssue, cached_ids: &HashSet<String>) -> bool {
        issue.placement == PodcastPlacement::Archive
            || issue.position_sec > 0.0
            || issue.local_audio_path.as_deref().is_some_and(|p| !p.trim().is_empty())
            || cached_ids.contains(&issue.id)
    }

    fn count_channel_clips(&self, channel_id: &str) -> Result<u32> {
        let store = self.read_store()?;
        let mut channel_issue_ids = HashSet::new();
        for (entity, f) in store.entities("pod_issue/")? {
            if let Some(id) = entity.strip_prefix("pod_issue/") {
                if opt_str(&f, "channelId").as_deref() == Some(channel_id) {
                    channel_issue_ids.insert(id.to_string());
                }
            }
        }
        let mut count = 0u32;
        for (_, f) in store.entities("pod_clip/")? {
            if f.get("deleted") == Some(&json!(true)) {
                continue;
            }
            if channel_issue_ids.contains(&str_field(&f, "issueId")) {
                count = count.saturating_add(1);
            }
        }
        Ok(count)
    }

    fn issue_transcript_path(&self, issue_id: &str) -> Option<PathBuf> {
        (!issue_id.is_empty()
            && issue_id.len() <= 128
            && issue_id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-')))
            .then(|| self.podcast_hub_dir().join("issues").join(format!("{issue_id}.json")))
    }

    fn save_transcript_file(&self, issue_id: &str, file: &IssueTranscriptFile) -> Result<()> {
        let path = self.issue_transcript_path(issue_id).ok_or_else(|| CoreError::Invalid {
            detail: crate::i18n::tr("播客单集编号格式有误", "Invalid podcast issue id"),
        })?;
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let seq = TRANSCRIPT_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp = path.with_extension(format!("json.{}.{seq}", std::process::id()));
        std::fs::write(&tmp, serde_json::to_string(file)?)?;
        std::fs::rename(&tmp, &path)?;
        Ok(())
    }

    fn load_transcript_file(&self, issue_id: &str) -> IssueTranscriptFile {
        let Some(path) = self.issue_transcript_path(issue_id) else { return IssueTranscriptFile::default() };
        std::fs::read_to_string(path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    fn issue_from(id: &str, f: &BTreeMap<String, Value>) -> Option<PodcastIssue> {
        if f.get("deleted") == Some(&json!(true)) {
            return None;
        }
        let title = opt_str(f, "title")?;
        let chapters: Vec<PodcastChapter> = f
            .get("chapters")
            .cloned()
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default();
        let people: Vec<PodcastPerson> = f
            .get("people")
            .cloned()
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default();
        let book_ids: Vec<String> = f
            .get("bookIds")
            .cloned()
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default();
        let studio_kind = opt_str(f, "studioKind").map(|k| StudioKind::from_key(&k));
        Some(PodcastIssue {
            id: id.to_string(),
            channel_id: opt_str(f, "channelId"),
            show_title: str_field(f, "showTitle"),
            episode_number: opt_str(f, "episodeNumber"),
            title,
            summary: str_field(f, "summary"),
            shownotes: str_field(f, "shownotes"),
            source: PodcastSourceKind::from_key(&str_field(f, "source")),
            studio_kind,
            placement: PodcastPlacement::from_key(&str_field(f, "placement")),
            fidelity: PodcastFidelity::from_key(&str_field(f, "fidelity")),
            edition: PodcastEdition::from_key(&str_field(f, "edition")),
            track: PodcastTrack::from_key(&str_field(f, "track")),
            language: opt_str(f, "language").unwrap_or_else(|| "zh-Hans".to_string()),
            audio_url: opt_str(f, "audioUrl"),
            local_audio_path: opt_str(f, "localAudioPath"),
            artwork_url: opt_str(f, "artworkUrl"),
            duration_sec: u32_field(f, "durationSec"),
            highlight_sec: u32_field(f, "highlightSec"),
            position_sec: f64_field(f, "positionSec"),
            published_at: i64_field(f, "publishedAt"),
            added_at: i64_field(f, "addedAt"),
            last_played_at: f.get("lastPlayedAt").and_then(Value::as_i64),
            anchor_count: u32_field(f, "anchorCount"),
            chapters,
            people,
            book_ids,
            transcript_url: opt_str(f, "transcriptUrl"),
            transcript_mime: opt_str(f, "transcriptMime"),
        })
    }
}

fn pick_best_transcript_link(links: &[PodcastTranscriptLink]) -> Option<&PodcastTranscriptLink> {
    links.iter().min_by_key(|l| {
        let m = l.mime_type.to_ascii_lowercase();
        let u = l.url.to_ascii_lowercase();
        if m.contains("json") || u.ends_with(".json") {
            0u8
        } else if m.contains("vtt") || u.ends_with(".vtt") {
            1
        } else if m.contains("srt") || m.contains("subrip") || u.ends_with(".srt") {
            2
        } else if m.contains("lrc") || u.ends_with(".lrc") {
            3
        } else {
            4
        }
    })
}

#[uniffi::export]
impl YuyueCore {
    /// Directory where extracted audio micro-clips (`clips/`) and cached audio live.
    pub fn podcast_clips_dir(&self) -> String {
        let dir = self.podcast_hub_dir().join("clips");
        let _ = std::fs::create_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    /// Lists all subscribed external podcast channels.
    pub fn podcast_channels(&self) -> Result<Vec<PodcastChannel>> {
        let mut out = Vec::new();
        let entities = self.read_store()?.entities("pod_channel/")?;
        for (entity, f) in entities {
            if f.get("deleted") == Some(&json!(true)) {
                continue;
            }
            let Some(id) = entity.strip_prefix("pod_channel/") else { continue };
            out.push(PodcastChannel {
                id: id.to_string(),
                feed_url: str_field(&f, "feedUrl"),
                title: str_field(&f, "title"),
                author: str_field(&f, "author"),
                summary: str_field(&f, "summary"),
                language: opt_str(&f, "language").unwrap_or_else(|| "zh-Hans".to_string()),
                artwork_url: opt_str(&f, "artworkUrl"),
                added_at: i64_field(&f, "addedAt"),
                refreshed_at: i64_field(&f, "refreshedAt"),
            });
        }
        out.sort_by_key(|c| std::cmp::Reverse(c.added_at));
        Ok(out)
    }

    /// Subscribes to (or refreshes) a parsed RSS feed, pulling up to 20 episodes per batch
    /// without dropping older back-catalog episodes at a 14-day cutoff (and without unread badges).
    pub fn podcast_upsert_channel_from_feed(
        &self,
        feed_url: String,
        feed: ParsedPodcastFeed,
        put_latest_on_desk: bool,
    ) -> Result<PodcastChannel> {
        let now = now_ms();
        let ch_id = stable_id("ch", feed_url.trim());
        let entity = format!("pod_channel/{ch_id}");
        let mut store = lock(&self.store);
        let existing_added = store
            .get(&entity, "addedAt")?
            .and_then(|v| v.as_i64())
            .unwrap_or(now);
        let channel_was_deleted = store.get(&entity, "deleted")? == Some(json!(true));

        let mut pending: Vec<(String, &'static str, Value)> = Vec::with_capacity(9 + feed.episodes.len().min(20) * 24);
        for &(field, ref val) in &[
            ("feedUrl", json!(feed_url.trim())),
            ("title", json!(feed.title)),
            ("author", json!(feed.author)),
            ("summary", json!(feed.summary)),
            ("language", json!(feed.language)),
            ("artworkUrl", json!(feed.artwork_url)),
            ("addedAt", json!(existing_added)),
            ("refreshedAt", json!(now)),
            ("deleted", json!(false)),
        ] {
            pending.push((entity.clone(), field, val.clone()));
        }

        for (idx, ep) in feed.episodes.iter().take(20).enumerate() {
            let issue_id = stable_id("iss", &format!("{ch_id}:{}", ep.guid));
            let iss_entity = format!("pod_issue/{issue_id}");
            let best_tx = pick_best_transcript_link(&ep.transcripts);
            let already_exists = store.get(&iss_entity, "title")?.is_some();
            if already_exists {
                if channel_was_deleted && store.get(&iss_entity, "deleted")? == Some(json!(true)) {
                    pending.push((iss_entity.clone(), "deleted", json!(false)));
                    if idx == 0 && put_latest_on_desk {
                        pending.push((iss_entity.clone(), "placement", json!(PodcastPlacement::Desk.key())));
                    }
                }
                if let Some(tx) = best_tx {
                    let has_tx = store
                        .get(&iss_entity, "transcriptUrl")?
                        .and_then(|v| v.as_str().map(|s| !s.is_empty()))
                        .unwrap_or(false);
                    if !has_tx {
                        pending.push((iss_entity.clone(), "transcriptUrl", json!(tx.url)));
                        pending.push((iss_entity, "transcriptMime", json!(tx.mime_type)));
                    }
                }
                continue;
            }
            let pub_ms = if ep.published_at > 0 { ep.published_at } else { now - idx as i64 };
            let placement = if idx == 0 && put_latest_on_desk {
                PodcastPlacement::Desk
            } else {
                PodcastPlacement::Newsstand
            };
            let highlight_sec = if ep.duration_sec >= 1800 { 900 } else { ep.duration_sec / 3 };
            for &(field, ref val) in &[
                ("channelId", json!(ch_id)),
                ("showTitle", json!(feed.title)),
                ("episodeNumber", json!(ep.episode_number)),
                ("title", json!(ep.title)),
                ("summary", json!(ep.summary)),
                ("shownotes", json!(ep.shownotes)),
                ("source", json!(PodcastSourceKind::Rss.key())),
                ("placement", json!(placement.key())),
                ("fidelity", json!(PodcastFidelity::L0AudioOnly.key())),
                ("edition", json!(PodcastEdition::Full.key())),
                ("track", json!(PodcastTrack::Original.key())),
                ("language", json!(feed.language)),
                ("audioUrl", json!(ep.audio_url)),
                ("artworkUrl", json!(ep.artwork_url)),
                ("durationSec", json!(ep.duration_sec)),
                ("highlightSec", json!(highlight_sec)),
                ("positionSec", json!(0.0)),
                ("publishedAt", json!(pub_ms)),
                ("addedAt", json!(now)),
                ("chapters", json!(ep.chapters)),
                ("people", json!(ep.people)),
                ("transcriptUrl", json!(best_tx.map(|t| t.url.as_str()))),
                ("transcriptMime", json!(best_tx.map(|t| t.mime_type.as_str()))),
                ("deleted", json!(false)),
            ] {
                pending.push((iss_entity.clone(), field, val.clone()));
            }
        }
        let writes: Vec<(&str, &str, Value)> = pending.iter().map(|(e, f, v)| (e.as_str(), *f, v.clone())).collect();
        store.set_many(&writes)?;
        drop(store);

        Ok(PodcastChannel {
            id: ch_id,
            feed_url: feed_url.trim().to_string(),
            title: feed.title,
            author: feed.author,
            summary: feed.summary,
            language: feed.language,
            artwork_url: feed.artwork_url,
            added_at: existing_added,
            refreshed_at: now,
        })
    }

    /// Imports a single external episode or local audio file straight onto the Desk ("单集直达书桌").
    #[allow(clippy::too_many_arguments)]
    pub fn podcast_import_single_issue(
        &self,
        title: String,
        show_title: String,
        summary: String,
        shownotes: String,
        audio_url: Option<String>,
        local_audio_path: Option<String>,
        artwork_url: Option<String>,
        duration_sec: u32,
        language: String,
        source: PodcastSourceKind,
    ) -> Result<PodcastIssue> {
        let now = now_ms();
        let seed = audio_url
            .as_deref()
            .or(local_audio_path.as_deref())
            .unwrap_or(&title);
        let id = stable_id("iss", &format!("{seed}:{title}"));
        let entity = format!("pod_issue/{id}");
        let chapters = crate::podcast_hub::parse::extract_chapters_from_shownotes(&shownotes);
        let highlight_sec = if duration_sec >= 1800 { 900 } else { duration_sec / 3 };
        lock(&self.store).set_fields(
            &entity,
            &[
                ("showTitle", json!(show_title)),
                ("title", json!(title)),
                ("summary", json!(summary)),
                ("shownotes", json!(shownotes)),
                ("source", json!(source.key())),
                ("placement", json!(PodcastPlacement::Desk.key())),
                ("fidelity", json!(PodcastFidelity::L0AudioOnly.key())),
                ("edition", json!(PodcastEdition::Full.key())),
                ("track", json!(PodcastTrack::Original.key())),
                ("language", json!(if language.trim().is_empty() { "auto".to_string() } else { language })),
                ("audioUrl", json!(audio_url)),
                ("localAudioPath", json!(local_audio_path)),
                ("artworkUrl", json!(artwork_url)),
                ("durationSec", json!(duration_sec)),
                ("highlightSec", json!(highlight_sec)),
                ("positionSec", json!(0.0)),
                ("publishedAt", json!(now)),
                ("addedAt", json!(now)),
                ("chapters", json!(chapters)),
                ("deleted", json!(false)),
            ],
        )?;
        self.podcast_issue(id)
    }

    /// Saves a generated Private Studio episode straight onto the Desk with its full structured
    /// magazine transcript and verified book anchors.
    pub fn podcast_save_studio_issue(
        &self,
        kind: StudioKind,
        draft: ParsedStudioDraft,
        book_ids: Vec<String>,
        language: String,
    ) -> Result<PodcastIssue> {
        let now = now_ms();
        let id = fresh_id("st");
        let duration_sec = draft.sentences.last().map(|s| s.t1.ceil() as u32).unwrap_or(300).max(60);
        let entity = format!("pod_issue/{id}");
        let fidelity = if kind == StudioKind::VocabRadio {
            PodcastFidelity::L3CrossLingual
        } else {
            PodcastFidelity::L2Magazine
        };
        let track = if kind == StudioKind::VocabRadio {
            PodcastTrack::Coach
        } else {
            PodcastTrack::Original
        };
        lock(&self.store).set_fields(
            &entity,
            &[
                ("showTitle", json!(kind.label())),
                ("title", json!(draft.title)),
                ("summary", json!(draft.summary)),
                ("shownotes", json!(draft.subtitle)),
                ("source", json!(PodcastSourceKind::Studio.key())),
                ("studioKind", json!(kind.key())),
                ("placement", json!(PodcastPlacement::Desk.key())),
                ("fidelity", json!(fidelity.key())),
                ("edition", json!(PodcastEdition::Full.key())),
                ("track", json!(track.key())),
                ("language", json!(language)),
                ("durationSec", json!(duration_sec)),
                ("highlightSec", json!((duration_sec / 2).max(60))),
                ("positionSec", json!(0.0)),
                ("publishedAt", json!(now)),
                ("addedAt", json!(now)),
                ("anchorCount", json!(draft.anchor_count)),
                ("chapters", json!(draft.chapters)),
                ("bookIds", json!(book_ids)),
                ("deleted", json!(false)),
            ],
        )?;
        self.save_transcript_file(
            &id,
            &IssueTranscriptFile { sentences: draft.sentences, highlight_ids: Vec::new() },
        )?;
        self.podcast_issue(id)
    }

    /// Lists issues in a given placement (`Desk` / `Newsstand` / `Archive`), or all issues when
    /// `placement` is `None`.
    pub fn podcast_issues(&self, placement: Option<PodcastPlacement>) -> Result<Vec<PodcastIssue>> {
        let mut out = Vec::new();
        let entities = self.read_store()?.entities("pod_issue/")?;
        for (entity, f) in entities {
            let Some(id) = entity.strip_prefix("pod_issue/") else { continue };
            let Some(issue) = Self::issue_from(id, &f) else { continue };
            if let Some(want) = placement {
                if issue.placement != want {
                    continue;
                }
            }
            out.push(issue);
        }
        out.sort_by_key(|i| {
            std::cmp::Reverse((
                i.last_played_at.unwrap_or(0),
                if i.published_at > 0 { i.published_at } else { i.added_at },
                i.added_at,
            ))
        });
        Ok(out)
    }

    pub fn podcast_issue(&self, issue_id: String) -> Result<PodcastIssue> {
        let f = self.read_store()?.fields(&format!("pod_issue/{issue_id}"))?;
        Self::issue_from(&issue_id, &f).ok_or_else(|| CoreError::not_found("podcast issue"))
    }

    pub fn podcast_set_placement(&self, issue_id: String, placement: PodcastPlacement) -> Result<()> {
        lock(&self.store).set(&format!("pod_issue/{issue_id}"), "placement", json!(placement.key()))
    }

    pub fn podcast_delete_issue(&self, issue_id: String) -> Result<()> {
        lock(&self.store).set(&format!("pod_issue/{issue_id}"), "deleted", json!(true))
    }

    /// Computes how many episodes and saved audio clips are affected if the user unsubscribes
    /// from `channel_id`, powering the confirmation dialog before removing the subscription.
    pub fn podcast_unsubscribe_impact(&self, channel_id: String) -> Result<PodcastUnsubscribeImpact> {
        let ch_fields = self.read_store()?.fields(&format!("pod_channel/{channel_id}"))?;
        if ch_fields.is_empty() || ch_fields.get("deleted") == Some(&json!(true)) {
            return Err(CoreError::not_found("podcast channel"));
        }
        let cached_ids = self.cached_audio_issue_ids();
        let issues: Vec<PodcastIssue> = self
            .podcast_issues(None)?
            .into_iter()
            .filter(|i| i.channel_id.as_deref() == Some(channel_id.as_str()))
            .collect();
        let kept_saved_episodes = issues
            .iter()
            .filter(|i| Self::is_saved_channel_issue(i, &cached_ids))
            .count() as u32;
        let total_episodes = issues.len() as u32;
        let removable_episodes = total_episodes.saturating_sub(kept_saved_episodes);
        let preserved_clips = self.count_channel_clips(&channel_id)?;
        Ok(PodcastUnsubscribeImpact {
            total_episodes,
            kept_saved_episodes,
            removable_episodes,
            preserved_clips,
        })
    }

    /// Unsubscribes from `channel_id`, removing unplayed/unsaved episodes (or all channel episodes
    /// when `keep_saved` is `false`) while always preserving saved audio clips ("原声书摘").
    /// Returns a receipt with the exact tombstoned issue IDs so Undo (`podcast_restore_channel`)
    /// restores cleanly without reviving previously user-deleted episodes.
    pub fn podcast_unsubscribe_channel(
        &self,
        channel_id: String,
        keep_saved: bool,
    ) -> Result<PodcastUnsubscribeReceipt> {
        let ch_entity = format!("pod_channel/{channel_id}");
        let ch_fields = self.read_store()?.fields(&ch_entity)?;
        if ch_fields.is_empty() || ch_fields.get("deleted") == Some(&json!(true)) {
            return Err(CoreError::not_found("podcast channel"));
        }
        let channel_title = str_field(&ch_fields, "title");
        let cached_ids = self.cached_audio_issue_ids();
        let preserved_clip_count = self.count_channel_clips(&channel_id)?;
        let issues: Vec<PodcastIssue> = self
            .podcast_issues(None)?
            .into_iter()
            .filter(|i| i.channel_id.as_deref() == Some(channel_id.as_str()))
            .collect();

        let mut removed_issue_ids = Vec::new();
        let mut kept_episode_count = 0u32;
        let mut pending: Vec<(String, &'static str, Value)> = Vec::with_capacity(1 + issues.len());
        pending.push((ch_entity, "deleted", json!(true)));
        for issue in issues {
            if keep_saved && Self::is_saved_channel_issue(&issue, &cached_ids) {
                kept_episode_count = kept_episode_count.saturating_add(1);
            } else {
                pending.push((format!("pod_issue/{}", issue.id), "deleted", json!(true)));
                removed_issue_ids.push(issue.id);
            }
        }
        let writes: Vec<(&str, &str, Value)> =
            pending.iter().map(|(e, f, v)| (e.as_str(), *f, v.clone())).collect();
        lock(&self.store).set_many(&writes)?;

        Ok(PodcastUnsubscribeReceipt {
            channel_id,
            channel_title,
            removed_issue_ids,
            kept_episode_count,
            preserved_clip_count,
        })
    }

    /// Atomically restores a previously unsubscribed channel and the exact issues removed with it.
    pub fn podcast_restore_channel(&self, channel_id: String, issue_ids: Vec<String>) -> Result<()> {
        let mut pending: Vec<(String, &'static str, Value)> = Vec::with_capacity(1 + issue_ids.len());
        pending.push((format!("pod_channel/{channel_id}"), "deleted", json!(false)));
        for id in issue_ids {
            pending.push((format!("pod_issue/{id}"), "deleted", json!(false)));
        }
        let writes: Vec<(&str, &str, Value)> =
            pending.iter().map(|(e, f, v)| (e.as_str(), *f, v.clone())).collect();
        lock(&self.store).set_many(&writes)
    }

    pub fn podcast_save_playback(
        &self,
        issue_id: String,
        position_sec: f64,
        duration_sec: Option<u32>,
    ) -> Result<()> {
        let now = now_ms();
        let mut fields = vec![
            ("positionSec", json!(position_sec.max(0.0))),
            ("lastPlayedAt", json!(now)),
        ];
        if let Some(d) = duration_sec.filter(|&d| d > 0) {
            fields.push(("durationSec", json!(d)));
        }
        lock(&self.store).set_fields(&format!("pod_issue/{issue_id}"), &fields)
    }

    pub fn podcast_set_view_mode(
        &self,
        issue_id: String,
        edition: PodcastEdition,
        track: PodcastTrack,
    ) -> Result<()> {
        lock(&self.store).set_fields(
            &format!("pod_issue/{issue_id}"),
            &[("edition", json!(edition.key())), ("track", json!(track.key()))],
        )
    }

    /// Replaces/updates an issue's magazine transcript sentences and fidelity level.
    pub fn podcast_set_transcript(
        &self,
        issue_id: String,
        sentences: Vec<MagazineSentence>,
        fidelity: PodcastFidelity,
    ) -> Result<()> {
        let _io_guard = TRANSCRIPT_IO_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        self.podcast_set_transcript_locked(&issue_id, sentences, fidelity)
    }

    fn podcast_set_transcript_locked(
        &self,
        issue_id: &str,
        mut sentences: Vec<MagazineSentence>,
        fidelity: PodcastFidelity,
    ) -> Result<()> {
        crate::podcast_hub::adfold::mark_skippable_sentences(&mut sentences);
        let has_trans = sentences.iter().any(|s| s.text_trans.is_some());
        let effective_fidelity = if has_trans { PodcastFidelity::L3CrossLingual } else { fidelity };
        let anchor_count = sentences.iter().filter(|s| s.book_id.is_some()).count() as u32;

        // Default highlight edition picks the most substantial non-skipped sentences (~30%) in a single pass.
        let mut highlight_ids: Vec<String> = Vec::new();
        let mut highlight_sec_sum = 0.0f64;
        for s in sentences
            .iter()
            .filter(|s| s.skip_reason.is_none() && s.text_orig.chars().count() >= 28)
            .step_by(3)
        {
            highlight_ids.push(s.id.clone());
            highlight_sec_sum += (s.t1 - s.t0).max(0.0);
        }
        let highlight_sec: u32 = highlight_sec_sum.round() as u32;

        self.save_transcript_file(issue_id, &IssueTranscriptFile { sentences, highlight_ids })?;
        lock(&self.store).set_fields(
            &format!("pod_issue/{issue_id}"),
            &[
                ("fidelity", json!(effective_fidelity.key())),
                ("anchorCount", json!(anchor_count)),
                ("highlightSec", json!(highlight_sec)),
            ],
        )
    }

    /// Incrementally merges a newly transcribed `[range_start_sec, range_end_sec)` slice into an
    /// issue's transcript so users see first-screen subtitles in seconds and can jump ahead
    /// (focus-first) while remaining slices finish in the background.
    ///
    /// Preserves existing sentences outside `[range_start_sec, range_end_sec)` AND keeps their
    /// sentence IDs stable (so step-mode playback, popovers, and highlights never jump when
    /// earlier chunks backfill), retains translations / coach notes on overlapping sentences,
    /// updates the issue's language when `detected_language` is supplied for an auto/untagged
    /// issue, and returns the merged chronological sentence list.
    pub fn podcast_merge_transcript_chunk(
        &self,
        issue_id: String,
        range_start_sec: f64,
        range_end_sec: f64,
        chunk_sentences: Vec<MagazineSentence>,
        detected_language: Option<String>,
        fidelity: PodcastFidelity,
    ) -> Result<Vec<MagazineSentence>> {
        let _io_guard = TRANSCRIPT_IO_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let existing = self.load_transcript_file(&issue_id).sentences;
        let lo = range_start_sec.min(range_end_sec);
        let hi = range_start_sec.max(range_end_sec);

        let mut old_in_range: Vec<MagazineSentence> = Vec::new();
        let mut merged: Vec<MagazineSentence> = Vec::with_capacity(existing.len() + chunk_sentences.len());
        let mut used_ids: HashSet<String> = HashSet::with_capacity(existing.len() + chunk_sentences.len());
        for s in existing {
            let mid = (s.t0 + s.t1) * 0.5;
            if mid >= lo && mid < hi {
                old_in_range.push(s);
            } else {
                used_ids.insert(s.id.clone());
                merged.push(s);
            }
        }

        for mut s in chunk_sentences {
            let mut inherited_id: Option<String> = None;
            if let Some(prev) = old_in_range.iter().find(|o| {
                o.text_orig == s.text_orig || ((o.t0 - s.t0).abs() < 0.8 && (o.t1 - s.t1).abs() < 0.8)
            }) {
                if !used_ids.contains(&prev.id) {
                    inherited_id = Some(prev.id.clone());
                }
                if s.text_trans.is_none() {
                    s.text_trans = prev.text_trans.clone();
                }
                if s.coach_note.is_none() {
                    s.coach_note = prev.coach_note.clone();
                }
                if s.book_id.is_none() {
                    s.book_id = prev.book_id.clone();
                    s.book_title = prev.book_title.clone();
                    s.book_section = prev.book_section;
                    s.book_sentence = prev.book_sentence;
                    s.book_quote = prev.book_quote.clone();
                }
            }
            if let Some(id) = inherited_id {
                s.id = id;
            } else {
                let t0_ms = (s.t0.max(0.0) * 1000.0).round() as u64;
                let mut candidate = format!("tr-{t0_ms}");
                if used_ids.contains(&candidate) {
                    let mut suffix = 1u32;
                    loop {
                        let next = format!("tr-{t0_ms}-{suffix}");
                        if !used_ids.contains(&next) {
                            candidate = next;
                            break;
                        }
                        suffix += 1;
                    }
                }
                s.id = candidate;
            }
            used_ids.insert(s.id.clone());
            merged.push(s);
        }

        merged.sort_by(|a, b| a.t0.total_cmp(&b.t0).then_with(|| a.t1.total_cmp(&b.t1)));

        self.podcast_set_transcript_locked(&issue_id, merged, fidelity)?;

        if let Some(det) = detected_language.map(|s| s.trim().to_ascii_lowercase()).filter(|s| !s.is_empty() && s != "auto") {
            let ent = format!("pod_issue/{issue_id}");
            let cur_lang = lock(&self.store)
                .get(&ent, "language")
                .ok()
                .flatten()
                .and_then(|v| v.as_str().map(str::to_string))
                .unwrap_or_default();
            let cur_primary = cur_lang.trim().split(['-', '_']).next().unwrap_or("").to_ascii_lowercase();
            if cur_primary.is_empty() || cur_primary == "auto" {
                let _ = lock(&self.store).set(&ent, "language", json!(det));
            }
        }

        Ok(self.podcast_transcript(issue_id))
    }

    /// Imports raw subtitle bytes (SRT / WebVTT / LRC / Enhanced LRC / JSON, auto-detecting
    /// UTF-8 / UTF-16 / GBK encoding) and attaches the parsed transcript (with word-level timings)
    /// to `issue_id`. Returns the number of imported lines.
    pub fn podcast_import_subtitle_bytes(
        &self,
        issue_id: String,
        bytes: Vec<u8>,
        file_name_or_mime: String,
    ) -> Result<u32> {
        let issue = self.podcast_issue(issue_id.clone())?;
        let sentences = parse_podcast_subtitle_bytes(bytes, file_name_or_mime);
        if sentences.is_empty() {
            return Err(CoreError::bad_book(crate::i18n::tr(
                "字幕文件中未识别到有效时间轴，请确认文件为 SRT、VTT 或 LRC 格式",
                "No valid timed subtitles were found. Check that the file is SRT, VTT, or LRC.",
            )));
        }
        let count = sentences.len() as u32;
        let inferred_dur = sentences.last().map(|s| s.t1.ceil() as u32).unwrap_or(0);
        self.podcast_set_transcript(issue_id.clone(), sentences, PodcastFidelity::L2Magazine)?;
        if issue.duration_sec == 0 && inferred_dur > 0 {
            let _ = lock(&self.store).set(
                &format!("pod_issue/{issue_id}"),
                "durationSec",
                json!(inferred_dur),
            );
        }
        Ok(count)
    }

    pub fn podcast_transcript(&self, issue_id: String) -> Vec<MagazineSentence> {
        let mut sents = self.load_transcript_file(&issue_id).sentences;
        for s in &mut sents {
            if s.words.is_empty()
                && s.skip_reason.is_none()
                && s.t1 > s.t0
                && !s.text_orig.trim().is_empty()
            {
                s.words = estimate_subtitle_words(s.text_orig.clone(), s.t0, s.t1);
            }
        }
        sents
    }

    pub fn podcast_highlight_sentence_ids(&self, issue_id: String) -> Vec<String> {
        self.load_transcript_file(&issue_id).highlight_ids
    }

    /// Exports an episode's transcript as standard or word-timed Enhanced `.lrc` text.
    pub fn podcast_export_lrc(
        &self,
        issue_id: String,
        include_speaker: bool,
        include_translation: bool,
        enhanced: bool,
    ) -> Result<String> {
        let issue = self.podcast_issue(issue_id.clone())?;
        let sentences = self.podcast_transcript(issue_id);
        if sentences.is_empty() {
            return Err(CoreError::not_found("transcript"));
        }
        let lines: Vec<crate::lrc::LrcLine> = sentences
            .into_iter()
            .filter(|s| s.skip_reason.is_none() && !s.text_orig.trim().is_empty())
            .map(|s| {
                let start_ms = (s.t0.max(0.0) * 1000.0).round() as u64;
                let end_ms = (s.t1.max(s.t0).max(0.0) * 1000.0).round() as u64;
                let speaker_prefix = if include_speaker {
                    s.speaker
                        .as_deref()
                        .map(str::trim)
                        .filter(|sp| !sp.is_empty())
                        .map(|sp| format!("{sp}: "))
                } else {
                    None
                };
                let text = match &speaker_prefix {
                    Some(pref) => format!("{pref}{}", s.text_orig.trim()),
                    None => s.text_orig.trim().to_string(),
                };
                let translation = if include_translation {
                    s.text_trans.as_deref().map(str::trim).filter(|t| !t.is_empty()).map(str::to_string)
                } else {
                    None
                };
                let words = if enhanced && !s.words.is_empty() {
                    let utf16: Vec<u16> = s.text_orig.encode_utf16().collect();
                    let mut out = Vec::with_capacity(s.words.len() + usize::from(speaker_prefix.is_some()));
                    if let Some(pref) = speaker_prefix {
                        out.push(crate::lrc::LrcWord { text: pref.trim().to_string(), start_ms });
                    }
                    for w in s.words {
                        let a = (w.start_u16 as usize).min(utf16.len());
                        let b = (w.end_u16 as usize).min(utf16.len());
                        if b > a {
                            let piece = String::from_utf16_lossy(&utf16[a..b]).trim().to_string();
                            if !piece.is_empty() {
                                out.push(crate::lrc::LrcWord {
                                    text: piece,
                                    start_ms: (w.t0.max(0.0) * 1000.0).round() as u64,
                                });
                            }
                        }
                    }
                    out
                } else {
                    Vec::new()
                };
                crate::lrc::LrcLine { start_ms, end_ms, text, translation, words }
            })
            .collect();
        if lines.is_empty() {
            return Err(CoreError::not_found("transcript"));
        }
        let meta = crate::lrc::LrcMeta {
            title: Some(issue.title),
            artist: (!issue.show_title.trim().is_empty()).then_some(issue.show_title),
            album: None,
        };
        Ok(crate::lrc::format_lrc(lines, meta, enhanced))
    }

    /// Saves a highlight / audio micro-clip ("记这句 H" / "原声摘").
    #[allow(clippy::too_many_arguments)]
    pub fn podcast_add_clip(
        &self,
        issue_id: String,
        t0: f64,
        t1: f64,
        speaker: Option<String>,
        quote_text: String,
        thought: Option<String>,
        audio_rel_path: Option<String>,
    ) -> Result<PodcastClip> {
        let issue = self.podcast_issue(issue_id.clone())?;
        let id = fresh_id("clip");
        let now = now_ms();
        lock(&self.store).set_fields(
            &format!("pod_clip/{id}"),
            &[
                ("issueId", json!(issue_id)),
                ("issueTitle", json!(issue.title)),
                ("showTitle", json!(issue.show_title)),
                ("t0", json!(t0.max(0.0))),
                ("t1", json!(t1.max(t0))),
                ("speaker", json!(speaker)),
                ("quoteText", json!(quote_text)),
                ("thought", json!(thought)),
                ("audioRelPath", json!(audio_rel_path)),
                ("createdAt", json!(now)),
                ("deleted", json!(false)),
            ],
        )?;
        Ok(PodcastClip {
            id,
            issue_id,
            issue_title: issue.title,
            show_title: issue.show_title,
            t0: t0.max(0.0),
            t1: t1.max(t0),
            speaker,
            quote_text,
            thought,
            audio_rel_path,
            created_at: now,
        })
    }

    pub fn podcast_clips(&self, issue_id: Option<String>) -> Result<Vec<PodcastClip>> {
        let mut out = Vec::new();
        let entities = self.read_store()?.entities("pod_clip/")?;
        for (entity, f) in entities {
            if f.get("deleted") == Some(&json!(true)) {
                continue;
            }
            let Some(id) = entity.strip_prefix("pod_clip/") else { continue };
            let cid = str_field(&f, "issueId");
            if let Some(want) = &issue_id {
                if &cid != want {
                    continue;
                }
            }
            out.push(PodcastClip {
                id: id.to_string(),
                issue_id: cid,
                issue_title: str_field(&f, "issueTitle"),
                show_title: str_field(&f, "showTitle"),
                t0: f64_field(&f, "t0"),
                t1: f64_field(&f, "t1"),
                speaker: opt_str(&f, "speaker"),
                quote_text: str_field(&f, "quoteText"),
                thought: opt_str(&f, "thought"),
                audio_rel_path: opt_str(&f, "audioRelPath"),
                created_at: i64_field(&f, "createdAt"),
            });
        }
        out.sort_by_key(|c| std::cmp::Reverse(c.created_at));
        Ok(out)
    }

    pub fn podcast_delete_clip(&self, clip_id: String) -> Result<()> {
        lock(&self.store).set(&format!("pod_clip/{clip_id}"), "deleted", json!(true))
    }

    /// Saves a cut-in Q&A side note ("插话") anchored at `at_sec`.
    pub fn podcast_add_interrupt(
        &self,
        issue_id: String,
        at_sec: f64,
        question: String,
        answer: String,
    ) -> Result<PodcastInterrupt> {
        let id = fresh_id("int");
        let now = now_ms();
        lock(&self.store).set_fields(
            &format!("pod_interrupt/{id}"),
            &[
                ("issueId", json!(issue_id)),
                ("atSec", json!(at_sec.max(0.0))),
                ("question", json!(question)),
                ("answer", json!(answer)),
                ("createdAt", json!(now)),
                ("deleted", json!(false)),
            ],
        )?;
        Ok(PodcastInterrupt { id, issue_id, at_sec: at_sec.max(0.0), question, answer, created_at: now })
    }

    pub fn podcast_interrupts(&self, issue_id: String) -> Result<Vec<PodcastInterrupt>> {
        let mut out = Vec::new();
        let entities = self.read_store()?.entities("pod_interrupt/")?;
        for (entity, f) in entities {
            if f.get("deleted") == Some(&json!(true)) {
                continue;
            }
            let Some(id) = entity.strip_prefix("pod_interrupt/") else { continue };
            if str_field(&f, "issueId") != issue_id {
                continue;
            }
            out.push(PodcastInterrupt {
                id: id.to_string(),
                issue_id: issue_id.clone(),
                at_sec: f64_field(&f, "atSec"),
                question: str_field(&f, "question"),
                answer: str_field(&f, "answer"),
                created_at: i64_field(&f, "createdAt"),
            });
        }
        out.sort_by(|a, b| a.at_sec.partial_cmp(&b.at_sec).unwrap_or(std::cmp::Ordering::Equal));
        Ok(out)
    }

    /// Finds all podcast episodes that explicitly anchor or mention a book on the user's shelf,
    /// powering "你听过的节目里聊到过它" on `BookRecordPage`.
    pub fn podcast_mentions_for_book(&self, book_id: String, book_title: String) -> Result<Vec<BookPodcastMention>> {
        let issues = self.podcast_issues(None)?;
        let mut out = Vec::new();
        let needle = book_title.trim();
        for issue in issues {
            let direct = issue.book_ids.contains(&book_id);
            let Some(path) = self.issue_transcript_path(&issue.id) else { continue };
            // Fast raw-string pre-filter avoids JSON-deserializing multi-MB episode transcripts that
            // don't mention either the book ID or title (escaped JSON titles fall back to full parse).
            let raw_opt = std::fs::read_to_string(&path).ok();
            let may_match_transcript = raw_opt.as_deref().is_some_and(|raw| {
                raw.contains(&book_id)
                    || (!needle.is_empty() && (raw.contains(needle) || needle.contains(['"', '\\'])))
            });
            let transcript = if may_match_transcript {
                raw_opt
                    .as_deref()
                    .and_then(|s| serde_json::from_str::<IssueTranscriptFile>(s).ok())
                    .map(|f| f.sentences)
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            if let Some(hit) = transcript.iter().find(|s| {
                s.book_id.as_deref() == Some(book_id.as_str())
                    || (!needle.is_empty() && s.text_orig.contains(needle))
            }) {
                out.push(BookPodcastMention {
                    issue_id: issue.id.clone(),
                    issue_title: issue.title.clone(),
                    show_title: issue.show_title.clone(),
                    snippet: hit.text_orig.chars().take(110).collect(),
                    at_sec: hit.t0,
                    studio_kind: issue.studio_kind,
                });
            } else if direct || (!needle.is_empty() && (issue.summary.contains(needle) || issue.shownotes.contains(needle))) {
                out.push(BookPodcastMention {
                    issue_id: issue.id.clone(),
                    issue_title: issue.title.clone(),
                    show_title: issue.show_title.clone(),
                    snippet: issue.summary.chars().take(110).collect(),
                    at_sec: 0.0,
                    studio_kind: issue.studio_kind,
                });
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use crate::podcast_hub::clip::resolve_clip_window;
    use crate::podcast_hub::parse::{parse_podcast_opml, parse_podcast_rss, parse_podcast_transcript};
    use crate::podcast_hub::studio::is_within_progress;

    #[test]
    fn parses_podcasting_2_rss_and_shownote_chapters() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:podcast="https://podcastindex.org/namespace/1.0">
          <channel>
            <title>The Long Table</title>
            <itunes:author>Dana Whitlock</itunes:author>
            <language>en</language>
            <itunes:image href="https://example.com/art.jpg"/>
            <item>
              <guid>ep-118</guid>
              <title>Who Pays for the City?</title>
              <pubDate>Thu, 14 Nov 2026 08:00:00 +0000</pubDate>
              <itunes:duration>1:42:06</itunes:duration>
              <itunes:episode>118</itunes:episode>
              <enclosure url="https://example.com/ep118.mp3" type="audio/mpeg" length="12345"/>
              <podcast:transcript url="https://example.com/ep118.vtt" type="text/vtt" language="en"/>
              <podcast:person role="guest">Lan Shen</podcast:person>
              <description>00:00 开场&#10;12:30 核心交锋：土地财政为什么会自我强化</description>
            </item>
          </channel>
        </rss>"#;
        let feed = parse_podcast_rss(xml.to_string()).expect("rss");
        assert_eq!(feed.title, "The Long Table");
        assert_eq!(feed.episodes.len(), 1);
        let ep = &feed.episodes[0];
        assert_eq!(ep.duration_sec, 6126);
        assert_eq!(ep.episode_number.as_deref(), Some("118"));
        assert_eq!(ep.transcripts.len(), 1);
        assert_eq!(ep.people.len(), 1);
        assert_eq!(ep.chapters.len(), 2);
        assert_eq!(ep.chapters[1].start_sec, 750.0);
    }

    #[test]
    fn parses_opml_and_deduplicates() {
        let opml = r#"<opml version="2.0"><body>
          <outline text="The Long Table" xmlUrl="https://a.test/rss.xml"/>
          <outline text="Dup" xmlUrl="https://a.test/rss.xml"/>
          <outline text="Evening Study" xmlUrl="https://b.test/feed"/>
        </body></opml>"#;
        let list = parse_podcast_opml(opml.to_string()).expect("opml");
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].title, "The Long Table");
    }

    #[test]
    fn parses_vtt_bridges_structured_ads_and_snaps_blind_clip_backtrack() {
        let vtt = "WEBVTT\n\n00:00:02.000 --> 00:00:08.000\n<v Host>This episode is brought to you by Acme VPN, use promo code TABLE.\n\n00:00:10.000 --> 00:00:18.000\n<v Whitlock>Nobody was being irrational; they were rewarded for the exact rule they got.\n";
        let sents = parse_podcast_transcript(vtt.to_string(), "text/vtt".to_string());
        assert_eq!(sents.len(), 2);
        // Raw transcript text is never guessed as an ad by hardcoded keyword lists.
        assert_eq!(sents[0].skip_reason, None);
        assert_eq!(sents[1].skip_reason, None);
        let clip = resolve_clip_window(sents.clone(), 19.5, 600.0);
        assert_eq!(clip.t0, 10.0);
        assert_eq!(clip.t1, 18.0);
        assert!(clip.quote_text.contains("Nobody was being irrational"));

        // Structured ad labels bridge a single unmarked sentence sandwiched between them.
        let mut bridged = vec![
            crate::podcast_hub::parse::MagazineSentence { skip_reason: Some("ad".into()), ..sents[0].clone() },
            crate::podcast_hub::parse::MagazineSentence { skip_reason: None, ..sents[1].clone() },
            crate::podcast_hub::parse::MagazineSentence { skip_reason: Some("ad".into()), ..sents[0].clone() },
        ];
        crate::podcast_hub::adfold::mark_skippable_sentences(&mut bridged);
        assert_eq!(bridged[1].skip_reason.as_deref(), Some("ad"));
    }

    #[test]
    fn non_spoiler_guard_works() {
        let limit = Some(crate::api::Position { section: 3, sentence: 12 });
        assert!(is_within_progress(2, 99, limit, 0.3, 10));
        assert!(is_within_progress(3, 12, limit, 0.3, 10));
        assert!(!is_within_progress(3, 13, limit, 0.3, 10));
        assert!(!is_within_progress(4, 0, limit, 0.3, 10));
    }

    fn test_episode(idx: usize, published_at: i64) -> crate::podcast_hub::parse::ParsedPodcastEpisode {
        crate::podcast_hub::parse::ParsedPodcastEpisode {
            guid: format!("ep-{idx}"),
            title: format!("Episode {idx}"),
            summary: format!("Summary {idx}"),
            shownotes: String::new(),
            audio_url: format!("https://example.com/ep-{idx}.mp3"),
            audio_mime: "audio/mpeg".to_string(),
            duration_sec: 1800,
            published_at,
            artwork_url: None,
            episode_number: Some(format!("{idx}")),
            transcripts: Vec::new(),
            chapters_url: None,
            chapters: Vec::new(),
            people: Vec::new(),
        }
    }

    fn test_feed(episodes: Vec<crate::podcast_hub::parse::ParsedPodcastEpisode>) -> crate::podcast_hub::parse::ParsedPodcastFeed {
        crate::podcast_hub::parse::ParsedPodcastFeed {
            title: "Monthly Study".to_string(),
            author: "Host".to_string(),
            summary: "Slow cadence show".to_string(),
            language: "zh-Hans".to_string(),
            link: None,
            artwork_url: None,
            episodes,
        }
    }

    #[test]
    fn upsert_channel_keeps_older_episodes_and_sorts_newest_first() {
        let dir = std::env::temp_dir().join(format!("yuyue-pod-older-{}", super::fresh_id("t")));
        let _ = std::fs::create_dir_all(&dir);
        let core = crate::api::YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).expect("open");

        let now = crate::api::now_ms();
        let day_ms = 24 * 3600 * 1000i64;
        // All 6 episodes are older than 14 days (monthly cadence).
        let episodes = (0..6).map(|i| test_episode(i, now - (20 + i as i64 * 30) * day_ms)).collect();
        core.podcast_upsert_channel_from_feed("https://example.com/monthly.xml".into(), test_feed(episodes), true)
            .expect("upsert");

        let desk = core.podcast_issues(Some(super::PodcastPlacement::Desk)).expect("desk");
        let news = core.podcast_issues(Some(super::PodcastPlacement::Newsstand)).expect("news");
        let all = core.podcast_issues(None).expect("all");

        assert_eq!(desk.len(), 1);
        assert_eq!(desk[0].title, "Episode 0");
        assert_eq!(news.len(), 5);
        assert_eq!(
            news.iter().map(|i| i.title.as_str()).collect::<Vec<_>>(),
            vec!["Episode 1", "Episode 2", "Episode 3", "Episode 4", "Episode 5"]
        );
        assert_eq!(all.len(), 6);
        assert_eq!(all[0].title, "Episode 0");
        assert_eq!(all[5].title, "Episode 5");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn upsert_channel_caps_initial_batch_at_twenty_and_loads_older_batches() {
        let dir = std::env::temp_dir().join(format!("yuyue-pod-batch-{}", super::fresh_id("t")));
        let _ = std::fs::create_dir_all(&dir);
        let core = crate::api::YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).expect("open");

        let now = crate::api::now_ms();
        let day_ms = 24 * 3600 * 1000i64;
        let all_eps: Vec<_> = (0..25).map(|i| test_episode(i, now - (i as i64 + 1) * 7 * day_ms)).collect();

        core.podcast_upsert_channel_from_feed("https://example.com/archive.xml".into(), test_feed(all_eps.clone()), true)
            .expect("initial upsert");
        let initial = core.podcast_issues(None).expect("initial issues");
        assert_eq!(initial.len(), 20);
        assert_eq!(initial[0].title, "Episode 0");
        assert_eq!(initial[19].title, "Episode 19");

        // Deleting an episode is respected on refresh.
        core.podcast_delete_issue(initial[2].id.clone()).expect("delete ep 2");
        core.podcast_upsert_channel_from_feed("https://example.com/archive.xml".into(), test_feed(all_eps.clone()), false)
            .expect("refresh");
        let after_refresh = core.podcast_issues(None).expect("after refresh");
        assert_eq!(after_refresh.len(), 19);
        assert!(after_refresh.iter().all(|i| i.title != "Episode 2"));

        // Loading the next older batch imports episodes 20..25 without touching Desk.
        let older_batch = all_eps[20..].to_vec();
        core.podcast_upsert_channel_from_feed("https://example.com/archive.xml".into(), test_feed(older_batch), false)
            .expect("load older");
        let after_more = core.podcast_issues(None).expect("after more");
        assert_eq!(after_more.len(), 24);
        assert_eq!(after_more.last().map(|i| i.title.as_str()), Some("Episode 24"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn imports_subtitle_bytes_and_backfills_legacy_word_timings_and_rss_transcript_url() {
        let dir = std::env::temp_dir().join(format!("yuyue-pod-sub-{}", super::fresh_id("t")));
        let _ = std::fs::create_dir_all(&dir);
        let core = crate::api::YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).expect("open");

        let mut ep = test_episode(0, crate::api::now_ms());
        ep.transcripts = vec![
            crate::podcast_hub::parse::PodcastTranscriptLink {
                url: "https://example.com/ep0.srt".into(),
                mime_type: "application/x-subrip".into(),
                language: Some("en".into()),
            },
            crate::podcast_hub::parse::PodcastTranscriptLink {
                url: "https://example.com/ep0.vtt".into(),
                mime_type: "text/vtt".into(),
                language: Some("en".into()),
            },
        ];
        core.podcast_upsert_channel_from_feed("https://example.com/sub.xml".into(), test_feed(vec![ep]), true)
            .expect("upsert");
        let issues = core.podcast_issues(None).expect("issues");
        assert_eq!(issues[0].transcript_url.as_deref(), Some("https://example.com/ep0.vtt"));
        assert_eq!(issues[0].transcript_mime.as_deref(), Some("text/vtt"));

        let local = core
            .podcast_import_single_issue(
                "Local Ep".into(),
                "本地音频".into(),
                String::new(),
                String::new(),
                None,
                Some("/tmp/local.mp3".into()),
                None,
                0,
                "zh-Hans".into(),
                super::PodcastSourceKind::LocalAudio,
            )
            .expect("import local");
        let lrc = "[00:00.00]<00:00.00>早<00:00.40>上<00:00.80>好。\n[00:02.00]今天聊聊播客字幕。\n";
        let imported = core
            .podcast_import_subtitle_bytes(local.id.clone(), lrc.as_bytes().to_vec(), "local.lrc".into())
            .expect("import subtitle");
        assert_eq!(imported, 2);

        let updated = core.podcast_issue(local.id.clone()).expect("issue");
        assert_eq!(updated.fidelity, super::PodcastFidelity::L2Magazine);
        assert!(updated.duration_sec >= 2);

        let loaded = core.podcast_transcript(local.id.clone());
        assert_eq!(loaded.len(), 2);
        assert_eq!(loaded[0].words.len(), 3);
        assert!((loaded[0].words[1].t0 - 0.4).abs() < 1e-6);
        assert!(!loaded[1].words.is_empty());

        let exported_std = core.podcast_export_lrc(local.id.clone(), true, true, false).expect("export lrc");
        assert!(exported_std.contains("[ti:Local Ep]"));
        assert!(exported_std.contains("[00:00.00]早上好。"));
        assert!(exported_std.contains("[00:02.00]今天聊聊播客字幕。"));
        let exported_enh = core.podcast_export_lrc(local.id.clone(), false, false, true).expect("export enhanced lrc");
        assert!(exported_enh.contains("<00:00.40>上"));

        // Legacy JSON on disk without `words` still gets estimated word timings on load.
        let legacy_path = core.issue_transcript_path(&local.id).expect("issue id");
        let legacy_json = r#"{"sentences":[{"id":"s0","speaker":null,"text_orig":"旧版字幕没有词级时间","text_trans":null,"coach_note":null,"t0":0.0,"t1":4.0,"skip_reason":null,"book_id":null,"book_title":null,"book_section":null,"book_sentence":null,"book_quote":null}],"highlight_ids":[]}"#;
        std::fs::write(&legacy_path, legacy_json).expect("write legacy");
        let legacy_loaded = core.podcast_transcript(local.id.clone());
        assert_eq!(legacy_loaded.len(), 1);
        assert_eq!(legacy_loaded[0].words.len(), 10);

        // Progressive focus-first merge: chunk [30, 60) arrives before [0, 30), then merges in order.
        let focus_issue = core
            .podcast_import_single_issue(
                "Progressive Ep".into(),
                "Show".into(),
                String::new(),
                String::new(),
                None,
                Some("/tmp/prog.mp3".into()),
                None,
                120,
                "auto".into(),
                super::PodcastSourceKind::LocalAudio,
            )
            .expect("import progressive");
        let later = crate::podcast_hub::parse::podcast_sentences_from_words(
            vec![
                crate::audiobook::anchor::HeardWord { text: "Second".into(), t0: 32.0, t1: 32.5 },
                crate::audiobook::anchor::HeardWord { text: "part.".into(), t0: 32.5, t1: 33.1 },
            ],
            Some("Show".into()),
            "en".into(),
        );
        let first_merge = core
            .podcast_merge_transcript_chunk(
                focus_issue.id.clone(),
                30.0,
                60.0,
                later,
                Some("en".into()),
                super::PodcastFidelity::L2Magazine,
            )
            .expect("merge focus chunk");
        assert_eq!(first_merge.len(), 1);
        let second_part_id = first_merge[0].id.clone();
        assert_eq!(core.podcast_issue(focus_issue.id.clone()).unwrap().language, "en");

        let earlier = crate::podcast_hub::parse::podcast_sentences_from_words(
            vec![
                crate::audiobook::anchor::HeardWord { text: "First".into(), t0: 1.0, t1: 1.4 },
                crate::audiobook::anchor::HeardWord { text: "part.".into(), t0: 1.4, t1: 2.0 },
            ],
            Some("Show".into()),
            "en".into(),
        );
        let full_merge = core
            .podcast_merge_transcript_chunk(
                focus_issue.id.clone(),
                0.0,
                30.0,
                earlier,
                None,
                super::PodcastFidelity::L2Magazine,
            )
            .expect("merge intro chunk");
        assert_eq!(full_merge.len(), 2);
        assert_eq!(full_merge[0].text_orig, "First part.");
        assert_eq!(full_merge[1].text_orig, "Second part.");
        // Backfilling an earlier chunk must NOT renumber the already-playing later sentence ID.
        assert_eq!(full_merge[1].id, second_part_id);
        assert_ne!(full_merge[0].id, full_merge[1].id);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn unsubscribe_channel_respects_keep_saved_clips_undo_and_resubscribe() {
        let dir = std::env::temp_dir().join(format!("yuyue-pod-unsub-{}", super::fresh_id("t")));
        let _ = std::fs::create_dir_all(&dir);
        let core = crate::api::YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).expect("open");

        let now = crate::api::now_ms();
        let day_ms = 24 * 3600 * 1000i64;
        let eps: Vec<_> = (0..5).map(|i| test_episode(i, now - (i as i64 + 1) * day_ms)).collect();
        let ch = core
            .podcast_upsert_channel_from_feed("https://example.com/unsub.xml".into(), test_feed(eps.clone()), true)
            .expect("upsert");

        let all = core.podcast_issues(None).expect("issues");
        assert_eq!(all.len(), 5);
        // Ep 0: in progress (kept when keep_saved=true)
        core.podcast_save_playback(all[0].id.clone(), 420.0, None).expect("save playback");
        // Ep 1: Archive / 稍后听 (kept when keep_saved=true)
        core.podcast_set_placement(all[1].id.clone(), super::PodcastPlacement::Archive).expect("archive");
        // Ep 2: offline cached audio file on disk (kept when keep_saved=true)
        let cache_dir = core.podcast_hub_dir().join("cache");
        std::fs::create_dir_all(&cache_dir).expect("cache dir");
        std::fs::write(cache_dir.join(format!("{}.mp3", all[2].id)), b"fake audio").expect("cache file");
        // Ep 3: manually deleted earlier (must NOT be revived by Undo!)
        core.podcast_delete_issue(all[3].id.clone()).expect("manual delete");
        // Ep 4: untouched unplayed episode (removed on unsubscribe)
        // Saved audio clip on Ep 4 (must always be preserved even when Ep 4 is removed)
        core.podcast_add_clip(all[4].id.clone(), 10.0, 20.0, None, "重要原声摘录".into(), None, None)
            .expect("add clip");

        let impact = core.podcast_unsubscribe_impact(ch.id.clone()).expect("impact");
        assert_eq!(impact.total_episodes, 4);
        assert_eq!(impact.kept_saved_episodes, 3);
        assert_eq!(impact.removable_episodes, 1);
        assert_eq!(impact.preserved_clips, 1);

        // 1. Unsubscribe with keep_saved = true
        let receipt = core.podcast_unsubscribe_channel(ch.id.clone(), true).expect("unsub keep");
        assert_eq!(receipt.channel_title, "Monthly Study");
        assert_eq!(receipt.kept_episode_count, 3);
        assert_eq!(receipt.removed_issue_ids, vec![all[4].id.clone()]);
        assert_eq!(receipt.preserved_clip_count, 1);
        assert!(core.podcast_channels().expect("channels").is_empty());
        assert_eq!(core.podcast_issues(None).expect("remaining").len(), 3);
        assert_eq!(core.podcast_clips(None).expect("clips").len(), 1);

        // 2. Undo via podcast_restore_channel restores channel + Ep 4, without reviving manually deleted Ep 3
        core.podcast_restore_channel(receipt.channel_id.clone(), receipt.removed_issue_ids.clone())
            .expect("restore");
        assert_eq!(core.podcast_channels().expect("channels after undo").len(), 1);
        let after_undo = core.podcast_issues(None).expect("issues after undo");
        assert_eq!(after_undo.len(), 4);
        assert!(after_undo.iter().all(|i| i.id != all[3].id));

        // 3. Unsubscribe with keep_saved = false removes all 4 active episodes but preserves the clip
        let receipt_all = core.podcast_unsubscribe_channel(ch.id.clone(), false).expect("unsub all");
        assert_eq!(receipt_all.kept_episode_count, 0);
        assert_eq!(receipt_all.removed_issue_ids.len(), 4);
        assert_eq!(receipt_all.preserved_clip_count, 1);
        assert!(core.podcast_issues(None).expect("no issues").is_empty());
        assert_eq!(core.podcast_clips(None).expect("clips still kept").len(), 1);

        // 4. Re-subscribing via RSS revives the channel and its feed episodes
        core.podcast_upsert_channel_from_feed("https://example.com/unsub.xml".into(), test_feed(eps), true)
            .expect("resubscribe");
        assert_eq!(core.podcast_channels().expect("channels resub").len(), 1);
        assert_eq!(core.podcast_issues(None).expect("issues resub").len(), 5);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
