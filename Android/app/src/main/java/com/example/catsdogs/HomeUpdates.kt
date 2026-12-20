package com.example.catsdogs

import org.json.JSONObject

// Server IDs are decimal strings. The tie-break is numeric, including at 99 -> 100.
internal data class HomePosition(val time: Double, val id: Long) : Comparable<HomePosition> {
    override fun compareTo(other: HomePosition): Int =
        if (time == other.time) id.compareTo(other.id) else time.compareTo(other.time)

    companion object {
        val EMPTY = HomePosition(0.0, 0)
        fun parse(time: Double, id: String): HomePosition? {
            if (!time.isFinite() || time <= 0) return null
            val number = id.toLongOrNull() ?: return null
            return if (number > 0 && number.toString() == id) HomePosition(time, number) else null
        }
    }
}

internal data class HomeUpdate(val position: HomePosition, val author: String, val authorId: String = "", val avatar: String = "")

// Input is newest-first. The button represents every pending post, even when
// several posts share an avatar or more than three authors have posted.
internal fun List<HomeUpdate>.homeAvatarStack(): List<HomeUpdate> =
    distinctBy { if (it.authorId.isNotBlank()) "id:${it.authorId}" else "name:${it.author}" }.take(3)

internal data class HomeSnapshot(val newest: HomePosition, val relevant: List<HomeUpdate>)

internal fun JSONObject.homePosition(): HomePosition? =
    HomePosition.parse(optDouble("createdAt"), string("id"))

internal fun JSONObject.homeSnapshot(items: List<JSONObject>): HomeSnapshot? {
    val candidates = optJSONArray("homeUpdates") ?: return null
    val details = items.associateBy { it.string("id") }
    val matches = (0 until minOf(40, candidates.length())).mapNotNull { index ->
        val row = candidates.optJSONObject(index) ?: return@mapNotNull null
        val stamp = row.homePosition() ?: return@mapNotNull null
        val item = details[stamp.id.toString()]
        fun field(key: String) = row.string(key).trim().ifEmpty { item?.string(key)?.trim().orEmpty() }
        HomeUpdate(stamp, field("authorName"), field("authorId"), field("authorAvatar"))
    }.sortedByDescending { it.position }.distinctBy { it.position.id }
    val top = items.mapNotNull { it.homePosition() }.maxOrNull() ?: HomePosition.EMPTY
    return HomeSnapshot(maxOf(top, matches.firstOrNull()?.position ?: HomePosition.EMPTY), matches)
}

/** Only identifiers are persisted. Names come from the latest authorized, unfiltered page. */
internal data class HomeUpdateState(
    val latest: HomePosition? = null,
    val pending: List<Long> = emptyList(),
    val openedAhead: List<Long> = emptyList()
) {
    fun reconcile(page: HomeSnapshot): HomeUpdateState {
        val cursor = latest ?: return HomeUpdateState(page.newest)
        val visible = page.relevant.filter {
            val id = it.position.id
            id !in openedAhead && (id in pending || it.position > cursor)
        }
        val next = maxOf(cursor, page.newest)
        return HomeUpdateState(next, visible.map { it.position.id }.distinct().take(40),
            openedAhead - page.relevant.map { it.position.id }.toSet())
    }

    fun displayedBatch(target: Long): Set<Long> =
        if (pending.firstOrNull() == target) pending.toSet() else emptySet()

    fun acknowledged(displayed: Set<Long>): HomeUpdateState =
        if (displayed.isEmpty()) this else copy(pending = pending - displayed)

    // A search result or notification can open a new post before Home has caught up.
    fun opened(post: HomePosition): HomeUpdateState {
        val cursor = latest ?: return this
        val ahead = if (post > cursor) (listOf(post.id) + openedAhead).distinct().take(40) else openedAhead
        return copy(pending = pending - post.id, openedAhead = ahead)
    }

    fun encode(): String {
        val mark = latest ?: return ""
        return listOf(mark.time, mark.id, pending.joinToString(","), openedAhead.joinToString(",")).joinToString("|")
    }

    companion object {
        fun decode(value: String): HomeUpdateState {
            if (value.isEmpty() || value.length > 1800) return HomeUpdateState()
            val parts = value.split('|')
            if (parts.size != 4) return HomeUpdateState()
            val stamp = if (parts[0] == "0.0" && parts[1] == "0") HomePosition.EMPTY
                else HomePosition.parse(parts[0].toDoubleOrNull() ?: return HomeUpdateState(), parts[1])
                    ?: return HomeUpdateState()
            fun ids(s: String) = s.split(',').mapNotNull { it.toLongOrNull() }.filter { it > 0 }.distinct().take(40)
            return HomeUpdateState(stamp, ids(parts[2]), ids(parts[3]))
        }
    }
}

internal class HomeUpdates(private val app: MainActivity) {
    private var key = ""
    private var state = HomeUpdateState()

    fun bind() {
        val scope = "homeUpdates." + app.shelf.scope()
        if (key == scope) return
        key = scope
        state = HomeUpdateState.decode(app.vault.get(key))
    }

    fun reset(discard: Boolean) {
        if (discard && key.isNotEmpty()) app.vault.set(key, "")
        key = ""
        state = HomeUpdateState()
    }

    private fun save(next: HomeUpdateState) {
        if (key.isEmpty() || next == state) return
        state = next
        // A missing keystore should never prevent reading an otherwise valid feed.
        runCatching { app.vault.set(key, state.encode()) }
    }

    fun displayedBatch(target: Long) = state.displayedBatch(target)

    fun acknowledge(displayed: Set<Long>) = save(state.acknowledged(displayed))

    fun opened(post: JSONObject) {
        post.homePosition()?.let { save(state.opened(it)) }
    }

    fun reconcile(page: HomeSnapshot?): List<HomeUpdate> {
        if (page == null || key.isEmpty()) return emptyList()
        save(state.reconcile(page))
        return page.relevant.filter { it.position.id in state.pending }
    }
}
