//! 离线高精度语音转写: `Cohere Transcribe 2.0 Nano` (and 2.0) via `transcribe.cpp` (`CTranscribe` /
//! `libtranscribe.so` / `transcribe.dll`) loaded dynamically at runtime.
//!
//! Keeps `yuyue-core` free of C++ build-time coupling while centralizing 16 kHz resampling,
//! VAD-guided sentence chunking (eliminating code-switching drops and `< 3s` auto-LID errors),
//! single-flight serialization, GPU -> CPU fallback, abort signaling, and `HeardWord` output.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use crate::audiobook::anchor::HeardWord;
use crate::audiobook::vad;
use crate::drama::speaker::{RATE as TARGET_RATE, to_16k};

const TRANSCRIBE_OK: c_int = 0;
const TRANSCRIBE_ERR_INVALID_ARG: c_int = 1;
const TRANSCRIBE_ERR_FILE_NOT_FOUND: c_int = 3;
const TRANSCRIBE_ERR_GGUF: c_int = 4;
const TRANSCRIBE_ERR_UNSUPPORTED_ARCH: c_int = 5;
const TRANSCRIBE_ERR_UNSUPPORTED_VARIANT: c_int = 6;
const TRANSCRIBE_ERR_OOM: c_int = 7;
const TRANSCRIBE_ERR_BACKEND: c_int = 8;
const TRANSCRIBE_ERR_NOT_IMPLEMENTED: c_int = 2;
const TRANSCRIBE_ERR_UNSUPPORTED_LANGUAGE: c_int = 10;
const TRANSCRIBE_ERR_ABORTED: c_int = 13;
const TRANSCRIBE_ERR_BAD_STRUCT_SIZE: c_int = 14;
const TRANSCRIBE_ERR_INPUT_TOO_LONG: c_int = 17;
const TRANSCRIBE_ERR_OUTPUT_TRUNCATED: c_int = 18;
const TRANSCRIBE_ERR_OUTPUT_REPETITION: c_int = 19;
const TRANSCRIBE_ERR_UNSUPPORTED_ROLE: c_int = 20;
const TRANSCRIBE_ERR_INPUT_TOO_SHORT: c_int = 21;

const TRANSCRIBE_ABI_MODEL_LOAD_PARAMS: c_int = 0;
const TRANSCRIBE_ABI_SESSION_PARAMS: c_int = 1;
const TRANSCRIBE_ABI_RUN_PARAMS: c_int = 2;
const TRANSCRIBE_ABI_WORD: c_int = 7;
const TRANSCRIBE_ABI_SPEAKER_SEGMENT: c_int = 14;
const TRANSCRIBE_ABI_DIARIZE_SESSION_PARAMS: c_int = 17;
const TRANSCRIBE_ABI_DIARIZE_PARAMS: c_int = 18;
const TRANSCRIBE_ABI_VAD_SESSION_PARAMS: c_int = 25;
const TRANSCRIBE_ABI_VAD_PARAMS: c_int = 26;
const TRANSCRIBE_ABI_VAD_RESULT: c_int = 27;
const TRANSCRIBE_ABI_VAD_SEGMENT: c_int = 28;

const BATCH_MAX_UTTERANCES: usize = 4;
const BATCH_MAX_LENGTH_RATIO: f64 = 1.75;
const BATCH_MAX_TOTAL_SAMPLES: usize = 72 * 16_000;
const DIARIZE_CHUNK_SEC: f64 = 120.0;

const TRANSCRIBE_BACKEND_AUTO: c_int = 0;
const TRANSCRIBE_BACKEND_CPU: c_int = 1;

const TRANSCRIBE_TASK_TRANSCRIBE: c_int = 0;
const TRANSCRIBE_TIMESTAMPS_NONE: c_int = 0;
const TRANSCRIBE_TIMESTAMPS_WORD: c_int = 3;
const TRANSCRIBE_STYLE_VERBATIM: c_int = 1;
const TRANSCRIBE_STYLE_CLEAN: c_int = 2;

const VAD_FRAME_SEC: f64 = 0.03;
const MERGE_PAUSE_SEC: f64 = 0.45;
const MAX_CHUNK_SEC: f64 = 24.0;
const MIN_FORCE_SPLIT_SEC: f64 = 16.0;
const CHUNK_PAD_SEC: f64 = 0.15;

