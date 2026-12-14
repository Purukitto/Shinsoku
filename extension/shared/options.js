// Options page logic. Relies on common.js (loaded first) for api/loadSettings/
// saveSettings/endpoint.

const $ = (id) => document.getElementById(id);

function setStatus(msg, ok) {
  const el = $('status');
  el.textContent = msg;
  el.className = ok ? 'ok' : 'err';
}

async function restore() {
  const s = await loadSettings();
  $('enabled').checked = s.enabled;
  $('host').value = s.host;
  $('port').value = s.port;
  $('token').value = s.token;
  $('minSizeMb').value = s.minSizeMb;
  $('blocklist').value = s.blocklist;
}

function readForm() {
  return {
    enabled: $('enabled').checked,
    host: $('host').value.trim() || '127.0.0.1',
    port: parseInt($('port').value, 10) || 7878,
    token: $('token').value.trim(),
    minSizeMb: parseFloat($('minSizeMb').value) || 0,
    blocklist: $('blocklist').value.trim(),
  };
}

async function testConnection(s) {
  if (!s.token) {
    setStatus('Not connected yet: click Connect to Shinsoku above.', false);
    return;
  }
  setStatus('Testing…', true);
  try {
    const res = await fetch(endpoint(s, '/api/ping'), {
      headers: { 'X-Shinsoku-Token': s.token },
    });
    if (res.ok) {
      const j = await res.json();
      setStatus(`Connected to ${j.app} v${j.version}.`, true);
    } else if (res.status === 401) {
      setStatus('Shinsoku doesn’t know this browser any more: click Connect to Shinsoku above.', false);
    } else {
      setStatus(`Server returned ${res.status}.`, false);
    }
  } catch {
    setStatus('Could not reach Shinsoku. Is it running with capture enabled?', false);
  }
}

async function showAccess() {
  $('access').hidden = await hasSiteAccess();
}

$('grant').addEventListener('click', async () => {
  try {
    await api.permissions.request({ origins: ['<all_urls>'] });
  } catch {}
  await showAccess();
  if (!$('access').hidden) return;
  // reaching the app may have needed this access, so look again now
  await showPairing();
});

const CONNECTED = 'Connected. Downloads from this browser go to Shinsoku.';

function setPairState(text, cls, showButton, code) {
  const el = $('pairState');
  el.textContent = text;
  if (code) {
    const c = document.createElement('span');
    c.className = 'code';
    c.textContent = code;
    el.append(' ', c);
  }
  el.className = `state ${cls || ''}`;
  $('connect').hidden = !showButton;
}

// Where this browser stands with Shinsoku, and the Connect button when it isn't in.
async function showPairing() {
  const s = await loadSettings();
  if (s.token && (await ping(s)) === 'ok') {
    setPairState(CONNECTED, 'ok', false);
    return;
  }
  const h = await hello();
  if (h?.paired) {
    await letIn(await myKey());
    await restore();
    setPairState(CONNECTED, 'ok', false);
    return;
  }
  if (!h) {
    setPairState('Shinsoku isn’t running, or its browser capture is off (Settings → Capture).', 'err', true);
    return;
  }
  setPairState('Not connected yet.', '', true);
}

const PAIR_RESULT = {
  refused: ['Shinsoku turned this browser away. Click Connect to ask again.', 'err'],
  busy: ['Shinsoku is already asking about another browser. Answer that first, then try again.', 'err'],
  timeout: ['Shinsoku didn’t get an answer. Click Connect to ask again.', 'err'],
  unreachable: ['Couldn’t reach Shinsoku. Is it running, with browser capture on (Settings → Capture)?', 'err'],
};

$('connect').addEventListener('click', async () => {
  $('connect').disabled = true;
  setPairState('Asking Shinsoku…', '', true);
  const result = await pairAndWait((code) =>
    setPairState('Shinsoku is asking you to let this browser in. Check it shows', '', true, code),
  );
  $('connect').disabled = false;
  if (result === 'paired') {
    await restore();
    setPairState(CONNECTED, 'ok', false);
    return;
  }
  const [msg, cls] = PAIR_RESULT[result] || PAIR_RESULT.unreachable;
  setPairState(msg, cls, true);
});

// Decode a `shnsk_<base64(JSON)>` pairing code into {host, port, token}.
function decodePairingCode(code) {
  const m = /^shnsk_(.+)$/.exec((code || '').trim());
  if (!m) return null;
  try {
    const obj = JSON.parse(atob(m[1]));
    const host = String(obj.h || '').trim();
    const port = parseInt(obj.p, 10);
    const token = String(obj.t || '').trim();
    if (!host || !port || !token) return null;
    return { host, port, token };
  } catch {
    return null;
  }
}

$('apply').addEventListener('click', async () => {
  const parsed = decodePairingCode($('pairCode').value);
  if (!parsed) {
    setStatus('That doesn’t look like a Shinsoku pairing code.', false);
    return;
  }
  $('host').value = parsed.host;
  $('port').value = parsed.port;
  $('token').value = parsed.token;
  $('enabled').checked = true;
  $('pairCode').value = '';
  const s = readForm();
  await saveSettings(s);
  await testConnection(s);
  await showPairing();
});

$('save').addEventListener('click', async () => {
  await saveSettings(readForm());
  setStatus('Saved.', true);
});

$('test').addEventListener('click', () => testConnection(readForm()));

async function init() {
  await restore();
  await showAccess();
  await showPairing();
}

init();
