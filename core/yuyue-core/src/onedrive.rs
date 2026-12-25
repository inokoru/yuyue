//! OneDrive (Microsoft Graph API) sync protocol helpers.
//!
//! Pure-logic core shared by macOS, iOS, Android, and Windows: Entra ID Client ID validation,
//! OAuth 2.0 PKCE authorize URL construction (`Files.ReadWrite.AppFolder`), `special/approot`
//! item & paginated children URL building, Graph JSON response/error parsing, and 320 KiB-aligned
//! resumable upload session chunk planning. Native shells only perform the HTTP I/O & token storage.

use std::collections::BTreeMap;

use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};

use crate::error::{CoreError, Result};

/// Microsoft identity platform v2.0 authorization endpoint for personal Microsoft accounts
/// (OneDrive `Files.ReadWrite.AppFolder` / `special/approot`).
pub const ONEDRIVE_AUTHORIZE_ENDPOINT: &str =
    "https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize";

/// Microsoft identity platform v2.0 token endpoint for personal Microsoft accounts.
pub const ONEDRIVE_TOKEN_ENDPOINT: &str =
    "https://login.microsoftonline.com/consumers/oauth2/v2.0/token";

/// Microsoft Graph v1.0 base URL.
pub const ONEDRIVE_GRAPH_BASE: &str = "https://graph.microsoft.com/v1.0";

/// Delegated OAuth scopes: least-privilege app folder + refresh token + display email.
pub const ONEDRIVE_SCOPE: &str = "Files.ReadWrite.AppFolder offline_access User.Read";

/// Microsoft Graph simple `PUT .../content` maximum payload size (4 MB).
/// Larger files use `POST .../createUploadSession` + chunked upload.
pub const ONEDRIVE_SIMPLE_UPLOAD_LIMIT: u64 = 4_000_000;

/// Microsoft Graph resumable upload chunk alignment requirement (320 KiB).
pub const ONEDRIVE_CHUNK_GRANULARITY: u64 = 327_680;

/// Default upload session chunk size (10 × 320 KiB = 3,276,800 bytes).
pub const ONEDRIVE_DEFAULT_CHUNK_SIZE: u64 = ONEDRIVE_CHUNK_GRANULARITY * 10;

/// Strict RFC 3986 unreserved set (`A-Z a-z 0-9 - . _ ~`). Encodes `:`, `/`, `?`, `#`, spaces, etc.
const RFC3986_ENCODE_SET: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'.')
    .remove(b'_')
    .remove(b'~');

/// Typed classification of Microsoft Graph & OAuth token endpoint errors.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OneDriveErrorKind {
    SignedOut,
    NotFound,
    QuotaExceeded,
    RateLimited,
    AccessDenied,
    Conflict,
    Other,
}

/// Structured error parsed from Microsoft Graph or Microsoft identity OAuth responses.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OneDriveApiError {
    pub kind: OneDriveErrorKind,
    pub status: u16,
    pub code: String,
    pub message: String,
}

/// One file entry inside OneDrive's `special/approot` folder.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OneDriveListItem {
    pub name: String,
    /// Composite change tag (`hash_or_ctag_or_etag|lastModifiedDateTime|size`).
    pub tag: String,
}

/// One page returned by `GET /me/drive/special/approot/children`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OneDriveListPage {
    pub items: Vec<OneDriveListItem>,
    pub next_link: Option<String>,
}

/// One 320 KiB-aligned byte range for a Microsoft Graph resumable upload session.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OneDriveUploadRange {
    pub start: u64,
    pub end_inclusive: u64,
    pub total: u64,
    /// Exact HTTP `Content-Range` header value (`bytes <start>-<end>/<total>`).
    pub content_range: String,
}

/// Validates and canonicalizes a Microsoft Entra ID Application (client) ID UUID.
/// Returns `None` when empty, placeholder (`$(...)`), or not a valid canonical 36-char UUID.
#[uniffi::export]
pub fn onedrive_normalize_client_id(raw: String) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.len() != 36 {
        return None;
    }
    let bytes = trimmed.as_bytes();
    for (idx, &b) in bytes.iter().enumerate() {
        let is_dash = matches!(idx, 8 | 13 | 18 | 23);
        if is_dash {
            if b != b'-' {
                return None;
            }
        } else if !b.is_ascii_hexdigit() {
            return None;
        }
    }
    Some(trimmed.to_ascii_lowercase())
}

