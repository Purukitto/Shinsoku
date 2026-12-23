package xyz.purukitto.shinsoku.browser

import org.json.JSONObject

/**
 * Scripts the browser runs in pages. They talk back through `shinsokuBridge`
 * (a web message listener, which tells Kotlin the sending frame's origin and
 * whether it is the main frame), never through a Java object a page could
 * call into.
 */
object PageScripts {
    /** A string as a JavaScript literal. */
    fun js(s: String): String = JSONObject.quote(s)

    /**
     * Watches sign-in forms: says when a page has a password field (so saved
     * sign-ins can be offered) and sends what was typed when it's submitted
     * (so it can be offered for saving). Runs once per document.
     */
    const val PASSWORDS = """
(function(){
  if (window.__shinsokuPw || !window.shinsokuBridge) return; window.__shinsokuPw = 1;
  const send = o => { try { shinsokuBridge.postMessage(JSON.stringify(o)); } catch (e) {} };
  const field = () => document.querySelector('input[type=password]');
  const userFor = pw => {
    const inputs = [...(pw.form || document).querySelectorAll('input')];
    for (let j = inputs.indexOf(pw) - 1; j >= 0; j--) {
      const t = (inputs[j].type || 'text').toLowerCase();
      if (['text', 'email', 'tel'].includes(t) && inputs[j].value) return inputs[j].value;
    }
    return '';
  };
  const grab = () => {
    const pw = [...document.querySelectorAll('input[type=password]')].find(p => p.value);
    if (pw) send({k: 'pw', u: userFor(pw), p: pw.value});
  };
  document.addEventListener('submit', grab, true);
  document.addEventListener('click', e => {
    const b = e.target && e.target.closest && e.target.closest('button,input[type=submit],[role=button]');
    if (b) setTimeout(grab, 0);
  }, true);
  document.addEventListener('keydown', e => {
    if (e.key === 'Enter' && e.target && e.target.type === 'password') grab();
  }, true);
  let seen = false;
  const look = () => { if (!seen && field()) { seen = true; send({k: 'pwField'}); } };
  look();
  new MutationObserver(look).observe(document.documentElement, {childList: true, subtree: true});
})();
"""

    /** Fills the sign-in form on the page with [user] and [password]. */
    fun fill(user: String, password: String) = """
(function(u, p){
  const pw = document.querySelector('input[type=password]'); if (!pw) return;
  const set = (el, v) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, v);
    el.dispatchEvent(new Event('input', {bubbles: true}));
    el.dispatchEvent(new Event('change', {bubbles: true}));
  };
  const inputs = [...(pw.form || document).querySelectorAll('input')];
  for (let j = inputs.indexOf(pw) - 1; j >= 0; j--) {
    const t = (inputs[j].type || 'text').toLowerCase();
    if (['text', 'email', 'tel'].includes(t)) { set(inputs[j], u); break; }
  }
  set(pw, p);
})(${js(user)}, ${js(password)});
"""

