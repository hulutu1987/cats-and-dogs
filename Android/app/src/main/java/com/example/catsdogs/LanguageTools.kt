package com.example.catsdogs

import android.annotation.TargetApi
import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer

/** Android's offline recognizer consumes the same already-recorded audio that will be published. */
internal class LanguageTools(private val activity:Activity) {
    private val main=Handler(Looper.getMainLooper())
    private var stop:(()->Unit)?=null
    fun close() { stop?.invoke(); stop=null }
    fun transcribeRecording(app:MainActivity,audio:MediaDraft,done:(String?)->Unit) {
        close()
        if(!app.aiAllowed("aiTranscription") || !audio.pcm16 || Build.VERSION.SDK_INT<33 || !SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)) { done(null); return }
        recognize(app,audio,done)
    }
    @TargetApi(33)
    private fun recognize(app:MainActivity,audio:MediaDraft,done:(String?)->Unit) {
        val recognizer=runCatching { SpeechRecognizer.createOnDeviceSpeechRecognizer(activity) }.getOrNull() ?: return done(null)
        val pipes=ParcelFileDescriptor.createPipe()
        var closed=false
        lateinit var deadline:Runnable
        fun finish(notify:Boolean,text:String?=null) {
            if(closed) return
            closed=true; main.removeCallbacks(deadline); stop=null
            runCatching { recognizer.cancel(); recognizer.destroy() }; pipes.forEach { runCatching { it.close() } }
            if(notify) done(text)
        }
        deadline=Runnable { finish(true) }; main.postDelayed(deadline,8000+audio.seconds*1000L)
        stop={ finish(false) }
        recognizer.setRecognitionListener(object:RecognitionListener {
            override fun onReadyForSpeech(params:Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB:Float) {}
            override fun onBufferReceived(buffer:ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onPartialResults(partialResults:Bundle?) {}
            override fun onEvent(eventType:Int,params:Bundle?) {}
            override fun onError(error:Int) { finish(true) }
            override fun onResults(results:Bundle?) { finish(true,results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()) }
        })
        val intent=Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE,pipes[0])
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT,1).putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE,16000)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING,android.media.AudioFormat.ENCODING_PCM_16BIT)
            .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE,activity.resources.configuration.locales[0].toLanguageTag())
        val language = activity.resources.configuration.locales[0].language
        val files = app.mediaFiles
        fun startFromRecording() {
            runCatching { recognizer.startListening(intent) }.onFailure { finish(true); return }
            Thread {
                runCatching {
                    ParcelFileDescriptor.AutoCloseOutputStream(pipes[1]).use { output ->
                        files.open(audio).use { input ->
                            java.io.DataInputStream(input).readFully(ByteArray(44))
                            input.copyTo(output)
                        }
                    }
                }.onFailure { main.post { finish(true) } }
            }.start()
        }
        runCatching {
            recognizer.checkRecognitionSupport(intent, activity.mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) {
                    if (closed) return
                    if (support.installedOnDeviceLanguages.any { java.util.Locale.forLanguageTag(it).language == language }) startFromRecording()
                    else finish(true)
                }
                override fun onError(error: Int) { finish(true) }
            })
        }.onFailure { finish(true) }
    }
}
