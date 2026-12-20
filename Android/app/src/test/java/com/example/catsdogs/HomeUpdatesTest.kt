package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class HomeUpdatesTest {
    private fun row(id: Long, stamp: Double = 1000.0) = HomeUpdate(HomePosition(stamp, id), "小猫")
    private fun feed(latest: Long, vararg ids: Long) = HomeSnapshot(row(latest).position, ids.map { row(it) })

    @Test fun firstLoadIsSilentEvenWithHistory() {
        val state = HomeUpdateState().reconcile(feed(99, 98, 97))
        assertTrue(state.pending.isEmpty())
        assertTrue(state.reconcile(feed(99, 99, 98)).pending.isEmpty())
        assertEquals(state, HomeUpdateState.decode(state.encode()))
    }

    @Test fun emptyFirstVisitStillNotifiesTheFirstNewPost() {
        val empty = HomeUpdateState().reconcile(HomeSnapshot(HomePosition.EMPTY, emptyList()))
        assertEquals(listOf(1L), HomeUpdateState.decode(empty.encode()).reconcile(feed(1, 1)).pending)
    }

    @Test fun sameSecondUsesNumericOrderingAndOnlyVisibleMatchesEnterTheQueue() {
        val older = HomeUpdateState().reconcile(feed(99))
        val result = older.reconcile(feed(101, 100, 98))
        assertEquals(listOf(100L), result.pending)
        assertEquals(row(101).position, result.latest)
        assertEquals(result, result.reconcile(feed(101, 101, 100)))
        assertEquals(listOf(100L), result.reconcile(feed(200, 100)).pending)
        assertTrue(result.reconcile(feed(200)).pending.isEmpty())
    }

    @Test fun restartAndOpeningOnlyOnePostNeverDuplicatesIt() {
        val page = feed(110, 110, 108, 100)
        val unseen = HomeUpdateState().reconcile(feed(99)).reconcile(page)
        val restored = HomeUpdateState.decode(unseen.encode())
        val opened = restored.opened(row(110).position)
        repeat(6) { assertEquals(listOf(108L, 100L), opened.reconcile(page).pending) }
        assertEquals(listOf(100L), opened.reconcile(feed(110, 110, 100)).pending)
        assertEquals(listOf(100L), opened.opened(row(108).position).reconcile(page).pending)
        assertFalse(unseen.encode().contains("小猫"))
    }

    @Test fun aDetailReachedFromNotificationsWhileHomeIsAwayIsNotReannounced() {
        val early = HomeUpdateState().reconcile(feed(12)).opened(row(15).position)
        val delayed = HomeUpdateState.decode(early.encode()).reconcile(feed(14, 13))
        assertEquals(listOf(17L, 13L), delayed.reconcile(feed(17, 17, 15, 13)).pending)
    }

    @Test fun changedVisibilityDropsThePendingEntryAndRegrantDoesNotReplayHistory() {
        val first = HomeUpdateState().reconcile(feed(5)).reconcile(feed(8, 8, 6))
        val revoked = first.reconcile(feed(6, 6))
        assertEquals(listOf(6L), revoked.pending)
        assertEquals(listOf(6L), revoked.reconcile(feed(8, 8, 6)).pending)
        assertEquals(listOf(9L, 6L), revoked.reconcile(feed(9, 9, 8, 6)).pending)
    }

    @Test fun parseRejectsInvalidOrNoncanonicalTargets() {
        for (bad in listOf("-1", "0", "0001", "post", "1/2", " 1", "1e8")) assertNull(HomePosition.parse(2.0, bad))
        for (bad in listOf(0.0, -1.0, Double.NaN, Double.POSITIVE_INFINITY)) assertNull(HomePosition.parse(bad, "1"))
        assertNotNull(HomePosition.parse(1000.5, "1800000000000000"))
        assertEquals(HomeUpdateState(), HomeUpdateState.decode("NaN|7|8|9"))
        assertEquals(HomeUpdateState(), HomeUpdateState.decode("untrusted"))
    }

    @Test fun accountSwitchAndCacheDoNotInheritTheOtherAccountsUnseenList() {
        val a = HomeUpdateState().reconcile(feed(1)).reconcile(feed(2, 2))
        val b = HomeUpdateState().reconcile(feed(2, 2))
        val accounts = mapOf("production-1" to a.encode(), "production-2" to b.encode())
        assertEquals(listOf(2L), HomeUpdateState.decode(accounts.getValue("production-1")).pending)
        assertTrue(HomeUpdateState.decode(accounts.getValue("production-2")).pending.isEmpty())
    }

    @Test fun latestAvatarPerAuthorWinsWithoutMergingNamesOrShowingMoreThanThree() {
        val updates = listOf(
            row(15).copy(authorId = "a", author = "新昵称"),
            row(14).copy(authorId = "a", author = "旧昵称"),
            row(13).copy(authorId = "b", author = "新昵称"),
            row(12).copy(authorId = "c"), row(11).copy(authorId = "d")
        )
        assertEquals(listOf(15L, 13L, 12L), updates.homeAvatarStack().map { it.position.id })
        assertEquals(listOf(9L), feed(9, 9, 8).relevant.homeAvatarStack().map { it.position.id })
        assertTrue(emptyList<HomeUpdate>().homeAvatarStack().isEmpty())
    }

    @Test fun tapConsumesDisplayedPostsOnlyAndKeepsInFlightArrivalFromSameAuthor() {
        val before = HomeUpdateState().reconcile(feed(10)).reconcile(feed(15, 15, 14, 13, 12, 11))
        val batch = before.displayedBatch(15L)
        assertEquals(before.pending.toSet(), batch)
        assertTrue(before.displayedBatch(8L).isEmpty())
        val during = feed(16, 16, 15, 14, 13, 12, 11)
        val refreshed = before.reconcile(during)
        assertEquals(6, refreshed.pending.size)
        val tapped = refreshed.acknowledged(batch)
        assertEquals(listOf(16L), tapped.pending)
        val restored = HomeUpdateState.decode(tapped.encode())
        repeat(5) { assertEquals(tapped, restored.reconcile(during)) }
        assertEquals(tapped, tapped.acknowledged(batch))
        assertEquals(tapped, tapped.acknowledged(emptySet()))
        assertTrue(tapped.acknowledged(tapped.displayedBatch(16L)).reconcile(during).pending.isEmpty())
    }
}
