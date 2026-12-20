package com.example.catsdogs

import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.webkit.CookieManager
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import androidx.core.net.toUri

internal const val WEB_ORIGIN = "https://catsdogs-example.web.app"

internal fun MainActivity.copyWebLink(url: String) {
    runCatching {
        getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("链接", url))
    }.onSuccess {
        if (Build.VERSION.SDK_INT < 33) toast("已复制链接")
    }.onFailure { toast("无法复制链接") }
}

private fun MainActivity.openDefaultBrowser(url: String) {
    if (WebAddresses.validated(url) == null) return
    // Resolve the browser on a neutral origin first, avoiding verified app-link handlers for this domain.
    val intent = Intent(Intent.ACTION_VIEW, "https://example.org/".toUri()).addCategory(Intent.CATEGORY_BROWSABLE)
    val handler = packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName
    if (handler != null && handler != "android" && handler != packageName) intent.setPackage(handler)
    intent.data = url.toUri()
    runCatching { startActivity(intent) }.onFailure { toast("此设备没有可用的浏览器") }
}

/** Only explicit taps reach this view. Never pass the API token, cookies, or a native bridge. */
internal fun MainActivity.openWebLink(input: String) {
    val initial = WebAddresses.validated(input) ?: return toast("无法打开此链接")
    var current = initial
    val host = label("", 15, ink, true).apply {
        gravity = Gravity.CENTER
        textDirection = View.TEXT_DIRECTION_LTR
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.START
    }
    fun address(value: String) {
        current = value
        host.text = value.toUri().authority
        host.contentDescription = value
    }
    address(initial)
    val height = (resources.displayMetrics.heightPixels * 0.86).toInt()
    val content = col().apply { setBackgroundColor(paper) }
    val progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal)
    val pane = FrameLayout(this)
    val error = label("网页暂时无法显示，请尝试在浏览器中打开", 15, muted).apply {
        gravity = Gravity.CENTER
        setPadding(dp(20), dp(20), dp(20), dp(20))
        visibility = View.GONE
    }
    val modal = AlertDialog.Builder(this).setView(content).create()
    val secure = WebAddresses.httpsNavigation(initial)
    val browser = secure?.let { runCatching { WebView(this) }.getOrNull() }
    val back = iconButton("返回上一页", R.drawable.ui_arrow_back) {
        if (browser?.canGoBack() == true) browser.goBack() else modal.dismiss()
    }
    content.add(row().apply {
        addView(back)
        flex(host)
        addView(link("关闭") { modal.dismiss() })
    })
    content.add(progress, h = 2)
    // Some OEM alert windows measure custom content as wrap-content before the WebView has a page.
    content.addView(pane, LinearLayout.LayoutParams(-1, (height - dp(144)).coerceAtLeast(dp(96)), 1f))
    content.divider()
    content.add(row().apply {
        flex(link("复制链接") { copyWebLink(current) })
        flex(link("在浏览器打开") { openDefaultBrowser(current) })
    })
    pane.addView(error, FrameLayout.LayoutParams(-1, -1))
    fun failed() {
        browser?.visibility = View.GONE
        progress.visibility = View.INVISIBLE
        error.visibility = View.VISIBLE
    }
    if (browser != null) {
        browser.apply {
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            settings.apply {
                allowFileAccess = false
                allowContentAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                setGeolocationEnabled(false)
                setSupportMultipleWindows(false)
                javaScriptCanOpenWindowsAutomatically = false
                mediaPlaybackRequiresUserGesture = true
                safeBrowsingEnabled = true
                cacheMode = WebSettings.LOAD_NO_CACHE
                // Mobile sites use scripts and session storage. Only HTTPS gets a WebView,
                // with no host bridge, native credentials, local file access or mixed content.
                domStorageEnabled = true
                javaScriptEnabled = true
            }
            CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
            setDownloadListener { _, _, _, _, _ -> toast("请在浏览器打开网页以下载文件") }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val destination = request.url.toString()
                    val post = WebAddresses.readerPost(view.url.orEmpty(), destination,
                        request.isForMainFrame, request.hasGesture())
                    if (post != null && activeDialog === modal && modal.isShowing && this@openWebLink.foreground) {
                        // Finish the WebView callback before dismissing/destroying the view.
                        view.post {
                            if (activeDialog === modal && modal.isShowing && this@openWebLink.foreground && api.token.isNotBlank()) {
                                go(Route("post", post))
                            }
                        }
                        return true
                    }
                    if (WebAddresses.httpsNavigation(destination) == null) {
                        if (request.isForMainFrame) toast("此链接无法在应用内打开")
                        return true
                    }
                    return false
                }
                override fun onPageStarted(view: WebView, url: String, icon: android.graphics.Bitmap?) {
                    val next = WebAddresses.httpsNavigation(url)
                    if (next == null) {
                        view.stopLoading()
                        failed()
                        return
                    }
                    address(next)
                    view.visibility = View.VISIBLE
                    error.visibility = View.GONE
                    progress.visibility = View.VISIBLE
                }
                override fun onPageFinished(view: WebView, url: String) {
                    progress.visibility = View.INVISIBLE
                    WebAddresses.httpsNavigation(view.url.orEmpty())?.let { address(it) }
                }
                override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
                    // Single-page sites may change routes without starting another load.
                    WebAddresses.httpsNavigation(url)?.let { address(it) }
                }
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) failed()
                }
            }
            webChromeClient = object : WebChromeClient() {
                override fun onProgressChanged(view: WebView, value: Int) { progress.progress = value }
                override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult): Boolean {
                    result.confirm()
                    return true
                }
                override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult): Boolean {
                    result.cancel()
                    return true
                }
                override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?,
                                        result: JsPromptResult): Boolean {
                    result.cancel()
                    return true
                }
                override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult): Boolean {
                    result.confirm()
                    return true
                }
            }
        }
        pane.addView(browser, FrameLayout.LayoutParams(-1, -1))
    }
    modal.setOnKeyListener { _, key, event ->
        if (key != android.view.KeyEvent.KEYCODE_BACK || browser?.canGoBack() != true) false else {
            if (event.action == android.view.KeyEvent.ACTION_UP) browser.goBack()
            true
        }
    }
    dialog(modal) {
        browser?.stopLoading()
        pane.removeAllViews()
        browser?.destroy()
    }
    modal.window?.setLayout(LinearLayout.LayoutParams.MATCH_PARENT, height)
    when {
        secure == null -> {
            error.setText(R.string.web_link_insecure)
            failed()
        }
        browser == null -> failed()
        else -> browser.loadUrl(secure)
    }
}
