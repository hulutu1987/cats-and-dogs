package com.example.catsdogs

import android.app.AlertDialog
import android.content.ClipData
import android.graphics.Color
import android.text.InputFilter
import android.view.DragEvent
import android.view.Gravity
import android.view.View
import android.widget.*

internal fun MainActivity.refreshComposer() {
    val y = scroll.scrollY
    val stripX = body.findViewWithTag<HorizontalScrollView>("editor-strip")?.scrollX
    reload()
    val current = scroll
    current.post {
        if (current === scroll) {
            current.scrollTo(0, y)
            stripX?.let { body.findViewWithTag<HorizontalScrollView>("editor-strip")?.scrollTo(it, 0) }
        }
    }
}

private fun MainActivity.removeMedia(doc: StudioDraft, index: Int) {
    if (shelf.active !== doc || importBusy || doc.awaitingReceipt || index !in doc.media.indices) return
    val old = doc.media.removeAt(index)
    if (index == 0) doc.coverSelected = false
    shelf.save(doc, replacing = old)
    refreshComposer()
}

// Limit Unicode code points rather than cutting a surrogate pair on paste.
internal fun limitedInsertion(input: String, room: Int): String = when {
    room <= 0 -> ""
    input.codePointCount(0, input.length) <= room -> input
    else -> input.substring(0, input.offsetByCodePoints(0, room))
}

