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
        /** `null`: the read throws. The rows from before #1636's new rule leave this at "not allowed". */
        var autostart: Boolean? = false
        var isPaired: Boolean? = true
        var setup: Boolean? = true
        var observed: Boolean? = false
        var logged: Boolean? = false
        var stored: BatteryEpisode? = BatteryEpisode()
        var readsThrow = false
        var broken: String? = null
        var breakByThrowing = false
        var writesFail = false
        var killedBeforeAlert = false
        var serverAccepts = true
        var postedByOlderBuild: Long? = null
        var updatedAt: Long? = null
        var updateTimeUnreadable = false
        val logs = mutableListOf<String>()

        val steps = mutableListOf<String>()
        val attempts = mutableListOf<Long>()
        /** The server keeps one row per key, as `raiseAlertOnce` does. */
        val parentAlerts = linkedSetOf<Long>()
        val notices get() = steps.count { it == "notice" }

        private fun <T> read(value: T): T = if (readsThrow) error("unreadable") else value

        /** One named input is unreadable, either as `null` or as an exception. */
        private fun <T> read(name: String, value: T?): T? =
            if (broken != name) value else if (breakByThrowing) error("$name unreadable") else null

        /** Everything the phone remembers or did, to compare before and after. */
        fun state() = listOf(observed, logged, stored, steps.toList(), attempts.toList(), parentAlerts.toList())
        private fun save(episode: BatteryEpisode) {
            if (writesFail) error("disk full")
            steps += "save"
            stored = episode
        }

        override fun exemptNow() = read("exempt", read(exempt))
        override fun powerKeeperAttested() = read("attested", attested)
        override fun autostartAllowed() = autostart ?: error("autostart unreadable")
        override suspend fun paired() = read("paired", isPaired)
        override suspend fun setupComplete() = read("setup", setup)
        override suspend fun observedExemptBefore() = read("observed", observed)
        override suspend fun dropLogged() = read("logged", logged)
        override suspend fun recordHeld() { observed = true; logged = false }
        override suspend fun markDropLogged() { logged = true }
        override suspend fun episode() = read("episode", stored)
        override suspend fun beginEpisode(startedAtMs: Long) = save(BatteryEpisode(true, startedAtMs, false))
        override suspend fun adoptEpisode(startedAtMs: Long, alertDelivered: Boolean) =
            save(BatteryEpisode(true, startedAtMs, alertDelivered))
        override suspend fun clearEpisode() { stored = BatteryEpisode() }
        var postedLookups = 0
        override suspend fun postedAlertInstant(): Long? {
            postedLookups++
            if (broken == "posted") error("posted keys unreadable")
            return postedByOlderBuild
        }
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
        override fun lastUpdateAtMs() = if (updateTimeUnreadable) error("no package info") else updatedAt
        override fun log(line: String) { logs += line }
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
    fun aConfirmedFamilyIsNotWarnedWhenAndroidsListFollowsTheWebFilter() {
        // Redmi log: on the list about a second after the filter disconnects, off it a second after it connects.
        phone.attested = true
        phone.autostart = true
        repeat(5) {
            phone.exempt = true
            sample()
            phone.exempt = false
            repeat(3) { sample() }
        }
        assertEquals(true, phone.observed)
        assertEquals(0, phone.notices)
        assertEquals(emptyList<Long>(), phone.attempts)
    }

    @Test
    fun aWarningAnEarlierBuildGaveAConfirmedFamilyIsWithdrawnAndNothingMoreIsSent() {
        for (delivered in listOf(false, true)) for (observedBefore in listOf(false, true)) {
            val upgraded = FakePhone().apply {
                attested = true
                autostart = true
                observed = observedBefore
                logged = true
                stored = BatteryEpisode(true, 900L, delivered)
            }
            repeat(3) {
                runBlocking { BatteryEpisodeRunner(upgraded) { 5_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
            }
            assertEquals(listOf("cancel"), upgraded.steps)
            assertEquals(BatteryEpisode(), upgraded.stored)
        }
    }

    @Test
    fun aConfirmedFamilyWithAutostartDeniedOrUnreadableIsToldAsBefore() {
        for (autostart in listOf(false, null)) {
            val denied = FakePhone().apply {
                attested = true
                this.autostart = autostart
                exempt = true
            }
            var clock = 1_000L
            fun read() = runBlocking {
                clock += 1_000L
                BatteryEpisodeRunner(denied) { clock }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE)
            }
            read()
            denied.exempt = false
            assertEquals(BatteryExemptionVerdict.DROPPED, read())
            repeat(3) { read() }
            assertEquals("autostart=$autostart", 1, denied.notices)
            assertEquals("autostart=$autostart", 1, denied.parentAlerts.size)
        }
    }

    @Test
    fun aConfirmedFamilyIsOwedNoAlertOnlyWhileAutostartIsAllowed() {
        for (autostart in listOf(true, false)) {
            assertEquals(
                !autostart,
                BatteryExemptionWatch.parentAlertOutstanding(
                    observedExemptBefore = true,
                    androidExemptNow = false,
                    episode = BatteryEpisode(true, 900L, false),
                    paired = true,
                    setupComplete = true,
                    powerKeeperAttested = true,
                    autostartAllowed = autostart,
                ),
            )
        }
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

    /** Every input, unreadable in both ways, from [start]. [check] sees the phone after the next good sample. */
    private fun afterOneBrokenSample(start: FakePhone.() -> Unit, check: (String, FakePhone) -> Unit) {
        for (name in listOf("exempt", "attested", "paired", "setup", "observed", "logged", "episode")) {
            for (throws in listOf(false, true)) {
                val label = "$name throws=$throws"
                val fake = FakePhone().apply { start(); broken = name; breakByThrowing = throws }
                val before = fake.state()
                val verdict = runBlocking { BatteryEpisodeRunner(fake) { 5_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
                assertEquals(label, BatteryExemptionVerdict.UNKNOWN, verdict)
                assertEquals("$label changed something", before, fake.state())
                fake.broken = null
                runBlocking { BatteryEpisodeRunner(fake) { 6_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
                check(label, fake)
            }
        }
    }

    @Test
    fun aPairingThatCannotBeReadIsUnknownAndNotUnpaired() {
        val readable = PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true)
        val saving = readable.copy(transitionPendingFlag = "token", saveLockHeld = true)
        assertEquals(null, PairingClassifier.classify(readable.copy(initialized = false)).pairedOrUnknown())
        assertEquals(null, PairingClassifier.classify(readable.copy(settingsReadable = false)).pairedOrUnknown())
        assertEquals(null, PairingClassifier.classify(saving).pairedOrUnknown())
        assertEquals("a readable phone without a pairing", false, PairingClassifier.classify(readable).pairedOrUnknown())
    }

    @Test
    fun aFirstLossWithOneUnreadableInputWaitsForTheNextGoodSample() {
        afterOneBrokenSample({}) { label, fake ->
            assertEquals(label, listOf("save", "notice", "alert"), fake.steps)
            assertEquals(label, listOf(6_000L), fake.attempts)
        }
    }

    @Test
    fun aPendingAlertKeepsItsKeyThroughAnUnreadableInput() {
        afterOneBrokenSample({ stored = BatteryEpisode(true, 900L, false); logged = true }) { label, fake ->
            assertEquals(label, listOf("alert"), fake.steps)
            assertEquals(label, listOf(900L), fake.attempts)
        }
    }

    @Test
    fun aRecoveryWithOneUnreadableInputIsTakenAtTheNextGoodSample() {
        afterOneBrokenSample({ exempt = true; stored = BatteryEpisode(true, 900L, false); logged = true }) { label, fake ->
            assertEquals(label, listOf("cancel"), fake.steps)
            assertEquals(label, BatteryEpisode(), fake.stored)
            assertEquals(label, true, fake.observed)
        }
    }

    @Test
    fun aFailedLookupOfAnOlderBuildsAlertIsNotReadAsNoneSent() {
        for (seenExempt in listOf(true, false)) for (alreadyLogged in listOf(true, false)) for (posted in listOf(500L, null)) {
            val label = "seenExempt=$seenExempt alreadyLogged=$alreadyLogged posted=$posted"
            val fake = FakePhone().apply {
                observed = seenExempt
                logged = alreadyLogged
                stored = BatteryEpisode(noticeShown = true)
                postedByOlderBuild = posted
                broken = "posted"
            }
            val before = fake.state()
            val verdict = runBlocking { BatteryEpisodeRunner(fake) { 5_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
            assertEquals(label, BatteryExemptionVerdict.UNKNOWN, verdict)
            assertEquals("$label changed something", before, fake.state())
            fake.broken = null
            runBlocking { BatteryEpisodeRunner(fake) { 6_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
            assertEquals(label, if (posted == null) listOf(6_000L) else emptyList(), fake.attempts)
            assertEquals(label, BatteryEpisode(true, posted ?: 6_000L, true), fake.stored)
        }
    }

    @Test
    fun theOlderBuildsAlertIsLookedUpOnlyWhenAnAlertWithoutAnInstantIsOwed() {
        fun lookups(start: FakePhone.() -> Unit): Int {
            val fake = FakePhone().apply(start)
            runBlocking { BatteryEpisodeRunner(fake) { 5_000L }.run(BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE) }
            return fake.postedLookups
        }
        assertEquals(1, lookups { stored = BatteryEpisode(noticeShown = true) })
        assertEquals("a first loss", 0, lookups {})
        assertEquals("an instant is known", 0, lookups { stored = BatteryEpisode(true, 900L, false) })
        assertEquals("a recovery", 0, lookups { exempt = true; stored = BatteryEpisode(noticeShown = true) })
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

    private val minute = 60_000L

    /** MIUI's update: exempt for the first reads, gone seconds later. */
    private fun updateWithFlicker() {
        phone.updatedAt = now
        phone.exempt = true
        sample(BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED)
        sample()
        phone.exempt = false
        sample()
    }

    @Test
    fun theFlickerDuringAnUpdateDoesNotWarnAnAttestedFamily() {
        phone.attested = true
        repeat(3) { updateWithFlicker(); now += 60 * minute; sample() }
        assertEquals(emptyList<String>(), phone.steps)
        assertEquals("never recorded as seen exempt", false, phone.observed)
    }

    @Test
    fun theFlickerDuringAnUpdateDoesNotRepeatAWarningAlreadyGiven() {
        sample()
        assertEquals(listOf("save", "notice", "alert"), phone.steps)
        updateWithFlicker()
        assertEquals("not withdrawn and not repeated", listOf("save", "notice", "alert"), phone.steps)
    }

    @Test
    fun aRealLossAnHourAfterAnUpdateStillWarnsOnce() {
        phone.attested = true
        phone.exempt = true
        phone.updatedAt = now
        sample(BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED)
        now += 20 * minute
        assertEquals(BatteryExemptionVerdict.HELD, sample())
        now += 40 * minute
        phone.exempt = false
        repeat(3) { sample() }
        assertEquals(1, phone.notices)
        assertEquals(1, phone.parentAlerts.size)
    }

    @Test
    fun aLossByTheUpdateItselfIsToldAtOnce() {
        phone.exempt = true
        sample()
        phone.updatedAt = now
        phone.exempt = false
        assertEquals(BatteryExemptionVerdict.DROPPED, sample(BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED))
        assertEquals(1, phone.notices)
    }

    @Test
    fun onlyARegularSampleFifteenMinutesAfterAnUpdateCountsAsHeld() {
        val wait = BatteryExemptionWatch.SETTLE_AFTER_UPDATE_MS
        assertFalse(BatteryExemptionWatch.heldReadCounts(true, lastUpdateAtMs = 1_000L, nowMs = 1_000L + wait - 1))
        assertTrue(BatteryExemptionWatch.heldReadCounts(true, lastUpdateAtMs = 1_000L, nowMs = 1_000L + wait))
        assertFalse("boot and update events", BatteryExemptionWatch.heldReadCounts(false, 1_000L, 1_000L + 10 * wait))
        assertTrue("never updated", BatteryExemptionWatch.heldReadCounts(true, null, 5L))
        assertTrue("clock set back", BatteryExemptionWatch.heldReadCounts(true, 10_000L, 5_000L))
    }

    @Test
    fun anUnbelievedReadIsNamedInTheLogAndAnUnreadableUpdateTimeIsNotBelieved() {
        phone.exempt = true
        phone.updateTimeUnreadable = true
        assertEquals(BatteryExemptionVerdict.UNKNOWN, sample())
        assertEquals(
            listOf("battery_exemption verdict=unknown reason=health_sample exempt_read=unsettled"),
            phone.logs,
        )
        assertEquals(false, phone.observed)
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
