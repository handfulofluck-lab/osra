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

    private class FakeStorage(initialPending: Boolean = false) : RepairHandoffStorage {
        private val pending = AtomicBoolean(initialPending)
        override fun isPending(): Boolean = pending.get()
        override fun setPending(pending: Boolean) {
            this.pending.set(pending)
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

        val job = engine.startRepairHandoff { completed.complete(Unit) }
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
        completed.await()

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
    fun `PairingActivity delegates Re-pair confirm to app-scoped RepairHandoffCoordinator and recovers on resume`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val repairBlock = activity.substringAfter("requirePin(TamperGuardActivity.REASON_REPAIR) {", "")
            .substringBefore("status_remove_protection", "")
        assertTrue("Re-pair must show confirm dialog", repairBlock.contains("R.string.repair_confirm_title"))
        assertTrue("Re-pair must explain protection stops", repairBlock.contains("R.string.repair_confirm_body"))
        assertTrue("Re-pair must disable button while in flight", repairBlock.contains("repairButton.isEnabled = false"))
        assertTrue("Re-pair must delegate to RepairHandoffCoordinator", repairBlock.contains("RepairHandoffCoordinator.startRepairHandoff"))
        assertFalse("Re-pair must NOT run inside Activity lifecycleScope", repairBlock.contains("lifecycleScope.launch"))
        assertTrue("onResume must invoke recoverPendingIfNeeded", activity.contains("RepairHandoffCoordinator.recoverPendingIfNeeded"))

        val coord = readSource("src/main/java/com/familyshield/agent/setup/RepairHandoffCoordinator.kt")
        val notifyIdx = coord.indexOf("postUnpairedByParentPinBeforeClear(appContext)")
        val clearIdx = coord.indexOf("settings.clearPairing()")
        assertTrue("unpaired_by_parent_pin must be awaited before clearPairing", notifyIdx in 0 until clearIdx)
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