const SUPPORTED_LANGUAGES: [&str; 14] = [
    "zh", "en", "ja", "ko", "vi", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar",
];

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum AsrTranscriptStyle {
    Verbatim,
    Clean,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum AsrBackendPreference {
    Auto,
    Cpu,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum AsrErrorKind {
    RuntimeUnavailable,
    ModelMissing,
    ModelCorrupt,
    UnsupportedLanguage,
    BackendFailed,
    OutOfMemory,
    Aborted,
    InvalidAudio,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum AsrError {
    #[error("asr error ({kind:?}): {detail}")]
    Failed { kind: AsrErrorKind, detail: String },
}

impl AsrError {
    fn new(kind: AsrErrorKind, detail: impl Into<String>) -> Self {
        Self::Failed { kind, detail: detail.into() }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct AsrTranscriptResult {
    pub words: Vec<HeardWord>,
    pub detected_language: Option<String>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SpeakerTurn {
    /// 1-based speaker index (`1..=4`).
    pub speaker_id: u32,
    pub t0: f64,
    pub t1: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ShadowTokenKind {
    Matched,
    Missed,
    Substituted,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ShadowToken {
    pub expected: String,
    pub heard: Option<String>,
    pub kind: ShadowTokenKind,
    pub t0: Option<f64>,
    pub t1: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ShadowingReport {
    pub accuracy_pct: u8,
    pub matched_count: u32,
    pub total_count: u32,
    pub hesitation_count: u32,
    pub pace_ratio: Option<f32>,
    pub spoken_seconds: f64,
    pub tokens: Vec<ShadowToken>,
    pub extra_words: Vec<String>,
}

#[repr(C)]
struct TranscribeModelLoadParams {
    struct_size: u64,
    backend: c_int,
    device: *mut c_void,
    no_mmap: bool,
    metadata_only: bool,
}

#[repr(C)]
struct TranscribeSessionParams {
    struct_size: u64,
    n_threads: c_int,
    kv_type: c_int,
    n_ctx: i32,
}

#[repr(C)]
struct TranscribeRunParams {
    struct_size: u64,
    task: c_int,
    timestamps: c_int,
    pnc: c_int,
    itn: c_int,
    diarize: c_int,
    language: *const c_char,
    target_language: *const c_char,
    keep_special_tags: bool,
    family: *const c_void,
    spec_k_drafts: i32,
    vocabulary: *const *const c_char,
    n_vocabulary: i32,
    prompt: *const c_char,
    prefix: *const c_char,
    transcript_style: c_int,
}

#[repr(C)]
struct TranscribeWord {
    struct_size: u64,
    t0_ms: i64,
    t1_ms: i64,
    seg_index: c_int,
    first_token: c_int,
    n_tokens: c_int,
    text: *const c_char,
}

#[repr(C)]
struct TranscribeSpeakerSegment {
    struct_size: u64,
    t0_ms: i64,
    t1_ms: i64,
    speaker_id: i32,
    p: f32,
}

#[repr(C)]
struct TranscribeVadSessionParams {
    struct_size: u64,
    n_threads: i32,
}

#[repr(C)]
struct TranscribeVadParams {
    struct_size: u64,
    threshold: f64,
    neg_threshold: f64,
    min_speech_ms: i32,
    min_silence_ms: i32,
    speech_pad_ms: i32,
    max_speech_ms: i32,
}

#[repr(C)]
struct TranscribeVadResult {
    struct_size: u64,
    n_probs: i32,
    first_frame: i64,
    n_segments: i32,
}

#[repr(C)]
struct TranscribeVadSegment {
    struct_size: u64,
    start_sample: i64,
    end_sample: i64,
}

#[repr(C)]
struct TranscribeDiarizeSessionParams {
    struct_size: u64,
    n_threads: i32,
}

#[repr(C)]
struct TranscribeDiarizeParams {
    struct_size: u64,
    family: *const c_void,
}

type AbortCallback = extern "C" fn(user_data: *mut c_void) -> bool;

struct BatchApi {
    run_batch: unsafe extern "C" fn(*mut c_void, *const *const f32, *const c_int, c_int, *const TranscribeRunParams) -> c_int,
    batch_n_results: unsafe extern "C" fn(*const c_void) -> c_int,
    batch_status: unsafe extern "C" fn(*const c_void, c_int) -> c_int,
    batch_full_text: unsafe extern "C" fn(*const c_void, c_int) -> *const c_char,
    batch_n_words: unsafe extern "C" fn(*const c_void, c_int) -> c_int,
    batch_get_word: unsafe extern "C" fn(*const c_void, c_int, c_int, *mut TranscribeWord) -> c_int,
    batch_detected_language: Option<unsafe extern "C" fn(*const c_void, c_int) -> *const c_char>,
}

struct VadApi {
    session_params_init: unsafe extern "C" fn(*mut TranscribeVadSessionParams),
    params_init: unsafe extern "C" fn(*mut TranscribeVadParams),
    result_init: unsafe extern "C" fn(*mut TranscribeVadResult),
    segment_init: unsafe extern "C" fn(*mut TranscribeVadSegment),
    session_init: unsafe extern "C" fn(*mut c_void, *const TranscribeVadSessionParams, *mut *mut c_void) -> c_int,
    session_free: unsafe extern "C" fn(*mut c_void),
    set_abort_callback: unsafe extern "C" fn(*mut c_void, Option<AbortCallback>, *mut c_void),
    run: unsafe extern "C" fn(*mut c_void, *const f32, c_int, *const TranscribeVadParams) -> c_int,
    get_result: unsafe extern "C" fn(*const c_void, *mut TranscribeVadResult) -> c_int,
    get_segment: unsafe extern "C" fn(*const c_void, c_int, *mut TranscribeVadSegment) -> c_int,
}

struct DiarizeApi {
    session_params_init: unsafe extern "C" fn(*mut TranscribeDiarizeSessionParams),
    params_init: unsafe extern "C" fn(*mut TranscribeDiarizeParams),
    speaker_segment_init: unsafe extern "C" fn(*mut TranscribeSpeakerSegment),
    session_init: unsafe extern "C" fn(*mut c_void, *const TranscribeDiarizeSessionParams, *mut *mut c_void) -> c_int,
    session_free: unsafe extern "C" fn(*mut c_void),
    set_abort_callback: unsafe extern "C" fn(*mut c_void, Option<AbortCallback>, *mut c_void),
    run: unsafe extern "C" fn(*mut c_void, *const f32, c_int, *const TranscribeDiarizeParams) -> c_int,
    stream_begin: Option<unsafe extern "C" fn(*mut c_void, *const TranscribeDiarizeParams) -> c_int>,
    stream_feed: Option<unsafe extern "C" fn(*mut c_void, *const f32, c_int) -> c_int>,
    stream_flush: Option<unsafe extern "C" fn(*mut c_void) -> c_int>,
    stream_reset: Option<unsafe extern "C" fn(*mut c_void)>,
    n_segments: unsafe extern "C" fn(*const c_void) -> c_int,
    get_segment: unsafe extern "C" fn(*const c_void, c_int, *mut TranscribeSpeakerSegment) -> c_int,
}

struct TranscribeApi {
    _handle: usize,
    version: unsafe extern "C" fn() -> *const c_char,
    status_string: unsafe extern "C" fn(c_int) -> *const c_char,
    _abi_struct_size: unsafe extern "C" fn(c_int) -> usize,
    init_backends: unsafe extern "C" fn(*const c_char) -> c_int,
    init_backends_default: unsafe extern "C" fn() -> c_int,
    model_load_params_init: unsafe extern "C" fn(*mut TranscribeModelLoadParams),
    session_params_init: unsafe extern "C" fn(*mut TranscribeSessionParams),
    run_params_init: unsafe extern "C" fn(*mut TranscribeRunParams),
    word_init: unsafe extern "C" fn(*mut TranscribeWord),
    model_load_file: unsafe extern "C" fn(*const c_char, *const TranscribeModelLoadParams, *mut *mut c_void) -> c_int,
    model_free: unsafe extern "C" fn(*mut c_void),
    model_backend: unsafe extern "C" fn(*const c_void) -> *const c_char,
    session_init: unsafe extern "C" fn(*mut c_void, *const TranscribeSessionParams, *mut *mut c_void) -> c_int,
    session_free: unsafe extern "C" fn(*mut c_void),
    run: unsafe extern "C" fn(*mut c_void, *const f32, c_int, *const TranscribeRunParams) -> c_int,
    set_abort_callback: unsafe extern "C" fn(*mut c_void, Option<AbortCallback>, *mut c_void),
    was_aborted: unsafe extern "C" fn(*const c_void) -> bool,
    full_text: unsafe extern "C" fn(*const c_void) -> *const c_char,
    n_words: unsafe extern "C" fn(*const c_void) -> c_int,
    get_word: unsafe extern "C" fn(*const c_void, c_int, *mut TranscribeWord) -> c_int,
    detected_language: Option<unsafe extern "C" fn(*const c_void) -> *const c_char>,
    batch: Option<BatchApi>,
    vad: Option<VadApi>,
    diarize: Option<DiarizeApi>,
}

// Function pointers in `TranscribeApi` come from a process-lifetime loaded library.
unsafe impl Send for TranscribeApi {}
unsafe impl Sync for TranscribeApi {}

static API_CACHE: OnceLock<&'static TranscribeApi> = OnceLock::new();
static API_INIT_LOCK: Mutex<()> = Mutex::new(());
static BACKENDS_OK: OnceLock<bool> = OnceLock::new();
/// `transcribe.cpp 0.x` allows at most one concurrent compute across the library.
static COMPUTE_LOCK: Mutex<()> = Mutex::new(());

#[cfg(unix)]
mod dynload {
    use std::ffi::{CStr, CString, c_char, c_int, c_void};

    #[cfg(target_vendor = "apple")]
    const RTLD_FLAGS: c_int = 0x2 | 0x4; // RTLD_NOW | RTLD_LOCAL
    #[cfg(all(target_os = "android", target_pointer_width = "32"))]
    const RTLD_FLAGS: c_int = 0x0; // Bionic 32-bit: RTLD_NOW = 0, RTLD_LOCAL = 0
    #[cfg(not(any(target_vendor = "apple", all(target_os = "android", target_pointer_width = "32"))))]
    const RTLD_FLAGS: c_int = 0x2; // RTLD_NOW | RTLD_LOCAL (0)

    #[cfg(target_vendor = "apple")]
    const RTLD_DEFAULT: *mut c_void = (-2isize) as *mut c_void;
    #[cfg(not(target_vendor = "apple"))]
    const RTLD_DEFAULT: *mut c_void = std::ptr::null_mut();

    unsafe extern "C" {
        fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
        fn dlclose(handle: *mut c_void) -> c_int;
    }

    pub fn open_lib(path: Option<&str>) -> Option<usize> {
        match path {
            None => Some(RTLD_DEFAULT as usize),
            Some(p) => {
                let c = CString::new(p).ok()?;
                let h = unsafe { dlopen(c.as_ptr(), RTLD_FLAGS) };
                if h.is_null() { None } else { Some(h as usize) }
            }
        }
    }

    pub fn close_lib(handle: usize, is_default: bool) {
        if !is_default && handle != 0 && handle != (RTLD_DEFAULT as usize) {
            unsafe {
                let _ = dlclose(handle as *mut c_void);
            }
        }
    }

    pub unsafe fn sym(handle: usize, name: &CStr) -> Option<*mut c_void> {
        let h = if handle == 0 { RTLD_DEFAULT } else { handle as *mut c_void };
        let ptr = unsafe { dlsym(h, name.as_ptr()) };
        if ptr.is_null() { None } else { Some(ptr) }
    }
}

#[cfg(windows)]
mod dynload {
    use std::ffi::{CStr, c_void};
    use std::path::Path;

    const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x00000008;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LoadLibraryExW(lpLibFileName: *const u16, hFile: *mut c_void, dwFlags: u32) -> *mut c_void;
        fn LoadLibraryW(lpLibFileName: *const u16) -> *mut c_void;
        fn FreeLibrary(hLibModule: *mut c_void) -> i32;
        fn GetProcAddress(hModule: *mut c_void, lpProcName: *const i8) -> *mut c_void;
    }

    pub fn open_lib(path: Option<&str>) -> Option<usize> {
        let p = path?;
        let normalized = p.replace('/', "\\");
        let mut wide: Vec<u16> = normalized.encode_utf16().collect();
        wide.push(0);
        let is_abs = Path::new(&normalized).is_absolute();
        let h = unsafe {
            if is_abs {
                LoadLibraryExW(wide.as_ptr(), std::ptr::null_mut(), LOAD_WITH_ALTERED_SEARCH_PATH)
            } else {
                LoadLibraryW(wide.as_ptr())
            }
        };
        if h.is_null() { None } else { Some(h as usize) }
    }

    pub fn close_lib(handle: usize, _is_default: bool) {
        if handle != 0 {
            unsafe {
                let _ = FreeLibrary(handle as *mut c_void);
            }
        }
    }

    pub unsafe fn sym(handle: usize, name: &CStr) -> Option<*mut c_void> {
        let ptr = unsafe { GetProcAddress(handle as *mut c_void, name.as_ptr()) };
        if ptr.is_null() { None } else { Some(ptr) }
    }
}

unsafe fn load_sym<T: Copy>(handle: usize, name: &CStr) -> std::result::Result<T, String> {
    let ptr = unsafe { dynload::sym(handle, name) }
        .ok_or_else(|| format!("missing symbol {}", name.to_string_lossy()))?;
    debug_assert_eq!(std::mem::size_of::<T>(), std::mem::size_of::<*mut c_void>());
    Ok(unsafe { std::mem::transmute_copy(&ptr) })
}

fn candidate_library_paths(hint_dir: Option<&str>) -> Vec<Option<String>> {
    let mut out: Vec<Option<String>> = Vec::new();
    if let Ok(env_path) = std::env::var("YUYUE_TRANSCRIBE_LIB")
        && !env_path.trim().is_empty()
    {
        out.push(Some(env_path));
    }
    if let Some(dir) = hint_dir.map(str::trim).filter(|s| !s.is_empty()) {
        let p = Path::new(dir);
        #[cfg(target_vendor = "apple")]
        {
            out.push(Some(p.join("CTranscribe.framework/CTranscribe").to_string_lossy().into_owned()));
            out.push(Some(p.join("libtranscribe.dylib").to_string_lossy().into_owned()));
        }
        #[cfg(all(unix, not(target_vendor = "apple")))]
        {
            out.push(Some(p.join("libtranscribe.so").to_string_lossy().into_owned()));
        }
        #[cfg(windows)]
        {
            out.push(Some(p.join("transcribe.dll").to_string_lossy().into_owned()));
        }
    }
    #[cfg(target_vendor = "apple")]
    {
        // Linked framework / already-loaded symbols first.
        out.push(None);
        out.push(Some("@rpath/CTranscribe.framework/CTranscribe".to_string()));
        out.push(Some("libtranscribe.dylib".to_string()));
    }
    #[cfg(all(unix, not(target_vendor = "apple")))]
    {
        out.push(Some("libtranscribe.so".to_string()));
    }
    #[cfg(windows)]
    {
        out.push(Some("transcribe.dll".to_string()));
    }
    out
}

unsafe fn load_sym_opt<T: Copy>(handle: usize, name: &CStr) -> Option<T> {
    let ptr = unsafe { dynload::sym(handle, name) }?;
    debug_assert_eq!(std::mem::size_of::<T>(), std::mem::size_of::<*mut c_void>());
    Some(unsafe { std::mem::transmute_copy(&ptr) })
}

fn try_bind_api(handle: usize) -> std::result::Result<TranscribeApi, String> {
    unsafe {
        let abi_struct_size: unsafe extern "C" fn(c_int) -> usize = load_sym(handle, c"transcribe_abi_struct_size")?;
        let check = |which: c_int, expected: usize, label: &str| -> std::result::Result<(), String> {
            let actual = abi_struct_size(which);
            if actual == 0 || actual > expected {
                return Err(format!(
                    "CTranscribe ABI mismatch for {label}: library={actual}, rust={expected}"
                ));
            }
            Ok(())
        };
        check(TRANSCRIBE_ABI_MODEL_LOAD_PARAMS, std::mem::size_of::<TranscribeModelLoadParams>(), "model_load_params")?;
        check(TRANSCRIBE_ABI_SESSION_PARAMS, std::mem::size_of::<TranscribeSessionParams>(), "session_params")?;
        check(TRANSCRIBE_ABI_RUN_PARAMS, std::mem::size_of::<TranscribeRunParams>(), "run_params")?;
        check(TRANSCRIBE_ABI_WORD, std::mem::size_of::<TranscribeWord>(), "word")?;

        let batch = (|| -> Option<BatchApi> {
            Some(BatchApi {
                run_batch: load_sym_opt(handle, c"transcribe_run_batch")?,
                batch_n_results: load_sym_opt(handle, c"transcribe_batch_n_results")?,
                batch_status: load_sym_opt(handle, c"transcribe_batch_status")?,
                batch_full_text: load_sym_opt(handle, c"transcribe_batch_full_text")?,
                batch_n_words: load_sym_opt(handle, c"transcribe_batch_n_words")?,
                batch_get_word: load_sym_opt(handle, c"transcribe_batch_get_word")?,
                batch_detected_language: load_sym_opt(handle, c"transcribe_batch_detected_language"),
            })
        })();

        let vad = (|| -> Option<VadApi> {
            check(TRANSCRIBE_ABI_VAD_SESSION_PARAMS, std::mem::size_of::<TranscribeVadSessionParams>(), "vad_session_params").ok()?;
            check(TRANSCRIBE_ABI_VAD_PARAMS, std::mem::size_of::<TranscribeVadParams>(), "vad_params").ok()?;
            check(TRANSCRIBE_ABI_VAD_RESULT, std::mem::size_of::<TranscribeVadResult>(), "vad_result").ok()?;
            check(TRANSCRIBE_ABI_VAD_SEGMENT, std::mem::size_of::<TranscribeVadSegment>(), "vad_segment").ok()?;
            Some(VadApi {
                session_params_init: load_sym_opt(handle, c"transcribe_vad_session_params_init")?,
                params_init: load_sym_opt(handle, c"transcribe_vad_params_init")?,
                result_init: load_sym_opt(handle, c"transcribe_vad_result_init")?,
                segment_init: load_sym_opt(handle, c"transcribe_vad_segment_init")?,
                session_init: load_sym_opt(handle, c"transcribe_vad_session_init")?,
                session_free: load_sym_opt(handle, c"transcribe_vad_session_free")?,
                set_abort_callback: load_sym_opt(handle, c"transcribe_vad_set_abort_callback")?,
                run: load_sym_opt(handle, c"transcribe_vad_run")?,
                get_result: load_sym_opt(handle, c"transcribe_vad_get_result")?,
                get_segment: load_sym_opt(handle, c"transcribe_vad_get_segment")?,
            })
        })();

        let diarize = (|| -> Option<DiarizeApi> {
            check(TRANSCRIBE_ABI_SPEAKER_SEGMENT, std::mem::size_of::<TranscribeSpeakerSegment>(), "speaker_segment").ok()?;
            check(TRANSCRIBE_ABI_DIARIZE_SESSION_PARAMS, std::mem::size_of::<TranscribeDiarizeSessionParams>(), "diarize_session_params").ok()?;
            check(TRANSCRIBE_ABI_DIARIZE_PARAMS, std::mem::size_of::<TranscribeDiarizeParams>(), "diarize_params").ok()?;
            Some(DiarizeApi {
                session_params_init: load_sym_opt(handle, c"transcribe_diarize_session_params_init")?,
                params_init: load_sym_opt(handle, c"transcribe_diarize_params_init")?,
                speaker_segment_init: load_sym_opt(handle, c"transcribe_speaker_segment_init")?,
                session_init: load_sym_opt(handle, c"transcribe_diarize_session_init")?,
                session_free: load_sym_opt(handle, c"transcribe_diarize_session_free")?,
                set_abort_callback: load_sym_opt(handle, c"transcribe_diarize_set_abort_callback")?,
                run: load_sym_opt(handle, c"transcribe_diarize_run")?,
                stream_begin: load_sym_opt(handle, c"transcribe_diarize_stream_begin"),
                stream_feed: load_sym_opt(handle, c"transcribe_diarize_stream_feed"),
                stream_flush: load_sym_opt(handle, c"transcribe_diarize_stream_flush"),
                stream_reset: load_sym_opt(handle, c"transcribe_diarize_stream_reset"),
                n_segments: load_sym_opt(handle, c"transcribe_diarize_n_segments")?,
                get_segment: load_sym_opt(handle, c"transcribe_diarize_get_segment")?,
            })
        })();

        let api = TranscribeApi {
            _handle: handle,
            version: load_sym(handle, c"transcribe_version")?,
            status_string: load_sym(handle, c"transcribe_status_string")?,
            _abi_struct_size: abi_struct_size,
            init_backends: load_sym(handle, c"transcribe_init_backends")?,
            init_backends_default: load_sym(handle, c"transcribe_init_backends_default")?,
            model_load_params_init: load_sym(handle, c"transcribe_model_load_params_init")?,
            session_params_init: load_sym(handle, c"transcribe_session_params_init")?,
            run_params_init: load_sym(handle, c"transcribe_run_params_init")?,
            word_init: load_sym(handle, c"transcribe_word_init")?,
            model_load_file: load_sym(handle, c"transcribe_model_load_file")?,
            model_free: load_sym(handle, c"transcribe_model_free")?,
            model_backend: load_sym(handle, c"transcribe_model_backend")?,
            session_init: load_sym(handle, c"transcribe_session_init")?,
            session_free: load_sym(handle, c"transcribe_session_free")?,
            run: load_sym(handle, c"transcribe_run")?,
            set_abort_callback: load_sym(handle, c"transcribe_set_abort_callback")?,
            was_aborted: load_sym(handle, c"transcribe_was_aborted")?,
            full_text: load_sym(handle, c"transcribe_full_text")?,
            n_words: load_sym(handle, c"transcribe_n_words")?,
            get_word: load_sym(handle, c"transcribe_get_word")?,
            detected_language: load_sym_opt(handle, c"transcribe_detected_language"),
            batch,
            vad,
            diarize,
        };
        let _ = (api.version)();
        Ok(api)
    }
}

fn bind_api(hint_dir: Option<&str>) -> Result<&'static TranscribeApi, AsrError> {
    let api: &'static TranscribeApi = if let Some(cached) = API_CACHE.get() {
        *cached
    } else {
        let _init_guard = API_INIT_LOCK
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::RuntimeUnavailable, "api init mutex poisoned"))?;
        if let Some(cached) = API_CACHE.get() {
            *cached
        } else {
            let mut last_err = String::from("CTranscribe native library not found");
            let mut loaded: Option<&'static TranscribeApi> = None;
            for cand in candidate_library_paths(hint_dir) {
                let is_default = cand.is_none();
                if let Some(handle) = dynload::open_lib(cand.as_deref()) {
                    match try_bind_api(handle) {
                        Ok(api) => {
                            let leaked: &'static TranscribeApi = Box::leak(Box::new(api));
                            let _ = API_CACHE.set(leaked);
                            loaded = Some(leaked);
                            break;
                        }
                        Err(e) => {
                            dynload::close_lib(handle, is_default);
                            last_err = e;
                        }
                    }
                }
            }
            loaded.ok_or_else(|| AsrError::new(AsrErrorKind::RuntimeUnavailable, last_err))?
        }
    };
    Ok(api)
}

fn ensure_api(hint_dir: Option<&str>) -> Result<&'static TranscribeApi, AsrError> {
    let api = bind_api(hint_dir)?;
    let ok = *BACKENDS_OK.get_or_init(|| unsafe {
        if let Some(dir) = hint_dir.map(str::trim).filter(|s| !s.is_empty())
            && let Ok(cdir) = CString::new(dir)
            && (api.init_backends)(cdir.as_ptr()) == TRANSCRIBE_OK
        {
            return true;
        }
        (api.init_backends_default)() == TRANSCRIBE_OK
    });
    if !ok {
        return Err(AsrError::new(
            AsrErrorKind::RuntimeUnavailable,
            "transcribe.cpp compute backends unavailable (missing ggml backend library)",
        ));
    }
    Ok(api)
}

fn status_to_error_kind(code: c_int) -> AsrErrorKind {
    match code {
        TRANSCRIBE_ERR_FILE_NOT_FOUND => AsrErrorKind::ModelMissing,
        TRANSCRIBE_ERR_GGUF | TRANSCRIBE_ERR_UNSUPPORTED_ARCH | TRANSCRIBE_ERR_UNSUPPORTED_VARIANT | TRANSCRIBE_ERR_UNSUPPORTED_ROLE => {
            AsrErrorKind::ModelCorrupt
        }
        TRANSCRIBE_ERR_OOM => AsrErrorKind::OutOfMemory,
        TRANSCRIBE_ERR_BACKEND => AsrErrorKind::BackendFailed,
        TRANSCRIBE_ERR_UNSUPPORTED_LANGUAGE => AsrErrorKind::UnsupportedLanguage,
        TRANSCRIBE_ERR_ABORTED => AsrErrorKind::Aborted,
        TRANSCRIBE_ERR_INVALID_ARG | TRANSCRIBE_ERR_INPUT_TOO_LONG | TRANSCRIBE_ERR_INPUT_TOO_SHORT => {
            AsrErrorKind::InvalidAudio
        }
        TRANSCRIBE_ERR_BAD_STRUCT_SIZE => AsrErrorKind::RuntimeUnavailable,
        _ => AsrErrorKind::BackendFailed,
    }
}

fn status_error(api: &TranscribeApi, code: c_int, ctx: &str) -> AsrError {
    let msg = unsafe {
        let p = (api.status_string)(code);
        if p.is_null() { "unknown status".to_string() } else { CStr::from_ptr(p).to_string_lossy().into_owned() }
    };
    AsrError::new(status_to_error_kind(code), format!("{ctx}: {msg} ({code})"))
}

fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr).to_string_lossy().into_owned() }
    }
}

