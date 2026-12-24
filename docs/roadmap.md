# Roadmap to 1.0

Everything on this page ships in Shinsoku 1.0, on **both Android and desktop** (Windows,
then Linux). The page tracks how far along that is. It describes the code as it stands;
when a row changes, change it in the same pull request.

**Done** works on Windows today. **Partial** exists but falls short of what the row
describes. **Not started** is not built yet. Everything in the engine (`core/`) is shared, so it reaches
Android once the Android build is wired. Rows marked *Android* need Android-specific work
beyond that.

## Platforms

| Feature | Status | Notes |
| --- | --- | --- |
| Windows app | Done | Portable zip, no installer yet |
| Android app | Partial | Android 11 and later, in a phone layout. APKs on each GitHub release; not on Google Play yet |
| Linux app | Done | A tarball on each release, no distribution package yet |

## Downloading

| Feature | Status | Notes |
| --- | --- | --- |
| Multi-part downloads, up to 32 parts | Partial | The engine takes up to 32; the UI stops at 16 |
| Pause and resume, across restarts | Done | |
| Automatic retry that never corrupts the file | Done | |
| Refresh an expired link | Done | Paste a new link, or catch it from the browser: the extension on desktop, the built-in browser on Android |
| Resume on its own after the app is killed | Partial | Interrupted downloads come back paused; scheduled ones wait for off-peak hours again |
| Simultaneous downloads, up to 30 | Partial | 1–8 in Settings; the engine takes 16 |
| Speed limiter | Done | One global limit |
| Scheduler: start and stop at set times | Done | Scheduled downloads run during off-peak hours, on the days you pick |
| Daily download or data limit | Not started | |
| Wi-Fi only, pause on mobile data | Done | *Android*: **Only on Wi-Fi** in Settings. Downloads wait on mobile data and on metered Wi-Fi, and carry on when Wi-Fi is back |
| Large files | Done | |
| Keep downloading in the background | Done | The tray on desktop; a foreground service on Android, which Android 15 and later allow six hours a day |
| Progress and completion notifications | Done | Progress in a silent Android notification and in the tray (on hover on Windows, atop the menu on Linux). A notification when a download finishes or fails, with **Open** and **Show in folder** on desktop; on Android, tapping it opens the file |
| After-download actions (move file, turn off Wi-Fi, exit) | Not started | |
| Choose the download folder | Done | Any folder on Windows and Linux. On Android, any folder the system picker offers, memory cards too; one Shinsoku can't write to directly gets each finished file moved in |
| Name and folder per download before it starts | Done | Any name and any folder in the Add dialog, and the hidden folder on Android |
| When a name is taken: rename, overwrite or skip | Done | Set in Settings; the Add dialog says when the name is taken and offers to keep both or replace |
| Downloads that need a login (basic auth) | Partial | Through a custom `Authorization` header |
| Custom User-Agent | Partial | Through a custom header |
| Checksums: MD5, SHA-1, SHA-256, compare with clipboard | Partial | MD5 and SHA-256, verified against a digest given at add time |
| Start all, pause all, stop all | Done | **Pause all** and **Resume all** above the Downloading list |
| Hidden download folder | Done | *Android*: in Settings, or for one download in the Add dialog. Files stay out of the gallery and other apps; one can be moved out from Completed |
| Sort files into folders by type | Done | |
| Search, sort and filter the list | Done | Search by name, site or link; sort either list; show one kind of finished file from the Library (a filter button on a phone) |

## Catching links

| Feature | Status | Notes |
| --- | --- | --- |
| Offer to download a copied link | Done | On Android, when you come back to the app, since only the app in front may read the clipboard |
| Take downloads from the browser | Done | Desktop, through the extension. Android, through the share menu, and from apps that hand downloads to a download manager |
| Import links from a text file or the clipboard | Done | **Several links** in the Add dialog: paste them, or take them from the clipboard or a text or HTML file. On Android, sharing several links opens it |
| Batch download by pattern (`file[1-20].jpg`) | Done | `[1-20]`, `[01-20]` and `[a-z]`, as many in one link as you like; up to 1,000 links a batch |
| Grab every file on a page | Partial | *Android*: every picture on a page, from the browser |

## Video and streams

| Feature | Status | Notes |
| --- | --- | --- |
| HLS (`.m3u8`) | Partial | Video on demand; AES-128; byte ranges. Saved as MP4. No live streams, no `SAMPLE-AES`, no choice of quality or language |
| `.m3u` playlists | Not started | |
| MPEG-DASH | Not started | |
| Convert `.ts` to `.mp4` when done | Done | H.264 with AAC, without encoding again; a stream in another format stays `.ts` |
| Join separate audio and video streams | Done | For HLS, with the stream's default sound |
| Spot videos on a page | Done | The extension spots HLS on desktop. On Android the built-in browser lists a page's video, audio, HLS streams and pictures, with a preview of each and a gallery of all of them |
| Built-in player: play while downloading, picture-in-picture | Not started | |

## Torrents

| Feature | Status | Notes |
| --- | --- | --- |
| Magnet links, torrent URLs, `.torrent` files | Not started | |
| Pick files and priorities, trackers, peer exchange, recheck | Not started | |
| Seeding and the upload cap | Not started | The **Cap upload / seeding** setting is saved but does nothing |

## Built-in browser

On Android, a built-in browser is how people find and catch downloads. It is the
**Browser** tab there; desktop has the extension instead (see Open questions).

| Feature | Status | Notes |
| --- | --- | --- |
| Tabs, history, bookmarks | Done | *Android* |
| Ad, tracker and pop-up blocking with filter lists | Done | *Android*: EasyList, EasyPrivacy and others or any list by address, your own rules, and sites left alone. No scriptlets or `$redirect` rules |
| Incognito mode, clearing history, cache and cookies | Done | *Android*. Private tabs keep their cookies apart on a recent WebView |
| Userscripts, page translation, hiding page elements | Done | *Android*. Translation goes through Google Translate |
| Custom DNS (DNS over HTTPS or TLS) | Partial | *Android*: pages and their files; forms a page sends still use the system's DNS |
| Password manager with autofill | Done | *Android*: saved encrypted, filled on tap |

## The app

| Feature | Status | Notes |
| --- | --- | --- |
| Themes, following the system light or dark mode | Done | System, light or dark in Settings, with a true-black dark mode for OLED screens |
| Other languages | Not started | English only |
| Backup and restore of the list and settings | Not started | |
| Lock the app with a PIN or fingerprint | Not started | |
| Start with the system | Partial | Windows at sign-in, hidden in the tray; Linux writes an XDG autostart entry. *Android*: starting on boot needs only the install-time `RECEIVE_BOOT_COMPLETED` permission, but Android 15 won't let it start the download service directly |

## Out of scope

- **YouTube.** Downloading from it is not planned.

## Open questions

- **A built-in browser on desktop.** On Windows and Linux the extension already catches
  downloads in the browser people use. Bringing the built-in browser there as well is a
  choice still to make.
- **Torrent engine.** Which library, or whether to write one, is not decided.
