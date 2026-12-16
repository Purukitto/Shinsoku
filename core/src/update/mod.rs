//! Shinsoku's own updates, from its GitHub releases.
//!
//! A release carries `update.json` (the version and each file's SHA-256) and
//! `update.json.sig`, an Ed25519 signature made with a key kept in the
//! repository's secrets. The app holds the public half ([`PUBLIC_KEY`]): a
//! manifest it doesn't sign is refused, and the version inside it has to be the
//! one offered, so an older release can't be passed off as a newer one. A file
//! is then downloaded only to a `.part` name, hashed on the way, and kept only
//! when its hash is the one the manifest gives.
//!
//! On desktop the new build is unpacked beside the app's data and started with
//! `--apply-update` once the running copy quits; [`apply`] then puts its files
//! in place of the old ones. On Android the APK goes to the system installer.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::{anyhow, bail, Context, Result};
use base64::Engine as _;
use futures::StreamExt;
use reqwest::Client;
use ring::signature::{UnparsedPublicKey, ED25519};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use tokio::io::AsyncWriteExt;

/// The public half of the key that signs releases, base64 of its 32 raw bytes.
/// Written by `tool/update-key.ps1`; empty in a build made without one, which
/// then can't update itself and links to the release page instead.
pub const PUBLIC_KEY: &str = include_str!("public_key.txt");

/// What a release says about itself, once its signature checks out.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Manifest {
    pub app: String,
    pub version: String,
    /// File name → lowercase hex SHA-256.
    pub files: BTreeMap<String, String>,
}

/// The built-in public key, when the build has one.
pub fn public_key() -> Option<Vec<u8>> {
    let b64 = PUBLIC_KEY.trim();
    if b64.is_empty() {
        return None;
    }
    base64::engine::general_purpose::STANDARD
        .decode(b64)
        .ok()
        .filter(|k| k.len() == 32)
}

/// Check `signature` over `manifest` with `key`, then read it. Refused when
/// the signature doesn't match, the manifest isn't Shinsoku's, or it names
/// another version than `expected_version`.
pub fn verify(
    manifest: &[u8],
    signature: &[u8],
    key: &[u8],
    expected_version: &str,
) -> Result<Manifest> {
    UnparsedPublicKey::new(&ED25519, key)
        .verify(manifest, signature)
        .map_err(|_| anyhow!("The update isn't signed by Shinsoku's key"))?;
    let m: Manifest =
        serde_json::from_slice(manifest).context("The update's file list is unreadable")?;
    if m.app != "Shinsoku" {
        bail!("The update is for another app");
    }
    if m.version.trim_start_matches('v') != expected_version.trim_start_matches('v') {
        bail!(
            "The update says it is {}, not {}",
            m.version,
            expected_version
        );
    }
    Ok(m)
}

/// Fetch a release's manifest and signature and check them with the built-in
/// key.
pub async fn fetch_manifest(
    client: &Client,
    manifest_url: &str,
    signature_url: &str,
    expected_version: &str,
) -> Result<Manifest> {
    let key = public_key().ok_or_else(|| anyhow!("This build can't check updates"))?;
    let get = |url: String| async move {
        let res = client.get(&url).send().await?.error_for_status()?;
        anyhow::Ok(res.bytes().await?)
    };
    let manifest = get(manifest_url.to_string()).await?;
    let signature = get(signature_url.to_string()).await?;
    verify(&manifest, &signature, &key, expected_version)
}

/// Download `url` to `dest`, hashing it on the way, and keep it only when its
/// SHA-256 is `sha256`. `progress` hears the bytes so far and the total (0
/// when the server doesn't say).
pub async fn download(
    client: &Client,
    url: &str,
    dest: &Path,
    sha256: &str,
    mut progress: impl FnMut(u64, u64),
) -> Result<()> {
    if let Some(dir) = dest.parent() {
        tokio::fs::create_dir_all(dir).await?;
    }
    let part = dest.with_extension(format!(
        "{}part",
        dest.extension()
            .map(|e| format!("{}.", e.to_string_lossy()))
            .unwrap_or_default()
    ));
    let res = client.get(url).send().await?.error_for_status()?;
    let total = res.content_length().unwrap_or(0);
    let mut file = tokio::fs::File::create(&part).await?;
    let mut hasher = Sha256::new();
    let mut got = 0u64;
    let mut stream = res.bytes_stream();
    let mut last = Instant::now();
    progress(0, total);
    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        hasher.update(&chunk);
        file.write_all(&chunk).await?;
        got += chunk.len() as u64;
        if last.elapsed() >= Duration::from_millis(200) {
            progress(got, total);
            last = Instant::now();
        }
    }
    file.flush().await?;
    drop(file);
    progress(got, total);
    let digest = hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();
    if !digest.eq_ignore_ascii_case(sha256.trim()) {
        let _ = tokio::fs::remove_file(&part).await;
        bail!("The downloaded update doesn't match its checksum");
    }
    tokio::fs::rename(&part, dest).await?;
    Ok(())
}

