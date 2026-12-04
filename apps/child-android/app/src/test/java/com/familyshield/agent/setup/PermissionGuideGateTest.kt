package com.familyshield.agent.setup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PermissionGuideGateTest {
    @Test fun `plays once for a supported grant on Android 13 and newer`() {
        assertTrue(PermissionGuideGate.shouldShow(enabled = true, sdk = 33, grant = "ACCESSIBILITY", alreadyShown = false))
        assertTrue(PermissionGuideGate.shouldShow(enabled = true, sdk = 36, grant = "BATTERY", alreadyShown = false))
    }

    @Test fun `never replays after the first time`() {
        assertFalse(PermissionGuideGate.shouldShow(enabled = true, sdk = 34, grant = "ACCESSIBILITY", alreadyShown = true))
    }

    @Test fun `off when the switch is off, which is every Play and production build`() {
        assertFalse(PermissionGuideGate.shouldShow(enabled = false, sdk = 34, grant = "ACCESSIBILITY", alreadyShown = false))
    }

    @Test fun `older phones keep today's text flow`() {
        assertFalse(PermissionGuideGate.shouldShow(enabled = true, sdk = 32, grant = "ACCESSIBILITY", alreadyShown = false))
    }

    @Test fun `grants without an animation skip the guide`() {
        assertFalse(PermissionGuideGate.shouldShow(enabled = true, sdk = 34, grant = "INSTALL_UPDATES", alreadyShown = false))
        assertFalse(PermissionGuideGate.shouldShow(enabled = true, sdk = 34, grant = "", alreadyShown = false))
    }

    @Test fun `every guide outcome opens the permission screen exactly once`() {
        // Continue / Skip / no guide / load error / renderer gone: the guide echoes the grant.
        assertEquals("BATTERY", PermissionGuideGate.grantAfterGuide(resultGrant = "BATTERY", pendingGrant = "BATTERY"))
        // Back press: no result data, the pending grant opens Settings.
        assertEquals("BATTERY", PermissionGuideGate.grantAfterGuide(resultGrant = null, pendingGrant = "BATTERY"))
        // PairingActivity recreated while the guide was open: pending was lost, the echo still opens Settings.
        assertEquals("OVERLAY", PermissionGuideGate.grantAfterGuide(resultGrant = "OVERLAY", pendingGrant = null))
        assertEquals("OVERLAY", PermissionGuideGate.grantAfterGuide(resultGrant = "", pendingGrant = "OVERLAY"))
        assertEquals(null, PermissionGuideGate.grantAfterGuide(resultGrant = null, pendingGrant = null))
    }

    @Test fun `every supported name is a real onboarding grant`() {
        val grants = OnboardingPolicy.Grant.values().map { it.name }.toSet()
        assertEquals(emptySet<String>(), PermissionGuideGate.SUPPORTED - grants)
    }
}
