//! S3-compatible sync protocol helpers (AWS Signature Version 4).
//!
//! Pure-logic core shared by macOS, iOS, Android, and Windows: endpoint & region resolution,
//! path-style vs virtual-hosted addressing, SigV4 request signing, streaming SHA-256 payload
//! hashing, and `ListObjectsV2` / S3 error XML parsing. Native shells only perform the HTTP I/O.

use std::fs::File;
use std::io::{BufReader, Read};
use std::time::{SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};

use crate::error::{CoreError, Result};

/// SHA-256 hex digest of an empty payload (`""`).
pub const EMPTY_PAYLOAD_SHA256: &str =
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

/// Default `User-Agent` header sent with S3 requests when the user leaves it blank.
pub const DEFAULT_S3_USER_AGENT: &str = "Yuyue/1.0";

/// How the bucket name is placed in the S3 request URL.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum S3Addressing {
    /// Choose virtual-hosted style for cloud providers that require/prefer it (Aliyun OSS,
    /// Tencent COS, Huawei OBS, AWS S3, etc.) and path style for IP/localhost/MinIO/R2/custom.
    Auto,
    /// `https://endpoint/bucket/key`
    Path,
    /// `https://bucket.endpoint/key`
    VirtualHosted,
}

/// Connection configuration for an S3-compatible bucket.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3Config {
    /// Service endpoint URL, e.g. `https://<account>.r2.cloudflarestorage.com`.
    pub endpoint: String,
    /// Bucket name.
    pub bucket: String,
    /// Access Key ID.
    pub access_key_id: String,
    /// Secret Access Key.
    pub secret_access_key: String,
    /// Optional region; leave empty to infer from `endpoint` (defaults to `auto` on R2 or `us-east-1`).
    pub region: String,
    /// Optional folder prefix inside the bucket (e.g. `yuyue`); empty means bucket root.
    pub prefix: String,
    /// Bucket addressing style (`Auto`, `Path`, or `VirtualHosted`).
    pub addressing: S3Addressing,
    /// Optional custom `User-Agent` header (e.g. `S3Drive/1.0`); empty uses the default.
    pub user_agent: String,
}

/// A single HTTP header produced by SigV4 signing.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3Header {
    pub name: String,
    pub value: String,
}

/// A ready-to-send S3 HTTP request signed with AWS Signature Version 4.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3SignedRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<S3Header>,
}

/// One object returned by `ListObjectsV2` under the configured prefix.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3ListItem {
    /// File name relative to the configured prefix (flat, never contains `/`).
    pub name: String,
    /// Change tag combining ETag, LastModified, and Size.
    pub tag: String,
}

/// One page of a `ListObjectsV2` response.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3ListPage {
    pub items: Vec<S3ListItem>,
    pub next_continuation_token: Option<String>,
}

/// Parsed S3 XML `<Error>` response body.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3XmlError {
    pub code: String,
    pub message: String,
}

/// Normalized S3 connection parameters after endpoint validation and region/addressing inference.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct S3ResolvedEndpoint {
    pub endpoint: String,
    pub host: String,
    pub region: String,
    pub prefix: String,
    pub virtual_hosted: bool,
    pub user_agent: String,
}

#[derive(Debug, Clone)]
struct ParsedEndpoint {
    scheme: String,
    base_host: String,
    port: Option<u16>,
    base_path: Vec<String>,
    bucket: String,
    region: String,
    prefix: Vec<String>,
    virtual_hosted: bool,
    user_agent: String,
}

impl ParsedEndpoint {
    fn request_host_name(&self) -> String {
        if self.virtual_hosted {
            format!("{}.{}", self.bucket.to_ascii_lowercase(), self.base_host)
        } else {
            self.base_host.clone()
        }
    }

    /// Canonical `Host` header value (omits default port 80/443).
    fn canonical_host(&self) -> String {
        let host = self.request_host_name();
        match self.port {
            Some(p) => format!("{host}:{p}"),
            None => host,
        }
    }

    /// Normalized base endpoint URL (without bucket or trailing slash).
    fn normalized_endpoint_url(&self) -> String {
        let mut out = format!("{}://{}", self.scheme, self.base_host);
        if let Some(p) = self.port {
            out.push(':');
            out.push_str(&p.to_string());
        }
        for seg in &self.base_path {
            out.push('/');
            out.push_str(&uri_encode(seg, true));
        }
        out
    }

    fn clean_prefix(&self) -> String {
        self.prefix.join("/")
    }

    fn canonical_uri_for_segments(&self, extra: &[&str]) -> String {
        let mut segs: Vec<&str> = Vec::new();
        for s in &self.base_path {
            segs.push(s.as_str());
        }
        if !self.virtual_hosted {
            segs.push(self.bucket.as_str());
        }
        segs.extend_from_slice(extra);
        if segs.is_empty() {
            return "/".to_string();
        }
        let mut uri = String::new();
        for seg in segs {
            uri.push('/');
            uri.push_str(&uri_encode(seg, true));
        }
        uri
    }
}

/// Validates and normalizes `config`, inferring region and addressing style when set to auto.
#[uniffi::export]
pub fn s3_resolve_endpoint(config: S3Config) -> Result<S3ResolvedEndpoint> {
    let parsed = parse_endpoint(&config)?;
    Ok(S3ResolvedEndpoint {
        endpoint: parsed.normalized_endpoint_url(),
        host: parsed.canonical_host(),
        region: parsed.region.clone(),
        prefix: parsed.clean_prefix(),
        virtual_hosted: parsed.virtual_hosted,
        user_agent: parsed.user_agent,
    })
}

