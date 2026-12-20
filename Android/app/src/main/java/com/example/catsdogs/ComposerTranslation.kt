package com.example.catsdogs

import android.app.AlertDialog
import android.view.View
import android.view.WindowManager
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.LinearLayout
import com.google.mlkit.nl.translate.TranslateLanguage
import java.text.Collator
import java.util.Locale

internal data class ComposerLanguage(val code: String) {
    val name = translationLanguageName(code)
    private val native = Locale.forLanguageTag(code).let { it.getDisplayLanguage(it) }
    private val english = Locale.forLanguageTag(code).getDisplayLanguage(Locale.ENGLISH)
    val label = if (native.equals(name, ignoreCase = true)) name else "$name · $native"
    fun matches(query: String) = listOf(label, code, english).any { it.contains(query.trim(), ignoreCase = true) }
}

internal fun composerLanguages(systemTag: String): List<ComposerLanguage> {
    val common = listOfNotNull("en", "zh", "ar", translationLanguage(systemTag), "fr", "es", "de", "ja", "ko", "pt", "ru", "tr")
    val order = Collator.getInstance(Locale.SIMPLIFIED_CHINESE)
    return TranslateLanguage.getAllLanguages().map(::ComposerLanguage).sortedWith(
        compareBy<ComposerLanguage> { common.indexOf(it.code).takeIf { index -> index >= 0 } ?: common.size }
            .thenComparator { a, b -> order.compare(a.name, b.name) })
}

private fun MainActivity.pickTranslationTarget(current: String, onPick: (String) -> Unit) {
    val languages = composerLanguages(resources.configuration.locales[0].toLanguageTag())
    val search = field("搜索语言", limit = 64).apply { isSaveEnabled = false }
    val empty = label("未找到匹配的语言", 14, muted).apply { visibility = View.GONE }
    val header = col().apply {
        pad(20, 12)
        add(label("目标语言", 19, ink, true))
        add(search, 12)
        add(empty, 8)
    }
    var visible = languages
    val choices = ArrayAdapter(this, android.R.layout.simple_list_item_single_choice, ArrayList(visible.map { it.label }))
    val picker = AlertDialog.Builder(this).setCustomTitle(header)
        .setSingleChoiceItems(choices, visible.indexOfFirst { it.code == current }) { dialog, index ->
            dialog.dismiss()
            visible.getOrNull(index)?.let { onPick(it.code) }
        }
        .setNegativeButton("取消", null).create()
    picker.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN)
    dialog(picker)
    // AlertDialog only checks the custom content view for text inputs, not the title.
    picker.window?.clearFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
    search.observe { query ->
        visible = languages.filter { it.matches(query) }
        empty.visibility = if (visible.isEmpty()) View.VISIBLE else View.GONE
        choices.setNotifyOnChange(false)
        choices.clear()
        choices.addAll(visible.map { it.label })
        choices.notifyDataSetChanged()
        picker.listView.clearChoices()
        visible.indexOfFirst { it.code == current }.takeIf { it >= 0 }?.let { picker.listView.setItemChecked(it, true) }
        picker.listView.setSelection(0)
    }
}

internal fun MainActivity.translationControls(row: LinearLayout, doc: StudioDraft, input: EditText) {
    if (!aiAllowed("aiTranslation")) return
    val page = pageId
    val account = me.string("id")
    fun current() = foreground && !isFinishing && !isDestroyed && page == pageId && input.isAttachedToWindow &&
        route == Route("compose", doc.id) && shelf.active === doc && me.string("id") == account &&
        !doc.awaitingReceipt && submittingDraft != doc.id && aiAllowed("aiTranslation")

    val picker = link("") {}
    fun showLanguage() {
        val name = translationLanguageName(composerTarget)
        picker.text = "$name ▾"
        picker.contentDescription = "选择目标语言，当前为$name"
    }
    showLanguage()
    picker.setOnClickListener {
        pickTranslationTarget(composerTarget) { code ->
            if (!current()) return@pickTranslationTarget
            composerTarget = code
            showLanguage()
            if (doc.text.isNotBlank()) translateDraft(doc, code, ::current)
        }
    }
    row.flex(picker)
    row.flex(link("一键翻译") { translateDraft(doc, composerTarget, ::current) })
}

private fun MainActivity.translateDraft(doc: StudioDraft, target: String, current: () -> Boolean) {
    val revision = doc.textRevision
    val source = doc.translationSource
    if (postLiterals.replace(source, "").none(Char::isLetter)) {
        toast("请先输入需要翻译的正文")
        return
    }
    fun valid() = current() && doc.textRevision == revision && composerTarget == target
    fun run(approved: NeedsTranslationPack? = null) {
        if (!valid()) return
        val progress = AlertDialog.Builder(this)
            .setTitle("翻译为" + translationLanguageName(target))
            .setMessage(if (approved == null) R.string.ai_translation_preparing else R.string.ai_translation_downloading)
            .setNegativeButton("取消", null).create()
        val job = Thread {
            val result = runCatching { translateOnDevice(source, target, approved?.language, approved != null) }
            runOnUiThread {
                if (!progress.isShowing) return@runOnUiThread
                progress.dismiss()
                if (!valid()) return@runOnUiThread
                result.fold({ translated ->
                    when {
                        translationLanguage(translated.language) == target ->
                            toast("原文已经是" + translationLanguageName(target))
                        translated.text == doc.text || translated.text == source -> toast("没有需要替换的内容")
                        !doc.applyTranslation(revision, translated.text) ->
                            toast("译文超过${doc.characterLimit}字，未修改草稿")
                        else -> {
                            shelf.save(doc)
                            reload()
                        }
                    }
                }, { error ->
                    when (error) {
                        is NeedsTranslationPack -> confirmTranslationDownload(error) { run(error) }
                        is NoTranslation -> toast("无法识别或暂不支持原文语言，请输入完整的句子")
                        else -> toast("本机翻译暂不可用，草稿已保留。请稍后重试")
                    }
                })
            }
        }
        val cancel: () -> Unit = { progress.dismiss() }
        dialog(progress) {
            job.interrupt()
            if (cancelWriting === cancel) cancelWriting = null
        }
        cancelWriting = cancel
        job.start()
    }
    run()
}
