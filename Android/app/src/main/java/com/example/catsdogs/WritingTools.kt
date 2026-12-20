package com.example.catsdogs

import android.app.AlertDialog
import android.content.Context
import android.widget.EditText
import android.widget.ScrollView
import com.google.mlkit.genai.common.DownloadCallback
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.common.GenAiException
import com.google.mlkit.genai.proofreading.*
import com.google.mlkit.genai.rewriting.*
import java.util.Locale
import java.util.concurrent.TimeUnit

private enum class WritingMode(val title: String) { PROOFREAD("校对"), POLISH("润色"), REWRITE("改写") }
private class DownloadNeeded : Exception()
private class WritingIssue(message: String) : Exception(message)

private fun languageCode(tag: String?) = when (tag?.let { Locale.forLanguageTag(it).language }) {
    "en" -> ProofreaderOptions.Language.ENGLISH to RewriterOptions.Language.ENGLISH
    "de" -> ProofreaderOptions.Language.GERMAN to RewriterOptions.Language.GERMAN
    "fr" -> ProofreaderOptions.Language.FRENCH to RewriterOptions.Language.FRENCH
    "it" -> ProofreaderOptions.Language.ITALIAN to RewriterOptions.Language.ITALIAN
    "ja" -> ProofreaderOptions.Language.JAPANESE to RewriterOptions.Language.JAPANESE
    "ko" -> ProofreaderOptions.Language.KOREAN to RewriterOptions.Language.KOREAN
    "es" -> ProofreaderOptions.Language.SPANISH to RewriterOptions.Language.SPANISH
    "zh" -> throw WritingIssue("Google 端侧校对和改写目前不支持中文。你可以继续手动编辑。")
    null -> throw WritingIssue("无法识别这段文字的语言，请选中较完整的一句话再试。")
    else -> throw WritingIssue("Google 写作工具暂不支持这段文字的语言。可用语言为英语、日语、韩语、德语、法语、意大利语和西班牙语。")
}

private fun writingFailure(error: Throwable): String {
    if (error is WritingIssue) return error.message.orEmpty()
    val code = generateSequence(error) { it.cause }.filterIsInstance<GenAiException>().firstOrNull()?.errorCode
    return when (code) {
        GenAiException.ErrorCode.REQUEST_TOO_LARGE -> "这段文字超过了系统模型的输入限制，请选取较短的一段。"
        GenAiException.ErrorCode.REQUEST_TOO_SMALL -> "文字太短，请选中较完整的一句话。"
        GenAiException.ErrorCode.BUSY -> "系统写作工具正在处理其他任务，请稍后重试。"
        GenAiException.ErrorCode.NOT_ENOUGH_DISK_SPACE -> "本机可用空间不足，系统无法准备写作模型。"
        else -> "本机 Google AICore 暂时无法完成此操作。请确认设备支持该功能并已更新系统服务。"
    }
}

private fun onDeviceWriting(context: Context, mode: WritingMode, source: String, allowDownload: Boolean): String {
    val (proofLang, rewriteLang) = languageCode(localLanguage(source))
    val proof = if (mode == WritingMode.PROOFREAD) Proofreading.getClient(ProofreaderOptions.builder(context)
        .setInputType(ProofreaderOptions.InputType.KEYBOARD).setLanguage(proofLang).build()) else null
    val rewrite = if (proof == null) Rewriting.getClient(RewriterOptions.builder(context)
        .setLanguage(rewriteLang).setOutputType(if (mode == WritingMode.POLISH) RewriterOptions.OutputType.PROFESSIONAL else RewriterOptions.OutputType.REPHRASE).build()) else null
    fun status() = (proof?.checkFeatureStatus() ?: rewrite!!.checkFeatureStatus()).get(20, TimeUnit.SECONDS)
    try {
        when (status()) {
            FeatureStatus.DOWNLOADING -> throw WritingIssue("系统正在准备 AI 模型，下载完成后可再试。")
            FeatureStatus.DOWNLOADABLE -> {
                if (!allowDownload) throw DownloadNeeded()
                val callback = object : DownloadCallback {
                    override fun onDownloadStarted(bytesToDownload: Long) {}
                    override fun onDownloadProgress(totalBytesDownloaded: Long) {}
                    override fun onDownloadCompleted() {}
                    override fun onDownloadFailed(e: GenAiException) {}
                }
                val download = proof?.downloadFeature(callback) ?: rewrite!!.downloadFeature(callback)
                download.get(10, TimeUnit.MINUTES)
                if (status() != FeatureStatus.AVAILABLE) throw WritingIssue("系统模型尚未就绪，稍后可重试。")
            }
            FeatureStatus.AVAILABLE -> Unit
            else -> throw WritingIssue("此设备上的 Google AICore 不支持当前写作功能或语言。")
        }
        return transformPostText(source) { input ->
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            val suggestion = if (proof != null)
                proof.runInference(ProofreadingRequest.builder(input).build()).get(50, TimeUnit.SECONDS).results.firstOrNull()?.text
            else rewrite!!.runInference(RewritingRequest.builder(input).build()).get(50, TimeUnit.SECONDS).results.firstOrNull()?.text
            if (suggestion.isNullOrBlank()) throw WritingIssue("设备没有返回可应用的建议。")
            if (postLiterals.containsMatchIn(suggestion.trim())) throw WritingIssue("建议更改了排版或话题，请选中一段纯文字后再试。")
            suggestion
        }
    } finally { proof?.close(); rewrite?.close() }
}

