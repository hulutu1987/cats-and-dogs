package com.example.catsdogs

@Suppress("UNUSED_PARAMETER")
internal object PushBridge {
    const val available = false
    fun enabled(activity: MainActivity) = false
    fun resume(activity: MainActivity) {}
    fun disable(activity: MainActivity) {}
    fun enable(activity: MainActivity) {}
    fun permissionResult(activity: MainActivity, requestCode: Int, results: IntArray) {}
}
