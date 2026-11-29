use anyhow::{Context, Result};
use flate2::read::ZlibDecoder;
use flate2::write::ZlibEncoder;
use flate2::Compression;
use std::io::{Read, Write};

const MAGIC_HEADER: &[u8; 4] = b"RQZ1";

/// Compress UTF-8 string into cold-storage blob (`RQZ1` + zlib stream).
/// Typically reduces HTML/Markdown/SRT size by 75%~82%.
pub fn compress_text(input: &str) -> Result<Vec<u8>> {
    if input.is_empty() {
        return Ok(Vec::new());
    }
    let mut out = Vec::with_capacity(4 + input.len() / 3);
    out.extend_from_slice(MAGIC_HEADER);
    let mut encoder = ZlibEncoder::new(out, Compression::default());
    encoder
        .write_all(input.as_bytes())
        .context("zlib compress write failed")?;
    encoder.finish().context("zlib compress finish failed")
}

/// Decompress cold-storage blob back to UTF-8 string.
/// Transparently supports legacy uncompressed UTF-8 blobs if header is absent.
pub fn decompress_text(blob: &[u8]) -> Result<String> {
    if blob.is_empty() {
        return Ok(String::new());
    }
    if blob.len() >= 4 && &blob[..4] == MAGIC_HEADER {
        let mut decoder = ZlibDecoder::new(&blob[4..]);
        let mut s = String::new();
        decoder
            .read_to_string(&mut s)
            .context("zlib decompress failed")?;
        Ok(s)
    } else {
        Ok(String::from_utf8_lossy(blob).into_owned())
    }
}

/// Normalize highlight text into a canonical fingerprint for O(1) deduplication
/// across Readwise V3 ULID highlights and Readwise V2 integer highlights.
pub fn text_fingerprint(text: &str) -> String {
    use sha2::{Digest, Sha256};
    let normalized: String = text
        .chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(|c| c.to_lowercase())
        .collect();
    let basis = if normalized.is_empty() {
        text.trim().to_string()
    } else {
        normalized
    };
    let mut hasher = Sha256::new();
    hasher.update(basis.as_bytes());
    hex::encode(&hasher.finalize()[..16])
}
