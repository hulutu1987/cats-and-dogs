package com.example.catsdogs

import java.net.IDN
import java.net.URI
import java.util.Locale

/** start/end refer to the original UTF-16 text, including duplicates. */
internal data class WebAddress(val start: Int, val end: Int, val url: String) {
    val display: String get() {
        val address = url.substringAfter("://")
        val site = address.substringBefore('/').substringBefore('?').substringBefore('#')
        val readable = address.removeSuffix("/")
        return if (readable.length <= 44 || site.length >= readable.length) readable
            else if (site.length >= 36) "$site/…"
            else readable.substring(0, 43).dropLastWhile { it.isHighSurrogate() } + "…"
    }
}

internal object WebAddresses {
    const val maximum = 4096
    private val webScheme = Regex("(?i)^https?://")
    // Bound repeated labels to the DNS length limit, including on huge pasted drafts.
    private const val asciiDomain = """(?:[a-z0-9][a-z0-9-]{0,62}\.){1,126}[a-z]{2,63}(?![a-z0-9_-]|\.[a-z0-9-])"""
    private val asciiHost = Regex("(?i)$asciiDomain")
    private val start = Regex(
        """(?i)(?<![a-z0-9_/@])https?://|(?<![a-z0-9._/@%+:\-])$asciiDomain"""
    )
    private val dangerous = Regex("""[\p{Cc}\p{Cf}\p{Z}\\]|(?i:%0[ad]|%00)""")
    private val allowedPath = Regex("""/p/[a-zA-Z0-9_-]{32,64}""")
    private val readerPath = Regex("""/p/[0-9a-f]{32}/?""")
    private val readerHosts = setOf("catsdogs-example.web.app", "catsdogs-example.firebaseapp.com")
    private val openPost = Regex("""catsdogs://post/([1-9][0-9]{0,18})""")
    private val terminal = ".,!?:;'…*"
    private val brackets = mapOf(')' to '(', ']' to '[', '}' to '{')
    private val separators = "<>\"“”‘’《》「」『』【】（），。！？、；：｜\u3000"

    /** Convert naked domains to HTTPS, reject custom protocols, credentials and ambiguous hosts. */
    fun validated(input: String): String? {
        val raw = input.trim()
        if (raw.length !in 3..maximum || dangerous.containsMatchIn(raw)) return null
        val absolute = if (webScheme.containsMatchIn(raw)) raw else "https://$raw"
        val uri = runCatching { URI(absolute) }.getOrNull() ?: return null
        val authority = uri.rawAuthority ?: return null
        if (authority.contains('@') || authority.contains('%') || authority.length > 260) return null
        val host = runCatching {
            IDN.toASCII(authority.substringBefore(':'), IDN.USE_STD3_ASCII_RULES).lowercase(Locale.ROOT)
        }.getOrNull() ?: return null
        val suffix = host.substringAfterLast('.')
        if (host.length !in 4..253 || '.' !in host || host.startsWith('.') || ".." in host ||
            suffix.length < 2 || (!suffix.startsWith("xn--") && !suffix.all(Char::isLetter))) return null
        val port = if (':' in authority) {
            val p = authority.substringAfter(':')
            if (!p.all { it in '0'..'9' } || p.toIntOrNull()?.let { it in 1..65535 } != true) return null
            ":$p"
        } else ""
        val tail = absolute.substring(uri.scheme.length + 3 + authority.length)
        return (uri.scheme.lowercase(Locale.ROOT) + "://" + host + port + tail).takeIf { it.length <= maximum }
    }

    /** A browser redirect must already be an explicit HTTPS URL, unlike a typed bare domain. */
    fun httpsNavigation(value: String): String? =
        if (value.startsWith("https://", ignoreCase = true)) validated(value) else null

    // A reader URL may acquire tracking parameters from another app. Its host
    // and token path must still match exactly before an in-page native handoff.
    fun readerPost(page: String, destination: String, mainFrame: Boolean, userTap: Boolean): String? {
        if (!mainFrame || !userTap) return null
        val id = openPost.matchEntire(destination)?.groupValues?.get(1) ?: return null
        val source = httpsNavigation(page)?.let(::URI) ?: return null
        if (source.rawAuthority !in readerHosts || !readerPath.matches(source.rawPath.orEmpty())) return null
        return id
    }

    // Pasted links may abut Chinese prose or emoji without an intervening space.
    // Never truncate a longer ASCII token, URL path, query or fragment.
    private fun readerBoundary(value: String): String {
        val path = value.indexOf("/p/")
        if (path < 0) return value
        val end = path + 3 + 32
        if (end >= value.length || value[end].code <= 127) return value
        val host = value.take(path).replaceFirst(webScheme, "").lowercase(Locale.ROOT)
        if (host !in readerHosts || !readerPath.matches(value.substring(path, end))) return value
        return value.take(end)
    }

    fun detect(text: String): List<WebAddress> {
        val matches = mutableListOf<WebAddress>()
        var cursor = 0
        while (cursor < text.length) {
            val token = start.find(text, cursor) ?: break
            val begin = token.range.first
            var end = token.range.last + 1
            val naked = !token.value.endsWith("://")
            // Don't absorb CJK prose immediately after a bare ASCII host.
            if (!naked) {
                val host = asciiHost.matchAt(text, end)
                if (host != null) {
                    val after = host.range.last + 1
                    if (after < text.length && (text[after].isLetter() || text[after].isHighSurrogate())) {
                        end = after
                    }
                }
            }
            if ((!naked && end == token.range.last + 1) || end < text.length && text[end] in "/?#:@\\%") {
                while (end < text.length && !text[end].isWhitespace() && text[end] !in separators) end++
            }
            cursor = end
            if (end - begin > maximum) continue
            var candidate = text.substring(begin, end).trimEnd { it in terminal }
            while (candidate.isNotEmpty()) {
                val close = candidate.last()
                val open = brackets[close] ?: break
                val extra = candidate.count { it == close } - candidate.count { it == open }
                if (extra <= 0) break
                candidate = candidate.dropLast(extra.coerceAtMost(candidate.takeLastWhile { it == close }.length))
                    .trimEnd { it in terminal }
            }
            val bounded = readerBoundary(candidate)
            if (bounded.length < candidate.length) {
                candidate = bounded
                cursor = begin + bounded.length
            }
            validated(candidate)?.let { matches += WebAddress(begin, begin + candidate.length, it) }
        }
        return matches
    }

    fun resolveShare(url: String, origin: String, publicTest: Boolean): String? {
        val home = runCatching { URI(origin) }.getOrNull() ?: return null
        val candidate = if (!publicTest && allowedPath.matches(url)) home.scheme + "://" + home.rawAuthority + url else url
        if (!validShare(candidate, origin)) return null
        if (publicTest && !readerPath.matches(URI(candidate).rawPath)) return null
        return candidate
    }

    /** A share response is a capability. Never copy a redirect, credential or arbitrary server URL. */
    fun validShare(url: String, origin: String): Boolean {
        val expected = runCatching { URI(origin) }.getOrNull() ?: return false
        val value = runCatching { URI(url) }.getOrNull() ?: return false
        return expected.scheme in listOf("https", "http") && expected.host != null &&
            expected.userInfo == null && value.scheme == expected.scheme &&
            value.rawAuthority == expected.rawAuthority && value.rawQuery == null &&
            value.rawFragment == null && allowedPath.matches(value.rawPath.orEmpty())
    }
}
