package com.example.catsdogs

import java.text.Normalizer
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject

internal const val SEARCH_LIMIT = 120

internal fun postQuery(input: String): String = limitedInsertion(input, SEARCH_LIMIT)
    .trim().takeIf { text -> text.any { !it.isWhitespace() && it != '#' && it != '＃' } }.orEmpty()

/** The rank and heat always come from this account's visible, unmodified public board. */
internal data class SearchTopic(val name: String, val score: Double, val rank: Int) {
    val tag get() = "#$name#"
}

internal class SearchTopics(board: List<SearchTopic>, suggestedNames: List<String>) {
    private val ranked = board.filter { it.name.isNotBlank() && it.score.isFinite() && it.score >= 0 }
        .distinctBy { normalized(it.name) }
    private val personalized = ranked.associateBy { normalized(it.name) }.let { visible ->
        suggestedNames.mapNotNull { visible[normalized(it)] }.distinct()
    }
    val hot = ranked.take(5)
    private val candidates = (personalized + ranked).distinct()
    val suggested = candidates.take(3)
    val prompt get() = suggested.firstOrNull()

    /** Match short omissions and a single misspelled character, without moving the public ranks. */
    fun related(query: String): List<SearchTopic> {
        val terms = normalized(query).split(' ').filter { it.isNotEmpty() }.map { it.codePoints().toArray() }
        if (terms.isEmpty()) return emptyList()
        return candidates.mapNotNull { topic ->
            val text = normalized(topic.name).filterNot { it == ' ' }.codePoints().toArray()
            var penalty = 0
            for (term in terms) penalty += match(text, term) ?: return@mapNotNull null
            topic to penalty
        }.sortedBy { it.second }.take(3).map { it.first }
    }

    companion object {
        val empty = SearchTopics(emptyList(), emptyList())

        fun parse(response: JSONObject): SearchTopics {
            fun JSONArray?.entries() = (0 until (this?.length() ?: 0)).mapNotNull { index ->
                this?.optJSONObject(index)?.let { row ->
                    SearchTopic(row.string("topic").trim(), row.optDouble("score"), index + 1)
                }
            }
            val board = response.optJSONArray("items").entries()
            return SearchTopics(board, response.optJSONArray("searchSuggestions").entries().map { it.name })
        }

        private fun normalized(value: String) =
            Normalizer.normalize(value, Normalizer.Form.NFKC).lowercase(Locale.ROOT)
                .replace("#", "").map { if (it.isWhitespace()) ' ' else it }.joinToString("").trim()

        private fun match(text: IntArray, term: IntArray): Int? {
            if (term.size > text.size + 1) return null
            if (text.contentEquals(term)) return 0
            var best: Int? = null
            for (start in text.indices) {
                var prefix = 0
                while (prefix < term.size && start + prefix < text.size && text[start + prefix] == term[prefix]) prefix++
                if (prefix == term.size) return 1

                if (term.size >= 2 && prefix > 0) {
                    var matched = prefix
                    var end = start + prefix
                    while (end < text.size && matched < term.size && end - start - matched <= 2) {
                        if (text[end++] == term[matched]) matched++
                    }
                    if (matched == term.size) best = 2
                }
                if (term.size >= 4 && best == null) {
                    fun tail(offset: Int, remaining: Int): Boolean {
                        if (offset + term.size - remaining > text.size) return false
                        for (i in remaining until term.size) {
                            if (text[offset + i - remaining] != term[i]) return false
                        }
                        return true
                    }
                    val cut = start + prefix
                    if (tail(cut, prefix + 1) || tail(cut + 1, prefix) || tail(cut + 1, prefix + 1)) best = 3
                }
            }
            return best
        }
    }
}

/** A request is scoped to a single screen. Reject slow results even when the same query is retyped. */
internal class SearchRequests {
    private var generation = 0L
    fun next(): Long = ++generation
    fun accepts(ticket: Long) = ticket == generation
}
