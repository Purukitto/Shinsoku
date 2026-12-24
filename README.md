<p align="center">
  <img src="docs/assets/logo.png" alt="Shinsoku logo" width="112" height="112" />
</p>

<h1 align="center">Shinsoku</h1>

<p align="center">
  <em>神速 — godspeed.</em>
</p>

<p align="center">
  A fast, open-source download manager. Multi-segment parallel downloads, exact resume,
  HLS video capture and a browser extension, on a Rust engine with a Flutter UI.
</p>

<p align="center">
  <a href="https://github.com/Purukitto/Shinsoku/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/Purukitto/Shinsoku/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/Purukitto/Shinsoku/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Purukitto/Shinsoku?display_name=tag&sort=semver"></a>
  <a href="LICENSE"><img alt="GPL-3.0 licence" src="https://img.shields.io/badge/licence-GPL--3.0-blue.svg"></a>
  <img alt="Platform" src="https://img.shields.io/badge/platform-Windows%2010%2B-lightgrey">
</p>

<!-- SEO: free open source download manager, fast multi-threaded download accelerator for
     Windows, m3u8 / HLS video downloader, Flutter Rust desktop app -->

---

Shinsoku splits every download into parallel byte-range segments and writes each one
straight into its slot of a preallocated file, so a single transfer can use the whole
connection instead of whatever one TCP stream manages. Pause it, quit, reboot: it picks
up from the exact byte each segment reached.

