package com.example.catsdogs

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.net.Uri
import android.util.LruCache
import android.view.View
import android.widget.ImageView
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.Base64

private const val SIDE = 256
private const val LIMIT = 49_152
internal const val PHOTO_PREFIX = "jpeg:"
internal fun canEditAvatar(owner: String, viewed: String) = owner.isNotBlank() && viewed == owner

internal val avatarPresets = linkedMapOf(
    "cat_01" to R.drawable.avatar_cat_01, "cat_02" to R.drawable.avatar_cat_02,
    "cat_03" to R.drawable.avatar_cat_03, "cat_04" to R.drawable.avatar_cat_04,
    "cat_05" to R.drawable.avatar_cat_05, "cat_06" to R.drawable.avatar_cat_06,
    "cat_07" to R.drawable.avatar_cat_07, "cat_08" to R.drawable.avatar_cat_08,
    "cat_09" to R.drawable.avatar_cat_09, "cat_10" to R.drawable.avatar_cat_10,
    "dog_01" to R.drawable.avatar_dog_01, "dog_02" to R.drawable.avatar_dog_02,
    "dog_03" to R.drawable.avatar_dog_03, "dog_04" to R.drawable.avatar_dog_04,
    "dog_05" to R.drawable.avatar_dog_05, "dog_06" to R.drawable.avatar_dog_06,
    "dog_07" to R.drawable.avatar_dog_07, "dog_08" to R.drawable.avatar_dog_08,
    "dog_09" to R.drawable.avatar_dog_09, "dog_10" to R.drawable.avatar_dog_10
)

// Reject oversized photos before decoding, including valid JPEGs with oversized dimensions.
internal fun avatarBytes(value: String): ByteArray? {
    if (!value.startsWith("jpeg:/9j/") || value.length - PHOTO_PREFIX.length !in 4..65_536) return null
    return runCatching { Base64.getDecoder().decode(value.substring(PHOTO_PREFIX.length)) }
        .getOrNull()?.takeIf { it.size <= LIMIT }
}

internal fun decodedAvatar(value: String): Bitmap? {
    val bytes = avatarBytes(value) ?: return null
    val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, size)
    if (size.outWidth != SIDE || size.outHeight != SIDE || size.outMimeType != "image/jpeg") return null
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
}

internal class AvatarCache : LruCache<String, Bitmap>(16) {
    override fun create(key: String): Bitmap? = decodedAvatar(key)
}

internal fun MainActivity.userAvatar(name: String, value: String, size: Int = 40, scaleWithFont: Boolean = true): View {
    val preset = avatarPresets[value]
    val photo = if (value.startsWith(PHOTO_PREFIX)) avatarCache.get(value) else null
    if (preset == null && photo == null) return avatar(name, size, scaleWithFont)
    val side = if (scaleWithFont) avatarSide(size) else dp(size)
    return ImageView(this).apply {
        if (preset != null) setImageResource(preset) else setImageBitmap(photo)
        scaleType = ImageView.ScaleType.CENTER_CROP
        background = shape(secondary).apply { cornerRadius = avatarRadius(side) }
        clipToOutline = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
}

internal fun loadAvatarImage(context: Context, uri: Uri): Bitmap {
    if (uri.scheme != "content") throw IOException("请选择相册中的照片。")
    val resolver = context.contentResolver
    resolver.openAssetFileDescriptor(uri, "r")?.use {
        if (it.length > 64L * 1024 * 1024) throw IOException("请选择不超过 64 MiB 的照片。")
    }
    val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, info) }
    if (info.outMimeType !in setOf("image/jpeg", "image/png", "image/webp", "image/heic", "image/heif", "image/avif")) {
        throw IOException("请选择一张静态照片。")
    }
    return checkedPhotoBitmap(context, uri, info.outMimeType, 2048, stillOnly = true)
}

/** Coordinates in the rotated bitmap's pixel space. The selection is always square. */
internal data class AvatarCrop(
    val width: Int, val height: Int, val turns: Int = 0,
    val x: Float = width / 2f, val y: Float = height / 2f, val zoom: Float = 1f
) {
    val side get() = minOf(width, height) / zoom
    val left get() = x - side / 2
    val top get() = y - side / 2
    fun position(cx: Float, cy: Float): AvatarCrop {
        val r = side / 2
        return copy(x = cx.coerceIn(r, width - r), y = cy.coerceIn(r, height - r))
    }
    fun resize(factor: Float) = copy(zoom = factor.coerceIn(1f, 4f)).position(x, y)
    fun rotate() = AvatarCrop(height, width, (turns + 1) % 4, height - y, x, zoom)
}

internal fun AvatarCrop.drawOriented(canvas: Canvas, image: Bitmap, paint: Paint) {
    canvas.save()
    canvas.translate(width * .5f, height * .5f)
    canvas.rotate(turns * 90f)
    canvas.translate(-image.width / 2f, -image.height / 2f)
    canvas.drawBitmap(image, null, android.graphics.Rect(0, 0, image.width, image.height), paint)
    canvas.restore()
}

// Flatten to sRGB pixels only. Some OS JPEG encoders insert a fresh ICC
// profile or a comment. Keep the baseline encoder's coding tables and scan.
internal fun jpegWithoutMetadata(jpeg: ByteArray): ByteArray {
    fun u(i: Int) = jpeg[i].toInt() and 255
    require(jpeg.size >= 4 && u(0) == 255 && u(1) == 216)
    val out = ByteArrayOutputStream(jpeg.size)
    out.write(jpeg, 0, 2)
    var start = 2
    while (start + 4 <= jpeg.size) {
        require(u(start) == 255)
        val marker = u(start + 1)
        if (marker == 0xDA) {
            out.write(jpeg, start, jpeg.size - start)
            return out.toByteArray()
        }
        val size = 256 * u(start + 2) + u(start + 3)
        require(size >= 2 && start + size + 2 <= jpeg.size)
        if (marker !in 0xE1..0xEF && marker != 0xFE) out.write(jpeg, start, size + 2)
        start += size + 2
    }
    throw IOException("无法处理这张照片，请换一张重试。")
}

internal fun AvatarCrop.encode(image: Bitmap): String {
    val result = Bitmap.createBitmap(SIDE, SIDE, Bitmap.Config.ARGB_8888)
    try {
        val canvas = Canvas(result)
        canvas.drawColor(Color.WHITE)
        canvas.scale(SIDE / side, SIDE / side)
        canvas.translate(-left, -top)
        drawOriented(canvas, image, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        val output = ByteArrayOutputStream()
        for (quality in intArrayOf(92, 86, 78, 65, 50)) {
            output.reset()
            if (!result.compress(Bitmap.CompressFormat.JPEG, quality, output)) break
            val bytes = jpegWithoutMetadata(output.toByteArray())
            if (bytes.size <= LIMIT) return PHOTO_PREFIX + Base64.getEncoder().encodeToString(bytes)
        }
        throw IOException("无法生成头像，请换一张照片。")
    } finally {
        result.recycle()
    }
}
