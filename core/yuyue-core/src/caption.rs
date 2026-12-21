//! 桌面书词 (Desktop Book-Lyrics): synced settings, punctuation-weighted token timings,
//! display-safe floating frame clamping/snapping, and deterministic speaker avatar colors.
//!
//! Settings live under `settings/caption` so they automatically merge per-field and sync
//! under `SyncPart::Settings` across macOS, iOS, Android, and Windows.
//! Device-local window placement stays on each device and uses `caption_clamp_frame`
//! to stay inside the active work area across monitor changes.

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{YuyueCore, lock};
use crate::error::Result;

const CAPTION_ENTITY: &str = "settings/caption";

/// All 17 curated book-lyric playback styles.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CaptionStyleId {
    /// 歌行 — Classic horizontal karaoke sweep with gradient/stroke/alt-line options.
    Classic,
    /// 浮光 — Luminous ambient bloom sweep with subtle lift.
    Glow,
    /// 景深 — Cinematic depth-of-field current/previous/next focus.
    Depth,
    /// 对行 — Two-line staggered alternating layout.
    Stagger,
    /// 留白 — Editorial quotation typography with generous margins.
    Quote,
    /// 胶片 — Cinema letterbox bar subtitle styling.
    Cinema,
    /// 打字机 — Crisp monospaced typewriter reveal with blinking caret.
    Typewriter,
    /// 荧光 — Highlighter wash sweep across spoken words.
    Marker,
    /// 声潮 — Live audio-wave ribbon synced with reading cadence.
    Wave,
    /// 焦段 — Swiss editorial rule & badge focal typography.
    Swiss,
    /// 点阵 — Dot-matrix LED display cadence.
    Matrix,
    /// 雾现 — Progressive blur-to-sharp mist reveal.
    Mist,
    /// 诗行 — Poetic centered verse cadence with airy spacing.
    Verse,
    /// 墨光 — Calligraphy ink-brush edge sweep.
    Ink,
    /// 双语镜 — Bilingual mirror with blurred translation that sharpens on hover / Alt.
    Prism,
    /// 声剧 — Multi-role audio drama stage with deterministic speaker badge.
    Stage,
    /// 竖笺 — Vertical edge slip (`writing-mode: vertical-rl`) docked to screen margin.
    Margin,
}

/// What appears in the secondary (sub) line when `rows == 2`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CaptionSubMode {
    /// Foreign books show translation when cached; native books show the next sentence.
    Auto,
    /// Always prefer bilingual translation when available.
    Translation,
    /// Always preview the upcoming sentence.
    NextLine,
    /// Show book title and chapter metadata.
    Meta,
}

/// When the floating desktop lyric panel appears automatically.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CaptionTriggerMode {
    /// Automatically show when the main reader leaves focus / minimizes while listening.
    WhenReaderBackground,
    /// Always show whenever listening playback is active.
    AlwaysWhilePlaying,
    /// Only show when the user explicitly toggles it on.
    ManualOnly,
}

/// Action performed when the user double-clicks the unlocked lyric canvas.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CaptionDoubleClickAction {
    /// Bring the reader window forward and jump to the current spoken sentence.
    JumpToBook,
    /// Highlight/bookmark the current spoken sentence as a golden quote (金句划线).
    MarkHeard,
    /// Toggle play/pause.
    PlayPause,
}

/// Font weight override mode for book-lyrics typography.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CaptionWeightMode {
    Auto,
    Regular,
    Medium,
    Semibold,
    Bold,
}

/// Cross-device synced preferences for Desktop Book-Lyrics (`settings/caption`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CaptionSettings {
    pub enabled: bool,
    pub style: CaptionStyleId,
    /// Font identifier: `"system"`, `"serif"`, `"kai"`, `"wenkai"`, or a custom font face/id.
    pub font_id: String,
    /// Main lyric font size in logical pixels (`14..=56`).
    pub font_size: u16,
    pub weight_mode: CaptionWeightMode,
    /// Letter spacing in hundredths of an `em` (`-4..=24`, e.g., `2` = `0.02em`).
    pub tracking: i16,
    /// Preferred horizontal lyric card width in logical pixels (`556..=860`).
    pub width_px: u16,
    /// `1` = single line, `2` = primary + secondary line.
    pub rows: u8,
    pub sub_mode: CaptionSubMode,
    /// Unread text opacity percentage (`15..=88`).
    pub unread_opacity: u8,
    /// Accent hex (`#RRGGBB`), or empty string to use the style's own default accent.
    pub accent_hex: String,
    /// Automatically adapt ink & halo optics for light vs. dark desktop surfaces.
    pub auto_contrast: bool,
    pub trigger_mode: CaptionTriggerMode,
    /// Automatically fade out after ~8s of pause and restore smoothly on resume.
    pub hide_on_pause: bool,
    /// Float across all desktop spaces and over full-screen apps where supported.
    pub all_spaces: bool,
    /// When locked click-through, smoothly fade to 16% opacity while the cursor passes over.
    pub cursor_dodge: bool,
    pub double_click: CaptionDoubleClickAction,
    /// Enabled audio sources.
    pub source_book: bool,
    pub source_audiobook: bool,
    pub source_podcast: bool,
    pub source_pdf: bool,
    /// Validated JSON object holding per-style tweak parameters.
    pub style_params_json: String,
}

