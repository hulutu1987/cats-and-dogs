package com.example.catsdogs

import com.google.android.gms.tasks.Tasks
import com.google.mlkit.nl.languageid.LanguageIdentification
import java.util.concurrent.TimeUnit

// Preserve literal post formatting when preparing model input.
internal val postLiterals = Regex(listOf(
    StickerCodes.pattern.pattern,
    """```[\s\S]*?```|`[^`\n]+`""",
    """^[ \t]*(?:#{1,3}|>|[-*]|\d+\.)[ \t]+|\*\*""",
    """(?i:https?://|www\.)[^\s<>"“”《》，。！？、]+""",
    """(?<![a-zA-Z0-9._%+-])[a-zA-Z0-9._%+-]{1,64}@[\p{L}\p{M}\p{N}.-]+\.[\p{L}]{2,63}""",
    """(?<![a-zA-Z0-9._-])(?:[a-zA-Z0-9][a-zA-Z0-9-]{0,62}\.)+[a-zA-Z]{2,63}\b(?:[/?#][^\s<>"“”《》，。！？、]*)?""",
    """[#＃][^#＃\s][^#＃\n]{0,79}[#＃](?![\p{L}\p{N}_])|[#＃@＠][\p{L}\p{M}\p{N}_-]+""",
    """\r\n|[\r\n]|\t+| {2,}|[\p{So}\p{Sk}\uFE0F\u200D\u20E3]+"""
).joinToString("|"), RegexOption.MULTILINE)

internal fun transformPostText(source: String, transform: (String) -> String): String = buildString {
    fun copyProse(prose: String) {
        val first = prose.indexOfFirst { !it.isWhitespace() }
        if (first < 0 || prose.none(Char::isLetterOrDigit)) { append(prose); return }
        val end = prose.indexOfLast { !it.isWhitespace() } + 1
        append(prose.substring(0, first))
        append(transform(prose.substring(first, end)).trim())
        append(prose.substring(end))
    }
    var offset = 0
    for (match in postLiterals.findAll(source)) {
        copyProse(source.substring(offset, match.range.first))
        append(match.value)
        offset = match.range.last + 1
    }
    copyProse(source.substring(offset))
}

internal fun localLanguage(text: String): String? {
    val identifier = LanguageIdentification.getClient()
    return try {
        Tasks.await(identifier.identifyLanguage(postLiterals.replace(text, " ").take(1000)), 15, TimeUnit.SECONDS)
            .takeUnless { it.isBlank() || it == "und" }
    } finally { identifier.close() }
}
