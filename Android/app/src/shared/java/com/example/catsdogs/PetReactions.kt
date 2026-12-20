package com.example.catsdogs

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.util.TypedValue
import android.view.Gravity
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.LinearInterpolator
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin

/** Both are endorsements. The signed values and field names are the existing wire format. */
internal enum class Pet(val value: Int, val field: String, val title: String, val color: Int,
                        val soft: Int, val outline: Int, val filled: Int) {
    CAT(1, "likes", "猫猫赞", R.color.pet_cat, R.color.pet_cat_soft, R.drawable.pet_cat, R.drawable.pet_cat_filled),
    DOG(-1, "dislikes", "狗狗赞", R.color.pet_dog, R.color.pet_dog_soft, R.drawable.pet_dog, R.drawable.pet_dog_filled);

    fun next(current: Int) = if (current == value) 0 else value

    fun previewCount(count: Int, previous: Int, next: Int): Int {
        val delta = (if (next == value) 1 else 0) - (if (previous == value) 1 else 0)
        return (count.toLong() + delta).coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
    }

    companion object {
        fun fromNotice(kind: String) = when (kind) {
            "like" -> CAT
            "dislike" -> DOG
            else -> null
        }
    }
}

private const val petDuration = 570L

/** Pet glyph and number form a single 48 dp accessible toggle. */
internal class PetButton(context: Context, val pet: Pet, action: () -> Unit) : LinearLayout(context) {
    private val shade = context.getColor(pet.color)
    private val face = ImageView(context).apply {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        scaleType = ImageView.ScaleType.FIT_CENTER
    }
    private val metric = TextView(context).apply {
        maxLines = 1
        setAutoSizeTextTypeUniformWithConfiguration(10, 13, 1, TypedValue.COMPLEX_UNIT_SP)
        includeFontPadding = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        textDirection = TEXT_DIRECTION_LOCALE
    }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = shade }
    private val halo = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.getColor(pet.soft) }
    private val star = Path().apply {
        moveTo(0f, -1f)
        quadTo(.15f, -.18f, .93f, 0f)
        quadTo(.15f, .15f, 0f, 1f)
        quadTo(-.15f, .15f, -.93f, 0f)
        quadTo(-.15f, -.18f, 0f, -1f)
    }
    private var pulse: ValueAnimator? = null
    private var progress = 1f
    private var hasEndorsements = false
    private val scale = context.resources.displayMetrics.density

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER
        minimumWidth = context.dp(48)
        minimumHeight = context.dp(48)
        background = context.ripple(Color.TRANSPARENT, 24)
        isFocusable = true
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        tooltipText = pet.title
        addView(face, LayoutParams(context.dp(24), context.dp(24)))
        addView(metric, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply { marginStart = context.dp(3) })
        setOnClickListener { action() }
    }

    fun show(selected: Boolean, count: Int? = null, compact: String? = null) {
        if (!selected) stopPulse()
        isSelected = selected
        hasEndorsements = (count ?: 0) > 0
        face.setImageResource(if (selected) pet.filled else pet.outline)
        metric.text = if (count == null) pet.title else compact ?: count.toString()
        metric.setTextColor(if (count == 0 && !selected) context.getColor(R.color.text_muted) else shade)
        metric.setTypeface(Typeface.DEFAULT, if (selected || (count ?: 0) > 0) Typeface.BOLD else Typeface.NORMAL)
        val quantity = if (count == null) "" else " $count"
        contentDescription = pet.title + quantity + if (selected) "，已选，再点取消" else ""
        invalidate()
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = android.widget.ToggleButton::class.java.name
        info.isCheckable = true
        if (android.os.Build.VERSION.SDK_INT >= 36) {
            info.setChecked(if (isSelected) AccessibilityNodeInfo.CHECKED_STATE_TRUE else AccessibilityNodeInfo.CHECKED_STATE_FALSE)
        } else {
            @Suppress("DEPRECATION")
            info.isChecked = isSelected
        }
    }

    fun celebrate(enabled: Boolean, received: Boolean = false) {
        stopPulse()
        if (!enabled || !ValueAnimator.areAnimatorsEnabled() || !isAttachedToWindow) return
        if (!isSelected && !(received && hasEndorsements)) return
        pulse = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = petDuration
            interpolator = LinearInterpolator()
            addUpdateListener {
                progress = it.animatedValue as Float
                val t = progress
                val wave = sin(PI * t).toFloat()
                // Match iOS ReactionSymbol's two oscillations and damped bounce.
                val cat = pet == Pet.CAT
                face.scaleX = 1f + wave * (if (cat) .17f else .09f)
                face.scaleY = face.scaleX
                face.rotation = (if (cat) -8f else 13f) * sin(4 * PI * t).toFloat() * wave
                if (cat) {
                    metric.scaleX = 1f + .22f * wave
                    metric.scaleY = metric.scaleX
                } else {
                    face.translationY = -scale * 7f * abs(sin(2 * PI * t).toFloat()) * (1f - t)
                    metric.translationY = -scale * 2.5f * wave
                }
                invalidate()
            }
            start()
        }
    }

    private fun stopPulse() {
        pulse?.cancel()
        pulse = null
        progress = 1f
        face.scaleX = 1f; face.scaleY = 1f; face.rotation = 0f; face.translationY = 0f
        metric.scaleX = 1f; metric.scaleY = 1f; metric.translationY = 0f
    }

    override fun onDetachedFromWindow() {
        stopPulse()
        super.onDetachedFromWindow()
    }

    override fun dispatchDraw(canvas: Canvas) {
        if (isSelected || hasEndorsements) {
            val half = minOf((width / 2f - scale).coerceAtLeast(0f), (face.width + metric.width) / 2f + 10 * scale)
            val h = height / 2f
            canvas.drawRoundRect(width / 2f - half, h - 17 * scale, width / 2f + half, h + 17 * scale, h, h, halo)
        }
        super.dispatchDraw(canvas)
        if (progress >= 1f) return
        val x = (face.left + face.right) / 2f
        val y = (face.top + face.bottom) / 2f
        val wave = sin(PI * progress).toFloat()
        brush.alpha = (255 * wave).toInt().coerceIn(0, 255)
        // The three marks must stay inside the 48 dp touch target, including in comment rows.
        val cat = pet == Pet.CAT
        for (side in -1..1) {
            val center = side == 0
            val radius = (if (center) 5.5f else 4f) * scale
            val dx = (9 + 11 * progress) * scale * side
            val dy = (8 + (if (center) 25 else 14) * progress) * scale
            canvas.save()
            canvas.translate((x + dx).coerceIn(radius, maxOf(radius, width - radius)), maxOf(radius, y - dy))
            canvas.rotate(if (cat) 75f * progress else side * 24f)
            if (cat) {
                canvas.scale(radius, radius)
                canvas.drawPath(star, brush)
            } else {
                canvas.scale(radius / 5.5f, radius / 5.5f)
                canvas.drawOval(-3.2f, -.9f, 3.2f, 4.4f, brush)
                canvas.drawOval(-5f, -2.6f, -2.7f, .6f, brush)
                canvas.drawOval(-2.65f, -4.9f, -.2f, -1.5f, brush)
                canvas.drawOval(.2f, -4.9f, 2.65f, -1.5f, brush)
                canvas.drawOval(2.7f, -2.6f, 5f, .6f, brush)
            }
            canvas.restore()
        }
    }
}
