package com.example.catsdogs

import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.SeekBar
import kotlin.math.roundToInt

internal const val PICK_AVATAR = 4927

private class AvatarCropView(context: Context, private val photo: Bitmap, start: AvatarCrop) : View(context) {
    var crop = start
        set(value) { field = value; invalidate() }
    var resized: ((Float) -> Unit)? = null
    private val imagePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply { color = Color.WHITE }
    private val frame = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeWidth = context.dp(2).toFloat()
    }
    private val shade = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x99000000.toInt() }
    private val mask = Path()
    private val rect = RectF()
    private val fit get() = minOf(width.toFloat() / crop.width, height.toFloat() / crop.height)
    private var lastX = 0f
    private var lastY = 0f
    private val scaling = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            crop = crop.resize(crop.zoom * detector.scaleFactor)
            resized?.invoke(crop.zoom)
            return true
        }
    }).apply { isQuickScaleEnabled = false }

    init {
        contentDescription = "拖动头像框，双指缩放"
        setBackgroundColor(Color.BLACK)
    }

    override fun onDraw(canvas: Canvas) {
        val scale = fit
        val dx = (width - crop.width * scale) / 2
        val dy = (height - crop.height * scale) / 2
        canvas.save()
        canvas.translate(dx, dy)
        canvas.scale(scale, scale)
        canvas.drawRect(0f, 0f, crop.width.toFloat(), crop.height.toFloat(), imagePaint)
        crop.drawOriented(canvas, photo, imagePaint)
        canvas.restore()

        val side = crop.side * scale
        val left = dx + crop.left * scale
        val top = dy + crop.top * scale
        rect.set(left, top, left + side, top + side)
        val radius = avatarRadius(side.roundToInt())
        mask.reset()
        mask.fillType = Path.FillType.EVEN_ODD
        mask.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
        mask.addRoundRect(rect, radius, radius, Path.Direction.CW)
        canvas.drawPath(mask, shade)
        rect.inset(frame.strokeWidth / 2, frame.strokeWidth / 2)
        canvas.drawRoundRect(rect, radius, radius, frame)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!isEnabled || fit <= 0) return false
        scaling.onTouchEvent(event)
        val index = if (event.actionMasked == MotionEvent.ACTION_POINTER_UP && event.actionIndex == 0) 1 else 0
        val x = event.getX(index)
        val y = event.getY(index)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> parent.requestDisallowInterceptTouchEvent(true)
            MotionEvent.ACTION_MOVE -> if (event.pointerCount == 1 && !scaling.isInProgress) {
                crop = crop.position(crop.x + (x - lastX) / fit, crop.y + (y - lastY) / fit)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> parent.requestDisallowInterceptTouchEvent(false)
        }
        lastX = x
        lastY = y
        return true
    }
}

private class AvatarTile(context: Context) : FrameLayout(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, widthMeasureSpec)
    }
}

