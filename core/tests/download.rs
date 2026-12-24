//! End-to-end engine tests against a hermetic, range-capable HTTP server (no
//! network). Exercises the orchestrator the same way the queue manager does:
//! probe → preallocate → parallel ranged segments → finalize.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use chrono::Timelike;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio_util::sync::CancellationToken;

use shinsoku_core::capture;
use shinsoku_core::engine::download::{
    DownloadItem, DownloadKind, DownloadStatus, NameConflict, SaveAs,
};
use shinsoku_core::engine::orchestrator::{fetch_plan, run_segments, Plan};
use shinsoku_core::engine::retry::{describe, FetchError, Retry, RetryPolicy};
use shinsoku_core::engine::throttle::RateLimiter;
use shinsoku_core::protocols::http::{build_client, build_headers};
use shinsoku_core::queue::manager::{QueueManager, EVERY_DAY, MAX_CONNECTIONS};
use shinsoku_core::storage::assembler::{finalize, temp_path};
use shinsoku_core::storage::partial::prepare_destination;
use shinsoku_core::storage::store;

/// Serves `data` over HTTP/1.1 with `Accept-Ranges: bytes`, honouring `Range`
/// on GET (206) and answering HEAD with the size. One request per connection
/// (`Connection: close`) keeps the parser trivial.
async fn serve(data: Arc<Vec<u8>>) -> SocketAddr {
    serve_faulty(data, Arc::new(|_| Fault::None)).await.0
}

/// How a GET misbehaves.
#[derive(Clone, Copy)]
enum Fault {
    None,
    /// Send the headers and this many body bytes, then hang up.
    DropAfter(usize),
    /// Send the headers and this many body bytes, then go silent.
    StallAfter(usize),
    /// Answer with this status and no body.
    Status(u16),
    /// Answer 200 with the whole file even when a range was asked for.
    IgnoreRange,
    /// Answer the range, but report the file as this many bytes long.
    ClaimTotal(usize),
    /// Answer 200 with a small web page, as an expired signed link does.
    Page,
}

/// Picks a GET's fault from the start of the range it asked for.
type FaultFn = Arc<dyn Fn(usize) -> Fault + Send + Sync>;

/// `(start, end)`, end inclusive, of a request's `Range: bytes=…` header.
fn parse_range(req: &str, total: usize) -> Option<(usize, usize)> {
    let spec = req
        .lines()
        .find(|l| l.to_ascii_lowercase().starts_with("range:"))
        .and_then(|l| l.split('=').nth(1))?;
    let mut parts = spec.trim().split('-');
    let start: usize = parts.next().unwrap_or("0").trim().parse().unwrap_or(0);
    let end_s = parts.next().unwrap_or("").trim();
    let end = if end_s.is_empty() {
        total - 1
    } else {
        end_s.parse::<usize>().unwrap_or(total - 1).min(total - 1)
    };
    Some((start, end))
}

/// Like `serve`, with `fault` choosing how each GET misbehaves (HEAD always
/// answers normally). Also returns a count of GETs received.
async fn serve_faulty(data: Arc<Vec<u8>>, fault: FaultFn) -> (SocketAddr, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = gets.clone();
    tokio::spawn(async move {
        loop {
            let (mut sock, _) = match listener.accept().await {
                Ok(c) => c,
                Err(_) => continue,
            };
            let data = data.clone();
            let fault = fault.clone();
            let gets = counter.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]);
                let is_head = req.starts_with("HEAD");
                let total = data.len();
                let range = parse_range(&req, total);
                let fault = if is_head {
                    Fault::None
                } else {
                    gets.fetch_add(1, Ordering::SeqCst);
                    fault(range.map_or(0, |r| r.0))
                };

                if let Fault::Page = fault {
                    let page = b"<html>This link has expired</html>";
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\
                         Content-Length: {}\r\nConnection: close\r\n\r\n",
                        page.len()
                    );
                    let _ = sock.write_all(head.as_bytes()).await;
                    let _ = sock.write_all(page).await;
                    return;
                }
                if let Fault::Status(code) = fault {
                    let head = format!(
                        "HTTP/1.1 {code} Fault\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    );
                    let _ = sock.write_all(head.as_bytes()).await;
                    return;
                }
                let (header, body): (String, &[u8]) = match range {
                    Some((start, end)) if !matches!(fault, Fault::IgnoreRange) => {
                        let claimed = match fault {
                            Fault::ClaimTotal(t) => t,
                            _ => total,
                        };
                        (
                            format!(
                                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\n\
                                 Content-Range: bytes {start}-{end}/{claimed}\r\n\
                                 Accept-Ranges: bytes\r\nConnection: close\r\n\r\n",
                                end - start + 1
                            ),
                            &data[start..=end],
                        )
                    }
                    _ => (
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {total}\r\nAccept-Ranges: bytes\r\n\
                             Content-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
                        ),
                        &data[..],
                    ),
                };

                let _ = sock.write_all(header.as_bytes()).await;
                if is_head {
                    let _ = sock.flush().await;
                    return;
                }
                match fault {
                    Fault::DropAfter(k) => {
                        let _ = sock.write_all(&body[..k.min(body.len())]).await;
                    }
                    Fault::StallAfter(k) => {
                        let _ = sock.write_all(&body[..k.min(body.len())]).await;
                        let _ = sock.flush().await;
                        tokio::time::sleep(Duration::from_secs(30)).await;
                    }
                    _ => {
                        let _ = sock.write_all(body).await;
                    }
                }
                let _ = sock.flush().await;
            });
        }
    });
    (addr, gets)
}

/// Serves at most `cap` GET bodies at once, each streamed slowly in slices; a
/// GET over the cap gets 503, like a host that limits connections per client.
async fn serve_capped(data: Arc<Vec<u8>>, cap: usize) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let busy = Arc::new(AtomicUsize::new(0));
    tokio::spawn(async move {
        loop {
            let (mut sock, _) = match listener.accept().await {
                Ok(c) => c,
                Err(_) => continue,
            };
            // each slice goes out as written, not held back by Nagle
            let _ = sock.set_nodelay(true);
            let data = data.clone();
            let busy = busy.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]);
                let total = data.len();
                if req.starts_with("HEAD") {
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {total}\r\nAccept-Ranges: bytes\r\n\
                         Connection: close\r\n\r\n"
                    );
                    let _ = sock.write_all(head.as_bytes()).await;
                    return;
                }
                if busy.fetch_add(1, Ordering::SeqCst) >= cap {
                    busy.fetch_sub(1, Ordering::SeqCst);
                    let _ = sock
                        .write_all(
                            b"HTTP/1.1 503 Busy\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                        )
                        .await;
                    return;
                }
                let (start, end) = parse_range(&req, total).unwrap_or((0, total - 1));
                let body = &data[start..=end];
                let head = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\n\
                     Content-Range: bytes {start}-{end}/{total}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = sock.write_all(head.as_bytes()).await;
                for slice in body.chunks(body.len().div_ceil(20).max(1)) {
                    let _ = sock.write_all(slice).await;
                    let _ = sock.flush().await;
                    tokio::time::sleep(Duration::from_millis(30)).await;
                }
                busy.fetch_sub(1, Ordering::SeqCst);
            });
        }
    });
    addr
}

fn make_data(len: usize) -> Vec<u8> {
    (0..len).map(|i| (i % 256) as u8).collect()
}

fn tmp_dest(tag: &str) -> PathBuf {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    std::env::temp_dir().join(format!("shinsoku_test_{tag}_{nanos}.bin"))
}

#[tokio::test]
async fn multi_segment_download_matches_source() {
    let data = Arc::new(make_data(1_000_003)); // not divisible by segment count
    let addr = serve(data.clone()).await;
    let url = format!("http://{addr}/blob.bin");

    let client = build_client();
    let plan = fetch_plan(&client, &url, 8, &build_headers(&[]))
        .await
        .unwrap();
    assert_eq!(plan.total, data.len() as u64);
    assert!(plan.resumable, "server advertises byte ranges");
    assert_eq!(plan.segments.len(), 8);
    // segments must tile [0, total) contiguously with no gaps/overlaps
    assert_eq!(plan.segments[0].start_byte, 0);
    assert_eq!(plan.segments.last().unwrap().end_byte, plan.total);
    for w in plan.segments.windows(2) {
        assert_eq!(w[0].end_byte, w[1].start_byte);
    }

    let dest = tmp_dest("multi");
    let temp = temp_path(&dest);
    prepare_destination(&temp, plan.total).await.unwrap();

    let counters: Vec<Arc<AtomicU64>> = plan
        .segments
        .iter()
        .map(|_| Arc::new(AtomicU64::new(0)))
        .collect();
    let limiter = Arc::new(RateLimiter::new(0));
    run_segments(
        &client,
        limiter,
        &url,
        &temp,
        &plan.segments,
        &counters,
        &build_headers(&[]),
        CancellationToken::new(),
        &Retry::new(RetryPolicy::default()),
    )
    .await
    .unwrap();
    finalize(&temp, &dest).await.unwrap();

    let written = tokio::fs::read(&dest).await.unwrap();
    assert_eq!(written.len(), data.len());
    assert!(written == *data, "downloaded bytes differ from source");

    let _ = tokio::fs::remove_file(&dest).await;
}

#[tokio::test]
async fn resume_from_partial_completes_correctly() {
    let data = Arc::new(make_data(500_000));
    let addr = serve(data.clone()).await;
    let url = format!("http://{addr}/blob.bin");

    let client = build_client();
    let mut plan = fetch_plan(&client, &url, 4, &build_headers(&[]))
        .await
        .unwrap();

    let dest = tmp_dest("resume");
    let temp = temp_path(&dest);
    prepare_destination(&temp, plan.total).await.unwrap();

    // Simulate a download that was paused after each segment got partway:
    // write the first half of every segment to disk and record the offset.
    use std::io::{Seek, SeekFrom, Write};
    let mut f = std::fs::OpenOptions::new().write(true).open(&temp).unwrap();
    let mut counters = Vec::new();
    for seg in &mut plan.segments {
        let range = (seg.end_byte - seg.start_byte) as usize;
        let half = range / 2;
        let start = seg.start_byte as usize;
        f.seek(SeekFrom::Start(seg.start_byte)).unwrap();
        f.write_all(&data[start..start + half]).unwrap();
        seg.downloaded_bytes = half as u64;
        counters.push(Arc::new(AtomicU64::new(half as u64)));
    }
    drop(f);

    let limiter = Arc::new(RateLimiter::new(0));
    run_segments(
        &client,
        limiter,
        &url,
        &temp,
        &plan.segments,
        &counters,
        &build_headers(&[]),
        CancellationToken::new(),
        &Retry::new(RetryPolicy::default()),
    )
    .await
    .unwrap();
    finalize(&temp, &dest).await.unwrap();

    let written = tokio::fs::read(&dest).await.unwrap();
    assert!(written == *data, "resumed download differs from source");

    let _ = tokio::fs::remove_file(&dest).await;
}

