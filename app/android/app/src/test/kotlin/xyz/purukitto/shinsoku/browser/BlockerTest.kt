package xyz.purukitto.shinsoku.browser

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

class BlockerTest {
    private lateinit var dir: File

    @Before
    fun setUp() {
        dir = Files.createTempDirectory("filters").toFile()
        Blocker.enabled = true
        Blocker.allowedSites = emptySet()
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    private fun rules(vararg lines: String) {
        File(dir, "list.txt").writeText(lines.joinToString("\n"))
        Blocker.load(dir, listOf("list"), "")
    }

    private val any = Blocker.OTHER or Blocker.XHR or Blocker.SCRIPT

    @Test
    fun hostRulesBlockTheHostAndItsSubdomainsOnly() {
        rules("||ads.example.com^", "! a comment", "[Adblock Plus 2.0]")
        assertTrue(Blocker.blocks("https://ads.example.com/x.js", "news.site", any))
        assertTrue(Blocker.blocks("https://cdn.ads.example.com/x.js", "news.site", any))
        assertFalse(Blocker.blocks("https://example.com/ads.js", "news.site", any))
        assertFalse(Blocker.blocks("https://badads.example.com/x.js", "news.site", any))
        assertEquals(1, Blocker.ruleCount)
    }

    @Test
    fun exceptionsWin() {
        rules("||tracker.net^", "@@||tracker.net/allowed/")
        assertTrue(Blocker.blocks("https://tracker.net/pixel.gif", "a.com", Blocker.IMAGE))
        assertFalse(Blocker.blocks("https://tracker.net/allowed/lib.js", "a.com", any))
    }

    @Test
    fun patternsWithWildcardsAndSeparators() {
        rules("/banner/*/ad_", "&adtype=^", "|https://start.anchored/")
        assertTrue(Blocker.blocks("https://x.com/banner/300/ad_1.png", "x.com", Blocker.IMAGE))
        assertFalse(Blocker.blocks("https://x.com/banner/ad_1.png", "x.com", Blocker.IMAGE))
        assertTrue(Blocker.blocks("https://x.com/p?a=1&adtype=", "x.com", any))
        assertTrue(Blocker.blocks("https://x.com/p?a=1&adtype=&b", "x.com", any))
        assertFalse(Blocker.blocks("https://x.com/p?a=1&adtypes=", "x.com", any))
        assertTrue(Blocker.blocks("https://start.anchored/x", "y.com", any))
        assertFalse(Blocker.blocks("https://y.com/?u=https://start.anchored/", "y.com", any))
    }

    @Test
    fun thirdPartyAndDomainOptions() {
        rules("||widgets.net^\$third-party", "||cdn.org/track\$domain=news.com|~sport.news.com")
        assertTrue(Blocker.blocks("https://widgets.net/w.js", "blog.com", any))
        assertFalse(Blocker.blocks("https://widgets.net/w.js", "www.widgets.net", any))
        assertTrue(Blocker.blocks("https://cdn.org/track.js", "www.news.com", any))
        assertFalse(Blocker.blocks("https://cdn.org/track.js", "sport.news.com", any))
        assertFalse(Blocker.blocks("https://cdn.org/track.js", "other.com", any))
    }

    @Test
    fun typeOptionsNarrowWhatIsBlocked() {
        rules("||media.net^\$image", "||scripts.net^\$~script")
        assertTrue(Blocker.blocks("https://media.net/a.png", "a.com", Blocker.IMAGE))
        assertFalse(Blocker.blocks("https://media.net/a.js", "a.com", Blocker.SCRIPT))
        assertTrue(Blocker.blocks("https://scripts.net/a.png", "a.com", Blocker.IMAGE))
        assertFalse(Blocker.blocks("https://scripts.net/a.js", "a.com", Blocker.SCRIPT))
    }

    @Test
    fun unsupportedOptionsAndScriptletsAreLeftOut() {
        rules("||x.com^\$redirect=noop.js", "||y.com^\$csp=script-src 'none'", "z.com##+js(aopr, ads)", "/regex.*/")
        assertFalse(Blocker.blocks("https://x.com/a", "a.com", any))
        assertFalse(Blocker.blocks("https://y.com/a", "a.com", any))
        assertEquals("", Blocker.hidingCss("https://z.com/", emptyMap()))
    }

    @Test
    fun hostsFilesWork() {
        rules("# hosts", "0.0.0.0 ads.hosts.test", "127.0.0.1 localhost")
        assertTrue(Blocker.blocks("http://ads.hosts.test/x", "a.com", any))
        assertFalse(Blocker.blocks("http://localhost/x", "a.com", any))
    }

    @Test
    fun allowedPagesBlockNothing() {
        rules("||ads.example.com^", "@@||trusted.org^\$document")
        assertTrue(Blocker.pageAllowed("https://www.trusted.org/page"))
        Blocker.allowedSites = setOf("mine.net")
        assertTrue(Blocker.pageAllowed("https://shop.mine.net/"))
        assertFalse(Blocker.pageAllowed("https://other.net/"))
    }

    @Test
    fun elementHidingForASiteAndEverywhere() {
        rules("##.ad-banner", "news.com##.promo", "news.com#@#.ad-banner", "~blog.com##.sponsor")
        val news = Blocker.hidingCss("https://www.news.com/a", emptyMap())
        assertTrue(news.contains(".promo"))
        assertFalse(news.contains(".ad-banner"))
        assertTrue(news.contains(".sponsor"))
        val other = Blocker.hidingCss("https://other.com/", emptyMap())
        assertTrue(other.contains(".ad-banner"))
        assertFalse(other.contains(".promo"))
        assertFalse(Blocker.hidingCss("https://blog.com/", emptyMap()).contains(".sponsor"))
        // hidden by hand: even with blocking off
        Blocker.enabled = false
        val own = Blocker.hidingCss("https://www.news.com/", mapOf("news.com" to listOf("#cookie-bar")))
        assertEquals("#cookie-bar{display:none!important}", own)
    }

    @Test
    fun offBlocksNothing() {
        rules("||ads.example.com^")
        Blocker.enabled = false
        assertFalse(Blocker.blocks("https://ads.example.com/x.js", "a.com", any))
    }

    @Test
    fun hostsAndSites() {
        assertEquals("a.b.com", Blocker.hostOf("https://user:pw@A.B.com:8080/x?y#z"))
        assertEquals("example.co.uk", Blocker.siteOf("www.example.co.uk"))
        assertEquals("example.com", Blocker.siteOf("a.b.example.com"))
        assertTrue(Blocker.isThirdParty("cdn.other.com", "www.site.com"))
        assertFalse(Blocker.isThirdParty("cdn.site.com", "www.site.com"))
    }

    @Test
    fun typesFromTheRequest() {
        assertEquals(Blocker.STYLESHEET, Blocker.typeOf("https://a.com/s.css?v=1", null, false))
        assertEquals(Blocker.IMAGE, Blocker.typeOf("https://a.com/x", "image/webp,*/*", false))
        assertEquals(Blocker.SCRIPT, Blocker.typeOf("https://a.com/app.js", "*/*", false))
        assertEquals(Blocker.SUBDOCUMENT, Blocker.typeOf("https://a.com/frame", "text/html", false))
    }
}
