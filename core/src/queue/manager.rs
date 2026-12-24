use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicU32, AtomicU64, AtomicU8, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use anyhow::{bail, Result};
use chrono::{Datelike, Timelike};
use futures::StreamExt;
use reqwest::header::{HeaderMap, RANGE};
use reqwest::{Client, StatusCode};
use tokio::fs::{File, OpenOptions};
use tokio::io::{AsyncSeekExt, AsyncWriteExt, BufWriter, SeekFrom};
use tokio::runtime::Runtime;
use tokio_util::sync::CancellationToken;
use url::Url;
use uuid::Uuid;

use crate::engine::download::{
    classify, Destination, DownloadItem, DownloadKind, DownloadProgress, DownloadStatus,
    NameConflict, SaveAs,
};
use crate::engine::orchestrator::{fetch_plan, run_segments};
use crate::engine::retry::{describe, needs_new_link, within, FetchError, Retry, RetryPolicy};
use crate::engine::throttle::RateLimiter;
use crate::mux::{self, MuxError};
use crate::protocols::hls::{self, KeyMethod};
use crate::protocols::http::{build_client, build_headers, probe_range};
use crate::storage::assembler::{finalize, side_path, temp_path, Side};
use crate::storage::integrity::{hash_file, HashAlgo};
use crate::storage::partial::prepare_destination;
use crate::storage::store;

const TICK: Duration = Duration::from_millis(250);
const HISTORY_LEN: usize = 60;
/// Checkpoint in-progress segment offsets to disk every N ticks (~5s) so a crash
/// resumes near where it left off rather than from scratch.
const CHECKPOINT_TICKS: u32 = 20;
/// Cap persisted completed downloads (most recent kept) to bound the store file.
const HISTORY_CAP: usize = 500;
/// Off-peak day mask with every day of the week set.
pub const EVERY_DAY: u8 = 0x7f;

/// Progress sink; the bridge layer forwards to a `StreamSink`.
pub type ProgressEmitter = Box<dyn Fn(DownloadProgress) + Send + Sync>;

/// Items + display order behind one lock.
struct Inner {
    items: HashMap<String, DownloadItem>,
    order: Vec<String>,
}

/// Per running download: cancel handle + per-segment counters read by the aggregator.
struct Active {
    cancel: CancellationToken,
    seg_done: Vec<Arc<AtomicU64>>,
    /// Retries this run has made; mirrored into `DownloadItem.retry_count`.
    retries: Arc<AtomicU32>,
}

/// Most segments any one download opens.
pub const MAX_CONNECTIONS: u8 = 32;

/// Most links one [`QueueManager::add_batch`] queues; the app stops at the same.
pub const MAX_BATCH: usize = 1000;

/// Shared engine state behind `Arc`.
pub(crate) struct Shared {
    inner: RwLock<Inner>,
    http: Client,
    limiter: Arc<RateLimiter>,
    active: Mutex<HashMap<String, Active>>,
    sink: Mutex<Option<ProgressEmitter>>,
    rt: Runtime,
    max_connections: AtomicU8,
    max_simultaneous: AtomicU8,
    categorize: AtomicBool,
    /// [`NameConflict`] for downloads that don't pick their own.
    name_conflict: AtomicU8,
    /// User-configured global download limit (bytes/s; 0 = unlimited). The rate
    /// actually pushed to `limiter` is derived from this and the off-peak window.
    speed_limit: AtomicU64,
    /// Off-peak hours, in minutes since local midnight; they wrap past midnight
    /// when start > end and never open when start == end. `off_peak_days` picks
    /// the days they begin on (bit 0 = Monday … bit 6 = Sunday). Scheduled
    /// downloads run only inside them; with `off_peak_full_speed` the limiter
    /// also runs unthrottled inside them, regardless of `speed_limit`.
    off_peak_full_speed: AtomicBool,
    off_peak_start_min: AtomicU16,
    off_peak_end_min: AtomicU16,
    off_peak_days: AtomicU8,
    /// Read once per run, so a change applies from the next start or resume.
    retry_policy: Mutex<RetryPolicy>,
    /// Persistence target; `None` disables persistence (used by tests).
    store: Option<PathBuf>,
    /// Serialises store writes so concurrent saves can't interleave.
    persist_lock: Mutex<()>,
    /// Download waiting for its next captured link (see [`QueueManager::await_link`]).
    refresh_target: Mutex<Option<RefreshTarget>>,
    /// Nothing runs while set (see [`QueueManager::set_network_hold`]).
    network_hold: AtomicBool,
}

/// A stopped download that the next link captured from the browser goes to,
/// instead of a new download.
#[derive(Debug, Clone)]
pub struct RefreshTarget {
    pub id: String,
    /// Why the last captured link was refused; the target stays armed.
    pub error: Option<String>,
}

/// Handle to the engine; interior mutability throughout, so tasks and bridge
/// calls share one instance. Cloning shares the same `Shared` (cheap Arc bump),
/// letting the capture server drive the same queue.
#[derive(Clone)]
pub struct QueueManager {
    shared: Arc<Shared>,
}

impl QueueManager {
    /// In-memory only (no persistence). Used by tests.
    pub fn new() -> Self {
        Self::build(
            None,
            Inner {
                items: HashMap::new(),
                order: Vec::new(),
            },
        )
    }

    /// Load any persisted downloads from `path` and write changes back, so the
    /// queue and completed history survive restarts.
    pub fn with_store(path: PathBuf) -> Self {
        let inner = load_items(&path);
        Self::build(Some(path), inner)
    }

    fn build(store: Option<PathBuf>, inner: Inner) -> Self {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("failed to build engine runtime");
        let shared = Arc::new(Shared {
            inner: RwLock::new(inner),
            http: build_client(),
            limiter: Arc::new(RateLimiter::new(0)),
            active: Mutex::new(HashMap::new()),
            sink: Mutex::new(None),
            rt,
            max_connections: AtomicU8::new(8),
            max_simultaneous: AtomicU8::new(3),
            categorize: AtomicBool::new(true),
            name_conflict: AtomicU8::new(NameConflict::Rename.as_u8()),
            speed_limit: AtomicU64::new(0),
            off_peak_full_speed: AtomicBool::new(false),
            off_peak_start_min: AtomicU16::new(0),
            off_peak_end_min: AtomicU16::new(0),
            off_peak_days: AtomicU8::new(EVERY_DAY),
            retry_policy: Mutex::new(RetryPolicy::default()),
            store,
            persist_lock: Mutex::new(()),
            refresh_target: Mutex::new(None),
            network_hold: AtomicBool::new(false),
        });
        // background loop: progress/speed, scheduler, emit
        let agg = shared.clone();
        shared.rt.spawn(async move { aggregator(agg).await });
        // queued/interrupted items loaded from the store start as soon as slots free up
        schedule(&shared);
        Self { shared }
    }

    /// Clone of the shared HTTP client.
    pub fn http(&self) -> Client {
        self.shared.http.clone()
    }

    /// The engine's tokio runtime (capture server spawns onto it).
    pub fn runtime(&self) -> &Runtime {
        &self.shared.rt
    }

    /// Segments a download opens unless it asks for its own count (Settings).
    pub fn default_connections(&self) -> u8 {
        self.shared.max_connections.load(Ordering::Relaxed)
    }

    pub fn add(
        &self,
        url: String,
        dest_dir: String,
        connections: u8,
        headers: Vec<(String, String)>,
        expected_checksum: Option<String>,
        scheduled: bool,
    ) -> String {
        self.add_as(
            url,
            dest_dir,
            connections,
            headers,
            expected_checksum,
            scheduled,
            SaveAs::default(),
        )
    }

    /// [`Self::add`], saved as the user picked: `save.folder` replaces
    /// `dest_dir`, with no category subfolder.
    #[allow(clippy::too_many_arguments)]
    pub fn add_as(
        &self,
        url: String,
        dest_dir: String,
        connections: u8,
        headers: Vec<(String, String)>,
        expected_checksum: Option<String>,
        scheduled: bool,
        save: SaveAs,
    ) -> String {
        let item = http_item(
            url,
            dest_dir,
            connections,
            headers,
            expected_checksum,
            scheduled,
            save,
        );
        self.insert(item)
    }

    /// Queue many links in one step, in the order given: the first starts first.
    /// `.m3u8` links are queued as streams, links that aren't http(s) are left
    /// out, and past [`MAX_BATCH`] the rest are. Links that share a file name are
    /// all kept, as `name (1)` and so on, whatever the name rule.
    #[allow(clippy::too_many_arguments)]
    pub fn add_batch(
        &self,
        urls: Vec<String>,
        dest_dir: String,
        connections: u8,
        headers: Vec<(String, String)>,
        scheduled: bool,
        folder: Option<String>,
        move_to: Option<String>,
    ) -> Vec<String> {
        let hls_conns = self.shared.max_connections.load(Ordering::Relaxed).max(1);
        let save = SaveAs {
            filename: None,
            folder,
            on_conflict: None,
            move_to,
        };
        let mut items: Vec<DownloadItem> = urls
            .into_iter()
            .filter(|u| is_web_link(u))
            .take(MAX_BATCH)
            .map(|url| {
                let dest_dir = dest_dir.clone();
                let headers = headers.clone();
                if hls::is_playlist_url(&url) {
                    hls_item(
                        url,
                        dest_dir,
                        headers,
                        None,
                        scheduled,
                        save.clone(),
                        hls_conns,
                    )
                } else {
                    let save = save.clone();
                    http_item(url, dest_dir, connections, headers, None, scheduled, save)
                }
            })
            .collect();
        // otherwise Replace would have them write over each other, and Skip
        // would keep only the first
        let mut names: HashMap<String, usize> = HashMap::new();
        for it in &items {
            *names.entry(same_file_key(&it.filename)).or_default() += 1;
        }
        for it in &mut items {
            if names[&same_file_key(&it.filename)] > 1 {
                it.on_conflict = Some(NameConflict::Rename);
            }
        }
        self.insert_all(items)
    }

    /// Queue an HLS (M3U8) download. `url` is the playlist; the engine fetches it,
    /// picks the highest-bitrate variant, and saves its segments as one MP4.
    pub fn add_hls(
        &self,
        url: String,
        dest_dir: String,
        headers: Vec<(String, String)>,
        title: Option<String>,
        scheduled: bool,
    ) -> String {
        self.add_hls_as(url, dest_dir, headers, title, scheduled, SaveAs::default())
    }

    /// [`Self::add_hls`], saved as the user picked. A chosen name replaces
    /// `title`; its extension still follows the stream.
    pub fn add_hls_as(
        &self,
        url: String,
        dest_dir: String,
        headers: Vec<(String, String)>,
        title: Option<String>,
        scheduled: bool,
        save: SaveAs,
    ) -> String {
        let conns = self.shared.max_connections.load(Ordering::Relaxed).max(1);
        let item = hls_item(url, dest_dir, headers, title, scheduled, save, conns);
        self.insert(item)
    }

