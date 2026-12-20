package com.example.catsdogs

import android.animation.ValueAnimator
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.graphics.drawable.RotateDrawable
import android.os.SystemClock
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import androidx.core.content.res.ResourcesCompat
import androidx.core.graphics.withSave
import kotlin.math.roundToInt

internal fun voiceSeconds(value: Double?): Int? =
    value?.takeIf { it > 0 && it <= Int.MAX_VALUE }?.roundToInt()?.coerceAtLeast(1)

internal fun voiceWidth(seconds: Int?): Int = 112 + 2 * (seconds ?: 0).coerceIn(0, 62)

internal const val VOICE_FRAME_MS = 230L

/** Zero denotes the static stop symbol when the system has disabled animation. */
internal fun voiceWaves(phase: VoicePhase, elapsed: Long, motion: Boolean) = when {
    phase != VoicePhase.PLAYING -> 3
    !motion -> 0
    else -> 1 + (elapsed.coerceAtLeast(0) / VOICE_FRAME_MS % 3).toInt()
}

/** The 48dp button contains a 40dp speech bubble without narrowing the touch target. */
// The app uses the platform Material theme and creates this view only from a comment, never XML.
@android.annotation.SuppressLint("AppCompatCustomView", "ViewConstructor")
internal class VoiceBubble(
    private val app: MainActivity, val path: String, initial: Double?
) : Button(app) {
    private val ink = app.getColor(R.color.voice_ink)
    private val tint = app.getColor(R.color.voice_fill)
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
    private val bubble = Path()
    private val unit = resources.displayMetrics.density
    private var phase = VoicePhase.IDLE
    val preparing get() = phase == VoicePhase.LOADING
    private var started = 0L
    private var seconds: Double? = null

    init {
        background = null
        stateListAnimator = null
        minimumHeight = app.dp(48)
        minHeight = minimumHeight
        isAllCaps = false
        includeFontPadding = false
        letterSpacing = 0f
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(ink)
        textSize = 15f
        textDirection = TEXT_DIRECTION_LTR
        gravity = Gravity.CENTER_VERTICAL or Gravity.END
        setPaddingRelative(app.dp(50), app.dp(9), app.dp(15), app.dp(9))
        showDuration(initial ?: app.voiceDurations.cached(path))
        setOnClickListener { app.voicePlayback.toggle(this, path = path) }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (seconds == null) app.voiceDurations.watch(this)
    }

    override fun onDetachedFromWindow() {
        app.voiceDurations.unwatch(this)
        super.onDetachedFromWindow()
    }

    fun showDuration(value: Double?) {
        val rounded = voiceSeconds(value)
        seconds = value.takeIf { rounded != null }
        minimumWidth = app.dp(voiceWidth(rounded))
        minWidth = minimumWidth
        text = rounded?.let { app.getString(R.string.voice_duration, it) } ?: "…"
        contentDescription = phase.label(seconds)
    }

    fun showPhase(value: VoicePhase) {
        phase = value
        started = SystemClock.uptimeMillis()
        contentDescription = value.label(seconds)
        if (phase == VoicePhase.IDLE && seconds == null) app.voiceDurations.schedule()
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        val mid = h / unit / 2f
        bubble.reset()
        bubble.addRoundRect(6f, 4f, w / unit, h / unit - 4f, 14f, 14f, Path.Direction.CW)
        bubble.moveTo(8f, mid - 7f)
        bubble.lineTo(8f, mid + 7f)
        bubble.lineTo(1f, mid + 1f)
        bubble.quadTo(-.5f, mid, 1f, mid - 1f)
        bubble.close()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.withSave { drawBubble(this) }
        super.onDraw(canvas)
    }

    private fun drawBubble(canvas: Canvas) {
        if (layoutDirection == LAYOUT_DIRECTION_RTL) {
            canvas.translate(width.toFloat(), 0f)
            canvas.scale(-unit, unit)
        } else canvas.scale(unit, unit)
        brush.style = Paint.Style.FILL
        brush.color = tint
        canvas.drawPath(bubble, brush)
        brush.color = ink
        if (isPressed || isFocused || phase == VoicePhase.PLAYING) {
            brush.alpha = if (isPressed || isFocused) 40 else 33
            canvas.drawPath(bubble, brush)
            brush.alpha = 255
        }
        canvas.translate(20f, height / unit / 2)
        val elapsed = SystemClock.uptimeMillis() - started
        val motion = ValueAnimator.areAnimatorsEnabled()
        brush.strokeWidth = 2.2f
        if (phase == VoicePhase.LOADING) {
            brush.style = Paint.Style.STROKE
            canvas.drawArc(4f, -8f, 20f, 8f, if (motion) (elapsed % 900L) * .4f else -90f, 255f, false, brush)
            if (motion) postInvalidateDelayed(40)
        } else {
            val waves = voiceWaves(phase, elapsed, motion)
            if (waves == 0) {
                canvas.drawRoundRect(5f, -7f, 19f, 7f, 3f, 3f, brush)
            } else {
                canvas.drawCircle(3f, 0f, 2f, brush)
                brush.style = Paint.Style.STROKE
                for (i in 1..waves) {
                    val radius = 2f + 5f * i
                    canvas.drawArc(3f - radius, -radius, 3f + radius, radius, -36f, 72f, false, brush)
                }
                if (phase == VoicePhase.PLAYING) postInvalidateDelayed(VOICE_FRAME_MS - elapsed % VOICE_FRAME_MS)
            }
        }
    }
}

internal class TranscriptExpansion {
    private var thread: String? = null
    private val expanded = mutableSetOf<String>()
    fun bind(post: String?) {
        if (post != thread) expanded.clear()
        thread = post
    }
    fun isExpanded(id: String) = id in expanded
    fun toggle(id: String) {
        if (!expanded.add(id)) expanded.remove(id)
    }
}

internal fun MainActivity.voiceTranscript(id: String, fill: (LinearLayout) -> Unit): LinearLayout {
    val area = col()
    val toggle = link("") {}.apply {
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        setPaddingRelative(dp(4), 0, dp(6), 0)
        textSize = 15f
        compoundDrawablePadding = dp(4)
        setTextColor(getColor(R.color.voice_ink))
    }
    area.addView(toggle, LinearLayout.LayoutParams(-2, -2))
    fun render(animate: Boolean = false) {
        val expanded = transcripts.isExpanded(id)
        toggle.setText(if (expanded) R.string.voice_collapse_text else R.string.voice_expand_text)
        val chevron = RotateDrawable().apply {
            drawable = ResourcesCompat.getDrawable(resources, R.drawable.ui_chevron, theme)?.mutate()?.apply {
                isAutoMirrored = false
                setTint(getColor(R.color.voice_ink))
            }
            fromDegrees = if (expanded) -90f else 90f
            toDegrees = fromDegrees
            level = 10000
            setBounds(0, 0, dp(15), dp(15))
        }
        toggle.setCompoundDrawablesRelative(null, null, chevron, null)
        // Only attach translation and links when visible. Detach to cancel translation on collapse.
        if (expanded) {
            val copy = col().apply { background = shape(secondary, 12); pad(12, 10) }
            fill(copy)
            area.addView(copy, LinearLayout.LayoutParams(-2, -2))
            if (animate && ValueAnimator.areAnimatorsEnabled()) {
                copy.alpha = 0f
                copy.animate().alpha(1f).setDuration(180L).start()
            }
        } else if (area.childCount > 1) area.removeViewAt(1)
    }
    toggle.setOnClickListener { transcripts.toggle(id); render(animate = true) }
    render()
    return area
}
