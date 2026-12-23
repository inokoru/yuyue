//! Model package integrity (BLAKE3 digest) and safe archive unpacking.

use crate::error::{CoreError, Result};

/// A downloaded file's BLAKE3, in hex, to check it's the one meant.
#[uniffi::export]
pub fn file_digest(path: String) -> Result<String> {
    let mut h = blake3::Hasher::new();
    h.update_reader(std::fs::File::open(&path)?)?;
    Ok(h.finalize().to_hex().to_string())
}

/// Unpacks a downloaded model (a zip) into `to`, keeping its folders. Entries that would land
/// outside `to` are refused.
#[uniffi::export]
pub fn unpack_model(zip: String, to: String) -> Result<()> {
    let file = std::fs::File::open(&zip)?;
    let mut archive = ::zip::ZipArchive::new(std::io::BufReader::new(file)).map_err(|_| CoreError::bad_book("zip"))?;
    let root = std::path::Path::new(&to);
    std::fs::create_dir_all(root)?;
    for i in 0..archive.len() {
        let mut entry = archive.by_index(i).map_err(|_| CoreError::bad_book("zip"))?;
        let Some(name) = entry.enclosed_name() else { return Err(CoreError::bad_book("zip")) };
        let path = root.join(name);
        if entry.is_dir() {
            std::fs::create_dir_all(&path)?;
            continue;
        }
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut out = std::fs::File::create(&path)?;
        std::io::copy(&mut entry, &mut out)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn file_digest_and_unpack_model_roundtrip_and_block_traversal() {
        let dir = std::env::temp_dir().join(format!("yy-model-pack-{}", getrandom::u64().unwrap()));
        std::fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("m.zip");
        {
            let f = std::fs::File::create(&zip_path).unwrap();
            let mut w = ::zip::ZipWriter::new(f);
            let opts = ::zip::write::SimpleFileOptions::default();
            w.start_file("sub/weights.bin", opts).unwrap();
            w.write_all(b"yuyue-model-pack").unwrap();
            w.finish().unwrap();
        }
        let d1 = file_digest(zip_path.to_string_lossy().into_owned()).unwrap();
        let d2 = file_digest(zip_path.to_string_lossy().into_owned()).unwrap();
        assert_eq!(d1.len(), 64);
        assert_eq!(d1, d2);

        let out_dir = dir.join("out");
        unpack_model(zip_path.to_string_lossy().into_owned(), out_dir.to_string_lossy().into_owned()).unwrap();
        assert_eq!(std::fs::read(out_dir.join("sub/weights.bin")).unwrap(), b"yuyue-model-pack");

        // Zip-slip entry must fail.
        let bad_zip = dir.join("bad.zip");
        {
            let f = std::fs::File::create(&bad_zip).unwrap();
            let mut w = ::zip::ZipWriter::new(f);
            let opts = ::zip::write::SimpleFileOptions::default();
            w.start_file("../escape.txt", opts).unwrap();
            w.write_all(b"nope").unwrap();
            w.finish().unwrap();
        }
        assert!(unpack_model(bad_zip.to_string_lossy().into_owned(), out_dir.to_string_lossy().into_owned()).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