impl Default for CaptionSettings {
    fn default() -> Self {
        Self {
            enabled: false,
            style: CaptionStyleId::Classic,
            font_id: "system".to_string(),
            font_size: 26,
            weight_mode: CaptionWeightMode::Auto,
            tracking: 2,
            width_px: 660,
            rows: 2,
            sub_mode: CaptionSubMode::Auto,
            unread_opacity: 55,
            accent_hex: String::new(),
            auto_contrast: true,
            trigger_mode: CaptionTriggerMode::WhenReaderBackground,
            hide_on_pause: true,
            all_spaces: true,
            cursor_dodge: true,
            double_click: CaptionDoubleClickAction::JumpToBook,
            source_book: true,
            source_audiobook: true,
            source_podcast: true,
            source_pdf: true,
            style_params_json: "{}".to_string(),
        }
    }
}

/// One visual token (CJK character, Latin word, punctuation, or whitespace) with
/// normalized playback ratios `[start_ratio, end_ratio]` inside `[0.0, 1.0]`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CaptionTokenSpan {
    pub text: String,
    pub start_ratio: f64,
    pub end_ratio: f64,
    pub is_whitespace: bool,
}

/// Display-clamped floating frame with normalized anchor ratios and magnetic snap flags.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Record)]
pub struct CaptionFrame {
    pub x_ratio: f64,
    pub y_ratio: f64,
    pub left: f64,
    pub top: f64,
    pub width: f64,
    pub height: f64,
    pub snapped_x: bool,
    pub snapped_y: bool,
}

/// Returns the canonical default `CaptionSettings`.
#[uniffi::export]
pub fn caption_default_settings() -> CaptionSettings {
    CaptionSettings::default()
}

/// Normalizes `#RRGGBB` accent strings. Empty string is preserved (meaning style default);
/// invalid values fall back to the calm slate-blue default `#3D566E`.
fn normalize_accent_hex(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let hex = trimmed.strip_prefix('#').unwrap_or(trimmed);
    if hex.len() == 6 && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        format!("#{}", hex.to_ascii_uppercase())
    } else {
        "#3D566E".to_string()
    }
}

fn normalize_optional_hex(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let hex = trimmed.strip_prefix('#').unwrap_or(trimmed);
    if hex.len() == 6 && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        Some(format!("#{}", hex.to_ascii_uppercase()))
    } else {
        None
    }
}