/// Computes lowercase hex SHA-256 of an in-memory buffer for `PutObject`.
#[uniffi::export]
pub fn s3_sha256_hex(data: Vec<u8>) -> String {
    sha256_hex_slice(&data)
}

/// Streams a local file in 64 KiB chunks and returns its lowercase hex SHA-256 digest.
#[uniffi::export]
pub fn s3_sha256_file_hex(path: String) -> Result<String> {
    let file = File::open(&path)?;
    let mut reader = BufReader::with_capacity(64 * 1024, file);
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_lower(&hasher.finalize()))
}

/// Signs a `GET` `ListObjectsV2` request for the configured bucket and prefix.
///
/// Pass `timestamp_unix_secs <= 0` to use the current UTC clock.
#[uniffi::export]
pub fn s3_sign_list(
    config: S3Config,
    continuation_token: Option<String>,
    max_keys: Option<u32>,
    timestamp_unix_secs: i64,
) -> Result<S3SignedRequest> {
    let parsed = parse_endpoint(&config)?;
    let (ak, sk) = validate_credentials(&config)?;
    let canonical_uri = parsed.canonical_uri_for_segments(&[]);
    let mut query: Vec<(&str, String)> = vec![
        ("delimiter", "/".to_string()),
        ("list-type", "2".to_string()),
    ];
    let clean_prefix = parsed.clean_prefix();
    if !clean_prefix.is_empty() {
        query.push(("prefix", format!("{clean_prefix}/")));
    }
    if let Some(limit) = max_keys
        && limit > 0
    {
        query.push(("max-keys", limit.to_string()));
    }
    if let Some(token) = continuation_token
        && !token.is_empty()
    {
        query.push(("continuation-token", token));
    }
    sign_request(
        &parsed,
        ak,
        sk,
        "GET",
        &canonical_uri,
        &query,
        EMPTY_PAYLOAD_SHA256,
        timestamp_unix_secs,
    )
}

/// Signs an object request (`GET`, `PUT`, `HEAD`, or `DELETE`) for `name` under the configured prefix.
///
/// Pass an empty `payload_sha256_hex` for requests with an empty body (`GET`/`HEAD`/`DELETE`),
/// or the lowercase hex SHA-256 of the body for `PUT`. Pass `timestamp_unix_secs <= 0` for now.
#[uniffi::export]
pub fn s3_sign_object(
    config: S3Config,
    method: String,
    name: String,
    payload_sha256_hex: String,
    timestamp_unix_secs: i64,
) -> Result<S3SignedRequest> {
    let parsed = parse_endpoint(&config)?;
    let (ak, sk) = validate_credentials(&config)?;
    let verb = method.trim().to_ascii_uppercase();
    if !matches!(verb.as_str(), "GET" | "PUT" | "HEAD" | "DELETE") {
        return Err(CoreError::Invalid {
            detail: format!("unsupported S3 HTTP method: {method}"),
        });
    }
    validate_object_name(&name)?;
    let payload_hash = normalize_payload_hash(&payload_sha256_hex)?;

    let mut extra: Vec<&str> = parsed.prefix.iter().map(String::as_str).collect();
    extra.push(name.as_str());
    let canonical_uri = parsed.canonical_uri_for_segments(&extra);
    sign_request(
        &parsed,
        ak,
        sk,
        &verb,
        &canonical_uri,
        &[],
        &payload_hash,
        timestamp_unix_secs,
    )
}

/// Parses an S3 `ListObjectsV2` XML response, returning direct child files under `prefix`.
#[uniffi::export]
pub fn s3_parse_list(xml: String, prefix: String) -> Result<S3ListPage> {
    let doc = roxmltree::Document::parse(&xml).map_err(|e| CoreError::Invalid {
        detail: format!("invalid S3 ListObjectsV2 XML: {e}"),
    })?;
    let clean_prefix = normalize_prefix_segments(&prefix).join("/");
    let expected_prefix = if clean_prefix.is_empty() {
        String::new()
    } else {
        format!("{clean_prefix}/")
    };

    let root = doc.root_element();
    let mut items = Vec::new();
    let mut truncated = false;
    let mut next_token: Option<String> = None;

    for child in root.children().filter(|n| n.is_element()) {
        match child.tag_name().name() {
            "IsTruncated" => {
                truncated = child
                    .text()
                    .map(|t| t.trim().eq_ignore_ascii_case("true"))
                    .unwrap_or(false);
            }
            "NextContinuationToken" => {
                if let Some(t) = child.text().map(str::trim).filter(|s| !s.is_empty()) {
                    next_token = Some(t.to_string());
                }
            }
            "Contents" => {
                let mut key = "";
                let mut etag = "";
                let mut last_modified = "";
                let mut size = "";
                for field in child.children().filter(|n| n.is_element()) {
                    let val = field.text().unwrap_or("").trim();
                    match field.tag_name().name() {
                        "Key" => key = val,
                        "ETag" => etag = val.trim_matches('"'),
                        "LastModified" => last_modified = val,
                        "Size" => size = val,
                        _ => {}
                    }
                }
                let rel = if expected_prefix.is_empty() {
                    key
                } else if let Some(stripped) = key.strip_prefix(&expected_prefix) {
                    stripped
                } else {
                    continue;
                };
                if rel.is_empty() || rel.ends_with('/') || rel.contains('/') {
                    continue;
                }
                items.push(S3ListItem {
                    name: rel.to_string(),
                    tag: format!("{etag}|{last_modified}|{size}"),
                });
            }
            _ => {}
        }
    }

    Ok(S3ListPage {
        items,
        next_continuation_token: if truncated { next_token } else { None },
    })
}

