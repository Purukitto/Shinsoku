package xyz.purukitto.shinsoku.browser

import android.annotation.SuppressLint
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.os.Message
import android.view.View
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.HttpAuthHandler
import android.webkit.PermissionRequest
import android.webkit.SslErrorHandler
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/** One browser tab: its WebView and what it has seen on the current page. */
@SuppressLint("SetJavaScriptEnabled")
class Tab(val id: String, val incognito: Boolean, desktop: Boolean) {
    /** Swapped between the window and the app as the window comes and goes. */
    val context = MutableContextWrapper(Browser.activity ?: Browser.app)
    val web = WebView(context)

    /** The jar this tab's cookies are in: a private profile's, or the shared one. */
    val cookies: CookieManager

    @Volatile
    private var pageUrl = ""

    @Volatile
    private var pageHost = ""

    @Volatile
    private var pageAllowed = false
    private val blocked = AtomicInteger()
    /** What the page shows and plays, in the order it was found. */
    private val media = java.util.Collections.synchronizedMap(LinkedHashMap<String, Map<String, Any>>())

    /** The page's own picture (`og:image`), to stand for a stream's poster. */
    @Volatile
    private var pageImage = ""
    private var mediaPosted = false

    /** The page that couldn't be opened, if the last one couldn't: it isn't a visit. */
    @Volatile
    private var failedUrl: String? = null
    private var failedKind = ""

    /** Where the page is going, redirects followed: whose bad certificate is the page's own. */
    @Volatile
    private var going = ""

    /** Sign-ins typed into sites' own login boxes, for as long as the tab is open: host → header. */
    private val basic = ConcurrentHashMap<String, String>()
    private var stateQueued = false
    private val scriptHandlers = ArrayList<ScriptHandler>()
    private val docStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
    private val mobileUa: String
    private var desktop = false

