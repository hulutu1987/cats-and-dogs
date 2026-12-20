package com.example.catsdogs

import android.net.Uri
import android.os.SystemClock
import android.util.Base64
import org.json.JSONObject
import org.json.JSONTokener
import org.mozilla.javascript.Context
import org.mozilla.javascript.Function
import org.mozilla.javascript.ScriptableObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

internal fun googleTransport(script: () -> String): GoogleTransport? = GoogleLive(script)

private const val AUTH = "https://identitytoolkit.googleapis.com/v1/accounts:"
private const val REFRESH = "https://securetoken.googleapis.com/v1/token?key="
private const val JSON_TYPE = "application/json; charset=utf-8"
private val validKey = Regex("[A-Za-z0-9_-]{1,128}")
private fun expired() = HttpFailure(401, "登录已失效，请重新登录")
private fun denied() = HttpFailure(403, "当前账号没有公网测试权限。")
private fun unavailable() = IOException("公网测试服务暂时无法使用，请稍后重试。")
private fun now() = SystemClock.elapsedRealtime()
private fun syncMarker(stage: String) {
    if (BuildConfig.DEBUG) android.util.Log.d("CatsDogsSync", stage + " elapsedMs=" + now())
}

/** No Java interop, user-provided source, URLs, cookies, passwords or tokens enter the script. */
private class Model(source: String, uid: String, email: String) {
    private fun <T> run(block: (Context) -> T): T {
        val cx = Context.enter()
        return try {
            cx.optimizationLevel = -1
            cx.languageVersion = Context.VERSION_ES6
            cx.setClassShutter { false }
            block(cx)
        } catch (_: Exception) {
            throw IOException("无法处理公网测试数据，请更新客户端。")
        } finally { Context.exit() }
    }

    private val scope = run { cx ->
        val scope = cx.initSafeStandardObjects()
        cx.evaluateString(scope, source, "live.js", 1, null)
        scope
    }
    init { call("liveReset", obj("uid" to uid, "email" to email).toString()) }

    @Synchronized fun call(name: String, input: String): JSONObject = run { cx ->
        val fn = ScriptableObject.getProperty(scope, name) as Function
        val result = fn.call(cx, scope, scope, arrayOf(input))
        JSONObject(Context.toString(result))
    }
}

/** Only a refresh token is persisted by the existing encrypted Vault. */
private class Credentials(
    val uid: String,
    val email: String,
    val access: String,
    val refresh: String,
    expiresIn: Long
) {
    val renewAt = now() + (expiresIn - 90).coerceAtLeast(30) * 1000
    init {
        if (!uid.matches(validKey) || email.isBlank() || access.isBlank() || refresh.isBlank()) throw expired()
    }
}

private fun authFailure(raw: String, status: Int, refresh: Boolean): IOException {
    val code = runCatching {
        JSONObject(raw).getJSONObject("error").getString("message").substringBefore(" :")
    }.getOrDefault("")
    if (status >= 500) return unavailable()
    if (status == 429 || code.startsWith("TOO_MANY_ATTEMPTS")) return HttpFailure(429, "尝试次数过多，请稍后再试。")
    if (refresh) return expired()
    return when (code) {
        "EMAIL_EXISTS" -> HttpFailure(409, "邮箱已注册，请直接登录。")
        "INVALID_EMAIL" -> HttpFailure(400, "请输入有效邮箱。")
        "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD", "EMAIL_NOT_FOUND" -> HttpFailure(400, "邮箱或密码不正确。")
        "WEAK_PASSWORD" -> HttpFailure(400, "请设置更安全的密码。")
        "USER_DISABLED", "OPERATION_NOT_ALLOWED" -> denied()
        else -> HttpFailure(status, "登录服务暂时不可用，请稍后再试。")
    }
}

