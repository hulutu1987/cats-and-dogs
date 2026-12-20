package com.example.catsdogs

import android.text.InputType
import android.text.TextUtils
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import java.net.URI
import org.json.JSONObject

private val profileSpace = Regex("[\\s\\p{Zs}]+")
private val invalidSingleLine = Regex("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}\\p{Cs}]")
internal const val TAKEN = "昵称已被使用，请换一个。"

internal fun canonicalName(value: String): String = value.trim().replace(profileSpace, " ")

internal fun nicknameProblem(value: String): String? = when {
    canonicalName(value).isBlank() -> "请输入昵称"
    canonicalName(value).length > 40 -> "昵称不能超过 40 个字符"
    invalidSingleLine.containsMatchIn(value) || value.any { it in ".#$[]/" } -> "昵称不能包含 . # $ [ ] / 或控制字符"
    else -> null
}

/** Use a plain, absolute HTTPS address. Never infer a scheme or open app-specific URLs. */
internal fun validPublicWebsite(site: String): Boolean {
    if (site.isEmpty()) return true
    if (site.length > 200 || !site.startsWith("https://") || site.any { it.isWhitespace() || it == '\\' } ||
        invalidSingleLine.containsMatchIn(site)) return false
    return runCatching {
        val uri = URI(site)
        !uri.host.isNullOrBlank() && uri.userInfo == null && uri.port in -1..65535 && uri.port != 0 &&
            !uri.rawAuthority.endsWith(':') && uri.host.first().isLetterOrDigit()
    }.getOrDefault(false)
}

internal data class ProfileInput(val name: String, val bio: String, val city: String, val website: String,
                                 val avatar: String = "") {
    fun normalized() = copy(name = canonicalName(name), bio = bio.trim(), city = city.trim(), website = website.trim())
    fun payload(before: ProfileInput) = obj("name" to name, "bio" to bio, "city" to city, "website" to website).also {
        if (avatar != before.avatar) it.put("avatar", avatar)
    }
    fun validCity() = city.length <= 60 && !invalidSingleLine.containsMatchIn(city)
}

internal fun MainActivity.profileDetails(parent: LinearLayout, target: JSONObject) {
    val city = target.string("city").trim()
    if (city.isNotEmpty()) {
        val line = row()
        line.addView(icon(R.drawable.ui_world, muted), LinearLayout.LayoutParams(dp(16),dp(16)))
        line.flex(label(city,14,muted),7)
        parent.add(line, 9)
    }
    val site = target.string("website").trim()
    if (site.isEmpty() || !validPublicWebsite(site)) return
    val linkRow = row().apply {
        minimumHeight = dp(44)
        isFocusable = true
        contentDescription = "个人网站，$site"
        background = ripple(android.graphics.Color.TRANSPARENT,10)
        addView(icon(R.drawable.ui_link, green), LinearLayout.LayoutParams(dp(16),dp(16)))
        flex(label(site.removePrefix("https://"),14,green).apply {
            maxLines = 2; ellipsize = TextUtils.TruncateAt.END
            textDirection = View.TEXT_DIRECTION_LTR
        }, 7)
        setOnClickListener { openWebLink(site) }
    }
    parent.add(linkRow)
}

