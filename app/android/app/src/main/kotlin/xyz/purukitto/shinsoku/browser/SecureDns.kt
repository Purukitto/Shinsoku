package xyz.purukitto.shinsoku.browser

import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import okhttp3.Dns
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.UnknownHostException
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.random.Random

/**
 * The browser's own DNS: names looked up over HTTPS (DoH) or TLS (DoT) with
 * a server the user picks, so the network in between can't read or change
 * them.
 *
 * WebView has no setting for its DNS, so while this is on the browser loads
 * pages and their files itself ([fetch]) and hands WebView the answers. Form
 * posts and other requests that send a body still go through WebView, and
 * the system's DNS: WebView doesn't hand their bodies over.
 */
object SecureDns {
    @Volatile
    var mode = "off" // off, doh, dot
        private set

    @Volatile
    var server = ""
        private set

    private val cache = ConcurrentHashMap<String, Pair<List<InetAddress>, Long>>()

    /** Talks to the DoH server itself, found with the system's DNS. */
    private val bootstrap = OkHttpClient.Builder()
        .connectTimeout(8, TimeUnit.SECONDS)
        .readTimeout(8, TimeUnit.SECONDS)
        .build()

    private val dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> = this@SecureDns.lookup(hostname)
    }

    /** Loads a page: a redirect is the page's to follow, so the address bar follows. */
    private val pages: OkHttpClient by lazy {
        bootstrap.newBuilder()
            .dns(dns)
            .followRedirects(false)
            .followSslRedirects(false)
            .readTimeout(30, TimeUnit.SECONDS)
            .addNetworkInterceptor(::keepCookies)
            .build()
    }

    /** Loads a page's files, following redirects. */
    private val files: OkHttpClient by lazy {
        pages.newBuilder().followRedirects(true).followSslRedirects(true).build()
    }

    val on get() = mode != "off" && server.isNotEmpty()

    fun set(mode: String, server: String) {
        if (mode == this.mode && server == this.server) return
        this.mode = mode
        this.server = server.trim()
        cache.clear()
    }

    // ── lookups ──────────────────────────────────────────────────────────────

    fun lookup(host: String): List<InetAddress> {
        // an address already, or this phone's own name
        if (host.isEmpty() || host == "localhost" || host[0].isDigit() && host.all { it.isDigit() || it == '.' } || ':' in host) {
            return InetAddress.getAllByName(host).toList()
        }
        cache[host]?.let { (addrs, until) -> if (System.currentTimeMillis() < until) return addrs }
        val v4 = runCatching { query(host, TYPE_A) }.getOrNull()
        val v6 = runCatching { query(host, TYPE_AAAA) }.getOrNull()
        val addrs = (v4?.first ?: emptyList()) + (v6?.first ?: emptyList())
        if (addrs.isEmpty()) throw UnknownHostException("$host: not found with ${label()}")
        val ttl = listOfNotNull(v4?.second, v6?.second).minOrNull()?.coerceIn(30, 3600) ?: 300
        cache[host] = addrs to System.currentTimeMillis() + ttl * 1000L
        return addrs
    }

    /** Checks the server answers, for Settings: null when it does, else why not. */
    fun test(mode: String, server: String): String? {
        val (m, s) = this.mode to this.server
        return try {
            this.mode = mode
            this.server = server.trim()
            query("example.com", TYPE_A)
            null
        } catch (e: Exception) {
            e.message ?: e.toString()
        } finally {
            this.mode = m
            this.server = s
        }
    }

    private fun label() = if (mode == "dot") "DNS over TLS" else "DNS over HTTPS"

    private fun query(host: String, type: Int): Pair<List<InetAddress>, Int> {
        val id = Random.nextInt(0, 0xffff)
        val ask = encode(host, type, id)
        val answer = if (mode == "dot") overTls(ask) else overHttps(ask)
        return decode(answer, type)
    }

    private fun overHttps(ask: ByteArray): ByteArray {
        val req = Request.Builder()
            .url(server)
            .header("Accept", "application/dns-message")
            .post(ask.toRequestBody("application/dns-message".toMediaType()))
            .build()
        bootstrap.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) error("The DNS server answered ${resp.code}")
            return resp.body?.bytes() ?: error("The DNS server sent nothing")
        }
    }

    private fun overTls(ask: ByteArray): ByteArray {
        val host = server.substringBefore(':')
        val port = server.substringAfter(':', "853").toIntOrNull() ?: 853
        val socket = SSLSocketFactory.getDefault().createSocket() as SSLSocket
        socket.use { s ->
            s.connect(InetSocketAddress(host, port), 8000)
            s.soTimeout = 8000
            s.startHandshake()
            if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, s.session)) {
                error("The DNS server's certificate isn't for $host")
            }
            val out = DataOutputStream(s.outputStream)
            out.writeShort(ask.size)
            out.write(ask)
            out.flush()
            val input = DataInputStream(s.inputStream)
            val len = input.readUnsignedShort()
            return ByteArray(len).also { input.readFully(it) }
        }
    }

    private const val TYPE_A = 1
    private const val TYPE_AAAA = 28

    private fun encode(host: String, type: Int, id: Int): ByteArray {
        val buf = ByteBuffer.allocate(18 + host.length + 2)
        buf.putShort(id.toShort())
        buf.putShort(0x0100) // recursion desired
        buf.putShort(1).putShort(0).putShort(0).putShort(0)
        for (label in host.trimEnd('.').split('.')) {
            val bytes = label.toByteArray(Charsets.US_ASCII)
            buf.put(bytes.size.toByte()).put(bytes)
        }
        buf.put(0).putShort(type.toShort()).putShort(1)
        return buf.array().copyOf(buf.position())
    }

    /** The addresses of [type] in a DNS answer, and the shortest time to keep them. */
    private fun decode(msg: ByteArray, type: Int): Pair<List<InetAddress>, Int> {
        val b = ByteBuffer.wrap(msg)
        b.position(2)
        val flags = b.short.toInt() and 0xffff
        val rcode = flags and 0x0f
        if (rcode == 3) return emptyList<InetAddress>() to 300 // no such name
        if (rcode != 0) error("The DNS server failed (code $rcode)")
        val questions = b.short.toInt() and 0xffff
        val answers = b.short.toInt() and 0xffff
        b.position(12)
        repeat(questions) {
            skipName(b)
            b.position(b.position() + 4)
        }
        val out = ArrayList<InetAddress>()
        var ttl = Int.MAX_VALUE
        repeat(answers) {
            skipName(b)
            val t = b.short.toInt() and 0xffff
            b.short // class
            val life = b.int
            val len = b.short.toInt() and 0xffff
            if (t == type && (len == 4 || len == 16)) {
                val raw = ByteArray(len).also { b.get(it) }
                out.add(InetAddress.getByAddress(raw))
                ttl = minOf(ttl, life)
            } else {
                b.position(b.position() + len)
            }
        }
        return out to if (ttl == Int.MAX_VALUE) 300 else ttl
    }

    private fun skipName(b: ByteBuffer) {
        while (true) {
            val len = b.get().toInt() and 0xff
            when {
                len == 0 -> return
                len and 0xc0 == 0xc0 -> { b.get(); return }
                else -> b.position(b.position() + len)
            }
        }
    }

    // ── loading ──────────────────────────────────────────────────────────────

    /** Set-Cookie from every hop, redirects included, into the page's cookies. */
    private fun keepCookies(chain: okhttp3.Interceptor.Chain): okhttp3.Response {
        val resp = chain.proceed(chain.request())
        val jar = chain.request().tag(CookieManager::class.java)
        if (jar != null) {
            val url = chain.request().url.toString()
            for (c in resp.headers("Set-Cookie")) jar.setCookie(url, c)
        }
        return resp
    }

    /**
     * Loads [req] with this DNS for WebView, or null to leave it to WebView
     * (a request with a body, or anything but http and https). [auth] is what
     * the user typed into the site's login box, and [failed] hears of a page
     * that couldn't be loaded.
     */
    fun fetch(
        req: WebResourceRequest,
        cookies: CookieManager,
        auth: String? = null,
        failed: () -> Unit = {},
    ): WebResourceResponse? {
        if (!on || req.method != "GET") return null
        val url = req.url.toString()
        if (!url.startsWith("http://") && !url.startsWith("https://")) return null
        val main = req.isForMainFrame
        val b = Request.Builder().url(url).tag(CookieManager::class.java, cookies)
        for ((k, v) in req.requestHeaders) {
            // WebView can't take a 304, and OkHttp unpacks what it asked to be packed
            if (k.equals("Accept-Encoding", true) || k.equals("If-None-Match", true) ||
                k.equals("If-Modified-Since", true) || k.equals("Cookie", true)
            ) {
                continue
            }
            b.header(k, v)
        }
        cookies.getCookie(url)?.let { b.header("Cookie", it) }
        auth?.let { b.header("Authorization", it) }
        return try {
            val resp = (if (main) pages else files).newCall(b.build()).execute()
            if (main && resp.isRedirect) {
                val to = resp.header("Location")?.let { resp.request.url.resolve(it)?.toString() }
                resp.close()
                return html(200, "OK", redirectPage(to ?: url))
            }
            // only WebView can put up a login box, so it asks the site itself
            if (main && resp.code == 401) {
                resp.close()
                return null
            }
            val body = resp.body ?: return null
            val type = body.contentType()
            val mime = type?.let { "${it.type}/${it.subtype}" } ?: "application/octet-stream"
            val headers = HashMap<String, String>()
            for (name in resp.headers.names()) {
                if (name.lowercase() in DROPPED) continue
                headers[name] = resp.headers(name).joinToString(", ")
            }
            var code = resp.code
            if (code in 300..399) code = 200 // a 3xx WebView won't take; the body is what's left
            WebResourceResponse(mime, type?.charset()?.name(), code, resp.message.ifEmpty { "OK" }, headers, body.byteStream())
        } catch (e: Exception) {
            if (main) {
                failed()
                html(502, "Bad Gateway", errorPage(url, e.message ?: e.toString()))
            } else {
                WebResourceResponse("text/plain", "utf-8", 502, "Bad Gateway", emptyMap(), ByteArrayInputStream(ByteArray(0)))
            }
        }
    }

    /** A picture at [url] as the page [page] would fetch it; null when it isn't there or is very large. */
    fun bytes(url: String, cookies: CookieManager, agent: String?, page: String?): ByteArray? {
        val b = Request.Builder().url(url).tag(CookieManager::class.java, cookies)
        agent?.let { b.header("User-Agent", it) }
        page?.let { b.header("Referer", it) }
        cookies.getCookie(url)?.let { b.header("Cookie", it) }
        (if (on) files else bootstrap).newCall(b.build()).execute().use { resp ->
            val body = resp.body
            if (!resp.isSuccessful || body == null || body.contentLength() > MAX_PICTURE) return null
            // no length given: stop reading once it is too large
            val source = body.source()
            if (source.request(MAX_PICTURE + 1)) return null
            return source.readByteArray()
        }
    }

    private const val MAX_PICTURE = 15L * 1024 * 1024

    private val DROPPED = setOf("content-encoding", "content-length", "transfer-encoding", "set-cookie", "connection")

    private fun html(code: Int, reason: String, body: String) =
        WebResourceResponse("text/html", "utf-8", code, reason, mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(body.toByteArray()))

    private fun redirectPage(to: String): String {
        val js = PageScripts.js(to)
        return "<!doctype html><meta name=viewport content='width=device-width'><script>location.replace($js)</script>"
    }

    private fun errorPage(url: String, why: String): String {
        val safe = { s: String -> s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;") }
        return """<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
<title>Can’t reach this page</title>
<body style="font:15px/1.5 sans-serif;margin:32px 20px;color:#9D99A6;background:#141317">
<h2 style="color:#F3F1F7;font-weight:500">Can’t reach this page</h2>
<p>${safe(url)}</p><p>${safe(why)}</p>
<p>Shinsoku looks up sites with ${label()}. Check the server in Browser settings, or turn it off.</p></body>"""
    }
}