/// Unpack `archive` (the Windows zip or the Linux tarball) into `into` with
/// the system's `tar`, which reads both, and return the folder the app is in:
/// the archive's single top folder, or `into` itself.
pub fn extract(archive: &Path, into: &Path) -> Result<PathBuf> {
    if into.exists() {
        std::fs::remove_dir_all(into)?;
    }
    std::fs::create_dir_all(into)?;
    let status = std::process::Command::new("tar")
        .arg("-xf")
        .arg(archive)
        .arg("-C")
        .arg(into)
        .status()
        .context("Couldn't run tar to unpack the update")?;
    if !status.success() {
        bail!("Couldn't unpack the update");
    }
    let entries: Vec<PathBuf> = std::fs::read_dir(into)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .collect();
    Ok(match entries.as_slice() {
        [only] if only.is_dir() => only.clone(),
        _ => into.to_path_buf(),
    })
}

/// Put every file of `from` in place of the one at the same path under `to`.
/// Each goes in as a copy beside its target and is then renamed over it, so a
/// target is never left half written. A rename is tried again while the old
/// file is still held (Windows holds a running program's files until it has
/// quit) for up to `wait`. Files `to` has that `from` hasn't are left alone.
pub fn apply(from: &Path, to: &Path, wait: Duration) -> Result<usize> {
    let deadline = Instant::now() + wait;
    let mut done = 0;
    for file in walk(from)? {
        let rel = file.strip_prefix(from)?;
        let target = to.join(rel);
        if let Some(dir) = target.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let incoming = target.with_file_name(format!(
            "{}.incoming",
            target.file_name().unwrap_or_default().to_string_lossy()
        ));
        std::fs::copy(&file, &incoming)
            .with_context(|| format!("Couldn't copy {}", rel.display()))?;
        loop {
            match std::fs::rename(&incoming, &target) {
                Ok(()) => break,
                Err(e) if Instant::now() < deadline => {
                    let _ = e;
                    std::thread::sleep(Duration::from_millis(150));
                }
                Err(e) => {
                    let _ = std::fs::remove_file(&incoming);
                    return Err(e).with_context(|| format!("Couldn't replace {}", rel.display()));
                }
            }
        }
        done += 1;
    }
    Ok(done)
}

/// Every file under `dir`, in no particular order.
fn walk(dir: &Path) -> Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        for entry in std::fs::read_dir(&d)? {
            let path = entry?.path();
            if path.is_dir() {
                stack.push(path);
            } else {
                out.push(path);
            }
        }
    }
    Ok(out)
}

/// Whether the app can write where it is installed, which updating in place
/// needs.
pub fn writable(dir: &Path) -> bool {
    let probe = dir.join(".shinsoku-write-test");
    let ok = std::fs::write(&probe, b"").is_ok();
    let _ = std::fs::remove_file(&probe);
    ok
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::signature::{Ed25519KeyPair, KeyPair};

    fn keys() -> Ed25519KeyPair {
        Ed25519KeyPair::from_seed_unchecked(&[7u8; 32]).unwrap()
    }

    fn manifest(version: &str) -> Vec<u8> {
        format!(r#"{{"app":"Shinsoku","version":"{version}","files":{{"a.zip":"00ff"}}}}"#)
            .into_bytes()
    }

    #[test]
    fn a_signed_manifest_is_read() {
        let k = keys();
        let m = manifest("0.6.0");
        let sig = k.sign(&m);
        let read = verify(&m, sig.as_ref(), k.public_key().as_ref(), "v0.6.0").unwrap();
        assert_eq!(read.version, "0.6.0");
        assert_eq!(read.files["a.zip"], "00ff");
    }

    #[test]
    fn a_changed_manifest_or_another_key_is_refused() {
        let k = keys();
        let m = manifest("0.6.0");
        let sig = k.sign(&m);
        let mut changed = m.clone();
        changed[20] ^= 1;
        assert!(verify(&changed, sig.as_ref(), k.public_key().as_ref(), "0.6.0").is_err());
        let other = Ed25519KeyPair::from_seed_unchecked(&[8u8; 32]).unwrap();
        assert!(verify(&m, sig.as_ref(), other.public_key().as_ref(), "0.6.0").is_err());
    }

    #[test]
    fn an_old_manifest_cant_pass_for_a_newer_version() {
        let k = keys();
        let old = manifest("0.5.0");
        let sig = k.sign(&old);
        let err = verify(&old, sig.as_ref(), k.public_key().as_ref(), "0.6.0").unwrap_err();
        assert!(err.to_string().contains("0.5.0"));
    }

    #[test]
    fn apply_replaces_files_and_keeps_the_rest() {
        let base = std::env::temp_dir().join(format!(
            "shinsoku_update_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let (new, old) = (base.join("new"), base.join("old"));
        std::fs::create_dir_all(new.join("data")).unwrap();
        std::fs::create_dir_all(old.join("data")).unwrap();
        std::fs::write(new.join("app.exe"), b"new").unwrap();
        std::fs::write(new.join("data/app.so"), b"new so").unwrap();
        std::fs::write(old.join("app.exe"), b"old").unwrap();
        std::fs::write(old.join("data/app.so"), b"old so").unwrap();
        std::fs::write(old.join("notes.txt"), b"mine").unwrap();

        assert_eq!(apply(&new, &old, Duration::from_secs(1)).unwrap(), 2);
        assert_eq!(std::fs::read(old.join("app.exe")).unwrap(), b"new");
        assert_eq!(std::fs::read(old.join("data/app.so")).unwrap(), b"new so");
        assert_eq!(std::fs::read(old.join("notes.txt")).unwrap(), b"mine");
        assert!(!old.join("app.exe.incoming").exists());
        assert!(writable(&old));
        let _ = std::fs::remove_dir_all(&base);
    }
}
