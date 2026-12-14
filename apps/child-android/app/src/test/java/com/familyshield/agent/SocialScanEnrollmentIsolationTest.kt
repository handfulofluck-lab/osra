package com.familyshield.agent

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.SocialScanQueue
import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Offline synthetic tests for durable scan-row enrollment & consent-epoch isolation across
 * restarts, equal timestamps, read/cleanup failures, legacy CAS scope initialization,
 * delayed observation admission, late async cleanup races, persisted consent agreement,
 * dedupe isolation, unchanged-enrollment offline retries, and wire/log non-exposure.
 */
class SocialScanEnrollmentIsolationTest {

    @Test
    fun `equal-timestamp prior enrollment row and pre-v9 migrated row are never admitted under replacement enrollment across restart`() = runBlocking {
        val sameTs = 1_700_000_000_000L
        val dao = InMemorySqlPendingScanDao(
            initialRows = listOf(
                // Pre-v9 upgraded row carrying migration defaults (scanScope = "", consentEpoch = -1L).
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Legacy Peer",
                    text = "legacy-pre-v9-row",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = sameTs,
                    scanScope = "",
                    consentEpoch = -1L,
                ),
            ),
        )

        val currentChild = AtomicReference<String?>("child-A")
        val currentDevice = AtomicReference<String?>("device-A")
        val pairingGen = AtomicReference<String?>("gen-A")
        val scopeRead = AtomicReference<AgentSettings.ScanScopeRead>(AgentSettings.ScanScopeRead.Value("scope-A"))
        val persistedConsent = AtomicReference<AgentSettings.PersistedConsentRead>(
            AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L),
        )
        val settings = mockSettings(currentChild, currentDevice, pairingGen, scopeRead, persistedConsent)
        val consent = mockConsent(epoch = AtomicLong(1L))

        // Enrollment A captures a row at timestamp `sameTs` during an offline outage.
        val queueA = newQueue(
            mockBatchApi { throw IOException("offline under A") },
            dao,
            settings,
            consent,
            nowMs = sameTs,
        )
        assertTrue(queueA.enqueueDurable("whatsapp", "Peer A", "row-from-A", nowMs = sameTs, source = ScanQueuePolicy.SOURCE_NOTIFICATION, occurrenceId = "occ-A"))
        assertEquals("scope-A", dao.rows().last().scanScope)
        assertEquals(1L, dao.rows().last().consentEpoch)
        // Re-insert legacy row to verify replacement enrollment also purges unmigrated rows.
        queueA.flush()
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Legacy Peer",
                text = "legacy-pre-v9-row-after-upgrade",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = sameTs,
                scanScope = "",
                consentEpoch = -1L,
            ),
        )
        assertEquals(2, dao.rows().size)

        // Device switches to Enrollment B at the EXACT same wall-clock millisecond `sameTs` and restarts.
        currentChild.set("child-B")
        currentDevice.set("device-B")
        pairingGen.set("gen-B")
        scopeRead.set(AgentSettings.ScanScopeRead.Value("scope-B"))

        val delivered = CopyOnWriteArrayList<Pair<String, String>>()
        val queueB = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settings,
            consent,
            nowMs = sameTs,
        )
        assertTrue(queueB.enqueueDurable("whatsapp", "Peer B", "row-from-B", nowMs = sameTs, source = ScanQueuePolicy.SOURCE_NOTIFICATION, occurrenceId = "occ-B"))
        queueB.flush()

        assertEquals(
            "equal-timestamp row from A and pre-v9 unbound row must NEVER upload under B; only B's fresh row may upload",
            listOf("child-B" to "row-from-B"),
            delivered.toList(),
        )
        assertTrue("queue must be clean after flush", dao.rows().isEmpty())
    }

    @Test
    fun `capture observed under enrollment A waiting for queue mutex cannot be stamped or uploaded under enrollment B`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val gateInsert = CompletableDeferred<Unit>()
        val insertEntered = CompletableDeferred<Unit>()
        val dao = InMemorySqlPendingScanDao(gateFirstInsert = gateInsert, firstInsertEntered = insertEntered)

        val currentChild = AtomicReference<String?>("child-A")
        val currentDevice = AtomicReference<String?>("device-A")
        val pairingGen = AtomicReference<String?>("gen-A")
        val scopeRead = AtomicReference<AgentSettings.ScanScopeRead>(AgentSettings.ScanScopeRead.Value("scope-A"))
        val persistedConsent = AtomicReference<AgentSettings.PersistedConsentRead>(
            AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L),
        )
        val settings = mockSettings(currentChild, currentDevice, pairingGen, scopeRead, persistedConsent)
        val consent = mockConsent(epoch = AtomicLong(1L))

        val delivered = CopyOnWriteArrayList<Pair<String, String>>()
        val enqueueJob = CompletableDeferred<Job>()
        val queue = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settings,
            consent,
            nowMs = nowMs,
        ).also {
            it.onEnqueueJobLaunched = { job -> enqueueJob.complete(job) }
        }

        try {
            // Hold the queue mutex inside an in-flight insert under enrollment A.
            val holder = launch {
                queue.enqueueDurable("whatsapp", "Peer", "holder-A", nowMs = nowMs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "h-1")
            }
            withTimeout(2_000) { insertEntered.await() }

            // Capture an explicit ObservationScope (matching SocialCapture's pre-launch capture) AND call non-suspending enqueue().
            val observedUnderA = queue.captureObservationScope()
            queue.enqueue("whatsapp", "Peer A", "delayed-enqueue-from-A", nowMs = nowMs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "delayed-A-1")
            val launchedJob = withTimeout(2_000) { enqueueJob.await() }

            // Switch enrollment to B BEFORE the mutex releases.
            currentChild.set("child-B")
            currentDevice.set("device-B")
            pairingGen.set("gen-B")
            scopeRead.set(AgentSettings.ScanScopeRead.Value("scope-B"))

            gateInsert.complete(Unit)
            withTimeout(2_000) { holder.join() }
            withTimeout(2_000) { launchedJob.join() }

            // Also verify explicit observedScope handoff (as used by SocialCapture) rejects admission under B.
            val directAdmitted = queue.enqueueDurable(
                app = "whatsapp",
                contact = "Peer A",
                text = "delayed-capture-from-A",
                nowMs = nowMs,
                source = ScanQueuePolicy.SOURCE_SCREEN,
                occurrenceId = "delayed-A-2",
                observedScope = observedUnderA,
            )
            assertFalse("direct enqueueDurable with enrollment-A ObservationScope must be rejected under B", directAdmitted)

            queue.flush()

            assertTrue(
                "no capture observed under A may ever be stamped or uploaded under B",
                delivered.isEmpty(),
            )
            assertTrue("stale A rows must be purged on B's flush", dao.rows().isEmpty())
        } finally {
            gateInsert.complete(Unit)
        }
    }

    @Test
    fun `deterministic late asynchronous unpair cleanup after re-pair purges old scope A without discarding valid capture B`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val gateInsert = CompletableDeferred<Unit>()
        val insertEntered = CompletableDeferred<Unit>()
        val dao = InMemorySqlPendingScanDao(gateFirstInsert = gateInsert, firstInsertEntered = insertEntered)

        val currentChild = AtomicReference<String?>("child-A")
        val currentDevice = AtomicReference<String?>("device-A")
        val pairingGen = AtomicReference<String?>("gen-A")
        val scopeRead = AtomicReference<AgentSettings.ScanScopeRead>(AgentSettings.ScanScopeRead.Value("scope-A"))
        val persistedConsent = AtomicReference<AgentSettings.PersistedConsentRead>(
            AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L),
        )
        val pairingListeners = CopyOnWriteArrayList<(String?, String?) -> Unit>()
        val settings = mockSettings(currentChild, currentDevice, pairingGen, scopeRead, persistedConsent, pairingListeners)
        val consent = mockConsent(epoch = AtomicLong(1L))

        val delivered = CopyOnWriteArrayList<Pair<String, String>>()
        val cleanupJob = CompletableDeferred<Job>()
        val queue = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settings,
            consent,
            nowMs = nowMs,
        ).also {
            it.onCleanupJobLaunched = { job -> cleanupJob.complete(job) }
        }

        try {
            // 1. Hold mutex on A's insert while unpair fires -> async unpair cleanup queues behind mutex.
            val holder = launch {
                queue.enqueueDurable("whatsapp", "Peer A", "row-A-1", nowMs = nowMs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "a-1")
            }
            withTimeout(2_000) { insertEntered.await() }

            // Fire unpair listener (null, null) -> queues delayed async cleanup coroutine.
            currentChild.set(null)
            currentDevice.set(null)
            pairingGen.set("gen-unpaired")
            scopeRead.set(AgentSettings.ScanScopeRead.Unpaired)
            pairingListeners.forEach { it(null, null) }
            val launchedCleanup = withTimeout(2_000) { cleanupJob.await() }

            // Immediately re-pair to Child B BEFORE the queued unpair cleanup acquires the mutex.
            currentChild.set("child-B")
            currentDevice.set("device-B")
            pairingGen.set("gen-B")
            scopeRead.set(AgentSettings.ScanScopeRead.Value("scope-B"))

            // Release mutex and wait for both holder and queued async cleanup to finish.
            gateInsert.complete(Unit)
            withTimeout(2_000) { holder.join() }
            withTimeout(2_000) { launchedCleanup.join() }

            // 2. Now deterministically stage BOTH an old scope-A leftover AND a valid scope-B capture in Room,
            // then invoke delayed `cleanupAfterScopeTransition()` directly AFTER B's row is already persisted.
            dao.insert(
                PendingScanEntity(
                    app = "whatsapp",
                    contact = "Peer A",
                    text = "row-A-leftover",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            )
            assertTrue(
                queue.enqueueDurable(
                    app = "whatsapp",
                    contact = "Peer B",
                    text = "valid-row-B",
                    nowMs = nowMs,
                    source = ScanQueuePolicy.SOURCE_SCREEN,
                    occurrenceId = "b-1",
                ),
            )
            queue.cleanupAfterScopeTransition()

            assertEquals(
                "late cleanup while B is active must delete scope-A leftover and preserve valid-row-B",
                listOf("valid-row-B"),
                dao.rows().map { it.text },
            )

            queue.flush()
            assertEquals(
                "only B's valid capture may upload",
                listOf("child-B" to "valid-row-B"),
                delivered.toList(),
            )
            assertTrue(dao.rows().isEmpty())
        } finally {
            gateInsert.complete(Unit)
        }
    }

    @Test
    fun `three-way ScanScopeRead separates ReadFailed from Unpaired, cleanup failure fails closed, and cold start mid-transition sends zero`() = runBlocking {
        val nowMs = 1_700_000_000_000L

        // Case 1: ScanScopeRead.ReadFailed -> 0 transport calls AND existing rows are preserved (NOT purged).
        val daoReadFail = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-under-read-failure",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 1_000L,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val settingsReadFail = mockSettings(
            AtomicReference("child-B"),
            AtomicReference("device-B"),
            AtomicReference("gen-B"),
            AtomicReference(AgentSettings.ScanScopeRead.ReadFailed),
            AtomicReference(AgentSettings.PersistedConsentRead.Value(false, 1L)),
        )
        val deliveredReadFail = CopyOnWriteArrayList<String>()
        val queueReadFail = newQueue(
            mockBatchApi { batch ->
                deliveredReadFail += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoReadFail,
            settingsReadFail,
            mockConsent(epoch = AtomicLong(1L)),
            nowMs = nowMs,
        )
        assertFalse("enqueueDurable must fail closed on ScanScopeRead.ReadFailed", queueReadFail.enqueueDurable("whatsapp", "Peer", "new", nowMs = nowMs, occurrenceId = "rf-1"))
        queueReadFail.flush()
        assertTrue("ReadFailed must make 0 transport calls", deliveredReadFail.isEmpty())
        assertEquals("ReadFailed must NOT delete queued rows", 1, daoReadFail.rows().size)

        // Case 2: ScanScopeRead.Unpaired -> 0 transport calls AND existing rows ARE purged.
        val daoUnpaired = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-while-unpaired",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 1_000L,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val settingsUnpaired = mockSettings(
            AtomicReference(null),
            AtomicReference(null),
            AtomicReference("gen-unpaired"),
            AtomicReference(AgentSettings.ScanScopeRead.Unpaired),
            AtomicReference(AgentSettings.PersistedConsentRead.Value(false, 1L)),
        )
        val deliveredUnpaired = CopyOnWriteArrayList<String>()
        val queueUnpaired = newQueue(
            mockBatchApi { batch ->
                deliveredUnpaired += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoUnpaired,
            settingsUnpaired,
            mockConsent(epoch = AtomicLong(1L)),
            nowMs = nowMs,
        )
        queueUnpaired.flush()
        assertTrue("Unpaired must make 0 transport calls", deliveredUnpaired.isEmpty())
        assertTrue("Unpaired must purge queued rows", daoUnpaired.rows().isEmpty())

        // Case 3: DAO purgeOutsideScope throws -> fail closed with 0 transport calls.
        val daoScopePurgeFail = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-under-scope-purge-failure",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 1_000L,
                    scanScope = "scope-B",
                    consentEpoch = 1L,
                ),
            ),
            failPurgeOutsideScope = true,
        )
        val deliveredScopePurgeFail = CopyOnWriteArrayList<String>()
        val queueScopePurgeFail = newQueue(
            mockBatchApi { batch ->
                deliveredScopePurgeFail += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoScopePurgeFail,
            mockSettings(
                AtomicReference("child-B"),
                AtomicReference("device-B"),
                AtomicReference("gen-B"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-B")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(false, 1L)),
            ),
            mockConsent(epoch = AtomicLong(1L)),
            nowMs = nowMs,
        )
        queueScopePurgeFail.flush()
        assertTrue("purgeOutsideScope failure must fail closed with 0 transport calls", deliveredScopePurgeFail.isEmpty())

        // Case 4: DAO TTL purge throws -> fail closed with 0 transport calls.
        val daoTtlPurgeFail = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-under-ttl-purge-failure",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 1_000L,
                    scanScope = "scope-B",
                    consentEpoch = 1L,
                ),
            ),
            failPurge = true,
        )
        val deliveredTtlPurgeFail = CopyOnWriteArrayList<String>()
        val queueTtlPurgeFail = newQueue(
            mockBatchApi { batch ->
                deliveredTtlPurgeFail += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoTtlPurgeFail,
            mockSettings(
                AtomicReference("child-B"),
                AtomicReference("device-B"),
                AtomicReference("gen-B"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-B")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(false, 1L)),
            ),
            mockConsent(epoch = AtomicLong(1L)),
            nowMs = nowMs,
        )
        queueTtlPurgeFail.flush()
        assertTrue("TTL purge failure must fail closed with 0 transport calls", deliveredTtlPurgeFail.isEmpty())

        // Case 5: Cold start mid-transition (childId present, deviceId absent while scanScope cache is null) -> 0 sends & purges.
        val daoMidTransition = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-cold-start-mid-transition",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 1_000L,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val deliveredMidTransition = CopyOnWriteArrayList<String>()
        val queueMidTransition = newQueue(
            mockBatchApi { batch ->
                deliveredMidTransition += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoMidTransition,
            mockSettings(
                AtomicReference("child-B"),
                AtomicReference(null),
                AtomicReference("gen-mid"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(false, 1L)),
            ),
            mockConsent(epoch = AtomicLong(1L)),
            nowMs = nowMs,
        )
        queueMidTransition.flush()
        assertTrue("cold start mid-transition must send 0 rows", deliveredMidTransition.isEmpty())
        assertTrue("cold start mid-transition must purge orphaned rows", daoMidTransition.rows().isEmpty())
    }

    @Test
    fun `legacy KEY_SCAN_SCOPE compare-and-set mints only for unchanged pairing with absent key and rejects concurrent swap`() {
        // Unchanged legacy pairing with absent KEY_SCAN_SCOPE -> mints candidate.
        assertEquals(
            "candidate-uuid",
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-A",
                currentChildId = "child-A",
                currentEnrollmentKey = "ek-A",
                currentScanScope = null,
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
        // Legacy pairing with null enrollmentKey still matches null expectedEnrollmentKey.
        assertEquals(
            "candidate-uuid",
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-A",
                currentChildId = "child-A",
                currentEnrollmentKey = null,
                currentScanScope = "",
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = null,
                candidateScope = "candidate-uuid",
            ),
        )
        // Concurrent pairing swap to device B -> must return null and never overwrite B's scope.
        assertNull(
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-B",
                currentChildId = "child-A",
                currentEnrollmentKey = "ek-A",
                currentScanScope = null,
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
        assertNull(
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-A",
                currentChildId = "child-B",
                currentEnrollmentKey = "ek-A",
                currentScanScope = null,
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
        assertNull(
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-A",
                currentChildId = "child-A",
                currentEnrollmentKey = "ek-B",
                currentScanScope = null,
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
        // Concurrent reader or savePairing already set KEY_SCAN_SCOPE -> must return null.
        assertNull(
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = "dev-A",
                currentChildId = "child-A",
                currentEnrollmentKey = "ek-A",
                currentScanScope = "scope-B-already-set",
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
        // Unpair cleared deviceId/childId -> must return null.
        assertNull(
            AgentSettings.applyLegacyScanScopeCas(
                currentDeviceId = null,
                currentChildId = null,
                currentEnrollmentKey = null,
                currentScanScope = null,
                expectedDeviceId = "dev-A",
                expectedChildId = "child-A",
                expectedEnrollmentKey = "ek-A",
                candidateScope = "candidate-uuid",
            ),
        )
    }

    @Test
    fun `persisted consent controls fail closed on delayed or failed persistence, opposite completion order, and withdrawal cleanup`() = runBlocking {
        val nowMs = 1_700_000_000_000L

        // 1. Delayed/failed saveConsentState: in-memory epoch advanced to 2, disk still at 1 -> fail closed (0 sends, enqueue false).
        val daoDelayed = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-epoch-1",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val delayedSent = CopyOnWriteArrayList<String>()
        val queueDelayed = newQueue(
            mockBatchApi { batch ->
                delayedSent += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoDelayed,
            mockSettings(
                AtomicReference("child-A"),
                AtomicReference("device-A"),
                AtomicReference("gen-A"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L)),
            ),
            mockConsent(paused = AtomicBoolean(false), epoch = AtomicLong(2L)),
            nowMs = nowMs,
        )
        assertFalse("delayed persistence mismatch must reject enqueue", queueDelayed.enqueueDurable("whatsapp", "Peer", "new", nowMs = nowMs, occurrenceId = "dp-1"))
        queueDelayed.flush()
        assertTrue("delayed persistence mismatch must send 0 rows", delayedSent.isEmpty())

        // 2. Opposite completion order: memory says unpaused at epoch 2, disk still says paused=true at epoch 2 -> fail closed (0 sends).
        val daoOpposite = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-epoch-2",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 2L,
                ),
            ),
        )
        val oppositeSent = CopyOnWriteArrayList<String>()
        val queueOpposite = newQueue(
            mockBatchApi { batch ->
                oppositeSent += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoOpposite,
            mockSettings(
                AtomicReference("child-A"),
                AtomicReference("device-A"),
                AtomicReference("gen-A"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(paused = true, pauseEpoch = 2L)),
            ),
            mockConsent(paused = AtomicBoolean(false), epoch = AtomicLong(2L)),
            nowMs = nowMs,
        )
        assertFalse("persisted paused=true must reject enqueue", queueOpposite.enqueueDurable("whatsapp", "Peer", "new", nowMs = nowMs, occurrenceId = "op-1"))
        queueOpposite.flush()
        assertTrue("persisted paused=true must send 0 rows", oppositeSent.isEmpty())

        // 3. PersistedConsentRead.ReadFailed -> fail closed with 0 sends and preserve rows.
        val daoConsentReadFail = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-consent-read-fail",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 2L,
                ),
            ),
        )
        val readFailSent = CopyOnWriteArrayList<String>()
        val queueConsentReadFail = newQueue(
            mockBatchApi { batch ->
                readFailSent += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoConsentReadFail,
            mockSettings(
                AtomicReference("child-A"),
                AtomicReference("device-A"),
                AtomicReference("gen-A"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                AtomicReference(AgentSettings.PersistedConsentRead.ReadFailed),
            ),
            mockConsent(paused = AtomicBoolean(false), epoch = AtomicLong(2L)),
            nowMs = nowMs,
        )
        assertFalse(queueConsentReadFail.enqueueDurable("whatsapp", "Peer", "new", nowMs = nowMs, occurrenceId = "cr-1"))
        queueConsentReadFail.flush()
        assertTrue("PersistedConsentRead.ReadFailed must send 0 rows", readFailSent.isEmpty())
        assertEquals("PersistedConsentRead.ReadFailed must not delete rows", 1, daoConsentReadFail.rows().size)

        // 4. Live withdrawal purges queued rows under mutex even when saveConsentState failed (disk still unpaused).
        val daoWithdraw = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "row-before-withdraw",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val paused = AtomicBoolean(false)
        val epoch = AtomicLong(1L)
        val consentListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()
        val cleanupJob = CompletableDeferred<Job>()
        newQueue(
            mockBatchApi { batch -> SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) }) },
            daoWithdraw,
            mockSettings(
                AtomicReference("child-A"),
                AtomicReference("device-A"),
                AtomicReference("gen-A"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                // Disk write failed -> still reports old unpaused state.
                AtomicReference(AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L)),
            ),
            mockConsent(paused = paused, epoch = epoch, listeners = consentListeners),
            nowMs = nowMs,
        ).also {
            it.onCleanupJobLaunched = { job -> cleanupJob.complete(job) }
        }
        paused.set(true)
        epoch.set(2L)
        consentListeners.forEach { it(true) }
        withTimeout(2_000) { cleanupJob.await().join() }
        assertTrue("live withdrawal must purge queued rows even if persistence write failed", daoWithdraw.rows().isEmpty())

        // 5. Interrupted withdrawal + re-grant across restart: pre-withdrawal row (epoch 1) cannot upload under epoch 2.
        val daoRestart = InMemorySqlPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "pre-withdrawal-epoch-1",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs,
                    scanScope = "scope-A",
                    consentEpoch = 1L,
                ),
            ),
        )
        val restartSent = CopyOnWriteArrayList<String>()
        val queueRestart = newQueue(
            mockBatchApi { batch ->
                restartSent += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            daoRestart,
            mockSettings(
                AtomicReference("child-A"),
                AtomicReference("device-A"),
                AtomicReference("gen-A"),
                AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
                AtomicReference(AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 2L)),
            ),
            mockConsent(paused = AtomicBoolean(false), epoch = AtomicLong(2L)),
            nowMs = nowMs,
        )
        assertTrue(queueRestart.enqueueDurable("whatsapp", "Peer", "post-regrant-epoch-2", nowMs = nowMs, occurrenceId = "regrant-2"))
        queueRestart.flush()
        assertEquals("only epoch-2 row may upload after re-grant; equal-timestamp epoch-1 row must be purged", listOf("post-regrant-epoch-2"), restartSent.toList())
        assertTrue(daoRestart.rows().isEmpty())
    }

    @Test
    fun `identical occurrence and content after enrollment switch are not suppressed by prior enrollment dedupe state`() = runBlocking {
        val sameTs = 1_700_000_000_000L
        val dao = InMemorySqlPendingScanDao()

        val currentChild = AtomicReference<String?>("child-A")
        val currentDevice = AtomicReference<String?>("device-A")
        val pairingGen = AtomicReference<String?>("gen-A")
        val scopeRead = AtomicReference<AgentSettings.ScanScopeRead>(AgentSettings.ScanScopeRead.Value("scope-A"))
        val persistedConsent = AtomicReference<AgentSettings.PersistedConsentRead>(
            AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L),
        )
        val settings = mockSettings(currentChild, currentDevice, pairingGen, scopeRead, persistedConsent)
        val consent = mockConsent(epoch = AtomicLong(1L))

        val delivered = CopyOnWriteArrayList<Pair<String, String>>()
        val queue = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settings,
            consent,
            nowMs = sameTs,
        )

        // Enqueue and deliver under Enrollment A.
        assertTrue(queue.enqueueDurable("whatsapp", "Shared Peer", "identical message", nowMs = sameTs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "occ-shared"))
        queue.flush()
        assertEquals(listOf("child-A" to "identical message"), delivered.toList())
        delivered.clear()

        // Switch to Enrollment B WITHOUT firing any pairing listener -> scope-bound dedupe must still admit B's identical capture.
        currentChild.set("child-B")
        currentDevice.set("device-B")
        pairingGen.set("gen-B")
        scopeRead.set(AgentSettings.ScanScopeRead.Value("scope-B"))

        assertTrue(queue.enqueueDurable("whatsapp", "Shared Peer", "identical message", nowMs = sameTs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "occ-shared"))
        queue.flush()
        assertEquals(
            "identical occurrence/content under enrollment B must not be suppressed by enrollment A's dedupe state",
            listOf("child-B" to "identical message"),
            delivered.toList(),
        )
        assertTrue(dao.rows().isEmpty())
    }

    @Test
    fun `unchanged enrollment offline retry survives outage and process restart and delivers once on recovery`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val dao = InMemorySqlPendingScanDao()
        val settings = mockSettings(
            AtomicReference("child-A"),
            AtomicReference("device-A"),
            AtomicReference("gen-A"),
            AtomicReference(AgentSettings.ScanScopeRead.Value("scope-A")),
            AtomicReference(AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = 1L)),
        )
        val consent = mockConsent(epoch = AtomicLong(1L))

        // Process 1: capture during outage and attempt flush (fails transiently).
        val process1Queue = newQueue(
            mockBatchApi { throw IOException("offline outage") },
            dao,
            settings,
            consent,
            nowMs = nowMs,
        )
        assertTrue(process1Queue.enqueueDurable("whatsapp", "Peer A", "offline-important-msg", nowMs = nowMs, source = ScanQueuePolicy.SOURCE_NOTIFICATION, occurrenceId = "occ-offline"))
        process1Queue.flush()
        assertEquals(1, dao.rows().size)
        assertEquals(0, dao.rows().single().attempts)

        // Process 2 (after restart, same persisted scope & consent epoch): outage recovers -> delivers once.
        val delivered = CopyOnWriteArrayList<Pair<String, String>>()
        val process2Queue = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settings,
            consent,
            nowMs = nowMs + 60_000L,
        )
        process2Queue.flush()
        assertEquals(listOf("child-A" to "offline-important-msg"), delivered.toList())
        assertTrue(dao.rows().isEmpty())
    }

    @Test
    fun `scanScope and consentEpoch never appear in wire DTOs or SocialScanQueue logs`() {
        val scanDtoFields = SocialScanDto::class.java.declaredFields.map { it.name }.toSet()
        val batchDtoFields = SocialScanBatchDto::class.java.declaredFields.map { it.name }.toSet()
        assertFalse("SocialScanDto must never carry scanScope", scanDtoFields.any { it.contains("scope", ignoreCase = true) })
        assertFalse("SocialScanDto must never carry consentEpoch", scanDtoFields.any { it.contains("epoch", ignoreCase = true) })
        assertFalse("SocialScanBatchDto must never carry scanScope", batchDtoFields.any { it.contains("scope", ignoreCase = true) })
        assertFalse("SocialScanBatchDto must never carry consentEpoch", batchDtoFields.any { it.contains("epoch", ignoreCase = true) })

        val queueSource = resolveSourceFile("app/src/main/java/com/familyshield/agent/social/SocialScanQueue.kt").readText()
        val logLines = queueSource.lineSequence().filter { it.contains("Log.") }.toList()
        assertTrue(
            "SocialScanQueue must never log scanScope or consentEpoch",
            logLines.none { it.contains("scanScope") || it.contains("activeScope") || it.contains("consentEpoch") },
        )
    }

    private fun mockSettings(
        childId: AtomicReference<String?>,
        deviceId: AtomicReference<String?>,
        pairingGen: AtomicReference<String?>,
        scopeRead: AtomicReference<AgentSettings.ScanScopeRead>,
        persistedConsent: AtomicReference<AgentSettings.PersistedConsentRead>,
        listeners: CopyOnWriteArrayList<(String?, String?) -> Unit> = CopyOnWriteArrayList(),
    ): AgentSettings = Mockito.mock(
        AgentSettings::class.java,
        Mockito.withSettings().defaultAnswer { inv ->
            when (inv.method.name) {
                "childId" -> childId.get()
                "deviceId" -> deviceId.get()
                "pairingGenerationSync" -> pairingGen.get()
                "scanScopeSync" -> (scopeRead.get() as? AgentSettings.ScanScopeRead.Value)?.scope
                "readScanScope" -> scopeRead.get()
                "readPersistedConsent" -> persistedConsent.get()
                "addPairingListener" -> {
                    @Suppress("UNCHECKED_CAST")
                    listeners += inv.getArgument<(String?, String?) -> Unit>(0)
                    null
                }
                else -> Mockito.RETURNS_DEFAULTS.answer(inv)
            }
        },
    )

    private fun mockConsent(
        paused: AtomicBoolean = AtomicBoolean(false),
        epoch: AtomicLong = AtomicLong(1L),
        resumedAt: AtomicLong = AtomicLong(0L),
        listeners: CopyOnWriteArrayList<(Boolean) -> Unit> = CopyOnWriteArrayList(),
    ): ConsentState = Mockito.mock(
        ConsentState::class.java,
        Mockito.withSettings().defaultAnswer { inv ->
            when (inv.method.name) {
                "isPaused" -> paused.get()
                "pauseEpoch" -> epoch.get()
                "resumedAtMs" -> resumedAt.get()
                "addListener" -> {
                    @Suppress("UNCHECKED_CAST")
                    listeners += inv.getArgument<(Boolean) -> Unit>(0)
                    null
                }
                else -> Mockito.RETURNS_DEFAULTS.answer(inv)
            }
        },
    )

    private fun newQueue(
        api: ApiService,
        dao: PendingScanDao,
        settings: AgentSettings,
        consent: ConsentState,
        nowMs: Long,
    ): SocialScanQueue = SocialScanQueue(
        api,
        settings,
        Mockito.mock(RuleRepository::class.java),
        dao,
        Mockito.mock(Context::class.java),
        consent,
    ).also {
        it.wallClock = { nowMs }
        it.retryScheduler = {}
        it.retryCanceller = {}
    }

    private fun mockBatchApi(
        handler: (SocialScanBatchDto) -> SocialScanBatchResultDto,
    ): ApiService = Mockito.mock(
        ApiService::class.java,
        Mockito.withSettings().defaultAnswer { inv ->
            if (inv.method.name != "postSocialScanBatch") {
                throw UnsupportedOperationException(inv.method.name)
            }
            handler(inv.getArgument(0))
        },
    )

    private fun resolveSourceFile(relativePath: String): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relativePath)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        error("Could not locate $relativePath from ${System.getProperty("user.dir")}")
    }

    private class InMemorySqlPendingScanDao(
        initialRows: List<PendingScanEntity> = emptyList(),
        private val gateFirstInsert: CompletableDeferred<Unit>? = null,
        private val firstInsertEntered: CompletableDeferred<Unit>? = null,
        private val failPurge: Boolean = false,
        private val failPurgeOutsideScope: Boolean = false,
    ) : PendingScanDao {
        private val data = Collections.synchronizedList(initialRows.toMutableList())
        private val markers = Collections.synchronizedSet(HashSet<Pair<String, String>>())
        private var nextId = (initialRows.maxOfOrNull { it.id } ?: 0L) + 1L
        private val gated = AtomicBoolean(false)

        override suspend fun insert(scan: PendingScanEntity): Long {
            if (gateFirstInsert != null && gated.compareAndSet(false, true)) {
                firstInsertEntered?.complete(Unit)
                gateFirstInsert.await()
            }
            return synchronized(data) {
                val id = nextId++
                data += scan.copy(id = id)
                id
            }
        }

        override suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long =
            if (markers.add(marker.stage to marker.occurrenceId)) 1L else -1L

        override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}

        override suspend fun oldest(limit: Int): List<PendingScanEntity> =
            synchronized(data) { data.sortedBy { it.createdAt }.take(limit) }

        override suspend fun oldestForScope(scanScope: String, consentEpoch: Long, limit: Int): List<PendingScanEntity> =
            synchronized(data) {
                data.filter { it.scanScope == scanScope && it.consentEpoch == consentEpoch }
                    .sortedBy { it.createdAt }
                    .take(limit)
            }

        override suspend fun delete(id: Long) {
            synchronized(data) { data.removeAll { it.id == id } }
        }

        override suspend fun bumpAttempts(id: Long) {
            synchronized(data) {
                val idx = data.indexOfFirst { it.id == id }
                if (idx >= 0) data[idx] = data[idx].copy(attempts = data[idx].attempts + 1)
            }
        }

        override suspend fun count(): Int = synchronized(data) { data.size }

        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int {
            if (failPurge) throw IOException("synthetic purge failure")
            return synchronized(data) {
                val before = data.size
                data.removeAll { it.createdAt < olderThanMs || it.attempts >= maxAttempts }
                before - data.size
            }
        }

        override suspend fun purgeOutsideScope(scanScope: String, consentEpoch: Long): Int {
            if (failPurgeOutsideScope) throw IOException("synthetic purgeOutsideScope failure")
            return synchronized(data) {
                val before = data.size
                data.removeAll { it.scanScope != scanScope || it.consentEpoch != consentEpoch }
                before - data.size
            }
        }

        fun rows(): List<PendingScanEntity> = synchronized(data) { data.toList() }
    }
}
