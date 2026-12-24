# Changelog

All notable changes to Shinsoku are documented here. Each version's section is also its
GitHub release notes.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Before
1.0.0, a minor version may change the download store, the settings file or the
browser-capture API in a way an older build or extension cannot read; when it does,
the entry is marked **Breaking** under **Changed**.

## [Unreleased]

### Added

- Streams (`.m3u8`) whose sound is kept apart from the video now have it: Shinsoku
  downloads the stream's default sound and joins it in. Before, they were saved silent.
- Streams that keep all their parts in one file (byte ranges).

### Changed

- **Streams are saved as `.mp4`**, which more players open and seek in, instead of
  `.ts`. The video and sound are copied, not encoded again. A stream in a format other
  than H.264 with AAC stays a `.ts`.
- A stream's row shows how much has downloaded and about how much there is, in place of
  a count of parts that didn't move, and says when the file is being saved.

### Fixed

- **Only on Wi-Fi** could, rarely, let a download start again on mobile data just after
  stopping it.
- Streams with encryption Shinsoku can't undo (`SAMPLE-AES-CTR`) are refused, not saved
  as a file that won't play.

## [0.9.3] - 2026-12-23

### Added

- The Android browser opens sites that ask for a name and password in a box of their
  own, such as routers and some file servers. Their downloads carry the sign-in too.
- **Undo** after closing every tab, hiding an element, or removing a bookmark, a filter
  list or a userscript in the Android browser.

### Changed

- **Back in the Android browser** from a link that opened in a new tab closes that tab
  and returns to the page it came from. Before, it left the browser.
- Tabs left open last time load when you look at them, not all at once at the start.
- A page that can't be opened says why in plain words, with **Try again**, in place of
  Android's own error page.
- The browser's menu fits on the screen: Bookmark, Find, Copy link and Translate are side
  by side at its top.
- The address bar shows whose site it is however long the address, and streams are
  listed by the page's title instead of `master.m3u8`.
- Buttons, switches and other controls on a phone are at least 44 px to the finger.

### Fixed

- **Desktop:** Completed shows file names in a small window. The average speed and then
  the checksum make room for them.
- The Add dialog says why it can't take a link that isn't `http` or `https`, such as one
  that exists only inside a web page.
- With large text on a phone, tab labels, lists and headers no longer wrap or get cut
  off.
- In the Android browser:
  - The gallery's message no longer covers **Download**.
  - Waiting for a new link no longer hides finding on the page, hiding an element, or
    saving and filling a password.
  - A blocked pop-up or an offer to sign in goes when you leave the page.
  - An ad or picture with a bad certificate no longer says the page wasn't opened.
  - A page stops playing when you switch tabs or leave the app.
  - Back closes a full-screen video on Android 16.
  - Your own rules and userscripts aren't lost by going back: it asks first. Deleting a
    password asks too.
  - A filter list or userscript address without `https://` works, and one that isn't an
    address says so.
  - The address bar's clear button comes and goes as you type, and back leaves the bar
    before the page.
  - Copied passwords stay out of Android's clipboard preview, and the keyboard doesn't
    learn from what you type in a private tab's address bar.
  - Empty pages, such as Bookmarks, say what goes there.

## [0.9.2] - 2026-12-23

### Changed

- **Download multiple** replaces **Download all** in the Android browser, for videos as
  well as pictures, and in the gallery. Everything starts checked; tap any to leave it
  out, or use **Check all** and **Uncheck all**. **Download (n)** says how many it will
  take.

### Fixed

- The message after an update no longer covers navigation: on desktop it stays beside
  the sidebar and above the status bar, and in the Android browser above the browser's
  own bar. It closes by itself after ten seconds, or with its ✕. Other messages keep
  clear in the same way.
- **What's new** in that message can be read: its text was nearly the colour of the
  panel in dark mode. The labels on the coloured main buttons are dark now too, as
  they were meant to be.

## [0.9.1] - 2026-12-23

### Added

- **See it before you download it (Android browser).** The media button lists what the
  page has with a picture of each; tap one to open it full screen, playing a video or a
  stream.
