package com.familyshield.agent

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialContextUploadResultDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.social.Direction
import com.familyshield.agent.social.MessageContextBuffer
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.SocialScanQueue
import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito
import retrofit2.HttpException
import retrofit2.Response

/**
 * Queue-level synthetic tests for pending social scan outage retention, bounded backoff,
 * anti-starvation backlog draining, and consent-revocation / unpair cleanup precedence.
 *
 * Uses the real [SocialScanQueue], [com.familyshield.agent.social.ScanBatchSender], and
 * [ScanQueuePolicy] with a fake [PendingScanDao] executing the exact Room SQL retention rules
 * (`attempts = attempts + 1`, `createdAt < olderThanMs || attempts >= maxAttempts`).
 *
 * Mutants:
 * - Restoring `dao.bumpAttempts(row.id)` on `outcome.failed` fails the 8-outage survival test.
 * - Dropping `shouldScheduleFollowUp` leaves rows 51..55 stranded without scheduling follow-up.
 * - Keeping rows on `childId == null || deviceId == null` or skipping `consent.isPaused()`
 *   fails the consent-revocation and unpair cleanup tests.
 */
class SocialScanOutageRetentionTest {

    @Test
    fun `five-minute-old row survives eight consecutive transient failures across all four outage modes and delivers on recovery`() = runBlocking {
        val modes = listOf(
            "io_error" to { _: SocialScanBatchDto -> throw IOException("synthetic offline") },
            "http_503" to { _: SocialScanBatchDto ->
                throw HttpException(Response.error<SocialScanBatchResultDto>(503, """{"error":"unavailable"}""".toResponseBody(null)))
            },
            "http_429" to { _: SocialScanBatchDto ->
                throw HttpException(Response.error<SocialScanBatchResultDto>(429, """{"error":"rate_limited"}""".toResponseBody(null)))
            },
            "mismatched_reply_count" to { _: SocialScanBatchDto ->
                SocialScanBatchResultDto(emptyList())
            },
        )

        for ((label, failHandler) in modes) {
            val nowMs = 1_700_000_000_000L
            val fiveMinAgo = nowMs - 5L * 60_000L
            val dao = SqlParityPendingScanDao(
                initialRows = listOf(
                    PendingScanEntity(
                        id = 1L,
                        app = "whatsapp",
                        contact = "Synthetic Peer",
                        text = "synthetic outage fixture ($label)",
                        source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                        createdAt = fiveMinAgo,
                        scanScope = DEFAULT_SCOPE,
                        consentEpoch = DEFAULT_CONSENT_EPOCH,
                    ),
                ),
            )
            val attempt = AtomicInteger(0)
            val delivered = mutableListOf<String>()
            val api = mockBatchApi { batch ->
                if (attempt.getAndIncrement() < ScanQueuePolicy.MAX_ATTEMPTS) {
                    failHandler(batch)
                } else {
                    delivered += batch.items.map { it.text }
                    SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
                }
            }
            val retriesScheduled = AtomicInteger(0)
            val queue = newQueue(api, dao, nowMs = nowMs).also {
                it.retryScheduler = { retriesScheduled.incrementAndGet() }
            }

            // 8 consecutive transient failures (equals ScanQueuePolicy.MAX_ATTEMPTS).
            repeat(ScanQueuePolicy.MAX_ATTEMPTS) {
                queue.flush()
            }
            assertEquals("$label: row must still be queued after ${ScanQueuePolicy.MAX_ATTEMPTS} transient failures", 1, dao.rows().size)
            assertEquals("$label: permanent rejection counter must remain 0 after transient failures", 0, dao.rows().single().attempts)
            assertEquals("$label: retry must be scheduled after each outage flush", ScanQueuePolicy.MAX_ATTEMPTS, retriesScheduled.get())

            // 9th flush: outage resolved -> row delivers once and is deleted with no further retry.
            queue.flush()
            assertEquals("$label: row must be delivered on recovery flush", listOf("synthetic outage fixture ($label)"), delivered)
            assertTrue("$label: queue must be empty after delivery", dao.rows().isEmpty())
            assertEquals("$label: no extra retry once queue is drained", ScanQueuePolicy.MAX_ATTEMPTS, retriesScheduled.get())
        }
    }

    @Test
    fun `permanent 400 and explicit rejected items still count down and purge at MAX_ATTEMPTS without retry spin`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val fiveMinAgo = nowMs - 5L * 60_000L

