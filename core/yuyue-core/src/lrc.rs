//! LRC subtitle formatting and exact MPEG audio (MP3) framing helpers shared across all platforms.
//!
//! Used both for exporting chapter text-to-speech audio + synchronized `.lrc` lyrics and for
//! exporting podcast episode transcripts to standard / enhanced `.lrc` files.

/// One timed word inside an Enhanced LRC line (`<mm:ss.xx>word`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LrcWord {
    pub text: String,
    pub start_ms: u64,
}

/// One timed sentence / lyric line for LRC export.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LrcLine {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
    #[uniffi(default = None)]
    pub translation: Option<String>,
    #[uniffi(default = [])]
    pub words: Vec<LrcWord>,
}

/// Optional ID3-style header metadata emitted at the top of an `.lrc` file.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct LrcMeta {
    #[uniffi(default = None)]
    pub title: Option<String>,
    #[uniffi(default = None)]
    pub artist: Option<String>,
    #[uniffi(default = None)]
    pub album: Option<String>,
}

/// Raw MPEG audio frames stripped of ID3/Xing headers alongside exact summed duration in ms.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Mp3ChunkInfo {
    pub frames: Vec<u8>,
    pub duration_ms: u64,
}

/// Formats `[mm:ss.xx]` (centisecond resolution, standard LRC).
fn format_tag(ms: u64, open: char, close: char) -> String {
    let cs = (ms + 5) / 10;
    let mins = cs / 6000;
    let secs = (cs / 100) % 60;
    let frac = cs % 100;
    format!("{open}{mins:02}:{secs:02}.{frac:02}{close}")
}

