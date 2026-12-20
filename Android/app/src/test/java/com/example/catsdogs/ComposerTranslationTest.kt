package com.example.catsdogs

import com.google.mlkit.nl.translate.TranslateLanguage
import org.junit.Assert.*
import org.junit.Test

class ComposerTranslationTest {
    @Test fun supportsSearchInChineseNativeEnglishAndByCode() {
        val languages = composerLanguages("it-IT")
        assertEquals(listOf("en", "zh", "ar", "it"), languages.take(4).map { it.code })
        assertEquals(TranslateLanguage.getAllLanguages().toSet(), languages.map { it.code }.toSet())
        assertTrue(languages.all { translationLanguage(it.code) == it.code })
        val arabic = languages.first { it.code == "ar" }
        for (query in listOf("阿拉伯", "العربية", " Arabic ", "AR")) assertTrue(query, arabic.matches(query))
        assertFalse(arabic.matches("中文"))
        assertEquals(languages.size, languages.map { it.code }.toSet().size)
    }

    @Test fun keepsTitleFormatTopicsLinksStickersAndEmojiOutOfModelInput() {
        val source = "## hello 🐈\r\n> **world** [狗狗比心] #Cats and Dogs#\n1. look @Alice https://example.org/p?a=1\n- watch 👨‍👩‍👧 #cat-day"
        val seen = mutableListOf<String>()
        assertEquals("## HELLO 🐈\r\n> **WORLD** [狗狗比心] #Cats and Dogs#\n1. LOOK @Alice https://example.org/p?a=1\n- WATCH 👨‍👩‍👧 #cat-day",
            translatePostText(source) { seen += it; it.uppercase() })
        assertEquals(listOf("hello", "world", "look", "watch"), seen)
    }

    @Test fun keepsLiteralAddressesAndSpacing() {
        val source = "  ## hello  cat@dogs.example\tvisit cats.example/post?t=1。today"
        val prose = mutableListOf<String>()
        val result = translatePostText(source) { prose += it; it.uppercase() }
        assertEquals("  ## HELLO  cat@dogs.example\tVISIT cats.example/post?t=1。TODAY", result)
        assertEquals(listOf("hello", "visit", "。today"), prose)
    }

    @Test fun preservesLongParagraphBoundariesAndWhitespace() {
        val source = "## hello\n" + ("la ".repeat(800) + "猫".repeat(3200) + "    world!  ").repeat(3)
        val lengths = mutableListOf<Int>()
        assertEquals(source.uppercase(), translatePostText(source) {
            lengths += it.length
            it.uppercase()
        })
        assertTrue(lengths.size > 10)
        assertTrue(lengths.all { it in 1..800 })
    }

    @Test fun neverAppliesPartialOrMalformedResults() {
        for (bad in listOf("  ", "#invented", "## heading", "unstable\nnew line")) {
            val draft = StudioDraft(text = "## hello\nworld")
            val result = runCatching { translatePostText(draft.translationSource) { if (it == "hello") "你好" else bad } }
            assertTrue(result.isFailure)
            assertEquals("## hello\nworld", draft.text)
            assertNull(draft.beforeTranslation)
        }
    }

    @Test fun sameLanguageDoesNotRequireAnyTranslationPack() {
        assertEquals(Translated("hello", "en-US"), translateOnDevice("hello", "en", detected = "en-US"))
        assertEquals(Translated("你好", "zh-Hans"), translateOnDevice("你好", "zh-CN", detected = "zh-Hans"))
    }

    @Test fun switchesAlwaysUseTheOriginalAndDoNotChangePublishedMediaOrMetadata() {
        val attachment = Attachment("image", remoteId = "photo")
        val source = "## 早上好\n有一只猫"
        val draft = StudioDraft(postId = "published", version = 3, kind = "long", text = source,
            media = mutableListOf(attachment), visibility = "private", placement = "before")
        assertTrue(draft.applyTranslation(draft.textRevision, "## Good morning\nThere is a cat"))
        assertEquals(source, draft.translationSource)
        val restored = draft.copy()
        assertTrue(restored.applyTranslation(restored.textRevision, "## Bonjour\nIl y a un chat"))
        assertEquals(source, restored.translationSource)
        assertFalse(restored.applyTranslation(restored.textRevision, ""))
        assertEquals("## Bonjour\nIl y a un chat", restored.text)
        restored.undoTranslation()
        assertEquals(source, restored.text)
        assertNull(restored.beforeTranslation)
        assertEquals(listOf(attachment), restored.media)
        assertEquals("before", restored.placement)
        assertEquals("private", restored.visibility)
        assertEquals("published", restored.postId)
        assertEquals(3, restored.version)
    }

    @Test fun manualOrWritingEditsDiscardOldUndoAndProtectAgainstLateResponse() {
        val draft = StudioDraft(text = "你好")
        val revision = draft.textRevision
        assertTrue(draft.applyTranslation(revision, "Hello"))
        draft.editText("Hello there")
        draft.undoTranslation()
        assertEquals("Hello there", draft.text)
        assertFalse(draft.applyTranslation(revision, "Bonjour"))
        assertEquals("Hello there", draft.translationSource)
        assertTrue(draft.applyTranslation(draft.textRevision, "Bonjour"))
        assertTrue(draft.applyWriting("Bonjour", 0, 7, "Salut"))
        assertNull(draft.beforeTranslation)
        draft.undoTranslation()
        assertEquals("Salut", draft.text)
        draft.undoWriting()
        assertEquals("Bonjour", draft.text)
    }

    @Test fun cityUpdatesDoNotInvalidateTranslationButRetypingTheSameTextDoes() {
        val draft = StudioDraft(text = "hello")
        val initial = draft.textRevision
        draft.city = PostCity("Paris")
        draft.key = "city update"
        assertTrue(draft.applyTranslation(initial, "Bonjour"))
        assertEquals("Paris", draft.locationCity)
        val next = draft.textRevision
        draft.editText("Bon")
        draft.editText("Bonjour")
        assertFalse(draft.applyTranslation(next, "你好"))
        assertEquals("Bonjour", draft.text)
    }

    @Test fun pendingAndOversizeDraftsAreNeverMutated() {
        for ((kind, limit) in listOf("standard" to 3000, "long" to 20000)) {
            val draft = StudioDraft(kind = kind, text = "hello", awaitingReceipt = true)
            assertFalse(draft.applyTranslation(draft.textRevision, "你好"))
            draft.awaitingReceipt = false
            assertFalse(draft.applyTranslation(draft.textRevision, "😀".repeat(limit + 1)))
            assertEquals("hello", draft.text)
            assertTrue(draft.applyTranslation(draft.textRevision, "😀".repeat(limit)))
            assertEquals("hello", draft.translationSource)
        }
    }
}
