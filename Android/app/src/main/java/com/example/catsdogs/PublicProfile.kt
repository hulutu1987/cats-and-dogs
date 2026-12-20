package com.example.catsdogs

import android.app.AlertDialog
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ImageView
import android.view.View
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

internal fun MainActivity.publicationSummary(profile: JSONObject): LinearLayout {
    val stats=profile.getJSONObject("publication")
    val score=profile.getJSONObject("score")
    val c=col().apply { pad(2,6) }
    val totals=row()
    listOf("postCount" to "公开发布","originalCount" to "原创","repostCount" to "转发").forEach { (key,title)->
        val value=stats.getInt(key)
        val group=col().apply {
            gravity=Gravity.START
            contentDescription=title+" "+value
            add(label(value.toString(),23,ink,true))
            add(label(title,13,muted),4)
        }
        totals.flex(group)
    }
    c.add(totals,3)
    if(!stats.isNull("lastPublishedAt")) {
        val published=Instant.ofEpochSecond(stats.getLong("lastPublishedAt"))
        val whenPublished=DateTimeFormatter.ofPattern("yyyy年MM月dd日 HH:mm",Locale.SIMPLIFIED_CHINESE)
            .withZone(ZoneId.systemDefault()).format(published)
        c.add(label("最近发布  "+whenPublished,13,muted),12)
    }
    val panel=col().apply { background=shape(secondary,13); pad(14,9) }
    val heading=row()
    heading.addView(icon(R.drawable.ui_score,green),LinearLayout.LayoutParams(dp(17),dp(17)).apply { marginEnd=dp(7) }); heading.flex(label("近30天综合分",15,ink,true))
    heading.addView(link("评分说明"){
        dialog(AlertDialog.Builder(this).setTitle("近30天综合分").setMessage(scoreExplanation(score.string("description"))).setPositiveButton("知道了",null).create())
    })
    panel.add(heading)
    val valText=if(score.isNull("value")) "暂无评分" else
        java.text.DecimalFormat("0.#").format(score.getDouble("value"))+" / "+score.getInt("maximum")
    val valueLine=row(); valueLine.flex(label(valText,23,green,true))
    valueLine.addView(label("参与记录 "+score.getInt("sampleCount")+" 次",13,muted)); panel.add(valueLine,2)
    c.add(panel,14)
    return c
}

