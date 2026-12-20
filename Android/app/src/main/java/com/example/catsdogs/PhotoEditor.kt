package com.example.catsdogs

import android.app.AlertDialog
import android.content.Context
import android.graphics.*
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.*
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.math.abs
import kotlin.math.roundToInt

// Cropping is normalized to the oriented image. Transform the crop with the
// image, so rotating or mirroring doesn't discard the chosen composition.
internal data class Crop(val left: Float = 0f, val top: Float = 0f, val right: Float = 1f, val bottom: Float = 1f) {
    fun rotate() = Crop(1 - bottom, left, 1 - top, right)
    fun mirror() = Crop(1 - right, top, 1 - left, bottom)
    fun move(dx: Float, dy: Float): Crop {
        val x = dx.coerceIn(-left, 1 - right)
        val y = dy.coerceIn(-top, 1 - bottom)
        return Crop(left+x, top+y, right+x, bottom+y)
    }
    fun reshape(dx: Float, dy: Float, x: Int, y: Int): Crop {
        val marginX = minOf(.1f, right-left)
        val marginY = minOf(.1f, bottom-top)
        return Crop(
            if (x < 0) (left+dx).coerceIn(0f, (right-marginX).coerceAtLeast(0f)) else left,
            if (y < 0) (top+dy).coerceIn(0f, (bottom-marginY).coerceAtLeast(0f)) else top,
            if (x > 0) (right+dx).coerceIn((left+marginX).coerceAtMost(1f), 1f) else right,
            if (y > 0) (bottom+dy).coerceIn((top+marginY).coerceAtMost(1f), 1f) else bottom
        )
    }
    companion object {
        fun preset(photo: Float, target: Float): Crop {
            val x = (1 - minOf(1f, target / photo)) / 2
            val y = (1 - minOf(1f, photo / target)) / 2
            return Crop(x, y, 1-x, 1-y)
        }
    }
}

private data class PhotoEdit(val turns: Int = 0, val flip: Boolean = false, val crop: Crop = Crop(), val light: Int = 0) {
    fun turn() = copy(turns = (turns + if (flip) 3 else 1) % 4, crop = crop.rotate())
    fun mirror() = copy(flip = !flip, crop = crop.mirror())
    fun width(b: Bitmap) = if (turns % 2 == 0) b.width else b.height
    fun height(b: Bitmap) = if (turns % 2 == 0) b.height else b.width
    fun draw(canvas: Canvas, image: Bitmap) {
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        if (light != 0) paint.colorFilter = ColorMatrixColorFilter(ColorMatrix().apply {
            array[4] = light.toFloat()
            array[9] = light.toFloat()
            array[14] = light.toFloat()
        })
        canvas.save()
        canvas.translate(width(image) / 2f, height(image) / 2f)
        if (flip) canvas.scale(-1f, 1f)
        canvas.rotate(turns * 90f)
        canvas.drawBitmap(image, -image.width / 2f, -image.height / 2f, paint)
        canvas.restore()
    }

    fun render(image: Bitmap): ByteArray {
        val w = width(image)
        val h = height(image)
        val result = Bitmap.createBitmap(
            ((crop.right - crop.left) * w).roundToInt().coerceAtLeast(1),
            ((crop.bottom - crop.top) * h).roundToInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888
        )
        try {
            val canvas = Canvas(result)
            canvas.drawColor(Color.WHITE)
            canvas.translate(-crop.left * w, -crop.top * h)
            draw(canvas, image)
            val output = ByteArrayOutputStream()
            for (quality in listOf(94, 86, 78)) {
                output.reset()
                if (result.compress(Bitmap.CompressFormat.JPEG, quality, output) && output.size() <= 4 * 1024 * 1024) {
                    return output.toByteArray()
                }
            }
            throw IOException("图片过大，请缩小裁剪范围")
        } finally { result.recycle() }
    }
}

