//! flutter_rust_bridge API surface — the only module scanned by codegen
//! (`rust_input: crate::api`). Keep it thin: marshal between Dart and the
//! engine in `queue`/`engine`, which stay independent of the bridge.

use std::sync::Mutex;

use flutter_rust_bridge::frb;

use crate::capture::CaptureHandle;
use crate::engine::download::{
    classify, Destination, DownloadItem, DownloadKind, DownloadProgress, NameConflict, ProbeResult,
    SaveAs,
};
use crate::engine::retry::{describe, within, RetryPolicy};
use crate::frb_generated::StreamSink;
use crate::protocols::hls::is_playlist_url;
use crate::protocols::http::{build_client, build_headers, probe};
use crate::queue::manager::QueueManager;

#[frb(opaque)]
pub struct ShinsokuEngine {
    manager: QueueManager,
    capture: Mutex<Option<CaptureHandle>>,
}

// ── Lifecycle ─────────────────────────────────────────────────────────────────

/// Create the engine. `db_path` is the JSON store for the download list/history;
/// an empty string disables persistence (in-memory only).
#[frb(sync)]
pub fn create_engine(db_path: String) -> ShinsokuEngine {
    let manager = if db_path.is_empty() {
        QueueManager::new()
    } else {
        QueueManager::with_store(std::path::PathBuf::from(db_path))
    };
    ShinsokuEngine {
        manager,
        capture: Mutex::new(None),
    }
}

// ── Download control ──────────────────────────────────────────────────────────

/// Queue a download, return its id; probe + start run on a background task.
/// A `scheduled` download waits for off-peak hours (see [`set_off_peak`]).
/// `save_as` holds a name, folder or name rule the user picked for it.
#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn add_download(
    engine: &ShinsokuEngine,
    url: String,
    dest_dir: String,
    connections: u8,
    headers: Vec<(String, String)>,
    expected_checksum: Option<String>,
    scheduled: bool,
    save_as: SaveAs,
) -> String {
    engine.manager.add_as(
        url,
        dest_dir,
        connections,
        headers,
        expected_checksum,
        scheduled,
        save_as,
    )
}

/// Queue an HLS (M3U8) stream. The engine fetches the playlist, picks the
/// highest-bitrate variant, and concatenates the media segments into one file.
#[frb(sync)]
pub fn add_stream(
    engine: &ShinsokuEngine,
    url: String,
    dest_dir: String,
    headers: Vec<(String, String)>,
    title: Option<String>,
    scheduled: bool,
    save_as: SaveAs,
) -> String {
    engine
        .manager
        .add_hls_as(url, dest_dir, headers, title, scheduled, save_as)
}

/// Queue many links in one step, in the order given (the first starts first),
/// and return their ids. `.m3u8` links are queued as streams; links that
/// aren't http(s) are left out. `folder` replaces `dest_dir` for all of them;
/// `move_to` is where the app moves each finished file (see [`SaveAs`]).
#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn add_downloads(
    engine: &ShinsokuEngine,
    urls: Vec<String>,
    dest_dir: String,
    connections: u8,
    headers: Vec<(String, String)>,
    scheduled: bool,
    folder: Option<String>,
    move_to: Option<String>,
) -> Vec<String> {
    engine.manager.add_batch(
        urls,
        dest_dir,
        connections,
        headers,
        scheduled,
        folder,
        move_to,
    )
}

/// Where a new download named `filename` would be saved from `dest_dir`, and
/// whether the name is taken there. `folder_chosen` skips category subfolders.
pub fn plan_destination(
    engine: &ShinsokuEngine,
    dest_dir: String,
    filename: String,
    mime_type: Option<String>,
    folder_chosen: bool,
) -> Destination {
    engine
        .manager
        .destination(&dest_dir, &filename, mime_type.as_deref(), folder_chosen)
}

#[frb(sync)]
pub fn pause_download(engine: &ShinsokuEngine, id: String) {
    engine.manager.pause(&id);
}

#[frb(sync)]
pub fn resume_download(engine: &ShinsokuEngine, id: String) {
    engine.manager.resume(&id);
}

#[frb(sync)]
pub fn remove_download(engine: &ShinsokuEngine, id: String) {
    engine.manager.remove(&id);
}

/// Stop every download that is running or waiting to run.
#[frb(sync)]
pub fn pause_all(engine: &ShinsokuEngine) {
    engine.manager.pause_all();
}

/// Stop everything for a restart and save the list once every run has let
/// go. Returns the downloads it stopped, for the next start to resume.
pub async fn hold_for_restart(engine: &ShinsokuEngine) -> Vec<String> {
    engine
        .manager
        .hold_for_restart(std::time::Duration::from_secs(8))
        .await
}

