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
    fun notHeldWithNoBaselineIsMissingAndReportedOnce() {
        // #1707 (lead's ruling, replaces case A's silence): Ahmed's Redmi lost the exemption on 1688, which kept
        // no baseline, so 1788 read "never observed, not held" and said nothing. That state is now MISSING: it
        // is logged once, like a drop, and the second event of the episode is ALREADY_LOGGED.
        val first = BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false)
        assertEquals(BatteryExemptionVerdict.MISSING, first)
        assertTrue(BatteryExemptionWatch.marksDropLogged(first))
        assertFalse("a not-held read never writes the baseline", BatteryExemptionWatch.authorizesWrites(first))
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = true),
        )
        assertEquals(
            "battery_exemption verdict=missing reason=health_sample",
            BatteryExemptionWatch.logLine(first, BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE),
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
                         BatteryExemptionVerdict.MISSING, BatteryExemptionVerdict.UNKNOWN)) {
            assertFalse(v.name, BatteryExemptionWatch.authorizesWrites(v))
        }
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = null),
        )
    }

    @Test
    fun theLoggedFlagIsSetOnlyByTheFirstReportOfAnEpisode() {
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.DROPPED))
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.MISSING))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.HELD))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.UNKNOWN))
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