    fn insert(&self, item: DownloadItem) -> String {
        self.insert_all(vec![item]).pop().unwrap_or_default()
    }

    /// Add `items` in order, each above the last (the list is newest first), so
    /// the first starts first; then start what fits and save once.
    fn insert_all(&self, items: Vec<DownloadItem>) -> Vec<String> {
        let ids: Vec<String> = items.iter().map(|it| it.id.clone()).collect();
        {
            let mut inner = self.shared.inner.write().unwrap();
            inner.order.splice(0..0, ids.iter().rev().cloned());
            for item in items {
                inner.items.insert(item.id.clone(), item);
            }
        }
        for id in &ids {
            emit_item(&self.shared, id);
        }
        if !ids.is_empty() {
            schedule(&self.shared);
            schedule_persist(&self.shared);
        }
        ids
    }

    /// Where a file named `filename` would be saved, and whether that name is
    /// taken there. `folder_chosen` keeps it out of category subfolders.
    pub fn destination(
        &self,
        dest_dir: &str,
        filename: &str,
        mime_type: Option<&str>,
        folder_chosen: bool,
    ) -> Destination {
        let name = clean_name(filename).unwrap_or_else(|| "download".into());
        let base = PathBuf::from(dest_dir);
        let folder = if !folder_chosen && self.shared.categorize.load(Ordering::Relaxed) {
            base.join(category_folder(&classify(&name, mime_type)))
        } else {
            base
        };
        let free_name = filename_of(&unique_path(&folder.join(&name)));
        Destination {
            folder: folder.to_string_lossy().to_string(),
            // a file there, or another download's partial file
            taken: free_name != name,
            free_name,
            filename: name,
        }
    }

    pub fn pause(&self, id: &str) {
        {
            let mut inner = self.shared.inner.write().unwrap();
            if let Some(it) = inner.items.get_mut(id) {
                it.status = DownloadStatus::Paused;
                it.speed_bps = 0;
            }
        }
        if let Some(a) = self.shared.active.lock().unwrap().get(id) {
            a.cancel.cancel();
        }
        emit_item(&self.shared, id);
        schedule_persist(&self.shared);
    }

    pub fn resume(&self, id: &str) {
        {
            let mut inner = self.shared.inner.write().unwrap();
            if let Some(it) = inner.items.get_mut(id) {
                if matches!(it.status, DownloadStatus::Paused | DownloadStatus::Error) {
                    it.status = DownloadStatus::Queued;
                    it.error = None;
                }
            }
        }
        schedule(&self.shared);
        emit_item(&self.shared, id);
        schedule_persist(&self.shared);
    }

    /// Stop everything that is running or waiting to run. Waiting downloads stop
    /// in the same step, so none starts in the slot a running one leaves.
    /// Returns the downloads it stopped.
    pub fn pause_all(&self) -> Vec<String> {
        let paused: Vec<String> = {
            let mut inner = self.shared.inner.write().unwrap();
            inner
                .items
                .values_mut()
                .filter(|it| {
                    matches!(
                        it.status,
                        DownloadStatus::Downloading | DownloadStatus::Queued
                    )
                })
                .map(|it| {
                    it.status = DownloadStatus::Paused;
                    it.speed_bps = 0;
                    it.id.clone()
                })
                .collect()
        };
        if paused.is_empty() {
            return paused;
        }
        {
            let active = self.shared.active.lock().unwrap();
            for id in &paused {
                if let Some(a) = active.get(id) {
                    a.cancel.cancel();
                }
            }
        }
        for id in &paused {
            emit_item(&self.shared, id);
        }
        schedule_persist(&self.shared);
        paused
    }

