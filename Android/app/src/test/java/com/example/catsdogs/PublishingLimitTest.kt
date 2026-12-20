package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.time.Instant
import java.time.ZoneOffset

class PublishingLimitTest {
    private val monday = Instant.parse("2026-12-21T00:00:00Z").epochSecond

    @Test fun capsAreIndependentAndRejectCarryOverFromOldDates() {
        assertEquals(3, PostType.from("standard").limit)
        assertEquals(1, PostType.from("long").limit)
        assertEquals("day",PostType.SHORT.period)
        assertEquals("week",PostType.LONG.period)
        for (type in PostType.entries) {
            for (count in listOf(-1,type.limit+1))
                assertThrows(IOException::class.java) { PublishingLimit(type,count,monday,true) }
        }
        assertThrows(IOException::class.java) { PostType.from("other") }
    }

    @Test fun newPublicationsNeverConsumeEditPermissionWhenQuotaIsZero() {
        for (type in PostType.entries) {
            val limit=PublishingLimit(type,0,monday,true)
            assertFalse(limit.canSubmit(false))
            assertTrue(limit.canSubmit(true))
            assertTrue(limit.copy(remaining=1).canSubmit(false))
            assertFalse(limit.copy(remaining=1,allowed=false).canSubmit(false))
        }
    }

    @Test fun resetIsShownAtTheSameInstantForDifferentTimezones() {
        val next = PublishingLimit(PostType.LONG,1,monday,true)
        assertEquals("12月21日 03:00",next.resets(ZoneOffset.ofHours(3)))
        assertEquals("12月20日 16:00",next.resets(ZoneOffset.ofHours(-8)))
    }
}
