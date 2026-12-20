package com.example.catsdogs

import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

internal data class Attachment(
    val kind: String,
    val remoteId: String = "",
    val path: String = "",
    val thumbnail: String = "",
    val local: MediaDraft? = null,
    val poster: MediaDraft? = null,
    val aiLabel: String = "",
    val converted: Boolean = false,
    val checkedBeforeConversion: Boolean = false,
    val paragraph: Int? = null
) {
    val needsRemoval get() = aiLabel == "ai_generated" || (converted && !checkedBeforeConversion)
    fun json() = obj("kind" to kind, "id" to remoteId, "path" to path, "thumbnailPath" to thumbnail,
        "local" to local?.json(), "poster" to poster?.json(), "aiLabel" to aiLabel, "converted" to converted,
        "checkedBeforeConversion" to checkedBeforeConversion, "paragraph" to paragraph)

    companion object {
        fun read(row: JSONObject, restore: (JSONObject?) -> MediaDraft?) = Attachment(row.string("kind"), row.string("id"),
            row.string("path"), row.string("thumbnailPath"), restore(row.optJSONObject("local")),
            restore(row.optJSONObject("poster")), row.string("aiLabel"), row.optBoolean("converted"),
            row.optBoolean("checkedBeforeConversion"), row.optInt("paragraph", -1).takeIf { it >= 0 })
    }
}

internal fun JSONObject.hasProhibitedMedia(): Boolean {
    if (string("aiLabel") == "ai_generated") return true
    val media = optJSONArray("attachments") ?: return false
    return (0 until media.length()).any { media.optJSONObject(it)?.string("aiLabel") == "ai_generated" }
}

internal fun JSONObject.canEditPost() = string("originalId").isBlank() || !hasProhibitedMedia()

internal fun JSONObject.attachments(restore: (JSONObject?) -> MediaDraft? = { null }): MutableList<Attachment> {
    val array = optJSONArray("attachments") ?: JSONArray()
    return MutableList(array.length()) { Attachment.read(array.getJSONObject(it), restore) }
}

internal data class StudioDraft(
    val id: String = uid(),
    val postId: String = "",
    val version: Int = 0,
    val repost: Boolean = false,
    var text: String = "",
    var visibility: String = "public",
    var kind: String = "standard",
    var layout: String = "grid9",
    var placement: String = "after",
    val media: MutableList<Attachment> = mutableListOf(),
    var key: String = uid(),
    var changed: Long = System.currentTimeMillis(),
    var awaitingReceipt: Boolean = false,
    var beforeAI: String? = null,
    val deviceModel: String = if (postId.isEmpty()) androidModel() else "",
    var city: PostCity = PostCity(),
    val publishedAt: Long? = null,
    var beforeTranslation: String? = null,
    var articleTitle: String = "",
    var articleLead: String = "",
    var coverSelected: Boolean = false
) {
    val locationCity get() = city.name

    val characterLimit get() = if (kind == "long") 20000 else 3000
    val translationSource get() = beforeTranslation ?: text

    // The city may arrive while translating. Only a text revision should invalidate the result.
    var textRevision = 0
        private set

    fun editText(value: String) {
        textRevision++
        text = value
        beforeAI = null
        beforeTranslation = null
    }

    fun applyTranslation(expectedRevision: Int, translated: String): Boolean {
        if (awaitingReceipt || textRevision != expectedRevision || translated.isBlank() || translated == text ||
            translated == translationSource || translated.codePointCount(0, translated.length) > characterLimit) return false
        textRevision++
        beforeTranslation = translationSource
        beforeAI = null
        text = translated
        return true
    }

    fun undoTranslation() {
        if (!awaitingReceipt) beforeTranslation?.let { editText(it) }
    }

    fun applyWriting(original: String, first: Int, last: Int, replacement: String): Boolean {
        if (awaitingReceipt || text != original || first !in 0..last || last > original.length || replacement.isBlank()) return false
        val next = original.replaceRange(first, last, replacement)
        if (next == original || next.codePointCount(0, next.length) > characterLimit) return false
        textRevision++
        beforeTranslation = null
        beforeAI = original
        text = next
        return true
    }

    fun undoWriting() {
        beforeAI?.let { editText(it) }
    }

    fun noteRejection(index: Int) {
        if (index in media.indices) media[index] = media[index].copy(aiLabel = "ai_generated")
    }

    fun requiredChange(): String? {
        val index = media.indexOfFirst { it.needsRemoval }
        if (index < 0) return null
        val part = "第 " + (index + 1) + " 个附件"
        return if (media[index].aiLabel == "ai_generated") "${part}含 AI 生成内容，请移除或替换后再发布。"
            else "$part 来自旧版转换，无法检查原图来源。请移除后重新选择原图。"
    }

    val hasContent get() = text.isNotBlank() || media.isNotEmpty() || postId.isNotEmpty() ||
        articleTitle.isNotBlank() || articleLead.isNotBlank()
    fun json() = obj("id" to id, "postId" to postId, "version" to version, "repost" to repost,
        "text" to text, "visibility" to visibility, "kind" to kind, "layout" to layout, "placement" to placement,
        "attachments" to JSONArray(media.map { it.json() }), "requestId" to key, "changed" to changed, "awaitingReceipt" to awaitingReceipt, "beforeAI" to beforeAI,
        "deviceModel" to deviceModel, "locationCity" to locationCity, "cityAutomatic" to city.automatic,
        "publishedAt" to publishedAt, "beforeTranslation" to beforeTranslation,
        "articleTitle" to articleTitle, "articleLead" to articleLead, "coverSelected" to coverSelected)

    companion object {
        fun restore(row: JSONObject, lookup: (JSONObject?) -> MediaDraft?) = StudioDraft(row.getString("id"), row.string("postId"),
            row.optInt("version"), row.optBoolean("repost"), row.string("text"), row.string("visibility"),
            row.string("kind"), row.string("layout"), row.string("placement"), row.attachments(lookup),
            row.getString("requestId"), row.optLong("changed"), row.optBoolean("awaitingReceipt") || !row.isNull("pendingCost"),
            if (row.isNull("beforeAI")) null else row.getString("beforeAI"),
            if (!row.has("deviceModel") && row.string("postId").isEmpty()) androidModel() else originLabel(row.string("deviceModel")),
            PostCity.saved(row.string("locationCity"), row.optBoolean("cityAutomatic")),
            row.optLong("publishedAt").takeIf { it > 0 },
            row.string("beforeTranslation").takeIf { it.isNotBlank() },
            row.string("articleTitle"), row.string("articleLead"), row.optBoolean("coverSelected"))
    }
}