    /// Stop everything for a restart, and save the list once every run has
    /// let go (or `wait` has passed), so the next start carries on from the
    /// last byte written. Returns the downloads it stopped, to resume then.
    pub async fn hold_for_restart(&self, wait: Duration) -> Vec<String> {
        let held = self.pause_all();
        let until = Instant::now() + wait;
        while !self.shared.active.lock().unwrap().is_empty() && Instant::now() < until {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let shared = self.shared.clone();
        let _ = tokio::task::spawn_blocking(move || persist_now(&shared)).await;
        held
    }

    /// Queue every paused download, and every failed one a retry could help.
    /// One whose link expired needs a new link instead, so it stays as it is.
    /// They start as slots free up; scheduled ones wait for off-peak hours.
    pub fn resume_all(&self) {
        let queued: Vec<String> = {
            let mut inner = self.shared.inner.write().unwrap();
            inner
                .items
                .values_mut()
                .filter(|it| match it.status {
                    DownloadStatus::Paused => true,
                    DownloadStatus::Error => !it.link_expired,
                    _ => false,
                })
                .map(|it| {
                    it.status = DownloadStatus::Queued;
                    it.error = None;
                    it.id.clone()
                })
                .collect()
        };
        if queued.is_empty() {
            return;
        }
        schedule(&self.shared);
        for id in &queued {
            emit_item(&self.shared, id);
        }
        schedule_persist(&self.shared);
    }

    pub fn remove(&self, id: &str) {
        if let Some(a) = self.shared.active.lock().unwrap().get(id) {
            a.cancel.cancel();
        }
        let dest = {
            let mut inner = self.shared.inner.write().unwrap();
            let d = inner.items.get(id).map(|it| PathBuf::from(&it.dest_path));
            inner.items.remove(id);
            inner.order.retain(|x| x != id);
            d
        };
        self.shared.active.lock().unwrap().remove(id);
        // remove in-flight temps
        if let Some(dest) = dest {
            self.shared.rt.spawn(async move {
                for temp in [
                    temp_path(&dest),
                    side_path(&dest, Side::Audio),
                    side_path(&dest, Side::Joined),
                ] {
                    let _ = tokio::fs::remove_file(temp).await;
                }
            });
        }
        schedule_persist(&self.shared);
    }

    /// Point a stopped download at a new link for the same file, then queue it
    /// to resume. The link must serve that file: the same size for a byte-range
    /// download, the same segment count for HLS. `headers` replaces the stored
    /// request headers (a capture brings fresh cookies); `None` keeps them.
    pub async fn refresh_url(
        &self,
        id: &str,
        url: String,
        headers: Option<Vec<(String, String)>>,
    ) -> Result<()> {
        let url = url.trim().to_string();
        if !(url.starts_with("http://") || url.starts_with("https://")) {
            bail!("Not an http(s) link");
        }
        let it = self
            .get(id)
            .ok_or_else(|| anyhow::anyhow!("Download not found"))?;
        check_refreshable(&it.status)?;
        let hdrs = headers.clone().unwrap_or_else(|| it.headers.clone());
        let (shared, check) = (self.shared.clone(), url.clone());
        // on the engine runtime: the pooled client belongs to it
        self.shared
            .rt
            .spawn(async move { verify_same_file(&shared, &it, &check, &hdrs).await })
            .await??;

        {
            let mut inner = self.shared.inner.write().unwrap();
            let it = inner
                .items
                .get_mut(id)
                .ok_or_else(|| anyhow::anyhow!("Download not found"))?;
            check_refreshable(&it.status)?;
            it.host = host_of(&url);
            it.url = url;
            if let Some(h) = headers {
                it.headers = h;
            }
            it.error = None;
            it.retry_count = 0;
            it.link_expired = false;
            it.status = DownloadStatus::Queued;
        }
        emit_item(&self.shared, id);
        schedule(&self.shared);
        schedule_persist(&self.shared);
        Ok(())
    }

    /// Send the next link captured from the browser to download `id` instead of
    /// adding a new one; `None` stops waiting.
    pub fn await_link(&self, id: Option<String>) {
        *self.shared.refresh_target.lock().unwrap() =
            id.map(|id| RefreshTarget { id, error: None });
    }

    pub fn refresh_target(&self) -> Option<RefreshTarget> {
        self.shared.refresh_target.lock().unwrap().clone()
    }

    /// Hand a captured link to the download waiting for one (see
    /// [`Self::await_link`]). `None` when nothing is waiting, so the caller adds
    /// a new download. A refused link leaves the download waiting, with the
    /// reason recorded for the UI.
    pub async fn take_captured_link(
        &self,
        url: String,
        headers: Vec<(String, String)>,
        kind: DownloadKind,
    ) -> Option<Result<String>> {
        let id = self.refresh_target()?.id;
        let result = match self.get(&id).map(|it| it.kind) {
            None => {
                self.clear_target(&id);
                return None;
            }
            Some(k) if k != kind => Err(anyhow::anyhow!(match k {
                DownloadKind::Http => "Expected a file download, not a stream",
                DownloadKind::Hls => "Expected a stream; send it from the toolbar popup",
            })),
            Some(_) => self.refresh_url(&id, url, Some(headers)).await,
        };
        match &result {
            Ok(()) => self.clear_target(&id),
            Err(e) => {
                if let Some(t) = self.shared.refresh_target.lock().unwrap().as_mut() {
                    if t.id == id {
                        t.error = Some(describe(e));
                    }
                }
            }
        }
        Some(result.map(|()| id))
    }

    /// Hand a captured link to a download stopped on an expired link for the
    /// same file, so starting it again on the site's page just carries on. A
    /// name match is only a lead: [`Self::refresh_url`] checks the size. `None`
    /// when nothing matches or no match takes the link; the caller adds it new.
    pub async fn take_for_expired(
        &self,
        url: String,
        filename: Option<String>,
        headers: Vec<(String, String)>,
    ) -> Option<String> {
        let names: Vec<String> = [filename.unwrap_or_default(), filename_from_url(&url)]
            .iter()
            .map(|n| same_file_key(n))
            .filter(|n| !n.is_empty())
            .collect();
        let candidates: Vec<String> = {
            let inner = self.shared.inner.read().unwrap();
            inner
                .order
                .iter()
                .rev()
                .filter_map(|id| inner.items.get(id))
                .filter(|it| {
                    it.link_expired
                        && it.kind == DownloadKind::Http
                        && matches!(it.status, DownloadStatus::Error)
                        && names.contains(&same_file_key(&it.filename))
                })
                .map(|it| it.id.clone())
                .collect()
        };
        for id in candidates {
            if self
                .refresh_url(&id, url.clone(), Some(headers.clone()))
                .await
                .is_ok()
            {
                return Some(id);
            }
        }
        None
    }

    /// Stop waiting for a link, unless the target has since moved to another id.
    fn clear_target(&self, id: &str) {
        let mut t = self.shared.refresh_target.lock().unwrap();
        if t.as_ref().is_some_and(|t| t.id == id) {
            *t = None;
        }
    }

    /// Full snapshot — initial load and detail views (not per-tick polling).
    pub fn snapshot(&self) -> Vec<DownloadItem> {
        let inner = self.shared.inner.read().unwrap();
        inner
            .order
            .iter()
            .filter_map(|id| inner.items.get(id).cloned())
            .collect()
    }

    pub fn progress_snapshot(&self) -> Vec<DownloadProgress> {
        let inner = self.shared.inner.read().unwrap();
        inner
            .order
            .iter()
            .filter_map(|id| inner.items.get(id))
            .map(progress_of)
            .collect()
    }

    pub fn get(&self, id: &str) -> Option<DownloadItem> {
        self.shared.inner.read().unwrap().items.get(id).cloned()
    }

    /// Register the progress sink and seed it with the current state.
    pub fn set_emitter(&self, emit: ProgressEmitter) {
        for p in self.progress_snapshot() {
            emit(p);
        }
        *self.shared.sink.lock().unwrap() = Some(emit);
    }

    pub fn set_max_connections(&self, n: u8) {
        self.shared
            .max_connections
            .store(n.clamp(1, MAX_CONNECTIONS), Ordering::Relaxed);
    }

    pub fn set_max_simultaneous(&self, n: u8) {
        self.shared
            .max_simultaneous
            .store(n.clamp(1, 16), Ordering::Relaxed);
        schedule(&self.shared);
    }

    pub fn set_speed_limit(&self, bps: u64) {
        self.shared.speed_limit.store(bps, Ordering::Relaxed);
        apply_effective_limit(&self.shared);
    }

    /// Configure off-peak hours (minutes since local midnight) and the days they
    /// begin on (bit 0 = Monday). Scheduled downloads run only inside them; with
    /// `full_speed` the configured `speed_limit` is lifted inside them too.
    pub fn set_off_peak(&self, full_speed: bool, start_min: u16, end_min: u16, days: u8) {
        self.shared
            .off_peak_full_speed
            .store(full_speed, Ordering::Relaxed);
        self.shared
            .off_peak_start_min
            .store(start_min, Ordering::Relaxed);
        self.shared
            .off_peak_end_min
            .store(end_min, Ordering::Relaxed);
        self.shared
            .off_peak_days
            .store(days & EVERY_DAY, Ordering::Relaxed);
        apply_effective_limit(&self.shared);
        hold_scheduled(&self.shared);
        schedule(&self.shared);
    }

    /// Run a download only during off-peak hours, or (`on == false`) as soon as
    /// a slot is free. Scheduling a stopped download queues it for the next
    /// off-peak hours; one running outside them goes back to waiting.
    pub fn set_scheduled(&self, id: &str, on: bool) {
        {
            let mut inner = self.shared.inner.write().unwrap();
            let Some(it) = inner.items.get_mut(id) else {
                return;
            };
            if matches!(it.status, DownloadStatus::Completed) {
                return;
            }
            it.scheduled = on;
            if on && matches!(it.status, DownloadStatus::Paused | DownloadStatus::Error) {
                it.status = DownloadStatus::Queued;
                it.error = None;
            }
        }
        hold_scheduled(&self.shared);
        schedule(&self.shared);
        emit_item(&self.shared, id);
        schedule_persist(&self.shared);
    }

    pub fn set_categorize(&self, on: bool) {
        self.shared.categorize.store(on, Ordering::Relaxed);
    }

    /// What downloads that don't pick their own do when their name is taken.
    /// Hold every download while `on`: running ones go back to waiting and
    /// nothing starts, as on a phone set to download only on Wi-Fi that is on
    /// mobile data. Letting go starts what was waiting, as slots allow.
    pub fn set_network_hold(&self, on: bool) {
        let was = self.shared.network_hold.swap(on, Ordering::Relaxed);
        if on {
            hold_running(&self.shared, |_| true);
        } else if was {
            schedule(&self.shared);
        }
    }

    pub fn network_held(&self) -> bool {
        self.shared.network_hold.load(Ordering::Relaxed)
    }

    /// Record that the app moved finished download `id` to `dest_path` (in
    /// `dest_dir`, as `filename`), and that nothing is left to move. False when
    /// there is no such finished download.
    pub fn relocate(
        &self,
        id: &str,
        dest_path: String,
        dest_dir: String,
        filename: String,
    ) -> bool {
        {
            let mut inner = self.shared.inner.write().unwrap();
            let Some(it) = inner.items.get_mut(id) else {
                return false;
            };
            if !matches!(it.status, DownloadStatus::Completed) {
                return false;
            }
            it.dest_path = dest_path;
            it.dest_dir = dest_dir;
            if !filename.is_empty() {
                it.filename = filename;
            }
            it.move_to = None;
        }
        emit_item(&self.shared, id);
        schedule_persist(&self.shared);
        true
    }

    /// A link the app's own browser caught: to the download waiting for a new
    /// link, else to one stopped on an expired link for the same file. `Ok(None)`
    /// when neither takes it, so the app offers it as a new download; an error
    /// says why the waiting download refused it.
    pub async fn take_browser_link(
        &self,
        url: String,
        filename: Option<String>,
        headers: Vec<(String, String)>,
        kind: DownloadKind,
    ) -> Result<Option<String>> {
        if let Some(r) = self
            .take_captured_link(url.clone(), headers.clone(), kind)
            .await
        {
            return r.map(Some);
        }
        if kind == DownloadKind::Hls {
            return Ok(None);
        }
        Ok(self.take_for_expired(url, filename, headers).await)
    }

    pub fn set_name_conflict(&self, rule: NameConflict) {
        self.shared
            .name_conflict
            .store(rule.as_u8(), Ordering::Relaxed);
    }

    pub fn set_retry_policy(&self, policy: RetryPolicy) {
        *self.shared.retry_policy.lock().unwrap() = policy;
    }
}

impl Default for QueueManager {
    fn default() -> Self {
        Self::new()
    }
}

// ── background loop ───────────────────────────────────────────────────────────

async fn aggregator(shared: Arc<Shared>) {
    let mut ticker = tokio::time::interval(TICK);
    let mut last = Instant::now();
    let mut ticks: u32 = 0;
    loop {
        ticker.tick().await;
        let now = Instant::now();
        let dt = (now - last).as_secs_f64().max(0.001);
        last = now;
        ticks = ticks.wrapping_add(1);

        // snapshot per-segment counters + retry counts of running downloads
        let snaps: Vec<(String, Vec<u64>, u32)> = {
            let active = shared.active.lock().unwrap();
            active
                .iter()
                .map(|(id, a)| {
                    (
                        id.clone(),
                        a.seg_done
                            .iter()
                            .map(|c| c.load(Ordering::Relaxed))
                            .collect(),
                        a.retries.load(Ordering::Relaxed),
                    )
                })
                .collect()
        };
        let segmented = snaps.iter().any(|(_, segs, _)| !segs.is_empty());

        let mut emits = Vec::new();
        {
            let mut inner = shared.inner.write().unwrap();
            for (id, segs, retries) in &snaps {
                let Some(item) = inner.items.get_mut(id) else {
                    continue;
                };
                item.retry_count = *retries;
                // HLS has no segment counters; run_hls reports its own bytes
                if segs.is_empty() || !matches!(item.status, DownloadStatus::Downloading) {
                    continue;
                }
                let done: u64 = segs.iter().sum();
                let speed = (done.saturating_sub(item.downloaded_bytes) as f64 / dt).round() as u64;
                item.downloaded_bytes = done;
                item.speed_bps = speed;
                if speed > item.peak_bps {
                    item.peak_bps = speed;
                }
                for (i, s) in item.segments.iter_mut().enumerate() {
                    if let Some(&d) = segs.get(i) {
                        s.downloaded_bytes = d;
                    }
                }
                push_history(&mut item.speed_history, speed);
                emits.push(progress_of(item));
            }
        }

        schedule(&shared);

        // re-evaluate off-peak hours (~1×/s) so crossing an edge flips the
        // effective rate, and starts or stops scheduled downloads, on its own
        if ticks.is_multiple_of(4) {
            apply_effective_limit(&shared);
            hold_scheduled(&shared);
        }

        for p in emits {
            emit(&shared, p);
        }

        // checkpoint live segment offsets so a crash resumes near where it left off
        if ticks.is_multiple_of(CHECKPOINT_TICKS) && segmented {
            schedule_persist(&shared);
        }
    }
}

/// Promote queued → running up to the simultaneous cap (oldest first).
/// Scheduled downloads wait while off-peak hours are closed.
fn schedule(shared: &Arc<Shared>) {
    if shared.network_hold.load(Ordering::Relaxed) {
        return;
    }
    let max = shared.max_simultaneous.load(Ordering::Relaxed) as usize;
    let off_peak = in_off_peak(shared);
    let to_start: Vec<String> = {
        let inner = shared.inner.read().unwrap();
        let running = inner
            .items
            .values()
            .filter(|i| matches!(i.status, DownloadStatus::Downloading))
            .count();
        let mut slots = max.saturating_sub(running);
        let mut ids = Vec::new();
        if slots > 0 {
            for id in inner.order.iter().rev() {
                if slots == 0 {
                    break;
                }
                if let Some(it) = inner.items.get(id) {
                    if matches!(it.status, DownloadStatus::Queued) && (off_peak || !it.scheduled) {
                        ids.push(id.clone());
                        slots -= 1;
                    }
                }
            }
        }
        ids
    };
    for id in to_start {
        start_download(shared.clone(), id);
    }
}

/// Send scheduled downloads that are running outside off-peak hours back to
/// waiting. They stay queued, so the next off-peak hours start them again.
fn hold_scheduled(shared: &Arc<Shared>) {
    if in_off_peak(shared) {
        return;
    }
    hold_running(shared, |it| it.scheduled);
}

/// Send the running downloads `which` picks back to waiting: queued, so they
/// start again once nothing holds them.
fn hold_running(shared: &Arc<Shared>, which: impl Fn(&DownloadItem) -> bool) {
    let held: Vec<String> = {
        let mut inner = shared.inner.write().unwrap();
        inner
            .items
            .values_mut()
            .filter(|it| which(it) && matches!(it.status, DownloadStatus::Downloading))
            .map(|it| {
                // queued before the cancel, so the run's exit leaves it waiting
                it.status = DownloadStatus::Queued;
                it.speed_bps = 0;
                it.id.clone()
            })
            .collect()
    };
    if held.is_empty() {
        return;
    }
    {
        let active = shared.active.lock().unwrap();
        for id in &held {
            if let Some(a) = active.get(id) {
                a.cancel.cancel();
            }
        }
    }
    for id in &held {
        emit_item(shared, id);
    }
    schedule_persist(shared);
}

/// Push the effective limiter rate: unthrottled during off-peak hours when
/// they run at full speed, otherwise the user's configured `speed_limit`.
fn apply_effective_limit(shared: &Shared) {
    let eff = if shared.off_peak_full_speed.load(Ordering::Relaxed) && in_off_peak(shared) {
        0
    } else {
        shared.speed_limit.load(Ordering::Relaxed)
    };
    shared.limiter.set_rate(eff);
}

/// Whether the current local wall-clock time falls in off-peak hours.
fn in_off_peak(shared: &Shared) -> bool {
    let now = chrono::Local::now();
    window_open(
        now.weekday().num_days_from_monday(),
        now.hour() as u16 * 60 + now.minute() as u16,
        shared.off_peak_start_min.load(Ordering::Relaxed),
        shared.off_peak_end_min.load(Ordering::Relaxed),
        shared.off_peak_days.load(Ordering::Relaxed),
    )
}

/// Whether hours `[start, end)` are open at minute `mins` of `day` (0 = Monday).
/// `start > end` wraps past midnight (e.g. 23:00–07:00); `start == end` never
/// opens. `days` (bit 0 = Monday) picks the days the hours begin on, so with
/// only Friday set, 23:00–07:00 runs from Friday night into Saturday morning.
fn window_open(day: u32, mins: u16, start: u16, end: u16, days: u8) -> bool {
    let begins_on = |d: u32| days & (1 << (d % 7)) != 0;
    if start == end {
        false
    } else if start < end {
        mins >= start && mins < end && begins_on(day)
    } else if mins >= start {
        begins_on(day)
    } else {
        // after midnight: these hours began the day before
        mins < end && begins_on(day + 6)
    }
}

fn start_download(shared: Arc<Shared>, id: String) {
    let cancel = CancellationToken::new();
    let retry = Retry::new(*shared.retry_policy.lock().unwrap());
    {
        let mut active = shared.active.lock().unwrap();
        if active.contains_key(&id) {
            return; // already running
        }
        active.insert(
            id.clone(),
            Active {
                cancel: cancel.clone(),
                seg_done: Vec::new(),
                retries: retry.count.clone(),
            },
        );
    }
    {
        let mut inner = shared.inner.write().unwrap();
        match inner.items.get_mut(&id) {
            // still waiting: a pause or a hold since `schedule` picked it keeps it
            // stopped
            Some(it)
                if matches!(it.status, DownloadStatus::Queued)
                    && !shared.network_hold.load(Ordering::Relaxed) =>
            {
                it.status = DownloadStatus::Downloading;
                it.retry_count = 0;
                it.link_expired = false;
            }
            _ => {
                shared.active.lock().unwrap().remove(&id);
                return;
            }
        }
    }
    emit_item(&shared, &id);
    let s = shared.clone();
    shared
        .rt
        .spawn(async move { run_download(s, id, cancel, retry).await });
}

async fn run_download(shared: Arc<Shared>, id: String, cancel: CancellationToken, retry: Retry) {
    let result = run_download_inner(&shared, &id, &cancel, &retry).await;

    // temp to delete after releasing the lock (failure that wrote nothing)
    let mut cleanup_temp: Option<PathBuf> = None;
    // dest of a freshly completed file → hash it once the item is visibly done
    let mut completed_dest: Option<PathBuf> = None;
    {
        let mut inner = shared.inner.write().unwrap();
        if let Some(item) = inner.items.get_mut(&id) {
            item.speed_bps = 0;
            item.retry_count = retry.count.load(Ordering::Relaxed);
            if cancel.is_cancelled() {
                if matches!(item.status, DownloadStatus::Downloading) {
                    item.status = DownloadStatus::Paused;
                }
            } else {
                match &result {
                    Ok(()) => {
                        item.status = DownloadStatus::Completed;
                        item.error = None;
                        item.completed_at_ms = Some(chrono::Utc::now().timestamp_millis());
                        if item.total_bytes > 0 {
                            item.downloaded_bytes = item.total_bytes;
                        }
                        for s in &mut item.segments {
                            s.downloaded_bytes = s.end_byte.saturating_sub(s.start_byte);
                        }
                        completed_dest = Some(PathBuf::from(&item.dest_path));
                    }
                    Err(e) => {
                        item.status = DownloadStatus::Error;
                        item.error = Some(describe(e));
                        item.link_expired = needs_new_link(e);
                        // no bytes written → drop temp
                        if item.downloaded_bytes == 0 {
                            cleanup_temp = Some(temp_path(&PathBuf::from(&item.dest_path)));
                        }
                    }
                }
            }
        }
    }

    shared.active.lock().unwrap().remove(&id);
    if let Some(temp) = cleanup_temp {
        let _ = tokio::fs::remove_file(temp).await;
    }
    emit_item(&shared, &id);
    schedule(&shared);
    schedule_persist(&shared);

    // integrity pass runs after the item already reads Completed, so a slow hash
    // on a large file doesn't stall the UI at "downloading 100%".
    if let Some(dest) = completed_dest {
        compute_checksum(&shared, &id, &dest).await;
        // tell the UI, which shows the checksum beside the finished file
        emit_item(&shared, &id);
        schedule_persist(&shared);
    }
}

/// Hash the finished file (off the async pool) and, if an expected digest was
/// supplied, record whether it matched. Best-effort: a read error just leaves
/// the checksum unset.
async fn compute_checksum(shared: &Arc<Shared>, id: &str, dest: &Path) {
    let expected = {
        let inner = shared.inner.read().unwrap();
        inner
            .items
            .get(id)
            .and_then(|it| it.expected_checksum.clone())
    };
    let algo = match expected.as_deref() {
        Some(e) => HashAlgo::for_expected(e),
        None => HashAlgo::Sha256,
    };
    let path = dest.to_path_buf();
    let computed = match tokio::task::spawn_blocking(move || hash_file(&path, algo)).await {
        Ok(Ok(h)) => h,
        _ => return,
    };

    let mut inner = shared.inner.write().unwrap();
    if let Some(it) = inner.items.get_mut(id) {
        if let Some(exp) = &expected {
            it.checksum_verified = Some(exp.trim().eq_ignore_ascii_case(&computed));
        }
        it.checksum_algo = Some(algo.label().to_string());
        it.checksum = Some(computed);
    }
}

async fn run_download_inner(
    shared: &Arc<Shared>,
    id: &str,
    cancel: &CancellationToken,
    retry: &Retry,
) -> Result<()> {
    let kind = {
        let inner = shared.inner.read().unwrap();
        inner
            .items
            .get(id)
            .map(|it| it.kind)
            .unwrap_or(DownloadKind::Http)
    };
    if kind == DownloadKind::Hls {
        return run_hls(shared, id, cancel, retry).await;
    }

    let (url, dest, base, total, mut segments, planned, kept, connections, headers) = {
        let inner = shared.inner.read().unwrap();
        let it = inner
            .items
            .get(id)
            .ok_or_else(|| anyhow::anyhow!("download {id} not found"))?;
        (
            it.url.clone(),
            PathBuf::from(&it.dest_path),
            base_dir(it),
            it.total_bytes,
            it.segments.clone(),
            !it.segments.is_empty(),
            it.downloaded_bytes > 0,
            it.connections,
            build_headers(&it.headers),
        )
    };
    // with nothing kept, plan afresh: a plan made when the link failed may be
    // sized from an error page
    let is_resume = total > 0 && planned && kept;
    let mut dest = dest;
    let mut temp = temp_path(&dest);

    if is_resume && !tokio::fs::try_exists(&temp).await.unwrap_or(false) {
        // the partial file is gone: start over under the same plan
        for s in &mut segments {
            s.downloaded_bytes = 0;
        }
        prepare_destination(&temp, total).await?;
    }

    if !is_resume {
        let connections = if planned {
            // drop the earlier plan's empty partial file, or this plan's name
            // becomes "file (1).ext"; its segment count may be the error page's
            let _ = tokio::fs::remove_file(&temp).await;
            shared.max_connections.load(Ordering::Relaxed)
        } else {
            connections
        };
        let stall = retry.policy.stall_timeout;
        let plan = retry
            .run(cancel, || async {
                within(stall, fetch_plan(&shared.http, &url, connections, &headers)).await?
            })
            .await?;
        let rules = save_rules(shared, id);
        let filename = rules
            .chosen_name
            .or_else(|| {
                plan.filename
                    .as_deref()
                    .map(sanitize_filename)
                    .filter(|n| !n.is_empty())
            })
            .unwrap_or_else(|| filename_of(&dest));
        let ftype = classify(&filename, plan.mime_type.as_deref());

        // route into a category subfolder of the base dir when enabled
        dest = if shared.categorize.load(Ordering::Relaxed) && !rules.folder_chosen {
            base.join(category_folder(&ftype)).join(&filename)
        } else {
            base.join(&filename)
        };
        if let Some(parent) = dest.parent() {
            let _ = tokio::fs::create_dir_all(parent).await;
        }

        dest = match place(&dest, rules.on_conflict)? {
            Placement::Write(d) => d,
            Placement::Skip(d) => {
                let size = tokio::fs::metadata(&d).await.map(|m| m.len()).unwrap_or(0);
                let mut inner = shared.inner.write().unwrap();
                if let Some(it) = inner.items.get_mut(id) {
                    it.total_bytes = size;
                    it.downloaded_bytes = size;
                    it.resumable = plan.resumable;
                    it.mime_type = plan.mime_type.clone();
                    it.segments = vec![];
                    it.file_type = ftype;
                    it.filename = filename_of(&d);
                    it.dest_path = d.to_string_lossy().to_string();
                    it.skipped = true;
                }
                return Ok(());
            }
        };
        temp = temp_path(&dest);

        {
            let mut inner = shared.inner.write().unwrap();
            if let Some(it) = inner.items.get_mut(id) {
                it.total_bytes = plan.total;
                it.resumable = plan.resumable;
                it.mime_type = plan.mime_type.clone();
                it.segments = plan.segments.clone();
                it.connections = plan.segments.len() as u8;
                it.file_type = ftype;
                it.filename = filename_of(&dest);
                it.dest_path = dest.to_string_lossy().to_string();
            }
        }
        prepare_destination(&temp, plan.total).await?;
        segments = plan.segments;
    }

    // seed counters from bytes already on disk (resume)
    let counters: Vec<Arc<AtomicU64>> = segments
        .iter()
        .map(|s| Arc::new(AtomicU64::new(s.downloaded_bytes)))
        .collect();
    if let Some(a) = shared.active.lock().unwrap().get_mut(id) {
        a.seg_done = counters.clone();
    }

    let result = run_segments(
        &shared.http,
        shared.limiter.clone(),
        &url,
        &temp,
        &segments,
        &counters,
        &headers,
        cancel.clone(),
        retry,
    )
    .await;

    persist_progress(shared, id, &counters);
    result?;

    if cancel.is_cancelled() {
        return Ok(()); // paused; keep partial for resume
    }
    finalize(&temp, &dest).await?;
    Ok(())
}

// ── HLS pipeline ────────────────────────────────────────────────────────────

/// Download an HLS (M3U8) stream: fetch the playlist (resolving a master to its
/// highest-bitrate variant), download + AES-128-decrypt its media segments into
/// a temp file, then the same for its sound when that is a separate stream, and
/// save the result as one MP4. Segments commit strictly in order, video first,
/// so each temp file is always a clean prefix — resume re-fetches the playlist
/// and continues from `segment_done`. Progress is tracked here directly (the
/// item is not registered with the byte aggregator), so `downloaded_bytes`
/// always equals the bytes committed to both files (the exact resume anchor).
async fn run_hls(
    shared: &Arc<Shared>,
    id: &str,
    cancel: &CancellationToken,
    retry: &Retry,
) -> Result<()> {
    let (playlist_url, dest, root, headers, bytes, done, connections, known) = {
        let inner = shared.inner.read().unwrap();
        let it = inner
            .items
            .get(id)
            .ok_or_else(|| anyhow::anyhow!("download {id} not found"))?;
        (
            it.url.clone(),
            PathBuf::from(&it.dest_path),
            base_dir(it),
            build_headers(&it.headers),
            it.downloaded_bytes,
            it.segment_done,
            it.connections.max(1) as usize,
            Some(it.segment_total).filter(|&n| n > 0),
        )
    };
    let fetch = Fetcher {
        client: &shared.http,
        headers: &headers,
        retry,
        cancel,
    };

    let base = Url::parse(&playlist_url).map_err(|e| anyhow::anyhow!("bad playlist url: {e}"))?;
    let stream = fetch_stream(&fetch, &base, known).await?;
    for media in [Some(&stream.video), stream.audio.as_ref()]
        .into_iter()
        .flatten()
    {
        check_downloadable(media)?;
    }
    let total = stream.parts();
    let video_parts = stream.video.segments.len() as u32;

    // Resolve output path on the first run (categorize, name rule).
    let dest = if known.is_none() {
        let rules = save_rules(shared, id);
        let mut d = with_extension(&dest, "mp4");
        if shared.categorize.load(Ordering::Relaxed) && !rules.folder_chosen {
            d = root.join(category_folder("video")).join(filename_of(&d));
        }
        if let Some(parent) = d.parent() {
            let _ = tokio::fs::create_dir_all(parent).await;
        }
        let (d, skip) = match place(&d, rules.on_conflict)? {
            Placement::Write(d) => (d, false),
            Placement::Skip(d) => (d, true),
        };
        let size = if skip { file_len(&d).await } else { 0 };
        {
            let mut inner = shared.inner.write().unwrap();
            if let Some(it) = inner.items.get_mut(id) {
                it.dest_path = d.to_string_lossy().to_string();
                it.filename = filename_of(&d);
                it.segment_total = total;
                if skip {
                    it.segment_done = total;
                    it.total_bytes = size;
                    it.downloaded_bytes = size;
                    it.skipped = true;
                }
            }
        }
        if skip {
            return Ok(());
        }
        emit_item(shared, id);
        d
    } else {
        dest
    };
    let temp = temp_path(&dest);
    let audio_temp = side_path(&dest, Side::Audio);

    // What is already on disk. A file shorter than what was committed to it, or
    // a playlist that has changed length, starts over.
    let (mut video_from, mut audio_from) = (Part::default(), Part::default());
    if known == Some(total) {
        let video_len = file_len(&temp).await;
        if done <= video_parts {
            if video_len >= bytes {
                video_from = Part { done, bytes };
            }
        } else if video_len > 0 && bytes >= video_len {
            video_from = Part {
                done: video_parts,
                bytes: video_len,
            };
            let audio = Part {
                done: done - video_parts,
                bytes: bytes - video_len,
            };
            if file_len(&audio_temp).await >= audio.bytes {
                audio_from = audio;
            }
        }
    } else if let Some(it) = shared.inner.write().unwrap().items.get_mut(id) {
        it.segment_total = total;
    }

    let run = HlsRun {
        shared,
        id,
        fetch: &fetch,
        cancel,
        connections,
    };
    let video = run
        .fetch_parts(&stream.video, &temp, video_from, |p| {
            let video = p.bytes / p.done.max(1) as u64 * video_parts as u64;
            // its sound isn't measured yet; a twelfth is about usual
            let sound = stream.audio.as_ref().map_or(0, |_| video / 12);
            (p, video + sound)
        })
        .await?;
    if let Some(audio) = &stream.audio {
        if cancel.is_cancelled() {
            return Ok(());
        }
        let audio_parts = audio.segments.len() as u64;
        run.fetch_parts(audio, &audio_temp, audio_from, |p| {
            let whole = Part {
                done: video.done + p.done,
                bytes: video.bytes + p.bytes,
            };
            let sound = p.bytes / p.done.max(1) as u64 * audio_parts;
            (whole, video.bytes + sound)
        })
        .await?;
    }
    if cancel.is_cancelled() {
        return Ok(()); // paused; committed prefix + segment_done persisted for resume
    }

    {
        let mut inner = shared.inner.write().unwrap();
        if let Some(it) = inner.items.get_mut(id) {
            it.total_bytes = it.downloaded_bytes;
            it.speed_bps = 0;
        }
    }
    emit_item(shared, id);
    let Some(saved) = save_stream(shared, id, &dest, stream.audio.is_some(), cancel).await? else {
        return Ok(()); // paused; the parts stay for resume
    };
    let size = file_len(&saved).await;
    let mut inner = shared.inner.write().unwrap();
    if let Some(it) = inner.items.get_mut(id) {
        it.dest_path = saved.to_string_lossy().to_string();
        it.filename = filename_of(&saved);
        it.total_bytes = size;
        it.downloaded_bytes = size;
    }
    Ok(())
}

async fn file_len(path: &Path) -> u64 {
    tokio::fs::metadata(path).await.map_or(0, |m| m.len())
}

/// How much of a stream is on disk: whole segments, and the bytes they came to.
#[derive(Debug, Clone, Copy, Default)]
struct Part {
    done: u32,
    bytes: u64,
}

/// One run of an HLS download.
struct HlsRun<'a> {
    shared: &'a Arc<Shared>,
    id: &'a str,
    fetch: &'a Fetcher<'a>,
    cancel: &'a CancellationToken,
    connections: usize,
}

