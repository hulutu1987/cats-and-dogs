package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class StickerCodesTest {
    @Test fun sharedWireCodesMatchBothPacksAndLeaveOtherTextAlone() {
        val moods = listOf("开心","大笑","比心","害羞","得意","委屈","生气","震惊","疑问","困了","加油","再见")
        val codes = listOf("猫猫", "狗狗").flatMap { pet -> moods.map { mood -> "[$pet$mood]" } }
        assertEquals(codes, StickerCodes.byCode.keys.toList())
        assertEquals(codes, StickerCodes.pattern.findAll(codes.joinToString("")).map { it.value }.toList())
        assertFalse(StickerCodes.pattern.containsMatchIn("猫猫开心 [猫猫你好] [狗狗开心 [小狗大笑]"))
    }

    @Test fun preserveCodesInTranslationAndWritingTools() {
        val source = "## hi [猫猫比心]there**[狗狗开心]**"
        assertEquals("## HI [猫猫比心]THERE**[狗狗开心]**", transformPostText(source) {
            assertFalse(it.contains('['))
            it.uppercase()
        })
        assertTrue(postLiterals.replace("[猫猫困了] [狗狗加油]", "").isBlank())
    }

    @Test fun respectsCaretAndReversedSelectionsAcrossAdjacentStickers() {
        val value = "🐾[猫猫比心][狗狗大笑]!"
        assertEquals(2 until 2, StickerCodes.selection(value,2,2))
        assertEquals(8 until 8, StickerCodes.selection(value,4,4))
        assertEquals(8 until 8, StickerCodes.selection(value,8,8))
        assertEquals(2 until 14, StickerCodes.selection(value,10,5))
        assertEquals(8 until 14, StickerCodes.selection(value,14,8))
        assertEquals(value.length until value.length, StickerCodes.selection(value,-1,-1))
    }

    @Test fun onlyOneToThreeAdjacentStickersUseTheLargeSizes() {
        val cat = "[猫猫疑问]"
        val dog = "[狗狗开心]"
        assertEquals(104, StickerCodes.standaloneSizeDp(cat))
        assertEquals(80, StickerCodes.standaloneSizeDp(cat + dog))
        assertEquals(62, StickerCodes.standaloneSizeDp(dog + cat + dog))
        assertNull(StickerCodes.standaloneSizeDp(cat.repeat(4)))
        assertNull(StickerCodes.standaloneSizeDp(cat + " " + dog))
        assertNull(StickerCodes.standaloneSizeDp("Hi" + cat))
        assertNull(StickerCodes.standaloneSizeDp(cat, compact = true))
    }

    @Test fun extractsDraftTitlesWithoutSplittingStickersOrEmoji() {
        assertEquals("Hi…", StickerCodes.excerpt("Hi[猫猫大笑]more", 5))
        assertEquals("Hi[猫猫大笑]…", StickerCodes.excerpt("Hi[猫猫大笑]more", 8))
        assertEquals("Hi…", StickerCodes.excerpt("Hi🐾more", 3))
    }

    @Test fun limitsUseCodePointsAndIncludeThePersistedDelimiters() {
        val code = "[狗狗开心]"
        for (limit in listOf(1000, 3000, 20000)) {
            val value = "😀".repeat(limit - 6)
            assertTrue(StickerCodes.fits(value, 0 until 0, code, limit))
            assertFalse(StickerCodes.fits(value + "A", 0 until 0, code, limit))
            assertTrue(StickerCodes.fits(value + "A", 0 until 2, code, limit))
        }
    }
}
