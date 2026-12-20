package com.example.catsdogs

import android.annotation.SuppressLint
import android.app.AlertDialog
import android.content.Context
import android.graphics.Color
import android.graphics.Matrix
import androidx.core.graphics.drawable.toDrawable
import android.graphics.drawable.Drawable
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import kotlin.math.abs

/** Matrix coordinates use the drawable's own bounds, not the cropped timeline thumbnail. */
// Match TimelinePhoto. Our API 28+ Activity uses the platform Material theme.
@SuppressLint("AppCompatCustomView")
private class PostPhotoView(context: Context) : ImageView(context) {
    private var zoom = 1f
    private var dx = 0f
    private var dy = 0f
    private var multiTouch = false
    private val pinch = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            zoomTo(zoom * detector.scaleFactor, detector.focusX, detector.focusY)
            return true
        }
    }).apply { isQuickScaleEnabled = false }
    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onLongPress(e: MotionEvent) { if (!multiTouch && isLongClickable) performLongClick() }
        override fun onDoubleTap(e: MotionEvent): Boolean {
            zoomTo(if (zoom > 1f) 1f else 2.5f, e.x, e.y)
            return true
        }
        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, distanceX: Float, distanceY: Float): Boolean {
            if (zoom > 1f && e2.pointerCount == 1) {
                dx -= distanceX; dy -= distanceY
                layoutPhoto()
            }
            return true
        }
    })
    init {
        scaleType = ScaleType.MATRIX
        setBackgroundColor(Color.BLACK)
        isFocusable = true
    }

    private fun zoomTo(next: Float, x: Float, y: Float) {
        val scale = next.coerceIn(1f, 5f)
        val factor = scale / zoom
        dx = dx * factor + (1f - factor) * (x - width / 2f)
        dy = dy * factor + (1f - factor) * (y - height / 2f)
        zoom = scale
        layoutPhoto()
    }

    private fun layoutPhoto() {
        val image = drawable ?: return
        val w = image.intrinsicWidth
        val h = image.intrinsicHeight
        if (w <= 0 || h <= 0 || width == 0 || height == 0) return
        val scale = minOf(width.toFloat() / w, height.toFloat() / h) * zoom
        val x = (width - w * scale) / 2f
        val y = (height - h * scale) / 2f
        dx = if (x >= 0) 0f else dx.coerceIn(x, abs(x))
        dy = if (y >= 0) 0f else dy.coerceIn(y, abs(y))
        imageMatrix = Matrix().apply { setScale(scale, scale); postTranslate(x + dx, y + dy) }
    }

    override fun setImageDrawable(drawable: Drawable?) {
        super.setImageDrawable(drawable)
        layoutPhoto()
    }
    override fun onSizeChanged(w: Int, h: Int, oldW: Int, oldH: Int) {
        super.onSizeChanged(w, h, oldW, oldH)
        layoutPhoto()
    }
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) multiTouch = false
        if (event.pointerCount > 1) multiTouch = true
        pinch.onTouchEvent(event)
        gestures.onTouchEvent(event)
        return true
    }
}

internal fun MainActivity.showPostPhoto(thumbnail: ImageView, part: Attachment, asset: PublishedAsset?) {
    val stage = FrameLayout(this)
    val photo = PostPhotoView(this).apply {
        contentDescription = "帖子配图"
        // A drawable has one callback. Never transfer it away from the feed's ImageView.
        setImageDrawable(thumbnail.drawable?.constantState?.newDrawable(resources))
    }
    stage.addView(photo, FrameLayout.LayoutParams(-1, -1))
    val viewer = AlertDialog.Builder(this).setView(stage).create()
    val close = iconButton("关闭图片", R.drawable.ui_sticker_close, Color.WHITE) { viewer.dismiss() }
    close.background = shape(0x99111827.toInt(), 24)
    stage.addView(close, FrameLayout.LayoutParams(dp(48), dp(48), Gravity.TOP or Gravity.END).apply {
        topMargin = dp(14)
        marginEnd = dp(12)
    })
    val viewerId = me.string("id")
    if (asset != null && asset.permits(viewerId, true)) {
        val shade = FrameLayout(this).apply {
            visibility = View.GONE
            setBackgroundColor(0x60000000)
            setOnClickListener { visibility = View.GONE }
        }
        val choices = col().apply { pad(14); background = shape(white, 22) }
        val own = asset.permits(viewerId, false)
        fun option(label: String, mark: Boolean, primary: Boolean) {
            choices.add(button(label, primary) {
                shade.visibility = View.GONE
                if (me.string("id") == viewerId) postExports.save(asset, mark)
            }, 5)
        }
        if (own) option("下载原图（无水印）", false, true)
        option(if (own) "下载带水印的图片" else "下载图片", true, !own)
        choices.add(link("取消") { shade.visibility = View.GONE }, 6)
        shade.addView(choices, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply { setMargins(dp(16), 0, dp(16), dp(24)) })
        stage.addView(shade, FrameLayout.LayoutParams(-1, -1))
        photo.contentDescription = "帖子配图，双击缩放，长按下载图片"
        photo.setOnLongClickListener {
            shade.visibility = View.VISIBLE
            choices.getChildAt(0)?.requestFocus()
            true
        }
    }
    dialog(viewer)
    viewer.window?.apply {
        setBackgroundDrawable(Color.BLACK.toDrawable())
        setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
    }
    if (part.path.isNotBlank() || part.local != null) {
        task({
            val bytes = if (part.local != null) mediaFiles.open(part.local).use { it.readBytes() }
                else api.imageBytes(part.path, api.requestToken.get() ?: api.token)
            decodePhoto(bytes, 2560)
        }, { if (viewer.isShowing) photo.setImageBitmap(it) }, { if (viewer.isShowing) toast(message(it)) })
    }
}