- **Pictures (Android browser).** The pictures on a page have a section of their own
  beside the videos, with their sizes, and **Download all** takes every one. Icons and
  other small pictures are left out, and the largest version a page offers is used.
- **Gallery (Android browser).** **Gallery** opens everything on the page as a feed, one
  to a screen: swipe up for the next, and **Download** takes the one you're looking at.
  Scroll the page first to load more of it.

### Fixed

- The Android browser opens `http://` pages. Android blocked them all before.
- One stream no longer shows several times, once for each quality it comes in.

## [0.9.0] - 2026-12-19

### Added

- **A built-in browser on Android.** The new **Browser** tab finds and catches
  downloads the way a phone needs to: a download a page starts opens the Add dialog
  with the page's cookie, address and browser name, and a long press downloads a link
  or an image. It has tabs, private tabs, bookmarks and history; ad, tracker and pop-up
  blocking with filter lists (EasyList, EasyPrivacy, Peter Lowe's list, Fanboy's
  annoyances or any list by address), rules of your own and sites left alone; hiding
  any element by tapping it; userscripts; translating a page; find on page and desktop
  site; secure DNS over HTTPS or TLS; and saved passwords, encrypted on the phone and
  filled when you tap **Fill**.
- **Download video from a page (Android).** The browser counts the video, audio and
  HLS streams a page plays; tap the film button to download one.
- **Get a new link from the browser (Android).** **Get a new link** opens the page a
  download came from in the browser, and starting the download again there carries the
  stopped one on. A file whose link expired is also carried on when you start it again
  on its page.
- **Any download folder on Android.** **Change** in Settings and in the Add dialogs opens
  Android's folder picker, memory cards included. A folder Shinsoku may write to directly
  is used as is; any other gets each file saved in Shinsoku's own storage and moved in
  when it finishes.
- **Hidden folder (Android).** New downloads, or one, can go to Shinsoku's own storage,
  out of the gallery and other apps. **Move out of the hidden folder** in Completed
  brings one back.
- **Only on Wi-Fi (Android).** Downloads wait on mobile data and on Wi-Fi marked as
  metered, reading "Waiting for Wi-Fi", and carry on when Wi-Fi is back.
- Finished files open from Completed and from a download's page on Android; before,
  only the notification opened them.

### Fixed

- The Add dialog now reads a link's name and size with the request headers given for
  it, so a link that needs a cookie or a login no longer reads as broken.

## [0.8.0] - 2026-12-18

### Added

- **Add several links at once.** **Several links** in the Add dialog takes a list of
  links, one per line, or any text that has links in it, such as a copied web page.
  **Paste links** takes the links on the clipboard and **Open a file** the links in a
  text or HTML file. Write `[1-20]`, `[01-20]` or `[a-z]` in a link for a numbered
  series: `photo-[01-24].jpg` makes 24 links. The dialog lists every link before it
  starts, leaves out repeats, and lets you leave out any of them; up to 1,000 go in one
  batch, in the folder, with the connections, schedule and request headers you pick.
  They start in the order given. Pasting several links into the Add dialog, or
  sharing them to Shinsoku on Android, opens it.
- **Work the Downloading list from the keyboard.** The arrow keys pick a download and
  open it in the pane, Enter does its main action (pause, resume, retry, start now, get
  a new link) and Esc closes the pane. **Ctrl K** opens every action for it in one
  list you can type to narrow, each with its own keys: **Ctrl Shift O** shows it in its
  folder, **Ctrl Shift C** copies its link, **Ctrl R** refreshes the link, **Ctrl T**
  moves it in or out of off-peak hours and **Ctrl Del** removes it. The status bar
  says what Enter and Ctrl K will do, and short news such as "Link copied" shows
  there too. The ⋯ menu lists the same actions with their keys. On Android, a long
  press on a download opens the same list.