        // Case 1: whole-request HTTP 400 permanent rejection.
        val dao400 = SqlParityPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "poison 400",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = fiveMinAgo,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                ),
            ),
        )
        val calls400 = AtomicInteger(0)
        val retries400 = AtomicInteger(0)
        val queue400 = newQueue(
            mockBatchApi {
                calls400.incrementAndGet()
                throw HttpException(Response.error<SocialScanBatchResultDto>(400, """{"error":"bad_payload"}""".toResponseBody(null)))
            },
            dao400,
            nowMs = nowMs,
        ).also { it.retryScheduler = { retries400.incrementAndGet() } }
        repeat(ScanQueuePolicy.MAX_ATTEMPTS) { queue400.flush() }
        assertEquals(ScanQueuePolicy.MAX_ATTEMPTS, dao400.rows().single().attempts)
        assertEquals("poison-only 400 queue must not spin retries", 0, retries400.get())
        queue400.flush()
        assertTrue("HTTP 400 poison row must be purged once attempts reaches MAX_ATTEMPTS", dao400.rows().isEmpty())
        assertEquals("purged 400 row must not be sent again", ScanQueuePolicy.MAX_ATTEMPTS, calls400.get())

        // Case 2: per-item ok=false rejection without immediate-drop reason.
        val daoReject = SqlParityPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "poison item reject",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = fiveMinAgo,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                ),
            ),
        )
        val retriesReject = AtomicInteger(0)
        val queueReject = newQueue(
            mockBatchApi { batch ->
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = false, reason = "invalid_payload") })
            },
            daoReject,
            nowMs = nowMs,
        ).also { it.retryScheduler = { retriesReject.incrementAndGet() } }
        repeat(ScanQueuePolicy.MAX_ATTEMPTS) { queueReject.flush() }
        assertEquals(ScanQueuePolicy.MAX_ATTEMPTS, daoReject.rows().single().attempts)
        assertEquals("poison-only rejected queue must not spin retries", 0, retriesReject.get())
        queueReject.flush()
        assertTrue("rejected item must be purged once attempts reaches MAX_ATTEMPTS", daoReject.rows().isEmpty())
    }

    @Test
    fun `rows older than 48h MAX_AGE_MS are purged even with zero permanent rejection attempts`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val expiredAt = nowMs - ScanQueuePolicy.MAX_AGE_MS - 60_000L
        val dao = SqlParityPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "stale row",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = expiredAt,
                    attempts = 0,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                ),
            ),
        )
        val posts = AtomicInteger(0)
        val queue = newQueue(
            mockBatchApi { batch ->
                posts.incrementAndGet()
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            nowMs = nowMs,
        )
        queue.flush()
        assertEquals("expired row must never be posted", 0, posts.get())
        assertTrue("expired row must be purged", dao.rows().isEmpty())
    }

    @Test
    fun `transient backoff is bounded and multi-chunk flush stops probing on first transient failure`() = runBlocking {
        // Pure backoff policy checks.
        assertEquals(500L, ScanQueuePolicy.transientFlushDelayMs(500L, 0))
        assertEquals(2_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 1))
        assertEquals(3_000L, ScanQueuePolicy.transientFlushDelayMs(3_000L, 1))
        assertEquals(4_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 2))
        assertEquals(8_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 3))
        assertEquals(16_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 4))
        assertEquals(32_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 5))
        assertEquals(60_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 6))
        assertEquals(60_000L, ScanQueuePolicy.transientFlushDelayMs(500L, 50))

        // 18 queued rows = 3 chunks of 6. On chunk 1 HTTP 503, flush makes 1 HTTP call (not 3),
        // retains all 18 rows with attempts == 0, and schedules a retry.
        val nowMs = 1_700_000_000_000L
        val dao = SqlParityPendingScanDao(
            initialRows = (1..18).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = "msg-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                )
            },
        )
        val httpCalls = AtomicInteger(0)
        val retries = AtomicInteger(0)
        val queue = newQueue(
            mockBatchApi {
                httpCalls.incrementAndGet()
                throw HttpException(Response.error<SocialScanBatchResultDto>(503, """{"error":"down"}""".toResponseBody(null)))
            },
            dao,
            nowMs = nowMs,
        ).also { it.retryScheduler = { retries.incrementAndGet() } }

        queue.flush()
        assertEquals("outage flush must stop after first failing chunk instead of probing all 3 chunks", 1, httpCalls.get())
        assertEquals("all 18 rows stay queued", 18, dao.rows().size)
        assertTrue("no row burned attempts during transient 503", dao.rows().all { it.attempts == 0 })
        assertEquals(1, retries.get())
    }

    @Test
    fun `poison chunk never starves newer valid rows and recovery drains backlog beyond BATCH_SIZE without 15m wait`() = runBlocking {
        val nowMs = 1_700_000_000_000L

        // Case 1: 6 permanent-400 poison rows followed by 6 newer valid rows in the same flush.
        val mixedDao = SqlParityPendingScanDao(
            initialRows = (1..12).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = if (i <= 6) "poison-$i" else "valid-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                )
            },
        )
        val deliveredValid = mutableListOf<String>()
        val mixedQueue = newQueue(
            mockBatchApi { batch ->
                if (batch.items.first().text.startsWith("poison-")) {
                    throw HttpException(Response.error<SocialScanBatchResultDto>(400, """{"error":"bad"}""".toResponseBody(null)))
                }
                deliveredValid += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            mixedDao,
            nowMs = nowMs,
        )
        mixedQueue.flush()
        assertEquals((7..12).map { "valid-$it" }, deliveredValid)
        assertEquals(6, mixedDao.rows().size)
        assertTrue(mixedDao.rows().all { it.text.startsWith("poison-") && it.attempts == 1 })

        // Case 2: 55 valid rows (> BATCH_SIZE = 50). Recovery flush 1 delivers oldest 50 and triggers
        // follow-up drain (`shouldScheduleFollowUp == true`); flush 2 delivers the 5 newer rows.
        val backlogDao = SqlParityPendingScanDao(
            initialRows = (1..55).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = "backlog-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 120_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                )
            },
        )
        val deliveredBacklog = mutableListOf<String>()
        val followUps = AtomicInteger(0)
        val backlogQueue = newQueue(
            mockBatchApi { batch ->
                deliveredBacklog += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            backlogDao,
            nowMs = nowMs,
        ).also { it.retryScheduler = { followUps.incrementAndGet() } }

        backlogQueue.flush()
        assertEquals(50, deliveredBacklog.size)
        assertEquals(5, backlogDao.rows().size)
        assertEquals("remaining 5 newer rows must schedule immediate follow-up drain", 1, followUps.get())

        backlogQueue.flush()
        assertEquals(55, deliveredBacklog.size)
        assertEquals("backlog-55", deliveredBacklog.last())
        assertTrue(backlogDao.rows().isEmpty())
        assertEquals("no follow-up scheduled after backlog drains completely", 1, followUps.get())
    }

    @Test
    fun `pending queue capacity is bounded at MAX_PENDING_ROWS and evicts oldest rows to protect newer items`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val dao = SqlParityPendingScanDao(
            initialRows = (1..ScanQueuePolicy.MAX_PENDING_ROWS).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = "old-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 100_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                )
            },
        )
        val queue = newQueue(
            mockBatchApi { throw IOException("offline") },
            dao,
            nowMs = nowMs,
        )

        assertTrue(
            queue.enqueueDurable(
                app = "whatsapp",
                contact = "Peer",
                text = "brand-new-urgent",
                nowMs = nowMs,
                source = ScanQueuePolicy.SOURCE_SCREEN,
                occurrenceId = "new-1",
            ),
        )
        assertEquals(ScanQueuePolicy.MAX_PENDING_ROWS, dao.rows().size)
        assertFalse("oldest row must be evicted when capacity is exceeded", dao.rows().any { it.text == "old-1" })
        assertTrue("newest capture must be retained", dao.rows().any { it.text == "brand-new-urgent" })
    }

    @Test
    fun `consent revocation purges queued outage rows immediately, blocks enqueue, handles 428, and blocks pre-regrant upload`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val dao = SqlParityPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Peer",
                    text = "queued during outage before revocation",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = 0L,
                ),
            ),
        )
        val posts = AtomicInteger(0)
        val cancellations = AtomicInteger(0)
        val pausedFlag = AtomicBoolean(false)
        val pauseEpoch = AtomicLong(0L)
        val resumedAt = AtomicLong(0L)
        val consentListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()

        val consent = Mockito.mock(
            ConsentState::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "isPaused" -> pausedFlag.get()
                    "pauseEpoch" -> pauseEpoch.get()
                    "resumedAtMs" -> resumedAt.get()
                    "addListener" -> {
                        @Suppress("UNCHECKED_CAST")
                        consentListeners += inv.getArgument<(Boolean) -> Unit>(0)
                        null
                    }
                    "onPollStatus" -> {
                        if (inv.getArgument<Int>(0) == ConsentPolicy.HTTP_PRECONDITION_REQUIRED) {
                            pausedFlag.set(true)
                            pauseEpoch.incrementAndGet()
                        }
                        null
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child-outage"
                    "deviceId" -> "device-outage"
                    "pairingGenerationSync" -> "gen-default"
                    "scanScopeSync" -> DEFAULT_SCOPE
                    "readScanScope" -> AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE)
                    "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                    "addPairingListener" -> null
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

        val cleanupJob = CompletableDeferred<Job>()
        val queue = newQueue(
            mockBatchApi { batch ->
                posts.incrementAndGet()
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            consentOverride = consent,
            settingsOverride = settings,
            nowMs = nowMs,
        ).also {
            it.retryCanceller = { cancellations.incrementAndGet() }
            it.onCleanupJobLaunched = { job -> cleanupJob.complete(job) }
        }

        // 1. Live consent revocation listener immediately purges queued outage rows and cancels retry.
        pausedFlag.set(true)
        pauseEpoch.incrementAndGet()
        consentListeners.forEach { it(true) }
        withTimeout(2_000) { cleanupJob.await().join() }
        assertTrue("consent revocation must purge queued rows", dao.rows().isEmpty())
        assertTrue("consent revocation must cancel pending retry", cancellations.get() >= 1)

        // 2. While paused, enqueueDurable refuses admission and flush sends zero POSTs even if rows exist.
        assertFalse(
            "enqueueDurable must refuse admission while consent is paused",
            queue.enqueueDurable("whatsapp", "Peer", "during pause", nowMs = nowMs, source = ScanQueuePolicy.SOURCE_SCREEN, occurrenceId = "p-1"),
        )
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Peer",
                text = "pre-existing row while paused",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs - 10_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = pauseEpoch.get(),
            ),
        )
        queue.flush()
        assertEquals("paused flush must never POST", 0, posts.get())
        assertTrue("paused flush must purge queued rows", dao.rows().isEmpty())

        // 3. Process-restart / re-grant boundary: row created BEFORE resumedAtMs is purged with zero POSTs,
        // while a fresh row created AFTER resumedAtMs delivers normally.
        pausedFlag.set(false)
        resumedAt.set(nowMs)
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Peer",
                text = "pre-revocation leftover",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs - 5_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = pauseEpoch.get(),
            ),
        )
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Peer",
                text = "post-regrant fresh",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs + 1_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = pauseEpoch.get(),
            ),
        )
        val deliveredAfterRegrant = mutableListOf<String>()
        val postRegrantQueue = newQueue(
            mockBatchApi { batch ->
                deliveredAfterRegrant += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            consentOverride = consent,
            settingsOverride = settings,
            nowMs = nowMs + 2_000L,
        )
        postRegrantQueue.flush()
        assertEquals(listOf("post-regrant fresh"), deliveredAfterRegrant)
        assertTrue(dao.rows().isEmpty())

        // 4. HTTP 428 during flush notifies ConsentState and immediately purges remaining rows.
        pausedFlag.set(false)
        resumedAt.set(0L)
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Peer",
                text = "triggers 428",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs + 3_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = pauseEpoch.get(),
            ),
        )
        val queue428 = newQueue(
            mockBatchApi {
                throw HttpException(Response.error<SocialScanBatchResultDto>(428, """{"error":"consent_required"}""".toResponseBody(null)))
            },
            dao,
            consentOverride = consent,
            settingsOverride = settings,
            nowMs = nowMs + 4_000L,
        )
        queue428.flush()
        assertTrue("HTTP 428 must flip ConsentState paused", pausedFlag.get())
        assertTrue("HTTP 428 must purge queued rows", dao.rows().isEmpty())
    }

    @Test
    fun `unpair and re-pair purge prior child outage rows and AgentSettings persists the boundary`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val dao = SqlParityPendingScanDao(
            initialRows = listOf(
                PendingScanEntity(
                    id = 1L,
                    app = "whatsapp",
                    contact = "Child A Peer",
                    text = "child A outage capture",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L,
                    scanScope = "scope-A",
                    consentEpoch = 0L,
                ),
            ),
        )
        val pairingListeners = CopyOnWriteArrayList<(String?, String?) -> Unit>()
        val currentChild = java.util.concurrent.atomic.AtomicReference<String?>("child-A")
        val currentDevice = java.util.concurrent.atomic.AtomicReference<String?>("device-A")
        val currentScope = java.util.concurrent.atomic.AtomicReference<String?>("scope-A")

        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> currentChild.get()
                    "deviceId" -> currentDevice.get()
                    "pairingGenerationSync" -> currentScope.get() ?: "unpaired"
                    "scanScopeSync" -> currentScope.get()
                    "readScanScope" -> {
                        val s = currentScope.get()
                        if (currentChild.get() != null && currentDevice.get() != null && s != null) {
                            AgentSettings.ScanScopeRead.Value(s)
                        } else {
                            AgentSettings.ScanScopeRead.Unpaired
                        }
                    }
                    "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(false, 0L)
                    "addPairingListener" -> {
                        @Suppress("UNCHECKED_CAST")
                        pairingListeners += inv.getArgument<(String?, String?) -> Unit>(0)
                        null
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

        val posts = AtomicInteger(0)
        val cancellations = AtomicInteger(0)
        val cleanupJob = CompletableDeferred<Job>()
        val queue = newQueue(
            mockBatchApi { batch ->
                posts.incrementAndGet()
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settingsOverride = settings,
            nowMs = nowMs,
        ).also {
            it.retryCanceller = { cancellations.incrementAndGet() }
            it.onCleanupJobLaunched = { job -> cleanupJob.complete(job) }
        }

        // 1. Live unpair fires pairing listener with (null, null) -> purges Child A rows immediately.
        currentChild.set(null)
        currentDevice.set(null)
        currentScope.set(null)
        pairingListeners.forEach { it(null, null) }
        withTimeout(2_000) { cleanupJob.await().join() }
        assertTrue("unpair listener must purge queued rows", dao.rows().isEmpty())
        assertTrue("unpair listener must cancel retries", cancellations.get() >= 1)

        // 2. Unpaired flush must also purge any leftover rows with zero POSTs (never retain for next pairing).
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Child A Peer",
                text = "orphan row while unpaired",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs - 30_000L,
                scanScope = "scope-A",
                consentEpoch = 0L,
            ),
        )
        queue.flush()
        assertEquals("unpaired flush must never POST", 0, posts.get())
        assertTrue("unpaired flush must purge leftover rows", dao.rows().isEmpty())

        // 3. Cross-enrolment process-death guard: Child A row survived on disk, device was re-paired
        // to Child B with a new opaque scanScope, and Child B enqueues a fresh row.
        // Only Child B's row may upload under Child B's identity.
        currentChild.set("child-B")
        currentDevice.set("device-B")
        currentScope.set("scope-B")
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Child A Peer",
                text = "child A leftover",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs - 5_000L,
                scanScope = "scope-A",
                consentEpoch = 0L,
            ),
        )
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Child B Peer",
                text = "child B fresh",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs + 1_000L,
                scanScope = "scope-B",
                consentEpoch = 0L,
            ),
        )
        val deliveredToChildB = mutableListOf<Pair<String, String>>()
        val childBQueue = newQueue(
            mockBatchApi { batch ->
                deliveredToChildB += batch.items.map { it.childId to it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            settingsOverride = settings,
            nowMs = nowMs + 2_000L,
        )
        childBQueue.flush()
        assertEquals(listOf("child-B" to "child B fresh"), deliveredToChildB)
        assertTrue(dao.rows().isEmpty())

        // 4. Wiring check: AgentSettings.clearPairing and savePairing both cancel ScanFlushWorker retry
        // and rotate/remove the separate opaque KEY_SCAN_SCOPE (never delegating to enrollmentKeySync).
        val settingsSource = resolveSourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()
        val clearPairingBody = settingsSource.substringAfter("suspend fun clearPairing()").substringBefore("fun baseUrlSync()")
        val savePairingBody = settingsSource.substringAfter("suspend fun savePairing(").substringBefore("suspend fun clearPairing()")
        val readScanScopeBody = settingsSource.substringAfter("suspend fun readScanScope()").substringBefore("suspend fun readPersistedConsent()")
        assertTrue("clearPairing must cancel ScanFlushWorker retry", clearPairingBody.contains("ScanFlushWorker.cancelRetry(context)"))
        assertTrue("clearPairing must remove KEY_SCAN_SCOPE", clearPairingBody.contains("it.remove(KEY_SCAN_SCOPE)"))
        assertTrue("savePairing must cancel ScanFlushWorker retry", savePairingBody.contains("ScanFlushWorker.cancelRetry(context)"))
        assertTrue("savePairing must persist a fresh opaque KEY_SCAN_SCOPE", savePairingBody.contains("it[KEY_SCAN_SCOPE] = scanScope"))
        assertTrue("readScanScope must use atomic CAS helper for legacy installs", readScanScopeBody.contains("applyLegacyScanScopeCas"))
        assertFalse("readScanScope must never delegate to enrollmentKeySync", readScanScopeBody.contains("enrollmentKeySync"))
    }

    @Test
    fun `multi-request flush stops immediately on initial HTTP 428 with zero later calls, clean state, and allows fresh authorized control`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        val dao = SqlParityPendingScanDao(
            initialRows = (1..12).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = "batch-428-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = 1L,
                )
            },
        )
        val pausedFlag = AtomicBoolean(false)
        val pauseEpoch = AtomicLong(1L)
        val resumedAt = AtomicLong(0L)
        val consent = Mockito.mock(
            ConsentState::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "isPaused" -> pausedFlag.get()
                    "pauseEpoch" -> pauseEpoch.get()
                    "resumedAtMs" -> resumedAt.get()
                    "onPollStatus" -> {
                        if (inv.getArgument<Int>(0) == ConsentPolicy.HTTP_PRECONDITION_REQUIRED) {
                            pausedFlag.set(true)
                            pauseEpoch.incrementAndGet()
                        }
                        null
                    }
                    "addListener" -> null
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child-outage"
                    "deviceId" -> "device-outage"
                    "pairingGenerationSync" -> "gen-default"
                    "scanScopeSync" -> DEFAULT_SCOPE
                    "readScanScope" -> AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE)
                    "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                    "addPairingListener" -> null
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

        val calls = AtomicInteger(0)
        val retriesScheduled = AtomicInteger(0)
        val retriesCancelled = AtomicInteger(0)
        val queue = newQueue(
            mockBatchApi {
                calls.incrementAndGet()
                throw HttpException(Response.error<SocialScanBatchResultDto>(428, """{"error":"consent_required"}""".toResponseBody(null)))
            },
            dao,
            consentOverride = consent,
            settingsOverride = settings,
            nowMs = nowMs,
        ).also {
            it.retryScheduler = { retriesScheduled.incrementAndGet() }
            it.retryCanceller = { retriesCancelled.incrementAndGet() }
        }

        // 12 rows = 2 chunks of 6. Chunk 1 gets 428 -> chunk 2 must NEVER start.
        queue.flush()
        assertEquals("HTTP 428 on chunk 1 must abort flush with zero later requests", 1, calls.get())
        assertTrue("all invalidated rows must be purged", dao.rows().isEmpty())
        assertEquals("must not schedule retry for invalidated consent scope", 0, retriesScheduled.get())
        assertTrue("must cancel pending retry", retriesCancelled.get() >= 1)

        // Fresh authorized control after consent re-grant delivers cleanly.
        pausedFlag.set(false)
        resumedAt.set(nowMs + 10_000L)
        dao.insert(
            PendingScanEntity(
                app = "whatsapp",
                contact = "Peer",
                text = "fresh-after-428",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs + 11_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = pauseEpoch.get(),
            ),
        )
        val delivered = mutableListOf<String>()
        val freshQueue = newQueue(
            mockBatchApi { batch ->
                delivered += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            dao,
            consentOverride = consent,
            settingsOverride = settings,
            nowMs = nowMs + 12_000L,
        )
        freshQueue.flush()
        assertEquals(listOf("fresh-after-428"), delivered)
        assertTrue(dao.rows().isEmpty())
    }

    @Test
    fun `multi-request flush stops between chunks on consent loss, epoch change, unpair, or re-pair and preserves healthy multi-request control`() = runBlocking {
        val nowMs = 1_700_000_000_000L

        // Healthy multi-request control: 12 rows = 2 chunks of 6, stable scope -> 2 calls, all 12 delivered.
        val healthyDao = SqlParityPendingScanDao(
            initialRows = (1..12).map { i ->
                PendingScanEntity(
                    id = i.toLong(),
                    app = "whatsapp",
                    contact = "Peer",
                    text = "healthy-$i",
                    source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                    createdAt = nowMs - 60_000L + i,
                    scanScope = DEFAULT_SCOPE,
                    consentEpoch = DEFAULT_CONSENT_EPOCH,
                )
            },
        )
        val healthyCalls = AtomicInteger(0)
        val healthyDelivered = mutableListOf<String>()
        val healthyQueue = newQueue(
            mockBatchApi { batch ->
                healthyCalls.incrementAndGet()
                healthyDelivered += batch.items.map { it.text }
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
            healthyDao,
            nowMs = nowMs,
        )
        healthyQueue.flush()
        assertEquals("healthy 12-row flush sends 2 chunks", 2, healthyCalls.get())
        assertEquals(12, healthyDelivered.size)
        assertTrue(healthyDao.rows().isEmpty())

        // Four mid-flush scope invalidation scenarios between chunk 1 (rows 1..6) and chunk 2 (rows 7..12):
        for (change in MidFlushChange.values()) {
            val dao = SqlParityPendingScanDao(
                initialRows = (1..12).map { i ->
                    PendingScanEntity(
                        id = i.toLong(),
                        app = "whatsapp",
                        contact = "Peer",
                        text = "${change.name}-$i",
                        source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                        createdAt = nowMs - 60_000L + i,
                        scanScope = "scope-A",
                        consentEpoch = 1L,
                    )
                },
            )
            val pausedFlag = AtomicBoolean(false)
            val pauseEpoch = AtomicLong(1L)
            val resumedAt = AtomicLong(0L)
            val currentChild = java.util.concurrent.atomic.AtomicReference<String?>("child-A")
            val currentDevice = java.util.concurrent.atomic.AtomicReference<String?>("device-A")
            val pairingGen = java.util.concurrent.atomic.AtomicReference<String?>("gen-1")
            val currentScope = java.util.concurrent.atomic.AtomicReference<String?>("scope-A")

            val consent = Mockito.mock(
                ConsentState::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "isPaused" -> pausedFlag.get()
                        "pauseEpoch" -> pauseEpoch.get()
                        "resumedAtMs" -> resumedAt.get()
                        "addListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )
            val settings = Mockito.mock(
                AgentSettings::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "childId" -> currentChild.get()
                        "deviceId" -> currentDevice.get()
                        "pairingGenerationSync" -> pairingGen.get()
                        "scanScopeSync" -> currentScope.get()
                        "readScanScope" -> {
                            val s = currentScope.get()
                            if (currentChild.get() != null && currentDevice.get() != null && s != null) {
                                AgentSettings.ScanScopeRead.Value(s)
                            } else {
                                AgentSettings.ScanScopeRead.Unpaired
                            }
                        }
                        "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                        "addPairingListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )

            val calls = AtomicInteger(0)
            val retriesScheduled = AtomicInteger(0)
            val queue = newQueue(
                mockBatchApi { batch ->
                    val callNum = calls.incrementAndGet()
                    if (callNum == 1) {
                        when (change) {
                            MidFlushChange.CONSENT_REVOKED -> {
                                pausedFlag.set(true)
                                pauseEpoch.incrementAndGet()
                            }
                            MidFlushChange.CONSENT_EPOCH_ROTATED -> {
                                // Fast revoke + re-grant while chunk 1 was in flight.
                                pauseEpoch.incrementAndGet()
                                pausedFlag.set(false)
                                resumedAt.set(nowMs)
                            }
                            MidFlushChange.UNPAIRED -> {
                                currentChild.set(null)
                                currentDevice.set(null)
                                pairingGen.set("gen-2")
                                currentScope.set(null)
                            }
                            MidFlushChange.REPAIRED -> {
                                currentChild.set("child-B")
                                currentDevice.set("device-B")
                                pairingGen.set("gen-2")
                                currentScope.set("scope-B")
                            }
                        }
                    }
                    SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
                },
                dao,
                consentOverride = consent,
                settingsOverride = settings,
                nowMs = nowMs,
            ).also { it.retryScheduler = { retriesScheduled.incrementAndGet() } }

            queue.flush()
            assertEquals("$change: chunk 2 must NEVER start after scope changed during chunk 1", 1, calls.get())
            assertTrue("$change: all invalidated rows must be purged", dao.rows().isEmpty())
            assertEquals("$change: must not schedule retry for invalidated scope", 0, retriesScheduled.get())

            // For active replacement scopes (CONSENT_EPOCH_ROTATED and REPAIRED), verify a fresh
            // authorized capture delivers cleanly under the new scope.
            if (change == MidFlushChange.CONSENT_EPOCH_ROTATED || change == MidFlushChange.REPAIRED) {
                dao.insert(
                    PendingScanEntity(
                        app = "whatsapp",
                        contact = "New Peer",
                        text = "fresh-${change.name}",
                        source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                        createdAt = nowMs + 1_000L,
                        scanScope = requireNotNull(currentScope.get()),
                        consentEpoch = pauseEpoch.get(),
                    ),
                )
                val delivered = mutableListOf<Pair<String, String>>()
                val nextQueue = newQueue(
                    mockBatchApi { batch ->
                        delivered += batch.items.map { it.childId to it.text }
                        SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
                    },
                    dao,
                    consentOverride = consent,
                    settingsOverride = settings,
                    nowMs = nowMs + 2_000L,
                )
                nextQueue.flush()
                val expectedChild = if (change == MidFlushChange.REPAIRED) "child-B" else "child-A"
                assertEquals(listOf(expectedChild to "fresh-${change.name}"), delivered)
                assertTrue(dao.rows().isEmpty())
            }
        }
    }

    @Test
    fun `held staged context dispatch after dequeue sends zero old-scope uploads on pairing rotation or pause-resume and fresh in-scope upload succeeds`() = runBlocking {
        for (mode in listOf("pairing_rotated", "consent_pause_resume")) {
            val nowMs = 1_700_000_000_000L
            val dao = SqlParityPendingScanDao()
            val pausedFlag = AtomicBoolean(false)
            val pauseEpoch = AtomicLong(1L)
            val resumedAt = AtomicLong(0L)
            val currentChild = java.util.concurrent.atomic.AtomicReference<String?>("child-A")
            val currentDevice = java.util.concurrent.atomic.AtomicReference<String?>("device-A")
            val pairingGen = java.util.concurrent.atomic.AtomicReference<String?>("gen-1")
            val currentScope = java.util.concurrent.atomic.AtomicReference<String?>("scope-A")

            val consent = Mockito.mock(
                ConsentState::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "isPaused" -> pausedFlag.get()
                        "pauseEpoch" -> pauseEpoch.get()
                        "resumedAtMs" -> resumedAt.get()
                        "addListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )
            val settings = Mockito.mock(
                AgentSettings::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "childId" -> currentChild.get()
                        "deviceId" -> currentDevice.get()
                        "baseUrlSync" -> "https://api.staging.osratech.com"
                        "isPairedSync" -> currentDevice.get() != null
                        "pairingGenerationSync" -> pairingGen.get()
                        "scanScopeSync" -> currentScope.get()
                        "readScanScope" -> {
                            val s = currentScope.get()
                            if (currentChild.get() != null && currentDevice.get() != null && s != null) {
                                AgentSettings.ScanScopeRead.Value(s)
                            } else {
                                AgentSettings.ScanScopeRead.Unpaired
                            }
                        }
                        "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                        "addPairingListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)

            val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
            val scanReceipt = java.util.concurrent.atomic.AtomicReference("rcpt-old-$mode")
            val api = Mockito.mock(
                ApiService::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "postSocialScanBatch" -> {
                            val batch = inv.getArgument<SocialScanBatchDto>(0)
                            SocialScanBatchResultDto(
                                batch.items.map {
                                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = scanReceipt.get())
                                },
                            )
                        }
                        "postSocialContext" -> {
                            contextUploads += inv.getArgument<SocialContextUploadDto>(0)
                            SocialContextUploadResultDto(ok = true)
                        }
                        else -> throw UnsupportedOperationException(inv.method.name)
                    }
                },
            )

            val queue = SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent).also {
                it.contextEnabled = true
                it.wallClock = { nowMs }
                it.elapsedClock = { 2_000L }
                it.retryScheduler = {}
                it.retryCanceller = {}
            }

            // Establish an open pending post-context window under the initial authorized scope.
            queue.recordContextLine(
                appKey = "whatsapp",
                appPackage = "com.whatsapp",
                sourceIdentity = "peer-1",
                verifiedChatKey = "chat-1",
                direction = Direction.INBOUND,
                occurrenceId = "occ-before-$mode",
                redactedText = "before context",
                consentPaused = false,
                observedAtElapsedMs = 1_000L,
            )
            queue.recordContextLine(
                appKey = "whatsapp",
                appPackage = "com.whatsapp",
                sourceIdentity = "peer-1",
                verifiedChatKey = "chat-1",
                direction = Direction.INBOUND,
                occurrenceId = "occ-flagged-$mode",
                redactedText = "flagged line",
                consentPaused = false,
                observedAtElapsedMs = 1_100L,
            )
            assertTrue(
                queue.enqueueDurable(
                    app = "whatsapp",
                    contact = "Peer",
                    text = "flagged line",
                    nowMs = nowMs - 1_000L,
                    source = ScanQueuePolicy.SOURCE_SCREEN,
                    occurrenceId = "occ-flagged-$mode",
                ),
            )
            queue.flush()
            assertEquals("$mode: initial before-context upload sent in valid scope", 1, contextUploads.size)
            contextUploads.clear()

            // Hold the staged sink dispatch AFTER recordLine dequeues the post-context upload.
            val dispatchJob = CompletableDeferred<Job>()
            val dispatchHeld = CompletableDeferred<Unit>()
            val releaseDispatch = CompletableDeferred<Unit>()
            queue.beforeContextUploadDispatch = {
                dispatchJob.complete(currentCoroutineContext()[Job]!!)
                dispatchHeld.complete(Unit)
                releaseDispatch.await()
            }

            try {
                queue.recordContextLine(
                    appKey = "whatsapp",
                    appPackage = "com.whatsapp",
                    sourceIdentity = "peer-1",
                    verifiedChatKey = "chat-1",
                    direction = Direction.INBOUND,
                    occurrenceId = "occ-after-$mode",
                    redactedText = "after line from old scope",
                    consentPaused = false,
                    observedAtElapsedMs = 2_500L,
                )
                withTimeout(2_000) { dispatchHeld.await() }

                // Rotate pairing or pause-and-resume consent BEFORE the held dispatch hits transport
                // (without even relying on listener invalidation to prove sendContextUpload itself enforces origin equality).
                if (mode == "pairing_rotated") {
                    currentChild.set("child-B")
                    currentDevice.set("device-B")
                    pairingGen.set("gen-2")
                    currentScope.set("scope-B")
                } else {
                    pauseEpoch.incrementAndGet()
                    pausedFlag.set(false)
                    resumedAt.set(nowMs)
                }

                releaseDispatch.complete(Unit)
                withTimeout(2_000) { dispatchJob.await().join() }
            } finally {
                releaseDispatch.complete(Unit)
            }
            assertEquals("$mode: held old-scope context upload must make ZERO transport calls after scope change", 0, contextUploads.size)

            // Fresh in-scope upload under the new pairing / new consent epoch succeeds cleanly.
            queue.beforeContextUploadDispatch = {}
            val freshNow = nowMs + 5_000L
            queue.wallClock = { freshNow }
            queue.elapsedClock = { 10_000L }
            scanReceipt.set("rcpt-fresh-$mode")
            queue.recordContextLine(
                appKey = "whatsapp",
                appPackage = "com.whatsapp",
                sourceIdentity = "peer-2",
                verifiedChatKey = "chat-2",
                direction = Direction.INBOUND,
                occurrenceId = "occ-fresh-before-$mode",
                redactedText = "fresh before context",
                consentPaused = false,
                observedAtElapsedMs = 9_000L,
            )
            queue.recordContextLine(
                appKey = "whatsapp",
                appPackage = "com.whatsapp",
                sourceIdentity = "peer-2",
                verifiedChatKey = "chat-2",
                direction = Direction.INBOUND,
                occurrenceId = "occ-fresh-flagged-$mode",
                redactedText = "fresh flagged line",
                consentPaused = false,
                observedAtElapsedMs = 9_100L,
            )
            assertTrue(
                queue.enqueueDurable(
                    app = "whatsapp",
                    contact = "Peer 2",
                    text = "fresh flagged line",
                    nowMs = freshNow - 500L,
                    source = ScanQueuePolicy.SOURCE_SCREEN,
                    occurrenceId = "occ-fresh-flagged-$mode",
                ),
            )
            queue.flush()
            assertEquals("$mode: fresh in-scope context upload must succeed", 1, contextUploads.size)
            assertEquals("rcpt-fresh-$mode", contextUploads.single().receipt)
            val expectedDev = if (mode == "pairing_rotated") "device-B" else "device-A"
            assertEquals(expectedDev, contextUploads.single().deviceId)
        }
    }

    @Test
    fun `HTTP 428 on postInternalAlert inside maybeAlertUnknownContact pauses consent, halts later alerts and context uploads, and skips retry`() = runBlocking {
        val nowMs = 1_700_000_000_000L
        // 52 rows: first 2 rows have unknown numeric contacts (both would alert), row 1 is flagged with
        // a context receipt, and rows 51..52 remain in the queue after the 50-row batch.
        val rows = mutableListOf(
            PendingScanEntity(
                id = 1L,
                app = "whatsapp",
                contact = "+15550001111",
                text = "unknown-1",
                source = ScanQueuePolicy.SOURCE_SCREEN,
                createdAt = nowMs - 60_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = 1L,
            ),
            PendingScanEntity(
                id = 2L,
                app = "whatsapp",
                contact = "+15550002222",
                text = "unknown-2",
                source = ScanQueuePolicy.SOURCE_SCREEN,
                createdAt = nowMs - 59_000L,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = 1L,
            ),
        )
        for (i in 3..52) {
            rows += PendingScanEntity(
                id = i.toLong(),
                app = "whatsapp",
                contact = "Saved Friend",
                text = "later-$i",
                source = ScanQueuePolicy.SOURCE_NOTIFICATION,
                createdAt = nowMs - 58_000L + i,
                scanScope = DEFAULT_SCOPE,
                consentEpoch = 1L,
            )
        }
        val dao = SqlParityPendingScanDao(initialRows = rows)

        val pausedFlag = AtomicBoolean(false)
        val pauseEpoch = AtomicLong(1L)
        val consent = Mockito.mock(
            ConsentState::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "isPaused" -> pausedFlag.get()
                    "pauseEpoch" -> pauseEpoch.get()
                    "resumedAtMs" -> 0L
                    "onPollStatus" -> {
                        if (inv.getArgument<Int>(0) == ConsentPolicy.HTTP_PRECONDITION_REQUIRED) {
                            pausedFlag.set(true)
                            pauseEpoch.incrementAndGet()
                        }
                        null
                    }
                    "addListener" -> null
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.contactAllowlist()).thenReturn(listOf("+15559999999"))
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child-A"
                    "deviceId" -> "device-A"
                    "baseUrlSync" -> "https://api.staging.osratech.com"
                    "isPairedSync" -> true
                    "pairingGenerationSync" -> "gen-1"
                    "scanScopeSync" -> DEFAULT_SCOPE
                    "readScanScope" -> AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE)
                    "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                    "addPairingListener" -> null
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

        val alertCalls = AtomicInteger(0)
        val contextCalls = AtomicInteger(0)
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "postSocialScanBatch" -> {
                        val batch = inv.getArgument<SocialScanBatchDto>(0)
                        SocialScanBatchResultDto(
                            batch.items.map { item ->
                                if (item.text == "unknown-1") {
                                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "rcpt-alert-428")
                                } else {
                                    SocialScanItemResultDto(ok = true)
                                }
                            },
                        )
                    }
                    "postInternalAlert" -> {
                        alertCalls.incrementAndGet()
                        throw HttpException(Response.error<Unit>(428, """{"error":"consent_required"}""".toResponseBody(null)))
                    }
                    "postSocialContext" -> {
                        contextCalls.incrementAndGet()
                        SocialContextUploadResultDto(ok = true)
                    }
                    else -> throw UnsupportedOperationException(inv.method.name)
                }
            },
        )

        val retriesScheduled = AtomicInteger(0)
        val retriesCancelled = AtomicInteger(0)
        val queue = SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent).also {
            it.contextEnabled = true
            it.wallClock = { nowMs }
            it.elapsedClock = { 2_000L }
            it.retryScheduler = { retriesScheduled.incrementAndGet() }
            it.retryCanceller = { retriesCancelled.incrementAndGet() }
        }

        queue.flush()

        assertTrue("HTTP 428 on postInternalAlert must pause ConsentState", pausedFlag.get())
        assertEquals("HTTP 428 on alert 1 must halt alert 2 immediately", 1, alertCalls.get())
        assertEquals("context upload must not start after alert 428", 0, contextCalls.get())
        assertEquals("must not schedule follow-up retry after alert 428", 0, retriesScheduled.get())
        assertTrue("must cancel pending retries after alert 428", retriesCancelled.get() >= 1)
        assertTrue("remaining queued rows must be purged after alert 428", dao.rows().isEmpty())
    }

    @Test
    fun `expiry timer delivers once under unchanged authorized scope with suspension after dequeue, sends zero on invalidation, and superseded timer cannot cancel replacement`() = runBlocking {
        // 1. Positive control: actual timer wakeup, unchanged authorized scope, no subsequent line,
        // actual suspension after dequeue -> timer job completes normally with zero cancellation/error
        // and delivers exactly 1 fake context send.
        run {
            val nowMs = 1_700_000_000_000L
            val dao = SqlParityPendingScanDao()
            val consent = Mockito.mock(ConsentState::class.java).also {
                Mockito.`when`(it.isPaused()).thenReturn(false)
                Mockito.`when`(it.pauseEpoch()).thenReturn(1L)
                Mockito.`when`(it.resumedAtMs()).thenReturn(0L)
            }
            val settings = Mockito.mock(AgentSettings::class.java).also {
                Mockito.`when`(it.childId()).thenReturn("child-A")
                Mockito.`when`(it.deviceId()).thenReturn("device-A")
                Mockito.`when`(it.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
                Mockito.`when`(it.isPairedSync()).thenReturn(true)
                Mockito.`when`(it.pairingGenerationSync()).thenReturn("gen-1")
                Mockito.`when`(it.scanScopeSync()).thenReturn(DEFAULT_SCOPE)
                Mockito.`when`(it.readScanScope()).thenReturn(AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE))
                Mockito.`when`(it.readPersistedConsent()).thenReturn(AgentSettings.PersistedConsentRead.Value(false, 1L))
            }
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)

            val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
            val api = Mockito.mock(
                ApiService::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "postSocialScanBatch" -> {
                            val batch = inv.getArgument<SocialScanBatchDto>(0)
                            SocialScanBatchResultDto(
                                batch.items.map {
                                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "rcpt-timer-pos")
                                },
                            )
                        }
                        "postSocialContext" -> {
                            contextUploads += inv.getArgument<SocialContextUploadDto>(0)
                            SocialContextUploadResultDto(ok = true)
                        }
                        else -> throw UnsupportedOperationException(inv.method.name)
                    }
                },
            )

            // Clock is 40 ms before POST_WINDOW_MS deadline (observedAt = 0L, expiresAt = 600_000L),
            // so rescheduleContextExpiryLocked schedules a real 40 ms timer without a 10-minute wait.
            val elapsed = AtomicLong(MessageContextBuffer.POST_WINDOW_MS - 40L)
            val timerJob = CompletableDeferred<Job>()
            val timerCause = CompletableDeferred<Throwable?>()
            val dispatchEntered = CompletableDeferred<Unit>()
            val releaseDispatch = CompletableDeferred<Unit>()
            val queue = SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent).also {
                it.contextEnabled = true
                it.wallClock = { nowMs }
                it.elapsedClock = { elapsed.get() }
                it.retryScheduler = {}
                it.retryCanceller = {}
                it.drainExpiredContext = { now ->
                    val hadPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    it.contextBuffer.drainExpired(now)
                    val stillPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    if (hadPending && !stillPending) {
                        listOf(
                            MessageContextBuffer.ContextUpload(
                                receipt = "rcpt-timer-pos",
                                before = emptyList(),
                                after = listOf(MessageContextBuffer.ContextLine("expired tail", Direction.INBOUND)),
                                closed = true,
                                pairingGeneration = "gen-1",
                            ),
                        )
                    } else {
                        emptyList()
                    }
                }
                it.beforeContextUploadDispatch = {
                    val job = currentCoroutineContext()[Job]!!
                    job.invokeOnCompletion { cause -> timerCause.complete(cause) }
                    timerJob.complete(job)
                    dispatchEntered.complete(Unit)
                    yield()
                    releaseDispatch.await()
                }
            }

            try {
                // Record flagged line ONLY (no before line -> flush emits 0 initial uploads and opens
                // pending post-context window; NO subsequent line is ever sent).
                queue.recordContextLine(
                    appKey = "whatsapp",
                    appPackage = "com.whatsapp",
                    sourceIdentity = "peer-timer",
                    verifiedChatKey = "chat-timer",
                    direction = Direction.INBOUND,
                    occurrenceId = "occ-timer-pos",
                    redactedText = "flagged timer line",
                    consentPaused = false,
                    observedAtElapsedMs = 0L,
                )
                assertTrue(
                    queue.enqueueDurable(
                        app = "whatsapp",
                        contact = "Peer",
                        text = "flagged timer line",
                        nowMs = nowMs - 1_000L,
                        source = ScanQueuePolicy.SOURCE_SCREEN,
                        occurrenceId = "occ-timer-pos",
                    ),
                )
                // Advance elapsed to expiry right as timer runs after flush schedules the 10 ms timer.
                queue.flush()
                assertEquals("no initial upload before timer fires", 0, contextUploads.size)
                elapsed.set(MessageContextBuffer.POST_WINDOW_MS + 1L)

                withTimeout(2_000) { dispatchEntered.await() }
                releaseDispatch.complete(Unit)
                withTimeout(2_000) { timerJob.await().join() }
                assertNull(
                    "positive timer job must complete normally without cancellation or failure",
                    withTimeout(2_000) { timerCause.await() },
                )
                assertEquals("positive timer control must send exactly 1 upload", 1, contextUploads.size)
                assertEquals("rcpt-timer-pos", contextUploads.single().receipt)
                assertEquals("device-A", contextUploads.single().deviceId)
            } finally {
                releaseDispatch.complete(Unit)
            }
        }

        // 2. Invalidation control on actual timer path: pairing rotated or consent pause-resumed
        // during suspension after dequeue -> timer job completes with 0 transport sends.
        for (mode in listOf("timer_pairing_rotated", "timer_consent_pause_resume")) {
            val nowMs = 1_700_000_000_000L
            val dao = SqlParityPendingScanDao()
            val pausedFlag = AtomicBoolean(false)
            val pauseEpoch = AtomicLong(1L)
            val currentChild = java.util.concurrent.atomic.AtomicReference<String?>("child-A")
            val currentDevice = java.util.concurrent.atomic.AtomicReference<String?>("device-A")
            val pairingGen = java.util.concurrent.atomic.AtomicReference<String?>("gen-1")
            val currentScope = java.util.concurrent.atomic.AtomicReference<String?>("scope-A")

            val consent = Mockito.mock(
                ConsentState::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "isPaused" -> pausedFlag.get()
                        "pauseEpoch" -> pauseEpoch.get()
                        "resumedAtMs" -> 0L
                        "addListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )
            val settings = Mockito.mock(
                AgentSettings::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "childId" -> currentChild.get()
                        "deviceId" -> currentDevice.get()
                        "baseUrlSync" -> "https://api.staging.osratech.com"
                        "isPairedSync" -> currentDevice.get() != null
                        "pairingGenerationSync" -> pairingGen.get()
                        "scanScopeSync" -> currentScope.get()
                        "readScanScope" -> {
                            val s = currentScope.get()
                            if (currentChild.get() != null && currentDevice.get() != null && s != null) {
                                AgentSettings.ScanScopeRead.Value(s)
                            } else {
                                AgentSettings.ScanScopeRead.Unpaired
                            }
                        }
                        "readPersistedConsent" -> AgentSettings.PersistedConsentRead.Value(pausedFlag.get(), pauseEpoch.get())
                        "addPairingListener" -> null
                        else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                    }
                },
            )
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)

            val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
            val api = Mockito.mock(
                ApiService::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "postSocialScanBatch" -> {
                            val batch = inv.getArgument<SocialScanBatchDto>(0)
                            SocialScanBatchResultDto(
                                batch.items.map {
                                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "rcpt-$mode")
                                },
                            )
                        }
                        "postSocialContext" -> {
                            contextUploads += inv.getArgument<SocialContextUploadDto>(0)
                            SocialContextUploadResultDto(ok = true)
                        }
                        else -> throw UnsupportedOperationException(inv.method.name)
                    }
                },
            )

            val elapsed = AtomicLong(MessageContextBuffer.POST_WINDOW_MS - 40L)
            val timerJob = CompletableDeferred<Job>()
            val dispatchEntered = CompletableDeferred<Unit>()
            val releaseDispatch = CompletableDeferred<Unit>()
            val queue = SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent).also {
                it.contextEnabled = true
                it.wallClock = { nowMs }
                it.elapsedClock = { elapsed.get() }
                it.retryScheduler = {}
                it.retryCanceller = {}
                it.drainExpiredContext = { now ->
                    val hadPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    it.contextBuffer.drainExpired(now)
                    val stillPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    if (hadPending && !stillPending) {
                        listOf(
                            MessageContextBuffer.ContextUpload(
                                receipt = "rcpt-$mode",
                                before = emptyList(),
                                after = listOf(MessageContextBuffer.ContextLine("stale timer tail", Direction.INBOUND)),
                                closed = true,
                                pairingGeneration = "gen-1",
                            ),
                        )
                    } else {
                        emptyList()
                    }
                }
                it.beforeContextUploadDispatch = {
                    timerJob.complete(currentCoroutineContext()[Job]!!)
                    dispatchEntered.complete(Unit)
                    yield()
                    releaseDispatch.await()
                }
            }

            try {
                queue.recordContextLine(
                    appKey = "whatsapp",
                    appPackage = "com.whatsapp",
                    sourceIdentity = "peer-timer-inv",
                    verifiedChatKey = "chat-timer-inv",
                    direction = Direction.INBOUND,
                    occurrenceId = "occ-$mode",
                    redactedText = "flagged timer invalidation",
                    consentPaused = false,
                    observedAtElapsedMs = 0L,
                )
                assertTrue(
                    queue.enqueueDurable(
                        app = "whatsapp",
                        contact = "Peer",
                        text = "flagged timer invalidation",
                        nowMs = nowMs - 1_000L,
                        source = ScanQueuePolicy.SOURCE_SCREEN,
                        occurrenceId = "occ-$mode",
                    ),
                )
                queue.flush()
                elapsed.set(MessageContextBuffer.POST_WINDOW_MS + 1L)
                withTimeout(2_000) { dispatchEntered.await() }

                if (mode == "timer_pairing_rotated") {
                    currentChild.set("child-B")
                    currentDevice.set("device-B")
                    pairingGen.set("gen-2")
                    currentScope.set("scope-B")
                } else {
                    pauseEpoch.incrementAndGet()
                    pausedFlag.set(false)
                }
                releaseDispatch.complete(Unit)
                withTimeout(2_000) { timerJob.await().join() }
                assertEquals("$mode: invalidated timer upload must send 0 times", 0, contextUploads.size)
            } finally {
                releaseDispatch.complete(Unit)
            }
        }

        // 3. Superseded timer control: Timer A wakes past delay(), gets superseded by Timer B before
        // acquiring contextLock -> Timer A completes cleanly with 0 drains/sends and must NOT cancel
        // Timer B; Timer B completes normally without cancellation/failure and delivers its 1 upload.
        run {
            val nowMs = 1_700_000_000_000L
            val dao = SqlParityPendingScanDao()
            val consent = Mockito.mock(ConsentState::class.java).also {
                Mockito.`when`(it.isPaused()).thenReturn(false)
                Mockito.`when`(it.pauseEpoch()).thenReturn(1L)
                Mockito.`when`(it.resumedAtMs()).thenReturn(0L)
            }
            val settings = Mockito.mock(AgentSettings::class.java).also {
                Mockito.`when`(it.childId()).thenReturn("child-A")
                Mockito.`when`(it.deviceId()).thenReturn("device-A")
                Mockito.`when`(it.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
                Mockito.`when`(it.isPairedSync()).thenReturn(true)
                Mockito.`when`(it.pairingGenerationSync()).thenReturn("gen-1")
                Mockito.`when`(it.scanScopeSync()).thenReturn(DEFAULT_SCOPE)
                Mockito.`when`(it.readScanScope()).thenReturn(AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE))
                Mockito.`when`(it.readPersistedConsent()).thenReturn(AgentSettings.PersistedConsentRead.Value(false, 1L))
            }
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)

            val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
            val receiptSeq = AtomicInteger(0)
            val api = Mockito.mock(
                ApiService::class.java,
                Mockito.withSettings().defaultAnswer { inv ->
                    when (inv.method.name) {
                        "postSocialScanBatch" -> {
                            val batch = inv.getArgument<SocialScanBatchDto>(0)
                            val n = receiptSeq.incrementAndGet()
                            SocialScanBatchResultDto(
                                batch.items.map {
                                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "rcpt-sup-$n")
                                },
                            )
                        }
                        "postSocialContext" -> {
                            contextUploads += inv.getArgument<SocialContextUploadDto>(0)
                            SocialContextUploadResultDto(ok = true)
                        }
                        else -> throw UnsupportedOperationException(inv.method.name)
                    }
                },
            )

            val elapsed = AtomicLong(MessageContextBuffer.POST_WINDOW_MS - 10L)
            val timerAWoke = CountDownLatch(1)
            val releaseTimerA = CountDownLatch(1)
            val timerBWoke = CountDownLatch(1)
            val releaseTimerB = CountDownLatch(1)
            val timerAJob = CompletableDeferred<Job>()
            val timerBJob = CompletableDeferred<Job>()
            val timerBCause = CompletableDeferred<Throwable?>()
            val timerAReleasedInTime = CompletableDeferred<Boolean>()
            val timerBReleasedInTime = CompletableDeferred<Boolean>()
            val lockHookCalls = AtomicInteger(0)
            val drainCalls = AtomicInteger(0)

            val queue = SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent).also {
                it.contextEnabled = true
                it.wallClock = { nowMs }
                it.elapsedClock = { elapsed.get() }
                it.retryScheduler = {}
                it.retryCanceller = {}
                it.beforeExpiryTimerLock = {
                    val job = currentCoroutineContext()[Job]!!
                    when (lockHookCalls.incrementAndGet()) {
                        1 -> {
                            // Hold Timer A right before synchronized(contextLock) while Timer B replaces it.
                            timerAJob.complete(job)
                            timerAWoke.countDown()
                            timerAReleasedInTime.complete(releaseTimerA.await(5, TimeUnit.SECONDS))
                        }
                        2 -> {
                            // Hold Timer B until after superseded Timer A has finished exiting.
                            job.invokeOnCompletion { cause -> timerBCause.complete(cause) }
                            timerBJob.complete(job)
                            timerBWoke.countDown()
                            timerBReleasedInTime.complete(releaseTimerB.await(5, TimeUnit.SECONDS))
                        }
                    }
                }
                it.drainExpiredContext = { now ->
                    val hadPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    it.contextBuffer.drainExpired(now)
                    val stillPending = it.contextBuffer.nextExpiryDelayMs(0L) != null
                    if (hadPending && !stillPending) {
                        val call = drainCalls.incrementAndGet()
                        listOf(
                            MessageContextBuffer.ContextUpload(
                                receipt = "rcpt-replacement-$call",
                                before = emptyList(),
                                after = listOf(MessageContextBuffer.ContextLine("replacement tail", Direction.INBOUND)),
                                closed = true,
                                pairingGeneration = "gen-1",
                            ),
                        )
                    } else {
                        emptyList()
                    }
                }
            }

            try {
                // Launch Timer A (10 ms delay on window A: observedAt = 0, expiresAt = POST_WINDOW_MS).
                queue.recordContextLine(
                    appKey = "whatsapp",
                    appPackage = "com.whatsapp",
                    sourceIdentity = "peer-sup-a",
                    verifiedChatKey = "chat-sup-a",
                    direction = Direction.INBOUND,
                    occurrenceId = "occ-sup-a",
                    redactedText = "flagged A",
                    consentPaused = false,
                    observedAtElapsedMs = 0L,
                )
                assertTrue(
                    queue.enqueueDurable(
                        app = "whatsapp",
                        contact = "Peer A",
                        text = "flagged A",
                        nowMs = nowMs - 2_000L,
                        source = ScanQueuePolicy.SOURCE_SCREEN,
                        occurrenceId = "occ-sup-a",
                    ),
                )
                queue.flush()
                assertTrue("Timer A must wake before lock", timerAWoke.await(2, TimeUnit.SECONDS))

                // Supersede Timer A with Timer B on window B (observedAt = POST_WINDOW_MS + 10 expires window A,
                // window B expires at 2*POST_WINDOW_MS + 10 -> 10 ms timer delay).
                val windowBStart = MessageContextBuffer.POST_WINDOW_MS + 10L
                elapsed.set(windowBStart + MessageContextBuffer.POST_WINDOW_MS - 10L)
                queue.recordContextLine(
                    appKey = "whatsapp",
                    appPackage = "com.whatsapp",
                    sourceIdentity = "peer-sup-b",
                    verifiedChatKey = "chat-sup-b",
                    direction = Direction.INBOUND,
                    occurrenceId = "occ-sup-b",
                    redactedText = "flagged B",
                    consentPaused = false,
                    observedAtElapsedMs = windowBStart,
                )
                assertTrue(
                    queue.enqueueDurable(
                        app = "whatsapp",
                        contact = "Peer B",
                        text = "flagged B",
                        nowMs = nowMs - 1_000L,
                        source = ScanQueuePolicy.SOURCE_SCREEN,
                        occurrenceId = "occ-sup-b",
                    ),
                )
                queue.flush()
                assertTrue("Replacement Timer B must wake", timerBWoke.await(2, TimeUnit.SECONDS))

                // Release superseded Timer A while Timer B is still held -> Timer A must finish with 0
                // drains/sends and must NOT cancel replacement Timer B.
                releaseTimerA.countDown()
                withTimeout(2_000) { timerAJob.await().join() }
                assertTrue("Timer A latch must be released before timeout", withTimeout(2_000) { timerAReleasedInTime.await() })
                assertEquals("superseded Timer A must not drain or send", 0, drainCalls.get())
                assertEquals("superseded Timer A must send 0 uploads", 0, contextUploads.size)

                // Now release replacement Timer B -> it must complete normally and deliver its 1 upload.
                elapsed.set(windowBStart + MessageContextBuffer.POST_WINDOW_MS + 10L)
                releaseTimerB.countDown()
                withTimeout(2_000) { timerBJob.await().join() }
                assertTrue("Timer B latch must be released before timeout", withTimeout(2_000) { timerBReleasedInTime.await() })
                assertNull(
                    "replacement Timer B must complete normally without cancellation or failure",
                    withTimeout(2_000) { timerBCause.await() },
                )
                assertEquals("replacement Timer B must remain uncancelled and send exactly 1 upload", 1, contextUploads.size)
                assertEquals("rcpt-replacement-1", contextUploads.single().receipt)
            } finally {
                releaseTimerA.countDown()
                releaseTimerB.countDown()
            }
        }
    }

    private enum class MidFlushChange {
        CONSENT_REVOKED,
        CONSENT_EPOCH_ROTATED,
        UNPAIRED,
        REPAIRED,
    }

    private fun newQueue(
        api: ApiService,
        dao: PendingScanDao,
        consentOverride: ConsentState? = null,
        settingsOverride: AgentSettings? = null,
        nowMs: Long = System.currentTimeMillis(),
    ): SocialScanQueue = runBlocking {
        val consent = consentOverride ?: Mockito.mock(ConsentState::class.java).also {
            Mockito.`when`(it.isPaused()).thenReturn(false)
            Mockito.`when`(it.pauseEpoch()).thenReturn(DEFAULT_CONSENT_EPOCH)
            Mockito.`when`(it.resumedAtMs()).thenReturn(0L)
        }
        val settings = settingsOverride ?: Mockito.mock(AgentSettings::class.java).also {
            Mockito.`when`(it.childId()).thenReturn("child-outage")
            Mockito.`when`(it.deviceId()).thenReturn("device-outage")
            Mockito.`when`(it.pairingGenerationSync()).thenReturn("gen-default")
            Mockito.`when`(it.scanScopeSync()).thenReturn(DEFAULT_SCOPE)
            Mockito.`when`(it.readScanScope()).thenReturn(AgentSettings.ScanScopeRead.Value(DEFAULT_SCOPE))
            Mockito.`when`(it.readPersistedConsent()).thenReturn(
                AgentSettings.PersistedConsentRead.Value(paused = false, pauseEpoch = DEFAULT_CONSENT_EPOCH),
            )
        }
        val rules = Mockito.mock(RuleRepository::class.java)
        val context = Mockito.mock(Context::class.java)
        SocialScanQueue(api, settings, rules, dao, context, consent).also {
            it.wallClock = { nowMs }
            it.retryScheduler = {}
            it.retryCanceller = {}
        }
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

    /** Mirrors the exact Room SQL queries in `PendingScanDao` (`Daos.kt`). */
    private class SqlParityPendingScanDao(
        initialRows: List<PendingScanEntity> = emptyList(),
    ) : PendingScanDao {
        private val data = Collections.synchronizedList(initialRows.toMutableList())
        private val markers = Collections.synchronizedSet(HashSet<Pair<String, String>>())
        private var nextId = (initialRows.maxOfOrNull { it.id } ?: 0L) + 1L

        override suspend fun insert(scan: PendingScanEntity): Long = synchronized(data) {
            val id = nextId++
            data += scan.copy(id = id)
            id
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

        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = synchronized(data) {
            val before = data.size
            data.removeAll { it.createdAt < olderThanMs || it.attempts >= maxAttempts }
            before - data.size
        }

        override suspend fun purgeOutsideScope(scanScope: String, consentEpoch: Long): Int = synchronized(data) {
            val before = data.size
            data.removeAll { it.scanScope != scanScope || it.consentEpoch != consentEpoch }
            before - data.size
        }

        fun rows(): List<PendingScanEntity> = synchronized(data) { data.toList() }
    }

    companion object {
        private const val DEFAULT_SCOPE = "scope-default"
        private const val DEFAULT_CONSENT_EPOCH = 0L
    }
}
