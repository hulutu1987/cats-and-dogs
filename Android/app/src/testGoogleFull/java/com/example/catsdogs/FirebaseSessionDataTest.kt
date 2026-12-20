package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class FirebaseSessionDataTest {
    @Test fun serverDateAdvancesWithElapsedTimeAndIgnoresTheDeviceClock() {
        val clock = FirebaseClock()
        val boundary = 1_800_000_000_000L
        assertNull(clock.at(500))
        assertTrue(clock.anchor(boundary - 622, 500))
        assertEquals(boundary - 1, clock.at(1499))
        assertEquals(boundary, clock.at(1500))
        assertEquals(boundary + 600_000, clock.at(601_500))
        assertFalse(clock.anchor(0, 800_000))
        assertFalse(clock.anchor(boundary, 499))
        assertNull(clock.at(499))
        assertNull(clock.at(86_400_501))
    }

    @Test fun reconnectEstablishesAFreshDate() {
        val clock = FirebaseClock()
        assertFalse(clock.anchor(-1L, 5))
        assertNull(clock.at(168))
        assertTrue(clock.anchor(1_800_000_000_000, 100))
        assertTrue(clock.anchor(1_800_000_004_000, 4500))
        assertEquals(1_800_000_004_500L, clock.at(5000))
    }

    @Test fun tenMinuteBoundaryNeverUsesLocalOrStaleServerTime() {
        val cut = 1_800_000_000L
        assertTrue(validServerBoard(cut*1000-1, "server", cut-1, cut-600, cut))
        assertTrue(validServerBoard(cut*1000, "server", cut, cut, cut+600))
        assertFalse(validServerBoard(cut*1000, "fallback", cut, cut, cut+600))
        assertFalse(validServerBoard(cut*1000, "server", cut, cut-600, cut))
        assertFalse(validServerBoard(cut*1000, "server", cut+19, cut, cut+600))
        assertFalse(validServerBoard(cut*1000, "server", cut, cut, cut+601))
    }

    @Test fun galleryBoundEvictsLeastRecentlyReadAndResetsOnClear() {
        val cache = GalleryBytes(5)
        val first = "gallery/1000000000000000/0"
        val next = "gallery/1000000000000000/1"
        val edited = "gallery/1000000000000001/0"
        cache.put(first, byteArrayOf(1, 1))
        cache.put(next, byteArrayOf(2, 2))
        assertNull(cache.get(edited))
        assertArrayEquals(byteArrayOf(1, 1), cache.get(first))
        cache.put(edited, byteArrayOf(3, 3, 3))
        assertEquals(5L, cache.size)
        assertNull(cache.get(next))
        assertNotNull(cache.get(first))
        cache.put(first, byteArrayOf(1))
        cache.put(next, ByteArray(6))
        assertEquals(4L, cache.size)
        cache.clear()
        assertNull(cache.get(first))
        assertNull(cache.get(edited))
        assertEquals(0L, cache.size)
    }

    @Test fun avatarEditsAndFeedReadsShareTheSessionWarmupBudget() {
        val budget = WriteWarmup()
        assertTrue(budget.reserve(100))
        assertFalse(budget.reserve(100))
        assertFalse(budget.reserve(30_099))
        assertTrue(budget.reserve(30_100))
        budget.writing(59_000)
        assertFalse(budget.reserve(60_100))
        assertTrue(budget.reserve(89_000))
        assertTrue(WriteWarmup().reserve(89_000))
    }

    @Test fun onlyRelevantReadsMayWarmAConnection() {
        assertFalse(writeLikely("GET", "/v1/me"))
        assertTrue(writeLikely("GET", "/v1/posts?cursor=2"))
        assertTrue(writeLikely("GET", "/v1/posts/1/detail?selected=3"))
        assertTrue(writeLikely("GET", "/v1/users/123"))
        assertTrue(writeLikely("POST", "/v1/posts/quote"))
        assertFalse(writeLikely("GET", "/v1/users/123/posts"))
        assertFalse(writeLikely("GET", "/v1/trends"))
        assertFalse(writeLikely("GET", "/v1/revision"))
        assertFalse(writeLikely("GET", "/v1/media/1/items/0"))
        assertFalse(writeLikely("POST", "/v1/posts"))
        assertFalse(writeLikely("PUT", "/v1/posts/1/reaction"))
    }
}
