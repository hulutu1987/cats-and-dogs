package com.example.catsdogs

import android.os.Handler
import android.os.SystemClock
import java.io.InterruptedIOException
import java.net.HttpURLConnection
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal data class RevisionStatus(val version: Long, val trendAccess: String)

/** A cursor is valid only for the account and rendered page which supplied it. */
internal class RevisionCall(val owner: String, val page: Int, val since: Long) {
    init { require(owner.isNotBlank() && since >= 0) }

    private val closed = AtomicBoolean()
    @Volatile private var connection: HttpURLConnection? = null
    @Volatile private var wake: (() -> Unit)? = null

    fun accepts(token: String, generation: Int, displayed: Long) =
        !closed.get() && token == owner && generation == page && displayed == since

    fun attach(http: HttpURLConnection) {
        connection = http
        if (closed.get()) throw InterruptedIOException()
    }

    fun onCancel(action: () -> Unit) {
        wake = action
        if (closed.get()) throw InterruptedIOException()
    }

    fun detach() { connection = null; wake = null }

    fun cancel(disconnect: (() -> Unit) -> Unit) {
        if (closed.compareAndSet(false, true)) {
            connection?.let { http -> disconnect { http.disconnect() } }
            wake?.let(disconnect)
        }
    }
}

/** The normal path has one outstanding wait and no timer between waits. */
internal class RevisionPolicy {
    private var fallbackUntil = 0L
    private var failures = 0

    fun path(since: Long, now: Long): String {
        require(since >= 0)
        return if (now < fallbackUntil) "/revision" else "/revision?since=$since&wait=8"
    }

    fun fallback(now: Long, status: Int): Boolean {
        if (status !in setOf(400, 404, 405, 422, 429, 501, 503)) return false
        fallbackUntil = now + if (status == 503 || status == 429) 8_000 else 60_000
        return true
    }

    fun afterSuccess(elapsed: Long, changed: Boolean): Long {
        failures = 0
        // An older server or proxy may simply ignore the query string.
        return if (changed) 0 else (450L - elapsed).coerceAtLeast(0)
    }

    fun afterFailure(): Long = 500L shl (failures++).coerceAtMost(4)
}

/**
 * All lifecycle methods run on the UI thread. Reads and disconnects have
 * dedicated workers: a pending watch never queues behind a media upload.
 */
internal class LiveRevision(
    private val api: Api,
    private val main: Handler,
    private val onStatus: (RevisionStatus) -> Unit,
    private val onFailure: (Throwable) -> Unit
) {
    private val transport = Executors.newFixedThreadPool(2)
    private val disconnects = Executors.newSingleThreadExecutor()
    private val policy = RevisionPolicy()
    private var active: RevisionCall? = null
    private var pending = 0
    private val next = Runnable { active?.let { read(it) } }

    fun bind(page: Int, displayed: Long) {
        if (active?.accepts(api.token, page, displayed) == true) return
        stop()
        if (displayed < 0 || api.token.isBlank()) return
        active = RevisionCall(api.token, page, displayed)
        // Let the current render complete before publishing its new cursor.
        main.post(next)
    }

    fun stop() {
        main.removeCallbacks(next)
        active?.cancel { disconnects.execute(it) }
        active = null
        pending = 0
    }

    fun close() {
        stop()
        transport.shutdownNow()
        disconnects.shutdown()
    }

    // Give a local vote or follow receipt a chance to update its exact row.
    // Never stall a remote change indefinitely behind a slow local write.
    fun writing(): () -> Unit {
        val call = active
        pending++
        return { if (call != null && call === active) pending-- }
    }

    private fun read(call: RevisionCall) {
        val start = SystemClock.uptimeMillis()
        val path = policy.path(call.since, start)
        transport.execute {
            val result = runCatching { api.watchRevision(path, call) }
            main.post {
                if (call !== active || api.token != call.owner) return@post
                val now = SystemClock.uptimeMillis()
                result.fold({ status ->
                    val changed = status.version != call.since
                    val delay = policy.afterSuccess(now - start, changed)
                    fun apply() {
                        if (active !== call || api.token != call.owner) return
                        onStatus(status)
                        if (active === call) {
                            // A dialog may defer rendering the new page.
                            main.postDelayed(next, if (changed) 450 else delay)
                        }
                    }
                    if (changed && pending > 0) main.postDelayed({ apply() }, 125) else apply()
                }, { error ->
                    if (path != "/revision" && error is HttpFailure && policy.fallback(now, error.status)) {
                        main.post(next)
                    } else {
                        onFailure(error)
                        if (active === call) main.postDelayed(next, policy.afterFailure())
                    }
                })
            }
        }
    }
}