/// Per-download headers reach the wire: a server that 403s unless the segment
/// GET carries `Cookie: session=secret` still produces a byte-perfect file.
#[tokio::test]
async fn forwards_custom_headers() {
    let data = Arc::new(make_data(300_000));
    let addr = serve_requiring_cookie(data.clone(), "session=secret").await;
    let url = format!("http://{addr}/blob.bin");

    let client = build_client();
    let headers = build_headers(&[("Cookie".into(), "session=secret".into())]);
    let plan = fetch_plan(&client, &url, 4, &headers).await.unwrap();
    assert_eq!(plan.total, data.len() as u64);

    let dest = tmp_dest("headers");
    let temp = temp_path(&dest);
    prepare_destination(&temp, plan.total).await.unwrap();

    let counters: Vec<Arc<AtomicU64>> = plan
        .segments
        .iter()
        .map(|_| Arc::new(AtomicU64::new(0)))
        .collect();
    let limiter = Arc::new(RateLimiter::new(0));
    run_segments(
        &client,
        limiter,
        &url,
        &temp,
        &plan.segments,
        &counters,
        &headers,
        CancellationToken::new(),
        &Retry::new(RetryPolicy::default()),
    )
    .await
    .unwrap();
    finalize(&temp, &dest).await.unwrap();

    let written = tokio::fs::read(&dest).await.unwrap();
    assert!(
        written == *data,
        "header-gated download differs from source"
    );

    let _ = tokio::fs::remove_file(&dest).await;
}

// ── HLS pipeline ────────────────────────────────────────────────────────────

/// Serves a fixed path→bytes map (200 + Content-Length, one request per
/// connection). Used to stand up an HLS playlist + its segments/key.
/// `delay_ms` stalls each response so a download can be paused mid-stream;
/// paths in `fail_once` answer 503 the first time they are requested.
async fn serve_map(
    routes: HashMap<String, Vec<u8>>,
    delay_ms: u64,
    fail_once: &[&str],
) -> SocketAddr {
    let routes = Arc::new(routes);
    let failing: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(
        fail_once.iter().map(|p| p.to_string()).collect(),
    ));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let (mut sock, _) = match listener.accept().await {
                Ok(c) => c,
                Err(_) => continue,
            };
            let routes = routes.clone();
            let failing = failing.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]);
                let is_head = req.starts_with("HEAD");
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .map(|p| p.split('?').next().unwrap_or(p))
                    .unwrap_or("/")
                    .to_string();
                if delay_ms > 0 {
                    tokio::time::sleep(std::time::Duration::from_millis(delay_ms)).await;
                }
                let fail = {
                    let mut f = failing.lock().unwrap();
                    let hit = f.iter().position(|p| *p == path);
                    hit.map(|i| f.remove(i)).is_some()
                };
                if fail {
                    let _ = sock
                        .write_all(
                            b"HTTP/1.1 503 Busy\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                        )
                        .await;
                    return;
                }
                match routes.get(&path) {
                    Some(body) => {
                        let header = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            body.len()
                        );
                        let _ = sock.write_all(header.as_bytes()).await;
                        if !is_head {
                            let _ = sock.write_all(body).await;
                        }
                    }
                    None => {
                        let _ = sock
                            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                            .await;
                    }
                }
                let _ = sock.flush().await;
            });
        }
    });
    addr
}

fn tmp_dir(tag: &str) -> PathBuf {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let d = std::env::temp_dir().join(format!("shinsoku_hls_{tag}_{nanos}"));
    std::fs::create_dir_all(&d).unwrap();
    d
}

