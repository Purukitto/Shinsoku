package xyz.purukitto.shinsoku.browser

import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicReference

/**
 * Ad and tracker blocking from filter lists in the Adblock Plus format that
 * EasyList and most others use, plus hosts files.
 *
 * Supported: address rules (`||host^`, `|`, `^`, `*`), exceptions (`@@`),
 * the options `third-party`, `first-party`, `domain=`, `match-case` and the
 * resource types, `$document` exceptions, and element hiding (`##`, `#@#`).
 * Rules with anything else (`$redirect`, `$csp`, scriptlets, `#?#`) are left
 * out rather than half applied.
 *
 * Matching runs on WebView's network threads for every request a page makes,
 * so the rules are indexed: by host for the common `||host^`, and by a word
 * that must appear in the address for the rest.
 */
object Blocker {
    /** One compiled list set; swapped whole when lists change. */
    private class Rules {
        val hostBlock = HashMap<String, MutableList<Rule>>()
        val hostAllow = HashMap<String, MutableList<Rule>>()
        val tokenBlock = HashMap<String, MutableList<Rule>>()
        val tokenAllow = HashMap<String, MutableList<Rule>>()
        val anyBlock = ArrayList<Rule>()
        val anyAllow = ArrayList<Rule>()

        /** `@@…$document`: pages where nothing is blocked. */
        val pageAllow = ArrayList<Rule>()

        val genericHide = LinkedHashSet<String>()
        val siteHide = HashMap<String, MutableList<String>>()
        val siteUnhide = HashMap<String, MutableSet<String>>()

        /** `@@…$elemhide` / `$generichide`: pages that skip element hiding. */
        val noHide = ArrayList<Rule>()
        val noGenericHide = ArrayList<Rule>()

        var count = 0
    }

    private class Rule(
        val pattern: String,
        val hostAnchor: Boolean,
        val startAnchor: Boolean,
        val endAnchor: Boolean,
        val matchCase: Boolean,
        /** null = either; true = only third-party; false = only first-party */
        val thirdParty: Boolean?,
        val types: Int,
        val notTypes: Int,
        val domains: Array<String>?,
        val notDomains: Array<String>?,
    )

    const val SCRIPT = 1
    const val IMAGE = 2
    const val STYLESHEET = 4
    const val SUBDOCUMENT = 8
    const val MEDIA = 16
    const val FONT = 32
    const val XHR = 64
    const val OTHER = 128
    private const val ALL_TYPES = 255

    private val TYPE_NAMES = mapOf(
        "script" to SCRIPT, "image" to IMAGE, "stylesheet" to STYLESHEET, "subdocument" to SUBDOCUMENT,
        "media" to MEDIA, "font" to FONT, "xmlhttprequest" to XHR, "xhr" to XHR, "other" to OTHER,
        "object" to OTHER, "ping" to OTHER, "websocket" to OTHER, "webrtc" to OTHER,
    )

    private val rules = AtomicReference(Rules())

    @Volatile
    var enabled = false

    /** Hosts the user said not to block on. */
    @Volatile
    var allowedSites: Set<String> = emptySet()

    val ruleCount get() = rules.get().count

    // ── lists ────────────────────────────────────────────────────────────────

    /**
     * Fetches each list that is missing or older than [maxAgeMs] into [dir],
     * then compiles every list there with [userRules]. Returns, per list id,
     * when it was fetched and any error.
     */
    fun update(dir: File, lists: List<Pair<String, String>>, userRules: String, maxAgeMs: Long): Map<String, Any?> {
        dir.mkdirs()
        val status = HashMap<String, Any?>()
        for ((id, url) in lists) {
            val file = File(dir, "$id.txt")
            var error: String? = null
            if (!file.exists() || System.currentTimeMillis() - file.lastModified() > maxAgeMs) {
                try {
                    fetch(url, file)
                } catch (e: Exception) {
                    error = e.message ?: e.toString()
                }
            }
            status[id] = mapOf("fetched" to if (file.exists()) file.lastModified() else 0L, "error" to error)
        }
        compile(lists.map { File(dir, "${it.first}.txt") }.filter { it.exists() }, userRules)
        status["rules"] = ruleCount
        return status
    }

    /** Compiles lists already fetched, as at start, without going online. */
    fun load(dir: File, ids: List<String>, userRules: String) {
        compile(ids.map { File(dir, "$it.txt") }.filter { it.exists() }, userRules)
    }