/** No automatic write replays. Follow only Firebase's HTTPS stream redirects. */
private fun connect(
    address: String, method: String = "GET", text: String? = null, type: String = JSON_TYPE,
    stream: Boolean = false
): HttpURLConnection {
    var url = URL(address)
    repeat(4) {
        val c = url.openConnection() as HttpURLConnection
        try {
            // Firebase recognizes POST + override even on Android releases that reject PATCH.
            c.requestMethod = if (method == "PATCH") "POST" else method
            if (method == "PATCH") c.setRequestProperty("X-HTTP-Method-Override", "PATCH")
            c.instanceFollowRedirects = false
            c.useCaches = false
            c.connectTimeout = 8_000
            c.readTimeout = if (stream) 65_000 else 18_000
            c.setRequestProperty("Accept", if (stream) "text/event-stream" else "application/json")
            if (stream) c.setRequestProperty("Accept-Encoding", "identity")
            if (text != null) {
                val bytes = text.toByteArray()
                c.setRequestProperty("Content-Type", type)
                c.doOutput = true
                c.setFixedLengthStreamingMode(bytes.size)
                c.outputStream.use { it.write(bytes) }
            }
            val status = c.responseCode
            if (status in 200..299) return c
            if (stream && status == 307) {
                val next = URL(url, c.getHeaderField("Location") ?: throw unavailable())
                if (next.protocol != "https" || next.userInfo != null || next.port !in setOf(-1, 443) ||
                    !(next.host.endsWith(".firebaseio.com") || next.host.endsWith(".firebasedatabase.app"))) throw unavailable()
                url = next
            } else if (address.startsWith(AUTH) || address.startsWith(REFRESH)) {
                val msg = c.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty()
                throw authFailure(msg, status, address.startsWith(REFRESH))
            } else throw when (status) {
                401, 403 -> denied()
                413 -> HttpFailure(413, "附件过大。")
                429 -> HttpFailure(429, "公网测试请求过多，请稍后重试。")
                else -> unavailable()
            }
        } catch (e: Exception) {
            c.disconnect()
            throw e
        }
        c.disconnect()
    }
    throw unavailable()
}

private fun http(url: String, method: String, data: String? = null, type: String = JSON_TYPE): String {
    val c = connect(url, method, data, type)
    return try {
        val bytes = ByteArrayOutputStream()
        c.inputStream.use { it.copyLimited(bytes, 1024L * 1024) }
        bytes.toString("UTF-8")
    } finally { c.disconnect() }
}

private fun auth(action: String, body: JSONObject) = JSONObject(
    http(AUTH + action + "?key=" + BuildConfig.FIREBASE_API_KEY, "POST", body.toString())
)

private fun refresh(token: String): Credentials {
    val form = "grant_type=refresh_token&refresh_token=" + Uri.encode(token)
    val data = JSONObject(http(REFRESH + BuildConfig.FIREBASE_API_KEY, "POST", form, "application/x-www-form-urlencoded"))
    val access = data.getString("id_token")
    // Email is only for the local account presentation. RTDB verifies the ID token server-side.
    val claims = JSONObject(String(Base64.decode(access.split('.')[1], Base64.URL_SAFE or Base64.NO_WRAP), Charsets.UTF_8))
    return Credentials(data.getString("user_id"), claims.string("email"), access,
        data.string("refresh_token").ifEmpty { token }, data.getLong("expires_in"))
}

private class GoogleLive(script: () -> String) : GoogleTransport {
    private val source by lazy(script)
    private val active = AtomicReference<Session?>()
    private val gate = Any()
    @Volatile private var owner = ""
    @Volatile private var closed = false

    override fun ownerChanged(owner: String) {
        this.owner = owner
        if (owner.isBlank()) active.getAndSet(null)?.stop()
    }
    override fun pause() { active.get()?.pause() }
    override fun prepareAvatarWrite(owner: String) {
        // The UI can only hint an existing session. Never sign in or refresh on the UI thread.
        if (closed || owner.isBlank() || owner != this.owner) return
        active.get()?.takeIf { it.key == owner }?.prepareWrite()
    }
    override fun cachedBytes(): Long = active.get()?.cachedBytes() ?: 0L
    override fun clearCachedImages() { active.get()?.clearCachedImages() }
    override fun close() { closed = true; ownerChanged("") }

