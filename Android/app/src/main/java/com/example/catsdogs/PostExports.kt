package com.example.catsdogs

import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.time.Instant
import java.util.concurrent.atomic.AtomicBoolean

/** Reposts carry the root post's attachments. A missing root identity never grants ownership. */
internal data class PostMediaSource(
    val post: String, val original: String, val author: String, val name: String, val seconds: Long
) {
    val date: String get() = if (seconds in 1..253402300799L)
        postOriginLine("", "", Instant.ofEpochSecond(seconds)) else ""
    val attributed get() = post.isNotBlank() && original.isNotBlank() && author.isNotBlank() &&
        name.isNotBlank() && date.isNotBlank()

    fun asset(part: Attachment): PublishedAsset? {
        if (!attributed || part.local != null || part.kind !in setOf("image", "video") ||
            !part.path.startsWith("/v1/media/")) return null
        return PublishedAsset(this, part.kind, part.path, part.remoteId)
    }
}

internal fun JSONObject.mediaSource(): PostMediaSource {
    val id = string("id")
    val original = string("originalId")
    return if (original.isNotBlank()) {
        PostMediaSource(id, original, string("originalAuthorId"), string("originalAuthorName"), optLong("originalCreatedAt"))
    } else {
        PostMediaSource(id, id, string("authorId"), string("authorName"), optLong("createdAt"))
    }
}

internal fun JSONObject.postMedia(restore: (JSONObject?) -> MediaDraft? = { null }): List<Attachment> =
    attachments(restore).ifEmpty {
        val video = string("videoPath")
        val path = video.ifBlank { string("imagePath") }
        if (path.isBlank()) emptyList()
        else listOf(Attachment(if (video.isBlank()) "image" else "video", "legacy", path, string("thumbnailPath")))
    }

internal data class PublishedAsset(val source: PostMediaSource, val kind: String, val path: String, val id: String) {
    fun permits(viewer: String, watermarked: Boolean): Boolean {
        if (viewer.isBlank() || !source.attributed) return false
        return when (kind) {
            "image" -> watermarked || source.author == viewer
            "video" -> !watermarked && source.author == viewer
            else -> false
        }
    }

    fun canSaveVideo(viewer: String) = kind == "video" && permits(viewer, false)

    fun revalidate(api: Api, viewer: String, watermarked: Boolean) {
        if (!permits(viewer, watermarked)) throw IOException("此媒体不可下载")
        val post = api.request("/posts/" + enc(source.post))
        val current = post.mediaSource()
        if (current != source || post.postMedia().none { current.asset(it) == this }) {
            throw IOException("附件已变更，请重新打开帖子")
        }
    }
}

internal enum class DownloadFormat(val mime: String, val extension: String) {
    JPEG("image/jpeg", "jpg"), PNG("image/png", "png"), MP4("video/mp4", "mp4"), MOV("video/quicktime", "mov");
    val video get() = this == MP4 || this == MOV

    companion object {
        fun identify(header: ByteArray, video: Boolean): DownloadFormat {
            if (header.size >= 12) {
                if (video && String(header, 4, 4, Charsets.US_ASCII) == "ftyp") {
                    return if (String(header, 8, 4, Charsets.US_ASCII) == "qt  ") MOV else MP4
                }
                if (!video) {
                    if (header[0] == 0xff.toByte() && header[1] == 0xd8.toByte() && header[2] == 0xff.toByte()) return JPEG
                    if (header.copyOf(8).contentEquals(byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10))) return PNG
                }
            }
            throw IOException("媒体格式不支持下载")
        }
    }
}

private data class PreparedDownload(val file: File, val format: DownloadFormat, val session: String) {
    val name = "catsdogs-" + uid() + "." + format.extension
}

internal class PostExports(private val app: MainActivity) {
    companion object { const val CREATE_FILE = 4926 }
    private val busy = AtomicBoolean()
    private var pending: PreparedDownload? = null

