package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class PostSharingTest {
    private val url = "https://catsdogs-example.web.app/p/" + "a".repeat(32)

    @Test fun cardOnlyNeverIssuesLinkAndDoesNotAppendAnAddress() {
        val link = PostShareChoice(false, false).publicLink { error("unexpected share-link request") }
        val caption = cardCaption(cardSummary("🐾 看 https://example.org/cat 和 www.dogs.com。"), link)
        assertEquals("🐾 看 [链接] 和 [链接]。", caption)
        assertTrue(WebAddresses.detect(caption).isEmpty())
    }

    @Test fun copyAlwaysExplicitlyCreatesAPublicURL() {
        for (enabled in listOf(true, false)) {
            var calls = 0
            assertEquals(url, PostShareChoice(true, enabled).publicLink { calls++; url })
            assertEquals(1, calls)
        }
    }

    @Test fun cardWithLinkUsesOnePublicAddressAndDoesNotExposeOtherURLs() {
        val caption = cardCaption(cardSummary("看看 https://example.org/abc"),
            PostShareChoice(false, true).publicLink { url })
        assertEquals("看看 [链接]\n$url", caption)
        assertEquals(listOf(url), WebAddresses.detect(caption).map { it.url })
    }

    @Test fun aFailedRequestCanBeRetriedOrSkippedWithoutReusingAStaleLink() {
        val initial = PostShareChoice(false, true)
        assertThrows(IOException::class.java) { initial.publicLink { throw IOException() } }
        assertNull(initial.copy(attachLink = false).publicLink { error("unexpected request") })
        assertEquals(url, initial.publicLink { url })
    }
}
