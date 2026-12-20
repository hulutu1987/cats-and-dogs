package com.example.catsdogs

import android.app.AlertDialog
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.view.Gravity
import android.view.View
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException

internal fun MainActivity.openComposer(fresh: Boolean=false) {
    val doc = if(fresh) StudioDraft() else shelf.saved().firstOrNull { it.postId.isEmpty() } ?: StudioDraft()
    shelf.active=doc
    go(Route("compose",doc.id))
}

internal fun MainActivity.editPublishedPost(post: JSONObject) {
    if (!post.canEditPost()) { toast("原帖含 AI 生成图片或视频，无法修改转发附言。"); return }
    val id=post.string("id")
    val existing=shelf.saved().firstOrNull { it.postId==id }
    if (existing!=null) { shelf.active=existing; go(Route("compose",existing.id)); return }
    task({ api.request("/posts/"+enc(id)) },{ live ->
        if(live.string("authorId")!=me.string("id")) { toast("只有作者可以编辑这条贴文"); return@task }
        if (!live.canEditPost()) { toast("原帖含 AI 生成图片或视频，无法修改转发附言。"); return@task }
        val repost=live.string("originalId").isNotBlank()
        val doc=StudioDraft(postId=id,version=live.optInt("version",1),repost=repost,
            text=live.string(if(repost)"commentary" else "text"),visibility=live.string("visibility"),
            kind=if(repost)"standard" else live.string("kind").ifBlank { "standard" },
            layout=live.string("layout").ifBlank { "grid" },placement=live.string("placement").ifBlank { "after" },
            media=if(repost)mutableListOf() else live.attachments(),
            articleTitle=live.string("articleTitle"), articleLead=live.string("articleLead"),
            deviceModel=originLabel(live.string("deviceModel")),city=PostCity.saved(live.string("locationCity"), false),
            publishedAt=live.optLong("createdAt").takeIf { it > 0 })
        if (doc.article) {
            doc.coverSelected = doc.media.firstOrNull()?.kind == "image"
            val anchors = live.optJSONArray("mediaParagraphs")
            for (i in doc.bodyStart until doc.media.size) {
                val anchor = anchors?.optInt(i - doc.bodyStart, -1)?.takeIf { it >= 0 }
                doc.media[i] = doc.media[i].copy(paragraph = anchor)
            }
            doc.sortArticleMedia()
        }
        shelf.active=doc; shelf.save(doc,false); go(Route("compose",doc.id))
    })
}