internal class DraftShelf(private val app: MainActivity) {
    var active: StudioDraft? = null
    fun scope(owner: String = app.me.string("id")): String {
        check(owner.isNotBlank())
        val digest = MessageDigest.getInstance("SHA-256").digest((BuildConfig.ENDPOINT + "|" + owner).toByteArray())
        return Base64.encodeToString(digest, Base64.URL_SAFE or Base64.NO_WRAP)
    }
    private fun prefix() = "studio." + scope() + "."
    fun moveLegacyEnvelope() {
        val envelope = app.vault.get("drafts")
        val draft = runCatching { JSONObject(envelope) }.getOrNull() ?: return
        val owner = draft.string("owner")
        if (owner.isBlank()) return
        val account = scope(owner)
        val photo = app.vault.get("draftPhoto")
        if (photo.isNotEmpty() && draft.string("photoRef").isNotBlank() &&
            runCatching { JSONObject(photo).string("id") }.getOrNull() == draft.string("photoRef")) {
            app.vault.set("draftPhoto." + account, photo)
        }
        app.vault.set("replyDraft." + account, envelope)
        app.vault.set("drafts", "")
        app.vault.set("draftPhoto", "")
    }
    fun migrateMedia(files: MediaFiles) {
        if (!files.hasLegacyFiles()) return
        val reply = runCatching { JSONObject(app.vault.get("replyDraft." + scope())) }.getOrNull()
        files.claimLegacy(reply?.optJSONObject("audio"))
        files.claimLegacy(reply?.optJSONObject("video"))
        app.vault.names(prefix()).forEach { key ->
            val parts = runCatching { JSONObject(app.vault.get(key)).optJSONArray("attachments") }.getOrNull()
            if (parts != null) for (i in 0 until parts.length()) {
                val item = parts.optJSONObject(i)
                files.claimLegacy(item?.optJSONObject("local"))
                files.claimLegacy(item?.optJSONObject("poster"))
            }
        }
    }
    fun clearAccount() {
        app.vault.names(prefix()).forEach { app.vault.set(it, "") }
        app.vault.set("replyDraft." + scope(), "")
        app.vault.set("draftPhoto." + scope(), "")
        app.vault.names("pendingRepost." + app.me.string("id") + ".").forEach { app.vault.set(it, "") }
    }
    fun saved(): List<StudioDraft> = app.vault.names(prefix()).mapNotNull { read(it) }.sortedByDescending { it.changed }
    private fun read(key: String) = runCatching { StudioDraft.restore(JSONObject(app.vault.get(key)), app.mediaFiles::restore) }.getOrNull()
    fun open(id: String): StudioDraft? = active?.takeIf { it.id == id } ?: read(prefix() + id)?.also { active = it }
    fun save(doc: StudioDraft, edited: Boolean = true, replacing: Attachment? = null) {
        if (edited) {
            doc.key = uid()
            doc.changed = System.currentTimeMillis()
        }
        val key = prefix() + doc.id
        val content = if (doc.hasContent || (doc.locationCity.isNotEmpty() && !doc.city.automatic) ||
            doc.kind != "standard" || doc.visibility != "public" || doc.layout != "grid9" || doc.placement != "after")
            doc.json().toString() else ""
        if (replacing?.local == null && replacing?.poster == null) app.vault.set(key, content)
        else if (app.vault.commit(key, content)) {
            app.mediaFiles.remove(replacing?.local)
            app.mediaFiles.remove(replacing?.poster)
        } else app.toast("草稿未写入磁盘，请检查存储空间。已保留原附件。")
    }
    fun discard(doc: StudioDraft) {
        app.vault.set(prefix() + doc.id, "")
        doc.media.forEach { item -> app.mediaFiles.remove(item.local); app.mediaFiles.remove(item.poster) }
        if (active?.id == doc.id) active = null
    }
}