fn normalize_style_params(raw: &str) -> String {
    match serde_json::from_str::<Value>(raw) {
        Ok(Value::Object(mut map)) => {
            // Strip retired v1 frameless-caption keys (`outline`, `cloud`) and sanitize hex colors.
            map.remove("outline");
            map.remove("cloud");
            for key in ["customTop", "customBot"] {
                if let Some(val) = map.get(key).and_then(Value::as_str) {
                    let clean = normalize_accent_hex(val);
                    if clean.is_empty() {
                        map.remove(key);
                    } else {
                        map.insert(key.to_string(), Value::String(clean));
                    }
                }
            }
            if let Some(val) = map.get("bgColor").cloned() {
                match val.as_str().and_then(normalize_optional_hex) {
                    Some(clean) => {
                        map.insert("bgColor".to_string(), Value::String(clean));
                    }
                    None => {
                        map.remove("bgColor");
                    }
                }
            }
            let valid_bg_image = map
                .get("bgImage")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| crate::paper::safe_image_file(s))
                .map(str::to_string);
            if let Some(file) = valid_bg_image {
                map.insert("bgImage".to_string(), Value::String(file));
                let mode = map
                    .get("bgImageMode")
                    .and_then(Value::as_str)
                    .map(|m| m.trim().to_ascii_lowercase());
                let clean_mode = match mode.as_deref() {
                    Some("stretch") => "stretch",
                    Some("tile") => "tile",
                    _ => "cover",
                };
                map.insert("bgImageMode".to_string(), Value::String(clean_mode.to_string()));
                let opacity = map
                    .get("bgImageOpacity")
                    .and_then(Value::as_f64)
                    .filter(|v| v.is_finite())
                    .map(|v| (v.clamp(0.10, 1.0) * 100.0).round() / 100.0)
                    .unwrap_or(0.85);
                map.insert("bgImageOpacity".to_string(), json!(opacity));
            } else {
                map.remove("bgImage");
                map.remove("bgImageMode");
                map.remove("bgImageOpacity");
            }
            if let Some(val) = map.get("bgTextTheme").cloned() {
                match val.as_str().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
                    Some("light") => {
                        map.insert("bgTextTheme".to_string(), Value::String("light".to_string()));
                    }
                    Some("dark") => {
                        map.insert("bgTextTheme".to_string(), Value::String("dark".to_string()));
                    }
                    _ => {
                        map.remove("bgTextTheme");
                    }
                }
            }
            // Dynamic Island / Notch presentation settings (synced across all 4 platforms
            // inside `styleParams` without altering the UniFFI `CaptionSettings` record ABI).
            if let Some(val) = map.get("presentationMode").cloned() {
                match val.as_str().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
                    Some("island") => {
                        map.insert("presentationMode".to_string(), Value::String("island".to_string()));
                    }
                    _ => {
                        map.remove("presentationMode");
                    }
                }
            }
            if let Some(val) = map.get("islandShape").cloned() {
                match val.as_str().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
                    Some("floating") => {
                        map.insert("islandShape".to_string(), Value::String("floating".to_string()));
                    }
                    _ => {
                        map.remove("islandShape");
                    }
                }
            }
            if let Some(val) = map.get("islandCompact").cloned() {
                match val.as_str().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
                    Some("minimal") => {
                        map.insert("islandCompact".to_string(), Value::String("minimal".to_string()));
                    }
                    _ => {
                        map.remove("islandCompact");
                    }
                }
            }
            for bool_key in ["islandHoverExpand", "islandMaxDodge"] {
                if let Some(val) = map.get(bool_key).cloned() {
                    match val.as_bool() {
                        Some(false) => {
                            map.insert(bool_key.to_string(), Value::Bool(false));
                        }
                        _ => {
                            map.remove(bool_key);
                        }
                    }
                }
            }
            serde_json::to_string(&Value::Object(map)).unwrap_or_else(|_| "{}".to_string())
        }
        _ => "{}".to_string(),
    }
}

/// Returns the synced caption custom background image filename, if any, so sync and
/// snapshot backups retain it alongside custom paper images.
pub(crate) fn referenced_bg_image(store: &crate::store::Store) -> Result<Option<String>> {
    let fields = store.fields(CAPTION_ENTITY)?;
    let Some(raw) = fields.get("styleParams").and_then(Value::as_str) else {
        return Ok(None);
    };
    let Ok(Value::Object(map)) = serde_json::from_str::<Value>(raw) else {
        return Ok(None);
    };
    Ok(map
        .get("bgImage")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| crate::paper::safe_image_file(s))
        .map(str::to_string))
}

fn sanitize_settings(mut s: CaptionSettings) -> CaptionSettings {
    s.font_id = s.font_id.trim().to_string();
    if s.font_id.is_empty() {
        s.font_id = "system".to_string();
    }
    s.font_size = s.font_size.clamp(14, 56);
    s.tracking = s.tracking.clamp(-4, 24);
    s.width_px = s.width_px.clamp(556, 860);
    s.rows = s.rows.clamp(1, 2);
    s.unread_opacity = s.unread_opacity.clamp(15, 88);
    s.accent_hex = normalize_accent_hex(&s.accent_hex);
    s.style_params_json = normalize_style_params(&s.style_params_json);
    s
}