internal fun MainActivity.studioPage(offset: Int = 0) {
    frame("贴文编辑",right="新建" to { openComposer(true) })
    body.add(label("发布次数",20,ink,true),8)
    mountPostingLimits()
    body.add(label("草稿",20,ink,true),22)
    val drafts=shelf.saved()
    if(drafts.isEmpty()) body.add(label("尚无草稿",15,muted),8)
    drafts.forEach { draft ->
        val item=row()
        val summary=col().apply {
            pad(0,9)
            add(label((draft.articleTitle.takeIf { draft.article && it.isNotBlank() } ?: draft.text).lineSequence().firstOrNull { it.isNotBlank() }?.let { StickerCodes.excerpt(it,60) } ?: "媒体草稿",16,ink,true).apply { text=stickerText(text, compact=true) })
            add(label((if(draft.postId.isNotEmpty()) "修改已发贴文" else if(draft.kind=="long")"长篇" else "短动态")+
                (if(draft.awaitingReceipt)" · 待核对发布" else "")+
                " · "+java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.SHORT,java.text.DateFormat.SHORT).format(java.util.Date(draft.changed)),12,muted),4)
            setOnClickListener { shelf.active=draft; go(Route("compose",draft.id)) }; isFocusable=true
        }
        item.flex(summary)
        item.addView(destructiveLink("删除"){ confirm("删除草稿？","将清除此份草稿及本地附件。已发布的贴文仍可从下方打开。","删除"){ shelf.discard(draft); reload() } })
        body.add(item); body.divider()
    }
    body.add(label("已发布",20,ink,true),22)
    val published=col(); body.add(published,6)
    fun load(cursor:String) {
        val path="/posts?mine=1"+(if(cursor.isEmpty())"" else "&cursor="+enc(cursor))
        task({ api.request(path) },{ page ->
            val version = page.getLong("revision")
            if (cursor.isEmpty()) { acceptRevision(version); published.removeAllViews() }
            else if (version != screenRevision) { reload(); return@task }
            if(page.rows().isEmpty() && cursor.isEmpty()) published.add(label("尚无已发布贴文",15,muted))
            page.rows().forEach { p ->
                val block=row()
                val copy=col().apply {
                    val repost = p.string("originalId").isNotEmpty()
                    val caption = (if (repost) p.string("commentary") else p.string("articleTitle").ifBlank { p.string("text") }).lineSequence().firstOrNull { it.isNotBlank() }
                    if (!repost || caption != null)
                        add(label(caption?.let { StickerCodes.excerpt(it,64) } ?: "媒体贴文",16,ink,true).apply { text=stickerText(text, compact=true) },6)
                    val kind=if(p.string("originalId").isNotBlank()) "转发" else if(p.string("kind")=="long") "长篇" else "短动态"
                    add(label(kind+(if(p.string("moderationStatus")=="pending")" · 待审核" else ""),12,muted),4)
                    p.postOriginLine().takeIf(String::isNotEmpty)?.let { add(label(it,12,muted),3) }
                }
                block.flex(copy)
                if (p.canEditPost()) block.addView(link(if (p.hasProhibitedMedia()) "更换附件" else "编辑") { editPublishedPost(p) })
                else block.addView(link("查看原帖") { go(Route("post",p.string("originalId"))) })
                published.add(block,4)
                if (p.string("originalId").isNotEmpty()) published.add(repostCard(p, interactive = true), 8)
                published.divider()
            }
            if (offset > 0 && cursor.isEmpty()) scroll.apply { post { scrollTo(0, offset) } }
            if(page.string("nextCursor").isNotBlank()) {
                lateinit var more:Button
                more=button("更多已发贴文"){published.removeView(more);load(page.string("nextCursor"))}
                published.add(more,8)
            }
        },{ error -> published.add(label(message(error),14,muted)); published.add(link("重新加载"){reload()}) })
    }
    load("")
}

internal fun MainActivity.picker(video:Boolean, remaining:Int, cover: Boolean = false) {
    if (remaining <= 0 || importBusy) return
    val request = if (cover) 85 else if (video) 83 else 81
    val picker=if(Build.VERSION.SDK_INT>=33) Intent(MediaStore.ACTION_PICK_IMAGES) else Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
    picker.type=if(video)"video/*" else "image/*"
    if(remaining>1) {
        if(Build.VERSION.SDK_INT>=33) picker.putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX,remaining)
        else picker.putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
    }
    runCatching { startActivityForResult(picker,request) }.onFailure {
        runCatching { startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).setType(picker.type).putExtra(Intent.EXTRA_ALLOW_MULTIPLE,remaining>1),request) }
            .onFailure { toast("设备没有可用的媒体选择器") }
    }
}

internal data class StudioSelection(val uris:List<Uri>,val videos:Boolean,val camera:Uri?,val cover:Boolean=false)
private fun MediaFiles.savePoster(bitmap: Bitmap?): MediaDraft? {
    if(bitmap==null) return null
    val jpg=ByteArrayOutputStream().use { out -> bitmap.compress(Bitmap.CompressFormat.JPEG,82,out); out.toByteArray() }
    return jpg.inputStream().use { save(it,4L*1024*1024,0) }
}

