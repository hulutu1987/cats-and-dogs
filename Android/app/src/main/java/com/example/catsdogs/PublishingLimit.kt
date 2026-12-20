package com.example.catsdogs

import android.app.AlertDialog
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import org.json.JSONObject

/** A publication consumes one slot of its kind; existing posts keep their kind and slot. */
internal enum class PostType(val key:String, val label:String, val period:String, val window:String, val limit:Int) {
    SHORT("standard","短动态","day","今日",3),
    LONG("long","长篇","week","本周",1);

    companion object {
        fun from(key: String) = entries.firstOrNull { it.key == key }
            ?: throw IOException("无法识别贴文类型，请重新打开。")
    }
}

internal data class PublishingLimit(
    val type: PostType, val remaining: Int, val resetAt: Long, private val allowed: Boolean
) {
    init {
        if (remaining !in 0..type.limit || resetAt !in 1L..253402300799L)
            throw IOException("发布次数暂时不可用，请稍后重试。")
    }

    fun canSubmit(editing: Boolean) = allowed && (editing || remaining > 0)

    fun resets(zone: ZoneId = ZoneId.systemDefault()): String =
        DateTimeFormatter.ofPattern("M月d日 HH:mm",Locale.SIMPLIFIED_CHINESE)
            .withZone(zone).format(Instant.ofEpochSecond(resetAt))

    fun confirmation(editing: Boolean, repost: Boolean = false): String = when {
        editing -> "修改已发布的贴文不会占用发布次数。"
        repost -> "转发占用 1 次短动态，今日还可发布 ${remaining} 次。"
        else -> "${type.window}还可发布 ${type.label} ${remaining} 篇。"
    }
}

internal fun MainActivity.publishingLimit(type: PostType, doc: StudioDraft? = null): PublishingLimit {
    val result = api.request("/posts/quote","POST",obj("kind" to type.key).apply {
        if (doc != null && doc.postId.isNotEmpty()) { put("postId",doc.postId); put("version",doc.version) }
    })
    if (result.string("kind") != type.key || result.string("period") != type.period ||
        result.optInt("limit") != type.limit) throw IOException("服务尚未更新发布规则，请稍后重试。")
    return PublishingLimit(type, result.getInt("remaining"), result.getLong("resetAt"), result.getBoolean("allowed"))
}

internal fun MainActivity.limitReached(limit: PublishingLimit, saved: Boolean) {
    val note = if (saved) "草稿已保留。" else "转发也计入短动态次数。"
    dialog(AlertDialog.Builder(this).setTitle("${limit.type.window}${limit.type.label}次数已用完")
        .setMessage(note + "\n\n${limit.resets()} 恢复发布（当地时间）。")
        .setPositiveButton("知道了", null).create())
}

internal fun MainActivity.mountPostingLimits() {
    val holder = card()
    body.add(holder, 6)
    val page = pageId
    fun load() {
        if (page != pageId || route.page != "studio") return
        task({ PostType.entries.map { publishingLimit(it) } },{ limits ->
            holder.removeAllViews()
            limits.forEachIndexed { index, q ->
                if (index > 0) holder.divider()
                val heading = row()
                heading.flex(label(q.type.label, 16, ink, true))
                heading.addView(label("${q.type.window}剩余 ${q.remaining} / ${q.type.limit}", 15, if (q.remaining == 0) muted else green, true))
                holder.add(heading, if (index == 0) 0 else 12)
                holder.add(label("${q.resets()} 重置", 13, muted).apply { setPadding(0,0,0,dp(if (index == 0) 12 else 0)) }, 5)
            }
            val wait = (limits.minOf { it.resetAt } * 1000L - System.currentTimeMillis() + 1000).coerceAtLeast(30_000L)
            val refresh = Runnable { if (holder.isAttachedToWindow && foreground && pageId == page) load() }
            holder.postDelayed(refresh, wait)
            holder.addOnAttachStateChangeListener(object:android.view.View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: android.view.View) {}
                override fun onViewDetachedFromWindow(v: android.view.View) {
                    holder.removeCallbacks(refresh)
                    holder.removeOnAttachStateChangeListener(this)
                }
            })
        }, { e ->
            holder.removeAllViews()
            holder.add(label(message(e), 14, muted))
            holder.add(link("重试") { holder.removeAllViews(); load() })
        })
    }
    holder.add(label("正在读取发布次数…",15,muted))
    body.add(label("转发计入短动态，未用次数不累计。时间按本地显示。",13,muted),8)
    load()
}
