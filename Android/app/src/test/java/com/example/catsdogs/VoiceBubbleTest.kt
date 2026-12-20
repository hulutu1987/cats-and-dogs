package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class VoiceBubbleTest {
    @Test fun unknownDurationIsNeverInvented() {
        for (missing in listOf(null, Double.NaN, Double.NEGATIVE_INFINITY, Double.POSITIVE_INFINITY, Double.MAX_VALUE, -1.0, 0.0)) {
            assertNull(voiceSeconds(missing))
            assertEquals(112, voiceWidth(voiceSeconds(missing)))
        }
    }

    @Test fun durationWidthGrowsWithRoundedTimeAndFitsLongClips() {
        assertEquals(114, voiceWidth(voiceSeconds(0.09)))
        assertEquals(130, voiceWidth(voiceSeconds(8.5)))
        assertEquals(130, voiceWidth(voiceSeconds(9.49)))
        assertEquals(232, voiceWidth(voiceSeconds(60.0)))
        assertEquals(236, voiceWidth(voiceSeconds(120.0)))
    }

    @Test fun onlyActualPlaybackProgressesThroughTheWaves() {
        val times = listOf(0L, 229L, 230L, 459L, 460L, 689L, 690L)
        assertEquals(listOf(1, 1, 2, 2, 3, 3, 1), times.map { voiceWaves(VoicePhase.PLAYING, it, true) })
        for (time in times) {
            assertEquals(3, voiceWaves(VoicePhase.IDLE, time, true))
            assertEquals(3, voiceWaves(VoicePhase.LOADING, time, true))
            assertEquals(0, voiceWaves(VoicePhase.PLAYING, time, false))
        }
    }

    @Test fun transcriptsAreIndependentAndSurviveRefreshOfSameThreadOnly() {
        val state = TranscriptExpansion()
        state.bind("post-1")
        assertFalse(state.isExpanded("a"))
        state.toggle("a")
        assertFalse(state.isExpanded("b"))
        state.toggle("b")
        state.bind("post-1")
        assertTrue(state.isExpanded("a"))
        assertTrue(state.isExpanded("b"))
        state.toggle("a")
        assertFalse(state.isExpanded("a"))
        assertTrue(state.isExpanded("b"))
        state.bind("post-2")
        assertFalse(state.isExpanded("b"))
        state.toggle("b")
        state.bind(null)
        state.bind("post-2")
        assertFalse(state.isExpanded("b"))
    }
}