fn is_unspaced_cjk(c: char) -> bool {
    matches!(
        c as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF // Han
        | 0x3040..=0x30FF | 0x31F0..=0x31FF // Hiragana & Katakana
        | 0x3100..=0x312F | 0x31A0..=0x31BF // Bopomofo
        | 0x3005 | 0x3007 // 々 〇
    )
}

fn is_opening_punct(c: char) -> bool {
    matches!(c, '“' | '‘' | '「' | '『' | '（' | '《' | '〈' | '【' | '〔' | '(' | '[' | '{' | '«' | '¡' | '¿')
}

/// Non-spacing combining marks (Arabic harakat, Latin/Greek/Vietnamese NFD diacritics, etc.)
/// that belong inside the current word token rather than splitting it apart.
fn is_combining_mark(c: char) -> bool {
    matches!(
        c as u32,
        0x0300..=0x036F // Combining Diacritical Marks (Latin, Greek, Vietnamese NFD)
            | 0x0610..=0x061A // Arabic honorifics
            | 0x064B..=0x065F // Arabic harakat (fathatan..wavy hamza)
            | 0x0670 // Arabic superscript alef
            | 0x06D6..=0x06ED // Arabic Quranic / annotation marks
            | 0x1AB0..=0x1AFF // Combining Diacritical Marks Extended
            | 0x1DC0..=0x1DFF // Combining Diacritical Marks Supplement
            | 0xFE20..=0xFE2F // Combining Half Marks
    )
}

/// Tokenizes display text into reader/follow-along units:
/// - Unspaced CJK (Han, Kana, Bopomofo) splits 1 character per unit.
/// - Spaced scripts (Latin, digits, Hangul, Greek, Arabic, Vietnamese, etc.) stay intact as words,
///   preserving internal apostrophes/dots/hyphens/numeric commas (`"don't"`, `"2.0"`, `"1,000"`, `"iPhone"`).
/// - Closing/trailing punctuation attaches to the preceding unit; opening punctuation prefixes the next unit.
fn tokenize_display_units(text: &str) -> Vec<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }

    let mut units: Vec<String> = Vec::new();
    let mut pending_prefix = String::new();
    let chars: Vec<char> = trimmed.chars().collect();
    let mut i = 0;

    while i < chars.len() {
        let ch = chars[i];
        if ch.is_whitespace() {
            i += 1;
            continue;
        }
        if is_unspaced_cjk(ch) {
            let mut unit = std::mem::take(&mut pending_prefix);
            unit.push(ch);
            units.push(unit);
            i += 1;
        } else if ch.is_alphanumeric() {
            let mut unit = std::mem::take(&mut pending_prefix);
            while i < chars.len() {
                let c = chars[i];
                if (!is_unspaced_cjk(c) && c.is_alphanumeric()) || is_combining_mark(c) {
                    unit.push(c);
                    i += 1;
                } else if matches!(c, '\'' | '’' | '.' | '-' | ',')
                    && i + 1 < chars.len()
                    && !is_unspaced_cjk(chars[i + 1])
                    && chars[i + 1].is_alphanumeric()
                    && (c != ',' || (unit.chars().last().is_some_and(|p| p.is_ascii_digit()) && chars[i + 1].is_ascii_digit()))
                {
                    unit.push(c);
                    i += 1;
                } else {
                    break;
                }
            }
            units.push(unit);
        } else if is_opening_punct(ch) {
            pending_prefix.push(ch);
            i += 1;
        } else if let Some(last) = units.last_mut() {
            last.push(ch);
            i += 1;
        } else {
            pending_prefix.push(ch);
            i += 1;
        }
    }

    if !pending_prefix.is_empty() {
        if let Some(last) = units.last_mut() {
            last.push_str(&pending_prefix);
        } else {
            units.push(pending_prefix);
        }
    }
    units
}

/// Splits mixed or multi-character CJK phrases into per-character `HeardWord`s while preserving
/// contiguous Latin/numeric/Hangul tokens and attaching punctuation cleanly.
fn push_split_cjk_words(out: &mut Vec<HeardWord>, text: &str, t0: f64, t1: f64) {
    let pieces = tokenize_display_units(text);
    if pieces.is_empty() {
        return;
    }
    if pieces.len() == 1 {
        out.push(HeardWord { text: pieces.into_iter().next().unwrap(), t0, t1 });
        return;
    }
    let dur = (t1 - t0).max(0.04);
    let step = dur / pieces.len() as f64;
    for (idx, p) in pieces.into_iter().enumerate() {
        let w0 = t0 + idx as f64 * step;
        let w1 = t0 + (idx + 1) as f64 * step;
        out.push(HeardWord { text: p, t0: w0, t1: w1 });
    }
}

/// Reconciles lossless, punctuated `full_text` from `transcribe_full_text()` against per-word
/// timestamp anchors from `transcribe_get_word()`.
///
/// `transcribe.cpp v0.6.0`'s word-timestamp builder drops multi-byte UTF-8 byte-fallback CJK tokens
/// (e.g. `阅`, `测`, `标`, `符`, `戳`), strips CJK punctuation, and splits embedded Latin/numeric words
/// (`i` `P` `h` `one`, `20` `2` `6`), whereas `transcribe_full_text()` preserves the complete text.
/// Aligning anchor characters onto `full_text`'s display units via monotonic LCS recovers 100% of
/// characters and punctuation while preserving exact sub-word/word timing and merging split ASCII spans.
pub(crate) fn reconcile_full_text_with_word_anchors(
    full_text: &str,
    raw_words: &[(String, f64, f64)],
    chunk_t0: f64,
    chunk_t1: f64,
) -> Vec<HeardWord> {
    let units = tokenize_display_units(full_text);
    if units.is_empty() {
        let mut fallback = Vec::new();
        for (txt, t0, t1) in raw_words {
            push_split_cjk_words(&mut fallback, txt, *t0, *t1);
        }
        return fallback;
    }

    if raw_words.is_empty() {
        let mut out = Vec::with_capacity(units.len());
        let dur = (chunk_t1 - chunk_t0).max(0.04);
        let step = dur / units.len() as f64;
        for (idx, u) in units.into_iter().enumerate() {
            out.push(HeardWord {
                text: u,
                t0: chunk_t0 + idx as f64 * step,
                t1: chunk_t0 + (idx + 1) as f64 * step,
            });
        }
        return out;
    }

    // Flatten target display units into comparable lowercase alphanumeric chars -> unit index.
    let mut target_chars: Vec<(char, usize)> = Vec::new();
    for (u_idx, u) in units.iter().enumerate() {
        for ch in u.chars() {
            if ch.is_alphanumeric() {
                for lc in ch.to_lowercase() {
                    target_chars.push((lc, u_idx));
                }
            }
        }
    }

    // Flatten anchor words into comparable lowercase alphanumeric chars -> proportional (t0, t1).
    let mut anchor_chars: Vec<(char, f64, f64)> = Vec::new();
    for (txt, w0, w1) in raw_words {
        let chars: Vec<char> = txt
            .chars()
            .filter(|c| c.is_alphanumeric())
            .flat_map(|c| c.to_lowercase())
            .collect();
        if chars.is_empty() {
            continue;
        }
        let span = (*w1 - *w0).max(0.0);
        let step = span / chars.len() as f64;
        for (k, ch) in chars.into_iter().enumerate() {
            anchor_chars.push((ch, *w0 + k as f64 * step, *w0 + (k + 1) as f64 * step));
        }
    }

    let n = target_chars.len();
    let m = anchor_chars.len();
    let mut unit_bounds: Vec<Option<(f64, f64)>> = vec![None; units.len()];

    let mut record_match = |t_idx: usize, a_idx: usize| {
        let u_idx = target_chars[t_idx].1;
        let (_, a0, a1) = anchor_chars[a_idx];
        match &mut unit_bounds[u_idx] {
            Some((cur0, cur1)) => {
                if a0 < *cur0 {
                    *cur0 = a0;
                }
                if a1 > *cur1 {
                    *cur1 = a1;
                }
            }
            None => unit_bounds[u_idx] = Some((a0, a1)),
        }
    };

    if n > 0 && m > 0 {
        // Exact suffix LCS DP for normal chunk sizes (<= ~700 chars); greedy lookahead fallback for extreme chunks.
        if (n + 1).saturating_mul(m + 1) <= 500_000 {
            let cols = m + 1;
            let mut dp = vec![0u16; (n + 1) * cols];
            for i in (0..n).rev() {
                let tc = target_chars[i].0;
                let row = i * cols;
                let next_row = (i + 1) * cols;
                for j in (0..m).rev() {
                    if tc == anchor_chars[j].0 {
                        dp[row + j] = dp[next_row + j + 1].saturating_add(1);
                    } else {
                        dp[row + j] = dp[next_row + j].max(dp[row + j + 1]);
                    }
                }
            }
            let (mut i, mut j) = (0usize, 0usize);
            while i < n && j < m {
                if target_chars[i].0 == anchor_chars[j].0 {
                    record_match(i, j);
                    i += 1;
                    j += 1;
                } else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] {
                    i += 1;
                } else {
                    j += 1;
                }
            }
        } else {
            let mut j = 0usize;
            for i in 0..n {
                let tc = target_chars[i].0;
                let end = (j + 16).min(m);
                if let Some(pos) = (j..end).find(|&k| anchor_chars[k].0 == tc) {
                    record_match(i, pos);
                    j = pos + 1;
                }
            }
        }
    }

    // Interpolate any unmatched runs (e.g. byte-fallback CJK chars dropped by `get_word`) into the
    // exact acoustic gap between surrounding matched anchors.
    let mut idx = 0usize;
    while idx < units.len() {
        if unit_bounds[idx].is_some() {
            idx += 1;
            continue;
        }
        let run_start = idx;
        while idx < units.len() && unit_bounds[idx].is_none() {
            idx += 1;
        }
        let run_end = idx;
        let run_len = (run_end - run_start) as f64;
        let prev_t1 = if run_start > 0 { unit_bounds[run_start - 1].map(|b| b.1) } else { None };
        let next_t0 = if run_end < units.len() { unit_bounds[run_end].map(|b| b.0) } else { None };

        let (span_t0, span_t1) = match (prev_t1, next_t0) {
            (Some(l), Some(r)) => {
                if r > l {
                    (l, r)
                } else {
                    (l, l)
                }
            }
            (None, Some(r)) => {
                let est = (r - 0.22 * run_len).max(chunk_t0);
                (est.min(r), r)
            }
            (Some(l), None) => {
                let est = (l + 0.22 * run_len).min(chunk_t1.max(l));
                (l, est.max(l))
            }
            (None, None) => (chunk_t0, chunk_t1.max(chunk_t0)),
        };

        let step = (span_t1 - span_t0) / run_len;
        for (k, slot) in unit_bounds[run_start..run_end].iter_mut().enumerate() {
            let w0 = span_t0 + k as f64 * step;
            let w1 = span_t0 + (k + 1) as f64 * step;
            *slot = Some((w0, w1));
        }
    }

    // Assemble strictly monotonic HeardWords.
    let mut out = Vec::with_capacity(units.len());
    let mut prev_t0 = chunk_t0;
    for (u, bounds) in units.into_iter().zip(unit_bounds.into_iter()) {
        let (raw0, raw1) = bounds.unwrap_or((prev_t0, prev_t0));
        let t0 = raw0.max(prev_t0);
        let t1 = raw1.max(t0);
        prev_t0 = t0;
        out.push(HeardWord { text: u, t0, t1 });
    }
    out
}

/// Normalizes a BCP-47 tag (`"zh-CN"`, `"en-US"`, `"auto"`, `""`) for Cohere Transcribe 2.0.
/// Returns `Ok(None)` for automatic detection, or rejects unsupported explicit languages (e.g. `"yue"`).
pub(crate) fn normalize_language(language: Option<&str>) -> Result<Option<String>, AsrError> {
    let Some(raw) = language.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    if raw.eq_ignore_ascii_case("auto") {
        return Ok(None);
    }
    let primary = raw.split(['-', '_']).next().unwrap_or(raw).to_ascii_lowercase();
    if SUPPORTED_LANGUAGES.contains(&primary.as_str()) {
        Ok(Some(primary))
    } else {
        Err(AsrError::new(
            AsrErrorKind::UnsupportedLanguage,
            format!("Cohere Transcribe 2.0 does not support language '{raw}'"),
        ))
    }
}

fn rms_db(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return -120.0;
    }
    let sum_sq: f64 = samples.iter().map(|&x| (x as f64) * (x as f64)).sum();
    let rms = (sum_sq / samples.len() as f64).sqrt();
    20.0 * (rms.max(1e-6) as f32).log10()
}

