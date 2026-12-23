package com.familyshield.agent.setup

import com.familyshield.agent.security.TamperAlertDedupe
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1636: the whole battery flow on a fake phone and a fake server, sample after sample.
 *
 * What it proves is that one confirmed episode ends as exactly one child notice and one parent alert that the
 * server accepted, including when the first attempt is lost. That Android itself delivers the broadcasts and the
 * notification is the Redmi row.
 */
class BatteryParentAlertDelivery1636Test {

    private class FakePhone : BatteryEpisodeIo {
        var exempt: Boolean? = false
        var attested: Boolean? = false
        var isPaired: Boolean? = true
        var setup: Boolean? = true
        var observed: Boolean? = false
        var logged: Boolean? = false
        var stored: BatteryEpisode? = BatteryEpisode()
        var readsThrow = false
        var writesFail = false
        var killedBeforeAlert = false
        var serverAccepts = true
        var postedByOlderBuild: Long? = null

        val steps = mutableListOf<String>()
        val attempts = mutableListOf<Long>()
        /** The server keeps one row per key, as `raiseAlertOnce` does. */
        val parentAlerts = linkedSetOf<Long>()
        val notices get() = steps.count { it == "notice" }

        private fun <T> read(value: T): T = if (readsThrow) error("unreadable") else value
        private fun save(episode: BatteryEpisode) {
            if (writesFail) error("disk full")
            steps += "save"
            stored = episode
        }

        override fun exemptNow() = read(exempt)
        override fun powerKeeperAttested() = attested
        override suspend fun paired() = isPaired
        override suspend fun setupComplete() = setup
        override suspend fun observedExemptBefore() = observed
        override suspend fun dropLogged() = logged
        override suspend fun recordHeld() { observed = true; logged = false }
        override suspend fun markDropLogged() { logged = true }
        override suspend fun episode() = stored
        override suspend fun beginEpisode(startedAtMs: Long) = save(BatteryEpisode(true, startedAtMs, false))
        override suspend fun adoptEpisode(startedAtMs: Long, alertDelivered: Boolean) =
            save(BatteryEpisode(true, startedAtMs, alertDelivered))
        override suspend fun clearEpisode() { stored = BatteryEpisode() }
        override suspend fun postedAlertInstant() = postedByOlderBuild
        override fun showNotice() { steps += "notice" }
        override fun cancelNotice() { steps += "cancel" }
        override fun sendParentAlert(startedAtMs: Long) {
            if (killedBeforeAlert) error("process killed")
            steps += "alert"
            attempts += startedAtMs
            if (serverAccepts) {
                parentAlerts += startedAtMs
                stored = stored?.copy(alertDelivered = true)
            }
        }
        override fun log(line: String) = Unit
    }

    private val phone = FakePhone()
    private var now = 1_000L

    private fun sample(reason: String = BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE): BatteryExemptionVerdict {
        now += 1_000L
        return runBlocking { BatteryEpisodeRunner(phone) { now }.run(reason) }
    }

    @Test
    fun anUpgradeWithNoBaselineTellsTheChildAndTheParentOnce() {
        assertEquals(BatteryExemptionVerdict.MISSING, sample(BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED))
        sample(BatteryExemptionWatchdog.REASON_BOOT)
        repeat(3) { sample() }
        assertEquals("saved first, then the notice, then the alert, and nothing after", listOf("save", "notice", "alert"), phone.steps)
        assertEquals(setOf(2_000L), phone.parentAlerts)
    }

    @Test
    fun anAttestedFamilyThatAndroidNeverExemptedStaysQuiet() {
        phone.attested = true
        assertEquals(BatteryExemptionVerdict.ATTESTED, sample())
        repeat(3) { sample() }
        assertEquals(emptyList<String>(), phone.steps)
    }

    @Test
    fun anAttestedFamilyThatLosesARealExemptionIsTold() {
        phone.attested = true
        phone.exempt = true
        sample()
        phone.exempt = false
        assertEquals(BatteryExemptionVerdict.DROPPED, sample())
        assertEquals(1, phone.notices)
        assertEquals(1, phone.parentAlerts.size)
    }

    @Test
    fun anAlertLostToAKillAfterTheSaveIsSentByTheNextSample() {
        phone.killedBeforeAlert = true
        sample()
        assertEquals(1, phone.notices)
        assertEquals(emptySet<Long>(), phone.parentAlerts)
        phone.killedBeforeAlert = false
        repeat(3) { sample() }
        assertEquals("under the key of the episode, not of the retry", listOf(2_000L), phone.attempts)
        assertEquals("the child is not told again", 1, phone.notices)
    }

    @Test
    fun anAlertTheServerRefusesIsRetriedUnderTheSameKeyUntilItIsAccepted() {
        phone.serverAccepts = false
        repeat(4) { sample() }
        assertEquals(listOf(2_000L, 2_000L, 2_000L, 2_000L), phone.attempts)
        phone.serverAccepts = true
        repeat(3) { sample() }
        assertEquals(5, phone.attempts.size)
        assertEquals(setOf(2_000L), phone.parentAlerts)
        assertEquals(1, phone.notices)
    }