/// Parses an S3 XML `<Error>` response body, if present.
#[uniffi::export]
pub fn s3_parse_error(xml: String) -> Option<S3XmlError> {
    let trimmed = xml.trim();
    if trimmed.is_empty() || !trimmed.contains('<') {
        return None;
    }
    let doc = roxmltree::Document::parse(trimmed).ok()?;
    let err_node = doc
        .descendants()
        .find(|n| n.is_element() && n.tag_name().name() == "Error")?;
    let mut code = String::new();
    let mut message = String::new();
    for child in err_node.children().filter(|n| n.is_element()) {
        let val = child.text().unwrap_or("").trim();
        match child.tag_name().name() {
            "Code" => code = val.to_string(),
            "Message" => message = val.to_string(),
            _ => {}
        }
    }
    if code.is_empty() {
        return None;
    }
    Some(S3XmlError { code, message })
}

// ---------------------------------------------------------------------------
// Internals: Endpoint parsing, region inference, SigV4 signing, HMAC-SHA256
// ---------------------------------------------------------------------------

fn validate_credentials(config: &S3Config) -> Result<(&str, &str)> {
    let ak = config.access_key_id.trim();
    let sk = config.secret_access_key.trim();
    if ak.is_empty() || sk.is_empty() {
        return Err(CoreError::Invalid {
            detail: "S3 AccessKey ID and AccessKey Secret are required".to_string(),
        });
    }
    Ok((ak, sk))
}

fn validate_object_name(name: &str) -> Result<()> {
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
    {
        return Err(CoreError::Invalid {
            detail: format!("invalid S3 object name: {name}"),
        });
    }
    Ok(())
}

fn normalize_payload_hash(raw: &str) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(EMPTY_PAYLOAD_SHA256.to_string());
    }
    if trimmed == "UNSIGNED-PAYLOAD" {
        return Ok(trimmed.to_string());
    }
    if trimmed.len() == 64 && trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Ok(trimmed.to_ascii_lowercase());
    }
    Err(CoreError::Invalid {
        detail: "payload SHA-256 must be a 64-char hex digest or UNSIGNED-PAYLOAD".to_string(),
    })
}

fn normalize_prefix_segments(prefix: &str) -> Vec<String> {
    prefix
        .split('/')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

fn normalize_user_agent(raw: &str) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(DEFAULT_S3_USER_AGENT.to_string());
    }
    if trimmed.len() > 256 || !trimmed.bytes().all(|b| (0x20..=0x7E).contains(&b)) {
        return Err(CoreError::Invalid {
            detail: "S3 User-Agent must be printable ASCII (max 256 chars)".to_string(),
        });
    }
    Ok(trimmed.to_string())
}

fn parse_endpoint(config: &S3Config) -> Result<ParsedEndpoint> {
    let raw_endpoint = config.endpoint.trim();
    let (scheme, rest) = if let Some(r) = strip_prefix_ascii_ci(raw_endpoint, "https://") {
        ("https".to_string(), r)
    } else if let Some(r) = strip_prefix_ascii_ci(raw_endpoint, "http://") {
        ("http".to_string(), r)
    } else {
        return Err(CoreError::Invalid {
            detail: "S3 endpoint must start with https:// or http://".to_string(),
        });
    };

    if rest.contains('?') || rest.contains('#') {
        return Err(CoreError::Invalid {
            detail: "S3 endpoint must not contain query or fragment".to_string(),
        });
    }

    let (authority, path_raw) = match rest.find('/') {
        Some(idx) => (&rest[..idx], &rest[idx + 1..]),
        None => (rest, ""),
    };
    if authority.is_empty() || authority.contains('@') {
        return Err(CoreError::Invalid {
            detail: "invalid S3 endpoint host".to_string(),
        });
    }

    let (host_raw, port_raw) = parse_authority(authority)?;
    let host_lower = host_raw.to_ascii_lowercase();
    if host_lower.is_empty()
        || host_lower
            .bytes()
            .any(|b| b.is_ascii_whitespace() || b.is_ascii_control())
    {
        return Err(CoreError::Invalid {
            detail: "invalid S3 endpoint host".to_string(),
        });
    }

    let default_port = if scheme == "https" { 443 } else { 80 };
    let port = port_raw.filter(|&p| p != default_port);

    let bucket = config.bucket.trim().to_string();
    if bucket.is_empty()
        || bucket.contains('/')
        || bucket.contains('\\')
        || bucket.contains('?')
        || bucket.contains('#')
        || bucket
            .bytes()
            .any(|b| b.is_ascii_whitespace() || b.is_ascii_control())
    {
        return Err(CoreError::Invalid {
            detail: "invalid S3 bucket name".to_string(),
        });
    }

    let mut base_path: Vec<String> = path_raw
        .split('/')
        .filter(|s| !s.is_empty())
        .map(percent_decode_lossy)
        .collect();

    // If the user pasted a bucket-qualified virtual-hosted endpoint (e.g.
    // `https://my-bucket.oss-cn-hangzhou.aliyuncs.com`), avoid doubling the bucket label.
    let bucket_lower = bucket.to_ascii_lowercase();
    let bucket_prefix = format!("{bucket_lower}.");
    let mut base_host = host_lower;
    let mut endpoint_had_bucket_host = false;
    if let Some(after) = base_host.strip_prefix(&bucket_prefix)
        && after.matches('.').count() >= 2
    {
        base_host = after.to_string();
        endpoint_had_bucket_host = true;
    } else if base_path.len() == 1 && base_path[0] == bucket {
        // Also tolerate `https://<endpoint>/<bucket>` pasted as the endpoint.
        base_path.clear();
    }

    let virtual_hosted = match config.addressing {
        S3Addressing::Path => false,
        S3Addressing::VirtualHosted => true,
        S3Addressing::Auto => {
            if endpoint_had_bucket_host {
                true
            } else if is_ip_or_local_host(&base_host)
                || port.is_some()
                || !base_path.is_empty()
                || (scheme == "https" && bucket.contains('.'))
            {
                false
            } else {
                prefers_virtual_hosted(&base_host)
            }
        }
    };

    let explicit_region = config.region.trim();
    let region = if explicit_region.is_empty() {
        infer_region(&base_host)
    } else {
        explicit_region.to_string()
    };

    let prefix = normalize_prefix_segments(&config.prefix);
    let user_agent = normalize_user_agent(&config.user_agent)?;

    Ok(ParsedEndpoint {
        scheme,
        base_host,
        port,
        base_path,
        bucket,
        region,
        prefix,
        virtual_hosted,
        user_agent,
    })
}