fn lowest_energy_split(samples: &[f32], start: usize, min_len: usize, max_len: usize) -> usize {
    let lo = (start + min_len).min(samples.len());
    let hi = (start + max_len).min(samples.len());
    if hi <= lo {
        return hi;
    }
    let win = (0.05 * TARGET_RATE as f64) as usize; // 50 ms
    let step = (win / 2).max(1);
    if hi - lo <= win {
        return hi;
    }
    let mut best_pos = hi;
    let mut best_sq = f64::INFINITY;
    let mut pos = lo;
    while pos + win <= hi {
        let e: f64 = samples[pos..pos + win].iter().map(|&x| (x as f64) * (x as f64)).sum();
        if e < best_sq {
            best_sq = e;
            best_pos = pos + win / 2;
        }
        pos += step;
    }
    best_pos
}

/// Plans speech-aligned chunks (`(start_sample, end_sample)` at 16 kHz) for long or code-switched audio:
/// - Skips flat silence/pure tones (returns empty `Vec`) to avoid hallucinations and wasted compute.
/// - Merges short adjacent speech spans (`< 4.0s` or separated by `< 0.45s` pause) up to `24.0s`.
/// - Splits continuous >24s speech at quietest 50 ms windows.
pub(crate) fn plan_vad_chunks(pcm_16k: &[f32]) -> Vec<(usize, usize)> {
    if pcm_16k.is_empty() {
        return Vec::new();
    }
    let frame_samples = ((VAD_FRAME_SEC * TARGET_RATE as f64).round() as usize).max(1);
    let levels: Vec<f32> = pcm_16k.chunks(frame_samples).map(rms_db).collect();
    if levels.is_empty() {
        return Vec::new();
    }

    let mut sorted = levels.clone();
    sorted.sort_by(f32::total_cmp);
    let q = |pct: f32| sorted[((sorted.len() - 1) as f32 * pct) as usize];
    let p05 = q(0.05);
    let p90 = q(0.90);
    let p95 = q(0.95);

    // Silence or flat steady tone (e.g. calibration sine wave): nothing to transcribe.
    if p90 < -55.0 || (p95 - p05) < 3.0 {
        return Vec::new();
    }

    let raw_spans = vad::speech(&levels, VAD_FRAME_SEC, 0.0);
    let total_sec = pcm_16k.len() as f64 / TARGET_RATE as f64;
    let spans: Vec<(f64, f64)> = if raw_spans.is_empty() {
        // Continuous speech without enough silence for `vad::speech`'s 6 dB floor contrast.
        vec![(0.0, total_sec)]
    } else {
        raw_spans.into_iter().map(|s| (s.t0, s.t1)).collect()
    };

    // Merge spans separated by brief intra-clause pauses (< 0.45s) up to `MAX_CHUNK_SEC`.
    // Avoid merging across real >= 0.45s pauses so code-switched sentences stay separated.
    let mut merged: Vec<(f64, f64)> = Vec::new();
    for (a, b) in spans {
        match merged.last_mut() {
            Some(prev) if (a - prev.1) < MERGE_PAUSE_SEC && (b - prev.0) <= MAX_CHUNK_SEC => {
                prev.1 = b;
            }
            _ => merged.push((a, b)),
        }
    }

    // Absorb tiny (< 1.0s) trailing fragment into previous chunk if gap is small and <= 28s.
    if merged.len() >= 2 {
        let last = merged[merged.len() - 1];
        let prev = merged[merged.len() - 2];
        if (last.1 - last.0) < 1.0 && (last.0 - prev.1) < 0.75 && (last.1 - prev.0) <= 28.0 {
            merged.pop();
            if let Some(p) = merged.last_mut() {
                p.1 = last.1;
            }
        }
    }

    // Pad slightly without overlapping neighbors, then split any >24s continuous span.
    let n = pcm_16k.len();
    let pad = (CHUNK_PAD_SEC * TARGET_RATE as f64).round() as usize;
    let max_samples = (MAX_CHUNK_SEC * TARGET_RATE as f64).round() as usize;
    let min_split = (MIN_FORCE_SPLIT_SEC * TARGET_RATE as f64).round() as usize;

    let mut sample_ranges: Vec<(usize, usize)> = Vec::with_capacity(merged.len());
    let edge_snap = (0.65 * TARGET_RATE as f64).round() as usize;
    for (idx, (t0, t1)) in merged.iter().enumerate() {
        let mut s0 = ((*t0 * TARGET_RATE as f64).floor() as usize).saturating_sub(pad);
        let mut s1 = (((*t1 * TARGET_RATE as f64).ceil() as usize) + pad).min(n);
        // Preserve brief single-syllable lead-in/tail utterances (< 250 ms) near the slice edges
        // that `vad::speech`'s `MIN_SPEECH` filter might otherwise trim.
        if idx == 0 && s0 <= edge_snap {
            s0 = 0;
        }
        if idx + 1 == merged.len() && n.saturating_sub(s1) <= edge_snap {
            s1 = n;
        }
        let prev_end = if idx == 0 {
            0
        } else {
            let prev_raw_end = (merged[idx - 1].1 * TARGET_RATE as f64).ceil() as usize;
            let cur_raw_start = (*t0 * TARGET_RATE as f64).floor() as usize;
            (prev_raw_end + cur_raw_start) / 2
        };
        let next_limit = if idx + 1 >= merged.len() {
            n
        } else {
            let cur_raw_end = (*t1 * TARGET_RATE as f64).ceil() as usize;
            let next_raw_start = (merged[idx + 1].0 * TARGET_RATE as f64).floor() as usize;
            (cur_raw_end + next_raw_start) / 2
        };
        let clamped_s0 = s0.max(prev_end);
        let clamped_s1 = s1.min(next_limit);
        if clamped_s1 > clamped_s0 {
            sample_ranges.push((clamped_s0, clamped_s1));
        }
    }

    let mut final_chunks = Vec::with_capacity(sample_ranges.len());
    for (mut a, b) in sample_ranges {
        while b - a > max_samples {
            let cut = lowest_energy_split(pcm_16k, a, min_split, max_samples);
            if cut <= a {
                break;
            }
            final_chunks.push((a, cut));
            a = cut;
        }
        if b > a {
            final_chunks.push((a, b));
        }
    }
    final_chunks
}

extern "C" fn check_abort_cb(user_data: *mut c_void) -> bool {
    if user_data.is_null() {
        return false;
    }
    let flag = unsafe { &*(user_data as *const AtomicBool) };
    flag.load(Ordering::Relaxed)
}

struct HandleState {
    model: *mut c_void,
    session: *mut c_void,
    backend_name: String,
    is_cpu: bool,
}

unsafe impl Send for HandleState {}

fn open_native(
    api: &TranscribeApi,
    model_path: &str,
    backend_pref: AsrBackendPreference,
    threads: i32,
) -> Result<HandleState, AsrError> {
    if !Path::new(model_path).is_file() {
        return Err(AsrError::new(
            AsrErrorKind::ModelMissing,
            format!("model file not found: {model_path}"),
        ));
    }
    let c_path = CString::new(model_path)
        .map_err(|_| AsrError::new(AsrErrorKind::InvalidAudio, "invalid model path"))?;

    let try_load = |req_backend: c_int| -> Result<HandleState, AsrError> {
        unsafe {
            let mut lp: TranscribeModelLoadParams = std::mem::zeroed();
            (api.model_load_params_init)(&mut lp);
            lp.backend = req_backend;
            lp.no_mmap = false;

            let mut model: *mut c_void = std::ptr::null_mut();
            let st = (api.model_load_file)(c_path.as_ptr(), &lp, &mut model);
            if st != TRANSCRIBE_OK || model.is_null() {
                return Err(status_error(api, st, "transcribe_model_load_file"));
            }

            let mut sp: TranscribeSessionParams = std::mem::zeroed();
            (api.session_params_init)(&mut sp);
            sp.n_threads = threads.clamp(1, 16);

            let mut session: *mut c_void = std::ptr::null_mut();
            let sst = (api.session_init)(model, &sp, &mut session);
            if sst != TRANSCRIBE_OK || session.is_null() {
                (api.model_free)(model);
                return Err(status_error(api, sst, "transcribe_session_init"));
            }

            let backend_name = cstr_to_string((api.model_backend)(model));
            let is_cpu = req_backend == TRANSCRIBE_BACKEND_CPU || backend_name.eq_ignore_ascii_case("CPU");
            Ok(HandleState {
                model,
                session,
                backend_name,
                is_cpu,
            })
        }
    };

    let primary = match backend_pref {
        AsrBackendPreference::Auto => TRANSCRIBE_BACKEND_AUTO,
        AsrBackendPreference::Cpu => TRANSCRIBE_BACKEND_CPU,
    };
    match try_load(primary) {
        Ok(h) => Ok(h),
        Err(AsrError::Failed { kind: AsrErrorKind::BackendFailed, .. })
            if backend_pref == AsrBackendPreference::Auto =>
        {
            try_load(TRANSCRIBE_BACKEND_CPU)
        }
        Err(e) => Err(e),
    }
}

fn apple_runtime_available(hint_dir: Option<&str>) -> bool {
    bind_api(hint_dir).is_ok() && BACKENDS_OK.get() != Some(&false)
}

/// Checks whether the `transcribe.cpp` native shared library is available on this device and ABI-compatible.
#[uniffi::export]
pub fn cohere_asr_runtime_available(hint_dir: Option<String>) -> bool {
    // Both macOS and iOS Settings may probe availability while rendering. Device enumeration in
    // the bundled Metal backend compiles shader libraries and waits for every compiler job,
    // which freezes the UI thread. Leave backend init to the transcriber/diarizer constructors,
    // which always run off the UI thread.
    if cfg!(any(target_os = "ios", target_os = "macos")) {
        apple_runtime_available(hint_dir.as_deref())
    } else {
        ensure_api(hint_dir.as_deref()).is_ok()
    }
}

/// Returns the 14 ISO language codes supported by Cohere Transcribe 2.0 / 2.0 Nano.
#[uniffi::export]
pub fn cohere_asr_supported_languages() -> Vec<String> {
    SUPPORTED_LANGUAGES.iter().map(|s| (*s).to_string()).collect()
}

struct VadHandleState {
    path: String,
    model: *mut c_void,
    session: *mut c_void,
}

unsafe impl Send for VadHandleState {}

fn free_vad_state(api: &TranscribeApi, mut st: VadHandleState) {
    if let Some(vad_api) = api.vad.as_ref() {
        unsafe {
            if !st.session.is_null() {
                (vad_api.set_abort_callback)(st.session, None, std::ptr::null_mut());
                (vad_api.session_free)(st.session);
                st.session = std::ptr::null_mut();
            }
            if !st.model.is_null() {
                (api.model_free)(st.model);
                st.model = std::ptr::null_mut();
            }
        }
    }
}

fn open_vad_native(api: &TranscribeApi, model_path: &str, threads: i32) -> Result<VadHandleState, AsrError> {
    let Some(vad_api) = api.vad.as_ref() else {
        return Err(AsrError::new(AsrErrorKind::RuntimeUnavailable, "CTranscribe VAD API unavailable"));
    };
    if !Path::new(model_path).is_file() {
        return Err(AsrError::new(
            AsrErrorKind::ModelMissing,
            format!("VAD model file not found: {model_path}"),
        ));
    }
    let c_path = CString::new(model_path)
        .map_err(|_| AsrError::new(AsrErrorKind::InvalidAudio, "invalid VAD model path"))?;
    unsafe {
        let mut lp: TranscribeModelLoadParams = std::mem::zeroed();
        (api.model_load_params_init)(&mut lp);
        lp.backend = TRANSCRIBE_BACKEND_CPU;
        lp.no_mmap = false;

        let mut model: *mut c_void = std::ptr::null_mut();
        let st = (api.model_load_file)(c_path.as_ptr(), &lp, &mut model);
        if st != TRANSCRIBE_OK || model.is_null() {
            return Err(status_error(api, st, "transcribe_model_load_file(vad)"));
        }

        let mut sp: TranscribeVadSessionParams = std::mem::zeroed();
        (vad_api.session_params_init)(&mut sp);
        sp.n_threads = threads.clamp(1, 4);

        let mut session: *mut c_void = std::ptr::null_mut();
        let sst = (vad_api.session_init)(model, &sp, &mut session);
        if sst != TRANSCRIBE_OK || session.is_null() {
            (api.model_free)(model);
            return Err(status_error(api, sst, "transcribe_vad_session_init"));
        }
        Ok(VadHandleState {
            path: model_path.to_string(),
            model,
            session,
        })
    }
}

