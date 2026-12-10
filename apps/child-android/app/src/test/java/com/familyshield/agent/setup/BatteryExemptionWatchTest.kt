package com.familyshield.agent.setup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1636. The four rows are the whole detector, and the two the review asked for by name are
 * [powerKeeperAttestedFamilyStaysQuiet] (case A) and [aSecondEventDoesNotLogTwice] (case B).
 */
class BatteryExemptionWatchTest {

    @Test
    fun heldWhenAndroidStillReportsTheExemption() {
        assertEquals(
            BatteryExemptionVerdict.HELD,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = false),
        )
    }

    @Test
    fun powerKeeperAttestedFamilyStaysQuiet() {
        // Case A: on MIUI a valid parent-attested grant is `isIgnoringBatteryOptimizations == false`, so a
        // family that never produced an Android observation must never be told the exemption dropped.
        assertEquals(
            BatteryExemptionVerdict.UNCONFIRMED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false),
        )
    }

    @Test
    fun aRecordedObservationFollowedByFalseReportsTheDrop() {
        // Case B, first event.
        assertEquals(
            BatteryExemptionVerdict.DROPPED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false),
        )
    }

    @Test
    fun aSecondEventDoesNotLogTwice() {
        // Case B, the other receiver in the same minute: the drop is already on record.
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true),
        )
    }

    @Test
    fun anUnreadableStatusKeepsTheQuestionOpenAndChangesNothing() {
        // Codex, #1639 readback: a `PowerManager` throw is not a lost exemption. The verdict must not become
        // DROPPED, and neither stored flag may move — otherwise a broken read consumes the one report the real
        // drop would need.
        val verdict = BatteryExemptionWatch.evaluate(
            observedExemptBefore = true,
            androidExemptNow = null,
            alreadyLogged = false,
        )
        assertEquals(BatteryExemptionVerdict.UNKNOWN, verdict)
        assertFalse(BatteryExemptionWatch.authorizesWrites(verdict))
        assertFalse(BatteryExemptionWatch.marksDropLogged(verdict))
    }

    @Test
    fun anUnreadableBaselineOrFlagAlsoKeepsTheQuestionOpen() {
        // Codex, #1639 readback: the same collapse to `false` happened at the stored-flag reads. An unreadable
        // baseline or reporting flag must not fabricate a drop either.
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = null, androidExemptNow = false, alreadyLogged = false),
        )
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = null),
        )
    }

    @Test
    fun onlyAFullyKnownHeldVerdictMayWriteTheStoredFlags() {
        // A false read is also the signature of a valid MIUI grant, and an unknown read is not evidence either.
        // The fourth readback case: Android true beside an unreadable flag is UNKNOWN, and UNKNOWN must not write.
        assertTrue(BatteryExemptionWatch.authorizesWrites(BatteryExemptionVerdict.HELD))
        for (v in listOf(BatteryExemptionVerdict.DROPPED, BatteryExemptionVerdict.ALREADY_LOGGED,
                         BatteryExemptionVerdict.UNCONFIRMED, BatteryExemptionVerdict.UNKNOWN)) {
            assertFalse(v.name, BatteryExemptionWatch.authorizesWrites(v))
        }
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = null),
        )
    }

    @Test
    fun theReportedFlagIsSetOnlyByTheDropItself() {
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.DROPPED))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.HELD))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.UNCONFIRMED))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.ALREADY_LOGGED))
    }

    @Test
    fun theLogLineCarriesTheVerdictAndTheEvent() {
        // Both receivers write the same tag and shape, so one grep finds either event in a capture.
        assertEquals(
            "battery_exemption verdict=dropped reason=package_replaced",
            BatteryExemptionWatch.logLine(BatteryExemptionVerdict.DROPPED, BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED),
        )
    }
}
