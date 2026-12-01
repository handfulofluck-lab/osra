package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1305 Item 23: unit tests for [UninstallAlertNotifier].
 *
 * Mutants covered:
 * - Dropping `protection_removed_for_uninstall` metadata type breaks server-side escalation on silence.
 * - Dropping either copy key loses the localized notice on updated Parent clients.
 * - Reusing a constant dedupe key instead of `eventAtMs` collapses two distinct removals into one.
 */
class UninstallAlertNotifierTest {

    @Test
    fun `buildAlert emits critical tamper alert with protection_removed_for_uninstall metadata and timestamped dedupeKey`() {
        val first = UninstallAlertNotifier.buildAlert(childId = "child-1", deviceId = "dev-redmi", eventAtMs = 1_700_000_001_000L)
        val second = UninstallAlertNotifier.buildAlert(childId = "child-1", deviceId = "dev-redmi", eventAtMs = 1_700_000_060_000L)

        assertEquals("critical", first.severity)
        assertEquals("tamper", first.category)
        assertEquals(UninstallAlertNotifier.TYPE_PROTECTION_REMOVED_FOR_UNINSTALL, first.metadata["type"])
        assertEquals("dev-redmi|protection_removed_for_uninstall|1700000001000", first.dedupeKey)
        assertNotEquals(first.dedupeKey, second.dedupeKey)
        assertEquals("alertTitleProtectionRemovedForUninstall", first.metadata["titleKey"])
        assertEquals("alertBodyProtectionRemovedForUninstall", first.metadata["bodyKey"])
        assertEquals("OSRA protection turned off", first.title)
        assertEquals(
            "The parent PIN was used to turn off OSRA's protection on your child's device, " +
                "so the app can now be uninstalled. If you or another parent didn't do this, check the device.",
            first.body,
        )
    }

    @Test
    fun `dedupeKey returns null when deviceId is blank or timestamp is non-positive`() {
        assertNull(UninstallAlertNotifier.dedupeKey(null, 1_700_000_001_000L))
        assertNull(UninstallAlertNotifier.dedupeKey("   ", 1_700_000_001_000L))
        assertNull(UninstallAlertNotifier.dedupeKey("dev-1", 0L))
    }
}
