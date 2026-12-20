package com.example.catsdogs

import android.app.AlertDialog
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.*
import org.json.JSONObject

internal fun MainActivity.authPage(mode: String) {
    frame(getString(R.string.app_name),false)
    val c=card()
    if (mode == "login") body.addBrandMark()
    val title=when(mode){ "register"->"创建账号"; "reset"->"找回账号"; else->getString(R.string.sign_in_to_app, getString(R.string.app_name)) }
    c.add(label(title,24,ink,true))
    if(mode=="reset") c.add(label("输入注册时保存的恢复码，设置新密码。",15,muted),8)
    val email=field("邮箱",limit=254).apply { inputType=InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS; setAutofillHints(View.AUTOFILL_HINT_EMAIL_ADDRESS) }
    c.add(email,16)
    val name=field("公开昵称",limit=40)
    var portrait = ""
    val chooseAvatar = if (mode == "register") {
        c.add(name,10)
        val control = row()
        fun display() {
            control.removeAllViews()
            val side = avatarSide(54)
            control.addView(userAvatar(canonicalName(name.text.toString()), portrait, 54), LinearLayout.LayoutParams(side, side))
            control.flex(label(if(portrait.isEmpty()) "选择头像" else "更换头像", 15, green, true), 14)
        }
        display()
        control.editAvatarTarget("选择头像") {
            avatarDialog(canonicalName(name.text.toString()), portrait) { portrait = it; display() }
        }
        name.observe { if (portrait.isEmpty()) display() }
        c.add(control,12)
        control
    } else null
    val code=field("恢复码",secure=true,limit=100); if(mode=="reset") c.add(code,10)
    val password=field(if(mode=="reset") "新密码（至少 8 位）" else if(mode=="register") "密码（至少 8 位）" else "密码",secure=true,limit=128); c.add(password,10)
    val agreement = if (mode == "register") CheckBox(this).apply {
        text = "我已阅读隐私政策，并同意社区条款"
        setTextColor(ink)
        minHeight = dp(48)
        isChecked = false
    } else null
    if (agreement != null) c.add(agreement, 8)
    lateinit var submit: Button
    val error=label("",14,getColor(R.color.danger)).apply { accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE; visibility=View.GONE }
    c.add(error,8)
    submit=button(when(mode){ "register"->"注册"; "reset"->"重设密码"; else->"登录" },true) {
        if(!android.util.Patterns.EMAIL_ADDRESS.matcher(email.text.toString().trim()).matches()) { email.error="请输入有效邮箱"; return@button }
        if(password.text.length<8) { password.error="密码至少 8 位"; return@button }
        if(mode=="register") nicknameProblem(name.text.toString())?.let { name.error=it; name.requestFocus(); return@button }
        if(mode=="reset" && code.text.isBlank()) { code.error="请输入恢复码"; return@button }
        val payload=obj("email" to email.text.toString().trim(),"password" to password.text.toString())
        if (mode == "register") {
            if (agreement?.isChecked != true) return@button
            if (portrait.isNotEmpty()) payload.put("avatar", portrait)
            payload.put("name", canonicalName(name.text.toString()))
                .put("termsVersion", CommunityPolicy.TERMS.version)
                .put("privacyVersion", CommunityPolicy.PRIVACY.version)
        }
        if(mode=="reset") payload.put("recoveryCode",code.text.toString().trim())
        else payload.put("deviceClass",if(resources.configuration.smallestScreenWidthDp>=600) "tablet" else "phone")
        chooseAvatar?.isEnabled = false
        agreement?.isEnabled = false
        submit.isEnabled=false; val original=submit.text; submit.text="请稍候…"
        error.visibility=View.GONE
        task({ api.request("/auth/"+mode,"POST",payload) },{ result ->
            if(mode!="reset") {
                vault.clearSessionData(); api.token=result.getString("token"); vault.set("session",api.token)
                startAccount(result.getJSONObject("user")); invalidate(); history.clear()
            }
            if(result.string("recoveryCode").isNotEmpty()) {
                val box=col().apply { pad(20) }
                box.add(label("请离线保存这串恢复码，找回账号时需要。",16))
                box.add(label(result.string("recoveryCode"),18,green,true).apply {
                    setTextIsSelectable(true)
                    if (android.os.Build.VERSION.SDK_INT >= 34) setAccessibilityDataSensitive(View.ACCESSIBILITY_DATA_SENSITIVE_YES)
                },12)
                val d=AlertDialog.Builder(this).setTitle("保存账号恢复码").setView(box).setCancelable(false).setPositiveButton("已保存"){ _,_->
                    if(mode=="reset") go(Route("auth","login"),false)
                    else { go(pendingLink ?: Route("feed"),false); pendingLink=null }
                }.create()
                dialog(d)
            } else { go(pendingLink ?: Route("feed"),false); pendingLink=null }
        },{ err->
            chooseAvatar?.isEnabled = true
            agreement?.isEnabled = true; submit.isEnabled=true; submit.text=original
            if (mode == "register" && err is HttpFailure && err.code == "nickname_taken") {
                name.error = TAKEN
                name.requestFocus()
                error.text=if (api.publicTest) "邮箱已注册，请登录后在编辑资料中更换昵称。" else TAKEN
            } else error.text=message(err)
            error.visibility=View.VISIBLE
        })
    }
    agreement?.let {
        submit.isEnabled = it.isChecked
        it.setOnCheckedChangeListener { _, checked -> submit.isEnabled = checked }
    }
    c.add(submit,14)
    val extra=row()
    if(mode=="login") {
        extra.flex(link("注册账号"){ go(Route("auth","register"),false) })
        extra.flex(link("找回密码"){ go(Route("auth","reset"),false) })
    } else extra.flex(link("已有账号，去登录"){ go(Route("auth","login"),false) })
    c.add(extra,2)
    val policies = row()
    for (policy in CommunityPolicy.entries) {
        policies.flex(link(policy.title) { readPolicy(policy) })
    }
    c.add(policies, 2)
    body.add(c,10)
}
internal fun MainActivity.profileHeader(target: JSONObject): LinearLayout {
    val c=col().apply { pad(2,6) }
    val head=row()
    val name=target.string("name")
    val image=editableAvatar(name, target.string("avatar"), 60)
    head.addView(image,LinearLayout.LayoutParams(avatarSide(60),avatarSide(60)).apply { marginEnd=dp(14) })
    head.flex(label(name,25,ink,true)); c.add(head)
    if(target.string("bio").isNotBlank()) c.add(label("",16,muted).apply { text = linked(target.string("bio")) },12)
    profileDetails(c,target)
    return c
}
internal fun MainActivity.entry(name: String, action: ()->Unit): View {
    val resource=when(name) {
        "我的主页链接" -> R.drawable.ui_link
        "我的帖子" -> R.drawable.ui_posts
        "账号与隐私","黑名单" -> R.drawable.ui_lock
        "通知","互动通知" -> R.drawable.ui_bell
        "AI 与语言","关于 Google 翻译" -> R.drawable.ui_translate
        "编辑资料" -> R.drawable.ui_user
        "清理缓存" -> R.drawable.ui_storage
        "账号支持","帮助与反馈" -> R.drawable.ui_support
        else -> R.drawable.ui_world
    }
    val line=row().apply { minimumHeight=dp(54); pad(2,3); background=ripple(android.graphics.Color.TRANSPARENT,10) }
    line.addView(icon(resource,ink),LinearLayout.LayoutParams(dp(22),dp(22)).apply { marginEnd=dp(12) })
    line.flex(label(name,16,ink,true)); line.addView(icon(R.drawable.ui_chevron,muted),LinearLayout.LayoutParams(dp(17),dp(17)))
    line.setOnClickListener { action() }; line.isFocusable=true; line.contentDescription=name
    return col().apply { add(line); divider() }
}
internal fun MainActivity.mePage() {
    frame("我", false, "设置" to { go(Route("settings")) }); loading()
    task({ api.request("/me") },{ user->
        acceptRevision(user.getLong("revision")); me=user; body.removeAllViews()
        val header=profileHeader(user)
        val actions=row(); actions.flex(link("编辑资料"){ go(Route("profile")) })
        actions.flex(link("预览公开主页"){ go(Route("publicMe")) })
        header.add(actions,4); body.add(header,2); body.divider()
        mountPublication(user,"/me")
        body.add(entry("我的主页链接"){ go(Route("profileLink")) })
        body.add(entry("我的帖子"){ go(Route("mine")) })
    },::displayError)
}
internal fun MainActivity.noticesPage() {
    frame("互动通知"); loading()
    task({ api.request("/revision").getLong("revision") to api.request("/notifications") },{ (rev,result)->
        acceptRevision(rev); body.removeAllViews()
        if(PushBridge.available) {
            val enabled=PushBridge.enabled(this)
            body.add(button(if(enabled) "关闭系统通知" else "开启系统通知") {
                if(enabled) PushBridge.disable(this) else PushBridge.enable(this)
            },4)
        }
        noticeRows(result)
        if(result.rows().isEmpty()) note("暂无互动通知")
    },::displayError)
}
private fun MainActivity.noticeRows(page: JSONObject) {
    val verbs=mapOf("comment" to "评论了你的帖子","reply" to "回复了你的评论","repost" to "转发了你的帖子","report" to "举报处理结果")
    page.rows().forEach { n->
        val item=row().apply { pad(16,14); minimumHeight=dp(72); background=ripple(paper,0) }
        val read=n.optBoolean("read")
        val kind=n.string("kind")
        val pet = Pet.fromNotice(kind)
        val glyph=when(kind){ "repost"->R.drawable.ui_repost
            "comment","reply"->R.drawable.ui_comment; else->R.drawable.ui_bell }
        val side = avatarSide(40)
        val avatar = FrameLayout(this).apply {
            addView(userAvatar(n.string("actorName"), n.string("actorAvatar")), FrameLayout.LayoutParams(side, side))
            val badge = (if (pet == null) icon(glyph, if (read) muted else green) else petIcon(pet)).apply {
                background = shape(if (pet != null) getColor(pet.soft) else if (read) secondary else mint, 10)
                setPadding(dp(3),dp(3),dp(3),dp(3))
            }
            addView(badge, FrameLayout.LayoutParams(dp(20),dp(20),Gravity.BOTTOM or Gravity.END))
        }
        item.addView(avatar,LinearLayout.LayoutParams(side + dp(5),side + dp(5)).apply { marginEnd=dp(10) })
        val text=col(); item.flex(text); val heading=row()
        val subject = if (n.string("commentId").isEmpty()) "贴文" else "评论"
        val caption = n.string("actorName") + (if (pet != null) " 给你的" + subject + "点了" + pet.title else verbs.getOrDefault(kind,"互动通知"))
        heading.flex(label(caption,16,ink,!read))
        if(!read) heading.addView(View(this).apply { background=shape(green,4); contentDescription="未读" },LinearLayout.LayoutParams(dp(7),dp(7)))
        text.add(heading)
        if(pet == null && n.string("message").isNotEmpty()) text.add(label(n.string("message"),15),6)
        text.add(label(time(n),12,muted),5)
        item.isFocusable=true; item.setOnClickListener {
            val post=n.string("postId")
            task({ api.request("/notifications/"+enc(n.string("id"))+"/read","POST",obj()) },{
                if(post.isNotBlank()) go(Route("post",post,n.string("commentId")))
                else { toast(n.string("message").ifBlank { "此次处理没有关联帖子" }); reload() }
            })
        }
        body.add(item); body.divider()
    }
    val cursor=page.string("nextCursor")
    if(cursor.isNotEmpty()) {
        lateinit var more: Button
        more=button("更多通知"){
            more.isEnabled=false
            task({ api.request("/notifications?cursor="+enc(cursor)) },{ body.removeView(more); noticeRows(it) },{ more.isEnabled=true; toast(message(it)) })
        }; body.add(more,12)
    }
}
internal fun MainActivity.privacyPage() {
    frame("账号与隐私")
    val c=card(); c.add(label(me.string("email"),18,ink,true))
    body.add(c); body.add(entry("黑名单"){ go(Route("blocks")) },10)
    for (policy in CommunityPolicy.entries) {
        body.add(entry(policy.title) { readPolicy(policy) }, 8)
    }
    body.add(entry("账号支持"){ go(Route("support")) },8)
    body.add(button("退出登录"){ confirm("退出当前账号？","本机将清除登录信息、未发布的草稿及私有内容缓存。","退出登录") {
        logoutRequested = true
        task({ try { api.request("/auth/logout","POST",obj()) } catch (err: HttpFailure) { if (err.status != 401) throw err; JSONObject() } },{ clearSession(discardAccountDrafts = true) },{ e->
            logoutRequested = false
            confirm("无法联系服务","可清除此设备上的登录信息和未发布的草稿。服务端会话仍会在下次同类设备登录或到期后失效。","清除本机登录"){ clearSession(discardAccountDrafts = true) }
        })
    } },16)
    body.add(destructiveLink("删除账号"){
        if (api.publicTest) dialog(AlertDialog.Builder(this).setTitle("公网测试账号")
            .setMessage("此测试环境暂不支持在应用中删除账号。请联系邀请你参与测试的管理员。")
            .setPositiveButton("知道了",null).create())
        else deleteDialog()
    },8)
}
private fun MainActivity.deleteDialog() {
    val box=col().apply { pad(18) }
    box.add(label("删除后将清除你的账号、资料、贴文、关联互动和本机草稿，此操作无法撤销。请输入当前密码确认。",15))
    val password=field("当前密码",secure=true,limit=128); box.add(password,12)
    val d=AlertDialog.Builder(this).setTitle("永久删除账号？").setView(box).setPositiveButton("确认删除",null).setNegativeButton("取消",null).create()
    dialog(d); val yes=d.getButton(AlertDialog.BUTTON_POSITIVE)
    yes.setOnClickListener {
        val value=password.text.toString()
        if(value.isEmpty()) { password.error="请输入当前密码"; return@setOnClickListener }
        yes.isEnabled=false
        val owner = me.string("id")
        task({ api.request("/me","DELETE",obj("password" to value)) }, {
            forgetDeletedAccountSettings(owner)
            d.dismiss()
            clearSession(discardAccountDrafts = true)
            toast("账号已删除")
        }, { yes.isEnabled=true; password.error=message(it) })
    }
}
internal fun MainActivity.supportPage() {
    frame("帮助与反馈")
    if (api.publicTest) {
        val help=card()
        help.add(label("公网测试反馈",18,ink,true))
        help.add(label("请向邀请你参与测试的管理员反馈问题，附上版本号与复现步骤。请勿提供密码或验证码。",15,muted),8)
        help.add(label("Android " + android.os.Build.VERSION.RELEASE + " · " + BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")",14,muted),8)
        body.add(help,8)
        body.add(entry("黑名单") { go(Route("blocks")) },12)
        body.add(entry("账号与隐私") { go(Route("privacy")) })
        return
    }
    loading()
    task({ api.request("/me/support") },{ result->
        body.removeAllViews()
        val c=card(); val input=field("描述遇到的问题，请勿填写密码或恢复码",multiline=true,limit=2000); c.add(input)
        lateinit var send: Button
        send=button("提交支持请求",true) {
            val content=input.text.toString().trim()
            if(content.isBlank()) { input.error="请填写请求内容"; return@button }
            send.isEnabled=false
            task({ api.request("/me/support","POST",obj("text" to content)) },{ toast("已登记"); reload() },{send.isEnabled=true; toast(message(it))})
        }; c.add(send,12); body.add(c)
        result.rows().forEach { ticket->val t=card(); t.add(label("工单 #"+ticket.string("id")+" · "+(if(ticket.string("status")=="open") "处理中" else "已处理"),15,ink,true)); t.add(label(ticket.string("text"),16),8)
            if(ticket.string("reply").isNotEmpty()) t.add(label("回复："+ticket.string("reply"),15,green),8); body.add(t,10) }
    },::displayError)
}

internal fun MainActivity.resolveNotification() {
    frame("互动通知"); loading()
    val id=route.id
    task({
        val notice=api.request("/notifications/"+enc(id))
        api.request("/notifications/"+enc(id)+"/read","POST",obj())
        notice
    },{ n->
        val post=n.string("postId")
        history.clear(); history.add(Route("feed"))
        if(post.isEmpty()) go(Route("notices"),false)
        else { history.add(Route("notices")); go(Route("post",post,n.string("commentId")),false) }
    },{ err->toast(message(err)); history.clear(); history.add(Route("feed")); go(Route("notices"),false) })
}
