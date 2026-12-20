package com.example.catsdogs

import android.app.AlertDialog
import android.widget.Switch

internal fun MainActivity.aiAllowed(feature: String) = setting("aiEnabled") && setting(feature)

private fun MainActivity.preferenceSwitch(key: String, title: String, enabled: Boolean = true, change: () -> Unit = {}) {
    val toggle = Switch(this).apply {
        text = title; setTextColor(if (enabled) ink else muted); minHeight = dp(52)
        isChecked = setting(key); isEnabled = enabled
        setOnCheckedChangeListener { _, on -> setSetting(key, on); change() }
    }
    body.add(toggle, 4)
}

internal fun MainActivity.settingsPage() {
    frame("设置")
    fun section(title: String) {
        body.add(label(title,14,muted,true).apply { isAccessibilityHeading = true },16)
    }
    section("个人与隐私")
    body.add(entry("编辑资料") { go(Route("profile")) })
    body.add(entry("账号与隐私") { go(Route("privacy")) })
    body.add(entry("黑名单") { go(Route("blocks")) })
    body.add(entry("互动通知") { go(Route("notices")) })
    section("使用偏好")
    body.add(entry("AI 与语言") { go(Route("aiSettings")) })
    body.add(cities.controls(settingsOnly = true), 6)
    preferenceSwitch("motion", "猫猫赞与狗狗赞动画")
    section("存储")
    storageSettings()
    section("帮助与关于")
    body.add(entry("帮助与反馈") { go(Route("support")) })
    body.add(entry("关于 cats&dogs") { go(Route("about")) })
}

internal fun MainActivity.aboutPage() {
    frame("关于 cats&dogs")
    val mark = col()
    mark.addBrandMark()
    mark.add(label("cats&dogs",22,ink,true).apply { gravity=android.view.Gravity.CENTER },12)
    mark.add(label("版本 " + BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")",14,muted)
        .apply { gravity=android.view.Gravity.CENTER },6)
    body.add(mark, 8)
    for (policy in CommunityPolicy.entries) body.add(entry(policy.title){ readPolicy(policy) },10)
    body.add(entry("帮助与反馈") { go(Route("support")) })
}

internal fun MainActivity.aiSettingsPage() {
    frame("AI 与语言")
    val enabled = setting("aiEnabled")
    val translation = aiAllowed("aiTranslation")
    fun update() { inlineLanguage.reset(); languageTools.close(); reload() }
    preferenceSwitch("aiEnabled", "启用设备端 AI") { update() }
    preferenceSwitch("aiWriting", "写作辅助", enabled) { update() }
    preferenceSwitch("aiTranslation", "编辑和阅读翻译", enabled) { update() }
    preferenceSwitch("autoTranslate", "自动显示译文", translation) { update() }
    preferenceSwitch("aiTranscription", "语音转写", enabled) { update() }
    body.add(label("关闭辅助后仍会检查并禁止发布 AI 生成的图片和视频。",14,muted),8)
    body.add(label("写作辅助使用 Google AICore。翻译语言包经确认后在 Wi-Fi 下下载。", 14, muted), 8)
    body.add(entry("关于 Google 翻译") {
        val message = "Google Translate 提供设备端机器翻译。Google ML Kit 会向 Google 报告 SDK 的使用及性能统计。输入文字和翻译结果在设备上处理。\n\n本服务可能含 Google 提供的译文。Google 对译文不作任何明示或暗示担保，包括准确性、可靠性、适销性、特定用途适用性以及不侵权。"
        dialog(AlertDialog.Builder(this).setTitle("关于 Google 翻译").setMessage(message)
            .setNeutralButton("官方说明") { _, _ ->
                openWebLink("https://docs.cloud.google.com/translate/attribution#disclaimer")
            }.setPositiveButton("知道了", null).create())
    })
    if (!translation) return
    body.add(entry("始终显示原文的语言"){
        val languages=originalLanguages().sorted()
        if(languages.isEmpty()) {
            dialog(AlertDialog.Builder(this).setTitle("始终显示原文的语言").setMessage("暂未设置。在外语帖子或评论旁的翻译选项中可添加语言。").setPositiveButton("好",null).create())
        } else {
            val names=languages.map { java.util.Locale.forLanguageTag(it).getDisplayLanguage(java.util.Locale.SIMPLIFIED_CHINESE) }
            val selected=languages.toMutableSet()
            dialog(AlertDialog.Builder(this).setTitle("勾选始终显示原文的语言")
                .setMultiChoiceItems(names.toTypedArray(),BooleanArray(names.size){true}) { _,i,on->if(on) selected.add(languages[i]) else selected.remove(languages[i]) }
                .setNegativeButton("取消",null).setPositiveButton("保存"){_,_->saveOriginalLanguages(selected)}.create())
        }
    },4)
}