fn parse_authority(authority: &str) -> Result<(&str, Option<u16>)> {
    if authority.starts_with('[') {
        let close = authority.find(']').ok_or_else(|| CoreError::Invalid {
            detail: "unclosed IPv6 host in S3 endpoint".to_string(),
        })?;
        let host = &authority[..=close];
        let rest = &authority[close + 1..];
        if rest.is_empty() {
            return Ok((host, None));
        }
        let port_str = rest.strip_prefix(':').ok_or_else(|| CoreError::Invalid {
            detail: "invalid port in S3 endpoint".to_string(),
        })?;
        let port = parse_port(port_str)?;
        return Ok((host, Some(port)));
    }
    if let Some(colon) = authority.rfind(':') {
        let host = &authority[..colon];
        let port_str = &authority[colon + 1..];
        let port = parse_port(port_str)?;
        return Ok((host, Some(port)));
    }
    Ok((authority, None))
}

fn parse_port(s: &str) -> Result<u16> {
    let port: u16 = s.parse().map_err(|_| CoreError::Invalid {
        detail: format!("invalid port in S3 endpoint: {s}"),
    })?;
    if port == 0 {
        return Err(CoreError::Invalid {
            detail: "S3 endpoint port cannot be 0".to_string(),
        });
    }
    Ok(port)
}

fn is_ip_or_local_host(host: &str) -> bool {
    if host.starts_with('[') || host == "localhost" || !host.contains('.') {
        return true;
    }
    let parts: Vec<&str> = host.split('.').collect();
    parts.len() == 4 && parts.iter().all(|p| p.parse::<u8>().is_ok())
}

fn prefers_virtual_hosted(host: &str) -> bool {
    const SUFFIXES: &[&str] = &[
        ".aliyuncs.com",
        ".myqcloud.com",
        ".myhuaweicloud.com",
        ".volces.com",
        ".baidubce.com",
        ".amazonaws.com",
        ".amazonaws.com.cn",
        ".digitaloceanspaces.com",
    ];
    SUFFIXES.iter().any(|s| host.ends_with(s))
}

