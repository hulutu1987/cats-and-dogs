package com.example.catsdogs

import org.json.JSONArray
import org.json.JSONObject

internal const val MAX_POST_MEDIA = 9
internal const val TITLE_LIMIT = 80
internal const val LEAD_LIMIT = 240

internal enum class ShortLayout(val key: String, val label: String, val columns: Int, val capacity: Int) {
    FOUR("grid4", "4 格", 2, 4),
    SIX("grid6", "6 格", 3, 6),
    NINE("grid9", "9 格", 3, 9),
    STRIP("horizontal", "横排", 1, MAX_POST_MEDIA);

    companion object {
        fun parse(layout: String, size: Int) = entries.find { it.key == layout } ?: when {
            size <= 4 -> FOUR
            size <= 6 -> SIX
            else -> NINE
        }
    }
}

// The wire order starts with the cover. Every subsequent item belongs to a
// paragraph boundary. A missing anchor follows the end as the author types.
internal fun paragraphCount(text: String) = text.count { it == '\n' } + 1
internal fun paragraphAt(text: String, cursor: Int): Int {
    val cut = cursor.coerceIn(0, text.length)
    if (cut == 0) return 0
    return paragraphCount(text.substring(0, cut)) - if (text[cut - 1] == '\n') 1 else 0
}

internal data class ArticleBlock(val prose: String = "", val mediaIndex: Int = -1)

internal fun articleBlocks(text: String, anchors: List<Int?>): List<ArticleBlock> = buildList {
    val lines = text.split('\n')
    val byLine = anchors.indices.groupBy { (anchors[it] ?: lines.size).coerceIn(0, lines.size) }
    var from = 0
    for (to in byLine.keys.sorted()) {
        if (to > from) add(ArticleBlock(prose = lines.subList(from, to).joinToString("\n")))
        for (index in byLine.getValue(to)) add(ArticleBlock(mediaIndex = index))
        from = to
    }
    if (from < lines.size) add(ArticleBlock(prose = lines.subList(from, lines.size).joinToString("\n")))
}

internal val StudioDraft.article get() = kind == "long" && !repost
internal val StudioDraft.cover get() = media.firstOrNull()?.takeIf { article && coverSelected && it.kind == "image" }
internal val StudioDraft.bodyStart get() = if (cover != null) 1 else 0
internal val StudioDraft.freeSlots get() = (MAX_POST_MEDIA - media.size - if (article && cover == null) 1 else 0).coerceAtLeast(0)

internal fun StudioDraft.articleError(): String? {
    if (!article) return null
    val heading = articleTitle.trim()
    val lead = articleLead.trim()
    return when {
        cover == null -> "请选择长文封面"
        heading.isEmpty() -> "请填写长文标题"
        heading.codePointCount(0, heading.length) > TITLE_LIMIT || '\n' in heading || '\r' in heading -> "标题须为单行，最多 80 字"
        lead.isEmpty() -> "请填写长文前文"
        lead.codePointCount(0, lead.length) > LEAD_LIMIT -> "前文最多 240 字"
        text.isBlank() -> "请填写长文正文"
        else -> null
    }
}

internal fun StudioDraft.setCover(index: Int) {
    require(article && index in media.indices && media[index].kind == "image")
    // Keep the previous cover in the body when choosing a different attachment.
    media.add(0, media.removeAt(index).copy(paragraph = null))
    coverSelected = true
}

internal fun StudioDraft.moveMedia(from: Int, to: Int): Boolean {
    if (awaitingReceipt || from == to || from !in bodyStart until media.size || to !in bodyStart until media.size) return false
    val anchors = if (article) media.map { it.paragraph } else null
    media.add(to, media.removeAt(from))
    if (!article) {
        if (from == 0 || to == 0) coverSelected = false
        if (layout == "grid" || layout == "stack") layout = ShortLayout.FOUR.key
    }
    // In articles the slots represent body positions, not properties of a photo.
    if (anchors != null) for (i in minOf(from, to)..maxOf(from, to)) {
        media[i] = media[i].copy(paragraph = anchors[i])
    }
    return true
}

internal fun StudioDraft.sortArticleMedia() {
    if (article) media.subList(bodyStart, media.size).sortBy { it.paragraph ?: Int.MAX_VALUE }
}

internal fun StudioDraft.publicAnchors(): List<Int> {
    val end = paragraphCount(text.trim())
    val skipped = text.takeWhile { it.isWhitespace() }.count { it == '\n' }
    return media.drop(bodyStart).map { item ->
        item.paragraph?.let { n -> (n - skipped).coerceIn(0, end) } ?: end
    }
}

internal fun StudioDraft.writePresentation(target: JSONObject) {
    if (repost) return
    target.put("kind", kind)
    target.put("placement", if (article) "after" else placement)
    target.put("layout", if (article) "stack" else layout)
    if (article) {
        target.put("articleTitle", articleTitle.trim())
        target.put("articleLead", articleLead.trim())
        target.put("mediaParagraphs", JSONArray(publicAnchors()))
    }
}
