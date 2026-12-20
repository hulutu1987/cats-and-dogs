package com.example.catsdogs

import java.io.IOException
import org.json.JSONObject

/** Compare only consecutive revisions of the same page. Counts exclude this
 * account's vote, which has its own immediate feedback and must never echo. */
internal class ReceivedReactions {
    private var previous = mutableMapOf<Pair<String, Pet>, Int>()
    private var current = mutableMapOf<Pair<String, Pet>, Int>()

    fun beginPage(automatic: Boolean) {
        previous = if (automatic) current else mutableMapOf()
        current = mutableMapOf()
    }

    fun observe(path: String, pet: Pet, count: Int, selected: Int): Boolean {
        val key = path to pet
        val others = count - if (selected == pet.value) 1 else 0
        val before = current.put(key, others) ?: previous.remove(key) ?: return false
        return others > before
    }
}

/** Only the exact on-screen item can advance over its own confirmed reaction. */
internal class ReactionReceipt private constructor(
    val selected: Int, val cat: Int, val dog: Int,
    private val base: Long?, private val revision: Long?
) {
    fun updatedRevision(page: String, current: Long, attached: Boolean): Long? {
        if (page !in setOf("feed", "mine", "post") || !attached || current < 0) return null
        if (base != current || revision == null || revision < current) return null
        return revision
    }

    companion object {
        private fun revision(value: Any?): Long? = when (value) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }

        fun checked(id: String, desired: Int, received: String, selected: Any?,
                    cat: Any?, dog: Any?, base: Any?, version: Any?): ReactionReceipt? {
            if (id.isEmpty() || id != received || desired !in -1..1 || selected != desired) return null
            if (cat !is Int || dog !is Int || cat < 0 || dog < 0) return null
            if ((desired == 1 && cat == 0) || (desired == -1 && dog == 0)) return null
            return ReactionReceipt(desired, cat, dog, revision(base), revision(version))
        }

        fun read(id: String, desired: Int, obj: JSONObject): ReactionReceipt =
            checked(id, desired, obj.string("id"), obj.opt("myReaction"), obj.opt("likes"), obj.opt("dislikes"),
                obj.opt("reactionBaseRevision"), obj.opt("reactionRevision"))
                ?: throw IOException("暂未确认点赞结果，请刷新后查看。")
    }
}
