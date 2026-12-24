# Decisions

Why Shinsoku is built the way it is. Each entry is a choice that was made on purpose and
would be expensive to reverse; the code is the specification for everything else.

## Tech stack — Flutter + Rust via `flutter_rust_bridge` v2

- **Rust** (`core/`) is the download engine: chunking, multi-segment parallel
  downloads, queueing, resume, protocol handling. Compiled as a native library.
- **Flutter** (`app/`) is all of the UI, for Windows, Android and Linux from one
  codebase.
- **`flutter_rust_bridge` v2** generates type-safe async Dart bindings from Rust.

Considered and rejected:

- **Tauri v2** — Android support was still experimental, and a web UI was the less
  familiar stack.
- **Flutter only** — Dart's async I/O is fine for a first version but cannot match
  Rust's thread-level parallelism for a high-throughput engine.

Platform priority: Windows first, then Android, then Linux. macOS and iOS are out of
scope unless added later.

## Scope of 1.0

1.0 is a complete download manager with the same features on Android and on desktop.
[roadmap.md](roadmap.md) lists them and tracks what is built.

## Resolved

- **State management** — Riverpod (`flutter_riverpod`). Engine state is surfaced
  through providers, and widgets watch narrow slices (per row, the id list, derived
  counts) so a progress tick never rebuilds a whole screen.
- **Persistence** — engine-side, not Hive or Drift. The download list and completed
  history serialise to one JSON file written atomically by `core/src/storage/store.rs`
  (sibling temp file, then rename). Keeps download state in Rust, where it is owned.
- **Browser extension channel** — a token-protected loopback HTTP server in the Rust
  core (`core/src/capture/`), not native messaging: one fewer IPC hop, and no
  per-browser registry or manifest install. The extensions live in `extension/`
  (Chromium and Firefox MV3). Each browser makes its own key and asks to be let in;
  the user says yes in the app (see the next entry). The app's single pairing code
  still works, for an extension that can't ask.
- **Getting the extension into the browser** — the desktop build carries it beside the
  executable (CMake installs `extension/shared` with each manifest), and **Add to**
  a browser in Settings hands it over. Neither engine lets an app install an extension
  silently: Chromium takes one from outside its store only unpacked in Developer mode
  (`--load-extension` is gone from branded builds, and a policy install needs a managed
  machine), and Firefox keeps only add-ons Mozilla signed. So the release signs the
  Firefox build on AMO as unlisted, which is self-distribution, not a listing, when
  `AMO_JWT_ISSUER` and `AMO_JWT_SECRET` are set, and the app opens that `.xpi` in the
  browser for its one-click prompt. For Chromium the app copies the unpacked folder into
  its data folder, which survives the app's folder being replaced, refreshes the copy
  when the bundled one changes, opens the extensions page and highlights the folder to
  drag. Pairing needs no paste, and nothing is handed out: the extension makes a
  random key and `POST`s it to `/api/pair`; the app comes to the front and asks the
  user, showing a code made from the key ("A3F-91C") that the extension shows too.
  Let in, the key works like the token; **Forget** in Settings drops it. Only an
  extension `Origin` at a loopback `Host` may ask (no web page, no DNS rebinding), one
  browser at a time, and an ask lapses after two minutes. An earlier version opened a
  ten-minute window after **Add to** in which `/api/pair` gave the app's token to the
  first extension that asked; asking the user instead needs no window, works for an
  extension added any way, and lets each browser be shut out on its own. CORS headers
  go to extension origins only, for a Firefox that holds back host access. A store
  listing would make the Chromium path one click as well and is still open.
- **File integrity (MD5 / SHA-256)** — a streaming hash after completion in
  `core/src/storage/integrity.rs`. An optional expected digest, from the Add dialog or
  a capture payload, is verified; the algorithm is inferred from the digest length.
- **App settings persistence** — app-side JSON
  (`app/lib/src/services/settings_service.dart`, `settings.json` beside the download
  store), surfaced through `settingsProvider`. Values the engine applies (connections,
  simultaneous downloads, download limit, categorize, off-peak hours) are pushed into the
  core on load and on change; disk writes are debounced so slider drags do not thrash
  the file.