/// Builds the Microsoft identity platform v2.0 OAuth 2.0 PKCE authorize URL.
#[uniffi::export]
pub fn onedrive_authorize_url(
    client_id: String,
    redirect_uri: String,
    code_challenge: String,
    state: String,
) -> Result<String> {
    let cid = onedrive_normalize_client_id(client_id).ok_or_else(|| CoreError::Invalid {
        detail: "invalid OneDrive client_id UUID".into(),
    })?;
    let redirect = redirect_uri.trim();
    let challenge = code_challenge.trim();
    let st = state.trim();
    if redirect.is_empty() || challenge.is_empty() || st.is_empty() {
        return Err(CoreError::Invalid {
            detail: "redirect_uri, code_challenge, and state must not be empty".into(),
        });
    }
    let enc = |v: &str| utf8_percent_encode(v, RFC3986_ENCODE_SET).to_string();
    Ok(format!(
        "{ONEDRIVE_AUTHORIZE_ENDPOINT}?client_id={}&redirect_uri={}&response_type=code&scope={}&code_challenge={}&code_challenge_method=S256&state={}&prompt=select_account",
        enc(&cid),
        enc(redirect),
        enc(ONEDRIVE_SCOPE),
        enc(challenge),
        enc(st),
    ))
}

/// Returns the Graph URL to list OneDrive `special/approot` children, or the opaque `@odata.nextLink`.
#[uniffi::export]
pub fn onedrive_children_url(next_link: Option<String>) -> String {
    if let Some(next) = next_link {
        let trimmed = next.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    format!(
        "{ONEDRIVE_GRAPH_BASE}/me/drive/special/approot/children?$top=1000&$select=id,name,eTag,cTag,lastModifiedDateTime,size,file,folder"
    )
}

/// Builds a Microsoft Graph `special/approot` item URL for a flat sync file name and action suffix
/// (for example `"/content"`, `"/createUploadSession"`, or `""`).
#[uniffi::export]
pub fn onedrive_item_url(name: String, suffix: String) -> Result<String> {
    if name.trim().is_empty()
        || name.contains('/')
        || name.contains('\\')
        || name.contains("..")
        || name.chars().any(|c| c.is_control())
    {
        return Err(CoreError::Invalid {
            detail: "invalid OneDrive sync item name".into(),
        });
    }
    let trimmed_suffix = suffix.trim();
    if !trimmed_suffix.is_empty()
        && (!trimmed_suffix.starts_with('/')
            || trimmed_suffix.contains("..")
            || trimmed_suffix.contains('?')
            || trimmed_suffix.contains('#'))
    {
        return Err(CoreError::Invalid {
            detail: "invalid OneDrive item suffix".into(),
        });
    }
    let encoded_name = utf8_percent_encode(&name, RFC3986_ENCODE_SET).to_string();
    if trimmed_suffix.is_empty() {
        Ok(format!(
            "{ONEDRIVE_GRAPH_BASE}/me/drive/special/approot:/{encoded_name}"
        ))
    } else {
        Ok(format!(
            "{ONEDRIVE_GRAPH_BASE}/me/drive/special/approot:/{encoded_name}:{trimmed_suffix}"
        ))
    }
}

/// Parses a `GET /me/drive/special/approot/children` JSON payload into flat file entries and next-page link.
#[uniffi::export]
pub fn onedrive_parse_list(json: String) -> Result<OneDriveListPage> {
    let root: serde_json::Value = serde_json::from_str(&json)?;
    let arr = root
        .get("value")
        .and_then(|v| v.as_array())
        .ok_or_else(|| CoreError::Invalid {
            detail: "missing OneDrive children value array".into(),
        })?;

    let mut by_name: BTreeMap<String, (String, String)> = BTreeMap::new();
    for entry in arr {
        let Some(obj) = entry.as_object() else {
            continue;
        };
        // Skip subfolders; sync folder layout is flat.
        let has_folder = obj.get("folder").is_some_and(|v| !v.is_null());
        let has_file = obj.get("file").is_some_and(|v| !v.is_null());
        if has_folder && !has_file {
            continue;
        }
        let Some(name) = obj.get("name").and_then(|v| v.as_str()) else {
            continue;
        };
        if name.is_empty() || name.contains('/') || name.contains('\\') {
            continue;
        }

        let hashes = obj
            .get("file")
            .and_then(|f| f.get("hashes"))
            .and_then(|h| h.as_object());
        let primary = hashes
            .and_then(|h| {
                h.get("quickXorHash")
                    .or_else(|| h.get("sha256Hash"))
                    .or_else(|| h.get("sha1Hash"))
            })
            .and_then(|v| v.as_str())
            .or_else(|| obj.get("cTag").and_then(|v| v.as_str()))
            .or_else(|| obj.get("eTag").and_then(|v| v.as_str()))
            .or_else(|| obj.get("id").and_then(|v| v.as_str()))
            .unwrap_or("")
            .trim()
            .trim_matches('"')
            .to_string();

        let modified = obj
            .get("lastModifiedDateTime")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        let size = obj
            .get("size")
            .and_then(|v| v.as_u64())
            .map(|n| n.to_string())
            .unwrap_or_default();

        let tag = format!("{primary}|{modified}|{size}");
        match by_name.get(name) {
            Some((prev_mod, _)) if prev_mod.as_str() > modified.as_str() => {}
            _ => {
                by_name.insert(name.to_string(), (modified, tag));
            }
        }
    }

    let items = by_name
        .into_iter()
        .map(|(name, (_, tag))| OneDriveListItem { name, tag })
        .collect();

    let next_link = root
        .get("@odata.nextLink")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);

    Ok(OneDriveListPage { items, next_link })
}