internal fun MainActivity.editProfile() {
    frame("编辑资料")
    val page = pageId
    val before = ProfileInput(me.string("name"), me.string("bio"), me.string("city"), me.string("website"), me.string("avatar")).normalized()
    var portrait = before.avatar
    val name = field("公开昵称",before.name,limit=40)
    val bio = field("介绍一下自己",before.bio,multiline=true,limit=300)
    val city = field("选填",before.city,limit=60)
    val website = field("https://example.com",before.website,limit=200).apply {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        imeOptions = EditorInfo.IME_ACTION_DONE
        textDirection = View.TEXT_DIRECTION_LTR
    }
    val all = listOf(name,bio,city,website)
    fun values() = ProfileInput(name.text.toString(),bio.text.toString(),city.text.toString(),website.text.toString(),portrait).normalized()
    val header = row().apply { pad(14); background = shape(secondary,18) }
    val avatar = FrameLayout(this)
    val avatarSize = avatarSide(56)
    header.addView(avatar, LinearLayout.LayoutParams(avatarSize,avatarSize))
    val headline = label(before.name,20,ink,true).apply { maxLines=2; ellipsize=TextUtils.TruncateAt.END }
    header.flex(col().apply {
        add(headline)
        add(label("更换头像",14,green,true),5)
    },14)
    body.add(header, 6)
    val status = label("",13,muted).apply { accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE }
    fun section(title: String, input: EditText, limit: Int) {
        val line = row()
        line.flex(label(title,15,ink,true))
        val count = label("",12,muted)
        line.addView(count)
        count.text = "${input.text.length} / $limit"
        input.observe { count.text = "${it.length} / $limit" }
        body.add(line,17)
        body.add(input,6)
    }
    section("昵称",name,40)
    body.add(status,5)
    section("个人简介",bio,300)
    body.add(linkEditor(bio))
    section("所在城市",city,60)
    section("个人网站",website,200)
    var checking = false
    var taken = false
    var saving = false
    var generation = 0
    var scheduled: Runnable? = null
    val danger = getColor(R.color.danger)
    fun hint(text: String, color: Int = muted) {
        status.text = text
        status.setTextColor(color)
        status.visibility = if (text.isBlank()) View.GONE else View.VISIBLE
    }
    lateinit var save: android.widget.Button
    fun update() {
        save.isEnabled = !saving && !checking && !taken && nicknameProblem(name.text.toString()) == null && values() != before
    }
    fun preview() {
        val candidate = canonicalName(name.text.toString())
        headline.text = candidate.ifBlank { "公开昵称" }
        avatar.removeAllViews()
        avatar.addView(userAvatar(candidate, portrait, 56), FrameLayout.LayoutParams(avatarSize,avatarSize))
    }
    header.editAvatarTarget {
        if (!saving) avatarDialog(canonicalName(name.text.toString()), portrait) {
            portrait = it
            preview()
            update()
        }
    }
    fun checkingName() {
        val current = ++generation
        scheduled?.let { name.removeCallbacks(it) }
        checking = false
        taken = false
        name.error = null
        val raw = name.text.toString()
        val candidate = canonicalName(raw)
        preview()
        val problem = nicknameProblem(raw)
        when {
            problem != null -> hint(problem,danger)
            candidate == before.name -> hint("")
            else -> {
                checking = true
                hint("正在检查昵称…")
                scheduled = Runnable check@{
                    if (generation != current || page != pageId || !name.isAttachedToWindow) return@check
                    task({ api.request("/me/name-availability?name=" + enc(candidate)).getBoolean("available") }, { available ->
                        if (current != generation) return@task
                        checking = false
                        taken = !available
                        if (available) hint("昵称可用",green) else hint(TAKEN,danger)
                        update()
                    }, {
                        if (current != generation) return@task
                        checking = false
                        hint("暂时无法检查，将在保存时重试。")
                        update()
                    })
                }.also { name.postDelayed(it,350L) }
            }
        }
        update()
    }
    save = button("保存资料",true) {
        if (saving || checking || taken) return@button
        val data = values()
        nicknameProblem(name.text.toString())?.let { name.error = it; name.requestFocus(); return@button }
        if (!data.validCity()) {
            city.error = "请填写单行城市名称"; city.requestFocus(); return@button
        }
        if (!validPublicWebsite(data.website)) {
            website.error = "请填写以 https:// 开头的完整网址"; website.requestFocus(); return@button
        }
        saving = true
        all.forEach { it.isEnabled = false }
        save.isEnabled = false
        save.text = "正在保存…"
        task({
            val user = api.request("/me", "PATCH", data.payload(before))
            if (data.avatar != before.avatar) user.requireAvatar(data.avatar) else user
        },{ user ->
            me = user
            profileLeave = null
            invalidate()
            toast("资料已保存")
            navigateBack()
        },{ error ->
            saving = false
            all.forEach { it.isEnabled = true }
            save.text = "保存资料"
            if (error is HttpFailure && error.code == "nickname_taken") {
                taken = true
                hint(TAKEN,danger)
                name.requestFocus()
                name.setSelection(name.length())
            } else toast(message(error))
            update()
        })
    }
    body.add(save,18)
    profileLeave = {
        when {
            saving -> true
            values() == before -> false
            else -> {
                confirm("放弃本次修改？","未保存的资料将丢失。","放弃修改") {
                    profileLeave = null
                    navigateBack()
                }
                true
            }
        }
    }
    name.observe { checkingName() }
    bio.observe { update() }
    city.observe { city.error = null; update() }
    website.observe { website.error = null; update() }
    checkingName()
}