#[uniffi::export]
impl YuyueCore {
    /// Loads the synced Desktop Book-Lyrics settings (`settings/caption`).
    pub fn caption_settings(&self) -> Result<CaptionSettings> {
        let fields = self.read_store()?.fields(CAPTION_ENTITY)?;
        let d = CaptionSettings::default();
        let get = |k: &str| fields.get(k).cloned().unwrap_or(Value::Null);
        let bool_or = |k: &str, default: bool| fields.get(k).and_then(Value::as_bool).unwrap_or(default);
        let u16_or = |k: &str, default: u16| {
            fields
                .get(k)
                .and_then(Value::as_u64)
                .and_then(|v| u16::try_from(v).ok())
                .unwrap_or(default)
        };
        let i16_or = |k: &str, default: i16| {
            fields
                .get(k)
                .and_then(Value::as_i64)
                .and_then(|v| i16::try_from(v).ok())
                .unwrap_or(default)
        };
        let u8_or = |k: &str, default: u8| {
            fields
                .get(k)
                .and_then(Value::as_u64)
                .and_then(|v| u8::try_from(v).ok())
                .unwrap_or(default)
        };

        Ok(sanitize_settings(CaptionSettings {
            enabled: bool_or("enabled", d.enabled),
            style: serde_json::from_value(get("style")).unwrap_or(d.style),
            font_id: fields
                .get("fontId")
                .and_then(Value::as_str)
                .map(str::to_string)
                .unwrap_or(d.font_id),
            font_size: u16_or("fontSize", d.font_size),
            weight_mode: serde_json::from_value(get("weightMode")).unwrap_or(d.weight_mode),
            tracking: i16_or("tracking", d.tracking),
            width_px: u16_or("widthPx", d.width_px),
            rows: u8_or("rows", d.rows),
            sub_mode: serde_json::from_value(get("subMode")).unwrap_or(d.sub_mode),
            unread_opacity: u8_or("unreadOpacity", d.unread_opacity),
            accent_hex: fields
                .get("accentHex")
                .and_then(Value::as_str)
                .map(str::to_string)
                .unwrap_or(d.accent_hex),
            auto_contrast: bool_or("autoContrast", d.auto_contrast),
            trigger_mode: serde_json::from_value(get("triggerMode")).unwrap_or(d.trigger_mode),
            hide_on_pause: bool_or("hideOnPause", d.hide_on_pause),
            all_spaces: bool_or("allSpaces", d.all_spaces),
            cursor_dodge: bool_or("cursorDodge", d.cursor_dodge),
            double_click: serde_json::from_value(get("doubleClick")).unwrap_or(d.double_click),
            source_book: bool_or("sourceBook", d.source_book),
            source_audiobook: bool_or("sourceAudiobook", d.source_audiobook),
            source_podcast: bool_or("sourcePodcast", d.source_podcast),
            source_pdf: bool_or("sourcePdf", d.source_pdf),
            style_params_json: fields
                .get("styleParams")
                .and_then(Value::as_str)
                .map(str::to_string)
                .unwrap_or(d.style_params_json),
        }))
    }

    /// Saves only the fields of `CaptionSettings` that changed, for clean multi-device CRDT merges.
    pub fn set_caption_settings(&self, settings: CaptionSettings) -> Result<()> {
        let current = self.caption_settings()?;
        let s = sanitize_settings(settings);
        let mut fields: Vec<(&str, Value)> = Vec::new();
        let mut put = |name: &'static str, changed: bool, value: Value| {
            if changed {
                fields.push((name, value));
            }
        };

        put("enabled", s.enabled != current.enabled, json!(s.enabled));
        put("style", s.style != current.style, json!(s.style));
        put("fontId", s.font_id != current.font_id, json!(s.font_id));
        put("fontSize", s.font_size != current.font_size, json!(s.font_size));
        put("weightMode", s.weight_mode != current.weight_mode, json!(s.weight_mode));
        put("tracking", s.tracking != current.tracking, json!(s.tracking));
        put("widthPx", s.width_px != current.width_px, json!(s.width_px));
        put("rows", s.rows != current.rows, json!(s.rows));
        put("subMode", s.sub_mode != current.sub_mode, json!(s.sub_mode));
        put("unreadOpacity", s.unread_opacity != current.unread_opacity, json!(s.unread_opacity));
        put("accentHex", s.accent_hex != current.accent_hex, json!(s.accent_hex));
        put("autoContrast", s.auto_contrast != current.auto_contrast, json!(s.auto_contrast));
        put("triggerMode", s.trigger_mode != current.trigger_mode, json!(s.trigger_mode));
        put("hideOnPause", s.hide_on_pause != current.hide_on_pause, json!(s.hide_on_pause));
        put("allSpaces", s.all_spaces != current.all_spaces, json!(s.all_spaces));
        put("cursorDodge", s.cursor_dodge != current.cursor_dodge, json!(s.cursor_dodge));
        put("doubleClick", s.double_click != current.double_click, json!(s.double_click));
        put("sourceBook", s.source_book != current.source_book, json!(s.source_book));
        put("sourceAudiobook", s.source_audiobook != current.source_audiobook, json!(s.source_audiobook));
        put("sourcePodcast", s.source_podcast != current.source_podcast, json!(s.source_podcast));
        put("sourcePdf", s.source_pdf != current.source_pdf, json!(s.source_pdf));
        put("styleParams", s.style_params_json != current.style_params_json, json!(s.style_params_json));