    private fun fetch(url: String, to: File) {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.setRequestProperty("User-Agent", "Shinsoku")
        try {
            if (conn.responseCode !in 200..299) error("The list's server answered ${conn.responseCode}")
            val tmp = File(to.path + ".part")
            conn.inputStream.use { input -> tmp.outputStream().use { input.copyTo(it) } }
            if (tmp.length() < 64) {
                tmp.delete()
                error("The list came back empty")
            }
            tmp.renameTo(to)
        } finally {
            conn.disconnect()
        }
    }

    private fun compile(files: List<File>, userRules: String) {
        val next = Rules()
        for (f in files) {
            f.forEachLine { add(next, it) }
        }
        userRules.lineSequence().forEach { add(next, it) }
        rules.set(next)
    }

    private fun add(r: Rules, raw: String) {
        val line = raw.trim()
        if (line.isEmpty() || line[0] == '!' || line[0] == '[') return
        // hosts file: "0.0.0.0 ads.example.com"
        if (line[0].isDigit() && (line.startsWith("0.0.0.0 ") || line.startsWith("127.0.0.1 "))) {
            val host = line.substringAfter(' ').trim().substringBefore(' ').substringBefore('#').lowercase()
            if (host.isNotEmpty() && host != "localhost" && host != "0.0.0.0") {
                r.hostBlock.getOrPut(host) { ArrayList(1) }.add(plainHost)
                r.count++
            }
            return
        }
        val hide = line.indexOf("##")
        val unhide = line.indexOf("#@#")
        if (hide >= 0 || unhide >= 0) {
            addCosmetic(r, line, hide, unhide)
            return
        }
        if (line.contains("#?#") || line.contains("#$#") || line.contains("#%#")) return
        addNetwork(r, line)
    }

    /** Stands for `||host^` with no options: the host is the whole rule. */
    private val plainHost = Rule("", true, false, false, false, null, ALL_TYPES, 0, null, null)

    private fun addCosmetic(r: Rules, line: String, hide: Int, unhide: Int) {
        val isUnhide = unhide >= 0 && (hide < 0 || unhide < hide)
        val at = if (isUnhide) unhide else hide
        val selector = line.substring(at + if (isUnhide) 3 else 2).trim()
        // procedural and scriptlet rules need a script engine of their own
        if (selector.isEmpty() || selector.startsWith("+js") || selector.contains(":-abp-") ||
            selector.contains(":has-text") || selector.contains(":xpath") || selector.contains(":style(") ||
            selector.contains(":remove(") || selector.contains(":matches-") || selector.contains(":upward(")
        ) {
            return
        }
        val domains = line.substring(0, at).split(',').map { it.trim().lowercase() }.filter { it.isNotEmpty() }
        val positive = domains.filter { !it.startsWith('~') }
        if (isUnhide) {
            for (d in if (positive.isEmpty()) listOf("*") else positive) {
                r.siteUnhide.getOrPut(d) { HashSet() }.add(selector)
            }
        } else if (positive.isEmpty()) {
            // "~site##x": everywhere but those sites
            r.genericHide.add(selector)
            for (d in domains) r.siteUnhide.getOrPut(d.removePrefix("~")) { HashSet() }.add(selector)
        } else {
            for (d in positive) r.siteHide.getOrPut(d) { ArrayList(2) }.add(selector)
        }
        r.count++
    }

