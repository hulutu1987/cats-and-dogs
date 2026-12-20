package com.example.catsdogs

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.*
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.UUID
import java.util.concurrent.Executors

internal data class Route(val page: String, val id: String = "", val context: String = "")
private data class PrimaryTab(val page: String, val title: String, val icon: Int, val accessibilityLabel: String = title)
private val primaryTabs = listOf(
    PrimaryTab("feed", "首页", R.drawable.ui_home),
    PrimaryTab("trends", "热榜", R.drawable.ui_trends),
    PrimaryTab("me", "我", R.drawable.ui_user),
    PrimaryTab("studio", "编辑", R.drawable.ui_editor, "编辑贴文")
)

internal data class Feed(val items: List<JSONObject>, val cursor: String, val revision: Long, val access: String,
                         val home: HomeSnapshot? = null)
internal fun uid() = UUID.randomUUID().toString()
internal fun time(item: JSONObject) = DateTimeFormatter.ofPattern("MM月dd日 HH:mm").withZone(ZoneId.systemDefault()).format(Instant.ofEpochSecond(item.optLong("createdAt")))

class MainActivity: Activity() {
    internal val cities by lazy {
        val key = "autoCity:" + BuildConfig.ENDPOINT
        PostCityPicker(this, { setting(key, false) }, { setSetting(key, it) })
    }
    internal val api=Api { assets.open("live.js").bufferedReader().use { it.readText() } }
    internal val inlineLanguage=InlineLanguage(this)
    internal val readings=ReadingTracker(this)
    internal val receivedReactions=ReceivedReactions()
    internal var cancelWriting: (() -> Unit)? = null
    internal var revalidateTrends: ((Boolean) -> Unit)? = null
    internal var trendAccess = ""
    internal var topicSearch: TopicSearch? = null
    internal var refreshStats: (()->Unit)?=null
    internal var refreshConnections: (() -> Unit)? = null
    internal lateinit var mediaFiles: MediaFiles
        private set
    internal val postExports by lazy { PostExports(this) }
    internal val voiceCapture=VoiceCapture(this)
    internal val voicePlayback = VoicePlayback(this)
    internal val voiceDurations = VoiceDurations(this)
    internal val transcripts = TranscriptExpansion()
    internal var replyAudio: MediaDraft?=null
    internal var voiceImport:VoiceImport?=null
    internal var feedTopic=""
    internal lateinit var vault: Vault
    internal lateinit var languageTools: LanguageTools
    internal lateinit var root: LinearLayout
    internal lateinit var wrap: LinearLayout
    internal lateinit var bar: LinearLayout
    internal lateinit var body: LinearLayout
    internal lateinit var scroll: ScrollView
    internal var me=JSONObject()
    internal var avatarEditor: AvatarEditor? = null
    internal val avatarCache = AvatarCache()
    internal val shelf by lazy { DraftShelf(this) }
    internal var acceptedMedia: StudioSelection? = null
    internal var importBusy = false
    internal var insertionParagraph: Int? = null
    internal var submittingDraft: String? = null
    internal var feed: Feed?=null
    internal var ownFeed: Feed?=null
    internal var revision = -1L
    internal var screenRevision = -1L
        set(value) {
            field = value
            if (foreground && route.page != "auth" && route.page != "startup") live.bind(pageId, value)
            else live.stop()
        }
    internal var feedOffset=0
    internal var route=Route("auth")
    internal val history=mutableListOf<Route>()
    internal var pageId=0
    internal var foreground=false
    internal var pendingCamera: Uri?=null
    internal var pendingLink: Route?=null
    internal var activeDialog: AlertDialog?=null
    internal var commentEditor: AlertDialog?=null
    internal val detailReads = DetailReads()
    internal val timelineRefresh = TimelineRefresh()
    internal val homeUpdates = HomeUpdates(this)
    internal var homeOverlay: HomeOverlay? = null
    internal var recheckRepost: ((Long?) -> Boolean)? = null
    private var deferredEditorPage: Int?=null
    internal var reportEditor: AlertDialog?=null
    internal var replyTranscript=""
    internal var replyText=""
    internal var replyParent=""
    internal var replyPost=""
    internal var openCommentFor=""
    internal var replyKey=uid()
    internal val repeatKeys=mutableMapOf<String,String>()
    private val worker=Executors.newFixedThreadPool(4)
    private val photos=Executors.newFixedThreadPool(3)
    private val main=Handler(Looper.getMainLooper())
    private var modernBack: Any?=null
    @android.annotation.TargetApi(33)
    private fun updateBackGesture() {
        val handle=(route.page=="feed" && feedTopic.isNotBlank()) || history.isNotEmpty() || (api.token.isNotBlank() && route.page!="feed") || (route.page=="auth" && route.id in setOf("register","reset"))
        if(handle && modernBack==null) {
            val callback=android.window.OnBackInvokedCallback { navigateBack() }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
            modernBack=callback
        } else if(!handle && modernBack!=null) {
            onBackInvokedDispatcher.unregisterOnBackInvokedCallback(modernBack as android.window.OnBackInvokedCallback)
            modernBack=null
        }
    }
    private var restoredRoute: Route?=null
    private val draftSave=Runnable { persistDraft() }
    internal fun draftChanged() {
        main.removeCallbacks(draftSave); main.postDelayed(draftSave,300)
    }
    private var first=true
    internal val live = LiveRevision(api, main, ::onRevision, ::onRevisionFailure)
    private val photoCache=object: android.util.LruCache<String,Bitmap>(12*1024) {
        override fun sizeOf(key: String, value: Bitmap)= maxOf(1,value.allocationByteCount/1024)
    }
    private data class PhotoSlot(val path: String,val scope: String,var active: Boolean=false)
    private val photoSlots=java.util.WeakHashMap<ImageView,PhotoSlot>()
    private var photoFramePending=false
    private val photoWaiters=mutableMapOf<String,MutableList<ImageView>>()
    private fun editingComment() = detailReads.keepEditor(route, replyPost,
        commentEditor === activeDialog && commentEditor?.isShowing == true)