/// Queue every paused download, and every failed one except those whose link
/// expired; they start as slots free up.
#[frb(sync)]
pub fn resume_all(engine: &ShinsokuEngine) {
    engine.manager.resume_all();
}

/// Run a download only during off-peak hours (`on`), or as soon as a slot is
/// free. Scheduling a stopped download queues it for the next off-peak hours.
#[frb(sync)]
pub fn set_scheduled(engine: &ShinsokuEngine, id: String, on: bool) {
    engine.manager.set_scheduled(&id, on);
}

/// Point a stopped download at a new link for the same file and resume it.
/// Fails, leaving the download as it was, when the link doesn't work or serves
/// a different file. Keeps the download's request headers.
pub async fn refresh_download(
    engine: &ShinsokuEngine,
    id: String,
    url: String,
) -> anyhow::Result<()> {
    // the Dart side shows the message as is
    engine
        .manager
        .refresh_url(&id, url, None)
        .await
        .map_err(|e| anyhow::anyhow!(describe(&e)))
}

/// A link the app's own browser caught (`stream` for an HLS playlist): to the
/// download waiting for a new link (see [`await_link`]), else to one stopped
/// on an expired link for the same file. Returns that download's id, or `None`
/// when neither takes it and the app offers it as a new download. Fails with
/// the reason the waiting download refused it.
pub async fn take_browser_link(
    engine: &ShinsokuEngine,
    url: String,
    filename: Option<String>,
    headers: Vec<(String, String)>,
    stream: bool,
) -> anyhow::Result<Option<String>> {
    let kind = if stream {
        DownloadKind::Hls
    } else {
        DownloadKind::Http
    };
    engine
        .manager
        .take_browser_link(url, filename, headers, kind)
        .await
        .map_err(|e| anyhow::anyhow!(describe(&e)))
}

/// Record where the app moved a finished download (see [`SaveAs`]): its new
/// path or content link, the folder shown for it, and its name there.
#[frb(sync)]
pub fn relocate_download(
    engine: &ShinsokuEngine,
    id: String,
    dest_path: String,
    dest_dir: String,
    filename: String,
) -> bool {
    engine.manager.relocate(&id, dest_path, dest_dir, filename)
}

/// Hold every download while `on` (running ones wait, nothing starts), as on
/// a phone set to download only on Wi-Fi while it is on mobile data.
#[frb(sync)]
pub fn set_network_hold(engine: &ShinsokuEngine, on: bool) {
    engine.manager.set_network_hold(on);
}

/// While set, the next link the browser extension captures goes to download
/// `id` (with the browser's fresh cookies) instead of a new download. `None`
/// stops waiting.
#[frb(sync)]
pub fn await_link(engine: &ShinsokuEngine, id: Option<String>) {
    engine.manager.await_link(id);
}

/// The download waiting for a captured link, and why the last link sent to it
/// was refused.
pub struct LinkWait {
    pub id: String,
    pub error: Option<String>,
}

/// `None` once a captured link has been taken, or when nothing is waiting.
#[frb(sync)]
pub fn link_wait(engine: &ShinsokuEngine) -> Option<LinkWait> {
    engine.manager.refresh_target().map(|t| LinkWait {
        id: t.id,
        error: t.error,
    })
}

// ── Live updates ──────────────────────────────────────────────────────────────

/// Live progress stream; emits on change plus an initial snapshot. Call once.
pub fn subscribe_progress(engine: &ShinsokuEngine, sink: StreamSink<DownloadProgress>) {
    engine.manager.set_emitter(Box::new(move |p| {
        let _ = sink.add(p);
    }));
}

// ── State queries ─────────────────────────────────────────────────────────────

pub fn get_downloads(engine: &ShinsokuEngine) -> Vec<DownloadItem> {
    engine.manager.snapshot()
}

pub fn get_progress(engine: &ShinsokuEngine) -> Vec<DownloadProgress> {
    engine.manager.progress_snapshot()
}

pub fn get_download(engine: &ShinsokuEngine, id: String) -> Option<DownloadItem> {
    engine.manager.get(&id)
}

/// Bytes on the drive that holds a folder; `free` is what may still be written.
pub struct DiskSpace {
    pub free_bytes: u64,
    pub total_bytes: u64,
}

/// Space on the drive holding `path` (or the nearest folder above it that
/// exists); `None` when the system can't say. Not sync: a network drive can be
/// slow to answer.
pub fn disk_space(path: String) -> Option<DiskSpace> {
    crate::storage::space::disk_space(std::path::Path::new(&path)).map(|s| DiskSpace {
        free_bytes: s.free,
        total_bytes: s.total,
    })
}