    private fun addNetwork(r: Rules, line0: String) {
        var line = line0
        val allow = line.startsWith("@@")
        if (allow) line = line.substring(2)
        var pattern = line
        var types = ALL_TYPES
        var notTypes = 0
        var typed = false
        var thirdParty: Boolean? = null
        var matchCase = false
        var domains: Array<String>? = null
        var notDomains: Array<String>? = null
        var document = false
        var elemHide = false
        var genericHide = false

        val dollar = line.lastIndexOf('$')
        if (dollar >= 0 && dollar < line.length - 1 && !line.substring(dollar + 1).contains('/')) {
            pattern = line.substring(0, dollar)
            for (opt0 in line.substring(dollar + 1).split(',')) {
                val opt = opt0.trim().lowercase()
                val neg = opt.startsWith('~')
                val name = opt.removePrefix("~")
                when {
                    name == "third-party" || name == "3p" -> thirdParty = !neg
                    name == "first-party" || name == "1p" -> thirdParty = neg
                    name == "match-case" -> matchCase = true
                    name == "important" -> {}
                    name.startsWith("domain=") -> {
                        val ds = name.removePrefix("domain=").split('|')
                        domains = ds.filter { !it.startsWith('~') }.toTypedArray().takeIf { it.isNotEmpty() }
                        notDomains = ds.filter { it.startsWith('~') }.map { it.substring(1) }.toTypedArray()
                            .takeIf { it.isNotEmpty() }
                    }
                    name == "document" || name == "doc" -> if (allow) document = true else return
                    name == "elemhide" || name == "ehide" -> if (allow) elemHide = true else return
                    name == "generichide" || name == "ghide" -> if (allow) genericHide = true else return
                    TYPE_NAMES.containsKey(name) -> {
                        val bit = TYPE_NAMES.getValue(name)
                        if (neg) {
                            notTypes = notTypes or bit
                        } else {
                            if (!typed) types = 0
                            typed = true
                            types = types or bit
                        }
                    }
                    // popup, csp, redirect, removeparam and the like: not supported
                    else -> return
                }
            }
        }
        // regular expressions are rare and slow; left out
        if (pattern.length > 1 && pattern.startsWith('/') && pattern.endsWith('/')) return
        if (pattern == "*") pattern = ""
        val hostAnchor = pattern.startsWith("||")
        if (hostAnchor) pattern = pattern.substring(2)
        val startAnchor = !hostAnchor && pattern.startsWith('|')
        if (startAnchor) pattern = pattern.substring(1)
        val endAnchor = pattern.endsWith('|')
        if (endAnchor) pattern = pattern.dropLast(1)
        if (!matchCase) pattern = pattern.lowercase()
        // "|http" and the like would block whole schemes; too broad to be useful here
        if (pattern.isEmpty() && domains == null && !document && !elemHide && !genericHide) return

        val rule = Rule(pattern, hostAnchor, startAnchor, endAnchor, matchCase, thirdParty, types, notTypes, domains, notDomains)
        r.count++
        when {
            document -> { r.pageAllow.add(rule); return }
            elemHide -> { r.noHide.add(rule); return }
            genericHide -> { r.noGenericHide.add(rule); return }
        }
        // "||host^" or "||host": indexed by the host
        if (hostAnchor && HOST_ONLY.matches(pattern)) {
            val host = pattern.trimEnd('^')
            val plain = !endAnchor && thirdParty == null && types == ALL_TYPES && notTypes == 0 && domains == null &&
                notDomains == null && !allow
            (if (allow) r.hostAllow else r.hostBlock).getOrPut(host) { ArrayList(1) }
                .add(if (plain) plainHost else rule)
            return
        }
        val token = bestToken(pattern, hostAnchor, startAnchor, endAnchor)
        if (token == null) {
            (if (allow) r.anyAllow else r.anyBlock).add(rule)
        } else {
            (if (allow) r.tokenAllow else r.tokenBlock).getOrPut(token) { ArrayList(1) }.add(rule)
        }
    }

    private val HOST_ONLY = Regex("^[a-z0-9.-]+\\^?$")
    private val TOKEN_CHAR = { c: Char -> c in 'a'..'z' || c in '0'..'9' || c == '%' || c in 'A'..'Z' }

    /**
     * The longest word of [p] that a matching address must contain whole,
     * bounded on both sides by something other than a word character or `*`.
     */
    private fun bestToken(p: String, hostAnchor: Boolean, startAnchor: Boolean, endAnchor: Boolean): String? {
        var best: String? = null
        var i = 0
        while (i < p.length) {
            if (!TOKEN_CHAR(p[i])) { i++; continue }
            val start = i
            while (i < p.length && TOKEN_CHAR(p[i])) i++
            val before = if (start == 0) (if (hostAnchor || startAnchor) ' ' else '*') else p[start - 1]
            val after = if (i == p.length) (if (endAnchor) ' ' else '*') else p[i]
            val word = p.substring(start, i).lowercase()
            if (before != '*' && after != '*' && word.length >= 3 && (best == null || word.length > best.length)) {
                best = word
            }
        }
        return best
    }

    // ── matching ─────────────────────────────────────────────────────────────