        if !fields.is_empty() {
            lock(&self.store).set_fields(CAPTION_ENTITY, &fields)?;
        }
        Ok(())
    }
}

fn is_cjk_char(c: char) -> bool {
    matches!(
        c as u32,
        0x3040..=0x30FF // Hiragana & Katakana
            | 0x3400..=0x4DBF // CJK Ext A
            | 0x4E00..=0x9FFF // CJK Unified
            | 0xAC00..=0xD7AF // Hangul Syllables
            | 0xF900..=0xFAFF // CJK Compatibility Ideographs
            | 0x20000..=0x2CEAF // CJK Ext B..E
    )
}

fn is_minor_pause(c: char) -> bool {
    matches!(c, '，' | '、' | '；' | ',' | ';')
}

fn is_major_pause(c: char) -> bool {
    matches!(c, '。' | '！' | '？' | '.' | '!' | '?' | '…' | '—' | '：' | ':')
}

fn is_quote_or_bracket(c: char) -> bool {
    matches!(
        c,
        '“' | '”' | '‘' | '’' | '「' | '」' | '『' | '』' | '《' | '》' | '（' | '）' | '【' | '】'
            | '(' | ')' | '[' | ']' | '"' | '\''
    )
}

fn is_latin_word_char(c: char) -> bool {
    c.is_ascii_alphanumeric()
        || (!is_cjk_char(c) && c.is_alphabetic())
        || c == '\''
        || c == '’'
        || c == '-'
}

fn estimate_latin_word_weight(word: &str) -> f64 {
    let mut syllables = 0usize;
    let mut prev_vowel = false;
    let mut letters = 0usize;
    for ch in word.chars() {
        let lower = ch.to_ascii_lowercase();
        if lower.is_ascii_alphabetic() {
            letters += 1;
            let vowel = matches!(lower, 'a' | 'e' | 'i' | 'o' | 'u' | 'y');
            if vowel && !prev_vowel {
                syllables += 1;
            }
            prev_vowel = vowel;
        } else {
            prev_vowel = false;
        }
    }
    if letters == 0 {
        return (word.chars().count() as f64 * 0.75).clamp(0.8, 4.0);
    }
    // Silent trailing 'e' heuristic for English words > 3 letters.
    if letters > 3 && syllables > 1 && word.to_ascii_lowercase().ends_with('e') {
        syllables -= 1;
    }
    let syl = syllables.max(1) as f64;
    (syl * 0.9 + (letters as f64 * 0.08)).clamp(1.0, 6.0)
}

/// Splits a sentence into display tokens and computes punctuation-weighted `[start_ratio, end_ratio]`
/// spans so character/word karaoke sweeps pause naturally on commas (`1.8×`) and sentence endings (`2.4×`).
///
/// Concatenating `span.text` for all returned spans always reproduces the exact input `text`.
#[uniffi::export]
pub fn caption_token_timings(text: String) -> Vec<CaptionTokenSpan> {
    if text.is_empty() {
        return Vec::new();
    }

    let mut raw: Vec<(String, f64, bool)> = Vec::new();
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;

    while i < chars.len() {
        let c = chars[i];
        if c.is_whitespace() {
            let start = i;
            while i < chars.len() && chars[i].is_whitespace() {
                i += 1;
            }
            let s: String = chars[start..i].iter().collect();
            raw.push((s, 0.25, true));
        } else if is_cjk_char(c) {
            raw.push((c.to_string(), 1.0, false));
            i += 1;
        } else if is_minor_pause(c) {
            raw.push((c.to_string(), 1.8, false));
            i += 1;
        } else if is_major_pause(c) {
            // Group consecutive ellipsis / dash marks (e.g. "……", "——", "...") into one visual pause.
            let start = i;
            if matches!(c, '.' | '…' | '—') {
                while i < chars.len() && chars[i] == c {
                    i += 1;
                }
            } else {
                i += 1;
            }
            let s: String = chars[start..i].iter().collect();
            let mult = if i - start > 1 { 2.8 } else { 2.4 };
            raw.push((s, mult, false));
        } else if is_quote_or_bracket(c) {
            raw.push((c.to_string(), 0.35, false));
            i += 1;
        } else if c.is_alphanumeric() {
            let start = i;
            i += 1;
            while i < chars.len() && is_latin_word_char(chars[i]) {
                // Stop before a trailing quote/hyphen that isn't followed by an alphanumeric char.
                if matches!(chars[i], '\'' | '’' | '-') {
                    if i + 1 < chars.len() && chars[i + 1].is_alphanumeric() {
                        i += 1;
                        continue;
                    }
                    break;
                }
                i += 1;
            }
            let s: String = chars[start..i].iter().collect();
            let w = estimate_latin_word_weight(&s);
            raw.push((s, w, false));
        } else {
            raw.push((c.to_string(), 0.75, false));
            i += 1;
        }
    }

    let total: f64 = raw.iter().map(|(_, w, _)| *w).sum();
    if total <= 0.0 {
        return Vec::new();
    }

    let len = raw.len();
    let mut acc = 0.0;
    let mut out = Vec::with_capacity(len);
    for (idx, (token, weight, is_ws)) in raw.into_iter().enumerate() {
        let start_ratio = (acc / total).clamp(0.0, 1.0);
        acc += weight;
        let end_ratio = if idx + 1 == len {
            1.0
        } else {
            (acc / total).clamp(start_ratio, 1.0)
        };
        out.push(CaptionTokenSpan {
            text: token,
            start_ratio,
            end_ratio,
            is_whitespace: is_ws,
        });
    }
    out
}

