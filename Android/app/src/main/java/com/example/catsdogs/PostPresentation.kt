package com.example.catsdogs

import android.content.Context
import android.graphics.ImageDecoder
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*
import org.json.JSONObject
import kotlin.math.roundToInt

private val boldText = Regex("""\*\*(.+?)\*\*""")
internal fun formattedPost(source: String): CharSequence {
    val result = SpannableStringBuilder()
    source.split('\n').forEachIndexed { index, original ->
        if (index != 0) result.append('\n')
        val start = result.length
        val heading = Regex("""^#{1,3} +""").find(original)
        val quote = original.startsWith("> ")
        val list = original.startsWith("- ") || original.startsWith("* ")
        val line = when {
            heading != null -> original.substring(heading.range.last + 1)
            quote || list -> original.substring(2)
            else -> original
        }
        if (quote) result.append("│  ") else if (list) result.append("•  ")
        var position = 0
        for (match in boldText.findAll(line)) {
            result.append(line, position, match.range.first)
            val from = result.length
            result.append(match.groupValues[1])
            result.setSpan(StyleSpan(Typeface.BOLD), from, result.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            position = match.range.last + 1
        }
        result.append(line, position, line.length)
        if (heading != null && result.length > start) {
            result.setSpan(RelativeSizeSpan(1.18f), start, result.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            result.setSpan(StyleSpan(Typeface.BOLD), start, result.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }
    return result
}

private class TileGrid(context: Context): ViewGroup(context) {
    private val gap = context.dp(3)
    private fun boxes(w: Int, h: Int): List<android.graphics.Rect> {
        val x = (w - gap) / 2
        val y = (h - gap) / 2
        return when (childCount) {
            2 -> listOf(android.graphics.Rect(0,0,x,h), android.graphics.Rect(x+gap,0,w,h))
            3 -> listOf(android.graphics.Rect(0,0,x,h), android.graphics.Rect(x+gap,0,w,y), android.graphics.Rect(x+gap,y+gap,w,h))
            else -> listOf(android.graphics.Rect(0,0,x,y),android.graphics.Rect(x+gap,0,w,y),
                android.graphics.Rect(0,y+gap,x,h),android.graphics.Rect(x+gap,y+gap,w,h))
        }
    }
    override fun onMeasure(wSpec: Int, hSpec: Int) {
        val w = MeasureSpec.getSize(wSpec)
        val h = (w * (if (childCount == 2) .57 else .78)).roundToInt().coerceAtLeast(gap+2)
        val bounds = boxes(w, h)
        for (i in 0 until childCount) getChildAt(i).measure(MeasureSpec.makeMeasureSpec(bounds[i].width(),MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(bounds[i].height(),MeasureSpec.EXACTLY))
        setMeasuredDimension(w, h)
    }
    override fun onLayout(changed: Boolean,l: Int,t: Int,r: Int,b: Int) {
        boxes(r-l,b-t).take(childCount).forEachIndexed { i, rect -> getChildAt(i).layout(rect.left,rect.top,rect.right,rect.bottom) }
    }
}

internal fun MainActivity.thumbnail(target: ImageView, part: Attachment, scope: String) {
    val local = part.poster ?: part.local?.takeIf { part.kind == "image" }
    if (local != null) {
        task({
            val bytes = mediaFiles.open(local).use { it.readBytes() }
            decodePhoto(bytes, 1000)
        },{ target.setImageBitmap(it) },{ target.contentDescription="预览暂不可用" })
    } else {
        val remote = part.thumbnail.ifBlank { part.path.takeIf { part.kind == "image" }.orEmpty() }
        if (remote.isNotBlank()) photo(target,remote,scope)
    }
}

internal fun decodePhoto(bytes: ByteArray, maxSide: Int) =
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(java.nio.ByteBuffer.wrap(bytes))) { decoder, info, _ ->
        val ratio = minOf(1f, maxSide.toFloat() / maxOf(info.size.width, info.size.height))
        decoder.setTargetSize(maxOf(1, (info.size.width * ratio).roundToInt()), maxOf(1, (info.size.height * ratio).roundToInt()))
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }

internal class MediaTile(context: Context, private val aspect: Float? = null) : FrameLayout(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = aspect?.let { (MeasureSpec.getSize(widthMeasureSpec) / it).roundToInt() }
        super.onMeasure(widthMeasureSpec, if (h == null) heightMeasureSpec else MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
    }
}

internal fun MainActivity.mediaPanel(
    parts: List<Attachment>, layout: String, scope: String, detail: Boolean,
    source: PostMediaSource? = null,
    editor: ((FrameLayout, Int) -> Unit)? = null
): View {
    val cover = layout == "cover" || layout == "inlineThumb"
    val stacked = layout == "stack" || parts.size == 1 && !cover && editor == null
    val legacy = editor == null && layout == "grid" && parts.size in 2..4
    val style = ShortLayout.parse(layout, parts.size)
    val tiles = parts.mapIndexed { index, part ->
        val aspect = when {
            layout == "inlineThumb" -> 104f / 88
            cover -> 16f / 9f
            stacked || legacy -> null
            else -> 1f
        }
        val tile=MediaTile(this, aspect).apply { background=shape(secondary, if (legacy) 0 else 12); clipToOutline=true }
        val image = if(stacked) TimelinePhoto(this,if(detail) 460 else 310) else ImageView(this)
        image.scaleType = ImageView.ScaleType.CENTER_CROP
        tile.addView(image, FrameLayout.LayoutParams(-1,if(stacked)-2 else -1))
        thumbnail(image,part,scope)
        val video = part.kind == "video"
        tile.contentDescription = (if(video)"播放视频" else "查看图片") + "，第 " + (index+1) + " 项"
        tile.isFocusable=true
        if(video) {
            val play = label("▶",21,android.graphics.Color.WHITE,true).apply { gravity=Gravity.CENTER; background=shape(0xBA172435.toInt(),24) }
            tile.addView(play,FrameLayout.LayoutParams(dp(46),dp(46),Gravity.CENTER))
        }
        val disclosure = when {
            part.aiLabel != "ai_generated" -> ""
            part.local != null -> "AI 生成 · 需移除"
            else -> "文件声明含 AI 生成内容"
        }
        if(disclosure.isNotBlank()) {
            val badge = label(disclosure,11,android.graphics.Color.WHITE,true).apply { setPadding(dp(5),dp(3),dp(5),dp(3)); background=shape(0xCA172435.toInt(),8) }
            tile.addView(badge,FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.START).apply { leftMargin=dp(5);bottomMargin=dp(5) })
            tile.contentDescription = tile.contentDescription.toString()+"，"+disclosure
        }
        tile.setOnClickListener {
            if (video) playVideo(part.path, part.local, source?.asset(part))
            else showPostPhoto(image, part, source?.asset(part))
        }
        editor?.invoke(tile, index)
        tile
    }
    if (legacy) return TileGrid(this).apply {
        background = shape(secondary, 13)
        clipToOutline = true
        tiles.forEach { addView(it) }
    }
    if (stacked || cover) return col().apply {
        tiles.forEachIndexed { i, tile -> add(tile, if (i > 0) 8 else 0) }
    }
    if (style == ShortLayout.STRIP) {
        val strip = row()
        val side = dp(if (editor == null) 160 else 112)
        tiles.forEachIndexed { i, tile ->
            strip.addView(tile, LinearLayout.LayoutParams(side, side).apply { if (i > 0) marginStart = dp(6) })
        }
        return HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(strip)
            setOnScrollChangeListener { _,_,_,_,_ -> scheduleVisiblePhotos() }
        }
    }
    return col().apply {
        tiles.chunked(style.capacity).forEachIndexed { group, section ->
            val rows = col()
            section.chunked(style.columns).forEachIndexed { index, cells ->
                val line = row()
                repeat(style.columns) { col ->
                    line.flex(cells.getOrNull(col) ?: Space(this@mediaPanel), if (col == 0) 0 else 3)
                }
                rows.add(line, if (index == 0) 0 else 3)
            }
            add(rows, if (group == 0) 0 else 8)
        }
    }
}

internal fun MainActivity.renderPostBody(column: LinearLayout, post: JSONObject, detail: Boolean, preview: Boolean=false) {
    val id=post.string("id")
    val parts = if (preview) post.postMedia(mediaFiles::restore) else post.postMedia()
    val source = if (preview) null else post.mediaSource()
    val layout=post.string("layout")
    val scope=post.string("visibility")
    fun media() { if(parts.isNotEmpty()) column.add(mediaPanel(parts, layout, scope, detail, source),8) }
    fun text(source:String, part:String="") {
        if(source.isBlank()) return
        val copy=label("",if(detail)20 else 16).apply {
            if(detail) setTextIsSelectable(true) else { maxLines=7; ellipsize=android.text.TextUtils.TruncateAt.END }
            this.text=linked(stickerText(formattedPost(source)))
        }
        column.add(copy,if(detail)8 else 3)
        if(!preview) inlineLanguage.attach(column,copy,source,id, formatter={ copy.linked(copy.stickerText(formattedPost(it))) },part=part)
    }
    if (post.string("originalId").isNotBlank()) {
        text(post.string("commentary"), "commentary")
        column.add(repostCard(post, interactive = !preview), 8)
        return
    }
    if (post.string("kind") == "long") {
        val headline = post.string("articleTitle")
        val lead = post.string("articleLead")
        val body = post.string("text")
        // Keep legacy long posts readable without inventing a title or hiding their media.
        val hasCover = parts.firstOrNull()?.kind == "image" && (!preview || post.optBoolean("previewCover", true))
        val inline = parts.drop(if (hasCover) 1 else 0)
        if (hasCover) {
            val cover = mediaPanel(parts.take(1), "cover", scope, detail, source)
            if (!detail && !preview) {
                ((cover as LinearLayout).getChildAt(0)).setOnClickListener { go(Route("post", id)) }
            }
            column.add(cover, 10)
        }
        val heading = headline.ifBlank { if (!detail) body.lineSequence().firstOrNull { it.isNotBlank() }?.let { StickerCodes.excerpt(it, 60) }.orEmpty() else "" }
        if (heading.isNotEmpty()) column.add(label("", if (detail) 25 else 20, ink, true).apply {
            this.text = linked(stickerText(heading))
            if (!detail) { maxLines = 2; ellipsize = android.text.TextUtils.TruncateAt.END }
        }, 12)
        val excerpt = lead.ifBlank { if (!detail) body.substringAfter('\n', "") else "" }
        if (excerpt.isNotEmpty()) {
            val intro = label("", 16, muted).apply {
                this.text = linked(stickerText(excerpt))
                setLineSpacing(dp(4).toFloat(), 1f)
                if (!detail) { maxLines = 3; ellipsize = android.text.TextUtils.TruncateAt.END }
            }
            column.add(intro, 7)
            if (!preview) inlineLanguage.attach(column, intro, excerpt, id, formatter = { intro.linked(intro.stickerText(it)) }, part = "lead")
        }
        if (detail) {
            val positions = post.optJSONArray("mediaParagraphs")
            val anchors = inline.indices.map { i -> positions?.optInt(i, -1)?.takeIf { it >= 0 } }
            articleBlocks(body, anchors).forEachIndexed { index, block ->
                if (block.mediaIndex >= 0) column.add(mediaPanel(listOf(inline[block.mediaIndex]), "stack", scope, true, source), 12)
                else text(block.prose, "body$index")
            }
        } else if (!hasCover && headline.isBlank() && inline.isNotEmpty()) {
            column.add(mediaPanel(inline.take(1), "stack", scope, false, source), 8)
        }
        return
    }
    if (post.string("placement")=="before") media()
    text(post.string("text"))
    if (post.string("placement")!="before") media()
}
