package com.example.catsdogs

import android.os.Build
import android.text.TextUtils
import android.app.AlertDialog
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.LinearLayout
import java.io.IOException
import org.json.JSONObject

internal fun MainActivity.followMetrics(profile: JSONObject, own: Boolean): LinearLayout = row().apply {
    fun metric(title: String, amount: Int, destination: String? = null) {
        flex(col().apply {
            pad(2, 5)
            minimumHeight = dp(54)
            add(label(smallMetric(amount), 21, ink, true))
            add(label(title, 13, muted), 3)
            contentDescription = "$title $amount"
            if (destination != null) {
                background = ripple(android.graphics.Color.TRANSPARENT, 12)
                isFocusable = true
                setOnClickListener { go(Route("connections", destination)) }
            }
        })
    }
    metric(if (own) "我的关注" else "关注", profile.optInt("followingCount"), if (own) "following" else null)
    metric(if (own) "关注我的" else "关注者", profile.optInt("followerCount"), if (own) "followers" else null)
}

internal fun MainActivity.followButton(person: JSONObject, context: JSONObject, done: (JSONObject) -> Unit): Button {
    val following = person.optBoolean("isFollowing")
    val title = followCaption(following, person.optBoolean("followsMe"))
    val path = "/users/" + enc(person.getString("id")) + "/follow"
    val name = person.getString("name")
    lateinit var control: Button
    fun commit() {
        if (!control.isEnabled) return
        control.isEnabled = false
        val settled = live.writing()
        task({
            if (following) api.request(path, "DELETE") else api.request(path, "PUT", context)
        }, { result ->
            settled()
            invalidate()
            done(result)
        }, { error ->
            settled()
            control.isEnabled = true
            if (error is HttpFailure && error.status in listOf(403, 404)) {
                invalidate()
                reload()
            }
            toast(message(error))
        })
    }
    control = button(title, !following) {
        if (following) {
            dialog(AlertDialog.Builder(this).setTitle("取消关注 $name？")
                .setNegativeButton("返回", null).setPositiveButton("取消关注") { _, _ -> commit() }.create())
        } else commit()
    }.apply {
        contentDescription = if (following) "$name，$title，取消关注" else "$title $name"
    }
    return control
}

private data class Connection(val index: ConnectionIndex, val person: JSONObject)
private data class Directory(val revision: Long, val entries: List<Connection>)

private fun MainActivity.nameRomanizer(): (String) -> String {
    if (Build.VERSION.SDK_INT >= 29) {
        val engine = runCatching { android.icu.text.Transliterator.getInstance("Any-Latin") }.getOrNull()
        if (engine != null) return { name -> engine.transliterate(name) }
    }
    val index = assets.open("han-search.txt").bufferedReader().use { LegacyHanIndex(it.readText()) }
    return index::transliterate
}

private fun MainActivity.directory(path: String): Directory {
    // Never combine pages from two different permission snapshots.
    repeat(3) {
        val records = linkedMapOf<String, JSONObject>()
        var cursor = ""
        var revision: Long? = null
        val cursors = hashSetOf<String>()
        do {
            if (!cursors.add(cursor)) throw IOException("列表暂时无法读取")
            val page = api.request(path + "?limit=100" + if (cursor.isEmpty()) "" else "&cursor=" + enc(cursor))
            val version = if (path == "/blocks" && page.isNull("revision")) {
                api.request("/revision").getLong("revision")
            } else page.getLong("revision")
            if (revision != null && revision != version) return@repeat
            revision = version
            page.rows().forEach { records[it.getString("id")] = it }
            cursor = page.string("nextCursor")
        } while (cursor.isNotEmpty())
        if (records.isEmpty()) return Directory(checkNotNull(revision), emptyList())
        val romanize = nameRomanizer()
        val entries = records.map { (id, p) ->
            val name = p.getString("name").trim()
            Connection(ConnectionIndex(id, name, romanize(name)), p)
        }
        return Directory(checkNotNull(revision), entries.sortedBy { it.index })
    }
    throw IOException("列表已变化，请重试")
}

