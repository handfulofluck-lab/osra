package com.familyshield.agent.setup

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Issue #81: what `pm clear` leaves behind, and the three states that must not be mistaken for it. */
class WipeDetectorTest {

    @Test
    fun `pm clear - admin still active, no pairing, no PIN - is a wipe`() {
        assertTrue(WipeDetector.dataCleared(adminActive = true, paired = false, pinConfigured = false))
    }

    @Test
    fun `a fresh install has no admin grant`() {
        assertFalse(WipeDetector.dataCleared(adminActive = false, paired = false, pinConfigured = false))
    }

    @Test
    fun `the parent's Re-pair keeps the PIN`() {
        assertFalse(WipeDetector.dataCleared(adminActive = true, paired = false, pinConfigured = true))
    }

    @Test
    fun `a paired phone is never a wipe`() {
        assertFalse(WipeDetector.dataCleared(adminActive = true, paired = true, pinConfigured = false))
    }

    /**
     * #1289: setup grants device admin in step 1 and pairs in step 2, so the pairing screen of a brand-new
     * install is "admin active, not paired, no PIN" too. Without the setup marker that reads as a `pm clear`
     * and shows a red "OSRA's data was cleared" banner on a phone that was never protected in the first place.
     */
    @Test
    fun `a first install whose admin came from the setup flow is not a wipe`() {
        assertFalse(
            WipeDetector.dataCleared(
                adminActive = true,
                paired = false,
                pinConfigured = false,
                setupAdminGranted = true,
            ),
        )
    }

    /**
     * The marker lives in the agent's DataStore, so `pm clear` erases it. A real wipe therefore arrives with
     * the marker absent — this asserts the flag stays false in that case and the wipe is still reported (#81).
     */
    @Test
    fun `a real wipe has no setup marker and is still flagged`() {
        assertTrue(
            WipeDetector.dataCleared(
                adminActive = true,
                paired = false,
                pinConfigured = false,
                setupAdminGranted = false,
            ),
        )
    }
}
