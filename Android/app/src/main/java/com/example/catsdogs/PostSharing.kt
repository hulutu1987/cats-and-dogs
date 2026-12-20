package com.example.catsdogs

import android.app.AlertDialog
import android.view.View
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean

/** Only explicit copy or share-with-link actions may publish a web copy. */
internal data class PostShareChoice(val copyLink: Boolean, val attachLink: Boolean) {
    fun publicLink(issue: () -> String): String? = if (copyLink || attachLink) issue() else null
}

private sealed interface PreparedShare {
    data class Link(val page: PostLink) : PreparedShare
    data class Card(val file: PreparedPostCard) : PreparedShare
}

private class UnavailableLink(cause: Throwable) : IOException(cause)

private fun MainActivity.verifiedShare(snapshot: JSONObject): JSONObject {
    val path = "/posts/" + enc(snapshot.string("id"))
    val latest = api.request(path)
    val source = snapshot.repostSource()
    if (!source.allowed || latest.repostSource() != source || latest.optLong("version") != snapshot.optLong("version") ||
        latest.string("authorId") != snapshot.string("authorId") || latest.string("text") != snapshot.string("text") ||
        latest.string("commentary") != snapshot.string("commentary") || !latest.sameShareContent(snapshot)) {
        throw IOException("贴文已更改，请刷新后重试。")
    }
    return latest
}

private fun MainActivity.prepareShare(
    snapshot: JSONObject, preview: SharePreview, choice: PostShareChoice, cancelled: AtomicBoolean
): PreparedShare {
    val latest = verifiedShare(snapshot)
    val path = "/posts/" + enc(latest.string("id"))
    val link = choice.publicLink {
        val body = JSONObject()
        latest.optLong("version").takeIf { it > 0 }?.let { body.put("version", it) }
        preview.publicCover()?.let { body.put("cover", it) }
        if (cancelled.get()) throw IOException("已取消分享")
        try {
            val url = api.request("$path/share-link", "POST", body).string("url")
            val origin = if (api.publicTest) WEB_ORIGIN else BuildConfig.ENDPOINT
            WebAddresses.resolveShare(url, origin, api.publicTest) ?: throw IOException("暂时无法生成公开链接")
        } catch (failure: IOException) {
            if (failure is HttpFailure && failure.status in listOf(401, 403, 404, 409)) throw failure
            throw UnavailableLink(failure)
        }
    }
    val outgoing = if (link == null) PreparedShare.Card(preparePostCard(preview))
        else PreparedShare.Link(PostLink(link, preview.summary))
    if (!choice.copyLink) verifiedShare(latest)
    return outgoing
}

