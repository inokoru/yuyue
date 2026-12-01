//! Sentence-by-sentence (逐句朗读) playback state machine & floating capsule geometry.
//!
//! Kept in `yuyue-core` (Layer 0) so macOS, iOS, Android and Windows share identical rules for:
//! - End-of-sentence transitions (sleep timer > step-by-sentence pause > single/range loop > advance)
//! - Control semantics (true play/pause mid-sentence, replay from start after sentence end,
//!   next/previous always jumping and playing immediately in step mode, media-key mapping)
//! - Smart Rewind suppression in step mode
//! - Draggable vertical capsule normalized ratio persistence, boundary clamping, and 5 px drag slop.

/// Default horizontal ratio (center) for the floating vertical step capsule.
pub const DEFAULT_CAPSULE_X_RATIO: f64 = 0.5;
/// Default vertical ratio (lower-middle) for the floating vertical step capsule.
pub const DEFAULT_CAPSULE_Y_RATIO: f64 = 0.72;
/// Minimum pointer movement (in logical pixels / dp / pt) to classify as a drag rather than a tap.
pub const CAPSULE_DRAG_THRESHOLD_PX: f64 = 5.0;

/// Playback cursor state as seen by sentence-level controls.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SentencePlayState {
    Stopped,
    Loading,
    Playing,
    /// Paused partway through a sentence (true pause/resume).
    PausedMid,
    /// Paused at the end of a finished sentence (cursor & highlight remain on that sentence).
    PausedAtEnd,
}

/// Decision when the current sentence finishes speaking.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum StepEndOutcome {
    /// Sleep timer fired while looping: pause at loop target.
    SleepAtLoop,
    /// Sleep timer fired in continuous mode: pause at next sentence (or done if at end).
    SleepAtNext,
    /// Sleep timer fired in step mode: pause in place at done sentence.
    SleepAtDone,
    /// Step-by-sentence mode: pause in place (`PausedAtEnd`) with highlight on done sentence.
    PauseAtDone,
    /// Loop mode: restart from loop target (current sentence or range start).
    LoopBack,
    /// Continuous playback: move to the next sentence.
    Advance,
}

/// Logical user / keyboard / media-session control inputs.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum StepControlInput {
    PlayPause,
    Play,
    Pause,
    Next,
    Previous,
    ReplayCurrent,
    FinishCurrent,
    MediaNext,
    MediaPrevious,
}

/// Concrete player action produced by `playback_control_action`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum StepControlAction {
    NoOp,
    PauseMid,
    ResumeMid,
    ReplayCurrent,
    FinishCurrent,
    NextAndPlay,
    NextStayPaused,
    PreviousAndPlay,
    PreviousStayPaused,
    StartFromScreen,
    MarkHeard,
}

/// Clamped pixel center + normalized ratio `[0.0, 1.0]` within the safe draggable span.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Record)]
pub struct CapsulePosition {
    pub x_ratio: f64,
    pub y_ratio: f64,
    pub center_x: f64,
    pub center_y: f64,
}

/// Decides what happens immediately after a sentence finishes speaking.
///
/// Priority:
/// 1. Active sleep timer (already triggered for this sentence boundary)
/// 2. Step-by-sentence mode (`PauseAtDone`, keeping highlight on sentence N)
/// 3. Single-sentence or range loop (`LoopBack` when wrapping)
/// 4. Continuous advance (`Advance`)
#[uniffi::export]
pub fn playback_after_sentence_end(
    step_mode: bool,
    sleep_triggered: bool,
    loop_enabled: bool,
    loop_wraps: bool,
) -> StepEndOutcome {
    if sleep_triggered {
        if loop_enabled && loop_wraps {
            StepEndOutcome::SleepAtLoop
        } else if step_mode {
            StepEndOutcome::SleepAtDone
        } else {
            StepEndOutcome::SleepAtNext
        }
    } else if step_mode {
        StepEndOutcome::PauseAtDone
    } else if loop_enabled && loop_wraps {
        StepEndOutcome::LoopBack
    } else {
        StepEndOutcome::Advance
    }
}

