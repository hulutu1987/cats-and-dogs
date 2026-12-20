package com.example.catsdogs

import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ImageView
import android.text.TextUtils
import android.widget.ProgressBar
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

internal enum class TrendBoard(val key: String, val title: String, val pet: Pet?) {
    ALL("items", "综合", null),
    CATS("cats", "猫系", Pet.CAT),
    DOGS("dogs", "狗系", Pet.DOG),
    SHORT("shortPosts", "短帖", null),
    LONG("longPosts", "长文", null);

    val ranksPosts get() = this == SHORT || this == LONG
}

// A new post or like should not reset the board. Older servers lacking the
// permission stamp fall back to rechecking every changed revision.
internal fun trendSnapshotRevoked(shown: String, incoming: String, revisionChanged: Boolean): Boolean =
    if (shown.isEmpty() && incoming.isEmpty()) revisionChanged else shown != incoming

// The server owns each ten-minute window. Device clock skew must not shift the next update.
internal fun trendDelayMillis(serverTime: Long, nextRefreshAt: Long): Long {
    if (serverTime <= 0 || nextRefreshAt <= 0) return 600_000L
    return (nextRefreshAt - serverTime).coerceIn(1L, 600L) * 1000
}

internal fun MainActivity.loadTrends(list: LinearLayout) {
    val tabs = row().apply { background = shape(secondary, 26); pad(3) }
    val timestamp = label("", 12, muted).apply { gravity = Gravity.END }
    val content = col()
    val showPets = resources.configuration.screenWidthDp >= 375 && resources.configuration.fontScale < 1.15f
    var selected = TrendBoard.entries.find { it.key == route.context } ?: TrendBoard.ALL
    var loading = false
    var serial = 0
    fun render(snapshot: JSONObject) {
        val boards = TrendBoard.entries.filter { snapshot.optJSONArray(it.key) != null }
        if (selected !in boards) selected = TrendBoard.ALL
        tabs.removeAllViews()
        tabs.visibility = if (boards.size > 1) View.VISIBLE else View.GONE
        for (board in boards) {
            val chosen = selected == board
            val tint = board.pet?.let { getColor(it.color) } ?: green
            val backgroundColor = board.pet?.let { getColor(it.soft) } ?: white
            tabs.flex(row().apply {
                minimumHeight = dp(48)
                background = ripple(if (chosen) backgroundColor else Color.TRANSPARENT, 24)
                gravity = Gravity.CENTER
                contentDescription = board.title + "热榜"
                isSelected = chosen
                isFocusable = true
                board.pet?.takeIf { showPets }?.let { addView(petIcon(it, chosen), LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginEnd = dp(5) }) }
                addView(label(board.title, 15, if (chosen) tint else muted, chosen))
                setOnClickListener {
                    if (selected != board) {
                        selected = board
                        route = route.copy(context = board.key)
                        render(snapshot)
                        scroll.scrollTo(0, 0)
                    }
                }
            })
        }
        val at = snapshot.optLong("updatedAt")
        timestamp.visibility = if (at > 0) View.VISIBLE else View.GONE
        if (at > 0) timestamp.text = DateTimeFormatter.ofPattern("HH:mm 更新")
            .withZone(ZoneId.systemDefault()).format(Instant.ofEpochSecond(at))
        content.removeAllViews()
        val entries = snapshot.optJSONArray(selected.key)
        if (entries == null || entries.length() == 0) {
            val hint = if (selected.ranksPosts) "暂无热门" + selected.title else "暂无热门话题"
            content.add(label(hint, 15, muted), 10)
            return
        }
        for (i in 0 until entries.length()) {
            val topic = entries.optJSONObject(i) ?: continue
            val name = topic.string(if (selected.ranksPosts) "title" else "topic")
            val post = topic.string("postId")
            if (selected.ranksPosts && post.isBlank()) continue
            if (name.isBlank()) continue
            val line = row().apply { pad(2, 10); minimumHeight = dp(64); background = ripple(paper, 8) }
            val accent = selected.pet?.let { getColor(it.color) } ?: getColor(R.color.danger)
            line.addView(label((i + 1).toString(), 17, if (i < 3) accent else muted, true),
                LinearLayout.LayoutParams(dp(34), -2))
            val heat = java.text.DecimalFormat("0.#").format(topic.optDouble("score", 0.0))
            val author = topic.string("authorName")
            val summary = if (selected.ranksPosts) "热度 " + heat else "热度 " + heat + " · " + topic.optInt("postCount") + " 篇"
            if (selected == TrendBoard.LONG) {
                val path = topic.string("coverPath")
                val cover = ImageView(this).apply {
                    background = shape(secondary, 10)
                    clipToOutline = true
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    if (path.isEmpty()) setImageResource(R.drawable.ui_posts)
                }
                val width = if (resources.configuration.screenWidthDp < 350) 84 else 104
                line.addView(cover, LinearLayout.LayoutParams(dp(width), dp(width*9/16)).apply { marginEnd=dp(12) })
                if (path.isNotBlank()) photo(cover, path, "public")
            }
            val counts = PetCounts.forTrend(topic)
            val words = col().apply {
                if (selected.ranksPosts) {
                    val short = selected == TrendBoard.SHORT
                    val byline = label(author, if (short) 15 else 13, if (short) green else muted, short).apply {
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                    }
                    if (short) add(byline)
                    add(label("", 17, ink, true).apply {
                        text = stickerText(name, compact = true)
                        maxLines = 2
                        ellipsize = TextUtils.TruncateAt.END
                    }, if (short) 4 else 0)
                    if (!short) add(byline, 4)
                } else add(label("#" + name, 17, ink, true))
                if (selected == TrendBoard.LONG || resources.configuration.fontScale > 1.25f || resources.configuration.screenWidthDp < 344) {
                    add(label(summary, 13, muted), 4)
                    if (counts != null) add(petTotals(counts), 4)
                } else {
                    val metrics = row()
                    metrics.flex(label(summary, 13, muted))
                    if (counts != null) metrics.addView(petTotals(counts))
                    add(metrics, 5)
                }
            }
            line.flex(words)
            line.contentDescription = "第" + (i + 1) + "名，" + (if (selected.ranksPosts) author + "，" else "") +
                name + "，" + summary + (counts?.let { "，" + it.spoken } ?: "")
            line.isFocusable = true
            line.setOnClickListener { if (selected.ranksPosts) go(Route("post", post)) else selectTopic(name) }
            content.add(line)
            content.divider()
        }
    }

    list.add(tabs)
    list.add(timestamp, 8)
    list.add(content)
    content.add(ProgressBar(this), 12, 36)
    val page = pageId
    lateinit var timer: Runnable
    fun refresh(revalidate: Boolean) {
        if (page != pageId) return
        if (loading && !revalidate) return
        val previous = screenRevision
        val request = ++serial
        loading = true
        list.removeCallbacks(timer)
        if (revalidate) {
            // Clear revoked posts immediately without replacing the search field or selected board.
            screenRevision = -1
            topicSearch?.revoke()
            content.removeAllViews()
            content.add(ProgressBar(this), 12, 36)
            tabs.removeAllViews()
            timestamp.visibility = View.INVISIBLE
        }
        task({
            val rev = api.request("/revision").getLong("revision")
            rev to api.request("/trends")
        }, { (version, snapshot) ->
            if (request != serial) return@task
            loading = false
            val unchanged = screenRevision == previous
            if (screenRevision < 0 || unchanged) acceptRevision(version)
            val access = snapshot.string("trendAccess")
            val changed = trendSnapshotRevoked(trendAccess, access, previous >= 0 && version != previous)
            if (changed && !revalidate && previous >= 0) topicSearch?.revoke()
            trendAccess = access
            topicSearch?.publish(snapshot)
            if (unchanged && !changed && !revalidate && previous >= 0 && previous != version)
                topicSearch?.refreshResults()
            render(snapshot)
            markRenderedFrame()
            list.postDelayed(timer, trendDelayMillis(snapshot.optLong("serverTime"), snapshot.optLong("nextRefreshAt")))
        }, { error ->
            if (request != serial) return@task
            loading = false
            // A failed board check must not leave previously visible posts unmonitored.
            screenRevision = -1
            topicSearch?.revoke()
            tabs.removeAllViews()
            tabs.visibility = View.GONE
            timestamp.visibility = View.GONE
            trendAccess = ""
            topicSearch?.publish(null)
            content.removeAllViews()
            content.add(label(message(error), 15, muted), 8)
            content.add(button("重试") { refresh(false) }, 8)
            list.postDelayed(timer, 30_000L)
        })
    }
    timer = Runnable { if (foreground && page == pageId) refresh(false) }
    list.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(view: View) = Unit
        override fun onViewDetachedFromWindow(view: View) { view.removeCallbacks(timer) }
    })
    revalidateTrends = ::refresh
    refresh(false)
}
