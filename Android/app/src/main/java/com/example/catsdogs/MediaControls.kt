package com.example.catsdogs

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.widget.*
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean

/** Mono PCM doubles as the Android offline recognizer's input and the server's WAV upload. */
internal class VoiceCapture(private val app: MainActivity) {
    private val main=Handler(Looper.getMainLooper())
    private var permission: (() -> Unit)?=null
    private var active: Capture?=null
    private class Capture(val recorder: AudioRecord,val file: File,val done:(File,Int)->Unit,val failed:(String)->Unit) {
        val recording=AtomicBoolean(true)
        @Volatile var discard=false
    }
    fun start(onStarted:()->Unit,done:(File,Int)->Unit,failed:(String)->Unit) {
        if(active!=null) return
        val begin={ begin(onStarted,done,failed) }
        if(app.checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
            permission=begin
            app.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),REQUEST)
        } else begin()
    }
    fun permissionResult(code: Int, results: IntArray) {
        if(code!=REQUEST) return
        val begin=permission; permission=null
        if(results.firstOrNull()==PackageManager.PERMISSION_GRANTED && app.foreground && app.activeDialog?.isShowing==true) begin?.invoke()
        else app.toast("未获得麦克风权限，可以键入评论或在设置中开启麦克风。")
    }
    @SuppressLint("MissingPermission")
    private fun begin(started:()->Unit,done:(File,Int)->Unit,failed:(String)->Unit) {
        val rate=16000
        val size=maxOf(3200,AudioRecord.getMinBufferSize(rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT))
        val record=runCatching { AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,size*2) }.getOrElse { failed("麦克风暂不可用"); return }
        if(record.state!=AudioRecord.STATE_INITIALIZED) { record.release(); failed("麦克风暂不可用"); return }
        val file=app.mediaFiles.temporary(".wav")
        try { record.startRecording() } catch(e: Exception) { record.release(); file.delete(); failed("无法启动录音"); return }
        val capture=Capture(record,file,done,failed); active=capture; started()
        Thread {
            var bytes=0
            val result=runCatching {
                RandomAccessFile(file,"rw").use { out->
                    out.setLength(44); out.seek(44)
                    val data=ByteArray(size)
                    while(capture.recording.get() && bytes<rate*2*60) {
                        val count=record.read(data,0,minOf(data.size,rate*2*60-bytes))
                        if(count<0) { if(capture.recording.get()) throw IOException("录音中断，请重试"); break }
                        if(count>0) { out.write(data,0,count); bytes+=count }
                    }
                    val header=ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                    header.put("RIFF".toByteArray()).putInt(36+bytes).put("WAVEfmt ".toByteArray()).putInt(16)
                        .putShort(1).putShort(1).putInt(rate).putInt(rate*2).putShort(2).putShort(16).put("data".toByteArray()).putInt(bytes)
                    out.seek(0); out.write(header.array())
                }
            }
            runCatching { record.stop() }; record.release()
            main.post {
                if(active===capture) active=null
                when {
                    capture.discard || !app.foreground || app.isDestroyed -> file.delete()
                    result.isFailure || bytes<rate/2 -> { file.delete(); failed("录音过短或已中断，请重试") }
                    else -> done(file,(bytes+rate*2-1)/(rate*2))
                }
            }
        }.start()
    }
    val recording: Boolean get()=active?.recording?.get()==true
    fun finish() { active?.recording?.set(false) }
    fun cancel() { permission=null; active?.let { it.discard=true; it.recording.set(false) } }
    companion object { const val REQUEST=4832 }
}

internal fun MainActivity.playVideo(path: String, local: MediaDraft?, asset: PublishedAsset?) {
    voicePlayback.stop()
    val file=mediaFiles.temporary(".mp4")
    val title="视频"
    // Read a newly authorized copy on each tap. The player never receives a bearer URL or an external URI.
    val panel=col().apply { pad(14); add(label("正在载入"+title+"…",14,muted)) }
    val dialog=AlertDialog.Builder(this).setTitle(title).setView(panel).setNegativeButton("关闭",null).create()
    var video: VideoView?=null
    val closed=AtomicBoolean(false)
    dialog(dialog) { closed.set(true); video?.stopPlayback(); file.delete() }
    task({
        try {
            if(local==null) api.copyMedia(path,file,VIDEO_LIMIT)
            else mediaFiles.open(local).use { input->file.outputStream().use { input.copyLimited(it,VIDEO_LIMIT) } }
        } finally { if(closed.get()) file.delete() }
    },{
        if(closed.get() || !dialog.isShowing) return@task
        panel.removeAllViews()
        val status=label("正在准备播放",14,muted)
        val toggle=button("播放"){ }
        fun update(playing: Boolean) { toggle.text=if(playing) "暂停" else "播放"; status.text=if(playing) "正在播放"+title else "已暂停" }
        fun problem() { toggle.isEnabled=false; status.text="此设备无法播放该文件"; file.delete() }
        val v=VideoView(this); video=v
        v.contentDescription="视频画面"
        val stage=FrameLayout(this).apply { setBackgroundColor(android.graphics.Color.BLACK); addView(v,FrameLayout.LayoutParams(-1,-1,Gravity.CENTER)) }
        panel.add(stage,0,minOf(280,resources.configuration.screenHeightDp/2))
        v.setOnPreparedListener { v.start(); update(true) }
        v.setOnCompletionListener { toggle.text="重播"; status.text="播放完毕" }
        v.setOnErrorListener { _,_,_->problem(); true }
        toggle.setOnClickListener { if(v.isPlaying) v.pause() else v.start(); update(v.isPlaying) }
        v.setVideoPath(file.absolutePath)
        panel.add(status,10); panel.add(toggle,6)
        if (asset?.canSaveVideo(me.string("id")) == true) {
            panel.add(button("下载视频") { postExports.save(asset, watermarked = false) }, 4)
        }
    },{ error-> if(!closed.get()) { panel.removeAllViews(); panel.add(label(message(error),15)); file.delete() } })
}
