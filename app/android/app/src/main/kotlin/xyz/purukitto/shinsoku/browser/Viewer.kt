package xyz.purukitto.shinsoku.browser

import android.annotation.SuppressLint
import android.content.Context
import android.view.View
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray
import org.json.JSONObject

/**
 * The gallery: what a page shows and plays, one to a screen, swiped through
 * upwards (`shinsoku/viewer`). It is a WebView of its own in the tab's
 * profile, loaded as if it were the page, so pictures and video come with the
 * page's cookies and address, as they did in it, and HLS plays as it would
 * there. Flutter draws its controls on top; this tells it which item is on
 * screen.
 */
object ViewerFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val a = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return Viewer(
            context,
            Browser.tabs[a["tab"] as? String],
            (a["items"] as? List<*>)?.filterIsInstance<Map<*, *>>() ?: emptyList(),
            (a["start"] as? Number)?.toInt() ?: 0,
            (a["top"] as? Number)?.toInt() ?: 0,
            (a["bottom"] as? Number)?.toInt() ?: 0,
        )
    }
}

/** [top] and [bottom] are what Flutter's bars cover, kept clear so a video's own controls show. */
class Viewer(
    context: Context,
    tab: Tab?,
    items: List<Map<*, *>>,
    start: Int,
    private val top: Int,
    private val bottom: Int,
) : PlatformView {
    @SuppressLint("SetJavaScriptEnabled")
    private val web = WebView(context).apply {
        if (tab?.incognito == true && Browser.privateProfiles) WebViewCompat.setProfile(this, Browser.PRIVATE)
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        // it was opened to watch: the current video plays without another tap
        settings.mediaPlaybackRequiresUserGesture = false
        tab?.web?.settings?.userAgentString?.let { settings.userAgentString = it }
        setBackgroundColor(0xFF000000.toInt())
        webViewClient = object : WebViewClient() {
            // links in what it shows don't navigate the gallery away
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

            // the same DNS as the tabs
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                tab?.let { SecureDns.fetch(request, it.cookies) }
        }
    }

    init {
        Browser.viewer = this
        // the page's own video would play on underneath
        tab?.web?.evaluateJavascript(PAUSE, null)
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(web, "shinsokuViewer", setOf("*")) { _, message, _, _, _ ->
                val at = message.data?.let { runCatching { JSONObject(it).optInt("at", -1) }.getOrNull() } ?: -1
                if (at >= 0) Browser.send("viewer", mapOf("at" to at))
            }
        }
        val list = JSONArray(
            items.map { m ->
                JSONObject()
                    .put("url", m["url"] as? String ?: "")
                    .put("kind", m["kind"] as? String ?: "video")
                    .put("poster", m["poster"] as? String ?: "")
            },
        )
        val page = tab?.web?.url?.takeIf { it.startsWith("http") }
        web.loadDataWithBaseURL(page, html(list.toString().replace("<", "\\u003c"), start.coerceIn(0, maxOf(0, items.size - 1))), "text/html", "utf-8", null)
    }

    /** The app went to the background. */
    fun pause() = web.evaluateJavascript(PAUSE, null)

    override fun getView(): View = web

    override fun dispose() {
        if (Browser.viewer === this) Browser.viewer = null
        web.stopLoading()
        web.loadUrl("about:blank")
        web.destroy()
    }

    private fun html(items: String, start: Int) = """<!doctype html>
<meta charset=utf-8>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>
html,body{margin:0;height:100%;background:#000;overflow:hidden}
#feed{height:100%;overflow-y:scroll;scroll-snap-type:y mandatory;scrollbar-width:none}
#feed::-webkit-scrollbar{display:none}
.s{box-sizing:border-box;padding:${top}px 0 ${bottom}px;height:100%;scroll-snap-align:start;scroll-snap-stop:always;display:flex;align-items:center;justify-content:center}
.s img,.s video{max-width:100%;max-height:100%;object-fit:contain}
.s video{width:100%}
.s audio{width:88%}
.err{color:#8A8493;font:15px/1.5 sans-serif;padding:24px;text-align:center}
</style>
<div id=feed></div>
<script>
const items = $items;
const feed = document.getElementById('feed');
items.forEach((m, i) => { const s = document.createElement('div'); s.className = 's'; s.dataset.i = i; feed.appendChild(s); });
// only the items near the one on screen are loaded, so a long page stays light
const make = i => {
  const s = feed.children[i];
  if (!s || s.firstChild) return;
  const m = items[i];
  let el;
  if (m.kind === 'image') {
    el = document.createElement('img');
    el.decoding = 'async';
  } else {
    el = document.createElement(m.kind === 'audio' ? 'audio' : 'video');
    el.controls = true; el.playsInline = true; el.loop = true; el.preload = 'metadata';
    if (m.poster) el.poster = m.poster;
  }
  el.onerror = () => { s.innerHTML = '<div class=err>Can’t show this one here. It may still download.</div>'; };
  el.src = m.url;
  s.appendChild(el);
};
const drop = i => {
  const s = feed.children[i];
  if (!s || !s.firstChild) return;
  const v = s.querySelector('video,audio');
  if (v) { v.pause(); v.removeAttribute('src'); v.load(); }
  s.innerHTML = '';
};
let at = -1;
const show = i => {
  for (let k = i - 2; k <= i + 2; k++) make(k);
  for (let k = 0; k < items.length; k++) if (Math.abs(k - i) > 4) drop(k);
  feed.querySelectorAll('video,audio').forEach(v => { if (+v.parentElement.dataset.i !== i) v.pause(); });
  const cur = feed.children[i] && feed.children[i].querySelector('video,audio');
  if (cur) cur.play().catch(() => {});
  if (i !== at) { at = i; try { shinsokuViewer.postMessage(JSON.stringify({at: i})); } catch (e) {} }
};
const seen = new IntersectionObserver(es => es.forEach(e => {
  if (e.isIntersecting && e.intersectionRatio >= 0.6) show(+e.target.dataset.i);
}), {root: feed, threshold: [0.6]});
[...feed.children].forEach(s => seen.observe(s));
window.go = i => { const s = feed.children[i]; if (!s) return; make(i); s.scrollIntoView({behavior: 'instant'}); show(i); };
go($start);
</script>"""

    private companion object {
        const val PAUSE = "document.querySelectorAll('video,audio').forEach(v => v.pause())"
    }
}
