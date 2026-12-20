package com.example.catsdogs

/** Direct profiles need one context. A connection opened from a follow list is verified by the server. */
internal class ReportTarget private constructor(private val subject: Map<String, String>) {
    val isPost get() = "postId" in subject && "commentId" !in subject && "userId" !in subject
    fun submission(reason: String, notes: String): Map<String, String> {
        val detail = notes.trim()
        val message = if (detail.isEmpty()) reason else "$reason · $detail"
        require(reason.isNotBlank() && message.codePointCount(0, message.length) <= 500)
        return subject + ("reason" to message)
    }

    companion object {
        fun post(postId: String, commentId: String = ""): ReportTarget {
            require(postId.isNotBlank())
            val fields = mutableMapOf("postId" to postId)
            if (commentId.isNotBlank()) fields["commentId"] = commentId
            return ReportTarget(fields)
        }

        fun connection(userId: String): ReportTarget {
            require(userId.isNotBlank())
            return ReportTarget(mapOf("userId" to userId))
        }

        fun profile(userId: String, postId: String, token: String): ReportTarget {
            require(userId.isNotBlank() && (postId.isNotBlank() xor token.isNotBlank()))
            val source = if (token.isNotBlank()) "profileToken" to token else "postId" to postId
            return ReportTarget(mapOf("userId" to userId, source))
        }

        // An empty response must never produce a fabricated "success" receipt.
        fun receipt(id: String): String {
            if (id.isEmpty() || id.any { it !in '0'..'9' }) {
                throw java.io.IOException("未能确认举报回执，请重试。")
            }
            return id
        }
    }
}