- **Off-peak hours and the scheduler** — one window in the engine, with two uses. A
  scheduled download (`DownloadItem.scheduled`) waits in the queue until off-peak hours
  open, and when they close it goes back to waiting, keeping its bytes, rather than
  pausing; with **Full speed off-peak** on, the limiter also runs unthrottled inside
  them. One window rather than a scheduler with its own times, because both answer the
  same question — when the connection is free or cheap — and a second pair of times
  would only have to be kept in step with the first. The hours are minutes since local
  midnight plus a day mask (bit 0 = Monday); hours that wrap past midnight belong to
  the day they begin on, and `start == end` never opens. The aggregator re-evaluates
  them about once a second (`core/src/queue/manager.rs`), so crossing an edge starts or
  stops scheduled downloads and flips the rate on its own. A scheduled download cut off
  by quitting comes back waiting, not paused, since it runs unattended.
  **Cap upload / seeding** has no engine counterpart — there is no upload path — so the
  setting persists but does nothing until torrent support lands.
- **HLS stream capture (M3U8)** — an engine path, not a separate manager.
  `DownloadItem.kind` discriminates `Http` and `Hls`; `run_hls` in
  `core/src/queue/manager.rs` parses the playlist (`core/src/protocols/hls.rs`), picks
  the highest-bitrate variant, downloads segments with `buffered(N)` (bounded
  concurrency, ordered append), decrypts AES-128 (`aes`, `cbc`) and concatenates them.
  Sound that is a stream of its own (`#EXT-X-MEDIA` with a `URI`) goes through the same
  steps after the video, into a temp file of its own. Video on demand only: a playlist
  without `#EXT-X-ENDLIST` is rejected; `SAMPLE-AES` and DASH are not supported.
  Progress is segment-count based but travels in the byte fields: `downloaded_bytes` is
  the bytes committed to both files (the exact resume anchor — resume truncates the temp
  files to it) and `total_bytes` a self-refining estimate. Detection is a
  `webRequest` sniffer in `extension/shared/background.js` feeding the toolbar popup,
  which posts to `/api/add-stream`; pasting an `.m3u8` URL into Add also works, because
  `probe_url` flags it and the app calls `add_stream`.
- **Streams are saved as MP4 by our own remuxer** (`core/src/mux/`), not FFmpeg. What HLS
  needs is narrow (H.264 and AAC out of MPEG-TS, AAC out of ADTS, anything out of
  fragmented MP4), while FFmpeg would add tens of megabytes to every build, a native build
  per platform and a second licence. Nothing is encoded again: samples are copied, so it
  runs at disk speed and holds only the sample tables in memory. It works on the finished
  parts rather than while downloading, so a pause at any point resumes from the parts, and
  a stream it can't handle is still there to keep as a `.ts`; the price is room for a
  second copy for a moment. The index goes at the end of the file, which needs one pass
  instead of two and only matters to a player reading over HTTP. Timestamps that jump, as
  around an ad on its own clock, carry on from where the stream was, by the same amount in
  every track, so sound and picture stay together. A fragmented MP4 with its sound inside
  is already one file and is left as it is.
- **Retry and failure handling** — in the engine, per segment.
  `run_segments` (`core/src/engine/orchestrator.rs`) gives each segment its own retry
  loop, so one bad connection reconnects from its own offset while the others keep
  going; only a permanent failure, or one that outlasts the budget, cancels the rest.
  `core/src/engine/retry.rs` decides what is worth retrying: dropped or stalled
  connections, timeouts, 408, 425, 429 and most 5xx. Missing files, denied access,
  416, disk errors and a changed file are not. Backoff is 0, 1, 2, 4… up to 30 s
  with jitter. A segment gives up after 9 retries in a row during which the
  **download as a whole** made no progress: a host that caps connections per client
  answers the extra segments with 503, and those segments must wait for a slot, not
  fail a download that is still moving. Stalls are a 30 s timeout on response
  headers and on each body read; connecting has its own 15 s timeout.
- **Segment offsets count flushed bytes only.** `SegmentWriter`
  (`core/src/storage/partial.rs`) advances the segment counter after a flush, never on
  a buffered write, and every exit path flushes. The counter is the resume anchor that
  the aggregator checkpoints, so counting buffered bytes let an error, a crash or
  **Quit** record an offset past the data on disk, and resume left a hole of zeros.
  Flushes happen every 256 KiB or 50 ms, so progress still moves on slow links.
- **Range responses are checked, not trusted.** A ranged request must come back
  `206` with a `Content-Range` that starts at the requested byte and, when it states
  a size, matches the planned one. A `200` is accepted only for a segment that starts
  at byte 0, which restarts from there, and writes never pass the segment's end.
  Change detection is the size check, not `If-Range`: CDN edges that disagree on an
  `ETag`, or a `Last-Modified` stamped per request, would turn working downloads
  into hard failures.
