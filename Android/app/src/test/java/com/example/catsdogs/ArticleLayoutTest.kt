package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class ArticleLayoutTest {
    private val cover = Attachment("image", remoteId="cover")
    private val image = Attachment("image", remoteId="1", paragraph = 0)
    private val video = Attachment("video", remoteId="2", paragraph = 2)
    private val tail = Attachment("image", remoteId="3")
    private fun article() = StudioDraft(
        kind = "long", text = "A\nB\nC", articleTitle = "猫狗", articleLead = "相遇",
        media = mutableListOf(cover, image, video, tail), coverSelected = true
    )

    @Test fun supportedLayoutsKeepEveryPhotoAndLegacyAutoSelectsACapacity() {
        assertEquals(listOf("grid4","grid6","grid9","horizontal"), ShortLayout.entries.map { it.key })
        assertEquals(listOf(2,3,3), ShortLayout.entries.take(3).map { it.columns })
        assertEquals(listOf(4,6,9), ShortLayout.entries.take(3).map { it.capacity })
        val items = (0 until MAX_POST_MEDIA).toList()
        for (style in ShortLayout.entries) {
            assertEquals(items, items.chunked(style.capacity).flatMap { it.chunked(style.columns) }.flatten())
            assertEquals(style, ShortLayout.parse(style.key, MAX_POST_MEDIA))
        }
        assertEquals(ShortLayout.FOUR, ShortLayout.parse("grid", 3))
        assertEquals(ShortLayout.SIX, ShortLayout.parse("grid", 6))
        assertEquals(ShortLayout.NINE, ShortLayout.parse("grid", 8))
    }

    @Test fun changingShortOrderIsInsertionAndCannotMoveOutsideTheDraft() {
        val doc = StudioDraft(media = mutableListOf(image, video, tail))
        assertTrue(doc.moveMedia(2,0))
        assertEquals(listOf(tail, image, video), doc.media)
        assertFalse(doc.moveMedia(0,0))
        assertFalse(doc.moveMedia(3,0))
        assertFalse(doc.moveMedia(0,-1))
        assertTrue(doc.moveMedia(0,2))
        assertEquals(listOf(image,video,tail), doc.media)
    }

    @Test fun coverIsRequiredAndSeparateFromBody() {
        val doc = article()
        assertNull(doc.articleError())
        assertEquals(5, doc.freeSlots)
        doc.coverSelected = false
        assertNull(doc.cover)
        assertEquals(4, doc.freeSlots)
        assertNotNull(doc.articleError())
        assertThrows(IllegalArgumentException::class.java) { doc.setCover(2) }
        doc.setCover(1)
        assertEquals("1", doc.cover?.remoteId)
        assertEquals(4, doc.media.size)
        assertTrue(cover in doc.media)
        assertFalse(doc.moveMedia(1,0))
        assertFalse(doc.moveMedia(0,1))
        doc.media.addAll(List(5) { tail })
        assertEquals(0, doc.freeSlots)
        doc.kind = "standard"
        assertFalse(doc.article)
        assertNull(doc.cover)
        assertEquals(0, doc.bodyStart)
    }

    @Test fun articleValidationAndDraftRetention() {
        val doc = StudioDraft(kind = "long", articleTitle = "只有标题")
        assertTrue(doc.hasContent)
        val valid = article()
        assertNotNull(valid.copy(articleTitle="  ").articleError())
        assertNotNull(valid.copy(articleTitle="a\nb").articleError())
        assertNotNull(valid.copy(articleLead="").articleError())
        assertNotNull(valid.copy(text="\n").articleError())
        assertNotNull(valid.copy(articleTitle="a".repeat(81)).articleError())
        assertNotNull(valid.copy(articleLead="a".repeat(241)).articleError())
        assertNull(valid.copy(kind = "standard", articleTitle="", text="").articleError())
        assertNull(valid.copy(repost=true, articleTitle="", text="").articleError())
        assertNull(valid.copy(articleTitle="猫".repeat(80), articleLead = "狗".repeat(240)).articleError())
        assertEquals("🐾猫", limitedInsertion("🐾猫🐾", 2))
        assertEquals("", limitedInsertion("🐾", 0))
    }

    @Test fun paragraphTargetsAreStableDuringMovesWithVideoAndDuplicatePositions() {
        val doc = article()
        assertTrue(doc.moveMedia(1, 3))
        assertEquals(listOf("cover","2","3","1"), doc.media.map { it.remoteId })
        assertEquals(listOf(null,0,2,null), doc.media.map { it.paragraph })
        doc.media[1] = doc.media[1].copy(paragraph = 2)
        doc.sortArticleMedia()
        assertEquals(listOf("cover","2","3","1"), doc.media.map { it.remoteId })
        doc.media[3] = doc.media[3].copy(paragraph = 0)
        doc.sortArticleMedia()
        assertEquals(listOf("cover","1","2","3"), doc.media.map { it.remoteId })
    }

    @Test fun anchorsRespectLeadingTrailingAndAdjacentMedia() {
        val blocks = articleBlocks("一\n二\n三", listOf(0,2,2,55,null))
        assertEquals(listOf(
            ArticleBlock(mediaIndex = 0), ArticleBlock(prose = "一\n二"),
            ArticleBlock(mediaIndex = 1), ArticleBlock(mediaIndex = 2),
            ArticleBlock(prose = "三"), ArticleBlock(mediaIndex = 3), ArticleBlock(mediaIndex = 4)
        ), blocks)
        assertEquals(listOf(ArticleBlock("旧稿\n保留")), articleBlocks("旧稿\n保留", emptyList()))
        assertEquals(0, paragraphAt("A\nB", 0))
        assertEquals(1, paragraphAt("A\nB", 1))
        assertEquals(1, paragraphAt("A\nB", 2))
        assertEquals(2, paragraphAt("A\nB", 3))
        assertEquals(2, paragraphAt("A\n\nB", 3))
    }

    @Test fun rotatingAndFlippingPreserveCropAndAspectPresets() {
        val crop = Crop(.125f,.25f,.75f,.875f)
        assertEquals(crop, crop.rotate().rotate().rotate().rotate())
        assertEquals(crop, crop.mirror().mirror())
        for (source in listOf(.4f,1f,2f)) for (target in listOf(1f,.8f,16f/9)) {
            val center = Crop.preset(source,target)
            val actual = source * (center.right-center.left)/(center.bottom-center.top)
            assertEquals(target, actual, .0001f)
        }
    }

    @Test fun draggingCropNeverCreatesAnEmptyOrOutOfBoundsImage() {
        var rect = Crop()
        for (x in -1..1) for (y in -1..1) for (dx in -3..3) for (dy in -3..3) {
            rect = rect.reshape(dx / 2f, dy / 2f, x, y).move(dy.toFloat(), dx.toFloat())
            assertTrue(rect.left >= 0 && rect.left < rect.right && rect.right <= 1)
            assertTrue(rect.top >= 0 && rect.top < rect.bottom && rect.bottom <= 1)
        }
    }

    @Test fun publicAnchorsTrackTrimmedParagraphsAndDoNotSerializeTheCover() {
        val doc = article()
        doc.text = "  \nA\nB\nC \n\n "
        assertEquals(listOf(0,1,3), doc.publicAnchors())
        doc.text = "x\n"
        assertEquals(listOf(0,1,1), doc.publicAnchors())
        doc.text = "\n\nx"
        assertEquals(listOf(0,0,1), doc.publicAnchors())
        doc.awaitingReceipt = true
        assertFalse(doc.moveMedia(1, 2))
    }

    @Test fun oldShortDraftDoesNotChangeItsLayoutUntilMoved() {
        val doc = StudioDraft(layout="grid", media = mutableListOf(image,video))
        assertEquals("grid", doc.layout)
        assertTrue(doc.moveMedia(1, 0))
        assertEquals("grid4", doc.layout)
        assertEquals(listOf(video, image), doc.media)
    }
}
