package com.example.catsdogs

/** An empty owner must never trigger a blanket clear, and "1" must not clear "10". */
internal fun settingsForDeletedAccount(owner: String, keys: Set<String>): List<String> {
    if (owner.isBlank() || ':' in owner) return emptyList()
    val prefix = "$owner:"
    return keys.filter { it.startsWith(prefix) }
}
