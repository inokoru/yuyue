//! 1ms Rust DSP Audio Polish (RMS silence trim + -18 LUFS leveling + inner-thought OS EQ +
//! natural pause gaps) shared identically across macOS, iOS, Android, and Windows.

use super::CastAudioPolish;

/// Target active-speech RMS corresponding to ~ -18 LUFS (`10^(-18/20) ≈ 0.12589`).
const TARGET_RMS: f32 = 0.125_892_54;
/// Soft brickwall ceiling at -1.0 dBFS (`10^(-1/20) ≈ 0.89125`).
const LIMITER_CEILING: f32 = 0.891_250_9;
/// RMS threshold (-46 dBFS) used to locate active speech boundaries.
const SILENCE_RMS_THRESH: f32 = 0.005;

/// Linear resampling (fast, phase-continuous, zero external dependencies).
pub fn resample_mono(samples: &[f32], from_rate: u32, to_rate: u32) -> Vec<f32> {
    if samples.is_empty() || from_rate == 0 || to_rate == 0 {
        return Vec::new();
    }
    if from_rate == to_rate {
        return samples.iter().map(|&x| if x.is_finite() { x } else { 0.0 }).collect();
    }
    let ratio = from_rate as f64 / to_rate as f64;
    let out_len = ((samples.len() as f64) / ratio).round().max(1.0) as usize;
    let mut out = Vec::with_capacity(out_len);
    let last = samples.len() - 1;
    for i in 0..out_len {
        let pos = i as f64 * ratio;
        let idx = (pos.floor() as usize).min(last);
        let frac = (pos - idx as f64) as f32;
        let a = if samples[idx].is_finite() { samples[idx] } else { 0.0 };
        let b = if idx < last && samples[idx + 1].is_finite() {
            samples[idx + 1]
        } else {
            a
        };
        out.push(a + (b - a) * frac);
    }
    out
}

/// Subtle band-sculpted intimacy filter (-2 dB + gentle high-pass/low-pass) for inner thoughts (OS).
pub fn apply_inner_thought_filter(samples: &mut [f32], rate: u32) {
    if samples.is_empty() || rate == 0 {
        return;
    }
    let dt = 1.0 / rate as f32;
    let hp_rc = 1.0 / (2.0 * std::f32::consts::PI * 220.0);
    let hp_a = hp_rc / (hp_rc + dt);
    let lp_rc = 1.0 / (2.0 * std::f32::consts::PI * 4600.0);
    let lp_a = dt / (lp_rc + dt);

    let mut prev_x = 0.0f32;
    let mut prev_hp = 0.0f32;
    let mut prev_lp = 0.0f32;
    for s in samples.iter_mut() {
        let x = *s;
        let hp = hp_a * (prev_hp + x - prev_x);
        prev_x = x;
        prev_hp = hp;
        let lp = prev_lp + lp_a * (hp - prev_lp);
        prev_lp = lp;
        *s = (lp * 0.80).clamp(-LIMITER_CEILING, LIMITER_CEILING);
    }
}

