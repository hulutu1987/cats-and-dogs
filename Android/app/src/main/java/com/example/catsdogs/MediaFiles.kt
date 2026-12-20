package com.example.catsdogs

import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import javax.crypto.Cipher
import javax.crypto.CipherInputStream
import javax.crypto.CipherOutputStream
import javax.crypto.spec.GCMParameterSpec

internal const val VIDEO_LIMIT = 24L * 1024 * 1024
internal const val AUDIO_LIMIT = 4L * 1024 * 1024

internal fun InputStream.copyLimited(output: OutputStream, limit: Long): Long {
    var total = 0L
    val buffer = ByteArray(32768)
    while (true) {
        val read = read(buffer)
        if (read == -1) return total
        total += read
        if (total > limit) throw IOException("媒体文件超过大小限制")
        output.write(buffer, 0, read)
    }
}

internal data class MediaDraft(val id: String, val size: Long, val seconds: Int, val pcm16:Boolean=true) {
    fun json() = obj("id" to id, "size" to size, "seconds" to seconds,"pcm16" to pcm16)
}

internal class MediaFiles(context: Context, private val vault: Vault, scope: String = "signed-out") {
    private val legacyDir = File(context.noBackupFilesDir, "media-drafts")
    private val dir = File(File(context.noBackupFilesDir, "account-media"), scope).apply { mkdirs() }
    fun hasLegacyFiles() = legacyDir.list()?.isNotEmpty() == true
    fun claimLegacy(reference: JSONObject?) {
        val id = reference?.string("id") ?: return
        if (!id.matches(Regex("[a-f0-9-]{36}"))) return
        val old = File(legacyDir, id)
        val target = File(dir, id)
        if (old.isFile && !target.exists() && !old.renameTo(target)) throw IOException("旧版草稿附件迁移失败")
    }
    private val staging = File(context.cacheDir,"media-playback").apply { mkdirs() }

    fun temporary(suffix: String) = File.createTempFile("local-",suffix,staging)
    fun cleanTemporary() { staging.listFiles()?.forEach { it.delete() } }
    fun clear() { dir.listFiles()?.forEach { it.delete() }; cleanTemporary() }
    fun remove(value: MediaDraft?) { value?.let { File(dir,it.id).delete() } }
    fun restore(data: JSONObject?): MediaDraft? {
        if(data==null) return null
        val id=data.string("id")
        if(!id.matches(Regex("[a-f0-9-]{36}")) || !File(dir,id).isFile) return null
        return MediaDraft(id,data.optLong("size"),data.optInt("seconds"),data.optBoolean("pcm16",true))
    }
    fun save(input: InputStream,limit: Long,seconds: Int): MediaDraft {
        val id=uid()
        val file=File(dir,id)
        val cipher=Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE,vault.key) }
        return try {
            val size=file.outputStream().buffered().use { output ->
                output.write(cipher.iv.size); output.write(cipher.iv)
                CipherOutputStream(output,cipher).use { encrypted -> input.copyLimited(encrypted,limit) }
            }
            MediaDraft(id,size,seconds)
        } catch(e: Throwable) { file.delete(); throw e }
    }
    fun open(value: MediaDraft): InputStream {
        val source=File(dir,value.id).inputStream().buffered()
        try {
            val ivSize=source.read()
            if(ivSize!=12) throw IOException("本机草稿已损坏")
            val iv=ByteArray(ivSize); java.io.DataInputStream(source).readFully(iv)
            val cipher=Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE,vault.key,GCMParameterSpec(128,iv)) }
            return CipherInputStream(source,cipher)
        } catch(e: Throwable) { source.close(); throw e }
    }
}

internal fun MainActivity.importVideo(uri: Uri, files: MediaFiles): MediaDraft {
    val resolver=contentResolver
    resolver.openAssetFileDescriptor(uri,"r")?.use { if(it.length>VIDEO_LIMIT) throw IOException("视频须在 24 MiB 以内") }
    val signature=resolver.openInputStream(uri)?.use { java.io.DataInputStream(it).apply { skipBytes(4) }.readInt() }
    if(signature!=0x66747970) throw IOException("视频文件须为 MP4 或 MOV")
    val metadata=MediaMetadataRetriever()
    val ms=try {
        metadata.setDataSource(this,uri)
        val width=metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
        val height=metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
        if(minOf(width,height)<=0 || maxOf(width,height)>4096 || width.toLong()*height>4096L*2160) throw IOException("请选择 4K 以内的 MP4 或 MOV 视频")
        metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
    } finally { metadata.release() }
    if(ms !in 1L..60000L) throw IOException("视频时长须在 60 秒以内")
    val extractor=android.media.MediaExtractor()
    try {
        extractor.setDataSource(this,uri,null)
        val codecs=(0 until extractor.trackCount).mapNotNull { extractor.getTrackFormat(it).getString(android.media.MediaFormat.KEY_MIME) }.filter { it.startsWith("video/") }
        if(codecs.size!=1 || codecs[0] !in setOf("video/avc","video/hevc")) throw IOException("视频编码须为 H.264 或 HEVC")
    } finally { extractor.release() }
    return (resolver.openInputStream(uri) ?: throw IOException("无法打开所选视频")).use {
        files.save(it,VIDEO_LIMIT,((ms+999)/1000).toInt())
    }
}

internal fun MainActivity.importVoice(uri: Uri, files: MediaFiles): MediaDraft {
    val resolver=contentResolver
    resolver.openAssetFileDescriptor(uri,"r")?.use { if(it.length>AUDIO_LIMIT) throw IOException("语音须在 4 MiB 以内") }
    val extractor=android.media.MediaExtractor()
    val seconds=try {
        extractor.setDataSource(this,uri,null)
        if(extractor.trackCount!=1) throw IOException("请选择单音轨的 WAV 或 M4A 文件")
        val track=extractor.getTrackFormat(0)
        if(track.getString(android.media.MediaFormat.KEY_MIME) !in setOf("audio/raw","audio/mp4a-latm")) throw IOException("请选择 PCM/WAV 或 AAC/M4A 录音")
        val us=if(track.containsKey(android.media.MediaFormat.KEY_DURATION)) track.getLong(android.media.MediaFormat.KEY_DURATION) else 0
        if(us !in 1L..60000000L) throw IOException("语音时长须在 60 秒以内")
        ((us+999999)/1000000).toInt()
    } finally { extractor.release() }
    val header=ByteArray(44)
    (resolver.openInputStream(uri) ?: throw IOException("无法打开所选录音")).use { java.io.DataInputStream(it).readFully(header) }
    val pcm=String(header,0,4,Charsets.US_ASCII)=="RIFF" && String(header,8,4,Charsets.US_ASCII)=="WAVE"
    val m4a=String(header,4,4,Charsets.US_ASCII)=="ftyp"
    if(!pcm && !m4a) throw IOException("请选择 PCM/WAV 或 AAC/M4A 录音")
    val wav=runCatching {
        val b=java.nio.ByteBuffer.wrap(header).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        String(header,0,4,Charsets.US_ASCII)=="RIFF" && String(header,8,8,Charsets.US_ASCII)=="WAVEfmt " &&
            b.getInt(16)==16 && b.getShort(20).toInt()==1 && b.getShort(22).toInt()==1 && b.getInt(24)==16000 &&
            b.getShort(34).toInt()==16 && String(header,36,4,Charsets.US_ASCII)=="data"
    }.getOrDefault(false)
    return (resolver.openInputStream(uri) ?: throw IOException("无法打开所选录音")).use { files.save(it,AUDIO_LIMIT,seconds).copy(pcm16=wav) }
}
