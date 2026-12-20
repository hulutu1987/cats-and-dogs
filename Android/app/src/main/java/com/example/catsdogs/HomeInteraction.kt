package com.example.catsdogs

import android.content.res.ColorStateList
import android.os.SystemClock
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import kotlin.math.abs

/** Decide once per gesture. A horizontal filmstrip, an upward scroll and a pinch never become a refresh. */
internal class HomePull(private val slop: Float, private val distance: Float) {
    private var startX = 0f
    private var startY = 0f
    private var tracking = false
    var captured = false
        private set
    var fraction = 0f
        private set

    fun down(x: Float, y: Float, atTop: Boolean) {
        startX = x
        startY = y
        fraction = 0f
        captured = false
        tracking = atTop
    }

    fun move(x: Float, y: Float) {
        if (!tracking) return
        val dy = y - startY
        if (!captured) {
            val dx = abs(x - startX)
            if (maxOf(dx, abs(dy)) <= slop) return
            if (dy <= dx * 1.2f) {
                tracking = false
                return
            }
            captured = true
        }
        fraction = ((dy - slop) / distance).coerceIn(0f, 1f)
    }

    fun cancel() {
        tracking = false
        fraction = 0f
    }

    fun release(): Boolean {
        val refresh = captured && tracking && fraction >= 1f
        cancel()
        captured = false
        return refresh
    }
}

/** Lives outside the scroll content. A social refresh never scrolls the hint off screen. */
internal class HomeOverlay(private val activity: MainActivity, host: FrameLayout, timeline: View) {
    private var target: Long? = null
    private var pulling = 0f
    private var busy = false
    private var keepUntil = 0L
    private val finish = Runnable { render() }
    private val spinner = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
        indeterminateTintList = ColorStateList.valueOf(activity.green)
        background = activity.shape(activity.paper, 20, true)
        val edge = activity.dp(7)
        setPadding(edge, edge, edge, edge)
        visibility = View.INVISIBLE
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val faces = FrameLayout(activity)
    private var displayed = emptyList<HomeUpdate>()
    private val button = object : FrameLayout(activity) {
        override fun getAccessibilityClassName(): CharSequence = android.widget.Button::class.java.name
    }.apply {
        visibility = View.GONE
        isFocusable = true
        contentDescription = activity.getString(R.string.home_open_update)
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        setOnClickListener { target?.let { activity.refreshTimeline(it) } }
        val pill = activity.row().apply {
            gravity = Gravity.CENTER
            isDuplicateParentStateEnabled = true
            background = activity.ripple(activity.getColor(R.color.home_update_pill), 24)
            elevation = activity.dp(3).toFloat()
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            setPaddingRelative(activity.dp(11), activity.dp(5), activity.dp(9), activity.dp(5))
            val arrow = activity.dp(16)
            addView(activity.icon(R.drawable.ui_arrivals, Color.WHITE), LinearLayout.LayoutParams(arrow, arrow))
            addView(faces, LinearLayout.LayoutParams(-2, -2).apply { marginStart = activity.dp(4) })
        }
        clipChildren = false
        addView(pill, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
    }

    init {
        val side = activity.dp(38)
        val gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        // Sibling layers keep the article under the reader's finger in place.
        // Only the compact capsule receives taps. The rest of the header
        // stays available for author navigation, share and overflow actions.
        host.addView(timeline, FrameLayout.LayoutParams(-1, -1))
        host.addView(button, FrameLayout.LayoutParams(-2, activity.dp(48), gravity))
        host.addView(spinner, FrameLayout.LayoutParams(side, side, gravity).apply { topMargin = activity.dp(8) })
    }

    private fun bindFaces(updates: List<HomeUpdate>) {
        val stack = updates.homeAvatarStack()
        if (stack == displayed) return
        displayed = stack
        faces.removeAllViews()
        val edge = activity.dp(2)
        val size = activity.dp(24)
        val outer = size + 2 * edge
        // Draw newest last, on top of the stack. Use the same rounded-square
        // portrait or fallback initial as the profile without showing the full name.
        for (index in stack.indices.reversed()) {
            val avatar = activity.userAvatar(stack[index].author, stack[index].avatar, 24, scaleWithFont = false)
            val rim = FrameLayout(activity).apply {
                background = activity.shape(Color.WHITE).apply { cornerRadius = avatarRadius(size) + edge }
                addView(avatar, FrameLayout.LayoutParams(size, size, Gravity.CENTER))
            }
            faces.addView(rim, FrameLayout.LayoutParams(outer, outer, Gravity.START).apply {
                marginStart = index * activity.dp(20)
            })
        }
    }

    fun pull(fraction: Float) {
        pulling = fraction
        render()
    }

    fun begin() {
        busy = true
        keepUntil = SystemClock.uptimeMillis() + 320
        render()
    }

    fun show(updates: List<HomeUpdate>) {
        busy = false
        target = updates.firstOrNull()?.position?.id
        bindFaces(updates)
        render()
    }

    fun clear() {
        target = null
        busy = false
        pulling = 0f
        keepUntil = 0
        bindFaces(emptyList())
        render()
    }

    private fun render() {
        spinner.removeCallbacks(finish)
        val wait = keepUntil - SystemClock.uptimeMillis()
        val active = busy || wait > 0
        if (!busy && wait > 0) spinner.postDelayed(finish, wait)
        val progress = if (active) 1f else pulling
        spinner.alpha = progress
        spinner.translationY = (progress - 1f) * activity.dp(28)
        spinner.visibility = if (progress > 0f) View.VISIBLE else View.INVISIBLE
        button.visibility = when {
            target == null -> View.GONE
            progress > 0f -> View.INVISIBLE // keep the viewport stable throughout the drag
            else -> View.VISIBLE
        }
    }
}