async fn wait_done(manager: &QueueManager, id: &str) -> DownloadStatus {
    for _ in 0..200 {
        if let Some(it) = manager.get(id) {
            if matches!(it.status, DownloadStatus::Completed | DownloadStatus::Error) {
                return it.status;
            }
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("download did not finish in time");
}

#[tokio::test]
async fn hls_plaintext_concatenates_segments() {
    let seg0 = make_data(40_000);
    let seg1 = make_data(50_000);
    let seg2 = make_data(12_345);
    let playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n\
        #EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXTINF:1.2,\nseg2.ts\n#EXT-X-ENDLIST\n";

    let mut routes = HashMap::new();
    routes.insert("/playlist.m3u8".to_string(), playlist.as_bytes().to_vec());
    routes.insert("/seg0.ts".to_string(), seg0.clone());
    routes.insert("/seg1.ts".to_string(), seg1.clone());
    routes.insert("/seg2.ts".to_string(), seg2.clone());
    let addr = serve_map(routes, 0, &[]).await;

    let manager = QueueManager::new();
    manager.set_categorize(false); // keep the output path predictable
    let dir = tmp_dir("plain");
    let id = manager.add_hls(
        format!("http://{addr}/playlist.m3u8"),
        dir.to_string_lossy().to_string(),
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);

    let it = manager.get(&id).unwrap();
    assert_eq!(it.segment_total, 3);
    assert_eq!(it.segment_done, 3);

    let written = tokio::fs::read(&it.dest_path).await.unwrap();
    let mut expected = seg0;
    expected.extend_from_slice(&seg1);
    expected.extend_from_slice(&seg2);
    assert!(
        written == expected,
        "concatenated segments differ from source"
    );

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn hls_aes128_decrypts_segments() {
    use aes::Aes128;
    use cbc::cipher::{block_padding::Pkcs7, BlockModeEncrypt, KeyIvInit};
    type Enc = cbc::Encryptor<Aes128>;

    let key = [0x42u8; 16];
    let mut iv = [0u8; 16];
    iv[15] = 0x10;
    let encrypt = |plain: &[u8]| -> Vec<u8> {
        let mut buf = plain.to_vec();
        buf.resize(buf.len() + (16 - buf.len() % 16), 0); // room for PKCS7
        let n = Enc::new(&key.into(), &iv.into())
            .encrypt_padded::<Pkcs7>(&mut buf, plain.len())
            .unwrap()
            .len();
        buf.truncate(n);
        buf
    };

    let plain0 = make_data(8_000);
    let plain1 = make_data(9_001);
    let iv_hex: String = iv.iter().map(|b| format!("{b:02x}")).collect();
    let playlist = format!(
        "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n\
         #EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\",IV=0x{iv_hex}\n\
         #EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n"
    );

    let mut routes = HashMap::new();
    routes.insert("/enc.m3u8".to_string(), playlist.into_bytes());
    routes.insert("/key.bin".to_string(), key.to_vec());
    routes.insert("/seg0.ts".to_string(), encrypt(&plain0));
    routes.insert("/seg1.ts".to_string(), encrypt(&plain1));
    let addr = serve_map(routes, 0, &[]).await;

    let manager = QueueManager::new();
    manager.set_categorize(false);
    let dir = tmp_dir("aes");
    let id = manager.add_hls(
        format!("http://{addr}/enc.m3u8"),
        dir.to_string_lossy().to_string(),
        vec![],
        Some("Movie".to_string()),
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);

    let it = manager.get(&id).unwrap();
    let written = tokio::fs::read(&it.dest_path).await.unwrap();
    let mut expected = plain0;
    expected.extend_from_slice(&plain1);
    assert!(written == expected, "decrypted segments differ from source");

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Pause mid-stream, then resume: the engine keeps the committed segment prefix,
/// restarts at `segment_done`, and finishes byte-identical to a clean run.
#[tokio::test]
async fn hls_resumes_after_pause() {
    let segs: Vec<Vec<u8>> = (0..6).map(|i| make_data(10_000 + i * 1_000)).collect();
    let mut playlist = String::from(
        "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n",
    );
    let mut routes = HashMap::new();
    for (i, s) in segs.iter().enumerate() {
        playlist.push_str(&format!("#EXTINF:4.0,\nseg{i}.ts\n"));
        routes.insert(format!("/seg{i}.ts"), s.clone());
    }
    playlist.push_str("#EXT-X-ENDLIST\n");
    routes.insert("/v.m3u8".to_string(), playlist.into_bytes());
    let addr = serve_map(routes, 120, &[]).await; // stall each response so pause lands mid-stream

    let manager = QueueManager::new();
    manager.set_categorize(false);
    manager.set_max_connections(1); // strictly sequential → deterministic pause point
    let dir = tmp_dir("resume");
    let id = manager.add_hls(
        format!("http://{addr}/v.m3u8"),
        dir.to_string_lossy().to_string(),
        vec![],
        None,
        false,
    );

    // wait until a couple of segments have committed, then pause
    let mut paused = false;
    for _ in 0..200 {
        if let Some(it) = manager.get(&id) {
            assert_ne!(
                it.status,
                DownloadStatus::Completed,
                "finished before pause"
            );
            if it.segment_done >= 2 {
                paused = true;
                break;
            }
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(paused, "no segments committed before pause");
    manager.pause(&id);

    // let the in-flight loop observe the cancel and fully unwind (no new commits)
    let mut done = manager.get(&id).unwrap().segment_done;
    loop {
        tokio::time::sleep(std::time::Duration::from_millis(150)).await;
        let now = manager.get(&id).unwrap().segment_done;
        if now == done {
            break;
        }
        done = now;
    }

    // pause is exact: the temp prefix equals the committed byte count, mid-stream
    let it = manager.get(&id).unwrap();
    assert!(
        it.segment_done >= 2 && it.segment_done < 6,
        "paused at a bad point"
    );
    let temp = temp_path(&PathBuf::from(&it.dest_path));
    let temp_len = tokio::fs::metadata(&temp).await.unwrap().len();
    assert_eq!(
        temp_len, it.downloaded_bytes,
        "temp prefix != committed bytes"
    );

    manager.resume(&id);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);

    let it = manager.get(&id).unwrap();
    assert_eq!(it.segment_done, 6);
    assert_eq!(it.segment_total, 6);
    let written = tokio::fs::read(&it.dest_path).await.unwrap();
    let expected: Vec<u8> = segs.into_iter().flatten().collect();
    assert!(
        written == expected,
        "resumed stream differs from a clean download"
    );

    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── streams saved as MP4 ────────────────────────────────────────────────────

/// 640x360 High profile parameter sets; the slices after them are filler, since
/// repackaging never looks inside one.
const SPS: &[u8] = &[
    0x67, 0x64, 0x00, 0x1e, 0xac, 0xd9, 0x40, 0xa0, 0x2f, 0xf9, 0x70, 0x11, 0x00, 0x00, 0x03, 0x00,
    0x01, 0x00, 0x00, 0x03, 0x00, 0x32, 0x0f, 0x16, 0x2d, 0x96,
];
const PPS: &[u8] = &[0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0];
const VIDEO_PID: u16 = 0x100;
const AUDIO_PID: u16 = 0x101;

/// Split `payload` into 188-byte packets, padding the last one.
fn ts_packets(pid: u16, payload: &[u8], out: &mut Vec<u8>) {
    let mut left = payload;
    let mut first = true;
    while !left.is_empty() {
        let n = left.len().min(184);
        let start = if first { 0x40 } else { 0 };
        let pad = 184 - n;
        let control = if pad > 0 { 0x30 } else { 0x10 };
        out.extend_from_slice(&[0x47, start | (pid >> 8) as u8, pid as u8, control]);
        if pad > 0 {
            out.push(pad as u8 - 1);
            if pad > 1 {
                out.push(0);
                out.extend(std::iter::repeat_n(0xff, pad - 2));
            }
        }
        out.extend_from_slice(&left[..n]);
        left = &left[n..];
        first = false;
    }
}

fn ts_table(id: u8, body: &[u8]) -> Vec<u8> {
    let len = body.len() + 9;
    let mut s = vec![0, id, 0xb0 | (len >> 8) as u8, len as u8, 0, 1, 0xc1, 0, 0];
    s.extend_from_slice(body);
    s.extend_from_slice(&[0; 4]); // checksum, which nothing here reads
    s
}

fn pes(stream: u8, pts: u64, data: &[u8]) -> Vec<u8> {
    let stamp = [
        0x21 | (pts >> 29) as u8 & 0x0e,
        (pts >> 22) as u8,
        (pts >> 14) as u8 | 1,
        (pts >> 7) as u8,
        (pts << 1) as u8 | 1,
    ];
    [&[0, 0, 1, stream, 0, 0, 0x80, 0x80, 5][..], &stamp, data].concat()
}

/// An AAC-LC frame, 48 kHz stereo, holding `fill`.
fn adts(fill: &[u8]) -> Vec<u8> {
    let len = fill.len() + 7;
    let head = [
        0xff,
        0xf1,
        0x4c,
        0x80 | (len >> 11) as u8,
        (len >> 3) as u8,
        (len << 5) as u8 | 0x1f,
        0xfc,
    ];
    [&head, fill].concat()
}

/// One second of stream `n`: 25 pictures, 47 sound frames, or both.
fn ts_segment(n: u64, video: bool, audio: bool) -> Vec<u8> {
    let mut out = Vec::new();
    ts_packets(0, &ts_table(0, &[0, 1, 0xf0, 0]), &mut out);
    let mut map = vec![0xe1, 0, 0xf0, 0];
    if video {
        map.extend_from_slice(&[0x1b, 0xe1, 0, 0xf0, 0]);
    }
    if audio {
        map.extend_from_slice(&[0x0f, 0xe1, 1, 0xf0, 0]);
    }
    ts_packets(0x1000, &ts_table(2, &map), &mut out);
    let start = 90_000 * (n + 1);
    if video {
        for i in 0..25 {
            let slice = if i == 0 { 0x65 } else { 0x41 };
            let mut unit = vec![0, 0, 0, 1, 9, 0xf0];
            for nal in [SPS, PPS, &[slice, 0x88, n as u8, i as u8, 0x77]] {
                unit.extend_from_slice(&[0, 0, 1]);
                unit.extend_from_slice(nal);
            }
            ts_packets(VIDEO_PID, &pes(0xe0, start + i * 3600, &unit), &mut out);
        }
    }
    if audio {
        for i in 47 * n..47 * (n + 1) {
            let frame = adts(&[i as u8; 300]);
            let pts = 90_000 + i * 1920;
            ts_packets(AUDIO_PID, &pes(0xc0, pts, &frame), &mut out);
        }
    }
    out
}

fn playlist_of(segments: &[&str]) -> Vec<u8> {
    let mut p = String::from("#EXTM3U\n#EXT-X-TARGETDURATION:1\n");
    for s in segments {
        p.push_str(&format!("#EXTINF:1,\n{s}\n"));
    }
    p.push_str("#EXT-X-ENDLIST\n");
    p.into_bytes()
}

const SPLIT_MASTER: &str = "#EXTM3U\n\
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"en\",DEFAULT=YES,URI=\"a.m3u8\"\n\
    #EXT-X-STREAM-INF:BANDWIDTH=900000,AUDIO=\"a\"\nv.m3u8\n";

/// A stream of `n` seconds whose sound is a playlist of its own.
fn split_stream(n: u64) -> HashMap<String, Vec<u8>> {
    let mut routes =
        HashMap::from([("/master.m3u8".to_string(), SPLIT_MASTER.as_bytes().to_vec())]);
    for (kind, video) in [("v", true), ("a", false)] {
        let names: Vec<String> = (0..n).map(|i| format!("{kind}{i}.ts")).collect();
        let names: Vec<&str> = names.iter().map(String::as_str).collect();
        routes.insert(format!("/{kind}.m3u8"), playlist_of(&names));
        for i in 0..n {
            routes.insert(format!("/{kind}{i}.ts"), ts_segment(i, video, !video));
        }
    }
    routes
}

/// Samples in each track of an MP4, in track order.
fn mp4_samples(file: &[u8]) -> Vec<u32> {
    file.windows(4)
        .enumerate()
        .filter(|(_, w)| w == b"stsz")
        .map(|(i, _)| u32::from_be_bytes(file[i + 12..i + 16].try_into().unwrap()))
        .collect()
}

fn names_in(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().to_string())
        .collect();
    names.sort();
    names
}

fn add_stream(manager: &QueueManager, addr: SocketAddr, path: &str, dir: &Path) -> String {
    manager.add_hls(
        format!("http://{addr}/{path}"),
        dir.to_string_lossy().to_string(),
        vec![],
        Some("Show".into()),
        false,
    )
}

#[tokio::test]
async fn ts_stream_is_saved_as_mp4() {
    // all in one file, so this covers byte ranges too; `serve_map` ignores
    // `Range`, as some hosts do
    let (a, b) = (ts_segment(0, true, true), ts_segment(1, true, true));
    let playlist = format!(
        "#EXTM3U\n#EXT-X-TARGETDURATION:1\n\
         #EXTINF:1,\n#EXT-X-BYTERANGE:{}@0\nall.ts\n\
         #EXTINF:1,\n#EXT-X-BYTERANGE:{}\nall.ts\n#EXT-X-ENDLIST\n",
        a.len(),
        b.len()
    );
    let routes = HashMap::from([
        ("/one.m3u8".to_string(), playlist.into_bytes()),
        ("/all.ts".to_string(), [a, b].concat()),
    ]);
    let addr = serve_map(routes, 0, &[]).await;
    let (manager, dir) = sched_manager("ts_mp4");
    let id = add_stream(&manager, addr, "one.m3u8", &dir);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(it.filename, "Show.mp4");
    let file = std::fs::read(&it.dest_path).unwrap();
    assert_eq!(it.total_bytes, file.len() as u64);
    assert_eq!(mp4_samples(&file), [50, 94]);
    assert_eq!(names_in(&dir), ["Show.mp4"]);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// The sound of a stream that has it apart is joined in, and a pause while it
/// downloads changes nothing in the file.
#[tokio::test]
async fn separate_sound_is_joined_and_resumes() {
    let slow = serve_map(split_stream(4), 60, &[]).await;
    let fast = serve_map(split_stream(4), 0, &[]).await;
    let (manager, dir) = sched_manager("split");
    manager.set_max_connections(1);
    let whole_dir = dir.join("whole");
    std::fs::create_dir_all(&whole_dir).unwrap();
    let whole = add_stream(&manager, fast, "master.m3u8", &whole_dir);
    assert_eq!(wait_done(&manager, &whole).await, DownloadStatus::Completed);
    let expected = std::fs::read(manager.get(&whole).unwrap().dest_path).unwrap();
    assert_eq!(mp4_samples(&expected), [100, 188]);
    assert_eq!(names_in(&whole_dir), ["Show.mp4"]);

    let id = add_stream(&manager, slow, "master.m3u8", &dir);
    let it = wait_until(&manager, &id, |it| it.segment_done >= 5).await;
    assert_eq!(it.segment_total, 8);
    manager.pause(&id);
    tokio::time::sleep(Duration::from_millis(300)).await;
    let it = manager.get(&id).unwrap();
    assert_eq!(it.status, DownloadStatus::Paused);
    assert!((5..8).contains(&it.segment_done), "{}", it.segment_done);
    manager.resume(&id);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(std::fs::read(&it.dest_path).unwrap() == expected);
    assert_eq!(names_in(&dir), ["Show.mp4", "whole"]);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Sound that can't go in an MP4 is kept beside the video, not lost.
#[tokio::test]
async fn sound_that_cant_be_joined_is_kept() {
    let mut routes = split_stream(1);
    let sound = make_data(5_000);
    routes.insert("/a0.ts".into(), sound.clone());
    let addr = serve_map(routes, 0, &[]).await;
    let (manager, dir) = sched_manager("split_odd");
    let id = add_stream(&manager, addr, "master.m3u8", &dir);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    assert_eq!(manager.get(&id).unwrap().filename, "Show.ts");
    assert_eq!(names_in(&dir), ["Show (audio).ts", "Show.ts"]);
    assert!(std::fs::read(dir.join("Show (audio).ts")).unwrap() == sound);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// A stream a past version left half done, planned as video alone in a `.ts`,
/// finishes as that.
#[tokio::test]
async fn stream_from_a_past_version_finishes_as_planned() {
    let addr = serve_map(split_stream(3), 0, &[]).await;
    let (planner, dir) = sched_manager("split_old");
    planner.set_network_hold(true);
    let id = add_stream(&planner, addr, "master.m3u8", &dir);
    let first = ts_segment(0, true, false);
    let mut it = planner.get(&id).unwrap();
    it.filename = "Show.ts".into();
    it.dest_path = dir.join("Show.ts").to_string_lossy().to_string();
    it.segment_total = 3;
    it.segment_done = 1;
    it.downloaded_bytes = first.len() as u64;
    std::fs::write(temp_path(Path::new(&it.dest_path)), &first).unwrap();
    let store = dir.join("downloads.json");
    shinsoku_core::storage::store::save(&store, &[it]).unwrap();

    let manager = QueueManager::with_store(store);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let expected: Vec<u8> = (0..3).flat_map(|i| ts_segment(i, true, false)).collect();
    assert!(std::fs::read(dir.join("Show.ts")).unwrap() == expected);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Like `serve`, but answers 403 to any request lacking the exact `Cookie:`
/// line — proves per-download headers are sent on probe and every segment.
async fn serve_requiring_cookie(data: Arc<Vec<u8>>, cookie: &'static str) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let (mut sock, _) = match listener.accept().await {
                Ok(c) => c,
                Err(_) => continue,
            };
            let data = data.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]);
                let has_cookie = req
                    .lines()
                    .any(|l| l.to_ascii_lowercase() == format!("cookie: {cookie}"));
                if !has_cookie {
                    let _ = sock
                        .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                        .await;
                    let _ = sock.flush().await;
                    return;
                }
                let is_head = req.starts_with("HEAD");
                let total = data.len();
                let range = req
                    .lines()
                    .find(|l| l.to_ascii_lowercase().starts_with("range:"))
                    .and_then(|l| l.split('=').nth(1))
                    .map(|s| s.trim().to_string());
                let (header, body): (String, &[u8]) = if let Some(spec) = range {
                    let mut parts = spec.split('-');
                    let start: usize = parts.next().unwrap_or("0").trim().parse().unwrap_or(0);
                    let end_s = parts.next().unwrap_or("").trim();
                    let end = if end_s.is_empty() {
                        total - 1
                    } else {
                        end_s.parse::<usize>().unwrap_or(total - 1).min(total - 1)
                    };
                    let slice = &data[start..=end];
                    (
                        format!(
                            "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\n\
                             Content-Range: bytes {}-{}/{}\r\nAccept-Ranges: bytes\r\n\
                             Connection: close\r\n\r\n",
                            slice.len(),
                            start,
                            end,
                            total
                        ),
                        slice,
                    )
                } else {
                    (
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\n\
                             Content-Type: application/octet-stream\r\nConnection: close\r\n\r\n",
                            total
                        ),
                        &data[..],
                    )
                };
                let _ = sock.write_all(header.as_bytes()).await;
                if !is_head {
                    let _ = sock.write_all(body).await;
                }
                let _ = sock.flush().await;
            });
        }
    });
    addr
}