/// Decides the player action for a UI button, keyboard shortcut, or media-session key.
///
/// Key guarantees for step-by-sentence mode (Issue #137):
/// - `Next` / `Previous` / `MediaNext` / `MediaPrevious`: always jump & immediately play,
///   whether currently playing or paused.
/// - `PlayPause`: true pause/resume mid-sentence; replays current sentence from start when
///   already paused at sentence end (`PausedAtEnd`).
/// - `Play`: resumes mid-sentence; replays current sentence from start when `PausedAtEnd`
///   or already playing in step mode.
/// - `FinishCurrent` (`→` key): stops current sentence cleanly at `PausedAtEnd` on sentence N.
/// - `MediaNext`: in step mode maps to `NextAndPlay` even when `headphone_marks_heard` is true.
#[uniffi::export]
pub fn playback_control_action(
    state: SentencePlayState,
    step_mode: bool,
    input: StepControlInput,
    headphone_marks_heard: bool,
) -> StepControlAction {
    match input {
        StepControlInput::PlayPause => match state {
            SentencePlayState::Stopped => StepControlAction::StartFromScreen,
            SentencePlayState::Loading | SentencePlayState::Playing => StepControlAction::PauseMid,
            SentencePlayState::PausedMid => StepControlAction::ResumeMid,
            SentencePlayState::PausedAtEnd => StepControlAction::ReplayCurrent,
        },
        StepControlInput::Play => match state {
            SentencePlayState::Stopped => StepControlAction::StartFromScreen,
            SentencePlayState::PausedMid => StepControlAction::ResumeMid,
            SentencePlayState::PausedAtEnd => StepControlAction::ReplayCurrent,
            SentencePlayState::Loading | SentencePlayState::Playing => {
                if step_mode {
                    StepControlAction::ReplayCurrent
                } else {
                    StepControlAction::NoOp
                }
            }
        },
        StepControlInput::Pause => match state {
            SentencePlayState::Loading | SentencePlayState::Playing => StepControlAction::PauseMid,
            SentencePlayState::Stopped | SentencePlayState::PausedMid | SentencePlayState::PausedAtEnd => {
                StepControlAction::NoOp
            }
        },
        StepControlInput::Next => match state {
            SentencePlayState::Stopped => StepControlAction::NoOp,
            SentencePlayState::Loading | SentencePlayState::Playing => StepControlAction::NextAndPlay,
            SentencePlayState::PausedMid | SentencePlayState::PausedAtEnd => {
                if step_mode {
                    StepControlAction::NextAndPlay
                } else {
                    StepControlAction::NextStayPaused
                }
            }
        },
        StepControlInput::Previous | StepControlInput::MediaPrevious => match state {
            SentencePlayState::Stopped => StepControlAction::NoOp,
            SentencePlayState::Loading | SentencePlayState::Playing => StepControlAction::PreviousAndPlay,
            SentencePlayState::PausedMid | SentencePlayState::PausedAtEnd => {
                if step_mode {
                    StepControlAction::PreviousAndPlay
                } else {
                    StepControlAction::PreviousStayPaused
                }
            }
        },
        StepControlInput::ReplayCurrent => match state {
            SentencePlayState::Stopped => StepControlAction::StartFromScreen,
            SentencePlayState::Loading
            | SentencePlayState::Playing
            | SentencePlayState::PausedMid
            | SentencePlayState::PausedAtEnd => StepControlAction::ReplayCurrent,
        },
        StepControlInput::FinishCurrent => match state {
            SentencePlayState::Loading | SentencePlayState::Playing | SentencePlayState::PausedMid => {
                StepControlAction::FinishCurrent
            }
            SentencePlayState::Stopped | SentencePlayState::PausedAtEnd => StepControlAction::NoOp,
        },
        StepControlInput::MediaNext => {
            if state == SentencePlayState::Stopped {
                return StepControlAction::NoOp;
            }
            if step_mode {
                StepControlAction::NextAndPlay
            } else if headphone_marks_heard {
                StepControlAction::MarkHeard
            } else {
                match state {
                    SentencePlayState::Loading | SentencePlayState::Playing => StepControlAction::NextAndPlay,
                    SentencePlayState::PausedMid | SentencePlayState::PausedAtEnd => StepControlAction::NextStayPaused,
                    SentencePlayState::Stopped => StepControlAction::NoOp,
                }
            }
        }
    }
}

