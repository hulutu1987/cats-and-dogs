package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64

class GoogleVoiceTest {
    private fun wav(samples: Int, bits: Int = 16): ByteArray {
        val n = samples * 2
        return ByteBuffer.allocate(n + 44).order(ByteOrder.LITTLE_ENDIAN)
            .put("RIFF".toByteArray()).putInt(n + 36).put("WAVEfmt ".toByteArray()).putInt(16)
            .putShort(1).putShort(1).putInt(16000).putInt(32000).putShort(2)
            .putShort(bits.toShort()).put("data".toByteArray()).putInt(n).array()
    }

    @Test fun originalRecordingStaysIntactThroughThePublicAdaptersWavParser() {
        for (duration in listOf(1, 60)) {
            val bytes = wav(16000 * duration)
            val original = bytes.copyOf()
            val parsed = GoogleVoice.parseWav(bytes)
            assertEquals(44, parsed.offset)
            assertEquals(32000 * duration, parsed.length)
            assertEquals(16000, parsed.rate)
            assertEquals(1, parsed.channels)
            assertArrayEquals(original, bytes)
        }
    }

    @Test fun malformedPcmAndOversizeDurationFailClosed() {
        for (bad in listOf(wav(0), wav(1, 8), wav(960001), wav(16000).copyOf(47), wav(64).also { it[40] = -1 })) {
            assertEquals(415, assertThrows(HttpFailure::class.java) { GoogleVoice.parseWav(bad) }.status)
        }
    }

    @Test fun validAudioBrandMatchesServerRuleWithoutMovingSamples() {
        for (brand in listOf("isom", "mp42", "M4A ")) for (size in listOf(24, 28, 32)) {
            val bytes = ByteBuffer.allocate(512 * 1024).putInt(size).put("ftyp$brand".toByteArray()).array()
            val original = bytes.copyOf()
            GoogleVoice.brandAudio(bytes)
            assertArrayEquals(original.copyOfRange(12, original.size), bytes.copyOfRange(12, bytes.size))
            val encoded = Base64.getEncoder().encodeToString(bytes)
            assertEquals(699052, encoded.length)
            assertTrue(encoded.matches(Regex("^AAAA[A-Za-z0-9+/]GZ0eXBNNEEg[A-Za-z0-9+/]+=?=?$")))
        }
    }

    @Test fun noBlindRelabelingOfMalformedAndOversizeContainers() {
        fun ftyp(size: Int, header: Int) = ByteBuffer.allocate(size).putInt(header).put("ftypisom".toByteArray()).array()
        for (bad in listOf(ftyp(32, 12), ftyp(32, 32), ftyp(32, 17), wav(30))) {
            assertEquals(415, assertThrows(HttpFailure::class.java) { GoogleVoice.brandAudio(bad) }.status)
        }
        assertEquals(413, assertThrows(HttpFailure::class.java) { GoogleVoice.brandAudio(ftyp(524289,24)) }.status)
    }
}