    private fun session(key: String): Session {
        if (key.isBlank()) throw expired()
        if (closed || key != owner) throw InterruptedIOException()
        active.get()?.takeIf { it.key == key }?.let { return it }
        return synchronized(gate) {
            active.get()?.takeIf { it.key == key } ?: install(key, refresh(key), false)
        }
    }

    private fun install(key: String, auth: Credentials, loggingIn: Boolean): Session {
        val model = Model(source, auth.uid, auth.email)
        val s = Session(key, auth, model)
        if (closed || (!loggingIn && owner != key)) throw InterruptedIOException()
        active.getAndSet(s)?.stop()
        if (closed || (!loggingIn && owner != key)) {
            if (active.compareAndSet(s, null)) s.stop()
            throw InterruptedIOException()
        }
        return s
    }

    private fun signIn(path: String, input: JSONObject): JSONObject = synchronized(gate) {
        val registering = path == "/auth/register"
        val data = auth(if (registering) "signUp" else "signInWithPassword",
            obj("email" to input.string("email"), "password" to input.string("password"), "returnSecureToken" to true))
        val key = data.getString("refreshToken")
        val credentials = Credentials(data.getString("localId"), data.string("email").ifBlank { input.string("email") },
            data.getString("idToken"), key, data.getLong("expiresIn"))
        val s = install(key, credentials, true)
        try {
            // Pass only public registration fields, never credentials or login-time overrides.
            val profile = JSONObject()
            if (registering) {
                profile.put("name", input.string("name"))
                if (input.has("avatar")) profile.put("avatar", input.string("avatar"))
            }
            s.request("/v1$path", "POST", profile).put("token", key)
        } catch (e: Exception) {
            if (active.compareAndSet(s, null)) s.stop()
            throw e
        }
    }

    override fun request(path: String, method: String, body: JSONObject?, owner: String): JSONObject {
        require(path.startsWith('/'))
        return when (path) {
            "/auth/register", "/auth/login" -> signIn(path, requireNotNull(body))
            "/auth/logout" -> {
                if (owner == this.owner) ownerChanged("")
                JSONObject()
            }
            "/auth/reset" -> {
                auth("sendOobCode", obj("requestType" to "PASSWORD_RESET", "email" to body?.string("email")))
                throw HttpFailure(400, "请在邮箱中打开重置链接，按提示设置新密码后登录。")
            }
            else -> {
                if (path.startsWith("/auth/") || path == "/me" && method == "DELETE" ||
                    body?.has("password") == true) throw HttpFailure(403, "公网测试暂不支持此操作。")
                session(owner).request("/v1$path", method, body ?: JSONObject())
            }
        }
    }

    override fun watch(call: RevisionCall) = session(call.owner).watch(call)
    override fun media(path: String, owner: String) = session(owner).media(path)
    override fun encodeVoice(size: Long, input: () -> java.io.InputStream) = GoogleVoice.encode(size, input)

    private class Session(val key: String, initial: Credentials, private val model: Model) {
        private val state = Object()
        private val writer = Any()
        private val accessLock = Any()
        private var auth = initial
        @Volatile private var stopped = false
        @Volatile private var reader: Thread? = null
        @Volatile private var stream: HttpURLConnection? = null
        private var current: RevisionStatus? = null
        private var lastError: IOException? = null
        private val serverClock = FirebaseClock()
        private val gallery = GalleryBytes()
        // writer serializes local mutations. Subscribe before PATCH, since SSE may arrive before HTTP 204.
        @Volatile private var awaitingCommit: CommitEcho? = null
        private class CachedImage(val id: String, val data: String)
        @Volatile private var cachedImage: CachedImage? = null

        @Volatile private var cacheGeneration = 0L
        fun cachedBytes(): Long = synchronized(state) { gallery.size + (cachedImage?.data?.length ?: 0) }
        fun clearCachedImages() = synchronized(state) {
            cacheGeneration++
            cachedImage = null
            gallery.clear()
        }