/// Clamps a floating desktop lyric frame into the visible work area and optionally applies
/// magnetic center / top-lane / bottom-lane snapping (within `14px`).
#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn caption_clamp_frame(
    x_ratio: f64,
    y_ratio: f64,
    width: f64,
    height: f64,
    screen_w: f64,
    screen_h: f64,
    inset_top: f64,
    inset_bottom: f64,
    snap_center: bool,
) -> CaptionFrame {
    let safe_sw = if screen_w.is_finite() && screen_w > 1.0 { screen_w } else { 1280.0 };
    let safe_sh = if screen_h.is_finite() && screen_h > 1.0 { screen_h } else { 800.0 };
    let top_pad = if inset_top.is_finite() { inset_top.clamp(0.0, safe_sh * 0.4) } else { 0.0 };
    let bot_pad = if inset_bottom.is_finite() { inset_bottom.clamp(0.0, safe_sh * 0.4) } else { 0.0 };
    let edge_pad = 12.0_f64.min(safe_sw * 0.05);

    let usable_w = (safe_sw - edge_pad * 2.0).max(160.0);
    let usable_h = (safe_sh - top_pad - bot_pad).max(64.0);

    let clamped_w = if width.is_finite() { width.clamp(120.0, usable_w) } else { 640.0_f64.min(usable_w) };
    let clamped_h = if height.is_finite() { height.clamp(48.0, usable_h) } else { 140.0_f64.min(usable_h) };

    let rx_in = if x_ratio.is_finite() { x_ratio.clamp(0.0, 1.0) } else { 0.5 };
    let ry_in = if y_ratio.is_finite() { y_ratio.clamp(0.0, 1.0) } else { 0.78 };

    let span_x = (usable_w - clamped_w).max(0.0);
    let span_y = (usable_h - clamped_h).max(0.0);

    let mut rx = rx_in;
    let mut ry = ry_in;
    let mut snapped_x = false;
    let mut snapped_y = false;

    const SNAP_PX: f64 = 14.0;
    if snap_center && span_x > 1.0 {
        let cur_x = rx * span_x;
        let mid_x = 0.5 * span_x;
        if (cur_x - mid_x).abs() <= SNAP_PX {
            rx = 0.5;
            snapped_x = true;
        }
    }
    if snap_center && span_y > 1.0 {
        let cur_y = ry * span_y;
        for target in [0.18_f64, 0.78_f64] {
            if (cur_y - target * span_y).abs() <= SNAP_PX {
                ry = target;
                snapped_y = true;
                break;
            }
        }
    }

    let left = edge_pad + rx * span_x;
    let top = top_pad + ry * span_y;

    CaptionFrame {
        x_ratio: rx,
        y_ratio: ry,
        left,
        top,
        width: clamped_w,
        height: clamped_h,
        snapped_x,
        snapped_y,
    }
}

