//! KOReader Progress Sync (KOSync API v1) core protocol, hashing, and position mapping.
//!
//! Pure-logic core shared by macOS, iOS, Android, Windows, and `yuyue-cli`:
//! - RFC 1321 MD5 (zero extra crates) and KOReader's exact `util.partialMD5` document hash.
//! - KOSync v1 request construction (`GET /users/auth`, `GET /syncs/progress/:document`,
//!   `PUT /syncs/progress`) with `Accept: application/vnd.koreader.v1+json` and
//!   `x-auth-user` / `x-auth-key` (`md5(password)`).
//! - Bidirectional reading position conversion:
//!   - PDF: exact 1-based page number (`progress: "12"`) + `percentage` fallback.
//!   - EPUB: CREngine XPointer (`/body/DocFragment[N]/body/.../text()[t].offset`) mapped against
//!     the raw OPF spine XHTML in `original.epub` so KOReader (`GotoXPointer`) and BookOrbit
//!     (`convertProgressToCfi`) jump to the exact paragraph, with EPUB CFI and `percentage` fallback.
//!   - TXT / Markdown / MOBI: linear unit `percentage` mapping (inverse of `api::fraction`).
//! - Safe causality and deduplication so KOSync works orthogonally alongside Yuyue's primary
//!   iCloud / WebDAV / S3 / Google Drive library sync without ping-pong loops or silent overwrites.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use percent_encoding::{NON_ALPHANUMERIC, utf8_percent_encode};
use serde_json::{Value, json};

use crate::api::{Position, YuyueCore, fraction, lock, now_ms};
use crate::book::{self, Format, Manifest};
use crate::dom::{Element, Node};
use crate::epub::{self, Kind};
use crate::error::{CoreError, Result};
use crate::shelf::ReadingStatus;

/// Required vendor header for KOSync v1 servers (`412 Precondition Failed` when omitted on strict servers).
pub const KOSYNC_ACCEPT_HEADER: &str = "application/vnd.koreader.v1+json";

/// Prefix for external KOSync progress registers (`progress/<book_id>/kosync:<slug>`).
pub(crate) const KOSYNC_DEVICE_PREFIX: &str = "kosync:";

/// Exact byte offsets sampled by KOReader's `util.partialMD5`:
/// `for i = -1, 10 do file:seek("set", lshift(1024, 2*i)) ...`
/// Under LuaJIT 32-bit shift masking, `lshift(1024, -2)` evaluates to `0`.
pub const PARTIAL_MD5_OFFSETS: [u64; 12] = [
    0,
    1_024,
    4_096,
    16_384,
    65_536,
    262_144,
    1_048_576,
    4_194_304,
    16_777_216,
    67_108_864,
    268_435_456,
    1_073_741_824,
];

const PARTIAL_MD5_CHUNK_SIZE: usize = 1024;
const KOSYNC_STATE_VERSION: u32 = 1;

/// How books are matched against the KOSync server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum KosyncMatchMode {
    /// KOReader `partialMD5` binary fingerprint (recommended; matches BookOrbit, Komga, BookLore, Calibre-Web, KOReader default).
    Binary,
    /// `md5(filename)` matching KOReader's Filename document matching option.
    Filename,
}

impl KosyncMatchMode {
    fn key(self) -> &'static str {
        match self {
            KosyncMatchMode::Binary => "binary",
            KosyncMatchMode::Filename => "filename",
        }
    }
}

/// Connection configuration for a KOSync-compatible progress sync server.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KosyncConfig {
    /// Base URL, e.g. `https://bookorbit.example.com/api/v1/koreader`, `https://sync.koreader.rocks`, or `https://komga.example.com/koreader`.
    pub server_url: String,
    /// KOSync username (for Komga, the account's API Key).
    pub username: String,
    /// Plaintext password (hashed to lowercase hex MD5 in `x-auth-key`; may be empty for API-key-only servers like Komga).
    pub password: String,
    /// Human-readable device name sent in `PUT /syncs/progress`.
    pub device_name: String,
    /// Document hash matching strategy.
    pub match_mode: KosyncMatchMode,
}

/// One HTTP header on a prepared KOSync request.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KosyncHeader {
    pub name: String,
    pub value: String,
}

/// Ready-to-send KOSync HTTP request; native shells only execute HTTP I/O.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KosyncRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<KosyncHeader>,
    pub body: Option<String>,
}

/// Parsed reading progress returned by `GET /syncs/progress/:document`.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct KosyncRemoteProgress {
    pub document: String,
    pub percentage: f64,
    pub progress: String,
    pub device: String,
    pub device_id: String,
    /// Server timestamp in Unix seconds (or 0 if omitted).
    pub timestamp: i64,
}

/// Local reading progress prepared for `PUT /syncs/progress`.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct KosyncPushPayload {
    pub book_id: String,
    pub document: String,
    pub percentage: f64,
    pub progress: String,
    pub device: String,
    pub device_id: String,
    pub section: u32,
    pub sentence: u32,
    /// Local progress timestamp in Unix milliseconds.
    pub position_at: i64,
}

/// Outcome category of applying a pulled KOSync progress record.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum KosyncPullStatus {
    /// Remote progress was causally newer and written as an external device progress entry.
    Applied,
    /// Remote progress was older, already seen, or already matched local position.
    Unchanged,
    /// Remote progress originated from this same Yuyue device.
    IgnoredSelf,
}

/// Result of `YuyueCore::kosync_apply_pull`.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct KosyncPullOutcome {
    pub status: KosyncPullStatus,
    pub section: Option<u32>,
    pub sentence: Option<u32>,
    pub fraction: Option<f64>,
    pub device_name: Option<String>,
    /// Normalized remote timestamp in Unix milliseconds.
    pub timestamp: i64,
}

/// Typed HTTP error classification for KOSync requests (strictly status-code driven).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum KosyncErrorKind {
    Unauthorized,
    Forbidden,
    NotFound,
    PreconditionFailed,
    RateLimited,
    ServerError,
    InvalidResponse,
    Other,
}

// ---------------------------------------------------------------------------------------------
// Pure-Rust RFC 1321 MD5

const MD5_S: [u32; 64] = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];

const MD5_K: [u32; 64] = [
    0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
    0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
    0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
    0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
    0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
    0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
    0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
    0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];

struct Md5 {
    state: [u32; 4],
    total_len: u64,
    buf: [u8; 64],
    buf_len: usize,
}

impl Md5 {
    fn new() -> Self {
        Self {
            state: [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476],
            total_len: 0,
            buf: [0u8; 64],
            buf_len: 0,
        }
    }

    fn update(&mut self, mut input: &[u8]) {
        self.total_len = self.total_len.wrapping_add(input.len() as u64);
        if self.buf_len > 0 {
            let need = 64 - self.buf_len;
            let take = input.len().min(need);
            self.buf[self.buf_len..self.buf_len + take].copy_from_slice(&input[..take]);
            self.buf_len += take;
            input = &input[take..];
            if self.buf_len == 64 {
                let block = self.buf;
                self.compress(&block);
                self.buf_len = 0;
            }
        }
        while input.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&input[..64]);
            self.compress(&block);
            input = &input[64..];
        }
        if !input.is_empty() {
            self.buf[..input.len()].copy_from_slice(input);
            self.buf_len = input.len();
        }
    }

    fn compress(&mut self, block: &[u8; 64]) {
        let mut m = [0u32; 16];
        for (i, chunk) in block.chunks_exact(4).enumerate() {
            m[i] = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        }
        let [mut a, mut b, mut c, mut d] = self.state;
        for i in 0..64 {
            let (f, g) = match i {
                0..=15 => ((b & c) | ((!b) & d), i),
                16..=31 => ((d & b) | ((!d) & c), (5 * i + 1) % 16),
                32..=47 => (b ^ c ^ d, (3 * i + 5) % 16),
                _ => (c ^ (b | (!d)), (7 * i) % 16),
            };
            let temp = d;
            d = c;
            c = b;
            let sum = a.wrapping_add(f).wrapping_add(MD5_K[i]).wrapping_add(m[g]);
            b = b.wrapping_add(sum.rotate_left(MD5_S[i]));
            a = temp;
        }
        self.state[0] = self.state[0].wrapping_add(a);
        self.state[1] = self.state[1].wrapping_add(b);
        self.state[2] = self.state[2].wrapping_add(c);
        self.state[3] = self.state[3].wrapping_add(d);
    }

    fn finalize_hex(mut self) -> String {
        let bit_len = self.total_len.wrapping_mul(8);
        self.update(&[0x80]);
        let pad_len = if self.buf_len <= 56 { 56 - self.buf_len } else { 120 - self.buf_len };
        let zeros = [0u8; 64];
        let mut rem = pad_len;
        while rem > 0 {
            let n = rem.min(64);
            self.update(&zeros[..n]);
            rem -= n;
        }
        self.update(&bit_len.to_le_bytes());
        let mut out = String::with_capacity(32);
        for word in self.state {
            for byte in word.to_le_bytes() {
                use std::fmt::Write as _;
                let _ = write!(out, "{byte:02x}");
            }
        }
        out
    }
}