        private fun checkOpen() {
            if (stopped || Thread.currentThread().isInterrupted) throw InterruptedIOException()
        }
        private fun url(resource: String, renew: Boolean = false): String {
            val idToken = synchronized(accessLock) {
                checkOpen()
                if (renew || now() >= auth.renewAt) {
                    val fresh = refresh(auth.refresh)
                    if (fresh.uid != auth.uid) throw expired()
                    auth = fresh
                }
                auth.access
            }
            val path = if (resource.isEmpty()) "/live" else "/live/$resource"
            return BuildConfig.ENDPOINT + path + ".json?auth=" + Uri.encode(idToken)
        }

        fun stop() {
            synchronized(state) {
                stopped = true
                cachedImage = null
                gallery.clear()
            }
            pause()
        }
        fun pause() {
            val old: HttpURLConnection?
            synchronized(state) {
                reader?.interrupt()
                reader = null
                old = stream
                stream = null
                current = null
                state.notifyAll()
            }
            if (old != null) thread(isDaemon = true) { runCatching { old.disconnect() } }
        }

        /** One persistent stream per foreground session. A page change only cancels its local wait. */
        private fun await(call: RevisionCall? = null): RevisionStatus {
            call?.onCancel { synchronized(state) { state.notifyAll() } }
            return try { synchronized(state) { awaitStatus(call) } }
            finally { call?.detach() }
        }

        // Keep the blocking loop out of the monitor/finally bytecode. ART rejects the inlined form on Pixel.
        private fun awaitStatus(call: RevisionCall?): RevisionStatus {
            checkOpen()
            if (reader == null) {
                lastError = null
                val worker = thread(start = false, isDaemon = true, name = "GoogleFullEvents") {
                    listen()
                }
                reader = worker
                worker.start()
            }
            val bound = reader
            val deadline = now() + if (call == null) 15000 else 8000
            while (true) {
                checkOpen()
                if (reader !== bound || call != null && !call.accepts(key, call.page, call.since)) throw InterruptedIOException()
                val error = lastError
                if (error != null) throw error
                val status = current
                val left = deadline - now()
                if (status != null && (call == null || status.version != call.since || left <= 0)) return status
                if (left <= 0) throw SocketTimeoutException()
                state.wait(left)
            }
        }

        fun watch(call: RevisionCall) = await(call)

        private class Renew : IOException()
        private fun readEvents(input: java.io.BufferedReader, self: Thread) {
            var type = ""
            val data = StringBuilder()
            var initial = true
            while (reader === self && !stopped) {
                val line = input.readLine() ?: throw unavailable()
                when {
                    line.startsWith("event:") -> type = line.substring(6).trim()
                    line.startsWith("data:") -> {
                        if (data.isNotEmpty()) data.append('\n')
                        data.append(line.substring(5).trimStart())
                        if (data.length > 8 * 1024 * 1024) throw IOException("公网测试数据量超限。")
                    }
                    line.isEmpty() -> {
                        when (type) {
                            "put", "patch" -> {
                                if (!initial) syncMarker("sse-received")
                                val payload = if (type == "patch") {
                                    JSONObject(data.toString()).put("patch", true).toString()
                                } else data.toString()
                                if (initial && (type != "put" || JSONObject(payload).string("path") != "/")) throw unavailable()
                                apply(payload, self)
                                initial = false
                            }
                            "auth_revoked" -> throw Renew()
                            "cancel" -> throw denied()
                        }
                        type = ""
                        data.setLength(0)
                    }
                }
            }
        }

        private fun streamEvents(self: Thread, renew: Boolean) {
            val c = connect(url("events", renew), stream = true)
            try {
                synchronized(state) {
                    if (reader !== self) throw InterruptedIOException()
                    serverClock.anchor(c.date, now())
                    stream = c
                }
                c.inputStream.bufferedReader(Charsets.UTF_8).use { readEvents(it, self) }
            } finally {
                synchronized(state) { if (stream === c) stream = null }
                c.disconnect()
            }
        }