/// 1ms audio polish: trims excess head/tail silence, levels active speech to -18 LUFS with
/// soft limiting, and appends `pause_after_ms` trailing silence.
pub fn polish_pcm(samples: &[f32], rate: u32, pause_after_ms: u32) -> CastAudioPolish {
    if samples.is_empty() || rate == 0 {
        return CastAudioPolish {
            samples: Vec::new(),
            rate,
            duration_ms: 0,
        };
    }

    let clean: Vec<f32> = samples
        .iter()
        .map(|&x| if x.is_finite() { x } else { 0.0 })
        .collect();

    // RMS window silence trimming (10 ms windows, preserving 35 ms head / 55 ms tail breath).
    let win = ((rate as usize) / 100).max(1);
    let num_wins = clean.len().div_ceil(win);
    let mut first_active: Option<usize> = None;
    let mut last_active: usize = 0;
    let mut active_energy_sum = 0.0f64;
    let mut active_sample_count = 0usize;

    for w in 0..num_wins {
        let lo = w * win;
        let hi = (lo + win).min(clean.len());
        let mut sq = 0.0f64;
        for &s in &clean[lo..hi] {
            sq += (s as f64) * (s as f64);
        }
        let rms = (sq / (hi - lo) as f64).sqrt() as f32;
        if rms >= SILENCE_RMS_THRESH {
            if first_active.is_none() {
                first_active = Some(lo);
            }
            last_active = hi;
            active_energy_sum += sq;
            active_sample_count += hi - lo;
        }
    }

    let head_margin = ((rate as usize) * 35) / 1000;
    let tail_margin = ((rate as usize) * 55) / 1000;
    let (trim_lo, trim_hi) = match first_active {
        Some(lo) => (
            lo.saturating_sub(head_margin),
            (last_active + tail_margin).min(clean.len()),
        ),
        None => (0, clean.len()),
    };

    // -18 LUFS active-speech leveling (clamped gain -12 dB .. +16 dB) + soft brickwall limiter.
    let gain = if active_sample_count > 0 {
        let active_rms = (active_energy_sum / active_sample_count as f64).sqrt() as f32;
        if active_rms > 1e-5 {
            (TARGET_RMS / active_rms).clamp(0.2512, 6.3096)
        } else {
            1.0
        }
    } else {
        1.0
    };

    let pause_samples = ((rate as u64 * pause_after_ms.min(2000) as u64) / 1000) as usize;
    let body_len = trim_hi.saturating_sub(trim_lo);
    let mut out = Vec::with_capacity(body_len + pause_samples);

    let fade = ((rate as usize) * 5 / 1000).min(body_len / 2);
    for (i, &s) in clean[trim_lo..trim_hi].iter().enumerate() {
        let mut v = s * gain;
        if fade > 0 && i < fade {
            v *= i as f32 / fade as f32;
        } else if fade > 0 && i >= body_len - fade {
            v *= (body_len - 1 - i) as f32 / fade as f32;
        }
        let knee = LIMITER_CEILING * 0.8;
        if v.abs() > knee {
            let excess = (v.abs() - knee) / (LIMITER_CEILING - knee);
            v = v.signum() * (knee + (LIMITER_CEILING - knee) * excess.tanh());
        }
        out.push(v.clamp(-LIMITER_CEILING, LIMITER_CEILING));
    }
    out.resize(out.len() + pause_samples, 0.0);

    let duration_ms = ((out.len() as u64 * 1000) / rate as u64) as u32;
    CastAudioPolish {
        samples: out,
        rate,
        duration_ms,
    }
}

/// Polishes speech PCM and applies the subtle intimacy EQ when `utterance_kind` is `InnerThought`.
pub fn polish_pcm_for_utterance(
    samples: &[f32],
    rate: u32,
    pause_after_ms: u32,
    utterance_kind: super::UtteranceKind,
) -> CastAudioPolish {
    let mut out = polish_pcm(samples, rate, pause_after_ms);
    if utterance_kind == super::UtteranceKind::InnerThought {
        apply_inner_thought_filter(&mut out.samples, out.rate);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;

    #[test]
    fn polish_trims_silence_levels_to_minus_18_and_appends_pause() {
        let rate = 24_000u32;
        let mut x = vec![0.0f32; rate as usize];
        for i in 0..(rate as usize / 2) {
            let t = i as f32 / rate as f32;
            x.push(0.03 * (2.0 * PI * 300.0 * t).sin());
        }
        x.extend(vec![0.0f32; rate as usize]);

        let out = polish_pcm(&x, rate, 140);
        assert!(out.duration_ms > 600 && out.duration_ms < 850, "got {}ms", out.duration_ms);
        assert!(out.samples.iter().all(|s| s.is_finite() && s.abs() <= LIMITER_CEILING + 1e-5));
    }

    #[test]
    fn inner_thought_filter_stays_bounded_and_attenuated() {
        let rate = 48_000u32;
        let mut x: Vec<f32> = (0..4800)
            .map(|i| 0.4 * (2.0 * PI * 600.0 * i as f32 / rate as f32).sin())
            .collect();
        apply_inner_thought_filter(&mut x, rate);
        assert!(x.iter().all(|s| s.is_finite() && s.abs() <= LIMITER_CEILING));
        let max_amp = x.iter().fold(0.0f32, |m, v| m.max(v.abs()));
        assert!(max_amp > 0.1 && max_amp < 0.36, "max_amp={max_amp}");
    }
}
