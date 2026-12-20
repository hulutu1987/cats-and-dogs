package com.example.catsdogs

import android.text.format.Formatter
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption

/** Only disposable playback files, share cards and camera captures. Encrypted drafts and Vault are out of scope. */
internal class StorageCache(private val root: File) {
    private fun files(): List<File> = listOf("media-playback", "post-camera", "post-share-cards").flatMap { name ->
        val folder = File(root,name)
        if (!Files.isDirectory(folder.toPath(), LinkOption.NOFOLLOW_LINKS)) emptyList()
        else folder.listFiles().orEmpty().filter {
            Files.isRegularFile(it.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                if (name == "media-playback") it.name.startsWith("local-")
                else it.name.matches(Regex("[a-f0-9-]{36}\\.jpg"))
        }
    }

    fun size(): Long = files().sumOf { it.length() }
    fun clear(): Long {
        files().forEach { it.delete() }
        return size()
    }
}

internal fun MainActivity.storageSettings() {
    val cache = StorageCache(cacheDir)
    val state = label("正在计算…",14,muted).apply {
        accessibilityLiveRegion = android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    fun refresh(size: Long) {
        val memory = cachedImageBytes()
        state.text = "临时文件 " + Formatter.formatShortFileSize(this,size) +
            "   ·   图片内存 " + Formatter.formatShortFileSize(this,memory)
    }
    var cleaning = false
    body.add(entry("清理缓存") {
        if (cleaning) return@entry
        confirm("清理缓存？","清除图片、临时媒体和翻译缓存。登录状态、草稿、个人设置与下载的语言包会保留。","清理") {
            if (voiceCapture.recording || pendingCamera != null || acceptedMedia != null ||
                importBusy || voiceImport != null || submittingDraft != null) {
                toast("请先完成正在进行的录制、导入或发布。")
                return@confirm
            }
            cleaning = true
            state.text = "正在清理…"
            clearContentCache()
            task({ cache.clear() }, { remaining ->
                cleaning = false
                refresh(remaining)
                toast(if (remaining == 0L) "已清理缓存" else "部分临时文件未清除，请稍后重试")
            }, { cleaning = false; state.text = "清理未完成，请重试" })
        }
    })
    body.add(state,7)
    task({ cache.size() }, { if (!cleaning) refresh(it) }, { state.text = "暂时无法读取缓存大小" })
}
