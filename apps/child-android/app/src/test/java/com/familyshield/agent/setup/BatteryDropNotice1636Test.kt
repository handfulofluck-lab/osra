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

    private fun action(observed: Boolean?, exemptNow: Boolean?, shown: Boolean?, paired: Boolean? = true) =
        BatteryExemptionWatch.noticeAction(
            observedExemptBefore = observed,
            androidExemptNow = exemptNow,
            noticeShown = shown,
            paired = paired,
        )

    @Test
    fun aDropAfterARecordedExemptionShowsTheNotice() {
        assertEquals(BatteryNoticeAction.SHOW, action(observed = true, exemptNow = false, shown = false))
    }

    @Test
    fun aMiuiFamilyThatNeverHadTheAndroidExemptionIsNeverNagged() {
        // Case A (Codex, #1636): PowerKeeper-attested battery step, Android has always said false.
        assertEquals(BatteryNoticeAction.NONE, action(observed = false, exemptNow = false, shown = false))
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
        val verdict = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true)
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
        assertEquals(BatteryNoticeAction.NONE, action(observed = null, exemptNow = false, shown = false))
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = false, shown = null))
        assertEquals(BatteryNoticeAction.NONE, action(observed = true, exemptNow = true, shown = true, paired = null))
    }

    @Test
    fun watchdogPersistsBeforeShowingAndClearsOnWithdraw() {
        val watchdog = readSource("src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        val persist = watchdog.indexOf("settings.setBatteryDropNoticeShown()")
        val shown = watchdog.indexOf("BatteryDropNotice.show(context)")
        val clear = watchdog.indexOf("settings.clearBatteryDropNoticeShown()")
        val cancelled = watchdog.indexOf("BatteryDropNotice.cancel(context)")
        assertTrue("the shown flag is written before the notice is posted", persist in 0 until shown)
        assertTrue("a withdrawal clears the flag and cancels the notice", clear in 0 until cancelled)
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
        val paired = worker.indexOf("if (settings.isPaired())")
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
