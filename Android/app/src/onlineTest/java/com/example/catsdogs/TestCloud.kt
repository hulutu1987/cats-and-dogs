package com.example.catsdogs

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.URL
import java.net.URLEncoder
import javax.net.ssl.HttpsURLConnection

internal data class CloudPost(val id: String, val author: String, val text: String, val created: String,
    val model: String, val city: String)
internal data class CloudPage(val entries: List<CloudPost>, val next: String)
internal class CloudError(val status: Int, val reason: String) : IOException(reason)
internal class SessionEnded : IOException()

/** Network methods run on the activity's single worker. Only refresh credentials persist. */
internal class TestCloud(context: Context) {
    private val vault = Vault(context)
    private val key = BuildConfig.FIREBASE_API_KEY
    private val documentName = "projects/catsdogs-text-example/databases/(default)/documents"
    private val documents = "https://firestore.googleapis.com/v1/$documentName"
    private var account = runCatching { JSONObject(vault.get("firebase-test-account")) }.getOrNull()
    val uid get() = account?.optString("uid").orEmpty()
    val email get() = account?.optString("email").orEmpty()
    private var bearer = ""
    private var expires = 0L

    fun login(register: Boolean, email: String, password: String) {
        val method = if (register) "signUp" else "signInWithPassword"
        val body = obj("email" to email, "password" to password, "returnSecureToken" to true)
        val result = request("POST", "https://identitytoolkit.googleapis.com/v1/accounts:$method?key=$key", body.toString())
        remember(result.getString("localId"), result.optString("email", email), result.getString("refreshToken"),
            result.getString("idToken"), result.getLong("expiresIn"))
    }

    private fun remember(id: String, email: String, refresh: String, token: String, seconds: Long) {
        val next = obj("uid" to id, "email" to email, "refresh" to refresh)
        vault.set("firebase-test-account", next.toString())
        account = next
        bearer = token
        expires = android.os.SystemClock.elapsedRealtime() + seconds * 1000
    }

    fun logout() {
        val accountId = uid
        if (accountId.isNotEmpty()) {
            for (name in vault.names("cloud-draft." + accountId + ".")) vault.set(name, "")
        }
        clearSession()
    }

    private fun clearSession() {
        vault.set("firebase-test-account", "")
        account = null
        bearer = ""
        expires = 0
    }

    private fun token(): String {
        val current = account ?: throw SessionEnded()
        if (bearer.isNotEmpty() && expires > android.os.SystemClock.elapsedRealtime() + 60000) return bearer
        val form = "grant_type=refresh_token&refresh_token=" + encode(current.getString("refresh"))
        val result = try {
            request("POST", "https://securetoken.googleapis.com/v1/token?key=$key", form, form = true)
        } catch (e: CloudError) {
            if (e.reason in setOf("INVALID_REFRESH_TOKEN", "TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND", "INVALID_GRANT")) {
                clearSession()
                throw SessionEnded()
            }
            throw e
        }
        if (result.getString("user_id") != uid) {
            clearSession()
            throw SessionEnded()
        }
        remember(uid, email, result.getString("refresh_token"), result.getString("id_token"), result.getLong("expires_in"))
        return bearer
    }

    private fun data(method: String, path: String, body: JSONObject? = null): JSONObject {
        fun send() = request(method, documents + path, body?.toString(), token())
        return try { send() } catch (e: CloudError) {
            if (e.status != 401) throw e
            bearer = ""
            send()
        }
    }

    fun list(parent: String?, cursor: String = ""): CloudPage {
        val path = if (parent == null) "/posts" else "/posts/${id(parent)}/comments"
        val query = "?pageSize=20&orderBy=" + encode("createdAt desc") +
            (if (cursor.isEmpty()) "" else "&pageToken=" + encode(cursor))
        val result = data("GET", path + query)
        val items = result.optJSONArray("documents") ?: JSONArray()
        return CloudPage((0 until items.length()).map { decode(items.getJSONObject(it)) }, result.optString("nextPageToken"))
    }

