package com.example.catsdogs

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.media.ExifInterface
import android.os.Build
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

internal fun JSONObject.string(key: String) = if (isNull(key)) "" else optString(key)
internal fun JSONObject.rows(): List<JSONObject> = (optJSONArray("items") ?: JSONArray()).let { list ->
    List(list.length()) { list.getJSONObject(it) }
}
internal fun enc(s: String) = Uri.encode(s)
internal class HttpFailure(val status: Int, message: String, val code: String = "", val attachmentIndex: Int = -1): IOException(message) {
    val isProhibitedMedia get() = code == "ai_media_prohibited"
}
/** Only the googleFull variant uses this transport. Other builds use the HTTP API. */
internal interface GoogleTransport {
    fun request(path: String, method: String, body: JSONObject?, owner: String): JSONObject
    fun watch(call: RevisionCall): RevisionStatus
    fun media(path: String, owner: String): ByteArray
    fun encodeVoice(size: Long, input: () -> java.io.InputStream): String
    fun cachedBytes(): Long
    fun clearCachedImages()
    fun prepareAvatarWrite(owner: String)
    fun ownerChanged(owner: String)
    fun pause()
    fun close()
}

internal class Api(script: () -> String = { error("No script asset") }) {
    private val google = googleTransport(script)
    @Volatile var token = ""
        set(value) {
            field = value
            google?.ownerChanged(value)
        }
    val publicTest get() = google != null
    fun prepareAvatarWrite() { google?.prepareAvatarWrite(token) }
    fun cachedBytes(): Long = google?.cachedBytes() ?: 0L
    fun clearCachedImages() { google?.clearCachedImages() }
    fun close() { google?.close() }
    fun pause() { google?.pause() }
    val requestToken = ThreadLocal<String>()
    private fun connect(path: String, bearer: String): HttpURLConnection {
        if (BuildConfig.ENDPOINT.isEmpty()) throw IOException("尚未配置服务地址")
        require(path.startsWith("/v1/"))
        return (URL(BuildConfig.ENDPOINT + path).openConnection() as HttpURLConnection).apply {
            useCaches = false
            instanceFollowRedirects = false
            connectTimeout = 7500
            readTimeout = 45000
            setRequestProperty("Accept", "application/json")
            if (bearer.isNotEmpty()) setRequestProperty("Authorization", "Bearer " + bearer)
        }
    }
    private fun failure(c: HttpURLConnection): HttpFailure {
        val status = c.responseCode
        val fallback = when (status) {
            401 -> "登录已失效，请重新登录"
            403, 404 -> "内容已不可用"
            else -> "服务暂时无法完成请求（" + status + "）"
        }
        val error = runCatching { JSONObject(c.errorStream.bufferedReader().use { it.readText() }) }.getOrNull()
        val code = error?.string("code").orEmpty().ifBlank { error?.string("error").orEmpty() }
        val message = error?.string("message").orEmpty().ifBlank {
            if (code == "ai_media_prohibited") "不支持发布 AI 生成的图片或视频。" else fallback
        }
        return HttpFailure(status, message, code, error?.optInt("attachmentIndex", -1) ?: -1)
    }
    fun watchRevision(path: String, call: RevisionCall): RevisionStatus {
        google?.let { return it.watch(call) }
        val c = connect("/v1" + path, call.owner)
        try {
            c.connectTimeout = 4_000
            c.readTimeout = 12_000
            call.attach(c)
            if (c.responseCode !in 200..299) throw failure(c)
            val body = JSONObject(c.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
            val value = body.getLong("revision")
            if (value < 0) throw IOException("无效的同步版本")
            return RevisionStatus(value, body.string("trendAccess"))
        } finally {
            call.detach()
            c.disconnect()
        }
    }

    fun request(path: String, method: String = "GET", data: JSONObject? = null, bearer: String = requestToken.get() ?: token): JSONObject {
        google?.let { return it.request(path, method, data, bearer) }
        val c = connect("/v1" + path, bearer)
        try {
            c.requestMethod = method
            if (data != null) {
                val bytes = data.toString().toByteArray(Charsets.UTF_8)
                c.doOutput = true
                c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                c.setFixedLengthStreamingMode(bytes.size)
                c.outputStream.use { it.write(bytes) }
            }
            if (c.responseCode !in 200..299) throw failure(c)
            val text = c.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            return if (text.isBlank()) JSONObject() else JSONObject(text)
        } finally { c.disconnect() }
    }
    private fun testBlob(size: Long, input: () -> java.io.InputStream): String {
        val limit = 512L * 1024
        if (size !in 1..limit) throw HttpFailure(413, "测试版附件需小于或等于 512 KB。")
        val buffer = ByteArrayOutputStream(size.toInt())
        if (input().use { it.copyLimited(buffer, limit) } != size) throw IOException("附件已变更，请重新选择。")
        return Base64.encodeToString(buffer.toByteArray(), Base64.NO_WRAP)
    }

    /** Stream encoded media into the JSON request without materialising a second copy of the video. */
    fun upload(path: String, fields: JSONObject, field: String, size: Long, input: () -> java.io.InputStream): JSONObject {
        require(field in setOf("audioBase64","videoBase64"))
        google?.let {
            if (field != "audioBase64") throw HttpFailure(415, "公网测试暂不支持视频。")
            return request(path, "POST", JSONObject(fields.toString()).put(field, it.encodeVoice(size, input)))
        }
        val prefix=(fields.toString().dropLast(1)+(if(fields.length()>0) "," else "")+"\""+field+"\":\"").toByteArray()
        val suffix="\"}".toByteArray()
        val c=connect("/v1"+path,requestToken.get() ?: token)
        try {
            c.requestMethod="POST"; c.doOutput=true; c.readTimeout=120000
            c.setRequestProperty("Content-Type","application/json; charset=utf-8")
            c.setFixedLengthStreamingMode(prefix.size+(size+2)/3*4+suffix.size)
            c.outputStream.buffered().use { output->
                output.write(prefix)
                android.util.Base64OutputStream(output,Base64.NO_WRAP or Base64.NO_CLOSE).use { encoded->input().use { it.copyTo(encoded) } }
                output.write(suffix)
            }
            if(c.responseCode !in 200..299) throw failure(c)
            return JSONObject(c.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
        } finally { c.disconnect() }
    }
    fun publishDocument(path: String, method: String, fields: JSONObject, attachments: List<Attachment>, files: MediaFiles): JSONObject {
        google?.let {
            if (attachments.size > MAX_POST_MEDIA) throw HttpFailure(413, "每篇最多 9 个附件。")
            val values = JSONArray()
            for (item in attachments) {
                if (item.remoteId.isNotEmpty()) values.put(JSONObject().put("id", item.remoteId))
                else {
                    val local = item.local ?: throw IOException("本地附件已失效，请重新选择")
                    val bytes = testBlob(local.size) { files.open(local) }
                    values.put(JSONObject().put("kind", item.kind).put("dataBase64", bytes))
                }
            }
            return request(path, method, JSONObject(fields.toString()).put("attachments", values))
        }
        val prefix = (fields.toString().dropLast(1) + ",\"attachments\":[").toByteArray()
        val chunks = attachments.map { item ->
            if (item.remoteId.isNotEmpty()) obj("id" to item.remoteId).toString().toByteArray()
            else {
                requireNotNull(item.local) { "本地附件已失效，请重新选择" }
                ("{\"kind\":" + JSONObject.quote(item.kind) + ",\"dataBase64\":\"").toByteArray()
            }
        }
        val size = prefix.size.toLong() + 2 + maxOf(0, attachments.size - 1) +
            chunks.sumOf { it.size.toLong() } + attachments.sumOf { it.local?.let { file -> (file.size + 2) / 3 * 4 + 2 } ?: 0L }
        val c = connect("/v1" + path, requestToken.get() ?: token)
        try {
            c.requestMethod = method
            c.doOutput = true
            c.readTimeout = 150000
            c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            c.setFixedLengthStreamingMode(size)
            c.outputStream.buffered().use { out ->
                out.write(prefix)
                for ((index, item) in attachments.withIndex()) {
                    if (index > 0) out.write(','.code)
                    out.write(chunks[index])
                    item.local?.let { file ->
                        android.util.Base64OutputStream(out, Base64.NO_WRAP or Base64.NO_CLOSE).use { encoded ->
                            files.open(file).use { it.copyTo(encoded) }
                        }
                        out.write("\"}".toByteArray())
                    }
                }
                out.write("]}".toByteArray())
            }
            if (c.responseCode !in 200..299) throw failure(c)
            return JSONObject(c.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
        } finally { c.disconnect() }
    }
    fun copyMedia(path: String, file: java.io.File, maximum: Long) {
        if(!path.matches(Regex("/v1/media/[0-9A-Za-z_/-]+"))) throw IOException("媒体地址无效")
        google?.let {
            val bytes = it.media(path, requestToken.get() ?: token)
            if (bytes.size > maximum) throw IOException("媒体超过支持的大小")
            file.writeBytes(bytes)
            return
        }
        val c=connect(path, requestToken.get() ?: token)
        try {
            if(c.responseCode !in 200..299) throw failure(c)
            if(c.contentLengthLong>maximum) throw IOException("媒体超过支持的大小")
            file.outputStream().use { output->c.inputStream.use { it.copyLimited(output,maximum) } }
        } finally { c.disconnect() }
    }
    fun image(path: String, bearer: String): Bitmap = decodeImage(imageBytes(path, bearer))
    fun imageBytes(path: String, bearer: String) = mediaBytes(path, bearer, 12L * 1024 * 1024)
    fun audioBytes(path: String) = mediaBytes(path, requestToken.get() ?: token, AUDIO_LIMIT)
    private fun mediaBytes(path: String, bearer: String, maximum: Long): ByteArray {
        if (!path.matches(Regex("/v1/media/[0-9A-Za-z_/-]+"))) throw IOException("媒体地址无效")
        google?.let {
            val bytes = it.media(path, bearer)
            if (bytes.size > maximum) throw IOException("媒体超过支持的大小")
            return bytes
        }
        val c = connect(path, bearer)
        try {
            if (c.responseCode !in 200..299) throw failure(c)
            val result = ByteArrayOutputStream()
            c.inputStream.use { it.copyLimited(result, maximum) }
            return result.toByteArray()
        } finally { c.disconnect() }
    }
    private fun decodeImage(bytes: ByteArray): Bitmap =
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(java.nio.ByteBuffer.wrap(bytes))) { d, info, _ ->
                val width = info.size.width
                val height = info.size.height
                val scale = minOf(1.0, 1024.0 / maxOf(width, height))
                d.setTargetSize(maxOf(1, (width * scale).toInt()), maxOf(1, (height * scale).toInt()))
            }
}

internal data class PickedPhoto(val bytes: ByteArray, val converted: Boolean)

internal fun prepareImage(context: Context, uri: Uri): PickedPhoto {
    fun source() = context.contentResolver.openInputStream(uri) ?: throw IOException("无法读取图片")
    val info = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
    source().use { android.graphics.BitmapFactory.decodeStream(it, null, info) }
    val limit = 4 * 1024 * 1024
    if (info.outMimeType in setOf("image/png", "image/jpeg") && info.outWidth in 1..8192 &&
        info.outHeight in 1..8192 && info.outWidth.toLong() * info.outHeight <= 24000000) {
        // Keep all embedded source records for verification. Reading one extra
        // byte distinguishes a file at the limit from one needing conversion.
        source().use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(32768)
            while (output.size() <= limit) {
                val n = input.read(buffer, 0, minOf(buffer.size, limit + 1 - output.size()))
                if (n < 0) return PickedPhoto(output.toByteArray(), false)
                output.write(buffer, 0, n)
            }
        }
    }
    val bitmap = checkedPhotoBitmap(context, uri, info.outMimeType, 1280)
    return try {
        val output = ByteArrayOutputStream()
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 86, output)) throw IOException("暂时无法处理这张图片")
        PickedPhoto(output.toByteArray(), true)
    } finally { bitmap.recycle() }
}

// Verify before rendering. Avatar cropping uses the oriented, sampled image
// directly and performs only the final JPEG encoding.
internal fun checkedPhotoBitmap(context: Context, uri: Uri, mime: String?, maxSide: Int, stillOnly: Boolean = false): Bitmap {
    fun source() = context.contentResolver.openInputStream(uri) ?: throw IOException("无法读取图片")
    source().use { ImageProvenance.checkBeforeConversion(it, mime) }
    if (Build.VERSION.SDK_INT >= 29 && mime !in setOf("image/jpeg", "image/png", "image/webp")) {
        val metadata = source().use { input ->
            try { ExifInterface(input).getAttributeBytes(ExifInterface.TAG_XMP) }
            catch (_: IOException) { null }
        }
        metadata?.let(ImageProvenance::checkXmp)
    }
    return ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, size, _ ->
        if (stillOnly && size.isAnimated) throw IOException("请选择一张静态照片。")
        val scale = minOf(1.0, maxSide.toDouble() / maxOf(size.size.width, size.size.height))
        decoder.setTargetSize(maxOf(1,(size.size.width * scale).toInt()), maxOf(1,(size.size.height * scale).toInt()))
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }
}
