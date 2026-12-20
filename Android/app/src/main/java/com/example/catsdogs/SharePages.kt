package com.example.catsdogs

import android.app.AlertDialog
import android.content.Intent
import android.os.Build
import android.provider.MediaStore
import android.view.Gravity
import android.view.View
import android.widget.*
import org.json.JSONObject
import androidx.core.view.doOnLayout

private fun feedPath(mine: Boolean, topic: String) = when {
    mine -> "/posts?mine=1"
    topic.isNotEmpty() -> "/posts?topic=" + enc(topic)
    else -> "/posts"
}

private fun JSONObject.feedSnapshot(): Feed {
    val items = rows()
    return Feed(items, string("nextCursor"), getLong("revision"), string("trendAccess"), homeSnapshot(items))
}

private data class FeedAnchor(val id: String, val inset: Int)

// Preserve a partially visible row across a push inserting new cards above it.
private fun MainActivity.feedAnchor(): FeedAnchor? {
    val offset = scroll.scrollY
    if (offset <= 0) return null
    for (index in 0 until body.childCount) {
        val row = body.getChildAt(index)
        val id = row.tag as? String ?: continue
        if (row.bottom > offset) return FeedAnchor(id, offset - row.top)
    }
    return null
}

internal fun MainActivity.refreshTimelineBody(read: TimelineRefresh.Read) {
    if (read.page.route.page == "post") {
        detailPage(refresh = read)
        return
    }
    val mine = read.page.route.page == "mine"
    // Capture IDs before the round trip. A post arriving during the read,
    // even from the same author, should still have its own reminder.
    val displayed = read.openPost?.let(homeUpdates::displayedBatch).orEmpty()
    val path = feedPath(mine, read.page.topic)
    task({ api.request(path).feedSnapshot() }, { page ->
        if (!acceptTimelineRead(read, page.revision, page.access)) return@task
        val offset = scroll.scrollY
        if (!mine) feedOffset = offset
        val anchor = if (mine || read.manualHome) null else feedAnchor()
        val updates = showFeed(page, mine, anchor)
        if (mine && offset > 0) scroll.apply { post { scrollTo(0, offset) } }
        read.openPost?.let { target ->
            // The list may have changed while refreshing. Never substitute another target.
            if (target in displayed && updates.any { it.position.id == target }) {
                homeUpdates.acknowledge(displayed)
                homeOverlay?.show(updates.filterNot { it.position.id in displayed })
                go(Route("post", target.toString()))
            } else toast(getString(R.string.home_update_gone))
        }
    }, { error -> timelineReadFailed(read, error) })
}