    fun post(postId: String) = decode(data("GET", "/posts/${id(postId)}"))

    fun publish(parent: String?, documentId: String, text: String, model: String, city: String) {
        require(text.isNotBlank() && text.codePointCount(0, text.length) <= if (parent == null) 3000 else 1000)
        val path = if (parent == null) "/posts/${id(documentId)}" else "/posts/${id(parent)}/comments/${id(documentId)}"
        val fields = obj("authorId" to obj("stringValue" to uid), "text" to obj("stringValue" to text))
        if (parent == null) {
            if (model.isNotEmpty()) fields.put("deviceModel", obj("stringValue" to model))
            if (city.isNotEmpty()) fields.put("locationCity", obj("stringValue" to city))
        }
        val update = obj("name" to documentName + path, "fields" to fields)
        val timestamp = obj("fieldPath" to "createdAt", "setToServerValue" to "REQUEST_TIME")
        val write = obj("update" to update, "currentDocument" to obj("exists" to false), "updateTransforms" to JSONArray().put(timestamp))
        try {
            commit(write)
        } catch (e: CloudError) {
            if (e.reason !in setOf("ALREADY_EXISTS", "FAILED_PRECONDITION", "PERMISSION_DENIED")) throw e
            val existing = runCatching { decode(data("GET", path)) }.getOrNull()
            if (existing == null || existing.author != uid || existing.text != text || existing.model != model || existing.city != city) throw e
        }
    }

    fun vote(postId: String): Int {
        return try {
            val fields = data("GET", "/posts/${id(postId)}/votes/${id(uid)}").getJSONObject("fields")
            fields.getJSONObject("value").getInt("integerValue")
        } catch (e: CloudError) {
            if (e.status == 404) 0 else throw e
        }
    }

    fun setVote(postId: String, value: Int) {
        require(value in -1..1)
        val name = documentName + "/posts/${id(postId)}/votes/${id(uid)}"
        val write = if (value == 0) obj("delete" to name) else obj("update" to
            obj("name" to name, "fields" to obj("value" to obj("integerValue" to value.toString()))))
        commit(write)
    }

    private fun commit(write: JSONObject) {
        data("POST", ":commit", obj("writes" to JSONArray().put(write)))
    }

    private fun decode(doc: JSONObject): CloudPost {
        val fields = doc.getJSONObject("fields")
        return CloudPost(id(doc.getString("name").substringAfterLast('/')),
            fields.getJSONObject("authorId").getString("stringValue"), fields.getJSONObject("text").getString("stringValue"),
            fields.getJSONObject("createdAt").getString("timestampValue"),
            originLabel(fields.optJSONObject("deviceModel")?.optString("stringValue")),
            originLabel(fields.optJSONObject("locationCity")?.optString("stringValue")))
    }

    private fun id(s: String): String {
        require(s.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        return s
    }
    private fun encode(s: String) = URLEncoder.encode(s, "UTF-8")

    private fun request(method: String, url: String, body: String? = null, token: String = "", form: Boolean = false): JSONObject {
        val c = URL(url).openConnection() as HttpsURLConnection
        try {
            c.requestMethod = method
            c.instanceFollowRedirects = false
            c.connectTimeout = 10000
            c.readTimeout = 20000
            c.useCaches = false
            if (token.isNotEmpty()) c.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                c.doOutput = true
                c.setRequestProperty("Content-Type", if (form) "application/x-www-form-urlencoded" else "application/json; charset=UTF-8")
                c.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val status = c.responseCode
            val stream = if (status in 200..299) c.inputStream else c.errorStream
            val raw = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            val response = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
            if (status !in 200..299) {
                val err = response.optJSONObject("error")
                val reason = if (url.startsWith("https://firestore.googleapis.com/")) err?.optString("status") else err?.optString("message")
                throw CloudError(status, reason?.substringBefore(" : ").orEmpty())
            }
            return response
        } finally { c.disconnect() }
    }
}