/// Smart Rewind after a long pause is suppressed in step-by-sentence mode because pausing to
/// digest a sentence for minutes is intentional and should never jump back to the previous sentence.
#[uniffi::export]
pub fn playback_should_smart_rewind(
    step_mode: bool,
    enabled: bool,
    paused_seconds: f64,
    threshold_seconds: f64,
) -> bool {
    if step_mode || !enabled {
        return false;
    }
    paused_seconds.is_finite()
        && threshold_seconds.is_finite()
        && threshold_seconds >= 0.0
        && paused_seconds >= threshold_seconds
}

fn sanitize_ratio(v: f64, default: f64) -> f64 {
    if v.is_finite() { v.clamp(0.0, 1.0) } else { default }
}

fn bounds(viewport: f64, capsule: f64, inset_start: f64, inset_end: f64) -> (f64, f64) {
    let vw = if viewport.is_finite() && viewport > 0.0 { viewport } else { 0.0 };
    let cw = if capsule.is_finite() && capsule > 0.0 { capsule } else { 0.0 };
    let a = if inset_start.is_finite() && inset_start > 0.0 { inset_start } else { 0.0 };
    let b = if inset_end.is_finite() && inset_end > 0.0 { inset_end } else { 0.0 };
    let min_c = a + cw * 0.5;
    let max_c = vw - b - cw * 0.5;
    if max_c >= min_c {
        (min_c, max_c)
    } else {
        let mid = a + ((vw - a - b).max(0.0)) * 0.5;
        (mid, mid)
    }
}

/// Maps persisted normalized `(x_ratio, y_ratio)` into clamped viewport center coordinates
/// without edge snapping.
#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn capsule_position_from_ratio(
    x_ratio: f64,
    y_ratio: f64,
    viewport_w: f64,
    viewport_h: f64,
    capsule_w: f64,
    capsule_h: f64,
    inset_left: f64,
    inset_top: f64,
    inset_right: f64,
    inset_bottom: f64,
) -> CapsulePosition {
    let rx = sanitize_ratio(x_ratio, DEFAULT_CAPSULE_X_RATIO);
    let ry = sanitize_ratio(y_ratio, DEFAULT_CAPSULE_Y_RATIO);
    let (min_x, max_x) = bounds(viewport_w, capsule_w, inset_left, inset_right);
    let (min_y, max_y) = bounds(viewport_h, capsule_h, inset_top, inset_bottom);
    CapsulePosition {
        x_ratio: rx,
        y_ratio: ry,
        center_x: min_x + rx * (max_x - min_x),
        center_y: min_y + ry * (max_y - min_y),
    }
}

