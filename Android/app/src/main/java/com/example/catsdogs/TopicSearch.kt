package com.example.catsdogs

import android.graphics.Color
import android.text.InputFilter
import android.text.TextUtils
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ProgressBar
import java.text.DecimalFormat
import org.json.JSONObject

/** One instance per page. It owns no persistent query history or cross-account topic cache. */
internal class TopicSearch(private val host: MainActivity) {
    private val page = host.pageId
    private val restored = limitedInsertion(host.route.id, SEARCH_LIMIT)
    private var topics = SearchTopics.empty
    private val requests = SearchRequests()
    private val input = host.field("搜索帖子", restored, limit = SEARCH_LIMIT * 2).apply {
        filters = arrayOf(InputFilter { source, start, end, dest, left, right ->
            val room = SEARCH_LIMIT - Character.codePointCount(dest, 0, left) -
                Character.codePointCount(dest, right, dest.length)
            val insertion = source.subSequence(start, end).toString()
            limitedInsertion(insertion, room).takeUnless { it == insertion }
        })
        background = null
        setPaddingRelative(0, host.dp(8), host.dp(4), host.dp(8))
        imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        isSaveEnabled = false
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        setSelection(length())
    }
    private val clear = host.iconButton("清空搜索", R.drawable.ui_sticker_close, host.muted) {
        input.text.clear()
        input.requestFocus()
        host.getSystemService(InputMethodManager::class.java).showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
    }
    private val cancel = host.link("取消") { close(clearText = true) }
    private val dropdown = host.col()
    private val results = host.col()
    val board = host.col()
    private val heat = DecimalFormat("0.#")
    private val query get() = postQuery(input.text.toString())
    private val current get() = host.foreground && host.pageId == page
    private var editing = false
    private var pending = false
    private val debounced = Runnable { if (current && query.isNotEmpty() && pending) fetch() }
    private var checkingAccess = false

    val header = with(host) {
        val box = row().apply {
            background = shape(secondary, 24)
            addView(iconButton("搜索", R.drawable.ui_search, muted) { submit() })
            flex(input)
            addView(clear)
        }
        row().apply {
            setPaddingRelative(dp(16), dp(8), dp(16), 0)
            flex(box)
            addView(cancel)
        }
    }