    /**
     * Finds the video, audio and pictures on a page and sends their addresses,
     * in page order: a video's poster to preview it by, a picture's size so
     * icons and spacers are left out, and the largest picture a `srcset`
     * offers. Looks again as the page changes and scrolls (feeds load more as
     * they go), at most once a second. `blob:` streams don't show here; the
     * requests show their playlists instead, and the page's own picture
     * (`og:image`) stands in for their poster.
     */
    const val MEDIA = """
(function(){
  if (window.__shinsokuMedia || !window.shinsokuBridge) return; window.__shinsokuMedia = 1;
  const sent = new Set();
  const web = u => typeof u === 'string' && /^https?:/.test(u);
  const abs = u => { try { return new URL(u, location.href).href; } catch (e) { return ''; } };
  // the largest picture a srcset offers, with its real size: the element's own
  // is scaled to the screen. No width given ("2x") leaves the size unknown.
  const largest = (set, img) => {
    let best = '', bw = 0, real = false;
    (set || '').split(',').forEach(part => {
      const [u, d] = part.trim().split(/\s+/);
      const w = parseFloat(d) || 1;
      if (u && w >= bw) { best = u; bw = w; real = /w$/.test(d || ''); }
    });
    if (!best) return null;
    const h = real && img.naturalWidth ? Math.round(bw * img.naturalHeight / img.naturalWidth) : 0;
    return {url: abs(best), kind: 'image', w: h ? bw : 0, h};
  };
  const meta = () => {
    const m = document.querySelector('meta[property="og:image"],meta[name="twitter:image"]');
    return m ? abs(m.content) : '';
  };
  const scan = () => {
    const items = [];
    const add = o => { if (web(o.url) && !sent.has(o.url)) { sent.add(o.url); items.push(o); } };
    document.querySelectorAll('video, audio, img, picture source').forEach(el => {
      const tag = el.tagName;
      if (tag === 'VIDEO' || tag === 'AUDIO') {
        const kind = tag === 'VIDEO' ? 'video' : 'audio';
        const poster = el.poster ? abs(el.poster) : '';
        const srcs = [el.currentSrc || el.src, ...[...el.querySelectorAll('source')].map(s => s.src)];
        srcs.forEach(u => add({url: u, kind, poster, w: el.videoWidth || 0, h: el.videoHeight || 0}));
      } else if (tag === 'IMG') {
        const w = el.naturalWidth || el.width, h = el.naturalHeight || el.height;
        // icons, avatars and tracking pixels aren't what anyone came for
        if (!el.complete || w < 160 || h < 160) return;
        add(largest(el.srcset, el) || {url: el.currentSrc || el.src, kind: 'image', w, h});
      } else if (el.parentElement && el.parentElement.querySelector('img')) {
        const img = el.parentElement.querySelector('img');
        const best = largest(el.srcset, img);
        if (best && img.complete && (img.naturalWidth || 0) >= 160) add(best);
      }
    });
    if (items.length) {
      try { shinsokuBridge.postMessage(JSON.stringify({k: 'media', items, page: meta()})); } catch (e) {}
    }
  };
  let queued = false;
  const soon = () => { if (queued) return; queued = true; setTimeout(() => { queued = false; scan(); }, 1000); };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan, {once: true}); else scan();
  window.addEventListener('load', scan, {once: true});
  document.addEventListener('play', scan, true);
  document.addEventListener('loadedmetadata', soon, true);
  document.addEventListener('load', soon, true);
  window.addEventListener('scroll', soon, {passive: true});
  new MutationObserver(soon).observe(document.documentElement, {childList: true, subtree: true});
})();
"""

    /** Stops what the page plays. */
    const val PAUSE = "document.querySelectorAll('video,audio').forEach(v => v.pause())"

