package com.example.catsdogs

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout

internal enum class ActionStyle { PRIMARY, SECONDARY, INLINE, DESTRUCTIVE }

internal fun Context.dp(n: Int) = (n * resources.displayMetrics.density + .5f).toInt()

internal fun Context.shape(fill: Int, radius: Int = 16, border: Boolean = false) = GradientDrawable().apply {
    setColor(fill)
    cornerRadius = dp(radius).toFloat()
    if (border) setStroke(dp(1), getColor(R.color.separator))
}

internal fun Context.ripple(fill: Int, radius: Int) = RippleDrawable(
    ColorStateList.valueOf((getColor(R.color.text_primary) and 0x00ffffff) or 0x22000000),
    shape(fill, radius), shape(Color.WHITE, radius)
)

internal fun Context.iconButton(
    desc: String, res: Int, tint: Int = getColor(R.color.text_primary), action: () -> Unit
) = ImageButton(this).apply {
    setImageResource(res)
    imageTintList = ColorStateList.valueOf(tint)
    contentDescription = desc
    tooltipText = desc
    val side = dp(48)
    layoutParams = LinearLayout.LayoutParams(side, side)
    minimumWidth = side
    minimumHeight = side
    setPadding(dp(12), dp(12), dp(12), dp(12))
    scaleType = ImageView.ScaleType.FIT_CENTER
    background = ripple(Color.TRANSPARENT, 24)
    setOnClickListener { action() }
}

/** Shared by the full app and the Firebase text client. Size the touch target independently of the label. */
internal fun Context.actionButton(title: String, style: ActionStyle, action: (() -> Unit)? = null) = Button(this).apply {
    val primary = style == ActionStyle.PRIMARY
    val inline = style == ActionStyle.INLINE || style == ActionStyle.DESTRUCTIVE
    val ink = getColor(when (style) {
        ActionStyle.PRIMARY -> R.color.on_accent
        ActionStyle.DESTRUCTIVE -> R.color.danger
        else -> R.color.accent
    })
    val fill = when {
        primary -> getColor(R.color.accent)
        inline -> Color.TRANSPARENT
        else -> getColor(R.color.accent_soft)
    }
    val states = arrayOf(
        intArrayOf(-android.R.attr.state_enabled, -android.R.attr.state_selected),
        intArrayOf(android.R.attr.state_selected),
        intArrayOf()
    )
    val disabled = if (inline) Color.TRANSPARENT else getColor(R.color.secondary_surface)
    val chosen = if (inline) getColor(R.color.accent_soft) else fill
    val face = shape(fill, 100).apply { color = ColorStateList(states, intArrayOf(disabled, chosen, fill)) }
    val feedback = (ink and 0x00ffffff) or 0x21000000
    background = RippleDrawable(ColorStateList.valueOf(feedback), face, shape(Color.WHITE, 100))
    stateListAnimator = null
    setTextColor(ColorStateList(states, intArrayOf(getColor(R.color.text_muted), ink, ink)))
    isAllCaps = false
    textSize = if (inline) 14f else 15f
    typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    letterSpacing = 0f
    minimumWidth = dp(48)
    minWidth = minimumWidth
    minimumHeight = minimumWidth
    minHeight = minimumWidth
    val horizontal = dp(if (inline) 8 else 14)
    val vertical = dp(6)
    setPadding(horizontal, vertical, horizontal, vertical)
    text = title
    if (action != null) setOnClickListener { action() }
}

internal fun LinearLayout.addBrandMark() {
    val side = context.dp(96)
    val mark = ImageView(context).apply {
        setImageResource(R.drawable.catsdogs_mark)
        scaleType = ImageView.ScaleType.FIT_CENTER
        background = context.shape(context.getColor(R.color.launcher_yellow), 24)
        clipToOutline = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    addView(mark, LinearLayout.LayoutParams(side, side).apply {
        gravity = Gravity.CENTER_HORIZONTAL
        topMargin = context.dp(18)
        bottomMargin = context.dp(18)
    })
}
