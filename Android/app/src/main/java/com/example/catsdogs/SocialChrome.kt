package com.example.catsdogs

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.*

internal fun Context.icon(res: Int, color: Int = muted) = ImageView(this).apply {
    setImageResource(res); imageTintList=ColorStateList.valueOf(color)
    scaleType=ImageView.ScaleType.FIT_CENTER
    importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
}

internal fun Context.toolbarGroup(vararg tools: ImageButton) = row().apply {
    background = shape(secondary, 28)
    for (tool in tools) addView(tool)
}

internal fun LinearLayout.divider() {
    addView(View(context).apply { setBackgroundColor(context.stroke); importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO },
        LinearLayout.LayoutParams(-1,1))
}

internal fun Context.actionPill(desc: String, glyph: Int, value: String?=null, selected: Boolean=false, onTap: (()->Unit)?=null): LinearLayout {
    val color=if(selected) green else muted
    return row().apply {
        gravity=Gravity.CENTER; minimumHeight=dp(48); minimumWidth=dp(48)
        addView(icon(glyph,color), LinearLayout.LayoutParams(dp(18),dp(18)))
        if(!value.isNullOrEmpty()) addView(label(value,13,color,selected).apply {
            isSingleLine=true; importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
        },LinearLayout.LayoutParams(-2,-2).apply { marginStart=dp(4) })
        contentDescription=desc; importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_YES
        isSelected=selected
        if(onTap!=null) {
            background=ripple(Color.TRANSPARENT,22); isFocusable=true; setOnClickListener { onTap() }
        }
    }
}

internal fun Context.navTab(title: String, glyph: Int, selected: Boolean, accessibilityLabel: String, action: ()->Unit) = col().apply {
    gravity=Gravity.CENTER; minimumHeight=dp(56)
    val tint=if(selected) green else muted
    addView(icon(glyph,tint),LinearLayout.LayoutParams(dp(23),dp(23)))
    addView(label(title,12,tint,selected).apply { importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO },
        LinearLayout.LayoutParams(-2,-2).apply { topMargin=dp(2) })
    isSelected=selected; contentDescription=accessibilityLabel; isFocusable=true
    accessibilityDelegate = object : View.AccessibilityDelegate() {
        override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(host, info)
            info.className = android.widget.Button::class.java.name
        }
    }
    background = ripple(if (selected) mint else Color.TRANSPARENT, 32)
    setOnClickListener { action() }
}

/** The artwork keeps its own ratio. Limit extreme panoramas and very tall mobile uploads in the feed. */
// This app uses the platform Material theme and only needs native ImageView measurement on API 28+.
@android.annotation.SuppressLint("AppCompatCustomView")
internal class TimelinePhoto(context: Context, private val maxHeight: Int): ImageView(context) {
    override fun onMeasure(widthMeasureSpec: Int,heightMeasureSpec: Int) {
        val width=MeasureSpec.getSize(widthMeasureSpec)
        val d=drawable
        val ratio=if(d!=null && d.intrinsicWidth>0 && d.intrinsicHeight>0)
            (d.intrinsicWidth.toFloat()/d.intrinsicHeight).coerceIn(.9f,2.4f) else 1.67f
        setMeasuredDimension(width,minOf(context.dp(maxHeight),(width / ratio).toInt().coerceAtLeast(1)))
    }
}

internal fun Context.smallMetric(count: Int): String = when {
    count>=10000 -> java.text.DecimalFormat("0.#").format(count/10000.0)+"万"
    else -> count.toString()
}

internal fun MainActivity.centerHeading(text: String): LinearLayout = row().apply {
    pad(16,3); minimumHeight=dp(46); flex(label(text,18,ink,true))
}

