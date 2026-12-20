package com.example.catsdogs

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.TextView
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.min

internal fun originLabel(raw: String?): String {
    val value = raw.orEmpty().trim()
    if (value.isEmpty() || value.codePointCount(0, value.length) > 80 ||
        value.codePoints().anyMatch { point ->
            when (Character.getType(point).toByte()) {
                Character.CONTROL, Character.FORMAT, Character.SURROGATE,
                Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR -> true
                else -> false
            }
        }) return ""
    return value
}

internal fun androidModel(): String {
    val model = originLabel(Build.MODEL).takeUnless { it.equals(Build.UNKNOWN, true) }.orEmpty()
    if (model.isBlank()) return "Android"
    val brand = originLabel(Build.MANUFACTURER)
    if (brand.isEmpty() || brand.equals(Build.UNKNOWN, true) || model.startsWith(brand, ignoreCase = true)) return model
    return originLabel(brand.replaceFirstChar { it.titlecase(Locale.ROOT) } + " " + model).ifEmpty { model }
}

private val publicationTime = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.ROOT)

internal fun postOriginLine(model: String, city: String, created: Instant? = null,
                            zone: ZoneId = ZoneId.systemDefault()): String {
    val time = created?.takeIf { it.epochSecond in 1..253402300799L }
        ?.let { publicationTime.format(it.atZone(zone)) }.orEmpty()
    return listOf(originLabel(model), originLabel(city), time).filter(String::isNotEmpty).joinToString(" · ")
}

internal fun JSONObject.postOriginLine() = postOriginLine(
    opt("deviceModel") as? String ?: "", opt("locationCity") as? String ?: "",
    optLong("createdAt").takeIf { it in 1..253402300799L }?.let(Instant::ofEpochSecond))

/** Explicit omission is durable even if a later editor has automatic lookup enabled. */
internal data class PostCity(val name: String = "", val automatic: Boolean = false, val omitted: Boolean = false) {
    fun canFill(enabled: Boolean, granted: Boolean) = enabled && granted && !omitted && name.isEmpty()
    fun available(enabled: Boolean, granted: Boolean) =
        if (automatic && (!enabled || !granted)) removed else this
    companion object {
        val removed = PostCity(omitted = true)
        fun saved(name: String?, automatic: Boolean): PostCity {
            val value = originLabel(name)
            // Never add a city to a restored location-free draft, including old drafts.
            return if (value.isEmpty()) removed else PostCity(value, automatic)
        }
    }
}

internal fun JSONObject.putPostOrigin(model: String, city: String) {
    originLabel(model).takeIf(String::isNotEmpty)?.let { put("deviceModel", it) }
    originLabel(city).takeIf(String::isNotEmpty)?.let { put("locationCity", it) }
}

