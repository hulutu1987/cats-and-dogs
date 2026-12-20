package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class LiveUpdatesTest {
    @Test fun extraWritesAllowOnlyApplicationIndexes() {
        for (path in listOf("limits/uid/s2", "limits/uid/w", "names/猫 朋友", "handles/user", "receipts/uid/repost/req",
                             "receipts/x/post/req", "blocks/u/v")) {
            assertTrue(path, validIndexPath(path))
        }
        for (path in listOf("events/123", "media/4", "../.settings/rules", "names/", "limits//key", "names/illegal#",
                             "handles/key\n", "receipts/../id", "/names/name", "blocks", "other/id", "names/   ")) {
            assertFalse(path,validIndexPath(path))
        }
    }
    @Test fun galleryPathsAreScopedToCurrentEventAndSlot() {
        val id = "1000000000000010"
        for (index in 0..8) assertEquals(index, gallerySlot("gallery/$id/$index", id))
        for (path in listOf("gallery/$id/9", "gallery/$id/00", "gallery/$id/x", "media/$id/0",
                           "gallery/1000000000000001/1", "gallery/$id/1/2")) {
            assertNull(gallerySlot(path, id))
            assertFalse(validIndexPath(path))
        }
    }
    @Test fun conflictReasonsAreSpecificToTheAction() {
        assertEquals("nickname_taken",rejectedCommit("profile",false).code)
        assertEquals("media_review_required",rejectedCommit("post",true).code)
        assertEquals("quota_exhausted",rejectedCommit("post",false).code)
        assertEquals("quota_exhausted",rejectedCommit("repost",false).code)
        assertEquals(403,rejectedCommit("block",false).status)
    }
}
