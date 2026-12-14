//! Loopback HTTP capture endpoint. Browser extensions POST intercepted
//! downloads here; we hand them to the engine with the browser's
//! cookies/referrer/UA so logged-in / referrer-gated downloads work.
//!
//! Security: bound to 127.0.0.1 only, and every request that does something
//! must carry `X-Shinsoku-Token`: the app's own token (the pairing code in
//! Settings) or the key of a browser the user let in. CORS headers go only to
//! a browser extension's Origin, so a web page can't send the header
//! cross-origin (its preflight fails); an extension holding `127.0.0.1` host
//! permission doesn't need them, one without it (Firefox may hold it back)
//! does.
//!
//! Pairing: the extension makes its own key and asks to be let in with it
//! (`/api/pair`). The app asks the user, showing a code made from that key,
//! which the extension shows too; let in, that key works like the token. Only
//! a request whose Host is loopback (no DNS rebinding) and whose Origin is an
//! extension's may ask, and one browser at a time. `/api/hello` tells the
//! extension where its key stands, and nothing else.

use std::io;
use std::net::{Ipv4Addr, TcpListener as StdListener};
use std::sync::atomic::{AtomicI64, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use axum::extract::{Request, State};
use axum::http::header::{HOST, ORIGIN};
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode};
use axum::middleware::{self, Next};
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
/// How long a browser's request to be let in waits for an answer.
const ASKING_FOR: Duration = Duration::from_secs(120);
/// Longest browser name shown in the app's prompt.
const MAX_NAME: usize = 40;

#[derive(Clone)]
struct AppState {
    manager: QueueManager,
    token: Arc<String>,
    dest_dir: Arc<RwLock<String>>,
    stats: Arc<CaptureStats>,
    pairing: Arc<Mutex<Pairing>>,
}

/// The browsers let in, and the one asking to be.
#[derive(Default)]
struct Pairing {
    keys: Vec<String>,
    asking: Option<Asking>,
    /// The key last turned away, so its browser can say so.
    refused: Option<String>,
}

struct Asking {
    key: String,
    browser: String,
    since: Instant,
}

impl Pairing {
    fn holds(&self, key: &str) -> bool {
        self.keys
            .iter()
            .fold(false, |found, k| found | same(k, key))
    }

    fn asking(&self) -> Option<&Asking> {
        self.asking
            .as_ref()
            .filter(|a| a.since.elapsed() < ASKING_FOR)
    }
}

/// A browser asking to be let in, as the app's prompt shows it.
pub struct PairAsk {
    pub browser: String,
    /// Shown by the extension too: the user lets it in when they match.
    pub code: String,
}

/// A browser just let in. The app keeps the key so it stays in after a restart.
pub struct LetIn {
    pub key: String,
    pub browser: String,
}

/// The code both sides show for a key ("A3F-91C").
pub fn pair_code(key: &str) -> String {
    let k = key.get(..6).unwrap_or_default().to_ascii_uppercase();
    format!(
        "{}-{}",
        k.get(..3).unwrap_or_default(),
        k.get(3..).unwrap_or_default()
    )
}

/// A key as the extension makes it: 32 random bytes, in lowercase hex.
fn valid_key(key: &str) -> bool {
    key.len() == 64 && key.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Equal, taking as long whatever the first difference.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

impl AppState {
    fn lock_pairing(&self) -> std::sync::MutexGuard<'_, Pairing> {
        self.pairing.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The app's token or a let-in browser's key.
    fn knows(&self, token: &str) -> bool {
        same(token, &self.token) || self.lock_pairing().holds(token)
    }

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
        }
    }
}

