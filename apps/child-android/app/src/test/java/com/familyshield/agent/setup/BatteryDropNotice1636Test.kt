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

    @Test
    fun onlyAFreshDropShowsTheNotice() {
        for (verdict in BatteryExemptionVerdict.values()) {
            assertEquals(
                "showsNotice($verdict)",
                verdict == BatteryExemptionVerdict.DROPPED,
                BatteryExemptionWatch.showsNotice(verdict),
            )
        }
    }

    @Test
    fun aMiuiFamilyThatNeverHadTheAndroidExemptionIsNeverNagged() {
        // Case A (Codex, #1636): PowerKeeper-attested battery step, Android has always said false.
        val verdict = BatteryExemptionWatch.evaluate(
            observedExemptBefore = false,
            androidExemptNow = false,
            alreadyLogged = false,
        )
        assertFalse(BatteryExemptionWatch.showsNotice(verdict))
    }

    @Test
    fun oneEpisodeShowsOneNoticeAcrossBootUpdateAndHealthSample() {
        // First event of the episode reports the drop; the watchdog then persists `battery_drop_logged`.
        val first = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false)
        assertTrue(BatteryExemptionWatch.showsNotice(first))
        assertTrue(BatteryExemptionWatch.marksDropLogged(first))
        // Every later event of the same episode, whichever of the three sources fires it, stays quiet.
        val later = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true)
        assertFalse(BatteryExemptionWatch.showsNotice(later))
    }

    @Test
    fun aPositiveReadWithdrawsTheNoticeAndRearmsTheNextDrop() {
        val held = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = true, alreadyLogged = true)
        assertTrue(BatteryExemptionWatch.clearsNotice(held))
        assertFalse(BatteryExemptionWatch.showsNotice(held))
        assertTrue(BatteryExemptionWatch.authorizesWrites(held))
        // After the watchdog clears the logged flag on HELD, a new drop is a new notice.
        val next = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false)
        assertTrue(BatteryExemptionWatch.showsNotice(next))
    }

    @Test
    fun anUnreadableStateNeitherShowsNorWithdraws() {
        val unknown = BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = null, alreadyLogged = false)
        assertFalse(BatteryExemptionWatch.showsNotice(unknown))
        assertFalse(BatteryExemptionWatch.clearsNotice(unknown))
    }

    @Test
    fun watchdogShowsAndWithdrawsTheNoticeFromTheVerdict() {
        val watchdog = readSource("src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        val show = watchdog.indexOf("if (BatteryExemptionWatch.showsNotice(verdict))")
        val shown = watchdog.indexOf("BatteryDropNotice.show(context)")
        val clear = watchdog.indexOf("BatteryExemptionWatch.clearsNotice(verdict)")
        val cancelled = watchdog.indexOf("BatteryDropNotice.cancel(context)")
        assertTrue("the notice follows showsNotice", show in 0 until shown)
        assertTrue("the withdrawal follows clearsNotice", clear in 0 until cancelled)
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
