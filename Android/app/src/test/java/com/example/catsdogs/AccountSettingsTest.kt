package com.example.catsdogs

import org.junit.Assert.*
import org.junit.Test

class AccountSettingsTest {
    @Test fun removeOnlyTheConfirmedOwnersPreferences() {
        val own = setOf("1:aiEnabled", "1:originalLanguages", "1:motion")
        val keys = own + setOf("10:aiEnabled", "11:originalLanguages", "2:motion", "unrelated")
        assertEquals(own, settingsForDeletedAccount("1", keys).toSet())
        assertEquals(listOf("10:aiEnabled"), settingsForDeletedAccount("10", keys))
    }

    @Test fun unknownOrMalformedOwnerCannotClearOtherKeys() {
        val keys = setOf("1:motion", ":motion", "3:4:motion", "unrelated")
        for (owner in listOf("", " ", "3:4", "404")) {
            assertTrue(settingsForDeletedAccount(owner, keys).isEmpty())
        }
    }
}