private class CropCanvas(context: Context, val bitmap: Bitmap) : View(context) {
    var edit = PhotoEdit()
        set(value) { field = value; invalidate() }
    private val frame = RectF()
    private val bounds = RectF()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var startX = 0f
    private var startY = 0f
    private var xEdge = 0
    private var yEdge = 0
    private var origin = Crop()

    init {
        setBackgroundColor(Color.BLACK)
        contentDescription = "拖动白框边角裁剪，拖动框内移动选区"
    }

    fun preset(aspect: Float) {
        edit = edit.copy(crop = Crop.preset(edit.width(bitmap).toFloat() / edit.height(bitmap), aspect))
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = edit.width(bitmap)
        val h = edit.height(bitmap)
        val inset = context.dp(12)
        val scale = minOf((width - 2 * inset).toFloat() / w, (height - 2 * inset).toFloat() / h)
        if (scale <= 0) return
        bounds.set((width-w*scale)/2, (height-h*scale)/2, (width+w*scale)/2, (height+h*scale)/2)
        canvas.save()
        canvas.translate(bounds.left, bounds.top)
        canvas.scale(scale, scale)
        edit.draw(canvas, bitmap)
        canvas.restore()
        val crop = edit.crop
        frame.set(bounds.left+crop.left*bounds.width(), bounds.top+crop.top*bounds.height(),
            bounds.left+crop.right*bounds.width(), bounds.top+crop.bottom*bounds.height())
        canvas.save()
        canvas.clipOutRect(frame)
        canvas.drawColor(0x93000000.toInt())
        canvas.restore()
        paint.color = 0x74ffffff
        paint.strokeWidth = context.dp(1).toFloat()
        for (step in 1..2) {
            val x = frame.left + frame.width() * step / 3
            val y = frame.top + frame.height() * step / 3
            canvas.drawLine(x, frame.top, x, frame.bottom, paint)
            canvas.drawLine(frame.left, y, frame.right, y, paint)
        }
        paint.color = Color.WHITE
        paint.style = Paint.Style.STROKE
        canvas.drawRect(frame, paint)
        paint.style = Paint.Style.FILL
        for (x in listOf(frame.left, frame.right)) for (y in listOf(frame.top, frame.bottom)) {
            canvas.drawCircle(x, y, context.dp(5).toFloat(), paint)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val radius = context.dp(24)
        fun edge(p: Float, a: Float, b: Float): Int {
            val da = abs(p-a)
            val db = abs(p-b)
            if (minOf(da,db) > minOf(radius.toFloat(), (b-a)*.35f)) return 0
            return if (da < db) -1 else 1
        }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (bounds.isEmpty) return false
                parent.requestDisallowInterceptTouchEvent(true)
                startX = event.x
                startY = event.y
                xEdge = edge(startX, frame.left, frame.right)
                yEdge = edge(startY, frame.top, frame.bottom)
                origin = edit.crop
            }
            MotionEvent.ACTION_MOVE -> {
                val dx = (event.x-startX)/bounds.width()
                val dy = (event.y-startY)/bounds.height()
                val next = if (xEdge == 0 && yEdge == 0) origin.move(dx,dy) else origin.reshape(dx,dy,xEdge,yEdge)
                edit = edit.copy(crop = next)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> parent.requestDisallowInterceptTouchEvent(false)
        }
        return true
    }
}