    /**
     * Element picker: a tap marks the element under it (scrolling still
     * works) and sends a selector for it; [UP] widens to its parent and
     * [STOP] ends picking.
     */
    const val PICK = """
(function(){
  if (window.__shinsokuPick) window.__shinsokuPick.stop();
  let cur = null;
  const box = document.createElement('div');
  box.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:2px solid #FF63B6;' +
    'background:rgba(255,99,182,.14);border-radius:4px;display:none';
  document.documentElement.appendChild(box);
  const ok = s => /^[A-Za-z_][\w-]*$/.test(s);
  const sel = el => {
    const parts = [];
    for (let e = el; e && e.nodeType === 1 && e !== document.body && e !== document.documentElement && parts.length < 5; e = e.parentElement) {
      if (e.id && ok(e.id)) { parts.unshift('#' + CSS.escape(e.id)); break; }
      let s = e.tagName.toLowerCase();
      const cls = [...e.classList].filter(ok).slice(0, 3);
      if (cls.length) s += '.' + cls.map(c => CSS.escape(c)).join('.');
      else if (e.parentElement) {
        const same = [...e.parentElement.children].filter(c => c.tagName === e.tagName);
        if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(e) + 1) + ')';
      }
      parts.unshift(s);
    }
    return parts.join(' > ');
  };
  const show = el => {
    cur = el;
    const r = el.getBoundingClientRect();
    Object.assign(box.style, {display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px'});
    const what = el.tagName.toLowerCase() + ' · ' + Math.round(r.width) + ' × ' + Math.round(r.height);
    try { shinsokuBridge.postMessage(JSON.stringify({k: 'picked', sel: sel(el), label: what})); } catch (e) {}
  };
  const onClick = e => {
    e.preventDefault(); e.stopPropagation();
    const el = document.elementFromPoint(e.clientX, e.clientY);
    if (el && el !== box) show(el);
  };
  const follow = () => { if (cur) show(cur); };
  document.addEventListener('click', onClick, true);
  window.addEventListener('scroll', follow, true);
  window.__shinsokuPick = {
    up() { if (cur && cur.parentElement && cur.parentElement !== document.documentElement) show(cur.parentElement); },
    stop() {
      document.removeEventListener('click', onClick, true);
      window.removeEventListener('scroll', follow, true);
      box.remove(); delete window.__shinsokuPick;
    },
  };
})();
"""
    const val UP = "window.__shinsokuPick && window.__shinsokuPick.up();"
    const val STOP = "window.__shinsokuPick && window.__shinsokuPick.stop();"

    /** Puts [css] in the page's own style sheet for hidden elements. */
    fun hide(css: String) = """
(function(css){
  let s = document.getElementById('__shinsoku_hide');
  if (!s) { s = document.createElement('style'); s.id = '__shinsoku_hide'; (document.head || document.documentElement).appendChild(s); }
  if (s.textContent !== css) s.textContent = css;
})(${js(css)});
"""

    /**
     * A userscript in a scope of its own, with the common `GM_` calls it may
     * use. [runAt] `document-start` runs at once, otherwise once the page has
     * loaded its document (`document-end`) or everything (`document-idle`).
     */
    fun userscript(id: String, name: String, code: String, runAt: String, pattern: String?): String {
        val start = runAt == "document-start"
        return """
(function(){
  ${if (pattern != null) "if (!new RegExp(${js(pattern)}).test(location.href)) return;" else ""}
  if (window['__us_' + ${js(id)}]) return; window['__us_' + ${js(id)}] = 1;
  const run = function(){
    const GM_info = {script: {name: ${js(name)}}, scriptHandler: 'Shinsoku'};
    const unsafeWindow = window;
    const key = k => '__us_' + ${js(id)} + '_' + k;
    function GM_addStyle(css) { const s = document.createElement('style'); s.textContent = css; (document.head || document.documentElement).appendChild(s); return s; }
    function GM_getValue(k, d) { try { const v = localStorage.getItem(key(k)); return v === null ? d : JSON.parse(v); } catch (e) { return d; } }
    function GM_setValue(k, v) { try { localStorage.setItem(key(k), JSON.stringify(v)); } catch (e) {} }
    function GM_deleteValue(k) { try { localStorage.removeItem(key(k)); } catch (e) {} }
    function GM_openInTab(u) { window.open(u, '_blank'); }
    function GM_setClipboard(t) { try { navigator.clipboard.writeText(t); } catch (e) {} }
    const GM = {info: GM_info, addStyle: GM_addStyle, getValue: async (k, d) => GM_getValue(k, d),
      setValue: async (k, v) => GM_setValue(k, v), deleteValue: async k => GM_deleteValue(k),
      openInTab: GM_openInTab, setClipboard: GM_setClipboard};
    try {
$code
    } catch (e) { console.error('[' + ${js(name)} + ']', e); }
  };
  ${when {
            start -> "run();"
            runAt == "document-idle" ->
                "if (document.readyState === 'complete') run(); else window.addEventListener('load', run, {once: true});"
            else ->
                "if (document.readyState !== 'loading') run(); else document.addEventListener('DOMContentLoaded', run, {once: true});"
        }}
})();
"""
    }
}
