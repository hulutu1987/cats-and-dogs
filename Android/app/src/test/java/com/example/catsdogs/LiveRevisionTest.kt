package com.example.catsdogs

import java.io.InterruptedIOException
import java.net.HttpURLConnection
import java.net.URL
import org.junit.Assert.*
import org.junit.Test

class LiveRevisionTest {
    @Test fun waitsUseTheDisplayedRevisionIncludingZero() {
        val policy = RevisionPolicy()
        assertEquals("/revision?since=0&wait=8", policy.path(0L, 0))
        assertEquals("/revision?since=9223372036854775807&wait=8", policy.path(Long.MAX_VALUE, 1))
        assertThrows(IllegalArgumentException::class.java) { policy.path(-1L, 2) }
    }

    @Test fun newRevisionAndNormalHeartbeatRearmImmediately() {
        val policy = RevisionPolicy()
        assertEquals(0L, policy.afterSuccess(elapsed = 1, changed = true))
        assertEquals(0L, policy.afterSuccess(elapsed = 8_001, changed = false))
    }

    @Test fun oldServersIgnoringTheQueryDoNotSpin() {
        val policy = RevisionPolicy()
        assertEquals(450L, policy.afterSuccess(elapsed = 0, changed = false))
        assertEquals(395L, policy.afterSuccess(elapsed = 55, changed = false))
        assertEquals(0L, policy.afterSuccess(elapsed = 451, changed = false))
    }

    @Test fun overloadSwitchesToBoundedPollingAndReprobes() {
        for (code in listOf(429, 503)) {
            val policy = RevisionPolicy()
            assertTrue(policy.fallback(123L, code))
            assertEquals("/revision", policy.path(1L, 8122))
            assertEquals("/revision?since=2&wait=8", policy.path(2L, 8123))
        }
    }

    @Test fun legacyServersUsePlainRevisionsUntilReprobe() {
        for (code in listOf(400, 404, 405, 422, 501)) {
            val policy = RevisionPolicy()
            assertTrue(policy.fallback(100L, code))
            assertEquals("/revision", policy.path(9L, 60_099L))
            assertEquals("/revision?since=9&wait=8", policy.path(9L, 60_100L))
        }
    }

    @Test fun sessionAndPermissionErrorsAreNeverSuppressedByFallback() {
        val policy = RevisionPolicy()
        for (code in listOf(401, 403, 500)) assertFalse(policy.fallback(100L, code))
        assertEquals("/revision?since=6&wait=8", policy.path(6, 101))
    }

    @Test fun offlineRetriesAreBoundedAndResetOnRecovery() {
        val policy = RevisionPolicy()
        assertEquals(listOf(500L, 1000L, 2000L, 4000L, 8000L, 8000L), List(6) { policy.afterFailure() })
        policy.afterSuccess(8001, false)
        assertEquals(500L, policy.afterFailure())
    }

    @Test fun onlyTheDisplayedPageCanReuseItsWait() {
        assertThrows(IllegalArgumentException::class.java) { RevisionCall("", 2, 10) }
        assertThrows(IllegalArgumentException::class.java) { RevisionCall("session", 2, -1) }
        val call = RevisionCall("session", 2, 10)
        assertTrue(call.accepts("session", 2, 10))
        assertFalse(call.accepts("", 2, 10))
        assertFalse(call.accepts("other", 2, 10))
        assertFalse(call.accepts("session", 3, 10))
        assertFalse(call.accepts("session", 2, 11))
    }

    private class StubHttp : HttpURLConnection(URL("http://localhost")) {
        var disconnects = 0
        override fun connect() = error("No connection allowed in this test")
        override fun disconnect() { disconnects++ }
        override fun usingProxy() = false
    }

    @Test fun stopInvalidatesCursorBeforeSchedulingOneDisconnect() {
        val call = RevisionCall("session", 2, 10)
        val http = StubHttp()
        val queued = mutableListOf<() -> Unit>()
        call.attach(http)
        repeat(2) { call.cancel { action -> queued.add(action) } }
        assertFalse(call.accepts("session", 2, 10))
        assertEquals(0, http.disconnects)
        call.detach()
        queued.single().invoke()
        assertEquals(1, http.disconnects)
    }

    @Test fun cancelledQueuedRequestCannotOpenTheConnection() {
        val call = RevisionCall("session", 2, 10)
        call.cancel { fail("No connection should be active") }
        assertThrows(InterruptedIOException::class.java) { call.attach(StubHttp()) }
    }

    @Test fun completedRequestDoesNotCancelAnotherConnection() {
        val call = RevisionCall("session", 2, 10)
        call.attach(StubHttp())
        call.detach()
        call.cancel { fail("A complete response has no live connection") }
        assertFalse(call.accepts("session", 2, 10))
    }
}