/** Changes stay in memory until the chooser's Save, then belong to the parent form. */
internal class AvatarEditor(
    private val app: MainActivity,
    private val name: String,
    private val original: String,
    private val cancel: () -> Unit,
    private val save: (String) -> Unit
) {
    val content = app.col()
    private var selection = original
    private var dog = original.startsWith("dog_")
    private var source: Bitmap? = null
    private var applied: AvatarCrop? = null
    private var picking = false
    private var cropActive = false
    private var busy = false

    fun back(): Boolean {
        if (busy) return true
        if (!cropActive) return false
        choices()
        return true
    }

    private fun waiting() {
        busy = true
        content.removeAllViews()
        content.add(ProgressBar(app), 24, 44)
    }

    private fun album() {
        val files = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
        val picker = if (Build.VERSION.SDK_INT >= 33) Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*") else files
        picking = true
        try {
            app.startActivityForResult(picker, PICK_AVATAR)
        } catch (_: android.content.ActivityNotFoundException) {
            try { app.startActivityForResult(files, PICK_AVATAR) }
            catch (_: android.content.ActivityNotFoundException) {
                picking = false
                app.toast("此设备无法打开图片选择器。")
            }
        }
    }

    fun picked(uri: Uri?) {
        if (!picking) return
        picking = false
        if (uri == null) return
        waiting()
        app.task({ loadAvatarImage(app, uri) }, { image ->
            if (app.avatarEditor === this) crop(image, AvatarCrop(image.width, image.height))
        }, { error ->
            if (app.avatarEditor === this) {
                choices()
                app.toast(when (error) {
                    is ImageProvenance.NeedsOriginal -> "无法核对这张照片的来源，请换一张。"
                    is java.io.IOException -> error.message?.takeIf { msg -> msg.any { it.code > 127 } }
                        ?: "无法读取这张图片，请换一张重试。"
                    else -> "无法读取这张图片，请换一张重试。"
                })
            }
        })
    }

    fun choices(): Unit = with(app) {
        // Also runs after applying a crop, when the gallery may have paused the app.
        if (foreground && route.page != "auth") api.prepareAvatarWrite()
        busy = false
        cropActive = false
        content.removeAllViews()
        val side = avatarSide(90)
        val preview = userAvatar(name.ifBlank { "?" }, selection, 90).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            contentDescription = when {
                selection in avatarPresets -> (if (selection.startsWith("dog_")) "狗狗 " else "猫猫 ") + selection.takeLast(2).toInt()
                selection.isEmpty() -> "默认头像"
                else -> "自定义头像"
            }
        }
        content.addView(preview, LinearLayout.LayoutParams(side, side).apply {
            gravity = Gravity.CENTER_HORIZONTAL
        })
        content.add(row().apply {
            flex(link("猫猫") { dog = false; choices() }.apply { isSelected = !dog })
            flex(link("狗狗") { dog = true; choices() }.apply { isSelected = dog })
        }, 14)

        avatarPresets.keys.filter { it.startsWith(if (dog) "dog_" else "cat_") }.chunked(5).forEach { keys ->
            val strip = row()
            for (key in keys) {
                val tile = AvatarTile(app).apply {
                    isSelected = key == selection
                    isFocusable = true
                    contentDescription = (if (dog) "狗狗 " else "猫猫 ") + key.takeLast(2).toInt()
                    val gap = dp(4)
                    setPadding(gap, gap, gap, gap)
                    background = shape(Color.TRANSPARENT, 13).apply {
                        if (key == selection) setStroke(dp(2), green)
                    }
                    addView(userAvatar("", key, 48, scaleWithFont = false), FrameLayout.LayoutParams(-1, -1))
                    setOnClickListener { selection = key; choices() }
                }
                strip.flex(tile)
            }
            content.add(strip, 6)
        }
        content.add(button("从相册选择") { album() }, 16)
        if (api.publicTest) {
            content.add(label("仅上传裁剪后的头像。内测成员可见，测试库保留历史版本。", 12, muted)
                .apply { gravity = Gravity.CENTER }, 6)
        }
        content.add(row().apply {
            if (selection.startsWith(PHOTO_PREFIX)) {
                flex(link("重新裁剪") {
                    val image = source ?: avatarCache.get(selection)
                    if (image != null) crop(image, applied ?: AvatarCrop(image.width, image.height))
                    else toast("请从相册重新选择照片。")
                })
            }
            if (selection.isNotEmpty()) flex(link("恢复默认头像") { selection = ""; choices() })
        })
        content.add(row().apply {
            flex(link("取消") { cancel() })
            flex(button(if (route.page == "avatar") "保存" else "完成", true) {
                waiting()
                save(selection)
            }.apply { isEnabled = selection != original }, 8)
        }, 10)
    }

    private fun crop(image: Bitmap, edit: AvatarCrop): Unit = with(app) {
        if (foreground && route.page != "auth") api.prepareAvatarWrite()
        busy = false
        cropActive = true
        content.removeAllViews()
        val view = AvatarCropView(app, image, edit)
        content.add(view, 0, (resources.configuration.screenHeightDp * .4f).roundToInt().coerceIn(170, 416))
        content.add(label("拖动头像框，双指缩放", 13, muted).apply { gravity = Gravity.CENTER }, 10)
        val zoom = SeekBar(app).apply {
            max = 300
            progress = ((edit.zoom - 1f) * 100).roundToInt()
            contentDescription = "头像缩放"
            minimumHeight = dp(44)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onStartTrackingTouch(seekBar: SeekBar) = Unit
                override fun onStopTrackingTouch(seekBar: SeekBar) = Unit
                override fun onProgressChanged(seekBar: SeekBar, n: Int, fromUser: Boolean) {
                    if (fromUser) view.crop = view.crop.resize(1f + n / 100f)
                }
            })
        }
        view.resized = { zoom.progress = ((it - 1f) * 100f).roundToInt() }
        content.add(zoom, 4)
        content.add(row().apply {
            flex(link("旋转 90°") { view.crop = view.crop.rotate() })
            flex(link("重置") { view.crop = AvatarCrop(image.width, image.height); zoom.progress = 0 })
        })
        content.add(row().apply {
            flex(link("取消") { choices() })
            flex(button("应用", true) {
                val finalCrop = view.crop
                waiting()
                task({ finalCrop.encode(image) }, { avatar ->
                    if (app.avatarEditor === this@AvatarEditor) {
                        source = image
                        applied = finalCrop
                        selection = avatar
                        choices()
                    }
                }, {
                    if (app.avatarEditor === this@AvatarEditor) {
                        crop(image, finalCrop)
                        toast("无法生成头像，请换一张照片。")
                    }
                })
            }, 8)
        }, 8)
    }
}

