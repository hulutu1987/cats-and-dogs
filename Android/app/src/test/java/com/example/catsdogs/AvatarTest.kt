package com.example.catsdogs

import java.io.File
import java.util.Base64
import org.junit.Assert.*
import org.junit.Test

internal fun avatarFixture(): ByteArray = generateSequence(File("").absoluteFile) { it.parentFile }
    .map { File(it, "Service/test_media/avatar.jpg") }.first { it.isFile }.readBytes()

class AvatarTest {
    @Test fun onlyTheVerifiedOwnerCanEditAPublicProfile() {
        assertTrue(canEditAvatar("alex", "alex"))
        assertFalse(canEditAvatar("alex", "Alex"))
        assertFalse(canEditAvatar("alex", ""))
        assertFalse(canEditAvatar("", ""))
        assertFalse(canEditAvatar(" ", " "))
    }

    @Test fun allTwentyPresetsResolveToDifferentDrawables() {
        val ids = listOf("cat", "dog").flatMap { kind ->
            (1..10).map { kind + "_" + it.toString().padStart(2, '0') }
        }
        assertEquals(ids, avatarPresets.keys.toList())
        assertEquals(20, avatarPresets.values.toSet().size)
        assertFalse(avatarPresets.containsKey("dog_00"))
    }

    @Test fun movingFrameStaysSquareAtImageEdges() {
        val source = AvatarCrop(1200, 800)
        assertEquals(200f, source.left, .01f)
        assertEquals(0f, source.top, .01f)
        val first = source.resize(2f).position(-800f, 2000f)
        assertEquals(400f, first.side, .01f)
        assertEquals(0f, first.left, .01f)
        assertEquals(400f, first.top, .01f)
        val opposite = first.position(1500f, -400f)
        assertEquals(800f, opposite.left, .01f)
        assertEquals(0f, opposite.top, .01f)
        assertEquals(800f, opposite.resize(.1f).side, .01f)
        assertEquals(200f, opposite.resize(9f).side, .01f)
        assertEquals(0f, opposite.resize(.1f).top, .01f)
    }

    @Test fun rotationKeepsTheSelectedPortrait() {
        val crop = AvatarCrop(401, 901).resize(3f).position(155f, 844f)
        val turned = crop.rotate()
        assertEquals(crop.width, turned.height)
        assertEquals(crop.height, turned.width)
        assertEquals(crop.height - crop.y, turned.x, .01f)
        assertEquals(crop.x, turned.y, .01f)
        assertEquals(crop, turned.rotate().rotate().rotate())
        assertEquals(crop.zoom, turned.zoom, 0f)
    }

    @Test fun cropAlwaysFitsIncludingSmallAndVeryLongInputs() {
        for ((w, h) in listOf(9 to 1000, 400 to 400, 991 to 20, 1 to 1, 1920 to 1080)) {
            for (z in listOf(-1f, 1f, 1.21f, 2.6f, 4f, 7f)) {
                val corner = AvatarCrop(w, h).resize(z).position(-9999f, 9999f)
                val steps = listOf(corner, corner.rotate(), corner.rotate().resize(1f))
                for (value in steps) {
                    assertTrue(value.left > -.001f && value.top > -.001f)
                    assertTrue(value.left + value.side <= value.width + .001f)
                    assertTrue(value.top + value.side <= value.height + .001f)
                }
            }
        }
    }

    @Test fun encodedPhotoIsBoundedAndNoMetadataSurvives() {
        val raw = avatarFixture()
        val extra = byteArrayOf(-1,-31,0,5,1,2,3, -1,-30,0,5,4,5,6, -1,-2,0,3,7)
        val withMetadata = raw.copyOf(2) + extra + raw.copyOfRange(2, raw.size)
        assertArrayEquals(raw, jpegWithoutMetadata(withMetadata))
        assertArrayEquals(raw, avatarBytes("jpeg:" + Base64.getEncoder().encodeToString(raw)))
        assertNull(avatarBytes("https://example.org/portrait.png"))
        assertNull(avatarBytes("jpeg:not-an-image"))
        assertNull(avatarBytes("jpeg:/9j/\naaaa"))
        assertNull(avatarBytes("jpeg:/9j/" + "A".repeat(65_536)))
    }

    @Test fun profileChangeCanBeOnlyAnAvatarAndSurvivesNormalization() {
        val initial = ProfileInput(" 夏天 ", "", "", "", "cat_09")
        assertEquals("cat_09", initial.normalized().avatar)
        assertNotEquals(initial.normalized(), initial.copy(avatar = "dog_10").normalized())
        assertNotEquals(initial, initial.copy(avatar = ""))
    }

    @Test fun avatarChangesInStackDoNotBecomeAnotherNotification() {
        val point = HomePosition(1000.0, 1L)
        val update = HomeUpdate(point, "名字", "uid", "cat_01")
        val next = update.copy(avatar = "dog_02")
        assertNotEquals(listOf(update).homeAvatarStack(), listOf(next).homeAvatarStack())
        val before = HomeUpdateState().reconcile(HomeSnapshot(point, listOf(update)))
        assertEquals(before, before.reconcile(HomeSnapshot(point, listOf(next))))
        assertFalse(before.encode().contains("cat_01"))
    }
}
