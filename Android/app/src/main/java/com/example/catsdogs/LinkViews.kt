package com.example.catsdogs

import android.app.AlertDialog
import android.text.InputType
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextPaint
import android.text.TextUtils
import android.text.method.LinkMovementMethod
import android.text.style.ClickableSpan
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.TextView
import androidx.core.content.res.ResourcesCompat

// Let regular taps fall through to the surrounding post card.
private object PostLinkMovement : LinkMovementMethod() {
    override fun onTouchEvent(widget: TextView, buffer: Spannable, event: MotionEvent): Boolean {
        if (!widget.isTextSelectable && event.actionMasked == MotionEvent.ACTION_DOWN) {
            val layout = widget.layout ?: return false
            val x = event.x - widget.totalPaddingLeft + widget.scrollX
            val y = event.y - widget.totalPaddingTop + widget.scrollY
            if (y !in 0f..layout.height.toFloat()) return false
            val line = layout.getLineForVertical(y.toInt())
            if (x < layout.getLineLeft(line) || x > layout.getLineRight(line)) return false
            val offset = layout.getOffsetForHorizontal(line, x)
            if (buffer.getSpans(offset, offset, ClickableSpan::class.java).isEmpty()) return false
        }
        return super.onTouchEvent(widget, buffer, event)
    }
}

/** Format after sticker/markdown spans so their UTF-16 offsets remain correct. */
internal fun TextView.linked(value: CharSequence): CharSequence {
    val activity = context as? MainActivity ?: return value
    val matches = WebAddresses.detect(value.toString())
    if (matches.isEmpty()) return value
    val rich = SpannableStringBuilder(value)
    for (match in matches.asReversed()) {
        val label = match.display
        rich.replace(match.start, match.end, label)
        rich.setSpan(object : ClickableSpan() {
            override fun onClick(widget: View) {
                if (widget.isAttachedToWindow && activity.foreground) activity.openWebLink(match.url)
            }
            override fun updateDrawState(ds: TextPaint) {
                ds.color = activity.green
                ds.isUnderlineText = false
            }
        }, match.start, match.start + label.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }
    movementMethod = PostLinkMovement
    if (!isTextSelectable) {
        isClickable = false
        isLongClickable = false
    }
    return rich
}

/** One compact link control per field. Correct one occurrence without rewriting the draft. */
internal fun MainActivity.linkEditor(input: EditText): View {
    fun present(sheet: AlertDialog) {
        if (activeDialog?.isShowing != true) {
            dialog(sheet)
            return
        }
        // Link correction can be nested inside repost confirmation. Keep its draft alive.
        val pending = object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) = Unit
            override fun onViewDetachedFromWindow(v: View) = sheet.dismiss()
        }
        input.addOnAttachStateChangeListener(pending)
        sheet.setOnDismissListener { input.removeOnAttachStateChangeListener(pending) }
        sheet.show()
    }
    val action: android.widget.Button
    fun edit(snapshot: String, item: WebAddress) {
        if (!input.isEnabled) return
        val address = field("https://example.com", snapshot.substring(item.start, item.end), limit = WebAddresses.maximum).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_ACTION_DONE
            textDirection = View.TEXT_DIRECTION_LTR
            setSelection(length())
        }
        val box = col().apply { pad(20, 8); add(address) }
        val dialog = AlertDialog.Builder(this).setTitle("更正链接").setView(box)
            .setNegativeButton("取消", null).setPositiveButton("应用", null).create()
        present(dialog)
        fun apply() {
            val raw = address.text.toString().trim()
            if (WebAddresses.validated(raw) == null ||
                WebAddresses.detect(raw).singleOrNull()?.let { it.start == 0 && it.end == raw.length } != true) {
                address.error = "请输入有效的网址，例如 https://example.com"
                return
            }
            if (!input.isAttachedToWindow || !input.isEnabled || input.text.toString() != snapshot) {
                dialog.dismiss()
                toast("文字已更改，请重新选择链接")
                return
            }
            if (input.filters.any { it.filter(raw, 0, raw.length, input.text, item.start, item.end) != null }) {
                address.error = "超出当前栏位的字数限制"
                return
            }
            val previous = snapshot.substring(item.start, item.end)
            if (raw != previous) input.text.replace(item.start, item.end, raw)
            input.requestFocus()
            input.setSelection((item.start + raw.length).coerceAtMost(input.length()))
            dialog.dismiss()
        }
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { apply() }
        address.setOnEditorActionListener { _, id, _ ->
            if (id == EditorInfo.IME_ACTION_DONE) { apply(); true } else false
        }
        address.requestFocus()
    }
    action = link("") {
        if (!input.isEnabled) return@link
        val snapshot = input.text.toString()
        val matches = WebAddresses.detect(snapshot)
        if (matches.size == 1) edit(snapshot, matches.single())
        else if (matches.isNotEmpty()) {
            val options = matches.mapIndexed { i, item -> "${i + 1}  ${item.display}" }.toTypedArray()
            present(AlertDialog.Builder(this).setTitle("选择要更正的链接").setItems(options) { _, index ->
                edit(snapshot, matches[index])
            }.setNegativeButton("取消", null).create())
        }
    }.apply {
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        isAllCaps = false
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        setCompoundDrawablesRelativeWithIntrinsicBounds(ResourcesCompat.getDrawable(resources, R.drawable.ui_link, theme)
            ?.mutate()?.apply { setTint(green) }, null, null, null)
        compoundDrawablePadding = dp(7)
    }
    fun show() {
        val items = WebAddresses.detect(input.text.toString())
        action.text = when (items.size) {
            0 -> ""
            1 -> "更正链接  ·  " + items.single().display
            else -> "更正链接  ·  " + items.size + " 项"
        }
        action.visibility = if (items.isEmpty()) View.GONE else View.VISIBLE
    }
    val refresh = Runnable { show() }
    input.observe {
        action.removeCallbacks(refresh)
        action.postDelayed(refresh, 150)
    }
    show()
    return action
}