internal fun MainActivity.articleHeader(doc: StudioDraft) {
    val cover = doc.cover
    val heading = row()
    heading.flex(label("封面", 15, ink, true))
    if (cover != null) {
        heading.addView(link("更换") { picker(false, 1, cover = true) }.apply { isEnabled = !importBusy })
        heading.addView(destructiveLink("移除") { removeMedia(doc, 0) }.apply { isEnabled = !importBusy })
    }
    body.add(heading, 8)
    if (cover != null) {
        body.add(mediaPanel(listOf(cover), "cover", doc.visibility, false) { tile, _ ->
            tile.contentDescription = "编辑长文封面"
            tile.setOnClickListener { editPhoto(doc, 0) }
        })
    } else {
        body.add(MediaTile(this, 16f / 9f).apply {
            background = ripple(secondary, 16)
            val choose = col().apply {
                gravity = Gravity.CENTER
                addView(icon(R.drawable.ui_photo, green), LinearLayout.LayoutParams(dp(30),dp(30)))
                add(label("选择封面  ·  16:9", 15, green, true).apply { gravity = Gravity.CENTER }, 8)
            }
            addView(choose, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
            isFocusable = true
            contentDescription = "选择长文封面"
            setOnClickListener {
                if (doc.media.size == MAX_POST_MEDIA) toast("请从正文配图中选一张设为封面，或先移除一项。")
                else picker(false, 1, cover = true)
            }
            isEnabled = !importBusy
        }, 8)
    }

    fun entry(name: String, caption: String, initial: String, limit: Int, multi: Boolean, change: (String) -> Unit) {
        val count = label("", 12, muted)
        fun show(value: String) { count.text = value.codePointCount(0, value.length).toString() + " / " + limit }
        show(initial)
        body.add(row().apply {
            flex(label(name, 15, ink, true))
            addView(count)
        }, 15)
        val input = field(caption, initial, multiline = multi).apply {
            isSaveEnabled = false
            if (!multi) textSize = 19f
            filters = arrayOf(InputFilter { source, start, end, dest, left, right ->
                val room = limit - Character.codePointCount(dest, 0, left) - Character.codePointCount(dest, right, dest.length)
                val original = source.subSequence(start, end).toString()
                val value = if (multi) original else original.replace('\n', ' ').replace('\r', ' ')
                limitedInsertion(value, room).takeUnless { it == original }
            })
            observe { value -> change(value); show(value); shelf.save(doc) }
        }
        body.add(input, 6)
        body.add(linkEditor(input))
    }
    entry("标题", "填写长文标题", doc.articleTitle, TITLE_LIMIT, false) { doc.articleTitle = it }
    entry("前文", "在首页随封面和标题展示", doc.articleLead, LEAD_LIMIT, true) { doc.articleLead = it }
    body.add(label("正文", 15, ink, true), 16)
}

private data class MediaDrag(val draft: StudioDraft, val from: Int, val item: Attachment)

private fun MainActivity.bindDrag(tile: FrameLayout, doc: StudioDraft, index: Int) {
    if (doc.media.size - doc.bodyStart < 2) return
    tile.setOnLongClickListener {
        if (importBusy || doc.awaitingReceipt || shelf.active !== doc) return@setOnLongClickListener false
        val drag = MediaDrag(doc, index, doc.media[index])
        val started = tile.startDragAndDrop(ClipData.newPlainText("attachment", ""), View.DragShadowBuilder(tile), drag, 0)
        if (started) tile.alpha = .48f
        started
    }
    tile.setOnDragListener { _, event ->
        val drag = event.localState as? MediaDrag ?: return@setOnDragListener false
        if (drag.draft !== doc) return@setOnDragListener false
        when (event.action) {
            DragEvent.ACTION_DRAG_ENTERED -> if (drag.from != index) {
                tile.foreground = shape(Color.TRANSPARENT, 12).apply { setStroke(dp(3), green) }
            }
            DragEvent.ACTION_DRAG_LOCATION -> {
                val x = event.x
                val screen = IntArray(2)
                tile.getLocationOnScreen(screen)
                val top = IntArray(2)
                scroll.getLocationOnScreen(top)
                val y = screen[1] + event.y - top[1]
                if (y < dp(50)) scroll.scrollBy(0, -dp(8))
                if (y > scroll.height - dp(50)) scroll.scrollBy(0, dp(8))
                val strip = tile.parent.parent as? HorizontalScrollView
                if (strip != null) {
                    strip.getLocationOnScreen(top)
                    val local = screen[0] + x - top[0]
                    if (local < dp(50)) strip.scrollBy(-dp(8), 0)
                    if (local > strip.width - dp(50)) strip.scrollBy(dp(8), 0)
                }
            }
            DragEvent.ACTION_DRAG_EXITED, DragEvent.ACTION_DRAG_ENDED -> {
                tile.foreground = null
                if (event.action == DragEvent.ACTION_DRAG_ENDED) tile.alpha = 1f
            }
            DragEvent.ACTION_DROP -> {
                if (shelf.active !== doc || doc.awaitingReceipt || importBusy || doc.media.getOrNull(drag.from) !== drag.item ||
                    !doc.moveMedia(drag.from, index)) return@setOnDragListener false
                shelf.save(doc)
                tile.post { if (tile.isAttachedToWindow) refreshComposer() }
            }
        }
        true
    }
}

private fun MainActivity.itemMenu(doc: StudioDraft, index: Int, source: View, text: EditText) {
    if (shelf.active !== doc || importBusy || doc.awaitingReceipt) return
    val item = doc.media[index]
    val menu = PopupMenu(this, source)
    fun action(title: String, perform: () -> Unit) {
        menu.menu.add(title).setOnMenuItemClickListener {
            if (shelf.active === doc && !importBusy && !doc.awaitingReceipt && doc.media.getOrNull(index) === item) perform()
            true
        }
    }
    fun changed() { shelf.save(doc); refreshComposer() }
    if (item.kind == "image") {
        action("编辑图片") { editPhoto(doc, index) }
        if (doc.article && !item.needsRemoval) action("设为封面") { doc.setCover(index); doc.sortArticleMedia(); changed() }
    }
    if (doc.article) {
        fun position(value: Int?) {
            doc.media[index] = item.copy(paragraph = value)
            doc.sortArticleMedia()
            changed()
        }
        action("移到光标所在段落后") { position(paragraphAt(doc.text, text.selectionStart)) }
        action("选择插入段落") { chooseParagraph(doc, index) }
    }
    if (index > doc.bodyStart) action("前移") { doc.moveMedia(index, index - 1); changed() }
    if (index < doc.media.lastIndex) action("后移") { doc.moveMedia(index, index + 1); changed() }
    action("移除") { removeMedia(doc, index) }
    menu.show()
}

private fun MainActivity.chooseParagraph(doc: StudioDraft, index: Int) {
    if (shelf.active !== doc || importBusy || doc.awaitingReceipt) return
    val item = doc.media[index]
    val lines = doc.text.split('\n')
    val options = arrayOf("正文开头", "正文末尾") + lines.mapIndexed { n, line ->
        "第 " + (n + 1) + " 段后  " + StickerCodes.excerpt(line, 16)
    }
    val current = when (val pos = item.paragraph) {
        null -> 1
        0 -> 0
        else -> minOf(pos, lines.size) + 1
    }
    dialog(AlertDialog.Builder(this).setTitle("插入位置").setSingleChoiceItems(options, current) { d, n ->
        d.dismiss()
        if (shelf.active === doc && !doc.awaitingReceipt && !importBusy && doc.media.getOrNull(index) === item) {
            val value = when (n) { 0 -> 0; 1 -> null; else -> n - 1 }
            doc.media[index] = item.copy(paragraph = value)
            doc.sortArticleMedia()
            shelf.save(doc)
            refreshComposer()
        }
    }.setNegativeButton("取消", null).create())
}

private fun MainActivity.attachmentMenu(doc: StudioDraft, index: Int, text: EditText): ImageButton =
    iconButton("第 " + (index + 1 - doc.bodyStart) + " 项的排列与移除", R.drawable.ui_more, muted) {}.apply {
        setOnClickListener { itemMenu(doc, index, this, text) }
        isEnabled = !importBusy
    }

private fun MainActivity.bindTile(doc: StudioDraft, index: Int, tile: FrameLayout) {
    if (doc.media[index].kind == "image") {
        tile.setOnClickListener { editPhoto(doc, index) }
        tile.contentDescription = "编辑图片 " + (index + 1 - doc.bodyStart)
    }
    if (!importBusy) bindDrag(tile, doc, index)
}

private fun MainActivity.articleMediaRows(doc: StudioDraft, text: EditText) {
    body.add(label("正文插图与视频  " + (doc.media.size - doc.bodyStart) + " / 8", 15, ink, true), 12)
    for (index in doc.bodyStart until doc.media.size) {
        val part = doc.media[index]
        val item = row()
        val thumb = mediaPanel(listOf(part), "inlineThumb", doc.visibility, false) { tile, _ ->
            bindTile(doc, index, tile)
        }
        item.addView(thumb, LinearLayout.LayoutParams(dp(104), dp(88)).apply { marginEnd = dp(14) })
        val position = when (val n = part.paragraph) {
            null -> "正文末尾"
            0 -> "正文开头"
            else -> "第 " + minOf(n, paragraphCount(doc.text)) + " 段后"
        }
        item.flex(col().apply {
            add(label(if (part.kind == "image") "图片" else "视频", 15, ink, true))
            add(link(position + " ▾") { chooseParagraph(doc, index) }.apply {
                contentDescription = "选择插入位置，当前" + position
                setPadding(0, 0, 0, 0)
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                isEnabled = !importBusy
            })
        })
        item.addView(attachmentMenu(doc, index, text))
        body.add(item, 12)
    }
}

private fun MainActivity.layoutSelector(doc: StudioDraft) {
    val selected = ShortLayout.parse(doc.layout, doc.media.size)
    val styles = row()
    for (style in ShortLayout.entries) {
        val chosen = selected == style && doc.layout != "stack"
        val tint = if (chosen) green else muted
        val box = col().apply {
            pad(0, 8)
            background = ripple(if (chosen) mint else secondary, 12)
            isSelected = chosen
            isFocusable = true
            gravity = Gravity.CENTER
            val symbol = object : View(this@layoutSelector) {
                private val ink = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = tint }
                override fun onDraw(canvas: android.graphics.Canvas) {
                    val strip = style == ShortLayout.STRIP
                    val columns = if (strip) 3 else style.columns
                    val rows = if (strip) 1 else style.capacity / columns
                    val gap = dp(1).toFloat()
                    val w = (width + gap) / columns
                    val h = (height + gap) / rows
                    for (c in 0 until columns) for (r in 0 until rows) {
                        canvas.drawRoundRect(w*c, h*r, w*(c+1)-gap, h*(r+1)-gap, gap, gap, ink)
                    }
                }
            }
            addView(symbol, LinearLayout.LayoutParams(dp(23), dp(16)))
            add(label(style.label, 13, tint, true).apply { gravity = Gravity.CENTER }, 4)
            contentDescription = if (style == ShortLayout.STRIP) "横向排放" else style.label + "网格"
            setOnClickListener { doc.layout = style.key; shelf.save(doc); refreshComposer() }
            isEnabled = !importBusy
        }
        styles.flex(box, if (style == ShortLayout.FOUR) 0 else 6)
    }
    body.add(styles, 10)
}

