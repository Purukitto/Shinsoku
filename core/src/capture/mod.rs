//! Loopback HTTP capture endpoint. Browser extensions POST intercepted
//! downloads here; we hand them to the engine with the browser's
//! cookies/referrer/UA so logged-in / referrer-gated downloads work.
//!
//! Security: bound to 127.0.0.1 only, every request must carry the shared
//! `X-Shinsoku-Token`, and no permissive CORS headers are emitted — a web page
//! can't send the custom token header cross-origin (preflight fails), while an
//! extension holding `127.0.0.1` host permission bypasses CORS.
//!
//! Pairing: `/api/pair` hands out the token without one, but only during a
//! short window the user opens from the app, only once, and only to a request
//! whose Host is loopback (no DNS rebinding) and whose Origin, if any, is an
//! extension's (no web page).

use std::io;
use std::net::{Ipv4Addr, TcpListener as StdListener};
use std::sync::atomic::{AtomicI64, AtomicU32, Ordering};
use std::sync::{Arc, RwLock};

use axum::extract::State;
use axum::http::header::{HOST, ORIGIN};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::{Deserialize, Serialize};
use tokio::net::TcpListener;
use tokio_util::sync::CancellationToken;

use crate::engine::download::DownloadKind;
use crate::engine::retry::describe;
use crate::queue::manager::QueueManager;

const TOKEN_HEADER: &str = "x-shinsoku-token";

#[derive(Clone)]
struct AppState {
    manager: QueueManager,
    token: Arc<String>,
    dest_dir: Arc<RwLock<String>>,
    stats: Arc<CaptureStats>,
    /// Epoch ms the pairing window closes at; 0 when closed.
    pair_until: Arc<AtomicI64>,
}

