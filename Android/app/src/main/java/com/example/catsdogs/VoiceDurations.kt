package com.example.catsdogs

import android.graphics.Rect
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.util.LruCache
import android.view.ViewTreeObserver

private class VoiceSource(private val bytes: ByteArray) : MediaDataSource() {
    override fun getSize() = bytes.size.toLong()
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (position < 0L || position >= bytes.size) return -1
        val start = position.toInt()
        val count = minOf(size, bytes.size - start)
        bytes.copyInto(buffer, offset, start, start + count)
        return count
    }
    override fun close() = Unit
}

/**
 * Older comments and Google Full omit audioDuration. Only inspect visible, authorized
 * clips. Keep numbers in memory for this account, never the media or transcriptions.
 * Reading duration never writes audio to disk and does not start a playback session.
 */
internal class VoiceDurations(private val app: MainActivity) :
    ViewTreeObserver.OnGlobalLayoutListener, ViewTreeObserver.OnScrollChangedListener {
    private val seconds = LruCache<String, Double>(256)
    private val scan = Runnable { loadVisible() }
    private val waiting = linkedSetOf<VoiceBubble>()
    private val loading = mutableSetOf<String>()
    private var page = -1

    fun cached(path: String) = seconds.get(path)

    fun watch(bar: VoiceBubble) {
        // Activity.task discards callbacks when navigation changes the page.
        if (page != app.pageId) {
            page = app.pageId
            loading.clear()
        }
        if (waiting.isEmpty()) {
            app.root.viewTreeObserver.addOnGlobalLayoutListener(this)
            app.root.viewTreeObserver.addOnScrollChangedListener(this)
        }
        waiting.add(bar)
        schedule()
    }

    fun unwatch(bar: VoiceBubble) {
        if (!waiting.remove(bar) || waiting.isNotEmpty()) return
        app.root.removeCallbacks(scan)
        val tree = app.root.viewTreeObserver
        if (tree.isAlive) {
            tree.removeOnGlobalLayoutListener(this)
            tree.removeOnScrollChangedListener(this)
        }
    }

    override fun onGlobalLayout() = schedule()
    override fun onScrollChanged() = schedule()

    fun schedule() {
        // Avoid downloading clips flashed through the viewport during a fling.
        app.root.removeCallbacks(scan)
        if (waiting.isNotEmpty()) app.root.postDelayed(scan, 180L)
    }

    private fun loadVisible() {
        if (!app.foreground || page != app.pageId || loading.size >= 2) return
        val bounds = Rect()
        for (bar in waiting) {
            if (loading.size >= 2) break
            val path = bar.path
            if (path in loading || bar.preparing || !bar.isAttachedToWindow || !bar.getGlobalVisibleRect(bounds)) continue
            loading.add(path)
            app.task({
                val source = VoiceSource(app.api.audioBytes(path))
                val metadata = MediaMetadataRetriever()
                try {
                    metadata.setDataSource(source)
                    metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                        ?.toLongOrNull()?.takeIf { it > 0L }?.div(1000.0)
                } finally { metadata.release() }
            }, { finish(path, it) }, { finish(path, null) })
        }
    }

    private fun finish(path: String, measured: Double?) {
        if (!loading.remove(path)) return
        val result = cached(path) ?: measured?.also { seconds.put(path, it) }
        waiting.filter { it.path == path }.forEach {
            unwatch(it)
            if (result != null) it.showDuration(result)
        }
        schedule()
    }

    fun fromPlayer(bar: VoiceBubble, milliseconds: Int) {
        if (milliseconds <= 0) return
        unwatch(bar)
        val value = milliseconds / 1000.0
        seconds.put(bar.path, value)
        bar.showDuration(value)
    }

    fun clear() {
        seconds.evictAll()
        loading.clear()
        waiting.toList().forEach(::unwatch)
    }
}