/// Infers the SigV4 signing region from well-known S3 provider endpoints.
pub fn infer_region(host: &str) -> String {
    let h = host.to_ascii_lowercase();

    // Cloudflare R2: `<account>.r2.cloudflarestorage.com` or `<account>.eu.r2.cloudflarestorage.com`
    if h.ends_with(".r2.cloudflarestorage.com") {
        return "auto".to_string();
    }

    // Aliyun OSS: `oss-cn-hangzhou.aliyuncs.com` or `oss-cn-hangzhou-internal.aliyuncs.com`
    if let Some(prefix) = h.strip_suffix(".aliyuncs.com") {
        let label = prefix.rsplit('.').next().unwrap_or("");
        if let Some(rest) = label.strip_prefix("oss-") {
            let region = rest
                .strip_suffix("-internal")
                .or_else(|| rest.strip_suffix("-accelerate"))
                .unwrap_or(rest);
            if !region.is_empty() {
                return region.to_string();
            }
        }
    }

    // Tencent COS: `cos.ap-guangzhou.myqcloud.com`
    if let Some(prefix) = h.strip_suffix(".myqcloud.com") {
        let labels: Vec<&str> = prefix.split('.').collect();
        if labels.len() >= 2 && labels[labels.len() - 2] == "cos" {
            let region = labels[labels.len() - 1];
            if !region.is_empty() && region != "accelerate" {
                return region.to_string();
            }
        }
    }

    // Huawei OBS: `obs.cn-north-4.myhuaweicloud.com`
    if let Some(prefix) = h.strip_suffix(".myhuaweicloud.com") {
        let labels: Vec<&str> = prefix.split('.').collect();
        if labels.len() >= 2 && labels[labels.len() - 2] == "obs" {
            let region = labels[labels.len() - 1];
            if !region.is_empty() {
                return region.to_string();
            }
        }
    }

    // Volcengine TOS: `tos-s3-cn-beijing.volces.com` or `tos-cn-beijing.volces.com`
    if let Some(prefix) = h.strip_suffix(".volces.com") {
        let label = prefix.rsplit('.').next().unwrap_or("");
        if let Some(region) = label
            .strip_prefix("tos-s3-")
            .or_else(|| label.strip_prefix("tos-"))
            && !region.is_empty()
        {
            return region.to_string();
        }
    }

    // Qiniu Kodo S3: `s3-cn-east-1.qiniucs.com` or `s3.cn-east-1.qiniucs.com`
    if let Some(prefix) = h.strip_suffix(".qiniucs.com") {
        let labels: Vec<&str> = prefix.split('.').collect();
        if labels.len() >= 2 && labels[labels.len() - 2] == "s3" {
            return labels[labels.len() - 1].to_string();
        }
        if let Some(last) = labels.last()
            && let Some(region) = last.strip_prefix("s3-")
            && !region.is_empty()
        {
            return region.to_string();
        }
    }

    // Backblaze B2: `s3.us-west-004.backblazeb2.com`
    if let Some(prefix) = h.strip_suffix(".backblazeb2.com") {
        let labels: Vec<&str> = prefix.split('.').collect();
        if labels.len() >= 2 && labels[labels.len() - 2] == "s3" {
            return labels[labels.len() - 1].to_string();
        }
    }

    // AWS S3: `s3.<region>.amazonaws.com(.cn)`, `s3.dualstack.<region>.amazonaws.com`, `s3-<region>.amazonaws.com`
    if let Some(prefix) = h
        .strip_suffix(".amazonaws.com.cn")
        .or_else(|| h.strip_suffix(".amazonaws.com"))
    {
        let labels: Vec<&str> = prefix.split('.').collect();
        if let Some(last) = labels.last() {
            if *last == "s3" {
                return "us-east-1".to_string();
            }
            if let Some(region) = last.strip_prefix("s3-")
                && !region.is_empty()
            {
                return region.to_string();
            }
            if labels.len() >= 2
                && (labels[labels.len() - 2] == "s3"
                    || (labels.len() >= 3
                        && labels[labels.len() - 3] == "s3"
                        && labels[labels.len() - 2] == "dualstack"))
            {
                return (*last).to_string();
            }
        }
    }

    // DigitalOcean Spaces: `nyc3.digitaloceanspaces.com`
    if let Some(prefix) = h.strip_suffix(".digitaloceanspaces.com") {
        let label = prefix.rsplit('.').next().unwrap_or("");
        if !label.is_empty() {
            return label.to_string();
        }
    }

    "us-east-1".to_string()
}

#[allow(clippy::too_many_arguments)]
fn sign_request(
    parsed: &ParsedEndpoint,
    access_key_id: &str,
    secret_access_key: &str,
    method: &str,
    canonical_uri: &str,
    query: &[(&str, String)],
    payload_hash: &str,
    timestamp_unix_secs: i64,
) -> Result<S3SignedRequest> {
    let ts = if timestamp_unix_secs > 0 {
        timestamp_unix_secs
    } else {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|e| CoreError::Invalid {
                detail: format!("system clock before Unix epoch: {e}"),
            })?
            .as_secs() as i64
    };
    let (date_stamp, amz_date) = format_amz_timestamps(ts);

    let mut encoded_query: Vec<(String, String)> = query
        .iter()
        .map(|(k, v)| (uri_encode(k, true), uri_encode(v, true)))
        .collect();
    encoded_query.sort();
    let canonical_query: String = encoded_query
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("&");

    let canonical_host = parsed.canonical_host();
    let canonical_headers = format!(
        "host:{canonical_host}\nx-amz-content-sha256:{payload_hash}\nx-amz-date:{amz_date}\n"
    );
    let signed_headers = "host;x-amz-content-sha256;x-amz-date";

    let canonical_request = format!(
        "{method}\n{canonical_uri}\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
    );
    let hashed_canonical_request = sha256_hex_slice(canonical_request.as_bytes());

    let credential_scope = format!("{date_stamp}/{}/s3/aws4_request", parsed.region);
    let string_to_sign =
        format!("AWS4-HMAC-SHA256\n{amz_date}\n{credential_scope}\n{hashed_canonical_request}");

    let signing_key = derive_signing_key(secret_access_key, &date_stamp, &parsed.region, "s3");
    let signature = hex_lower(&hmac_sha256(&signing_key, string_to_sign.as_bytes()));

    let authorization = format!(
        "AWS4-HMAC-SHA256 Credential={access_key_id}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}"
    );

    let url = if canonical_query.is_empty() {
        format!("{}://{canonical_host}{canonical_uri}", parsed.scheme)
    } else {
        format!(
            "{}://{canonical_host}{canonical_uri}?{canonical_query}",
            parsed.scheme
        )
    };

    Ok(S3SignedRequest {
        method: method.to_string(),
        url,
        headers: vec![
            S3Header {
                name: "x-amz-date".to_string(),
                value: amz_date,
            },
            S3Header {
                name: "x-amz-content-sha256".to_string(),
                value: payload_hash.to_string(),
            },
            S3Header {
                name: "Authorization".to_string(),
                value: authorization,
            },
            S3Header {
                name: "User-Agent".to_string(),
                value: parsed.user_agent.clone(),
            },
        ],
    })
}

