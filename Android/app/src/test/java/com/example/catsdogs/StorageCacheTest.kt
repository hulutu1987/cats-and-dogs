package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files
import java.util.UUID

class StorageCacheTest {
    @get:Rule val base = TemporaryFolder()
    @Test fun clearsOnlyDisposableFilesAndSkipsOtherDataAndLinks() {
        val root=base.newFolder("cache")
        val playback=File(root,"media-playback").apply { mkdir() }
        val camera=File(root,"post-camera").apply { mkdir() }
        File(camera,UUID.randomUUID().toString()+".jpg").writeText("image")
        File(playback,"local-test.wav").writeText("audio")
        val draft=base.newFile("draft").apply { writeText("keep") }
        val language=File(root,"language-model").apply { writeText("keep") }
        val other=File(playback,"note").apply { writeText("keep") }
        val link=Files.createSymbolicLink(File(playback,"local-link").toPath(),draft.toPath())
        val cards = File(root, "post-share-cards").apply { mkdir() }
        val exported = File(cards, UUID.randomUUID().toString()+".jpg").apply { writeText("card") }
        val cleaner=StorageCache(root)
        assertEquals(14L,cleaner.size())
        assertEquals(0L,cleaner.clear())
        assertTrue(Files.isSymbolicLink(link))
        for (file in listOf(draft, language, other)) assertEquals("keep",file.readText())
        assertFalse(exported.exists())
        assertTrue(playback.isDirectory)
        assertTrue(camera.isDirectory)
        assertEquals(0L,cleaner.clear())
    }
}