        private fun listen() {
            val self = Thread.currentThread()
            var renew = false
            var delay = 500L
            while (!stopped && reader === self) {
                try {
                    streamEvents(self, renew)
                    return
                } catch (error: Exception) {
                    if (reader !== self || stopped) return
                    renew = error is Renew
                    val failed = error is HttpFailure && error.status in setOf(401, 403)
                    synchronized(state) {
                        if (reader !== self || stopped) return
                        if (current != null) delay = 500L
                        current = null
                        if (failed) clearCachedImages()
                        if (failed || delay >= 2000) {
                            lastError = if (failed) error as HttpFailure else unavailable()
                            state.notifyAll()
                        }
                    }
                    if (failed) return
                    try { Thread.sleep(delay) } catch (_: InterruptedException) { return }
                    delay = minOf(8000, delay * 2)
                }
            }
        }

        /** Serialize event application and revision publication in exactly the same order. */
        private val applyLock = Any()
        private fun apply(payload: String, source: Thread? = null) = synchronized(applyLock) {
            if (stopped || source != null && reader !== source) return@synchronized
            val echo = if (source == null) null else awaitingCommit
            val serverTime = echo?.timestamp(payload)
            val result = model.call("liveApply", payload)
            val status = RevisionStatus(result.getLong("revision"), result.string("trendAccess"))
            synchronized(state) {
                if (!stopped && (source === reader || source == null && current != null)) {
                    if (echo != null && serverTime != null && awaitingCommit === echo) echo.created = serverTime
                    current = status
                    lastError = null
                    if (source != null) syncMarker("sse-ready")
                    state.notifyAll()
                }
            }
        }

        private class CommitEcho(val id: String, val event: JSONObject) {
            var created = 0L  // read and written only under state
            fun timestamp(payload: String): Long? {
                val message = JSONObject(payload)
                val data = message.optJSONObject("data") ?: return null
                val received = when (message.string("path")) {
                    "/$id" -> data
                    "/" -> data.optJSONObject(id) ?: return null
                    else -> return null
                }
                for (key in listOf("uid", "op", "blob", "requestId")) {
                    if (received.string(key) != event.string(key)) return null
                }
                val stamp = received.opt("created") as? Number ?: return null
                return stamp.toLong().takeIf { it > 0 && it.toDouble() == stamp.toDouble() }
            }
        }

        // Keep the wait loop outside the inlined synchronized block for ART.
        private fun awaitCommit(echo: CommitEcho): Long {
            val deadline = now() + 250
            while (true) {
                checkOpen()
                if (echo.created > 0) return echo.created
                if (reader == null) throw InterruptedIOException()
                (lastError as? HttpFailure)?.let { throw it }
                val left = deadline - now()
                if (left <= 0) return 0
                state.wait(left)
            }
        }

        private fun confirmedCommit(echo: CommitEcho): Long {
            val created = synchronized(state) { awaitCommit(echo) }
            if (created > 0) return created
            // A slow stream must not cause a second write. Fetch only the acknowledged
            // event and verify the same identity and server timestamp as an SSE echo.
            val saved = try {
                JSONObject(http(url("events/${echo.id}"), "GET"))
            } catch (error: IOException) {
                if (error is HttpFailure) throw error
                return synchronized(state) {
                    checkOpen()
                    echo.created.takeIf { it > 0 } ?: throw error
                }
            }
            val payload = obj("path" to "/${echo.id}", "data" to saved).toString()
            val stamp = echo.timestamp(payload) ?: throw unavailable()
            synchronized(state) {
                checkOpen()
                if (reader == null) throw InterruptedIOException()
                (lastError as? HttpFailure)?.let { throw it }
                if (echo.created > 0) return echo.created
            }
            apply(payload)
            return stamp
        }

