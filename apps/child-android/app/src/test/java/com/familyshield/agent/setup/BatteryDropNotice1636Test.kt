package com.familyshield.agent.setup

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1636, notice row: when the child phone is told that Android stopped exempting OSRA, and when it is not.
 *
 * The decision rows are pure. The wiring rows read the source, because the receivers, the worker and the
 * notification need a device; the Redmi row on the PR is the proof for those.
 */
class BatteryDropNotice1636Test {

    private fun action(
        observed: Boolean?,
        exemptNow: Boolean?,
        shown: Boolean?,
        paired: Boolean? = true,
        setupComplete: Boolean? = true,
        attested: Boolean? = false,
    ) = BatteryExemptionWatch.noticeAction(
        observedExemptBefore = observed,
        androidExemptNow = exemptNow,
        noticeShown = shown,
        paired = paired,
        setupComplete = setupComplete,
        powerKeeperAttested = attested,
    )

    @Test
    fun aDropAfterARecordedExemptionShowsTheNotice() {
        assertEquals(BatteryNoticeAction.SHOW, action(observed = true, exemptNow = false, shown = false))
    }

    @Test
    fun notHeldWithNoBaselineAndNoAttestationIsToldOnce() {
        // #1707 (lead's ruling on Ahmed's Redmi R3): a phone that updated from a build with no baseline.
        assertEquals(BatteryNoticeAction.SHOW, action(observed = false, exemptNow = false, shown = false))
        assertEquals(BatteryNoticeAction.NONE, action(observed = false, exemptNow = false, shown = true))
    }

    @Test
    fun aPowerKeeperAttestedFamilyThatNeverHadTheAndroidExemptionIsNeverNagged() {
        // Ruling (a) on PR #1723: held by attestation. No child notice and, through the same gate, no parent alert.
        assertEquals(
            BatteryNoticeAction.NONE,
            action(observed = false, exemptNow = false, shown = false, attested = true),
        )
    }

    @Test
    fun anAttestedPhoneIsStillToldWhenAndroidOnceExemptedItAndNoLongerDoes() {
        // Ruling (b): a real drop, told once per episode, attested or not.
        assertEquals(
            BatteryNoticeAction.SHOW,
            action(observed = true, exemptNow = false, shown = false, attested = true),
        )
        assertEquals(
            BatteryNoticeAction.NONE,
            action(observed = true, exemptNow = false, shown = true, attested = true),
        )
    }

    @Test
    fun nothingIsSaidWhileSetupIsStillOpen() {
        // The battery step is still in front of the parent; the first read after setup completes reports it.
        assertEquals(
            BatteryNoticeAction.NONE,
            action(observed = false, exemptNow = false, shown = false, setupComplete = false),
        )
        assertEquals(
            BatteryNoticeAction.NONE,
            action(observed = true, exemptNow = false, shown = false, setupComplete = false),
        )
        assertEquals(
            BatteryNoticeAction.SHOW,
            action(observed = false, exemptNow = false, shown = false, setupComplete = true),
        )
    }