- **The search box runs commands and downloads links.** Type a few letters of a
  command, such as "pau" for **Pause all** or "set" for **Open Settings**, and it is
  offered under the box: Enter runs it, the arrow keys pick another. Paste a link and
  Enter opens the Add dialog with it; paste several, or a series like `ep[1-12].mp4`,
  and it opens **Several links** with them. On a phone, a link typed into the search
  is offered for download in the same way.
- **Quick add key** (Windows): **Alt+Shift+D** in any app brings Shinsoku up with the
  Add dialog and the link you copied in it, or **Several links** when you copied more
  than one, even while Shinsoku sits in the tray. On by default; turn it off under
  **Settings → Capture**, which also says when another app already uses the key.

### Changed

- **By status** now puts the Downloading list under a header for each state, Running,
  Failed, Paused and Waiting, with how many each holds, on desktop and on a phone.
  Failed downloads now come before paused ones, as they need you.

### Fixed

- Two downloads with the same file name that started at the same moment could both
  write to one file. Each now claims its name before it writes, so the second is saved
  as `name (1)`. Files of one name in one batch are always kept side by side, even when
  **When a name is taken** says to replace or skip.

## [0.7.0] - 2026-12-17

### Added

- **Name a download, and pick its folder, before it starts.** The Add dialog shows the
  file's name, ready to change, and the folder it will land in. On Windows and Linux,
  **Change** saves that one download in any other folder, without a category
  subfolder.
- **When a name is taken**, in **Settings → Files**: keep both (the new file gets a
  number, as before), replace the old file once the new one finishes, or skip the
  download and keep the file already there. Downloads caught from the browser follow
  it too. The Add dialog says when a file with the name is already there and asks
  whether to keep both or replace it. A skipped download reads **Already there** in
  Completed.
- **Download links that always get the newest version.** Each release also carries the
  Windows zip, the Android APK for almost every phone and the Linux tarball under names
  without the version: `Shinsoku-windows-x64.zip`, `Shinsoku-android-arm64-v8a.apk`
  and `Shinsoku-linux-x64.tar.gz`. A link to
  `https://github.com/Purukitto/Shinsoku/releases/latest/download/` and one of those
  names keeps working from one release to the next. The versioned files stay as they
  were, and the app keeps updating itself from them.

## [0.6.0] - 2026-12-16

### Added

- **Updates install themselves.** Shinsoku downloads a new version in the background
  and checks it against a signature only Shinsoku's releases carry before it keeps it.
  On Windows and Linux, **Restart to update** at the foot of the sidebar (or in the
  tray menu) puts it in; downloads running then pause and carry on by themselves in the
  new version. On Android, **Install** hands it to Android's installer, which asks
  first. **Settings → Updates** shows where it stands, has **Check now**, says what
  changed, and can stop new versions downloading by themselves. A copy that can't
  write to its own folder still links to the release page.

## [0.5.0] - 2026-12-16

### Added

- **Search your downloads.** The search box at the top now works: type part of a
  name, a site or a link, and the Downloading or Completed list shows only what
  matches, whatever the case. **Ctrl+F** jumps to it on Windows and Linux, and **Esc**
  clears it. On a phone, the search button at the top opens it, and back closes it.
- **Sort either list.** Downloading can go by status (running first, as before),
  newest or oldest first, name or size; Completed by newest or oldest first, name or
  size. Shinsoku remembers the order you pick.
- **Pause all** and **Resume all**, above the Downloading list. Pause all stops
  everything, including downloads waiting their turn, so none starts in the slot
  another leaves. Resume all carries on paused downloads and tries failed ones again,
  except those whose link expired, which need a new link instead.
- **Show one kind of file.** The Library in the sidebar lists the kinds of file you've
  downloaded, with how many of each, and picking one shows only those under Completed.
  On a phone, the filter button on Completed does the same.
- **A download beside the list.** On Windows and Linux, clicking a download opens it in
  a pane to the right of the list, with its progress, parts, details, checksum and
  everything you can do with it, so the list stays in view. On a phone it still opens
  a page of its own.
- **By state.** The sidebar lists running, waiting, paused and failed downloads with
  how many of each, and picking one shows only those. On a phone, chips above the list
  do the same.
