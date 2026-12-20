package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class WritingEditTest {
    @Test fun translatesSystemLocalesWithRegionOrScript() {
        assertEquals("en", translationLanguage("en-US"))
        assertEquals("zh", translationLanguage("zh-Hans-CN"))
        assertEquals("es", translationLanguage("es-ES"))
    }

    @Test fun preservesFormattingMentionsTopicsAndLinks() {
        val source = "## title\n> **bold** at #Market and @Me https://example.org/x\n- end"
        assertEquals("## TITLE\n> **BOLD** AT #Market AND @Me https://example.org/x\n- END",
            transformPostText(source, String::uppercase))
    }

    @Test fun replacesOnlyConfirmedSelectionAndCanRestoreTheOriginal() {
        val attachment = Attachment(kind="image", remoteId="on-server")
        val draft = StudioDraft(text = "## A quick note", media = mutableListOf(attachment), layout = "stack")
        val original = draft.text
        assertTrue(draft.applyWriting(original, 5, 10, "brief"))
        assertEquals("## A brief note", draft.text)
        assertEquals(original, draft.beforeAI)
        assertEquals(listOf(attachment), draft.media)
        assertEquals("stack", draft.layout)
        assertFalse(draft.applyWriting(original, 5, 10, "old"))
        draft.undoWriting()
        assertEquals(original, draft.text)
        assertNull(draft.beforeAI)
    }

    @Test fun protectsPendingPublicationAndEnforcesUnicodeLimit() {
        val draft = StudioDraft(text = "x", awaitingReceipt = true)
        assertFalse(draft.applyWriting("x", 0, 1, "new"))
        draft.awaitingReceipt = false
        assertFalse(draft.applyWriting("x", 0, 1, "😀".repeat(3001)))
        assertTrue(draft.applyWriting("x", 0, 1, "😀".repeat(3000)))
    }
}