internal class TimelineScroll(context: Context): ScrollView(context) {
    var pulling: ((Float) -> Unit)? = null
    var refresh: (() -> Unit)? = null
    private val pull = HomePull(android.view.ViewConfiguration.get(context).scaledTouchSlop.toFloat(),
        context.dp(72).toFloat())

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val onRefresh = refresh ?: return super.dispatchTouchEvent(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val atTop = !canScrollVertically(-1)
                pull.down(event.x, event.y, atTop)
                // Keep receiving motions even when there are too few rows to scroll.
                return super.dispatchTouchEvent(event) || atTop
            }
            MotionEvent.ACTION_MOVE -> {
                val captured = pull.captured
                pull.move(event.x, event.y)
                if (pull.captured) {
                    if (!captured) {
                        // Cancel the pressed card immediately, before a long press can fire.
                        val cancel = MotionEvent.obtain(event)
                        cancel.action = MotionEvent.ACTION_CANCEL
                        super.dispatchTouchEvent(cancel)
                        cancel.recycle()
                    }
                    pulling?.invoke(pull.fraction)
                    return true
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                pull.cancel()
                if (pull.captured) {
                    pulling?.invoke(0f)
                    return true
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val captured = pull.captured
                if (event.actionMasked == MotionEvent.ACTION_CANCEL) pull.cancel()
                else if (captured) pull.move(event.x, event.y)
                val fire = pull.release()
                if (captured) {
                    if (fire) onRefresh()
                    pulling?.invoke(0f)
                    return true
                }
            }
        }
        return pull.captured || super.dispatchTouchEvent(event)
    }
}

internal fun MainActivity.reactions(row: LinearLayout, item: org.json.JSONObject, path: String, compact: Boolean = false) {
    val controls = mutableListOf<PetButton>()
    var selected = item.optInt("myReaction")
    var busy = false
    fun confirmCounts() {
        if (route.page !in setOf("feed", "mine", "post")) return
        for (button in controls) {
            val count = item.optInt(button.pet.field)
            if (!receivedReactions.observe(path, button.pet, count, item.optInt("myReaction"))) continue
            // Refresh creates new views. Wait for their first layout and the
            // restored scroll position before checking visibility.
            fun play() {
                button.post {
                    if (foreground && activeDialog?.isShowing != true && button.isShown &&
                        button.getLocalVisibleRect(android.graphics.Rect())) {
                        button.celebrate(setting("motion"), received = true)
                    }
                }
            }
            if (button.isLaidOut) play()
            else button.addOnLayoutChangeListener(object : View.OnLayoutChangeListener {
                override fun onLayoutChange(view: View, l: Int, t: Int, r: Int, b: Int,
                                            oldL: Int, oldT: Int, oldR: Int, oldB: Int) {
                    view.removeOnLayoutChangeListener(this)
                    play()
                }
            })
        }
    }
    fun render() {
        val saved = item.optInt("myReaction")
        for (button in controls) {
            val pet = button.pet
            val count = pet.previewCount(item.optInt(pet.field), saved, selected)
            button.show(selected == pet.value, count, smallMetric(count))
        }
    }
    fun choose(pet: Pet) {
        if (busy) return
        val desired = pet.next(selected)
        busy = true
        selected = desired
        render()
        if (desired != 0) controls.first { it.pet == pet }.celebrate(setting("motion"))
        // The detail view and feed can hold separate copies of this post.
        feed = null
        ownFeed = null
        val target = item.string("id")
        val settled = live.writing()
        task({
            val result = api.request(path + "/reaction", "PUT", obj("value" to desired))
            ReactionReceipt.read(target, desired, result)
        }, { receipt ->
            settled()
            item.put("myReaction", receipt.selected)
            item.put(Pet.CAT.field, receipt.cat)
            item.put(Pet.DOG.field, receipt.dog)
            selected = receipt.selected
            receipt.updatedRevision(route.page, screenRevision, row.isAttachedToWindow)?.let { screenRevision = it }
            busy = false
            render()
            if (row.isAttachedToWindow) confirmCounts()
        }, { failure ->
            settled()
            selected = item.optInt("myReaction")
            busy = false
            render()
            if (failure is HttpFailure && failure.status in listOf(403, 404)) { invalidate(); reload() }
            toast(message(failure))
        })
    }
    for (pet in Pet.entries) {
        val control = PetButton(this, pet) { choose(pet) }
        controls.add(control)
        if (compact) row.addView(control, LinearLayout.LayoutParams(dp(68), -2)) else row.flex(control)
    }
    render()
    confirmCounts()
}