// ── failures and retry ──────────────────────────────────────────────────────

/// Retry with short delays so tests finish quickly.
fn fast_retry(retries: u32) -> Retry {
    Retry::new(RetryPolicy {
        retries,
        base_delay: Duration::from_millis(10),
        max_delay: Duration::from_millis(50),
        stall_timeout: Duration::from_millis(300),
    })
}

/// A probed, preallocated download, run the way the queue manager runs one.
struct Job {
    url: String,
    plan: Plan,
    dest: PathBuf,
    temp: PathBuf,
    counters: Vec<Arc<AtomicU64>>,
}

impl Job {
    async fn new(addr: SocketAddr, connections: u8, tag: &str) -> Self {
        let url = format!("http://{addr}/blob.bin");
        let plan = fetch_plan(&build_client(), &url, connections, &build_headers(&[]))
            .await
            .unwrap();
        let dest = tmp_dest(tag);
        let temp = temp_path(&dest);
        prepare_destination(&temp, plan.total).await.unwrap();
        let counters = plan
            .segments
            .iter()
            .map(|_| Arc::new(AtomicU64::new(0)))
            .collect();
        Self {
            url,
            plan,
            dest,
            temp,
            counters,
        }
    }

    /// Run every segment on from its counter, until done or failed.
    async fn run(&self, retry: &Retry) -> anyhow::Result<()> {
        run_segments(
            &build_client(),
            Arc::new(RateLimiter::new(0)),
            &self.url,
            &self.temp,
            &self.plan.segments,
            &self.counters,
            &build_headers(&[]),
            CancellationToken::new(),
            retry,
        )
        .await
    }

    async fn assert_matches(self, data: &[u8]) {
        finalize(&self.temp, &self.dest).await.unwrap();
        let written = tokio::fs::read(&self.dest).await.unwrap();
        let _ = tokio::fs::remove_file(&self.dest).await;
        assert_eq!(written.len(), data.len());
        assert!(written == data, "downloaded bytes differ from source");
    }

    async fn discard(self) {
        let _ = tokio::fs::remove_file(&self.temp).await;
    }
}

/// Regression: a segment whose connection drops must not count bytes it never
/// wrote, or resuming from its offset leaves a hole of zeros in the file.
#[tokio::test]
async fn dropped_connection_resumes_without_holes() {
    let data = Arc::new(make_data(1_000_000));
    let faulty = Arc::new(AtomicBool::new(true));
    let flag = faulty.clone();
    let (addr, _) = serve_faulty(
        data.clone(),
        Arc::new(move |_| match flag.load(Ordering::SeqCst) {
            true => Fault::DropAfter(60_000),
            false => Fault::None,
        }),
    )
    .await;
    let job = Job::new(addr, 8, "drop").await;

    // retry off: the run fails, as a download stopped with an error does
    assert!(job.run(&fast_retry(0)).await.is_err());
    assert!(
        job.counters.iter().any(|c| c.load(Ordering::Relaxed) > 0),
        "no progress kept"
    );

    faulty.store(false, Ordering::SeqCst);
    job.run(&fast_retry(0)).await.unwrap();
    job.assert_matches(&data).await;
}

/// Connections that keep dropping mid-body reconnect from where they stopped.
#[tokio::test]
async fn dropped_connections_reconnect_and_finish() {
    let data = Arc::new(make_data(1_000_003));
    let (addr, _) = serve_faulty(data.clone(), Arc::new(|_| Fault::DropAfter(40_000))).await;
    let job = Job::new(addr, 8, "reconnect").await;
    let retry = fast_retry(3);
    job.run(&retry).await.unwrap();
    assert!(
        retry.count.load(Ordering::Relaxed) >= 8,
        "every segment reconnected"
    );
    job.assert_matches(&data).await;
}

#[tokio::test]
async fn server_errors_are_retried() {
    let data = Arc::new(make_data(400_000));
    let seen = Mutex::new(HashMap::<usize, u32>::new());
    let (addr, gets) = serve_faulty(
        data.clone(),
        Arc::new(move |start| {
            let mut seen = seen.lock().unwrap();
            let n = seen.entry(start).or_insert(0);
            *n += 1;
            if *n <= 2 {
                Fault::Status(503)
            } else {
                Fault::None
            }
        }),
    )
    .await;
    let job = Job::new(addr, 4, "503").await;
    let retry = fast_retry(3);
    job.run(&retry).await.unwrap();
    assert_eq!(gets.load(Ordering::SeqCst), 12);
    assert_eq!(retry.count.load(Ordering::Relaxed), 8);
    job.assert_matches(&data).await;
}

/// A connection that goes silent is abandoned after the stall timeout and the
/// segment resumes on a fresh one.
#[tokio::test]
async fn stalled_connection_is_retried() {
    let data = Arc::new(make_data(400_000));
    // only each segment's first request (at its original start) stalls
    let (addr, _) = serve_faulty(
        data.clone(),
        Arc::new(|start| match start % 100_000 {
            0 => Fault::StallAfter(10_000),
            _ => Fault::None,
        }),
    )
    .await;
    let job = Job::new(addr, 4, "stall").await;
    let retry = fast_retry(3);
    job.run(&retry).await.unwrap();
    assert_eq!(retry.count.load(Ordering::Relaxed), 4);
    job.assert_matches(&data).await;
}

/// An error retrying can't fix stops the download at once, with a readable reason.
#[tokio::test]
async fn not_found_is_not_retried() {
    let data = Arc::new(make_data(100_000));
    let (addr, _) = serve_faulty(data, Arc::new(|_| Fault::Status(404))).await;
    let manager = QueueManager::new();
    manager.set_categorize(false);
    manager.set_retry_policy(fast_retry(3).policy);
    let dir = tmp_dir("404");
    let id = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        4,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Error);
    let it = manager.get(&id).unwrap();
    assert_eq!(
        it.error.as_deref(),
        Some("File not found on the server (HTTP 404)")
    );
    assert_eq!(it.retry_count, 0);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// A server that ignores `Range` must not get its whole body written into every
/// segment's slot.
#[tokio::test]
async fn ignored_range_fails_instead_of_corrupting() {
    let data = Arc::new(make_data(400_000));
    let (addr, _) = serve_faulty(data.clone(), Arc::new(|_| Fault::IgnoreRange)).await;
    let job = Job::new(addr, 4, "norange").await;
    let retry = fast_retry(3);
    let err = job.run(&retry).await.unwrap_err();
    assert!(matches!(
        err.downcast_ref::<FetchError>(),
        Some(FetchError::LinkExpired)
    ));
    assert_eq!(retry.count.load(Ordering::Relaxed), 0);
    let len = tokio::fs::metadata(&job.temp).await.unwrap().len();
    assert_eq!(len, data.len() as u64, "a segment wrote past its slot");
    job.discard().await;
}

#[tokio::test]
async fn size_change_is_detected() {
    let data = Arc::new(make_data(400_000));
    let (addr, _) = serve_faulty(data, Arc::new(|_| Fault::ClaimTotal(500_000))).await;
    let job = Job::new(addr, 4, "changed").await;
    let err = job.run(&fast_retry(3)).await.unwrap_err();
    assert_eq!(
        describe(&err),
        "File changed on the server since the download started"
    );
    job.discard().await;
}