        private fun publishAtomic(id: String, event: JSONObject, blob: String, indexes: JSONObject?): Long {
            val address = url("") + "&print=silent"
            val patch = atomicEventPatch(id, event, blob, indexes)
            val echo = CommitEcho(id, event)
            awaitingCommit = echo
            try {
                try {
                    http(address, "PATCH", patch)
                } catch (failure: HttpFailure) {
                    if (failure.status != 403) throw failure
                    throw rejectedCommit(event.string("op"), event.string("blob") == "image" || event.has("imageRef") ||
                        indexes?.keys()?.asSequence()?.any { it.startsWith("gallery/") } == true)
                }
                // A silent write has no timestamp in its response. Never synthesize one or replay.
                return confirmedCommit(echo)
            } finally {
                awaitingCommit = null
            }
        }

        // The long-lived SSE socket cannot carry a write. Take a small, bounded
        // read before likely interactions to avoid paying for the TLS handshake
        // on the user's critical path. Real event ids are strictly numeric.
        private val warmup = WriteWarmup()
        private fun connectionProbe() {
            val c = connect(url("events/connection") + "&print=silent")
            try {
                if (serverClock.at(now()) == null) serverClock.anchor(c.date, now())
                c.inputStream.use { it.copyLimited(ByteArrayOutputStream(), 1024) }
            } finally { c.disconnect() }
        }

        private fun serverTimeMs(): Long {
            serverClock.at(now())?.let { return it }
            // Some network paths omit the Date on a redirected event stream.
            // A missing trusted anchor must not freeze a board on phone time.
            connectionProbe()
            return serverClock.at(now()) ?: throw unavailable()
        }

        fun prepareWrite() {
            val bound = reader ?: return
            if (stopped || !warmup.reserve(now())) return
            thread(isDaemon = true, name = "GoogleFullWarmup") {
                if (stopped || reader !== bound) return@thread
                runCatching { connectionProbe() }
            }
        }

        private fun action(path: String, method: String, body: JSONObject): JSONObject {
            await()
            if (writeLikely(method, path)) prepareWrite()
            val args = obj("path" to path, "method" to method, "body" to body)
            val readingBoard = method == "GET" && path.substringBefore('?') == "/v1/trends"
            if (readingBoard) args.put("serverTimeMs", serverTimeMs())
            // Use a server-calibrated UTC day for author activity without an extra round trip.
            if ((method == "GET" && path == "/v1/posts") ||
                (method == "PUT" && path.startsWith("/v1/posts/") && path.endsWith("/view"))) {
                serverClock.at(now())?.let { args.put("serverTimeMs", it) }
            }
            if (method == "POST" && path == "/v1/posts" &&
                (body.string("imageBase64").isNotEmpty() || (body.optJSONArray("attachments")?.length() ?: 0) > 0)) {
                cachedImage?.let { args.put("cachedImage", obj("id" to it.id, "data" to it.data)) }
            }
            if (method == "POST" && path.endsWith("/share-link")) {
                args.put("publicToken", java.util.UUID.randomUUID().toString().replace("-", ""))
            }
            val result = model.call("liveRequest", args.toString())
            val status = result.getInt("status")
            if (status !in 200..299) {
                val failure = result.optJSONObject("body") ?: JSONObject()
                throw HttpFailure(status, failure.string("message").ifBlank { "当前公网测试暂不支持此操作。" },
                    failure.string("code").ifBlank { failure.string("error") }, failure.optInt("attachmentIndex", -1))
            }
            if (readingBoard) {
                val board = result.getJSONObject("body")
                if (!validServerBoard(args.getLong("serverTimeMs"), board.string("clockSource"),
                        board.optLong("serverTime"), board.optLong("updatedAt"), board.optLong("nextRefreshAt")))
                    throw unavailable()
                syncMarker("board-server")
            }
            return result
        }