/// Classifies a Microsoft Graph or OAuth token error strictly from HTTP status and documented JSON error codes.
#[uniffi::export]
pub fn onedrive_parse_error(status: u16, body: String) -> OneDriveApiError {
    let mut code = String::new();
    let mut message = String::new();

    if let Ok(root) = serde_json::from_str::<serde_json::Value>(&body) {
        if let Some(err_obj) = root.get("error").and_then(|v| v.as_object()) {
            // Microsoft Graph error payload: {"error": {"code": "...", "message": "..."}}
            code = err_obj
                .get("code")
                .and_then(|v| v.as_str())
                .or_else(|| {
                    err_obj
                        .get("innerError")
                        .and_then(|inner| inner.get("code"))
                        .and_then(|v| v.as_str())
                })
                .unwrap_or("")
                .trim()
                .to_string();
            message = err_obj
                .get("message")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
        } else if let Some(oauth_err) = root.get("error").and_then(|v| v.as_str()) {
            // Microsoft identity platform OAuth payload: {"error": "invalid_grant", "error_description": "..."}
            code = oauth_err.trim().to_string();
            message = root
                .get("error_description")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
        }
    }

    let kind = classify_error_kind(status, &code);
    OneDriveApiError {
        kind,
        status,
        code,
        message,
    }
}

fn classify_error_kind(status: u16, code: &str) -> OneDriveErrorKind {
    match code {
        "unauthenticated"
        | "InvalidAuthenticationToken"
        | "invalid_grant"
        | "interaction_required"
        | "consent_required"
        | "login_required" => return OneDriveErrorKind::SignedOut,
        "itemNotFound" => return OneDriveErrorKind::NotFound,
        "quotaLimitExceeded" => return OneDriveErrorKind::QuotaExceeded,
        "activityLimitReached" | "throttledRequest" => return OneDriveErrorKind::RateLimited,
        "accessDenied" | "notAllowed" => return OneDriveErrorKind::AccessDenied,
        "nameAlreadyExists" => return OneDriveErrorKind::Conflict,
        _ => {}
    }
    match status {
        401 => OneDriveErrorKind::SignedOut,
        403 => OneDriveErrorKind::AccessDenied,
        404 => OneDriveErrorKind::NotFound,
        409 => OneDriveErrorKind::Conflict,
        429 => OneDriveErrorKind::RateLimited,
        507 => OneDriveErrorKind::QuotaExceeded,
        _ => OneDriveErrorKind::Other,
    }
}

/// Plans 320 KiB-aligned byte ranges for Microsoft Graph resumable upload sessions.
/// Returns an empty list for 0-byte files (use simple `PUT .../content` instead).
#[uniffi::export]
pub fn onedrive_upload_ranges(file_size: u64, chunk_size: u64) -> Vec<OneDriveUploadRange> {
    if file_size == 0 {
        return Vec::new();
    }
    let requested = if chunk_size == 0 {
        ONEDRIVE_DEFAULT_CHUNK_SIZE
    } else {
        chunk_size
    };
    let step = (requested / ONEDRIVE_CHUNK_GRANULARITY).max(1) * ONEDRIVE_CHUNK_GRANULARITY;

    let mut out = Vec::new();
    let mut start = 0u64;
    while start < file_size {
        let end_inclusive = start.saturating_add(step).min(file_size) - 1;
        out.push(OneDriveUploadRange {
            start,
            end_inclusive,
            total: file_size,
            content_range: format!("bytes {start}-{end_inclusive}/{file_size}"),
        });
        start = end_inclusive + 1;
    }
    out
}