/// Applies a pointer drag delta `(dx, dy)` to a starting capsule center, clamping strictly
/// within the safe viewport content area (no edge snapping) and recomputing normalized ratios.
#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn capsule_position_after_drag(
    start_center_x: f64,
    start_center_y: f64,
    dx: f64,
    dy: f64,
    viewport_w: f64,
    viewport_h: f64,
    capsule_w: f64,
    capsule_h: f64,
    inset_left: f64,
    inset_top: f64,
    inset_right: f64,
    inset_bottom: f64,
) -> CapsulePosition {
    let (min_x, max_x) = bounds(viewport_w, capsule_w, inset_left, inset_right);
    let (min_y, max_y) = bounds(viewport_h, capsule_h, inset_top, inset_bottom);
    let sx = if start_center_x.is_finite() { start_center_x } else { min_x + DEFAULT_CAPSULE_X_RATIO * (max_x - min_x) };
    let sy = if start_center_y.is_finite() { start_center_y } else { min_y + DEFAULT_CAPSULE_Y_RATIO * (max_y - min_y) };
    let ddx = if dx.is_finite() { dx } else { 0.0 };
    let ddy = if dy.is_finite() { dy } else { 0.0 };
    let cx = (sx + ddx).clamp(min_x, max_x);
    let cy = (sy + ddy).clamp(min_y, max_y);
    let rx = if max_x > min_x { ((cx - min_x) / (max_x - min_x)).clamp(0.0, 1.0) } else { DEFAULT_CAPSULE_X_RATIO };
    let ry = if max_y > min_y { ((cy - min_y) / (max_y - min_y)).clamp(0.0, 1.0) } else { DEFAULT_CAPSULE_Y_RATIO };
    CapsulePosition { x_ratio: rx, y_ratio: ry, center_x: cx, center_y: cy }
}