    fun attach() = with(host) {
        body.add(dropdown)
        body.add(results)
        body.add(board)
        body.requestFocus()
        input.addOnLayoutChangeListener { _, left, _, right, _, oldLeft, _, oldRight, _ ->
            if (right - left != oldRight - oldLeft) updatePrompt()
        }
        input.setOnFocusChangeListener { _, focused ->
            // A keyboard or accessibility focus move onto a suggestion must
            // not remove its button. Only cancel, submit and back dismiss it.
            if (focused && current) {
                editing = true
                scroll.scrollTo(0, 0)
                render()
            }
        }
        input.observe { value ->
            if (!current) return@observe
            // Keep the selected board in route.context, even when returning from a post.
            route = route.copy(id = value)
            scroll.scrollTo(0, 0)
            render()
            changeQuery()
        }
        input.setOnEditorActionListener { _, action, event ->
            when {
                action == EditorInfo.IME_ACTION_SEARCH -> { submit(); true }
                event?.keyCode == KeyEvent.KEYCODE_ENTER -> {
                    if (event.action == KeyEvent.ACTION_UP) submit()
                    true
                }
                else -> false
            }
        }
        header.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) = Unit
            override fun onViewDetachedFromWindow(v: View) {
                input.removeCallbacks(debounced)
                requests.next()
            }
        })
        render()
        if (query.isNotEmpty()) changeQuery()
    }

    fun back(): Boolean {
        if (!editing && input.length() == 0) return false
        close(clearText = !editing)
        return true
    }

    private fun close(clearText: Boolean) {
        editing = false
        if (clearText) input.text.clear()
        host.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(input.windowToken, 0)
        input.clearFocus()
        host.body.requestFocus()
        render()
    }

    private fun choose(topic: SearchTopic) {
        if (!current || checkingAccess) return
        close(clearText = false)
        host.selectTopic(topic.name)
    }

    private fun submit() {
        if (!current) return
        if (query.isEmpty()) {
            topics.prompt?.let { choose(it) } ?: input.requestFocus()
        } else {
            close(clearText = false)
            if (pending && !checkingAccess) fetch()
        }
    }

    // Ellipsize just the title so a long hashtag cannot push its heat out of the field.
    private fun updatePrompt() {
        val hint = topics.prompt
        val prompt = if (hint == null) "搜索帖子" else {
            val suffix = " · 热度 " + heat.format(hint.score)
            val width = input.width - input.paddingStart - input.paddingEnd
            val remaining = width - input.paint.measureText("##" + suffix)
            if (remaining < input.textSize * 2) {
                TextUtils.ellipsize(hint.tag, input.paint, width.coerceAtLeast(0).toFloat(), TextUtils.TruncateAt.END)
            } else {
                val text = TextUtils.ellipsize(hint.name, input.paint, remaining, TextUtils.TruncateAt.END)
                "#$text#" + suffix
            }
        }
        if (input.hint != prompt) input.hint = prompt
    }

    private fun render() = with(host) {
        updatePrompt()
        val hasQuery = query.isNotEmpty()
        clear.visibility = if (input.length() > 0) View.VISIBLE else View.GONE
        cancel.visibility = if (editing) View.VISIBLE else View.GONE
        results.visibility = if (hasQuery) View.VISIBLE else View.GONE
        dropdown.removeAllViews()
        if (editing && topics.prompt != null) {
            if (!hasQuery) {
                dropdown.add(label("猜你想搜", 16, ink, true), 4)
                val strip = row()
                for (topic in topics.suggested) {
                    val tag = row().apply {
                        minimumHeight = dp(48)
                        background = ripple(secondary, 20)
                        pad(12, 4)
                        addView(label(topic.tag, 14, ink, true).apply {
                            maxWidth = dp(156)
                            isSingleLine = true
                            ellipsize = TextUtils.TruncateAt.END
                        })
                        addView(label("热度 " + heat.format(topic.score), 12, muted).apply { pad(5, 0) })
                        isFocusable = true
                        contentDescription = "猜你想搜，" + topic.name + "，热度 " + heat.format(topic.score)
                        setOnClickListener { choose(topic) }
                    }
                    strip.addView(tag, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(8) })
                }
                dropdown.add(HorizontalScrollView(host).apply {
                    isHorizontalScrollBarEnabled = false
                    addView(strip)
                }, 10)
                dropdown.add(label("热门搜索", 16, ink, true), 16)
                topics.hot.forEach { addSuggestion(it, true) }
            } else {
                val matches = topics.related(query)
                if (matches.isNotEmpty()) {
                    dropdown.add(label("相关话题", 15, muted, true), 4)
                    matches.forEach { addSuggestion(it, false) }
                }
            }
        }
        val expanded = dropdown.childCount > 0
        dropdown.visibility = if (expanded) View.VISIBLE else View.GONE
        board.visibility = if (!hasQuery && !expanded) View.VISIBLE else View.GONE
    }

    private fun addSuggestion(topic: SearchTopic, showRank: Boolean) = with(host) {
        val score = "热度 " + heat.format(topic.score)
        val item = row().apply {
            background = ripple(Color.TRANSPARENT, 10)
            minimumHeight = dp(52)
            pad(4, 6)
            if (showRank) {
                addView(label(topic.rank.toString(), 17, if (topic.rank <= 3) getColor(R.color.danger) else muted, true),
                    LinearLayout.LayoutParams(dp(30), -2))
            } else {
                addView(icon(R.drawable.ui_search), LinearLayout.LayoutParams(dp(18), dp(18)).apply {
                    marginEnd = dp(12)
                })
            }
            val name = label(topic.tag, 16, ink, true).apply {
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }
            if (resources.configuration.fontScale > 1.25f || resources.configuration.screenWidthDp < 344) {
                flex(col().apply { add(name); add(label(score, 13, muted), 3) })
            } else {
                flex(name)
                addView(label(score, 13, muted).apply { gravity = Gravity.END; pad(6, 0) })
            }
            addView(icon(R.drawable.ui_chevron), LinearLayout.LayoutParams(dp(16), dp(16)))
            contentDescription = (if (showRank) "第" + topic.rank + "名，" else "相关话题，") + topic.name + "，" + score
            isFocusable = true
            setOnClickListener { choose(topic) }
        }
        dropdown.add(item)
        dropdown.divider()
    }

    fun revoke() {
        checkingAccess = true
        topics = SearchTopics.empty
        render()
        changeQuery()
    }

    fun publish(snapshot: JSONObject?) {
        topics = if (snapshot == null) SearchTopics.empty else SearchTopics.parse(snapshot)
        render()
        if (checkingAccess) {
            checkingAccess = false
            changeQuery()
        }
    }

    fun refreshResults() {
        if (query.isNotEmpty() && !pending && !checkingAccess) fetch()
    }

    private fun changeQuery() = with(host) {
        input.removeCallbacks(debounced)
        requests.next()
        pending = false
        readings.clearPage()
        results.removeAllViews()
        if (query.isNotEmpty()) {
            results.add(ProgressBar(host), 12, 32)
            if (!checkingAccess) {
                pending = true
                input.postDelayed(debounced, 220)
            }
        }
    }

    private fun fetch(cursor: String = "", more: Button? = null): Unit = with(host) {
        pending = false
        val term = query
        val ticket = requests.next()
        val previous = screenRevision
        input.removeCallbacks(debounced)
        more?.isEnabled = false
        task({
            api.request("/posts?q=" + enc(term) + if (cursor.isEmpty()) "" else "&cursor=" + enc(cursor))
        }, { page ->
            if (!current || !requests.accepts(ticket)) return@task
            val version = page.getLong("revision")
            if (more != null && version != previous) {
                changeQuery()
                return@task
            }
            val access = page.string("trendAccess")
            if (trendAccess.isNotEmpty() && access.isNotEmpty() && trendAccess != access) {
                revalidateTrends?.invoke(true)
                return@task
            }
            // A board outage must not start an immediate retry loop when
            // /posts still supplies a valid access stamp for the visible rows.
            if (trendAccess.isEmpty()) trendAccess = access
            acceptRevision(version)
            if (more != null) results.removeView(more)
            else {
                readings.clearPage()
                results.removeAllViews()
            }
            val rows = page.rows()
            if (rows.isEmpty() && more == null) results.add(label("没有找到相关帖子", 15, muted), 14)
            for (post in rows) {
                results.add(postCard(post, false), 6)
                results.divider()
            }
            val next = page.string("nextCursor")
            if (next.isNotEmpty()) {
                lateinit var button: Button
                button = button("更多结果") { fetch(next, button) }
                results.add(button, 10)
            }
            markRenderedFrame()
        }, { error ->
            if (!current || !requests.accepts(ticket)) return@task
            if (more != null) {
                more.isEnabled = true
                toast(message(error))
            } else {
                readings.clearPage()
                results.removeAllViews()
                results.add(label(message(error), 15, muted), 12)
                results.add(button("重试") { changeQuery() }, 8)
            }
        })
    }
}