/// Runs Silero neural VAD via `CTranscribe` and refines raw speech segments with pause merging
/// and `MAX_CHUNK_SEC` splitting (matching `plan_vad_chunks` invariants).
fn plan_neural_vad_chunks(
    api: &TranscribeApi,
    vad_st: &VadHandleState,
    pcm_16k: &[f32],
    abort_ptr: *mut c_void,
) -> Result<Vec<(usize, usize)>, AsrError> {
    let Some(vad_api) = api.vad.as_ref() else {
        return Err(AsrError::new(AsrErrorKind::RuntimeUnavailable, "VAD API unavailable"));
    };
    if pcm_16k.is_empty() {
        return Ok(Vec::new());
    }
    let raw_ranges: Vec<(usize, usize)> = unsafe {
        (vad_api.set_abort_callback)(vad_st.session, Some(check_abort_cb), abort_ptr);
        let mut vp: TranscribeVadParams = std::mem::zeroed();
        (vad_api.params_init)(&mut vp);
        vp.threshold = 0.48;
        vp.min_speech_ms = 220;
        vp.min_silence_ms = (MERGE_PAUSE_SEC * 1000.0) as i32;
        vp.speech_pad_ms = (CHUNK_PAD_SEC * 1000.0) as i32;
        vp.max_speech_ms = (MAX_CHUNK_SEC * 1000.0) as i32;

        let st = (vad_api.run)(vad_st.session, pcm_16k.as_ptr(), pcm_16k.len() as c_int, &vp);
        (vad_api.set_abort_callback)(vad_st.session, None, std::ptr::null_mut());
        if st == TRANSCRIBE_ERR_ABORTED {
            return Err(AsrError::new(AsrErrorKind::Aborted, "VAD aborted"));
        }
        if st != TRANSCRIBE_OK {
            return Err(status_error(api, st, "transcribe_vad_run"));
        }
        let mut res: TranscribeVadResult = std::mem::zeroed();
        (vad_api.result_init)(&mut res);
        let rst = (vad_api.get_result)(vad_st.session, &mut res);
        if rst != TRANSCRIBE_OK {
            return Err(status_error(api, rst, "transcribe_vad_get_result"));
        }
        let mut ranges = Vec::with_capacity(res.n_segments.max(0) as usize);
        let n_len = pcm_16k.len();
        for i in 0..res.n_segments {
            let mut seg: TranscribeVadSegment = std::mem::zeroed();
            (vad_api.segment_init)(&mut seg);
            if (vad_api.get_segment)(vad_st.session, i, &mut seg) == TRANSCRIBE_OK {
                let s0 = (seg.start_sample.max(0) as usize).min(n_len);
                let s1 = (seg.end_sample.max(0) as usize).min(n_len);
                if s1 > s0 {
                    ranges.push((s0, s1));
                }
            }
        }
        ranges
    };

    if raw_ranges.is_empty() {
        return Ok(Vec::new());
    }
    let max_samples = (MAX_CHUNK_SEC * TARGET_RATE as f64).round() as usize;
    let min_split = (MIN_FORCE_SPLIT_SEC * TARGET_RATE as f64).round() as usize;
    // Silero already padded both edges by `CHUNK_PAD_SEC` (2 * 0.15s = 0.30s); subtract that
    // overlap so we only merge genuinely adjacent segments rather than swallowing ~0.75s pauses.
    let effective_gap_sec = (MERGE_PAUSE_SEC - CHUNK_PAD_SEC * 2.0).max(0.05);
    let merge_gap = (effective_gap_sec * TARGET_RATE as f64).round() as usize;

    let mut merged: Vec<(usize, usize)> = Vec::new();
    for (a, b) in raw_ranges {
        match merged.last_mut() {
            Some(prev) if a <= prev.1.saturating_add(merge_gap) && b.saturating_sub(prev.0) <= max_samples => {
                prev.1 = prev.1.max(b);
            }
            _ => merged.push((a, b)),
        }
    }

    let mut final_chunks = Vec::with_capacity(merged.len());
    for (mut a, b) in merged {
        while b - a > max_samples {
            let cut = lowest_energy_split(pcm_16k, a, min_split, max_samples);
            if cut <= a {
                break;
            }
            final_chunks.push((a, cut));
            a = cut;
        }
        if b > a {
            final_chunks.push((a, b));
        }
    }
    Ok(final_chunks)
}

/// Groups contiguous chronological chunks into GPU-friendly batches of length-similar utterances
/// (up to `BATCH_MAX_UTTERANCES`, length ratio <= `BATCH_MAX_LENGTH_RATIO`, total samples <= `BATCH_MAX_TOTAL_SAMPLES`)
/// so `transcribe_run_batch` minimizes padding waste while keeping chronological word order.
pub(crate) fn plan_batch_groups(chunks: &[(usize, usize)]) -> Vec<Vec<(usize, usize)>> {
    let mut groups: Vec<Vec<(usize, usize)>> = Vec::new();
    let mut cur: Vec<(usize, usize)> = Vec::new();
    let mut cur_min = usize::MAX;
    let mut cur_max = 0usize;
    let mut cur_total = 0usize;

    for &(a, b) in chunks {
        let len = b.saturating_sub(a);
        if cur.is_empty() {
            cur.push((a, b));
            cur_min = len;
            cur_max = len;
            cur_total = len;
            continue;
        }
        let next_min = cur_min.min(len).max(1);
        let next_max = cur_max.max(len);
        let next_total = cur_total.saturating_add(len);
        let ratio = next_max as f64 / next_min as f64;
        if cur.len() < BATCH_MAX_UTTERANCES
            && ratio <= BATCH_MAX_LENGTH_RATIO
            && next_total <= BATCH_MAX_TOTAL_SAMPLES
        {
            cur.push((a, b));
            cur_min = next_min;
            cur_max = next_max;
            cur_total = next_total;
        } else {
            groups.push(std::mem::take(&mut cur));
            cur.push((a, b));
            cur_min = len;
            cur_max = len;
            cur_total = len;
        }
    }
    if !cur.is_empty() {
        groups.push(cur);
    }
    groups
}

fn pick_dominant_language(votes: &std::collections::HashMap<String, usize>) -> Option<String> {
    votes
        .iter()
        .max_by(|(la, wa), (lb, wb)| wa.cmp(wb).then_with(|| lb.cmp(la)))
        .map(|(lang, _)| lang.clone())
}

#[derive(uniffi::Object)]
pub struct CohereTranscriber {
    api: &'static TranscribeApi,
    model_path: String,
    threads: i32,
    state: Mutex<Option<HandleState>>,
    vad_state: Mutex<Option<VadHandleState>>,
    cancel_gen: AtomicU64,
    active_abort: Mutex<Option<Arc<AtomicBool>>>,
}

impl Drop for CohereTranscriber {
    fn drop(&mut self) {
        if let Ok(mut vguard) = self.vad_state.lock()
            && let Some(vst) = vguard.take()
        {
            free_vad_state(self.api, vst);
        }
        if let Ok(mut guard) = self.state.lock()
            && let Some(mut handle) = guard.take()
        {
            unsafe {
                if !handle.session.is_null() {
                    (self.api.set_abort_callback)(handle.session, None, std::ptr::null_mut());
                    (self.api.session_free)(handle.session);
                    handle.session = std::ptr::null_mut();
                }
                if !handle.model.is_null() {
                    (self.api.model_free)(handle.model);
                    handle.model = std::ptr::null_mut();
                }
            }
        }
    }
}

struct ActiveAbortGuard<'a> {
    slot: &'a Mutex<Option<Arc<AtomicBool>>>,
}

impl Drop for ActiveAbortGuard<'_> {
    fn drop(&mut self) {
        if let Ok(mut g) = self.slot.lock() {
            *g = None;
        }
    }
}

#[uniffi::export]
impl CohereTranscriber {
    #[uniffi::constructor]
    pub fn open(
        model_path: String,
        backend: AsrBackendPreference,
        threads: u32,
        hint_dir: Option<String>,
    ) -> Result<Arc<Self>, AsrError> {
        let api = ensure_api(hint_dir.as_deref())?;
        let n_threads = if threads == 0 { 4 } else { threads.min(16) as i32 };
        let state = open_native(api, &model_path, backend, n_threads)?;
        Ok(Arc::new(Self {
            api,
            model_path,
            threads: n_threads,
            state: Mutex::new(Some(state)),
            vad_state: Mutex::new(None),
            cancel_gen: AtomicU64::new(0),
            active_abort: Mutex::new(None),
        }))
    }

    pub fn active_backend(&self) -> String {
        self.state
            .lock()
            .ok()
            .and_then(|g| g.as_ref().map(|s| s.backend_name.clone()))
            .unwrap_or_default()
    }

