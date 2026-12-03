package com.familyshield.agent.setup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Issue #1409: stable per-device identifier (domain-separated SHA-256 of ANDROID_ID) sent on
 * `/v1/devices/pair/claim` so re-pairing the same physical phone to the same child retires its
 * prior Device row without affecting a second physical phone of the same model.
 *
 * Mutants caught (AGENTS.md §3):
 * - return raw ANDROID_ID instead of SHA-256 → regex/raw-id assertions fail.
 * - omit normalization or use random salt per call → determinism assertion fails.
 * - remove `deviceFingerprint` from `PairingActivity.kt` claim JSON → wiring assertion fails.
 */
class DeviceInstallationFingerprintTest {

    @Test
    fun `fromAndroidId produces deterministic 64-hex SHA-256 without echoing raw id`() {
        val raw = "A1B2c3d4E5f60708"
        val fp1 = DeviceInstallationFingerprint.fromAndroidId(raw)
        val fp2 = DeviceInstallationFingerprint.fromAndroidId("  a1b2c3d4e5f60708  ")

        assertNotNull(fp1)
        assertEquals(fp1, fp2)
        assertTrue("Expected 64 lowercase hex chars, got $fp1", fp1!!.matches(Regex("^[0-9a-f]{64}$")))
        assertFalse("Fingerprint must not contain raw ANDROID_ID", fp1.contains(raw.lowercase()))
    }

    @Test
    fun `distinct physical phones produce distinct fingerprints`() {
        val flip1 = DeviceInstallationFingerprint.fromAndroidId("1111222233334444")
        val flip2 = DeviceInstallationFingerprint.fromAndroidId("5555666677778888")
        assertNotNull(flip1)
        assertNotNull(flip2)
        assertNotEquals(flip1, flip2)
    }

    @Test
    fun `blank or null androidId returns null`() {
        assertNull(DeviceInstallationFingerprint.fromAndroidId(null))
        assertNull(DeviceInstallationFingerprint.fromAndroidId(""))
        assertNull(DeviceInstallationFingerprint.fromAndroidId("   "))
    }

    @Test
    fun `PairingActivity sends deviceFingerprint in pair claim body`() {
        val src = File("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        assertTrue(
            "PairingActivity must compute DeviceInstallationFingerprint.forContext",
            src.contains("DeviceInstallationFingerprint.forContext("),
        )
        assertTrue(
            "PairingActivity must attach deviceFingerprint to /v1/devices/pair/claim body",
            src.contains("put(\"deviceFingerprint\""),
        )
    }
}