impl HlsRun<'_> {
    /// Download the segments of `media` after `from` onto the end of `path`.
    /// `overall` turns this file's progress into the download's, with an
    /// estimate of its whole size. Returns early, without an error, on a pause.
    async fn fetch_parts(
        &self,
        media: &hls::MediaPlaylist,
        path: &Path,
        from: Part,
        overall: impl Fn(Part) -> (Part, u64),
    ) -> Result<Part> {
        let (shared, id) = (self.shared, self.id);
        let mut at = from;
        {
            let (whole, _) = overall(at);
            let mut inner = shared.inner.write().unwrap();
            if let Some(it) = inner.items.get_mut(id) {
                it.segment_done = whole.done;
                it.downloaded_bytes = whole.bytes;
            }
        }
        if at.done as usize >= media.segments.len() {
            return Ok(at);
        }

        // Pre-fetch distinct AES-128 keys (usually one for the whole playlist).
        let keys = fetch_keys(self.fetch, media).await?;
        let file = if at.done > 0 {
            let mut f = OpenOptions::new().write(true).open(path).await?;
            f.set_len(at.bytes).await?;
            f.seek(SeekFrom::Start(at.bytes)).await?;
            f
        } else {
            File::create(path).await?
        };
        let mut writer = BufWriter::with_capacity(256 * 1024, file);

        // Owned tasks, so the stream yields owned values — a closure returning a
        // future that borrows its reference argument hits a higher-ranked-lifetime
        // limitation.
        let tasks = segment_tasks(media, at.done as usize, &keys);
        let (fetch, limiter) = (self.fetch, &*shared.limiter);
        // Bounded-concurrency, order-preserving segment download → ordered append.
        let mut stream = futures::stream::iter(tasks)
            .map(|t| async move { fetch.segment(limiter, &t).await })
            .buffered(self.connections);

        let mut last = Instant::now();
        let mut last_bytes = at.bytes;
        let mut since_persist: u32 = 0;
        loop {
            let bytes = tokio::select! {
                biased;
                // pause: stop pulling; dropping `stream` aborts in-flight segment fetches
                _ = self.cancel.cancelled() => break,
                next = stream.next() => match next {
                    None => break,
                    Some(r) => r?,
                },
            };
            writer.write_all(&bytes).await?;
            writer.flush().await?; // durable prefix before recording the commit
            at.bytes += bytes.len() as u64;
            at.done += 1;

            let now = Instant::now();
            let dt = (now - last).as_secs_f64();
            let emit = dt >= 0.25;
            {
                let (whole, estimate) = overall(at);
                let mut inner = shared.inner.write().unwrap();
                if let Some(it) = inner.items.get_mut(id) {
                    it.downloaded_bytes = whole.bytes;
                    it.segment_done = whole.done;
                    it.total_bytes = estimate;
                    if emit {
                        let speed = ((at.bytes - last_bytes) as f64 / dt).round() as u64;
                        it.speed_bps = speed;
                        if speed > it.peak_bps {
                            it.peak_bps = speed;
                        }
                        push_history(&mut it.speed_history, speed);
                    }
                }
            }
            if emit {
                emit_item(shared, id);
                last = now;
                last_bytes = at.bytes;
                since_persist += 1;
                if since_persist >= 20 {
                    schedule_persist(shared);
                    since_persist = 0;
                }
            }
        }
        Ok(at)
    }
}