    /// Attaches an optional Silero VAD GGUF model (e.g. `silero-vad-v6.2-F32.gguf`, 1.2 MB) so
    /// background music and intros are stripped before transcription. Pass `None` to detach.
    pub fn attach_vad_model(&self, vad_model_path: Option<String>) -> Result<(), AsrError> {
        let mut guard = self
            .vad_state
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "VAD mutex poisoned"))?;
        match vad_model_path.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
            None => {
                if let Some(old) = guard.take() {
                    free_vad_state(self.api, old);
                }
                Ok(())
            }
            Some(path) => {
                if guard.as_ref().is_some_and(|v| v.path == path) {
                    return Ok(());
                }
                let next = open_vad_native(self.api, &path, self.threads)?;
                if let Some(old) = guard.replace(next) {
                    free_vad_state(self.api, old);
                }
                Ok(())
            }
        }
    }

    pub fn cancel(&self) {
        self.cancel_gen.fetch_add(1, Ordering::AcqRel);
        if let Ok(g) = self.active_abort.lock()
            && let Some(flag) = g.as_ref()
        {
            flag.store(true, Ordering::Release);
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn transcribe_samples(
        &self,
        samples: Vec<f32>,
        sample_rate: u32,
        language: Option<String>,
        style: AsrTranscriptStyle,
        offset_sec: f64,
        word_timestamps: bool,
        vad_split: bool,
    ) -> Result<Vec<HeardWord>, AsrError> {
        self.transcribe_samples_detailed(
            samples,
            sample_rate,
            language,
            style,
            offset_sec,
            word_timestamps,
            vad_split,
        )
        .map(|r| r.words)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn transcribe_samples_detailed(
        &self,
        samples: Vec<f32>,
        sample_rate: u32,
        language: Option<String>,
        style: AsrTranscriptStyle,
        offset_sec: f64,
        word_timestamps: bool,
        vad_split: bool,
    ) -> Result<AsrTranscriptResult, AsrError> {
        let my_gen = self.cancel_gen.load(Ordering::Acquire);
        if sample_rate == 0 {
            return Err(AsrError::new(AsrErrorKind::InvalidAudio, "sample_rate must be positive"));
        }
        let norm_lang = normalize_language(language.as_deref())?;
        if samples.is_empty() {
            return Ok(AsrTranscriptResult { words: Vec::new(), detected_language: norm_lang });
        }

        let mut pcm_16k = to_16k(&samples, sample_rate);
        if pcm_16k.is_empty() {
            return Ok(AsrTranscriptResult { words: Vec::new(), detected_language: norm_lang });
        }
        for s in &mut pcm_16k {
            if !s.is_finite() {
                *s = 0.0;
            }
        }

        let c_lang = norm_lang
            .as_deref()
            .map(CString::new)
            .transpose()
            .map_err(|_| AsrError::new(AsrErrorKind::UnsupportedLanguage, "invalid language code"))?;

        let _compute_guard = COMPUTE_LOCK
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "compute mutex poisoned"))?;
        let mut state_guard = self
            .state
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "session mutex poisoned"))?;

        if self.cancel_gen.load(Ordering::Acquire) != my_gen {
            return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
        }

        // If a previous GPU->CPU fallback failed mid-reload, recover cleanly on CPU instead of dereferencing NULL.
        if state_guard.is_none() {
            *state_guard = Some(open_native(
                self.api,
                &self.model_path,
                AsrBackendPreference::Cpu,
                self.threads,
            )?);
        }

        let run_abort = Arc::new(AtomicBool::new(false));
        {
            let mut slot = self
                .active_abort
                .lock()
                .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "abort mutex poisoned"))?;
            *slot = Some(Arc::clone(&run_abort));
        }
        let _abort_guard = ActiveAbortGuard { slot: &self.active_abort };
        if self.cancel_gen.load(Ordering::Acquire) != my_gen {
            return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
        }

        let abort_ptr = (&*run_abort as *const AtomicBool) as *mut c_void;

        // Minimum meaningful slice (100 ms at 16 kHz) to avoid spurious `INPUT_TOO_SHORT`.
        const MIN_SLICE_SAMPLES: usize = 1600;

        let chunks: Vec<(usize, usize)> = if vad_split {
            let neural = self
                .vad_state
                .lock()
                .ok()
                .and_then(|vg| vg.as_ref().map(|vst| plan_neural_vad_chunks(self.api, vst, &pcm_16k, abort_ptr)));
            match neural {
                Some(Ok(v)) => v,
                Some(Err(AsrError::Failed { kind: AsrErrorKind::Aborted, detail })) => {
                    return Err(AsrError::new(AsrErrorKind::Aborted, detail));
                }
                _ => plan_vad_chunks(&pcm_16k),
            }
        } else {
            let mut out = Vec::new();
            let max_s = (MAX_CHUNK_SEC * TARGET_RATE as f64).round() as usize;
            let min_s = (MIN_FORCE_SPLIT_SEC * TARGET_RATE as f64).round() as usize;
            let mut a = 0;
            while pcm_16k.len() - a > max_s {
                let cut = lowest_energy_split(&pcm_16k, a, min_s, max_s);
                if cut <= a {
                    break;
                }
                out.push((a, cut));
                a = cut;
            }
            if pcm_16k.len() > a {
                out.push((a, pcm_16k.len()));
            }
            out
        };

        let valid_chunks: Vec<(usize, usize)> = chunks
            .into_iter()
            .filter(|&(a, b)| b.saturating_sub(a) >= MIN_SLICE_SAMPLES)
            .collect();

        if valid_chunks.is_empty() {
            return Ok(AsrTranscriptResult { words: Vec::new(), detected_language: norm_lang });
        }

        let make_run_params = || -> TranscribeRunParams {
            unsafe {
                let mut rp: TranscribeRunParams = std::mem::zeroed();
                (self.api.run_params_init)(&mut rp);
                rp.task = TRANSCRIBE_TASK_TRANSCRIBE;
                rp.timestamps = if word_timestamps { TRANSCRIBE_TIMESTAMPS_WORD } else { TRANSCRIBE_TIMESTAMPS_NONE };
                rp.language = c_lang.as_ref().map_or(std::ptr::null(), |c| c.as_ptr());
                rp.transcript_style = match style {
                    AsrTranscriptStyle::Verbatim => TRANSCRIBE_STYLE_VERBATIM,
                    AsrTranscriptStyle::Clean => TRANSCRIBE_STYLE_CLEAN,
                };
                rp
            }
        };

        let run_chunk = |st_guard: &HandleState, a: usize, b: usize| -> Result<(Vec<HeardWord>, Option<String>), (c_int, AsrError)> {
            let slice = &pcm_16k[a..b];
            let chunk_offset = offset_sec + (a as f64 / TARGET_RATE as f64);
            let chunk_end = offset_sec + (b as f64 / TARGET_RATE as f64);
            unsafe {
                (self.api.set_abort_callback)(st_guard.session, Some(check_abort_cb), abort_ptr);
                let rp = make_run_params();
                let status = (self.api.run)(st_guard.session, slice.as_ptr(), slice.len() as c_int, &rp);
                (self.api.set_abort_callback)(st_guard.session, None, std::ptr::null_mut());

                if status == TRANSCRIBE_ERR_ABORTED || (self.api.was_aborted)(st_guard.session) {
                    return Err((TRANSCRIBE_ERR_ABORTED, AsrError::new(AsrErrorKind::Aborted, "transcription aborted")));
                }
                if status == TRANSCRIBE_ERR_INPUT_TOO_SHORT {
                    return Ok((Vec::new(), None));
                }
                if status != TRANSCRIBE_OK
                    && status != TRANSCRIBE_ERR_OUTPUT_TRUNCATED
                    && status != TRANSCRIBE_ERR_OUTPUT_REPETITION
                {
                    return Err((status, status_error(self.api, status, "transcribe_run")));
                }

                let mut raw_words: Vec<(String, f64, f64)> = Vec::new();
                if word_timestamps {
                    let count = (self.api.n_words)(st_guard.session);
                    for i in 0..count {
                        let mut w: TranscribeWord = std::mem::zeroed();
                        (self.api.word_init)(&mut w);
                        if (self.api.get_word)(st_guard.session, i, &mut w) == TRANSCRIBE_OK && !w.text.is_null() {
                            let txt = cstr_to_string(w.text);
                            if !txt.is_empty() {
                                let t0 = chunk_offset + (w.t0_ms.max(0) as f64 / 1000.0);
                                let t1 = chunk_offset + (w.t1_ms.max(w.t0_ms).max(0) as f64 / 1000.0);
                                raw_words.push((txt, t0, t1));
                            }
                        }
                    }
                }
                let full = cstr_to_string((self.api.full_text)(st_guard.session));
                let det_lang = self
                    .api
                    .detected_language
                    .map(|f| cstr_to_string(f(st_guard.session)))
                    .filter(|s| !s.trim().is_empty());
                let chunk_words = reconcile_full_text_with_word_anchors(
                    &full,
                    &raw_words,
                    chunk_offset,
                    chunk_end,
                );
                Ok((chunk_words, det_lang))
            }
        };

        let run_group_batched = |st_guard: &HandleState, batch_api: &BatchApi, group: &[(usize, usize)]| -> Result<Vec<(Vec<HeardWord>, Option<String>)>, (c_int, AsrError)> {
            let ptrs: Vec<*const f32> = group.iter().map(|&(a, _)| pcm_16k[a..].as_ptr()).collect();
            let lens: Vec<c_int> = group.iter().map(|&(a, b)| (b - a) as c_int).collect();
            unsafe {
                (self.api.set_abort_callback)(st_guard.session, Some(check_abort_cb), abort_ptr);
                let rp = make_run_params();
                let status = (batch_api.run_batch)(
                    st_guard.session,
                    ptrs.as_ptr(),
                    lens.as_ptr(),
                    group.len() as c_int,
                    &rp,
                );
                (self.api.set_abort_callback)(st_guard.session, None, std::ptr::null_mut());

                if status == TRANSCRIBE_ERR_ABORTED || (self.api.was_aborted)(st_guard.session) {
                    return Err((TRANSCRIBE_ERR_ABORTED, AsrError::new(AsrErrorKind::Aborted, "transcription aborted")));
                }
                if status != TRANSCRIBE_OK {
                    return Err((status, status_error(self.api, status, "transcribe_run_batch")));
                }

                let n_res = (batch_api.batch_n_results)(st_guard.session);
                if n_res != group.len() as c_int {
                    return Err((
                        TRANSCRIBE_ERR_BACKEND,
                        AsrError::new(AsrErrorKind::BackendFailed, format!("batch result mismatch: {n_res} != {}", group.len())),
                    ));
                }

                let mut results = Vec::with_capacity(group.len());
                for (u_idx, &(a, b)) in group.iter().enumerate() {
                    let u_status = (batch_api.batch_status)(st_guard.session, u_idx as c_int);
                    if u_status == TRANSCRIBE_ERR_ABORTED {
                        return Err((TRANSCRIBE_ERR_ABORTED, AsrError::new(AsrErrorKind::Aborted, "transcription aborted")));
                    }
                    if u_status == TRANSCRIBE_ERR_INPUT_TOO_SHORT {
                        results.push((Vec::new(), None));
                        continue;
                    }
                    if u_status != TRANSCRIBE_OK
                        && u_status != TRANSCRIBE_ERR_OUTPUT_TRUNCATED
                        && u_status != TRANSCRIBE_ERR_OUTPUT_REPETITION
                    {
                        return Err((u_status, status_error(self.api, u_status, "transcribe_batch_status")));
                    }
                    let chunk_offset = offset_sec + (a as f64 / TARGET_RATE as f64);
                    let chunk_end = offset_sec + (b as f64 / TARGET_RATE as f64);
                    let mut raw_words: Vec<(String, f64, f64)> = Vec::new();
                    if word_timestamps {
                        let count = (batch_api.batch_n_words)(st_guard.session, u_idx as c_int);
                        for j in 0..count {
                            let mut w: TranscribeWord = std::mem::zeroed();
                            (self.api.word_init)(&mut w);
                            if (batch_api.batch_get_word)(st_guard.session, u_idx as c_int, j, &mut w) == TRANSCRIBE_OK
                                && !w.text.is_null()
                            {
                                let txt = cstr_to_string(w.text);
                                if !txt.is_empty() {
                                    let t0 = chunk_offset + (w.t0_ms.max(0) as f64 / 1000.0);
                                    let t1 = chunk_offset + (w.t1_ms.max(w.t0_ms).max(0) as f64 / 1000.0);
                                    raw_words.push((txt, t0, t1));
                                }
                            }
                        }
                    }
                    let full = cstr_to_string((batch_api.batch_full_text)(st_guard.session, u_idx as c_int));
                    let det_lang = batch_api
                        .batch_detected_language
                        .map(|f| cstr_to_string(f(st_guard.session, u_idx as c_int)))
                        .filter(|s| !s.trim().is_empty());
                    let chunk_words = reconcile_full_text_with_word_anchors(
                        &full,
                        &raw_words,
                        chunk_offset,
                        chunk_end,
                    );
                    results.push((chunk_words, det_lang));
                }
                Ok(results)
            }
        };

        let reload_cpu = |guard: &mut Option<HandleState>| -> Result<(), AsrError> {
            if let Some(mut old) = guard.take() {
                unsafe {
                    if !old.session.is_null() {
                        (self.api.session_free)(old.session);
                        old.session = std::ptr::null_mut();
                    }
                    if !old.model.is_null() {
                        (self.api.model_free)(old.model);
                        old.model = std::ptr::null_mut();
                    }
                }
            }
            let reloaded = open_native(self.api, &self.model_path, AsrBackendPreference::Cpu, self.threads)?;
            *guard = Some(reloaded);
            Ok(())
        };

        let mut all_words = Vec::new();
        let mut lang_votes: std::collections::HashMap<String, usize> = std::collections::HashMap::new();
        let mut record_result = |words: Vec<HeardWord>, det: Option<String>| {
            if let Some(code) = det.and_then(|d| normalize_language(Some(&d)).ok().flatten()) {
                let weight = words.iter().map(|w| w.text.chars().count()).sum::<usize>().max(1);
                *lang_votes.entry(code).or_default() += weight;
            }
            all_words.extend(words);
        };

        let groups = plan_batch_groups(&valid_chunks);
        for group in groups {
            if run_abort.load(Ordering::Acquire) {
                return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
            }
            let use_batch = {
                let handle_ref = state_guard
                    .as_ref()
                    .ok_or_else(|| AsrError::new(AsrErrorKind::BackendFailed, "ASR session unavailable"))?;
                !handle_ref.is_cpu && group.len() >= 2 && self.api.batch.is_some()
            };

            if use_batch {
                let batch_api = self.api.batch.as_ref().unwrap();
                let handle_ref = state_guard.as_ref().unwrap();
                match run_group_batched(handle_ref, batch_api, &group) {
                    Ok(items) => {
                        for (words, det) in items {
                            record_result(words, det);
                        }
                        continue;
                    }
                    Err((TRANSCRIBE_ERR_ABORTED, e)) => return Err(e),
                    Err((TRANSCRIBE_ERR_BACKEND, _)) => {
                        reload_cpu(&mut state_guard)?;
                    }
                    Err((TRANSCRIBE_ERR_NOT_IMPLEMENTED | TRANSCRIBE_ERR_OOM, _)) => {
                        // Fall through cleanly to single-chunk serial path below.
                    }
                    Err((_, _)) => {
                        // Conservative fallback: retry each utterance serially so one bad slice never fails the batch.
                    }
                }
            }

            for (a, b) in group {
                if run_abort.load(Ordering::Acquire) {
                    return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
                }
                let handle_ref = state_guard
                    .as_ref()
                    .ok_or_else(|| AsrError::new(AsrErrorKind::BackendFailed, "ASR session unavailable"))?;
                let is_cpu = handle_ref.is_cpu;
                match run_chunk(handle_ref, a, b) {
                    Ok((words, det)) => record_result(words, det),
                    Err((TRANSCRIBE_ERR_BACKEND, _)) if !is_cpu => {
                        reload_cpu(&mut state_guard)?;
                        let (words, det) = run_chunk(state_guard.as_ref().unwrap(), a, b).map_err(|(_, e)| e)?;
                        record_result(words, det);
                    }
                    Err((_, e)) => return Err(e),
                }
            }
        }

        let detected_language = pick_dominant_language(&lang_votes).or(norm_lang);
        Ok(AsrTranscriptResult {
            words: all_words,
            detected_language,
        })
    }
}

// ---------------------------------------------------------------------------
// Speaker Diarization (Sortformer via `transcribe.cpp` `diarize.h`)
// ---------------------------------------------------------------------------

struct DiarizeHandleState {
    model: *mut c_void,
    session: *mut c_void,
    backend_name: String,
    is_cpu: bool,
}

unsafe impl Send for DiarizeHandleState {}

fn open_diarize_native(
    api: &TranscribeApi,
    model_path: &str,
    backend_pref: AsrBackendPreference,
    threads: i32,
) -> Result<DiarizeHandleState, AsrError> {
    let Some(diar_api) = api.diarize.as_ref() else {
        return Err(AsrError::new(AsrErrorKind::RuntimeUnavailable, "CTranscribe diarize API unavailable"));
    };
    if !Path::new(model_path).is_file() {
        return Err(AsrError::new(
            AsrErrorKind::ModelMissing,
            format!("diarize model file not found: {model_path}"),
        ));
    }
    let c_path = CString::new(model_path)
        .map_err(|_| AsrError::new(AsrErrorKind::InvalidAudio, "invalid diarize model path"))?;

    let try_load = |req_backend: c_int| -> Result<DiarizeHandleState, AsrError> {
        unsafe {
            let mut lp: TranscribeModelLoadParams = std::mem::zeroed();
            (api.model_load_params_init)(&mut lp);
            lp.backend = req_backend;
            lp.no_mmap = false;

            let mut model: *mut c_void = std::ptr::null_mut();
            let st = (api.model_load_file)(c_path.as_ptr(), &lp, &mut model);
            if st != TRANSCRIBE_OK || model.is_null() {
                return Err(status_error(api, st, "transcribe_model_load_file(diarize)"));
            }

            let mut sp: TranscribeDiarizeSessionParams = std::mem::zeroed();
            (diar_api.session_params_init)(&mut sp);
            sp.n_threads = threads.clamp(1, 16);

            let mut session: *mut c_void = std::ptr::null_mut();
            let sst = (diar_api.session_init)(model, &sp, &mut session);
            if sst != TRANSCRIBE_OK || session.is_null() {
                (api.model_free)(model);
                return Err(status_error(api, sst, "transcribe_diarize_session_init"));
            }

            let backend_name = cstr_to_string((api.model_backend)(model));
            let is_cpu = req_backend == TRANSCRIBE_BACKEND_CPU || backend_name.eq_ignore_ascii_case("CPU");
            Ok(DiarizeHandleState {
                model,
                session,
                backend_name,
                is_cpu,
            })
        }
    };

    let primary = match backend_pref {
        AsrBackendPreference::Auto => TRANSCRIBE_BACKEND_AUTO,
        AsrBackendPreference::Cpu => TRANSCRIBE_BACKEND_CPU,
    };
    match try_load(primary) {
        Ok(h) => Ok(h),
        Err(AsrError::Failed { kind: AsrErrorKind::BackendFailed, .. })
            if backend_pref == AsrBackendPreference::Auto =>
        {
            try_load(TRANSCRIBE_BACKEND_CPU)
        }
        Err(e) => Err(e),
    }
}

#[derive(uniffi::Object)]
pub struct CohereDiarizer {
    api: &'static TranscribeApi,
    model_path: String,
    threads: i32,
    state: Mutex<Option<DiarizeHandleState>>,
    cancel_gen: AtomicU64,
    active_abort: Mutex<Option<Arc<AtomicBool>>>,
}

impl Drop for CohereDiarizer {
    fn drop(&mut self) {
        if let Some(diar_api) = self.api.diarize.as_ref()
            && let Ok(mut guard) = self.state.lock()
            && let Some(mut handle) = guard.take()
        {
            unsafe {
                if !handle.session.is_null() {
                    (diar_api.set_abort_callback)(handle.session, None, std::ptr::null_mut());
                    (diar_api.session_free)(handle.session);
                    handle.session = std::ptr::null_mut();
                }
                if !handle.model.is_null() {
                    (self.api.model_free)(handle.model);
                    handle.model = std::ptr::null_mut();
                }
            }
        }
    }
}

#[uniffi::export]
impl CohereDiarizer {
    #[uniffi::constructor]
    pub fn open(
        model_path: String,
        backend: AsrBackendPreference,
        threads: u32,
        hint_dir: Option<String>,
    ) -> Result<Arc<Self>, AsrError> {
        let api = ensure_api(hint_dir.as_deref())?;
        let n_threads = if threads == 0 { 4 } else { threads.min(16) as i32 };
        let state = open_diarize_native(api, &model_path, backend, n_threads)?;
        Ok(Arc::new(Self {
            api,
            model_path,
            threads: n_threads,
            state: Mutex::new(Some(state)),
            cancel_gen: AtomicU64::new(0),
            active_abort: Mutex::new(None),
        }))
    }

    pub fn active_backend(&self) -> String {
        self.state
            .lock()
            .ok()
            .and_then(|g| g.as_ref().map(|s| s.backend_name.clone()))
            .unwrap_or_default()
    }

    pub fn cancel(&self) {
        self.cancel_gen.fetch_add(1, Ordering::AcqRel);
        if let Ok(g) = self.active_abort.lock()
            && let Some(flag) = g.as_ref()
        {
            flag.store(true, Ordering::Release);
        }
    }

