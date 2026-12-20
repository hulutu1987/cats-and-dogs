package com.example.catsdogs

import java.io.IOException
import org.junit.Assert.*
import org.junit.Test

class ReportTargetTest {
    @Test fun postsAndCommentsUseDifferentTargets() {
        val post = ReportTarget.post("1").submission("垃圾信息", "   ")
        assertEquals(mapOf("postId" to "1", "reason" to "垃圾信息"), post)
        val comment = ReportTarget.post("1", "5").submission("骚扰", "  详情  ")
        assertEquals(mapOf("postId" to "1", "commentId" to "5", "reason" to "骚扰 · 详情"), comment)
    }

    @Test fun profileUsesExactlyOneUnescapedSource() {
        val direct = ReportTarget.profile("3", "7", "").submission("侵权", "")
        assertEquals(mapOf("userId" to "3", "postId" to "7", "reason" to "侵权"), direct)
        val shared = ReportTarget.profile("3", "", "a_SH-safe").submission("侵权", "")
        assertEquals(mapOf("userId" to "3", "profileToken" to "a_SH-safe", "reason" to "侵权"), shared)
        assertThrows(IllegalArgumentException::class.java) { ReportTarget.profile("3", "", "") }
        assertThrows(IllegalArgumentException::class.java) { ReportTarget.profile("3", "7", "a_SH-safe") }
    }

    @Test fun rejectInvalidTargetsAndOverlongReasons() {
        assertThrows(IllegalArgumentException::class.java) { ReportTarget.post("") }
        assertThrows(IllegalArgumentException::class.java) { ReportTarget.profile("", "7", "") }
        val target = ReportTarget.post("8")
        assertThrows(IllegalArgumentException::class.java) { target.submission("", "") }
        val text = target.submission("儿童安全", "测".repeat(480))
        assertTrue(text.getValue("reason").startsWith("儿童安全"))
        assertThrows(IllegalArgumentException::class.java) { target.submission("其他", "测".repeat(500)) }
    }

    @Test fun onlyServerIssuedReceiptIsShown() {
        assertEquals("42", ReportTarget.receipt("42"))
        for (bad in listOf("", " ", "null", "unknown", "1.0", "24\n")) {
            assertThrows(IOException::class.java) { ReportTarget.receipt(bad) }
        }
    }
}
