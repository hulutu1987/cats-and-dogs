package com.example.catsdogs

import android.text.SpannableString
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.util.TypedValue
import android.view.Gravity
import android.widget.TextView

internal fun TextView.showFeedWordmark() {
    val title = context.getString(R.string.app_name)
    text = SpannableString(title).apply {
        val ampersand = title.indexOf('&')
        if (ampersand >= 0) {
            setSpan(ForegroundColorSpan(context.getColor(R.color.accent)), ampersand,
                ampersand + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }
    maxLines = 1
    setAutoSizeTextTypeUniformWithConfiguration(14, 28, 1, TypedValue.COMPLEX_UNIT_SP)
    gravity = Gravity.CENTER_VERTICAL
    minimumHeight = context.dp(48)
    contentDescription = "首页，刷新动态"
    tooltipText = "刷新动态"
    isFocusable = true
}
