package com.example.catsdogs

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.Drawable
import android.os.Build
import android.text.Editable
import android.text.Spannable
import android.text.SpannableString
import android.text.Spanned
import android.text.TextWatcher
import android.text.style.ReplacementSpan
import android.widget.EditText
import android.widget.TextView
import kotlin.math.roundToInt

// ReplacementSpan leaves the underlying text intact for editing, copy/paste, drafts and sync.
private class StickerSpan(private val image: Drawable, private val side: Int, name: String) : ReplacementSpan() {
    init {
        if (Build.VERSION.SDK_INT >= 30) contentDescription = name
    }

    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, fm: Paint.FontMetricsInt?): Int {
        if (fm != null) {
            val top = (paint.ascent() + paint.descent() - side).roundToInt() / 2
            fm.ascent = minOf(fm.ascent, top)
            fm.descent = maxOf(fm.descent, top + side)
            fm.top = minOf(fm.top, fm.ascent)
            fm.bottom = maxOf(fm.bottom, fm.descent)
        }
        return side
    }

    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float,
                      top: Int, y: Int, bottom: Int, paint: Paint) {
        val left = x.roundToInt()
        val upper = y + ((paint.ascent() + paint.descent() - side) / 2f).roundToInt()
        image.setBounds(left, upper, left + side, upper + side)
        image.draw(canvas)
    }
}

private fun TextView.decorate(target: Spannable, start: Int, end: Int, standaloneDp: Int? = null) {
    for (old in target.getSpans(start, end, StickerSpan::class.java)) target.removeSpan(old)
    if (start >= end) return
    val size = standaloneDp?.let { context.dp(it) } ?: (textSize * 1.6f).roundToInt().coerceIn(context.dp(24), context.dp(48))
    val window = if (start == 0 && end == target.length) target else target.subSequence(start, end)
    for (match in StickerCodes.pattern.findAll(window)) {
        val sticker = StickerCodes.byCode.getValue(match.value)
        val drawable = resources.getDrawable(sticker.drawable, context.theme)
        val span = StickerSpan(drawable, size, sticker.pet + sticker.mood)
        target.setSpan(span, start + match.range.first, start + match.range.last + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }
}

internal fun TextView.stickerText(value: CharSequence, compact: Boolean = false): CharSequence {
    if ('[' !in value) return value
    return SpannableString(value).also { decorated ->
        decorate(decorated, 0, decorated.length, StickerCodes.standaloneSizeDp(value, compact))
    }
}

internal fun EditText.enableStickers() {
    decorate(text, 0, text.length)
    addTextChangedListener(object : TextWatcher {
        private var left = 0
        private var right = 0
        private var changedAt = 0
        private var inserted = 0

        override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {
            left = 0
            right = 0
            // Some IMEs backspace a single UTF-16 unit even for a ReplacementSpan.
            if (s !is Spanned || count == 0 || after != 0) return
            for (span in s.getSpans(start, start + count, StickerSpan::class.java)) {
                left = maxOf(left, start - s.getSpanStart(span))
                right = maxOf(right, s.getSpanEnd(span) - start - count)
            }
        }

        override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
            changedAt = start
            inserted = count
        }

        override fun afterTextChanged(s: Editable) {
            if (left != 0 || right != 0) {
                s.delete(changedAt - left, changedAt + right)
                return
            }
            // Restrict work on long drafts to the edited range and the two neighboring tokens.
            val reach = StickerCodes.cats.first().code.length
            var start = (changedAt - reach).coerceAtLeast(0)
            var end = (changedAt + inserted + reach).coerceAtMost(s.length)
            for (span in s.getSpans(start, end, StickerSpan::class.java)) {
                start = minOf(start, s.getSpanStart(span))
                end = maxOf(end, s.getSpanEnd(span))
            }
            decorate(s, start, end)
        }
    })
}
