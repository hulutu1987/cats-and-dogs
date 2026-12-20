package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.time.Instant
import java.time.ZoneId

class PostExportsTest {
    private val source = PostMediaSource("81", "81", "alice", "阿猫", 1797692468L)
    private val image = Attachment("image", "1", "/v1/media/a", "/v1/media/thumb")
    private val video = Attachment("video", "2", "/v1/media/b", "/v1/media/frame")

    @Test fun imageRequiresAttributionExceptForTheRealOwner() {
        val item = source.asset(image)!!
        assertTrue(item.permits("alice", false))
        assertTrue(item.permits("alice", true))
        assertTrue(item.permits("bob", true))
        assertFalse(item.permits("bob", false))
        assertFalse(item.permits("", true))
        assertFalse(item.canSaveVideo("alice"))
    }

    @Test fun repostingCannotConvertAViewerIntoTheOwner() {
        val forwarded = source.copy(post = "bob-repost")
        val clip = forwarded.asset(video)!!
        val picture = forwarded.asset(image)!!
        assertFalse(clip.canSaveVideo("bob"))
        assertFalse(clip.permits("bob", true))
        assertFalse(clip.canSaveVideo(""))
        assertTrue(clip.canSaveVideo("alice"))
        assertFalse(picture.permits("bob", false))
        assertEquals("阿猫", picture.source.name)
        val expected = java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")
            .withZone(ZoneId.systemDefault()).format(Instant.ofEpochSecond(source.seconds))
        assertEquals(expected, picture.source.date)
    }

    @Test fun noExportForDraftsOrIncompleteAttribution() {
        assertNull(source.copy(name = "").asset(image))
        assertNull(source.copy(seconds = 0).asset(image))
        assertNull(source.copy(author = "").asset(video))
        assertNull(source.copy(original = "").asset(image))
        assertNull(source.asset(image.copy(local = MediaDraft("1", 50, 0))))
        assertNull(source.asset(image.copy(path = "https://not-an-app-media-url.invalid")))
        assertNull(source.asset(image.copy(kind = "voice")))
    }

    @Test fun fileSignaturesSelectFormatAndRejectWrongKinds() {
        val jpeg = byteArrayOf(-1, -40, -1).copyOf(24)
        val png = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10).copyOf(24)
        val mp4 = "0000ftypisom".toByteArray()
        val mov = "0000ftypqt  ".toByteArray()
        assertEquals(DownloadFormat.JPEG, DownloadFormat.identify(jpeg, false))
        assertEquals(DownloadFormat.PNG, DownloadFormat.identify(png, false))
        assertEquals(DownloadFormat.MOV, DownloadFormat.identify(mov, true))
        assertEquals(DownloadFormat.MP4, DownloadFormat.identify(mp4, true))
        assertThrows(IOException::class.java) { DownloadFormat.identify(png, true) }
        assertThrows(IOException::class.java) { DownloadFormat.identify(mp4, false) }
        assertThrows(IOException::class.java) { DownloadFormat.identify(ByteArray(0), false) }
    }

    @Test fun watermarkBoundsLimitPeakMemoryAndAvoidUpsampling() {
        assertEquals(1.0, markedPhotoScale(800, 800), .0001)
        val scale = markedPhotoScale(6000, 4000)
        assertTrue(scale > .55 && scale < .59)
        assertEquals(.5, markedPhotoScale(8192, 512), .0001)
        assertThrows(IllegalArgumentException::class.java) { markedPhotoScale(100, 0) }
    }

    @Test fun cardIgnoresVideoBytesUnsafeContentAndLocalFiles() {
        assertNull(cardPhotoPath(listOf(video)))
        assertNull(cardPhotoPath(listOf(image.copy(local = MediaDraft("a", 1, 0)))))
        assertNull(cardPhotoPath(listOf(image.copy(path = "content://local"))))
        assertNull(cardPhotoPath(listOf(image.copy(aiLabel = "ai_generated"))))
        assertEquals(image.path, cardPhotoPath(listOf(video, image)))
    }

    @Test fun conciseCardTextNeverBreaksEmojiOrStickers() {
        assertEquals("周末 猫咪", cardExcerpt("## 周末\n**猫咪**", 30))
        assertEquals("云…", cardExcerpt("云🐶风", 2))
        assertEquals("云…", cardExcerpt("云[猫猫开心]风", 3))
    }
}