- **A status bar** along the bottom of the window: how the downloads stand, whether the
  browser extension is connected, off-peak hours and free space.
- Completed shows each file's checksum, or **Verified** when it matched the one you
  gave, and groups the list by day when it's in date order.

### Changed

- **A calmer, denser look.** One bar across the top holds the logo, search and **Add
  URL**. Downloads are a table with column names and shaded rows instead of cards, and
  each list opens with a line saying where things stand, such as "4 running at 67.4
  MB/s · 1 paused". The accent gradient stays on the logo, the main button, moving
  progress and the speed line; elsewhere colour only means something: amber for
  waiting or attention, mint for done, red for failed. Nothing glows. Text uses the
  system's own font (Segoe UI on Windows, Roboto on Android) with Space Grotesk for
  headings, and the dimmest grey is lighter, so small text is easier to read.
  Settings, dialogs, menus and the phone layout follow suit. On a phone, **Pause all**
  and **Resume all** are in the ⋯ at the top of the list.

### Fixed

- The sidebar's Library and Storage showed made-up numbers. The Library now counts
  your finished downloads, and Storage shows the free space on the drive downloads go
  to, in amber when it's running low.
- The Completed list didn't take in a download that finished while it was open.
- A download paused at the moment its turn came to start could start anyway.

## [0.4.1] - 2026-12-14

Version 0.4.0 was tagged but never released, because its Android build failed. Its
changes ship here.

### Added

- **Add the browser extension from the app**, on Windows and Linux. With **Settings →
  Capture → Browser integration** on, Shinsoku shows a button for each browser it finds
  (Chrome, Edge, Brave, Vivaldi, Firefox, Zen, LibreWolf, Floorp, Waterfox), your
  default first. It opens the browser where the extension goes in, and the extension
  asks to be let in: Shinsoku comes to the front and shows the same short code the
  extension does, and **Let it in** is all it takes, with no code to paste. Settings
  lists the browsers let in, each with a **Forget** button. The pairing code is still
  there, under **Manual setup**, for an extension that can't ask.
  Firefox-based browsers ask once to add it when the build carries a signed copy.
  Chromium-based ones need **Developer mode** turned on and the folder Shinsoku shows
  dragged onto the page, since they only take extensions from their store otherwise.
  The extension's folder lives with Shinsoku's data, so updating the app updates it
  the next time the browser starts.
- **More** (⋯) on a finished download now opens a menu: **Open**, **Show in folder**,
  **Copy link**, **Download again** and **Remove from list**, which keeps the file.

### Changed

- **Expired download links** are named for what they are. Download sites often give out
  links that only work for a few hours; when one runs out, the download now says **The
  download link expired**, that nothing is lost and how far it got, and offers **Get a
  new link**, which opens the page it came from. Start the download again there and it
  carries on from where it stopped. With the extension paired, that works even without
  opening Shinsoku: a file caught from the browser that matches a download whose link
  expired, by name and size, carries that download on instead of starting a new one.
  The notification says what to do too. Before, this showed as "Server ignored the byte
  range" or an HTTP error with **Retry**, which can't help.

- The extension asks Shinsoku to let it in when it is installed, and its options have
  a **Connect to Shinsoku** button that asks again; the pairing code moved under
  **Manual setup**. It asks Firefox and Zen for the site access it needs when they
  haven't granted it, and tells Shinsoku it is there when the browser starts, so
  Settings shows it as connected before the first download.

### Fixed

- **Parallel connections** picked in the Add dialog above **Settings → Connections per
  download** were cut back to the Settings number without a word. Settings is now the
  default the dialog starts at, and a download can go up to 16 whatever it says.
- Finished downloads showed an average speed of 0 KB/s after Shinsoku restarted. It is
  now the file's size over the time it took.

## [0.3.0] - 2026-12-06

### Added

