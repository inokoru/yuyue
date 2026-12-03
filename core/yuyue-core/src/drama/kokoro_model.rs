use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

const PATCH: &[u8] = include_bytes!("../../data/kokoro-conv.patch");

pub(super) fn prepare(original: &Path, cache_dir: &Path) -> Option<PathBuf> {
    prepare_with_patch(original, cache_dir, PATCH)
        .ok()
        .flatten()
}

fn prepare_with_patch(
    original: &Path,
    cache_dir: &Path,
    patch: &[u8],
) -> io::Result<Option<PathBuf>> {
    let Some((digests, records)) = patch.split_at_checked(64) else {
        return Ok(None);
    };
    let (original_digest, accelerated_digest) = digests.split_at(32);
    let mut original = File::open(original)?;
    if digest(&mut original)? != original_digest {
        return Ok(None);
    }

    let cached = cache_dir.join("yuyue-kokoro-conv.onnx");
    if let Ok(mut file) = File::open(&cached)
        && digest(&mut file).is_ok_and(|hash| hash == accelerated_digest)
    {
        return Ok(Some(cached));
    }

    fs::create_dir_all(cache_dir)?;
    let suffix = getrandom::u64().map_err(|error| io::Error::other(error.to_string()))?;
    let staging = cache_dir.join(format!(".yuyue-kokoro-conv-{suffix}.part"));
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(&staging)?;
    let result = (|| {
        original.rewind()?;
        let mut writer = BufWriter::with_capacity(64 * 1024, &mut file);
        apply(&mut original, &mut writer, records)?;
        writer.flush()?;
        drop(writer);
        file.rewind()?;
        if digest(&mut file)? != accelerated_digest {
            return Ok(None);
        }
        drop(file);
        fs::rename(&staging, &cached)?;
        Ok(Some(cached))
    })();
    if !matches!(&result, Ok(Some(_))) {
        let _ = fs::remove_file(&staging);
    }
    result
}

fn digest(reader: &mut impl Read) -> io::Result<[u8; 32]> {
    let mut hash = Sha256::new();
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let count = reader.read(&mut buffer)?;
        if count == 0 {
            return Ok(hash.finalize().into());
        }
        hash.update(&buffer[..count]);
    }
}

fn apply(source: &mut File, output: &mut impl Write, mut records: &[u8]) -> io::Result<()> {
    let invalid = || io::Error::new(io::ErrorKind::InvalidData, "invalid Kokoro graph patch");
    let input_size = source.metadata()?.len();
    let mut position = 0;
    while !records.is_empty() {
        let (header, rest) = records.split_at_checked(12).ok_or_else(invalid)?;
        let read = |i: usize| {
            u32::from_le_bytes(header[i..i + 4].try_into().expect("fixed record header"))
        };
        let offset = u64::from(read(0));
        let next_position = offset + u64::from(read(4));
        let (replacement, rest) = rest
            .split_at_checked(read(8) as usize)
            .ok_or_else(invalid)?;
        if offset < position || next_position > input_size {
            return Err(invalid());
        }
        let unchanged = offset - position;
        if io::copy(&mut (&mut *source).take(unchanged), output)? != unchanged {
            return Err(invalid());
        }
        output.write_all(replacement)?;
        source.seek(SeekFrom::Start(next_position))?;
        position = next_position;
        records = rest;
    }
    io::copy(source, output)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_the_source_and_repairs_a_corrupt_cache() {
        let dir =
            std::env::temp_dir().join(format!("yuyue-kokoro-patch-{}", getrandom::u64().unwrap()));
        fs::create_dir_all(&dir).unwrap();
        let original = dir.join("original.onnx");
        let cache_dir = dir.join("cache");
        let source = b"header old tail";
        let expected = b"header replacement tail!";
        let mut patch = Sha256::digest(source).to_vec();
        patch.extend(Sha256::digest(expected));
        for value in [7u32, 3, 11] {
            patch.extend(value.to_le_bytes());
        }
        patch.extend(b"replacement");
        for value in [source.len() as u32, 0, 1] {
            patch.extend(value.to_le_bytes());
        }
        patch.push(b'!');

        fs::write(&original, source).unwrap();
        let cached = prepare_with_patch(&original, &cache_dir, &patch)
            .unwrap()
            .unwrap();
        assert_eq!(fs::read(&cached).unwrap(), expected);
        fs::write(&cached, b"broken cache").unwrap();
        assert_eq!(
            prepare_with_patch(&original, &cache_dir, &patch).unwrap(),
            Some(cached.clone())
        );
        assert_eq!(fs::read(&cached).unwrap(), expected);
        fs::write(&original, b"another model").unwrap();
        assert_eq!(
            prepare_with_patch(&original, &cache_dir, &patch).unwrap(),
            None
        );
        fs::remove_dir_all(&dir).unwrap();
    }
}
