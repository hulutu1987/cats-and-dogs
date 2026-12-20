package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class WebAddressesTest {
    @Test fun cjkAndBareLinksStopBeforePunctuationAndRespectUtf16Ranges() {
        val text = "🐱 看（https://example.org/a_(b)?a=1&b=2#cat），再看www.cats.cn！dog.dev/阿狗。"
        val links = WebAddresses.detect(text)
        assertEquals(listOf("https://example.org/a_(b)?a=1&b=2#cat", "https://www.cats.cn", "https://dog.dev/阿狗"),
            links.map { it.url })
        assertEquals(listOf("https://example.org/a_(b)?a=1&b=2#cat", "www.cats.cn", "dog.dev/阿狗"),
            links.map { text.substring(it.start, it.end) })
    }
    @Test fun supportsPunycodeUppercaseAndMixedPunctuation() {
        val text = "看HTTPS://Example.org:1443/one. (https://example.org/two). https://例子.测试/猫"
        assertEquals(listOf("https://example.org:1443/one", "https://example.org/two", "https://xn--fsqu00a.xn--0zwm56d/猫"),
            WebAddresses.detect(text).map { it.url })
        assertEquals("https://x.example", WebAddresses.validated("x.example"))
    }
    @Test fun longDraftsAndAdjacentWordsDoNotBreakRecognition() {
        assertEquals(listOf("https://example.org", "https://cats.app", "https://dog.org"),
            WebAddresses.detect("看https://example.org详情，cats.app. https://dog.org🐶").map { it.url })
        val large = "a.".repeat(15000) + "test 最后 https://dog.org"
        assertEquals("https://dog.org", WebAddresses.detect(large).single().url)
        assertEquals(emptyList<WebAddress>(), WebAddresses.detect("https://127.0x01/dns 127.0x01"))
    }
    @Test fun correctingOnlyOneOccurrenceAlsoPreservesBeforeAndAfterText() {
        val source = "🐾 x.com 和 x.com。"
        val last = WebAddresses.detect(source).last()
        assertEquals("🐾 x.com 和 dog.com。", source.replaceRange(last.start, last.end, "dog.com"))
        val address = "https://example.org/" + "long".repeat(65) + "?cat=dog"
        val link = WebAddresses.detect(address).single()
        assertTrue(link.display.endsWith("…"))
        assertEquals(address, link.url)
    }
    @Test fun unsafeSchemesMailCredentialsAndMalformedHostsStayPlainText() {
        for (value in listOf("a@cats.example", "mailto:a@cats.example", "file:///cats.example", "javascript:cats.example",
            "javascript://cats.example", "https://name@cats.example", "https://cats.example\\@other.org",
            "https://cats.example/%0D%0a", "https://cats.example:0", "https://cats.example:84000",
            "https://cats.example/\u202Etext", "https://cats.example/%zz", "https://10.0.0.1/private",
            "catsdogs://post/21", "https://-bad.example", "https://invalid", "a@a.b.cats.org")) {
            assertNull(value, WebAddresses.validated(value))
            assertEquals(value, emptyList<WebAddress>(), WebAddresses.detect(value))
        }
    }
    @Test fun publicLinksMustHaveExactOriginPathAndNoSecrets() {
        val origin = "https://catsdogs-example.web.app"
        val path = "/p/" + "aaaa1234".repeat(4)
        assertEquals(origin + path, WebAddresses.resolveShare(origin + path, origin, true))
        assertEquals("http://10.0.2.2:8787$path", WebAddresses.resolveShare(path, "http://10.0.2.2:8787", false))
        for (item in listOf(path, "$origin@other.org$path", "$origin.invalid$path", "$origin$path?auth=1",
                "$origin$path#x", "$origin/p/1", "$origin$path/evil", "$origin$path%0a", "$origin$path/",
                "http://catsdogs-example.web.app$path", "$origin:443$path")) {
            assertNull(item, WebAddresses.resolveShare(item, origin, true))
        }
        for (item in listOf("//other.org$path", "/x/../$path", "../$path", "$path?"))
            assertNull(item, WebAddresses.resolveShare(item, origin, false))
    }
    @Test fun browserAllowsMobileHttpsSitesButNeverGuessesRedirectSchemes() {
        assertEquals("https://x.com/i/flow/login?lang=zh",
            WebAddresses.httpsNavigation("HTTPS://X.COM/i/flow/login?lang=zh"))
        assertEquals("https://m.weibo.cn/status/123", WebAddresses.httpsNavigation("https://m.weibo.cn/status/123"))
        for (item in listOf("http://example.org", "example.org", "//example.org", "https://a:b@example.org",
            "intent://example.org", "javascript:alert(1)", "data:text/html,hello", "https://localhost",
            "file:///sdcard/example", "content://example.org", "blob:https://x.com/123"))
            assertNull(item, WebAddresses.httpsNavigation(item))
    }
}
