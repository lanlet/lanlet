package dev.lanlet.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WebActivityTest {
    @Test
    fun `visitor main document connection failures show hotspot help`() {
        for (code in listOf(-2, -6, -8)) {
            assertTrue(shouldShowLanConnectionHelp(true, "http", "192.0.2.15", "192.0.2.15", code))
        }
    }

    @Test
    fun `non-network subresource and local failures do not show hotspot help`() {
        assertFalse(shouldShowLanConnectionHelp(false, "http", "192.0.2.15", "192.0.2.15", -6))
        assertFalse(shouldShowLanConnectionHelp(true, "http", "cdn.example", "192.0.2.15", -6))
        assertFalse(shouldShowLanConnectionHelp(true, "http", "192.0.2.15", "192.0.2.15", -10))
        assertFalse(shouldShowLanConnectionHelp(true, "file", null, "192.0.2.15", -6))
        assertFalse(shouldShowLanConnectionHelp(true, "http", "127.0.0.1", "127.0.0.1", -6))
    }
}