internal fun MainActivity.feedPage(mine: Boolean, offset: Int = 0) {
    frame(if(mine) "我的帖子" else "首页",mine)
    if(!mine) {
        bar.addView(toolbarGroup(
            iconButton("搜索", R.drawable.ui_search) { go(Route("search")) },
            iconButton("互动通知", R.drawable.ui_bell) { go(Route("notices")) }
        ))
    }
    loading()
    val saved=if(mine) ownFeed else feed
    val path = feedPath(mine, feedTopic)
    task({
        val check = if (saved != null) api.request("/revision") else null
        if (saved != null && check != null && saved.access.isNotEmpty() &&
            check.getLong("revision") == saved.revision && check.string("trendAccess") == saved.access) saved
        else api.request(path).feedSnapshot()
    },{ page->
        showFeed(page,mine)
        if (mine && offset > 0) scroll.apply { post { scrollTo(0,offset) } }
    },::displayError)
}
internal fun MainActivity.refreshTimeline(openPost: Long? = null) {
    if (!foreground || route.page !in setOf("feed", "mine", "post") || activeDialog?.isShowing == true) return
    if (route.page == "feed") {
        if (screenRevision < 0 && body.getChildAt(0) is ProgressBar) return
        if (openPost != null && feedTopic.isNotEmpty()) return
        if (timelineRefresh.home(timelinePage(), screenRevision, openPost) { read ->
            feedOffset = 0
            scroll.scrollTo(0, 0)
            homeOverlay?.begin()
            refreshTimelineBody(read)
        }) return
    } else if (openPost != null || timelineRefresh.manual(timelinePage(), screenRevision, ::refreshTimelineBody)) return
    // No verified page (e.g. a failed request or a legacy endpoint). Do not reuse cached rows.
    invalidate()
    reload()
}
private fun MainActivity.showFeed(page: Feed, mine: Boolean, anchor: FeedAnchor? = null): List<HomeUpdate> {
    acceptRevision(page.revision)
    timelineRefresh.show(timelinePage(), page.access)
    if(mine) ownFeed=page else feed=page
    val updates = if (!mine && feedTopic.isEmpty()) homeUpdates.reconcile(page.home) else emptyList()
    homeOverlay?.show(updates)
    body.removeAllViews()
    if(mine) {
        val heading=centerHeading("已发布")
        heading.addView(iconButton("刷新",R.drawable.ui_refresh,muted){ refreshTimeline() })
        body.add(heading); body.divider()
    }
    if(!mine && feedTopic.isNotEmpty()) {
        val active=row().apply { pad(16,2); setBackgroundColor(mint) }
        active.flex(label("#"+feedTopic,17,green,true)); active.addView(link("取消筛选"){ selectTopic("") })
        body.add(active); body.divider()
    }
    if(page.items.isEmpty()) {
        val blank=card(); blank.add(label(if(mine) "还没有发布过帖子" else "还没有公开动态",18,ink,true))
        if(mine) blank.add(button("发布动态"){ openComposer() },12)
        body.add(blank,6)
    }
    page.items.forEach { p ->
        body.add(postCard(p,false).apply { tag = p.string("id") })
        body.divider()
    }
    if(page.cursor.isNotBlank()) {
        lateinit var more: Button
        more=button("加载更多") {
            more.isEnabled=false
            val query=if(mine) "mine=1&" else if(feedTopic.isNotBlank()) "topic="+enc(feedTopic)+"&" else ""
            task({ api.request("/posts?"+query+"cursor="+enc(page.cursor)) },{ result ->
                if (more.parent !== body || timelineRefresh.reading(timelinePage())) return@task
                if(result.getLong("revision")!=screenRevision || result.string("trendAccess")!=page.access) { invalidate(); reload() }
                else {
                    val pos=scroll.scrollY
                    if(!mine) feedOffset=pos
                    showFeed(page.copy(items = (page.items+result.rows()).distinctBy { it.string("id") },
                        cursor = result.string("nextCursor")), mine)
                    if (mine) scroll.apply { post { scrollTo(0,pos) } }
                }
            },{ more.isEnabled=true; toast(message(it)) })
        }
        body.add(more,14)
    }
    if (!mine) {
        val viewport = scroll
        body.doOnLayout { content ->
            if (scroll !== viewport || route.page != "feed" || feed !== page) return@doOnLayout
            val row = anchor?.let { content.findViewWithTag<View>(it.id) }
            if (row != null) feedOffset = (row.top + anchor.inset).coerceAtLeast(0)
            viewport.scrollTo(0, feedOffset)
        }
    }
    markRenderedFrame()
    return updates
}