/// Extracts `uploadUrl` from a Microsoft Graph `createUploadSession` JSON response.
#[uniffi::export]
pub fn onedrive_parse_upload_session(json: String) -> Result<String> {
    let root: serde_json::Value = serde_json::from_str(&json)?;
    let url = root
        .get("uploadUrl")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| s.starts_with("https://") || s.starts_with("http://"))
        .ok_or_else(|| CoreError::Invalid {
            detail: "missing uploadUrl in OneDrive upload session response".into(),
        })?;
    Ok(url.to_string())
}

/// Extracts the account display email (`mail`, falling back to `userPrincipalName`) from `/v1.0/me`.
#[uniffi::export]
pub fn onedrive_parse_user_email(json: String) -> Option<String> {
    let root: serde_json::Value = serde_json::from_str(&json).ok()?;
    let pick = |key: &str| {
        root.get(key)
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
    };
    pick("mail").or_else(|| pick("userPrincipalName"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_valid_uuid_client_id_and_rejects_placeholders() {
        assert_eq!(
            onedrive_normalize_client_id("  A1B2C3D4-E5F6-4789-ABCD-0123456789EF  ".into()),
            Some("a1b2c3d4-e5f6-4789-abcd-0123456789ef".into())
        );
        assert_eq!(onedrive_normalize_client_id("".into()), None);
        assert_eq!(onedrive_normalize_client_id("$(ONEDRIVE_CLIENT_ID)".into()), None);
        assert_eq!(
            onedrive_normalize_client_id("a1b2c3d4-e5f6-4789-abcd-0123456789eg".into()),
            None
        );
        assert_eq!(
            onedrive_normalize_client_id("a1b2c3d4e5f64789abcd0123456789ef".into()),
            None
        );
    }

    #[test]
    fn builds_authorize_url_with_pkce_and_appfolder_scope() {
        let url = onedrive_authorize_url(
            "11111111-2222-3333-4444-555555555555".into(),
            "app.yuyue.onedrive://auth".into(),
            "challenge_abc-123".into(),
            "state_xyz".into(),
        )
        .unwrap();
        assert!(url.starts_with(ONEDRIVE_AUTHORIZE_ENDPOINT));
        assert!(url.contains("client_id=11111111-2222-3333-4444-555555555555"));
        assert!(url.contains("redirect_uri=app.yuyue.onedrive%3A%2F%2Fauth"));
        assert!(url.contains("scope=Files.ReadWrite.AppFolder%20offline_access%20User.Read"));
        assert!(url.contains("code_challenge=challenge_abc-123"));
        assert!(url.contains("code_challenge_method=S256"));
        assert!(url.contains("state=state_xyz"));
        assert!(url.contains("response_type=code"));
    }

    #[test]
    fn item_url_encodes_colons_utf8_and_rejects_traversal() {
        let url = onedrive_item_url("dev:1 语阅.yuyue-sync.json".into(), "/content".into()).unwrap();
        assert_eq!(
            url,
            "https://graph.microsoft.com/v1.0/me/drive/special/approot:/dev%3A1%20%E8%AF%AD%E9%98%85.yuyue-sync.json:/content"
        );
        assert!(onedrive_item_url("../escape.json".into(), "/content".into()).is_err());
        assert!(onedrive_item_url("sub/file.json".into(), "/content".into()).is_err());
        assert!(onedrive_item_url("ok.json".into(), "content".into()).is_err());
    }

    #[test]
    fn parses_children_list_skips_folders_and_tracks_next_link() {
        let json = r#"{
            "value": [
                {
                    "id": "folder-1",
                    "name": "Subfolder",
                    "folder": {"childCount": 2},
                    "lastModifiedDateTime": "2026-12-25T01:00:00Z"
                },
                {
                    "id": "file-1",
                    "name": "abc.yuyue-sync.json",
                    "eTag": "\"{etag-1},1\"",
                    "cTag": "\"c:{ctag-1},1\"",
                    "size": 1234,
                    "lastModifiedDateTime": "2026-12-25T01:05:00Z",
                    "file": {
                        "mimeType": "application/json",
                        "hashes": { "quickXorHash": "QXh123==" }
                    }
                },
                {
                    "id": "file-2",
                    "name": "book1.book.epub",
                    "eTag": "\"{etag-2},1\"",
                    "size": 987654,
                    "lastModifiedDateTime": "2026-12-25T01:06:00Z",
                    "file": { "mimeType": "application/epub+zip" }
                }
            ],
            "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/drive/special/approot/children?$skiptoken=page2"
        }"#;
        let page = onedrive_parse_list(json.into()).unwrap();
        assert_eq!(page.items.len(), 2);
        assert_eq!(page.items[0].name, "abc.yuyue-sync.json");
        assert_eq!(page.items[0].tag, "QXh123==|2026-12-25T01:05:00Z|1234");
        assert_eq!(page.items[1].name, "book1.book.epub");
        assert_eq!(page.items[1].tag, "{etag-2},1|2026-12-25T01:06:00Z|987654");
        assert_eq!(
            page.next_link.as_deref(),
            Some("https://graph.microsoft.com/v1.0/me/drive/special/approot/children?$skiptoken=page2")
        );
    }

    #[test]
    fn classifies_graph_and_oauth_errors_by_structured_codes() {
        let expired = onedrive_parse_error(
            401,
            r#"{"error":{"code":"InvalidAuthenticationToken","message":"Access token has expired."}}"#.into(),
        );
        assert_eq!(expired.kind, OneDriveErrorKind::SignedOut);
        assert_eq!(expired.code, "InvalidAuthenticationToken");

        let revoked = onedrive_parse_error(
            400,
            r#"{"error":"invalid_grant","error_description":"The refresh token has expired or been revoked."}"#.into(),
        );
        assert_eq!(revoked.kind, OneDriveErrorKind::SignedOut);
        assert_eq!(revoked.code, "invalid_grant");

        let quota = onedrive_parse_error(
            507,
            r#"{"error":{"code":"quotaLimitExceeded","message":"Not enough space"}}"#.into(),
        );
        assert_eq!(quota.kind, OneDriveErrorKind::QuotaExceeded);

        let throttled = onedrive_parse_error(
            429,
            r#"{"error":{"code":"activityLimitReached","message":"Throttled"}}"#.into(),
        );
        assert_eq!(throttled.kind, OneDriveErrorKind::RateLimited);

        let missing = onedrive_parse_error(
            404,
            r#"{"error":{"code":"itemNotFound","message":"Item does not exist"}}"#.into(),
        );
        assert_eq!(missing.kind, OneDriveErrorKind::NotFound);
    }

    #[test]
    fn plans_320kib_aligned_upload_ranges() {
        assert!(onedrive_upload_ranges(0, 0).is_empty());
        let ranges = onedrive_upload_ranges(7_000_000, 3_500_000);
        // 3_500_000 rounds down to 10 * 327_680 = 3_276_800
        assert_eq!(ranges.len(), 3);
        assert_eq!(ranges[0].start, 0);
        assert_eq!(ranges[0].end_inclusive, 3_276_799);
        assert_eq!(ranges[0].content_range, "bytes 0-3276799/7000000");
        assert_eq!(ranges[1].start, 3_276_800);
        assert_eq!(ranges[1].end_inclusive, 6_553_599);
        assert_eq!(ranges[2].start, 6_553_600);
        assert_eq!(ranges[2].end_inclusive, 6_999_999);
        assert_eq!(ranges[2].content_range, "bytes 6553600-6999999/7000000");
    }

    #[test]
    fn parses_upload_session_and_user_email() {
        let session = onedrive_parse_upload_session(
            r#"{"uploadUrl":"https://api.onedrive.com/rup/session-123","expirationDateTime":"2026-12-25T10:00:00Z"}"#.into(),
        )
        .unwrap();
        assert_eq!(session, "https://api.onedrive.com/rup/session-123");
        assert!(onedrive_parse_upload_session(r#"{"uploadUrl":"ftp://bad"}"#.into()).is_err());

        assert_eq!(
            onedrive_parse_user_email(
                r#"{"mail":"reader@outlook.com","userPrincipalName":"fallback@live.com"}"#.into()
            ),
            Some("reader@outlook.com".into())
        );
        assert_eq!(
            onedrive_parse_user_email(
                r#"{"mail":null,"userPrincipalName":"reader@outlook.com"}"#.into()
            ),
            Some("reader@outlook.com".into())
        );
    }
}
