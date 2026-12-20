package com.example.catsdogs

import java.net.URI
import java.net.URLDecoder
import org.junit.Assert.*
import org.junit.Test

class ShareTargetsTest {
    private val page = "https://catsdogs-example.web.app/p/" + "a12b".repeat(8)
    private val caption = cardSummary("猫 & 狗 + #晴天☀️? 100% / 看 https://example.org/a?q=xyz")
    private val post = PostLink(page, caption)

    @Test fun weChatAndGeneralShareReceiveOneClickableAddress() {
        for (target in listOf(ShareTarget.WECHAT, ShareTarget.MORE, ShareTarget.COPY)) {
            assertEquals(page, post.text(target))
            assertNull(post.composer(target))
        }
        assertEquals("com.tencent.mm", ShareTarget.WECHAT.app)
        assertNull(ShareTarget.MORE.app)
        assertNull(ShareTarget.COPY.app)
    }

    @Test fun socialComposersReceiveOnlyTheTrustedPostURL() {
        assertEquals("com.twitter.android", ShareTarget.X.app)
        assertEquals("com.sina.weibo", ShareTarget.WEIBO.app)
        for (target in listOf(ShareTarget.X, ShareTarget.WEIBO)) {
            assertEquals(listOf(page), WebAddresses.detect(post.text(target)).map { it.url })
            assertTrue(post.text(target).endsWith("\n$page"))
            val url = URI(checkNotNull(post.composer(target)))
            assertEquals("https", url.scheme)
            assertNull(url.rawFragment)
            val x = target == ShareTarget.X
            assertEquals(if (x) "twitter.com" else "service.weibo.com", url.rawAuthority)
            assertEquals(if (x) "/intent/tweet" else "/share/share.php", url.rawPath)
            val params = url.rawQuery.split("&").associate {
                it.substringBefore("=") to URLDecoder.decode(it.substringAfter("="), "UTF-8")
            }
            assertEquals(mapOf("url" to page, (if (x) "text" else "title") to caption), params)
            assertFalse(params.values.any { "example.org" in it })
        }
    }

    @Test fun quotedReaderLinksKeepTheirCompleteTokens() {
        for (text in listOf("「$page」", "（$page）。", "看"+page+"这篇文章", page+"🐱", page+"…")) {
            val match = WebAddresses.detect(text).single()
            assertEquals(text, page, match.url)
            assertEquals(text, page, text.substring(match.start, match.end))
        }
        assertEquals(listOf(page, page), WebAddresses.detect(page + "另一个" + page).map { it.url })
        for (suffix in listOf("abc", "/details", "?text=用户", "#用户"))
            assertEquals(page + suffix, WebAddresses.detect(page + suffix).single().url)
    }

    @Test fun readerRequiresOriginalTrustedDomainClickAndANumericPost() {
        val destination = "catsdogs://post/1234"
        assertEquals("1234", WebAddresses.readerPost(page, destination, true, true))
        assertEquals("1234", WebAddresses.readerPost("$page/?from=timeline#wechat", destination, true, true))
        assertEquals("1234", WebAddresses.readerPost(page.replace(".web.app", ".firebaseapp.com"), destination, true, true))
        assertNull(WebAddresses.readerPost(page, destination, false, true))
        assertNull(WebAddresses.readerPost(page, destination, true, false))
        for (url in listOf(page.replace(".web.app", ".web.app.invalid"), "$page./", "$page/xyz",
            page.replace("https", "http"), page.replace(".web.app", ".web.app:443"),
            page.replace(".web.app", ".web.app@invalid.com"), page.dropLast(1))) {
            assertNull(url, WebAddresses.readerPost(url, destination, true, true))
        }
        for (url in listOf("catsdogs://profile/1234", "$destination?next=", "catsdogs://post/0",
            "catsdogs://post/01", "catsdogs://post/abc", "intent://post/1234", "$destination/other"))
            assertNull(url, WebAddresses.readerPost(page, url, true, true))
    }
}
