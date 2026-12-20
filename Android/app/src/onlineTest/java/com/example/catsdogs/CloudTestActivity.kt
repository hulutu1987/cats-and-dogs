package com.example.catsdogs

import android.app.Activity
import android.graphics.Typeface
import android.os.Bundle
import android.text.InputFilter
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.UUID
import java.util.concurrent.Executors

class CloudTestActivity : Activity() {
    private enum class Page { AUTH, FEED, POST, COMPOSE, ACCOUNT }
    private lateinit var cloud: TestCloud
    private lateinit var vault: Vault
    private val worker = Executors.newSingleThreadExecutor()
    private var backCallback: Any? = null
    private var page = Page.AUTH
    private lateinit var body: LinearLayout
    private lateinit var top: LinearLayout
    private lateinit var message: TextView
    private lateinit var progress: ProgressBar
    private var busy = false
    private var generation = 0
    private var article: CloudPost? = null
    private var myVote = 0
    private var draftInput: EditText? = null
    private var draftKey = ""
    private var submissionId = ""
    private var submittedText = ""
    private var submittedCity = ""
    private var draftCity = PostCity()
    private val cities by lazy {
        PostCityPicker(this,
            { vault.get("city-auto." + cloud.uid) == "1" },
            { vault.set("city-auto." + cloud.uid, if (it) "1" else "") })
    }
    private val dateFormat = DateTimeFormatter.ofPattern("MM-dd HH:mm").withZone(ZoneId.systemDefault())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        vault = Vault(this)
        cloud = TestCloud(this)
        if (cloud.uid.isEmpty()) auth(false) else timeline()
    }

    override fun onStop() { cities.cancel(); saveDraft(); super.onStop() }
    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        cities.permissionResult(code)
    }
    override fun onDestroy() { worker.shutdownNow(); super.onDestroy() }

    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    private fun row() = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
    private fun label(s: String, size: Int, muted: Boolean = false, bold: Boolean = false) = TextView(this).apply {
        text = s; textSize = size.toFloat(); setTextColor(getColor(if (muted) R.color.text_muted else R.color.text_primary))
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }
    private fun action(title: String, primary: Boolean = false, run: () -> Unit) =
        actionButton(title, if (primary) ActionStyle.PRIMARY else ActionStyle.SECONDARY) { if (!busy) run() }

    private fun tool(title: String, glyph: Int, run: () -> Unit) =
        iconButton(title, glyph) { if (!busy) run() }.apply {
            background = ripple(getColor(R.color.secondary_surface), 24)
        }

    private fun field(hintText: String, type: Int, lines: Int = 1) = EditText(this).apply {
        hint = hintText; minLines = lines
        // setSingleLine must not override the password transformation.
        setSingleLine(lines == 1)
        inputType = type
        setTextColor(getColor(R.color.text_primary)); setHintTextColor(getColor(R.color.text_muted))
        setPadding(dp(12), dp(10), dp(12), dp(10)); background = shape(getColor(R.color.secondary_surface), 14)
        minHeight = dp(48)
    }
    private fun LinearLayout.add(view: View, gap: Int = 0) {
        addView(view, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(gap) })
    }
    private fun LinearLayout.flex(view: View) = addView(view, LinearLayout.LayoutParams(0, -2, 1f).apply {
        if (childCount > 0) marginStart = dp(8)
    })

    private fun frame(next: Page, title: String) {
        saveDraft()
        draftInput = null; draftKey = ""; draftCity = PostCity(); page = next; generation++
        if (android.os.Build.VERSION.SDK_INT >= 33) configureBack()
        if (next == Page.AUTH) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val root = column().apply {
            setBackgroundColor(getColor(R.color.canvas)); fitsSystemWindows = true
        }
        val content = column().apply { setPadding(dp(16), dp(10), dp(16), dp(6)) }
        root.addView(content, LinearLayout.LayoutParams(-1, -1))
        setContentView(root)
        top = row()
        if (next !in setOf(Page.AUTH, Page.FEED)) top.addView(tool("返回", R.drawable.ui_arrow_back) { back() })
        top.flex(label(title, 24, bold = true).apply {
            setPadding(dp(if (next in setOf(Page.AUTH, Page.FEED)) 0 else 10), 0, 0, 0)
            if (next == Page.FEED) {
                showFeedWordmark(); setOnClickListener { if (!busy) timeline() }
            }
        })
        content.add(top)
        progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true; visibility = View.GONE
        }
        content.add(progress)
        message = label("", 14).apply {
            visibility = View.GONE; setTextColor(getColor(R.color.danger))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        content.add(message, 4)
        body = column().apply { setPadding(0, dp(10), 0, dp(12)) }
        val scroll = ScrollView(this).apply { isFillViewport = true; addView(body) }
        content.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
    }

    private fun failure(text: String) { message.text = text; message.visibility = View.VISIBLE }
    private fun <T> runJob(job: () -> T, afterError: () -> Unit = {}, success: (T) -> Unit) {
        if (busy) return
        getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(window.decorView.windowToken, 0)
        busy = true; progress.visibility = View.VISIBLE; message.visibility = View.GONE
        val current = generation
        worker.execute {
            val outcome = runCatching(job)
            runOnUiThread {
                if (isDestroyed || isFinishing || current != generation) return@runOnUiThread
                busy = false; progress.visibility = View.GONE
                outcome.fold(success) { error ->
                    afterError()
                    if (error is SessionEnded) {
                        draftInput = null; draftKey = ""; auth(false); failure("登录已失效，请重新登录。")
                    } else failure(errorMessage(error))
                }
            }
        }
    }

    private fun errorMessage(error: Throwable): String {
        if (error !is CloudError) return "连接失败，请检查网络后重试。"
        return when (error.reason) {
            "INVALID_EMAIL" -> "请输入有效邮箱。"
            "EMAIL_EXISTS" -> "这个邮箱已注册，可以切换到登录。"
            "WEAK_PASSWORD" -> "密码至少需要 6 个字符。"
            "EMAIL_NOT_FOUND", "INVALID_PASSWORD", "INVALID_LOGIN_CREDENTIALS" -> "邮箱或密码不正确。"
            "USER_DISABLED" -> "此账号已停用。"
            "RESOURCE_EXHAUSTED", "TOO_MANY_ATTEMPTS_TRY_LATER" -> "请求过于频繁，或测试配额已用完，请稍后再试。"
            "PERMISSION_DENIED" -> "当前账号没有执行此操作的权限。"
            "NOT_FOUND" -> "这篇贴文已无法访问，请返回并刷新。"
            else -> "云端暂未完成操作（HTTP ${error.status}），请稍后重试。"
        }
    }

    private fun auth(register: Boolean) {
        frame(Page.AUTH, getString(R.string.app_name))
        body.addBrandMark()
        body.add(label(if (register) "创建测试账号" else "登录测试账号", 22, bold = true))
        body.add(label("线上文字社区", 15, muted = true), 6)
        val mail = field("邮箱", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS).apply {
            setAutofillHints(View.AUTOFILL_HINT_EMAIL_ADDRESS)
        }
        val pass = field("密码", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD).apply {
            setAutofillHints(if (register) "newPassword" else View.AUTOFILL_HINT_PASSWORD)
        }
        body.add(mail, 16); body.add(pass, 10)
        body.add(action(if (register) "注册" else "登录", true) {
            val email = mail.text.toString().trim(); val password = pass.text.toString()
            if (!android.util.Patterns.EMAIL_ADDRESS.matcher(email).matches()) failure("请输入有效邮箱。")
            else if (password.length < 6) failure("密码至少需要 6 个字符。")
            else runJob({ cloud.login(register, email, password) }) { timeline() }
        }, 16)
        body.add(action(if (register) "已有账号，登录" else "注册账号") { auth(!register) }, 10)
    }

    private fun timeline() {
        frame(Page.FEED, "首页")
        top.addView(tool("我", R.drawable.ui_user) { account() })
        val tools = row()
        tools.flex(action("刷新") { timeline() })
        tools.flex(action("发帖", true) { compose() })
        body.add(tools)
        loadPosts("")
    }

    private fun loadPosts(cursor: String, more: Button? = null) {
        runJob({ cloud.list(null, cursor) }) { page ->
            more?.visibility = View.GONE
            if (cursor.isEmpty() && page.entries.isEmpty()) body.add(label("还没有公开贴文。", 16, muted = true), 16)
            for (post in page.entries) {
                val card = column().apply {
                    background = ripple(getColor(R.color.secondary_surface), 14); setPadding(dp(14), dp(12), dp(14), dp(12))
                    add(byline(post)); add(label("", 17).apply { text = stickerText(post.text); maxLines = 5; ellipsize = TextUtils.TruncateAt.END }, 8)
                    isFocusable = true; contentDescription = "查看贴文，" + authorLabel(post) + "，" + origin(post) + "，" + post.text.take(80)
                    setOnClickListener { if (!busy) detail(post) }
                }
                body.add(card, 10)
            }
            if (page.next.isNotEmpty()) {
                lateinit var next: Button
                next = action("更多贴文") { loadPosts(page.next, next) }
                body.add(next, 10)
            }
        }
    }

    private fun authorLabel(item: CloudPost) =
        if (item.author == cloud.uid) "我" else "用户 " + item.author.take(6)

    private fun origin(item: CloudPost) =
        postOriginLine(item.model, item.city, runCatching { Instant.parse(item.created) }.getOrNull())

    private fun byline(item: CloudPost, comment: Boolean = false): LinearLayout = row().apply {
        val side = avatarSide(if (comment) 34 else 40)
        val who = authorLabel(item)
        val initial = if (item.author == cloud.uid) cloud.email else item.author
        addView(avatar(initial, if (comment) 34 else 40), LinearLayout.LayoutParams(side,side))
        val info = if (comment) runCatching { dateFormat.format(Instant.parse(item.created)) }.getOrDefault("")
            else origin(item)
        flex(column().apply {
            add(label(who, 16, bold = true))
            if (info.isNotEmpty()) add(label(info, 13, muted = true), 3)
        })
    }

    private fun account() {
        frame(Page.ACCOUNT, "我")
        body.add(row().apply {
            val side = avatarSide(54)
            addView(avatar(cloud.email, 54), LinearLayout.LayoutParams(side, side))
            flex(label(cloud.email, 19, bold = true))
        })
        body.add(cities.controls(settingsOnly = true), 16)
        body.add(android.widget.Switch(this).apply {
            text = "猫猫赞与狗狗赞动画"
            setTextColor(getColor(R.color.text_primary))
            minimumHeight = dp(48)
            isChecked = vault.get("pet-motion." + cloud.uid) != "off"
            setOnCheckedChangeListener { _, enabled ->
                vault.set("pet-motion." + cloud.uid, if (enabled) "" else "off")
            }
        }, 8)
        body.add(actionButton("退出登录", ActionStyle.DESTRUCTIVE) { runJob({ cloud.logout() }) { article = null; auth(false) } }, 20)
    }

    private fun editor(parent: String?, max: Int, hint: String): EditText {
        val key = "cloud-draft." + cloud.uid + "." + (parent ?: "post")
        val saved = runCatching { org.json.JSONObject(vault.get(key)) }.getOrNull()
        draftKey = key; submissionId = saved?.optString("id").orEmpty().ifEmpty { UUID.randomUUID().toString() }
        submittedText = saved?.optString("submitted").orEmpty()
        draftCity = if (parent == null && saved != null)
            PostCity.saved(saved.optString("locationCity"), saved.optBoolean("cityAutomatic"))
            else PostCity()
        submittedCity = if (parent == null) originLabel(saved?.optString("submittedCity")) else ""
        return field(hint, InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES, if (parent == null) 5 else 2).apply {
            // Android LengthFilter counts UTF-16; the service counts Unicode code points.
            filters = arrayOf(InputFilter.LengthFilter(max * 2))
            setText(saved?.optString("text").orEmpty()); enableStickers(); setSelection(text.length); draftInput = this
        }
    }

    private fun saveDraft() {
        val input = draftInput ?: return
        if (draftKey.isEmpty()) return
        val text = input.text.toString()
        vault.set(draftKey, if (text.isBlank() && (draftCity.name.isEmpty() || draftCity.automatic)) "" else obj(
            "text" to text, "id" to submissionId, "submitted" to submittedText,
            "locationCity" to draftCity.name, "cityAutomatic" to draftCity.automatic, "submittedCity" to submittedCity).toString())
    }

    private fun publish(input: EditText, parent: String?, done: () -> Unit) {
        val text = input.text.toString().trim()
        val max = if (parent == null) 3000 else 1000
        if (text.isEmpty() || text.codePointCount(0, text.length) > max) { failure("请输入 1–${max} 个字。"); return }
        if (parent == null && cities.available(draftCity) != draftCity) {
            saveDraft()
            compose()
            failure("自动添加城市已关闭或未获授权，请重新确认。")
            return
        }
        if (submittedText.isNotEmpty() && (text != submittedText || draftCity.name != submittedCity)) submissionId = UUID.randomUUID().toString()
        val model = if (parent == null) androidModel() else ""
        val city = if (parent == null) draftCity.name else ""
        cities.cancel()
        submittedCity = city; submittedText = text; saveDraft(); input.isEnabled = false
        val id = submissionId
        runJob({ cloud.publish(parent, id, text, model, city) }, { input.isEnabled = true }) {
            vault.set(draftKey, ""); draftKey = ""; draftInput = null; done()
        }
    }

    private fun compose() {
        frame(Page.COMPOSE, "编辑")
        val input = editor(null, 3000, "贴文正文")
        body.add(row().apply {
            flex(label("公开贴文", 18, bold = true))
            addView(stickerButton(input, 3000))
        })
        body.add(input, 10)
        body.add(label("发布设备 · " + androidModel(), 13, muted = true), 10)
        body.add(cities.controls(draftCity, editable = { !busy }) { draftCity = it; saveDraft() }, 6)
        body.add(action("发布", true) { publish(input, null) { timeline() } }, 12)
    }

    private fun detail(initial: CloudPost) {
        article = initial
        frame(Page.POST, "贴文")
        top.addView(tool("刷新", R.drawable.ui_refresh) { detail(initial) })
        runJob({ Triple(cloud.post(initial.id), cloud.vote(initial.id), cloud.list(initial.id)) }) { (post, ownVote, comments) ->
            article = post; myVote = ownVote
            body.add(byline(post)); body.add(label("", 19).apply { text = stickerText(post.text) }, 10)
            val votes = row()
            val buttons = mutableListOf<PetButton>()
            fun showVote() = buttons.forEach { it.show(myVote == it.pet.value) }
            for (pet in Pet.entries) {
                val button = PetButton(this, pet) {
                    if (!busy) {
                        val target = pet.next(myVote)
                        runJob({ cloud.setVote(post.id, target) }) {
                            myVote = target
                            showVote()
                            if (target != 0) buttons.first { it.pet == pet }.celebrate(vault.get("pet-motion." + cloud.uid) != "off")
                        }
                    }
                }
                buttons.add(button)
                votes.flex(button)
            }
            showVote()
            body.add(votes, 12)
            val input = editor(post.id, 1000, "写评论")
            body.add(input, 20)
            body.add(row().apply {
                addView(stickerButton(input, 1000))
                flex(action("发表评论", true) { publish(input, post.id) { detail(post) } })
            }, 8)
            body.add(label("评论", 18, bold = true), 18)
            showComments(post, comments)
        }
    }

    private fun showComments(post: CloudPost, page: CloudPage) {
        for (comment in page.entries) {
            body.add(byline(comment, comment = true), 12); body.add(label("", 16).apply { text = stickerText(comment.text) }, 4)
        }
        if (page.next.isEmpty()) return
        lateinit var more: Button
        more = action("更多评论") {
            runJob({ cloud.list(post.id, page.next) }) { next -> more.visibility = View.GONE; showComments(post, next) }
        }
        body.add(more, 12)
    }

    private fun back() {
        if (busy) return
        if (page in setOf(Page.POST, Page.COMPOSE, Page.ACCOUNT)) timeline() else finish()
    }

    @android.annotation.TargetApi(33)
    private fun configureBack() {
        val capturesBack = page in setOf(Page.POST, Page.ACCOUNT, Page.COMPOSE)
        val previous = backCallback as? android.window.OnBackInvokedCallback
        if (capturesBack && previous == null) {
            val callback = android.window.OnBackInvokedCallback { back() }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
            backCallback = callback
        } else if (!capturesBack && previous != null) {
            onBackInvokedDispatcher.unregisterOnBackInvokedCallback(previous)
            backCallback = null
        }
    }

    // API 28–32 dispatches the legacy callback. Subsequent versions use configureBack.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Deprecated("Legacy Android back dispatch")
    override fun onBackPressed() = back()
}
