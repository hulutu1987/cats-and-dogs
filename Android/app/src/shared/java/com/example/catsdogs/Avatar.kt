package com.example.catsdogs

import android.content.Context
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.widget.TextView

internal fun avatarRadius(sidePx: Int): Float = sidePx * .18f

private val lightAvatars = arrayOf(
    0xFFDCEAFF.toInt() to 0xFF245893.toInt(), 0xFFF8DFCE.toInt() to 0xFF834825.toInt(),
    0xFFD9EBE1.toInt() to 0xFF29624B.toInt(), 0xFFECE3F6.toInt() to 0xFF675082.toInt(),
    0xFFF7E5B9.toInt() to 0xFF70551F.toInt()
)
private val nightAvatars = arrayOf(
    0xFF233D5D.toInt() to 0xFFBBDBFF.toInt(), 0xFF483023.toInt() to 0xFFFFCEAA.toInt(),
    0xFF243C33.toInt() to 0xFFAFDFC7.toInt(), 0xFF3A3046.toInt() to 0xFFE3CAFE.toInt(),
    0xFF483B20.toInt() to 0xFFF2D79F.toInt()
)
internal fun Context.avatarSide(size: Int) = (dp(size)*resources.configuration.fontScale.coerceIn(1f,1.35f)).toInt()
internal fun Context.avatar(name: String, size: Int=40, scaleWithFont: Boolean = true): TextView {
    val dark=resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK == android.content.res.Configuration.UI_MODE_NIGHT_YES
    val colors=if(dark) nightAvatars else lightAvatars
    val index=name.toByteArray(Charsets.UTF_8).fold(0) { hash,byte->(hash*31+(byte.toInt() and 255))%colors.size }
    val (backgroundColor,foreground)=colors[index]
    val first=if(name.isEmpty()) "·" else android.icu.text.BreakIterator.getCharacterInstance().run {
        setText(name); name.substring(0,next())
    }
    val side = if (scaleWithFont) avatarSide(size) else dp(size)
    return TextView(this).apply {
        text = first
        includeFontPadding = false
        setTextColor(foreground)
        setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        setTextSize(android.util.TypedValue.COMPLEX_UNIT_PX,side * .43f)
        gravity = Gravity.CENTER
        background = shape(backgroundColor).apply { cornerRadius = avatarRadius(side) }
        clipToOutline = true
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
}