fn sanitize_single_line(s: &str) -> String {
    s.replace(['\r', '\n'], " ").split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Formats timed lines into a standard (or word-timed Enhanced) `.lrc` document.
#[uniffi::export]
pub fn format_lrc(lines: Vec<LrcLine>, meta: LrcMeta, enhanced: bool) -> String {
    let mut out = String::new();
    let push_meta = |out: &mut String, tag: &str, value: &Option<String>| {
        if let Some(v) = value.as_deref().map(sanitize_single_line).filter(|s| !s.is_empty()) {
            out.push('[');
            out.push_str(tag);
            out.push(':');
            out.push_str(&v);
            out.push_str("]\n");
        }
    };
    push_meta(&mut out, "ti", &meta.title);
    push_meta(&mut out, "ar", &meta.artist);
    push_meta(&mut out, "al", &meta.album);
    out.push_str("[by:语阅 Yuyue]\n");
    if !lines.is_empty() {
        out.push('\n');
    }

    for line in lines {
        let text = sanitize_single_line(&line.text);
        if text.is_empty() {
            continue;
        }
        let stamp = format_tag(line.start_ms, '[', ']');
        out.push_str(&stamp);
        if enhanced && !line.words.is_empty() {
            let mut first = true;
            for w in &line.words {
                let wt = sanitize_single_line(&w.text);
                if wt.is_empty() {
                    continue;
                }
                if !first {
                    out.push(' ');
                }
                first = false;
                out.push_str(&format_tag(w.start_ms, '<', '>'));
                out.push_str(&wt);
            }
            if first {
                out.push_str(&text);
            }
        } else {
            out.push_str(&text);
        }
        out.push('\n');

        if let Some(tr) = line.translation.as_deref().map(sanitize_single_line).filter(|s| !s.is_empty()) {
            out.push_str(&stamp);
            out.push_str(&tr);
            out.push('\n');
        }
    }
    out
}

/// Strips ID3v2 / ID3v1 tags and leading Xing/Info/VBRI header frames from an MP3 buffer and
/// computes the exact summed duration of the retained MPEG audio frames in milliseconds.
#[uniffi::export]
pub fn strip_mp3_metadata_and_duration(bytes: Vec<u8>) -> Mp3ChunkInfo {
    if bytes.is_empty() {
        return Mp3ChunkInfo { frames: Vec::new(), duration_ms: 0 };
    }

    let mut start = 0usize;
    // Skip one or more leading ID3v2 headers.
    while start + 10 <= bytes.len() && &bytes[start..start + 3] == b"ID3" {
        let size = (((bytes[start + 6] & 0x7F) as usize) << 21)
            | (((bytes[start + 7] & 0x7F) as usize) << 14)
            | (((bytes[start + 8] & 0x7F) as usize) << 7)
            | ((bytes[start + 9] & 0x7F) as usize);
        let footer = if (bytes[start + 5] & 0x10) != 0 { 10 } else { 0 };
        let next = start.saturating_add(10).saturating_add(size).saturating_add(footer);
        if next > bytes.len() {
            break;
        }
        start = next;
    }

    let mut end = bytes.len();
    // Strip trailing ID3v1 tag if present.
    if end >= start + 128 && &bytes[end - 128..end - 125] == b"TAG" {
        end -= 128;
    }

    let slice = &bytes[start..end];
    let mut frames = Vec::with_capacity(slice.len());
    let mut total_us: u64 = 0;
    let mut i = 0usize;
    let mut saw_audio = false;

    while i + 4 <= slice.len() {
        if let Some(info) = parse_mpeg_frame_header(&slice[i..]) {
            if i + info.frame_len <= slice.len() {
                let frame = &slice[i..i + info.frame_len];
                if !saw_audio && is_vbr_metadata_frame(frame) {
                    i += info.frame_len;
                    continue;
                }
                saw_audio = true;
                frames.extend_from_slice(frame);
                total_us = total_us.saturating_add(
                    (info.samples as u64 * 1_000_000) / (info.sample_rate as u64),
                );
                i += info.frame_len;
                continue;
            }
        }
        i += 1;
    }

    // Fallback if input wasn't standard MPEG frames (keep stripped payload untouched).
    if frames.is_empty() {
        return Mp3ChunkInfo { frames: slice.to_vec(), duration_ms: 0 };
    }

    Mp3ChunkInfo {
        frames,
        duration_ms: (total_us + 500) / 1000,
    }
}

struct FrameHeaderInfo {
    frame_len: usize,
    samples: u32,
    sample_rate: u32,
}

fn parse_mpeg_frame_header(b: &[u8]) -> Option<FrameHeaderInfo> {
    if b.len() < 4 || b[0] != 0xFF || (b[1] & 0xE0) != 0xE0 {
        return None;
    }
    let version_bits = (b[1] >> 3) & 0x03;
    let layer_bits = (b[1] >> 1) & 0x03;
    let bitrate_idx = ((b[2] >> 4) & 0x0F) as usize;
    let sr_idx = ((b[2] >> 2) & 0x03) as usize;
    let padding = ((b[2] >> 1) & 0x01) as usize;

    // Reject reserved version (01), reserved layer (00), free/bad bitrate (0, 15), reserved SR (3).
    if version_bits == 1 || layer_bits == 0 || bitrate_idx == 0 || bitrate_idx == 15 || sr_idx == 3 {
        return None;
    }

    // Sample rates for MPEG1 (3), MPEG2 (2), MPEG2.5 (0).
    let sr_table: [u32; 3] = match version_bits {
        3 => [44100, 48000, 32000],
        2 => [22050, 24000, 16000],
        0 => [11025, 12000, 8000],
        _ => return None,
    };
    let sample_rate = sr_table[sr_idx];

    // Bitrates in kbps.
    const V1_L1: [u32; 16] = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448, 0];
    const V1_L2: [u32; 16] = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0];
    const V1_L3: [u32; 16] = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];
    const V2_L1: [u32; 16] = [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256, 0];
    const V2_L23: [u32; 16] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0];

    let bitrate_kbps = match (version_bits == 3, layer_bits) {
        (true, 3) => V1_L1[bitrate_idx],
        (true, 2) => V1_L2[bitrate_idx],
        (true, 1) => V1_L3[bitrate_idx],
        (false, 3) => V2_L1[bitrate_idx],
        (false, 2 | 1) => V2_L23[bitrate_idx],
        _ => return None,
    };
    if bitrate_kbps == 0 {
        return None;
    }

    let (samples, frame_len) = match layer_bits {
        3 => (384u32, (((12 * bitrate_kbps * 1000) / sample_rate) as usize + padding) * 4),
        2 => (1152u32, ((144 * bitrate_kbps * 1000) / sample_rate) as usize + padding),
        1 => {
            let samples = if version_bits == 3 { 1152u32 } else { 576u32 };
            let coef = if version_bits == 3 { 144 } else { 72 };
            (samples, ((coef * bitrate_kbps * 1000) / sample_rate) as usize + padding)
        }
        _ => return None,
    };
    if frame_len < 4 {
        return None;
    }

    Some(FrameHeaderInfo { frame_len, samples, sample_rate })
}

