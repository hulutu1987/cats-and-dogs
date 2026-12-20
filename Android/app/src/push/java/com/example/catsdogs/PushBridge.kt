package com.example.catsdogs

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

internal object PushBridge {
    const val available = true
    const val channel = "post_interactions"
    private const val permission = 4832

    fun enabled(activity: MainActivity) = Vault(activity).get("notifications") == "enabled"

    fun resume(activity: MainActivity) {
        if (enabled(activity)) register(activity, quiet = true)
    }

    fun disable(activity: MainActivity) {
        val session = activity.api.token
        if (session.isBlank()) return
        val prefs = Vault(activity)
        activity.task({
            activity.api.request("/me/push", "DELETE", bearer = session)
        }, {
            if (activity.api.token == session) {
                prefs.set("notifications", "")
                prefs.set("registeredFcm", "")
                activity.getSystemService(NotificationManager::class.java).cancelAll()
                activity.toast("已关闭系统通知")
                activity.reload()
            }
        })
    }

    fun enable(activity: MainActivity) {
        val manager = activity.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(channel, "帖子互动", NotificationManager.IMPORTANCE_DEFAULT))
        if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), permission)
        } else {
            register(activity)
        }
    }

    fun permissionResult(activity: MainActivity, requestCode: Int, results: IntArray) {
        if (requestCode != permission) return
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) register(activity)
        else activity.toast("系统通知未开启，您仍可查看应用内的互动通知。")
    }

    private fun register(activity: MainActivity, quiet: Boolean = false) {
        if (!activity.getSystemService(NotificationManager::class.java).areNotificationsEnabled()) {
            if (!quiet) activity.toast("请在系统设置中允许 ${activity.getString(R.string.app_name)} 通知。")
            return
        }
        val session = activity.api.token
        if (session.isEmpty()) return
        val prefs = Vault(activity)
        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
            if (activity.isDestroyed || activity.api.token != session || (quiet && !enabled(activity))) return@addOnCompleteListener
            if (!task.isSuccessful) {
                if (!quiet) activity.toast("暂时无法注册系统通知，请检查网络后重试。")
                return@addOnCompleteListener
            }
            if (quiet && prefs.get("registeredFcm") == task.result) return@addOnCompleteListener
            activity.task({
                activity.api.request("/me/push", "PUT", obj("platform" to "fcm", "token" to task.result), session)
            }, {
                if (activity.api.token == session) {
                    prefs.set("notifications", "enabled")
                    prefs.set("registeredFcm", task.result)
                    if (!quiet) { activity.toast("已开启帖子互动通知"); activity.reload() }
                }
            })
        }
    }
}

/** No message text or author data crosses the provider. Recheck the recipient before presentation. */
class PostMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        super.onNewToken(token)
        val vault = Vault(this)
        val session = vault.get("session")
        if (session.isBlank() || vault.get("notifications") != "enabled") return
        runCatching { Api().request("/me/push", "PUT", obj("platform" to "fcm", "token" to token), session) }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val id = message.data["notificationId"]?.takeIf { it.matches(Regex("[A-Za-z0-9_-]{1,128}")) } ?: return
        val vault = Vault(this)
        val session = vault.get("session")
        if (session.isBlank() || vault.get("notifications") != "enabled") return
        val notice = runCatching { Api().request("/notifications/" + enc(id), bearer = session) }.getOrNull() ?: return
        if (notice.optBoolean("read") || vault.get("session") != session) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(NotificationChannel(PushBridge.channel, "帖子互动", NotificationManager.IMPORTANCE_DEFAULT))
        val intent = Intent(this, MainActivity::class.java).apply {
            action = "com.example.catsdogs.OPEN_NOTICE." + id
            putExtra("notificationId", id)
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val tap = PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val reaction = Pet.fromNotice(notice.optString("kind"))
        val line = if (reaction == null) "你有一条新的互动通知。" else "你收到一个" + reaction.title + "。"
        val alert = Notification.Builder(this, PushBridge.channel).setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(getString(R.string.app_name)).setContentText(line).setContentIntent(tap)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build()
        manager.notify(id, 1, alert)
    }
}
