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

// Fetch the token from a running Shinsoku. The app only answers for a short
// while after "Add to browser" in its Settings, so this is a no-op otherwise.
// Probes in parallel: a refused loopback connect is slow on Windows.
async function autoPair() {
  const s = await loadSettings();
  const ports = new Set([Number(s.port) || DEFAULTS.port]);
  for (let i = 0; i < PAIR_PORTS; i++) ports.add(DEFAULTS.port + i);
  try {
    const { port, token } = await Promise.any(
      [...ports].map(async (port) => {
        const res = await fetch(`http://127.0.0.1:${port}/api/pair`, { cache: 'no-store' });
        if (!res.ok) throw new Error(String(res.status));
        const j = await res.json();
        if (j.app !== 'shinsoku' || !j.token) throw new Error('not shinsoku');
        return { port, token: j.token };
      }),
    );
    const next = { ...s, enabled: true, host: '127.0.0.1', port, token };
    await saveSettings(next);
    return next;
  } catch {
    return null;
  }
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
