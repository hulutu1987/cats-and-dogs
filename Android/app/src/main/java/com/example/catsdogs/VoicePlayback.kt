package com.example.catsdogs

import android.media.AudioAttributes
import android.media.MediaPlayer
import android.view.View
import android.widget.Button
import java.io.File

internal enum class VoicePhase(private val title: String) {
    IDLE("播放语音"), LOADING("载入语音"), PLAYING("停止播放");

    fun label(seconds: Double? = null): String {
        val rounded = voiceSeconds(seconds) ?: return title
        return "$title · $rounded 秒"
    }
}

/** One inline player per foreground activity, shared by the editor and published comments. */
internal class VoicePlayback(private val app: MainActivity) : View.OnAttachStateChangeListener {
    private class Clip(val button: Button, val file: File) {
        var player: MediaPlayer? = null
        fun show(phase: VoicePhase) {
            if (button is VoiceBubble) button.showPhase(phase)
            else button.text = phase.label()
        }
    }

    @Volatile private var active: Clip? = null

    fun toggle(button: Button, path: String = "", draft: MediaDraft? = null) {
        val same = active?.button === button
        stop()
        if (same || !app.foreground || !button.isAttachedToWindow) return
        val files = app.mediaFiles
        val file = try {
            files.temporary(if (draft?.pcm16 == true) ".wav" else ".m4a")
        } catch (_: java.io.IOException) {
            app.toast("无法准备语音，请检查存储空间")
            return
        }
        val clip = Clip(button, file)
        active = clip
        button.addOnAttachStateChangeListener(this)
        clip.show(VoicePhase.LOADING)
        app.task({
            try {
                // Re-authorize on every tap. Drafts are read from local encrypted storage only.
                if (draft == null) app.api.copyMedia(path, file, AUDIO_LIMIT)
                else files.open(draft).use { input ->
                    file.outputStream().use { input.copyLimited(it, AUDIO_LIMIT) }
                }
            } finally {
                // The view may have disappeared while a copy was still in progress.
                if (active !== clip) file.delete()
            }
        }, { prepare(clip) }, { error -> fail(clip, app.message(error)) })
    }

    private fun prepare(clip: Clip) {
        if (active !== clip) return
        if (!app.foreground || !clip.button.isAttachedToWindow) return stop()
        runCatching {
            val player = MediaPlayer()
            clip.player = player
            player.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            player.setOnPreparedListener {
                if (active === clip) {
                    runCatching {
                        if (clip.button is VoiceBubble) app.voiceDurations.fromPlayer(clip.button, it.duration)
                        it.start()
                        clip.show(VoicePhase.PLAYING)
                    }.onFailure { fail(clip) }
                }
            }
            player.setOnCompletionListener { if (active === clip) stop() }
            player.setOnErrorListener { _, _, _ -> fail(clip); true }
            clip.file.inputStream().use { player.setDataSource(it.fd) }
            player.prepareAsync()
        }.onFailure { fail(clip) }
    }

    private fun fail(clip: Clip, reason: String = "暂时无法播放语音。") {
        if (active !== clip) return
        stop()
        app.toast(reason)
    }

    fun stop() {
        val clip = active ?: return
        active = null
        clip.button.removeOnAttachStateChangeListener(this)
        clip.show(VoicePhase.IDLE)
        clip.player?.release()
        clip.file.delete()
    }

    override fun onViewDetachedFromWindow(v: View) {
        if (active?.button === v) stop()
    }
    override fun onViewAttachedToWindow(v: View) = Unit
}