    @Test
    fun oneEpisodeShowsOneNoticeAcrossBootUpdateAndHealthSample() {
        // The watchdog persists `battery_drop_notice_shown` before posting; every later read of the episode,
        // whichever of the three sources fires it, stays quiet.
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = false, shown = true))
    }

    @Test
    fun aPhoneUpgradedFromTheDiagnosticBuildStillGetsItsOneNotice() {
        // #1639 already logged this drop, so the verdict is ALREADY_LOGGED; the notice has its own flag.
        val verdict = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true, powerKeeperAttested = false)
        assertEquals(BatteryExemptionVerdict.ALREADY_LOGGED, verdict)
        assertEquals(BatteryNoticeAction.SHOW, action(observed = true, exemptNow = false, shown = false))
    }

    @Test
    fun aPositiveReadWithdrawsTheNoticeAndRearmsTheNextDrop() {
        assertEquals(BatteryNoticeAction.WITHDRAW, action(observed = true, exemptNow = true, shown = true))
        // After the watchdog clears the flag on WITHDRAW, a new drop is a new notice.
        assertEquals(BatteryNoticeAction.SHOW, action(observed = true, exemptNow = false, shown = false))
    }

    @Test
    fun anUnpairedPhoneIsNotNotified() {
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = false, shown = false, paired = false))
    }

    @Test
    fun anUnreadableInputNeitherShowsNorWithdraws() {
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = null, shown = false))
        assertEquals(
            BatteryNoticeAction.NONE,
            action(observed = true, exemptNow = false, shown = false, setupComplete = null),
        )
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = false, shown = null))
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = true, shown = true, paired = null))
        assertEquals(BatteryNoticeAction.NONE, action(observed = null, exemptNow = false, shown = false))
        assertEquals(BatteryNoticeAction.NONE, action(observed = false, exemptNow = false, shown = false, attested = null))
    }

    @Test
    fun watchdogPersistsBeforeShowingAndClearsOnWithdraw() {
        val watchdog = readSource("src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        val persist = watchdog.indexOf("settings.setBatteryDropNoticeShown()")
        val shown = watchdog.indexOf("BatteryDropNotice.show(context, finishSetup)")
        val clear = watchdog.indexOf("settings.clearBatteryDropNoticeShown()")
        val cancelled = watchdog.indexOf("BatteryDropNotice.cancel(context)")
        assertTrue("the shown flag is written before the notice is posted", persist in 0 until shown)
        assertTrue("a withdrawal clears the flag and cancels the notice", clear in 0 until cancelled)
    }

    @Test
    fun theParentIsToldInTheSameStepAsTheChildPhone() {
        // #1707: one gate (the shown flag) for both, so there is one parent alert per episode.
        val watchdog = readSource("src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        val persist = watchdog.indexOf("settings.setBatteryDropNoticeShown()")
        val shown = watchdog.indexOf("BatteryDropNotice.show(context, finishSetup)")
        val parent = watchdog.indexOf("TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST")
        assertTrue("the parent alert follows the persisted flag and the child notice", persist in 0 until shown && shown < parent)
        assertEquals(
            "the alert is queued in one place only",
            1,
            Regex("TYPE_BATTERY_EXEMPTION_LOST").findAll(watchdog).count(),
        )
        assertTrue(
            "the setup latch is read through the upgrade seed, as the alert worker does",
            watchdog.indexOf("seedUpgradeLatchIfNeeded") in 0 until watchdog.indexOf("isCompletedForDevice"),
        )
        assertTrue(
            "the attestation is the validated PowerKeeper confirmation, read as unknown when it throws",
            watchdog.contains("runCatching { MiuiAutostartPolicy.isBatterySaverConfirmed(context) }.getOrNull()"),
        )
    }

    @Test
    fun theParentAlertIsAWarningWithItsOwnEpisodeKey() {
        val type = com.familyshield.agent.security.TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST
        assertEquals("battery_exemption_lost", type)
        assertEquals("warning", com.familyshield.agent.security.TamperAlertWorker.severityFor(type))
        assertEquals(mapOf("type" to type), com.familyshield.agent.security.TamperAlertWorker.metadataFor(type, "", ""))
        val first = com.familyshield.agent.security.TamperAlertWorker.dedupeKeyFor(type, "dev-1", null, "", "", 1_000L, 0L)
        val retry = com.familyshield.agent.security.TamperAlertWorker.dedupeKeyFor(type, "dev-1", null, "", "", 1_000L, 0L)
        val later = com.familyshield.agent.security.TamperAlertWorker.dedupeKeyFor(type, "dev-1", null, "", "", 2_000L, 0L)
        assertEquals("dev-1|battery_exemption_lost|1000", first)
        assertEquals("a retry of the same episode is the same row", first, retry)
        assertFalse("a later episode is a new row", first == later)
        assertEquals(
            "tamper_alert_battery_exemption_lost_1000",
            com.familyshield.agent.security.TamperAlertWorker.uniqueWorkName(
                type,
                com.familyshield.agent.security.TamperAlertWorker.workNameInstant(type, 1_000L, 0L),
            ),
        )
        assertFalse(
            "the fallback sentence is not empty",
            com.familyshield.agent.security.TamperAlertWorker.bodyFor(type, "", null).isBlank(),
        )
    }

    @Test
    fun aNewPairingStartsWithNoNoticeShown() {
        val settings = readSource("src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val removals = Regex("it\\.remove\\(KEY_BATTERY_DROP_NOTICE_SHOWN\\)").findAll(settings).count()
        assertEquals("cleared on both pairing edits", 2, removals)
    }

    @Test
    fun healthSampleRunsTheSameWatchdogForPairedPhonesOnly() {
        val worker = readSource("src/main/java/com/familyshield/agent/telemetry/TelemetryWorker.kt")
        val paired = worker.indexOf("if (settings.isSignAndUploadAllowed())")
        val check = worker.indexOf("BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE")
        assertTrue("the health sample checks the exemption only when paired", paired in 0 until check)
        assertEquals("health_sample", BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE)
    }

    @Test
    fun noticeTextComesFromTranslationFilesInAllSevenLanguages() {
        val notice = readSource("src/main/java/com/familyshield/agent/setup/BatteryDropNotice.kt")
        assertTrue(notice.contains("R.string.battery_drop_notice_title"))
        assertTrue(notice.contains("R.string.battery_drop_notice_body"))
        assertTrue("the tap must not be mutable", notice.contains("PendingIntent.FLAG_IMMUTABLE"))
        assertFalse("the notice carries no route into setup", notice.contains("putExtra"))
        val dirs = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        for (dir in dirs) {
            val xml = readSource("src/main/res/$dir/strings.xml")
            for (key in listOf("battery_drop_notice_title", "battery_drop_notice_body")) {
                assertTrue("$dir/strings.xml missing $key", xml.contains("name=\"$key\""))
            }
        }
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
