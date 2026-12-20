package com.example.catsdogs

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.SystemClock
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Encode a copy only at the public-test upload boundary. The encrypted draft stays PCM for transcription. */
internal object GoogleVoice {
    private const val MAX = 512 * 1024
    private fun invalid(): Nothing = throw HttpFailure(415, "请选择 60 秒以内的 16 位 PCM/WAV 或单音轨 AAC/M4A 录音。")
    private fun large(): Nothing = throw HttpFailure(413, "语音压缩后超过 512 KB，请缩短录音。")

    fun encode(size: Long, input: () -> InputStream): String {
        if (size !in 1..AUDIO_LIMIT) invalid()
        val source = ByteArrayOutputStream(size.toInt())
        if (input().use { it.copyLimited(source, AUDIO_LIMIT) } != size) throw IOException("录音已变更，请重新选择。")
        val bytes = source.toByteArray()
        val temp = File.createTempFile("voice-", ".m4a")
        try {
            val result = RandomAccessFile(temp, "rw").use { out ->
                // Only the open file descriptor can reach the transient unencrypted audio.
                if (!temp.delete()) throw IOException("无法创建临时录音。")
                if (bytes.tag(4, "ftyp")) {
                    if (bytes.size > MAX) large()
                    out.write(bytes)
                    val extractor = MediaExtractor()
                    try {
                        extractor.setDataSource(out.fd, 0L, out.length())
                        if (extractor.trackCount != 1) invalid()
                        val track = extractor.getTrackFormat(0)
                        if (track.getString(MediaFormat.KEY_MIME) != MediaFormat.MIMETYPE_AUDIO_AAC ||
                            track.getLong(MediaFormat.KEY_DURATION) !in 1L..60_000_000L) invalid()
                    } finally { extractor.release() }
                    bytes
                } else {
                    val wave = parseWav(bytes)
                    transcode(bytes, wave, out)
                    if (out.length() > MAX) large()
                    out.seek(0)
                    ByteArray(out.length().toInt()).also { out.readFully(it) }
                }
            }
            brandAudio(result)
            return Base64.encodeToString(result, Base64.NO_WRAP)
        } catch (e: RuntimeException) {
            throw IOException("系统无法处理此录音，请重新录制。", e)
        } finally { temp.delete() }
    }

    private fun ByteArray.tag(offset: Int, value: String) =
        size >= offset + 4 && String(this, offset, 4, Charsets.US_ASCII) == value

    // Android muxers may use isom or mp42. Only a verified single AAC track reaches here.
    // Keep the box size, compatible brands and every sample offset unchanged.
    internal fun brandAudio(bytes: ByteArray) {
        if (bytes.size > MAX) large()
        if (!bytes.tag(4, "ftyp")) invalid()
        val box = ByteBuffer.wrap(bytes).int
        if (box !in 16..252 || box % 4 != 0 || box >= bytes.size) invalid()
        "M4A ".toByteArray(Charsets.US_ASCII).copyInto(bytes, 8)
    }

    internal class Wave(val offset: Int, val length: Int, val rate: Int, val channels: Int)
    internal fun parseWav(bytes: ByteArray): Wave {
        if (!bytes.tag(0,"RIFF") || !bytes.tag(8,"WAVE")) invalid()
        val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        if (b.getInt(4) != bytes.size - 8) invalid()
        var pos = 12
        var channels = 0
        var rate = 0
        while (pos <= bytes.size - 8) {
            val length = b.getInt(pos + 4)
            val start = pos + 8
            if (length !in 0..(bytes.size - start)) invalid()
            if (bytes.tag(pos, "fmt ")) {
                if (length < 16 || b.getShort(start).toInt() != 1 || b.getShort(start + 14).toInt() != 16) invalid()
                channels = b.getShort(start + 2).toInt()
                rate = b.getInt(start + 4)
                if (channels !in 1..2 || b.getShort(start + 12).toInt() != channels * 2 ||
                    rate !in setOf(8000,11025,12000,16000,22050,24000,32000,44100,48000)) invalid()
            } else if (bytes.tag(pos, "data")) {
                if (channels == 0 || length !in 1..(60 * rate * channels * 2) || length % (channels * 2) != 0) invalid()
                return Wave(start, length, rate, channels)
            }
            pos = start + length + (length and 1)
        }
        invalid()
    }

    private fun transcode(bytes: ByteArray, wave: Wave, file: RandomAccessFile) {
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, wave.rate, wave.channels)
        format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        format.setInteger(MediaFormat.KEY_BIT_RATE, if (wave.channels == 1) 32_000 else 48_000)
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            val mux = MediaMuxer(file.fd, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                encodeSamples(codec, mux, bytes, wave)
                mux.stop()
            } finally { mux.release() }
        } finally { codec.release() }
    }

    private fun encodeSamples(codec: MediaCodec, mux: MediaMuxer, bytes: ByteArray, wave: Wave) {
        val info = MediaCodec.BufferInfo()
        val frame = wave.channels * 2
        var consumed = 0
        var finished = false
        var track = -1
        var written = 0
        var progress = SystemClock.elapsedRealtime()
        while (true) {
            if (Thread.currentThread().isInterrupted) throw InterruptedIOException()
            if (SystemClock.elapsedRealtime() - progress > 5_000) throw IOException("录音编码超时，请重试。")
            val input = if (finished) -1 else codec.dequeueInputBuffer(0)
            if (input >= 0) {
                val buffer = codec.getInputBuffer(input) ?: invalid()
                buffer.clear()
                val count = minOf(wave.length - consumed, 1024 * frame, buffer.remaining() / frame * frame)
                finished = consumed == wave.length
                if (!finished && count == 0) invalid()
                buffer.put(bytes, wave.offset + consumed, count)
                codec.queueInputBuffer(input, 0, count, (consumed / frame) * 1_000_000L / wave.rate,
                    if (finished) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                consumed += count
                progress = SystemClock.elapsedRealtime()
            }
            val output = codec.dequeueOutputBuffer(info, if (input >= 0) 0L else 10_000L)
            if (output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                if (track >= 0) invalid()
                track = mux.addTrack(codec.outputFormat)
                mux.start()
            } else if (output >= 0) {
                try {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        if (track < 0) invalid()
                        written += info.size
                        if (written > MAX) large()
                        mux.writeSampleData(track, codec.getOutputBuffer(output) ?: invalid(), info)
                    }
                } finally { codec.releaseOutputBuffer(output, false) }
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                    if (written == 0 || consumed != wave.length) invalid()
                    return
                }
                progress = SystemClock.elapsedRealtime()
            }
        }
    }
}
