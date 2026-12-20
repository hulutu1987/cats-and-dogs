package com.example.catsdogs

import android.graphics.Color
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

internal data class RepostSource(
    val id: String,
    val originalId: String,
    val visibility: String,
    val moderation: String,
    val prohibited: Boolean
) {
    val allowed get() = id.isNotBlank() && visibility == "public" && moderation == "published" && !prohibited
}

internal fun JSONObject.repostSource() = RepostSource(string("id"), string("originalId"),
    string("visibility"), string("moderationStatus"), hasProhibitedMedia())

/** Only the latest permission check may restore the source or enable sending. */
internal class RepostReview(private val source: RepostSource) {
    private var generation = 0
    val dirty get() = generation != 0
    var canSend = source.allowed
        private set

    fun beginCheck(): Int {
        canSend = false
        return ++generation
    }

    fun complete(ticket: Int, fresh: RepostSource?): Boolean {
        if (!dirty || ticket != generation) return false
        canSend = fresh != null && source.id == fresh.id &&
            source.originalId == fresh.originalId && fresh.allowed
        return true
    }
}

internal data class RepostCover(val path: String, val video: Boolean) {
    val hasMedia get() = video || path.isNotEmpty()
    companion object {
        fun select(video: Boolean, thumbnail: String, image: String) =
            RepostCover(thumbnail.ifEmpty { if (video) "" else image }, video)
    }
}

/** Always bind the server-projected root original, even when reposting a repost. */
internal fun MainActivity.repostCard(post: JSONObject, interactive: Boolean): LinearLayout {
    val quoted = post.string("originalId").isNotEmpty()
    val id = if (quoted) post.string("originalId") else post.string("id")
    val authorId = post.string(if (quoted) "originalAuthorId" else "authorId")
    val name = post.string(if (quoted) "originalAuthorName" else "authorName").ifBlank { "原帖作者" }
    val date = post.optLong(if (quoted) "originalCreatedAt" else "createdAt")
        .takeIf { it > 0 }?.let {
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm").withZone(ZoneId.systemDefault()).format(Instant.ofEpochSecond(it))
        }.orEmpty()
    val title = post.string("articleTitle")
    val text = StickerCodes.excerpt(if (title.isBlank()) post.string("text").trim() else post.string("articleLead"), 240)
    val attachments = post.optJSONArray("attachments")
    val first = attachments?.optJSONObject(0)
    val video = first?.string("kind") == "video" || first == null && post.string("videoPath").isNotBlank()
    val thumbnail = first?.string("thumbnailPath").orEmpty().ifEmpty { post.string("thumbnailPath") }
    val cover = RepostCover.select(video, thumbnail, first?.string("path").orEmpty().ifEmpty { post.string("imagePath") })
    val path = cover.path
    val hasCover = cover.hasMedia
    val card = col().apply {
        background = shape(if (hasCover) white else secondary, 16, true)
        clipToOutline = true
        if (interactive) {
            foreground = ripple(Color.TRANSPARENT, 16)
            isFocusable = true
            contentDescription = listOf("查看原帖", name, date, title, text, if (video) "视频" else if (hasCover) "图片" else "")
                .filter(String::isNotBlank).joinToString("，")
            setOnClickListener { go(Route("post", id)) }
        }
    }
    val byline = row().apply {
        pad(12, 9)
        minimumHeight = dp(48)
        addView(userAvatar(name, post.string(if (quoted) "originalAuthorAvatar" else "authorAvatar"), 32), LinearLayout.LayoutParams(avatarSide(32), avatarSide(32)).apply { marginEnd = dp(9) })
        flex(col().apply {
            add(label(name, 14, ink, true).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
            if (date.isNotBlank()) add(label(date, 12, muted), 3)
        })
        if (interactive && authorId.isNotEmpty()) {
            isFocusable = true
            contentDescription = "查看$name 的主页"
            setOnClickListener { go(Route("author", authorId, id)) }
        }
    }
    card.add(byline)
    if (title.isNotBlank()) {
        card.add(label(title, 17, ink, true).apply {
            if (interactive) this.text = linked(title)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), 0, dp(12), dp(5))
        })
    }
    if (text.isNotBlank()) {
        card.add(label("", if (hasCover) 15 else 16, ink, !hasCover).apply {
            val rendered = stickerText(formattedPost(text), compact = true)
            this.text = if (interactive && !text.endsWith("…")) linked(rendered) else rendered
            maxLines = if (hasCover) 3 else 5
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), 0, dp(12), dp(12))
        })
    }
    if (hasCover) {
        val media = object : FrameLayout(this) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val h = (MeasureSpec.getSize(widthMeasureSpec) * 9 / 16).coerceIn(dp(96), dp(260))
                super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
            }
        }.apply {
            setBackgroundColor(secondary)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        if (path.isNotEmpty()) {
            val image = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER_CROP }
            media.addView(image, FrameLayout.LayoutParams(-1, -1))
            photo(image, path, post.string("visibility"))
        }
        if (video) media.addView(label("▶", 17, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            background = shape(0xBA172435.toInt(), 22)
        }, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER))
        val count = attachments?.length() ?: 0
        if (count > 1) {
            media.addView(label(count.toString() + " 项", 12, Color.WHITE, true).apply {
                background = shape(0xBA172435.toInt(), 10)
                setPadding(dp(7), dp(3), dp(7), dp(3))
            }, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.END).apply {
                bottomMargin = dp(9); marginEnd = dp(9)
            })
        }
        card.add(media)
    }
    return card
}