pub(crate) fn md5_hex(bytes: &[u8]) -> String {
    let mut h = Md5::new();
    h.update(bytes);
    h.finalize_hex()
}

/// Computes KOReader's exact `util.partialMD5` over a seekable byte stream.
pub fn partial_md5_reader<R: Read + Seek>(reader: &mut R) -> Result<String> {
    let total_len = reader.seek(SeekFrom::End(0))?;
    let mut hasher = Md5::new();
    let mut buf = [0u8; PARTIAL_MD5_CHUNK_SIZE];
    for &offset in &PARTIAL_MD5_OFFSETS {
        if offset >= total_len {
            break;
        }
        reader.seek(SeekFrom::Start(offset))?;
        let mut filled = 0;
        while filled < PARTIAL_MD5_CHUNK_SIZE {
            let n = reader.read(&mut buf[filled..])?;
            if n == 0 {
                break;
            }
            filled += n;
        }
        if filled == 0 {
            break;
        }
        hasher.update(&buf[..filled]);
    }
    Ok(hasher.finalize_hex())
}

pub fn partial_md5_file(path: &Path) -> Result<String> {
    let mut file = File::open(path)?;
    partial_md5_reader(&mut file)
}

pub fn partial_md5_bytes(bytes: &[u8]) -> String {
    let mut hasher = Md5::new();
    for &offset in &PARTIAL_MD5_OFFSETS {
        let start = offset as usize;
        if start >= bytes.len() {
            break;
        }
        let end = (start + PARTIAL_MD5_CHUNK_SIZE).min(bytes.len());
        hasher.update(&bytes[start..end]);
    }
    hasher.finalize_hex()
}

fn fnv1a_64_hex(input: &str) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in input.as_bytes() {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{hash:016x}")
}

// ---------------------------------------------------------------------------------------------
// URL normalization, OPDS inference, request building, response & error parsing

/// Validates and normalizes a KOSync server base URL.
/// Strips trailing slashes and accidentally pasted endpoint paths (`/users/auth`, `/syncs/progress`).
#[uniffi::export]
pub fn kosync_normalize_server_url(raw: String) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("请填写同步服务器地址", "Server URL is required"),
        });
    }
    if trimmed.bytes().any(|b| b.is_ascii_control() || b == b' ') {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("服务器地址包含无效字符", "Server URL contains invalid characters"),
        });
    }
    if trimmed.contains('?') || trimmed.contains('#') {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("服务器地址不能包含查询参数或锚点", "Server URL must not contain query or fragment"),
        });
    }
    let lower = trimmed.to_ascii_lowercase();
    let (scheme, rest) = if let Some(r) = trimmed.strip_prefix("https://").or_else(|| {
        lower.starts_with("https://").then(|| &trimmed[8..])
    }) {
        ("https", r)
    } else if let Some(r) = trimmed.strip_prefix("http://").or_else(|| {
        lower.starts_with("http://").then(|| &trimmed[7..])
    }) {
        ("http", r)
    } else {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                "服务器地址必须以 https:// 或 http:// 开头",
                "Server URL must start with https:// or http://",
            ),
        });
    };

    let (authority, raw_path) = match rest.find('/') {
        Some(idx) => (&rest[..idx], &rest[idx..]),
        None => (rest, ""),
    };
    if authority.is_empty() || authority.contains('@') {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("服务器主机名格式有误", "Invalid server host"),
        });
    }
    let host_part = if authority.starts_with('[') {
        let Some(end) = authority.find(']') else {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("IPv6 地址格式有误", "Invalid IPv6 host"),
            });
        };
        let port_tail = &authority[end + 1..];
        if !port_tail.is_empty() {
            let Some(port_s) = port_tail.strip_prefix(':') else {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr("端口格式有误", "Invalid port"),
                });
            };
            if port_s.parse::<u16>().ok().is_none_or(|p| p == 0) {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr("端口号超出范围", "Port out of range"),
                });
            }
        }
        &authority[..=end]
    } else if let Some((h, port_s)) = authority.rsplit_once(':') {
        if h.is_empty() || port_s.parse::<u16>().ok().is_none_or(|p| p == 0) {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("端口号格式有误", "Invalid port"),
            });
        }
        h
    } else {
        authority
    };
    if host_part.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("缺少服务器主机名", "Missing server host"),
        });
    }

    let mut path = raw_path.trim_end_matches('/').to_string();
    for suffix in ["/syncs/progress", "/users/auth", "/users/create"] {
        if path.to_ascii_lowercase().ends_with(suffix) {
            let new_len = path.len() - suffix.len();
            path.truncate(new_len);
            path = path.trim_end_matches('/').to_string();
            break;
        }
    }
    Ok(format!("{scheme}://{authority}{path}"))
}

/// Deterministically infers a KOSync base URL from an existing OPDS catalog URL for servers
/// with standard paired routes (BookOrbit `/api/v1/opds` -> `/api/v1/koreader`,
/// Komga `/opds/v1.2/catalog` or `/opds/v2/catalog` -> `/koreader`).
#[uniffi::export]
pub fn kosync_infer_server_from_opds(opds_url: String) -> Option<String> {
    let trimmed = opds_url.trim();
    let lower = trimmed.to_ascii_lowercase();
    if !(lower.starts_with("http://") || lower.starts_with("https://")) {
        return None;
    }
    let no_query = trimmed.split(['?', '#']).next().unwrap_or(trimmed).trim_end_matches('/');
    let scheme_end = no_query.find("://")? + 3;
    let path_start = no_query[scheme_end..].find('/').map(|i| scheme_end + i)?;
    let origin = &no_query[..path_start];
    let path = &no_query[path_start..];
    let path_lower = path.to_ascii_lowercase();

    // BookOrbit: `<prefix>/api/v1/opds` or `<prefix>/api/v1/opds/...`
    if let Some(pos) = path_lower.find("/api/v1/opds") {
        let after = &path_lower[pos + "/api/v1/opds".len()..];
        if after.is_empty() || after.starts_with('/') {
            let prefix = &path[..pos];
            return Some(format!("{origin}{prefix}/api/v1/koreader"));
        }
    }
    // Komga: `<prefix>/opds/v1.2/catalog`, `<prefix>/opds/v2/catalog`, `<prefix>/opds/v1.2`, `<prefix>/opds/v2`
    for marker in ["/opds/v1.2/catalog", "/opds/v2/catalog", "/opds/v1.2", "/opds/v2"] {
        if let Some(pos) = path_lower.find(marker) {
            let after = &path_lower[pos + marker.len()..];
            if after.is_empty() || after.starts_with('/') {
                let prefix = &path[..pos];
                return Some(format!("{origin}{prefix}/koreader"));
            }
        }
    }
    None
}

fn auth_headers(config: &KosyncConfig) -> Result<(String, Vec<KosyncHeader>)> {
    let base = kosync_normalize_server_url(config.server_url.clone())?;
    let user = config.username.trim();
    if user.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("请填写用户名或密钥", "Username is required"),
        });
    }
    let auth_key = md5_hex(config.password.as_bytes());
    let headers = vec![
        KosyncHeader { name: "Accept".into(), value: KOSYNC_ACCEPT_HEADER.into() },
        KosyncHeader { name: "x-auth-user".into(), value: user.to_string() },
        KosyncHeader { name: "x-auth-key".into(), value: auth_key },
    ];
    Ok((base, headers))
}

#[uniffi::export]
pub fn kosync_build_auth_request(config: KosyncConfig) -> Result<KosyncRequest> {
    let (base, headers) = auth_headers(&config)?;
    Ok(KosyncRequest {
        method: "GET".into(),
        url: format!("{base}/users/auth"),
        headers,
        body: None,
    })
}

#[uniffi::export]
pub fn kosync_build_get_request(config: KosyncConfig, document: String) -> Result<KosyncRequest> {
    let doc = document.trim();
    if doc.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("缺少文档标识", "Document hash is required"),
        });
    }
    let (base, headers) = auth_headers(&config)?;
    let encoded = utf8_percent_encode(doc, NON_ALPHANUMERIC).to_string();
    Ok(KosyncRequest {
        method: "GET".into(),
        url: format!("{base}/syncs/progress/{encoded}"),
        headers,
        body: None,
    })
}