    /// Identifies up to 4 speaker turns (`t0..t1`, 1-based `speaker_id`) across an audio buffer.
    pub fn diarize_samples(
        &self,
        samples: Vec<f32>,
        sample_rate: u32,
        offset_sec: f64,
    ) -> Result<Vec<SpeakerTurn>, AsrError> {
        let Some(diar_api) = self.api.diarize.as_ref() else {
            return Err(AsrError::new(AsrErrorKind::RuntimeUnavailable, "CTranscribe diarize API unavailable"));
        };
        let my_gen = self.cancel_gen.load(Ordering::Acquire);
        if sample_rate == 0 {
            return Err(AsrError::new(AsrErrorKind::InvalidAudio, "sample_rate must be positive"));
        }
        if samples.is_empty() {
            return Ok(Vec::new());
        }
        let mut pcm_16k = to_16k(&samples, sample_rate);
        if pcm_16k.len() < 1600 {
            return Ok(Vec::new());
        }
        for s in &mut pcm_16k {
            if !s.is_finite() {
                *s = 0.0;
            }
        }

        let _compute_guard = COMPUTE_LOCK
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "compute mutex poisoned"))?;
        let mut state_guard = self
            .state
            .lock()
            .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "diarize session mutex poisoned"))?;
        if self.cancel_gen.load(Ordering::Acquire) != my_gen {
            return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
        }
        if state_guard.is_none() {
            *state_guard = Some(open_diarize_native(
                self.api,
                &self.model_path,
                AsrBackendPreference::Cpu,
                self.threads,
            )?);
        }

        let run_abort = Arc::new(AtomicBool::new(false));
        {
            let mut slot = self
                .active_abort
                .lock()
                .map_err(|_| AsrError::new(AsrErrorKind::BackendFailed, "abort mutex poisoned"))?;
            *slot = Some(Arc::clone(&run_abort));
        }
        let _abort_guard = ActiveAbortGuard { slot: &self.active_abort };
        if self.cancel_gen.load(Ordering::Acquire) != my_gen {
            return Err(AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"));
        }
        let abort_ptr = (&*run_abort as *const AtomicBool) as *mut c_void;

        let read_segments = |st: &DiarizeHandleState, base_off: f64| -> Vec<SpeakerTurn> {
            unsafe {
                let count = (diar_api.n_segments)(st.session);
                let mut out = Vec::with_capacity(count.max(0) as usize);
                for i in 0..count {
                    let mut seg: TranscribeSpeakerSegment = std::mem::zeroed();
                    (diar_api.speaker_segment_init)(&mut seg);
                    if (diar_api.get_segment)(st.session, i, &mut seg) == TRANSCRIBE_OK && seg.speaker_id > 0 {
                        let t0 = base_off + (seg.t0_ms.max(0) as f64 / 1000.0);
                        let t1 = base_off + (seg.t1_ms.max(seg.t0_ms).max(0) as f64 / 1000.0);
                        if t1 > t0 {
                            out.push(SpeakerTurn {
                                speaker_id: seg.speaker_id as u32,
                                t0,
                                t1,
                            });
                        }
                    }
                }
                out
            }
        };

        // Prefer continuous streaming diarization (preserves speaker identities across the entire
        // episode without flipping IDs at chunk boundaries). Fall back to chunked `run` only if
        // streaming symbols are absent or return NOT_IMPLEMENTED.
        let run_whole = |st: &DiarizeHandleState| -> Result<Vec<SpeakerTurn>, (c_int, AsrError)> {
            if let (Some(s_begin), Some(s_feed), Some(s_flush)) =
                (diar_api.stream_begin, diar_api.stream_feed, diar_api.stream_flush)
            {
                let stream_res: Result<Vec<SpeakerTurn>, (c_int, AsrError)> = unsafe {
                    (diar_api.set_abort_callback)(st.session, Some(check_abort_cb), abort_ptr);
                    let mut dp: TranscribeDiarizeParams = std::mem::zeroed();
                    (diar_api.params_init)(&mut dp);
                    let begin_code = s_begin(st.session, &dp);
                    if begin_code != TRANSCRIBE_OK {
                        (diar_api.set_abort_callback)(st.session, None, std::ptr::null_mut());
                        Err((begin_code, status_error(self.api, begin_code, "transcribe_diarize_stream_begin")))
                    } else {
                        let feed_step = (30.0 * TARGET_RATE as f64).round() as usize;
                        let mut pos = 0usize;
                        let mut err: Option<(c_int, AsrError)> = None;
                        while pos < pcm_16k.len() {
                            if run_abort.load(Ordering::Acquire) {
                                err = Some((
                                    TRANSCRIBE_ERR_ABORTED,
                                    AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"),
                                ));
                                break;
                            }
                            let end = (pos + feed_step).min(pcm_16k.len());
                            let slice = &pcm_16k[pos..end];
                            let fc = s_feed(st.session, slice.as_ptr(), slice.len() as c_int);
                            if fc != TRANSCRIBE_OK {
                                err = Some((
                                    fc,
                                    if fc == TRANSCRIBE_ERR_ABORTED {
                                        AsrError::new(AsrErrorKind::Aborted, "diarization aborted")
                                    } else {
                                        status_error(self.api, fc, "transcribe_diarize_stream_feed")
                                    },
                                ));
                                break;
                            }
                            pos = end;
                        }
                        if err.is_none() {
                            if run_abort.load(Ordering::Acquire) {
                                err = Some((
                                    TRANSCRIBE_ERR_ABORTED,
                                    AsrError::new(AsrErrorKind::Aborted, "cancelled by caller"),
                                ));
                            } else {
                                let flc = s_flush(st.session);
                                if flc != TRANSCRIBE_OK {
                                    err = Some((
                                        flc,
                                        if flc == TRANSCRIBE_ERR_ABORTED {
                                            AsrError::new(AsrErrorKind::Aborted, "diarization aborted")
                                        } else {
                                            status_error(self.api, flc, "transcribe_diarize_stream_flush")
                                        },
                                    ));
                                }
                            }
                        }
                        (diar_api.set_abort_callback)(st.session, None, std::ptr::null_mut());
                        if let Some(e) = err {
                            if let Some(s_reset) = diar_api.stream_reset {
                                s_reset(st.session);
                            }
                            Err(e)
                        } else {
                            Ok(read_segments(st, offset_sec))
                        }
                    }
                };
                match stream_res {
                    Ok(turns) => return Ok(turns),
                    Err((code, e)) if code == TRANSCRIBE_ERR_ABORTED || code == TRANSCRIBE_ERR_BACKEND => {
                        return Err((code, e));
                    }
                    Err(_) => {
                        // Streaming unsupported by this model/runtime; fall through to chunked `run`.
                    }
                }
            }

            let chunk_samples = (DIARIZE_CHUNK_SEC * TARGET_RATE as f64).round() as usize;
            let mut out_all: Vec<SpeakerTurn> = Vec::new();
            let mut cursor = 0usize;
            while cursor < pcm_16k.len() {
                if run_abort.load(Ordering::Acquire) {
                    return Err((TRANSCRIBE_ERR_ABORTED, AsrError::new(AsrErrorKind::Aborted, "cancelled by caller")));
                }
                let end = (cursor + chunk_samples).min(pcm_16k.len());
                let slice = &pcm_16k[cursor..end];
                if slice.len() < 1600 {
                    break;
                }
                let chunk_off = offset_sec + cursor as f64 / TARGET_RATE as f64;
                unsafe {
                    (diar_api.set_abort_callback)(st.session, Some(check_abort_cb), abort_ptr);
                    let mut dp: TranscribeDiarizeParams = std::mem::zeroed();
                    (diar_api.params_init)(&mut dp);
                    let code = (diar_api.run)(st.session, slice.as_ptr(), slice.len() as c_int, &dp);
                    (diar_api.set_abort_callback)(st.session, None, std::ptr::null_mut());
                    if code == TRANSCRIBE_ERR_ABORTED {
                        return Err((code, AsrError::new(AsrErrorKind::Aborted, "diarization aborted")));
                    }
                    if code != TRANSCRIBE_OK {
                        return Err((code, status_error(self.api, code, "transcribe_diarize_run")));
                    }
                    out_all.extend(read_segments(st, chunk_off));
                }
                cursor = end;
            }
            Ok(out_all)
        };

        let handle_ref = state_guard
            .as_ref()
            .ok_or_else(|| AsrError::new(AsrErrorKind::BackendFailed, "diarize session unavailable"))?;
        let is_cpu = handle_ref.is_cpu;
        let mut all_turns = match run_whole(handle_ref) {
            Ok(turns) => turns,
            Err((TRANSCRIBE_ERR_BACKEND, _)) if !is_cpu => {
                if let Some(mut old) = state_guard.take() {
                    unsafe {
                        if !old.session.is_null() {
                            (diar_api.session_free)(old.session);
                            old.session = std::ptr::null_mut();
                        }
                        if !old.model.is_null() {
                            (self.api.model_free)(old.model);
                            old.model = std::ptr::null_mut();
                        }
                    }
                }
                *state_guard = Some(open_diarize_native(
                    self.api,
                    &self.model_path,
                    AsrBackendPreference::Cpu,
                    self.threads,
                )?);
                run_whole(state_guard.as_ref().unwrap()).map_err(|(_, e)| e)?
            }
            Err((_, e)) => return Err(e),
        };

        all_turns.sort_by(|a, b| a.t0.total_cmp(&b.t0).then_with(|| a.speaker_id.cmp(&b.speaker_id)));
        Ok(all_turns)
    }
}

// ---------------------------------------------------------------------------
// Foreign Language Shadowing Evaluator (14-language, Verbatim + 10ms timestamps)
// ---------------------------------------------------------------------------

fn shadow_tokens_match(expected: &str, heard: &str, chinese: bool) -> bool {
    let ea = crate::audiobook::phon::phon(expected, chinese);
    let eb = crate::audiobook::phon::phon(heard, chinese);
    if !ea.is_empty() && !eb.is_empty()
        && ea.len() == eb.len()
        && ea.iter().zip(&eb).all(|(x, y)| crate::audiobook::phon::same(x, y))
    {
        return true;
    }
    let fa = crate::audiobook::phon::fold_word(expected)
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect::<String>();
    let fb = crate::audiobook::phon::fold_word(heard)
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect::<String>();
    !fa.is_empty() && fa == fb
}

