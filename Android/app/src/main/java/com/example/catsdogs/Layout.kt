package com.example.catsdogs

import android.content.Context
import android.graphics.Typeface
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.widget.*

internal val Context.ink get() = getColor(R.color.text_primary)
internal val Context.muted get() = getColor(R.color.text_muted)
internal val Context.green get() = getColor(R.color.accent)
internal val Context.paper get() = getColor(R.color.canvas)
internal val Context.mint get() = getColor(R.color.accent_soft)
internal val Context.sand get() = getColor(R.color.warm_soft)
internal val Context.stroke get() = getColor(R.color.separator)
internal val Context.white get() = getColor(R.color.surface)
internal val Context.onAccent get() = getColor(R.color.on_accent)
internal val Context.secondary get() = getColor(R.color.secondary_surface)
internal fun Context.col() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
internal fun Context.row() = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
internal fun Context.label(value: String, size: Int, color: Int = ink, bold: Boolean = false) = TextView(this).apply {
    text = value; textSize = size.toFloat(); setTextColor(color); includeFontPadding = false
    if (bold) setTypeface(Typeface.DEFAULT, Typeface.BOLD)
    setLineSpacing(dp(2).toFloat(), 1f)
    textDirection=View.TEXT_DIRECTION_FIRST_STRONG
}
internal fun Context.button(value: String, primary: Boolean = false, onTap: () -> Unit) =
    actionButton(value, if (primary) ActionStyle.PRIMARY else ActionStyle.SECONDARY, onTap)

internal fun Context.link(value: String, action: () -> Unit) = actionButton(value, ActionStyle.INLINE, action)
internal fun Context.destructiveLink(value: String, action: () -> Unit) = actionButton(value, ActionStyle.DESTRUCTIVE, action)

internal fun Context.field(hintValue: String, value: String = "", multiline: Boolean = false, secure: Boolean = false, limit: Int = 3000) = EditText(this).apply {
    hint = hintValue; setText(value); textSize = 16f; setTextColor(ink); setHintTextColor(muted)
    // setSingleLine installs a transformation. Set password semantics afterwards.
    isSingleLine = !multiline
    inputType = if (secure) InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        else if (multiline) InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        else InputType.TYPE_CLASS_TEXT
    if (multiline) { minLines = 3; maxLines = 9; gravity = Gravity.TOP or Gravity.START }
    filters = arrayOf(InputFilter.LengthFilter(limit)); setPadding(dp(14),dp(13),dp(14),dp(13))
    background = shape(white,12,true); minimumHeight = dp(48)
    if (secure) importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
}
internal fun EditText.observe(f: (String) -> Unit) = addTextChangedListener(object: TextWatcher {
    override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
    override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) { f(s.toString()) }
    override fun afterTextChanged(s: Editable?) {}
})
internal fun LinearLayout.add(v: View, gap: Int = 0, h: Int = -2) = addView(v, LinearLayout.LayoutParams(-1, if (h < 0) h else context.dp(h)).apply { topMargin=context.dp(gap) })
internal fun LinearLayout.flex(v: View, gap: Int = 0) = addView(v, LinearLayout.LayoutParams(0,-2,1f).apply { marginStart=context.dp(gap) })
internal fun LinearLayout.pad(x: Int, y: Int = x) { setPadding(context.dp(x),context.dp(y),context.dp(x),context.dp(y)) }
internal fun Context.card() = col().apply { background = shape(white,14,true); pad(16) }