impl AppState {
    fn dest_dir(&self) -> String {
        // a poisoned lock still holds a whole String
        self.dest_dir
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

/// Activity the app surfaces so the UI can show a real "browser connected"
/// state rather than just "server listening".
#[derive(Default)]
struct CaptureStats {
    last_seen_ms: AtomicI64,
    captures: AtomicU32,
    paired_ms: AtomicI64,
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

impl CaptureStats {
    fn touch(&self) {
        self.last_seen_ms.store(now_ms(), Ordering::Relaxed);
    }

    fn record_capture(&self) {
        self.captures.fetch_add(1, Ordering::Relaxed);
    }

    fn snapshot(&self) -> CaptureActivity {
        CaptureActivity {
            last_seen_ms: self.last_seen_ms.load(Ordering::Relaxed),
            captures: self.captures.load(Ordering::Relaxed),
            paired_ms: self.paired_ms.load(Ordering::Relaxed),
        }
    }
}

/// Epoch ms, 0 for never.
pub struct CaptureActivity {
    /// Last authenticated request; 0 until a browser first talks to us this session.
    pub last_seen_ms: i64,
    pub captures: u32,
    /// Last time an extension paired through the pairing window.
    pub paired_ms: i64,
}

/// Browser-supplied download. Unknown fields (mime/size) are ignored; the
/// engine derives filename/type from the probe.
#[derive(Deserialize)]
struct AddReq {
    url: String,
    referrer: Option<String>,
    cookie: Option<String>,
    user_agent: Option<String>,
    /// Optional digest (SHA-256/MD5 hex) the extension may attach; verified on
    /// completion. Most pages don't expose one, so this is usually absent.
    checksum: Option<String>,
    /// The name the browser would save it under, which a signed link's URL often
    /// doesn't carry.
    filename: Option<String>,
}

/// Browser-detected HLS stream (toolbar popup). The engine fetches the playlist
/// and downloads it; only the request headers matter here.
#[derive(Deserialize)]
struct AddStreamReq {
    url: String,
    title: Option<String>,
    referrer: Option<String>,
    cookie: Option<String>,
    user_agent: Option<String>,
}

#[derive(Serialize)]
struct AddResp {
    id: String,
    /// The link went to a stopped download waiting for a fresh one.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    refreshed: bool,
}

/// 409 body when a download waiting for a fresh link refuses the one sent.
#[derive(Serialize)]
struct ErrResp {
    error: String,
}

#[derive(Serialize)]
struct Ping {
    app: &'static str,
    version: &'static str,
}

#[derive(Serialize)]
struct Pair {
    app: &'static str,
    version: &'static str,
    token: String,
}

/// Running server; dropping/stopping cancels the graceful-shutdown future.
pub struct CaptureHandle {
    cancel: CancellationToken,
    pub port: u16,
    stats: Arc<CaptureStats>,
    dest_dir: Arc<RwLock<String>>,
    pair_until: Arc<AtomicI64>,
}

impl CaptureHandle {
    pub fn stop(&self) {
        self.cancel.cancel();
    }

    /// Where the next captured download goes. Changing it in place keeps the
    /// port: a restart could lose it to the old listener, which closes
    /// asynchronously, and unpair the extension.
    pub fn set_dest_dir(&self, dir: String) {
        *self.dest_dir.write().unwrap_or_else(|e| e.into_inner()) = dir;
    }

    /// Let the next extension that asks for the token have it, within `secs`.
    pub fn open_pairing(&self, secs: u32) {
        let until = now_ms() + i64::from(secs) * 1000;
        self.pair_until.store(until, Ordering::Relaxed);
    }

    pub fn stats(&self) -> CaptureActivity {
        self.stats.snapshot()
    }
}

impl Drop for CaptureHandle {
    fn drop(&mut self) {
        self.cancel.cancel();
    }
}

/// Bind on 127.0.0.1 (starting at `port`, trying a few above if taken) and serve
/// on the engine's runtime. Returns a handle carrying the actually-bound port.
pub fn start(
    manager: QueueManager,
    dest_dir: String,
    port: u16,
    token: String,
) -> io::Result<CaptureHandle> {
    let std_listener = bind_std(port)?;
    let bound = std_listener.local_addr()?.port();
    std_listener.set_nonblocking(true)?;

    let stats = Arc::new(CaptureStats::default());
    let dest_dir = Arc::new(RwLock::new(dest_dir));
    let pair_until = Arc::new(AtomicI64::new(0));
    let state = AppState {
        manager: manager.clone(),
        token: Arc::new(token),
        dest_dir: dest_dir.clone(),
        stats: stats.clone(),
        pair_until: pair_until.clone(),
    };
    let app = Router::new()
        .route("/api/ping", get(ping))
        .route("/api/pair", get(pair))
        .route("/api/add", post(add))
        .route("/api/add-stream", post(add_stream))
        .with_state(state);

    let cancel = CancellationToken::new();
    let child = cancel.clone();
    manager.runtime().spawn(async move {
        let listener = match TcpListener::from_std(std_listener) {
            Ok(l) => l,
            Err(_) => return,
        };
        let _ = axum::serve(listener, app)
            .with_graceful_shutdown(async move { child.cancelled().await })
            .await;
    });

    Ok(CaptureHandle {
        cancel,
        port: bound,
        stats,
        dest_dir,
        pair_until,
    })
}

fn bind_std(start: u16) -> io::Result<StdListener> {
    if start == 0 {
        return StdListener::bind((Ipv4Addr::LOCALHOST, 0));
    }
    let mut last = None;
    for p in start..start.saturating_add(16) {
        match StdListener::bind((Ipv4Addr::LOCALHOST, p)) {
            Ok(l) => return Ok(l),
            Err(e) => last = Some(e),
        }
    }
    Err(last.unwrap_or_else(|| io::Error::new(io::ErrorKind::AddrInUse, "no free port")))
}

fn check_token(state: &AppState, headers: &HeaderMap) -> Result<(), StatusCode> {
    let ok = headers
        .get(TOKEN_HEADER)
        .and_then(|v| v.to_str().ok())
        .map(|v| v == state.token.as_str())
        .unwrap_or(false);
    if ok {
        state.stats.touch();
        Ok(())
    } else {
        Err(StatusCode::UNAUTHORIZED)
    }
}

async fn ping(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Ping>, StatusCode> {
    check_token(&state, &headers)?;
    Ok(Json(Ping {
        app: "shinsoku",
        version: env!("CARGO_PKG_VERSION"),
    }))
}

async fn pair(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Pair>, StatusCode> {
    if !loopback_host(&headers) || !extension_origin(&headers) {
        return Err(StatusCode::FORBIDDEN);
    }
    let until = state.pair_until.load(Ordering::Relaxed);
    if until <= now_ms() {
        return Err(StatusCode::NOT_FOUND);
    }
    // one extension per window
    if state
        .pair_until
        .compare_exchange(until, 0, Ordering::Relaxed, Ordering::Relaxed)
        .is_err()
    {
        return Err(StatusCode::NOT_FOUND);
    }
    state.stats.touch();
    state.stats.paired_ms.store(now_ms(), Ordering::Relaxed);
    Ok(Json(Pair {
        app: "shinsoku",
        version: env!("CARGO_PKG_VERSION"),
        token: state.token.as_str().to_owned(),
    }))
}

/// A DNS-rebound page reaches us under its own name, so require a loopback Host.
fn loopback_host(headers: &HeaderMap) -> bool {
    let Some(host) = headers.get(HOST).and_then(|v| v.to_str().ok()) else {
        return false;
    };
    let name = match host.strip_prefix('[') {
        Some(v6) => v6.split(']').next().unwrap_or(""),
        None => host.split(':').next().unwrap_or(""),
    };
    matches!(name, "127.0.0.1" | "localhost" | "::1")
}

/// Extensions send their own scheme or none; any web page sends http(s) or null.
fn extension_origin(headers: &HeaderMap) -> bool {
    match headers.get(ORIGIN).map(|v| v.to_str()) {
        None => true,
        Some(Ok(o)) => o.starts_with("chrome-extension://") || o.starts_with("moz-extension://"),
        Some(Err(_)) => false,
    }
}

async fn add(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<AddReq>,
) -> Result<Response, StatusCode> {
    check_token(&state, &headers)?;
    if !(req.url.starts_with("http://") || req.url.starts_with("https://")) {
        return Err(StatusCode::BAD_REQUEST);
    }

    let hdrs = capture_headers(req.cookie, req.referrer, req.user_agent);
    if let Some(r) = state
        .manager
        .take_captured_link(req.url.clone(), hdrs.clone(), DownloadKind::Http)
        .await
    {
        return Ok(refreshed(&state, r));
    }
    if let Some(id) = state
        .manager
        .take_for_expired(req.url.clone(), req.filename, hdrs.clone())
        .await
    {
        state.stats.record_capture();
        return Ok(Json(AddResp {
            id,
            refreshed: true,
        })
        .into_response());
    }
    let conns = state.manager.default_connections();
    let id = state
        .manager
        .add(req.url, state.dest_dir(), conns, hdrs, req.checksum, false);
    state.stats.record_capture();
    Ok(Json(AddResp {
        id,
        refreshed: false,
    })
    .into_response())
}

async fn add_stream(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<AddStreamReq>,
) -> Result<Response, StatusCode> {
    check_token(&state, &headers)?;
    if !(req.url.starts_with("http://") || req.url.starts_with("https://")) {
        return Err(StatusCode::BAD_REQUEST);
    }
    let hdrs = capture_headers(req.cookie, req.referrer, req.user_agent);
    if let Some(r) = state
        .manager
        .take_captured_link(req.url.clone(), hdrs.clone(), DownloadKind::Hls)
        .await
    {
        return Ok(refreshed(&state, r));
    }
    let id = state
        .manager
        .add_hls(req.url, state.dest_dir(), hdrs, req.title, false);
    state.stats.record_capture();
    Ok(Json(AddResp {
        id,
        refreshed: false,
    })
    .into_response())
}

/// Reply for a link handed to a download waiting for a fresh one: 409 with the
/// reason when refused, so the extension leaves the browser's download alone.
fn refreshed(state: &AppState, r: anyhow::Result<String>) -> Response {
    match r {
        Ok(id) => {
            state.stats.record_capture();
            Json(AddResp {
                id,
                refreshed: true,
            })
            .into_response()
        }
        Err(e) => (
            StatusCode::CONFLICT,
            Json(ErrResp {
                error: describe(&e),
            }),
        )
            .into_response(),
    }
}

/// Build the Cookie/Referer/User-Agent header vec the browser would have sent,
/// dropping empty values.
fn capture_headers(
    cookie: Option<String>,
    referrer: Option<String>,
    user_agent: Option<String>,
) -> Vec<(String, String)> {
    let mut hdrs = Vec::with_capacity(3);
    if let Some(c) = cookie.filter(|v| !v.is_empty()) {
        hdrs.push(("Cookie".into(), c));
    }
    if let Some(r) = referrer.filter(|v| !v.is_empty()) {
        hdrs.push(("Referer".into(), r));
    }
    if let Some(ua) = user_agent.filter(|v| !v.is_empty()) {
        hdrs.push(("User-Agent".into(), ua));
    }
    hdrs
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp_dir() -> String {
        std::env::temp_dir().to_string_lossy().to_string()
    }

    #[tokio::test]
    async fn ping_requires_token() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into()).unwrap();
        let port = handle.port;
        let client = reqwest::Client::new();

        let no_token = client
            .get(format!("http://127.0.0.1:{port}/api/ping"))
            .send()
            .await
            .unwrap();
        assert_eq!(no_token.status(), 401);

        let with_token = client
            .get(format!("http://127.0.0.1:{port}/api/ping"))
            .header("X-Shinsoku-Token", "secret")
            .send()
            .await
            .unwrap();
        assert_eq!(with_token.status(), 200);
    }

    #[tokio::test]
    async fn add_enqueues_with_token() {
        let manager = QueueManager::new();
        let handle = start(manager.clone(), tmp_dir(), 0, "secret".into()).unwrap();
        let port = handle.port;
        let client = reqwest::Client::new();

        // non-routable host: item is created synchronously before the background
        // probe runs, so the queue lookup below is race-free.
        let resp = client
            .post(format!("http://127.0.0.1:{port}/api/add"))
            .header("X-Shinsoku-Token", "secret")
            .json(&serde_json::json!({ "url": "http://example.invalid/file.bin" }))
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), 200);

        let body: serde_json::Value = resp.json().await.unwrap();
        let id = body["id"].as_str().unwrap();
        assert!(!id.is_empty());
        assert!(manager.get(id).is_some(), "captured download not in queue");
    }

    #[tokio::test]
    async fn set_dest_dir_moves_later_captures() {
        let manager = QueueManager::new();
        let handle = start(manager.clone(), tmp_dir(), 0, "secret".into()).unwrap();
        let moved = std::env::temp_dir()
            .join("shinsoku-capture-moved")
            .to_string_lossy()
            .to_string();
        handle.set_dest_dir(moved.clone());

        let resp = reqwest::Client::new()
            .post(format!("http://127.0.0.1:{}/api/add", handle.port))
            .header("X-Shinsoku-Token", "secret")
            .json(&serde_json::json!({ "url": "http://example.invalid/file.bin" }))
            .send()
            .await
            .unwrap();
        let body: serde_json::Value = resp.json().await.unwrap();
        let item = manager.get(body["id"].as_str().unwrap()).unwrap();
        assert_eq!(item.dest_dir, moved);
    }

    async fn get_pair(port: u16, origin: Option<&str>, host: Option<&str>) -> reqwest::Response {
        let mut req = reqwest::Client::new().get(format!("http://127.0.0.1:{port}/api/pair"));
        if let Some(o) = origin {
            req = req.header("Origin", o);
        }
        if let Some(h) = host {
            req = req.header("Host", h);
        }
        req.send().await.unwrap()
    }

    #[tokio::test]
    async fn pair_closed_until_opened() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into()).unwrap();
        assert_eq!(get_pair(handle.port, None, None).await.status(), 404);
    }

    #[tokio::test]
    async fn pair_hands_out_token_once() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into()).unwrap();
        handle.open_pairing(60);
        let origin = Some("chrome-extension://abcdef");

        let first = get_pair(handle.port, origin, None).await;
        assert_eq!(first.status(), 200);
        let body: serde_json::Value = first.json().await.unwrap();
        assert_eq!(body["token"], "secret");
        assert_eq!(body["app"], "shinsoku");
        let activity = handle.stats();
        assert!(
            activity.last_seen_ms > 0,
            "pairing should count as connected"
        );
        assert!(activity.paired_ms > 0);

        assert_eq!(get_pair(handle.port, origin, None).await.status(), 404);
    }

    #[tokio::test]
    async fn pair_refuses_web_pages() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into()).unwrap();
        handle.open_pairing(60);
        let port = handle.port;

        for origin in ["https://example.com", "null"] {
            assert_eq!(get_pair(port, Some(origin), None).await.status(), 403);
        }
        let rebound = format!("attacker.example:{port}");
        assert_eq!(get_pair(port, None, Some(&rebound)).await.status(), 403);

        // refusals leave the window open for the real extension
        let ok = get_pair(port, Some("moz-extension://1234"), None).await;
        assert_eq!(ok.status(), 200);
    }
}