internal fun MainActivity.editPhoto(doc: StudioDraft, index: Int) {
    val item = doc.media.getOrNull(index) ?: return
    if (importBusy || doc.awaitingReceipt || item.kind != "image" || shelf.active !== doc) return
    if (item.needsRemoval) { toast("这张图片不可编辑，请移除或替换"); return }
    val files = mediaFiles
    fun valid() = !doc.awaitingReceipt && shelf.active === doc && doc.media.getOrNull(index) === item && !importBusy
    val loading = AlertDialog.Builder(this).setView(ProgressBar(this)).setNegativeButton("取消", null).create()
    dialog(loading)
    task({
        val bytes = if (item.local != null) files.open(item.local).use { it.readBytes() }
            else api.imageBytes(item.path, api.requestToken.get() ?: api.token)
        val mime = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, this)
        }.outMimeType
        if (mime !in setOf("image/jpeg", "image/png", "image/webp")) throw IOException("无法在编辑时核对原图来源")
        ImageProvenance.checkBeforeConversion(bytes.inputStream(), mime)
        decodePhoto(bytes, 2560)
    }, { image ->
        if (!valid() || !loading.isShowing) { image.recycle(); return@task }
        val canvas = CropCanvas(this, image)
        val content = col()
        val displayHeight = resources.configuration.screenHeightDp
        content.add(canvas, 0, (displayHeight * .4f).roundToInt().coerceIn(160, 460))
        val brightness = SeekBar(this).apply {
            max = 160
            progress = 80
            contentDescription = "亮度"
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onStartTrackingTouch(seekBar: SeekBar) = Unit
                override fun onStopTrackingTouch(seekBar: SeekBar) = Unit
                override fun onProgressChanged(seekBar: SeekBar, n: Int, fromUser: Boolean) {
                    canvas.edit = canvas.edit.copy(light = n - 80)
                }
            })
        }
        content.add(row().apply {
            flex(link("旋转") { canvas.edit = canvas.edit.turn() })
            flex(link("镜像") { canvas.edit = canvas.edit.mirror() })
            flex(link("重置") { brightness.progress = 80; canvas.edit = PhotoEdit() })
        })
        content.add(row().apply {
            flex(link("原幅") { canvas.edit = canvas.edit.copy(crop = Crop()) })
            flex(link("1:1") { canvas.preset(1f) })
            flex(link("4:5") { canvas.preset(.8f) })
            flex(link("16:9") { canvas.preset(16f / 9) })
        })
        content.add(row().apply {
            pad(14, 0)
            addView(label("亮度", 14, muted))
            flex(brightness)
            minimumHeight = dp(48)
        })
        val modal = AlertDialog.Builder(this).setTitle("编辑图片")
            .setView(ScrollView(this).apply { addView(content) })
            .setNegativeButton("取消", null).setPositiveButton("应用", null).create()
        dialog(modal)
        val applyButton = modal.getButton(AlertDialog.BUTTON_POSITIVE)
        applyButton.setOnClickListener {
            val settings = canvas.edit
            if (settings == PhotoEdit() || !valid()) { modal.dismiss(); return@setOnClickListener }
            applyButton.isEnabled = false
            task({ settings.render(image) }, { bytes ->
                if (modal.isShowing && valid()) {
                    val used = doc.media.sumOf { it.local?.size ?: 0L } - (item.local?.size ?: 0L)
                    if (used + bytes.size > VIDEO_LIMIT) {
                        toast("单篇附件合计最多 24 MiB")
                        applyButton.isEnabled = true
                    } else {
                        modal.dismiss()
                        replacePhoto(doc, index, item, bytes)
                    }
                }
            }, { error -> toast(message(error)); applyButton.isEnabled = true })
        }
    }, { error -> if (loading.isShowing) { loading.dismiss(); toast(message(error)) } })
}

private fun MainActivity.replacePhoto(doc: StudioDraft, index: Int, old: Attachment, bytes: ByteArray) {
    val files = mediaFiles
    val owner = api.token
    importBusy = true
    refreshComposer()
    Thread {
        val saved = runCatching { bytes.inputStream().use { files.save(it, 4L*1024*1024, 0) } }
        runOnUiThread {
            if (api.token != owner || files !== mediaFiles || isFinishing || isDestroyed) {
                files.remove(saved.getOrNull())
                return@runOnUiThread
            }
            importBusy = false
            if (shelf.active !== doc || doc.awaitingReceipt || doc.media.getOrNull(index) !== old) {
                files.remove(saved.getOrNull())
            } else saved.fold({ file ->
                doc.media[index] = Attachment("image", local = file, converted = true,
                    checkedBeforeConversion = true, paragraph = old.paragraph)
                shelf.save(doc, replacing = old)
            }, { toast(message(it)) })
            if (route.page == "compose" && route.id == doc.id) refreshComposer()
        }
    }.start()
}
