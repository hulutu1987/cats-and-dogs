package com.example.catsdogs

import android.content.ActivityNotFoundException
import android.content.Intent
import androidx.core.net.toUri
import java.net.URLEncoder

/** Package-scoped public send intents only. No private activities, SDK keys or auto-posting. */
internal enum class ShareTarget(val app: String? = null) {
    X("com.twitter.android"), WEIBO("com.sina.weibo"), WECHAT("com.tencent.mm"), MORE, COPY
}

/** An attached JPEG may cause recipients to silently discard the URL. Link shares
 * have one text item. Only X and Weibo need an accompanying draft caption. */
internal data class PostLink(val url: String, val summary: String) {
    fun text(target: ShareTarget): String = when (target) {
        ShareTarget.X, ShareTarget.WEIBO -> cardCaption(summary, url)
        else -> url
    }

    fun composer(target: ShareTarget): String? {
        fun encode(value: String) = URLEncoder.encode(value, "UTF-8").replace("+", "%20")
        return when (target) {
            ShareTarget.X -> "https://twitter.com/intent/tweet?url=${encode(url)}&text=${encode(summary)}"
            ShareTarget.WEIBO -> "https://service.weibo.com/share/share.php?url=${encode(url)}&title=${encode(summary)}"
            else -> null
        }
    }
}

internal fun MainActivity.sharePostLink(link: PostLink, target: ShareTarget) {
    if (target == ShareTarget.COPY) return copyWebLink(link.url)

    fun launch(intent: Intent) = try {
        startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    fun send(to: ShareTarget) = Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(Intent.EXTRA_TEXT, link.text(to))
        putExtra(Intent.EXTRA_TITLE, link.summary)
        setPackage(to.app)
    }

    if (target.app != null) {
        if (launch(send(target))) return
        link.composer(target)?.let { address ->
            if (launch(Intent(Intent.ACTION_VIEW, address.toUri()).addCategory(Intent.CATEGORY_BROWSABLE))) return
        }
        toast(getString(R.string.share_unavailable))
    }
    if (!launch(Intent.createChooser(send(ShareTarget.MORE), getString(R.string.share_post)))) {
        toast(getString(R.string.share_no_apps))
    }
}