    /** Whether nothing is blocked on [pageUrl], by the user or by the lists. */
    fun pageAllowed(pageUrl: String): Boolean {
        val host = hostOf(pageUrl)
        if (allowedSites.any { host == it || host.endsWith(".$it") }) return true
        val r = rules.get()
        return r.pageAllow.any { matches(it, pageUrl, pageUrl.lowercase(), host, host, OTHER) }
    }

    /** Whether a request for [url] of [type], made by a page on [pageHost], is blocked. */
    fun blocks(url: String, pageHost: String, type: Int): Boolean {
        if (!enabled) return false
        val r = rules.get()
        val lower = url.lowercase()
        val host = hostOf(lower)
        if (host.isEmpty()) return false
        var blocked = false
        // block rules first; exceptions only matter once something matched
        forSuffixes(host) { s -> r.hostBlock[s]?.let { if (it.any { rule -> matches(rule, url, lower, host, pageHost, type) }) blocked = true } }
        if (!blocked) blocked = byTokens(r.tokenBlock, url, lower, host, pageHost, type) ||
            r.anyBlock.any { matches(it, url, lower, host, pageHost, type) }
        if (!blocked) return false
        var allowed = false
        forSuffixes(host) { s -> r.hostAllow[s]?.let { if (it.any { rule -> matches(rule, url, lower, host, pageHost, type) }) allowed = true } }
        if (!allowed) allowed = byTokens(r.tokenAllow, url, lower, host, pageHost, type) ||
            r.anyAllow.any { matches(it, url, lower, host, pageHost, type) }
        return !allowed
    }

    private fun byTokens(
        index: Map<String, List<Rule>>,
        url: String,
        lower: String,
        host: String,
        pageHost: String,
        type: Int,
    ): Boolean {
        var i = 0
        while (i < lower.length) {
            if (!TOKEN_CHAR(lower[i])) { i++; continue }
            val start = i
            while (i < lower.length && TOKEN_CHAR(lower[i])) i++
            if (i - start < 3) continue
            val list = index[lower.substring(start, i)] ?: continue
            if (list.any { matches(it, url, lower, host, pageHost, type) }) return true
        }
        return false
    }

    private inline fun forSuffixes(host: String, f: (String) -> Unit) {
        var h = host
        while (true) {
            f(h)
            val dot = h.indexOf('.')
            if (dot < 0) return
            h = h.substring(dot + 1)
        }
    }

    private fun matches(rule: Rule, url: String, lower: String, host: String, pageHost: String, type: Int): Boolean {
        if (rule.types and type == 0 || rule.notTypes and type != 0) return false
        rule.thirdParty?.let { if (it != isThirdParty(host, pageHost)) return false }
        rule.domains?.let { ds -> if (ds.none { onDomain(pageHost, it) }) return false }
        rule.notDomains?.let { ds -> if (ds.any { onDomain(pageHost, it) }) return false }
        if (rule === plainHost) return true
        val text = if (rule.matchCase) url else lower
        val p = rule.pattern
        if (rule.hostAnchor) {
            // at the start of the host or of one of its labels
            val hostStart = text.indexOf("://").let { if (it < 0) 0 else it + 3 }
            var i = hostStart
            while (i <= hostStart + host.length) {
                if ((i == hostStart || text[i - 1] == '.') && glob(p, 0, text, i, rule.endAnchor)) return true
                i++
            }
            return false
        }
        if (rule.startAnchor) return glob(p, 0, text, 0, rule.endAnchor)
        for (i in 0..text.length) if (glob(p, 0, text, i, rule.endAnchor)) return true
        return false
    }

    /** Whether [p] from [pi] matches [s] from [si]: `*` any run, `^` a separator or the end. */
    private fun glob(p: String, pi0: Int, s: String, si0: Int, end: Boolean): Boolean {
        var pi = pi0
        var si = si0
        while (pi < p.length) {
            when (val c = p[pi]) {
                '*' -> {
                    while (pi < p.length && p[pi] == '*') pi++
                    if (pi == p.length) return true
                    for (k in si..s.length) if (glob(p, pi, s, k, end)) return true
                    return false
                }
                '^' -> {
                    if (si == s.length) { pi++; continue }
                    if (!isSeparator(s[si])) return false
                    pi++; si++
                }
                else -> {
                    if (si >= s.length || s[si] != c) return false
                    pi++; si++
                }
            }
        }
        return !end || si == s.length
    }

