package com.example.catsdogs

// These literal codes are also understood by the iOS client. Never localize persisted text.
internal data class Sticker(val pet: String, val mood: String, val drawable: Int) {
    val code = "[$pet$mood]"
}

internal object StickerCodes {
    private val moods = listOf("开心", "大笑", "比心", "害羞", "得意", "委屈", "生气", "震惊", "疑问", "困了", "加油", "再见")
    val pattern = Regex("""\[(?:猫猫|狗狗)(?:${moods.joinToString("|")})\]""")

    // Keep explicit resource references so the optimized Firebase build retains the entire pack.
    private fun pack(pet: String, vararg icons: Int) =
        moods.mapIndexed { index, mood -> Sticker(pet, mood, icons[index]) }

    val cats = pack("猫猫",
        R.drawable.sticker_cat_01, R.drawable.sticker_cat_02, R.drawable.sticker_cat_03, R.drawable.sticker_cat_04,
        R.drawable.sticker_cat_05, R.drawable.sticker_cat_06, R.drawable.sticker_cat_07, R.drawable.sticker_cat_08,
        R.drawable.sticker_cat_09, R.drawable.sticker_cat_10, R.drawable.sticker_cat_11, R.drawable.sticker_cat_12)
    val dogs = pack("狗狗",
        R.drawable.sticker_dog_01, R.drawable.sticker_dog_02, R.drawable.sticker_dog_03, R.drawable.sticker_dog_04,
        R.drawable.sticker_dog_05, R.drawable.sticker_dog_06, R.drawable.sticker_dog_07, R.drawable.sticker_dog_08,
        R.drawable.sticker_dog_09, R.drawable.sticker_dog_10, R.drawable.sticker_dog_11, R.drawable.sticker_dog_12)
    val byCode = (cats + dogs).associateBy { it.code }

    // Selection offsets are UTF-16 positions. A partially selected sticker is replaced as a unit.
    fun selection(text: CharSequence, anchor: Int, focus: Int): IntRange {
        var start = minOf(anchor, focus).let { if (it < 0) text.length else it.coerceAtMost(text.length) }
        var end = maxOf(anchor, focus).coerceIn(start, text.length)
        for (match in pattern.findAll(text)) {
            if (match.range.first >= end) break
            val inside = (match.range.first + 1)..match.range.last
            if (start in inside) start = if (start == end) match.range.last + 1 else match.range.first
            if (end in inside) end = match.range.last + 1
        }
        return start until end
    }

    // Only uninterrupted, sticker-only messages get the large sizes used on iOS.
    fun standaloneSizeDp(text: CharSequence, compact: Boolean = false): Int? {
        if (compact || text.isEmpty()) return null
        var offset = 0
        for (size in intArrayOf(104, 80, 62)) {
            val match = pattern.matchAt(text, offset) ?: return null
            offset = match.range.last + 1
            if (offset == text.length) return size
        }
        return null
    }

    fun excerpt(text: String, limit: Int): String {
        if (text.length <= limit) return text
        val end = if (text[limit].isLowSurrogate()) limit - 1 else limit
        val bracket = text.lastIndexOf('[', end - 1)
        val token = if (bracket >= 0) pattern.matchAt(text, bracket) else null
        return text.take(if (token != null && token.range.last >= end) bracket else end) + "…"
    }

    fun fits(text: CharSequence, range: IntRange, code: String, limit: Int): Boolean =
        Character.codePointCount(text, 0, text.length) - Character.codePointCount(text, range.first, range.last + 1) +
            code.codePointCount(0, code.length) <= limit
}