/// HEAD-probe a URL for the Add dialog. One-shot client (runs on the bridge
/// runtime, not the engine's pool). An `.m3u8` URL is reported as an HLS stream
/// without a HEAD, so the dialog routes Add → [`add_stream`]. `headers` are the
/// ones the download will send (a cookie or login), so the probe sees what it sees.
pub async fn probe_url(
    url: String,
    headers: Vec<(String, String)>,
) -> anyhow::Result<ProbeResult> {
    if is_playlist_url(&url) {
        let stem = url
            .split(['?', '#'])
            .next()
            .unwrap_or(&url)
            .rsplit('/')
            .next()
            .filter(|s| !s.is_empty())
            .unwrap_or("stream");
        let stem = stem.get(..stem.len() - 5).unwrap_or(stem); // drop ".m3u8"
        let host = url.split('/').nth(2).unwrap_or("").to_string();
        return Ok(ProbeResult {
            filename: format!("{stem}.ts"),
            total_bytes: 0,
            resumable: false,
            mime_type: Some("application/vnd.apple.mpegurl".to_string()),
            host,
            file_type: "video".to_string(),
        });
    }
    let client = build_client();
    let stall = RetryPolicy::default().stall_timeout;
    let info = within(stall, probe(&client, &url, &build_headers(&headers))).await??;
    let filename = info.filename.clone().unwrap_or_else(|| {
        url.split('?')
            .next()
            .unwrap_or(&url)
            .rsplit('/')
            .next()
            .filter(|s| !s.is_empty())
            .unwrap_or("download")
            .to_string()
    });
    let host = url.split('/').nth(2).unwrap_or("").to_string();
    let file_type = classify(&filename, info.mime_type.as_deref());
    Ok(ProbeResult {
        filename,
        total_bytes: info.total_bytes,
        resumable: info.resumable,
        mime_type: info.mime_type,
        host,
        file_type,
    })
}

// ── Settings ──────────────────────────────────────────────────────────────────

#[frb(sync)]
pub fn set_max_connections(engine: &ShinsokuEngine, n: u8) {
    engine.manager.set_max_connections(n);
}

#[frb(sync)]
pub fn set_speed_limit_bps(engine: &ShinsokuEngine, bps: u64) {
    engine.manager.set_speed_limit(bps);
}

#[frb(sync)]
pub fn set_max_simultaneous(engine: &ShinsokuEngine, n: u8) {
    engine.manager.set_max_simultaneous(n);
}

/// Sort downloads into category subfolders under the download dir.
#[frb(sync)]
pub fn set_categorize(engine: &ShinsokuEngine, on: bool) {
    engine.manager.set_categorize(on);
}

/// What a download does when its name is taken, unless it picked its own rule.
#[frb(sync)]
pub fn set_name_conflict(engine: &ShinsokuEngine, rule: NameConflict) {
    engine.manager.set_name_conflict(rule);
}

/// Off-peak hours (minutes since local midnight; `start > end` wraps past
/// midnight) and the days they begin on (`days`: bit 0 = Monday … bit 6 =
/// Sunday). Scheduled downloads start when they open and stop when they close.
/// With `full_speed`, downloads also ignore the limit set via
/// [`set_speed_limit_bps`] inside them.
#[frb(sync)]
pub fn set_off_peak(
    engine: &ShinsokuEngine,
    full_speed: bool,
    start_min: u16,
    end_min: u16,
    days: u8,
) {
    engine
        .manager
        .set_off_peak(full_speed, start_min, end_min, days);
}

// ── Browser capture ─────────────────────────────────────────────────────────

/// Start the loopback capture server the browser extension posts to. Tries
/// `port` (then a few above if taken); returns the bound port, or 0 on failure.
/// Captured downloads land in `dest_dir`. `keys` are the browsers let in
/// before. Restarts if already running.
#[frb(sync)]
pub fn start_capture_server(
    engine: &ShinsokuEngine,
    port: u16,
    token: String,
    keys: Vec<String>,
    dest_dir: String,
) -> u16 {
    let mut guard = engine.capture.lock().unwrap();
    *guard = None; // stop any previous instance first
    match crate::capture::start(engine.manager.clone(), dest_dir, port, token, keys) {
        Ok(handle) => {
            let bound = handle.port;
            *guard = Some(handle);
            bound
        }
        Err(_) => 0,
    }
}

/// Send later captured downloads to `dest_dir`, keeping the server and its port.
/// Does nothing while the server is stopped; the next start takes a folder.
#[frb(sync)]
pub fn set_capture_dir(engine: &ShinsokuEngine, dest_dir: String) {
    if let Some(h) = engine.capture.lock().unwrap().as_ref() {
        h.set_dest_dir(dest_dir);
    }
}

/// A browser asking to be let in: its name, and the code its extension shows.
pub struct CapturePairAsk {
    pub browser: String,
    pub code: String,
}