internal fun MainActivity.importSelectedMedia() {
    val selection=acceptedMedia ?: return
    val doc=shelf.active ?: return
    acceptedMedia=null
    if(doc.repost || doc.awaitingReceipt || selection.uris.isEmpty()) return
    val replacing = doc.cover.takeIf { selection.cover }
    if ((selection.cover && (!doc.article || selection.uris.size != 1 || doc.media.size >= MAX_POST_MEDIA && replacing == null)) ||
        (!selection.cover && selection.uris.size > doc.freeSlots)) {
        selection.camera?.let { CaptureProvider.forget(this, it) }
        toast(if (doc.article) "长文最多 9 项，含一张封面" else "每篇最多 9 项图片或视频")
        return
    }
    val paragraph = insertionParagraph.takeIf { doc.article && !selection.cover }
    insertionParagraph = null
    importBusy=true
    val owner=api.token
    val files=mediaFiles
    val used=doc.media.sumOf { it.local?.size ?: 0L } - (replacing?.local?.size ?: 0L)
    Thread {
        val added=mutableListOf<Attachment>()
        val result=runCatching {
            for(uri in selection.uris) {
                if(selection.videos) {
                    val file=importVideo(uri,files)
                    added.add(Attachment("video",local=file))
                    val poster=runCatching {
                        val decoder=MediaMetadataRetriever()
                        try {
                            decoder.setDataSource(this,uri)
                            val frame=decoder.getScaledFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST_SYNC,520,350)
                            try { files.savePoster(frame) } finally { frame?.recycle() }
                        } finally { decoder.release() }
                    }.getOrNull()
                    added[added.lastIndex]=added.last().copy(poster=poster)
                } else {
                    val image=prepareImage(this,uri)
                    val file=image.bytes.inputStream().use { files.save(it,4L*1024*1024,0) }
                    added.add(Attachment("image",local=file,converted=image.converted,checkedBeforeConversion=image.converted))
                }
                if(used+added.sumOf { it.local?.size ?: 0L }>VIDEO_LIMIT) throw IOException("单篇附件合计最多 24 MiB")
            }
        }
        selection.camera?.let { CaptureProvider.forget(this,it) }
        runOnUiThread {
            importBusy=false
            if(result.isFailure || api.token!=owner || isDestroyed || isFinishing || shelf.active !== doc || doc.awaitingReceipt || (selection.cover && (!doc.article || doc.cover !== replacing)) || (!selection.cover && added.size > doc.freeSlots)) {
                added.forEach { files.remove(it.local); files.remove(it.poster) }
                if(!isDestroyed && api.token==owner) result.exceptionOrNull()?.let {
                    val hint = if (selection.uris.size > 1 && it is ImageProvenance.GenerationDeclared)
                        "第 " + (added.size + 1) + " 项不符合要求，本批未导入。" else ""
                    toast(hint + message(it))
                }
            } else {
                if (!doc.article && doc.layout == "grid") doc.layout = ShortLayout.FOUR.key
                if (selection.cover) {
                    if (replacing != null) doc.media.removeAt(0)
                    doc.media.add(0, added.single())
                    doc.coverSelected = true
                } else {
                    doc.media.addAll(added.map { it.copy(paragraph = paragraph) })
                    doc.sortArticleMedia()
                }
                shelf.save(doc, replacing = replacing)
            }
            if(!isDestroyed && api.token==owner && route.page=="compose" && route.id==doc.id) refreshComposer()
        }
    }.start()
    if(route.page=="compose") refreshComposer()
}

