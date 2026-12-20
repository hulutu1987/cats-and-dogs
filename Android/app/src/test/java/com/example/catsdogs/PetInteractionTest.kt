package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class PetInteractionTest {
    @Test fun remoteReactionPulsesOnlyTheIncreasingCounterOnce() {
        val history = ReceivedReactions()
        fun counts(cat: Int, dog: Int) = listOf(
            history.observe("/posts/7", Pet.CAT, cat, 0),
            history.observe("/posts/7", Pet.DOG, dog, 0)
        )
        val quiet = listOf(false, false)
        assertEquals(quiet, counts(0, 0))
        history.beginPage(automatic = true)
        assertEquals(listOf(true, false), counts(1, 0))
        assertEquals(quiet, counts(1, 0))
        history.beginPage(automatic = true)
        assertEquals(listOf(false, true), counts(0, 1))
        history.beginPage(automatic = true)
        assertEquals(quiet, counts(0, 0))
    }

    @Test fun myReactionDoesNotEchoButAnotherPersonsSameReactionDoes() {
        val history = ReceivedReactions()
        val path = "/posts/1"
        assertFalse(history.observe(path, Pet.CAT, 0, 0))
        assertFalse(history.observe(path, Pet.DOG, 0, 0))
        history.beginPage(automatic = true)
        assertFalse(history.observe(path, Pet.CAT, 1, 1))
        assertFalse(history.observe(path, Pet.DOG, 0, 1))
        assertTrue(history.observe(path, Pet.CAT, 2, 1))
        history.beginPage(automatic = true)
        assertFalse(history.observe(path, Pet.CAT, 1, -1))
        assertFalse(history.observe(path, Pet.DOG, 1, -1))
        assertFalse(history.observe(path, Pet.DOG, 0, 0))
    }

    @Test fun freshContentAndNavigationCannotReuseReactionHistory() {
        val history = ReceivedReactions()
        val post = "/posts/8"
        val comment = "/posts/8/comments/8"
        assertFalse(history.observe(post, Pet.DOG, 1, 0))
        history.beginPage(automatic = true)
        assertFalse(history.observe(comment, Pet.DOG, 3, 0))
        assertTrue(history.observe(post, Pet.DOG, 2, 0))
        history.beginPage(automatic = false)
        assertFalse(history.observe(comment, Pet.DOG, 4, 0))
        history.beginPage(automatic = true)
        assertFalse(history.observe(post, Pet.DOG, 5, 0))
        assertTrue(history.observe(comment, Pet.DOG, 5, 0))
    }

    @Test fun signsAndStoredCountersKeepTheirWireMeaning() {
        assertEquals(1, Pet.CAT.value)
        assertEquals(-1, Pet.DOG.value)
        assertEquals("likes", Pet.CAT.field)
        assertEquals("dislikes", Pet.DOG.field)
        assertEquals("猫猫赞", Pet.fromNotice("like")?.title)
        assertEquals("狗狗赞", Pet.fromNotice("dislike")?.title)
        assertNull(Pet.fromNotice("repost"))
    }

    @Test fun eachTapSelectsSwitchesOrCancels() {
        for (pet in Pet.entries) for (current in -1..1) {
            val next = pet.next(current)
            assertEquals(if (current == pet.value) 0 else pet.value, next)
            val before = 2
            val total = Pet.entries.sumOf { it.previewCount(before, current, next) }
            assertEquals(4 - (if (current != 0) 1 else 0) + (if (next != 0) 1 else 0), total)
        }
    }

    @Test fun switchingToDogRemovesOneCatWithoutSubtractingFromTheTotal() {
        assertEquals(1, Pet.CAT.previewCount(2, 1, -1))
        assertEquals(2, Pet.DOG.previewCount(1, 1, -1))
        assertEquals(0, Pet.CAT.previewCount(0, 1, 0))
        assertEquals(Int.MAX_VALUE, Pet.DOG.previewCount(Int.MAX_VALUE, 0, -1))
    }

    @Test fun emptySamplesHaveNeutralExplorationOnly() {
        assertEquals("探索中", PetAffinity.validated(50,50,0,"exploring")?.title)
        assertNull(PetAffinity.validated(50,50,0,"balanced"))
        assertNull(PetAffinity.validated(70,30,0,"exploring"))
        assertEquals("探索中", PetAffinity.validated(100,0,1,"exploring")?.title)
        assertEquals("探索中", PetAffinity.validated(50,50,2,"exploring")?.title)
        assertNull(PetAffinity.validated(60,40,6,"exploring"))
    }

    @Test fun serviceCampsAndPercentagesArePresentedVerbatim() {
        assertEquals("猫狗均衡", PetAffinity.validated(48,52,25,"balanced")?.title)
        assertEquals("猫系 · 安静观察", PetAffinity.validated(83,17,6,"cat")?.title)
        assertEquals("狗系 · 热情交流", PetAffinity.validated(0,100,5,"dog")?.title)
        assertEquals(3, PetAffinity.validated(67,33,3,"cat")?.samples)
    }

    @Test fun invalidAffinityNeverInventsAnInterest() {
        assertNull(PetAffinity.validated(-1,101,9,"dog"))
        assertNull(PetAffinity.validated(30,40,9,"dog"))
        assertNull(PetAffinity.validated(50,50,-1,"balanced"))
        assertNull(PetAffinity.validated(50,50,12,"unknown"))
    }

    @Test fun trendPairRequiresBothIntegersAndSomeActualActivity() {
        assertEquals("猫猫赞 1，狗狗赞 0", PetCounts.read(1,0)?.spoken)
        assertEquals("猫猫赞 0，狗狗赞 1", PetCounts.read(0,1)?.spoken)
        assertEquals(4, PetCounts.read(3,4)?.dog)
        assertNull(PetCounts.read(0,0))
        for (value in listOf(null,-1,"0",0.0,0.9,Int.MAX_VALUE.toLong()+1,true)) {
            assertNull(PetCounts.read(3,value))
            assertNull(PetCounts.read(value,3))
        }
    }

    @Test fun advanceOnlyTheConfirmedScreenAndOnlyFromItsExactRevision() {
        val receipt = ReactionReceipt.checked("4",1,"4",1,2,1,10,12L)!!
        assertEquals(12L, receipt.updatedRevision("feed",10,true))
        assertEquals(12L, receipt.updatedRevision("post",10,true))
        assertNull(receipt.updatedRevision("feed",11,true))
        assertNull(receipt.updatedRevision("post",10,false))
        for (screen in listOf("notices","me","author","search","trends","studio")) {
            assertNull(receipt.updatedRevision(screen,10,true))
        }
    }

    @Test fun mismatchedServerReactionResponsesDoNotAdvanceTheScreen() {
        assertNull(ReactionReceipt.checked("4",1,"5",1,2,1,10,12))
        assertNull(ReactionReceipt.checked("4",-1,"4",1,2,1,10,12))
        assertNull(ReactionReceipt.checked("4",1,"4",1,0,1,10,12))
        assertNull(ReactionReceipt.checked("4",1,"4",1,2,null,10,12))
        assertNull(ReactionReceipt.checked("4",1,"4",1,2,-1,10,12))
        assertNull(ReactionReceipt.checked("4",1,"4",1,2,1,10,9)?.updatedRevision("post",10,true))
        val legacy = ReactionReceipt.checked("4",0,"4",0,0,1,null,null)!!
        assertNull(legacy.updatedRevision("feed",0,true))
    }

    @Test fun scoreExplanationFallsBackWhenTheServerDoesNotKnowBothEndorsements() {
        val explanation = "猫猫赞和狗狗赞同分"
        assertEquals(explanation, scoreExplanation(explanation))
        assertTrue(scoreExplanation("旧说明").contains("暂未提供"))
    }
}