internal fun MainActivity.connectionsPage() {
    val page = pageId
    val blocks = route.page == "blocks"
    val followers = route.id == "followers"
    val path = if (blocks) "/blocks" else if (followers) "/me/followers" else "/me/following"
    lateinit var requestRefresh: () -> Unit
    frame(if (blocks) "黑名单" else if (followers) "关注我的" else "我的关注", true, "刷新" to { requestRefresh() })
    val search = field("搜索昵称、拼音或 ID", route.context, limit = 120).apply {
        imeOptions = EditorInfo.IME_ACTION_SEARCH
        setSelection(text.length)
        setOnEditorActionListener { _, action, _ ->
            if (action == EditorInfo.IME_ACTION_SEARCH) {
                getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
                clearFocus()
                true
            } else false
        }
    }
    // Keep the filter accessible even after scrolling through several letters.
    wrap.addView(search, 2, LinearLayout.LayoutParams(-1, -2).apply {
        setMargins(dp(16), dp(8), dp(16), dp(4))
    })
    var directory: Directory? = null
    fun display(query: String) {
        val entries = directory?.entries ?: return
        val matches = ConnectionIndex.matching(query)
        val shown = entries.filter { matches(it.index) }
        body.removeAllViews()
        scroll.scrollTo(0, 0)
        if (shown.isEmpty()) {
            note(if (query.isNotBlank()) "没有匹配的用户" else if (blocks) "黑名单为空。可在贴文、评论或作者页的更多菜单中屏蔽用户。" else if (followers) "暂无关注者" else "还没有关注用户")
            return
        }
        // Search and sort operate on the full list. Only materialize the rows currently requested.
        fun append(start: Int) {
            val end = minOf(start + 50, shown.size)
            for (i in start until end) {
                val (key, person) = shown[i]
                if (i == 0 || shown[i-1].index.section != key.section) {
                    body.add(label(key.section.toString(), 15, green, true).apply { isAccessibilityHeading = true }, 9)
                }
                val line = row().apply { pad(0, 5) }
                val name = person.string("name")
                val identity = row().apply {
                    minimumHeight = dp(56)
                    if (!blocks) background = ripple(paper, 12)
                    addView(userAvatar(name, person.string("avatar")),
                        LinearLayout.LayoutParams(avatarSide(40), avatarSide(40)).apply { marginEnd = dp(10) })
                    flex(col().apply {
                        add(label(name, 16, ink, true).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
                        add(label("ID " + key.id, 13, muted), 3)
                    })
                    if (!blocks) {
                        isFocusable = true
                        contentDescription = "查看$name 的主页，ID " + key.id
                        setOnClickListener { go(Route("author", key.id)) }
                    }
                }
                line.flex(identity)
                if (blocks) {
                    val restore = link("解除屏蔽") {
                        confirm("解除对 $name 的屏蔽？","解除后将按当前可见范围展示公开内容，之前的关注关系不会自动恢复。","解除屏蔽") {
                            update("/blocks/" + enc(key.id),"DELETE") { toast("已解除屏蔽"); reload() }
                        }
                    }.apply { contentDescription = "解除对 $name 的屏蔽" }
                    line.addView(restore)
                } else line.addView(followButton(person, obj()) { reload() })
                body.add(line)
                body.divider()
            }
            if (end < shown.size) {
                lateinit var more: Button
                more = button("加载更多") { body.removeView(more); append(end) }
                body.add(more, 10)
            }
        }
        append(0)
    }
    search.observe { query ->
        if (page != pageId || route.page !in setOf("connections","blocks") || !search.isAttachedToWindow) return@observe
        route = route.copy(context = query)
        display(query)
    }
    var request = 0
    var busy = false
    fun refresh(manual: Boolean) {
        if (manual && (busy || !foreground || screenRevision < 0)) return
        val serial = ++request
        busy = true
        if (!manual) {
            // An access change must discard the entire directory, including filtered-out rows.
            screenRevision = -1
            directory = null
            loading()
        }
        fun current() = request == serial && search.parent === wrap && (!manual || screenRevision >= 0)
        task({ directory(path) }, { result ->
            if (!current()) return@task
            busy = false
            val y = if (manual) scroll.scrollY else 0
            acceptRevision(result.revision)
            directory = result
            display(search.text.toString())
            if (y > 0) scroll.apply { post { scrollTo(0, y) } }
        }, { error ->
            if (!current()) return@task
            directory = null
            displayError(error)
        })
    }
    requestRefresh = { refresh(true) }
    refreshConnections = { refresh(false) }
    refresh(false)
}