internal fun MainActivity.postCard(p: JSONObject, detail: Boolean, preview: Boolean=false): LinearLayout {
    val id=p.string("id")
    val author=p.string("authorName")
    val isPublic=p.string("visibility")=="public"
    val isRepost=p.string("originalId").isNotEmpty()
    val card=col().apply {
        setBackgroundColor(paper)
        val inset=if(preview || route.page in setOf("feed","post","mine")) 16 else 0
        setPadding(dp(inset),dp(if(detail)14 else 10),dp(inset),dp(2))
    }
    val openAuthor={ if(!preview) go(Route("author",p.string("authorId"),id)) }
    val head=row().apply { gravity=Gravity.TOP }
    val face=userAvatar(author, p.string("authorAvatar"), 40)
    val avatarTarget=FrameLayout(this).apply {
        if (!preview) {
            contentDescription="查看"+author+"的资料"
            isFocusable=true; setOnClickListener { openAuthor() }
        }
    }
    avatarTarget.addView(face,FrameLayout.LayoutParams(avatarSide(40),avatarSide(40),Gravity.TOP or Gravity.START).apply { topMargin=dp(3) })
    head.addView(avatarTarget,LinearLayout.LayoutParams(maxOf(dp(48),avatarSide(40)+dp(8)),maxOf(dp(48),avatarSide(40)+dp(4))))
    val column=col()
    head.addView(column,LinearLayout.LayoutParams(0,-2,1f))
    val byline=row()
    val identity=col().apply {
        gravity=Gravity.CENTER_VERTICAL; minimumHeight=dp(46)
        val status = listOfNotNull(if (isRepost) "转发" else null, if (!isPublic) "仅自己可见" else null)
        add(label(author,16,ink,true))
        if (status.isNotEmpty()) add(label(status.joinToString(" · "),12,muted),3)
        if (!preview) {
            setOnClickListener { openAuthor() }; isFocusable=true
            contentDescription = (listOf(author) + status + "查看作者资料").joinToString("，")
        }
    }
    byline.flex(identity)
    if (!preview) {
        if (p.repostSource().allowed) byline.addView(iconButton("分享贴文", R.drawable.ui_share, muted) { postSharing(p) })
        byline.addView(iconButton("更多",R.drawable.ui_more,muted){postMenu(p)})
    }
    column.add(byline); card.add(head)
    val contentColumn=if(detail) card else column
    p.postOriginLine().takeIf(String::isNotEmpty)?.let { contentColumn.add(label(it, 13, muted), 2) }
    renderPostBody(contentColumn,p,detail,preview)
    if (p.string("moderationStatus") == "pending") contentColumn.add(label("待审核，仅自己可见",13,muted),4)
    val provenance=when(p.string("aiLabel")) {
        "ai_generated" -> "文件声明含 AI 生成内容" to "此历史贴文的附件声明含 AI 生成内容，无法再次转发。作者可以移除或替换相关附件。"
        else -> null
    }
    provenance?.let { (title,description) ->
        val badge=link(title) { dialog(AlertDialog.Builder(this).setTitle(title).setMessage(description).setPositiveButton("知道了",null).create()) }
        badge.contentDescription=title+"，查看说明"; badge.gravity=Gravity.START or Gravity.CENTER_VERTICAL
        contentColumn.add(badge)
    }
    if(preview) return card
    val actions=row()
    val replies=p.optInt("commentCount")
    actions.flex(actionPill("评论 "+replies,R.drawable.ui_comment,smallMetric(replies)){ if(detail) commentDialog(id) else { openCommentFor=id; go(Route("post",id)) } })
    if(p.repostSource().allowed) actions.flex(actionPill("转发贴文",R.drawable.ui_repost){ repost(p) })
    reactions(actions,p,"/posts/"+enc(id))
    if(isPublic) {
        val reads=p.optInt("viewCount")
        actions.flex(actionPill("近30天阅读 "+reads,R.drawable.ui_eye,smallMetric(reads)))
    }
    val narrow=resources.configuration.screenWidthDp<365 || resources.configuration.fontScale>1.2f
    (if(narrow) card else contentColumn).add(actions,4)
    if(!detail) { card.setOnClickListener { go(Route("post",id)) }; card.isFocusable=true }
    readings.watch(card,p)
    return card
}
private fun MainActivity.repost(p: JSONObject) {
    val path="/posts/"+enc(p.string("id"))
    val pendingKey="pendingRepost."+me.string("id")+"."+p.string("id")
    fun deliver(request:JSONObject) {
        request.remove("confirmedCost") // Older drafts may include this obsolete field.
        vault.set(pendingKey,request.toString())
        rememberScroll()
        // Do not let a revision change discard the in-flight receipt or its idempotency key.
        screenRevision = -1
        readings.clearPage()
        loading()
        task({ api.request(path+"/repost","POST",request) },{
            vault.set(pendingKey,"");invalidate();toast("已转发");reload()
        },{ e ->
            if(e is HttpFailure && e.status in 400..499) vault.set(pendingKey,"")
            invalidate();toast(message(e));reload()
        })
    }
    val pending=runCatching { JSONObject(vault.get(pendingKey)) }.getOrNull()
    if(pending!=null) {
        val city = originLabel(pending.string("locationCity")).ifEmpty { "不显示城市" }
        confirm("核对上次转发？","将使用原请求编号核对转发结果。\n\n沿用上次的位置选择 · "+city,"核对"){deliver(pending)}
        return
    }
    task({ publishingLimit(PostType.SHORT) },{ limit ->
        if (!limit.canSubmit(false)) {
            limitReached(limit, saved = false)
            return@task
        }
        val message = limit.confirmation(editing = false, repost = true)
        var city = PostCity()
        val model = androidModel()
        val note = field("写下转发附言（可选）", multiline=true, limit=6000).apply {
            minLines=2; maxLines=4; enableStickers()
        }
        val preview = col().apply { add(repostCard(p, interactive = false)) }
        val panel = col().apply {
            pad(20, 8)
            add(label(message, 15))
            add(row().apply { flex(note); addView(stickerButton(note,3000)) },10)
            add(linkEditor(note))
            add(preview, 8)
            add(label("发布设备 · " + model, 13, muted), 10)
            add(cities.controls() { city = it }, 6)
        }
        val confirm=AlertDialog.Builder(this).setTitle("转发贴文").setView(ScrollView(this).apply { addView(panel) })
            .setNegativeButton("取消", null).setPositiveButton("转发", null).create()
        val page = pageId
        val review = RepostReview(p.repostSource())
        var submitting = false
        fun visible() = foreground && pageId == page && activeDialog === confirm && confirm.isShowing && !submitting
        fun recheck(version: Long?): Boolean {
            if (!visible()) return false
            // Clear all potentially revoked data, retaining only the user's editor and options.
            if (!review.dirty && route.page == "feed") feedOffset = scroll.scrollY
            val ticket = review.beginCheck()
            val send = confirm.getButton(AlertDialog.BUTTON_POSITIVE)
            send.isEnabled = false
            readings.clearPage()
            loading()
            preview.removeAllViews()
            fun unavailable() {
                preview.add(label("暂时无法查看原帖", 15, muted))
                preview.add(link("重试") { recheck(screenRevision) })
            }
            if (version == null) {
                unavailable()
                return true
            }
            screenRevision = version
            preview.add(ProgressBar(this), 4, 36)
            fun finish(fresh: JSONObject?) {
                if (!visible() || !review.complete(ticket, fresh?.repostSource())) return
                preview.removeAllViews()
                if (fresh != null && review.canSend) {
                    preview.add(repostCard(fresh, interactive = false))
                    send.isEnabled = true
                } else unavailable()
            }
            task({ api.request(path) }, ::finish, { finish(null) })
            return true
        }
        val refresh = ::recheck
        dialog(confirm) {
            if (recheckRepost === refresh) {
                recheckRepost = null
                cities.cancel()
                if (review.dirty && !submitting && pageId == page && foreground) reload()
            }
        }
        recheckRepost = refresh
        confirm.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (!visible() || !review.canSend) return@setOnClickListener
            val text=note.text.toString().trim()
            if(text.codePointCount(0,text.length)>3000) { note.error="转发附言上限为 3000 字"; return@setOnClickListener }
            submitting = true
            confirm.dismiss()
            deliver(obj("requestId" to uid(),"text" to text).apply { putPostOrigin(model, cities.available(city).name) })
        }
    })

}
internal fun MainActivity.update(path: String, method: String, payload: JSONObject?=null, done: ()->Unit={ reload() }) {
    val settled = live.writing()
    task({ api.request(path,method,payload) },{ settled(); invalidate(); done() },{ e ->
        settled()
        if(e is HttpFailure && e.status in listOf(403,404)) { invalidate(); reload() }
        toast(message(e))
    })
}
private fun MainActivity.options(items: List<Pair<String,()->Unit>>) {
    dialog(AlertDialog.Builder(this).setItems(items.map { it.first }.toTypedArray()){ _,i -> items[i].second() }.setNegativeButton("取消",null).create())
}
private fun MainActivity.postMenu(p: JSONObject) {
    val path="/posts/"+enc(p.string("id"))
    val menu=mutableListOf<Pair<String,()->Unit>>()
    if(p.repostSource().allowed) menu+="转发贴文" to { repost(p) }
    if(p.string("authorId")==me.string("id")) {
        if (p.canEditPost()) menu+=(if(p.hasProhibitedMedia()) "更换附件" else "编辑贴文") to { editPublishedPost(p) }
        if(p.string("originalId").isEmpty() && !p.hasProhibitedMedia()) {
            val visible=p.string("visibility")=="public"
            menu+=(if(visible) "设为仅自己可见" else "设为公开") to { val v=if(visible) "private" else "public"
                confirm("更改可见范围？",if(visible) "其他人将无法查看此帖。" else "社区用户将可以查看此帖。","确认更改"){ update(path,"PATCH",obj("visibility" to v)) }
            }
        }
        menu+="删除帖子" to { confirm("删除帖子？","帖子及其评论将无法再次打开。","删除"){ update(path,"DELETE"){ history.clear(); go(Route("feed"),false) } } }
    } else {
        menu+="举报帖子" to { reportDialog(ReportTarget.post(p.string("id"))) }
        menu+="屏蔽作者" to { block(p.string("authorId"),p.string("authorName")) }
    }
    options(menu)
}
internal fun MainActivity.block(id: String,name: String) {
    confirm("屏蔽"+name+"？","将解除双方关注并隐藏彼此的贴文和评论。","屏蔽") {
        update("/blocks","POST",obj("userId" to id)){ history.clear(); toast("已屏蔽"); go(Route("feed"),false) }
    }
}
/** Partial redraws must invalidate stale body reads, not the editor's requests. */
internal class DetailReads {
    private var generation = 0L
    fun begin() = ++generation
    fun current(ticket: Long) = generation == ticket
    fun keepEditor(route: Route, replyPost: String, visible: Boolean) =
        visible && route.page == "post" && route.id.isNotBlank() && route.id == replyPost
}