internal fun MainActivity.writingOptions(doc: StudioDraft, input: EditText) {
    if (!aiAllowed("aiWriting")) return
    val full = input.text.toString()
    val a = minOf(input.selectionStart, input.selectionEnd).coerceAtLeast(0)
    val b = maxOf(input.selectionStart, input.selectionEnd).coerceAtLeast(0)
    val first = if (a == b) 0 else a
    val last = if (a == b) full.length else b
    val excerpt = full.substring(first, last)
    if (postLiterals.replace(excerpt, "").isBlank()) { toast("请输入或选中需要优化的文字"); return }
    if (excerpt.codePointCount(0, excerpt.length) > 650) { toast("请选中较短的一段文字，再使用系统写作工具"); return }
    if (postLiterals.findAll(full).any { first in (it.range.first + 1)..it.range.last || last in (it.range.first + 1)..it.range.last }) {
        toast("请选中完整的话题、链接或排版标记之外的正文"); return
    }
    val session = api.token
    fun current() = !isDestroyed && foreground && api.token == session && route == Route("compose", doc.id) &&
        doc.text == full && aiAllowed("aiWriting") && !doc.awaitingReceipt
    fun showIssue(message: String) {
        dialog(AlertDialog.Builder(this).setTitle("写作辅助").setMessage(message).setPositiveButton("继续编辑", null).create())
    }
    fun run(mode: WritingMode, allowDownload: Boolean) {
        if (!current()) return
        val progress = AlertDialog.Builder(this).setTitle(mode.title)
            .setMessage(if (allowDownload) "正在由 Google AICore 准备本机模型…" else "正在检查本机支持并准备建议…")
            .setNegativeButton("取消", null).create()
        lateinit var job: Thread
        job = Thread {
            val result = runCatching { onDeviceWriting(applicationContext, mode, excerpt, allowDownload) }
            runOnUiThread {
                if (!progress.isShowing || !current()) return@runOnUiThread
                progress.dismiss()
                result.fold({ suggestion ->
                    if (suggestion == excerpt) { showIssue("这段文字没有需要应用的修改。"); return@fold }
                    val box = col().apply { pad(20, 12) }
                    box.add(label("原文", 14, muted, true)); box.add(label("", 16).apply { text = stickerText(excerpt) }, 4)
                    box.add(label("建议", 14, muted, true), 16); box.add(label("", 16).apply { text = stickerText(suggestion) }, 4)
                    val scroll = ScrollView(this); scroll.addView(box)
                    dialog(AlertDialog.Builder(this).setTitle(mode.title + "预览").setView(scroll)
                        .setNegativeButton("保留原文", null).setPositiveButton("应用建议") { _, _ ->
                            if (!current()) return@setPositiveButton
                            if (!doc.applyWriting(full, first, last, suggestion)) {
                                toast("建议已过期或超出了本篇字数限制"); return@setPositiveButton
                            }
                            shelf.save(doc); reload()
                        }.create())
                }, { error ->
                    if (error is DownloadNeeded) {
                        confirm("下载系统写作模型？", "Google AICore 将下载所需模型，可能使用移动网络。文字在本机处理。", "下载模型") { run(mode, true) }
                    } else showIssue(writingFailure(error))
                })
            }
        }
        dialog(progress) { job.interrupt(); cancelWriting = null }
        cancelWriting = { progress.dismiss() }
        job.start()
    }
    dialog(AlertDialog.Builder(this).setTitle("写作辅助")
        .setItems(WritingMode.entries.map { it.title }.toTypedArray()) { _, i -> run(WritingMode.entries[i], false) }
        .setNegativeButton("取消", null).create())
}
