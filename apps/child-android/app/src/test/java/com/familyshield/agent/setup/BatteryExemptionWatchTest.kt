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
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = false, powerKeeperAttested = false),
        )
    }

    @Test
    fun powerKeeperAttestedFamilyStaysQuiet() {
        // Case A: on MIUI a valid parent-attested grant is `isIgnoringBatteryOptimizations == false`, so a
        // family that never produced an Android observation must never be told the exemption dropped. Since
        // #1707 the attestation is read from the record rather than assumed: the verdict is ATTESTED, it is
        // logged once, and it never writes the baseline.
        val first = BatteryExemptionWatch.evaluate(
            observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = true,
        )
        assertEquals(BatteryExemptionVerdict.ATTESTED, first)
        assertTrue("logged once", BatteryExemptionWatch.marksDropLogged(first))
        assertFalse(BatteryExemptionWatch.authorizesWrites(first))
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(
                observedExemptBefore = false, androidExemptNow = false, alreadyLogged = true, powerKeeperAttested = true,
            ),
        )
        assertEquals(
            "battery_exemption verdict=attested reason=boot_completed",
            BatteryExemptionWatch.logLine(first, BatteryExemptionWatchdog.REASON_BOOT),
        )
    }

    @Test
    fun aConfirmedPhoneWithAutostartAllowedIsHeldAlthoughAndroidOnceExemptedIt() {
        // #1636: PowerKeeper takes OSRA off Android's list whenever the web filter connects. Not a drop.
        assertEquals(
            BatteryExemptionVerdict.ATTESTED,
            BatteryExemptionWatch.evaluate(
                observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = true,
                autostartAllowed = true,
            ),
        )
        assertEquals(
            "Autostart alone is not a confirmation",
            BatteryExemptionVerdict.DROPPED,
            BatteryExemptionWatch.evaluate(
                observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = false,
                autostartAllowed = true,
            ),
        )
    }

    @Test
    fun anAttestedPhoneThatAndroidOnceExemptedAndNoLongerDoesIsARealDrop() {
        // Ruling (b) on PR #1723: the attestation does not excuse a drop Android itself showed us.
        assertEquals(
            BatteryExemptionVerdict.DROPPED,
            BatteryExemptionWatch.evaluate(
                observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = true,
            ),
        )
    }

    @Test
    fun anUnreadableAttestationKeepsTheQuestionOpen() {
        val verdict = BatteryExemptionWatch.evaluate(
            observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = null,
        )
        assertEquals(BatteryExemptionVerdict.UNKNOWN, verdict)
        assertFalse(BatteryExemptionWatch.marksDropLogged(verdict))
    }

    @Test
    fun notHeldWithNoBaselineIsMissingAndReportedOnce() {
        // #1707 (lead's ruling): Ahmed's Redmi lost the exemption on 1688, which kept
        // no baseline, so 1788 read "never observed, not held" and said nothing. That state is now MISSING: it
        // is logged once, like a drop, and the second event of the episode is ALREADY_LOGGED.
        val first = BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = false)
        assertEquals(BatteryExemptionVerdict.MISSING, first)
        assertTrue(BatteryExemptionWatch.marksDropLogged(first))
        assertFalse("a not-held read never writes the baseline", BatteryExemptionWatch.authorizesWrites(first))
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = true, powerKeeperAttested = false),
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
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = false),
        )
    }

    @Test
    fun aSecondEventDoesNotLogTwice() {
        // Case B, the other receiver in the same minute: the drop is already on record.
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true, powerKeeperAttested = false),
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
            powerKeeperAttested = false,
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
            BatteryExemptionWatch.evaluate(observedExemptBefore = null, androidExemptNow = false, alreadyLogged = false, powerKeeperAttested = false),
        )
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = null, powerKeeperAttested = false),
        )
    }

    @Test
    fun onlyAFullyKnownHeldVerdictMayWriteTheStoredFlags() {
        // A false read is also the signature of a valid MIUI grant, and an unknown read is not evidence either.
        // The fourth readback case: Android true beside an unreadable flag is UNKNOWN, and UNKNOWN must not write.
        assertTrue(BatteryExemptionWatch.authorizesWrites(BatteryExemptionVerdict.HELD))
        for (v in listOf(BatteryExemptionVerdict.DROPPED, BatteryExemptionVerdict.ALREADY_LOGGED,
                         BatteryExemptionVerdict.MISSING, BatteryExemptionVerdict.ATTESTED,
                         BatteryExemptionVerdict.UNKNOWN)) {
            assertFalse(v.name, BatteryExemptionWatch.authorizesWrites(v))
        }
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = null, powerKeeperAttested = false),
        )
    }

    @Test
    fun theLoggedFlagIsSetOnlyByTheFirstReportOfAnEpisode() {
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.DROPPED))
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.MISSING))
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.ATTESTED))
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
