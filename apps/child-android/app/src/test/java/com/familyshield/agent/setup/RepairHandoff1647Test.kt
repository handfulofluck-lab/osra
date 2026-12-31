package com.familyshield.agent.setup

import com.familyshield.agent.security.UninstallAlertNotifier
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1647 Part 2 + follow-up (osra-security#139 point 3):
 * Re-pair confirm dialog, unpaired_by_parent_pin alert before clearPairing, and
 * application-owned single-flight handoff with durable identity-bound recovery.
 */
class RepairHandoff1647Test {

    /**
     * Storage double that distinguishes in-memory staging from committed on-disk state so tests
     * verify that failed writes never leak uncommitted state to same-process readers and failed
     * clears keep the stale marker visible on disk.
     */
    private class SplitMemoryDiskStorage(
        initialDiskIdentity: String? = null,
        var failNextWrite: Boolean = false,
        var failNextClear: Boolean = false,
    ) : RepairHandoffStorage {
        private val memoryStaged = AtomicReference<String?>(initialDiskIdentity)
        private val diskCommitted = AtomicReference<String?>(initialDiskIdentity)

        fun diskState(): String? = diskCommitted.get()
        fun memoryState(): String? = memoryStaged.get()
        fun simulateProcessRestart() {
            memoryStaged.set(diskCommitted.get())
        }

        override fun readPendingIdentity(): String? = diskCommitted.get()

        override fun writePendingIdentity(pairingIdentity: String): Boolean {
            memoryStaged.set(pairingIdentity)
            if (failNextWrite) {
                failNextWrite = false
                // Disk stays untouched even though memory saw the attempted write.
                return false
            }
            diskCommitted.set(pairingIdentity)
            return true
        }

        override fun clearPending(): Boolean {
            memoryStaged.set(null)
            if (failNextClear) {
                failNextClear = false
                // Disk retains the stale marker even though memory cleared.
                return false
            }
            diskCommitted.set(null)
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
        val storage = SplitMemoryDiskStorage()
        val activeIdentity = AtomicReference<String?>("device:dev-1")
        val order = mutableListOf<String>()
        val alertStarted = CompletableDeferred<Unit>()
        val releaseAlert = CompletableDeferred<Unit>()
        val completed = CompletableDeferred<Unit>()

        val engine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = {
                order.add("alert_start")
                alertStarted.complete(Unit)
                releaseAlert.await()
                order.add("alert_done")
            },
            clearPairing = {
                order.add("clear_pairing")
                activeIdentity.set(null)
            },
        )

        val job = engine.startRepairHandoff(onComplete = { completed.complete(Unit) })
        assertNotNull("first start must return active job", job)
        withTimeout(5_000) { alertStarted.await() }
        assertEquals("durable marker must be bound to pairing identity while in flight", "device:dev-1", storage.diskState())
        assertTrue("engine must report inProgress during handoff", engine.isInProgress())

        // Single-flight: concurrent second tap is rejected while first handoff is running.
        assertNull("second concurrent tap must be rejected", engine.startRepairHandoff())

        // Simulate Activity destruction cancelling its own scope mid-POST: app-scoped handoff continues.
        activityScope.cancel()
        releaseAlert.complete(Unit)
        job!!.join()
        withTimeout(5_000) { completed.await() }

        assertEquals(listOf("alert_start", "alert_done", "clear_pairing"), order)
        assertNull("durable marker cleared after completion", storage.diskState())
        assertFalse("inProgress reset after completion", engine.isInProgress())
        appScope.cancel()
    }

    @Test
    fun `handoff still clears pairing when alert POST fails and recovers bound marker after simulated process kill`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = SplitMemoryDiskStorage()
        val activeIdentity = AtomicReference<String?>("device:dev-1")
        val clearCount = AtomicInteger(0)

        val failingEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = { throw IllegalStateException("network offline") },
            clearPairing = {
                clearCount.incrementAndGet()
                activeIdentity.set(null)
            },
        )
        val job = failingEngine.startRepairHandoff()!!
        job.join()
        assertEquals(1, clearCount.get())
        assertNull(storage.diskState())
        assertFalse(failingEngine.isInProgress())

        // Simulate OS killing the process after durable marker write and before clearPairing() ran:
        val crashedStorage = SplitMemoryDiskStorage(initialDiskIdentity = "device:dev-crashed")
        crashedStorage.simulateProcessRestart()
        val crashedActive = AtomicReference<String?>("device:dev-crashed")
        val recoveredClears = AtomicInteger(0)
        val recoveryEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = crashedStorage,
            currentPairingIdentity = { crashedActive.get() },
            sendUnpairedAlert = { error("recovery must not resend alert") },
            clearPairing = {
                recoveredClears.incrementAndGet()
                crashedActive.set(null)
            },
        )
        assertTrue("recovery must run clearPairing when bound marker matches active pairing", recoveryEngine.recoverPendingIfNeeded())
        assertEquals(1, recoveredClears.get())
        assertNull("durable marker cleared after recovery", crashedStorage.diskState())
        assertFalse("second recovery call is a no-op", recoveryEngine.recoverPendingIfNeeded())
        appScope.cancel()
    }

    @Test
    fun `failed marker write aborts without triggering same-process recovery and failed clearPairing or clearPending suppresses completion`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

        // 1. Failed marker write (dirty memory, clean disk): aborts, no alert/clear/completion,
        //    and same-process recovery must NOT trigger background cleanup.
        val failWriteStorage = SplitMemoryDiskStorage(failNextWrite = true)
        val alertCalls = AtomicInteger(0)
        val clearCalls = AtomicInteger(0)
        val completed = AtomicInteger(0)
        val failed = AtomicInteger(0)
        val abortEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = failWriteStorage,
            currentPairingIdentity = { "device:dev-1" },
            sendUnpairedAlert = { alertCalls.incrementAndGet() },
            clearPairing = { clearCalls.incrementAndGet() },
        )
        abortEngine.startRepairHandoff(
            onFailure = { failed.incrementAndGet() },
            onComplete = { completed.incrementAndGet() },
        )!!.join()

        assertEquals(0, alertCalls.get())
        assertEquals(0, clearCalls.get())
        assertEquals(0, completed.get())
        assertEquals(1, failed.get())
        assertEquals("memory staged attempted write", "device:dev-1", failWriteStorage.memoryState())
        assertNull("disk must remain clean on failed write", failWriteStorage.diskState())
        assertFalse("same-process recovery must not run after failed initiation", abortEngine.recoverPendingIfNeeded())
        assertEquals("recovery must not call clearPairing after failed initiation", 0, clearCalls.get())

        // 2. Failed local clearPairing() retains the durable marker and suppresses onComplete;
        //    failed first recovery also retains it; second recovery finishes cleanup.
        val sharedStorage = SplitMemoryDiskStorage()
        val activeIdentity = AtomicReference<String?>("device:dev-2")
        val shouldFailClear = AtomicBoolean(true)
        val cleanupAttempts = AtomicInteger(0)
        val startCompleted = AtomicInteger(0)
        val startFailed = AtomicInteger(0)
        val flakyEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = sharedStorage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = { alertCalls.incrementAndGet() },
            clearPairing = {
                cleanupAttempts.incrementAndGet()
                if (shouldFailClear.get()) throw IOException("datastore write failed")
                activeIdentity.set(null)
            },
        )
        flakyEngine.startRepairHandoff(
            onFailure = { startFailed.incrementAndGet() },
            onComplete = { startCompleted.incrementAndGet() },
        )!!.join()

        assertEquals(1, alertCalls.get())
        assertEquals(1, cleanupAttempts.get())
        assertEquals("onComplete must not run when clearPairing throws", 0, startCompleted.get())
        assertEquals("onFailure must run when clearPairing throws", 1, startFailed.get())
        assertEquals("durable marker must remain persisted after failed clearPairing", "device:dev-2", sharedStorage.diskState())

        assertFalse("recovery returns false when clearPairing throws", flakyEngine.recoverPendingIfNeeded())
        assertEquals(2, cleanupAttempts.get())
        assertEquals("durable marker stays set after failed recovery", "device:dev-2", sharedStorage.diskState())

        shouldFailClear.set(false)
        assertTrue("next recovery succeeds once clearPairing succeeds", flakyEngine.recoverPendingIfNeeded())
        assertEquals(3, cleanupAttempts.get())
        assertNull("durable marker cleared only after successful recovery", sharedStorage.diskState())

        // 3. If clearPending() fails on disk after clearPairing(), completion is suppressed so a
        //    stale on-disk marker is never silently treated as completed.
        val failClearStorage = SplitMemoryDiskStorage(failNextClear = true)
        val clearFailActive = AtomicReference<String?>("device:dev-3")
        val clearFailCompleted = AtomicInteger(0)
        val clearFailFailed = AtomicInteger(0)
        val failClearEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = failClearStorage,
            currentPairingIdentity = { clearFailActive.get() },
            sendUnpairedAlert = { },
            clearPairing = { clearFailActive.set(null) },
        )
        failClearEngine.startRepairHandoff(
            onFailure = { clearFailFailed.incrementAndGet() },
            onComplete = { clearFailCompleted.incrementAndGet() },
        )!!.join()

        assertEquals("onComplete must not run when clearPending fails on disk", 0, clearFailCompleted.get())
        assertEquals("onFailure must run when clearPending fails on disk", 1, clearFailFailed.get())
        assertEquals("stale marker remains on disk after failed clear", "device:dev-3", failClearStorage.diskState())
        appScope.cancel()
    }

    @Test
    fun `stale marker bound to an old pairing identity never wipes a replacement pairing`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = SplitMemoryDiskStorage(initialDiskIdentity = "device:dev-old")
        val replacementIdentity = AtomicReference<String?>("device:dev-new")
        val clearCalls = AtomicInteger(0)

        val engine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { replacementIdentity.get() },
            sendUnpairedAlert = { error("recovery must not send alert") },
            clearPairing = { clearCalls.incrementAndGet() },
        )

        assertFalse("stale marker for dev-old must not claim recovery on dev-new", engine.recoverPendingIfNeeded())
        assertEquals("replacement pairing must never be cleared by stale marker", 0, clearCalls.get())
        assertEquals("replacement pairing identity remains intact", "device:dev-new", replacementIdentity.get())
        assertNull("stale marker is cleaned up after mismatch", storage.diskState())
        appScope.cancel()
    }

    @Test
    fun `resumes remaining enrolment cleanup when interrupted after pairing identity was cleared`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = SplitMemoryDiskStorage()
        val activeIdentity = AtomicReference<String?>("device:dev-interrupted")
        val interruptAfterIdentityClear = AtomicBoolean(true)
        val trailingCleanupCompleted = AtomicBoolean(false)
        val clearInvocations = AtomicInteger(0)
        val completed = AtomicInteger(0)
        val failed = AtomicInteger(0)

        val engine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = { },
            clearPairing = {
                clearInvocations.incrementAndGet()
                // Phase 1: pairing identifiers removed from persistence.
                activeIdentity.set(null)
                if (interruptAfterIdentityClear.getAndSet(false)) {
                    throw IOException("interrupted before trailing enrolment cleanup")
                }
                // Phase 2: remaining enrolment cleanup completes.
                trailingCleanupCompleted.set(true)
            },
        )

        engine.startRepairHandoff(
            onFailure = { failed.incrementAndGet() },
            onComplete = { completed.incrementAndGet() },
        )!!.join()

        assertEquals(1, clearInvocations.get())
        assertNull("phase 1 cleared active identity before interruption", activeIdentity.get())
        assertFalse("phase 2 trailing cleanup has not finished yet", trailingCleanupCompleted.get())
        assertEquals("completion must be suppressed when interrupted mid-cleanup", 0, completed.get())
        assertEquals("onFailure must run on interruption", 1, failed.get())
        assertEquals("durable marker must remain persisted for interrupted cleanup", "device:dev-interrupted", storage.diskState())

        // On next launch/resume, activeIdentity is now null (absent), NOT a replacement pairing:
        // recovery must resume idempotent clearPairing() so phase 2 finishes and the marker clears.
        storage.simulateProcessRestart()
        assertTrue("recovery must finish trailing cleanup when active identity is absent", engine.recoverPendingIfNeeded())
        assertEquals(2, clearInvocations.get())
        assertTrue("phase 2 trailing cleanup must have completed on recovery", trailingCleanupCompleted.get())
        assertNull("durable marker cleared only after interrupted cleanup completed", storage.diskState())
        assertFalse("subsequent recovery call is a no-op", engine.recoverPendingIfNeeded())
        appScope.cancel()
    }

    @Test
    fun `AtomicFileRepairHandoffStorage writes atomically, verifies delete, and leaves no marker on write failure`() {
        val dir = Files.createTempDirectory("osra-repair-handoff-test").toFile()
        try {
            val markerFile = File(dir, "osra_repair_handoff.pending")
            val storage = AtomicFileRepairHandoffStorage(markerFile)
            assertNull(storage.readPendingIdentity())
            assertTrue(storage.writePendingIdentity("device:dev-atomic"))
            assertEquals("device:dev-atomic", storage.readPendingIdentity())
            assertFalse("temp file must not remain after atomic move", File(dir, "${markerFile.name}.tmp").exists())
            assertTrue(storage.clearPending())
            assertNull(storage.readPendingIdentity())
            assertFalse(markerFile.exists())

            // Simulate write failure (target path is a non-empty directory so replace fails):
            val blockedTarget = File(dir, "blocked_marker")
            assertTrue(blockedTarget.mkdirs())
            File(blockedTarget, "occupant").writeText("busy")
            val failingStorage = AtomicFileRepairHandoffStorage(blockedTarget)
            assertFalse("write must return false when atomic replace fails", failingStorage.writePendingIdentity("device:dev-fail"))
            assertNull("failed write must not look pending to reader", failingStorage.readPendingIdentity())
            assertFalse("failed write must clean up temp file", File(dir, "${blockedTarget.name}.tmp").exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `PairingActivity delegates Re-pair confirm to app-scoped RepairHandoffCoordinator and recovers on resume`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val repairBlock = activity.substringAfter("requirePin(TamperGuardActivity.REASON_REPAIR) {", "")
            .substringBefore("private fun askToRemoveProtection(", "")
        assertTrue("Re-pair must show confirm dialog", repairBlock.contains("R.string.repair_confirm_title"))
        assertTrue("Re-pair must explain protection stops", repairBlock.contains("R.string.repair_confirm_body"))
        // The page follows the coordinator's state: tappable again on failure, never while the handoff runs.
        assertTrue(activity.contains("val repairState by RepairHandoffCoordinator.state.collectAsState()"))
        assertTrue("Re-pair must disable the row while in flight", activity.contains("repairing = repairState == RepairHandoffState.IN_PROGRESS"))
        assertTrue(
            "Re-pair must say that it failed",
            activity.contains("stringResource(R.string.repair_handoff_failed).takeIf { repairState == RepairHandoffState.FAILED }"),
        )
        val page = readSource("src/main/java/com/familyshield/agent/ui/parent/ParentSettingsScreen.kt")
        assertTrue(page.contains("PageRow(copy.repair, palette.ink, enabled = !copy.repairing)"))
        assertTrue(page.contains(".clickable(enabled = enabled, role = Role.Button, onClick = row.onClick)"))
        val ask = activity.substringAfter("private fun askToRepair() {", "").substringBefore("requirePin(", "")
        assertTrue("a second tap asks for nothing", ask.contains("if (RepairHandoffCoordinator.isInProgress()) return"))
        assertTrue("Re-pair must delegate to RepairHandoffCoordinator", repairBlock.contains("RepairHandoffCoordinator.startRepairHandoff"))
        assertFalse("Re-pair must NOT run inside Activity lifecycleScope", repairBlock.contains("lifecycleScope.launch"))
        assertTrue("onResume must invoke recoverPendingIfNeeded", activity.contains("RepairHandoffCoordinator.recoverPendingIfNeeded"))

        val coord = readSource("src/main/java/com/familyshield/agent/setup/RepairHandoffCoordinator.kt")
        val coordinatorObject = coord.substringAfter("object RepairHandoffCoordinator")
        assertTrue(
            "production coordinator must use AtomicFileRepairHandoffStorage and route through RepairHandoffEngine",
            coordinatorObject.contains("AtomicFileRepairHandoffStorage(") &&
                coordinatorObject.contains("RepairHandoffEngine(") &&
                coordinatorObject.contains("pairingIdentityOf(settings)") &&
                coordinatorObject.contains("engineFor(context, settings).startRepairHandoff") &&
                coordinatorObject.contains("engineFor(context, settings).recoverPendingIfNeeded()"),
        )
        assertFalse(
            "production coordinator must not use SharedPreferences for the durable marker",
            coordinatorObject.contains("getSharedPreferences"),
        )
        assertFalse(
            "production coordinator must not launch its own duplicated coroutine",
            coordinatorObject.contains("appScope.launch"),
        )
        val notifyIdx = coordinatorObject.indexOf("postUnpairedByParentPinBeforeClear(appContext)")
        val clearIdx = coordinatorObject.indexOf("settings.clearPairing()")
        assertTrue("coordinator must pass alert before clearPairing to engine", notifyIdx in 0 until clearIdx)

        val settingsSource = readSource("src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val clearPairingBody = settingsSource
            .substringAfter("suspend fun clearPairing()")
            .substringBefore("fun baseUrlSync()")
        val tamperClearIdx = clearPairingBody.indexOf("TamperState.clearProtectionRemovedForRepair(context)")
        val revivalCancelIdx = clearPairingBody.indexOf("ServiceRevivalScheduler.cancelAll(context)")
        val storeEditIdx = clearPairingBody.indexOf("store.edit {")
        assertTrue(
            "AgentSettings.clearPairing must run idempotent enrolment cleanup before durable store.edit removes pairing ids",
            tamperClearIdx in 0 until storeEditIdx && revivalCancelIdx in 0 until storeEditIdx,
        )
    }

    @Test
    fun `state flow transitions through IN_PROGRESS to FAILED or COMPLETED and survives observer handoff across Activity recreation (#1754)`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val storage = SplitMemoryDiskStorage()
        val activeIdentity = AtomicReference<String?>("device:dev-fold")
        val alertStarted = CompletableDeferred<Unit>()
        val releaseAlert = CompletableDeferred<Unit>()
        val shouldFailClear = AtomicBoolean(true)

        val engine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = {
                alertStarted.complete(Unit)
                releaseAlert.await()
            },
            clearPairing = {
                if (shouldFailClear.get()) throw IOException("simulated clear failure")
                activeIdentity.set(null)
            },
        )

        assertEquals(RepairHandoffState.IDLE, engine.state.value)

        // Activity instance 1 starts Re-pair; state moves to IN_PROGRESS immediately.
        val job1 = engine.startRepairHandoff()!!
        withTimeout(5_000) { alertStarted.await() }
        assertEquals(RepairHandoffState.IN_PROGRESS, engine.state.value)

        // Simulate fold/rotation destroying Activity 1 before handoff finishes:
        // Activity 2 attaches to engine.state while IN_PROGRESS, then receives FAILED.
        val recreatedSeen = mutableListOf<RepairHandoffState>()
        recreatedSeen.add(engine.state.value)
        releaseAlert.complete(Unit)
        job1.join()
        val failedState = withTimeout(5_000) { engine.state.first { it == RepairHandoffState.FAILED } }
        recreatedSeen.add(failedState)
        assertEquals(listOf(RepairHandoffState.IN_PROGRESS, RepairHandoffState.FAILED), recreatedSeen)

        // Starting a retry clears FAILED -> IN_PROGRESS immediately and reaches COMPLETED on success.
        shouldFailClear.set(false)
        val retryAlertStarted = CompletableDeferred<Unit>()
        val releaseRetry = CompletableDeferred<Unit>()
        val retryEngine = RepairHandoffEngine(
            appScope = appScope,
            storage = storage,
            currentPairingIdentity = { activeIdentity.get() },
            sendUnpairedAlert = {
                retryAlertStarted.complete(Unit)
                releaseRetry.await()
            },
            clearPairing = { activeIdentity.set(null) },
            stateFlow = engine.stateFlowForTesting(),
        )
        assertEquals("FAILED persists before retry", RepairHandoffState.FAILED, retryEngine.state.value)
        val job2 = retryEngine.startRepairHandoff()!!
        withTimeout(5_000) { retryAlertStarted.await() }
        assertEquals("retry must clear FAILED to IN_PROGRESS", RepairHandoffState.IN_PROGRESS, retryEngine.state.value)

        // Simulate fold/rotation during retry; Activity 3 observes COMPLETED and acknowledges it once.
        releaseRetry.complete(Unit)
        job2.join()
        assertEquals(RepairHandoffState.COMPLETED, retryEngine.state.value)
        assertTrue("first acknowledgeCompleted consumes COMPLETED -> IDLE", retryEngine.acknowledgeCompleted())
        assertEquals(RepairHandoffState.IDLE, retryEngine.state.value)
        assertFalse("second acknowledgeCompleted is a no-op", retryEngine.acknowledgeCompleted())
        appScope.cancel()
    }

    private enum class RenderedPairedScreen { CHILD_HOME, PARENT_SETTINGS, PAIRING_FORM }

    /**
     * #1754 screen-level lifecycle model mirroring [PairingActivity]'s paired-status fields,
     * `onSaveInstanceState` / `onStop` / `onCreate` / `onResume` / `showStatus` / `finishGuidedSetupAndShowStatus`
     * order, Child Home flag (`c01ChildHomeEnabled = true`), and live [RepairHandoffEngine.state] observer.
     *
     * Supports injecting the pre-fix `2589b616` defects (`onCreateUsesFinishGuidedSetup`,
     * `onResumeIgnoresConfigChangeRestore`) as executable controls so tests prove both the bug and the fix.
     */
    private class PairingStatusScreenModel(
        private val deviceId: String = "dev-fold",
        private val pinConfigured: Boolean = true,
        private val childHomeEnabled: Boolean = true,
        private val onCreateUsesFinishGuidedSetup: Boolean = false,
        private val onResumeIgnoresConfigChangeRestore: Boolean = false,
    ) {
        var activeGuidedStage: GuidedStage? = GuidedStage.STATUS
        var forceLegacyStatusView: Boolean = false
        var legacyStatusVisible: Boolean = false
        var restoredParentSettingsFromConfigChange: Boolean = false
        var renderedScreen: RenderedPairedScreen = RenderedPairedScreen.CHILD_HOME
        var repairButtonPresent: Boolean = false
        var repairButtonEnabled: Boolean = false
        var repairErrorPresent: Boolean = false
        var repairErrorVisible: Boolean = false
        var repairErrorText: String = ""
        private var pendingCreateDraw: (() -> Unit)? = null
        private var pendingResumeDraw: (() -> Unit)? = null

        fun openParentSettingsAfterPin(currentState: RepairHandoffState) {
            forceLegacyStatusView = true
            showStatus(currentState)
        }

        fun showStatus(currentState: RepairHandoffState) {
            activeGuidedStage = GuidedStage.STATUS
            val forceLegacy = forceLegacyStatusView
            forceLegacyStatusView = false
            legacyStatusVisible = forceLegacy || !childHomeEnabled
            if (!forceLegacy && childHomeEnabled) {
                legacyStatusVisible = false
                renderedScreen = RenderedPairedScreen.CHILD_HOME
                repairButtonPresent = false
                repairErrorPresent = false
                repairButtonEnabled = false
                repairErrorVisible = false
                repairErrorText = ""
                return
            }
            legacyStatusVisible = true
            renderedScreen = RenderedPairedScreen.PARENT_SETTINGS
            repairButtonPresent = true
            repairErrorPresent = true
            applyRepairState(currentState)
        }

        fun finishGuidedSetupAndShowStatus(currentState: RepairHandoffState) {
            activeGuidedStage = GuidedStage.STATUS
            forceLegacyStatusView = false
            legacyStatusVisible = false
            restoredParentSettingsFromConfigChange = false
            showStatus(currentState)
        }

        fun applyRepairState(state: RepairHandoffState, acknowledgeCompleted: () -> Boolean = { false }) {
            when (state) {
                RepairHandoffState.IDLE -> {
                    if (repairButtonPresent) repairButtonEnabled = true
                    if (repairErrorPresent) {
                        repairErrorText = ""
                        repairErrorVisible = false
                    }
                }
                RepairHandoffState.IN_PROGRESS -> {
                    if (repairButtonPresent) repairButtonEnabled = false
                    if (repairErrorPresent) {
                        repairErrorText = ""
                        repairErrorVisible = false
                    }
                }
                RepairHandoffState.FAILED -> {
                    if (repairButtonPresent) repairButtonEnabled = true
                    if (repairErrorPresent) {
                        repairErrorText = "repair_handoff_failed"
                        repairErrorVisible = true
                    }
                }
                RepairHandoffState.COMPLETED -> {
                    if (acknowledgeCompleted()) {
                        activeGuidedStage = null
                        legacyStatusVisible = false
                        renderedScreen = RenderedPairedScreen.PAIRING_FORM
                        repairButtonPresent = false
                        repairErrorPresent = false
                        repairErrorVisible = false
                        repairErrorText = ""
                    }
                }
            }
        }

        fun saveInstanceState(isChangingConfigurations: Boolean): Map<String, Boolean> {
            val out = mutableMapOf<String, Boolean>()
            if (isChangingConfigurations && legacyStatusVisible) {
                ParentSettingsConfigChangeCarry.arm(deviceId)
                out["legacy_status_visible"] = true
            }
            return out
        }

        fun stop(isChangingConfigurations: Boolean, clearFailed: () -> Unit = {}) {
            if (!isChangingConfigurations) {
                clearFailed()
                val reset = SetupResumePolicy.shouldResetToChildHomeOnBackground(
                    paired = true,
                    pinConfigured = pinConfigured,
                    activeStage = activeGuidedStage,
                    legacyStatusVisible = legacyStatusVisible,
                    awaitingExternalSetupReturn = false,
                )
                if (reset) {
                    DeviceSetupHandoffGate.clear()
                    ParentSettingsConfigChangeCarry.clear()
                    forceLegacyStatusView = false
                    legacyStatusVisible = false
                    restoredParentSettingsFromConfigChange = false
                    activeGuidedStage = GuidedStage.STATUS
                }
            }
        }

        fun create(savedState: Map<String, Boolean>?, currentStateProvider: () -> RepairHandoffState) {
            val restoredParentSettings = if (savedState == null) {
                ParentSettingsConfigChangeCarry.clear()
                false
            } else {
                savedState["legacy_status_visible"] == true &&
                    ParentSettingsConfigChangeCarry.consume(deviceId)
            }
            if (restoredParentSettings) {
                forceLegacyStatusView = true
                legacyStatusVisible = true
                restoredParentSettingsFromConfigChange = true
            }
            pendingCreateDraw = {
                val stage = SetupResumePolicy.resolvePairedStage(pinConfigured, activeGuidedStage)
                if (!onCreateUsesFinishGuidedSetup &&
                    SetupResumePolicy.shouldKeepParentSettingsOnCreate(
                        pinConfigured = pinConfigured,
                        stage = stage,
                        parentSettingsAuthorized = forceLegacyStatusView || (restoredParentSettings && legacyStatusVisible),
                    )
                ) {
                    forceLegacyStatusView = true
                    showStatus(currentStateProvider())
                } else {
                    finishGuidedSetupAndShowStatus(currentStateProvider())
                }
            }
        }

        fun resume(currentStateProvider: () -> RepairHandoffState) {
            val restoredFromConfigChange = restoredParentSettingsFromConfigChange
            restoredParentSettingsFromConfigChange = false
            pendingResumeDraw = {
                val action = SetupResumePolicy.pairedResumeAction(
                    pinConfigured = pinConfigured,
                    activeStage = activeGuidedStage,
                    parentSettingsVisible = legacyStatusVisible,
                    returningFromOwnPrompt = false,
                    restoredFromConfigChange = if (onResumeIgnoresConfigChangeRestore) false else restoredFromConfigChange,
                )
                when (action) {
                    PairedResumeAction.KEEP_PARENT_SETTINGS -> {
                        forceLegacyStatusView = true
                        showStatus(currentStateProvider())
                    }
                    PairedResumeAction.RENDER_STAGE -> finishGuidedSetupAndShowStatus(currentStateProvider())
                    PairedResumeAction.CONTINUE_SETUP -> error("unexpected guided stage")
                }
            }
        }

        fun flushCreateThenResume() {
            pendingCreateDraw?.invoke()
            pendingCreateDraw = null
            pendingResumeDraw?.invoke()
            pendingResumeDraw = null
        }

        fun flushResumeThenCreate() {
            pendingResumeDraw?.invoke()
            pendingResumeDraw = null
            pendingCreateDraw?.invoke()
            pendingCreateDraw = null
        }

        fun launcherIntent(currentState: RepairHandoffState) {
            ParentSettingsConfigChangeCarry.clear()
            forceLegacyStatusView = false
            legacyStatusVisible = false
            restoredParentSettingsFromConfigChange = false
            finishGuidedSetupAndShowStatus(currentState)
        }
    }

    @Test
    fun `authorized parent settings survives in-process config change with inline error visible and returns to Child Home on close (#1754)`() = runBlocking {
        ParentSettingsConfigChangeCarry.clear()
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val storage = SplitMemoryDiskStorage()
            val activeIdentity = AtomicReference<String?>("device:dev-fold")
            val alertStarted = CompletableDeferred<Unit>()
            val releaseAlert = CompletableDeferred<Unit>()
            val engine = RepairHandoffEngine(
                appScope = appScope,
                storage = storage,
                currentPairingIdentity = { activeIdentity.get() },
                sendUnpairedAlert = {
                    alertStarted.complete(Unit)
                    releaseAlert.await()
                },
                clearPairing = { throw IOException("simulated clear failure") },
            )

            // 1. Both coroutine orderings (onCreate before onResume, and onResume before onCreate) keep
            //    Parent Settings open across fold/rotation with Child Home enabled and show the inline error.
            val job = engine.startRepairHandoff()!!
            withTimeout(5_000) { alertStarted.await() }
            assertEquals(RepairHandoffState.IN_PROGRESS, engine.state.value)

            for (resumeFirst in listOf(false, true)) {
                ParentSettingsConfigChangeCarry.clear()
                val oldActivity = PairingStatusScreenModel(childHomeEnabled = true)
                oldActivity.openParentSettingsAfterPin(engine.state.value)
                assertEquals(RenderedPairedScreen.PARENT_SETTINGS, oldActivity.renderedScreen)
                assertFalse("Re-pair button disabled while IN_PROGRESS", oldActivity.repairButtonEnabled)

                val saved = oldActivity.saveInstanceState(isChangingConfigurations = true)
                oldActivity.stop(isChangingConfigurations = true)

                val recreated = PairingStatusScreenModel(childHomeEnabled = true)
                recreated.create(saved) { engine.state.value }
                recreated.resume { engine.state.value }
                if (resumeFirst) recreated.flushResumeThenCreate() else recreated.flushCreateThenResume()

                assertEquals("recreated screen must stay on Parent Settings (resumeFirst=$resumeFirst)", RenderedPairedScreen.PARENT_SETTINGS, recreated.renderedScreen)
                assertTrue("recreated screen must host Re-pair button and error view", recreated.repairButtonPresent && recreated.repairErrorPresent)
                assertFalse("Re-pair button stays disabled while still IN_PROGRESS", recreated.repairButtonEnabled)
                assertFalse("inline error stays hidden while IN_PROGRESS", recreated.repairErrorVisible)
            }

            // 2. Handoff fails after recreation -> recreated Parent Settings renders the inline error and re-enables Re-pair.
            ParentSettingsConfigChangeCarry.clear()
            val beforeFail = PairingStatusScreenModel(childHomeEnabled = true)
            beforeFail.openParentSettingsAfterPin(engine.state.value)
            val savedBeforeFail = beforeFail.saveInstanceState(isChangingConfigurations = true)
            beforeFail.stop(isChangingConfigurations = true)
            val afterFail = PairingStatusScreenModel(childHomeEnabled = true)
            afterFail.create(savedBeforeFail) { engine.state.value }
            afterFail.resume { engine.state.value }
            afterFail.flushCreateThenResume()

            releaseAlert.complete(Unit)
            job.join()
            val failedState = withTimeout(5_000) { engine.state.first { it == RepairHandoffState.FAILED } }
            afterFail.applyRepairState(failedState)
            assertEquals(RenderedPairedScreen.PARENT_SETTINGS, afterFail.renderedScreen)
            assertTrue("Re-pair button re-enables on FAILED", afterFail.repairButtonEnabled)
            assertTrue("inline error must become visible on recreated Parent Settings", afterFail.repairErrorVisible)
            assertEquals("repair_handoff_failed", afterFail.repairErrorText)

            // 3. Normal close (leaving to Home / backgrounding) clears the error and returns to Child Home.
            val bgSaved = afterFail.saveInstanceState(isChangingConfigurations = false)
            assertTrue("background save must never persist legacy_status_visible", bgSaved.isEmpty())
            afterFail.stop(isChangingConfigurations = false, clearFailed = { engine.clearFailed() })
            assertEquals(RepairHandoffState.IDLE, engine.state.value)
            afterFail.resume { engine.state.value }
            afterFail.flushCreateThenResume()
            assertEquals("returning after backgrounding must land on Child Home", RenderedPairedScreen.CHILD_HOME, afterFail.renderedScreen)
            assertFalse(afterFail.repairErrorVisible)

            // 4. Launcher tap from Parent Settings also returns cleanly to Child Home.
            afterFail.openParentSettingsAfterPin(engine.state.value)
            assertEquals(RenderedPairedScreen.PARENT_SETTINGS, afterFail.renderedScreen)
            afterFail.launcherIntent(engine.state.value)
            assertEquals(RenderedPairedScreen.CHILD_HOME, afterFail.renderedScreen)

            // 5. Process death / forged savedInstanceState without in-process carry lands on Child Home (osra-security#143).
            ParentSettingsConfigChangeCarry.clear()
            val coldProcess = PairingStatusScreenModel(childHomeEnabled = true)
            coldProcess.create(mapOf("legacy_status_visible" to true)) { engine.state.value }
            coldProcess.resume { engine.state.value }
            coldProcess.flushCreateThenResume()
            assertEquals("cold process without in-process carry must land on Child Home", RenderedPairedScreen.CHILD_HOME, coldProcess.renderedScreen)

            // 6. Controls: both pre-fix defects (2589b616) drop the recreated screen to Child Home with no error view.
            ParentSettingsConfigChangeCarry.clear()
            val oldCreateActivity = PairingStatusScreenModel(childHomeEnabled = true)
            oldCreateActivity.openParentSettingsAfterPin(RepairHandoffState.FAILED)
            val savedForOldCreate = oldCreateActivity.saveInstanceState(isChangingConfigurations = true)
            val brokenCreate = PairingStatusScreenModel(childHomeEnabled = true, onCreateUsesFinishGuidedSetup = true)
            brokenCreate.create(savedForOldCreate) { RepairHandoffState.FAILED }
            brokenCreate.resume { RepairHandoffState.FAILED }
            brokenCreate.flushCreateThenResume()
            assertEquals("control: finishGuidedSetupAndShowStatus drops recreated screen to Child Home", RenderedPairedScreen.CHILD_HOME, brokenCreate.renderedScreen)
            assertFalse(brokenCreate.repairErrorPresent)

            ParentSettingsConfigChangeCarry.clear()
            val oldResumeActivity = PairingStatusScreenModel(childHomeEnabled = true)
            oldResumeActivity.openParentSettingsAfterPin(RepairHandoffState.FAILED)
            val savedForOldResume = oldResumeActivity.saveInstanceState(isChangingConfigurations = true)
            val brokenResume = PairingStatusScreenModel(childHomeEnabled = true, onResumeIgnoresConfigChangeRestore = true)
            brokenResume.create(savedForOldResume) { RepairHandoffState.FAILED }
            brokenResume.resume { RepairHandoffState.FAILED }
            brokenResume.flushCreateThenResume()
            assertEquals("control: onResume ignoring config-change restore drops screen to Child Home", RenderedPairedScreen.CHILD_HOME, brokenResume.renderedScreen)
            assertFalse(brokenResume.repairErrorPresent)
        } finally {
            ParentSettingsConfigChangeCarry.clear()
            appScope.cancel()
        }
    }

    @Test
    fun `PairingActivity observes RepairHandoffCoordinator state with accessible inline failure line and config-change persistence (#1754)`() {
        val activity = readSource("src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue(
            "PairingActivity must observe RepairHandoffCoordinator.state",
            activity.contains("RepairHandoffCoordinator.state.collect"),
        )
        assertTrue(
            "PairingActivity must render inline repair_handoff_failed error line",
            activity.contains("R.string.repair_handoff_failed"),
        )
        assertTrue(
            "PairingActivity inline repair error must use error color token and polite live region",
            readSource("src/main/java/com/familyshield/agent/ui/parent/ParentSettingsScreen.kt")
                .substringAfter("text = copy.repairError,", "").substringBefore("\n                )", "")
                .let { it.contains("liveRegion = LiveRegionMode.Polite") && it.contains("color = palette.danger") },
        )
        assertTrue(
            "PairingActivity must preserve parent settings across configuration changes only (never across backgrounding)",
            activity.contains("if (isChangingConfigurations && legacyStatusVisible)") &&
                activity.contains("ParentSettingsConfigChangeCarry.arm(") &&
                activity.contains("ParentSettingsConfigChangeCarry.consume(") &&
                activity.contains("KEY_LEGACY_STATUS_VISIBLE"),
        )
        val onCreateBody = activity.substringAfter("override fun onCreate(savedInstanceState: Bundle?) {", "")
            .substringBefore("override fun onNewIntent(", "")
        assertTrue(
            "onCreate must check SetupResumePolicy.shouldKeepParentSettingsOnCreate and call showStatus() instead of finishGuidedSetupAndShowStatus()",
            onCreateBody.contains("SetupResumePolicy.shouldKeepParentSettingsOnCreate(") &&
                onCreateBody.contains("showStatus()"),
        )
        val onResumeBody = activity.substringAfter("override fun onResume() {", "")
            .substringBefore("private fun onPermissionOrActionReturned(", "")
        assertTrue(
            "onResume must pass restoredFromConfigChange into SetupResumePolicy.pairedResumeAction",
            onResumeBody.contains("restoredFromConfigChange = restoredFromConfigChange"),
        )
        assertTrue(
            "PairingActivity must acknowledge COMPLETED through RepairHandoffCoordinator",
            activity.contains("RepairHandoffCoordinator.acknowledgeCompleted()"),
        )
    }

    @Test
    fun `re-pair confirm and inline failure strings exist in all 7 locales with Bureau text (#1754)`() {
        val keys = listOf(
            "repair_confirm_title",
            "repair_confirm_body",
            "repair_confirm_proceed",
            "repair_confirm_cancel",
            "repair_handoff_failed",
        )
        val dirs = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        for (dir in dirs) {
            val xml = readSource("src/main/res/$dir/strings.xml")
            for (key in keys) {
                assertTrue("$dir/strings.xml missing $key", xml.contains("name=\"$key\""))
            }
        }
        assertTrue(readSource("src/main/res/values/strings.xml").contains(">Couldn\\'t finish re-pairing. Try again.<"))
        assertTrue(readSource("src/main/res/values-ar/strings.xml").contains(">تعذّر إتمام إعادة الإقران. حاول مرة أخرى.<"))
        assertTrue(readSource("src/main/res/values-fr/strings.xml").contains(">Impossible d’associer à nouveau cet appareil. Réessayez.<"))
        assertTrue(readSource("src/main/res/values-in/strings.xml").contains(">Tidak dapat menyelesaikan pemasangan ulang. Coba lagi.<"))
        assertTrue(readSource("src/main/res/values-ms/strings.xml").contains(">Tidak dapat menyelesaikan gandingan semula. Cuba lagi.<"))
        assertTrue(readSource("src/main/res/values-tr/strings.xml").contains(">Yeniden eşleştirme tamamlanamadı. Tekrar dene.<"))
        assertTrue(readSource("src/main/res/values-ur/strings.xml").contains(">دوبارہ جوڑنا مکمل نہیں ہو سکا۔ دوبارہ کوشش کریں۔<"))
    }

    private fun readSource(path: String): String {
        val candidates = listOf(File(path), File("app/$path"), File("apps/child-android/app/$path"))
        return candidates.first { it.exists() }.readText()
    }
}
