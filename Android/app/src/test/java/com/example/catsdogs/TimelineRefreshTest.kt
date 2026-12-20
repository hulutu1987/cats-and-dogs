package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class TimelineRefreshTest {
    private val guard = TimelineRefresh()
    private val stamp = "3c".repeat(16)
    private val changed = "5a".repeat(16)
    private val feed = TimelinePage("u", 5, Route("feed"), "topic")
    private val detail = TimelinePage("u", 6, Route("post", "91", "5"), "")
    private val notice = RevisionStatus(13, stamp)

    @Test fun suppressTransientLoaderOnlyOnVerifiedListAndDetailNavigation() {
        assertFalse(guard.movingBetweenPages(detail, feed.route, 12))
        guard.show(detail, stamp)
        assertTrue(guard.movingBetweenPages(detail, feed.route, 12))
        assertFalse(guard.movingBetweenPages(detail, Route("auth"), 12))
        assertFalse(guard.movingBetweenPages(detail.copy(user = "another"), feed.route, 12))
        assertFalse(guard.movingBetweenPages(detail, feed.route, -1))
        guard.start(detail, 13)
        assertFalse(guard.movingBetweenPages(detail, feed.route, 12))
        guard.show(feed, stamp)
        assertTrue(guard.movingBetweenPages(feed, detail.route, 13))
        guard.clear()
        assertFalse(guard.movingBetweenPages(feed, detail.route, 13))
    }

    @Test fun onlySameScreenMayRetainContentForNewerSocialEvents() {
        for (page in listOf(feed, detail, feed.copy(route = Route("mine"), topic = ""))) {
            guard.show(page, stamp)
            assertTrue(guard.canRefresh(page, 12, notice))
            assertFalse(guard.canRefresh(page, 13, notice))
            assertFalse(guard.canRefresh(page, 14, notice))
            assertFalse(guard.canRefresh(page, -1, notice))
            assertFalse(guard.canRefresh(page.copy(user = "other"), 12, notice))
            assertFalse(guard.canRefresh(page.copy(page = 900), 12, notice))
        }
    }

    @Test fun queryChangesDoNotReusePermissions() {
        guard.show(feed, stamp)
        assertFalse(guard.canRefresh(feed.copy(topic = ""), 12, notice))
        assertFalse(guard.canRefresh(feed.copy(route = Route("mine")), 12, notice))
        guard.show(detail, stamp)
        assertFalse(guard.canRefresh(detail.copy(route = Route("post", "92", "5")), 12, notice))
        assertFalse(guard.canRefresh(detail.copy(route = Route("post", "91", "6")), 12, notice))
    }

    @Test fun accessLossAndOldServersInvalidateImmediately() {
        guard.show(detail, stamp)
        for (access in listOf(changed, "", "null")) {
            assertTrue(guard.revoked(detail, access))
            assertFalse(guard.canRefresh(detail, 12, notice.copy(trendAccess = access)))
        }
        for (access in listOf("", "not a stamp", "g".repeat(32))) {
            guard.show(detail, access)
            assertNull(guard.start(detail, 12))
            assertFalse(guard.canRefresh(detail, 12, notice.copy(trendAccess = access)))
        }
    }

    @Test fun laterRenderOrSessionFailureDiscardsInFlightResults() {
        guard.show(feed, stamp)
        val read = guard.start(feed, 13)!!
        assertTrue(guard.reading(feed))
        assertTrue(guard.accepts(read, feed, 12, 13, stamp))
        assertTrue(guard.accepts(read, feed, 12, 14, stamp))
        assertFalse(guard.accepts(read, feed, 12, 12, stamp))
        assertFalse(guard.accepts(read, feed, 15, 13, stamp))
        assertFalse(guard.accepts(read, feed, 12, 13, changed))
        assertFalse(guard.accepts(read, feed, -1, 13, stamp))
        guard.clear()
        assertFalse(guard.reading(feed))
        assertFalse(guard.current(read, feed))
        guard.show(feed, stamp)
        assertFalse(guard.current(read, feed))
    }

    @Test fun sendSupersedesEarlierReadWithoutChangingEditorOwner() {
        guard.show(detail, stamp)
        val beforeSend = guard.start(detail, 13)!!
        val sent = guard.start(detail, 14)!!
        assertFalse(guard.current(beforeSend, detail))
        assertTrue(guard.accepts(sent, detail, 12, 14, stamp))
        guard.show(detail.copy(route = Route("post", "91", "8")), stamp)
        assertFalse(guard.current(sent, detail))
    }

    @Test fun fallbackOnlyForUnavailableRouteNotAuthorizationOrConnectivityFailures() {
        assertTrue(legacyDetailAllowed(HttpFailure(404, "", "unavailable")))
        assertTrue(legacyDetailAllowed(HttpFailure(405, "")))
        assertTrue(legacyDetailAllowed(HttpFailure(501, "")))
        for (code in listOf(400, 401, 403, 404, 410, 429, 500, 503)) {
            assertFalse(legacyDetailAllowed(HttpFailure(code, "", "denied")))
        }
    }

    @Test fun manualRefreshCoalescesAndAcceptsANonChangingSnapshot() {
        for (page in listOf(feed, detail, feed.copy(route = Route("mine"), topic = ""))) {
            guard.show(page, stamp)
            val calls = mutableListOf<TimelineRefresh.Read>()
            repeat(3) { assertTrue(guard.manual(page, 13) { calls.add(it) }) }
            val read = calls.single()
            assertTrue(guard.accepts(read, page, 13, 13, stamp))
            assertFalse(guard.accepts(read, page, 13, 13, changed))
            assertFalse(guard.accepts(read, page, 13, 12, stamp))
            guard.clear()
            assertFalse(guard.current(read, page))
        }
    }

    @Test fun manualRefreshCannotReuseRevokedOrDifferentPagesOrDisplaceASend() {
        fun unexpected(read: TimelineRefresh.Read) = fail("Unexpected read for " + read.page.route.page)
        assertFalse(guard.manual(feed, 12, ::unexpected))
        guard.show(detail, stamp)
        assertFalse(guard.manual(detail, -1, ::unexpected))
        assertFalse(guard.manual(feed, 12, ::unexpected))
        assertFalse(guard.manual(detail.copy(user = "different"), 12, ::unexpected))
        val send = guard.start(detail, 13)!!
        assertTrue(guard.manual(detail, 12, ::unexpected))
        assertTrue(guard.current(send, detail))
        guard.clear()
        assertFalse(guard.manual(detail, 12, ::unexpected))
    }
}
