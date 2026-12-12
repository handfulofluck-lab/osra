package com.familyshield.agent.data

import com.familyshield.agent.security.TamperAlertWorker
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1658: with OSRA's own VPN up, Android can bind OSRA's uid to that VPN network after Wi-Fi or mobile data
 * reconnects, even though the VPN excludes OSRA's uid. JobScheduler then never satisfies CONNECTIVITY for OSRA, and
 * every network-constrained WorkManager job stalled for hours while the phone was online (Redmi, 4 Dec and 10 Dec).
 * The SOS worker was fixed in #1521. This test keeps the constraint off every child worker.
 *
 * Read as text, like `SosRetryWiringTest`: WorkManager's scheduler cannot run in a JVM test. Out of reach here:
 * that jobs really run after a reconnect, which is the #1658 device row.
 *
 * Mutants: put `setRequiredNetworkType(` back on any request (row 1 red); turn any network-dependent periodic job
 * back to `ExistingPeriodicWorkPolicy.KEEP` (row 2 red); drop an old work name from the cancel list or reuse it
 * (row 3 red); drop scheduleAll or PendingPingWorker.schedule from the package-replace path (row 4 red); count
 * network failures toward the tamper retry cap (row 5 red).
 */
class NoNetworkConstraintWiringTest {

    private val roots = listOf("app/src/main/java", "app/src/full/java", "app/src/play/java")

    private fun sources(): Map<String, String> = roots.mapNotNull { findDir(it) }
        .flatMap { dir -> dir.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList() }
        .associate { it.invariantSeparatorsPath to it.readText() }

    @Test
    fun `no child work request carries a network constraint`() {
        val all = sources()
        assertTrue("found the child sources", all.size > 50)
        val offenders = all.filterValues { it.contains("setRequiredNetworkType(") || it.contains("setRequiredNetworkRequest(") }
        assertTrue(
            "a network constraint can stall all OSRA jobs for hours with OSRA's VPN up (#1658): ${offenders.keys}",
            offenders.isEmpty(),
        )
    }

    @Test
    fun `network-dependent periodic work uses UPDATE so an updated phone drops the old constraint`() {
        val all = sources()
        val keepSites = all.mapValues { (_, text) -> Regex("ExistingPeriodicWorkPolicy\\.KEEP").findAll(text).count() }
            .filterValues { it > 0 }
        // MidnightReset is the only periodic job that never had a network constraint, so KEEP is safe for it.
        assertEquals(
            "only MidnightResetWorker may keep KEEP: $keepSites",
            1,
            keepSites.values.sum(),
        )
        val scheduler = all.entries.single { it.key.endsWith("data/WorkScheduler.kt") }.value
        val keepAt = scheduler.indexOf("ExistingPeriodicWorkPolicy.KEEP")
        assertTrue(
            "the KEEP site is MidnightResetWorker's",
            scheduler.indexOf("PeriodicWorkRequestBuilder<MidnightResetWorker>", keepAt) in keepAt..(keepAt + 200),
        )
        listOf("social/ScanFlushWorker.kt", "services/PendingPingWorker.kt", "update/ChildUpdateSchedule.kt").forEach { name ->
            val text = all.entries.single { it.key.endsWith("full/java/com/familyshield/agent/$name") || it.key.endsWith("main/java/com/familyshield/agent/$name") }.value
            assertTrue("$name uses UPDATE", text.contains("ExistingPeriodicWorkPolicy.UPDATE"))
        }
    }

    @Test
    fun `old constrained one-time work is cancelled and never reused`() {
        assertEquals(
            listOf("rules_sync_now", "command_poll_wake", "scan_flush_retry"),
            WorkScheduler.LEGACY_CONSTRAINED_WORK,
        )
        assertFalse(WorkScheduler.RULES_SYNC_NOW in WorkScheduler.LEGACY_CONSTRAINED_WORK)
        assertFalse(com.familyshield.agent.commands.CommandPollWorker.WAKE_WORK_NAME in WorkScheduler.LEGACY_CONSTRAINED_WORK)
        val all = sources()
        val scheduler = all.entries.single { it.key.endsWith("data/WorkScheduler.kt") }.value
        val body = scheduler.substringAfter("fun scheduleAll(").substringBefore("enqueueUniquePeriodicWork")
        assertTrue("scheduleAll cancels the old names first", body.contains("LEGACY_CONSTRAINED_WORK.forEach { wm.cancelUniqueWork(it) }"))
        val flush = all.entries.single { it.key.endsWith("social/ScanFlushWorker.kt") }.value
        assertFalse("the flush retry no longer uses the old name", flush.contains("= \"scan_flush_retry\""))
        all.entries.singleOrNull { it.key.endsWith("full/java/com/familyshield/agent/update/ChildUpdateSchedule.kt") }?.value?.let { update ->
            assertTrue("the update check cancels its old name", update.contains("cancelUniqueWork(LEGACY_IMMEDIATE_UPDATE)"))
            assertFalse("and does not reuse it", Regex("\\bIMMEDIATE_UPDATE = \"full_update_now\"").containsMatchIn(update))
        }
    }

    @Test
    fun `a genuine in-place update re-registers all background work`() {
        val receiver = sources().entries.single { it.key.endsWith("receivers/PackageReplacedReceiver.kt") }.value
        val body = receiver.substringAfter("if (!BroadcastGate.genuineSelfReplace(").substringBefore("api.postInternalAlert(")
        assertTrue("scheduleAll after the genuine-replace gate", body.contains("WorkScheduler.scheduleAll(context)"))
        assertTrue("pending-ping flush too", body.contains("PendingPingWorker.schedule(context)"))
        assertTrue("updater kept", body.contains("ChildUpdateSchedule.schedule(context)"))
        assertTrue("immediate rules fetch kept", body.contains("WorkScheduler.syncNowAtStartup(context)"))
    }

    @Test
    fun `a tamper alert that fails for lack of network never gives up`() {
        assertTrue(TamperAlertWorker.shouldRetry(TamperAlertWorker.TYPE_ADMIN_REMOVED, runAttemptCount = 50, networkError = true))
        assertFalse(
            "a server rejection still stops after the cap",
            TamperAlertWorker.shouldRetry(TamperAlertWorker.TYPE_ADMIN_REMOVED, runAttemptCount = TamperAlertWorker.MAX_ATTEMPTS_PER_ALERT),
        )
    }

    private fun findDir(relative: String): File? {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isDirectory) return candidate
            dir = dir.parentFile
        }
        return null
    }
}
