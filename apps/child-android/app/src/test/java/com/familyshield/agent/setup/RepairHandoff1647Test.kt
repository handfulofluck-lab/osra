package com.familyshield.agent.setup

import com.familyshield.agent.security.UninstallAlertNotifier
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1647 Part 2 + follow-up (osra-security#139 point 3):
 * Re-pair confirm dialog, unpaired_by_parent_pin alert before clearPairing, and
 * application-owned single-flight handoff surviving Activity destruction & process kill.
 */
class RepairHandoff1647Test {

    private class FakeStorage(
        initialPending: Boolean = false,
        var failNextSetPending: Boolean = false,
    ) : RepairHandoffStorage {
        private val pending = AtomicBoolean(initialPending)
        override fun isPending(): Boolean = pending.get()
        override fun setPending(pending: Boolean): Boolean {
            if (failNextSetPending) {
                failNextSetPending = false
                return false
            }
            this.pending.set(pending)
            return true
        }
    }

    @Test
    fun `unpaired alert carries critical tamper severity, localized keys, fingerprint, and dedupe key`() {
        val alert = UninstallAlertNotifier.buildUnpairedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            eventAtMs = 1_765_450_000_000L,
            deviceFingerprint = "f".repeat(64),
        )
        assertEquals("critical", alert.severity)
        assertEquals("tamper", alert.category)
        assertEquals("unpaired_by_parent_pin", alert.metadata["type"])
        assertEquals("alertTitleUnpairedByParentPin", alert.metadata["titleKey"])
        assertEquals("alertBodyUnpairedByParentPin", alert.metadata["bodyKey"])
        assertEquals("f".repeat(64), alert.metadata["deviceFingerprint"])
        assertEquals("dev-1|unpaired_by_parent_pin|1765450000000", alert.dedupeKey)
        assertNull(UninstallAlertNotifier.unpairedDedupeKey(null, 1_000L))
        assertNull(UninstallAlertNotifier.unpairedDedupeKey("dev-1", 0L))
    }

    @Test
    fun `handoff survives caller Activity scope cancellation, enforces single-flight, and clears pairing strictly after alert`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val activityScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = FakeStorage()
        val order = mutableListOf<String>()
        val alertStarted = CompletableDeferred<Unit>()
        val releaseAlert = CompletableDeferred<Unit>()
        val completed = CompletableDeferred<Unit>()

        val engine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            sendUnpairedAlert = {
                order.add("alert_start")
                alertStarted.complete(Unit)
                releaseAlert.await()
                order.add("alert_done")
            },
            clearPairing = {
                order.add("clear_pairing")
            },
        )

        val job = engine.startRepairHandoff(onComplete = { completed.complete(Unit) })
        assertNotNull("first start must return active job", job)
        alertStarted.await()
        assertTrue("pending flag must be persisted while alert is in flight", storage.isPending())
        assertTrue("engine must report inProgress during handoff", engine.isInProgress())

        // Single-flight: concurrent second tap is rejected while first handoff is running.
        assertNull("second concurrent tap must be rejected", engine.startRepairHandoff())

        // Simulate Activity destruction cancelling its own scope mid-POST: app-scoped handoff continues.
        activityScope.cancel()
        releaseAlert.complete(Unit)
        job!!.join()
        kotlinx.coroutines.withTimeout(5_000) { completed.await() }

        assertEquals(listOf("alert_start", "alert_done", "clear_pairing"), order)
        assertFalse("pending flag cleared after completion", storage.isPending())
        assertFalse("inProgress reset after completion", engine.isInProgress())
        appScope.cancel()
    }

    @Test
    fun `handoff still clears pairing when alert POST fails and recovers pending flag after simulated process kill`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = FakeStorage()
        val clearCount = AtomicInteger(0)

        val failingEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            sendUnpairedAlert = { throw IllegalStateException("network offline") },
            clearPairing = { clearCount.incrementAndGet() },
        )
        val job = failingEngine.startRepairHandoff()!!
        job.join()
        assertEquals(1, clearCount.get())
        assertFalse(storage.isPending())
        assertFalse(failingEngine.isInProgress())

        // Simulate OS killing the process after setPending(true) and before clearPairing() ran:
        val crashedStorage = FakeStorage(initialPending = true)
        val recoveredClears = AtomicInteger(0)
        val recoveryEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = crashedStorage,
            sendUnpairedAlert = { error("recovery must not resend alert") },
            clearPairing = { recoveredClears.incrementAndGet() },
        )
        assertTrue("recovery must run clearPairing when pending flag is set", recoveryEngine.recoverPendingIfNeeded())
        assertEquals(1, recoveredClears.get())
        assertFalse("pending flag cleared after recovery", crashedStorage.isPending())
        assertFalse("second recovery call is a no-op", recoveryEngine.recoverPendingIfNeeded())
        appScope.cancel()
    }

    @Test
    fun `aborts handoff when marker commit fails and retains marker when clearPairing throws until recovery succeeds`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

        // 1. Marker commit failure must abort before sending alert, clearing pairing, or calling onComplete.
        val failingCommitStorage = FakeStorage(failNextSetPending = true)
        val alertCalls = AtomicInteger(0)
        val clearCalls = AtomicInteger(0)
        val completed = AtomicInteger(0)
        val failed = AtomicInteger(0)
        val abortEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = failingCommitStorage,
            sendUnpairedAlert = { alertCalls.incrementAndGet() },
            clearPairing = { clearCalls.incrementAndGet() },
        )
        assertNull(
            "failed marker commit must not launch handoff",
            abortEngine.startRepairHandoff(
                onComplete = { completed.incrementAndGet() },
                onFailure = { failed.incrementAndGet() },
            ),
        )
        assertEquals(0, alertCalls.get())
        assertEquals(0, clearCalls.get())
        assertEquals(0, completed.get())
        assertEquals(1, failed.get())
        assertFalse(failingCommitStorage.isPending())
        assertFalse(abortEngine.isInProgress())

        // 2. Failed local clearPairing() must retain the durable marker and suppress onComplete;
        //    a subsequent recoverPendingIfNeeded() retries and finishes cleanup.
        val sharedStorage = FakeStorage()
        val shouldFailClear = AtomicBoolean(true)
        val cleanupAttempts = AtomicInteger(0)
        val startCompleted = AtomicInteger(0)
        val startFailed = AtomicInteger(0)
        val flakyEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = sharedStorage,
            sendUnpairedAlert = { alertCalls.incrementAndGet() },
            clearPairing = {
                cleanupAttempts.incrementAndGet()
                if (shouldFailClear.get()) throw java.io.IOException("datastore write failed")
            },
        )
        val job = flakyEngine.startRepairHandoff(
            onComplete = { startCompleted.incrementAndGet() },
            onFailure = { startFailed.incrementAndGet() },
        )!!
        job.join()

        assertEquals(1, alertCalls.get())
        assertEquals(1, cleanupAttempts.get())
        assertEquals("onComplete must not run when clearPairing throws", 0, startCompleted.get())
        assertEquals("onFailure must run when clearPairing throws", 1, startFailed.get())
        assertTrue("pending marker must remain persisted after failed clearPairing", sharedStorage.isPending())
        assertFalse("inProgress must reset after failed clearPairing", flakyEngine.isInProgress())

        // Recovery fails once more while storage is still broken -> marker stays persisted.
        assertFalse("recovery returns false when clearPairing throws", flakyEngine.recoverPendingIfNeeded())
        assertEquals(2, cleanupAttempts.get())
        assertTrue("pending marker stays set after failed recovery", sharedStorage.isPending())
        assertFalse(flakyEngine.isInProgress())

        // Next recovery succeeds -> clears marker and reports recovered.
        shouldFailClear.set(false)
        assertTrue("next recovery must succeed once clearPairing succeeds", flakyEngine.recoverPendingIfNeeded())
        assertEquals(3, cleanupAttempts.get())
        assertFalse("pending marker cleared only after successful recovery", sharedStorage.isPending())
        assertFalse("subsequent recovery is a no-op", flakyEngine.recoverPendingIfNeeded())
        appScope.cancel()
    }

    @Test
    fun `PairingActivity delegates Re-pair confirm to app-scoped RepairHandoffCoordinator and recovers on resume`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val repairBlock = activity.substringAfter("requirePin(TamperGuardActivity.REASON_REPAIR) {", "")
            .substringBefore("status_remove_protection", "")
        assertTrue("Re-pair must show confirm dialog", repairBlock.contains("R.string.repair_confirm_title"))
        assertTrue("Re-pair must explain protection stops", repairBlock.contains("R.string.repair_confirm_body"))
        assertTrue("Re-pair must disable button while in flight", repairBlock.contains("repairButton.isEnabled = false"))
        assertTrue("Re-pair must re-enable button on failure", repairBlock.contains("repairButton.isEnabled = true"))
        assertTrue("Re-pair must delegate to RepairHandoffCoordinator", repairBlock.contains("RepairHandoffCoordinator.startRepairHandoff"))
        assertFalse("Re-pair must NOT run inside Activity lifecycleScope", repairBlock.contains("lifecycleScope.launch"))
        assertTrue("onResume must invoke recoverPendingIfNeeded", activity.contains("RepairHandoffCoordinator.recoverPendingIfNeeded"))

        val coord = readSource("src/main/java/com/familyshield/agent/setup/RepairHandoffCoordinator.kt")
        val coordinatorObject = coord.substringAfter("object RepairHandoffCoordinator")
        assertTrue(
            "production coordinator must route through RepairHandoffEngine instead of duplicating sequencing",
            coordinatorObject.contains("RepairHandoffEngine(") &&
                coordinatorObject.contains("engineFor(context, settings).startRepairHandoff") &&
                coordinatorObject.contains("engineFor(context, settings).recoverPendingIfNeeded()"),
        )
        assertFalse(
            "production coordinator must not launch its own duplicated coroutine",
            coordinatorObject.contains("appScope.launch"),
        )
        val notifyIdx = coordinatorObject.indexOf("postUnpairedByParentPinBeforeClear(appContext)")
        val clearIdx = coordinatorObject.indexOf("settings.clearPairing()")
        assertTrue("coordinator must pass alert before clearPairing to engine", notifyIdx in 0 until clearIdx)
    }

    @Test
    fun `re-pair confirm strings exist in all 7 locales`() {
        val keys = listOf(
            "repair_confirm_title",
            "repair_confirm_body",
            "repair_confirm_proceed",
            "repair_confirm_cancel",
        )
        val dirs = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        for (dir in dirs) {
            val xml = readSource("src/main/res/$dir/strings.xml")
            for (key in keys) {
                assertTrue("$dir/strings.xml missing $key", xml.contains("name=\"$key\""))
            }
        }
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
