// Shared settings + helpers for both the background worker and the options page.
// Loaded first (Chromium: via importScripts in background.js / <script> in
// options.html; Firefox: as the first entry in background.scripts).

const api = globalThis.browser ?? globalThis.chrome;

const DEFAULTS = {
  enabled: true,
  host: '127.0.0.1',
  port: 7878,
  token: '',
  minSizeMb: 0,
  blocklist: '',
};

async function loadSettings() {
  const got = await api.storage.local.get(DEFAULTS);
  return { ...DEFAULTS, ...got };
}

async function saveSettings(s) {
  await api.storage.local.set(s);
}

function endpoint(s, path) {
  return `http://${s.host}:${s.port}${path}`;
}

// The app falls back to the next free port above its default, up to this many.
const PAIR_PORTS = 16;

// This browser's own key: made once, and let in by the user in Shinsoku.
async function myKey() {
  const { key } = await api.storage.local.get('key');
  if (/^[0-9a-f]{64}$/.test(key || '')) return key;
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const made = [...bytes].map((b) => b.toString(16).padStart(2, '0')).join('');
  await api.storage.local.set({ key: made });
  return made;
}

// The code Shinsoku shows beside this browser's name ("A3F-91C").
function codeOf(key) {
  const k = key.slice(0, 6).toUpperCase();
  return `${k.slice(0, 3)}-${k.slice(3)}`;
}

// What Shinsoku's prompt calls this browser: "Zen", "Edge", "Brave"…
async function browserName() {
  try {
    const info = await api.runtime.getBrowserInfo?.();
    if (info?.name) return info.name;
  } catch {}
  const brands = navigator.userAgentData?.brands || [];
  const own = brands.find((b) => !/chromium|not.?a.?brand/i.test(b.brand));
  return own ? own.brand.replace(/^(Google|Microsoft) /, '') : '';
}

// Ask a running Shinsoku to let this browser in. Shinsoku comes up and asks
// the user, showing the code this returns. Probes in parallel: a refused
// loopback connect is slow on Windows.
// Returns {status: 'paired'|'asking'|'busy', code} or null when no Shinsoku answered.
async function askToPair() {
  const s = await loadSettings();
  const key = await myKey();
  const browser = await browserName();
  const ports = new Set([Number(s.port) || DEFAULTS.port]);
  for (let i = 0; i < PAIR_PORTS; i++) ports.add(DEFAULTS.port + i);
  try {
    const { port, status } = await Promise.any(
      [...ports].map(async (port) => {
        const res = await fetch(`http://127.0.0.1:${port}/api/pair`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ key, browser }),
          cache: 'no-store',
        });
        if (res.status === 409) return { port, status: 'busy' };
        if (!res.ok) throw new Error(String(res.status));
        const j = await res.json();
        if (!j.status) throw new Error('not shinsoku');
        return { port, status: j.status };
      }),
    );
    await saveSettings({ ...s, host: '127.0.0.1', port });
    if (status === 'paired') await letIn(key);
    return { status, code: codeOf(key) };
  } catch {
    return null;
  }
}

async function letIn(key) {
  const s = await loadSettings();
  await saveSettings({ ...s, enabled: true, token: key });
}

// Where this browser's key stands in Shinsoku: {paired, asking, refused}, or null.
async function hello() {
  const s = await loadSettings();
  const key = await myKey();
  try {
    const res = await fetch(endpoint(s, '/api/hello'), {
      headers: { 'X-Shinsoku-Token': key },
      cache: 'no-store',
    });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  }
}

// Ask to be let in, then wait for the user's answer in Shinsoku (two minutes
// at most). `onCode` hears the code to match as soon as Shinsoku asks.
// Resolves 'paired', 'refused', 'busy', 'timeout' or 'unreachable'.
async function pairAndWait(onCode) {
  const asked = await askToPair();
  if (!asked) return 'unreachable';
  if (asked.status !== 'asking') return asked.status;
  onCode?.(asked.code);
  const until = Date.now() + 120_000;
  while (Date.now() < until) {
    await new Promise((r) => setTimeout(r, 1500));
    const h = await hello();
    if (h?.paired) {
      await letIn(await myKey());
      return 'paired';
    }
    if (h?.refused) return 'refused';
    if (h && !h.asking) return 'timeout';
  }
  return 'timeout';
}

// 'ok', 'unauthorized' or 'unreachable'. A success also shows the app this
// browser as connected.
async function ping(s) {
  try {
    const res = await fetch(endpoint(s, '/api/ping'), {
      headers: { 'X-Shinsoku-Token': s.token },
      cache: 'no-store',
    });
    if (res.ok) return 'ok';
    return res.status === 401 ? 'unauthorized' : 'unreachable';
  } catch {
    return 'unreachable';
  }
}

// Firefox may install an MV3 add-on without its host permissions; without them
// cookies can't be read and loopback fetches fail.
async function hasSiteAccess() {
  try {
    return await api.permissions.contains({ origins: ['<all_urls>'] });
  } catch {
    return true;
  }
}

// Per-tab session-storage key for detected HLS streams (background ↔ popup).
function streamKey(tabId) {
  return `streams_${tabId}`;
}

// ── shared formatting / HLS helpers (background fills metadata, popup renders) ──

function hostOf(url) {
  try {
    return new URL(url).hostname;
  } catch {
    return '';
  }
}

// Last path segment, extension kept — e.g. "master.m3u8".
function playlistName(url) {
  try {
    return new URL(url).pathname.split('/').filter(Boolean).pop() || 'playlist.m3u8';
  } catch {
    return 'playlist.m3u8';
  }
}

function fmtBytes(n) {
  if (!n || n < 1024) return n ? `${n} B` : '';
  const units = ['KB', 'MB', 'GB', 'TB'];
  let v = n;
  let i = -1;
  do {
    v /= 1024;
    i++;
  } while (v >= 1024 && i < units.length - 1);
  return `${v >= 100 ? v.toFixed(0) : v.toFixed(1)} ${units[i]}`;
}

function fmtDur(sec) {
  const s = Math.round(sec || 0);
  if (s <= 0) return '';
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  if (h) return `${h}h ${m}m`;
  if (m) return `${m}m ${s % 60}s`;
  return `${s}s`;
}