/// Turn the downloaded parts of the stream for `dest` into the finished file:
/// an MP4, with the separate sound joined in. A stream whose formats can't go in
/// one is kept as it came, with any separate sound in a file beside it. Returns
/// where the file is, or `None` when paused.
async fn save_stream(
    shared: &Shared,
    id: &str,
    dest: &Path,
    has_audio: bool,
    cancel: &CancellationToken,
) -> Result<Option<PathBuf>> {
    let temp = temp_path(dest);
    let audio_temp = side_path(dest, Side::Audio);
    let format = stream_format(&temp).await;
    // `.ts`: planned by a version that saved streams as they came
    let wants_mp4 = dest.extension().is_some_and(|e| e == "mp4");
    if !has_audio && (format == "mp4" || !wants_mp4) {
        finalize(&temp, dest).await?;
        return Ok(Some(dest.to_path_buf()));
    }

    let joined = side_path(dest, Side::Joined);
    let result = {
        let (video, out, cancel) = (temp.clone(), joined.clone(), cancel.clone());
        let audio = has_audio.then(|| audio_temp.clone());
        tokio::task::spawn_blocking(move || {
            mux::to_mp4(&video, audio.as_deref(), &out, || cancel.is_cancelled())
        })
        .await?
    };
    if result.is_err() {
        let _ = tokio::fs::remove_file(&joined).await;
    }
    match result {
        Ok(()) => {
            finalize(&joined, dest).await?;
            let _ = tokio::fs::remove_file(&temp).await;
            let _ = tokio::fs::remove_file(&audio_temp).await;
            return Ok(Some(dest.to_path_buf()));
        }
        Err(MuxError::Cancelled) => return Ok(None),
        // the parts stay, so trying again (after making room, say) only joins them
        Err(MuxError::Io(e)) if has_audio => return Err(e.into()),
        Err(_) => {}
    }

    let rule = match save_rules(shared, id).on_conflict {
        NameConflict::Skip => NameConflict::Rename,
        rule => rule,
    };
    if has_audio {
        let stem = dest.file_stem().unwrap_or_default().to_string_lossy();
        let ext = match stream_format(&audio_temp).await {
            "mp4" => "m4a",
            other => other,
        };
        let beside = dest.with_file_name(format!("{stem} (audio).{ext}"));
        keep_as(&audio_temp, &beside, rule).await?;
    }
    if format == "mp4" {
        finalize(&temp, dest).await?;
        return Ok(Some(dest.to_path_buf()));
    }
    keep_as(&temp, &with_extension(dest, format), rule)
        .await
        .map(Some)
}

