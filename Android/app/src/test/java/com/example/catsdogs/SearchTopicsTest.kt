package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class SearchTopicsTest {
    private val ranked = listOf("猫咪旅行", "狗狗公园", "晨间散步", "海边日落", "夜晚散步", "Street Photo")
        .mapIndexed { i, name -> SearchTopic(name, 200.5 - i, i + 1) }

    @Test fun personalPromptNeverReordersPublicHotList() {
        val first = SearchTopics(ranked, listOf("晨间散步", "夜晚散步", "狗狗公园"))
        val second = SearchTopics(ranked, listOf("海边日落", "猫咪旅行", "晨间散步"))
        assertEquals("#晨间散步#", first.prompt?.tag)
        assertEquals(198.5, first.prompt!!.score, 0.0)
        assertEquals("#海边日落#", second.prompt?.tag)
        assertEquals(listOf(3, 5, 2), first.suggested.map { it.rank })
        assertEquals(first.hot, second.hot)
        assertEquals(ranked.take(5), first.hot)
    }

    @Test fun absentAndRevokedTopicsCannotBecomeHints() {
        val list = SearchTopics(ranked.drop(1), listOf("猫咪旅行", "隐藏话题", "海边日落", "海边日落"))
        assertEquals(listOf("海边日落", "狗狗公园", "晨间散步"), list.suggested.map { it.name })
        assertTrue(list.related("猫").isEmpty())
        assertNull(SearchTopics(emptyList(), listOf("隐藏话题")).prompt)
        assertTrue(SearchTopics.empty.hot.isEmpty())
        assertEquals(ranked.first(), SearchTopics(ranked, emptyList()).prompt)
    }

    @Test fun hashtagsFullWidthAndReversedTermsMatch() {
        val list = SearchTopics(ranked, listOf("＃ＳＴＲＥＥＴ　photo＃"))
        assertEquals(ranked.last(), list.prompt)
        assertEquals(ranked.last(), list.related("  ＃ＰＨＯＴＯ　strEEt#  ").single())
        assertTrue(list.related("猫 公园").isEmpty())
        assertTrue(list.related("　＃ ＃").isEmpty())
    }

    @Test fun twoGapsAllowedButNotThreeOrUnrelatedSingleLetters() {
        val list = SearchTopics(listOf(SearchTopic("猫🐶🐱行", 8.0, 1), SearchTopic("猫咪去旅行", 4.0, 2)), emptyList())
        assertEquals(listOf(1), list.related("猫行").map { it.rank })
        assertEquals(listOf(1), list.related("🐶行").map { it.rank })
        assertTrue(list.related("🐯").isEmpty())
    }

    @Test fun toleratesOneSubstitutionInsertionOrOmissionInLongQuery() {
        val list = SearchTopics(ranked, emptyList())
        for (query in listOf("猫咪旅型", "猫眯旅行", "猫咪去旅行", "StretPhoto")) {
            assertFalse(query, list.related(query).isEmpty())
        }
        assertTrue(list.related("猫眯旅型").isEmpty())
        assertTrue(list.related("海滨落").isEmpty())
    }

    @Test fun resultsPreferExactThenLiteralThenFuzzyAndLimitToThree() {
        val rows = listOf("猫咪去旅行", "旅行", "今天旅行", "旅游旅行", "猫咪去旅行", "旅途行")
            .mapIndexed { i, name -> SearchTopic(name, 8.0, i + 1) }
        val list = SearchTopics(rows, listOf("旅途行", "今天旅行", "旅游旅行"))
        assertEquals(listOf(2, 3, 4), list.related("旅行").map { it.rank })
        assertEquals(listOf(1, 2, 3, 4, 6), list.hot.map { it.rank })
    }

    @Test fun emptyMarkersAndUnicodeLimitAgreeWithBothBackends() {
        assertEquals("", postQuery(" #   ＃　# "))
        assertEquals("", postQuery("　"))
        assertEquals("#宠物", postQuery(" #宠物   "))
        val full = "🐶".repeat(119) + "猫"
        assertEquals(full, postQuery(full + "猫咪"))
        assertEquals("🐶".repeat(120), postQuery("🐶".repeat(121)))
    }

    @Test fun staleQueriesAndRevokedSuggestionsCannotReturnLate() {
        val guard = SearchRequests()
        val first = guard.next()
        val second = guard.next()
        val third = guard.next()
        assertFalse(guard.accepts(first))
        assertFalse(guard.accepts(second))
        assertTrue(guard.accepts(third))
        guard.next()
        assertFalse(guard.accepts(third))
    }
}