#[tokio::test]
async fn gives_up_when_nothing_moves() {
    let data = Arc::new(make_data(100_000));
    let (addr, _) = serve_faulty(data, Arc::new(|_| Fault::Status(503))).await;
    let job = Job::new(addr, 2, "giveup").await;
    let err = job.run(&fast_retry(2)).await.unwrap_err();
    assert_eq!(
        describe(&err),
        "Server error (HTTP 503); gave up after 3 attempts"
    );
    job.discard().await;
}

/// A host that caps connections: the segments over the cap keep waiting while
/// the others make progress, rather than failing the download.
#[tokio::test]
async fn connection_cap_does_not_fail_a_moving_download() {
    let data = Arc::new(make_data(400_000));
    let addr = serve_capped(data.clone(), 2).await;
    let job = Job::new(addr, 4, "cap").await;
    // three failures in a row would end a segment that counted only its own
    let retry = Retry::new(RetryPolicy {
        retries: 2,
        base_delay: Duration::from_millis(200),
        max_delay: Duration::from_millis(300),
        stall_timeout: Duration::from_secs(5),
    });
    job.run(&retry).await.unwrap();
    assert!(retry.count.load(Ordering::Relaxed) > 0);
    job.assert_matches(&data).await;
}

/// A playlist and a media segment that each fail once are fetched again; the
/// stream still completes byte-identical.
#[tokio::test]
async fn hls_retries_failed_fetches() {
    let segs: Vec<Vec<u8>> = (0..3).map(|i| make_data(20_000 + i * 1_000)).collect();
    let mut playlist = String::from(
        "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n",
    );
    let mut routes = HashMap::new();
    for (i, s) in segs.iter().enumerate() {
        playlist.push_str(&format!("#EXTINF:4.0,\nseg{i}.ts\n"));
        routes.insert(format!("/seg{i}.ts"), s.clone());
    }
    playlist.push_str("#EXT-X-ENDLIST\n");
    routes.insert("/v.m3u8".to_string(), playlist.into_bytes());
    let addr = serve_map(routes, 0, &["/v.m3u8", "/seg1.ts"]).await;

    let manager = QueueManager::new();
    manager.set_categorize(false);
    manager.set_retry_policy(fast_retry(3).policy);
    let dir = tmp_dir("retry");
    let id = manager.add_hls(
        format!("http://{addr}/v.m3u8"),
        dir.to_string_lossy().to_string(),
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);

    let it = manager.get(&id).unwrap();
    assert_eq!(it.retry_count, 2);
    let written = tokio::fs::read(&it.dest_path).await.unwrap();
    let expected: Vec<u8> = segs.into_iter().flatten().collect();
    assert!(written == expected, "stream with retried fetches differs");
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── link refresh ────────────────────────────────────────────────────────────

/// Manager that fails fast, writing into a fresh folder without categories.
fn refresh_manager(tag: &str) -> (QueueManager, PathBuf) {
    let manager = QueueManager::new();
    manager.set_categorize(false);
    manager.set_retry_policy(fast_retry(0).policy);
    (manager, tmp_dir(tag))
}

/// A download whose link died partway, on a server whose every GET drops.
async fn stopped_partway(manager: &QueueManager, dir: &Path, data: Arc<Vec<u8>>) -> String {
    let (old, _) = serve_faulty(data, Arc::new(|_| Fault::DropAfter(50_000))).await;
    let id = manager.add(
        format!("http://{old}/blob.bin"),
        dir.to_string_lossy().to_string(),
        1,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(manager, &id).await, DownloadStatus::Error);
    assert!(
        manager.get(&id).unwrap().downloaded_bytes > 0,
        "nothing written"
    );
    id
}

/// A download whose link was refused before a byte arrived.
async fn refused_at_once(manager: &QueueManager, dir: &Path) -> String {
    let (old, _) = serve_faulty(Arc::new(make_data(1_000)), Arc::new(|_| Fault::Status(403))).await;
    let id = manager.add(
        format!("http://{old}/blob.bin"),
        dir.to_string_lossy().to_string(),
        4,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(manager, &id).await, DownloadStatus::Error);
    id
}

/// Starting the download again in the browser carries on one stopped on an
/// expired link, matched by name, and leaves other stopped downloads alone.
/// The first part's request comes back as a web page: the link expired, and
/// the file is left as it was rather than restarted from that page.
#[tokio::test]
async fn page_instead_of_the_file_means_the_link_expired() {
    let data = Arc::new(make_data(400_000));
    // the plan's probe gets the file; every part after it, a page
    let probed = Arc::new(AtomicUsize::new(0));
    let fault = move |_| match probed.fetch_add(1, Ordering::SeqCst) {
        0 => Fault::None,
        _ => Fault::Page,
    };
    let (addr, _) = serve_faulty(data.clone(), Arc::new(fault)).await;
    let job = Job::new(addr, 4, "page").await;
    let err = job.run(&fast_retry(3)).await.unwrap_err();
    assert!(matches!(
        err.downcast_ref::<FetchError>(),
        Some(FetchError::LinkExpired)
    ));
    assert!(shinsoku_core::engine::retry::needs_new_link(&err));
    job.discard().await;
}

#[tokio::test]
async fn caught_link_carries_on_a_download_whose_link_expired() {
    let data = Arc::new(make_data(200_000));
    let fresh = serve(data.clone()).await;
    let (manager, dir) = refresh_manager("expired");
    let expired = refused_at_once(&manager, &dir).await;
    assert!(manager.get(&expired).unwrap().link_expired);
    let dropped = stopped_partway(&manager, &dir, data.clone()).await;
    assert!(!manager.get(&dropped).unwrap().link_expired);

    let url = format!("http://{fresh}/dl?token=abc");
    let other = manager
        .take_for_expired(url.clone(), Some("unrelated.zip".into()), vec![])
        .await;
    assert_eq!(other, None);

    let taken = manager
        .take_for_expired(url.clone(), Some("BLOB (1).bin".into()), vec![])
        .await;
    assert_eq!(taken.as_deref(), Some(expired.as_str()));
    assert_eq!(
        wait_done(&manager, &expired).await,
        DownloadStatus::Completed
    );
    let it = manager.get(&expired).unwrap();
    assert!(!it.link_expired);
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    assert_eq!(manager.get(&dropped).unwrap().status, DownloadStatus::Error);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn refreshed_link_resumes_where_it_stopped() {
    let data = Arc::new(make_data(300_000));
    let starts = Arc::new(Mutex::new(Vec::new()));
    let seen = starts.clone();
    let (new, _) = serve_faulty(
        data.clone(),
        Arc::new(move |start| {
            seen.lock().unwrap().push(start);
            Fault::None
        }),
    )
    .await;
    let (manager, dir) = refresh_manager("resume");
    let id = stopped_partway(&manager, &dir, data.clone()).await;
    let stopped = manager.get(&id).unwrap().downloaded_bytes as usize;

    let url = format!("http://{new}/blob.bin");
    manager.refresh_url(&id, url.clone(), None).await.unwrap();
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);

    let it = manager.get(&id).unwrap();
    assert_eq!(it.url, url);
    // a one-byte probe, then the rest from the byte it reached
    assert_eq!(*starts.lock().unwrap(), vec![0, stopped]);
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn refresh_refuses_a_different_file() {
    let other = serve(Arc::new(make_data(123_456))).await;
    let (manager, dir) = refresh_manager("other");
    let id = stopped_partway(&manager, &dir, Arc::new(make_data(300_000))).await;
    let before = manager.get(&id).unwrap();

    let err = manager
        .refresh_url(&id, format!("http://{other}/blob.bin"), None)
        .await
        .unwrap_err();
    assert_eq!(
        describe(&err),
        "That link is a different file (120.6 KB; this download is 293.0 KB)"
    );
    let it = manager.get(&id).unwrap();
    assert_eq!(it.url, before.url);
    assert_eq!(it.status, DownloadStatus::Error);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// With nothing written, the old plan (often sized from an error page) is
/// dropped and the new link probed afresh, whatever its size.
#[tokio::test]
async fn refresh_before_any_bytes_starts_over() {
    let data = Arc::new(make_data(250_000));
    let new = serve(data.clone()).await;
    let (manager, dir) = refresh_manager("fresh");
    let id = refused_at_once(&manager, &dir).await;
    assert_eq!(
        manager.get(&id).unwrap().error.as_deref(),
        Some("Access denied (HTTP 403); the link may have expired")
    );

    manager
        .refresh_url(&id, format!("http://{new}/blob.bin"), None)
        .await
        .unwrap();
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(it.total_bytes, data.len() as u64);
    assert_eq!(PathBuf::from(&it.dest_path), dir.join("blob.bin"));
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Regression: a failure before the first byte removes the temp file, and
/// Retry then found no file to resume into.
#[tokio::test]
async fn retry_after_failing_before_any_bytes() {
    let data = Arc::new(make_data(200_000));
    let refuse = Arc::new(AtomicBool::new(true));
    let flag = refuse.clone();
    let (addr, _) = serve_faulty(
        data.clone(),
        Arc::new(move |_| match flag.load(Ordering::SeqCst) {
            true => Fault::Status(503),
            false => Fault::None,
        }),
    )
    .await;
    let (manager, dir) = refresh_manager("retry0");
    let id = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        4,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Error);

    refuse.store(false, Ordering::SeqCst);
    manager.resume(&id);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Resuming after the partial file was deleted starts it over instead of
/// failing on the missing file.
#[tokio::test]
async fn resume_recreates_a_deleted_partial_file() {
    let data = Arc::new(make_data(300_000));
    let faulty = Arc::new(AtomicBool::new(true));
    let flag = faulty.clone();
    let (addr, _) = serve_faulty(
        data.clone(),
        Arc::new(move |_| match flag.load(Ordering::SeqCst) {
            true => Fault::DropAfter(50_000),
            false => Fault::None,
        }),
    )
    .await;
    let (manager, dir) = refresh_manager("deleted");
    let id = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        1,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Error);
    let it = manager.get(&id).unwrap();
    assert!(it.downloaded_bytes > 0);
    tokio::fs::remove_file(temp_path(Path::new(&it.dest_path)))
        .await
        .unwrap();

    faulty.store(false, Ordering::SeqCst);
    manager.resume(&id);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

async fn capture_post(port: u16, url: &str) -> reqwest::Response {
    reqwest::Client::new()
        .post(format!("http://127.0.0.1:{port}/api/add"))
        .header("X-Shinsoku-Token", "t")
        .json(&serde_json::json!({ "url": url, "cookie": "sid=fresh" }))
        .send()
        .await
        .unwrap()
}

#[tokio::test]
async fn captured_link_goes_to_the_waiting_download() {
    let data = Arc::new(make_data(200_000));
    let new = serve(data.clone()).await;
    let (manager, dir) = refresh_manager("capture");
    let id = refused_at_once(&manager, &dir).await;
    let server = capture::start(
        manager.clone(),
        dir.to_string_lossy().to_string(),
        0,
        "t".into(),
        vec![],
    )
    .unwrap();

    manager.await_link(Some(id.clone()));
    let resp = capture_post(server.port, &format!("http://{new}/blob.bin")).await;
    assert_eq!(resp.status(), 200);
    let body: serde_json::Value = resp.json().await.unwrap();
    assert_eq!(body["id"], id.as_str());
    assert_eq!(body["refreshed"], true);
    assert!(manager.refresh_target().is_none(), "still waiting");
    assert_eq!(manager.snapshot().len(), 1, "added a new download");

    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(it.headers.contains(&("Cookie".into(), "sid=fresh".into())));
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == *data);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn waiting_download_refuses_a_different_file() {
    let other = serve(Arc::new(make_data(5_000))).await;
    let (manager, dir) = refresh_manager("capture_other");
    let id = stopped_partway(&manager, &dir, Arc::new(make_data(300_000))).await;
    let server = capture::start(
        manager.clone(),
        dir.to_string_lossy().to_string(),
        0,
        "t".into(),
        vec![],
    )
    .unwrap();
    let other = format!("http://{other}/blob.bin");

    manager.await_link(Some(id.clone()));
    let resp = capture_post(server.port, &other).await;
    assert_eq!(resp.status(), 409);
    let body: serde_json::Value = resp.json().await.unwrap();
    let reason = "That link is a different file (4.9 KB; this download is 293.0 KB)";
    assert_eq!(body["error"], reason);
    let target = manager.refresh_target().expect("stopped waiting");
    assert_eq!(target.id, id);
    assert_eq!(target.error.as_deref(), Some(reason));
    assert_eq!(manager.snapshot().len(), 1);

    // nothing waiting: a capture adds a download, as before
    manager.await_link(None);
    let resp = capture_post(server.port, &other).await;
    assert_eq!(resp.status(), 200);
    let body: serde_json::Value = resp.json().await.unwrap();
    assert!(body.get("refreshed").is_none());
    assert_eq!(manager.snapshot().len(), 2);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn refreshed_playlist_continues_the_stream() {
    let segs: Vec<Vec<u8>> = (0..4).map(|i| make_data(15_000 + i * 1_000)).collect();
    let playlist = |n: usize| {
        let mut p = String::from(
            "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n",
        );
        for i in 0..n {
            p.push_str(&format!("#EXTINF:4.0,\nseg{i}.ts\n"));
        }
        p.push_str("#EXT-X-ENDLIST\n");
        p.into_bytes()
    };
    // the old host's link dies after two segments
    let mut old = HashMap::from([("/v.m3u8".to_string(), playlist(4))]);
    let mut new = HashMap::from([("/v.m3u8".to_string(), playlist(4))]);
    for (i, s) in segs.iter().enumerate() {
        if i < 2 {
            old.insert(format!("/seg{i}.ts"), s.clone());
        }
        new.insert(format!("/seg{i}.ts"), s.clone());
    }
    let short = HashMap::from([("/v.m3u8".to_string(), playlist(3))]);
    let old = serve_map(old, 0, &[]).await;
    let new = serve_map(new, 0, &[]).await;
    let short = serve_map(short, 0, &[]).await;

    let (manager, dir) = refresh_manager("hls_refresh");
    manager.set_max_connections(1);
    let id = manager.add_hls(
        format!("http://{old}/v.m3u8"),
        dir.to_string_lossy().to_string(),
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Error);
    assert_eq!(manager.get(&id).unwrap().segment_done, 2);

    let err = manager
        .refresh_url(&id, format!("http://{short}/v.m3u8"), None)
        .await
        .unwrap_err();
    assert_eq!(
        describe(&err),
        "That playlist has 3 segments; this download has 4"
    );

    manager
        .refresh_url(&id, format!("http://{new}/v.m3u8"), None)
        .await
        .unwrap();
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    let expected: Vec<u8> = segs.into_iter().flatten().collect();
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == expected);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── scheduled downloads ─────────────────────────────────────────────────────

/// Manager writing into a fresh folder without categories.
fn sched_manager(tag: &str) -> (QueueManager, PathBuf) {
    let manager = QueueManager::new();
    manager.set_categorize(false);
    (manager, tmp_dir(tag))
}

/// Off-peak hours, every day, that are open for the hour around now, or that
/// open an hour from now. Either way no edge falls inside a test's run.
fn set_hours(manager: &QueueManager, open: bool) {
    let now = chrono::Local::now();
    let mins = (now.hour() * 60 + now.minute()) as u16;
    let (start, end) = if open {
        ((mins + 1440 - 60) % 1440, (mins + 60) % 1440)
    } else {
        ((mins + 60) % 1440, (mins + 120) % 1440)
    };
    manager.set_off_peak(false, start, end, EVERY_DAY);
}

fn add_scheduled(manager: &QueueManager, addr: SocketAddr, dir: &Path) -> String {
    manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        true,
    )
}

/// Poll the download until `done` holds, then return it.
async fn wait_until(
    manager: &QueueManager,
    id: &str,
    done: impl Fn(&DownloadItem) -> bool,
) -> DownloadItem {
    for _ in 0..200 {
        if let Some(it) = manager.get(id).filter(|it| done(it)) {
            return it;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("download never got there");
}

async fn assert_saved(manager: &QueueManager, id: &str, data: &[u8]) {
    let it = manager.get(id).unwrap();
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == data);
}

#[tokio::test]
async fn scheduled_download_waits_for_off_peak_hours() {
    let data = Arc::new(make_data(200_000));
    let (addr, gets) = serve_faulty(data.clone(), Arc::new(|_| Fault::None)).await;
    let (manager, dir) = sched_manager("sched_wait");
    set_hours(&manager, false);
    let id = add_scheduled(&manager, addr, &dir);

    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert_eq!(manager.get(&id).unwrap().status, DownloadStatus::Queued);
    assert_eq!(
        gets.load(Ordering::SeqCst),
        0,
        "started outside off-peak hours"
    );

    set_hours(&manager, true);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    assert_saved(&manager, &id, &data).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// When off-peak hours end, a scheduled download goes back to waiting with the
/// bytes it has, and carries on from them when the hours open again.
#[tokio::test]
async fn off_peak_end_sends_scheduled_download_back_to_waiting() {
    let data = Arc::new(make_data(600_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("sched_stop");
    manager.set_speed_limit(150_000);
    set_hours(&manager, true);
    let id = add_scheduled(&manager, addr, &dir);
    wait_until(&manager, &id, |it| it.downloaded_bytes > 0).await;

    set_hours(&manager, false);
    assert_eq!(manager.get(&id).unwrap().status, DownloadStatus::Queued);
    // let the run unwind, then check nothing moves while the hours are closed
    tokio::time::sleep(Duration::from_millis(600)).await;
    let held = manager.get(&id).unwrap();
    assert_eq!(held.status, DownloadStatus::Queued);
    assert!(held.downloaded_bytes > 0 && held.downloaded_bytes < data.len() as u64);
    tokio::time::sleep(Duration::from_millis(1200)).await;
    let later = manager.get(&id).unwrap();
    assert_eq!(later.status, DownloadStatus::Queued);
    assert_eq!(later.downloaded_bytes, held.downloaded_bytes, "kept going");

    manager.set_speed_limit(0);
    set_hours(&manager, true);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    assert_saved(&manager, &id, &data).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn unscheduling_starts_at_once() {
    let data = Arc::new(make_data(100_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("sched_now");
    set_hours(&manager, false);
    let id = add_scheduled(&manager, addr, &dir);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(manager.get(&id).unwrap().status, DownloadStatus::Queued);

    manager.set_scheduled(&id, false);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    assert_saved(&manager, &id, &data).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Scheduling a running download outside off-peak hours holds it there.
#[tokio::test]
async fn scheduling_a_running_download_holds_it() {
    let data = Arc::new(make_data(600_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("sched_hold");
    manager.set_speed_limit(150_000);
    set_hours(&manager, false);
    let id = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        false,
    );
    wait_until(&manager, &id, |it| it.downloaded_bytes > 0).await;

    manager.set_scheduled(&id, true);
    let it = manager.get(&id).unwrap();
    assert!(it.scheduled);
    assert_eq!(it.status, DownloadStatus::Queued);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// A scheduled download cut off by the app closing waits for off-peak hours
/// again on the next launch, while any other comes back paused.
#[tokio::test]
async fn interrupted_scheduled_download_waits_after_restart() {
    let (manager, dir) = sched_manager("sched_restart");
    // the hours never open, so nothing starts
    let id = manager.add(
        "http://127.0.0.1:9/blob.bin".to_string(),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        true,
    );
    let mut scheduled = manager.get(&id).unwrap();
    scheduled.status = DownloadStatus::Downloading;
    let mut plain = scheduled.clone();
    plain.id = "plain".to_string();
    plain.scheduled = false;
    let path = dir.join("downloads.json");
    store::save(&path, &[scheduled, plain]).unwrap();

    let restored = QueueManager::with_store(path);
    assert_eq!(restored.get(&id).unwrap().status, DownloadStatus::Queued);
    assert_eq!(
        restored.get("plain").unwrap().status,
        DownloadStatus::Paused
    );
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn per_download_connections_can_pass_the_default() {
    let manager = QueueManager::new();
    manager.set_max_connections(8);
    let dir = tmp_dir("connections").to_string_lossy().to_string();
    let add = |name: &str, n: u8| {
        let url = format!("http://example.invalid/{name}");
        manager.add(url, dir.clone(), n, vec![], None, false)
    };
    let (more, fewer, silly) = (add("a.bin", 16), add("b.bin", 2), add("c.bin", 200));
    assert_eq!(manager.get(&more).unwrap().connections, 16);
    assert_eq!(manager.get(&fewer).unwrap().connections, 2);
    assert_eq!(manager.get(&silly).unwrap().connections, MAX_CONNECTIONS);
}

// ── pause all / resume all ──────────────────────────────────────────────────

/// Pause all stops the running download and the ones waiting behind it in one
/// step, so none starts in the slot it leaves; Resume all carries them all on.
#[tokio::test]
async fn pause_all_stops_running_and_waiting_downloads() {
    let data = Arc::new(make_data(600_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("pause_all");
    manager.set_max_simultaneous(1);
    manager.set_speed_limit(150_000);
    let add = |name: &str| {
        manager.add(
            format!("http://{addr}/{name}"),
            dir.to_string_lossy().to_string(),
            2,
            vec![],
            None,
            false,
        )
    };
    let ids = [add("a.bin"), add("b.bin"), add("c.bin")];
    // the oldest runs first, the other two wait for its slot
    let first = wait_until(&manager, &ids[0], |it| it.downloaded_bytes > 0).await;
    assert_eq!(first.status, DownloadStatus::Downloading);

    manager.pause_all();
    for id in &ids {
        assert_eq!(manager.get(id).unwrap().status, DownloadStatus::Paused);
    }
    // let the run unwind, then check nothing moves
    tokio::time::sleep(Duration::from_millis(800)).await;
    let held: Vec<DownloadItem> = ids.iter().map(|id| manager.get(id).unwrap()).collect();
    for it in &held {
        assert_eq!(it.status, DownloadStatus::Paused, "{} started", it.filename);
    }
    assert_eq!(held[1].downloaded_bytes + held[2].downloaded_bytes, 0);
    tokio::time::sleep(Duration::from_millis(600)).await;
    assert_eq!(
        manager.get(&ids[0]).unwrap().downloaded_bytes,
        held[0].downloaded_bytes,
        "kept going"
    );

    manager.set_speed_limit(0);
    manager.resume_all();
    let running = ids
        .iter()
        .filter(|id| manager.get(id).unwrap().status == DownloadStatus::Downloading)
        .count();
    assert!(running <= 1, "{running} running at once");
    for id in &ids {
        assert_eq!(wait_done(&manager, id).await, DownloadStatus::Completed);
        assert_saved(&manager, id, &data).await;
    }
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Resume all runs a failed download again, but leaves one whose link expired
/// waiting for a new link, since running it again can't help.
#[tokio::test]
async fn resume_all_retries_failures_but_not_expired_links() {
    let (manager, dir) = refresh_manager("resume_all");
    let expired = refused_at_once(&manager, &dir).await;
    let gone = manager.get(&expired).unwrap();
    assert!(gone.link_expired);
    let (addr, gets) = serve_faulty(
        Arc::new(make_data(200_000)),
        Arc::new(|_| Fault::DropAfter(50_000)),
    )
    .await;
    let failed = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        1,
        vec![],
        None,
        false,
    );
    assert_eq!(wait_done(&manager, &failed).await, DownloadStatus::Error);
    let before = gets.load(Ordering::SeqCst);

    manager.resume_all();
    for _ in 0..200 {
        if gets.load(Ordering::SeqCst) > before {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert!(
        gets.load(Ordering::SeqCst) > before,
        "the failed download didn't run again"
    );
    let still = manager.get(&expired).unwrap();
    assert_eq!(still.status, DownloadStatus::Error);
    assert!(still.link_expired);
    assert_eq!(still.error, gone.error);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── Shinsoku's own updates ──────────────────────────────────────────────────

fn sha256_hex(data: &[u8]) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(data)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

#[tokio::test]
async fn an_update_is_kept_only_when_its_checksum_matches() {
    let data = Arc::new(make_data(300_000));
    let addr = serve(data.clone()).await;
    let dir = tmp_dir("update_dl");
    let url = format!("http://{addr}/Shinsoku-0.6.0-windows-x64.zip");

    let dest = dir.join("Shinsoku-0.6.0-windows-x64.zip");
    let mut seen = 0;
    shinsoku_core::update::download(
        &build_client(),
        &url,
        &dest,
        &sha256_hex(&data),
        |got, _| seen = got,
    )
    .await
    .unwrap();
    assert!(tokio::fs::read(&dest).await.unwrap() == *data);
    assert_eq!(seen, data.len() as u64);

    let bad = dir.join("bad.zip");
    let err =
        shinsoku_core::update::download(&build_client(), &url, &bad, &"00".repeat(32), |_, _| {})
            .await
            .unwrap_err();
    assert!(err.to_string().contains("checksum"), "{err}");
    assert!(!bad.exists());
    assert!(!dir.join("bad.zip.part").exists());
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[test]
fn an_update_unpacks_to_its_folder() {
    let dir = tmp_dir("update_tar");
    let app = dir.join("src").join("Shinsoku-0.6.0-linux-x64");
    std::fs::create_dir_all(app.join("lib")).unwrap();
    std::fs::write(app.join("shinsoku"), b"bin").unwrap();
    std::fs::write(app.join("lib").join("libapp.so"), b"so").unwrap();
    let archive = dir.join("update.tar.gz");
    let made = std::process::Command::new("tar")
        .arg("-czf")
        .arg(&archive)
        .arg("-C")
        .arg(dir.join("src"))
        .arg("Shinsoku-0.6.0-linux-x64")
        .status()
        .unwrap();
    assert!(made.success());

    let root = shinsoku_core::update::extract(&archive, &dir.join("out")).unwrap();
    assert_eq!(root.file_name().unwrap(), "Shinsoku-0.6.0-linux-x64");
    assert_eq!(
        std::fs::read(root.join("lib").join("libapp.so")).unwrap(),
        b"so"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

/// Restarting to update stops every download and saves where each got to, so
/// the new version carries on from there.
#[tokio::test]
async fn holding_for_a_restart_saves_where_each_download_stopped() {
    let data = Arc::new(make_data(600_000));
    let addr = serve(data.clone()).await;
    let dir = tmp_dir("update_hold");
    let path = dir.join("downloads.json");
    let manager = QueueManager::with_store(path.clone());
    manager.set_categorize(false);
    manager.set_speed_limit(150_000);
    let id = manager.add(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        false,
    );
    wait_until(&manager, &id, |it| it.downloaded_bytes > 0).await;

    let held = manager.hold_for_restart(Duration::from_secs(5)).await;
    assert_eq!(held, vec![id.clone()]);
    let saved = store::load(&path);
    let it = saved.iter().find(|it| it.id == id).unwrap();
    assert_eq!(it.status, DownloadStatus::Paused);
    assert!(it.downloaded_bytes > 0 && it.downloaded_bytes < data.len() as u64);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── save as / name taken ────────────────────────────────────────────────────

fn add_saved(manager: &QueueManager, addr: SocketAddr, dir: &Path, save: SaveAs) -> String {
    manager.add_as(
        format!("http://{addr}/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        false,
        save,
    )
}

/// A name and folder picked in the Add dialog are kept, with no category
/// subfolder under the picked folder.
#[tokio::test]
async fn chosen_name_and_folder_are_kept() {
    let data = Arc::new(make_data(120_000));
    let addr = serve(data.clone()).await;
    let manager = QueueManager::new();
    manager.set_categorize(true);
    let dir = tmp_dir("save_as");
    let picked = dir.join("picked");
    std::fs::create_dir_all(&picked).unwrap();
    let id = add_saved(
        &manager,
        addr,
        &dir,
        SaveAs {
            filename: Some("re:named?.bin".into()),
            folder: Some(picked.to_string_lossy().to_string()),
            on_conflict: None,
            move_to: None,
        },
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(PathBuf::from(&it.dest_path), picked.join("re_named_.bin"));
    assert_saved(&manager, &id, &data).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Write `old` where the next download of blob.bin lands.
fn put_old_file(dir: &Path) -> PathBuf {
    let path = dir.join("blob.bin");
    std::fs::write(&path, b"old").unwrap();
    path
}

#[tokio::test]
async fn taken_name_keeps_both_by_default() {
    let data = Arc::new(make_data(60_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("name_rename");
    let old = put_old_file(&dir);
    let id = add_saved(&manager, addr, &dir, SaveAs::default());
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(PathBuf::from(&it.dest_path), dir.join("blob (1).bin"));
    assert_saved(&manager, &id, &data).await;
    assert_eq!(std::fs::read(&old).unwrap(), b"old");
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[tokio::test]
async fn overwrite_replaces_the_old_file() {
    let data = Arc::new(make_data(60_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("name_overwrite");
    manager.set_name_conflict(NameConflict::Overwrite);
    let old = put_old_file(&dir);
    let id = add_saved(&manager, addr, &dir, SaveAs::default());
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    assert_eq!(PathBuf::from(&manager.get(&id).unwrap().dest_path), old);
    assert_saved(&manager, &id, &data).await;
    assert!(!dir.join("blob (1).bin").exists());
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Skipping finishes on the file already there and leaves it as it was.
#[tokio::test]
async fn skip_leaves_the_old_file() {
    let data = Arc::new(make_data(60_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("name_skip");
    manager.set_name_conflict(NameConflict::Skip);
    let old = put_old_file(&dir);
    let id = add_saved(&manager, addr, &dir, SaveAs::default());
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(it.skipped);
    assert_eq!(PathBuf::from(&it.dest_path), old);
    assert_eq!((it.total_bytes, it.downloaded_bytes), (3, 3));
    assert_eq!(std::fs::read(&old).unwrap(), b"old");
    assert!(!temp_path(&old).exists());
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// A rule picked for one download wins over Settings.
#[tokio::test]
async fn a_download_picks_its_own_rule() {
    let data = Arc::new(make_data(60_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("name_own_rule");
    manager.set_name_conflict(NameConflict::Skip);
    put_old_file(&dir);
    let save = SaveAs {
        on_conflict: Some(NameConflict::Rename),
        ..SaveAs::default()
    };
    let id = add_saved(&manager, addr, &dir, save);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert!(!it.skipped);
    assert_eq!(PathBuf::from(&it.dest_path), dir.join("blob (1).bin"));
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

#[test]
fn destination_shows_the_folder_and_a_taken_name() {
    let manager = QueueManager::new();
    manager.set_categorize(true);
    let dir = tmp_dir("destination");
    let base = dir.to_string_lossy().to_string();

    let free = manager.destination(&base, "clip.mp4", None, false);
    assert_eq!(PathBuf::from(&free.folder), dir.join("Videos"));
    assert!(!free.taken);
    assert_eq!(free.free_name, "clip.mp4");

    std::fs::create_dir_all(dir.join("Videos")).unwrap();
    std::fs::write(dir.join("Videos").join("clip.mp4"), b"x").unwrap();
    let taken = manager.destination(&base, "clip.mp4", None, false);
    assert!(taken.taken);
    assert_eq!(taken.free_name, "clip (1).mp4");

    let picked = manager.destination(&base, "clip.mp4", None, true);
    assert_eq!(PathBuf::from(&picked.folder), dir);
    assert!(!picked.taken);
    let _ = std::fs::remove_dir_all(&dir);
}

/// A stream saved under a chosen name keeps the extension its segments need.
#[tokio::test]
async fn stream_keeps_a_chosen_name() {
    let playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n";
    let seg0 = make_data(30_000);
    let mut routes = HashMap::new();
    routes.insert("/playlist.m3u8".to_string(), playlist.as_bytes().to_vec());
    routes.insert("/seg0.ts".to_string(), seg0.clone());
    let addr = serve_map(routes, 0, &[]).await;
    let manager = QueueManager::new();
    manager.set_categorize(true);
    let dir = tmp_dir("stream_name");
    let id = manager.add_hls_as(
        format!("http://{addr}/playlist.m3u8"),
        "unused".to_string(),
        vec![],
        Some("Page title".into()),
        false,
        SaveAs {
            filename: Some("My clip.mp4".into()),
            folder: Some(dir.to_string_lossy().to_string()),
            on_conflict: None,
            move_to: None,
        },
    );
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(PathBuf::from(&it.dest_path), dir.join("My clip.ts"));
    assert!(tokio::fs::read(&it.dest_path).await.unwrap() == seg0);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

// ── several links at once ───────────────────────────────────────────────────

/// A batch keeps the order it was given (the first is the oldest, so it starts
/// first), queues playlists as streams and leaves out what isn't a web link.
#[tokio::test]
async fn a_batch_keeps_its_order_and_leaves_out_what_isnt_a_link() {
    let (manager, dir) = sched_manager("batch_order");
    set_hours(&manager, false); // scheduled, so nothing starts
    let urls = [
        "http://127.0.0.1:9/one.bin",
        "ftp://127.0.0.1/two.bin",
        "three.bin",
        "https://127.0.0.1:9/a/same.jpg",
        "http://127.0.0.1:9/b/same.jpg",
        "http://127.0.0.1:9/show.m3u8?t=1",
    ];
    let ids = manager.add_batch(
        urls.iter().map(|u| u.to_string()).collect(),
        dir.to_string_lossy().to_string(),
        4,
        vec![("Referer".into(), "http://127.0.0.1:9/".into())],
        true,
        None,
        Some("content://tree/batch".into()),
    );
    assert_eq!(ids.len(), 4);
    let items: Vec<DownloadItem> = ids.iter().map(|id| manager.get(id).unwrap()).collect();
    let names: Vec<&str> = items.iter().map(|it| it.filename.as_str()).collect();
    assert_eq!(names, ["one.bin", "same.jpg", "same.jpg", "show.mp4"]);
    assert_eq!(items[0].kind, DownloadKind::Http);
    assert_eq!(items[3].kind, DownloadKind::Hls);
    assert!(items.iter().all(|it| it.scheduled && it.headers.len() == 1));
    // each keeps where the app moves it once it's done
    assert!(items
        .iter()
        .all(|it| it.move_to.as_deref() == Some("content://tree/batch")));
    assert_eq!(items[0].connections, 4);
    // links that share a name keep both, whatever Settings say
    let rules: Vec<_> = items.iter().map(|it| it.on_conflict).collect();
    assert_eq!(
        rules,
        [
            None,
            Some(NameConflict::Rename),
            Some(NameConflict::Rename),
            None
        ]
    );
    // newest first: the last link on top, the first below the rest of the batch
    let order: Vec<String> = manager.snapshot().into_iter().map(|it| it.id).collect();
    let mut newest_first = ids.clone();
    newest_first.reverse();
    assert_eq!(order, newest_first);
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Files of one name in a batch all arrive, side by side, even when they plan
/// at the same moment and Settings say to replace.
#[tokio::test]
async fn same_names_in_a_batch_are_all_kept() {
    let data = Arc::new(make_data(80_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("batch_names");
    manager.set_max_simultaneous(3);
    manager.set_name_conflict(NameConflict::Overwrite);
    let old = put_old_file(&dir);
    let ids = manager.add_batch(
        ["a", "b", "c"]
            .iter()
            .map(|p| format!("http://{addr}/{p}/blob.bin"))
            .collect(),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        false,
        None,
        None,
    );
    let mut saved = Vec::new();
    for id in &ids {
        assert_eq!(wait_done(&manager, id).await, DownloadStatus::Completed);
        assert_saved(&manager, id, &data).await;
        saved.push(PathBuf::from(manager.get(id).unwrap().dest_path));
    }
    saved.sort();
    assert_eq!(
        saved,
        ["blob (1).bin", "blob (2).bin", "blob (3).bin"].map(|n| dir.join(n))
    );
    assert_eq!(std::fs::read(&old).unwrap(), b"old");
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// Held for the network (a phone set to Wi-Fi only, on mobile data), a
/// running download goes back to waiting with the bytes it has, nothing new
/// starts, and both carry on once the hold lifts.
#[tokio::test]
async fn network_hold_stops_and_restarts_downloads() {
    let data = Arc::new(make_data(600_000));
    let (addr, gets) = serve_faulty(data.clone(), Arc::new(|_| Fault::None)).await;
    let (manager, dir) = sched_manager("net_hold");
    manager.set_speed_limit(150_000);
    let running = manager.add(
        format!("http://{addr}/run/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        false,
    );
    let it = wait_until(&manager, &running, |it| it.downloaded_bytes > 0).await;
    assert_eq!(it.status, DownloadStatus::Downloading);

    manager.set_network_hold(true);
    assert!(manager.network_held());
    let held = wait_until(&manager, &running, |it| it.status == DownloadStatus::Queued).await;
    let kept = held.downloaded_bytes;
    let later = manager.add(
        format!("http://{addr}/later/blob.bin"),
        dir.to_string_lossy().to_string(),
        2,
        vec![],
        None,
        false,
    );
    tokio::time::sleep(Duration::from_millis(1200)).await;
    let gets_while_held = gets.load(Ordering::SeqCst);
    tokio::time::sleep(Duration::from_millis(600)).await;
    assert_eq!(
        gets.load(Ordering::SeqCst),
        gets_while_held,
        "fetched while held"
    );
    assert_eq!(manager.get(&later).unwrap().status, DownloadStatus::Queued);
    assert_eq!(
        manager.get(&running).unwrap().status,
        DownloadStatus::Queued
    );
    assert!(manager.get(&running).unwrap().downloaded_bytes >= kept);

    manager.set_speed_limit(0);
    manager.set_network_hold(false);
    for id in [&running, &later] {
        assert_eq!(wait_done(&manager, id).await, DownloadStatus::Completed);
        assert_saved(&manager, id, &data).await;
    }
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// A download saved for the app to move keeps where to; once moved, the
/// download points at its new place and has nothing left to move.
#[tokio::test]
async fn a_moved_download_points_at_its_new_place() {
    let data = Arc::new(make_data(50_000));
    let addr = serve(data.clone()).await;
    let (manager, dir) = sched_manager("relocate");
    let save = SaveAs {
        move_to: Some("content://tree/primary%3AMovies".into()),
        ..SaveAs::default()
    };
    let id = add_saved(&manager, addr, &dir, save);
    assert_eq!(wait_done(&manager, &id).await, DownloadStatus::Completed);
    let it = manager.get(&id).unwrap();
    assert_eq!(
        it.move_to.as_deref(),
        Some("content://tree/primary%3AMovies")
    );
    let name = it.filename.clone();

    assert!(manager.relocate(
        &id,
        "content://doc/primary%3AMovies%2Fclip.bin".into(),
        "/storage/emulated/0/Movies".into(),
        "clip.bin".into(),
    ));
    let it = manager.get(&id).unwrap();
    assert_eq!(it.move_to, None);
    assert_eq!(it.dest_path, "content://doc/primary%3AMovies%2Fclip.bin");
    assert_eq!(it.dest_dir, "/storage/emulated/0/Movies");
    assert_eq!(it.filename, "clip.bin");
    assert_ne!(name, "clip.bin");
    assert!(!manager.relocate("no-such-id", "a".into(), "b".into(), "c".into()));
    let _ = tokio::fs::remove_dir_all(&dir).await;
}

/// The app's browser hands its links to the engine first: to the download
/// waiting for a new link, else to one whose link expired, else back to the
/// app for a new download.
#[tokio::test]
async fn browser_links_carry_on_waiting_and_expired_downloads() {
    let data = Arc::new(make_data(200_000));
    let fresh = serve(data.clone()).await;
    let (manager, dir) = refresh_manager("browser_link");

    // nothing waits and nothing matches: a new download
    let url = format!("http://{fresh}/blob.bin?t=1");
    let none = manager
        .take_browser_link(
            url.clone(),
            Some("other.zip".into()),
            vec![],
            DownloadKind::Http,
        )
        .await
        .unwrap();
    assert_eq!(none, None);

    // expired, matched by name
    let expired = refused_at_once(&manager, &dir).await;
    let taken = manager
        .take_browser_link(
            url.clone(),
            Some("blob.bin".into()),
            vec![],
            DownloadKind::Http,
        )
        .await
        .unwrap();
    assert_eq!(taken.as_deref(), Some(expired.as_str()));
    assert_eq!(
        wait_done(&manager, &expired).await,
        DownloadStatus::Completed
    );

    // waiting for a new link: a stream is refused with a reason, the file taken
    let dropped = stopped_partway(&manager, &dir, data.clone()).await;
    manager.await_link(Some(dropped.clone()));
    let refused = manager
        .take_browser_link(
            format!("http://{fresh}/a.m3u8"),
            None,
            vec![],
            DownloadKind::Hls,
        )
        .await;
    assert!(refused.is_err());
    assert_eq!(manager.refresh_target().unwrap().id, dropped);
    let taken = manager
        .take_browser_link(url, None, vec![], DownloadKind::Http)
        .await
        .unwrap();
    assert_eq!(taken.as_deref(), Some(dropped.as_str()));
    assert!(manager.refresh_target().is_none());
    assert_eq!(
        wait_done(&manager, &dropped).await,
        DownloadStatus::Completed
    );
    assert_saved(&manager, &dropped, &data).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
}