internal fun MainActivity.composePage() {
    val doc=if(route.id.isBlank()) shelf.saved().firstOrNull() ?: StudioDraft() else shelf.open(route.id)
        ?: StudioDraft(id=route.id)
    shelf.active=doc
    if(route.id.isBlank()) route=Route("compose",doc.id)
    frame(if(doc.postId.isBlank())"新建贴文" else "编辑贴文",right="预览" to {
        if(importBusy) toast("媒体正在处理中")
        else if(doc.hasContent) go(Route("preview",doc.id)) else toast("先输入文字或添加媒体")
    })
    if(acceptedMedia!=null) { importSelectedMedia(); if(importBusy)return }
    val locked=doc.awaitingReceipt || submittingDraft==doc.id
    if(locked) {
        // An old pending conversion lost its source before these checks existed.
        // Never send it as a fresh upload while resolving an ambiguous response.
        val change = doc.requiredChange()
        if (change != null && submittingDraft != doc.id) {
            body.add(label(change, 16, getColor(R.color.danger)),12)
            body.add(label("上次提交结果未知，无法自动重试。请先返回编辑页检查已发布贴文，避免重复发布。",15),10)
            body.add(button("已核对，继续编辑") {
                doc.awaitingReceipt = false
                shelf.save(doc)
                reload()
            },12)
            return
        }
        body.add(label("这份草稿有一次提交待核对。",16),12)
        if (doc.postId.isEmpty()) {
            val city = doc.locationCity.ifEmpty { "不显示城市" }
            body.add(label("核对时将沿用上次的位置选择 · " + city,14,muted),6)
        }
        body.add(button("核对上次提交",true){ deliverDraft(doc) }.apply { isEnabled=submittingDraft!=doc.id })
        return
    }
    val heading=row()
    if(!doc.repost) {
        heading.flex(label("贴文类型",15,muted))
        if (doc.postId.isNotEmpty()) heading.addView(label(if (doc.kind=="long") "长篇" else "短动态",15,muted,true))
        else heading.addView(link(if(doc.kind=="long")"长篇 ▾" else "短动态 ▾"){
            dialog(AlertDialog.Builder(this).setTitle("贴文类型").setSingleChoiceItems(arrayOf("短动态","长篇"),if(doc.kind=="long")1 else 0){ d,i ->
                doc.kind=if(i==1)"long" else "standard"
                if (doc.article && doc.cover == null && doc.media.size == MAX_POST_MEDIA) {
                    val firstImage = doc.media.indexOfFirst { it.kind == "image" && !it.needsRemoval }
                    if (firstImage >= 0) doc.setCover(firstImage)
                }
                doc.sortArticleMedia()
                shelf.save(doc);d.dismiss();reload()
            }.setNegativeButton("取消",null).create())
        }.apply { isEnabled = !importBusy })
    } else heading.add(label("转发附言",16,ink,true))
    body.add(heading)
    if (doc.article) articleHeader(doc)
    val text=field(if(doc.repost)"写下转发附言…" else if (doc.article) "写下正文…" else "分享你的所见所想…",doc.text,multiline=true,limit=40000).apply {
        enableStickers(); setSelection(length())
        background=null; minLines=5; textSize=19f; setPadding(0,dp(6),0,dp(6)); isSaveEnabled=false
    }
    val count=label("",12,muted).apply { gravity=Gravity.END }
    fun countText(value:String) {
        val maximum=doc.characterLimit
        val length=value.codePointCount(0,value.length)
        count.text = getString(R.string.studio_character_count, length, maximum)
        count.setTextColor(if(length>maximum)getColor(R.color.danger) else muted)
    }
    var undoWriting: View? = null
    text.observe { value ->
        if (doc.text != value) {
            doc.editText(value); undoWriting?.visibility = View.GONE
            shelf.save(doc)
        }
        countText(value)
    }
    countText(doc.text)
    val formats=row().apply { background=shape(secondary,26); pad(3) }
    for((name,mark) in listOf("标题" to "## ","粗体" to "**","引用" to "> ","列表" to "- ")) {
        formats.flex(link(name){
            val start=text.selectionStart.coerceAtLeast(0); val end=text.selectionEnd.coerceAtLeast(0)
            val first=minOf(start,end); val last=maxOf(start,end)
            val selected=text.text.substring(first,last)
            if(mark=="**") {
                val value=selected.ifEmpty { "粗体文字" }
                text.text.replace(first,last,"**"+value+"**");text.setSelection(first+2,first+2+value.length)
            } else {
                val at=text.text.substring(0,first).lastIndexOf('\n')+1
                val prefix=text.text.substring(at,first)
                val value=prefix+selected
                val formatted=value.split('\n').joinToString("\n") { mark+it }
                text.text.replace(at,last,formatted); text.setSelection(at+formatted.length)
            }
            text.requestFocus()
        })
    }
    formats.addView(stickerButton(text,doc.characterLimit))
    body.add(formats); body.add(text,2); body.add(count)
    body.add(linkEditor(text))
    val writing = row()
    if (aiAllowed("aiWriting")) writing.flex(link("AI 写作辅助") { writingOptions(doc, text) })
    translationControls(writing, doc, text)
    if (writing.childCount > 0) body.add(writing)
    // Keep local undo available even if translation or writing assistance is disabled later.
    undoWriting = if (doc.beforeTranslation != null) {
        row().apply {
            addView(translationAttribution(), LinearLayout.LayoutParams(0, dp(16), 1f))
            addView(link("恢复原文") { doc.undoTranslation(); shelf.save(doc); reload() })
        }
    } else if (doc.beforeAI != null) {
        link("撤销 AI 修改") { doc.undoWriting(); shelf.save(doc); reload() }
    } else null
    undoWriting?.let { body.add(it) }
    body.divider()
    if (!doc.repost) mediaEditor(doc, text)
    val visibilitySwitch=Switch(this).apply {
        this.text="仅自己可见"; setTextColor(ink);minHeight=dp(48);isChecked=doc.visibility=="private"
        setOnCheckedChangeListener { _,on -> doc.visibility=if(on)"private" else "public";shelf.save(doc) }
    }
    if (doc.deviceModel.isNotEmpty()) body.add(label("发布设备 · " + doc.deviceModel, 13, muted), 8)
    if (doc.postId.isEmpty()) {
        body.add(cities.controls(doc.city, editable = { !doc.awaitingReceipt && submittingDraft == null }) {
            doc.city = it
            shelf.save(doc)
        }, 6)
    } else if (doc.locationCity.isNotEmpty()) body.add(label("发布位置 · " + doc.locationCity, 13, muted), 4)
    body.add(visibilitySwitch,5)
    body.add(button(if(doc.postId.isBlank())"确认发布" else "保存修改",true){ confirmPublication(doc) }.apply { isEnabled=!importBusy && doc.requiredChange()==null },12)
    body.add(link("查看草稿"){selectPrimaryTab("studio")},3)
}

