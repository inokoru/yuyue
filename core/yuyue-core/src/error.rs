#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("file error: {detail}")]
    Io { detail: String },
    #[error("database error: {detail}")]
    Db { detail: String },
    #[error("this file type isn't supported")]
    Unsupported,
    #[error("the book couldn't be read: {detail}")]
    BadBook { detail: String },
    #[error("the book is DRM-protected")]
    Protected,
    #[error("not found: {what}")]
    NotFound { what: String },
    #[error("invalid input: {detail}")]
    Invalid { detail: String },
    /// The file has no bytes, or no text after decoding.
    #[error("the file is empty")]
    Empty,
    /// An entry or the whole book exceeds the reader's size limit.
    #[error("the book is too large")]
    TooLarge,
    #[error("the archive is password-protected")]
    PasswordProtected,
    #[error("permission denied")]
    PermissionDenied,
    #[error("no space left on device")]
    OutOfSpace,
}

impl CoreError {
    pub fn bad_book(message: impl Into<String>) -> Self {
        CoreError::BadBook { detail: message.into() }
    }

    pub fn not_found(what: impl Into<String>) -> Self {
        CoreError::NotFound { what: what.into() }
    }
}

impl From<std::io::Error> for CoreError {
    fn from(e: std::io::Error) -> Self {
        match e.kind() {
            std::io::ErrorKind::StorageFull => CoreError::OutOfSpace,
            std::io::ErrorKind::PermissionDenied => CoreError::PermissionDenied,
            _ => CoreError::Io { detail: e.to_string() },
        }
    }
}

impl From<rusqlite::Error> for CoreError {
    fn from(e: rusqlite::Error) -> Self {
        CoreError::Db { detail: e.to_string() }
    }
}

impl From<serde_json::Error> for CoreError {
    fn from(e: serde_json::Error) -> Self {
        CoreError::Invalid { detail: e.to_string() }
    }
}

impl From<zip::result::ZipError> for CoreError {
    fn from(e: zip::result::ZipError) -> Self {
        match e {
            zip::result::ZipError::InvalidPassword => CoreError::PasswordProtected,
            zip::result::ZipError::UnsupportedArchive(zip::result::ZipError::PASSWORD_REQUIRED) => {
                CoreError::PasswordProtected
            }
            zip::result::ZipError::Io(err) => CoreError::from(err),
            other => CoreError::BadBook { detail: other.to_string() },
        }
    }
}

pub type Result<T> = std::result::Result<T, CoreError>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn io_kind_selects_the_variant() {
        let full = std::io::Error::from_raw_os_error(28);
        assert!(matches!(CoreError::from(full), CoreError::OutOfSpace));
        let denied = std::io::Error::from_raw_os_error(13);
        assert!(matches!(CoreError::from(denied), CoreError::PermissionDenied));
        let missing = std::io::Error::from_raw_os_error(2);
        assert!(matches!(CoreError::from(missing), CoreError::Io { .. }));
    }

    #[test]
    fn zip_password_is_a_variant_not_a_phrase() {
        use zip::result::ZipError;
        assert!(matches!(
            CoreError::from(ZipError::InvalidPassword),
            CoreError::PasswordProtected
        ));
        assert!(matches!(
            CoreError::from(ZipError::UnsupportedArchive(ZipError::PASSWORD_REQUIRED)),
            CoreError::PasswordProtected
        ));
        assert!(matches!(
            CoreError::from(ZipError::FileNotFound),
            CoreError::BadBook { .. }
        ));
    }

    #[test]
    fn a_detail_that_mentions_the_words_is_still_just_a_detail() {
        assert!(matches!(
            CoreError::bad_book("the book is too large"),
            CoreError::BadBook { .. }
        ));
    }
}