private fun MainActivity.requestDetail(id: String, target: String, allowLegacy: Boolean): Detail {
    val snapshot = try {
        api.request(detailEndpoint(id, target))
    } catch (error: HttpFailure) {
        // Old servers have no /detail. Never retry an authorization failure or
        // keep visible content across a 404 on a previously supported server.
        if (!allowLegacy || !legacyDetailAllowed(error)) throw error
        val path = "/posts/" + enc(id)
        val revision = api.request("/revision").getLong("revision")
        val post = api.request(path)
        val comments = api.request(path + "/comments")
        val selected = if (target.isBlank()) null else api.request(path + "/comments/" + enc(target))
        return Detail(revision, post, comments, selected, "")
    }
    val post = snapshot.getJSONObject("post")
    val comments = snapshot.getJSONObject("comments")
    val selected = snapshot.optJSONObject("selected")
    val revision = snapshot.getLong("revision")
    if (revision < 0 || post.string("id") != id || comments.optJSONArray("items") == null ||
        (target.isNotEmpty() && selected?.string("id") != target) ||
        (target.isEmpty() && selected != null)) throw java.io.IOException("贴文数据不完整，请重新加载。")
    return Detail(revision, post, comments, selected, snapshot.string("trendAccess"))
}

internal fun MainActivity.showPostedComment(post: String, selected: String) {
    val next = Route("post", post, selected)
    if (foreground && route.page == "post" && route.id == post && selected.isNotBlank()) {
        // Supersede any background read of the thread from before the send.
        val read = timelineRefresh.start(timelinePage(), screenRevision)
        if (read != null) {
            feed = null
            ownFeed = null
            detailPage(refresh = read, sentComment = selected)
            return
        }
    }
    invalidate()
    go(next, false)
}

