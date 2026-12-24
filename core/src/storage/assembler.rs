use anyhow::Result;
use std::path::{Path, PathBuf};
use tokio::fs;

/// In-flight temp path; renamed to `dest` on success.
pub fn temp_path(dest: &Path) -> PathBuf {
    let name = dest
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("download");
    let parent = dest.parent().unwrap_or(Path::new("."));
    parent.join(format!(".{}.shinsoku", name))
}

/// Files a stream needs beside its temp file while it is put together.
#[derive(Debug, Clone, Copy)]
pub enum Side {
    /// Its sound, when that comes as a stream of its own.
    Audio,
    /// The finished file being written.
    Joined,
}

pub fn side_path(dest: &Path, side: Side) -> PathBuf {
    let mut name = dest.file_name().unwrap_or_default().to_os_string();
    name.push(match side {
        Side::Audio => ".audio",
        Side::Joined => ".joined",
    });
    temp_path(&dest.with_file_name(name))
}

/// Rename the temp file into place (atomic on the same volume).
pub async fn finalize(temp: &Path, dest: &Path) -> Result<()> {
    fs::rename(temp, dest).await?;
    Ok(())
}
