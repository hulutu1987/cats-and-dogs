package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class ProfileEditorTest {
    @Test fun nicknamePreservesDisplayCaseAndCollapsesSpacing() {
        assertEquals("猫 Cat", canonicalName("  猫　　Cat  "))
        assertNull(nicknameProblem("   猫 Cat   "))
        assertNull(nicknameProblem("a".repeat(40)))
        listOf("", "   ", "x".repeat(41),"a\nb","a\u0000b","a\u200Bb","x/y","a\$b","x.y","#cat","[z]").forEach {
            assertNotNull(it, nicknameProblem(it))
        }
    }
    @Test fun nonpublicFieldsAreNotInTheEditModel() {
        val changes = ProfileInput(" Cat  Lover "," x "," 杭州 "," https://example.com ")
        assertEquals(ProfileInput("Cat Lover","x","杭州","https://example.com"), changes.normalized())
        assertTrue(changes.validCity())
        assertFalse(changes.copy(city="City\nBlock").validCity())
        assertFalse(changes.copy(city="a".repeat(61)).validCity())
    }
    @Test fun acceptsOptionalHttpsButNoAlternateProtocolsOrCredentials() {
        for (valid in listOf("", "https://example.com", "https://example.org:8080/me?q=hello#cat"))
            assertTrue(valid, validPublicWebsite(valid))
        for (invalid in listOf("http://x","ftp://x","javascript:alert(1)","https:///a","https://example.com:",
            "https://cats.com\\@elsewhere.com", "https://user:secret@example.com/", "https://hello world",
            "https://x:65536", "https://a:0", "https://x/\u200F", "https://x/"+"a".repeat(210))) {
            assertFalse(invalid,validPublicWebsite(invalid))
        }
    }
}