/** Each lookup belongs to one visible editor. Preference and permission are independent. */
internal class PostCityPicker(
    private val activity: Activity,
    private val enabled: () -> Boolean,
    private val remember: (Boolean) -> Unit
) {
    private val main = Handler(Looper.getMainLooper())
    private val manager = activity.getSystemService(LocationManager::class.java)
    private var permissionAction: (() -> Unit)? = null
    private var listener: LocationListener? = null
    private var timeout: Runnable? = null
    private var generation = 0
    private var reset: (() -> Unit)? = null
    private var confirmation: AlertDialog? = null

    fun cancel() {
        generation++
        permissionAction = null
        listener?.let { runCatching { manager.removeUpdates(it) } }
        listener = null
        timeout?.let(main::removeCallbacks)
        timeout = null
        confirmation?.dismiss()
        confirmation = null
        reset?.invoke()
        reset = null
    }

    fun permissionResult(requestCode: Int) {
        if (requestCode != 917) return
        val action = permissionAction
        permissionAction = null
        action?.invoke()
    }

    private fun granted() =
        activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun available(city: PostCity) = city.available(enabled(), granted())

    fun controls(initial: PostCity = PostCity(), settingsOnly: Boolean = false,
                 editable: () -> Boolean = { true }, changed: (PostCity) -> Unit = {}): View {
        val box = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val toggle = Switch(activity).apply {
            text = "自动添加城市"
            minHeight = activity.dp(48)
            setTextColor(activity.getColor(R.color.text_primary))
        }
        val note = TextView(activity).apply {
            textSize = 13f; setTextColor(activity.getColor(R.color.text_muted))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        val notice = TextView(activity).apply {
            textSize = 13f; setTextColor(activity.getColor(R.color.text_muted))
            setText(R.string.automatic_city_notice)
        }
        val button = activity.actionButton("", ActionStyle.INLINE)
        var city = initial
        var looking = false
        fun render() {
            toggle.isChecked = enabled() && granted()
            note.text = when {
                city.name.isNotEmpty() -> "发布位置 · " + city.name
                city.omitted -> "本帖不显示城市。"
                else -> ""
            }
            button.text = if (city.name.isEmpty()) "添加所在城市" else "移除城市"
        }
        fun choose(next: PostCity) {
            if (!box.isAttachedToWindow || !editable()) return
            city = next
            changed(next)
            render()
        }
        fun lookup(auto: Boolean, optIn: Boolean = false) {
            if (!box.isAttachedToWindow || !editable()) return
            cancel()
            val ticket = generation
            looking = true
            reset = { looking = false; render() }
            fun fail(message: String) {
                if (ticket != generation) return
                cancel()
                note.text = message
            }
            fun found(value: String) {
                if (generation != ticket || !box.isAttachedToWindow || !editable()) return
                cancel()
                if (auto) {
                    if (city.canFill(enabled(), granted())) choose(PostCity(value, automatic = true))
                    return
                }
                val dialog = AlertDialog.Builder(activity)
                    .setTitle("在本帖显示城市？")
                    .setMessage("附近城市 · $value。城市名将随公开贴文展示。")
                    .setPositiveButton("添加城市") { _, _ -> choose(PostCity(value)) }
                    .setNegativeButton("取消", null).create()
                confirmation = dialog
                dialog.show()
            }
            fun start() {
                if (generation != ticket || !box.isAttachedToWindow || !editable()) return
                if (!granted()) {
                    if (optIn) remember(false)
                    fail("定位未授权，可以不带城市发布。")
                    return
                }
                if (optIn) remember(true)
                if (settingsOnly || auto && !city.canFill(enabled(), granted())) { cancel(); return }
                note.text = "正在获取大致城市…"
                button.text = "取消定位"
                val deadline = Runnable { fail("暂时无法获取城市，可以继续发布。") }
                timeout = deadline; main.postDelayed(deadline, 12000)
                locate(ticket, ::found, ::fail)
            }
            if (granted()) start()
            else if (auto && !optIn) cancel()
            else {
                note.text = "等待大致位置授权…"
                permissionAction = ::start
                activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION), 917)
            }
        }
        toggle.setOnClickListener {
            if (!editable()) { render(); return@setOnClickListener }
            if (toggle.isChecked) lookup(auto = true, optIn = true)
            else {
                cancel()
                remember(false)
                if (city.automatic) choose(PostCity.removed) else render()
            }
        }
        button.setOnClickListener {
            if (!editable()) return@setOnClickListener
            when {
                looking -> { cancel(); choose(PostCity.removed) }
                city.name.isNotEmpty() -> choose(PostCity.removed)
                else -> lookup(auto = false)
            }
        }
        box.addView(toggle)
        box.addView(notice)
        box.addView(note)
        if (!settingsOnly) box.addView(button)
        render()
        box.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) {
                // Revoked or expired permission must not reactivate an old preference
                // when the author later grants permission for a single manual addition.
                if (!granted() && enabled()) remember(false)
                if (settingsOnly) return
                val current = available(city)
                if (current != city) choose(current)
                if (city.canFill(enabled(), granted())) lookup(auto = true)
            }
            override fun onViewDetachedFromWindow(v: View) {
                if (looking || confirmation?.isShowing == true) cancel()
            }
        })
        return box
    }

    // Android does not require OEMs to supply a Geocoder backend. Use nearby
    // populated places only. The editor displays the city before publishing.
    private fun nearbyCity(location: Location): String {
        val longitudeScale = cos(Math.toRadians(location.latitude))
        var bestSquaredKm = 12.0 * 12.0
        var bestName = ""
        activity.assets.open("nearby-cities.tsv").bufferedReader().useLines { lines ->
            for (line in lines) {
                val first = line.indexOf('\t')
                val northKm = (line.substring(0, first).toDouble() - location.latitude) * 111.2
                if (abs(northKm) > 12) continue
                val second = line.indexOf('\t', first + 1)
                val delta = abs(line.substring(first + 1, second).toDouble() - location.longitude)
                val eastKm = min(delta, 360 - delta) * 111.2 * longitudeScale
                val distance = northKm * northKm + eastKm * eastKm
                if (distance < bestSquaredKm) {
                    bestSquaredKm = distance
                    bestName = line.substring(second + 1)
                }
            }
        }
        return bestName
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun locate(ticket: Int, found: (String) -> Unit, fail: (String) -> Unit) {
        fun resolve(location: Location) {
            listener?.let { runCatching { manager.removeUpdates(it) } }; listener = null
            Thread {
                val city = if (Geocoder.isPresent()) runCatching {
                    Geocoder(activity.applicationContext, Locale.getDefault())
                        .getFromLocation(location.latitude, location.longitude, 1)?.firstOrNull()?.locality
                }.getOrNull() else null
                val name = originLabel(city).ifEmpty { runCatching { nearbyCity(location) }.getOrDefault("") }
                main.post {
                    if (generation == ticket) {
                        if (name.isEmpty()) fail("未能识别城市，可以继续发布。") else found(name)
                    }
                }
            }.start()
        }
        val providers = runCatching { manager.getProviders(true) }.getOrDefault(emptyList())
            .filter { it in listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER) }
        val recent = providers.mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
            .filter { SystemClock.elapsedRealtimeNanos() - it.elapsedRealtimeNanos in 0L..300_000_000_000L }
            .maxByOrNull { it.elapsedRealtimeNanos }
        if (recent != null) { resolve(recent); return }
        val next = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                if (generation == ticket && listener === this) resolve(location)
            }
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
            override fun onProviderEnabled(provider: String) = Unit
            override fun onProviderDisabled(provider: String) = Unit
        }
        listener = next
        val subscribed = providers.map { runCatching { manager.requestLocationUpdates(it, 0, 0f, next, Looper.getMainLooper()) }.isSuccess }
        if (true !in subscribed) fail("定位服务不可用，可以继续发布。")
    }
}