- **Refreshing a link** — in the engine. `QueueManager::refresh_url`
  (`core/src/queue/manager.rs`) swaps a stopped download's link only after checking
  that the new one serves the same file: the same size, read from a one-byte ranged
  `GET` (`probe_range` in `core/src/protocols/http.rs`, because some hosts answer
  `HEAD` differently from `GET`), or for HLS the same number of segments. Then the
  download resumes from the bytes it kept. A download that wrote nothing has no file to
  match, and its old plan may be sized from an error page, so it is probed again from
  scratch. The Refresh link dialog also arms `await_link`: while it is open, the next
  link the extension sends goes to that download, with the browser's fresh cookies,
  instead of becoming a new one. A refused link gets `409` and the reason, so the
  extension leaves the browser's own download alone. Each item records the folder it
  was added to (`dest_dir`), so a second plan puts the file under that folder rather
  than inside the first plan's category subfolder.
- **Expired links** — a fault of the link, not of the download, so the engine names it
  and the app leads with the one fix. A segment that asks for part of a file and gets a
  web page, or any answer but that part, fails with `FetchError::LinkExpired`: a host
  that never served parts is planned as one segment, so it never asks. That, and HTTP
  401, 403, 404 or 410, sets `link_expired` on the item (`needs_new_link` in
  `core/src/engine/retry.rs`). The app then shows **Get a new link**, which opens the
  page the download came from (its `Referer`) and the Refresh link dialog, rather than a
  red error and **Retry**. Without the dialog open, a capture still lands on it:
  `take_for_expired` matches a captured file to an expired download by name (ignoring
  the ` (1)` a second copy gets, case and `%` escapes, and using the browser's file
  name, since a signed link's URL often has none), and `refresh_url` checks the size,
  so starting the download again on the site carries it on. No match, or a different
  size, adds it as a new download.
- **Starting at sign-in, and one copy at a time** — app-side, with the operating system
  as the source of truth: `app/lib/src/services/autostart_service.dart` writes the
  per-user `Run` key on Windows (an XDG autostart entry on Linux) and reads it back,
  rather than keeping a flag in `settings.json` that Task Manager could contradict;
  Task Manager's **Disable** mark in `StartupApproved\Run` counts as off. The entry
  launches with `--autostart`, which the Windows runner reads to skip showing the
  window, so the app starts in the tray. Starting with the system makes a second copy
  likely — opened from the Start menu while the first sits in the tray — and two copies
  would run two engines over the same download files, so the runner holds a per-session
  mutex (`windows/runner/main.cpp`): a second launch finds the first copy's window by a
  window property and posts it a message, which reaches Dart over the
  `shinsoku/instance` channel and shows the window, then exits. `launch_at_startup`
  was not used: it pins an older `win32` than `package_info_plus` needs. Android is
  not done: starting on boot needs only the normal `RECEIVE_BOOT_COMPLETED`
  permission, but Android 15 no longer lets a boot receiver start a `dataSync`
  service, so it needs another way to resume downloads.
- **The Android build** — a Gradle task, `buildRustEngine` in
  `app/android/app/build.gradle.kts`, runs `cargo ndk` before every build and packages
  `libshinsoku_core.so` for each ABI, the way the Windows CMake target bundles the DLL;
  not cargokit, so both platforms build the engine the same plain way. It builds only
  the ABIs Flutter asks for, so `flutter run` on a phone compiles one. The minimum is
  Android 11 (API 30): from there an app can create files in the shared Download folder
  by path without a storage permission, which the engine needs because it writes by
  path. `MainActivity` hands Dart that folder's path over `shinsoku/storage`, and
  downloads go to `Download/Shinsoku`, where people's file managers show them.
  Supporting Android 10 and older would mean the system file picker or MediaStore
  copies instead. Phones get their own shell (`app/lib/src/ui/mobile/`): tabs along the
  bottom, a compact download row, and each download's page pushed as a route so the
  back gesture works. The detail, add, settings and completed screens are shared with
  desktop and stack into one column below 600 logical pixels (`isCompact`). Window,
  tray, autostart and the extension's capture server stay desktop only (`isDesktop`).
- **Downloading in the background on Android, and progress outside the window** — a
  foreground service of type `dataSync` (`DownloadService.kt`) holds the process in
  the foreground while anything is downloading or queued to start; without it Android
  freezes the app the moment it leaves the screen. Its notification is the progress
  view: a low-importance channel, so it sits in the shade and status bar without sound
  or a pop-up. The engine lives in Dart's isolate, so the Flutter engine is started by
  `ShinsokuApplication` and cached rather than created by the activity: closing the
  window leaves Dart and the downloads running. Dart decides when the service runs and
  what it says (`progressReporterProvider`, from a `ProgressSummary` of the list),
  pushing about once a second and at once when a download starts or stops; the same
  summary is the tray's hover text on Windows and a line atop its menu on Linux, which
  has no hover text. Android only lets an app start the service while it is on screen,
  so a download that starts later — an off-peak one, say — runs only once the app is
  opened. Android 15 caps `dataSync` at six hours a day, after which the service stops
  and downloads carry on only while the app is open; user-initiated data transfer jobs
  (Android 14 and later) have no such cap and are the way past it if that proves too
  tight. Asking for the notification permission waits for the first download.
- **Links from other apps on Android** — `MainActivity` takes `ACTION_SEND` text (the
  share sheet) and `ACTION_VIEW` of an `http(s)` link with a MIME type (apps that hand
  a download to a download manager), and Dart pulls the text over `shinsoku/links`
  and finds the link in it. The view filter names a type and leaves out `BROWSABLE`:
  a link to a web page carries no type, so Shinsoku never stands in for a browser, and
  since Android 12 a generic web link opens in the default browser anyway unless the
  app is verified for the domain. The activity is `singleTask`, because every window
  shares the one cached Flutter engine and a second activity in the sharing app's task
  would take it from the first. The clipboard has no change event Android lets a
  background app see, so the copied-link offer looks when the app comes to the front.
  Android 12 and later tell the user each time an app reads the clipboard, so the
  activity first describes the clip without reading it (its timestamp, whether it is
  text, and on Android 12 and later whether the system found a link in it) and Dart
  reads the text only for a clip it hasn't seen that may hold a link.
- **Finished-download notifications** — Dart spots a download that finishes or fails
  by comparing each download list with the last (`finishReporterProvider`), then waits
  a second and a half, so downloads that end together share one notification. Android
  posts it from Kotlin (`FinishedNotice.kt`) on a channel of its own at default
  importance, beside the silent progress one; tapping it for a finished file opens the
  file through a `FileProvider`. On Windows the runner shows the toast with C++/WinRT
  (`windows/runner/notices.cpp`) from XML Dart builds. Windows shows toasts only from
  an app it knows, so the first notice registers an AppUserModelID under `HKCU`, with
  no Start menu shortcut needed, and a COM callback the process registers takes the
  clicks, which therefore work only while Shinsoku runs; in the tray it does. The
  `flutter_local_notifications_windows` package does the same but includes ATL, an
  optional Visual Studio component this build doesn't otherwise need. Linux uses the
  `flutter_local_notifications_linux` package on its own: pure Dart over D-Bus,
  without the app-facing plugin, whose Android half would duplicate the Kotlin and
  need core library desugaring. On desktop, clicking the notification brings the
  window back and opening the file is a button of its own, so a stray click never runs
  a downloaded program; on Android, nothing a tap opens runs without the system asking
  first.
- **Choosing the download folder** — an app setting (`downloadDir` in
  `settings.json`, empty for the default), since the engine already takes a folder
  with every download and keeps it on the item (`dest_dir`), so downloads already
  added stay put. `downloadDirProvider` falls back to the default when the picked
  folder can't be created, and Settings says so. The capture server's folder changes
  in place (`set_capture_dir`) instead of restarting the server: the old listener
  closes asynchronously, so a restart could find the port still taken, bind the next
  one and unpair the extension. The picker is `file_selector_windows` and
  `file_selector_linux` called through the platform interface, without the app-facing
  `file_selector`, whose iOS and web halves would ship unused (the Android half came
  later, for opening a file of links). Android keeps
  `Download/Shinsoku` for now: the engine writes by path, and the system folder
  picker hands back a document URI, so a choice there means mapping that URI to a
  path the app may write, which only works inside shared folders such as Download.
- **A download's own name and folder, and a name already taken** — in the engine, on
  the item: `chosen_name` beats the name the server suggests when the download is
  planned, `folder_chosen` keeps a folder picked in the Add dialog free of category
  subfolders, and `on_conflict` holds a rule picked there (`None` follows Settings,
  read when the download is planned, so captured downloads follow it too). The Add
  dialog asks the engine (`plan_destination`) where the file would land, so the folder
  it shows and its "already there" notice use the engine's own category and naming
  rules. Keep both is the old ` (n)` numbering. Replace writes to the usual partial
  file and renames it over the old one, so the old file stays until the new one is
  whole; when another download's partial file has that name, it keeps both instead,
  since two downloads can't share one. Skip finishes the download, unread, on the file
  already there, marked `skipped`, rather than failing it: retrying would only skip
  again, and the file the user wanted is there. A download claims its name by
  creating its partial file with create-new when it is planned, so two downloads
  planned at once can't both pick the same free name.
- **Adding several links** — the app reads the links, the engine adds them. Finding
  links in text and expanding `[1-20]`, `[01-20]` and `[a-z]` is input handling, like
  reading one link from shared text (`models/links.dart`), so it runs in Dart, where
  the dialog can list every link as it is typed without a bridge call per keystroke.
  The engine's `add_batch` then queues the list under one lock, saves once and starts
  them in the order given. Links in one batch whose names match always keep both, as
  `name (n)`, whatever **When a name is taken** says: a series like
  `photos/[1-20]/full.jpg` would otherwise replace or skip its own files. A batch
  stops at 1,000 links (`MAX_BATCH`, mirrored in the app), which keeps the store and
  the list a size that stays quick. **Open a file** uses `file_selector_android` on
  Android, through the same platform interface as the desktop pickers.
- **The quick add key** — `RegisterHotKey` in the Windows runner, not a plugin. The
  runner already answers the single-instance message on `shinsoku/instance`; the key
  goes the same way (`quickAddKey` from Dart holds or lets go of Alt+Shift+D, a
  `WM_HOTKEY` sends `quickAdd` back), so no package and no Linux build dependency.
  Windows only: a Wayland session gives an app no global keys, and an X11-only key
  would work for some Linux users and silently not for others. It brings up the main
  window with the Add dialog rather than a window of its own, since Flutter runs one
  window per engine here and the dialog is the one people already know.
- **CI/CD** — GitHub Actions. `ci.yml`: version check (Ubuntu), Rust fmt, clippy and
  tests (Ubuntu), Flutter format check, analyze and tests (Windows), a Linux build
  that launches under Xvfb (Ubuntu), and debug APKs of both Android flavors, checking
  the foss one carries no Google code (Ubuntu). `release.yml`: a `v*` tag or a manual
  dispatch builds Windows, packages the extensions and checksums, and opens a draft
  GitHub Release; then it builds the foss APKs, signed with the release key from the
  repository secrets, adds them to the draft, and keeps the Play bundle as an
  artifact; then it adds a Linux x64 tarball. The Linux build, in CI and in the
  release, runs on a pinned Ubuntu 24.04 image rather than `ubuntu-latest`: the
  image's glibc is the oldest one the build runs on, and the release notes name it.
  Flutter is pinned too (`FLUTTER_VERSION` in both workflows, now 3.50.2) rather
  than following the newest stable: 3.50 broke the build without a change here, by
  raising the Android Gradle, AGP and Kotlin minimums and deprecating
  `package:flutter/material.dart` for the `material_ui` package. Moving to a new
  Flutter is a change of its own, made in both workflows at once.
  A distribution package (AppImage, Flatpak or `.deb`) is still to choose.
- **Store builds** — two Android flavors from one codebase. `foss` is what GitHub
  releases, F-Droid and source builds ship: no Google code at all, which F-Droid
  requires, and CI checks the APK for it. `play` is the Google Play build. It skips
  the GitHub update check, since Play updates the app and its rules forbid pointing
  anywhere else for updates, and it is the only place Play Billing will go. Play
  rejects donation links unless they go to a validated tax-exempt organisation, so
  supporting the project from the Play build has to go through Play Billing. Its code
  will be our own Kotlin in `src/play/`, not the `in_app_purchase` plugin: a Flutter
  plugin can't be limited to one flavor, so the plugin would put the billing library
  in the foss build too. The Dart side reads the flavor through `appFlavor`
  (`app/lib/src/store.dart`). Desktop builds have no flavor and count as foss. Android
  builds always name the flavor. `default-flavor` in `pubspec.yaml` would spare that,
  but it applies to desktop builds too, and newer Flutter versions then move their
  output under a flavor directory. The play code stays in this repository, and the
  README's licence section adds a GPLv3 section 7 permission to link with the Play
  Billing Library.

- **Updating itself** — from GitHub releases, signed. The last release job writes
  `update.json` (the version and each file's SHA-256, from `SHA256SUMS.txt`) and signs
  it with an Ed25519 key kept in the `UPDATE_SIGNING_KEY` secret. The app keeps the
  public half (`core/src/update/public_key.txt`, made with `tool/update-key.ps1`) and
  refuses a list it didn't sign or one naming another version, so an older release
  can't pass for a newer one; each file is hashed as it downloads (`core/src/update/`).
  Ed25519 through `ring`, already in the tree through rustls, and openssl in CI, rather
  than minisign. A build without the key, a folder it can't write to, or a release
  without `update.json` (made without the secret) links to the release page instead.
  On desktop the app is a folder of files, some of which Windows won't let be replaced
  while it runs (loaded DLLs, memory-mapped data), so the running copy doesn't swap
  itself. It stops its downloads and saves the list once every run has let go
  (`hold_for_restart`), notes them, starts the new copy where it was unpacked with
  `--apply-update <folder>`, and quits. That copy shows no window and skips the
  single-instance check; it copies each file beside its target and renames it over,
  trying again until the old copy lets go, then starts the installed app, which resumes
  the downloads. Android hands the APK to the system installer: the foss build declares
  `REQUEST_INSTALL_PACKAGES`, and Play, which updates its own build, never runs this. A
  build for F-Droid would need it turned off.
- **The look** — written down in [design.md](design.md): colour only where it means
  something, flat panels lit by hairlines, lists as tables, the system's own font for
  body text with Space Grotesk headings and JetBrains Mono figures. The tokens are
  `SColors` and `SText` in `app/lib/src/theme/`; new screens use the widgets in
  `app/lib/src/ui/widgets/` rather than new values. On desktop a selected download
  opens in a pane beside the list instead of a page of its own, so the list stays in
  view; a phone keeps a page, which uses the same single column.
- **Android download folders** — the engine keeps writing by path. A folder from
  Android's picker that maps to a path Shinsoku may write (most of Download and
  Documents) is used directly; any other is saved to in a staging folder in the app's
  own external storage, on the same volume, and `Storage.kt` moves each finished file
  in through the picker's grant (a rename when Android allows it, else a copy). The
  download carries where it goes (`SaveAs.move_to`) and points at the moved file after
  (`relocate_download`), so nothing in the engine knows about content links. Writing
  through a file descriptor from the picker was ruled out: every segment worker opens
  the file, and the descriptor wouldn't survive a restart.
- **Wi-Fi only** — Android's default network callback says whether the connection is
  metered; Dart turns "Wi-Fi only and metered" into one engine switch,
  `set_network_hold`, which sends running downloads back to waiting and starts nothing
  until it lifts. Metered rather than cellular, so a phone's hotspot counts too.
- **Built-in browser (Android)** — Android's WebView, one per tab, owned by Kotlin
  (`browser/`) for the life of the process and drawn inside the Flutter UI as a
  platform view, so the toolbar, tabs and menus follow docs/design.md. Our own channel
  rather than `webview_flutter` or a heavier plugin: the browser needs WebView's
  download listener, request interception, multi-profile and document-start scripts,
  which the plugins don't all expose. Two dependencies come with it: `androidx.webkit`
  (private tabs in a profile of their own, scripts from the start of a document, and
  messages from pages that say which frame sent them) and OkHttp (only for secure DNS).
  - Blocking runs on WebView's request threads, so the filter engine is Kotlin
    (`Blocker.kt`), indexed by host and by a word every match must contain. Rules it
    can't apply in full (scriptlets, `$redirect`, `$csp`, procedural hiding) are left
    out rather than half applied.
  - WebView has no DNS setting, so with secure DNS on the browser loads pages and their
    files itself through OkHttp with a DoH or DoT resolver of its own, and hands
    WebView the response. Requests with a body still go through WebView.
  - Passwords sit in one file encrypted with an Android keystore key. Pages talk only
    through a web message listener, which says which origin and frame sent a message; a
    saved password reaches a page only when the user taps Fill, on its own site.
  - Translation opens the page through Google Translate rather than shipping a model.

## Open
- **Committing generated bridge files.** They are committed today: CI and release
  builds use them and never run codegen, so they must be regenerated and committed in
  the same commit as any change to `core/src/api.rs`.