#[uniffi::export]
pub fn kosync_build_put_request(config: KosyncConfig, payload: KosyncPushPayload) -> Result<KosyncRequest> {
    if payload.document.trim().is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("缺少文档标识", "Document hash is required"),
        });
    }
    let (base, mut headers) = auth_headers(&config)?;
    headers.push(KosyncHeader {
        name: "Content-Type".into(),
        value: "application/json".into(),
    });
    let device = if !payload.device.trim().is_empty() {
        payload.device.trim().to_string()
    } else if !config.device_name.trim().is_empty() {
        config.device_name.trim().to_string()
    } else {
        "Yuyue".to_string()
    };
    let percentage = if payload.percentage.is_finite() {
        payload.percentage.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let body = serde_json::to_string(&json!({
        "document": payload.document.trim(),
        "percentage": percentage,
        "progress": payload.progress,
        "device": device,
        "device_id": payload.device_id,
    }))?;
    Ok(KosyncRequest {
        method: "PUT".into(),
        url: format!("{base}/syncs/progress"),
        headers,
        body: Some(body),
    })
}

/// Parses the JSON body of `GET /syncs/progress/:document`.
/// An empty object `{}` or empty body means the server has no stored progress yet (`Ok(None)`).
#[uniffi::export]
pub fn kosync_parse_progress_response(body: String) -> Result<Option<KosyncRemoteProgress>> {
    let trimmed = body.trim();
    if trimmed.is_empty() || trimmed == "{}" || trimmed == "null" {
        return Ok(None);
    }
    let val: Value = serde_json::from_str(trimmed)?;
    let Some(obj) = val.as_object() else {
        return Err(CoreError::Invalid {
            detail: "KOSync progress response is not a JSON object".into(),
        });
    };
    if obj.is_empty() {
        return Ok(None);
    }
    let percentage = obj
        .get("percentage")
        .and_then(|v| v.as_f64().or_else(|| v.as_str().and_then(|s| s.parse::<f64>().ok())))
        .filter(|v| v.is_finite())
        .map(|v| if v > 1.0 && v <= 100.0 { v / 100.0 } else { v }.clamp(0.0, 1.0));
    let progress = match obj.get("progress") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    };
    let Some(percentage) = percentage else {
        // Servers like koreader-sync-server or BookOrbit return `{}` or `{ "message": "..." }` when unset.
        if progress.is_empty() {
            return Ok(None);
        }
        return Ok(Some(KosyncRemoteProgress {
            document: obj.get("document").and_then(Value::as_str).unwrap_or_default().to_string(),
            percentage: 0.0,
            progress,
            device: obj.get("device").and_then(Value::as_str).unwrap_or_default().to_string(),
            device_id: obj.get("device_id").and_then(Value::as_str).unwrap_or_default().to_string(),
            timestamp: parse_json_i64(obj.get("timestamp")).unwrap_or(0),
        }));
    };
    Ok(Some(KosyncRemoteProgress {
        document: obj.get("document").and_then(Value::as_str).unwrap_or_default().to_string(),
        percentage,
        progress,
        device: obj.get("device").and_then(Value::as_str).unwrap_or_default().to_string(),
        device_id: obj.get("device_id").and_then(Value::as_str).unwrap_or_default().to_string(),
        timestamp: parse_json_i64(obj.get("timestamp")).unwrap_or(0),
    }))
}

/// Parses the JSON body of `PUT /syncs/progress`, extracting the server timestamp (Unix seconds) when present.
#[uniffi::export]
pub fn kosync_parse_put_response(body: String) -> Result<Option<i64>> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    let val: Value = serde_json::from_str(trimmed)?;
    Ok(val.as_object().and_then(|o| parse_json_i64(o.get("timestamp"))))
}

fn parse_json_i64(v: Option<&Value>) -> Option<i64> {
    let v = v?;
    v.as_i64()
        .or_else(|| v.as_u64().and_then(|u| i64::try_from(u).ok()))
        .or_else(|| v.as_f64().filter(|f| f.is_finite()).map(|f| f as i64))
        .or_else(|| v.as_str().and_then(|s| s.trim().parse::<i64>().ok()))
}

/// Strictly classifies HTTP failures by status code (never by inspecting localized/arbitrary message text).
#[uniffi::export]
pub fn kosync_classify_http_error(status: u16, _body: String) -> KosyncErrorKind {
    match status {
        401 => KosyncErrorKind::Unauthorized,
        403 => KosyncErrorKind::Forbidden,
        404 => KosyncErrorKind::NotFound,
        412 => KosyncErrorKind::PreconditionFailed,
        429 => KosyncErrorKind::RateLimited,
        500..=599 => KosyncErrorKind::ServerError,
        _ => KosyncErrorKind::Other,
    }
}

// ---------------------------------------------------------------------------------------------
// Fraction <-> Position inverse & CREngine XPointer <-> Yuyue Position mapping

fn counts_for_fraction(s: &book::SectionInfo) -> bool {
    s.linear && (s.kind == Kind::Text || s.pages > 0 || s.ms > 0)
}

/// Exact inverse of `api::fraction`: turns a `[0.0, 1.0]` fraction into the closest Yuyue `Position`.
pub(crate) fn position_at_fraction(m: &Manifest, raw_fraction: f64) -> Position {
    let f = if raw_fraction.is_finite() { raw_fraction.clamp(0.0, 1.0) } else { 0.0 };
    if m.sections.is_empty() {
        return Position { section: 0, sentence: 0 };
    }
    if m.format == Format::Pdf {
        let pages = m.sections.first().map(|s| s.pages).unwrap_or(0);
        if pages <= 1 {
            return Position { section: 0, sentence: 0 };
        }
        let idx = ((f * (pages as f64)).round() as i64 - if f >= 1.0 { 1 } else { 0 })
            .clamp(0, (pages - 1) as i64) as u32;
        return Position { section: 0, sentence: idx };
    }
    if m.units == 0 || f <= 0.0 {
        let start = (m.start as usize).min(m.sections.len().saturating_sub(1)) as u32;
        return Position { section: start, sentence: 0 };
    }

    let target_units = f * (m.units as f64);
    let mut acc: f64 = 0.0;
    let mut last_counted: Option<(usize, &book::SectionInfo)> = None;

    for (idx, sec) in m.sections.iter().enumerate() {
        if !counts_for_fraction(sec) {
            continue;
        }
        last_counted = Some((idx, sec));
        let sec_units = sec.units as f64;
        if acc + sec_units >= target_units || sec_units == 0.0 {
            let steps = if sec.ms > 0 { sec.ms } else if sec.pages > 0 { sec.pages } else { sec.sentences };
            if steps == 0 || sec_units <= 0.0 {
                return Position { section: idx as u32, sentence: 0 };
            }
            let within = ((target_units - acc) / sec_units).clamp(0.0, 1.0);
            let sentence = (within * steps as f64).floor() as u32;
            let sentence = sentence.min(steps.saturating_sub(1));
            return Position { section: idx as u32, sentence };
        }
        acc += sec_units;
    }

    if let Some((idx, sec)) = last_counted {
        let steps = if sec.ms > 0 { sec.ms } else if sec.pages > 0 { sec.pages } else { sec.sentences };
        return Position { section: idx as u32, sentence: steps.saturating_sub(1) };
    }
    Position { section: m.start.min(m.sections.len().saturating_sub(1) as u32), sentence: 0 }
}