/// Epoch ms, 0 for never.
pub struct CaptureActivity {
    /// Last authenticated request; 0 until a browser first talks to us this session.
    pub last_seen_ms: i64,
    pub captures: u32,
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

#[derive(Deserialize)]
struct PairReq {
    key: String,
    /// What the extension calls its browser ("Zen", "Edge"); a hint for the prompt.
    browser: Option<String>,
}

#[derive(Serialize)]
struct PairResp {
    /// "paired" or "asking".
    status: &'static str,
    code: String,
}

#[derive(Serialize)]
struct Hello {
    app: &'static str,
    version: &'static str,
    paired: bool,
    asking: bool,
    refused: bool,
}

/// Running server; dropping/stopping cancels the graceful-shutdown future.
pub struct CaptureHandle {
    cancel: CancellationToken,
    pub port: u16,
    stats: Arc<CaptureStats>,
    dest_dir: Arc<RwLock<String>>,
    pairing: Arc<Mutex<Pairing>>,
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

    fn lock_pairing(&self) -> std::sync::MutexGuard<'_, Pairing> {
        self.pairing.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The browser waiting to be let in, if it still is.
    pub fn asking(&self) -> Option<PairAsk> {
        self.lock_pairing().asking().map(|a| PairAsk {
            browser: a.browser.clone(),
            code: pair_code(&a.key),
        })
    }

    /// Answer the browser waiting to be let in. `None` when it stopped asking,
    /// or was turned away.
    pub fn answer(&self, allow: bool) -> Option<LetIn> {
        let mut p = self.lock_pairing();
        let asking = p.asking.take().filter(|a| a.since.elapsed() < ASKING_FOR)?;
        if !allow {
            p.refused = Some(asking.key);
            return None;
        }
        p.keys.retain(|k| !same(k, &asking.key));
        p.keys.push(asking.key.clone());
        self.stats.touch();
        Some(LetIn {
            key: asking.key,
            browser: asking.browser,
        })
    }