fn is_vbr_metadata_frame(frame: &[u8]) -> bool {
    if frame.len() < 40 {
        return false;
    }
    let search_end = frame.len().min(48);
    let head = &frame[4..search_end];
    head.windows(4).any(|w| w == b"Xing" || w == b"Info" || w == b"VBRI")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_standard_and_enhanced_bilingual_lrc() {
        let lines = vec![
            LrcLine {
                start_ms: 1250,
                end_ms: 3500,
                text: "Hello world\nagain".into(),
                translation: Some("你好世界".into()),
                words: vec![
                    LrcWord { text: "Hello".into(), start_ms: 1250 },
                    LrcWord { text: "world".into(), start_ms: 1850 },
                ],
            },
            LrcLine {
                start_ms: 65_400,
                end_ms: 68_000,
                text: "Second line".into(),
                translation: None,
                words: vec![],
            },
        ];
        let meta = LrcMeta {
            title: Some("Chapter 1".into()),
            artist: Some("Author".into()),
            album: Some("Book".into()),
        };

        let std_lrc = format_lrc(lines.clone(), meta.clone(), false);
        assert!(std_lrc.contains("[ti:Chapter 1]\n[ar:Author]\n[al:Book]\n[by:语阅 Yuyue]\n"));
        assert!(std_lrc.contains("[00:01.25]Hello world again\n[00:01.25]你好世界\n"));
        assert!(std_lrc.contains("[01:05.40]Second line\n"));

        let enh_lrc = format_lrc(lines, meta, true);
        assert!(enh_lrc.contains("[00:01.25]<00:01.25>Hello <00:01.85>world\n"));
    }

    #[test]
    fn strips_id3_and_computes_exact_mp3_frame_duration() {
        // MPEG-2 Layer III, 48 kbps, 24000 Hz, no padding:
        // header: 0xFF, 0xF3 (sync + MPEG2 + Layer3 + no CRC), 0x64 (bitrate_idx=6 -> 48kbps, sr_idx=1 -> 24000Hz), 0xC4 (mono)
        // frame_len = (72 * 48000) / 24000 = 144 bytes; samples = 576 -> 24 ms per frame.
        let mut frame = vec![0u8; 144];
        frame[0] = 0xFF;
        frame[1] = 0xF3;
        frame[2] = 0x64;
        frame[3] = 0xC4;

        let mut payload = Vec::new();
        // Leading 14-byte ID3v2 header (4 bytes body).
        payload.extend_from_slice(&[b'I', b'D', b'3', 3, 0, 0, 0, 0, 0, 4, 1, 2, 3, 4]);
        // Two valid audio frames (48 ms total).
        payload.extend_from_slice(&frame);
        payload.extend_from_slice(&frame);
        // Trailing 128-byte ID3v1 tag.
        let mut id3v1 = vec![0u8; 128];
        id3v1[0..3].copy_from_slice(b"TAG");
        payload.extend_from_slice(&id3v1);

        let info = strip_mp3_metadata_and_duration(payload);
        assert_eq!(info.frames.len(), 288);
        assert_eq!(info.duration_ms, 48);
    }
}
