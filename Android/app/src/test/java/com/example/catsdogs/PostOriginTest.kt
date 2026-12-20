package com.example.catsdogs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

class PostOriginTest {
    private val utcEvening = Instant.parse("2026-12-31T23:08:59Z")

    @Test fun avatarCornersFollowMeasuredSideAcrossSizes() {
        for (side in listOf(34, 40, 54, 60, 80, 162)) {
            assertEquals(side * 18f / 100, avatarRadius(side), 0.0001f)
        }
    }

    @Test fun publicationUsesReaderLocalDayAndTwentyFourHourClock() {
        assertEquals("Pixel 9 · Dresden · 2026-12-31 23:08",
            postOriginLine("Pixel 9", "Dresden", utcEvening, ZoneOffset.UTC))
        assertEquals("Pixel 9 · Dresden · 2027-01-01 02:08",
            postOriginLine("Pixel 9", "Dresden", utcEvening, ZoneId.of("Asia/Baghdad")))
    }

    @Test fun omittedValuesNeverLeaveExtraSeparatorsOrEpochPlaceholders() {
        assertEquals("2026-12-31 23:08", postOriginLine("", "", utcEvening, ZoneOffset.UTC))
        assertEquals("Berlin · 2026-12-31 23:08", postOriginLine("bad\nmodel", "Berlin", utcEvening, ZoneOffset.UTC))
        assertEquals("Pixel · 2026-12-31 23:08", postOriginLine("Pixel", "", utcEvening, ZoneOffset.UTC))
        assertEquals("Berlin", postOriginLine("", "Berlin", Instant.EPOCH))
        assertEquals("", postOriginLine("", "", Instant.MAX))
    }

    @Test fun automaticLookupRequiresBothExplicitOptInAndPermission() {
        for (enabled in listOf(false, true)) for (granted in listOf(false, true)) {
            assertEquals(enabled && granted, PostCity().canFill(enabled, granted))
            assertFalse(PostCity.removed.canFill(enabled, granted))
            assertFalse(PostCity("Baghdad").canFill(enabled, granted))
        }
    }

    @Test fun oldAndOmittedDraftsDoNotRefillEvenAfterConsent() {
        for (saved in listOf(null, "", " ", "bad\ncity")) {
            for (automatic in listOf(true, false)) {
                val restored = PostCity.saved(saved, automatic)
                assertTrue(restored.omitted)
                assertFalse(restored.canFill(enabled = true, granted = true))
            }
        }
    }

    @Test fun disablingAutoOrRevokingPermissionRemovesAutomaticCityOnly() {
        val manual = PostCity.saved(" Frankfurt ", false)
        val auto = PostCity.saved(" Frankfurt ", true)
        assertEquals("Frankfurt", auto.name)
        for (enabled in listOf(false, true)) for (granted in listOf(false, true)) {
            assertEquals(manual, manual.available(enabled, granted))
            assertEquals(if (granted && enabled) auto else PostCity.removed, auto.available(enabled, granted))
        }
    }

    @Test fun textEditsPreservePublishedOriginAndPendingOmission() {
        val live = StudioDraft(id = "1", key = "old", postId = "post", text = "before", deviceModel = "Pixel",
            city = PostCity.saved("Istanbul", false), publishedAt = utcEvening.epochSecond)
        assertTrue(live.applyWriting("before", 0, 6, "after"))
        assertEquals("Pixel · Istanbul · 2026-12-31 23:08", postOriginLine(live.deviceModel,
            live.locationCity, Instant.ofEpochSecond(live.publishedAt!!), ZoneOffset.UTC))
        val retry = live.copy(postId = "", awaitingReceipt = true, city = PostCity.removed)
        assertFalse(retry.applyWriting("after", 0, 5, "new"))
        assertFalse(retry.city.canFill(true, true))
        assertEquals("", retry.locationCity)
    }

    @Test fun metadataDoesNotInventValuesForOlderPosts() {
        assertEquals("", postOriginLine("", ""))
        assertEquals("Pixel 9", postOriginLine("Pixel 9", ""))
        assertEquals("Frankfurt", postOriginLine("", " Frankfurt "))
        assertEquals("Pixel 9 · Frankfurt", postOriginLine("Pixel 9", "Frankfurt"))
    }

    @Test fun metadataRejectsHiddenControlsAndMeasuresUnicodeScalars() {
        assertEquals("", originLabel("Paris\nBerlin"))
        assertEquals("", originLabel("Paris\u202eBerlin"))
        assertEquals("", originLabel("A\u2028B"))
        assertEquals("", originLabel("A\u2029B"))
        assertEquals("", originLabel("A\uD800B"))
        assertEquals("", originLabel("A" + String(Character.toChars(0xE0001)) + "B"))
        val supplementary = "𠮷".repeat(80)
        assertEquals(supplementary, originLabel(supplementary))
        assertEquals("", originLabel(supplementary + "市"))
    }
}
