package com.example.catsdogs

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.*
import android.net.Uri
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.Base64
import androidx.core.content.FileProvider
import androidx.core.content.res.ResourcesCompat
import androidx.core.graphics.createBitmap
import androidx.core.graphics.scale
import androidx.core.graphics.withSave
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.time.Instant

private const val WEB_LIMIT = 128 * 1024
private val spacing = Regex("\\s+")

internal fun cardExcerpt(text: String, limit: Int): String =
    StickerCodes.excerpt(text.replace("**", "").replace(Regex("(?m)^#{1,3} +"), "")
        .replace(spacing, " ").trim(), limit)

/** Never use video bytes as a share attachment, even for the owner. */
internal fun cardPhotoPath(parts: List<Attachment>): String? =
    parts.firstOrNull { it.kind == "image" && it.local == null && it.aiLabel != "ai_generated" }
        ?.let { it.path.ifBlank { it.thumbnail } }?.takeIf { it.startsWith("/v1/media/") }

private data class CardCopy(
    val id: String, val version: Int, val name: String, val date: String,
    val author: PostMediaSource, val headline: String, val excerpt: String,
    val photo: String?, val repost: Boolean
)

private fun JSONObject.cardCopy(): CardCopy {
    val source = mediaSource()
    val author = string("authorName")
    val date = postOriginLine("", "", optLong("createdAt").takeIf { it in 1..253402300799L }?.let(Instant::ofEpochSecond))
    if (!repostSource().allowed || !source.attributed || author.isBlank() || date.isBlank()) {
        throw IOException("此帖暂不可分享")
    }
    val title = string("articleTitle")
    val lead = string("articleLead")
    val body = string("text")
    val note = string("commentary").trim()
    val repost = source.post != source.original
    val preview = cardExcerpt(if (title.isNotBlank()) lead.ifBlank { body } else body, 400)
    val pieces = postMedia()
    val fallback = if (pieces.any { it.kind == "video" }) "视频动态" else "图片动态"
    val headline = when {
        repost && note.isNotEmpty() -> note
        title.isNotBlank() -> title
        preview.isBlank() -> fallback
        else -> ""
    }
    val excerpt = if (repost && note.isNotEmpty()) title.ifBlank { preview } else preview
    return CardCopy(string("id"), optInt("version"), author, date, source,
        cardExcerpt(headline, 150), excerpt, cardPhotoPath(pieces), repost)
}

internal fun JSONObject.sameShareContent(other: JSONObject) = cardCopy() == other.cardCopy()

private fun MainActivity.coverImage(copy: CardCopy): Bitmap? = copy.photo?.let { path ->
    decodePhoto(api.imageBytes(path, api.requestToken.get() ?: api.token), 1500)
}

private fun Canvas.block(text: String, x: Float, top: Float, width: Int, size: Float,
                         lines: Int, color: Int, bold: Boolean = false): Float {
    if (text.isBlank()) return top
    val style = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        textSize = size
        if (bold) typeface = Typeface.create("sans-serif", Typeface.BOLD)
    }
    val paragraph = StaticLayout.Builder.obtain(text, 0, text.length, style, width)
        .setIncludePad(false).setLineSpacing(6f, 1f).setMaxLines(lines)
        .setAlignment(Layout.Alignment.ALIGN_NORMAL).setEllipsize(TextUtils.TruncateAt.END).build()
    withSave {
        translate(x, top)
        paragraph.draw(this)
    }
    return top + paragraph.height
}