internal fun MainActivity.avatarDialog(name: String, initial: String, accept: (String) -> Unit) {
    val panel = ScrollView(this)
    val sheet = AlertDialog.Builder(this).setTitle("选择头像").setView(panel).create()
    val editor = AvatarEditor(this, name, initial, { sheet.dismiss() }) {
        accept(it)
        sheet.dismiss()
    }
    avatarEditor = editor
    editor.content.pad(16, 14)
    editor.choices()
    panel.addView(editor.content)
    dialog(sheet) { if (avatarEditor === editor) avatarEditor = null }
}

internal fun MainActivity.avatarPage() {
    frame("更换头像")
    val original = me.string("avatar")
    val editor = AvatarEditor(this, me.string("name"), original, { navigateBack() }) { selection ->
        task({ api.request("/me", "PATCH", obj("avatar" to selection)).requireAvatar(selection) }, { result ->
            me = result
            invalidate()
            avatarEditor = null
            toast("头像已保存")
            navigateBack()
        }, {
            avatarEditor?.choices()
            toast(message(it))
        })
    }
    avatarEditor = editor
    editor.choices()
    body.add(editor.content)
}

internal fun org.json.JSONObject.requireAvatar(value: String): org.json.JSONObject {
    if (string("avatar") != value) throw java.io.IOException("头像未能保存，请稍后重试。")
    return this
}

internal fun MainActivity.editableAvatar(name: String, value: String, size: Int) = FrameLayout(this).apply {
    addView(userAvatar(name, value, size), FrameLayout.LayoutParams(-1, -1))
    val badge = icon(R.drawable.ui_camera, onAccent).apply {
        background = shape(green, 12).apply { setStroke(dp(1), paper) }
        setPadding(dp(4), dp(4), dp(4), dp(4))
    }
    addView(badge, FrameLayout.LayoutParams(dp(22), dp(22), Gravity.END or Gravity.BOTTOM))
    editAvatarTarget { go(Route("avatar")) }
}

internal fun View.editAvatarTarget(caption: String = "更换头像", action: () -> Unit) {
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
    contentDescription = caption
    isFocusable = true
    setOnClickListener { action() }
}
