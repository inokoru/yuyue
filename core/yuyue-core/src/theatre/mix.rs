//! Lightweight deterministic Rust scene mixer for `L2Sequential` fallback (and any multi-clip
//! scene assembly):
//! - Linear resamples all clips to `target_rate` (default 24 kHz)
//! - Levels active speech to -18 LUFS via `cast::audio::polish_pcm`
//! - Applies subtle intimacy EQ (`cast::audio::apply_inner_thought_filter`) for `InnerOs`
//! - Supports rapid dialogue overlap (`overlap_prev_ms <= 150ms`) with smooth additive crossfade
//!   and soft brickwall limiting
//! - Emits exact per-event `[start_ms, end_ms]` anchors for `跳回原文` jump-back

use crate::cast::audio::{apply_inner_thought_filter, polish_pcm, resample_mono};

use super::{TheatreEventKind, TheatreEventTiming, TheatreMixClip, TheatreMixOutput};

const LIMITER_CEILING: f32 = 0.891_250_9;

fn soft_limit(v: f32) -> f32 {
    let knee = LIMITER_CEILING * 0.8;
    if v.abs() > knee {
        let excess = (v.abs() - knee) / (LIMITER_CEILING - knee);
        (v.signum() * (knee + (LIMITER_CEILING - knee) * excess.tanh()))
            .clamp(-LIMITER_CEILING, LIMITER_CEILING)
    } else {
        v.clamp(-LIMITER_CEILING, LIMITER_CEILING)
    }
}

/// Mixes ordered scene clips into a single leveled mono PCM buffer with per-event timeline timings.
pub fn mix_scene_clips(clips: &[TheatreMixClip], target_rate: u32) -> TheatreMixOutput {
    let rate = if target_rate == 0 { 24_000 } else { target_rate };
    let mut out: Vec<f32> = Vec::new();
    let mut timings: Vec<TheatreEventTiming> = Vec::with_capacity(clips.len());

    for clip in clips {
        if clip.kind == TheatreEventKind::Pause || clip.samples.is_empty() {
            let start_ms = ((out.len() as u64 * 1000) / rate as u64) as u32;
            let pause_ms = clip.pause_after_ms.min(2_500);
            let pause_samples = ((rate as u64 * pause_ms as u64) / 1000) as usize;
            out.resize(out.len() + pause_samples, 0.0);
            let end_ms = ((out.len() as u64 * 1000) / rate as u64) as u32;
            timings.push(TheatreEventTiming {
                event_index: clip.event_index,
                source_sentence: clip.source_sentence,
                start_ms,
                end_ms,
            });
            continue;
        }

        let resampled = if clip.rate == rate {
            clip.samples.clone()
        } else {
            resample_mono(&clip.samples, clip.rate, rate)
        };
        let mut polished = polish_pcm(&resampled, rate, 0);
        if clip.kind == TheatreEventKind::InnerOs {
            apply_inner_thought_filter(&mut polished.samples, rate);
        }
        let body = &polished.samples;
        if body.is_empty() {
            continue;
        }

        // Clamp rapid dialogue overlap to <= 150ms and <= 35% of either clip.
        let req_overlap = ((rate as u64 * clip.overlap_prev_ms.min(150) as u64) / 1000) as usize;
        let overlap = req_overlap.min(out.len() / 3).min(body.len() / 3);
        let start_idx = out.len().saturating_sub(overlap);
        let start_ms = ((start_idx as u64 * 1000) / rate as u64) as u32;

        // Crossfade/mix the overlap region smoothly with soft limiting.
        for i in 0..overlap {
            let mixed = out[start_idx + i] + body[i];
            out[start_idx + i] = soft_limit(mixed);
        }
        if overlap < body.len() {
            out.extend_from_slice(&body[overlap..]);
        }

        let end_ms = ((out.len() as u64 * 1000) / rate as u64) as u32;
        timings.push(TheatreEventTiming {
            event_index: clip.event_index,
            source_sentence: clip.source_sentence,
            start_ms,
            end_ms,
        });

        let pause_ms = clip.pause_after_ms.min(2_500);
        if pause_ms > 0 {
            let pause_samples = ((rate as u64 * pause_ms as u64) / 1000) as usize;
            out.resize(out.len() + pause_samples, 0.0);
        }
    }

    let duration_ms = ((out.len() as u64 * 1000) / rate as u64) as u32;
    TheatreMixOutput {
        samples: out,
        rate,
        duration_ms,
        timings,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;

    fn sine(rate: u32, secs: f32, freq: f32, amp: f32) -> Vec<f32> {
        let n = (rate as f32 * secs) as usize;
        (0..n)
            .map(|i| amp * (2.0 * PI * freq * i as f32 / rate as f32).sin())
            .collect()
    }

    #[test]
    fn mixes_normal_inner_os_and_overlap_with_accurate_timings() {
        let clips = vec![
            TheatreMixClip {
                event_index: 0,
                kind: TheatreEventKind::Dialogue,
                samples: sine(24_000, 0.6, 300.0, 0.15),
                rate: 24_000,
                pause_after_ms: 0,
                overlap_prev_ms: 0,
                source_sentence: 1,
            },
            TheatreMixClip {
                event_index: 1,
                kind: TheatreEventKind::Dialogue,
                samples: sine(24_000, 0.6, 440.0, 0.15),
                rate: 24_000,
                pause_after_ms: 200,
                overlap_prev_ms: 120,
                source_sentence: 2,
            },
            TheatreMixClip {
                event_index: 2,
                kind: TheatreEventKind::InnerOs,
                samples: sine(48_000, 0.5, 500.0, 0.25),
                rate: 48_000,
                pause_after_ms: 0,
                overlap_prev_ms: 0,
                source_sentence: 3,
            },
        ];

        let mixed = mix_scene_clips(&clips, 24_000);
        assert_eq!(mixed.rate, 24_000);
        assert_eq!(mixed.timings.len(), 3);
        // Clip 1 overlaps clip 0 by ~120ms so its start_ms < clip 0's end_ms.
        assert!(mixed.timings[1].start_ms < mixed.timings[0].end_ms);
        assert_eq!(mixed.timings[2].source_sentence, 3);
        assert!(mixed.samples.iter().all(|s| s.is_finite() && s.abs() <= LIMITER_CEILING + 1e-5));
        assert!(mixed.duration_ms > 1_400 && mixed.duration_ms < 2_000);
    }
}
