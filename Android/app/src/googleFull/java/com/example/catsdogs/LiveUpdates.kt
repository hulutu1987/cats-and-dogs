package com.example.catsdogs

import org.json.JSONObject
import java.io.IOException

private val indexRoots = setOf("limits", "names", "handles", "blocks", "receipts")

/** Only application indexes may accompany an event. Never let a dynamic key overwrite an event or media. */
internal fun validIndexPath(path: String): Boolean {
    val segments = path.split('/')
    return segments.size in 2..32 && segments.first() in indexRoots && segments.all { part ->
        part.isNotBlank() && part.toByteArray().size <= 768 &&
            part.none { it.code < 32 || it.code == 127 || it in ".#$[]" }
    }
}

/** An attachment can be written only into its own new event's declared media slot. */
internal fun gallerySlot(path: String, id: String): Int? {
    if (!id.matches(Regex("[1-9][0-9]{15}"))) return null
    val slot = path.lastOrNull()?.digitToIntOrNull() ?: return null
    return slot.takeIf { it in 0..8 && path == "gallery/$id/$it" }
}

internal fun atomicEventPatch(
    id: String, event: JSONObject, blob: String, indexes: JSONObject?
): String {
    if (blob.length > 699052) throw HttpFailure(413, "公网测试附件超过 512 KB。")
    val patch = obj("events/$id" to event)
    if (blob.isNotEmpty()) patch.put("media/$id", blob)
    indexes?.keys()?.forEach { path ->
        val slot = gallerySlot(path, id)
        if (slot != null) {
            val payload = indexes.get(path) as? String ?: throw IOException("附件无效。")
            if (event.string("op") !in setOf("post", "edit") ||
                event.string("m$slot") !in setOf("image", "video")) throw IOException("附件位置无效。")
            val padding = if (payload.endsWith("==")) 2 else if (payload.endsWith("=")) 1 else 0
            if (payload.isEmpty() || payload.length % 4 != 0 || payload.length / 4 * 3 - padding > 524288)
                throw HttpFailure(413, "公网测试每件附件最大 512 KiB。")
        } else if (!validIndexPath(path)) throw IOException("无法提交，索引路径无效。")
        // JSONObject.NULL, unlike Kotlin null, must survive as a removal in Firebase's multi-path patch.
        patch.put(path, indexes.get(path))
    }
    return patch.toString()
}

internal fun rejectedCommit(op: String, hasImage: Boolean): HttpFailure = when {
    op == "profile" -> HttpFailure(409, "昵称已被使用或暂不可用，请换一个昵称。", "nickname_taken")
    hasImage -> HttpFailure(403, "请检查发布次数，并确认每件图片和视频已通过预审。", "media_review_required")
    op == "post" || op == "repost" ->
        HttpFailure(429, "可用发布次数已变化，请查看剩余次数后重试。", "quota_exhausted")
    op == "block" -> HttpFailure(403, "黑名单已变化，请刷新后重试。")
    else -> HttpFailure(403, "当前账号无权提交此内容。")
}