internal fun MainActivity.previewPost() {
    val doc=shelf.open(route.id) ?: return selectPrimaryTab("studio")
    frame("发布预览",right="继续编辑" to { navigateBack() })
    fun render(base:JSONObject, detail:Boolean=false) {
        body.removeAllViews()
        val mode=row().apply { background=shape(secondary,26); pad(3) }
        mode.flex(link("时间线"){render(base,false)}.apply { isSelected=!detail; isEnabled=detail })
        mode.flex(link("详情"){render(base,true)}.apply { isSelected=detail; isEnabled=!detail })
        body.add(mode);body.divider()
        base.put("authorId",me.string("id"));base.put("authorName",me.string("name"));base.put("authorAvatar",me.string("avatar"))
        if (!base.has("createdAt")) base.put("createdAt", doc.publishedAt ?: if (doc.postId.isEmpty()) System.currentTimeMillis()/1000 else null)
        if(doc.repost) base.put("commentary",doc.text) else {
            base.put("text", doc.text.trim())
            doc.writePresentation(base)
            if (doc.article) base.put("previewCover", doc.cover != null)
            base.put("attachments",JSONArray(doc.media.map { it.json() }))
        }
        base.putPostOrigin(doc.deviceModel, doc.locationCity)
        base.put("visibility",doc.visibility)
        body.add(postCard(base,detail,true),8);body.divider()
        (doc.requiredChange() ?: doc.articleError())?.let { body.add(label(it,14,getColor(R.color.danger),true),6) }
        body.add(button(if(doc.awaitingReceipt)"核对上次提交" else if(doc.postId.isBlank())"确认发布" else "保存修改",true){
            if(doc.awaitingReceipt) deliverDraft(doc) else confirmPublication(doc)
        }.apply { isEnabled = doc.requiredChange() == null && submittingDraft == null },14)
    }
    if (doc.repost) {
        loading()
        task({ api.request("/revision").getLong("revision") to api.request("/posts/"+enc(doc.postId)) },
            { (revision, post) -> acceptRevision(revision); render(post) }, ::displayError)
    }
    else render(JSONObject())
}

private fun MainActivity.confirmPublication(doc:StudioDraft) {
    if(importBusy || submittingDraft!=null) return
    doc.requiredChange()?.let { toast(it); return }
    doc.articleError()?.let { toast(it); return }
    if(doc.text.isBlank() && doc.media.isEmpty() && !doc.repost) { toast("请输入文字或添加媒体");return }
    val max=doc.characterLimit
    if(doc.text.codePointCount(0,doc.text.length)>max) { toast("当前类型的正文上限为 "+max+" 字");return }
    cities.cancel()
    if (doc.postId.isEmpty() && cities.available(doc.city) != doc.city) {
        doc.city = PostCity.removed
        shelf.save(doc)
        reload()
        toast("自动添加城市已关闭或未获授权，请重新确认。")
        return
    }
    val key=doc.key
    val editing = doc.postId.isNotEmpty()
    task({publishingLimit(PostType.from(doc.kind),doc)},{ limit ->
        if(key!=doc.key) {toast("草稿已变动，请重新确认");return@task}
        if (!limit.canSubmit(editing)) {
            if (editing) toast("暂时无法修改，请重新打开贴文。")
            else limitReached(limit, saved = true)
            return@task
        }
        val location = if (doc.locationCity.isBlank()) "" else "\n\n随帖显示的城市 · " + doc.locationCity
        confirm(if(editing)"保存本次修改？" else "发布这篇贴文？",limit.confirmation(editing)+location,"确认"){
            if(doc.key==key) deliverDraft(doc)
        }
    },{ err -> publishingError(doc,err) })
}