internal fun MainActivity.postSharing(post: JSONObject) {
    if (!post.repostSource().allowed) return
    val controls = col().apply { pad(20, 6) }
    val sheet = AlertDialog.Builder(this).setTitle(R.string.share_post)
        .setView(ScrollView(this).apply { addView(controls) })
        .setNegativeButton("取消", null).create()
    val cancelled = AtomicBoolean()
    var preview: SharePreview? = null
    val image = ImageView(this).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    val attach = Switch(this).apply {
        setText(R.string.share_attach_link)
        setTextColor(ink)
        minHeight = dp(48)
        isChecked = true
    }
    val note = label(getString(if (api.publicTest) R.string.share_public_snapshot else R.string.share_public_page), 13, muted)
    val card = actionButton(getString(R.string.share_more), ActionStyle.PRIMARY)
    val copy = actionButton(getString(R.string.share_copy), ActionStyle.SECONDARY)
    val retry = actionButton("重新加载", ActionStyle.SECONDARY).apply { visibility = View.GONE }
    val targets = listOf(ShareTarget.X to "X", ShareTarget.WEIBO to "微博", ShareTarget.WECHAT to "微信")
    val direct = if (resources.configuration.fontScale >= 1.5f) col() else row()
    val status = label("", 14, muted).apply {
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        visibility = View.GONE
    }
    fun loading(busy: Boolean) {
        attach.isEnabled = !busy
        card.isEnabled = !busy
        copy.isEnabled = !busy
        for (i in 0 until direct.childCount) direct.getChildAt(i).isEnabled = !busy
    }
    fun preparePreview() {
        loading(true)
        status.visibility = View.VISIBLE
        status.setTextColor(muted)
        status.setText(R.string.share_creating_card)
        retry.visibility = View.GONE
        task({ renderSharePreview(verifiedShare(post)) }, { ready ->
            if (activeDialog !== sheet || !sheet.isShowing) return@task
            preview = ready
            image.setImageBitmap(ready.image)
            image.contentDescription = getString(R.string.share_preview, post.string("authorName"), ready.summary)
            image.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            status.visibility = View.GONE
            loading(false)
        }, { error ->
            if (activeDialog !== sheet || !sheet.isShowing) return@task
            status.setTextColor(getColor(R.color.danger))
            status.text = message(error)
            retry.visibility = View.VISIBLE
        })
    }
    fun share(target: ShareTarget) {
        val artwork = preview ?: return
        if (!sheet.isShowing || !foreground || !attach.isEnabled) return
        if (!attach.isChecked && target != ShareTarget.MORE) return
        val choice = PostShareChoice(target == ShareTarget.COPY, attach.isChecked)
        loading(true)
        status.visibility = View.VISIBLE
        status.setTextColor(muted)
        status.setText(if (choice.attachLink) R.string.share_creating_link else R.string.share_creating_card)
        task({ prepareShare(post, artwork, choice, cancelled) }, { result ->
            if (activeDialog !== sheet || !sheet.isShowing) return@task
            loading(false)
            status.visibility = View.GONE
            if (!foreground) return@task
            sheet.dismiss()
            when (result) {
                is PreparedShare.Link -> sharePostLink(result.page, target)
                is PreparedShare.Card -> sharePostCard(result.file)
            }
        }, { error ->
            if (activeDialog === sheet && sheet.isShowing) {
                loading(false)
                status.setTextColor(getColor(R.color.danger))
                status.text = when {
                    error is UnavailableLink -> "链接暂时不可用。请重试，或关闭「附带公开链接」后分享图片。"
                    error is HttpFailure && error.status in listOf(403, 404, 409) -> "贴文已更改或不再公开。"
                    else -> message(error)
                }
            }
        })
    }
    for ((index, entry) in targets.withIndex()) {
        val (target, name) = entry
        val shortcut = actionButton(name, ActionStyle.SECONDARY) { share(target) }.apply {
            contentDescription = getString(R.string.share_target, name)
            setPadding(dp(4), dp(6), dp(4), dp(6))
        }
        val gap = if (index == 0) 0 else 8
        if (direct.orientation == LinearLayout.VERTICAL) direct.add(shortcut, gap)
        else direct.flex(shortcut, gap)
    }
    attach.setOnCheckedChangeListener { _, enabled ->
        status.visibility = View.GONE
        val visibility = if (enabled) View.VISIBLE else View.GONE
        direct.visibility = visibility
        copy.visibility = visibility
        note.visibility = visibility
        card.setText(if (enabled) R.string.share_more else R.string.share_image)
    }
    card.setOnClickListener { share(ShareTarget.MORE) }
    copy.setOnClickListener { share(ShareTarget.COPY) }
    retry.setOnClickListener { preparePreview() }
    val previewHeight = (resources.configuration.screenHeightDp / 3).coerceIn(120, 240)
    controls.add(image, h = previewHeight)
    controls.add(attach, 6)
    controls.add(note, 2)
    controls.add(direct, 16)
    controls.add(status, 10)
    controls.add(retry, 8)
    controls.add(card, 12)
    controls.add(copy, 9)
    dialog(sheet) {
        cancelled.set(true)
        image.setImageDrawable(null)
        preview = null
    }
    preparePreview()
}