internal fun MainActivity.mountPublication(user: JSONObject,profilePath: String) {
    val holder = col()
    fun update(profile: JSONObject) {
        holder.removeAllViews()
        if (profile.has("followingCount") && profile.has("followerCount")) {
            holder.add(followMetrics(profile, profile.string("id") == me.string("id")))
        }
        if (route.page == "me") {
            me = profile
            holder.add(interestCard(profile), 10)
        }
        holder.add(publicationSummary(profile), if (route.page == "me") 12 else 0)
    }
    update(user)
    body.add(holder,10)
    refreshStats={
        task({ api.request(profilePath) },{ latest->
            if(latest.getLong("revision")!=screenRevision) reload()
            else update(latest)
        },{ error-> if(error is HttpFailure && error.status in listOf(403,404)) { invalidate(); displayError(error) } })
    }
}
internal fun MainActivity.authorPage(manual: Boolean = false) {
    val self=route.page=="publicMe"
    val id=route.id
    val context=enc(route.context)
    val shared=route.page=="sharedProfile"
    val sourcePost = route.context
    val postQuery = if (context.isBlank()) "" else "postId=$context"
    val path=when { self -> "/me/posts?"; shared -> "/profiles/"+enc(id)+"/posts?"; else -> "/users/"+enc(id)+"/posts?"+(if (postQuery.isEmpty()) "" else "$postQuery&") }
    val profilePath=when { self -> "/me"; shared -> "/profiles/"+enc(id); else -> "/users/"+enc(id)+(if (postQuery.isEmpty()) "" else "?$postQuery") }
    fun headerFrame() {
        var pending = false
        frame(if(self) "我的公开主页" else "作者主页", true, "刷新" to {
            if (!pending && foreground && screenRevision >= 0) {
                pending = true
                authorPage(manual = true)
            }
        })
    }
    if (!manual) {
        headerFrame()
        loading()
    }
    task({
        var user=api.request(profilePath)
        var posts=api.request(path+"limit=10")
        if(user.getLong("revision")!=posts.getLong("revision")) {
            user=api.request(profilePath)
            if(user.getLong("revision")!=posts.getLong("revision")) posts=api.request(path+"limit=10")
            if(user.getLong("revision")!=posts.getLong("revision"))
                throw java.io.IOException("主页刚刚发生变化，请重新加载。")
        }
        user to posts
    },{ (user,posts)->
        // The list and statistics must describe the same visible snapshot.
        if (manual && screenRevision < 0) return@task
        val y = if (manual) scroll.scrollY else 0
        if (manual) headerFrame()
        val r=posts.getLong("revision")
        acceptRevision(r); body.removeAllViews()
        val header=row().apply { pad(2,8) }
        val identity=col()
        val name=user.string("name")
        val face = if (canEditAvatar(me.string("id"), user.string("id")))
            editableAvatar(name, user.string("avatar"), 54)
        else userAvatar(name, user.string("avatar"), 54)
        identity.addView(face,LinearLayout.LayoutParams(avatarSide(54),avatarSide(54)))
        identity.add(label(name,25,ink,true),9)
        user.string("bio").takeIf { it.isNotBlank() }?.let { identity.add(label("",15,muted).apply { text = linked(it) },6) }
        profileDetails(identity,user)
        header.flex(identity)
        if(!self && user.string("id")!=me.string("id")) {
            if (user.has("isFollowing")) {
                val contextBody = when {
                    shared -> obj("profileToken" to id)
                    sourcePost.isNotEmpty() -> obj("postId" to sourcePost)
                    else -> obj()
                }
                header.addView(followButton(user, contextBody) { updated ->
                    if (!shared && sourcePost.isEmpty() && !updated.optBoolean("isFollowing") && !updated.optBoolean("followsMe"))
                        navigateBack()
                    else reload()
                })
            }
            bar.addView(iconButton("更多作者选项",R.drawable.ui_more) {
                dialog(AlertDialog.Builder(this).setItems(arrayOf("举报个人资料", "屏蔽作者")) { _, choice ->
                    if (choice == 0) {
                        val target = if (!shared && sourcePost.isEmpty()) ReportTarget.connection(user.getString("id"))
                            else ReportTarget.profile(user.string("id"), if (shared) "" else sourcePost, if (shared) id else "")
                        reportDialog(target)
                    } else block(user.string("id"), name)
                }.setNegativeButton("取消", null).create())
            })
        }
        body.add(header,2); body.divider(); mountPublication(user,profilePath)
        body.add(label("公开帖子",18,ink,true),16)
        if(posts.rows().isEmpty()) note("暂无公开帖子。")
        addPublicPage(path,posts)
        if (y > 0) scroll.apply { post { scrollTo(0, y) } }
    }, { error -> if (!manual || screenRevision >= 0) displayError(error) })
}
private fun MainActivity.publicPostRow(post: JSONObject): LinearLayout {
    val item=row().apply { pad(0,11); minimumHeight=dp(86); background=ripple(paper,9) }
    val content=col()
    val repost = post.string("originalId").isNotBlank()
    val article = !repost && post.string("kind") == "long"
    val type = if (repost) "转发" else if (article) "长文" else "原创"
    val labelName=when(post.string("aiLabel")) { "ai_generated"->"文件声明含 AI 生成内容"; else->"" }
    content.add(label(type,13,green,true))
    val origin = post.postOriginLine()
    if (origin.isNotEmpty()) content.add(label(origin, 12, muted), 3)
    if(labelName.isNotEmpty()) content.add(label(labelName,12,green),4)
    val header = if (article) post.string("articleTitle") else ""
    if (header.isNotBlank()) content.add(label(header, 17, ink, true).apply { maxLines=2; ellipsize=android.text.TextUtils.TruncateAt.END }, 6)
    val text = if (repost) post.string("commentary") else (if (article) post.string("articleLead") else "")
        .ifBlank { post.string("text") }
        .ifBlank { if (post.string("videoPath").isNotEmpty()) "视频动态" else "图片动态" }
    if (text.isNotBlank()) content.add(label("",16).apply { this.text=stickerText(text); maxLines=3; ellipsize=android.text.TextUtils.TruncateAt.END },6)
    if (repost) content.add(repostCard(post, interactive = true), 8)
    val signal=row()
    val comments=post.optInt("commentCount")
    val reads=post.optInt("viewCount")
    listOf(R.drawable.ui_comment to comments,R.drawable.ui_eye to reads).forEachIndexed { index,(glyph,count)->
        signal.addView(icon(glyph,muted),LinearLayout.LayoutParams(dp(15),dp(15)).apply { marginStart=if(index==0) 0 else dp(13) })
        signal.addView(label(smallMetric(count),12,muted),LinearLayout.LayoutParams(-2,-2).apply { marginStart=dp(4) })
    }
    content.add(signal,7)
    val counts = PetCounts.forPost(post)
    if (counts != null) content.add(petTotals(counts), 5)
    item.flex(content)
    val path=post.string("thumbnailPath").ifBlank { post.string("imagePath") }
    if(!repost && path.isNotEmpty()) {
        val image=ImageView(this).apply {
            background=shape(secondary,10,true); clipToOutline=true; scaleType=ImageView.ScaleType.CENTER_CROP
            importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val width=if(resources.configuration.screenWidthDp<340 || resources.configuration.fontScale>1.3f) 64 else 86
        item.addView(image,LinearLayout.LayoutParams(dp(width),dp(if (article) width * 9 / 16 else if(width==64) 62 else 76)).apply { marginStart=dp(10) })
        photo(image,path,post.string("visibility"))
    }
    item.addView(icon(R.drawable.ui_chevron,muted),LinearLayout.LayoutParams(dp(13),dp(13)).apply { marginStart=dp(7) })
    item.contentDescription=listOf(type,labelName,origin,text,counts?.spoken.orEmpty()).filter(String::isNotBlank).joinToString("，")+"，"+comments+" 条评论，近30天阅读 "+reads
    item.isFocusable=true; item.setOnClickListener { go(Route("post",post.string("id"))) }
    readings.watch(item,post)
    return item
}
private fun MainActivity.addPublicPage(path: String,page: JSONObject) {
    page.rows().forEach { post -> body.add(publicPostRow(post)); body.divider() }
    val cursor=page.string("nextCursor")
    if(cursor.isEmpty()) return
    lateinit var more: Button
    more=button("加载更多公开帖子"){
        more.isEnabled=false
        task({ api.request(path+"limit=10&cursor="+enc(cursor)) },{ result->
            if (more.parent !== body) return@task
            if(result.getLong("revision")!=screenRevision) { reload(); return@task }
            body.removeView(more); addPublicPage(path,result)
        },{ e->
            if(e is HttpFailure && e.status in listOf(403,404)) { invalidate(); displayError(e) }
            else { more.isEnabled=true; toast(message(e)) }
        })
    }
    body.add(more,12)
}

internal fun MainActivity.profileLinkPage() {
    frame("我的主页链接"); loading()
    task({ api.request("/me") },{ profile->
        body.removeAllViews()
        val token=profile.string("profileLink")
        val c=card(); body.add(c,2)
        c.add(label(if(token.isEmpty()) "主页链接已关闭" else "主页链接已开启",19,ink,true))
        c.add(label("登录用户可通过链接查看你的公开主页。",15,muted),10)
        if(token.isEmpty()) {
            c.add(button("生成主页链接",true){
                task({ api.request("/me/profile-link","POST",obj()) },{ reload() })
            },12)
        } else {
            val url=publicProfileLink(token)
            c.add(button("复制主页链接",true){
                getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("公开主页",url))
                toast("主页链接已复制")
            },12)
            c.add(button("分享主页链接"){
                val share=android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain").putExtra(android.content.Intent.EXTRA_TEXT,url)
                startActivity(android.content.Intent.createChooser(share,"分享公开主页"))
            },8)
            c.add(destructiveLink("撤回链接"){confirm("撤回主页链接？","此链接将失效。以后重新开启会生成新的链接。","撤回"){
                task({api.request("/me/profile-link","DELETE")},{ reload() })
            }},8)
        }
        c.add(link("预览公开主页"){ go(Route("publicMe")) },6)
    },::displayError)
}