internal fun MainActivity.detailPage(offset: Int = 0, retainEditor: Boolean = false,
                                     refresh: TimelineRefresh.Read? = null, sentComment: String? = null) {
    val ticket = detailReads.begin()
    val id=route.id
    val target=sentComment ?: route.context
    if (refresh == null) {
        if (!retainEditor) frame("帖子", right = "刷新" to { refreshTimeline() })
        loading()
    }
    task({ requestDetail(id, target, refresh == null) }, { d ->
        if (!detailReads.current(ticket)) return@task
        if (refresh != null && !acceptTimelineRead(refresh, d.rev, d.access)) return@task
        val position = if (refresh == null || sentComment != null) offset else scroll.scrollY
        if (sentComment != null) route = route.copy(context = sentComment)
        acceptRevision(d.rev)
        timelineRefresh.show(timelinePage(), d.access)
        body.removeAllViews(); body.add(postCard(d.post,true)); body.divider()
        if (d.post.string("id") == id) homeUpdates.opened(d.post)
        val heading=centerHeading("评论 "+d.post.optInt("commentCount"))
        heading.addView(link("写评论"){ commentDialog(id) }); body.add(heading); body.divider()
        if(d.selected!=null) {
            body.add(centerHeading("通知定位的评论"),4)
            body.add(commentCard(id,d.selected)); body.divider()
        }
        val comments=d.comments.rows()
        if(comments.isEmpty()) note("暂无评论")
        comments.filter { it.string("id")!=target }.forEach { body.add(commentCard(id,it)); body.divider() }
        commentMore(id,d.comments.string("nextCursor"),target)
        markRenderedFrame()
        if (position > 0 || sentComment != null) scroll.apply { post { scrollTo(0,position) } }
        if (retainEditor || refresh != null) return@task
        val pick=voiceImport
        if(pick!=null && pick.post==id && pick.ready && foreground) { finishVoiceImport(pick); return@task }
        if(openCommentFor==id && foreground) {
            openCommentFor=""
            commentDialog(id)
        }
    }, { error ->
        if (!detailReads.current(ticket)) return@task
        if (refresh == null) displayError(error) else timelineReadFailed(refresh, error)
    })
}

