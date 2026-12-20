package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class DetailReadsTest {
    @Test fun openCommentAndReplyKeepSameEditorAcrossDetailUpdates() {
        val reads = DetailReads()
        val draftPost = "post-1"
        val detail = Route("post", draftPost, "reply-2")
        repeat(3) {
            reads.begin()
            assertTrue(reads.keepEditor(detail, draftPost, visible = true))
            assertTrue(reads.keepEditor(detail.copy(context = ""), draftPost, visible = true))
        }
    }

    @Test fun dismissOrNavigationCannotRetainAnotherPostsEditor() {
        val reads = DetailReads()
        val detail = Route("post", "post-1")
        assertFalse(reads.keepEditor(detail, "post-1", visible = false))
        assertFalse(reads.keepEditor(detail, "post-2", visible = true))
        assertFalse(reads.keepEditor(detail.copy(page = "feed"), "post-1", visible = true))
        assertFalse(reads.keepEditor(Route("post"), "", visible = true))
    }

    @Test fun lateBodyAndFailureCannotReplaceARevalidatedDetail() {
        val reads = DetailReads()
        val first = reads.begin()
        assertTrue(reads.current(first))
        val inFlight = reads.begin()
        assertFalse(reads.current(first))
        val retry = reads.begin()
        assertTrue(reads.current(retry))
        assertFalse(reads.current(inFlight))
        assertFalse(reads.current(first))
    }
}
