package com.example.catsdogs

import org.junit.Assert.assertEquals
import org.junit.Test

class VoicePlaybackTest {
    @Test fun missingDurationDoesNotFabricateAOneSecondLabel() {
        for (duration in listOf(null, Double.NaN, Double.POSITIVE_INFINITY, -1.0, 0.0)) {
            assertEquals("播放语音", VoicePhase.IDLE.label(duration))
            assertEquals("载入语音", VoicePhase.LOADING.label(duration))
            assertEquals("停止播放", VoicePhase.PLAYING.label(duration))
        }
    }

    @Test fun validDurationMatchesIOSRoundingAndMinimum() {
        for ((duration, seconds) in listOf(0.1 to 1, 1.49 to 1, 2.5 to 3, 6.08 to 6, 59.9 to 60)) {
            assertEquals("播放语音 · $seconds 秒", VoicePhase.IDLE.label(duration))
            assertEquals("载入语音 · $seconds 秒", VoicePhase.LOADING.label(duration))
            assertEquals("停止播放 · $seconds 秒", VoicePhase.PLAYING.label(duration))
        }
    }
}