fn derive_signing_key(secret: &str, date_stamp: &str, region: &str, service: &str) -> [u8; 32] {
    let mut k_secret = Vec::with_capacity(4 + secret.len());
    k_secret.extend_from_slice(b"AWS4");
    k_secret.extend_from_slice(secret.as_bytes());
    let k_date = hmac_sha256(&k_secret, date_stamp.as_bytes());
    let k_region = hmac_sha256(&k_date, region.as_bytes());
    let k_service = hmac_sha256(&k_region, service.as_bytes());
    hmac_sha256(&k_service, b"aws4_request")
}

/// RFC 2104 HMAC-SHA256 over `sha2::Sha256`.
pub(crate) fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut key_block = [0u8; 64];
    if key.len() > 64 {
        let digest = Sha256::digest(key);
        key_block[..32].copy_from_slice(&digest);
    } else {
        key_block[..key.len()].copy_from_slice(key);
    }

    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= key_block[i];
        opad[i] ^= key_block[i];
    }

    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(msg);
    let inner_digest = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_digest);
    let out = outer.finalize();
    let mut arr = [0u8; 32];
    arr.copy_from_slice(&out);
    arr
}

pub(crate) fn sha256_hex_slice(data: &[u8]) -> String {
    hex_lower(&Sha256::digest(data))
}

pub(crate) fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

/// RFC 3986 URI encoding required by AWS SigV4 (unreserved: `A-Z a-z 0-9 - _ . ~`).
pub(crate) fn uri_encode(input: &str, encode_slash: bool) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(input.len());
    for b in input.bytes() {
        let unreserved = b.is_ascii_alphanumeric()
            || matches!(b, b'-' | b'_' | b'.' | b'~')
            || (!encode_slash && b == b'/');
        if unreserved {
            out.push(b as char);
        } else {
            out.push('%');
            out.push(HEX[(b >> 4) as usize] as char);
            out.push(HEX[(b & 0x0f) as usize] as char);
        }
    }
    out
}

fn percent_decode_lossy(input: &str) -> String {
    percent_encoding::percent_decode_str(input)
        .decode_utf8_lossy()
        .into_owned()
}

fn strip_prefix_ascii_ci<'a>(s: &'a str, prefix: &str) -> Option<&'a str> {
    s.get(..prefix.len())
        .filter(|head| head.eq_ignore_ascii_case(prefix))
        .map(|_| &s[prefix.len()..])
}

/// Converts a Unix UTC timestamp into `YYYY-MM-DD` (used by Tencent Cloud TC3 signing).
pub(crate) fn format_utc_date_ymd(unix_secs: i64) -> String {
    let (ymd, _) = format_amz_timestamps(unix_secs);
    format!("{}-{}-{}", &ymd[0..4], &ymd[4..6], &ymd[6..8])
}