    init {
        if (incognito && Browser.privateProfiles) {
            ProfileStore.getInstance().getOrCreateProfile(Browser.PRIVATE)
            WebViewCompat.setProfile(web, Browser.PRIVATE)
            cookies = ProfileStore.getInstance().getProfile(Browser.PRIVATE)!!.cookieManager
        } else {
            cookies = CookieManager.getInstance()
        }
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            loadWithOverviewMode = true
            useWideViewPort = true
            builtInZoomControls = true
            displayZoomControls = false
            setSupportZoom(true)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            if (incognito && !Browser.privateProfiles) cacheMode = WebSettings.LOAD_NO_CACHE
        }
        mobileUa = web.settings.userAgentString
        cookies.setAcceptThirdPartyCookies(web, !incognito)
        if (desktop) setDesktop(true, reload = false)
        web.webViewClient = Client()
        web.webChromeClient = Chrome()
        web.setDownloadListener { url, ua, disposition, mime, length ->
            val blank = web.copyBackForwardList().size == 0
            Browser.send(
                "download",
                mapOf(
                    "tab" to id,
                    "url" to url,
                    "name" to URLUtil.guessFileName(url, disposition, mime),
                    "mime" to mime,
                    "size" to length,
                    "userAgent" to ua,
                    "referer" to pageUrl.takeIf { it.startsWith("http") },
                    "cookie" to cookies.getCookie(url),
                    "authorization" to authorization(url),
                    "blank" to blank,
                ),
            )
        }
        web.setFindListener { at, count, done ->
            if (done) Browser.send("found", mapOf("tab" to id, "at" to if (count == 0) 0 else at + 1, "count" to count))
        }
        web.setOnLongClickListener { pressed() }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(web, "shinsokuBridge", setOf("*")) { _, message, origin, isMainFrame, _ ->
                message.data?.let { onMessage(it, origin.toString(), isMainFrame) }
            }
        }
        registerScripts()
    }

    /** Loads [url], or the page again, as a fresh try. */
    fun load(url: String) {
        failedUrl = null
        web.loadUrl(url)
    }

    fun reload() {
        failedUrl = null
        web.reload()
    }

    /** What the user typed into [url]'s login box in this tab, for its downloads. */
    fun authorization(url: String): String? = basic[Uri.parse(url).host ?: return null]

    /** Out of sight: what it plays stops, frames included, until it's shown again. */
    fun rest() {
        web.evaluateJavascript(PageScripts.PAUSE, null)
        web.onPause()
    }

    fun wake() = web.onResume()

    /** Answers a site's login box; no [user] leaves the page as it is without one. */
    fun answerAuth(asked: String, user: String?, password: String) {
        val (handler, host) = asking.remove(asked) ?: return
        if (user == null) return handler.cancel()
        basic[host] = "Basic " + Base64.getEncoder().encodeToString("$user:$password".toByteArray())
        handler.proceed(user, password)
    }

    private val asking = HashMap<String, Pair<HttpAuthHandler, String>>()

    fun closed() {
        for ((handler, _) in asking.values) handler.cancel()
        asking.clear()
    }

    fun setDesktop(on: Boolean, reload: Boolean = true) {
        if (on == desktop) return
        desktop = on
        web.settings.userAgentString = if (on) desktopUa(mobileUa) else mobileUa
        web.settings.loadWithOverviewMode = true
        if (reload && web.url != null) web.reload()
        postState()
    }

    private fun desktopUa(ua: String) = ua
        .replace(Regex("\\(Linux; Android [^)]*\\)"), "(X11; Linux x86_64)")
        .replace(" Mobile", "")
        .replace(Regex(" wv"), "")

    // ── scripts ──────────────────────────────────────────────────────────────

    /** The page scripts, and the user's, from the start of every document when WebView can. */
    fun registerScripts() {
        if (!docStart) return
        for (h in scriptHandlers) h.remove()
        scriptHandlers.clear()
        scriptHandlers += WebViewCompat.addDocumentStartJavaScript(web, PageScripts.MEDIA, setOf("*"))
        if (!incognito) scriptHandlers += WebViewCompat.addDocumentStartJavaScript(web, PageScripts.PASSWORDS, setOf("*"))
        for (s in Browser.scripts) {
            scriptHandlers += WebViewCompat.addDocumentStartJavaScript(
                web,
                PageScripts.userscript(s.id, s.name, s.code, s.runAt, s.pattern),
                setOf("*"),
            )
        }
    }

    /** What document-start scripts would have done, for a WebView without them. */
    private fun runLateScripts(url: String) {
        if (docStart) return
        web.evaluateJavascript(PageScripts.MEDIA, null)
        if (!incognito) web.evaluateJavascript(PageScripts.PASSWORDS, null)
        for (s in Browser.scripts) {
            if (s.regex?.containsMatchIn(url) == true) {
                web.evaluateJavascript(PageScripts.userscript(s.id, s.name, s.code, "document-end", null), null)
            }
        }
    }

    /** Hides the elements the lists and the user hide on this page. */
    fun applyHiding() {
        val url = web.url ?: return
        if (!url.startsWith("http")) return
        val host = Blocker.hostOf(url)
        cssCache[host]?.let { css ->
            web.evaluateJavascript(PageScripts.hide(css), null)
            return
        }
        val own = Browser.ownHiding
        Browser.work.execute {
            val css = Blocker.hidingCss(url, own)
            synchronized(cssCache) {
                if (cssCache.size > 8) cssCache.clear()
                cssCache[host] = css
            }
            Browser.onMain { if (web.url == url) web.evaluateJavascript(PageScripts.hide(css), null) }
        }
    }

    // ── messages from pages ──────────────────────────────────────────────────

    private fun onMessage(data: String, origin: String, mainFrame: Boolean) {
        val o = try {
            JSONObject(data)
        } catch (e: Exception) {
            return
        }
        when (o.optString("k")) {
            "media" -> {
                o.optString("page").takeIf { it.startsWith("http") }?.let { pageImage = it }
                val items = o.optJSONArray("items") ?: return
                for (i in 0 until items.length()) {
                    val m = items.getJSONObject(i)
                    addMedia(m.optString("url"), m.optString("kind"), m.optString("poster"), m.optInt("w"), m.optInt("h"))
                }
            }
            "pw" -> if (mainFrame && !incognito && Browser.savePasswords) offer(origin, o.optString("u"), o.optString("p"))
            "pwField" -> if (mainFrame) {
                val logins = Passwords.forSite(origin)
                if (logins.isNotEmpty()) {
                    Browser.send("logins", mapOf("tab" to id, "origin" to origin, "users" to logins.map { it.user }))
                }
            }
            "picked" -> if (mainFrame) {
                Browser.send("picked", mapOf("tab" to id, "selector" to o.optString("sel"), "label" to o.optString("label")))
            }
        }
    }

    private fun offer(origin: String, user: String, password: String) {
        if (password.isEmpty()) return
        val kind = Passwords.offerKind(origin, user, password) ?: return
        val key = "$origin\n$user\n$password"
        // one sign-in clicked several ways is one offer
        if (offers.values.any { it.key == key && System.currentTimeMillis() - it.at < 60_000 }) return
        val offerId = UUID.randomUUID().toString()
        offers[offerId] = Offer(origin, user, password, key, System.currentTimeMillis())
        Browser.send("password", mapOf("tab" to id, "offer" to offerId, "origin" to origin, "user" to user, "kind" to kind))
    }

    /** Fills the page's sign-in with [user]'s saved password, if the page is still that site's. */
    fun fill(user: String) {
        val url = web.url ?: return
        val origin = originOf(url)
        val login = Passwords.forSite(origin).firstOrNull { it.user == user } ?: return
        web.evaluateJavascript(PageScripts.fill(login.user, login.password), null)
    }

    private fun originOf(url: String): String {
        val u = Uri.parse(url)
        val port = if (u.port == -1) "" else ":${u.port}"
        return "${u.scheme}://${u.host}$port"
    }

    // ── what's on the page ───────────────────────────────────────────────────

    private fun addMedia(url: String, kind: String, poster: String = "", w: Int = 0, h: Int = 0) {
        if (!url.startsWith("http") || media.size >= MAX_MEDIA) return
        val key = url.substringBefore('#')
        val item = mapOf<String, Any>("url" to url, "kind" to kind, "poster" to poster, "w" to w, "h" to h)
        synchronized(media) {
            // a player fetches the master playlist, then a variant of it: the
            // master is the stream (the engine picks the best variant itself)
            if (kind == "stream" && media.values.any { it["kind"] == "stream" && sameStream(it["url"] as String, url) }) return
            val had = media[key]
            // a video found by its request first, then in the page with a poster
            if (had != null && !(had["poster"] == "" && poster.isNotEmpty())) return
            media[key] = item
        }
        if (mediaPosted) return
        mediaPosted = true
        Browser.onMain {
            mediaPosted = false
            Browser.send("media", mapOf("tab" to id, "items" to mediaList()))
        }
    }

    fun mediaList(): List<Map<String, Any>> = synchronized(media) {
        media.values.map { m -> if (m["poster"] == "" && m["kind"] != "image") m + ("poster" to pageImage) else m }
    }

    private fun postState() {
        if (stateQueued) return
        stateQueued = true
        Browser.onMain {
            stateQueued = false
            Browser.send(
                "state",
                mapOf(
                    "tab" to id,
                    "url" to (web.url ?: ""),
                    "title" to (web.title ?: ""),
                    "progress" to web.progress,
                    "back" to web.canGoBack(),
                    "forward" to web.canGoForward(),
                    "blocked" to blocked.get(),
                    "desktop" to desktop,
                ),
            )
        }
    }

    private fun pressed(): Boolean {
        val hit = web.hitTestResult
        val (link, image) = when (hit.type) {
            WebView.HitTestResult.SRC_ANCHOR_TYPE -> hit.extra to null
            WebView.HitTestResult.IMAGE_TYPE -> null to hit.extra
            WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE -> {
                val msg = android.os.Handler(android.os.Looper.getMainLooper()).obtainMessage()
                web.requestFocusNodeHref(msg)
                (msg.data.getString("url") ?: hit.extra) to (msg.data.getString("src") ?: hit.extra)
            }
            else -> return false
        }
        Browser.send("press", mapOf("tab" to id, "link" to link, "image" to image))
        return true
    }

    // ── WebView's callbacks ──────────────────────────────────────────────────

    private inner class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val scheme = request.url.scheme?.lowercase() ?: return false
            if (scheme in WEB) {
                if (request.isForMainFrame) going = request.url.toString()
                return false
            }
            return Browser.openOutside(request.url.toString(), this@Tab)
        }

        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
            started(url)
            postState()
        }

        override fun onPageCommitVisible(view: WebView, url: String) = applyHiding()

        override fun onPageFinished(view: WebView, url: String) {
            applyHiding()
            runLateScripts(url)
            postState()
            if (!incognito && url.startsWith("http") && url != failedUrl) {
                Browser.send("visited", mapOf("tab" to id, "url" to url, "title" to (view.title ?: "")))
            }
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) = postState()

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url.toString()
            if (request.isForMainFrame) {
                started(url)
            } else if (Blocker.enabled && !pageAllowed) {
                val type = Blocker.typeOf(url, request.requestHeaders["Accept"], false)
                if (Blocker.blocks(url, pageHost, type)) {
                    blocked.incrementAndGet()
                    postState()
                    return WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                }
            }
            mediaKind(url)?.let { addMedia(url, it) }
            return SecureDns.fetch(request, cookies, authorization(url)) { failed(url, "dns") }
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            handler.cancel()
            // an ad or picture refused leaves the page as it is
            if (Uri.parse(error.url).host == Uri.parse(going).host) failed(error.url, "certificate")
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (!request.isForMainFrame) return
            val kind = when {
                !Browser.online() -> "offline"
                error.errorCode == ERROR_HOST_LOOKUP -> "host"
                error.errorCode == ERROR_CONNECT -> "connect"
                error.errorCode == ERROR_TIMEOUT -> "timeout"
                else -> "other"
            }
            failed(request.url.toString(), kind)
        }

        override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) {
            val asked = UUID.randomUUID().toString()
            asking[asked] = handler to host
            Browser.send(
                "auth",
                mapOf(
                    "tab" to id,
                    "asked" to asked,
                    "host" to host,
                    "secure" to pageUrl.startsWith("https"),
                    // what was typed before wasn't right
                    "again" to (basic.remove(host) != null),
                ),
            )
        }

        override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
            Browser.send("crashed", mapOf("tab" to id, "url" to pageUrl))
            return true
        }
    }

    /** The page at [url] couldn't be opened; the app says why in its place. */
    private fun failed(url: String, kind: String) {
        failedUrl = url
        failedKind = kind
        Browser.send("failed", mapOf("tab" to id, "url" to url, "kind" to kind))
    }

    /** The page on show under one that was refused, and back to counting what it does. */
    fun under(): String? = web.url?.takeIf { it != "about:blank" }?.also { started(it) }

    /** A new page: what the last one blocked, spotted, asked and allowed is gone. */
    private fun started(url: String) {
        going = url
        if (url == pageUrl) return
        pageUrl = url
        Browser.send("page", mapOf("tab" to id, "url" to url))
        // Android's error page starts after its error is told, as a page of its own
        if (url == failedUrl) failed(url, failedKind) else failedUrl = null
        pageHost = Blocker.hostOf(url)
        pageAllowed = Blocker.pageAllowed(url)
        blocked.set(0)
        pageImage = ""
        if (media.isNotEmpty()) {
            media.clear()
            Browser.send("media", mapOf("tab" to id, "items" to emptyList<Any>()))
        }
    }

    private inner class Chrome : WebChromeClient() {
        override fun onProgressChanged(view: WebView, newProgress: Int) = postState()

        override fun onReceivedTitle(view: WebView, title: String?) = postState()

        override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message): Boolean {
            val allowed = isUserGesture || !Browser.blockPopups
            // a throwaway view, just to learn where the window was going
            val probe = WebView(Browser.app)
            probe.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest): Boolean {
                    Browser.send(
                        if (allowed) "newTab" else "popup",
                        mapOf("tab" to id, "url" to request.url.toString(), "incognito" to incognito),
                    )
                    Browser.onMain { v.destroy() }
                    return true
                }
            }
            (resultMsg.obj as WebView.WebViewTransport).webView = probe
            resultMsg.sendToTarget()
            return true
        }

        override fun onShowFileChooser(
            view: WebView,
            callback: ValueCallback<Array<Uri>>,
            params: FileChooserParams,
        ): Boolean = Browser.chooseFiles(callback, params.createIntent())

        override fun onShowCustomView(view: View, callback: CustomViewCallback) =
            Browser.enterFullscreen(view) { callback.onCustomViewHidden() }

        override fun onHideCustomView() = Browser.leaveFullscreen()

        // no camera, microphone or location for pages
        override fun onPermissionRequest(request: PermissionRequest) = request.deny()

        override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) =
            callback.invoke(origin, false, false)
    }

    private class Offer(val origin: String, val user: String, val password: String, val key: String, val at: Long)

    companion object {
        private val WEB = setOf("http", "https", "about", "data", "javascript", "blob")
        private val offers = ConcurrentHashMap<String, Offer>()
        private val cssCache = HashMap<String, String>()

        fun forgetCss() = synchronized(cssCache) { cssCache.clear() }

        /** The user's answer to saving a sign-in: save, never (for the site) or anything else to drop it. */
        fun answerOffer(offerId: String, action: String) {
            val o = offers.remove(offerId) ?: return
            Browser.work.execute {
                when (action) {
                    "save" -> Passwords.put(o.origin, o.user, o.password)
                    "never" -> Passwords.neverFor(o.origin)
                }
            }
        }

        /** Most media kept for one page; a long feed can show hundreds of pictures. */
        private const val MAX_MEDIA = 400

        private val VIDEO = listOf(".mp4", ".webm", ".mkv", ".mov", ".m4v", ".3gp", ".flv", ".avi")
        private val AUDIO = listOf(".mp3", ".m4a", ".aac", ".ogg", ".opus", ".flac", ".wav")

        /** Whether playlist [b] sits in or under the folder of playlist [a]: one of its variants. */
        fun sameStream(a: String, b: String): Boolean {
            val ua = Uri.parse(a)
            val ub = Uri.parse(b)
            if (ua.host != ub.host) return false
            val dir = (ua.path ?: "").substringBeforeLast('/')
            return (ub.path ?: "").startsWith("$dir/")
        }

        /** A video or audio file, or an HLS playlist, by its address; null for anything else. */
        fun mediaKind(url: String): String? {
            val path = (Uri.parse(url).path ?: return null).lowercase()
            return when {
                path.endsWith(".m3u8") -> "stream"
                VIDEO.any { path.endsWith(it) } -> "video"
                AUDIO.any { path.endsWith(it) } -> "audio"
                else -> null
            }
        }
    }
}