    @Test
    fun aPhoneThatShowedTheNoticeOnABuildWithNoParentAlertSendsItOnce() {
        // #1673: the notice was shown and saved, and there was no parent alert type yet.
        phone.logged = true
        phone.stored = BatteryEpisode(noticeShown = true)
        repeat(3) { sample() }
        assertEquals(0, phone.notices)
        assertEquals(listOf(2_000L), phone.attempts)
    }

    @Test
    fun aPhoneThatAlreadyPostedTheAlertOnAnOlderBuildDoesNotSendItAgain() {
        // #1723: the alert went out, but its instant was not saved with the episode.
        phone.logged = true
        phone.stored = BatteryEpisode(noticeShown = true)
        phone.postedByOlderBuild = 500L
        repeat(3) { sample() }
        assertEquals(emptyList<Long>(), phone.attempts)
        assertEquals(BatteryEpisode(true, 500L, true), phone.stored)
    }

    @Test
    fun recoveryThenASecondLossIsASecondNoticeAndASecondAlert() {
        sample()
        phone.exempt = true
        sample()
        assertEquals("cancel", phone.steps.last())
        phone.exempt = false
        repeat(2) { sample() }
        assertEquals(2, phone.notices)
        assertEquals(setOf(2_000L, 4_000L), phone.parentAlerts)
    }

    @Test
    fun recoveryStopsTheRetriesOfAnAlertStillOwed() {
        phone.serverAccepts = false
        sample()
        phone.exempt = true
        repeat(3) { sample() }
        assertEquals(1, phone.attempts.size)
    }

    @Test
    fun unreadableInputsSayNothingAndChangeNothing() {
        val owed = BatteryEpisode(noticeShown = true, startedAtMs = 900L)
        val broken = listOf<FakePhone.() -> Unit>(
            { exempt = null }, { attested = null }, { isPaired = null }, { setup = null },
            { observed = null }, { stored = null }, { readsThrow = true },
        )
        for (start in listOf(BatteryEpisode(), owed)) {
            broken.forEachIndexed { index, breakIt ->
                val fake = FakePhone().apply { stored = start; breakIt() }
                val before = fake.stored
                runBlocking { BatteryEpisodeRunner(fake) { now }.run("test") }
                assertEquals("input $index from $start", emptyList<String>(), fake.steps)
                assertEquals("input $index from $start", before, fake.stored)
            }
        }
    }

    @Test
    fun anUnpairedOrUnfinishedPhoneOwesNoAlert() {
        phone.stored = BatteryEpisode(noticeShown = true, startedAtMs = 900L)
        phone.isPaired = false
        sample()
        phone.isPaired = true
        phone.setup = false
        sample()
        assertEquals(emptyList<String>(), phone.steps)
    }

    @Test
    fun aParentWhoCompletesTheXiaomiStepStopsTheRetries() {
        phone.serverAccepts = false
        sample()
        phone.attested = true
        repeat(2) { sample() }
        assertEquals(1, phone.attempts.size)
    }

    @Test
    fun aFailedSaveShowsAndSendsNothingSoItCannotRepeat() {
        phone.writesFail = true
        repeat(2) { sample() }
        assertEquals(emptyList<String>(), phone.steps)
        phone.writesFail = false
        sample()
        assertEquals(listOf("save", "notice", "alert"), phone.steps)
    }

    @Test
    fun thePostedInstantIsReadOnlyFromThisDevicesBatteryKeys() {
        val keys = setOf(
            TamperAlertDedupe.batteryExemptionLostKey("dev-1", 700L),
            TamperAlertDedupe.batteryExemptionLostKey("dev-1", 900L),
            TamperAlertDedupe.batteryExemptionLostKey("dev-10", 5_000L),
            TamperAlertDedupe.vpnRevokedKey("dev-1", 9_000L),
        )
        assertEquals(900L, TamperAlertDedupe.batteryExemptionLostInstant(keys, "dev-1"))
        assertNull(TamperAlertDedupe.batteryExemptionLostInstant(keys, "dev-2"))
        assertNull(TamperAlertDedupe.batteryExemptionLostInstant(emptySet(), "dev-1"))
    }

    @Test
    fun theDeliveredMarkIsWrittenOnlyAfterThePostOnBothSendPaths() {
        val worker = read("src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
        val mark = "settings.markBatteryAlertDelivered("
        val direct = worker.substringAfter("fun enqueueAndPostImmediately(")
        val queued = worker.substringAfter("private suspend fun doWorkInternal()").substringBefore("companion object")
        for (path in listOf(queued, direct)) {
            assertEquals(1, path.split(mark).size - 1)
            assertTrue(path.indexOf("postInternalAlert(") in 0 until path.indexOf(mark))
        }
        val watchdog = read("src/main/java/com/familyshield/agent/setup/BatteryExemptionWatchdog.kt")
        assertTrue("an unexempted phone may hold background work back", watchdog.contains("TamperAlertWorker.enqueueAndPostImmediately("))
        assertFalse(watchdog.contains("TamperAlertWorker.enqueue("))
        assertTrue("a repeat never cancels a retry in flight", watchdog.contains("ExistingWorkPolicy.KEEP"))
    }

    private fun read(path: String): String =
        listOf(java.io.File(path), java.io.File("app/$path"), java.io.File("apps/child-android/app/$path"))
            .first { it.exists() }.readText()
}