    fun save(asset: PublishedAsset, watermarked: Boolean) {
        val viewer = app.me.string("id")
        val session = app.api.token
        if (!app.foreground || session.isBlank() || !asset.permits(viewer, watermarked)) return
        if (pending != null || !busy.compareAndSet(false, true)) {
            app.toast("正在保存，请稍候")
            return
        }
        app.toast(if (asset.kind == "video") "正在下载视频…" else "正在保存图片…")
        app.task({
            try {
                val file = app.mediaFiles.temporary(".export")
                var retained = false
                try {
                    asset.revalidate(app.api, viewer, watermarked)
                    val format = if (asset.kind == "video") {
                        app.api.copyMedia(asset.path, file, VIDEO_LIMIT)
                        val header = file.inputStream().buffered().use { input ->
                            ByteArray(12).also { java.io.DataInputStream(input).readFully(it) }
                        }
                        DownloadFormat.identify(header, true)
                    } else {
                        val bytes = app.api.imageBytes(asset.path, session)
                        val type = DownloadFormat.identify(bytes, false)
                        if (watermarked) writeMarkedPhoto(file, bytes, asset.source, type)
                        else file.writeBytes(bytes)
                        type
                    }
                    // Never export a private playback file or use cached thumbnails for downloads.
                    asset.revalidate(app.api, viewer, watermarked)
                    val output = PreparedDownload(file, format, session)
                    if (app.api.token != session) throw IOException("账号已切换")
                    if (Build.VERSION.SDK_INT >= 29) {
                        saveToAlbum(output)
                        null
                    } else {
                        retained = true
                        output
                    }
                } finally {
                    if (!retained) file.delete()
                }
            } finally { busy.set(false) }
        }, { doc ->
            if (doc == null) app.toast("已保存到相册")
            else if (app.foreground) chooseDestination(doc) else doc.file.delete()
        })
    }

    @androidx.annotation.RequiresApi(29)
    private fun saveToAlbum(doc: PreparedDownload) {
        val resolver = app.contentResolver
        val uri = if (doc.format.video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val directory = if (doc.format.video) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, doc.name)
            put(MediaStore.MediaColumns.MIME_TYPE, doc.format.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, "$directory/cats&dogs")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val entry = resolver.insert(uri, values) ?: throw IOException("无法在相册创建文件")
        try {
            write(doc, entry)
            if (doc.session != app.api.token) throw IOException("账号已切换")
            val publish = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            if (resolver.update(entry, publish, null, null) != 1) throw IOException("相册保存失败")
        } catch (error: Throwable) {
            runCatching { resolver.delete(entry, null, null) }
            throw error
        }
    }

    private fun write(doc: PreparedDownload, uri: Uri) {
        if (doc.session != app.api.token) throw IOException("账号已切换")
        val stream = app.contentResolver.openOutputStream(uri, "w") ?: throw IOException("无法写入文件")
        val copied = stream.use { output -> doc.file.inputStream().use { it.copyTo(output) } }
        if (copied == 0L || copied != doc.file.length()) throw IOException("文件保存不完整")
    }

    /** Android 9 does not support scoped gallery writes. Ask for one destination, never broad storage access. */
    private fun chooseDestination(doc: PreparedDownload) {
        pending = doc
        val create = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = doc.format.mime
            putExtra(Intent.EXTRA_TITLE, doc.name)
        }
        try { app.startActivityForResult(create, CREATE_FILE) }
        catch (_: android.content.ActivityNotFoundException) {
            pending = null
            doc.file.delete()
            app.toast("设备无法选择文件位置")
        }
    }

    fun destination(uri: Uri?) {
        val doc = pending ?: return
        pending = null
        if (uri == null || uri.scheme != "content" || app.api.token != doc.session) {
            doc.file.delete()
            return
        }
        app.task({
            try { write(doc, uri) } finally { doc.file.delete() }
        }, { app.toast("文件已保存") })
    }
}