    private fun refreshBehindEditor(error: Throwable? = null): Boolean {
        if (editingComment()) {
            if (error == null) reload(automatic = true)
            else {
                redactDetail()
                displayError(error)
            }
            return true
        }
        val report = reportEditor ?: return false
        if (report !== activeDialog || !report.isShowing) return false
        // Keep the report form, but hide the unverified target until the form closes.
        deferredEditorPage = pageId
        screenRevision = -1
        readings.clearPage()
        loading()
        return true
    }

    private fun redactDetail() {
        commentEditor?.setTitle(if (replyParent.isEmpty()) "写评论" else "回复评论")
        readings.clearPage()
        photoSlots.clear()
    }

    internal fun editorClosed(editor: AlertDialog) {
        if (commentEditor === editor) commentEditor = null
        else if (reportEditor === editor) reportEditor = null
        else return
        val page = deferredEditorPage
        deferredEditorPage = null
        if (page == pageId && foreground) reload()
    }

    private val communityPages = setOf("feed","mine","post","author","publicMe","sharedProfile",
        "connections","notices","trends","search","studio","preview","blocks","me")
    private var retryDelay = 500L
    private val retryPage = Runnable {
        if (foreground && screenRevision < 0 && api.token.isNotBlank() && route.page in communityPages) reload()
    }

    private fun onRevision(status: RevisionStatus) {
        if (!foreground || screenRevision < 0 || isFinishing || isDestroyed) return
        val changed = status.version != screenRevision
        val refreshBoard = revalidateTrends
        if (refreshBoard != null) {
            if (trendSnapshotRevoked(trendAccess, status.trendAccess, changed)) {
                invalidate()
                refreshBoard(true)
            } else if (changed) {
                acceptRevision(status.version)
                topicSearch?.refreshResults()
            }
            return
        }
        val page = timelinePage()
        if (!changed && !timelineRefresh.revoked(page, status.trendAccess)) return
        if (timelineRefresh.canRefresh(page, screenRevision, status) &&
            (activeDialog?.isShowing != true || editingComment())) {
            // Keep the security watch bound until the replacement is accepted.
            if (timelineRefresh.reading(page)) return
            val read = timelineRefresh.start(page, status.version)
            if (read != null) {
                refreshTimelineBody(read)
                return
            }
        }
        invalidate()
        if (refreshBehindEditor() || recheckRepost?.invoke(status.version) == true) return
        if (route.page in setOf("connections","blocks") && activeDialog?.isShowing != true) {
            refreshConnections?.let { it(); return }
        }
        if (route.page in communityPages) {
            // Never retain another user's revoked content behind a dialog.
            activeDialog?.dismiss()
            reload(automatic = true)
        } else if (activeDialog?.isShowing != true) reload()
    }

    internal fun acceptTimelineRead(read: TimelineRefresh.Read, version: Long, access: String): Boolean {
        val page = timelinePage()
        if (!foreground || !timelineRefresh.current(read, page)) return false
        if (!timelineRefresh.accepts(read, page, screenRevision, version, access) ||
            (activeDialog?.isShowing == true && !editingComment())) {
            invalidate()
            if (!refreshBehindEditor() && recheckRepost?.invoke(null) != true) {
                activeDialog?.dismiss()
                reload(automatic = true)
            }
            return false
        }
        receivedReactions.beginPage(true)
        readings.clearPage()
        // Only a validated, same-user, same-page access stamp reaches here.
        // Keep currently visible images while advancing a social revision. An
        // attachment change, withdrawal or account switch takes the invalidation path.
        if (version != revision) {
            val visible = photoSlots.values.filter { it.active }.mapNotNull { slot ->
                photoCache.get(photoKey(slot.path, slot.scope))?.let { slot to it }
            }
            acceptRevision(version)
            visible.forEach { (slot, bitmap) ->
                photoCache.put(photoKey(slot.path, slot.scope), bitmap)
            }
        }
        photoSlots.clear()
        return true
    }