/// The extension that fits what a stream's segments came to.
async fn stream_format(path: &Path) -> &'static str {
    let path = path.to_path_buf();
    tokio::task::spawn_blocking(move || mux::extension_of(&path))
        .await
        .unwrap_or("ts")
}

/// Move `from` to a name as close to `dest` as `rule` allows.
async fn keep_as(from: &Path, dest: &Path, rule: NameConflict) -> Result<PathBuf> {
    let (Placement::Write(d) | Placement::Skip(d)) = place(dest, rule)?;
    let claim = temp_path(&d);
    tokio::fs::rename(from, &claim).await?;
    finalize(&claim, &d).await?;
    Ok(d)
}

/// A stream's playlists.
struct Stream {
    video: hls::MediaPlaylist,
    /// Its sound, when that is a stream of its own.
    audio: Option<hls::MediaPlaylist>,
}

impl Stream {
    fn parts(&self) -> u32 {
        let audio = self.audio.as_ref().map_or(0, |a| a.segments.len());
        (self.video.segments.len() + audio) as u32
    }
}

/// Fetch the playlist and resolve a master to its best variant and its sound.
/// `known` is how many parts the download was planned with, if it was.
async fn fetch_stream(fetch: &Fetcher<'_>, url: &Url, known: Option<u32>) -> Result<Stream> {
    let text = fetch.text(url).await?;
    let master = match hls::parse(&text, url)? {
        hls::Playlist::Media(video) => return Ok(Stream { video, audio: None }),
        hls::Playlist::Master(m) => m,
    };
    let (best, sound) = master
        .pick()
        .ok_or_else(|| anyhow::anyhow!("master playlist has no variants"))?;
    let mut stream = Stream {
        video: fetch_media(fetch, &best.url).await?,
        audio: None,
    };
    if let Some(sound) = sound {
        stream.audio = Some(fetch_media(fetch, sound).await?);
        // planned by a version that took the highest bitrate and left its
        // separate sound out: carry on with the same
        if known.is_some_and(|n| n != stream.parts()) {
            if let Some(v) = hls::pick_best(&master.variants) {
                let video = fetch_media(fetch, &v.url).await?;
                if known == Some(video.segments.len() as u32) {
                    return Ok(Stream { video, audio: None });
                }
            }
        }
    }
    Ok(stream)
}

async fn fetch_media(fetch: &Fetcher<'_>, url: &Url) -> Result<hls::MediaPlaylist> {
    let text = fetch.text(url).await?;
    match hls::parse(&text, url)? {
        hls::Playlist::Media(m) => Ok(m),
        hls::Playlist::Master(_) => bail!("nested master playlists are not supported"),
    }
}

fn check_downloadable(media: &hls::MediaPlaylist) -> Result<()> {
    if !media.endlist {
        bail!("live streams are not supported");
    }
    if media.segments.is_empty() {
        bail!("playlist has no media segments");
    }
    if media
        .segments
        .iter()
        .any(|s| matches!(&s.key, Some(k) if k.method == KeyMethod::SampleAes))
    {
        bail!("SAMPLE-AES encryption is not supported");
    }
    Ok(())
}

/// Pre-fetch each distinct AES-128 key (16 bytes), mapped by key URI.
async fn fetch_keys(
    fetch: &Fetcher<'_>,
    media: &hls::MediaPlaylist,
) -> Result<HashMap<String, [u8; 16]>> {
    let mut keys = HashMap::new();
    let mut used: Vec<&hls::KeyInfo> = Vec::new();
    used.extend(media.segments.iter().filter_map(|s| s.key.as_ref()));
    used.extend(media.inits.iter().filter_map(|i| i.key.as_ref()));
    for k in used {
        if k.method != KeyMethod::Aes128 {
            continue;
        }
        let uri = k
            .uri
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("AES-128 key has no URI"))?;
        let id = uri.as_str();
        if keys.contains_key(id) {
            continue;
        }
        let bytes = fetch.bytes(uri).await?;
        if bytes.len() != 16 {
            return Err(anyhow::anyhow!(
                "AES-128 key must be 16 bytes, got {}",
                bytes.len()
            ));
        }
        let mut arr = [0u8; 16];
        arr.copy_from_slice(&bytes);
        keys.insert(id.to_string(), arr);
    }
    Ok(keys)
}

/// Something to fetch whole: where it is and how to decrypt it.
#[derive(Clone)]
struct Piece {
    url: Url,
    range: Option<hls::ByteRange>,
    /// AES-128 key bytes and IV; `None` when unencrypted.
    key: Option<([u8; 16], [u8; 16])>,
}

/// One segment's download plan.
struct SegTask {
    /// Init segment to put before it: the first, or one unlike the last segment's.
    init: Option<Piece>,
    media: Piece,
}

fn segment_tasks(
    media: &hls::MediaPlaylist,
    from: usize,
    keys: &HashMap<String, [u8; 16]>,
) -> Vec<SegTask> {
    let key_of = |key: &Option<hls::KeyInfo>, seq: u64| {
        let k = key.as_ref()?;
        let bytes = keys.get(k.uri.as_ref()?.as_str())?;
        Some((*bytes, k.iv.unwrap_or_else(|| hls::derive_iv(seq))))
    };
    let mut last = from
        .checked_sub(1)
        .and_then(|i| media.segments.get(i)?.init);
    media.segments[from..]
        .iter()
        .map(|seg| {
            let init = seg.init.filter(|_| seg.init != last).map(|i| {
                let init = &media.inits[i];
                Piece {
                    url: init.url.clone(),
                    range: init.range,
                    key: key_of(&init.key, seg.seq),
                }
            });
            last = seg.init;
            SegTask {
                init,
                media: Piece {
                    url: seg.url.clone(),
                    range: seg.range,
                    key: key_of(&seg.key, seg.seq),
                },
            }
        })
        .collect()
}

/// HLS requests with the download's headers, retried through transient failures
/// and bounded by the stall timeout.
struct Fetcher<'a> {
    client: &'a Client,
    headers: &'a HeaderMap,
    retry: &'a Retry,
    cancel: &'a CancellationToken,
}

impl Fetcher<'_> {
    async fn text(&self, url: &Url) -> Result<String> {
        self.whole(url, |r| r.text()).await
    }

    async fn bytes(&self, url: &Url) -> Result<bytes::Bytes> {
        self.whole(url, |r| r.bytes()).await
    }

    /// Small body read in one go (playlist, key); the stall timeout
    /// bounds the whole request.
    async fn whole<T, F, Fut>(&self, url: &Url, read: F) -> Result<T>
    where
        F: Fn(reqwest::Response) -> Fut,
        Fut: std::future::Future<Output = reqwest::Result<T>>,
    {
        let stall = self.retry.policy.stall_timeout;
        self.retry
            .run(self.cancel, || async {
                within(stall, async {
                    let resp = self
                        .client
                        .get(url.clone())
                        .headers(self.headers.clone())
                        .send()
                        .await?
                        .error_for_status()?;
                    Ok::<T, anyhow::Error>(read(resp).await?)
                })
                .await?
            })
            .await
    }

    /// Download one media segment, after its init segment if it needs one.
    /// Cancellation is handled by the caller dropping the stream.
    async fn segment(&self, limiter: &RateLimiter, task: &SegTask) -> Result<Vec<u8>> {
        let Some(init) = &task.init else {
            return self.piece(limiter, &task.media).await;
        };
        let mut data = self.piece(limiter, init).await?;
        data.extend(self.piece(limiter, &task.media).await?);
        Ok(data)
    }

    /// Fetch a piece fully (rate-limited) and AES-128-decrypt it if it has a key.
    async fn piece(&self, limiter: &RateLimiter, piece: &Piece) -> Result<Vec<u8>> {
        let stall = self.retry.policy.stall_timeout;
        self.retry
            .run(self.cancel, || async {
                let mut req = self
                    .client
                    .get(piece.url.clone())
                    .headers(self.headers.clone());
                if let Some(r) = piece.range {
                    req = req.header(RANGE, format!("bytes={}-{}", r.start, r.start + r.len - 1));
                }
                let resp = within(stall, req.send()).await??.error_for_status()?;
                // a server without range support sends the whole file
                let partial = resp.status() == StatusCode::PARTIAL_CONTENT;
                let mut skip = piece.range.filter(|_| !partial).map_or(0, |r| r.start);
                let want = piece.range.map(|r| r.len);
                let mut stream = resp.bytes_stream();
                let mut buf = Vec::new();
                while let Some(chunk) = within(stall, stream.next()).await? {
                    let chunk = chunk?;
                    limiter.acquire(chunk.len() as u64).await;
                    let from = skip.min(chunk.len() as u64);
                    skip -= from;
                    buf.extend_from_slice(&chunk[from as usize..]);
                    if want.is_some_and(|n| buf.len() as u64 >= n) {
                        break;
                    }
                }
                if let Some(n) = want {
                    if (buf.len() as u64) < n {
                        return Err(FetchError::Truncated.into());
                    }
                    buf.truncate(n as usize);
                }
                match &piece.key {
                    Some((key, iv)) => hls::decrypt_segment(buf, key, iv),
                    None => Ok(buf),
                }
            })
            .await
    }
}

// ── link refresh ────────────────────────────────────────────────────────────

fn check_refreshable(status: &DownloadStatus) -> Result<()> {
    match status {
        DownloadStatus::Downloading => bail!("Pause the download before changing its link"),
        DownloadStatus::Completed => bail!("This download has already finished"),
        _ => Ok(()),
    }
}

