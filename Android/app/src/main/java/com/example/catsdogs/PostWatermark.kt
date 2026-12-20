package com.example.catsdogs

import android.graphics.*
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import kotlin.math.roundToInt
import kotlin.math.sqrt

// A single mutable, oriented software bitmap keeps peak memory bounded on 24 MP uploads.
internal fun markedPhotoScale(width: Int, height: Int): Double {
    require(width > 0 && height > 0)
    return minOf(1.0, 4096.0 / maxOf(width, height), sqrt(8_000_000.0 / (width.toDouble() * height)))
}

internal fun writeMarkedPhoto(file: File, bytes: ByteArray, source: PostMediaSource, format: DownloadFormat) {
    require(!format.video && source.attributed)
    val photo = ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
        val w = info.size.width
        val h = info.size.height
        val scale = markedPhotoScale(w, h)
        decoder.setTargetSize((w * scale).roundToInt().coerceAtLeast(1), (h * scale).roundToInt().coerceAtLeast(1))
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        decoder.isMutableRequired = true
    }
    // Tiny uploads still need legible attribution. Only expand the derivative, never the owner's file.
    val marked = if (photo.width >= 512 && photo.height >= 205) photo else {
        val w = photo.width.toFloat()
        val h = photo.height.toFloat()
        val scale = minOf(maxOf(512 / w, 205 / h), 4096 / w, 4096 / h)
        val output = Bitmap.createBitmap(maxOf(512, (w * scale).roundToInt()),
            maxOf(205, (h * scale).roundToInt()), Bitmap.Config.ARGB_8888)
        val left = (output.width - w * scale) / 2f
        val top = (output.height - h * scale) / 2f
        val dst = RectF(left, top, left + w * scale, top + h * scale)
        Canvas(output).drawBitmap(photo, null, dst, Paint(Paint.FILTER_BITMAP_FLAG))
        photo.recycle()
        output
    }
    try {
        stamp(Canvas(marked), RectF(0f, 0f, marked.width.toFloat(), marked.height.toFloat()), source)
        val codec = if (format == DownloadFormat.PNG) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
        file.outputStream().buffered().use { if (!marked.compress(codec, 96, it)) throw IOException("无法生成带水印图片") }
    } finally { marked.recycle() }
}

internal fun stamp(canvas: Canvas, area: RectF, source: PostMediaSource) {
    require(source.attributed)
    val label = "@" + source.name
    val date = source.date
    val author = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 26f
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        color = Color.WHITE
    }
    val whenPosted = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 21f; color = 0xFFF5F5F7.toInt() }
    val width = maxOf(author.measureText(label), whenPosted.measureText(date)) + 36f
    val height = author.descent() - author.ascent() + whenPosted.descent() - whenPosted.ascent() + 30f
    // Scale to fit even for 40-character names and extreme aspect ratios.
    val ratio = minOf(area.width() / 1000f, area.height() / 410f, area.width() * .76f / width)
    val margin = 22 * ratio
    canvas.save()
    canvas.translate(area.right - width * ratio - margin, area.top + margin)
    canvas.scale(ratio, ratio)
    canvas.drawRoundRect(RectF(0f, 0f, width, height), 18f, 18f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xAF11131C.toInt() })
    canvas.drawText(label, 18f, 12f - author.ascent(), author)
    canvas.drawText(date, 18f, height - 12f - whenPosted.descent(), whenPosted)
    canvas.restore()
}