- **Choose your download folder** on Windows and Linux, in **Settings → Files →
  Download folder**. New downloads, including ones caught from the browser, go to the
  folder you pick; ones already added stay where they are. **Use default** goes back
  to your Downloads folder. If the folder can't be opened, for example on a drive
  that's been unplugged, downloads go to the default and Settings says so.

### Changed

- A download's page shows the folder that file is saved in, category subfolder
  included, rather than the download folder in general.

### Fixed

- The Windows zip carried `notices.lib`, a build file the app doesn't use.

### Known limitations

- On Android, downloads still go to **Download/Shinsoku**. Settings shows the folder
  but can't change it yet.

## [0.2.1] - 2026-11-03

Version 0.2.0 was tagged but never released, because its Windows build failed. Its
changes ship here.

### Added

- **Finished-download notifications.** When a download finishes or fails, a
  notification says so. On Windows and Linux it has **Open** and **Show in folder**
  buttons; on Android, tapping it opens the file. Downloads that end together share
  one notification. Turn it off in **Settings → Notifications**.
- **Share to Shinsoku** on Android. Share a link, or text with a link in it, from any
  app and the Add dialog opens with it. Apps that hand downloads to a download manager
  can pick Shinsoku too.
- **Clipboard monitor on Android.** Coming back to Shinsoku offers a link you copied.
  It reads the clipboard only when something new was copied, so Android's "pasted
  from your clipboard" notice doesn't show each time.

### Fixed

- **Open** and **Show in folder** on the Completed screen, and **Show in folder** on a
  finished download's page, did nothing.
- The Android app closed itself when a download finished moments after it started.
- On a phone, the Add dialog's labels and buttons shrink instead of overflowing with
  large text.

## [0.1.0] - 2026-10-25

### Added

- **Multi-segment download engine** in Rust. Each HTTP/HTTPS download is split into up
  to 16 parallel byte-range segments (8 by default), each streamed straight into its
  slot of a preallocated file over one shared, keep-alive connection pool.
- **Exact pause and resume.** Segments resume from the byte they reached, across app
  restarts. A download that was running when the app closed comes back paused.
- **Automatic retry.** A connection that drops, stalls for 30 seconds or meets a busy
  server (HTTP 429 or 5xx) reconnects on its own and carries on from the byte it
  reached, while the other segments keep going. A download stops only on an error a
  retry can't fix (a missing file, denied access, an expired link) or after about two
  minutes with no progress at all. The detail screen counts the reconnects.
- **Failure reasons.** A download that stops says why, in the list and on its detail
  screen, and offers **Retry**.
- **Refresh link.** When a link expires, give the stopped download a new one and it
  carries on from the bytes it kept. Paste the link into **Refresh link** on the
  download, or, with the extension paired, start the download again on its page while
  the dialog is open and Shinsoku takes the browser's new link and cookies instead of
  adding a download. A link to a different file (another size, or a stream with
  another number of segments) is refused and the download keeps its old one.
- **Resume safety.** A server that ignores the requested byte range, or a file whose
  size changed on the server, stops the download with an error instead of leaving a
  corrupt file.
- **Queue** with a limit on how many downloads run at once (3 by default); the rest
  wait and start in turn.
- **Global speed limit**, and **Full speed off-peak**, which lifts it during off-peak
  hours (23:00–07:00 every day by default, wrapping past midnight). The hours are
  re-checked every second, so crossing their edge changes the speed with no action.
- **Scheduled downloads.** Turn on **Schedule for off-peak** in the Add dialog, or press
  **Schedule** on a download's detail screen, and it waits for off-peak hours, starts
  when they begin and stops when they end, carrying on from the bytes it has the next
  time. Pick the days in **Settings → Scheduling**. **Start now** runs a waiting
  download at once, and one cut off by quitting waits for the next off-peak hours
  instead of coming back paused.
- **Checksums.** Every finished file is hashed in the background. Give an expected
  MD5 or SHA-256 digest in the Add dialog and the detail screen shows **VERIFIED** or
  **MISMATCH**.
- **Custom request headers** per download, under **Advanced** in the Add dialog, for
  hosts that want a referrer or a token.