private fun MainActivity.publishingError(doc:StudioDraft,error:Throwable) {
    if(error is HttpFailure && (error.isProhibitedMedia || error.code=="quota_exhausted")) {
        if (route.page !in setOf("preview","compose") || route.id != doc.id) { toast(message(error)); return }
        val alert = AlertDialog.Builder(this).setTitle("未发布，草稿已保留")
            .setMessage(message(error)).setPositiveButton("继续编辑") { _, _ ->
                if (route.page == "preview") navigateBack()
            }
        dialog(alert.create())
        return
    }
    if(error !is HttpFailure || error.code !in setOf("post_conflict", "version_conflict") || doc.postId.isEmpty()) {toast(message(error));return}
    dialog(AlertDialog.Builder(this).setTitle("线上贴文已更新").setMessage("此草稿基于旧版。可以保留草稿并查看线上版本，或放弃本地修改，载入最新内容重新编辑。")
        .setNegativeButton("保留草稿",null).setNeutralButton("查看线上版本"){ _,_->go(Route("post",doc.postId)) }
        .setPositiveButton("放弃修改并载入"){ _,_->
            task({ api.request("/posts/"+enc(doc.postId)) },{ live ->
                shelf.discard(doc)
                editPublishedPost(live)
            })
        }.create())
}

private fun MainActivity.deliverDraft(doc:StudioDraft) {
    if(submittingDraft!=null) return
    doc.requiredChange()?.let { toast(it); return }
    if (BuildConfig.DEBUG && api.publicTest)
        android.util.Log.d("CatsDogsSync", "submit-accepted elapsedMs=" + android.os.SystemClock.elapsedRealtime())
    submittingDraft=doc.id;doc.awaitingReceipt=true;shelf.save(doc,false)
    val owner=api.token;val media=doc.media.toList();val files=mediaFiles
    val path=if(doc.postId.isBlank())"/posts" else "/posts/"+enc(doc.postId)
    val method=if(doc.postId.isBlank())"POST" else "PATCH"
    val fields=obj("visibility" to doc.visibility,"text" to doc.text,"kind" to doc.kind,"requestId" to doc.key)
    doc.writePresentation(fields)
    if (doc.article) fields.put("text", doc.text.trim())
    if(doc.postId.isNotBlank()) fields.put("version",doc.version) else fields.putPostOrigin(doc.deviceModel, doc.locationCity)
    val repost = doc.repost
    // The receipt marker is already saved. Let the upload run while the main
    // thread rebuilds the locked preview, especially for a nine-image gallery.
    Thread {
        api.requestToken.set(owner)
        val result=try { runCatching { if(repost) api.request(path,method,fields) else api.publishDocument(path,method,fields,media,files) } }
            finally { api.requestToken.remove() }
        runOnUiThread {
            if(owner!=api.token || isDestroyed) return@runOnUiThread
            submittingDraft=null
            result.fold({ post ->
                shelf.discard(doc);invalidate()
                if(route.page in setOf("preview","compose") && route.id==doc.id) {
                    val published = Route("post", post.getString("id"))
                    while (history.lastOrNull()?.page in setOf("compose", "preview")) {
                        history.removeAt(history.lastIndex)
                    }
                    val origin = history.lastOrNull()
                    if (origin == null) history.add(Route("studio"))
                    else if (origin.page == "post" && origin.id == published.id) history.removeAt(history.lastIndex)
                    go(published, false)
                } else if(route.page=="studio") reload()
                toast(if(post.string("moderationStatus")=="pending")"已保存，待审核期间仅自己可见" else "贴文已保存")
            },{ e ->
                if(e is HttpFailure && e.status in 400..499) {
                    if(e.status==401) {clearSession();return@fold}
                    if (e.isProhibitedMedia) doc.noteRejection(e.attachmentIndex)
                    doc.awaitingReceipt=false;shelf.save(doc,false)
                }
                if(route.page in setOf("preview","compose") && route.id==doc.id) reload()
                publishingError(doc,e)
            })
        }
    }.start()
    reload()
}
