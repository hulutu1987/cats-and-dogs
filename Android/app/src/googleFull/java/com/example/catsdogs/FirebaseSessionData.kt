package com.example.catsdogs

import java.util.concurrent.atomic.AtomicLong

/** Anchor to a verified HTTPS response, never to the phone's changeable wall clock. */
internal class FirebaseClock {
    private var dateMs = 0L
    private var atMs = 0L

    @Synchronized fun anchor(date: Long, elapsed: Long): Boolean {
        // URLConnection returns zero when there is no usable HTTP Date.
        if (date !in 1_700_000_000_000L..4_102_444_800_000L || elapsed < atMs) return false
        dateMs = date / 1000L * 1000L
        atMs = elapsed
        return true
    }

    @Synchronized fun at(elapsed: Long): Long? {
        if (dateMs == 0L || elapsed < atMs) return null
        // Do not extrapolate across implausibly long sessions or a reset clock.
        val age = elapsed - atMs
        return if (age > 86_400_000L) null else dateMs + age
    }
}

/** Reject an uncalibrated or off-window board, including a mismatched script asset. */
internal fun validServerBoard(
    anchorMs: Long, source: String, serverTime: Long, updatedAt: Long, nextRefreshAt: Long
): Boolean {
    val start = anchorMs / 600_000L * 600L
    return anchorMs > 0 && source == "server" && serverTime == anchorMs / 1000L &&
        updatedAt == start && nextRefreshAt == start + 600L
}

/**
 * Only immutable gallery slots. The signed-in session rechecks live visibility
 * before every lookup, including a hit. No grants or media are persisted here.
 * Access is serialized with the session's generation/clear lock.
 */
internal class GalleryBytes(private val budget: Int = 6 * 1024 * 1024) {
    private val entries = LinkedHashMap<String, ByteArray>(16, .75f, true)
    var size = 0L
        private set
    fun get(resource: String): ByteArray? = entries[resource]
    fun put(resource: String, bytes: ByteArray) {
        if (bytes.isEmpty() || bytes.size > budget) return
        size -= entries.put(resource, bytes)?.size ?: 0
        size += bytes.size
        while (size > budget) {
            val oldest = entries.entries.iterator()
            size -= oldest.next().value.size
            oldest.remove()
        }
    }
    fun clear() {
        entries.clear()
        size = 0L
    }
}

/** Feed reads, avatar editing and actual writes share one budget per signed-in session. */
internal class WriteWarmup {
    private val lastHttp = AtomicLong(-60_000L)

    fun reserve(elapsed: Long): Boolean {
        val previous = lastHttp.get()
        return elapsed - previous >= 30_000 && lastHttp.compareAndSet(previous, elapsed)
    }

    fun writing(elapsed: Long) { lastHttp.set(elapsed) }
}

/** Warm the second socket just before an interaction, not on a timer or every SSE notification. */
internal fun writeLikely(method: String, path: String): Boolean {
    if (method == "POST") return path == "/v1/posts/quote"
    if (method != "GET") return false
    val route = path.substringBefore('?')
    return route == "/v1/posts" ||
        (route.startsWith("/v1/posts/") && route.endsWith("/detail")) ||
        (route.startsWith("/v1/users/") && !route.endsWith("/posts"))
}
