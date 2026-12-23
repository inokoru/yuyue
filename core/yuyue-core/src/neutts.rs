//! Cross-platform on-device neural TTS & local voice cloning via `NeuTTS Mini 1`
//! (`libneutts` / `NeuTTS.framework` / `libneutts.so` / `neutts.dll`, loaded dynamically at runtime).
//!
//! Keeps `yuyue-core` free of C++ build-time coupling while centralizing:
//! - Safe dynamic library resolution & ABI binding (zero symbol clash with `transcribe.cpp` ggml)
//! - Hard telemetry disablement (`options.telemetry = 0` + `neutts_telemetry_caller_sends()`)
//! - 9-language code normalization (preserving `en-GB` British TN) & 22 built-in voice metadata
//! - Automatic sentence segmentation keeping each synthesis call safely inside the 30 s engine cap
//! - Real-time streaming PCM + word-timing callbacks with instant atomic cancellation
//! - Local 5–8 s voice cloning (`neutts_voice_create_ex`) with typed quality warning flags

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use serde::{Deserialize, Serialize};

use crate::drama::CharacterGender;

pub const NEUTTS_SAMPLE_RATE: u32 = 24_000;

const NEUTTS_OK: c_int = 0;
const NEUTTS_ERR_INVALID_ARG: c_int = 1;
const NEUTTS_ERR_NOT_FOUND: c_int = 2;
const NEUTTS_ERR_INVALID_MODEL: c_int = 3;
const NEUTTS_ERR_INVALID_VOICE: c_int = 4;
const NEUTTS_ERR_UNSUPPORTED_LANGUAGE: c_int = 5;
const NEUTTS_ERR_OUT_OF_MEMORY: c_int = 6;
const NEUTTS_ERR_INTERNAL: c_int = 7;

const NEUTTS_NEURAL_ENGINE_BACKGROUND: c_int = 0;
const NEUTTS_NEURAL_ENGINE_OFF: c_int = 2;

const NEUTTS_COMPUTE_CPU: c_int = 0;
const NEUTTS_COMPUTE_CPU_LOADING: c_int = 1;
const NEUTTS_COMPUTE_NEURAL_ENGINE: c_int = 2;

const NEUTTS_VOICE_WARN_SHORT: u32 = 1 << 0;
const NEUTTS_VOICE_WARN_LONG: u32 = 1 << 1;
const NEUTTS_VOICE_WARN_EDGE_NOISE: u32 = 1 << 2;
const NEUTTS_VOICE_WARN_TIMING: u32 = 1 << 3;

const SUPPORTED_LANGUAGES: [&str; 9] = ["zh", "en", "ja", "ko", "fr", "de", "es", "it", "pt"];

/// Maximum target character budgets per synthesis call to stay comfortably inside NeuTTS's 30 s cap.
const MAX_CJK_CHARS_PER_SEGMENT: usize = 120;
const MAX_LATIN_CHARS_PER_SEGMENT: usize = 260;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum NeuTtsCompute {
    Cpu,
    CpuLoading,
    NeuralEngine,
}