        fun request(path: String, method: String, body: JSONObject): JSONObject {
            if (path.substringBefore('?') == "/v1/revision") {
                val status = await()
                return obj("revision" to status.version, "trendAccess" to status.trendAccess)
            }
            if (method == "GET" || (method == "POST" && path == "/v1/posts/quote"))
                return action(path, method, body).getJSONObject("body")
            // Serialize local mutations only. Incoming changes and read-only requests remain live during a PUT.
            return synchronized(writer) {
                syncMarker("write-start")
                val result = action(path, method, body)
                if (path.endsWith("/share-link") && method == "POST") {
                    val parent = "https://catsdogs-example.web.app/p/"
                    val address = result.getJSONObject("body").getString("url")
                    val token = address.removePrefix(parent)
                    if (!address.startsWith(parent) || !token.matches(Regex("[0-9a-f]{32}"))) throw unavailable()
                    val share = result.optJSONObject("publicPage") ?: throw unavailable()
                    http(url("shared/$token"), "PUT", share.toString())
                    checkOpen()
                }
                val event = result.optJSONObject("event")
                if (event != null) {
                    warmup.writing(now())
                    val id = result.string("id")
                    if (!id.matches(validKey)) throw unavailable()
                    val blob = result.string("blob")
                    val indexes = if (result.has("extraWrites")) result.getJSONObject("extraWrites") else null
                    syncMarker("write-send")
                    if (blob.isNotEmpty() || indexes != null) {
                        val created = publishAtomic(id, event, blob, indexes)
                        val row = result.getJSONObject("body")
                        if (event.string("op") in setOf("post", "comment", "repost") && row.string("id") == id)
                            row.put("createdAt", created / 1000.0)
                    } else {
                        val saved = JSONObject(http(url("events/$id"), "PUT", event.toString()))
                        apply(obj("path" to "/$id", "data" to saved).toString())
                        // Use the committed time only for the row just created.
                        // A vote or edit returns an older row and keeps its date.
                        val row = result.getJSONObject("body")
                        val stamp = saved.optLong("created", 0L)
                        if (stamp > 0L && row.string("id") == id && row.has("createdAt")) {
                            row.put("createdAt", stamp / 1000.0)
                        }
                    }
                    syncMarker("write-confirmed")
                }
                result.getJSONObject("body")
            }
        }

        fun media(path: String): ByteArray {
            if (!path.matches(Regex("/v1/media/[0-9A-Za-z_/-]+"))) throw IOException("媒体地址无效")
            val generation = cacheGeneration
            val id = action(path, "GET", JSONObject()).string("mediaId")
            if (!id.matches(validKey)) throw IOException("媒体地址无效")
            // Check current visibility first. Only a real download of the original
            // image can seed this one-entry session cache. Audio paths never match.
            val image = path == "/v1/media/$id" && id.matches(Regex("[1-9][0-9]{15}"))
            if (image) cachedImage?.takeIf { it.id == id }?.let {
                checkOpen()
                return Base64.decode(it.data, Base64.DEFAULT)
            }
            val isGallery = path.startsWith("/v1/media/$id/items/")
            val resource = if (isGallery) {
                val slot = path.substringAfterLast('/')
                if (slot.length != 1 || slot[0] !in '0'..'8' || path != "/v1/media/$id/items/$slot")
                    throw IOException("媒体地址无效")
                "gallery/$id/$slot"
            } else "media/$id"
            if (isGallery) synchronized(state) {
                checkOpen()
                if (current != null && lastError == null && generation == cacheGeneration)
                    gallery.get(resource)?.let { return it }
            }
            val data = JSONTokener(http(url(resource), "GET")).nextValue() as? String
                ?: throw HttpFailure(404, "媒体已不可用。")
            if (data.length > 699052) throw IOException("媒体附件过大。")
            return Base64.decode(data, Base64.DEFAULT).also { bytes ->
                if (bytes.size > 512 * 1024) throw IOException("媒体附件过大。")
                if (isGallery) synchronized(state) {
                    checkOpen()
                    if (current != null && lastError == null && cacheGeneration == generation)
                        gallery.put(resource, bytes)
                }
                if (image && data.startsWith("iVBORw0KGgo") && bytes.size >= 33) synchronized(state) {
                    checkOpen()
                    if (current != null && lastError == null && cacheGeneration == generation) cachedImage = CachedImage(id, data)
                }
            }
        }
    }
}