The engine is Rust — `tokio`, `reqwest`, one shared connection pool, streaming I/O with
no whole-file buffering — and it owns all download state. The Flutter UI is a thin view
over it, bridged with [`flutter_rust_bridge`](https://github.com/fzyzcjy/flutter_rust_bridge).
A companion browser extension hands downloads over with the cookies, referrer and
User-Agent the browser would have used, so links behind a login still work.

> Each release has Windows, Android and Linux builds. Shinsoku is not at 1.0 yet; what
> is still missing is under [Not built yet](#not-built-yet).

## Screenshots

<div align="center">

<img src="docs/screenshots/hero.png" alt="Shinsoku's main window: downloads as a table, with total speed above" width="860" />

<br/>
<sub>The main window: live throughput, per-segment progress and the active queue.</sub>

<br/><br/>

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="docs/screenshots/detail.png" alt="A download open beside the list: progress, parts, details and checksum" width="100%" /><br/>
      <sub><b>Detail</b> — segment map, speed history and checksum</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="docs/screenshots/add.png" alt="Add download dialog: the file's name and folder, custom headers and an expected checksum" width="100%" /><br/>
      <sub><b>Add</b> — URL probe, request headers and expected digest</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top">
      <img src="docs/screenshots/settings.png" alt="Settings: connections, speed limit, off-peak window and browser pairing" width="100%" /><br/>
      <sub><b>Settings</b> — connections, speed limit, off-peak and pairing</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/screenshots/completed.png" alt="Completed downloads, sorted into categories" width="100%" /><br/>
      <sub><b>Completed</b> — history, sorted into category folders</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top">
      <img src="docs/screenshots/extension.png" alt="Browser extension popup listing a detected HLS stream" width="340" /><br/>
      <sub><b>Extension</b> — detected streams, one click to send</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/screenshots/tray.png" alt="Windows system tray menu" width="230" /><br/>
      <sub><b>Tray</b> — keeps running with the window closed</sub>
    </td>
  </tr>
</table>

</div>

## Download

Grab the build from the [latest release](https://github.com/Purukitto/Shinsoku/releases/latest):

| File | What it is |
| --- | --- |
| `Shinsoku-x.y.z-windows-x64.zip` | The app. Unzip anywhere and run `shinsoku.exe` — there is no installer yet. |
| `Shinsoku-x.y.z-android-arm64-v8a.apk` | The Android app, for almost every phone. `armeabi-v7a` is for older 32-bit phones and `x86_64` for emulators and Chromebooks. |
| `Shinsoku-x.y.z-linux-x64.tar.gz` | The Linux app. Unpack anywhere and run `shinsoku`. |
| `Shinsoku-Capture-x.y.z-chromium.zip` | Browser extension for Chrome, Edge and Brave. |
| `Shinsoku-Capture-x.y.z-firefox.zip` | Browser extension for Firefox, unpacked. |
| `Shinsoku-Capture-x.y.z-firefox.xpi` | Browser extension for Firefox and Zen, signed, in releases that carry it. Open it in the browser to add it. |
| `Shinsoku-windows-x64.zip`, `Shinsoku-android-arm64-v8a.apk`, `Shinsoku-linux-x64.tar.gz` | The same three apps under names without the version, from 0.7.0 on, for links that always want the newest. |
| `SHA256SUMS.txt` | Checksums for all of the above. |

A link to `https://github.com/Purukitto/Shinsoku/releases/latest/download/` followed by
one of those names, such as
[`Shinsoku-windows-x64.zip`](https://github.com/Purukitto/Shinsoku/releases/latest/download/Shinsoku-windows-x64.zip),
always fetches the newest build.

Windows 10 or 11, x64. Like any Flutter desktop app it needs the Microsoft Visual C++
runtime, which almost every machine already has; if `shinsoku.exe` complains about a
missing `MSVCP140.dll`, install the
[Visual C++ Redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist).

The binaries are unsigned, so SmartScreen warns on first launch — **More info → Run
anyway**. To check what you downloaded against the release:

```powershell
Get-FileHash .\Shinsoku-x.y.z-windows-x64.zip -Algorithm SHA256
```

Android 11 or later. Open the APK on the phone to install it, or to update an earlier
one; Android asks once to allow installs from your browser or file manager.

Linux x64 with glibc 2.39 or later (Ubuntu 24.04, Debian 13, Fedora 40 and newer). It
needs GTK 3, which every desktop has, and `libayatana-appindicator3` for the tray icon
(`sudo apt install libayatana-appindicator3-1` on Ubuntu and Debian).

### Updating

Shinsoku updates itself from this repository's releases. Soon after it starts, and
every six hours, it asks GitHub for the latest published release. A newer one is
downloaded in the background and checked before it is kept: each release carries
`update.json`, its files' SHA-256 checksums signed with a key only the release workflow
holds, and the app carries the public half. A list it didn't sign, one naming another
version, or a file that doesn't match its checksum is refused.

On Windows and Linux the foot of the sidebar then says **Restart to update**, as does
the tray menu. Restarting pauses your downloads, saving where each got to, puts the new
files in place of the old ones and starts Shinsoku again, and the downloads carry on by
themselves. On Android the **Install** chip at the top hands the new APK to Android's
installer, which asks first; the first time, Android asks you to let Shinsoku install
apps. **Settings → Updates** shows where it stands, with **Check now** and the notes of
what changed; with **Download updates by themselves** off, nothing is fetched until you
press **Update**.

Updating in place needs the folder Shinsoku runs from to be one it can write to, such
as `%LOCALAPPDATA%\Programs\Shinsoku` or anywhere in your home folder. Otherwise, and
for a release made without the signing key, an update opens the release page instead.
The Google Play build skips all this, since Play keeps it up to date.

To update by hand on Windows, quit Shinsoku, unzip the new release over the old folder or next
to it, and run the new `shinsoku.exe`. The download list, history and settings live
in `%APPDATA%\io.shinsoku\shinsoku`, not beside the exe, so they carry over. On Linux
they live in `~/.local/share/io.shinsoku.shinsoku`, so unpacking the new tarball in
place of the old one keeps them too. On Android, open the new APK and it installs over
the old one. Unfinished downloads come back paused and resume from where they stopped;
scheduled ones go back to waiting for off-peak hours.

What changed in each version is in [CHANGELOG.md](CHANGELOG.md) — the release notes
are that file's section for the version, word for word. If the check fails because you
are offline or rate-limited, the sidebar just shows the current version.

## Using it

**Add** — or copy a link while **Clipboard monitor** is on and accept the banner, or
on Android share a link to Shinsoku from any app — probes the URL for its name and
size, then queues it. The name it shows can be changed, and **Change** picks another
folder for that download (on Android, through Android's folder picker, or the hidden
folder). When a file with the name is
already there, the dialog asks whether to keep both or replace it. **Advanced** in the
Add dialog takes extra request headers and an expected checksum.

**Several links** in the Add dialog adds a batch: type or paste links one per line, or
any text with links in it; **Paste links** and **Open a file** take them from the
clipboard or a text or HTML file. `[1-20]`, `[01-20]` (with zeros) or `[a-z]` in a link
makes one link for each value, so `https://example.com/ep[01-12].mp4` is twelve
downloads. The list shows every link before it starts, repeats left out; up to 1,000
go in at a time and start in the order given. Pasting several links into Add, or
sharing them on Android, opens it. **Schedule for off-peak** holds the download until off-peak hours
begin; it stops when they end and carries on the next time. A scheduled download's
**Start now** runs it at once, and **Schedule** on the detail screen schedules one
already in the list.

The search box (**Ctrl+F** on desktop, the search button on a phone) narrows the list
to downloads whose name, site or link has every word you type. The button above each
list sorts it, and Shinsoku keeps the order you pick. **Pause all** stops every
download, waiting ones included; **Resume all** carries them on and retries failed
ones, except those whose link expired. The sidebar's **Library** shows one kind of
finished file at a time (on a phone, the filter button on Completed), **By state**
shows only running, waiting, paused or failed downloads, and **Storage** shows the free
space on the drive downloads go to. On Windows and Linux, clicking a download opens it
in a pane beside the list.

On desktop the Downloading list works from the keyboard. The arrow keys pick a
download and open it in the pane; **Enter** does its main action (pause, resume,
retry, start now) and **Esc** closes the pane. **Ctrl+K** lists every action for it,
and you can type to narrow the list. Each action also has keys of its own:

| Keys | Does |
| --- | --- |
| Ctrl+Shift+O | Show in folder |
| Ctrl+Shift+C | Copy link |
| Ctrl+R | Refresh link |
| Ctrl+T | Run in off-peak hours, or as soon as it can |
| Ctrl+Del | Remove |

The status bar says what Enter and Ctrl+K will do. On a phone, a long press on a
download lists the same actions.

The search box does more than search. A few letters of a command (**Add URL**, **Add
several links**, **Pause all**, **Resume all**, **Show Completed**, **Open Settings**)
offer it under the box, and Enter runs it. A link pasted there is offered for download:
one opens the Add dialog, several or a series open **Several links**.

How the app looks, and the rules a new screen follows, are in
[docs/design.md](docs/design.md).

| Setting | Does |
| --- | --- |
| Connections | Segments a new download opens, 1–16 (default 8). The Add dialog starts there and can pick any count up to 16 for one download; downloads caught from the browser use it as is. |
| Simultaneous | Downloads running at once, 1–8 (default 3). The rest wait in the queue. |
| Download limit | One global speed cap shared by every download. 0 is unlimited. |
| Off-peak hours | When scheduled downloads run (default 23:00–07:00 every day, wraps past midnight). Pick the days they begin on. |
| Full speed off-peak | Lifts the download limit during off-peak hours. |
| Categorize | Sorts finished files into `Videos`, `Images`, `Documents`, `Music`, `Programs`, `Compressed` or `Other`. A folder picked in the Add dialog gets no subfolder. |
| When a name is taken | Keep both (the new file saves as `file (1).ext`, the default), replace the old file once the new one finishes, or skip the download and keep the old file. |
| Clipboard monitor | Offers to download a copied `http(s)` link; on Android, when you come back to Shinsoku. |
| Quick add key | Windows: Alt+Shift+D in any app brings up Add with the link you copied, or Several links for more than one. On by default. |
| Browser integration | Starts the capture server the extension talks to. Off until you turn it on. |
| Start with Windows | Opens Shinsoku in the tray when you sign in, so scheduled downloads run on their own. Off until you turn it on. |
| Download folder | Where new downloads go. Any folder on Windows and Linux. On Android, any folder Android's picker offers, a memory card's included: one Shinsoku may write to directly is used as is, any other gets each file saved in Shinsoku's own storage first and moved in when it finishes. |
| Hidden folder | Android: new downloads go to Shinsoku's own storage, which the gallery and other apps can't see. A finished one can be moved out of it from Completed. |
| Only on Wi-Fi | Android: downloads wait on mobile data, and on Wi-Fi marked as metered, and carry on when Wi-Fi is back. |
| Notifications | Says when a download finishes or fails. A finished file's notification has **Open** and **Show in folder**; downloads that end together share one. |

Every finished file is hashed — SHA-256, or MD5 if that is what you gave as the
expected digest (the two are told apart by length) — and with an expected digest the
detail screen shows **VERIFIED** or **MISMATCH**.

A connection that drops, stalls for 30 seconds or gets a busy server reconnects on its
own and carries on from the byte it reached, while the other segments keep going.
Shinsoku gives up only when the server refuses outright (file not found, access
denied, an expired link) or when nothing has moved for about two minutes. The
download then says why it stopped, and **Retry** picks it up again. A server that
ignores the requested byte range, or a file that changes size mid-download, also
stops it, rather than writing a corrupt file.

Download sites often hand out links that only work for a few hours, so a long download
can outlive its link. Shinsoku says so in plain words, keeps everything downloaded so
far, and offers **Get a new link**: it opens the page the download came from, and
starting the download again there carries it on. With the extension paired that is the
whole job, even without Shinsoku's window open: a file caught from the browser with the
same name and size as a download whose link expired goes to that download instead of
becoming a new one. On Android the page opens in Shinsoku's own browser, which hands
the next download started there to the stopped one. Without either, paste the new link
into the dialog.
**Refresh link** does the same for any stopped download. A link to a different file — another size, or for a stream another
number of segments — is refused, and the download keeps its old one.

Minimise hides Shinsoku to the tray, where downloads keep running. Closing the window,
or **Quit** in the tray menu, exits.

### Browser extension

The extension intercepts downloads in Chromium browsers and Firefox and posts them to
the app with the site's cookies, referrer and User-Agent; only once the app accepts
does it cancel the browser's own download, so with Shinsoku closed nothing is lost. It
also watches for HLS playlists and counts them on its toolbar icon — click it and
**Send** a stream to download it as one file.

Turn on **Settings → Capture → Browser integration**, then click **Add to** your
browser there: Shinsoku opens the browser where the extension goes in, and the extension
asks to be let in. Shinsoku comes to the front with a short code, the extension shows
the same one, and you click **Let it in**. Firefox-based browsers ask once to add the
signed copy; Chromium-based ones need **Developer mode** and the extension's folder
dragged onto the page. Already have the extension? Click **Connect to Shinsoku** in its
options. Full instructions are in [extension/README.md](extension/README.md).

### Built-in browser (Android)

The **Browser** tab is a web browser built on Android's WebView, there because on a
phone the browser is where downloads are found. A download a page starts opens the Add
dialog with the page's cookie, address and browser name, so links behind a login work.
The media button counts the videos, audio, HLS streams and pictures on a page. Tap it for
a list with a picture of each, tap one to see it full screen before downloading it, or
open **Gallery** to swipe through all of them. **Download
multiple** takes several at once: everything is checked to begin with, and you leave out
what you don't want. A long press on a link or image downloads it.

- Tabs, private tabs, bookmarks and history. Private tabs keep nothing in history, and
  their cookies and site data go when the last one closes (on a WebView too old for
  that, they share cookies with other tabs, and the new private tab says so).
- Ad, tracker and pop-up blocking with filter lists (EasyList, EasyPrivacy, Peter
  Lowe's list, and optionally Fanboy's annoyances, or any list by address), rules of
  your own, and sites left alone. **Hide an element** in the menu hides one by tapping
  it.
- Userscripts, from an address or written in the app, with the common `GM_` calls.
- **Translate** in the menu opens the page through Google Translate, in the phone's language.
- **Secure DNS** looks sites up over HTTPS or TLS with Cloudflare, Google, Quad9,
  AdGuard or a server of your own.
- Saved passwords, offered for saving when you sign in and filled when you tap
  **Fill**; showing one asks for the screen lock.
- Sites that ask for a name and password in a box of their own, such as routers. What you
  type is kept only while the tab is open, and goes with the downloads started there.
- Find on page, desktop site, and clearing history, cookies, site data and the cache.

### HLS streams

Paste an `.m3u8` link into Add, or send one from the extension. Shinsoku picks the
highest-bitrate variant, downloads segments with bounded concurrency, decrypts AES-128,
and saves them as one `.mp4`, copying the video and sound as they are rather than
encoding them again. When a stream keeps its sound apart from its video, the default
sound is downloaded too and joined in. Making the file takes as much free space again as
the stream, for a moment. A `.ts` stream in a format other than H.264 with AAC stays a
`.ts`, with any separate sound in a file beside it. Video on demand only: a playlist
without `#EXT-X-ENDLIST` is a live stream and is refused rather than recorded forever.

## Privacy

Shinsoku has no telemetry, no analytics and no account. Outside the Android browser it
makes two kinds of network request: the downloads you ask for, and updates — a `GET` to `api.github.com` soon
after starting and every six hours, carrying nothing but the User-Agent
`Shinsoku-UpdateCheck`, and when there is a newer release, its files from GitHub.
Fonts are bundled.

The Android browser also loads the pages you open, of course, and fetches the filter
lists that are turned on (from their own sites, every four days, only while blocking is
on). **Translate page** sends the page's address to Google Translate, and **Secure
DNS**, when on, sends the names of the sites you visit to the server you picked instead
of your network's.

Six things are worth stating plainly:

- **What is stored.** `%APPDATA%\io.shinsoku\shinsoku\downloads.json` holds the download
  list and up to 500 finished items: URLs, file paths and **any request headers attached
  to a download, including cookies the extension forwarded, in plain text**.
  `settings.json` holds settings and `capture.json` the pairing token and the keys of
  the browsers you let in. Delete the folder to reset Shinsoku.
- **The capture server.** It listens on `127.0.0.1` only (port 7878 unless taken), and
  refuses any request without the pairing token or the key of a browser you let in.
  It sends CORS headers only to browser extensions, so web pages cannot call it. A
  browser gets in only when you say so: its extension asks with a key it made, and
  Shinsoku asks you, showing a code made from that key that the extension shows too.
  Only an extension may ask, one at a time, and only at `127.0.0.1`; **Forget** in
  Settings shuts a browser out again.
- **The clipboard.** Read only while **Clipboard monitor** is on, and only checked for a
  single `http(s)` URL. Nothing read leaves the machine. On Android it is read only
  when Shinsoku comes to the front and something new was copied, and not when Android
  has already found no link in it.
- **Starting with Windows.** Off until you turn it on. It writes one value, `Shinsoku`,
  under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`; turning it off removes
  it, and so does Task Manager's **Startup apps**.
- **The Android browser's data.** History, bookmarks, userscripts and settings are kept
  in `browser.json` and `history.json` in Shinsoku's own storage. Saved passwords are
  in `passwords.bin`, encrypted with a key Android's keystore holds and never gives
  out; pages never read them, and Shinsoku fills one only when you tap **Fill**, and
  only on the site it was saved for.
- **Notifications.** Windows shows notifications only from an app it knows, so the
  first one registers Shinsoku's name, icon and click handler under
  `HKCU\Software\Classes\AppUserModelId\xyz.purukitto.shinsoku`. Windows then lists
  Shinsoku in its own notification settings, where they can be turned off too.
  Turning them off in Shinsoku's Settings stops them but leaves the key.

## Building from source

| Tool | Version | Notes |
| --- | --- | --- |
| [Flutter SDK](https://docs.flutter.dev/get-started/install) | 3.50.2, the version CI builds with | `flutter config --enable-windows-desktop` |
| [Rust](https://rustup.rs) | stable | `cargo` must be on `PATH` or in `~/.cargo/bin` |
| Visual Studio 2022 | — | the **Desktop development with C++** workload |
| Android SDK and NDK | — | Android only; Gradle installs the NDK version Flutter asks for |
| [`cargo-ndk`](https://github.com/bbqsrc/cargo-ndk) | 4.x | Android only: `cargo install cargo-ndk`, plus `rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android` |
| [`flutter_rust_bridge_codegen`](https://cjycode.com/flutter_rust_bridge/) | 2.9.0 | only to change the bridge API: `cargo install flutter_rust_bridge_codegen --version 2.9.0` |

```bash
git clone https://github.com/Purukitto/Shinsoku.git
```

```bash
cd Shinsoku/app && flutter pub get
```

```bash
flutter run -d windows --release
```

The Windows CMake build runs `cargo build --release` on `core/` and bundles
`shinsoku_core.dll` next to the exe, so there is no separate engine step.
`flutter build windows --release` leaves a portable build in
`app/build/windows/x64/runner/Release/`.

On Android (11 or later), `flutter run --release --flavor foss` with a phone plugged in
does the same: Gradle runs `cargo ndk` on `core/` for the phone's ABI and packages
`libshinsoku_core.so` into the APK.

Android builds name one of two flavors. `foss` is what GitHub releases ship, with no
Google code; `play` is the Google Play build. Desktop builds have none. Release
builds are signed with the key in `app/android/key.properties` if there is one
([format](https://docs.flutter.dev/deployment/android#reference-the-keystore-from-the-app)),
and with the debug key otherwise.

<details>
<summary><strong>Judge speed in release, not debug</strong></summary>

The engine is always compiled in release, even under `flutter run` in debug, so
throughput is real either way. The UI is not: debug Flutter is JIT-compiled with
assertions on, and its frame times say nothing about the shipped app. Anything about
rendering or responsiveness has to be checked with `--profile` or `--release`.

</details>

### Commands

| Where | Command | Does |
| --- | --- | --- |
| `app/` | `flutter run -d windows --release` | Run the app |
| `app/` | `flutter build apk --release --flavor foss` | The foss Android APK for every ABI |
| `app/` | `flutter build appbundle --release --flavor play` | The bundle Google Play takes |
| `app/` | `dart format .` · `flutter analyze` · `flutter test` | Format, lints and widget tests |
| `app/` | `flutter_rust_bridge_codegen generate` | Regenerate the bindings after changing `core/src/api.rs` |
| `core/` | `cargo test` | Engine unit tests and integration tests against a local range server |
| `core/` | `cargo fmt --all` · `cargo clippy --all-targets -- -D warnings` | Format and lint, as CI does |
| root | `./tool/screenshots.ps1` | The real app on deterministic mock data; F1–F6 write the gallery PNGs |
| root | `./extension/build.ps1` | Assemble `extension/dist/chromium` and `dist/firefox` |
| root | `./tool/check-version.ps1` | Check every manifest carries the same version |
| root | `./tool/bump-version.ps1 X.Y.Z` | Cut a release — see [CONTRIBUTING.md](CONTRIBUTING.md#releasing) |

## Architecture

```mermaid
flowchart LR
    EXT["Browser extension<br/><i>Chromium · Firefox MV3</i>"]

    subgraph core["Engine — Rust (core/)"]
        direction TB
        CAP["Capture server<br/><i>127.0.0.1 · token</i>"]
        QM["QueueManager<br/><i>scheduler · ~250 ms aggregator</i>"]
        W["Segment workers<br/><i>range → slot in preallocated file</i>"]
        ST[("downloads.json<br/><i>atomic write</i>")]
    end

    subgraph ui["UI — Flutter (app/)"]
        direction TB
        P["Riverpod providers<br/><i>id list · per-row slices</i>"]
        S["Screens"]
    end

    EXT -- "POST /api/add · /api/add-stream" --> CAP
    CAP --> QM
    QM --> W
    QM -- "checkpoint ~5 s" --> ST
    QM -- "progress stream" --> P
    P --> S
    S -. "add · pause · resume · settings" .-> QM
```

The engine owns every byte of download state. A ~250 ms aggregator reads per-segment
atomics, works out speed, re-checks off-peak hours, checkpoints to disk and pushes
one progress event across the bridge. On the Dart side a light tick patches the one
row that changed; only a structural change — a status flip, a size first known —
refetches the list. The list watches an ordered id list and each row its own item, so
a tick never rebuilds the whole screen.

### Where things are

| Path | What |
| --- | --- |
| `core/src/api.rs` | The only module the bridge scans: engine handle, control functions, progress stream |
| `core/src/queue/manager.rs` | `QueueManager` — scheduling, aggregation, off-peak, HLS, persistence |
| `core/src/engine/orchestrator.rs` | Probe a URL and split it into byte-range segments |
| `core/src/engine/worker.rs` | Stream one range into its slot, rate-limited and resumable |
| `core/src/engine/retry.rs` | What is worth retrying, the backoff, and the failure reasons the UI shows |
| `core/src/protocols/hls.rs` | Playlist parsing, variant choice, AES-128 |
| `core/src/mux/` | Streams into MP4: MPEG-TS, ADTS and fMP4 in, one file out |
| `core/src/storage/` | Partial files, atomic JSON store, streaming SHA-256 / MD5 |
| `core/src/capture/mod.rs` | Loopback server the extension posts to |
| `core/tests/download.rs` | Integration tests against a hermetic range server |
| `app/lib/src/providers/downloads_provider.dart` | Where Rust state becomes UI state |
| `app/lib/src/providers/settings_provider.dart` | Pushes engine-side settings, debounces the save |
| `core/src/update/` | Checking an update's signature, downloading and putting it in place |
| `app/lib/src/services/version_service.dart` | Releases, and what an update leaves behind |
| `app/lib/src/providers/version_provider.dart` | Where updating stands, and restarting into it |
| `app/lib/src/ui/desktop/` | Shell, screens and the Add dialog |
| `app/lib/main_screenshots.dart` | Mock-data harness behind the screenshots |
| `app/lib/src/rust/`, `core/src/frb_generated.rs` | Generated bindings — never edited by hand |
| `extension/shared/` | Extension source; `build.ps1` assembles `dist/` from it |
| `tool/` | Versioning, release, update-key and screenshot scripts |

Design decisions — engine-side persistence, the loopback capture server, how HLS
progress reuses the byte fields — are recorded in [docs/decisions.md](docs/decisions.md).

## Not built yet

The goal for 1.0 is a complete download manager on Android and on desktop;
[docs/roadmap.md](docs/roadmap.md) tracks it feature by feature. Among what is missing:

- An installer, and code signing so SmartScreen stops warning. On Linux, a
  distribution package (AppImage, Flatpak or `.deb`).
- Store listings for the extension. Chromium loads it unpacked in developer mode.
  Firefox needs the signed copy, which a release carries only once it is signed;
  without one, Firefox loads it as a temporary add-on, which it forgets on restart.
- Queue priorities and per-download speed limits. Every download shares one global
  limit.
- FTP and BitTorrent. **Cap upload / seeding** in Settings is saved but has no effect
  until there is something to seed.
- Live HLS, DASH and `SAMPLE-AES`.
- A built-in browser on desktop: the extension catches downloads in the browser you
  already use. On Android, **Secure DNS** covers the pages and files the browser loads,
  but forms a page sends go through Android's own DNS, as WebView hands over no request
  bodies.
- `blob:` and `data:` downloads cannot be captured — the bytes only exist inside the
  page — so the extension lets the browser save those itself.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) covers setup, the checks CI runs, commit messages,
the changelog and how a release is cut. Security issues go through
[SECURITY.md](SECURITY.md), not the issue tracker.

## Licence

[GPL-3.0](LICENSE) © Pulkit Sambhavi Singh, with this additional permission, so the
Google Play build can take payments through Google Play:

> Additional permission under GNU GPL version 3 section 7
>
> If you modify this Program, or any covered work, by linking or combining it with
> the Google Play Billing Library (or a modified version of that library), containing
> parts covered by the terms of that library's license, the licensors of this Program
> grant you additional permission to convey the resulting work.

Fonts: [Space Grotesk](https://fonts.google.com/specimen/Space+Grotesk) and
[JetBrains Mono](https://www.jetbrains.com/lp/mono/), both under the SIL Open Font
Licence.
