package com.example.catsdogs

import android.content.Context
import android.widget.ImageView
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.*
import java.text.BreakIterator
import java.util.Locale
import java.util.concurrent.TimeUnit

internal data class Translated(val text: String, val language: String)
internal class NeedsTranslationPack(val language: String, val missing: List<String>) : Exception()
internal class NoTranslation : Exception()

internal fun translationLanguage(tag: String) = TranslateLanguage.fromLanguageTag(tag)
    ?: TranslateLanguage.fromLanguageTag(Locale.forLanguageTag(tag).language)

internal fun translationLanguageName(tag: String) =
    Locale.forLanguageTag(tag).getDisplayLanguage(Locale.SIMPLIFIED_CHINESE)

internal fun MainActivity.confirmTranslationDownload(issue: NeedsTranslationPack, onConfirm: () -> Unit) {
    val names = issue.missing.joinToString("、", transform = ::translationLanguageName)
    confirm("下载离线语言包？", "Google ML Kit 将在 Wi-Fi 下下载${names}语言包，文字在设备上翻译。",
        "下载并翻译", onConfirm)
}

internal fun Context.translationAttribution() = ImageView(this).apply {
    setImageResource(R.drawable.google_translate_attribution)
    contentDescription = "Powered by Google Translate"
    scaleType = ImageView.ScaleType.FIT_START
    adjustViewBounds = true
}

// Bound model inputs in very long paragraphs. Preserve spaces and formatting on both sides of every slice.
internal fun translatePostText(source: String, translate: (String) -> String): String =
    transformPostText(source) { paragraph ->
        val boundary = 800
        val characters = if (paragraph.length > boundary) BreakIterator.getCharacterInstance(Locale.ROOT)
            .apply { setText(paragraph) } else null
        buildString {
            var start = 0
            while (start < paragraph.length) {
                val bound = minOf(start + boundary, paragraph.length)
                val end = if (bound == paragraph.length) bound else {
                    val stop = (bound - 1 downTo start + boundary / 2).firstOrNull {
                        paragraph[it].isWhitespace() || paragraph[it] in "。！？.!?؟;；"
                    }
                    (stop?.plus(1) ?: characters!!.preceding(bound + 1)).also { check(it > start) }
                }
                val piece = paragraph.substring(start, end)
                val text = piece.trim()
                if (text.none(Char::isLetter)) append(piece) else {
                    val translated = translate(text).trim()
                    check(translated.isNotBlank() && !postLiterals.containsMatchIn(translated))
                    append(piece.takeWhile(Char::isWhitespace))
                    append(translated)
                    append(piece.takeLastWhile(Char::isWhitespace))
                }
                start = end
            }
        }
    }

// The reader and editor share model preparation, Wi-Fi consent checks and formatting guarantees.
internal fun translateOnDevice(
    original: String, target: String, detected: String? = null, authorizeDownload: Boolean = false
): Translated {
    val origin = detected ?: localLanguage(original) ?: throw NoTranslation()
    val from = translationLanguage(origin) ?: throw NoTranslation()
    val to = translationLanguage(target) ?: throw NoTranslation()
    if (from == to) return Translated(original, origin)

    val manager = RemoteModelManager.getInstance()
    val models = Tasks.await(manager.getDownloadedModels(TranslateRemoteModel::class.java), 10, TimeUnit.SECONDS)
    val missing = listOf(from, to).filter { it != TranslateLanguage.ENGLISH && models.none { model -> model.language == it } }
    if (missing.isNotEmpty() && !authorizeDownload) throw NeedsTranslationPack(origin, missing)
    for (language in missing) {
        if (Thread.currentThread().isInterrupted) throw InterruptedException()
        val model = TranslateRemoteModel.Builder(language).build()
        Tasks.await(manager.download(model, DownloadConditions.Builder().requireWifi().build()), 10, TimeUnit.MINUTES)
    }
    val translator = Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(from).setTargetLanguage(to).build())
    try {
        val output = translatePostText(original) { input ->
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            Tasks.await(translator.translate(input), 30, TimeUnit.SECONDS)
        }
        return Translated(output, origin)
    } finally { translator.close() }
}