impl NeuTtsCompute {
    fn from_raw(raw: c_int) -> Self {
        match raw {
            NEUTTS_COMPUTE_NEURAL_ENGINE => Self::NeuralEngine,
            NEUTTS_COMPUTE_CPU_LOADING => Self::CpuLoading,
            NEUTTS_COMPUTE_CPU => Self::Cpu,
            _ => Self::Cpu,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NeuTtsErrorKind {
    RuntimeUnavailable,
    InvalidArg,
    NotFound,
    InvalidModel,
    InvalidVoice,
    UnsupportedLanguage,
    OutOfMemory,
    Cancelled,
    Internal,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NeuTtsError {
    #[error("{detail}")]
    Failed { kind: NeuTtsErrorKind, detail: String },
}

impl NeuTtsError {
    fn new(kind: NeuTtsErrorKind, detail: impl Into<String>) -> Self {
        Self::Failed { kind, detail: detail.into() }
    }

    fn from_status(status: c_int, fallback: &str, api: &NeuttsApi) -> Self {
        let detail = unsafe {
            let ptr = (api.last_error)();
            if ptr.is_null() {
                fallback.to_string()
            } else {
                let s = CStr::from_ptr(ptr).to_string_lossy().trim().to_string();
                if s.is_empty() { fallback.to_string() } else { s }
            }
        };
        Self::new(map_status_kind(status), detail)
    }
}

fn map_status_kind(status: c_int) -> NeuTtsErrorKind {
    match status {
        NEUTTS_ERR_INVALID_ARG => NeuTtsErrorKind::InvalidArg,
        NEUTTS_ERR_NOT_FOUND => NeuTtsErrorKind::NotFound,
        NEUTTS_ERR_INVALID_MODEL => NeuTtsErrorKind::InvalidModel,
        NEUTTS_ERR_INVALID_VOICE => NeuTtsErrorKind::InvalidVoice,
        NEUTTS_ERR_UNSUPPORTED_LANGUAGE => NeuTtsErrorKind::UnsupportedLanguage,
        NEUTTS_ERR_OUT_OF_MEMORY => NeuTtsErrorKind::OutOfMemory,
        NEUTTS_ERR_INTERNAL => NeuTtsErrorKind::Internal,
        _ => NeuTtsErrorKind::Internal,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum NeuTtsVoiceWarning {
    Short,
    Long,
    EdgeNoise,
    Timing,
}

fn decode_voice_warnings(bits: u32) -> Vec<NeuTtsVoiceWarning> {
    let mut out = Vec::new();
    if bits & NEUTTS_VOICE_WARN_SHORT != 0 {
        out.push(NeuTtsVoiceWarning::Short);
    }
    if bits & NEUTTS_VOICE_WARN_LONG != 0 {
        out.push(NeuTtsVoiceWarning::Long);
    }
    if bits & NEUTTS_VOICE_WARN_EDGE_NOISE != 0 {
        out.push(NeuTtsVoiceWarning::EdgeNoise);
    }
    if bits & NEUTTS_VOICE_WARN_TIMING != 0 {
        out.push(NeuTtsVoiceWarning::Timing);
    }
    out
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct NeuTtsVoiceSpec {
    /// Stable voice identifier (`"neutts.mei"`, `"neutts.amelia"`, ...).
    pub id: String,
    /// Filename stem inside `voices/` (`"mei"`, `"amelia"`, ... -> `voices/<voice_key>.mtv`).
    pub voice_key: String,
    /// Localized display name shown in voice pickers.
    pub name: String,
    /// Primary ISO 639-1 language code (`"zh"`, `"en"`, `"ja"`, `"ko"`, `"fr"`, `"de"`, `"es"`, `"it"`, `"pt"`).
    pub lang: String,
    pub gender: CharacterGender,
    /// Default recommended narrator for this language.
    pub narrator: bool,
    /// Concise timbre summary.
    pub summary: String,
    /// Reference clip transcript required by `neutts_voice_open`.
    pub transcript: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct NeuTtsWord {
    pub text: String,
    pub start_s: f64,
    pub end_s: f64,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct NeuTtsAudio {
    pub samples: Vec<f32>,
    pub sample_rate: u32,
    pub words: Vec<NeuTtsWord>,
    pub cut_short: bool,
    pub compute: NeuTtsCompute,
}

#[uniffi::export(callback_interface)]
pub trait NeuTtsStreamSink: Send + Sync {
    /// Delivers a 24 kHz mono PCM chunk in `[-1, 1]`. Return `false` to abort synthesis immediately.
    fn on_audio(&self, samples: Vec<f32>) -> bool;
    /// Delivers word-level timings in seconds as soon as they finalize during streaming.
    fn on_word(&self, word: NeuTtsWord);
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NeuttsOptions {
    n_threads: c_int,
    data_dir: *const c_char,
    neural_engine: c_int,
    telemetry: c_int,
    reserved: [c_int; 4],
}

type AudioCallback = extern "C" fn(samples: *const f32, n_samples: usize, user: *mut c_void) -> c_int;
type WordCallback = extern "C" fn(index: c_int, text: *const c_char, start_s: f64, end_s: f64, user: *mut c_void);

struct NeuttsApi {
    _handle: usize,
    version: unsafe extern "C" fn() -> *const c_char,
    last_error: unsafe extern "C" fn() -> *const c_char,
    options_default: unsafe extern "C" fn() -> NeuttsOptions,
    model_open: unsafe extern "C" fn(*const c_char, *const c_char, *const NeuttsOptions, *mut *mut c_void) -> c_int,
    model_close: unsafe extern "C" fn(*mut c_void),
    model_compute: unsafe extern "C" fn(*const c_void) -> c_int,
    supports_language: unsafe extern "C" fn(*const c_void, *const c_char) -> c_int,
    voice_open: unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char, *const c_char, *mut *mut c_void) -> c_int,
    voice_close: unsafe extern "C" fn(*mut c_void),
    voice_create_ex: unsafe extern "C" fn(
        *mut c_void,
        *const c_char,
        *const f32,
        usize,
        c_int,
        *const c_char,
        *const c_char,
        *const c_char,
        *mut u32,
    ) -> c_int,
    synthesize_stream_words: unsafe extern "C" fn(
        *mut c_void,
        *const c_void,
        *const c_char,
        *const c_char,
        u64,
        Option<AudioCallback>,
        Option<WordCallback>,
        *mut c_void,
        *mut *mut c_void,
    ) -> c_int,
    audio_samples: unsafe extern "C" fn(*const c_void, *mut usize) -> *const f32,
    audio_cut_short: unsafe extern "C" fn(*const c_void) -> c_int,
    audio_compute: unsafe extern "C" fn(*const c_void) -> c_int,
    audio_word_count: unsafe extern "C" fn(*const c_void) -> c_int,
    audio_word: unsafe extern "C" fn(*const c_void, c_int, *mut *const c_char, *mut f64, *mut f64) -> c_int,
    audio_free: unsafe extern "C" fn(*mut c_void),
    telemetry_caller_sends: Option<unsafe extern "C" fn()>,
}

// Loaded C library symbols remain valid for the lifetime of the process.
unsafe impl Send for NeuttsApi {}
unsafe impl Sync for NeuttsApi {}

static API_CACHE: OnceLock<&'static NeuttsApi> = OnceLock::new();
static API_INIT_LOCK: Mutex<()> = Mutex::new(());

#[cfg(unix)]
mod dynload {
    use std::ffi::{CStr, CString, c_char, c_int, c_void};

    #[cfg(target_vendor = "apple")]
    const RTLD_FLAGS: c_int = 0x2 | 0x4; // RTLD_NOW | RTLD_LOCAL
    #[cfg(all(target_os = "android", target_pointer_width = "32"))]
    const RTLD_FLAGS: c_int = 0x0;
    #[cfg(not(any(target_vendor = "apple", all(target_os = "android", target_pointer_width = "32"))))]
    const RTLD_FLAGS: c_int = 0x2;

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

unsafe fn load_sym<T: Copy>(handle: usize, name: &CStr) -> Result<T, String> {
    let ptr = unsafe { dynload::sym(handle, name) }
        .ok_or_else(|| format!("missing symbol {}", name.to_string_lossy()))?;
    debug_assert_eq!(std::mem::size_of::<T>(), std::mem::size_of::<*mut c_void>());
    Ok(unsafe { std::mem::transmute_copy(&ptr) })
}

unsafe fn load_sym_opt<T: Copy>(handle: usize, name: &CStr) -> Option<T> {
    let ptr = unsafe { dynload::sym(handle, name) }?;
    debug_assert_eq!(std::mem::size_of::<T>(), std::mem::size_of::<*mut c_void>());
    Some(unsafe { std::mem::transmute_copy(&ptr) })
}

fn candidate_library_paths(hint_dir: Option<&str>) -> Vec<Option<String>> {
    let mut out: Vec<Option<String>> = Vec::new();
    if let Ok(env_path) = std::env::var("YUYUE_NEUTTS_LIB")
        && !env_path.trim().is_empty()
    {
        out.push(Some(env_path));
    }
    if let Some(dir) = hint_dir.map(str::trim).filter(|s| !s.is_empty()) {
        let p = Path::new(dir);
        #[cfg(target_vendor = "apple")]
        {
            out.push(Some(p.join("NeuTTS.framework/NeuTTS").to_string_lossy().into_owned()));
            out.push(Some(p.join("libneutts.dylib").to_string_lossy().into_owned()));
        }
        #[cfg(all(unix, not(target_vendor = "apple")))]
        {
            out.push(Some(p.join("libneutts.so").to_string_lossy().into_owned()));
        }
        #[cfg(windows)]
        {
            out.push(Some(p.join("neutts.dll").to_string_lossy().into_owned()));
        }
    }
    #[cfg(target_vendor = "apple")]
    {
        out.push(None);
        out.push(Some("@rpath/NeuTTS.framework/NeuTTS".to_string()));
        out.push(Some("libneutts.dylib".to_string()));
    }
    #[cfg(all(unix, not(target_vendor = "apple")))]
    {
        out.push(Some("libneutts.so".to_string()));
    }
    #[cfg(windows)]
    {
        out.push(Some("neutts.dll".to_string()));
    }
    out
}

fn try_bind_api(handle: usize) -> Result<NeuttsApi, String> {
    unsafe {
        let api = NeuttsApi {
            _handle: handle,
            version: load_sym(handle, c"neutts_version")?,
            last_error: load_sym(handle, c"neutts_last_error")?,
            options_default: load_sym(handle, c"neutts_options_default")?,
            model_open: load_sym(handle, c"neutts_model_open")?,
            model_close: load_sym(handle, c"neutts_model_close")?,
            model_compute: load_sym(handle, c"neutts_model_compute")?,
            supports_language: load_sym(handle, c"neutts_supports_language")?,
            voice_open: load_sym(handle, c"neutts_voice_open")?,
            voice_close: load_sym(handle, c"neutts_voice_close")?,
            voice_create_ex: load_sym(handle, c"neutts_voice_create_ex")?,
            synthesize_stream_words: load_sym(handle, c"neutts_synthesize_stream_words")?,
            audio_samples: load_sym(handle, c"neutts_audio_samples")?,
            audio_cut_short: load_sym(handle, c"neutts_audio_cut_short")?,
            audio_compute: load_sym(handle, c"neutts_audio_compute")?,
            audio_word_count: load_sym(handle, c"neutts_audio_word_count")?,
            audio_word: load_sym(handle, c"neutts_audio_word")?,
            audio_free: load_sym(handle, c"neutts_audio_free")?,
            telemetry_caller_sends: load_sym_opt(handle, c"neutts_telemetry_caller_sends"),
        };
        // Defense-in-depth: disable the library's platform telemetry scheduler even if a custom build
        // was ever compiled without `-DNEUTTS_TELEMETRY_DEFAULT=-1`.
        if let Some(disable_sched) = api.telemetry_caller_sends {
            disable_sched();
        }
        let _ = (api.version)();
        Ok(api)
    }
}

fn bind_api(hint_dir: Option<&str>) -> Result<&'static NeuttsApi, NeuTtsError> {
    if let Some(cached) = API_CACHE.get() {
        return Ok(*cached);
    }
    let _guard = API_INIT_LOCK
        .lock()
        .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::RuntimeUnavailable, "neutts init mutex poisoned"))?;
    if let Some(cached) = API_CACHE.get() {
        return Ok(*cached);
    }
    let mut last_err = String::from("NeuTTS native library not found");
    for cand in candidate_library_paths(hint_dir) {
        let is_default = cand.is_none();
        if let Some(handle) = dynload::open_lib(cand.as_deref()) {
            match try_bind_api(handle) {
                Ok(api) => {
                    let leaked: &'static NeuttsApi = Box::leak(Box::new(api));
                    let _ = API_CACHE.set(leaked);
                    return Ok(leaked);
                }
                Err(e) => {
                    dynload::close_lib(handle, is_default);
                    last_err = e;
                }
            }
        }
    }
    Err(NeuTtsError::new(NeuTtsErrorKind::RuntimeUnavailable, last_err))
}

/// Checks whether the `libneutts` shared library is available on this device.
#[uniffi::export]
pub fn neutts_runtime_available(hint_dir: Option<String>) -> bool {
    // On x86_64 desktop CPUs, NeuTTS Mini 1 requires AVX2 + FMA + F16C.
    #[cfg(any(target_arch = "x86", target_arch = "x86_64"))]
    {
        if !(std::arch::is_x86_feature_detected!("avx2")
            && std::arch::is_x86_feature_detected!("fma")
            && std::arch::is_x86_feature_detected!("f16c"))
        {
            return false;
        }
    }
    bind_api(hint_dir.as_deref()).is_ok()
}

/// Returns the 9 ISO 639-1 language codes supported by NeuTTS Mini 1.
#[uniffi::export]
pub fn neutts_supported_languages() -> Vec<String> {
    SUPPORTED_LANGUAGES.iter().map(|s| (*s).to_string()).collect()
}

/// Normalizes a BCP 47 language tag to a NeuTTS language code (preserving `"en-GB"` for British TN).
#[uniffi::export]
pub fn neutts_normalize_language(raw: String) -> String {
    normalize_language_str(&raw).to_string()
}

fn normalize_language_str(raw: &str) -> &'static str {
    let norm = raw.trim().replace('_', "-").to_ascii_lowercase();
    if norm.is_empty() {
        return "zh";
    }
    if norm == "en-gb" || norm.starts_with("en-gb-") {
        return "en-GB";
    }
    let primary = norm.split('-').next().unwrap_or("");
    match primary {
        "zh" | "cmn" => "zh",
        "en" => "en",
        "ja" | "jp" => "ja",
        "ko" => "ko",
        "fr" => "fr",
        "de" => "de",
        "es" => "es",
        "it" => "it",
        "pt" => "pt",
        _ => "en",
    }
}

fn is_supported_language_tag(raw: &str) -> bool {
    let norm = raw.trim().replace('_', "-").to_ascii_lowercase();
    let primary = norm.split('-').next().unwrap_or("");
    matches!(primary, "zh" | "cmn" | "en" | "ja" | "jp" | "ko" | "fr" | "de" | "es" | "it" | "pt")
}

/// Built-in 22-voice catalog for `NeuTTS Mini 1` (exact keys and transcripts from `neutts/voices/voices.json`).
#[uniffi::export]
pub fn neutts_builtin_voices() -> Vec<NeuTtsVoiceSpec> {
    let raw: &[(&str, (&str, &str), &str, CharacterGender, bool, (&str, &str), &str)] = &[
        // Chinese (3)
        ("mei", ("梅音", "Mei"), "zh", CharacterGender::F, true,
         ("自然清润 · 默认中文女声", "Warm and clear · Default Mandarin female"),
         "薄墙不可能长时间抵抗得住一次坚决的"),
        ("wei", ("明远", "Wei"), "zh", CharacterGender::M, true,
         ("沉稳清晰 · 中文男声", "Steady and clear · Mandarin male"),
         "原子如此微小,以至于这句话末尾的句号处可以"),
        ("hao", ("子豪", "Hao"), "zh", CharacterGender::M, false,
         ("朗润自然 · 中文男声", "Natural narrative · Mandarin male"),
         "土耳其三面环海：西面是爱琴海，北面是黑海"),
        // English (2)
        ("amelia", ("Amelia", "Amelia"), "en", CharacterGender::F, true,
         ("清晰自然 · 默认英文女声", "Clear and natural · Default English female"),
         "It is part of the National Underground Railroad Network"),
        ("oscar", ("Oscar", "Oscar"), "en", CharacterGender::M, true,
         ("沉稳从容 · 英文男声", "Calm and resonant · English male"),
         "Bitcoin mining can be done with graphics cards"),
        // Japanese (2)
        ("haruka", ("Haruka", "Haruka"), "ja", CharacterGender::F, true,
         ("柔和自然 · 默认日文女声", "Gentle and natural · Default Japanese female"),
         "この共鳴では、磁場と電波の作用で"),
        ("kenji", ("Kenji", "Kenji"), "ja", CharacterGender::M, false,
         ("清晰沉稳 · 日文男声", "Clear and steady · Japanese male"),
         "昆虫という呼称を正式な意味で使用しています。"),
        // Korean (2)
        ("minji", ("Minji", "Minji"), "ko", CharacterGender::F, true,
         ("清澈自然 · 默认韩文女声", "Clear and natural · Default Korean female"),
         "잠수함은 물밑에서 움직이도록 설계된 배이며,"),
        ("junho", ("Junho", "Junho"), "ko", CharacterGender::M, false,
         ("稳重平和 · 韩文男声", "Steady and calm · Korean male"),
         "이십 세기의 연구에 따르면 숨겨지거나 나타나는 두 가지 유전적"),
        // French (3)
        ("camille", ("Camille", "Camille"), "fr", CharacterGender::F, true,
         ("优雅自然 · 默认法语女声", "Natural and crisp · Default French female"),
         "Il peut être tiré en fil fin, qui peut être tordu"),
        ("chloe", ("Chloé", "Chloé"), "fr", CharacterGender::F, false,
         ("轻快明朗 · 法语女声", "Light and clear · French female"),
         "Il peut être tiré en fil fin, qui peut être tordu et tressé."),
        ("louis", ("Louis", "Louis"), "fr", CharacterGender::M, false,
         ("温和沉稳 · 法语男声", "Warm and steady · French male"),
         "très vivante des penchants spirituels de Muhammad."),
        // German (3)
        ("jonas", ("Jonas", "Jonas"), "de", CharacterGender::M, true,
         ("清晰稳重 · 默认德语男声", "Clear and steady · Default German male"),
         "jeden, vom König bis zum einfachen Bürger."),
        ("lena", ("Lena", "Lena"), "de", CharacterGender::F, false,
         ("柔和自然 · 德语女声", "Warm and natural · German female"),
         "Partikeln – Neutronen und Protonen."),
        ("felix", ("Felix", "Felix"), "de", CharacterGender::M, false,
         ("明快流畅 · 德语男声", "Lively and fluent · German male"),
         "Man darf gespannt sein, was aus der Tastatur werden wird, wenn etwas"),
        // Spanish (3)
        ("lucia", ("Lucía", "Lucía"), "es", CharacterGender::F, true,
         ("自然明朗 · 默认西班牙语女声", "Bright and natural · Default Spanish female"),
         "en las aves que todavía las asemejan a los dinosaurios."),
        ("carmen", ("Carmen", "Carmen"), "es", CharacterGender::F, false,
         ("温润清晰 · 西班牙语女声", "Warm and clear · Spanish female"),
         "Un ejemplo es visitar, tomar fotografías"),
        ("diego", ("Diego", "Diego"), "es", CharacterGender::M, false,
         ("沉稳自然 · 西班牙语男声", "Steady and natural · Spanish male"),
         "Sus adeptos se proponen adoptar ciertas formas de vida"),
        // Italian (2)
        ("giulia", ("Giulia", "Giulia"), "it", CharacterGender::F, true,
         ("自然流畅 · 默认意大利语女声", "Natural and expressive · Default Italian female"),
         "Il termine acaro è usato formalmente dagli entomologi"),
        ("marco", ("Marco", "Marco"), "it", CharacterGender::M, false,
         ("沉稳清晰 · 意大利语男声", "Calm and clear · Italian male"),
         "gli studenti possono accedere alle informazioni in qualsiasi momento."),
        // Portuguese (2)
        ("rafael", ("Rafael", "Rafael"), "pt", CharacterGender::M, true,
         ("自然沉稳 · 默认葡萄牙语男声", "Warm and steady · Default Portuguese male"),
         "quilômetros de espessura no lado visível"),
        ("beatriz", ("Beatriz", "Beatriz"), "pt", CharacterGender::F, false,
         ("柔和明朗 · 葡萄牙语女声", "Soft and clear · Portuguese female"),
         "pode decidir que criar um bebê não é do interesse deles,"),
    ];

    raw.iter()
        .map(|&(key, (name_zh, name_en), lang, gender, narrator, (sum_zh, sum_en), transcript)| {
            NeuTtsVoiceSpec {
                id: format!("neutts.{key}"),
                voice_key: key.to_string(),
                name: crate::i18n::tr(name_zh, name_en),
                lang: lang.to_string(),
                gender,
                narrator,
                summary: crate::i18n::tr(sum_zh, sum_en),
                transcript: transcript.to_string(),
            }
        })
        .collect()
}

/// Splits text into natural segments sized safely below NeuTTS Mini 1's 30 s per-call cap.
#[uniffi::export]
pub fn neutts_split_segments(text: String, lang: String) -> Vec<String> {
    split_segments_str(&text, &lang)
}

fn is_cjk_like_lang(lang: &str) -> bool {
    let norm = normalize_language_str(lang);
    matches!(norm, "zh" | "ja" | "ko")
}

fn is_strong_break(ch: char) -> bool {
    matches!(ch, '。' | '！' | '？' | '!' | '?' | '\n' | ';' | '；' | '…')
}

fn is_soft_break(ch: char) -> bool {
    matches!(ch, '，' | ',' | '、' | '：' | ':' | '—' | '–')
}

fn split_segments_str(text: &str, lang: &str) -> Vec<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let max_chars = if is_cjk_like_lang(lang) {
        MAX_CJK_CHARS_PER_SEGMENT
    } else {
        MAX_LATIN_CHARS_PER_SEGMENT
    };
    if trimmed.chars().count() <= max_chars {
        return vec![trimmed.to_string()];
    }

    let chars: Vec<char> = trimmed.chars().collect();
    let mut out = Vec::new();
    let mut start = 0usize;
    while start < chars.len() {
        while start < chars.len() && chars[start].is_whitespace() {
            start += 1;
        }
        if start >= chars.len() {
            break;
        }
        let end_limit = (start + max_chars).min(chars.len());
        if end_limit == chars.len() {
            let s: String = chars[start..].iter().collect();
            let s = s.trim();
            if !s.is_empty() {
                out.push(s.to_string());
            }
            break;
        }

        // Prefer a strong sentence boundary in the latter two-thirds of the window, then a soft clause
        // boundary, then whitespace (for spaced scripts), finally a hard split at `end_limit`.
        let min_preferred = start + max_chars / 3;
        let mut split_at = None;
        for i in (min_preferred..end_limit).rev() {
            let ch = chars[i];
            if is_strong_break(ch) || (ch == '.' && chars.get(i + 1).is_some_and(|n| n.is_whitespace())) {
                split_at = Some(i + 1);
                break;
            }
        }
        if split_at.is_none() {
            for i in (min_preferred..end_limit).rev() {
                if is_soft_break(chars[i]) {
                    split_at = Some(i + 1);
                    break;
                }
            }
        }
        if split_at.is_none() && !is_cjk_like_lang(lang) {
            for i in (min_preferred..end_limit).rev() {
                if chars[i].is_whitespace() {
                    split_at = Some(i);
                    break;
                }
            }
        }
        let cut = split_at.unwrap_or(end_limit).max(start + 1);
        let piece: String = chars[start..cut].iter().collect();
        let piece = piece.trim();
        if !piece.is_empty() {
            out.push(piece.to_string());
        }
        start = cut;
    }
    out
}

struct CachedVoice {
    key: (String, String, String),
    ptr: *mut c_void,
}

struct EngineState {
    model: *mut c_void,
    cached_voice: Option<CachedVoice>,
}

// Exclusive access is enforced by `Mutex<EngineState>` (NeuTTS requires one call per model at a time).
unsafe impl Send for EngineState {}

#[derive(uniffi::Object)]
pub struct NeuTtsEngine {
    api: &'static NeuttsApi,
    state: Mutex<EngineState>,
    cancelled: AtomicBool,
}

impl Drop for NeuTtsEngine {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.state.lock() {
            // `neutts.h` contract: always close voices before closing their parent model.
            if let Some(voice) = guard.cached_voice.take() {
                unsafe { (self.api.voice_close)(voice.ptr) };
            }
            if !guard.model.is_null() {
                unsafe { (self.api.model_close)(guard.model) };
                guard.model = std::ptr::null_mut();
            }
        }
    }
}

struct StreamBridgeCtx<'a> {
    cancelled: &'a AtomicBool,
    sink: Option<&'a dyn NeuTtsStreamSink>,
    time_offset_s: f64,
    aborted: bool,
}

extern "C" fn bridge_on_audio(samples: *const f32, n_samples: usize, user: *mut c_void) -> c_int {
    if user.is_null() {
        return 0;
    }
    let ctx = unsafe { &mut *(user as *mut StreamBridgeCtx<'_>) };
    if ctx.cancelled.load(Ordering::Acquire) {
        ctx.aborted = true;
        return 0;
    }
    if let Some(sink) = ctx.sink
        && !samples.is_null()
        && n_samples > 0
    {
        let slice = unsafe { std::slice::from_raw_parts(samples, n_samples) };
        if !sink.on_audio(slice.to_vec()) {
            ctx.aborted = true;
            return 0;
        }
    }
    1
}

extern "C" fn bridge_on_word(
    _index: c_int,
    text: *const c_char,
    start_s: f64,
    end_s: f64,
    user: *mut c_void,
) {
    if user.is_null() || text.is_null() {
        return;
    }
    let ctx = unsafe { &*(user as *const StreamBridgeCtx<'_>) };
    if ctx.aborted || ctx.cancelled.load(Ordering::Acquire) {
        return;
    }
    if let Some(sink) = ctx.sink {
        let word = unsafe { CStr::from_ptr(text) }.to_string_lossy().into_owned();
        sink.on_word(NeuTtsWord {
            text: word,
            start_s: start_s + ctx.time_offset_s,
            end_s: end_s + ctx.time_offset_s,
        });
    }
}

fn ensure_voice_loaded<'a>(
    api: &'static NeuttsApi,
    guard: &'a mut EngineState,
    voice_path: &str,
    transcript: &str,
    voice_lang: &str,
) -> Result<*mut c_void, NeuTtsError> {
    let norm_lang = normalize_language_str(voice_lang).to_string();
    let key = (voice_path.to_string(), transcript.to_string(), norm_lang.clone());
    if let Some(ref cached) = guard.cached_voice
        && cached.key == key
    {
        return Ok(cached.ptr);
    }
    if let Some(old) = guard.cached_voice.take() {
        unsafe { (api.voice_close)(old.ptr) };
    }
    let c_path = CString::new(voice_path)
        .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid voice path"))?;
    let c_transcript = CString::new(transcript)
        .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid voice transcript"))?;
    let c_lang = CString::new(norm_lang)
        .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid voice language"))?;
    let mut voice_ptr: *mut c_void = std::ptr::null_mut();
    let status = unsafe {
        (api.voice_open)(
            guard.model,
            c_path.as_ptr(),
            c_transcript.as_ptr(),
            c_lang.as_ptr(),
            &mut voice_ptr,
        )
    };
    if status != NEUTTS_OK || voice_ptr.is_null() {
        return Err(NeuTtsError::from_status(status, "failed to open NeuTTS voice", api));
    }
    guard.cached_voice = Some(CachedVoice { key, ptr: voice_ptr });
    Ok(voice_ptr)
}

#[uniffi::export]
impl NeuTtsEngine {
    #[uniffi::constructor]
    pub fn open(
        backbone_path: String,
        decoder_path: String,
        data_dir: Option<String>,
        threads: u32,
        use_neural_engine: bool,
        hint_dir: Option<String>,
    ) -> Result<Arc<Self>, NeuTtsError> {
        let api = bind_api(hint_dir.as_deref())?;
        let c_backbone = CString::new(backbone_path)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid backbone path"))?;
        let c_decoder = CString::new(decoder_path)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid decoder path"))?;
        let c_data_dir = match data_dir.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(d) => Some(
                CString::new(d)
                    .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid data_dir"))?,
            ),
            None => None,
        };

        let mut opts = unsafe { (api.options_default)() };
        opts.n_threads = threads as c_int;
        opts.data_dir = c_data_dir.as_ref().map_or(std::ptr::null(), |s| s.as_ptr());
        opts.neural_engine = if use_neural_engine {
            NEUTTS_NEURAL_ENGINE_BACKGROUND
        } else {
            NEUTTS_NEURAL_ENGINE_OFF
        };
        // Never allow library usage telemetry from Yuyue.
        opts.telemetry = 0;

        let mut model: *mut c_void = std::ptr::null_mut();
        let status = unsafe {
            (api.model_open)(c_backbone.as_ptr(), c_decoder.as_ptr(), &opts, &mut model)
        };
        if status != NEUTTS_OK || model.is_null() {
            return Err(NeuTtsError::from_status(status, "failed to open NeuTTS model", api));
        }

        Ok(Arc::new(Self {
            api,
            state: Mutex::new(EngineState { model, cached_voice: None }),
            cancelled: AtomicBool::new(false),
        }))
    }

    pub fn compute_backend(&self) -> NeuTtsCompute {
        let Ok(guard) = self.state.lock() else {
            return NeuTtsCompute::Cpu;
        };
        if guard.model.is_null() {
            return NeuTtsCompute::Cpu;
        }
        let raw = unsafe { (self.api.model_compute)(guard.model) };
        NeuTtsCompute::from_raw(raw)
    }

    pub fn supports_language(&self, lang: String) -> bool {
        if !is_supported_language_tag(&lang) {
            return false;
        }
        let Ok(guard) = self.state.lock() else {
            return false;
        };
        if guard.model.is_null() {
            return false;
        }
        let norm = normalize_language_str(&lang);
        let Ok(c_lang) = CString::new(norm) else {
            return false;
        };
        unsafe { (self.api.supports_language)(guard.model, c_lang.as_ptr()) != 0 }
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    /// Synthesizes text into 24 kHz mono float32 PCM (normalized to −20 LUFS) with word timings.
    pub fn synthesize(
        &self,
        voice_path: String,
        transcript: String,
        voice_lang: String,
        text: String,
        text_lang: String,
        seed: u64,
    ) -> Result<NeuTtsAudio, NeuTtsError> {
        let segments = split_segments_str(&text, &text_lang);
        if segments.is_empty() {
            return Ok(NeuTtsAudio {
                samples: Vec::new(),
                sample_rate: NEUTTS_SAMPLE_RATE,
                words: Vec::new(),
                cut_short: false,
                compute: self.compute_backend(),
            });
        }

        self.cancelled.store(false, Ordering::Release);
        let mut guard = self
            .state
            .lock()
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::Internal, "neutts engine mutex poisoned"))?;
        let voice_ptr = ensure_voice_loaded(self.api, &mut guard, &voice_path, &transcript, &voice_lang)?;

        let norm_text_lang = normalize_language_str(&text_lang);
        let c_text_lang = CString::new(norm_text_lang)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid text language"))?;

        let mut all_samples: Vec<f32> = Vec::new();
        let mut all_words: Vec<NeuTtsWord> = Vec::new();
        let mut any_cut_short = false;
        let mut last_compute = NeuTtsCompute::Cpu;

        for (seg_idx, seg) in segments.iter().enumerate() {
            if self.cancelled.load(Ordering::Acquire) {
                return Err(NeuTtsError::new(NeuTtsErrorKind::Cancelled, "synthesis cancelled"));
            }
            let c_text = CString::new(seg.as_str())
                .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "text contains NUL"))?;
            let time_offset_s = all_samples.len() as f64 / NEUTTS_SAMPLE_RATE as f64;
            let mut ctx = StreamBridgeCtx {
                cancelled: &self.cancelled,
                sink: None,
                time_offset_s,
                aborted: false,
            };
            let mut audio_ptr: *mut c_void = std::ptr::null_mut();
            let seg_seed = if seed == 0 { 0 } else { seed.wrapping_add(seg_idx as u64) };
            let status = unsafe {
                (self.api.synthesize_stream_words)(
                    guard.model,
                    voice_ptr,
                    c_text.as_ptr(),
                    c_text_lang.as_ptr(),
                    seg_seed,
                    Some(bridge_on_audio),
                    None,
                    (&mut ctx as *mut StreamBridgeCtx<'_>) as *mut c_void,
                    &mut audio_ptr,
                )
            };
            if ctx.aborted || self.cancelled.load(Ordering::Acquire) {
                if !audio_ptr.is_null() {
                    unsafe { (self.api.audio_free)(audio_ptr) };
                }
                return Err(NeuTtsError::new(NeuTtsErrorKind::Cancelled, "synthesis cancelled"));
            }
            if status != NEUTTS_OK || audio_ptr.is_null() {
                if !audio_ptr.is_null() {
                    unsafe { (self.api.audio_free)(audio_ptr) };
                }
                return Err(NeuTtsError::from_status(status, "NeuTTS synthesis failed", self.api));
            }

            unsafe {
                let mut n_samples: usize = 0;
                let pcm_ptr = (self.api.audio_samples)(audio_ptr, &mut n_samples);
                if !pcm_ptr.is_null() && n_samples > 0 {
                    all_samples.extend_from_slice(std::slice::from_raw_parts(pcm_ptr, n_samples));
                }
                if (self.api.audio_cut_short)(audio_ptr) != 0 {
                    any_cut_short = true;
                }
                last_compute = NeuTtsCompute::from_raw((self.api.audio_compute)(audio_ptr));
                let wc = (self.api.audio_word_count)(audio_ptr).max(0);
                for wi in 0..wc {
                    let mut wptr: *const c_char = std::ptr::null();
                    let mut s0: f64 = 0.0;
                    let mut s1: f64 = 0.0;
                    if (self.api.audio_word)(audio_ptr, wi, &mut wptr, &mut s0, &mut s1) == NEUTTS_OK
                        && !wptr.is_null()
                    {
                        all_words.push(NeuTtsWord {
                            text: CStr::from_ptr(wptr).to_string_lossy().into_owned(),
                            start_s: s0 + time_offset_s,
                            end_s: s1 + time_offset_s,
                        });
                    }
                }
                (self.api.audio_free)(audio_ptr);
            }
        }

        let normalized = crate::drama::kokoro::postprocess_pcm(&all_samples, NEUTTS_SAMPLE_RATE);
        Ok(NeuTtsAudio {
            samples: normalized,
            sample_rate: NEUTTS_SAMPLE_RATE,
            words: all_words,
            cut_short: any_cut_short,
            compute: last_compute,
        })
    }

    /// Streams 24 kHz mono PCM chunks and word timings directly to `sink` as they are produced.
    pub fn synthesize_stream(
        &self,
        voice_path: String,
        transcript: String,
        voice_lang: String,
        text: String,
        text_lang: String,
        seed: u64,
        sink: Box<dyn NeuTtsStreamSink>,
    ) -> Result<NeuTtsCompute, NeuTtsError> {
        let segments = split_segments_str(&text, &text_lang);
        if segments.is_empty() {
            return Ok(self.compute_backend());
        }

        self.cancelled.store(false, Ordering::Release);
        let mut guard = self
            .state
            .lock()
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::Internal, "neutts engine mutex poisoned"))?;
        let voice_ptr = ensure_voice_loaded(self.api, &mut guard, &voice_path, &transcript, &voice_lang)?;

        let norm_text_lang = normalize_language_str(&text_lang);
        let c_text_lang = CString::new(norm_text_lang)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid text language"))?;

        let mut total_samples: usize = 0;
        let mut last_compute = NeuTtsCompute::Cpu;

        for (seg_idx, seg) in segments.iter().enumerate() {
            if self.cancelled.load(Ordering::Acquire) {
                return Err(NeuTtsError::new(NeuTtsErrorKind::Cancelled, "synthesis cancelled"));
            }
            let c_text = CString::new(seg.as_str())
                .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "text contains NUL"))?;
            let time_offset_s = total_samples as f64 / NEUTTS_SAMPLE_RATE as f64;
            let mut ctx = StreamBridgeCtx {
                cancelled: &self.cancelled,
                sink: Some(sink.as_ref()),
                time_offset_s,
                aborted: false,
            };
            let mut audio_ptr: *mut c_void = std::ptr::null_mut();
            let seg_seed = if seed == 0 { 0 } else { seed.wrapping_add(seg_idx as u64) };
            let status = unsafe {
                (self.api.synthesize_stream_words)(
                    guard.model,
                    voice_ptr,
                    c_text.as_ptr(),
                    c_text_lang.as_ptr(),
                    seg_seed,
                    Some(bridge_on_audio),
                    Some(bridge_on_word),
                    (&mut ctx as *mut StreamBridgeCtx<'_>) as *mut c_void,
                    &mut audio_ptr,
                )
            };
            if ctx.aborted || self.cancelled.load(Ordering::Acquire) {
                if !audio_ptr.is_null() {
                    unsafe { (self.api.audio_free)(audio_ptr) };
                }
                return Err(NeuTtsError::new(NeuTtsErrorKind::Cancelled, "synthesis cancelled"));
            }
            if status != NEUTTS_OK {
                if !audio_ptr.is_null() {
                    unsafe { (self.api.audio_free)(audio_ptr) };
                }
                return Err(NeuTtsError::from_status(status, "NeuTTS stream failed", self.api));
            }
            if !audio_ptr.is_null() {
                unsafe {
                    let mut n_samples: usize = 0;
                    let _ = (self.api.audio_samples)(audio_ptr, &mut n_samples);
                    total_samples += n_samples;
                    last_compute = NeuTtsCompute::from_raw((self.api.audio_compute)(audio_ptr));
                    (self.api.audio_free)(audio_ptr);
                }
            }
        }
        Ok(last_compute)
    }