/// Converts a Unix UTC timestamp into `(YYYYMMDD, YYYYMMDDTHHMMSSZ)`.
fn format_amz_timestamps(unix_secs: i64) -> (String, String) {
    let days = unix_secs.div_euclid(86_400);
    let secs_of_day = unix_secs.rem_euclid(86_400) as u32;
    let hh = secs_of_day / 3600;
    let mm = (secs_of_day % 3600) / 60;
    let ss = secs_of_day % 60;

    // Howard Hinnant's civil-from-days algorithm (proleptic Gregorian calendar).
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };

    let date_stamp = format!("{y:04}{m:02}{d:02}");
    let amz_date = format!("{date_stamp}T{hh:02}{mm:02}{ss:02}Z");
    (date_stamp, amz_date)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_config(endpoint: &str, bucket: &str) -> S3Config {
        S3Config {
            endpoint: endpoint.to_string(),
            bucket: bucket.to_string(),
            access_key_id: "AKIAIOSFODNN7EXAMPLE".to_string(),
            secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".to_string(),
            region: String::new(),
            prefix: "语阅".to_string(),
            addressing: S3Addressing::Auto,
            user_agent: String::new(),
        }
    }

    #[test]
    fn hmac_sha256_matches_rfc4231_vectors() {
        // RFC 4231 Test Case 2 ("Jefe" / "what do ya want for nothing?")
        assert_eq!(
            hex_lower(&hmac_sha256(b"Jefe", b"what do ya want for nothing?")),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
        // RFC 4231 Test Case 6 (key longer than 64-byte block size)
        let long_key = [0xaau8; 131];
        assert_eq!(
            hex_lower(&hmac_sha256(
                &long_key,
                b"Test Using Larger Than Block-Size Key - Hash Key First"
            )),
            "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
        );
    }

    #[test]
    fn timestamps_handle_leap_days_and_aws_reference_date() {
        assert_eq!(
            format_amz_timestamps(1_369_353_600),
            ("20130524".into(), "20130524T000000Z".into())
        );
        assert_eq!(
            format_amz_timestamps(951_782_400), // 2000-02-29T00:00:00Z
            ("20000229".into(), "20000229T000000Z".into())
        );
        assert_eq!(
            format_amz_timestamps(0),
            ("19700101".into(), "19700101T000000Z".into())
        );
    }

    #[test]
    fn sigv4_matches_aws_official_s3_vectors() {
        // AWS S3 SigV4 official documentation signing key for 20130524 / us-east-1 / s3.
        let key = derive_signing_key(
            "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "20130524",
            "us-east-1",
            "s3",
        );
        assert_eq!(
            hex_lower(&key),
            "dbb893acc010964918f1fd433add87c70e8b0db6be30c1fbeafefa5ec6ba8378"
        );

        // AWS S3 SigV4 official Example 3: GET Bucket (List Objects) `?max-keys=2&prefix=J`.
        let cfg = S3Config {
            endpoint: "https://s3.amazonaws.com".into(),
            bucket: "examplebucket".into(),
            access_key_id: "AKIAIOSFODNN7EXAMPLE".into(),
            secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".into(),
            region: "us-east-1".into(),
            prefix: String::new(),
            addressing: S3Addressing::VirtualHosted,
            user_agent: String::new(),
        };
        let parsed = parse_endpoint(&cfg).unwrap();
        let ex3 = sign_request(
            &parsed,
            &cfg.access_key_id,
            &cfg.secret_access_key,
            "GET",
            "/",
            &[("max-keys", "2".into()), ("prefix", "J".into())],
            EMPTY_PAYLOAD_SHA256,
            1_369_353_600,
        )
        .unwrap();
        let ex3_auth = ex3
            .headers
            .iter()
            .find(|h| h.name == "Authorization")
            .unwrap()
            .value
            .as_str();
        assert_eq!(
            ex3_auth,
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"
        );

        // Public UniFFI entry point `s3_sign_object` for GET /test.txt.
        let signed = s3_sign_object(
            cfg,
            "GET".into(),
            "test.txt".into(),
            String::new(),
            1_369_353_600,
        )
        .unwrap();
        assert_eq!(signed.url, "https://examplebucket.s3.amazonaws.com/test.txt");
        let auth = signed
            .headers
            .iter()
            .find(|h| h.name == "Authorization")
            .unwrap()
            .value
            .as_str();
        assert_eq!(
            auth,
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=df548e2ce037944d03f3e68682813b093763996d597cf890ca3d9037fd231eb4"
        );
    }

    #[test]
    fn rejects_invalid_s3_inputs() {
        let mut cfg = sample_config("oss-cn-hangzhou.aliyuncs.com", "bucket");
        assert!(s3_resolve_endpoint(cfg.clone()).is_err());

        cfg.endpoint = "https://oss-cn-hangzhou.aliyuncs.com".into();
        cfg.bucket = "bad/bucket".into();
        assert!(s3_resolve_endpoint(cfg.clone()).is_err());

        cfg.bucket = "ok-bucket".into();
        assert!(s3_sign_object(cfg.clone(), "GET".into(), "../escape".into(), String::new(), 1).is_err());
        assert!(s3_sign_object(cfg.clone(), "POST".into(), "a.json".into(), String::new(), 1).is_err());

        cfg.secret_access_key.clear();
        assert!(s3_sign_list(cfg, None, None, 1).is_err());
    }

    #[test]
    fn applies_default_and_custom_user_agent_without_altering_sigv4() {
        let base = sample_config("https://abc123.r2.cloudflarestorage.com", "yuyue-sync");
        let resolved_default = s3_resolve_endpoint(base.clone()).unwrap();
        assert_eq!(resolved_default.user_agent, DEFAULT_S3_USER_AGENT);

        let list_default = s3_sign_list(base.clone(), None, Some(10), 1_700_000_000).unwrap();
        let ua_default = list_default
            .headers
            .iter()
            .find(|h| h.name == "User-Agent")
            .unwrap()
            .value
            .as_str();
        assert_eq!(ua_default, DEFAULT_S3_USER_AGENT);

        let mut custom = base.clone();
        custom.user_agent = "  S3Drive/1.0  ".into();
        let resolved_custom = s3_resolve_endpoint(custom.clone()).unwrap();
        assert_eq!(resolved_custom.user_agent, "S3Drive/1.0");

        let list_custom = s3_sign_list(custom.clone(), None, Some(10), 1_700_000_000).unwrap();
        let ua_custom = list_custom
            .headers
            .iter()
            .find(|h| h.name == "User-Agent")
            .unwrap()
            .value
            .as_str();
        assert_eq!(ua_custom, "S3Drive/1.0");

        // User-Agent is intentionally unsigned so SigV4 Authorization stays identical.
        let auth_default = list_default
            .headers
            .iter()
            .find(|h| h.name == "Authorization")
            .unwrap()
            .value
            .as_str();
        let auth_custom = list_custom
            .headers
            .iter()
            .find(|h| h.name == "Authorization")
            .unwrap()
            .value
            .as_str();
        assert_eq!(auth_default, auth_custom);

        let obj_custom = s3_sign_object(custom.clone(), "GET".into(), "a.json".into(), String::new(), 1_700_000_000).unwrap();
        assert_eq!(
            obj_custom.headers.iter().find(|h| h.name == "User-Agent").unwrap().value,
            "S3Drive/1.0"
        );

        // Reject CR/LF, non-ASCII, and overly long values.
        for bad in ["S3Drive/1.0\r\nX-Evil: 1", "语阅/1.0", &"a".repeat(257)] {
            let mut bad_cfg = base.clone();
            bad_cfg.user_agent = bad.into();
            assert!(s3_resolve_endpoint(bad_cfg.clone()).is_err());
            assert!(s3_sign_list(bad_cfg, None, None, 1_700_000_000).is_err());
        }
    }

    #[test]
    fn resolves_major_s3_providers_region_and_addressing() {
        let r2 = s3_resolve_endpoint(sample_config(
            "https://abc123.r2.cloudflarestorage.com/",
            "yuyue-sync",
        ))
        .unwrap();
        assert_eq!(r2.region, "auto");
        assert!(!r2.virtual_hosted);
        assert_eq!(r2.host, "abc123.r2.cloudflarestorage.com");

        let oss = s3_resolve_endpoint(sample_config(
            "https://oss-cn-hangzhou.aliyuncs.com",
            "my-books",
        ))
        .unwrap();
        assert_eq!(oss.region, "cn-hangzhou");
        assert!(oss.virtual_hosted);
        assert_eq!(oss.host, "my-books.oss-cn-hangzhou.aliyuncs.com");

        // User accidentally pasted bucket-qualified OSS endpoint: must not double the bucket.
        let oss_dup = s3_resolve_endpoint(sample_config(
            "https://my-books.oss-cn-hangzhou.aliyuncs.com",
            "my-books",
        ))
        .unwrap();
        assert_eq!(oss_dup.region, "cn-hangzhou");
        assert!(oss_dup.virtual_hosted);
        assert_eq!(oss_dup.host, "my-books.oss-cn-hangzhou.aliyuncs.com");

        let cos = s3_resolve_endpoint(sample_config(
            "https://cos.ap-guangzhou.myqcloud.com",
            "yuyue-1250000000",
        ))
        .unwrap();
        assert_eq!(cos.region, "ap-guangzhou");
        assert!(cos.virtual_hosted);

        let b2 = s3_resolve_endpoint(sample_config(
            "https://s3.us-west-004.backblazeb2.com",
            "yuyue-b2",
        ))
        .unwrap();
        assert_eq!(b2.region, "us-west-004");
        assert!(!b2.virtual_hosted);

        let minio = s3_resolve_endpoint(sample_config("http://192.168.1.10:9000", "yuyue")).unwrap();
        assert_eq!(minio.region, "us-east-1");
        assert!(!minio.virtual_hosted);
        assert_eq!(minio.host, "192.168.1.10:9000");

        let aws = s3_resolve_endpoint(sample_config(
            "https://s3.ap-northeast-1.amazonaws.com",
            "yuyue-tokyo",
        ))
        .unwrap();
        assert_eq!(aws.region, "ap-northeast-1");
        assert!(aws.virtual_hosted);
        assert_eq!(aws.host, "yuyue-tokyo.s3.ap-northeast-1.amazonaws.com");
    }

    #[test]
    fn signs_utf8_prefix_and_list_pagination_query() {
        let cfg = sample_config("https://abc123.r2.cloudflarestorage.com", "yuyue-sync");
        let signed = s3_sign_list(cfg, Some("tok+en/1=".into()), Some(100), 1_700_000_000).unwrap();
        assert_eq!(
            signed.url,
            "https://abc123.r2.cloudflarestorage.com/yuyue-sync?continuation-token=tok%2Ben%2F1%3D&delimiter=%2F&list-type=2&max-keys=100&prefix=%E8%AF%AD%E9%98%85%2F"
        );
    }

    #[test]
    fn parses_list_objects_v2_with_prefix_and_pagination() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <Name>yuyue-sync</Name>
  <Prefix>语阅/</Prefix>
  <IsTruncated>true</IsTruncated>
  <NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
  <Contents>
    <Key>语阅/</Key>
    <LastModified>2026-12-01T00:00:00.000Z</LastModified>
    <ETag>"d41d8cd98f00b204e9800998ecf8427e"</ETag>
    <Size>0</Size>
  </Contents>
  <Contents>
    <Key>语阅/dev1.yuyue-sync.json</Key>
    <LastModified>2026-12-01T01:02:03.000Z</LastModified>
    <ETag>&quot;abc123&quot;</ETag>
    <Size>456</Size>
  </Contents>
  <Contents>
    <Key>语阅/sub/nested.txt</Key>
    <LastModified>2026-12-01T01:02:03.000Z</LastModified>
    <ETag>"ignored"</ETag>
    <Size>10</Size>
  </Contents>
</ListBucketResult>"#;

        let page = s3_parse_list(xml.into(), "/语阅/".into()).unwrap();
        assert_eq!(
            page.next_continuation_token.as_deref(),
            Some("1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=")
        );
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].name, "dev1.yuyue-sync.json");
        assert_eq!(page.items[0].tag, "abc123|2026-12-01T01:02:03.000Z|456");
    }

    #[test]
    fn parses_s3_error_xml() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<Error>
  <Code>SignatureDoesNotMatch</Code>
  <Message>The request signature we calculated does not match the signature you provided.</Message>
</Error>"#;
        let err = s3_parse_error(xml.into()).unwrap();
        assert_eq!(err.code, "SignatureDoesNotMatch");
        assert!(err.message.contains("does not match"));
        assert!(s3_parse_error("plain text 502".into()).is_none());
    }

    #[test]
    fn hashes_local_file_streaming() {
        let dir = std::env::temp_dir().join(format!("yuyue-s3-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("sample.bin");
        let payload = b"hello yuyue s3 sync";
        std::fs::write(&file, payload).unwrap();
        let got = s3_sha256_file_hex(file.to_string_lossy().into_owned()).unwrap();
        assert_eq!(got, s3_sha256_hex(payload.to_vec()));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn strip_prefix_ascii_ci_handles_multibyte_utf8() {
        assert_eq!(strip_prefix_ascii_ci("HTTPS://example.com", "https://"), Some("example.com"));
        assert_eq!(strip_prefix_ascii_ci("/書籍同步/bucket", "https://"), None);
        assert_eq!(strip_prefix_ascii_ci("語閱同步", "http://"), None);
    }
}
