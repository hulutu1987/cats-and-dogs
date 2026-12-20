package com.example.catsdogs

import java.text.Normalizer
import java.util.Locale

private val marks = Regex("\\p{M}+")
private val separators = Regex("[^\\p{L}\\p{N}]+")
private fun fold(value: String) =
    marks.replace(Normalizer.normalize(value, Normalizer.Form.NFKD), "").lowercase(Locale.ROOT)

/** Compute phonetic keys once on a worker, never during typing. */
internal class ConnectionIndex(val id: String, name: String, latin: String) : Comparable<ConnectionIndex> {
    private val direct = fold(name)
    private val spelling: String
    private val initials: String
    val section: Char

    init {
        // Match iOS: punctuation separates words, and equal spellings use numeric user IDs.
        val words = separators.split(fold(latin)).filter { it.isNotEmpty() }
        spelling = words.joinToString("")
        initials = words.joinToString("") { it.substring(0, it.offsetByCodePoints(0, 1)) }
        section = spelling.firstOrNull()?.takeIf { it in 'a'..'z' }?.uppercaseChar() ?: '#'
    }

    override fun compareTo(other: ConnectionIndex) =
        compareValuesBy(this, other, { it.section == '#' }, { it.section }, { it.spelling },
            { it.id.toLongOrNull() }, { it.id })

    companion object {
        fun matching(query: String): (ConnectionIndex) -> Boolean {
            val needle = fold(query.trim())
            val letters = separators.replace(needle, "")
            return { key ->
                needle.isEmpty() || key.direct.contains(needle) || key.id.contains(needle) ||
                    (letters.isNotEmpty() && (key.spelling.contains(letters) || key.initials.contains(letters)))
            }
        }
    }
}

internal fun followCaption(following: Boolean, followed: Boolean) = when {
    following && followed -> "互相关注"
    following -> "已关注"
    followed -> "回关"
    else -> "关注"
}

// ICU Transliterator became a public Android API in 29. Supply searchable
// syllables for the common CJK blocks on Android 9 without a network lookup.
internal class LegacyHanIndex(raw: String) {
    private val syllables = raw.split(' ')
    fun transliterate(name: String): String = buildString {
        for (c in name) {
            val syllable = syllables.getOrNull(c.code - 0x3400)
            if (syllable == null || syllable == "-") append(c)
            else append(' ').append(syllable).append(' ')
        }
    }
}
