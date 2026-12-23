package xyz.purukitto.shinsoku.browser

import android.app.Activity
import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.webkit.CookieManager
import android.webkit.ValueCallback
import android.webkit.WebStorage
import android.webkit.WebView
import android.widget.FrameLayout
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.util.concurrent.Executors

/**
 * Shinsoku's built-in browser: Android's WebView, one per tab, drawn inside
 * the Flutter UI as a platform view (`shinsoku/web`), and driven over the
 * `shinsoku/browser` channel. Flutter draws everything around the page; the
 * tabs live here, with the process, so they outlive the window.
 */
object Browser {
    lateinit var app: Application
        private set
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())

    /** For work that mustn't hold up the main thread: filter lists, style sheets, DNS checks. */
    val work = Executors.newFixedThreadPool(2)
    private val pictures = Executors.newFixedThreadPool(4)

    val tabs = LinkedHashMap<String, Tab>()

    /** The gallery on screen, if any. */
    var viewer: Viewer? = null

    /** The window the browser shows in, when there is one. */
    var activity: Activity? = null
        private set

    @Volatile
    var blockPopups = true

    @Volatile
    var savePasswords = true

    /** Elements hidden by hand: host → selectors. */
    @Volatile
    var ownHiding: Map<String, List<String>> = emptyMap()

    @Volatile
    var scripts: List<UserScript> = emptyList()
        private set

    class UserScript(val id: String, val name: String, val code: String, val pattern: String, val runAt: String) {
        val regex = runCatching { Regex(pattern) }.getOrNull()
    }

    /** Private tabs keep their cookies and storage apart (a newer WebView). */
    val privateProfiles get() = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
    const val PRIVATE = "shinsoku-private"

    private var pendingFiles: ValueCallback<Array<Uri>>? = null
    private var fullscreen: View? = null
    private var fullscreenDone: (() -> Unit)? = null

    fun init(app: Application, engine: FlutterEngine) {
        this.app = app
        Passwords.init(app)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "shinsoku/browser")
        channel.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                result.error("failed", e.message ?: e.toString(), null)
            }
        }
        engine.platformViewsController.registry.registerViewFactory("shinsoku/web", WebFactory)
        engine.platformViewsController.registry.registerViewFactory("shinsoku/viewer", ViewerFactory)
    }

    fun attach(activity: Activity) {
        this.activity = activity
        for (t in tabs.values) t.context.baseContext = activity
    }

    fun detach(activity: Activity) {
        if (this.activity !== activity) return
        leaveFullscreen()
        this.activity = null
        for (t in tabs.values) t.context.baseContext = app
    }

    /** The app left the screen, or came back to it: the page on show rests with it. */
    fun visible(on: Boolean) {
        for (t in tabs.values) if (t.web.parent != null) if (on) t.wake() else t.rest()
    }

    fun online() = app.getSystemService(ConnectivityManager::class.java).activeNetwork != null

    /** Copies a password, which Android then leaves out of its clipboard preview. */
    private fun copySecret(text: String) {
        val clip = ClipData.newPlainText("", text)
        clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    }

    /** Tells Dart: [type] with [fields]. */
    fun send(type: String, fields: Map<String, Any?>) {
        main.post { channel.invokeMethod("event", fields + ("type" to type)) }
    }

    fun onMain(f: () -> Unit) = main.post(f)

    private fun filtersDir() = File(app.filesDir, "filters")

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val tab = call.argument<String>("id")?.let { tabs[it] }
        when (call.method) {
            "capabilities" -> result.success(
                mapOf(
                    "privateProfiles" to privateProfiles,
                    "messages" to WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER),
                ),
            )
            "open" -> {
                val id = call.argument<String>("id")!!
                if (!tabs.containsKey(id)) {
                    tabs[id] = Tab(id, call.argument<Boolean>("incognito") == true, call.argument<Boolean>("desktop") == true)
                }
                call.argument<String>("url")?.takeIf { it.isNotEmpty() }?.let { tabs[id]!!.load(it) }
                result.success(null)
            }
            "close" -> {
                tab?.let { close(it) }
                result.success(null)
            }
            "load" -> {
                tab?.load(call.argument<String>("url")!!)
                result.success(null)
            }
            "back" -> { tab?.web?.takeIf { it.canGoBack() }?.goBack(); result.success(null) }
            "forward" -> { tab?.web?.takeIf { it.canGoForward() }?.goForward(); result.success(null) }
            "reload" -> { tab?.reload(); result.success(null) }
            "stop" -> { tab?.web?.stopLoading(); result.success(null) }
            "desktop" -> { tab?.setDesktop(call.argument<Boolean>("on") == true); result.success(null) }
            "find" -> { tab?.web?.findAllAsync(call.argument<String>("text") ?: ""); result.success(null) }
            "findNext" -> { tab?.web?.findNext(call.argument<Boolean>("forward") != false); result.success(null) }
            "findClear" -> { tab?.web?.clearMatches(); result.success(null) }
            "pick" -> { tab?.web?.evaluateJavascript(PageScripts.PICK, null); result.success(null) }
            "pickUp" -> { tab?.web?.evaluateJavascript(PageScripts.UP, null); result.success(null) }
            "pickStop" -> { tab?.web?.evaluateJavascript(PageScripts.STOP, null); result.success(null) }
            "fill" -> { tab?.fill(call.argument<String>("user") ?: ""); result.success(null) }
            // the page a tab really has, under one that couldn't be opened
            "where" -> result.success(tab?.under())
            "authAnswer" -> {
                tab?.answerAuth(call.argument("asked")!!, call.argument("user"), call.argument<String>("password") ?: "")
                result.success(null)
            }
            "copySecret" -> {
                copySecret(call.argument("text")!!)
                result.success(null)
            }
            "media" -> result.success(tab?.mediaList() ?: emptyList<Any>())
            "viewerPause" -> {
                viewer?.pause()
                result.success(null)
            }
            // a thumbnail, fetched as the tab would: its cookies, page and DNS
            "picture" -> {
                val url = call.argument<String>("url")!!
                val cookies = tab?.cookies ?: CookieManager.getInstance()
                val agent = tab?.web?.settings?.userAgentString
                val page = tab?.web?.url?.takeIf { it.startsWith("http") }
                pictures.execute {
                    val bytes = runCatching { SecureDns.bytes(url, cookies, agent, page) }.getOrNull()
                    onMain { result.success(bytes) }
                }
            }
            "requestHeaders" -> {
                val url = call.argument<String>("url")!!
                result.success(
                    mapOf(
                        "cookie" to (tab?.cookies ?: CookieManager.getInstance()).getCookie(url),
                        "userAgent" to tab?.web?.settings?.userAgentString,
                        "authorization" to tab?.authorization(url),
                    ),
                )
            }
            "passwordAnswer" -> {
                Tab.answerOffer(call.argument<String>("offer")!!, call.argument<String>("action")!!)
                result.success(null)
            }
            "passwords" -> result.success(
                mapOf("logins" to Passwords.all(), "never" to Passwords.neverSites()),
            )
            "password" -> result.success(Passwords.password(call.argument("origin")!!, call.argument("user")!!))
            "removePassword" -> {
                Passwords.remove(call.argument("origin")!!, call.argument("user")!!)
                result.success(null)
            }
            "allowAgain" -> {
                Passwords.allowAgain(call.argument("origin")!!)
                result.success(null)
            }
            "settings" -> {
                applySettings(call)
                result.success(null)
            }
            "filters" -> {
                val lists = (call.argument<List<Map<String, String>>>("lists") ?: emptyList()).map { it["id"]!! to it["url"]!! }
                val user = call.argument<String>("user") ?: ""
                val maxAge = if (call.argument<Boolean>("force") == true) 0L else 4L * 24 * 3600 * 1000
                work.execute {
                    val status = try {
                        Blocker.update(filtersDir(), lists, user, maxAge)
                    } catch (e: Exception) {
                        mapOf("error" to (e.message ?: e.toString()))
                    }
                    onMain {
                        Tab.forgetCss()
                        result.success(status)
                        for (t in tabs.values) t.applyHiding()
                    }
                }
            }
            "loadFilters" -> {
                val ids = call.argument<List<String>>("ids") ?: emptyList()
                val user = call.argument<String>("user") ?: ""
                work.execute {
                    Blocker.load(filtersDir(), ids, user)
                    onMain {
                        Tab.forgetCss()
                        result.success(Blocker.ruleCount)
                        for (t in tabs.values) t.applyHiding()
                    }
                }
            }
            "testDns" -> {
                val mode = call.argument<String>("mode")!!
                val server = call.argument<String>("server")!!
                work.execute {
                    val error = SecureDns.test(mode, server)
                    onMain { result.success(error) }
                }
            }
            "clear" -> {
                clear(call)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun applySettings(call: MethodCall) {
        call.argument<Boolean>("blocking")?.let { Blocker.enabled = it }
        call.argument<Boolean>("popups")?.let { blockPopups = it }
        call.argument<Boolean>("savePasswords")?.let { savePasswords = it }
        call.argument<List<String>>("allowedSites")?.let { Blocker.allowedSites = it.toSet() }
        call.argument<Map<String, List<String>>>("hiding")?.let { ownHiding = it }
        call.argument<Map<String, String>>("dns")?.let { SecureDns.set(it["mode"] ?: "off", it["server"] ?: "") }
        call.argument<List<Map<String, String>>>("scripts")?.let { list ->
            scripts = list.map { UserScript(it["id"]!!, it["name"] ?: "", it["code"] ?: "", it["pattern"] ?: ".*", it["runAt"] ?: "document-end") }
            for (t in tabs.values) t.registerScripts()
        }
        Tab.forgetCss()
        for (t in tabs.values) t.applyHiding()
    }

    private fun clear(call: MethodCall) {
        if (call.argument<Boolean>("cookies") == true) {
            CookieManager.getInstance().removeAllCookies(null)
            CookieManager.getInstance().flush()
        }
        if (call.argument<Boolean>("storage") == true) WebStorage.getInstance().deleteAllData()
        if (call.argument<Boolean>("cache") == true) {
            val web = tabs.values.firstOrNull()?.web ?: WebView(app)
            web.clearCache(true)
            if (tabs.isEmpty()) web.destroy()
        }
    }

    fun close(tab: Tab) {
        tabs.remove(tab.id)
        tab.closed()
        (tab.web.parent as? ViewGroup)?.removeView(tab.web)
        tab.web.stopLoading()
        tab.web.destroy()
        // the last private tab takes its cookies and storage with it
        if (tab.incognito && tabs.values.none { it.incognito } && privateProfiles) {
            try {
                val store = ProfileStore.getInstance()
                store.getProfile(PRIVATE)?.let {
                    it.cookieManager.removeAllCookies(null)
                    it.webStorage.deleteAllData()
                }
                main.postDelayed({
                    runCatching { if (tabs.values.none { it.incognito }) store.deleteProfile(PRIVATE) }
                }, 500)
            } catch (e: Exception) {
                // in use still; cleared above
            }
        }
    }

    // ── what WebView asks of the window ──────────────────────────────────────

    fun chooseFiles(callback: ValueCallback<Array<Uri>>, intent: Intent): Boolean {
        val a = activity ?: return false
        pendingFiles?.onReceiveValue(null)
        pendingFiles = callback
        return try {
            a.startActivityForResult(intent, FILES)
            true
        } catch (e: Exception) {
            pendingFiles = null
            false
        }
    }

    /** From MainActivity.onActivityResult. */
    fun filesChosen(resultCode: Int, data: Intent?) {
        pendingFiles?.onReceiveValue(android.webkit.WebChromeClient.FileChooserParams.parseResult(resultCode, data))
        pendingFiles = null
    }

    const val FILES = 43

    fun enterFullscreen(view: View, done: () -> Unit) {
        val a = activity ?: return done()
        leaveFullscreen()
        val decor = a.window.decorView as ViewGroup
        decor.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        a.window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        fullscreen = view
        fullscreenDone = done
        // From Android 16 the back gesture no longer comes to onBackPressed;
        // over everything Flutter registers, this closes the video first.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val back = OnBackInvokedCallback { leaveFullscreen() }
            a.onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_OVERLAY, back)
            stopBack = { a.onBackInvokedDispatcher.unregisterOnBackInvokedCallback(back) }
        }
    }

    private var stopBack: (() -> Unit)? = null

    val inFullscreen get() = fullscreen != null

    fun leaveFullscreen() {
        val view = fullscreen ?: return
        fullscreen = null
        stopBack?.invoke()
        stopBack = null
        (view.parent as? ViewGroup)?.removeView(view)
        activity?.window?.insetsController?.show(WindowInsets.Type.systemBars())
        fullscreenDone?.invoke()
        fullscreenDone = null
    }

    /** Opens a link that isn't a web page (`intent:`, `mailto:`, an app's own) in the app for it. */
    fun openOutside(url: String, tab: Tab): Boolean {
        val a = activity ?: return true
        return try {
            val intent = if (url.startsWith("intent:")) {
                Intent.parseUri(url, Intent.URI_INTENT_SCHEME).apply {
                    addCategory(Intent.CATEGORY_BROWSABLE)
                    component = null
                    selector = null
                }
            } else {
                Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
            }
            try {
                a.startActivity(intent)
            } catch (e: Exception) {
                intent.getStringExtra("browser_fallback_url")?.let { tab.web.loadUrl(it) }
            }
            true
        } catch (e: Exception) {
            true
        }
    }
}

/** Hands a tab's WebView to Flutter to draw. */
object WebFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val id = (args as? Map<*, *>)?.get("tab") as? String
        return TabView(context, id?.let { Browser.tabs[it] })
    }
}

private class TabView(context: Context, private val tab: Tab?) : PlatformView {
    private val frame = FrameLayout(context)

    init {
        tab?.web?.let { web ->
            (web.parent as? ViewGroup)?.removeView(web)
            frame.addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            tab.wake()
        }
    }

    override fun getView(): View = frame

    override fun dispose() {
        // unless another view has taken the page already, or its tab is closed
        if (tab != null && tab.web.parent === frame && Browser.tabs[tab.id] === tab) tab.rest()
        frame.removeAllViews()
    }
}