/// Check that `url` serves the file `it` was downloading. Fails fast: this runs
/// while the user waits, so no retries.
async fn verify_same_file(
    shared: &Arc<Shared>,
    it: &DownloadItem,
    url: &str,
    headers: &[(String, String)],
) -> Result<()> {
    let policy = RetryPolicy {
        retries: 0,
        ..*shared.retry_policy.lock().unwrap()
    };
    let headers = build_headers(headers);
    match it.kind {
        DownloadKind::Http => {
            let info = within(
                policy.stall_timeout,
                probe_range(&shared.http, url, &headers),
            )
            .await??;
            // with nothing written there is no file to match; the run re-probes
            if it.downloaded_bytes == 0 {
                return Ok(());
            }
            if info.total_bytes > 0 && info.total_bytes != it.total_bytes {
                bail!(
                    "That link is a different file ({}; this download is {})",
                    fmt_size(info.total_bytes),
                    fmt_size(it.total_bytes)
                );
            }
            if it.segments.len() > 1 && !info.resumable {
                bail!("That link can't resume a partial download: the server ignores byte ranges");
            }
        }
        DownloadKind::Hls => {
            let base = Url::parse(url).map_err(|e| anyhow::anyhow!("Bad playlist link: {e}"))?;
            let (retry, cancel) = (Retry::new(policy), CancellationToken::new());
            let fetch = Fetcher {
                client: &shared.http,
                headers: &headers,
                retry: &retry,
                cancel: &cancel,
            };
            let known = Some(it.segment_total).filter(|&n| n > 0);
            let n = fetch_stream(&fetch, &base, known).await?.parts();
            if it.segment_total > 0 && n != it.segment_total {
                bail!(
                    "That playlist has {n} segments; this download has {}",
                    it.segment_total
                );
            }
        }
    }
    Ok(())
}

/// Binary units, as the app shows sizes.
fn fmt_size(n: u64) -> String {
    const UNITS: [&str; 4] = ["KB", "MB", "GB", "TB"];
    if n < 1024 {
        return format!("{n} B");
    }
    let mut v = n as f64 / 1024.0;
    let mut i = 0;
    while v >= 1024.0 && i < UNITS.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    format!("{v:.1} {}", UNITS[i])
}

/// Write counters back into the item so resume continues from the right offsets.
fn persist_progress(shared: &Shared, id: &str, counters: &[Arc<AtomicU64>]) {
    let mut inner = shared.inner.write().unwrap();
    if let Some(it) = inner.items.get_mut(id) {
        let mut total = 0u64;
        for (i, s) in it.segments.iter_mut().enumerate() {
            if let Some(c) = counters.get(i) {
                let d = c.load(Ordering::Relaxed);
                s.downloaded_bytes = d;
                total += d;
            }
        }
        it.downloaded_bytes = total;
    }
}

// ── persistence ───────────────────────────────────────────────────────────────

/// Persist the current list off the calling thread; no-op without a store path.
fn schedule_persist(shared: &Arc<Shared>) {
    if shared.store.is_none() {
        return;
    }
    let s = shared.clone();
    shared.rt.spawn_blocking(move || persist_now(&s));
}

/// Snapshot the list under the persist lock and write it atomically. Snapshotting
/// inside the lock means the last writer always captures the freshest state.
fn persist_now(shared: &Shared) {
    let Some(path) = shared.store.as_ref() else {
        return;
    };
    let _guard = shared.persist_lock.lock().unwrap();
    let items = {
        let inner = shared.inner.read().unwrap();
        collect_for_persist(&inner)
    };
    let _ = store::save(path, &items);
}

/// Items to persist, in display order, capping completed history to the most
/// recent `HISTORY_CAP` (order is newest-first, so the oldest are dropped).
fn collect_for_persist(inner: &Inner) -> Vec<DownloadItem> {
    let mut completed = 0usize;
    let mut out = Vec::with_capacity(inner.order.len());
    for id in &inner.order {
        let Some(it) = inner.items.get(id) else {
            continue;
        };
        if matches!(it.status, DownloadStatus::Completed) {
            if completed >= HISTORY_CAP {
                continue;
            }
            completed += 1;
        }
        out.push(it.clone());
    }
    out
}

/// Load persisted items, normalising transient state: interrupted downloads
/// (`Downloading`) become `Paused` so the user resumes them deliberately, or
/// `Queued` when scheduled, since those run unattended. Live speed is cleared.
/// Display order follows the persisted sequence.
fn load_items(path: &Path) -> Inner {
    let mut items = HashMap::new();
    let mut order = Vec::new();
    for mut it in store::load(path) {
        if items.contains_key(&it.id) {
            continue;
        }
        it.speed_bps = 0;
        if matches!(it.status, DownloadStatus::Downloading) {
            it.status = if it.scheduled {
                DownloadStatus::Queued
            } else {
                DownloadStatus::Paused
            };
        }
        order.push(it.id.clone());
        items.insert(it.id.clone(), it);
    }
    Inner { items, order }
}

// ── helpers ───────────────────────────────────────────────────────────────────

fn emit(shared: &Shared, p: DownloadProgress) {
    if let Some(emit) = shared.sink.lock().unwrap().as_ref() {
        emit(p);
    }
}

fn emit_item(shared: &Shared, id: &str) {
    let p = {
        let inner = shared.inner.read().unwrap();
        inner.items.get(id).map(progress_of)
    };
    if let Some(p) = p {
        emit(shared, p);
    }
}

fn progress_of(it: &DownloadItem) -> DownloadProgress {
    DownloadProgress {
        id: it.id.clone(),
        downloaded_bytes: it.downloaded_bytes,
        total_bytes: it.total_bytes,
        speed_bps: it.speed_bps,
        status: it.status.clone(),
    }
}

fn push_history(h: &mut Vec<u64>, v: u64) {
    if h.len() >= HISTORY_LEN {
        h.remove(0);
    }
    h.push(v);
}

/// A new HTTP download, not yet queued. A `save.folder` replaces `dest_dir`,
/// with no category subfolder.
#[allow(clippy::too_many_arguments)]
fn http_item(
    url: String,
    dest_dir: String,
    connections: u8,
    headers: Vec<(String, String)>,
    expected_checksum: Option<String>,
    scheduled: bool,
    save: SaveAs,
) -> DownloadItem {
    let chosen_name = save.filename.as_deref().and_then(clean_name);
    let filename = chosen_name
        .clone()
        .unwrap_or_else(|| filename_from_url(&url));
    let (dest_dir, folder_chosen) = chosen_folder(dest_dir, save.folder);
    let host = host_of(&url);
    // the Settings count is a default; the Add dialog may pick above it
    let conns = connections.clamp(1, MAX_CONNECTIONS);
    DownloadItem {
        id: Uuid::new_v4().to_string(),
        url,
        filename: filename.clone(),
        dest_path: join_path(&dest_dir, &filename),
        dest_dir,
        total_bytes: 0,
        downloaded_bytes: 0,
        speed_bps: 0,
        peak_bps: 0,
        status: DownloadStatus::Queued,
        connections: conns,
        segments: vec![],
        speed_history: vec![0; HISTORY_LEN],
        added_at_ms: chrono::Utc::now().timestamp_millis(),
        mime_type: None,
        resumable: false,
        host,
        file_type: classify(&filename, None),
        error: None,
        completed_at_ms: None,
        headers,
        expected_checksum: expected_checksum.filter(|s| !s.trim().is_empty()),
        checksum: None,
        checksum_algo: None,
        checksum_verified: None,
        kind: DownloadKind::Http,
        segment_total: 0,
        segment_done: 0,
        retry_count: 0,
        scheduled,
        link_expired: false,
        chosen_name,
        folder_chosen,
        on_conflict: save.on_conflict,
        skipped: false,
        move_to: save.move_to,
    }
}

/// A new HLS download, not yet queued. A chosen name replaces `title`; its
/// extension still follows the stream.
fn hls_item(
    url: String,
    dest_dir: String,
    headers: Vec<(String, String)>,
    title: Option<String>,
    scheduled: bool,
    save: SaveAs,
    connections: u8,
) -> DownloadItem {
    let named = save
        .filename
        .as_deref()
        .and_then(clean_name)
        .map(|n| stream_stem(&n).to_string());
    let filename = hls_filename(&url, named.as_deref().or(title.as_deref()));
    let (dest_dir, folder_chosen) = chosen_folder(dest_dir, save.folder);
    let host = host_of(&url);
    DownloadItem {
        id: Uuid::new_v4().to_string(),
        url,
        filename: filename.clone(),
        dest_path: join_path(&dest_dir, &filename),
        dest_dir,
        total_bytes: 0,
        downloaded_bytes: 0,
        speed_bps: 0,
        peak_bps: 0,
        status: DownloadStatus::Queued,
        connections,
        segments: vec![],
        speed_history: vec![0; HISTORY_LEN],
        added_at_ms: chrono::Utc::now().timestamp_millis(),
        mime_type: Some("application/vnd.apple.mpegurl".into()),
        resumable: true,
        host,
        file_type: "video".into(),
        error: None,
        completed_at_ms: None,
        headers,
        expected_checksum: None,
        checksum: None,
        checksum_algo: None,
        checksum_verified: None,
        kind: DownloadKind::Hls,
        segment_total: 0,
        segment_done: 0,
        retry_count: 0,
        scheduled,
        link_expired: false,
        chosen_name: None,
        folder_chosen,
        on_conflict: save.on_conflict,
        skipped: false,
        move_to: save.move_to,
    }
}

/// An absolute http(s) link with a host.
fn is_web_link(url: &str) -> bool {
    Url::parse(url).is_ok_and(|u| matches!(u.scheme(), "http" | "https") && u.has_host())
}

fn host_of(url: &str) -> String {
    url.split('/').nth(2).unwrap_or("").to_string()
}

/// A file name as two downloads of one file share it: no ` (1)` the second
/// copy got on disk, no case, no URL escapes.
fn same_file_key(name: &str) -> String {
    let name = percent_decode(name.trim()).to_lowercase();
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 => (&name[..i], &name[i..]),
        _ => (name.as_str(), ""),
    };
    let stem = match stem.rfind(" (") {
        Some(i)
            if stem.ends_with(')')
                && stem[i + 2..stem.len() - 1]
                    .bytes()
                    .all(|b| b.is_ascii_digit()) =>
        {
            &stem[..i]
        }
        _ => stem,
    };
    format!("{stem}{ext}")
}

/// `%XX` escapes decoded; anything malformed or not UTF-8 is left as it was.
fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let hex = |c: u8| (c as char).to_digit(16);
        match (
            b[i],
            b.get(i + 1).and_then(|&c| hex(c)),
            b.get(i + 2).and_then(|&c| hex(c)),
        ) {
            (b'%', Some(h), Some(l)) => {
                out.push((h * 16 + l) as u8);
                i += 3;
            }
            (c, _, _) => {
                out.push(c);
                i += 1;
            }
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| s.to_string())
}

fn filename_from_url(url: &str) -> String {
    url.split('?')
        .next()
        .unwrap_or(url)
        .rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or("download")
        .to_string()
}