    /// The browsers let in, replacing those before (the app forgot one).
    pub fn set_keys(&self, keys: Vec<String>) {
        self.lock_pairing().keys = keys.into_iter().filter(|k| valid_key(k)).collect();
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
    keys: Vec<String>,
) -> io::Result<CaptureHandle> {
    let std_listener = bind_std(port)?;
    let bound = std_listener.local_addr()?.port();
    std_listener.set_nonblocking(true)?;

    let stats = Arc::new(CaptureStats::default());
    let dest_dir = Arc::new(RwLock::new(dest_dir));
    let pairing = Arc::new(Mutex::new(Pairing {
        keys: keys.into_iter().filter(|k| valid_key(k)).collect(),
        ..Pairing::default()
    }));
    let state = AppState {
        manager: manager.clone(),
        token: Arc::new(token),
        dest_dir: dest_dir.clone(),
        stats: stats.clone(),
        pairing: pairing.clone(),
    };
    let app = Router::new()
        .route("/api/ping", get(ping))
        .route("/api/hello", get(hello))
        .route("/api/pair", post(pair))
        .route("/api/add", post(add))
        .route("/api/add-stream", post(add_stream))
        .layer(middleware::from_fn(extension_cors))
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
        pairing,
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
        .is_some_and(|v| state.knows(v));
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

/// Where the extension's key stands; tells nothing else, so needs no token.
async fn hello(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Hello>, StatusCode> {
    if !loopback_host(&headers) {
        return Err(StatusCode::FORBIDDEN);
    }
    let key = headers.get(TOKEN_HEADER).and_then(|v| v.to_str().ok());
    let paired = key.is_some_and(|k| state.knows(k));
    if paired {
        state.stats.touch();
    }
    let p = state.lock_pairing();
    let mine = |held: Option<&String>| key.zip(held).is_some_and(|(k, h)| same(k, h));
    Ok(Json(Hello {
        app: "shinsoku",
        version: env!("CARGO_PKG_VERSION"),
        paired,
        asking: mine(p.asking().map(|a| &a.key)),
        refused: mine(p.refused.as_ref()),
    }))
}

/// A browser asks to be let in with the key it made; the app asks the user.
async fn pair(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<PairReq>,
) -> Response {
    let kind = headers
        .get(ORIGIN)
        .and_then(|v| v.to_str().ok())
        .and_then(browser_kind);
    let Some(kind) = kind.filter(|_| loopback_host(&headers)) else {
        return StatusCode::FORBIDDEN.into_response();
    };
    if !valid_key(&req.key) {
        return StatusCode::BAD_REQUEST.into_response();
    }
    let code = pair_code(&req.key);
    let mut p = state.lock_pairing();
    if p.holds(&req.key) {
        drop(p);
        state.stats.touch();
        return Json(PairResp {
            status: "paired",
            code,
        })
        .into_response();
    }
    if p.asking().is_some_and(|a| !same(&a.key, &req.key)) {
        return (
            StatusCode::CONFLICT,
            Json(ErrResp {
                error: "Shinsoku is already asking about another browser. Answer that in Shinsoku first.".into(),
            }),
        )
            .into_response();
    }
    let browser = req
        .browser
        .as_deref()
        .map(clean_name)
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| kind.to_owned());
    p.asking = Some(Asking {
        key: req.key,
        browser,
        since: Instant::now(),
    });
    p.refused = None;
    Json(PairResp {
        status: "asking",
        code,
    })
    .into_response()
}

/// The browser family an extension's Origin belongs to, for a nameless ask.
fn browser_kind(origin: &str) -> Option<&'static str> {
    if origin.starts_with("moz-extension://") {
        Some("Firefox")
    } else if origin.starts_with("chrome-extension://") {
        Some("Chromium")
    } else {
        None
    }
}

/// The browser's name as the extension sent it, kept to plain characters.
fn clean_name(name: &str) -> String {
    name.chars()
        .filter(|c| c.is_alphanumeric() || matches!(c, ' ' | '-' | '.' | '(' | ')'))
        .take(MAX_NAME)
        .collect::<String>()
        .trim()
        .to_owned()
}

/// Lets a browser extension's page call the app even without host access:
/// answers its preflight and marks its answers readable. Web pages get neither.
async fn extension_cors(req: Request, next: Next) -> Response {
    let origin = req
        .headers()
        .get(ORIGIN)
        .filter(|o| o.to_str().ok().and_then(browser_kind).is_some())
        .cloned();
    let Some(origin) = origin else {
        return next.run(req).await;
    };
    let mut res = if req.method() == Method::OPTIONS {
        if !loopback_host(req.headers()) {
            return StatusCode::FORBIDDEN.into_response();
        }
        let mut res = StatusCode::NO_CONTENT.into_response();
        let h = res.headers_mut();
        h.insert(
            "access-control-allow-methods",
            HeaderValue::from_static("GET, POST"),
        );
        h.insert(
            "access-control-allow-headers",
            HeaderValue::from_static("content-type, x-shinsoku-token"),
        );
        h.insert("access-control-max-age", HeaderValue::from_static("600"));
        res
    } else {
        next.run(req).await
    };
    let h = res.headers_mut();
    h.insert("access-control-allow-origin", origin);
    h.insert("vary", HeaderValue::from_static("Origin"));
    res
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
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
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
        let handle = start(manager.clone(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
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
        let handle = start(manager.clone(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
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

    const KEY: &str = "a3f91c0000000000000000000000000000000000000000000000000000000001";

    async fn ask(
        port: u16,
        origin: Option<&str>,
        host: Option<&str>,
        key: &str,
    ) -> reqwest::Response {
        let mut req = reqwest::Client::new()
            .post(format!("http://127.0.0.1:{port}/api/pair"))
            .json(&serde_json::json!({ "key": key, "browser": "Zen" }));
        if let Some(o) = origin {
            req = req.header("Origin", o);
        }
        if let Some(h) = host {
            req = req.header("Host", h);
        }
        req.send().await.unwrap()
    }

    async fn hello(port: u16, key: &str) -> serde_json::Value {
        reqwest::Client::new()
            .get(format!("http://127.0.0.1:{port}/api/hello"))
            .header("X-Shinsoku-Token", key)
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap()
    }

    async fn ping_with(port: u16, key: &str) -> u16 {
        reqwest::Client::new()
            .get(format!("http://127.0.0.1:{port}/api/ping"))
            .header("X-Shinsoku-Token", key)
            .send()
            .await
            .unwrap()
            .status()
            .as_u16()
    }

    #[tokio::test]
    async fn a_browser_let_in_can_use_its_key() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
        let port = handle.port;
        let moz = Some("moz-extension://1234");

        let res = ask(port, moz, None, KEY).await;
        assert_eq!(res.status(), 200);
        let body: serde_json::Value = res.json().await.unwrap();
        assert_eq!(body["status"], "asking");
        assert_eq!(body["code"], "A3F-91C");
        assert_eq!(hello(port, KEY).await["asking"], true);
        assert_eq!(
            ping_with(port, KEY).await,
            401,
            "not in until the user says so"
        );

        let asking = handle.asking().expect("the app should be asking");
        assert_eq!(asking.browser, "Zen");
        assert_eq!(asking.code, "A3F-91C");

        let let_in = handle.answer(true).expect("let in");
        assert_eq!(let_in.key, KEY);
        assert!(handle.asking().is_none());
        assert_eq!(hello(port, KEY).await["paired"], true);
        assert_eq!(ping_with(port, KEY).await, 200);
        assert!(handle.stats().last_seen_ms > 0);

        // asking again once in says so, without asking the user
        let again: serde_json::Value = ask(port, moz, None, KEY).await.json().await.unwrap();
        assert_eq!(again["status"], "paired");
        assert!(handle.asking().is_none());

        // the app's own token still works too
        assert_eq!(ping_with(port, "secret").await, 200);

        handle.set_keys(vec![]);
        assert_eq!(ping_with(port, KEY).await, 401, "forgotten");
    }

    #[tokio::test]
    async fn keys_let_in_before_work_after_a_restart() {
        let handle = start(
            QueueManager::new(),
            tmp_dir(),
            0,
            "secret".into(),
            vec![KEY.into()],
        )
        .unwrap();
        assert_eq!(ping_with(handle.port, KEY).await, 200);
    }

    #[tokio::test]
    async fn a_browser_turned_away_hears_so() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
        ask(handle.port, Some("chrome-extension://abc"), None, KEY).await;
        assert!(handle.answer(false).is_none());
        let h = hello(handle.port, KEY).await;
        assert_eq!(h["refused"], true);
        assert_eq!(h["paired"], false);
        assert_eq!(ping_with(handle.port, KEY).await, 401);
    }

    #[tokio::test]
    async fn one_browser_asks_at_a_time() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
        let other = "b".repeat(64);
        let moz = Some("moz-extension://1234");
        assert_eq!(ask(handle.port, moz, None, KEY).await.status(), 200);
        assert_eq!(ask(handle.port, moz, None, &other).await.status(), 409);
        assert_eq!(handle.asking().unwrap().code, "A3F-91C");
    }

    #[tokio::test]
    async fn pair_refuses_web_pages_and_other_programs() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
        let port = handle.port;

        for origin in [Some("https://example.com"), Some("null"), None] {
            assert_eq!(ask(port, origin, None, KEY).await.status(), 403);
        }
        let rebound = format!("attacker.example:{port}");
        let moz = Some("moz-extension://1234");
        assert_eq!(ask(port, moz, Some(&rebound), KEY).await.status(), 403);
        assert_eq!(ask(port, moz, None, "short").await.status(), 400);
        assert!(handle.asking().is_none());
    }

    #[tokio::test]
    async fn only_extensions_get_cors() {
        let handle = start(QueueManager::new(), tmp_dir(), 0, "secret".into(), vec![]).unwrap();
        let url = format!("http://127.0.0.1:{}/api/ping", handle.port);
        let client = reqwest::Client::new();
        let preflight = |origin: &'static str| {
            client
                .request(reqwest::Method::OPTIONS, &url)
                .header("Origin", origin)
                .header("Access-Control-Request-Method", "GET")
                .header("Access-Control-Request-Headers", "x-shinsoku-token")
                .send()
        };

        let ext = preflight("moz-extension://1234").await.unwrap();
        assert_eq!(ext.status(), 204);
        assert_eq!(
            ext.headers()["access-control-allow-origin"],
            "moz-extension://1234"
        );

        let page = preflight("https://example.com").await.unwrap();
        assert!(page.headers().get("access-control-allow-origin").is_none());
    }
}
