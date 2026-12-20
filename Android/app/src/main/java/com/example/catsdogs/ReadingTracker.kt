package com.example.catsdogs

import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import java.security.MessageDigest
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.WeakHashMap
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

/** Dwell time starts after scrolling stops. Only an actually visible public card or detail can qualify. */
internal class ReadingTracker(private val activity: MainActivity) {
    private val views=WeakHashMap<View,String>()
    private val since=mutableMapOf<String,Long>()
    private val recorded=mutableSetOf<String>()
    private val inFlight=mutableSetOf<String>()
    private val main=Handler(Looper.getMainLooper())
    private val worker=Executors.newSingleThreadExecutor()
    private var day=""
    private var owner=""
    private val check=Runnable { evaluate() }

    fun watch(view: View, post: JSONObject) {
        if(post.string("visibility")!="public" || post.string("authorId")==activity.me.string("id")) return
        views[view]=post.getString("id")
        view.addOnLayoutChangeListener { _,_,_,_,_,_,_,_,_ -> schedule() }
        schedule()
    }
    fun viewportChanged() { since.clear(); schedule() }
    private fun schedule() { main.removeCallbacks(check); main.post(check) }
    fun clearPage() { main.removeCallbacks(check); views.clear(); since.clear() }
    fun reset() { clearPage(); recorded.clear(); inFlight.clear(); day=""; owner="" }
    fun close() { reset(); worker.shutdownNow() }
    private fun digest(id: String): String {
        val bytes=MessageDigest.getInstance("SHA-256").digest((owner+"|"+day+"|"+id).toByteArray())
        return android.util.Base64.encodeToString(bytes,android.util.Base64.NO_WRAP)
    }
    private fun evaluate() {
        if(!activity.foreground || !activity.hasWindowFocus() || activity.api.token.isEmpty()) { since.clear(); return }
        val today=LocalDate.now(ZoneOffset.UTC).toString()
        val user=activity.me.string("id")
        if(user.isEmpty()) return
        if(user!=owner || today!=day) {
            day=today; owner=user; recorded.clear(); since.clear(); inFlight.clear()
            val saved=runCatching { JSONObject(activity.vault.get("viewReceipts")) }.getOrNull()
            if(saved?.string("date")==day && saved.string("owner")==owner) {
                saved.optJSONArray("receipts")?.let { a->for(i in 0 until a.length()) recorded.add(a.getString(i)) }
            } else activity.vault.set("viewReceipts","")
        }
        val now=SystemClock.uptimeMillis()
        val visible=mutableSetOf<String>()
        val viewport=Rect()
        if(!activity.scroll.getGlobalVisibleRect(viewport)) { since.clear(); return }
        val viewportArea=viewport.width().toLong()*viewport.height()
        for((v,id) in views) {
            val bounds=Rect()
            if(!v.isShown || !v.getGlobalVisibleRect(bounds) || !bounds.intersect(viewport)) continue
            val fullArea=minOf(viewportArea,v.width.toLong()*v.height)
            if(fullArea>0 && bounds.width().toLong()*bounds.height()*2>fullArea) visible.add(id)
        }
        since.keys.retainAll(visible)
        var delay=Long.MAX_VALUE
        for(id in visible) {
            val hash=digest(id)
            if(hash in recorded || hash in inFlight) continue
            val start=since.getOrPut(id){ now }
            val remaining=2000L-(now-start)
            if(remaining>0) delay=minOf(delay,remaining)
            else { since.remove(id); send(id,hash) }
        }
        if(delay!=Long.MAX_VALUE) main.postDelayed(check,delay.coerceAtLeast(1L))
    }
    private fun send(id: String,hash: String) {
        val session=activity.api.token; val stamp=day; val user=owner
        inFlight.add(hash)
        worker.execute {
            val result=runCatching { activity.api.request("/posts/"+enc(id)+"/view","PUT",obj(),session) }
            main.post {
                if(activity.isDestroyed || activity.api.token!=session || owner!=user || day!=stamp) return@post
                inFlight.remove(hash)
                if(result.isSuccess) {
                    recorded.add(hash)
                    if (activity.foreground && activity.route.page == "me") activity.refreshStats?.invoke()
                    activity.vault.set("viewReceipts",obj("owner" to owner,"date" to day,"receipts" to JSONArray(recorded.toList())).toString())
                } else if(activity.foreground && result.exceptionOrNull().let { it is HttpFailure && it.status==401 }) {
                    activity.clearSession()
                }
            }
        }
    }
}