    private fun isSeparator(c: Char) = !(c.isLetterOrDigit() || c == '_' || c == '-' || c == '.' || c == '%')

    private fun onDomain(host: String, d: String) = host == d || host.endsWith(".$d")

    fun isThirdParty(host: String, pageHost: String) = siteOf(host) != siteOf(pageHost)

    /** The registrable part of [host], near enough: `example.co.uk`, `example.com`. */
    fun siteOf(host: String): String {
        val parts = host.split('.')
        if (parts.size <= 2) return host
        val second = parts[parts.size - 2]
        val short = parts.last().length == 2 && second.length <= 3 && second in SECOND_LEVEL
        return parts.takeLast(if (short) 3 else 2).joinToString(".")
    }

    private val SECOND_LEVEL = setOf("co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic")

    fun hostOf(url: String): String {
        val start = url.indexOf("://")
        if (start < 0) return ""
        var end = start + 3
        while (end < url.length && url[end] != '/' && url[end] != '?' && url[end] != '#') end++
        // no user:password@, no :port
        val auth = url.substring(start + 3, end).substringAfterLast('@')
        val host = if (auth.startsWith('[')) auth.substringBefore(']') + "]" else auth.substringBefore(':')
        return host.lowercase()
    }

    private fun pathOf(url: String): String {
        val start = url.indexOf("://")
        val from = url.indexOf('/', if (start < 0) 0 else start + 3)
        if (from < 0) return ""
        return url.substring(from).substringBefore('?').substringBefore('#')
    }

    // ── element hiding ───────────────────────────────────────────────────────

    /**
     * The style sheet that hides elements on a page on [host]: the lists'
     * (when blocking is on and the page isn't allowed) and [own] rules
     * (`host##selector`, from hiding elements by hand), always.
     */
    fun hidingCss(pageUrl: String, own: Map<String, List<String>>): String {
        val host = hostOf(pageUrl)
        val selectors = LinkedHashSet<String>()
        forSuffixes(host) { s -> own[s]?.let { selectors.addAll(it) } }
        if (enabled && !pageAllowed(pageUrl)) {
            val r = rules.get()
            val lower = pageUrl.lowercase()
            val skip = r.noHide.any { matches(it, pageUrl, lower, host, host, OTHER) }
            if (!skip) {
                val unhide = HashSet<String>()
                r.siteUnhide["*"]?.let { unhide.addAll(it) }
                forSuffixes(host) { s ->
                    r.siteHide[s]?.let { selectors.addAll(it) }
                    r.siteUnhide[s]?.let { unhide.addAll(it) }
                }
                if (r.noGenericHide.none { matches(it, pageUrl, lower, host, host, OTHER) }) {
                    selectors.addAll(r.genericHide)
                }
                selectors.removeAll(unhide)
            }
        }
        if (selectors.isEmpty()) return ""
        // one bad selector voids its whole group, so the groups are small
        return selectors.chunked(24).joinToString("\n") { it.joinToString(",") + "{display:none!important}" }
    }

    /** The kind of thing [url] is, from what the request asks for and its name. */
    fun typeOf(url: String, accept: String?, mainFrame: Boolean): Int {
        if (mainFrame) return OTHER
        val path = pathOf(url).lowercase()
        val a = accept ?: ""
        return when {
            a.startsWith("text/css") || path.endsWith(".css") -> STYLESHEET
            a.startsWith("image/") || IMAGE_EXT.any { path.endsWith(it) } -> IMAGE
            path.endsWith(".js") || path.endsWith(".mjs") -> SCRIPT
            a.startsWith("text/html") -> SUBDOCUMENT
            FONT_EXT.any { path.endsWith(it) } -> FONT
            MEDIA_EXT.any { path.endsWith(it) } -> MEDIA
            else -> OTHER or XHR or SCRIPT
        }
    }

    private val IMAGE_EXT = listOf(".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".ico", ".avif", ".bmp")
    private val FONT_EXT = listOf(".woff", ".woff2", ".ttf", ".otf", ".eot")
    private val MEDIA_EXT = listOf(".mp4", ".webm", ".m3u8", ".mp3", ".m4a", ".ts", ".ogg", ".mpd")
}
