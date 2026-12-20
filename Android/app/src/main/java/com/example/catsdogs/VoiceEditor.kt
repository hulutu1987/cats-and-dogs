package com.example.catsdogs

import android.app.AlertDialog
import android.os.Build
import android.view.View
import android.widget.*
import java.io.File

internal data class VoiceImport(val post:String,val parent:String,val name:String,val uri:android.net.Uri?=null,val ready:Boolean=false)
internal fun MainActivity.finishVoiceImport(pick:VoiceImport) {
    voiceImport=null
    val uri=pick.uri
    if(uri==null) { commentDialog(pick.post,pick.parent,pick.name); return }
    val files = mediaFiles
    task({ importVoice(uri, files) },{ saved->
        mediaFiles.remove(replyAudio); replyAudio=saved; replyPost=pick.post; replyParent=pick.parent; replyKey=uid(); persistDraft()
        commentDialog(pick.post,pick.parent,pick.name,true)
    },{ err->toast(message(err)); commentDialog(pick.post,pick.parent,pick.name) })
}

internal fun MainActivity.commentDialog(post:String,parent:String="",name:String="",transcribeOnOpen:Boolean=false) {
    voicePlayback.stop()
    if(replyPost!=post || replyParent!=parent) {
        mediaFiles.remove(replyAudio); replyAudio=null; replyTranscript=""; replyText=""; replyParent=parent; replyKey=uid(); replyPost=post
    }
    val form=col().apply { pad(18) }
    val input=field(if(name.isBlank()) "写下你的评论" else "写下你的回复",replyText,multiline=true,limit=2000).apply {
        enableStickers(); setSelection(length())
    }
    input.observe { if(it!=replyText) { replyKey=uid(); replyText=it; draftChanged() } }; form.add(input)
    // Keep the primary actions in the same slots as recording starts and
    // stops. Preview belongs to the attachment, never to the recording row.
    val voiceRow=row().apply { isBaselineAligned=false }
    val stickers=stickerButton(input,1000); voiceRow.addView(stickers)
    val record=button("录制语音"){ }; voiceRow.flex(record)
    val select=link("选取录音"){
        voicePlayback.stop()
        val pick=android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).addCategory(android.content.Intent.CATEGORY_OPENABLE).setType("audio/*")
        voiceImport=VoiceImport(post,parent,name); persistDraft()
        runCatching { startActivityForResult(pick,84) }.onFailure { voiceImport=null; toast("系统没有可用的录音文件选择器") }
    }
    voiceRow.flex(select)
    form.add(voiceRow,6)
    val options=row().apply { isBaselineAligned=false }
    val preview=link(VoicePhase.IDLE.label()){ }
    val retry=link("重新转写"){ }; val remove=destructiveLink("移除语音"){ }
    options.flex(preview); options.flex(retry); options.flex(remove); form.add(options)
    val status=label("语音评论会同时发布原音和文字。",13,muted).apply {
        minLines = 2
        accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    form.add(status,3)
    val d=AlertDialog.Builder(this).setTitle(if(name.isBlank()) "写评论" else "回复"+name).setView(form)
        .setNegativeButton("取消",null).setPositiveButton("发送",null).create()
    val timer=android.os.Handler(android.os.Looper.getMainLooper())
    dialog(d) {
        timer.removeCallbacksAndMessages(null)
        voiceCapture.cancel()
        languageTools.close()
        editorClosed(d)
    }
    commentEditor=d
    input.requestFocus()
    if(replyAudio==null) input.post { if(d.isShowing) getSystemService(android.view.inputmethod.InputMethodManager::class.java).showSoftInput(input,android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT) }
    val send=d.getButton(AlertDialog.BUTTON_POSITIVE)
    var writing=false
    fun controls() {
        val has=replyAudio!=null
        retry.visibility=if (aiAllowed("aiTranscription")) View.VISIBLE else View.GONE
        options.visibility=if(has) View.VISIBLE else View.GONE
        preview.isEnabled=!voiceCapture.recording && !writing; remove.isEnabled=preview.isEnabled
        record.text=if(voiceCapture.recording) "结束录音" else if(has) "重新录音" else "录制语音"
        send.isEnabled=!voiceCapture.recording && !writing; select.isEnabled=send.isEnabled; stickers.isEnabled=send.isEnabled
    }
    fun transcribe(audio:MediaDraft) {
        if (!aiAllowed("aiTranscription")) { status.text = "已附语音，可填写字幕后发送"; return }
        val initial=replyText
        retry.isEnabled=false; status.text="正在转写 · 原始语音已保留"
        fun valid()=d.isShowing && replyAudio==audio && aiAllowed("aiTranscription")
        fun result(text:String) {
            if(!valid()) return
            retry.isEnabled=true
            if(text.isBlank()) { status.text="未识别到语音，可编辑文字或再试一次。"; return }
            if(replyText==initial) {
                val prefix=if(replyTranscript.isNotEmpty() && initial.endsWith(replyTranscript)) initial.removeSuffix(replyTranscript).trimEnd() else initial.trimEnd()
                input.setText(if(prefix.isEmpty()) text else prefix+" "+text)
                replyTranscript=if(prefix.isEmpty()) input.text.toString() else input.text.toString().removePrefix(prefix).trimStart()
                draftChanged()
                input.setSelection(input.text.length)
                status.text="转写完成，可编辑后发送"
            } else status.text="转写完成，已保留刚刚编辑的文字"
        }
        languageTools.transcribeRecording(this,audio) { recognized ->
            if (!valid()) return@transcribeRecording
            if (recognized.isNullOrBlank()) {
                retry.isEnabled = true
                status.text = "本机语音转写不可用，可填写文字或直接发送原音。"
            } else result(recognized)
        }
    }
    fun gotRecording(file:File,seconds:Int) {
        if(!d.isShowing) { file.delete(); return }
        timer.removeCallbacksAndMessages(null); status.accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE
        writing=true; record.isEnabled=false; controls(); status.text="正在保存语音…"
        task({ try { file.inputStream().use { mediaFiles.save(it,AUDIO_LIMIT,seconds) } } finally { file.delete() } },{ saved->
            if(replyPost!=post || replyParent!=parent) { mediaFiles.remove(saved); return@task }
            mediaFiles.remove(replyAudio); replyAudio=saved; replyKey=uid(); persistDraft()
            writing=false; record.isEnabled=true; controls()
            if(d.isShowing) transcribe(saved)
        },{ err->writing=false; record.isEnabled=true; controls(); status.text=message(err) })
    }
    record.setOnClickListener {
        voicePlayback.stop()
        if(voiceCapture.recording) { voiceCapture.finish(); record.isEnabled=false; status.text="正在结束录音…"; return@setOnClickListener }
        languageTools.close()
        voiceCapture.start({
            // Hiding an already-visible IME re-centers this dialog under the
            // finger and moves the stop control. Keep the current IME state.
            val start=android.os.SystemClock.elapsedRealtime()
            status.accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_NONE
            val tick=object:Runnable {
                override fun run() {
                    if(!d.isShowing || !voiceCapture.recording) return
                    val elapsed=((android.os.SystemClock.elapsedRealtime()-start)/1000).coerceAtMost(60)
                    status.text="正在录音 · "+elapsed+" / 60 秒"
                    timer.postDelayed(this,1000)
                }
            }
            tick.run(); status.announceForAccessibility("开始录音，最长六十秒"); controls()
        },::gotRecording,{ reason->record.isEnabled=true; status.text=reason; controls() })
    }
    preview.setOnClickListener { replyAudio?.let { audio->
        voicePlayback.toggle(preview, draft=audio)
    } }
    remove.setOnClickListener {
        voicePlayback.stop()
        languageTools.close(); mediaFiles.remove(replyAudio); replyAudio=null; replyTranscript=""; replyKey=uid(); persistDraft(); status.text=""; controls()
    }
    retry.setOnClickListener { replyAudio?.let(::transcribe) }
    controls(); replyAudio?.let { status.text="已附语音 · "+it.seconds+" 秒" }
    if(transcribeOnOpen) replyAudio?.let(::transcribe)
    send.setOnClickListener {
        voicePlayback.stop()
        val audio=replyAudio
        if(replyText.isBlank() && audio==null) { input.error="请输入文字或录制语音"; return@setOnClickListener }
        if(replyText.codePointCount(0,replyText.length)>1000) { input.error="评论上限为 1000 字"; return@setOnClickListener }
        val payload=obj("text" to replyText.trim(),"requestId" to replyKey,"parentId" to parent.ifBlank { null })
        val path="/posts/"+enc(post)+"/comments"
        persistDraft(); writing=true; controls(); input.isEnabled=false; record.isEnabled=false; retry.isEnabled=false; remove.isEnabled=false; preview.isEnabled=false; send.text="发送中"
        task({ if(audio==null) api.request(path,"POST",payload) else api.upload(path,payload,"audioBase64",audio.size){ mediaFiles.open(audio) } },{ saved->
            mediaFiles.remove(audio); replyAudio=null; replyTranscript=""; replyText=""; replyKey=uid(); persistDraft()
            d.dismiss(); showPostedComment(post, saved.string("id"))
        },{ err->writing=false; controls(); record.isEnabled=true; retry.isEnabled=true; remove.isEnabled=true; preview.isEnabled=true; input.isEnabled=true; send.text="重试"; toast(message(err)) })
    }
}