    internal fun timelineReadFailed(read: TimelineRefresh.Read, error: Throwable) {
        if (timelineRefresh.current(read, timelinePage())) onRevisionFailure(error)
    }

    private fun onRevisionFailure(error: Throwable) {
        if (!foreground || isFinishing || isDestroyed) return
        invalidate()
        if (error is HttpFailure && error.status == 401) clearSession()
        else if (screenRevision >= 0 && revalidateTrends != null) revalidateTrends?.invoke(true)
        else if (screenRevision >= 0 && route.page in communityPages &&
            !refreshBehindEditor(error) && recheckRepost?.invoke(null) != true) {
            activeDialog?.dismiss()
            displayError(error)
        }
    }

    // Reads that only affect profile statistics do not necessarily change the revision.
    private val statsPulse = object : Runnable {
        override fun run() {
            if (!foreground) return
            if (activeDialog?.isShowing != true) refreshStats?.invoke()
            if (screenRevision < 0 && api.token.isNotBlank() &&
                route.page !in setOf("auth","startup")) {
                task({ api.request("/revision") }, {}, { if (it is HttpFailure && it.status == 401) clearSession() })
            }
            main.postDelayed(this, 30_000)
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if(android.os.Build.VERSION.SDK_INT>=33) setRecentsScreenshotEnabled(false)
        val light=(resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK)!=android.content.res.Configuration.UI_MODE_NIGHT_YES
        window.decorView.systemUiVisibility=if(light) View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0
        languageTools=LanguageTools(this)
        vault=Vault(this)
        mediaFiles=MediaFiles(this,vault)
        mediaFiles.cleanTemporary()
        shelf.moveLegacyEnvelope()
        api.token=vault.get("session")
        if(state==null) intentRoute(intent)?.let { pendingLink=it }
        if(state!=null && api.token.isNotEmpty()) {
            val saved=state.getString("routePage")
            if(saved!=null && saved !in setOf("auth","startup")) restoredRoute=Route(saved,state.getString("routeId").orEmpty(),state.getString("routeContext").orEmpty())
            state.getParcelableArrayList<Bundle>("routes")?.forEach { value->history.add(Route(value.getString("page").orEmpty(),value.getString("id").orEmpty(),value.getString("context").orEmpty())) }
            feedTopic=state.getString("feedTopic").orEmpty()
            feedOffset=state.getInt("feedOffset",0)
        }
        insertionParagraph = state?.getInt("insertionParagraph", -1)?.takeIf { it >= 0 }
        state?.getBundle("voiceImport")?.let { box->
            voiceImport=VoiceImport(box.getString("post").orEmpty(),box.getString("parent").orEmpty(),box.getString("name").orEmpty(),
                box.getString("uri")?.let(Uri::parse),box.getBoolean("ready"))
        }
        if(state?.getBoolean("compose")==true) {
            if (restoredRoute?.page != "compose") restoredRoute=Route("compose"); pendingCamera=state.getString("capture")?.let { Uri.parse(it) }
        }
        root=col().apply { setBackgroundColor(paper); gravity=Gravity.CENTER_HORIZONTAL }
        root.setOnApplyWindowInsetsListener { view, insets ->
            view.setPadding(insets.systemWindowInsetLeft,insets.systemWindowInsetTop,insets.systemWindowInsetRight,insets.systemWindowInsetBottom)
            insets.consumeSystemWindowInsets()
        }
        wrap=col()
        root.addView(wrap,LinearLayout.LayoutParams(-1,-1))
        root.addOnLayoutChangeListener { _,left,_,right,_,_,_,_,_ ->
            val width=minOf(right-left-root.paddingLeft-root.paddingRight,dp(700))
            if(width>0 && wrap.layoutParams.width!=width) wrap.layoutParams=LinearLayout.LayoutParams(width,-1)
        }
        setContentView(root)
        route=if(api.token.isEmpty()) Route("auth") else Route("startup")
    }
    override fun onStart() {
        super.onStart()
        foreground=true
        if(api.token.isNotBlank()) PushBridge.resume(this)
        if(!first && route.page in setOf("feed","mine","post","author","publicMe","sharedProfile","connections","notices","me","blocks","support","privacy","trends","search","profileLink","studio","preview")) {
            reload()
        } else if(first) { first=false; reload() }
        else if(api.token.isNotEmpty()) {
            task({ api.request("/me") }, { me=it }, { if(it is HttpFailure && it.status==401) clearSession() else toast(message(it)) })
        }
        if (screenRevision >= 0) live.bind(pageId, screenRevision)
        main.postDelayed(statsPulse, 30_000)
    }
    override fun onWindowFocusChanged(focus: Boolean) { super.onWindowFocusChanged(focus); readings.viewportChanged() }
    override fun onPause() {
        voicePlayback.stop()
        super.onPause()
    }
    override fun onStop() {
        homeOverlay?.clear()
        homeOverlay = null
        timelineRefresh.clear()
        super.onStop()
        cities.cancel()
        cancelWriting?.invoke()
        foreground=false
        inlineLanguage.reset(); readings.clearPage()
        main.removeCallbacks(draftSave)
        persistDraft()
        live.stop()
        api.pause()
        main.removeCallbacks(retryPage)
        main.removeCallbacks(statsPulse)
        revalidateTrends=null; trendAccess=""; topicSearch=null; refreshStats=null; refreshConnections=null
        voiceCapture.cancel()
        languageTools.close()
        if(route.page in setOf("feed","mine","post","author","publicMe","sharedProfile","connections","notices","me","blocks","support","privacy","trends","search","profileLink","studio","preview")) {
            rememberScroll(); pageId++; activeDialog?.dismiss()
            wrap.removeAllViews()
        }
    }
    override fun onSaveInstanceState(out: Bundle) {
        super.onSaveInstanceState(out)
        val destination = if (route.page == "startup") pendingLink ?: restoredRoute ?: Route("feed") else route
        if(api.token.isNotBlank()) {
            out.putString("feedTopic",feedTopic); out.putString("routePage", destination.page); out.putString("routeId",destination.id); out.putString("routeContext",destination.context)
            out.putParcelableArrayList("routes",ArrayList(history.map { item->Bundle().apply { putString("page",item.page); putString("id",item.id);putString("context",item.context) } }))
            out.putInt("feedOffset",if(route.page=="feed" && ::scroll.isInitialized) scroll.scrollY else feedOffset)
        }
        voiceImport?.let { pick->out.putBundle("voiceImport",Bundle().apply {
            putString("post",pick.post); putString("parent",pick.parent); putString("name",pick.name); putString("uri",pick.uri?.toString()); putBoolean("ready",pick.ready)
        }) }
        insertionParagraph?.let { out.putInt("insertionParagraph", it) }
        out.putBoolean("compose",destination.page=="compose"); out.putString("capture",pendingCamera?.toString())
    }
    internal fun persistDraft() {
        if(api.token.isBlank() || me.string("id").isBlank()) return
        val payload=obj("owner" to me.string("id"),"audio" to replyAudio?.json(),"comment" to replyText,"transcript" to replyTranscript,
            "parent" to replyParent,"post" to replyPost,"replyKey" to replyKey)
        vault.set("replyDraft."+shelf.scope(),if(replyAudio==null && replyText.isBlank()) "" else payload.toString())
    }
    private fun restoreDraft() {
        val value=runCatching { JSONObject(vault.get("replyDraft."+shelf.scope())) }.getOrNull() ?: return
        if(value.string("owner")!=me.string("id")) return
        val legacyText=value.string("text")
        val photoRef=value.string("photoRef")
        val stored=if (photoRef.isBlank()) null else runCatching { JSONObject(vault.get("draftPhoto."+shelf.scope())) }.getOrNull()
        val image=if(stored?.string("id")==photoRef) stored.string("data") else value.string("image")
        val video=mediaFiles.restore(value.optJSONObject("video"))
        if (legacyText.isNotBlank() || image.isNotBlank() || video!=null) {
            val id=value.string("key").ifBlank { uid() }
            val legacy=StudioDraft(id=id, city=PostCity.removed, text=legacyText, visibility=value.string("visibility").ifBlank { "public" }, key=id)
            if (image.isNotBlank()) {
                val bytes=android.util.Base64.decode(image,android.util.Base64.DEFAULT)
                val file=bytes.inputStream().use { mediaFiles.save(it,4L*1024*1024,0) }
                legacy.media.add(Attachment("image",local=file,converted=value.optBoolean("photoConverted")))
            }
            if (video!=null) legacy.media.add(Attachment("video",local=video))
            shelf.save(legacy, false)
        }
        replyAudio=mediaFiles.restore(value.optJSONObject("audio"))
        replyTranscript=value.string("transcript"); replyText=value.string("comment"); replyPost=value.string("post"); replyParent=value.string("parent"); replyKey=value.string("replyKey").ifBlank { uid() }
        persistDraft(); vault.set("draftPhoto."+shelf.scope(),"")
    }
    override fun onDestroy() {
        live.close()
        api.close()
        main.removeCallbacksAndMessages(null); inlineLanguage.close(); readings.close(); languageTools.close(); worker.shutdownNow(); photos.shutdownNow()
        super.onDestroy()
    }
    override fun onNewIntent(value: Intent) {
        super.onNewIntent(value)
        setIntent(value)
        val next=intentRoute(value)
        if(api.token.isEmpty() || me.string("id").isBlank()) pendingLink=next
        else { history.clear(); go(next ?: Route("feed"), false) }
    }
    private fun intentRoute(value: Intent?): Route? {
        val notification=value?.getStringExtra("notificationId").orEmpty()
        if(notification.matches(Regex("[a-zA-Z0-9_-]{1,128}"))) return Route("notification",notification)
        val uri=value?.data ?: return null
        val parts=uri.pathSegments
        if(!acceptsCommunityLink(uri.scheme) || parts.isEmpty()) return null
        val safe=Regex("[A-Za-z0-9_-]{1,128}")
        val id=parts[0].takeIf { it.matches(safe) } ?: return null
        if(uri.host=="profile" && parts.size==1) return Route("sharedProfile",id)
        if(uri.host!="post") return null
        val comment=when {
            parts.size==1 -> uri.getQueryParameter("commentId").orEmpty()
            parts.size==3 && parts[1]=="comment" -> parts[2]
            else -> return null
        }
        return if(comment.isEmpty() || comment.matches(safe)) Route("post",id,comment) else null
    }
    // API 28–32 dispatches the legacy callback. API 33+ uses updateBackGesture.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Deprecated("Legacy Android back dispatch")
    override fun onBackPressed() = navigateBack()
    internal var profileLeave: (() -> Boolean)? = null
    internal fun navigateBack() {
        if (topicSearch?.back() == true) return
        if (route.page == "profile" && profileLeave?.invoke() == true) return
        if (route.page == "avatar" && avatarEditor?.back() == true) return
        if(route.page=="feed" && feedTopic.isNotBlank()) { feedTopic=""; feed=null; feedOffset=0; reload() }
        else if(history.isNotEmpty()) go(history.removeAt(history.lastIndex),false)
        else if(route.page=="auth" && route.id.isNotEmpty() && route.id!="login") go(Route("auth","login"),false)
        else if(route.page!="feed" && api.token.isNotEmpty()) go(Route("feed"),false)
        else super.onBackPressed()
    }
    internal fun selectPrimaryTab(page: String) {
        history.clear()
        if (route.page != page) {
            go(Route(page), false)
        } else if (page == "studio" || page == "trends" || page == "me") {
            reload()
        } else {
            scroll.smoothScrollTo(0, 0)
        }
    }
    internal fun rememberScroll() {
        if(route.page=="feed" && ::scroll.isInitialized && scroll.isShown && body.childCount>0 && feed!=null && screenRevision>=0) feedOffset=scroll.scrollY
    }
    internal fun go(to: Route, push: Boolean=true) {
        profileLeave = null
        avatarEditor = null
        rememberScroll()
        activeDialog?.dismiss()
        if(to.page!="post" || to.id!=openCommentFor) openCommentFor=""
        if(push && route!=to) history.add(route)
        val fastMove = foreground && timelineRefresh.movingBetweenPages(timelinePage(), to, screenRevision)
        route=to
        reload()
        if (fastMove && route == to) skipTransientLoader()
    }

    // Do not draw an empty body between the previous frame and a quick local
    // read. No blocking work, screenshots or stale views. A slow read still
    // shows progress, and errors, navigation and backgrounding release at once.
    private fun skipTransientLoader() {
        val page = pageId
        val deadline = android.os.SystemClock.uptimeMillis() + 120L
        val observer = root.viewTreeObserver
        if (!observer.isAlive) return
        observer.addOnPreDrawListener(object : android.view.ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (pageId == page && foreground && screenRevision < 0 && body.childCount == 1 &&
                    body.getChildAt(0) is ProgressBar && android.os.SystemClock.uptimeMillis() < deadline) {
                    root.postInvalidateOnAnimation()
                    return false
                }
                if (observer.isAlive) observer.removeOnPreDrawListener(this)
                return true
            }
        })
    }
    internal fun reload(automatic: Boolean = false) {
        transcripts.bind(route.id.takeIf { route.page == "post" })
        timelineRefresh.clear()
        val livePage = route.page == "feed" || route.page == "post" || route.page == "mine"
        receivedReactions.beginPage(automatic && livePage)
        val offset = if (automatic && (livePage || route.page == "studio")) scroll.scrollY else 0
        if (automatic && route.page == "feed") feedOffset = offset
        main.removeCallbacks(retryPage)
        if (editingComment()) {
            // Keep pageId and the dialog alive: the editor's send, recording and
            // transcription callbacks still belong to this page. Only replace the body.
            screenRevision = -1
            redactDetail()
            detailPage(scroll.scrollY, retainEditor = true)
            return
        }
        pageId++
        if(android.os.Build.VERSION.SDK_INT>=33) updateBackGesture()
        screenRevision=-1
        when(route.page) {
            "auth" -> authPage(route.id.ifBlank { "login" })
            "startup" -> {
                frame(getString(R.string.app_name), false); loading()
                task({ api.request("/me") }, { user -> startAccount(user); go(pendingLink ?: restoredRoute ?: Route("feed"),false); pendingLink=null; restoredRoute=null }, ::displayError)
            }
            "feed", "mine" -> feedPage(route.page=="mine", offset)
            "post" -> detailPage(offset)
            "compose" -> composePage()
            "studio" -> studioPage(offset)
            "preview" -> previewPost()
            "author", "publicMe", "sharedProfile" -> authorPage()
            "profileLink" -> profileLinkPage()
            "notices" -> noticesPage()
            "notification" -> resolveNotification()
            "me" -> mePage()
            "profile" -> editProfile()
            "avatar" -> avatarPage()
            "connections" -> connectionsPage()
            "trends" -> trendsPage()
            "search" -> searchPage()
            "settings" -> settingsPage()
            "aiSettings" -> aiSettingsPage()
            "privacy" -> privacyPage()
            "blocks" -> connectionsPage()
            "support" -> supportPage()
            "about" -> aboutPage()
            else -> go(Route("feed"),false)
        }
    }
    internal fun cachedImageBytes() = photoCache.size() * 1024L + api.cachedBytes() +
        avatarCache.snapshot().entries.sumOf { it.value.allocationByteCount.toLong() + it.key.length * 2L }
    internal fun clearContentCache() {
        voiceDurations.clear()
        invalidate()
        photoSlots.clear()
        avatarCache.evictAll()
        api.clearCachedImages()
    }
    internal fun invalidate(clearHint: Boolean = true) {
        if (clearHint) homeOverlay?.clear()
        timelineRefresh.clear(); inlineLanguage.reset(); feed=null; ownFeed=null
        photoCache.evictAll(); photoWaiters.clear(); revision=-1
    }
    internal fun acceptRevision(r: Long) {
        retryDelay = 500L
        main.removeCallbacks(retryPage)
        if(revision!=r) { invalidate(clearHint = false); revision=r }
        screenRevision=r
    }
    // Called only after a timeline/board body has actually been replaced. A
    // frame commit is later than SSE receipt and earlier than display scanout.
    // Neither identifiers nor any rendered text are included in this marker.
    internal fun markRenderedFrame() {
        if (!BuildConfig.DEBUG || !api.publicTest || !foreground ||
            android.os.Build.VERSION.SDK_INT < 29 || !root.isHardwareAccelerated) return
        val page = pageId
        val version = screenRevision
        val tree = root.viewTreeObserver
        if (tree.isAlive) tree.registerFrameCommitCallback {
            if (foreground && page == pageId && version == screenRevision)
                android.util.Log.d("CatsDogsSync", "frame-commit elapsedMs=" + android.os.SystemClock.elapsedRealtime())
        }
    }
    internal fun startAccount(user: JSONObject) {
        me = user
        homeUpdates.bind()
        mediaFiles = MediaFiles(this, vault, shelf.scope())
        shelf.migrateMedia(mediaFiles)
        restoreDraft()
    }
    internal var logoutRequested = false
    internal fun clearSession(discardAccountDrafts: Boolean = logoutRequested) {
        logoutRequested = false
        avatarCache.evictAll()
        avatarEditor = null
        voicePlayback.stop()
        voiceDurations.clear()
        transcripts.bind(null)
        homeUpdates.reset(discardAccountDrafts)
        if (me.string("id").isNotEmpty()) {
            if (discardAccountDrafts) {
                shelf.clearAccount()
                mediaFiles.clear()
            } else persistDraft()
        }
        voiceCapture.cancel()
        pendingCamera?.let { CaptureProvider.forget(this, it) }
        pendingCamera = null
        restoredRoute = null
        mediaFiles.cleanTemporary()
        mediaFiles = MediaFiles(this, vault)
        repeatKeys.clear()
        revalidateTrends=null; trendAccess=""; topicSearch=null; refreshStats=null; refreshConnections=null
        voiceImport=null; replyAudio=null; feedTopic=""
        readings.reset()
        getSystemService(android.app.NotificationManager::class.java).cancelAll()
        main.removeCallbacks(draftSave); shelf.active=null; insertionParagraph=null; acceptedMedia=null; submittingDraft=null; importBusy=false
        api.token=""; me=JSONObject(); vault.clearSessionData(); invalidate(); history.clear()
        replyTranscript=""; replyText=""; replyParent=""; replyPost=""; openCommentFor=""; feedOffset=0
        activeDialog?.dismiss(); pendingLink=null; go(Route("auth"),false)
    }
    internal fun frame(title: String, back: Boolean=route.page != "auth" && primaryTabs.none { it.page == route.page }, right: Pair<String,()->Unit>?=null, pinned: View?=null) {
        if(route.page in setOf("auth","privacy","support","profileLink")) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        readings.clearPage(); revalidateTrends=null; trendAccess=""; topicSearch=null; refreshStats=null; refreshConnections=null
        photoSlots.clear()
        homeOverlay?.clear()
        homeOverlay = null
        wrap.removeAllViews()
        bar=row().apply { pad(if(back) 4 else 12,2); minimumHeight=dp(55); setBackgroundColor(paper) }
        if (back) {
            val arrow = iconButton("返回", R.drawable.ui_arrow_back) { navigateBack() }
            arrow.background = ripple(secondary, 24)
            bar.addView(arrow, LinearLayout.LayoutParams(dp(48), dp(48)).apply {
                marginStart = dp(6)
                marginEnd = dp(12)
            })
        }
        if(route.page=="feed") {
            val brand=label("",28,ink,true).apply {
                setPadding(dp(4),0,0,0)
                showFeedWordmark()
                contentDescription = getString(R.string.refresh_home)
                isFocusable = true
                setOnClickListener { refreshTimeline() }
            }
            bar.flex(brand)
        } else bar.flex(label(title,21,ink,true))
        right?.let { (caption,action)->
            when(caption) {
                "互动通知" -> bar.addView(iconButton(caption,R.drawable.ui_bell,action=action))
                "刷新" -> bar.addView(iconButton(caption,R.drawable.ui_refresh,action=action))
                else -> bar.addView(link(caption, action).apply { background = ripple(secondary, 24) })
            }
        }
        wrap.add(bar); wrap.divider()
        if (pinned != null) wrap.add(pinned)
        scroll=TimelineScroll(this).apply { isFillViewport=false; isVerticalScrollBarEnabled=false; overScrollMode=View.OVER_SCROLL_IF_CONTENT_SCROLLS }
        scroll.setOnScrollChangeListener { _,_,_,_,_ -> scheduleVisiblePhotos(); readings.viewportChanged() }
        val edge=route.page in setOf("feed","post","mine","notices")
        body=col().apply { pad(if(edge)0 else 16,if(edge)0 else 10); isFocusableInTouchMode=true }
        val timeline=FrameLayout(this)
        scroll.addView(body)
        if(route.page=="feed") {
            body.setPadding(0,0,0,dp(72))
            val overlay = HomeOverlay(this, timeline, scroll)
            homeOverlay = overlay
            (scroll as TimelineScroll).apply {
                pulling = overlay::pull
                refresh = { refreshTimeline() }
            }
            val fab=iconButton("发布动态",R.drawable.ui_compose,onAccent){openComposer()}.apply {
                background=ripple(green,29); elevation=dp(4).toFloat(); setPadding(dp(15),dp(15),dp(15),dp(15))
            }
            timeline.addView(fab,FrameLayout.LayoutParams(dp(56),dp(56),Gravity.BOTTOM or Gravity.END).apply { marginEnd=dp(17); bottomMargin=dp(15) })
        } else {
            timeline.addView(scroll, FrameLayout.LayoutParams(-1,-1))
        }
        wrap.addView(timeline,LinearLayout.LayoutParams(-1,0,1f))
        if (primaryTabs.any { it.page == route.page }) {
            val nav = row().apply {
                pad(5)
                background = shape(white, 44, true)
                elevation = dp(4).toFloat()
            }
            for (tab in primaryTabs) {
                val button = navTab(tab.title, tab.icon, route.page == tab.page, tab.accessibilityLabel) {
                    selectPrimaryTab(tab.page)
                }
                nav.addView(button, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            }
            wrap.addView(nav, LinearLayout.LayoutParams(-1, -2).apply {
                setMargins(dp(14), dp(6), dp(14), dp(8))
            })
        }
    }
    internal fun loading() { body.removeAllViews(); body.add(ProgressBar(this),20,36) }
    internal fun note(text: String) { body.add(label(text,15,muted),10) }
    internal fun displayError(error: Throwable) {
        homeOverlay?.clear()
        timelineRefresh.clear()
        if(error is HttpFailure && error.status==401 && api.token.isNotEmpty()) { clearSession(); toast("登录已失效，请重新登录"); return }
        screenRevision=-1
        if (foreground && route.page in communityPages && error is java.io.IOException &&
            (error !is HttpFailure || error.status in 500..599 || error.status == 429)) {
            main.removeCallbacks(retryPage)
            main.postDelayed(retryPage, retryDelay)
            retryDelay = minOf(8_000L, retryDelay * 2)
        }
        // Remove stale filters and author menu actions after a failed permission check.
        when (route.page) {
            "blocks" -> frame("黑名单")
            "connections" -> frame(if (route.id=="followers") "关注我的" else "我的关注")
            "publicMe" -> frame("我的公开主页")
            "author", "sharedProfile" -> frame("作者主页")
        }
        body.removeAllViews()
        val c=card(); c.add(label(message(error),16)); c.add(button("重新加载") { reload() },12); body.add(c,12)
    }
    internal fun message(err: Throwable): String = when(err) {
        is HttpFailure -> err.message ?: "操作失败"
        is java.net.SocketTimeoutException -> "连接超时，请稍后重试"
        is java.net.ConnectException, is java.net.UnknownHostException -> "暂时无法连接服务，请检查网络后重试"
        is java.io.IOException -> err.message?.takeIf { it.any { c -> c.code>127 } } ?: "连接中断，请重试"
        else -> "暂时无法完成操作，请重试"
    }
    internal fun toast(s: String) = Toast.makeText(this,s,Toast.LENGTH_LONG).show()
    internal fun dialog(d: AlertDialog, onDismiss: ()->Unit={}) {
        activeDialog?.dismiss()
        activeDialog=d
        // Dialogs have their own window. Protect recovery codes and deletion credentials too.
        if ((window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0) {
            d.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        d.setOnDismissListener { if(activeDialog===d) activeDialog=null; onDismiss() }
        d.show()
    }
    internal fun confirm(title: String, description: String, yes: String, action: ()->Unit) {
        dialog(AlertDialog.Builder(this).setTitle(title).setMessage(description).setNegativeButton("取消",null).setPositiveButton(yes){_,_->action()}.create())
    }
    internal fun <T> task(work: ()->T, success: (T)->Unit, fail: (Throwable)->Unit={ toast(message(it)) }) {
        val page=pageId
        val owner=api.token
        worker.execute {
            api.requestToken.set(owner)
            val result=try { runCatching(work) } finally { api.requestToken.remove() }
            main.post {
                if(isDestroyed || isFinishing || owner!=api.token) return@post
                val e=result.exceptionOrNull()
                if(e is HttpFailure && e.status==401 && owner.isNotEmpty()) { clearSession(); toast("登录已失效，请重新登录"); return@post }
                if(page==pageId) result.fold(success,fail)
            }
        }
    }
    private fun photoKey(path: String, scope: String) =
        listOf(me.string("id"), scope, path, revision.toString()).joinToString("|")

    internal fun photo(target: ImageView, path: String, scope: String) {
        photoSlots[target]=PhotoSlot(path,scope)
        // Binding a cache hit only on the next animation frame causes a one-frame flash.
        target.addOnLayoutChangeListener { _,_,_,_,_,_,_,_,_ ->
            val slot = photoSlots[target]
            if (slot != null && !slot.active && target.isAttachedToWindow &&
                target.getGlobalVisibleRect(android.graphics.Rect())) {
                photoCache.get(photoKey(path, scope))?.let {
                    slot.active = true
                    target.setImageBitmap(it)
                }
            }
            scheduleVisiblePhotos()
        }
        scheduleVisiblePhotos()
    }
    internal fun scheduleVisiblePhotos() {
        if(photoFramePending || !::scroll.isInitialized) return
        photoFramePending=true
        root.postOnAnimation {
            photoFramePending=false
            val bounds=android.graphics.Rect()
            for((target,slot) in photoSlots) {
                val visible=target.isAttachedToWindow && target.getGlobalVisibleRect(bounds)
                if(visible && !slot.active) {
                    slot.active=true
                    loadPhoto(target,slot.path,slot.scope)
                } else if(!visible && slot.active) {
                    slot.active=false
                    target.setImageDrawable(null)
                }
            }
        }
    }
    private fun loadPhoto(target: ImageView, path: String, scope: String) {
        val owner=api.token
        val key=photoKey(path, scope)
        photoCache.get(key)?.let { target.setImageBitmap(it); return }
        photoWaiters[key]?.let { it.add(target); return }
        val listeners=mutableListOf(target); photoWaiters[key]=listeners
        photos.execute {
            val fetched=runCatching { api.image(path,owner) }
            main.post {
                if(isDestroyed || owner!=api.token || photoWaiters[key]!==listeners) return@post
                photoWaiters.remove(key)
                fetched.fold({ image ->
                    photoCache.put(key,image); listeners.filter { it.isAttachedToWindow && photoSlots[it]?.active==true }.forEach { it.setImageBitmap(image) }
                },{ err ->
                    if(err is HttpFailure && err.status==401) clearSession()
                    else if(err is HttpFailure && err.status in listOf(403,404)) {
                        invalidate()
                        if (recheckRepost?.invoke(null) != true && route.page in setOf("feed","mine","post")) reload()
                    }
                    else listeners.forEach { it.contentDescription="配图暂时无法加载"; it.setOnClickListener { _ -> loadPhoto(it,path,scope) } }
                })
            }
        }
    }
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code,result,data)
        if (code == PICK_AVATAR) {
            avatarEditor?.picked(if (result == RESULT_OK) data?.data else null)
            return
        }
        if (code == PostExports.CREATE_FILE) {
            postExports.destination(if (result == RESULT_OK) data?.data else null)
            return
        }
        if(code==84) {
            val pick=voiceImport ?: return
            val uri=if(result==RESULT_OK) data?.data else null
            voiceImport=pick.copy(uri=uri,ready=true)
            if(route.page=="post" && route.id==pick.post) reload()
            return
        }
        if(code !in 81..83 && code != 85) return
        val camera=if(code==82) pendingCamera else null
        if(code==82) pendingCamera=null
        if(result!=RESULT_OK) { insertionParagraph=null;camera?.let { CaptureProvider.forget(this,it) }; return }
        val clips=data?.clipData
        val picked=when {
            camera!=null -> listOf(camera)
            clips!=null -> (0 until clips.itemCount).mapNotNull { clips.getItemAt(it).uri }.distinct()
            else -> listOfNotNull(data?.data)
        }
        if (api.token.isEmpty() || (route.page != "compose" && (route.page != "startup" || restoredRoute?.page != "compose"))) {
            camera?.let { CaptureProvider.forget(this, it) }; return
        }
        acceptedMedia=StudioSelection(picked, code==83, camera, code==85)
        if(route.page=="compose") importSelectedMedia()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        cities.permissionResult(requestCode)
        voiceCapture.permissionResult(requestCode,grantResults)
        PushBridge.permissionResult(this,requestCode,grantResults)
    }
}