    /// Encodes a clean 5–8 s mono speech recording into a reusable `.mtv` cloned voice file.
    pub fn create_voice(
        &self,
        encoder_path: String,
        samples: Vec<f32>,
        sample_rate: u32,
        transcript: String,
        lang: String,
        out_path: String,
    ) -> Result<Vec<NeuTtsVoiceWarning>, NeuTtsError> {
        if samples.is_empty() || !(8_000..=192_000).contains(&sample_rate) {
            return Err(NeuTtsError::new(
                NeuTtsErrorKind::InvalidArg,
                "voice clone samples empty or sample_rate outside 8000..=192000",
            ));
        }
        let guard = self
            .state
            .lock()
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::Internal, "neutts engine mutex poisoned"))?;
        let c_enc = CString::new(encoder_path)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid encoder path"))?;
        let c_transcript = CString::new(transcript)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid transcript"))?;
        let c_lang = CString::new(normalize_language_str(&lang))
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid language"))?;
        let c_out = CString::new(out_path)
            .map_err(|_| NeuTtsError::new(NeuTtsErrorKind::InvalidArg, "invalid out_path"))?;

        let mut warnings: u32 = 0;
        let status = unsafe {
            (self.api.voice_create_ex)(
                guard.model,
                c_enc.as_ptr(),
                samples.as_ptr(),
                samples.len(),
                sample_rate as c_int,
                c_transcript.as_ptr(),
                c_lang.as_ptr(),
                c_out.as_ptr(),
                &mut warnings,
            )
        };
        if status != NEUTTS_OK {
            return Err(NeuTtsError::from_status(status, "failed to create NeuTTS cloned voice", self.api));
        }
        Ok(decode_voice_warnings(warnings))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn builtin_voices_cover_all_nine_languages_with_unique_ids_and_transcripts() {
        let voices = neutts_builtin_voices();
        assert_eq!(voices.len(), 22);
        let ids: HashSet<&str> = voices.iter().map(|v| v.id.as_str()).collect();
        assert_eq!(ids.len(), 22);
        let keys: HashSet<&str> = voices.iter().map(|v| v.voice_key.as_str()).collect();
        assert_eq!(keys.len(), 22);

        let langs: HashSet<&str> = voices.iter().map(|v| v.lang.as_str()).collect();
        for required in SUPPORTED_LANGUAGES {
            assert!(langs.contains(required), "missing language {required}");
            assert!(
                voices.iter().any(|v| v.lang == required && v.narrator),
                "missing default narrator for {required}"
            );
        }
        assert!(voices.iter().all(|v| v.id.starts_with("neutts.") && !v.transcript.trim().is_empty()));
    }

    #[test]
    fn language_normalization_preserves_en_gb_and_maps_variants() {
        assert_eq!(neutts_normalize_language("zh-Hans".into()), "zh");
        assert_eq!(neutts_normalize_language("zh_TW".into()), "zh");
        assert_eq!(neutts_normalize_language("cmn".into()), "zh");
        assert_eq!(neutts_normalize_language("en-US".into()), "en");
        assert_eq!(neutts_normalize_language("en_GB".into()), "en-GB");
        assert_eq!(neutts_normalize_language("ja-JP".into()), "ja");
        assert_eq!(neutts_normalize_language("ko-KR".into()), "ko");
        assert_eq!(neutts_normalize_language("pt-BR".into()), "pt");
    }

    #[test]
    fn segment_splitter_bounds_long_cjk_and_latin_paragraphs() {
        let long_zh = "这是一段很长的中文测试句子，用来确认分段器能够把超出三十秒上限的长段落在自然句号和逗号处切开。".repeat(6);
        let zh_parts = neutts_split_segments(long_zh.clone(), "zh".into());
        assert!(zh_parts.len() >= 3);
        assert!(zh_parts.iter().all(|p| p.chars().count() <= MAX_CJK_CHARS_PER_SEGMENT));
        assert_eq!(zh_parts.concat(), long_zh);

        let long_en = "This is a realistic English reading sentence with natural pauses, commas, and punctuation for checking safe segmentation. ".repeat(5);
        let en_parts = neutts_split_segments(long_en, "en".into());
        assert!(en_parts.len() >= 2);
        assert!(en_parts.iter().all(|p| p.chars().count() <= MAX_LATIN_CHARS_PER_SEGMENT));
    }

    #[test]
    fn warning_bitflags_and_status_codes_decode_cleanly() {
        assert!(decode_voice_warnings(0).is_empty());
        assert_eq!(
            decode_voice_warnings(NEUTTS_VOICE_WARN_SHORT | NEUTTS_VOICE_WARN_TIMING),
            vec![NeuTtsVoiceWarning::Short, NeuTtsVoiceWarning::Timing]
        );
        assert_eq!(map_status_kind(NEUTTS_ERR_NOT_FOUND), NeuTtsErrorKind::NotFound);
        assert_eq!(map_status_kind(NEUTTS_ERR_UNSUPPORTED_LANGUAGE), NeuTtsErrorKind::UnsupportedLanguage);
        assert_eq!(map_status_kind(NEUTTS_ERR_OUT_OF_MEMORY), NeuTtsErrorKind::OutOfMemory);
    }

    #[test]
    fn options_struct_matches_neutts_h_abi_layout() {
        assert_eq!(std::mem::align_of::<NeuttsOptions>(), std::mem::align_of::<*const c_char>());
        assert!(std::mem::size_of::<NeuttsOptions>() >= 40);
    }
}