private fun Canvas.cover(photo: Bitmap, frame: RectF, source: PostMediaSource) {
    val scale = maxOf(frame.width() / photo.width, frame.height() / photo.height)
    val halfW = scale * photo.width / 2
    val halfH = scale * photo.height / 2
    val region = RectF(frame.centerX() - halfW, frame.centerY() - halfH, frame.centerX() + halfW, frame.centerY() + halfH)
    withSave {
        clipPath(Path().apply { addRoundRect(frame, 28f, 28f, Path.Direction.CW) })
        drawRect(frame, Paint().apply { color = 0xFFF1F3F7.toInt() })
        drawBitmap(photo, null, region, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        stamp(this, frame, source)
    }
}

private fun Context.renderCard(copy: CardCopy, photo: Bitmap?, width: Int): Bitmap {
    val scale = width / 1200f
    val height = if (photo == null) 900f else 1400f
    val output = createBitmap(width, (height * scale).toInt(), Bitmap.Config.ARGB_8888)
    val canvas = Canvas(output)
    canvas.scale(scale, scale)
    val ink = 0xFF211F35.toInt()
    val muted = 0xFF636176.toInt()
    val cat = 0xFF7750CA.toInt()
    val dog = 0xFFCB641B.toInt()
    val p = Paint(Paint.ANTI_ALIAS_FLAG)
    p.shader = LinearGradient(0f, 0f, 1200f, height, 0xFFF1E9FF.toInt(), 0xFFFFEEE1.toInt(), Shader.TileMode.CLAMP)
    canvas.drawRect(0f, 0f, 1200f, height, p)
    p.shader = null
    p.color = Color.WHITE
    canvas.drawRoundRect(RectF(46f, 138f, 1154f, height - 46f), 46f, 46f, p)

    p.typeface = Typeface.DEFAULT_BOLD
    p.textSize = 58f
    val words = listOf("cats" to cat, "&" to ink, "dogs" to dog)
    var at = 600f - words.map { p.measureText(it.first) }.sum() / 2f
    fun pet(res: Int, x: Int) {
        ResourcesCompat.getDrawable(resources, res, theme)?.mutate()?.apply { setBounds(x, 43, x + 59, 102); draw(canvas) }
    }
    pet(R.drawable.pet_cat_filled, at.toInt() - 82)
    for ((word, color) in words) {
        p.color = color
        canvas.drawText(word, at, 92f, p)
        at += p.measureText(word)
    }
    pet(R.drawable.pet_dog_filled, at.toInt() + 23)

    val byline = if (copy.repost) "@" + copy.name + "  转发  @" + copy.author.name else "@" + copy.name
    canvas.block(byline, 100f, 184f, 1000, 46f, 1, ink, true)
    canvas.block(copy.date, 100f, 250f, 1000, 32f, 1, muted)
    val textTop = if (photo != null) {
        canvas.cover(photo, RectF(100f, 326f, 1100f, 888f), copy.author)
        924f
    } else 330f
    val footer = height - 164f
    val hasTitle = copy.headline.isNotBlank()
    var y = textTop
    if (hasTitle) y = canvas.block(copy.headline, 100f, y, 1000, 54f, 2, ink, true) + 18f
    val fontSize = if (hasTitle) 36f else 46f
    val lines = ((footer - y - 20f) / (fontSize * 1.25f + 6f)).toInt().coerceIn(1, 6)
    canvas.block(copy.excerpt, 100f, y, 1000, fontSize, lines, if (hasTitle) muted else ink)
    p.color = 0xFFE7E6ED.toInt()
    p.strokeWidth = 2f
    canvas.drawLine(100f, footer, 1100f, footer, p)
    canvas.block("cats&dogs", 100f, footer + 38f, 640, 30f, 1, muted)
    return output
}

private fun Bitmap.jpeg(quality: Int): ByteArray =
    ByteArrayOutputStream().use {
        if (!compress(Bitmap.CompressFormat.JPEG, quality, it)) throw IOException("无法生成分享卡片")
        it.toByteArray()
    }

/** One in-memory, attributed image for the preview, web derivative and image-only export.
 * No original file, video, device model, location or account credential leaves this view. */
internal class SharePreview(val image: Bitmap, val summary: String, private val hasPhoto: Boolean) {
    fun publicCover(): String? {
        if (!hasPhoto) return null
        val small = image.scale(810, image.height * 810 / image.width)
        try {
            for (quality in listOf(88, 76, 62)) {
                val bytes = small.jpeg(quality)
                if (bytes.size <= WEB_LIMIT) return Base64.encodeToString(bytes, Base64.NO_WRAP)
            }
            return null
        } finally { if (small !== image) small.recycle() }
    }
}

internal fun MainActivity.renderSharePreview(post: JSONObject): SharePreview {
    val copy = post.cardCopy()
    val photo = try {
        coverImage(copy)
    } catch (e: HttpFailure) {
        throw e
    } catch (_: IOException) { null }
    val image = try { renderCard(copy, photo, 1200) } finally { photo?.recycle() }
    val summary = cardSummary(copy.headline.ifBlank { copy.excerpt }).ifBlank { "cats&dogs" }
    return SharePreview(image, summary, photo != null)
}

private fun Context.shareUri(bitmap: Bitmap): Uri {
    val dir = File(cacheDir, "post-share-cards").apply { mkdirs() }
    dir.listFiles()?.filter { it.isFile && it.extension == "jpg" && System.currentTimeMillis() - it.lastModified() > 3600000 }
        ?.forEach { it.delete() }
    val jpeg = File(dir, uid() + ".jpg")
    try {
        jpeg.writeBytes(bitmap.jpeg(92))
        return FileProvider.getUriForFile(this, "$packageName.sharecards", jpeg)
    } catch (error: Throwable) {
        jpeg.delete()
        throw error
    }
}

internal data class PreparedPostCard(val uri: Uri, val title: String)

/** The receiving app should only auto-link the explicitly requested, verified post URL. */
internal fun cardSummary(text: String): String {
    val clean = StringBuilder(text)
    for (address in WebAddresses.detect(text).asReversed()) clean.replace(address.start, address.end, "[链接]")
    return cardExcerpt(clean.toString(), 100)
}

internal fun cardCaption(summary: String, publicURL: String?): String =
    if (publicURL == null) summary else "$summary\n$publicURL"

/** Only the explicit image-only option sends a file. It never includes a public URL. */
internal fun Context.preparePostCard(preview: SharePreview) =
    PreparedPostCard(shareUri(preview.image), preview.summary)

internal fun MainActivity.sharePostCard(card: PreparedPostCard) {
    val send = Intent(Intent.ACTION_SEND).apply {
        type = "image/jpeg"
        putExtra(Intent.EXTRA_TITLE, card.title)
        putExtra(Intent.EXTRA_STREAM, card.uri)
        clipData = ClipData.newUri(contentResolver, "cats&dogs", card.uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    try { startActivity(Intent.createChooser(send, getString(R.string.share_post))) }
    catch (_: android.content.ActivityNotFoundException) { toast(getString(R.string.share_no_apps)) }
}
