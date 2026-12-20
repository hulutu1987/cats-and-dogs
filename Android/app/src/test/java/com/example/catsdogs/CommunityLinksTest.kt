package com.example.catsdogs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

class CommunityLinksTest {
    @Test fun newlySharedProfilesUseTheCurrentScheme() {
        val link = publicProfileLink("public_test-12")
        assertEquals("catsdogs://profile/public_test-12", link)
        assertTrue(acceptsCommunityLink(URI(link).scheme))
    }

    @Test fun rejectUnrelatedSchemes() {
        assertFalse(acceptsCommunityLink("catsdogs.other"))
        assertFalse(acceptsCommunityLink("https"))
        assertFalse(acceptsCommunityLink(null))
    }
}
