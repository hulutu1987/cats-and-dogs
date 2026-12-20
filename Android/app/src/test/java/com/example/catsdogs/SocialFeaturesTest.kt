package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class SocialFeaturesTest {
    private val blueberry = ConnectionIndex("201", "蓝莓", "lán méi")
    private val chestnut = ConnectionIndex("107", "栗子", "lì zi")
    private val elise = ConnectionIndex("17", "Élise", "Élise")

    @Test fun alphabeticalSectionsUsePinyinWithoutAccentsAndPutSymbolsLast() {
        val data = listOf(
            ConnectionIndex("3", "007", "007"),
            chestnut, ConnectionIndex("8", "zoo", "zoo"), elise,
            ConnectionIndex("6", "Ａda", "Ａda"), blueberry
        ).sorted()
        assertEquals(listOf("6", "17", "201", "107", "8", "3"), data.map { it.id })
        assertEquals("AELLZ#", data.joinToString("") { it.section.toString() })
    }

    @Test fun searchAcceptsSubstringsPinyinInitialsCaseAndIds() {
        val people = listOf(chestnut, blueberry, elise)
        fun ids(q: String) = people.filter { ConnectionIndex.matching(q)(it) }.map { it.id }
        for (q in listOf("蓝", "莓", "LANMEI", "LÁN Méi", "lm", "２０１")) assertEquals(listOf("201"), ids(q))
        assertEquals(listOf("107"), ids("lz"))
        assertEquals(listOf("17"), ids("eLi"))
        assertTrue(ids("123456").isEmpty())
        assertEquals(3, ids("").size)
    }

    @Test fun symbolsSeparatePhoneticWordsAndStillMatchAsLiteralQueries() {
        val orange = ConnectionIndex("3", "🍊橙子", "🍊chéng zi")
        val alice = ConnectionIndex("11", "Alice-Bob", "Alice-Bob")
        val cat = ConnectionIndex("44", "🐈", "🐈")
        assertEquals('C', orange.section)
        assertEquals('#', cat.section)
        assertTrue(ConnectionIndex.matching("🍊")(orange))
        assertFalse(ConnectionIndex.matching("🍊")(alice))
        assertTrue(ConnectionIndex.matching("cz")(orange))
        assertTrue(ConnectionIndex.matching("ab")(alice))
        assertTrue(ConnectionIndex.matching("alicebob")(alice))
        assertTrue(ConnectionIndex.matching(" Alice.Bob ")(alice))
        assertFalse(ConnectionIndex.matching("-")(orange))
        assertTrue(ConnectionIndex.matching("-")(alice))
    }

    @Test fun identicalSpellingsSortByNumericUserIdAcrossScripts() {
        val entries = listOf(
            ConnectionIndex("10", "安安", "ān ān"),
            ConnectionIndex("2", "岸岸", "àn àn"),
            ConnectionIndex("12", "An-An", "An-An")
        )
        assertEquals(listOf("2", "10", "12"), entries.sorted().map { it.id })
    }

    @Test fun androidNineHasAnOfflinePinyinFallback() {
        val index = LegacyHanIndex(java.io.File("src/main/assets/han-search.txt").readText())
        val name = "蓝莓 Cat"
        val key = ConnectionIndex("14", name, index.transliterate(name))
        assertEquals('L', key.section)
        assertTrue(ConnectionIndex.matching("lanmeicat")(key))
        assertTrue(ConnectionIndex.matching("LMC")(key))
        assertTrue(ConnectionIndex.matching("莓")(key))
        assertEquals("🐈", index.transliterate("🐈"))
    }

    @Test fun repeatedNamesRemainDistinctAndUseStableNumericIdOrder() {
        val names = listOf("32", "3", "100", "7").map { ConnectionIndex(it, "Jules", "jules") }
        assertEquals(listOf("3", "7", "32", "100"), names.sorted().map { it.id })
    }

    @Test fun followAndFollowBackReflectBothEdges() {
        assertEquals("关注", followCaption(false, false))
        assertEquals("回关", followCaption(false, true))
        assertEquals("已关注", followCaption(true, false))
        assertEquals("互相关注", followCaption(true, true))
    }

    @Test fun connectionReportOmitsUnrelatedTokensAndPostIds() {
        assertEquals(mapOf("userId" to "2", "reason" to "骚扰"), ReportTarget.connection("2").submission("骚扰", ""))
        assertThrows(IllegalArgumentException::class.java) { ReportTarget.connection(" ") }
    }

    @Test fun previewUsesThePosterAndNeverHandsVideoBytesToTheImageDecoder() {
        assertEquals("small", RepostCover.select(false, "small", "full").path)
        assertEquals("full", RepostCover.select(false, "", "full").path)
        assertEquals("poster", RepostCover.select(true, "poster", "movie").path)
        val movie = RepostCover.select(true, "", "movie")
        assertTrue(movie.path.isEmpty())
        assertTrue(movie.hasMedia)
        assertFalse(RepostCover.select(false, "", "").hasMedia)
    }

    @Test fun boardsHaveDistinctWireKeysAndPetStyles() {
        assertEquals(listOf("items", "cats", "dogs", "shortPosts", "longPosts"), TrendBoard.entries.map { it.key })
        assertNull(TrendBoard.ALL.pet)
        assertEquals(listOf(TrendBoard.SHORT, TrendBoard.LONG), TrendBoard.entries.filter { it.ranksPosts })
        assertEquals(Pet.CAT, TrendBoard.CATS.pet)
        assertEquals(Pet.DOG, TrendBoard.DOGS.pet)
    }

    private val original = RepostSource("8", "", "public", "published", false)

    @Test fun unrelatedRevisionRevalidatesTheSameRepostWithoutResettingItsEditor() {
        val session = RepostReview(original)
        assertTrue(session.canSend)
        assertFalse(session.dirty)
        val check = session.beginCheck()
        assertTrue(session.dirty)
        assertFalse(session.canSend)
        assertTrue(session.complete(check, original.copy()))
        assertTrue(session.canSend)
        // The underlying timeline still needs to refresh after dismissal.
        assertTrue(session.dirty)
    }

    @Test fun inaccessiblePrivatePendingOrAiSourceCannotReenableSharing() {
        for (response in listOf(null, original.copy(visibility = "private"),
            original.copy(moderation = "pending"), original.copy(moderation = ""),
            original.copy(prohibited = true), original.copy(id = "4"), original.copy(originalId = "7"))) {
            val session = RepostReview(original)
            assertTrue(session.complete(session.beginCheck(), response))
            assertFalse(session.canSend)
        }
    }

    @Test fun stalePreviewReplyCannotOverrideANewerAccessCheck() {
        val source = original.copy(originalId = "2")
        val session = RepostReview(source)
        val first = session.beginCheck()
        val second = session.beginCheck()
        assertTrue(session.complete(second, null))
        assertFalse(session.complete(first, source))
        assertFalse(session.canSend)
        assertTrue(session.complete(session.beginCheck(), source))
        assertFalse(session.complete(second, null))
        assertTrue(session.canSend)
    }

    @Test fun changesToPermissionsInvalidateImmediatelyButNormalVotesDoNot() {
        assertFalse(trendSnapshotRevoked("ab", "ab", true))
        assertTrue(trendSnapshotRevoked("ab", "bc", false))
        assertTrue(trendSnapshotRevoked("ab", "", false))
        assertTrue(trendSnapshotRevoked("", "bc", false))
        assertTrue(trendSnapshotRevoked("", "", true))
        assertFalse(trendSnapshotRevoked("", "", false))
    }

    @Test fun serverWindowUsesTimeRemainingAndBoundsMalformedMetadata() {
        assertEquals(600_000L, trendDelayMillis(1200, 1800))
        assertEquals(43_000L, trendDelayMillis(1757, 1800))
        assertEquals(1000L, trendDelayMillis(1800, 1800))
        assertEquals(1000L, trendDelayMillis(1810, 1800))
        assertEquals(600_000L, trendDelayMillis(0, 0))
        assertEquals(600_000L, trendDelayMillis(1200, Long.MAX_VALUE))
    }
}