/// Initial filename for an HLS download: the page title (sanitised) or the
/// playlist's basename minus `.m3u8`, as the `.mp4` a stream is saved as unless
/// its formats can't go in one.
fn hls_filename(url: &str, title: Option<&str>) -> String {
    let base = title
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .map(sanitize_filename)
        .unwrap_or_else(|| {
            let stem = filename_from_url(url);
            stem.strip_suffix(".m3u8").unwrap_or(&stem).to_string()
        });
    let base = if base.is_empty() {
        "stream".to_string()
    } else {
        base
    };
    format!("{base}.mp4")
}

/// Strip characters illegal in Windows filenames.
fn sanitize_filename(s: &str) -> String {
    s.chars()
        .map(|c| if "\\/:*?\"<>|".contains(c) { '_' } else { c })
        .collect::<String>()
        .trim()
        .to_string()
}

fn with_extension(path: &Path, ext: &str) -> PathBuf {
    let mut p = path.to_path_buf();
    p.set_extension(ext);
    p
}

/// How a download is saved, read when it is planned.
struct SaveRules {
    chosen_name: Option<String>,
    folder_chosen: bool,
    on_conflict: NameConflict,
}

fn save_rules(shared: &Shared, id: &str) -> SaveRules {
    let fallback = NameConflict::from_u8(shared.name_conflict.load(Ordering::Relaxed));
    let inner = shared.inner.read().unwrap();
    let it = inner.items.get(id);
    SaveRules {
        chosen_name: it.and_then(|it| it.chosen_name.clone()),
        folder_chosen: it.is_some_and(|it| it.folder_chosen),
        on_conflict: it.and_then(|it| it.on_conflict).unwrap_or(fallback),
    }
}

/// Where a planned download goes, or the file already there that it skips for.
enum Placement {
    Write(PathBuf),
    Skip(PathBuf),
}

/// Apply `rule` when `dest` is taken, and claim the name by creating its
/// partial file, so downloads planned at the same moment never pick one name.
/// Another download's partial file is never shared, so replacing then keeps
/// both instead.
fn place(dest: &Path, rule: NameConflict) -> std::io::Result<Placement> {
    if rule == NameConflict::Skip && dest.is_file() {
        return Ok(Placement::Skip(dest.to_path_buf()));
    }
    let mut path = if rule == NameConflict::Overwrite && !dest.is_dir() {
        dest.to_path_buf()
    } else {
        unique_path(dest)
    };
    for _ in 0..8 {
        let claim = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(temp_path(&path));
        match claim {
            Ok(_) => return Ok(Placement::Write(path)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => path = unique_path(dest),
            Err(e) => return Err(e),
        }
    }
    Err(std::io::ErrorKind::AlreadyExists.into())
}

/// A name the user typed, safe to save under; `None` when nothing usable is left.
fn clean_name(s: &str) -> Option<String> {
    let n = sanitize_filename(s);
    // Windows drops trailing dots and spaces, so "." and ".." end up empty
    let n = n.trim_end_matches(['.', ' ']);
    (!n.is_empty()).then(|| n.to_string())
}

/// `name` without an extension a stream's own replaces.
fn stream_stem(name: &str) -> &str {
    let lower = name.to_ascii_lowercase();
    [".ts", ".mp4", ".m3u8"]
        .iter()
        .find(|e| lower.ends_with(*e) && lower.len() > e.len())
        .map_or(name, |e| &name[..name.len() - e.len()])
}

/// A folder picked for one download, else the default one.
fn chosen_folder(dest_dir: String, folder: Option<String>) -> (String, bool) {
    match folder.filter(|f| !f.trim().is_empty()) {
        Some(f) => (f, true),
        None => (dest_dir, false),
    }
}

/// First free path for `dest`, appending ` (n)` before the extension. Also
/// avoids names whose temp file is already in flight.
fn unique_path(dest: &Path) -> PathBuf {
    if !dest.exists() && !temp_path(dest).exists() {
        return dest.to_path_buf();
    }
    let parent = dest.parent().unwrap_or_else(|| Path::new("."));
    let stem = dest
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("download");
    let ext = dest.extension().and_then(|e| e.to_str());
    for n in 1..100_000 {
        let name = match ext {
            Some(e) => format!("{stem} ({n}).{e}"),
            None => format!("{stem} ({n})"),
        };
        let candidate = parent.join(name);
        if !candidate.exists() && !temp_path(&candidate).exists() {
            return candidate;
        }
    }
    dest.to_path_buf()
}

/// Category subfolder for a file-type bucket.
fn category_folder(file_type: &str) -> &'static str {
    match file_type {
        "video" => "Videos",
        "audio" => "Music",
        "image" => "Images",
        "archive" => "Compressed",
        "doc" => "Documents",
        "app" | "iso" => "Programs",
        _ => "Other",
    }
}

/// Folder the download was added to: category subfolders and re-plans start
/// here, so a second plan doesn't nest inside the first one's category folder.
fn base_dir(it: &DownloadItem) -> PathBuf {
    if !it.dest_dir.is_empty() {
        return PathBuf::from(&it.dest_dir);
    }
    Path::new(&it.dest_path)
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."))
}

fn filename_of(p: &Path) -> String {
    p.file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("download")
        .to_string()
}

fn join_path(dir: &str, name: &str) -> String {
    let mut p = PathBuf::from(dir);
    p.push(name);
    p.to_string_lossy().to_string()
}

#[cfg(test)]
mod tests {
    use super::{
        clean_name, is_web_link, place, same_file_key, stream_stem, window_open, Placement,
        EVERY_DAY,
    };
    use crate::engine::download::NameConflict;
    use crate::storage::assembler::temp_path;

    #[test]
    fn typed_names_are_made_safe() {
        assert_eq!(clean_name(" a/b:c.txt ").as_deref(), Some("a_b_c.txt"));
        assert_eq!(clean_name("notes. ").as_deref(), Some("notes"));
        assert_eq!(clean_name(".."), None);
        assert_eq!(clean_name("   "), None);
    }

    #[test]
    fn stream_names_lose_their_extension() {
        assert_eq!(stream_stem("clip.MP4"), "clip");
        assert_eq!(stream_stem("clip.ts"), "clip");
        assert_eq!(stream_stem("clip.mkv"), "clip.mkv");
        assert_eq!(stream_stem(".ts"), ".ts");
    }

    #[test]
    fn same_file_key_ignores_copy_number_case_and_escapes() {
        let k = same_file_key("Big_Repack_R17.7z");
        assert_eq!(same_file_key("Big_Repack_R17 (1).7z"), k);
        assert_eq!(same_file_key("big_repack_r17.7Z"), k);
        assert_eq!(same_file_key("Big%5FRepack%5FR17.7z"), k);
        assert_ne!(same_file_key("Big_Repack_R18.7z"), k);
        assert_ne!(
            same_file_key("Notes (draft).txt"),
            same_file_key("Notes.txt")
        );
        assert_eq!(same_file_key("100%.txt"), "100%.txt");
    }

    const fn hm(h: u16, m: u16) -> u16 {
        h * 60 + m
    }

    const MON: u32 = 0;
    const FRI: u32 = 4;
    const SAT: u32 = 5;
    const SUN: u32 = 6;

    /// Open on every day of the week, with every day picked.
    fn open(mins: u16, start: u16, end: u16) -> bool {
        (0..7).all(|d| window_open(d, mins, start, end, EVERY_DAY))
    }

    #[test]
    fn window_wrapping_midnight() {
        let (start, end) = (hm(23, 0), hm(7, 0));
        assert!(open(hm(0, 0), start, end));
        assert!(open(hm(6, 59), start, end));
        assert!(open(hm(23, 0), start, end));
        assert!(!open(hm(7, 0), start, end)); // end is exclusive
        assert!(!open(hm(12, 0), start, end));
        assert!(!open(hm(22, 59), start, end));
    }

    #[test]
    fn window_same_day() {
        let (start, end) = (hm(1, 0), hm(5, 0));
        assert!(open(hm(2, 0), start, end));
        assert!(open(hm(1, 0), start, end));
        assert!(!open(hm(0, 0), start, end));
        assert!(!open(hm(5, 0), start, end)); // end is exclusive
    }

    #[test]
    fn empty_window_is_never_active() {
        assert!(!open(hm(3, 0), hm(5, 0), hm(5, 0)));
    }

    #[test]
    fn days_pick_when_the_hours_begin() {
        let fri = 1 << FRI;
        let (start, end) = (hm(23, 0), hm(7, 0));
        assert!(window_open(FRI, hm(23, 30), start, end, fri));
        // Friday night carries on into Saturday morning
        assert!(window_open(SAT, hm(6, 0), start, end, fri));
        assert!(!window_open(SAT, hm(23, 30), start, end, fri));
        // Friday's early hours belong to Thursday night
        assert!(!window_open(FRI, hm(6, 0), start, end, fri));
    }

    #[test]
    fn sunday_night_runs_into_monday() {
        let sun = 1 << SUN;
        let (start, end) = (hm(22, 0), hm(2, 0));
        assert!(window_open(MON, hm(1, 0), start, end, sun));
        assert!(!window_open(SUN, hm(1, 0), start, end, sun));
    }

    #[test]
    fn same_day_hours_follow_the_days() {
        let weekend = (1 << SAT) | (1 << SUN);
        let (start, end) = (hm(9, 0), hm(17, 0));
        assert!(window_open(SAT, hm(12, 0), start, end, weekend));
        assert!(!window_open(MON, hm(12, 0), start, end, weekend));
        assert!(!window_open(SAT, hm(12, 0), start, end, 0));
    }

    fn claimed(p: std::io::Result<Placement>) -> std::path::PathBuf {
        match p.unwrap() {
            Placement::Write(d) => {
                assert!(temp_path(&d).is_file(), "the partial file holds the name");
                d
            }
            Placement::Skip(d) => panic!("skipped for {}", d.display()),
        }
    }

    /// Two downloads planned before either writes a byte still get two names.
    #[test]
    fn placing_claims_the_name() {
        let dir = std::env::temp_dir().join(format!("shinsoku_claim_{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("full.jpg");
        let first = claimed(place(&dest, NameConflict::Rename));
        let second = claimed(place(&dest, NameConflict::Rename));
        assert_eq!(first, dest);
        assert_eq!(second, dir.join("full (1).jpg"));
        // replacing never shares a name another download is writing
        let third = claimed(place(&dest, NameConflict::Overwrite));
        assert_eq!(third, dir.join("full (2).jpg"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn web_links_need_http_and_a_host() {
        assert!(is_web_link("https://example.com/a.bin"));
        assert!(is_web_link("HTTP://example.com"));
        assert!(!is_web_link("ftp://example.com/a.bin"));
        assert!(!is_web_link("example.com/a.bin"));
        assert!(!is_web_link("http://"));
    }
}
