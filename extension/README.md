# Shinsoku Capture (browser extension)

Intercepts downloads in Firefox and Chromium browsers (Chrome/Edge/Brave) and
hands them to the running Shinsoku app — along with the **cookies, referrer and
User-Agent** the browser would have used — so logged-in and referrer-gated
downloads work, not just plain links. It also detects **HLS video streams**
(`.m3u8`) and lets you send them to Shinsoku from the toolbar button.

## How it works

The Shinsoku app runs a tiny loopback HTTP server (`127.0.0.1`, token-guarded).

**File downloads:** when you start one, the extension reads the cookies for that
site, POSTs the request to the app, and **only then** cancels the browser's own
download. If the app isn't running, the browser download just proceeds as normal
— nothing is lost.

**Streams:** HLS plays inline, so there's no download to intercept. The extension
watches network responses for `.m3u8` playlists and tallies them per tab (a count
appears on the toolbar icon). Click the toolbar button to see the detected
streams and **Send to Shinsoku** — the app then fetches the playlist, picks the
highest-quality variant, decrypts (AES-128) and downloads it as one file.

## Build

```powershell
# from this directory
python tool/gen_ext_icons.py   # one-time: generate icons/ (needs Pillow + numpy)
./build.ps1                    # assembles dist/chromium and dist/firefox
```

`build.ps1 -Zip` also produces `dist/chromium.zip` / `dist/firefox.zip`.
`sign.ps1` signs the Firefox build on AMO with your API key (unlisted) into
`dist/shinsoku-capture.xpi`, which the app bundles for one-click installs.

## From the app

On Windows and Linux, **Settings → Capture → Add to** *your browser* in Shinsoku does
the rest of this page for you: it opens the browser where the extension goes in, and the
extension asks to be let in (see below).

- **Firefox, Zen and other Firefox-based browsers** ask once to add the signed copy, in
  builds that carry one (`extension/shinsoku-capture.xpi` beside the app). Without it
  they can only load it as a temporary add-on, which they forget on restart.
- **Chrome, Edge, Brave and Vivaldi** take extensions from outside their store only
  in **Developer mode**: turn it on, then drag the folder Shinsoku highlights onto the
  page. Shinsoku keeps that folder with its own data and refreshes it when the app
  updates, so the browser loads the new version on its next start.

## Load it by hand

- **Chrome / Edge / Brave:** `chrome://extensions` → enable *Developer mode* →
  *Load unpacked* → select `dist/chromium`.
- **Firefox:** `about:debugging#/runtime/this-firefox` → *Load Temporary Add-on*
  → select `dist/firefox/manifest.json`.
  Firefox treats host permissions as opt-in: open the add-on's permissions and
  allow access to all sites so cookies can be read for any download domain.

## Pair with the app

The extension makes its own key and asks the app to let it in (`POST /api/pair`):
on install, and whenever you click **Connect to Shinsoku** in its options. Shinsoku
comes to the front and asks you, showing a code made from that key; the extension
shows the same code. Click **Let it in** and the key works from then on. The app takes
the ask only from an extension's `Origin` at `127.0.0.1` or `localhost`, so neither a
web page nor a DNS-rebound one can ask, and one browser at a time. The extension tries
the saved port and the sixteen from 7878 up, then waits up to two minutes for your
answer (`GET /api/hello` says where its key stands). **Settings → Capture** lists the
browsers let in; **Forget** shuts one out.

For a Shinsoku that can't let a browser in by itself, paste the pairing code instead:

1. In Shinsoku: **Settings → Capture → Browser integration** → turn it on.
2. Open **Manual setup** and click **Copy** next to the **Pairing code**.
3. Open the extension's **Options**, open **Manual setup**, paste it into
   **Pairing code**, and click **Apply**. It fills the host/port/token and reports
   `Connected to shinsoku`.

> Prefer to do it by hand? Use **Manual setup** in both the app (Settings →
> Capture → Manual setup) and the extension options to enter host/port/token
> individually.

## Capture streams

1. Open a page playing an HLS video and start playback.
2. The toolbar icon shows a count once a playlist is detected.
3. Click the icon, then **Send** next to the stream you want. It appears in
   Shinsoku and downloads to completion.

## Refresh an expired link

With **Refresh link** open on a stopped download in the app, the next download you
start in the browser goes to that download, with fresh cookies, instead of becoming a
new one. If it is a different file, the app refuses it, the notification says why,
and the browser downloads it as usual.

## Options

- **Capture downloads** — master on/off (also gates the stream popup).
- **Host / Port / Token** — must match the app (default host `127.0.0.1`).
- **Minimum size (MB)** — ignore downloads smaller than this (0 = capture all).
- **Blocklist** — domains to never capture (one per line; matches subdomains).

## Limitations (v1)

- Downloads behind one-time URLs or POST request bodies may not capture cleanly
  (use the blocklist or turn capture off for those sites).
- Stream support is HLS VOD only: live streams, DASH (`.mpd`) and SAMPLE-AES
  encryption are not handled yet. The output is a concatenated `.ts`/`.mp4` (no
  ffmpeg remux).
