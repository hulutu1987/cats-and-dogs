package com.example.catsdogs

/** A permission stamp belongs to the exact rendered query, never to the whole app. */
internal data class TimelinePage(val user: String, val page: Int, val route: Route, val topic: String)

/**
 * A manual read or a newer social revision may keep an authorized page in
 * place while the same server permission stamp remains valid. A new render, navigation or a failed permission
 * check invalidates the outstanding read, even while a comment editor stays open.
 */
internal class TimelineRefresh {
    class Read(val page: TimelinePage, val revision: Long, val access: String,
               val manualHome: Boolean = false, val openPost: Long? = null)
    private var rendered: TimelinePage? = null
    private var stamp = ""
    private var pending: Read? = null

    fun clear() {
        rendered = null
        stamp = ""
        pending = null
    }

    fun show(page: TimelinePage, access: String) {
        clear()
        if (page.user.isBlank() || !access.matches(Regex("[0-9a-f]{32}"))) return
        if (page.route.page !in setOf("feed", "mine", "post")) return
        rendered = page
        stamp = access
    }

    // Only a verified foreground timeline may skip a transient loading frame.
    // No rows are reused across routes, users or access changes.
    fun movingBetweenPages(from: TimelinePage, next: Route, displayed: Long): Boolean {
        if (from != rendered || displayed < 0 || pending != null) return false
        val source = from.route.page
        return (source == "post" && (next.page == "feed" || next.page == "mine")) ||
            (next.page == "post" && (source == "feed" || source == "mine"))
    }

    fun revoked(page: TimelinePage, access: String) = rendered == page && stamp != access

    fun canRefresh(page: TimelinePage, displayed: Long, update: RevisionStatus) =
        displayed >= 0 && page == rendered && update.version > displayed && stamp == update.trendAccess

    fun reading(page: TimelinePage) = pending?.page == page

    /** A repeated tap must not replace a pending read, especially a just-sent comment. */
    fun manual(page: TimelinePage, displayed: Long, request: (Read) -> Unit): Boolean {
        if (page != rendered || displayed < 0) return false
        if (!reading(page)) request(start(page, displayed) ?: return false)
        return true
    }

    // A tap or pull needs a fresh, unfiltered snapshot after the gesture. Replace a stale
    // automatic read without weakening its revision floor or touching the detail writer.
    fun home(page: TimelinePage, displayed: Long, open: Long?, request: (Read) -> Unit): Boolean {
        if (page.route.page != "feed" || page != rendered || displayed < 0) return false
        if (open != null && (page.topic.isNotEmpty() || open <= 0)) return false
        if (pending?.manualHome == true) return true
        val floor = maxOf(displayed, pending?.revision ?: displayed)
        val read = Read(page, floor, stamp, manualHome = true, openPost = open)
        pending = read
        request(read)
        return true
    }

    fun start(page: TimelinePage, revision: Long): Read? {
        if (rendered != page || revision < 0) return null
        return Read(page, revision, stamp).also { pending = it }
    }

    fun current(read: Read, page: TimelinePage) = pending === read && read.page == page

    fun accepts(read: Read, page: TimelinePage, displayed: Long, revision: Long, access: String) =
        current(read, page) && displayed >= 0 && revision >= maxOf(displayed, read.revision) &&
            access == read.access
}

internal fun MainActivity.timelinePage() = TimelinePage(
    me.string("id"), pageId, route, if (route.page == "feed") feedTopic else ""
)

internal fun detailEndpoint(id: String, selected: String) =
    "/posts/" + enc(id) + "/detail" + if (selected.isEmpty()) "" else "?selected=" + enc(selected)

internal fun legacyDetailAllowed(error: HttpFailure) =
    (error.status == 404 && error.code == "unavailable") || error.status == 405 || error.status == 501