/// Deterministic FNV-1a speaker avatar color from a calm, literary palette so role badges
/// stay stable across runs and platforms (never using process-random hashes).
#[uniffi::export]
pub fn caption_speaker_color_hex(speaker: String) -> String {
    const PALETTE: [&str; 10] = [
        "#3D566E", // 烟青
        "#4C6B5C", // 松绿
        "#6D597A", // 藕紫
        "#8A5A52", // 绛赭
        "#46698C", // 靛蓝
        "#5C6B49", // 竹青
        "#786250", // 檀褐
        "#3B6B73", // 黛碧
        "#7A5468", // 梅紫
        "#526378", // 石青
    ];
    let key = speaker.trim();
    if key.is_empty() {
        return PALETTE[0].to_string();
    }
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in key.as_bytes() {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    PALETTE[(hash as usize) % PALETTE.len()].to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU64, Ordering};

    struct TempDir(PathBuf);
    impl TempDir {
        fn new() -> Self {
            static SEQ: AtomicU64 = AtomicU64::new(0);
            let n = SEQ.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "yuyue-caption-test-{}-{n}",
                std::process::id()
            ));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
        fn path(&self) -> &std::path::Path {
            &self.0
        }
    }
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn caption_settings_roundtrip_and_clamp() {
        let dir = TempDir::new();
        let core = YuyueCore::open(dir.path().to_string_lossy().into_owned(), "mac-1".into(), "macOS".into()).unwrap();
        assert_eq!(core.caption_settings().unwrap(), caption_default_settings());

        let mut s = caption_default_settings();
        s.enabled = true;
        s.style = CaptionStyleId::Prism;
        s.font_id = "  kai  ".into();
        s.font_size = 999;
        s.tracking = -99;
        s.width_px = 120;
        s.rows = 9;
        s.unread_opacity = 5;
        s.accent_hex = "#8fa9c2".into();
        s.style_params_json = r#"{"prismBlur": 8, "outline": true, "cloud": true}"#.into();
        core.set_caption_settings(s).unwrap();

        let got = core.caption_settings().unwrap();
        assert!(got.enabled);
        assert_eq!(got.style, CaptionStyleId::Prism);
        assert_eq!(got.font_id, "kai");
        assert_eq!(got.font_size, 56);
        assert_eq!(got.tracking, -4);
        assert_eq!(got.width_px, 556);
        assert_eq!(got.rows, 2);
        assert_eq!(got.unread_opacity, 15);
        assert_eq!(got.accent_hex, "#8FA9C2");
        assert_eq!(got.style_params_json, r#"{"prismBlur":8}"#);
    }

    #[test]
    fn caption_settings_sync_under_settings_part() {
        let d1 = TempDir::new();
        let d2 = TempDir::new();
        let a = YuyueCore::open(d1.path().to_string_lossy().into_owned(), "mac".into(), "macOS".into()).unwrap();
        let b = YuyueCore::open(d2.path().to_string_lossy().into_owned(), "win".into(), "Windows".into()).unwrap();

        let mut sa = a.caption_settings().unwrap();
        sa.enabled = true;
        sa.style = CaptionStyleId::Ink;
        a.set_caption_settings(sa).unwrap();

        let mut sb = b.caption_settings().unwrap();
        sb.font_size = 38;
        b.set_caption_settings(sb).unwrap();

        let va = a.sync_version().unwrap();
        let vb = b.sync_version().unwrap();
        let to_b = a.export_changes(vb).unwrap();
        let to_a = b.export_changes(va).unwrap();
        b.import_changes(to_b).unwrap();
        a.import_changes(to_a).unwrap();

        // Both devices merge independent fields cleanly.
        let ga = a.caption_settings().unwrap();
        let gb = b.caption_settings().unwrap();
        assert_eq!(ga, gb);
        assert!(ga.enabled);
        assert_eq!(ga.style, CaptionStyleId::Ink);
        assert_eq!(ga.font_size, 38);
    }

    #[test]
    fn token_timings_preserve_exact_text_and_weight_punctuation() {
        let input = "天下真有这样标致的人物，我今儿才算见了！";
        let spans = caption_token_timings(input.to_string());
        let joined: String = spans.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(joined, input);
        assert!((spans.first().unwrap().start_ratio - 0.0).abs() < 1e-9);
        assert!((spans.last().unwrap().end_ratio - 1.0).abs() < 1e-9);

        let char_dur = spans[0].end_ratio - spans[0].start_ratio;
        let comma = spans.iter().find(|s| s.text == "，").unwrap();
        let bang = spans.iter().find(|s| s.text == "！").unwrap();
        assert!((comma.end_ratio - comma.start_ratio) > char_dur * 1.5);
        assert!((bang.end_ratio - bang.start_ratio) > (comma.end_ratio - comma.start_ratio));
    }

    #[test]
    fn token_timings_handle_english_words_and_spaces() {
        let input = "It's a beautiful morning, isn't it?";
        let spans = caption_token_timings(input.to_string());
        let joined: String = spans.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(joined, input);
        assert!(spans.iter().any(|s| s.text == "It's" && !s.is_whitespace));
        assert!(spans.iter().any(|s| s.text == "beautiful" && !s.is_whitespace));
        assert!(spans.iter().any(|s| s.text == " " && s.is_whitespace));
    }

    #[test]
    fn clamp_frame_snaps_center_and_bounds_inside_work_area() {
        let snapped = caption_clamp_frame(0.505, 0.785, 640.0, 140.0, 1440.0, 900.0, 32.0, 60.0, true);
        assert!(snapped.snapped_x);
        assert!(snapped.snapped_y);
        assert!((snapped.x_ratio - 0.5).abs() < 1e-9);
        assert!((snapped.y_ratio - 0.78).abs() < 1e-9);

        let bounded = caption_clamp_frame(9.0, -5.0, 2000.0, 500.0, 800.0, 600.0, 24.0, 40.0, false);
        assert!(bounded.left >= 0.0);
        assert!(bounded.top >= 24.0);
        assert!(bounded.left + bounded.width <= 800.0 + 1e-6);
        assert!(bounded.top + bounded.height <= 600.0 - 40.0 + 1e-6);
    }

    #[test]
    fn speaker_color_is_deterministic_hex() {
        let c1 = caption_speaker_color_hex("旁白".into());
        let c2 = caption_speaker_color_hex(" 旁白 ".into());
        assert_eq!(c1, c2);
        assert!(c1.starts_with('#') && c1.len() == 7);
    }

    #[test]
    fn caption_custom_backdrop_sanitizes_and_tracks_image_reference() {
        let dir = TempDir::new();
        let core = YuyueCore::open(dir.path().to_string_lossy().into_owned(), "win-1".into(), "Windows".into()).unwrap();
        let png = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0];
        let file = core.import_paper_image(png).unwrap();

        // Reject unsafe traversal path and invalid hex; strip orphan image params.
        let mut bad = core.caption_settings().unwrap();
        bad.style_params_json = r#"{"bgColor":"not-a-hex","bgImage":"../evil.png","bgImageMode":"tile","bgImageOpacity":0.5,"bgTextTheme":"auto"}"#.into();
        core.set_caption_settings(bad).unwrap();
        assert_eq!(core.caption_settings().unwrap().style_params_json, "{}");

        // Save valid custom color + imported image + mode/opacity/polarity.
        let mut ok = core.caption_settings().unwrap();
        ok.style_params_json = format!(
            r##"{{"bgColor":"#243242","bgImage":"{file}","bgImageMode":"tile","bgImageOpacity":0.627,"bgTextTheme":"light"}}"##
        );
        core.set_caption_settings(ok).unwrap();
        let got = core.caption_settings().unwrap();
        let parsed: Value = serde_json::from_str(&got.style_params_json).unwrap();
        assert_eq!(parsed["bgColor"], "#243242");
        assert_eq!(parsed["bgImage"], file);
        assert_eq!(parsed["bgImageMode"], "tile");
        assert_eq!(parsed["bgImageOpacity"], 0.63);
        assert_eq!(parsed["bgTextTheme"], "light");

        let refs = crate::paper::referenced_paper_images(&lock(&core.store)).unwrap();
        assert!(refs.contains(&file), "caption bgImage must be retained by sync & snapshots");
    }

    #[test]
    fn caption_island_params_normalize_and_sync_across_devices() {
        let d1 = TempDir::new();
        let d2 = TempDir::new();
        let a = YuyueCore::open(d1.path().to_string_lossy().into_owned(), "mac".into(), "macOS".into()).unwrap();
        let b = YuyueCore::open(d2.path().to_string_lossy().into_owned(), "win".into(), "Windows".into()).unwrap();

        // Invalid or default island params strip cleanly back to `{}`.
        let mut bad = a.caption_settings().unwrap();
        bad.style_params_json = r#"{"presentationMode":"card","islandShape":"weird","islandCompact":"lyrics","islandHoverExpand":true,"islandMaxDodge":"nope"}"#.into();
        a.set_caption_settings(bad).unwrap();
        assert_eq!(a.caption_settings().unwrap().style_params_json, "{}");

        // Non-default island settings normalize cleanly and sync across devices.
        let mut ok = a.caption_settings().unwrap();
        ok.style_params_json = r#"{"presentationMode":" ISLAND ","islandShape":"floating","islandCompact":"minimal","islandHoverExpand":false,"islandMaxDodge":false}"#.into();
        a.set_caption_settings(ok).unwrap();

        let vb = b.sync_version().unwrap();
        let delta = a.export_changes(vb).unwrap();
        b.import_changes(delta).unwrap();

        let got = b.caption_settings().unwrap();
        let parsed: Value = serde_json::from_str(&got.style_params_json).unwrap();
        assert_eq!(parsed["presentationMode"], "island");
        assert_eq!(parsed["islandShape"], "floating");
        assert_eq!(parsed["islandCompact"], "minimal");
        assert_eq!(parsed["islandHoverExpand"], false);
        assert_eq!(parsed["islandMaxDodge"], false);
    }
}