/// Parses KOReader's 1-based page number (`"12"`) into a 0-based page index clamped to `pages`.
fn parse_pdf_page_position(progress: &str, pages: u32) -> Option<Position> {
    let trimmed = progress.trim();
    if trimmed.is_empty() || !trimmed.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let page_1based = trimmed.parse::<u32>().ok()?;
    if page_1based == 0 {
        return None;
    }
    let clamped = if pages > 0 { page_1based.min(pages) } else { page_1based };
    Some(Position { section: 0, sentence: clamped.saturating_sub(1) })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct XPointerStep {
    pub name: String,
    pub index: usize, // 1-based
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ParsedXPointer {
    pub doc_fragment_index: usize, // 1-based
    pub steps: Vec<XPointerStep>,
    pub text_index: Option<usize>, // 1-based
    pub offset: Option<usize>,     // 0-based Unicode code point offset
}

/// Parses CREngine's XPointer format: `/body/DocFragment[N]/body/.../p[k]/text()[t].offset`.
pub(crate) fn parse_xpointer(raw: &str) -> Option<ParsedXPointer> {
    let trimmed = raw.trim();
    let rest = trimmed
        .strip_prefix("/body[1]/DocFragment")
        .or_else(|| trimmed.strip_prefix("/body/DocFragment"))?;

    let (doc_fragment_index, mut tail) = if let Some(after_open) = rest.strip_prefix('[') {
        let close = after_open.find(']')?;
        let n = after_open[..close].parse::<usize>().ok()?;
        if n == 0 {
            return None;
        }
        (n, &after_open[close + 1..])
    } else {
        (1usize, rest)
    };

    if !tail.is_empty() && !tail.starts_with('/') && !tail.starts_with('.') {
        return None;
    }

    let mut offset: Option<usize> = None;
    if let Some(dot) = tail.rfind('.') {
        let after_dot = &tail[dot + 1..];
        if !after_dot.is_empty() && after_dot.bytes().all(|b| b.is_ascii_digit()) {
            offset = after_dot.parse::<usize>().ok();
            tail = &tail[..dot];
        }
    }

    let mut steps = Vec::new();
    let mut text_index = None;
    for seg in tail.split('/').filter(|s| !s.is_empty()) {
        if let Some(after_text) = seg.strip_prefix("text()") {
            let idx = if after_text.is_empty() {
                1
            } else {
                let inner = after_text.strip_prefix('[')?.strip_suffix(']')?;
                let n = inner.parse::<usize>().ok()?;
                if n == 0 {
                    return None;
                }
                n
            };
            text_index = Some(idx);
            continue;
        }
        if text_index.is_some() {
            return None;
        }
        let (name, idx) = if let Some(open) = seg.find('[') {
            let close = seg.strip_suffix(']')?;
            let n = close[open + 1..].parse::<usize>().ok()?;
            if n == 0 {
                return None;
            }
            (&seg[..open], n)
        } else {
            (seg, 1)
        };
        if name.is_empty() {
            return None;
        }
        steps.push(XPointerStep { name: name.to_string(), index: idx });
    }

    if offset.is_some() && text_index.is_none() {
        text_index = Some(1);
    }

    Some(ParsedXPointer { doc_fragment_index, steps, text_index, offset })
}

/// Extracts the 0-based spine index from an EPUB CFI such as `epubcfi(/6/14!/4/2/1:0)`.
pub(crate) fn parse_cfi_spine_index(raw: &str) -> Option<usize> {
    let inner = raw.trim().strip_prefix("epubcfi(")?.strip_suffix(')')?;
    let after_six = inner.strip_prefix("/6/")?;
    let digits: String = after_six.chars().take_while(|c| c.is_ascii_digit()).collect();
    let step = digits.parse::<usize>().ok()?;
    if step < 2 {
        return None;
    }
    Some((step / 2) - 1)
}

fn collapse_whitespace(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut prev_ws = false;
    for ch in s.chars() {
        if ch.is_whitespace() {
            if !prev_ws {
                out.push(' ');
                prev_ws = true;
            }
        } else {
            out.push(ch);
            prev_ws = false;
        }
    }
    out.trim().to_string()
}

/// Strips whitespace and folds ASCII case so text matching survives HTML formatting differences.
fn compact_match_key(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_whitespace() && !matches!(c, '\u{00AD}' | '\u{200B}' | '\u{FEFF}'))
        .flat_map(char::to_lowercase)
        .collect()
}

struct DomTextSlot {
    /// Element steps from `<body>` down to the parent element holding this text node.
    path: Vec<(String, usize, usize)>, // (tag_name, 1-based same-name index, same-name sibling count)
    text_index: usize,                 // 1-based index among text children of parent
    text_count: usize,                 // total text children of parent
    collapsed: String,                 // whitespace-collapsed text matching crengine offset semantics
}

fn collect_dom_text_slots(
    el: &Element,
    current_path: &mut Vec<(String, usize, usize)>,
    out: &mut Vec<DomTextSlot>,
) {
    let text_count = el.children.iter().filter(|n| matches!(n, Node::Text(_))).count();
    let mut text_seen = 0usize;

    // Precompute same-name element counts among direct children (case-insensitive).
    let mut name_totals: std::collections::HashMap<String, usize> = std::collections::HashMap::new();
    for child in &el.children {
        if let Node::Element(c) = child {
            *name_totals.entry(c.name.to_ascii_lowercase()).or_insert(0) += 1;
        }
    }
    let mut name_seen: std::collections::HashMap<String, usize> = std::collections::HashMap::new();

    for child in &el.children {
        match child {
            Node::Text(raw) => {
                text_seen += 1;
                let collapsed = collapse_whitespace(raw);
                if !collapsed.is_empty() {
                    out.push(DomTextSlot {
                        path: current_path.clone(),
                        text_index: text_seen,
                        text_count,
                        collapsed,
                    });
                }
            }
            Node::Element(c) => {
                let key = c.name.to_ascii_lowercase();
                let idx = {
                    let e = name_seen.entry(key.clone()).or_insert(0);
                    *e += 1;
                    *e
                };
                let total = *name_totals.get(&key).unwrap_or(&1);
                current_path.push((c.name.clone(), idx, total));
                collect_dom_text_slots(c, current_path, out);
                current_path.pop();
            }
        }
    }
}

fn format_xpointer(
    doc_fragment_1based: usize,
    path: &[(String, usize, usize)],
    text_index: Option<(usize, usize)>,
    offset: Option<usize>,
) -> String {
    let mut out = format!("/body/DocFragment[{doc_fragment_1based}]");
    for (name, idx, total) in path {
        out.push('/');
        out.push_str(name);
        if *total > 1 {
            out.push('[');
            out.push_str(&idx.to_string());
            out.push(']');
        }
    }
    if let Some((t_idx, t_total)) = text_index {
        out.push_str("/text()");
        if t_total > 1 {
            out.push('[');
            out.push_str(&t_idx.to_string());
            out.push(']');
        }
        if let Some(off) = offset {
            out.push('.');
            out.push_str(&off.to_string());
        }
    }
    out
}

fn find_body_in_doc(root: &Element) -> (&Element, Vec<(String, usize, usize)>) {
    if root.name.eq_ignore_ascii_case("body") {
        return (root, vec![("body".into(), 1, 1)]);
    }
    let bodies: Vec<&Element> = root
        .children
        .iter()
        .filter_map(|n| match n {
            Node::Element(e) if e.name.eq_ignore_ascii_case("body") => Some(e),
            _ => None,
        })
        .collect();
    if let Some(&body) = bodies.first() {
        return (body, vec![(body.name.clone(), 1, bodies.len())]);
    }
    // Fallback if parser returned a wrapper without direct `<body>` child.
    if let Some(body) = root.find(&|e| e.name.eq_ignore_ascii_case("body")) {
        return (body, vec![(body.name.clone(), 1, 1)]);
    }
    (root, vec![("body".into(), 1, 1)])
}

/// Builds a CREngine XPointer for an EPUB `Position` by matching the target sentence against
/// the original OPF spine XHTML DOM. Always returns a valid XPointer when the EPUB has a spine.
fn build_epub_xpointer(
    epub_path: &Path,
    manifest: &Manifest,
    sentences: &[String],
    position: Position,
    frac: f64,
) -> Option<String> {
    let spine_paths = epub::spine_document_paths(epub_path);
    if spine_paths.is_empty() {
        return None;
    }
    let target_sentence = sentences.get(position.sentence as usize).map(String::as_str).unwrap_or("");
    let next_sentence = sentences.get(position.sentence as usize + 1).map(String::as_str).unwrap_or("");
    let mut needle_full = compact_match_key(target_sentence);
    if needle_full.chars().count() < 12 && !next_sentence.is_empty() {
        needle_full.push_str(&compact_match_key(next_sentence));
    }
    let needle: String = needle_full.chars().take(48).collect();
    let short_needle: String = compact_match_key(target_sentence).chars().take(24).collect();

    // Order candidate spine indices closest to expected fraction first so lookup is O(1) in common books.
    let est = ((frac.clamp(0.0, 1.0) * spine_paths.len().saturating_sub(1) as f64).round() as usize)
        .min(spine_paths.len() - 1);
    let mut order: Vec<usize> = (0..spine_paths.len()).collect();
    order.sort_by_key(|&i| i.abs_diff(est));

    let section_rel = manifest
        .sections
        .get(position.section as usize)
        .map(|s| {
            let total = s.sentences.max(1) as f64;
            (position.sentence as f64 / total).clamp(0.0, 1.0)
        })
        .unwrap_or(0.0);

    if !short_needle.is_empty() {
        for &spine_idx in &order {
            let Some(root) = epub::read_spine_dom(epub_path, &spine_paths[spine_idx]) else {
                continue;
            };
            let (body, mut prefix_path) = find_body_in_doc(&root);
            let mut slots = Vec::new();
            collect_dom_text_slots(body, &mut prefix_path, &mut slots);
            if slots.is_empty() {
                continue;
            }
            if let Some(xp) = locate_needle_in_slots(spine_idx + 1, &slots, &needle, &short_needle, section_rel) {
                return Some(xp);
            }
        }
    }

    // Chapter-level fallback: still a valid CREngine XPointer that KOReader & BookOrbit accept.
    Some(format!("/body/DocFragment[{}]/body", est + 1))
}

fn locate_needle_in_slots(
    doc_fragment_1based: usize,
    slots: &[DomTextSlot],
    needle: &str,
    short_needle: &str,
    preferred_rel: f64,
) -> Option<String> {
    // Concatenate compact text across slots while mapping each compact char back to `(slot_idx, collapsed_cp_offset)`.
    let mut compact = String::new();
    let mut char_map: Vec<(usize, usize)> = Vec::new();
    for (slot_idx, slot) in slots.iter().enumerate() {
        for (cp_idx, ch) in slot.collapsed.chars().enumerate() {
            if ch.is_whitespace() || matches!(ch, '\u{00AD}' | '\u{200B}' | '\u{FEFF}') {
                continue;
            }
            for lc in ch.to_lowercase() {
                compact.push(lc);
                char_map.push((slot_idx, cp_idx));
            }
        }
    }
    if compact.is_empty() {
        return None;
    }

    let query = if !needle.is_empty() && compact.contains(needle) {
        needle
    } else if !short_needle.is_empty() && compact.contains(short_needle) {
        short_needle
    } else {
        return None;
    };

    // If the query appears multiple times in the chapter, pick the match closest to `preferred_rel`.
    let total_chars = char_map.len().max(1) as f64;
    let mut best_char_pos: Option<(usize, f64)> = None;
    let mut search_from = 0usize;
    while let Some(rel_byte) = compact[search_from..].find(query) {
        let byte_pos = search_from + rel_byte;
        let char_pos = compact[..byte_pos].chars().count();
        let rel = char_pos as f64 / total_chars;
        let dist = (rel - preferred_rel).abs();
        if best_char_pos.is_none_or(|(_, d)| dist < d) {
            best_char_pos = Some((char_pos, dist));
        }
        let step = compact[byte_pos..].chars().next().map(char::len_utf8).unwrap_or(1);
        search_from = byte_pos + step;
    }

    let (char_pos, _) = best_char_pos?;
    let &(slot_idx, cp_offset) = char_map.get(char_pos)?;
    let slot = &slots[slot_idx];
    Some(format_xpointer(
        doc_fragment_1based,
        &slot.path,
        Some((slot.text_index, slot.text_count)),
        Some(cp_offset),
    ))
}

/// Resolves a CREngine XPointer into `(target_snippet, spine_relative_fraction)` using the raw spine XHTML.
fn extract_xpointer_context(epub_path: &Path, parsed: &ParsedXPointer) -> Option<(String, f64)> {
    let spine_paths = epub::spine_document_paths(epub_path);
    let spine_idx = parsed.doc_fragment_index.checked_sub(1)?;
    let spine_path = spine_paths.get(spine_idx)?;
    let root = epub::read_spine_dom(epub_path, spine_path)?;

    // Resolve element steps starting from `<html>` document element (the first step is normally `body`).
    let mut current: &Element = &root;
    for (i, step) in parsed.steps.iter().enumerate() {
        if i == 0 && current.name.eq_ignore_ascii_case(&step.name) {
            continue;
        }
        let mut seen = 0usize;
        let mut next: Option<&Element> = None;
        for child in &current.children {
            if let Node::Element(e) = child
                && e.name.eq_ignore_ascii_case(&step.name)
            {
                seen += 1;
                if seen == step.index {
                    next = Some(e);
                    break;
                }
            }
        }
        current = match next {
            Some(el) => el,
            None => break,
        };
    }

    let snippet = if let Some(t_idx) = parsed.text_index {
        let mut seen = 0usize;
        let mut text_node: Option<&str> = None;
        for child in &current.children {
            if let Node::Text(t) = child {
                seen += 1;
                if seen == t_idx {
                    text_node = Some(t.as_str());
                    break;
                }
            }
        }
        if let Some(raw_text) = text_node {
            let collapsed = collapse_whitespace(raw_text);
            let off = parsed.offset.unwrap_or(0);
            let tail: String = collapsed.chars().skip(off).take(64).collect();
            if tail.chars().count() >= 8 { tail } else { collapse_whitespace(&current.text_content()) }
        } else {
            collapse_whitespace(&current.text_content())
        }
    } else {
        collapse_whitespace(&current.text_content())
    };

    let (body, _) = find_body_in_doc(&root);
    let full_compact = compact_match_key(&body.text_content());
    let snip_compact: String = compact_match_key(&snippet).chars().take(40).collect();
    let rel = if !snip_compact.is_empty() && !full_compact.is_empty() {
        full_compact
            .find(&snip_compact)
            .map(|b| full_compact[..b].chars().count() as f64 / full_compact.chars().count().max(1) as f64)
            .unwrap_or(0.0)
    } else {
        0.0
    };

    Some((snip_compact, rel.clamp(0.0, 1.0)))
}

fn resolve_epub_remote_position(
    core: &YuyueCore,
    book_id: &str,
    manifest: &Manifest,
    epub_path: Option<&Path>,
    remote: &KosyncRemoteProgress,
) -> (Position, bool) {
    let fallback = position_at_fraction(manifest, remote.percentage);
    let Some(epub_path) = epub_path else {
        return (fallback, false);
    };

    if let Some(parsed) = parse_xpointer(&remote.progress)
        && let Some((snippet, _doc_rel)) = extract_xpointer_context(epub_path, &parsed)
        && snippet.chars().count() >= 6
    {
        let short_snip: String = snippet.chars().take(24).collect();
        // Search sections closest to the percentage fallback first for speed and disambiguation.
        let mut sec_order: Vec<u32> = (0..manifest.sections.len() as u32)
            .filter(|&i| manifest.sections[i as usize].linear && manifest.sections[i as usize].kind == Kind::Text)
            .collect();
        sec_order.sort_by_key(|&i| i.abs_diff(fallback.section));

        for sec in sec_order {
            let Ok(sentences) = core.sentences(book_id.to_string(), sec) else { continue };
            if sentences.is_empty() {
                continue;
            }
            let mut sec_compact = String::new();
            let mut sent_starts: Vec<(usize, u32)> = Vec::with_capacity(sentences.len());
            for (idx, s) in sentences.iter().enumerate() {
                sent_starts.push((sec_compact.len(), idx as u32));
                sec_compact.push_str(&compact_match_key(s));
            }
            let hit = sec_compact.find(&snippet).or_else(|| sec_compact.find(&short_snip));
            if let Some(byte_pos) = hit {
                let sentence_idx = match sent_starts.binary_search_by_key(&byte_pos, |(b, _)| *b) {
                    Ok(i) => sent_starts[i].1,
                    Err(i) => sent_starts[i.saturating_sub(1)].1,
                };
                return (Position { section: sec, sentence: sentence_idx }, true);
            }
        }
    } else if let Some(spine_idx) = parse_cfi_spine_index(&remote.progress) {
        let spine_paths = epub::spine_document_paths(epub_path);
        if let Some(sp) = spine_paths.get(spine_idx)
            && let Some(root) = epub::read_spine_dom(epub_path, sp)
        {
            let (body, _) = find_body_in_doc(&root);
            let head: String = compact_match_key(&body.text_content()).chars().take(28).collect();
            if head.chars().count() >= 6 {
                for sec in 0..manifest.sections.len() as u32 {
                    if !manifest.sections[sec as usize].linear || manifest.sections[sec as usize].kind != Kind::Text {
                        continue;
                    }
                    if let Ok(sentences) = core.sentences(book_id.to_string(), sec) {
                        let joined: String = sentences.iter().take(6).map(|s| compact_match_key(s)).collect();
                        if joined.contains(&head) {
                            return (Position { section: sec, sentence: 0 }, false);
                        }
                    }
                }
            }
        }
    }

    (fallback, false)
}

fn is_supported_kosync_format(format: Format) -> bool {
    matches!(format, Format::Epub | Format::Pdf | Format::Txt | Format::Markdown | Format::Mobi)
}

fn is_effectively_same_position(manifest: &Manifest, a: Position, b: Position, exact: bool) -> bool {
    if a == b {
        return true;
    }
    if manifest.format == Format::Pdf {
        return a.section == b.section && a.sentence == b.sentence;
    }
    if a.section == b.section {
        let tol = if exact { 1 } else { 2 };
        if a.sentence.abs_diff(b.sentence) <= tol {
            return true;
        }
    }
    if !exact {
        let fa = fraction(manifest, a);
        let fb = fraction(manifest, b);
        if (fa - fb).abs() < 0.002 {
            return true;
        }
    }
    false
}

fn normalize_remote_timestamp_ms(ts: i64) -> i64 {
    if ts <= 0 {
        0
    } else if ts > 10_000_000_000 {
        ts
    } else {
        ts.saturating_mul(1000)
    }
}

fn external_device_key(remote: &KosyncRemoteProgress) -> String {
    let raw = if !remote.device_id.trim().is_empty() {
        remote.device_id.trim()
    } else if !remote.device.trim().is_empty() {
        remote.device.trim()
    } else {
        "remote"
    };
    format!("{KOSYNC_DEVICE_PREFIX}{}", fnv1a_64_hex(raw))
}

fn sanitize_filename_for_hash(title: &str, ext: &str) -> String {
    let clean: String = title
        .trim()
        .chars()
        .map(|c| if matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') { '_' } else { c })
        .collect();
    let stem = if clean.is_empty() { "book" } else { clean.as_str() };
    format!("{stem}.{ext}")
}

impl YuyueCore {
    pub(crate) fn kosync_device_id_internal(&self) -> String {
        format!("yuyue-{}", self.device_id)
    }

    fn compute_book_hash_uncached(&self, book_id: &str, manifest: &Manifest, mode: KosyncMatchMode) -> Result<Option<String>> {
        if !is_supported_kosync_format(manifest.format) {
            return Ok(None);
        }
        let dir = self.book_dir(book_id)?;
        match mode {
            KosyncMatchMode::Binary => {
                if let Ok(path) = book::original_path(&dir, manifest.format) {
                    if let Ok(hash) = partial_md5_file(&path) {
                        return Ok(Some(hash));
                    }
                }
                if let Ok(bytes) = book::read_original_bytes(&dir, manifest.format) {
                    return Ok(Some(partial_md5_bytes(&bytes)));
                }
                Ok(None)
            }
            KosyncMatchMode::Filename => {
                let filename = book::source_path(&dir, manifest.format)
                    .ok()
                    .and_then(|p| {
                        let name = p.file_name()?.to_str()?.to_string();
                        let managed_name = format!("original.{}", manifest.format.extension());
                        if name == managed_name { None } else { Some(name) }
                    })
                    .unwrap_or_else(|| sanitize_filename_for_hash(&manifest.title, manifest.format.extension()));
                Ok(Some(md5_hex(filename.as_bytes())))
            }
        }
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Returns book IDs eligible for batch KOSync synchronization (available, non-record reading books,
    /// prioritizing actively reading books and most recently opened books, capped at `limit`).
    pub fn kosync_sync_candidates(&self, limit: u32) -> Result<Vec<String>> {
        let cap = (limit.max(1) as usize).min(200);
        let books = self.books()?;
        let mut eligible: Vec<_> = books
            .into_iter()
            .filter(|b| {
                b.available
                    && !b.record
                    && matches!(
                        b.format,
                        crate::api::BookFormat::Epub
                            | crate::api::BookFormat::Pdf
                            | crate::api::BookFormat::Txt
                            | crate::api::BookFormat::Markdown
                            | crate::api::BookFormat::Mobi
                    )
                    && (b.status == ReadingStatus::Reading || b.opened_at.is_some() || b.progress > 0.0)
            })
            .collect();
        eligible.sort_by(|a, b| {
            let a_reading = a.status == ReadingStatus::Reading;
            let b_reading = b.status == ReadingStatus::Reading;
            b_reading
                .cmp(&a_reading)
                .then_with(|| b.opened_at.unwrap_or(0).cmp(&a.opened_at.unwrap_or(0)))
                .then_with(|| b.added_at.cmp(&a.added_at))
        });
        Ok(eligible.into_iter().take(cap).map(|b| b.id).collect())
    }

    /// Computes (and caches in `local_kv`) the KOSync document hash for `book_id`.
    pub fn kosync_book_hash(&self, book_id: String, mode: KosyncMatchMode) -> Result<Option<String>> {
        let manifest = match self.manifest(&book_id) {
            Ok(m) => m,
            Err(_) => return Ok(None),
        };
        if !is_supported_kosync_format(manifest.format) {
            return Ok(None);
        }
        let cache_key = format!("kosync/hash/{}/{}", mode.key(), book_id);
        if let Some(cached) = self.read_store()?.local_get(&cache_key)?
            && let Some(hash) = cached.as_str()
            && hash.len() == 32
        {
            return Ok(Some(hash.to_string()));
        }
        let Some(hash) = self.compute_book_hash_uncached(&book_id, &manifest, mode)? else {
            return Ok(None);
        };
        let _ = lock(&self.store).local_set(&cache_key, &json!(hash));
        Ok(Some(hash))
    }

    /// Prepares a `PUT /syncs/progress` payload when Yuyue has local/Yuyue progress newer than
    /// any remote KOSync progress and changed since the last push (or always when `force` is true).
    pub fn kosync_prepare_push(
        &self,
        book_id: String,
        mode: KosyncMatchMode,
        device_name: String,
        force: bool,
    ) -> Result<Option<KosyncPushPayload>> {
        let manifest = match self.manifest(&book_id) {
            Ok(m) => m,
            Err(_) => return Ok(None),
        };
        if !is_supported_kosync_format(manifest.format) {
            return Ok(None);
        }
        let all = self.all_progress(&book_id)?;
        let Some(latest) = all.first() else {
            return Ok(None);
        };
        // Never overwrite a newer remote KOSync position unless the user explicitly forced a push.
        if !force && latest.device.starts_with(KOSYNC_DEVICE_PREFIX) {
            return Ok(None);
        }
        let source_prog = if !latest.device.starts_with(KOSYNC_DEVICE_PREFIX) {
            latest
        } else if let Some(yuyue_prog) = all.iter().find(|p| !p.device.starts_with(KOSYNC_DEVICE_PREFIX)) {
            yuyue_prog
        } else {
            return Ok(None);
        };

        let Some(document) = self.kosync_book_hash(book_id.clone(), mode)? else {
            return Ok(None);
        };

        if !force {
            let store = self.read_store()?;
            let pushed_key = format!("kosync/pushed/{book_id}");
            if let Some(prev) = store.local_get(&pushed_key)? {
                let prev_doc = prev["document"].as_str().unwrap_or("");
                let prev_sec = prev["section"].as_u64().map(|v| v as u32);
                let prev_sent = prev["sentence"].as_u64().map(|v| v as u32);
                if prev_doc == document
                    && prev_sec == Some(source_prog.position.section)
                    && prev_sent == Some(source_prog.position.sentence)
                {
                    return Ok(None);
                }
            }
            let remote_pos_key = format!("kosync/last_remote/{book_id}");
            if let Some(prev) = store.local_get(&remote_pos_key)? {
                let prev_sec = prev["section"].as_u64().map(|v| v as u32);
                let prev_sent = prev["sentence"].as_u64().map(|v| v as u32);
                if prev_sec == Some(source_prog.position.section)
                    && prev_sent == Some(source_prog.position.sentence)
                {
                    return Ok(None);
                }
            }
        }

        let frac = fraction(&manifest, source_prog.position);
        let progress = match manifest.format {
            Format::Pdf => (source_prog.position.sentence + 1).to_string(),
            Format::Epub => {
                let dir = self.book_dir(&book_id)?;
                let epub_path = book::original_path(&dir, Format::Epub).ok();
                let sentences = self.sentences(book_id.clone(), source_prog.position.section).unwrap_or_default();
                epub_path
                    .as_deref()
                    .and_then(|p| build_epub_xpointer(p, &manifest, &sentences, source_prog.position, frac))
                    .unwrap_or_else(|| "/body/DocFragment[1]/body".to_string())
            }
            _ => String::new(),
        };

        let clean_device = if !device_name.trim().is_empty() {
            device_name.trim().to_string()
        } else {
            "Yuyue".to_string()
        };

        Ok(Some(KosyncPushPayload {
            book_id,
            document,
            percentage: frac,
            progress,
            device: clean_device,
            device_id: self.kosync_device_id_internal(),
            section: source_prog.position.section,
            sentence: source_prog.position.sentence,
            position_at: source_prog.at,
        }))
    }

    /// Marks `book_id` as pushed at `(section, sentence)` so subsequent sync ticks skip redundant PUTs.
    pub fn kosync_mark_pushed(
        &self,
        book_id: String,
        document: String,
        section: u32,
        sentence: u32,
        server_timestamp: i64,
    ) -> Result<()> {
        let key = format!("kosync/pushed/{book_id}");
        lock(&self.store).local_set(
            &key,
            &json!({
                "v": KOSYNC_STATE_VERSION,
                "document": document,
                "section": section,
                "sentence": sentence,
                "serverTimestamp": server_timestamp,
                "pushedAt": now_ms(),
            }),
        )
    }

    /// Applies a remote KOSync progress record safely into Yuyue's per-device progress registers
    /// when it is causally newer and meaningfully different, powering Yuyue's native `ElsewhereCard`.
    pub fn kosync_apply_pull(&self, book_id: String, remote: KosyncRemoteProgress) -> Result<KosyncPullOutcome> {
        let my_kosync_id = self.kosync_device_id_internal();
        let remote_ms = normalize_remote_timestamp_ms(remote.timestamp);
        if !remote.device_id.trim().is_empty() && remote.device_id.trim() == my_kosync_id {
            return Ok(KosyncPullOutcome {
                status: KosyncPullStatus::IgnoredSelf,
                section: None,
                sentence: None,
                fraction: None,
                device_name: None,
                timestamp: remote_ms,
            });
        }

        let manifest = match self.manifest(&book_id) {
            Ok(m) => m,
            Err(_) => {
                return Ok(KosyncPullOutcome {
                    status: KosyncPullStatus::Unchanged,
                    section: None,
                    sentence: None,
                    fraction: None,
                    device_name: None,
                    timestamp: remote_ms,
                });
            }
        };
        if !is_supported_kosync_format(manifest.format) {
            return Ok(KosyncPullOutcome {
                status: KosyncPullStatus::Unchanged,
                section: None,
                sentence: None,
                fraction: None,
                device_name: None,
                timestamp: remote_ms,
            });
        }

        let seen_key = format!("kosync/seen/{book_id}");
        let pct_bucket = (remote.percentage.clamp(0.0, 1.0) * 10_000.0).round() as i64;
        let seen_sig = format!("{}|{}|{}|{}", remote.device_id.trim(), remote.timestamp, remote.progress.trim(), pct_bucket);
        if let Some(prev) = self.read_store()?.local_get(&seen_key)?
            && prev.as_str() == Some(seen_sig.as_str())
        {
            return Ok(KosyncPullOutcome {
                status: KosyncPullStatus::Unchanged,
                section: None,
                sentence: None,
                fraction: None,
                device_name: None,
                timestamp: remote_ms,
            });
        }

        let existing = self.latest_progress(book_id.clone())?;
        let effective_ms = if remote_ms > 0 { remote_ms } else if existing.is_none() { now_ms() } else { 0 };
        if let Some(ref cur) = existing {
            // Remote progress without a newer timestamp never regresses local/Yuyue reading progress.
            if effective_ms <= cur.at {
                let _ = lock(&self.store).local_set(&seen_key, &json!(seen_sig));
                return Ok(KosyncPullOutcome {
                    status: KosyncPullStatus::Unchanged,
                    section: None,
                    sentence: None,
                    fraction: None,
                    device_name: None,
                    timestamp: effective_ms,
                });
            }
        }

        let (target_pos, exact) = match manifest.format {
            Format::Pdf => {
                let pages = manifest.sections.first().map(|s| s.pages).unwrap_or(0);
                match parse_pdf_page_position(&remote.progress, pages) {
                    Some(pos) => (pos, true),
                    None => (position_at_fraction(&manifest, remote.percentage), false),
                }
            }
            Format::Epub => {
                let epub_path = self.book_dir(&book_id).ok().and_then(|d| book::original_path(&d, Format::Epub).ok());
                resolve_epub_remote_position(self, &book_id, &manifest, epub_path.as_deref(), &remote)
            }
            _ => (position_at_fraction(&manifest, remote.percentage), false),
        };
        let target_frac = fraction(&manifest, target_pos);

        if let Some(ref cur) = existing
            && is_effectively_same_position(&manifest, cur.position, target_pos, exact)
        {
            let mut store = lock(&self.store);
            let _ = store.local_set(&seen_key, &json!(seen_sig));
            let _ = store.local_set(
                &format!("kosync/last_remote/{book_id}"),
                &json!({ "section": target_pos.section, "sentence": target_pos.sentence }),
            );
            return Ok(KosyncPullOutcome {
                status: KosyncPullStatus::Unchanged,
                section: Some(target_pos.section),
                sentence: Some(target_pos.sentence),
                fraction: Some(target_frac),
                device_name: None,
                timestamp: effective_ms,
            });
        }

        let dev_key = external_device_key(&remote);
        let display_name = if !remote.device.trim().is_empty() {
            remote.device.trim().to_string()
        } else {
            "KOReader".to_string()
        };
        let entity = format!("progress/{book_id}/{dev_key}");
        let book_entity = format!("book/{book_id}");
        let value = json!({
            "section": target_pos.section,
            "sentence": target_pos.sentence,
            "fraction": target_frac,
            "at": effective_ms,
            "deviceName": display_name,
        });

        {
            let mut store = lock(&self.store);
            let needs_started = store.get(&book_entity, "startedAt")?.is_none_or(|v| v.is_null());
            let mut writes: Vec<(&str, &str, Value)> = Vec::with_capacity(2);
            writes.push((entity.as_str(), "position", value));
            if needs_started && target_frac > 0.0 {
                writes.push((book_entity.as_str(), "startedAt", json!(effective_ms)));
            }
            store.set_many(&writes)?;
            let _ = store.local_set(&seen_key, &json!(seen_sig));
            let _ = store.local_set(
                &format!("kosync/last_remote/{book_id}"),
                &json!({ "section": target_pos.section, "sentence": target_pos.sentence }),
            );
        }

        Ok(KosyncPullOutcome {
            status: KosyncPullStatus::Applied,
            section: Some(target_pos.section),
            sentence: Some(target_pos.sentence),
            fraction: Some(target_frac),
            device_name: Some(display_name),
            timestamp: effective_ms,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write as _;

    #[test]
    fn md5_matches_rfc_1321_vectors() {
        let cases = [
            ("", "d41d8cd98f00b204e9800998ecf8427e"),
            ("a", "0cc175b9c0f1b6a831c399e269772661"),
            ("abc", "900150983cd24fb0d6963f7d28e17f72"),
            ("message digest", "f96b697d7cb7938d525a2f31aaf161d0"),
            ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
            ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "d174ab98d277d9f5a5611c2c9f419d9f"),
            ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57edf4a22be3c955ac49da2e2107b67a"),
        ];
        for (input, expected) in cases {
            assert_eq!(md5_hex(input.as_bytes()), expected, "failed for {input:?}");
        }
    }

    #[test]
    fn partial_md5_samples_exact_koreader_offsets_including_zero() {
        // Build a 20 KiB synthetic buffer where every 1 KiB block has a unique byte pattern.
        let mut data = vec![0u8; 20_480];
        for (block_idx, chunk) in data.chunks_mut(1024).enumerate() {
            chunk.fill((block_idx as u8).wrapping_mul(17).wrapping_add(3));
        }
        // Expected sampled slices: offsets 0, 1024, 4096, 16384 (each 1024 bytes).
        let mut expected_concat = Vec::new();
        expected_concat.extend_from_slice(&data[0..1024]);
        expected_concat.extend_from_slice(&data[1024..2048]);
        expected_concat.extend_from_slice(&data[4096..5120]);
        expected_concat.extend_from_slice(&data[16384..17408]);

        let expected = md5_hex(&expected_concat);
        assert_eq!(partial_md5_bytes(&data), expected);

        let mut cursor = std::io::Cursor::new(&data);
        assert_eq!(partial_md5_reader(&mut cursor).unwrap(), expected);

        // Small file (< 1024 bytes): samples offset 0 once and breaks.
        let small = b"hello koreader partial md5";
        assert_eq!(partial_md5_bytes(small), md5_hex(small));
    }

    #[test]
    fn normalizes_urls_and_infers_from_opds() {
        assert_eq!(
            kosync_normalize_server_url("https://bookorbit.example.com/api/v1/koreader/".into()).unwrap(),
            "https://bookorbit.example.com/api/v1/koreader"
        );
        assert_eq!(
            kosync_normalize_server_url("https://bookorbit.example.com/api/v1/koreader/syncs/progress/".into()).unwrap(),
            "https://bookorbit.example.com/api/v1/koreader"
        );
        assert_eq!(
            kosync_normalize_server_url("http://192.168.1.8:3000/api/v1/koreader/users/auth".into()).unwrap(),
            "http://192.168.1.8:3000/api/v1/koreader"
        );
        assert!(kosync_normalize_server_url("ftp://example.com".into()).is_err());
        assert!(kosync_normalize_server_url("https://example.com/?a=1".into()).is_err());

        assert_eq!(
            kosync_infer_server_from_opds("https://books.example.com/api/v1/opds".into()),
            Some("https://books.example.com/api/v1/koreader".into())
        );
        assert_eq!(
            kosync_infer_server_from_opds("https://books.example.com/sub/api/v1/opds/all?token=abc".into()),
            Some("https://books.example.com/sub/api/v1/koreader".into())
        );
        assert_eq!(
            kosync_infer_server_from_opds("http://192.168.1.8:25600/opds/v1.2/catalog".into()),
            Some("http://192.168.1.8:25600/koreader".into())
        );
        assert_eq!(kosync_infer_server_from_opds("http://192.168.1.8:8080/opds".into()), None);
    }

    #[test]
    fn builds_spec_compliant_kosync_requests_and_parses_responses() {
        let cfg = KosyncConfig {
            server_url: "https://books.example.com/api/v1/koreader/".into(),
            username: "alice".into(),
            password: "secret".into(),
            device_name: "MacBook".into(),
            match_mode: KosyncMatchMode::Binary,
        };
        let auth = kosync_build_auth_request(cfg.clone()).unwrap();
        assert_eq!(auth.method, "GET");
        assert_eq!(auth.url, "https://books.example.com/api/v1/koreader/users/auth");
        assert!(auth.headers.iter().any(|h| h.name == "Accept" && h.value == KOSYNC_ACCEPT_HEADER));
        assert!(auth.headers.iter().any(|h| h.name == "x-auth-user" && h.value == "alice"));
        assert!(auth.headers.iter().any(|h| h.name == "x-auth-key" && h.value == md5_hex(b"secret")));

        let get_req = kosync_build_get_request(cfg.clone(), "abc123".into()).unwrap();
        assert_eq!(get_req.url, "https://books.example.com/api/v1/koreader/syncs/progress/abc123");

        assert_eq!(kosync_parse_progress_response("{}".into()).unwrap(), None);
        let parsed = kosync_parse_progress_response(
            r#"{"document":"abc","percentage":0.42,"progress":12,"device":"Kobo","device_id":"k1","timestamp":1735000000}"#.into(),
        )
        .unwrap()
        .unwrap();
        assert_eq!(parsed.progress, "12");
        assert!((parsed.percentage - 0.42).abs() < 1e-9);
        assert_eq!(parsed.timestamp, 1735000000);

        assert_eq!(kosync_classify_http_error(401, String::new()), KosyncErrorKind::Unauthorized);
        assert_eq!(kosync_classify_http_error(412, String::new()), KosyncErrorKind::PreconditionFailed);
        assert_eq!(kosync_classify_http_error(429, String::new()), KosyncErrorKind::RateLimited);
        assert_eq!(kosync_classify_http_error(404, String::new()), KosyncErrorKind::NotFound);
    }

    #[test]
    fn parses_crengine_xpointers_and_epub_cfi() {
        let p = parse_xpointer("/body/DocFragment[3]/body/div[2]/p[4]/text()[2].17").unwrap();
        assert_eq!(p.doc_fragment_index, 3);
        assert_eq!(p.steps.len(), 3);
        assert_eq!(p.steps[0], XPointerStep { name: "body".into(), index: 1 });
        assert_eq!(p.steps[1], XPointerStep { name: "div".into(), index: 2 });
        assert_eq!(p.steps[2], XPointerStep { name: "p".into(), index: 4 });
        assert_eq!(p.text_index, Some(2));
        assert_eq!(p.offset, Some(17));

        let p2 = parse_xpointer("/body[1]/DocFragment/body/p/text().0").unwrap();
        assert_eq!(p2.doc_fragment_index, 1);
        assert_eq!(p2.text_index, Some(1));
        assert_eq!(p2.offset, Some(0));

        assert_eq!(parse_cfi_spine_index("epubcfi(/6/14!/4/2/1:0)"), Some(6));
    }

    fn make_test_epub(path: &Path) {
        let file = File::create(path).unwrap();
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        zip.start_file("mimetype", opts).unwrap();
        zip.write_all(b"application/epub+zip").unwrap();
        zip.start_file("META-INF/container.xml", opts).unwrap();
        zip.write_all(
            br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
        )
        .unwrap();
        zip.start_file("OEBPS/content.opf", opts).unwrap();
        zip.write_all(
            br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test Orbit Book</dc:title><dc:language>zh-CN</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#,
        )
        .unwrap();
        zip.start_file("OEBPS/ch1.xhtml", opts).unwrap();
        zip.write_all(
            br#"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch1</title></head><body><h1>Chapter One</h1><p>Alpha opening sentence for sync test.</p><p>Beta second paragraph in chapter one.</p></body></html>"#,
        )
        .unwrap();
        zip.start_file("OEBPS/ch2.xhtml", opts).unwrap();
        zip.write_all(
            br#"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch2</title></head><body><h1>Chapter Two</h1><p>Gamma starts the second chapter cleanly.</p><p>Delta unique marker sentence for XPointer roundtrip verification.</p></body></html>"#,
        )
        .unwrap();
        zip.finish().unwrap();
    }

    #[test]
    fn epub_xpointer_roundtrips_and_respects_causality() {
        let dir = std::env::temp_dir().join(format!("yuyue-kosync-test-{}", crate::api::new_hex_id()));
        let _ = std::fs::create_dir_all(&dir);
        let epub_path = dir.join("orbit.epub");
        make_test_epub(&epub_path);

        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(epub_path.to_string_lossy().into_owned()).unwrap();
        let detail = core.book(book.id.clone()).unwrap();
        assert!(detail.sections.len() >= 2);

        // Save progress on the "Delta" sentence in chapter 2.
        let ch2 = detail.sections.len() as u32 - 1;
        let sents = core.sentences(book.id.clone(), ch2).unwrap();
        let delta_idx = sents.iter().position(|s| s.contains("Delta unique marker")).unwrap() as u32;
        core.save_progress(book.id.clone(), Position { section: ch2, sentence: delta_idx }).unwrap();

        let payload = core
            .kosync_prepare_push(book.id.clone(), KosyncMatchMode::Binary, "Mac".into(), false)
            .unwrap()
            .expect("should prepare push payload");
        assert_eq!(payload.document, partial_md5_file(&epub_path).unwrap());
        assert!(
            payload.progress.starts_with("/body/DocFragment[2]/body/p[2]/text()"),
            "unexpected xpointer: {}",
            payload.progress
        );

        // Mark pushed -> second prepare_push without moving should skip redundant PUT.
        core.kosync_mark_pushed(book.id.clone(), payload.document.clone(), payload.section, payload.sentence, 1_800_000_000)
            .unwrap();
        assert!(
            core.kosync_prepare_push(book.id.clone(), KosyncMatchMode::Binary, "Mac".into(), false)
                .unwrap()
                .is_none()
        );

        // Pull into a second Yuyue library (simulating BookOrbit / KOReader -> Yuyue).
        let core2 = YuyueCore::open(dir.join("lib2").to_string_lossy().into_owned(), "iPhone".into(), "ios".into()).unwrap();
        let book2 = core2.import_book(epub_path.to_string_lossy().into_owned()).unwrap();
        let future_sec = (now_ms() / 1000) + 60;
        let outcome = core2
            .kosync_apply_pull(
                book2.id.clone(),
                KosyncRemoteProgress {
                    document: payload.document.clone(),
                    percentage: payload.percentage,
                    progress: payload.progress.clone(),
                    device: "Kobo Libra".into(),
                    device_id: "kobo-libra-1".into(),
                    timestamp: future_sec,
                },
            )
            .unwrap();
        assert_eq!(outcome.status, KosyncPullStatus::Applied);
        assert_eq!(outcome.section, Some(ch2));
        assert_eq!(outcome.sentence, Some(delta_idx));

        let latest = core2.latest_progress(book2.id.clone()).unwrap().unwrap();
        assert!(!latest.this_device);
        assert_eq!(latest.device_name.as_deref(), Some("Kobo Libra"));
        assert_eq!(latest.position, Position { section: ch2, sentence: delta_idx });
        // Pulling remote KOReader progress must not pollute Yuyue's synced device list.
        assert_eq!(core2.devices().unwrap().len(), 1);
        // Pulling an older remote timestamp must not regress newer local progress.
        let older = core2
            .kosync_apply_pull(
                book2.id.clone(),
                KosyncRemoteProgress {
                    document: payload.document,
                    percentage: 0.05,
                    progress: "/body/DocFragment[1]/body/p[1]/text().0".into(),
                    device: "Old Kindle".into(),
                    device_id: "kindle-old".into(),
                    timestamp: 1_700_000_000,
                },
            )
            .unwrap();
        assert_eq!(older.status, KosyncPullStatus::Unchanged);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