private data class Detail(val rev: Long, val post: JSONObject, val comments: JSONObject,
                          val selected: JSONObject?, val access: String)
private fun MainActivity.commentMore(id: String,cursor: String,highlight: String) {
    if(cursor.isEmpty()) return
    lateinit var more: Button
    more=button("更多评论"){
        more.isEnabled=false
        task({ api.request("/posts/"+enc(id)+"/comments?cursor="+enc(cursor)) },{ result ->
            if (more.parent !== body) return@task
            body.removeView(more); result.rows().filter { it.string("id")!=highlight }.forEach { body.add(commentCard(id,it)); body.divider() }
            commentMore(id,result.string("nextCursor"),highlight)
        },{ more.isEnabled=true; toast(message(it)) })
    }
    body.add(more,12)
}
private fun MainActivity.commentCard(post: String,c: JSONObject): View {
    val card=col().apply { pad(16,6) }
    val id=c.string("id")
    val path="/posts/"+enc(post)+"/comments/"+enc(id)
    val line=row().apply { gravity=Gravity.TOP }
    val author=c.string("authorName")
    val face=userAvatar(author, c.string("authorAvatar"), 34)
    line.addView(face,LinearLayout.LayoutParams(avatarSide(34),avatarSide(34)).apply { topMargin=dp(7); marginEnd=dp(12) })
    val main=col(); line.flex(main)
    val head=row()
    val by=col().apply {
        minimumHeight=dp(48); gravity=Gravity.CENTER_VERTICAL; add(label(author,15,ink,true)); add(label(time(c),12,muted),3)
        contentDescription="查看"+author+"的资料"; isFocusable=true; setOnClickListener { go(Route("author",c.string("authorId"),post)) }
    }
    head.flex(by)
    head.addView(iconButton("更多",R.drawable.ui_more,muted){
        val items=mutableListOf<Pair<String,()->Unit>>()
        if(c.string("authorId")==me.string("id")) items+="删除评论" to { confirm("删除评论？","这条评论将不可用。","删除"){ update(path,"DELETE"){go(Route("post",post),false)} } }
        else { items+="举报评论" to { reportDialog(ReportTarget.post(post,id)) }; items+="屏蔽作者" to { block(c.string("authorId"),author) } }
        options(items)
    })
    main.add(head)
    if(c.string("parentId").isNotBlank()) main.add(link("查看上级评论"){go(Route("post",post,c.string("parentId")))})
    val original = c.string("text")
    val audioPath = c.string("audioPath")
    val hasVoice = audioPath.isNotBlank()
    fun commentText(container: LinearLayout) {
        val text = label("", 16).apply {
            if (hasVoice) setTextIsSelectable(true)
            text = linked(stickerText(original))
        }
        container.add(text, if (hasVoice) 0 else 3)
        inlineLanguage.attach(container, text, original, post, id, formatter = { text.linked(text.stickerText(it)) })
    }
    if (hasVoice) {
        val seconds = c.optDouble("audioDuration", Double.NaN).takeIf { voiceSeconds(it) != null }
        main.addView(VoiceBubble(this, audioPath, seconds), LinearLayout.LayoutParams(-2, -2))
        if (original.isNotBlank()) main.add(voiceTranscript(id, ::commentText))
    } else if (original.isNotBlank()) {
        commentText(main)
    }
    val actions=row()
    actions.addView(actionPill("回复",R.drawable.ui_comment,"回复"){commentDialog(post,id,author)},LinearLayout.LayoutParams(dp(68),-2))
    reactions(actions,c,path,true)
    main.add(actions); card.add(line); return card
}
internal fun MainActivity.trendsPage() = searchPage()

internal fun MainActivity.searchPage() {
    val inBoard = route.page == "trends"
    val panel = TopicSearch(this)
    frame(if (inBoard) "热榜" else "搜索帖子", back = !inBoard, pinned = panel.header)
    if (inBoard) {
        bar.addView(iconButton("刷新热榜", R.drawable.ui_refresh) { revalidateTrends?.invoke(false) })
    }
    topicSearch = panel
    panel.attach()
    loadTrends(panel.board)
}

internal fun MainActivity.selectTopic(topic:String) {
    history.clear(); feedTopic=topic; feed=null; feedOffset=0; go(Route("feed"),false)
}