- **HLS stream capture.** Paste an `.m3u8` link, or send one from the extension:
  Shinsoku picks the highest-bitrate variant, downloads segments with bounded
  concurrency, decrypts AES-128 and joins them in order into one `.ts`, or `.mp4` for
  fragmented-MP4 streams. Resumes from the last whole segment.
- **Browser extension** for Chromium browsers and Firefox. It hands downloads to the
  app with the site's cookies, referrer and User-Agent, and cancels the browser's own
  download only once the app has accepted it. Its toolbar popup lists HLS streams on
  the page with quality, estimated size and name, folding per-quality playlists into
  their master.
- **Single-code pairing** between app and extension over a token-protected loopback
  server, with a live connection status in Settings. Off until you turn it on.
- **Clipboard monitor** that offers to download a copied link.
- **Categorize** finished files into `Videos`, `Images`, `Documents`, `Music`,
  `Programs`, `Compressed` and `Other` folders. A name already taken saves as
  `file (2).ext` rather than overwriting.
- **History.** The download list and the 500 most recent finished downloads survive
  restarts, along with every setting.
- **Start with Windows.** Turn it on in **Settings → Startup** and Shinsoku opens in the
  tray when you sign in, so scheduled downloads run without you opening it. Turning it
  off in Task Manager shows in Settings too.
- **One copy at a time.** Opening Shinsoku while it is already running, in the tray or
  behind other windows, brings that window forward instead of starting a second copy.
- **Update notice.** At launch the app checks for a newer release and the sidebar's
  version line, or on a phone a chip beside the logo, becomes **Update available**,
  linking to the release page. The Google Play build leaves updates to Play.
- **Light and dark themes.** Shinsoku follows the system's light or dark mode, or keeps
  the one you pick in **Settings → Appearance**. Dark mode can use true black for OLED
  screens.
- **Desktop app** for Windows and Linux: active, completed, detail and settings
  screens, live throughput graph and per-segment progress, minimise to tray, custom
  frameless window, bundled fonts. Linux ships as a tarball for x64.
- **Android app** for Android 11 and later, as an APK on each release: one for
  almost every phone, one for older 32-bit phones and one for emulators and
  Chromebooks. It keeps downloading in the background, with progress in a
  notification.

### Known limitations

- Portable zip only on Windows, no installer. The binaries are unsigned, so
  SmartScreen warns on first launch.
- A tarball only on Linux, no distribution package.
- On Android, links go in through the Add dialog only: there is no share menu or
  copied-link offer yet. A scheduled download whose off-peak hours begin while
  Shinsoku is in the background waits until you open it, and Android 15 and later
  stop background downloading after six hours a day.
- No queue priorities and no per-download speed limit.
- HLS is video on demand only: live streams, DASH and `SAMPLE-AES` are refused, and
  nothing is remuxed.
- `blob:` and `data:` downloads cannot be captured; the browser saves those itself.
- The Firefox extension is unsigned and loads as a temporary add-on, which Firefox
  forgets on restart.
- **Cap upload / seeding** in Settings is saved but has no effect: there is no upload
  path until torrent support exists.
- Request headers attached to a download, including forwarded cookies, are stored in
  plain text in the app's data folder.

[Unreleased]: https://github.com/Purukitto/Shinsoku/compare/v0.9.3...HEAD
[0.9.3]: https://github.com/Purukitto/Shinsoku/compare/v0.9.2...v0.9.3
[0.9.2]: https://github.com/Purukitto/Shinsoku/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/Purukitto/Shinsoku/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/Purukitto/Shinsoku/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/Purukitto/Shinsoku/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/Purukitto/Shinsoku/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/Purukitto/Shinsoku/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/Purukitto/Shinsoku/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/Purukitto/Shinsoku/compare/v0.3.0...v0.4.1
[0.3.0]: https://github.com/Purukitto/Shinsoku/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/Purukitto/Shinsoku/compare/v0.1.0...v0.2.1
[0.1.0]: https://github.com/Purukitto/Shinsoku/releases/tag/v0.1.0