/// The browser waiting to be let in, if one is.
#[frb(sync)]
pub fn capture_pair_ask(engine: &ShinsokuEngine) -> Option<CapturePairAsk> {
    let ask = engine.capture.lock().unwrap().as_ref()?.asking()?;
    Some(CapturePairAsk {
        browser: ask.browser,
        code: ask.code,
    })
}

/// A browser let in; the app keeps `key` and passes it back on every start.
pub struct CaptureLetIn {
    pub key: String,
    pub browser: String,
}

/// Let in (`allow`) or turn away the browser asking. `None` when turned away,
/// or when it had stopped asking.
#[frb(sync)]
pub fn answer_capture_pair(engine: &ShinsokuEngine, allow: bool) -> Option<CaptureLetIn> {
    let let_in = engine.capture.lock().unwrap().as_ref()?.answer(allow)?;
    Some(CaptureLetIn {
        key: let_in.key,
        browser: let_in.browser,
    })
}

/// The browsers let in, after the user forgot one.
#[frb(sync)]
pub fn set_capture_keys(engine: &ShinsokuEngine, keys: Vec<String>) {
    if let Some(h) = engine.capture.lock().unwrap().as_ref() {
        h.set_keys(keys);
    }
}

#[frb(sync)]
pub fn stop_capture_server(engine: &ShinsokuEngine) {
    *engine.capture.lock().unwrap() = None;
}

/// Live capture state for the UI. `last_seen_ms` is 0 until a browser first
/// authenticates this session; once non-zero, an extension is paired.
pub struct CaptureStatus {
    pub running: bool,
    pub port: u16,
    pub last_seen_ms: i64,
    pub captures: u32,
}

#[frb(sync)]
pub fn capture_status(engine: &ShinsokuEngine) -> CaptureStatus {
    match engine.capture.lock().unwrap().as_ref() {
        Some(h) => {
            let a = h.stats();
            CaptureStatus {
                running: true,
                port: h.port,
                last_seen_ms: a.last_seen_ms,
                captures: a.captures,
            }
        }
        None => CaptureStatus {
            running: false,
            port: 0,
            last_seen_ms: 0,
            captures: 0,
        },
    }
}

// ── Shinsoku's own updates ────────────────────────────────────────────────────

/// A file of a release, and its SHA-256.
pub struct UpdateFile {
    pub name: String,
    pub sha256: String,
}

/// A release's signed file list.
pub struct UpdateManifest {
    pub version: String,
    pub files: Vec<UpdateFile>,
}

/// Whether this build can check updates (it carries the key releases are
/// signed with).
#[frb(sync)]
pub fn update_signing_known() -> bool {
    crate::update::public_key().is_some()
}

/// Fetch a release's `update.json` and its signature and check them; refused
/// unless signed with Shinsoku's key and naming `version`.
pub async fn fetch_update_manifest(
    manifest_url: String,
    signature_url: String,
    version: String,
) -> anyhow::Result<UpdateManifest> {
    let m = crate::update::fetch_manifest(&build_client(), &manifest_url, &signature_url, &version)
        .await?;
    Ok(UpdateManifest {
        version: m.version,
        files: m
            .files
            .into_iter()
            .map(|(name, sha256)| UpdateFile { name, sha256 })
            .collect(),
    })
}

/// How far an update's download has got.
pub struct UpdateProgress {
    pub received: u64,
    /// 0 when the server doesn't say.
    pub total: u64,
}

/// Download an update file to `dest`, kept only when its SHA-256 is
/// `sha256`. The stream ends when it is in place, or with the reason it isn't.
pub async fn download_update(
    url: String,
    dest: String,
    sha256: String,
    sink: StreamSink<UpdateProgress>,
) -> anyhow::Result<()> {
    crate::update::download(
        &build_client(),
        &url,
        std::path::Path::new(&dest),
        &sha256,
        |received, total| {
            let _ = sink.add(UpdateProgress { received, total });
        },
    )
    .await
}

/// Unpack a downloaded update into `into`; returns the folder holding the app.
pub async fn extract_update(archive: String, into: String) -> anyhow::Result<String> {
    tokio::task::spawn_blocking(move || {
        crate::update::extract(std::path::Path::new(&archive), std::path::Path::new(&into))
            .map(|p| p.to_string_lossy().into_owned())
    })
    .await?
}

/// Put an unpacked update's files in place of the installed ones, waiting up
/// to half a minute for the old copy to let go of them. Returns how many.
pub async fn apply_update(from: String, to: String) -> anyhow::Result<u32> {
    tokio::task::spawn_blocking(move || {
        crate::update::apply(
            std::path::Path::new(&from),
            std::path::Path::new(&to),
            std::time::Duration::from_secs(30),
        )
        .map(|n| n as u32)
    })
    .await?
}

/// Whether the app can write where it is installed.
#[frb(sync)]
pub fn install_dir_writable(dir: String) -> bool {
    crate::update::writable(std::path::Path::new(&dir))
}
