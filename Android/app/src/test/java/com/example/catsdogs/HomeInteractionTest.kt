package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class HomeInteractionTest {
    private val pull = HomePull(8f, 72f)
    private val screen = TimelinePage("one", 1, Route("feed"), "")
    private val access = "ab".repeat(16)
    private val gate = TimelineRefresh()

    @Test fun fullPullFromTopCanRepeatAndShortOrRetractedPullDoesNotRefresh() {
        repeat(20) {
            pull.down(40f, 20f, true)
            pull.move(42f, 28f)
            assertFalse(pull.captured)
            pull.move(42f, 100f)
            assertTrue(pull.captured)
            assertTrue(pull.release())
            assertFalse(pull.release())
        }
        pull.down(0f, 0f, true)
        pull.move(1f, 100f)
        pull.move(1f, 60f)
        assertFalse(pull.release())
    }

    @Test fun horizontalMediaAndNormalScrollingCannotBecomePullToRefresh() {
        for ((x, y) in listOf(18f to 5f, 42f to 45f, 0f to -30f)) {
            pull.down(0f, 0f, true)
            pull.move(x, y)
            pull.move(0f, 140f)
            assertFalse(pull.captured)
            assertFalse(pull.release())
        }
        pull.down(0f, 0f, false)
        pull.move(0f, 120f)
        assertFalse(pull.release())
    }

    @Test fun cancelledTouchesAndAdditionalFingersNeverCommit() {
        pull.down(1f, 1f, true)
        pull.move(0f, 120f)
        pull.cancel()
        pull.move(0f, 240f)
        assertFalse(pull.release())
        assertFalse(pull.captured)
    }

    @Test fun tapReplacesAutomaticReadOnlyWithAnEquallyFreshOrNewerSnapshot() {
        gate.show(screen, access)
        val auto = gate.start(screen, 11)!!
        val reads = mutableListOf<TimelineRefresh.Read>()
        repeat(4) { assertTrue(gate.home(screen, 10, 13L, reads::add)) }
        val fresh = reads.single()
        assertEquals(13L, fresh.openPost)
        assertFalse(gate.current(auto, screen))
        assertFalse(gate.accepts(fresh, screen, 10, 10, access))
        assertFalse(gate.accepts(fresh, screen, 10, 12, "cd".repeat(16)))
        assertTrue(gate.accepts(fresh, screen, 10, 11, access))
        gate.clear()
        assertFalse(gate.current(fresh, screen))
    }

    @Test fun repeatedPullsReuseOneActiveRequestAndNeverOpenAPost() {
        val reads = mutableListOf<TimelineRefresh.Read>()
        repeat(12) {
            gate.show(screen, access)
            repeat(3) { assertTrue(gate.home(screen, 12, null, reads::add)) }
            assertNull(reads.last().openPost)
            assertTrue(gate.accepts(reads.last(), screen, 12, 12, access))
        }
        assertEquals(12, reads.size)
    }

    @Test fun onlyUnfilteredHomeCanOpenAnUpdateAndTopicPullKeepsItsFilter() {
        for (page in listOf(screen.copy(route = Route("post", "10")), screen.copy(route = Route("trends")),
            screen.copy(topic = "海岸"))) {
            gate.show(page, access)
            assertFalse(gate.home(page, 12, 13) { fail() })
            if (page.topic.isNotEmpty()) assertTrue(gate.home(page, 12, null) { assertEquals("海岸", it.page.topic) })
        }
        gate.show(screen, access)
        assertFalse(gate.home(screen.copy(user = "other"), 12, 13) { fail() })
    }
}