private fun MainActivity.shortMediaGrid(doc: StudioDraft, text: EditText) {
    body.add(row().apply {
        flex(label("图片与视频  " + doc.media.size + " / 9", 15, ink, true))
        addView(link(if (doc.placement == "after") "正文下方 ▾" else "正文上方 ▾") {
            doc.placement = if (doc.placement == "after") "before" else "after"
            shelf.save(doc)
            refreshComposer()
        })
    })
    layoutSelector(doc)
    val panel = mediaPanel(doc.media, doc.layout, doc.visibility, false) { tile, i ->
        bindTile(doc, i, tile)
        val overlay = 0xB8252533.toInt()
        tile.addView(label((i + 1).toString(), 12, Color.WHITE, true).apply {
            background = shape(overlay, 11)
            gravity = Gravity.CENTER
        }, FrameLayout.LayoutParams(dp(22), dp(22), Gravity.START or Gravity.TOP).apply {
            marginStart = dp(6); topMargin = dp(6)
        })
        val more = attachmentMenu(doc, i, text)
        more.imageTintList = android.content.res.ColorStateList.valueOf(Color.WHITE)
        more.background = android.graphics.drawable.InsetDrawable(ripple(overlay, 14), dp(8))
        tile.addView(more, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.END or Gravity.TOP))
    }
    if (panel is HorizontalScrollView) panel.tag = "editor-strip"
    body.add(panel, 10)
}

internal fun MainActivity.mediaEditor(doc: StudioDraft, text: EditText) {
    val count = doc.media.size - doc.bodyStart
    if (count > 0) {
        if (doc.article) articleMediaRows(doc, text) else shortMediaGrid(doc, text)
        if (count > 1) body.add(label("长按拖动调整顺序", 12, muted), 8)
    }
    if (importBusy) body.add(label("正在保存所选媒体…", 14, muted), 8)
    else if (doc.freeSlots > 0) {
        fun markInsertion() {
            insertionParagraph = if (doc.article && text.selectionStart in 0 until text.length()) paragraphAt(doc.text, text.selectionStart) else null
        }
        val controls = row()
        controls.flex(link(if (doc.article) "插入图片" else "添加图片") { markInsertion(); picker(false, doc.freeSlots) })
        controls.flex(link(if (doc.article) "插入视频" else "添加视频") { markInsertion(); picker(true, doc.freeSlots) })
        controls.addView(iconButton("拍照", R.drawable.ui_camera, green) { markInsertion(); capturePhoto() })
        body.add(controls, 8)
    }
    doc.requiredChange()?.let { body.add(label(it,14,getColor(R.color.danger),true),6) }
}