/// Returns `true` when pointer displacement reaches or exceeds the 5 px drag threshold.
#[uniffi::export]
pub fn capsule_is_drag(dx: f64, dy: f64) -> bool {
    if !dx.is_finite() || !dy.is_finite() {
        return false;
    }
    dx * dx + dy * dy >= CAPSULE_DRAG_THRESHOLD_PX * CAPSULE_DRAG_THRESHOLD_PX
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sentence_end_prioritizes_sleep_then_step_then_loop() {
        assert_eq!(
            playback_after_sentence_end(true, false, false, false),
            StepEndOutcome::PauseAtDone
        );
        assert_eq!(
            playback_after_sentence_end(true, true, false, false),
            StepEndOutcome::SleepAtDone
        );
        assert_eq!(
            playback_after_sentence_end(false, true, true, true),
            StepEndOutcome::SleepAtLoop
        );
        assert_eq!(
            playback_after_sentence_end(false, true, false, false),
            StepEndOutcome::SleepAtNext
        );
        assert_eq!(
            playback_after_sentence_end(false, false, true, true),
            StepEndOutcome::LoopBack
        );
        assert_eq!(
            playback_after_sentence_end(false, false, true, false),
            StepEndOutcome::Advance
        );
        assert_eq!(
            playback_after_sentence_end(false, false, false, false),
            StepEndOutcome::Advance
        );
    }

    #[test]
    fn step_mode_control_semantics_match_spec() {
        // Play/Pause: true pause/resume mid-sentence, replay from start when paused at sentence end.
        assert_eq!(
            playback_control_action(SentencePlayState::Playing, true, StepControlInput::PlayPause, true),
            StepControlAction::PauseMid
        );
        assert_eq!(
            playback_control_action(SentencePlayState::PausedMid, true, StepControlInput::PlayPause, true),
            StepControlAction::ResumeMid
        );
        assert_eq!(
            playback_control_action(SentencePlayState::PausedAtEnd, true, StepControlInput::PlayPause, true),
            StepControlAction::ReplayCurrent
        );

        // Next & Previous always jump and play immediately in step mode, even when paused.
        for state in [
            SentencePlayState::Loading,
            SentencePlayState::Playing,
            SentencePlayState::PausedMid,
            SentencePlayState::PausedAtEnd,
        ] {
            assert_eq!(
                playback_control_action(state, true, StepControlInput::Next, true),
                StepControlAction::NextAndPlay
            );
            assert_eq!(
                playback_control_action(state, true, StepControlInput::Previous, true),
                StepControlAction::PreviousAndPlay
            );
            assert_eq!(
                playback_control_action(state, true, StepControlInput::MediaNext, true),
                StepControlAction::NextAndPlay
            );
            assert_eq!(
                playback_control_action(state, true, StepControlInput::MediaPrevious, true),
                StepControlAction::PreviousAndPlay
            );
        }

        // Continuous mode preserves stay-paused skip and headphone mark-heard.
        assert_eq!(
            playback_control_action(SentencePlayState::PausedMid, false, StepControlInput::Next, true),
            StepControlAction::NextStayPaused
        );
        assert_eq!(
            playback_control_action(SentencePlayState::Playing, false, StepControlInput::MediaNext, true),
            StepControlAction::MarkHeard
        );
        assert_eq!(
            playback_control_action(SentencePlayState::Playing, false, StepControlInput::MediaNext, false),
            StepControlAction::NextAndPlay
        );

        // Replay & FinishCurrent shortcuts.
        assert_eq!(
            playback_control_action(SentencePlayState::Playing, true, StepControlInput::ReplayCurrent, false),
            StepControlAction::ReplayCurrent
        );
        assert_eq!(
            playback_control_action(SentencePlayState::Playing, true, StepControlInput::FinishCurrent, false),
            StepControlAction::FinishCurrent
        );
        assert_eq!(
            playback_control_action(SentencePlayState::PausedAtEnd, true, StepControlInput::FinishCurrent, false),
            StepControlAction::NoOp
        );
    }

    #[test]
    fn smart_rewind_is_disabled_in_step_mode() {
        assert!(!playback_should_smart_rewind(true, true, 180.0, 90.0));
        assert!(playback_should_smart_rewind(false, true, 180.0, 90.0));
        assert!(!playback_should_smart_rewind(false, true, 30.0, 90.0));
        assert!(!playback_should_smart_rewind(false, false, 180.0, 90.0));
    }

    #[test]
    fn capsule_ratio_clamping_and_drag_threshold() {
        // Default center-lower position in a 390x844 phone viewport.
        let pos = capsule_position_from_ratio(0.5, 0.72, 390.0, 844.0, 56.0, 168.0, 12.0, 60.0, 12.0, 34.0);
        assert!((pos.center_x - 195.0).abs() < 1e-6);
        assert!((pos.x_ratio - 0.5).abs() < 1e-6);
        assert!((pos.y_ratio - 0.72).abs() < 1e-6);

        // Dragging past top-left boundary clamps without snapping elsewhere.
        let clamped = capsule_position_after_drag(
            pos.center_x, pos.center_y, -500.0, -900.0, 390.0, 844.0, 56.0, 168.0, 12.0, 60.0, 12.0, 34.0,
        );
        assert!((clamped.center_x - 40.0).abs() < 1e-6); // 12 + 28
        assert!((clamped.center_y - 144.0).abs() < 1e-6); // 60 + 84
        assert!((clamped.x_ratio - 0.0).abs() < 1e-6);
        assert!((clamped.y_ratio - 0.0).abs() < 1e-6);

        // Free drag into an interior point preserves exact ratio (no edge snap).
        let mid = capsule_position_after_drag(
            clamped.center_x, clamped.center_y, 77.5, 100.0, 390.0, 844.0, 56.0, 168.0, 12.0, 60.0, 12.0, 34.0,
        );
        assert!((mid.center_x - 117.5).abs() < 1e-6);
        assert!(mid.x_ratio > 0.2 && mid.x_ratio < 0.3);

        // Rotation preserves proportional placement within the new landscape bounds.
        let rotated = capsule_position_from_ratio(
            mid.x_ratio, mid.y_ratio, 844.0, 390.0, 56.0, 168.0, 44.0, 16.0, 44.0, 20.0,
        );
        assert!((rotated.x_ratio - mid.x_ratio).abs() < 1e-6);
        assert!(rotated.center_x >= 44.0 + 28.0 && rotated.center_x <= 844.0 - 44.0 - 28.0);
        assert!(rotated.center_y >= 16.0 + 84.0 && rotated.center_y <= 390.0 - 20.0 - 84.0);

        // 5 px tap vs drag boundary.
        assert!(!capsule_is_drag(3.0, 3.9));
        assert!(capsule_is_drag(3.0, 4.0));
        assert!(capsule_is_drag(5.0, 0.0));
        assert!(!capsule_is_drag(f64::NAN, 10.0));
    }
}