/// Evaluates a user's spoken shadowing attempt against a reference sentence using Verbatim ASR
/// output (`HeardWord` with 10ms word-level timestamps).
///
/// Marks every reference word/character as `Matched`, `Missed`, or `Substituted`, counts
/// mid-sentence hesitations (pauses > 0.65s or spoken disfluencies/fillers), and compares
/// speaking pace against the original audio duration when available.
#[uniffi::export]
pub fn evaluate_shadowing(
    reference_text: String,
    heard_words: Vec<HeardWord>,
    language: String,
    reference_duration_sec: Option<f64>,
) -> ShadowingReport {
    let primary_lang = language
        .trim()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let chinese = primary_lang == "zh" || primary_lang == "yue";

    let ref_units: Vec<String> = tokenize_display_units(&reference_text)
        .into_iter()
        .filter(|u| u.chars().any(|c| c.is_alphanumeric()))
        .collect();

    // Flatten heard words into comparable display units with proportional timestamps.
    let mut heard_units: Vec<HeardWord> = Vec::new();
    for hw in heard_words {
        let sub = tokenize_display_units(&hw.text);
        let kept: Vec<String> = sub
            .into_iter()
            .filter(|u| u.chars().any(|c| c.is_alphanumeric()))
            .collect();
        if kept.is_empty() {
            continue;
        }
        let t0 = hw.t0.max(0.0);
        let t1 = hw.t1.max(t0);
        if kept.len() == 1 {
            heard_units.push(HeardWord { text: kept.into_iter().next().unwrap(), t0, t1 });
        } else {
            let step = (t1 - t0) / kept.len() as f64;
            for (k, txt) in kept.into_iter().enumerate() {
                heard_units.push(HeardWord {
                    text: txt,
                    t0: t0 + k as f64 * step,
                    t1: t0 + (k + 1) as f64 * step,
                });
            }
        }
    }

    let n = ref_units.len();
    let m = heard_units.len();
    if n == 0 {
        return ShadowingReport {
            accuracy_pct: 100,
            matched_count: 0,
            total_count: 0,
            hesitation_count: 0,
            pace_ratio: None,
            spoken_seconds: 0.0,
            tokens: Vec::new(),
            extra_words: heard_units.into_iter().map(|h| h.text).collect(),
        };
    }

    // Weighted Levenshtein DP (match=0, del=10, ins=10, sub=15):
    // - A single real substitution ("fox" -> "box") costs 15 < del+ins (20), so it stays Substituted.
    // - An inserted filler before a real word ("um quick" vs "quick") costs ins+match (10) < sub+ins (25)
    //   and ins+match+del (20) < sub+sub (30), so real words always lock onto matches first.
    const COST_DEL: u32 = 10;
    const COST_INS: u32 = 10;
    const COST_SUB: u32 = 15;
    let cols = m + 1;
    let mut dp = vec![0u32; (n + 1) * cols];
    for i in 0..=n {
        dp[i * cols] = i as u32 * COST_DEL;
    }
    for j in 0..=m {
        dp[j] = j as u32 * COST_INS;
    }
    for i in 1..=n {
        for j in 1..=m {
            let matched = shadow_tokens_match(&ref_units[i - 1], &heard_units[j - 1].text, chinese);
            let diag = dp[(i - 1) * cols + (j - 1)] + if matched { 0 } else { COST_SUB };
            let up = dp[(i - 1) * cols + j] + COST_DEL;
            let left = dp[i * cols + (j - 1)] + COST_INS;
            dp[i * cols + j] = diag.min(up).min(left);
        }
    }

    // Backtrack alignment.
    #[derive(Clone, Copy)]
    enum Op {
        Match(usize, usize),
        Sub(usize, usize),
        Miss(usize),
        Extra(usize),
    }
    let mut ops: Vec<Op> = Vec::with_capacity(n + m);
    let (mut i, mut j) = (n, m);
    while i > 0 || j > 0 {
        if i > 0 && j > 0 {
            let matched = shadow_tokens_match(&ref_units[i - 1], &heard_units[j - 1].text, chinese);
            let cost = if matched { 0 } else { COST_SUB };
            if dp[i * cols + j] == dp[(i - 1) * cols + (j - 1)] + cost {
                ops.push(if matched { Op::Match(i - 1, j - 1) } else { Op::Sub(i - 1, j - 1) });
                i -= 1;
                j -= 1;
                continue;
            }
        }
        if i > 0 && dp[i * cols + j] == dp[(i - 1) * cols + j] + COST_DEL {
            ops.push(Op::Miss(i - 1));
            i -= 1;
        } else {
            ops.push(Op::Extra(j - 1));
            j -= 1;
        }
    }
    ops.reverse();

    let mut tokens: Vec<ShadowToken> = Vec::with_capacity(n);
    let mut extra_words: Vec<String> = Vec::new();
    let mut matched_count = 0u32;

    for op in ops {
        match op {
            Op::Match(ri, hi) => {
                matched_count += 1;
                let h = &heard_units[hi];
                tokens.push(ShadowToken {
                    expected: ref_units[ri].clone(),
                    heard: Some(h.text.clone()),
                    kind: ShadowTokenKind::Matched,
                    t0: Some(h.t0),
                    t1: Some(h.t1),
                });
            }
            Op::Sub(ri, hi) => {
                let h = &heard_units[hi];
                tokens.push(ShadowToken {
                    expected: ref_units[ri].clone(),
                    heard: Some(h.text.clone()),
                    kind: ShadowTokenKind::Substituted,
                    t0: Some(h.t0),
                    t1: Some(h.t1),
                });
            }
            Op::Miss(ri) => {
                tokens.push(ShadowToken {
                    expected: ref_units[ri].clone(),
                    heard: None,
                    kind: ShadowTokenKind::Missed,
                    t0: None,
                    t1: None,
                });
            }
            Op::Extra(hi) => {
                extra_words.push(heard_units[hi].text.clone());
            }
        }
    }

    // Detect mid-sentence hesitations: long pauses (> 0.65s between consecutive heard words)
    // plus extra disfluency/repetition words captured by Verbatim mode.
    let mut long_pauses = 0u32;
    for pair in heard_units.windows(2) {
        if pair[1].t0 - pair[0].t1 > 0.65 {
            long_pauses += 1;
        }
    }
    let hesitation_count = long_pauses + extra_words.len() as u32;

    let spoken_seconds = if let (Some(first), Some(last)) = (heard_units.first(), heard_units.last()) {
        (last.t1 - first.t0).max(0.0)
    } else {
        0.0
    };
    let pace_ratio = reference_duration_sec
        .filter(|&d| d > 0.25 && spoken_seconds > 0.25)
        .map(|ref_d| (ref_d / spoken_seconds).clamp(0.3, 2.5) as f32);

    let accuracy_pct = ((matched_count as f64 / n as f64) * 100.0).round().clamp(0.0, 100.0) as u8;

    ShadowingReport {
        accuracy_pct,
        matched_count,
        total_count: n as u32,
        hesitation_count,
        pace_ratio,
        spoken_seconds,
        tokens,
        extra_words,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine_wave(seconds: f64, amp: f32) -> Vec<f32> {
        let n = (seconds * TARGET_RATE as f64) as usize;
        (0..n)
            .map(|i| amp * (2.0 * std::f32::consts::PI * 440.0 * i as f32 / TARGET_RATE as f32).sin())
            .collect()
    }

    fn speech_like_burst(seconds: f64) -> Vec<f32> {
        // Amplitude-modulated signal mimicking syllable envelopes (pauses inside words + peaks).
        let n = (seconds * TARGET_RATE as f64) as usize;
        (0..n)
            .map(|i| {
                let t = i as f32 / TARGET_RATE as f32;
                let env = (0.5 + 0.5 * (2.0 * std::f32::consts::PI * 4.0 * t).sin()).powi(2);
                0.25 * env * (2.0 * std::f32::consts::PI * 220.0 * t).sin()
            })
            .collect()
    }

    #[test]
    #[ignore = "requires YUYUE_TRANSCRIBE_LIB pointing to the bundled native library"]
    fn binding_for_apple_availability_defers_compute_until_session_setup() {
        assert!(apple_runtime_available(None));
        assert!(apple_runtime_available(None));
        let first = *API_CACHE.get().expect("cached binding");
        assert!(BACKENDS_OK.get().is_none());
        let ready = ensure_api(None).expect("initialize compute devices");
        assert!(std::ptr::eq(first, ready));
        assert_eq!(BACKENDS_OK.get(), Some(&true));
    }

    #[test]
    fn vad_skips_silence_and_flat_tone() {
        assert!(plan_vad_chunks(&[]).is_empty());
        assert!(plan_vad_chunks(&vec![0.0; 16_000 * 3]).is_empty());
        assert!(plan_vad_chunks(&sine_wave(2.0, 0.2)).is_empty());
    }

    #[test]
    fn vad_splits_pauses_and_merges_short_clauses() {
        let mut pcm = Vec::new();
        // Clause 1 (3.0s) + short pause (0.2s) + Clause 2 (3.0s) -> merged (~6.2s)
        pcm.extend(speech_like_burst(3.0));
        pcm.extend(vec![0.0; 16_000 / 5]);
        pcm.extend(speech_like_burst(3.0));
        // Long pause (1.0s) -> separate chunk boundary
        pcm.extend(vec![0.0; 16_000]);
        // Clause 3 (5.0s)
        pcm.extend(speech_like_burst(5.0));

        let chunks = plan_vad_chunks(&pcm);
        assert_eq!(chunks.len(), 2, "expected 2 chunks, got {chunks:?}");
        assert!(chunks[0].1 - chunks[0].0 >= 5 * 16_000);
        assert!(chunks[1].1 - chunks[1].0 >= 4 * 16_000);
    }

    #[test]
    fn vad_splits_long_continuous_speech_under_24s() {
        let pcm = speech_like_burst(40.0);
        let chunks = plan_vad_chunks(&pcm);
        assert!(chunks.len() >= 2, "expected forced split of 40s continuous speech: {chunks:?}");
        let max_s = (MAX_CHUNK_SEC * TARGET_RATE as f64) as usize;
        for (a, b) in chunks {
            assert!(b - a <= max_s, "chunk exceeded max: {} samples", b - a);
        }
    }

    #[test]
    fn language_normalization_and_cantonese_rejection() {
        assert_eq!(normalize_language(None).unwrap(), None);
        assert_eq!(normalize_language(Some("")).unwrap(), None);
        assert_eq!(normalize_language(Some("auto")).unwrap(), None);
        assert_eq!(normalize_language(Some("zh-CN")).unwrap(), Some("zh".to_string()));
        assert_eq!(normalize_language(Some("en_US")).unwrap(), Some("en".to_string()));
        let err = normalize_language(Some("yue")).unwrap_err();
        assert!(matches!(err, AsrError::Failed { kind: AsrErrorKind::UnsupportedLanguage, .. }));
    }

    #[test]
    fn status_codes_map_to_typed_error_kinds() {
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_FILE_NOT_FOUND), AsrErrorKind::ModelMissing);
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_GGUF), AsrErrorKind::ModelCorrupt);
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_OOM), AsrErrorKind::OutOfMemory);
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_BACKEND), AsrErrorKind::BackendFailed);
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_UNSUPPORTED_LANGUAGE), AsrErrorKind::UnsupportedLanguage);
        assert_eq!(status_to_error_kind(TRANSCRIBE_ERR_ABORTED), AsrErrorKind::Aborted);
    }

    #[test]
    fn mixed_cjk_and_latin_tokens_stay_intact() {
        let mut out = Vec::new();
        push_split_cjk_words(&mut out, "iPhone发布会", 0.0, 1.0);
        let texts: Vec<&str> = out.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, vec!["iPhone", "发", "布", "会"]);

        out.clear();
        push_split_cjk_words(&mut out, "第2026年，你好！", 0.0, 1.0);
        let texts2: Vec<&str> = out.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts2, vec!["第", "2026", "年，", "你", "好！"]);

        out.clear();
        push_split_cjk_words(&mut out, "他说：“你好！”", 0.0, 1.0);
        let texts3: Vec<&str> = out.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts3, vec!["他", "说：", "“你", "好！”"]);

        out.clear();
        push_split_cjk_words(&mut out, "Cohere 2.0", 0.0, 0.5);
        let texts4: Vec<&str> = out.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts4, vec!["Cohere", "2.0"]);

        out.clear();
        push_split_cjk_words(&mut out, "안녕하세요, 오늘", 0.0, 1.0);
        let texts5: Vec<&str> = out.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts5, vec!["안녕하세요,", "오늘"]);
    }

    #[test]
    fn reconciles_cjk_dropped_byte_fallback_chars_punctuation_and_split_ascii() {
        // Real pattern emitted by transcribe.cpp v0.6.0 on Cohere 2.0 Nano:
        // `full_text` has every char + punctuation, while `get_word` drops `阅`, `测`, `标`, `符`, `戳`,
        // strips punctuation, and splits `2026` / `iPhone` / `Mac`.
        let full = "来到语阅测试。2026年iPhone和Mac时间戳。";
        let anchors = vec![
            ("来".into(), 1.60, 1.84),
            ("到".into(), 1.84, 2.08),
            ("语".into(), 2.08, 2.32),
            // `阅` missing in 2.32..2.48
            // `测` missing in 2.32..2.80
            ("试".into(), 2.80, 3.10),
            ("20".into(), 3.30, 3.60),
            ("2".into(), 3.60, 3.75),
            ("6".into(), 3.75, 3.95),
            ("年".into(), 3.95, 4.15),
            ("i".into(), 4.20, 4.28),
            ("P".into(), 4.28, 4.43),
            ("h".into(), 4.43, 4.76),
            ("one".into(), 4.76, 4.84),
            ("和".into(), 4.84, 5.00),
            ("M".into(), 5.00, 5.24),
            ("ac".into(), 5.24, 5.32),
            ("时".into(), 5.50, 5.74),
            ("间".into(), 5.74, 5.98),
            // `戳` missing at end
        ];
        let words = reconcile_full_text_with_word_anchors(full, &anchors, 0.0, 6.50);
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(
            texts,
            vec!["来", "到", "语", "阅", "测", "试。", "2026", "年", "iPhone", "和", "Mac", "时", "间", "戳。"]
        );
        // Merged ASCII/digit timestamps span the exact subword anchors.
        let y2026 = words.iter().find(|w| w.text == "2026").unwrap();
        assert!((y2026.t0 - 3.30).abs() < 1e-6 && (y2026.t1 - 3.95).abs() < 1e-6);
        let iphone = words.iter().find(|w| w.text == "iPhone").unwrap();
        assert!((iphone.t0 - 4.20).abs() < 1e-6 && (iphone.t1 - 4.84).abs() < 1e-6);
        let mac = words.iter().find(|w| w.text == "Mac").unwrap();
        assert!((mac.t0 - 5.00).abs() < 1e-6 && (mac.t1 - 5.32).abs() < 1e-6);
        // Dropped `阅` & `测` interpolated strictly between `语` (2.32) and `试。` (2.80).
        let yue = words.iter().find(|w| w.text == "阅").unwrap();
        let ce = words.iter().find(|w| w.text == "测").unwrap();
        assert!((yue.t0 - 2.32).abs() < 1e-6 && (ce.t1 - 2.80).abs() < 1e-6 && yue.t1 <= ce.t0 + 1e-6);
        // Trailing dropped `戳。` starts at `间` (5.98) and does not stretch past 0.22s estimate.
        let chuo = words.last().unwrap();
        assert!((chuo.t0 - 5.98).abs() < 1e-6 && chuo.t1 > 5.98 && chuo.t1 <= 6.25);
    }

    #[test]
    fn batch_grouping_respects_length_ratio_and_max_size() {
        let chunks = vec![
            (0, 8 * 16_000),
            (8 * 16_000, 18 * 16_000),   // 10s (ratio 1.25 <= 1.75)
            (18 * 16_000, 29 * 16_000),  // 11s (ratio 1.375 <= 1.75)
            (29 * 16_000, 38 * 16_000),  // 9s  (4 items -> group full)
            (38 * 16_000, 40 * 16_000),  // 2s  (new group)
            (40 * 16_000, 56 * 16_000),  // 16s (ratio 8.0 > 1.75 -> split group)
        ];
        let groups = plan_batch_groups(&chunks);
        assert_eq!(groups.len(), 3);
        assert_eq!(groups[0].len(), 4);
        assert_eq!(groups[1].len(), 1);
        assert_eq!(groups[2].len(), 1);
    }

    #[test]
    fn shadowing_evaluates_accuracy_missed_substituted_hesitations_and_pace() {
        let hw = |text: &str, t0: f64, t1: f64| HeardWord { text: text.into(), t0, t1 };
        let heard = vec![
            hw("The", 0.0, 0.2),
            hw("um", 0.25, 0.45),     // extra verbatim filler
            hw("quick", 0.5, 0.9),
            // "brown" missed
            hw("box", 1.9, 2.3),      // substituted for "fox" + 1.0s hesitation gap before it
            hw("jumps.", 2.35, 2.8),
        ];
        let report = evaluate_shadowing(
            "The quick brown fox jumps.".into(),
            heard,
            "en-US".into(),
            Some(2.8),
        );
        assert_eq!(report.total_count, 5);
        assert_eq!(report.matched_count, 3);
        assert_eq!(report.accuracy_pct, 60);
        assert_eq!(report.extra_words, vec!["um"]);
        assert_eq!(report.hesitation_count, 2); // 1 long pause + 1 filler
        assert!(report.pace_ratio.is_some_and(|p| (p - 1.0).abs() < 0.05));
        assert_eq!(report.tokens[2].kind, ShadowTokenKind::Missed);
        assert_eq!(report.tokens[3].kind, ShadowTokenKind::Substituted);
        assert_eq!(report.tokens[3].heard.as_deref(), Some("box"));

        // French accents & Chinese homophones match cleanly
        let fr = evaluate_shadowing(
            "Café résumé".into(),
            vec![hw("cafe", 0.0, 0.4), hw("resume", 0.45, 0.9)],
            "fr".into(),
            None,
        );
        assert_eq!(fr.accuracy_pct, 100);
        let zh = evaluate_shadowing(
            "你好世界".into(),
            vec![hw("你", 0.0, 0.2), hw("好", 0.2, 0.4), hw("世", 0.4, 0.6), hw("界", 0.6, 0.8)],
            "zh-CN".into(),
            Some(0.8),
        );
        assert_eq!(zh.accuracy_pct, 100);

        // Arabic harakat & NFD combining marks must stay attached inside a single display unit.
        assert_eq!(tokenize_display_units("أَهْلاً بِكُمْ"), vec!["أَهْلاً", "بِكُمْ"]);
        assert_eq!(tokenize_display_units("cafe\u{0301} naive"), vec!["cafe\u{0301}", "naive"]);
        let ar = evaluate_shadowing(
            "أَهْلاً بِكُمْ".into(),
            vec![hw("اهلا", 0.0, 0.4), hw("بكم", 0.45, 0.9)],
            "ar".into(),
            None,
        );
        assert_eq!(ar.accuracy_pct, 100);
    }
}
