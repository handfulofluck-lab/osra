package com.familyshield.agent

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.social.SocialScanQueue
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Mutants: restoring unconditional `flushJob?.cancel()` makes the delayed row time out before its POST;
 * swallowing `CancellationException` from the DAO makes the originated-cancellation assertion fail.
 * The worker race waits beyond the original delay so a second scheduled POST cannot pass unnoticed.
 */
class SocialScanQueueFlushTest {
    @Test
    fun `delayed enqueue uploads and deletes the durable row`() = runBlocking {
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val posted = CompletableDeferred<Unit>()
        val queue = queue(dao, posts, posted)

        queue.enqueue("whatsapp", null, "synthetic scan fixture", nowMs = System.currentTimeMillis())

        withTimeout(7_000) { posted.await() }
        withTimeout(2_000) { dao.deleted.await() }
        assertEquals(1, posts.size)
        assertEquals(1, posts.single().items.size)
        assertEquals("child", posts.single().items.single().childId)
        assertEquals(emptyList<PendingScanEntity>(), dao.rows())
    }

    @Test
    fun `identical text with different occurrence ids writes two durable rows`() = runBlocking {
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts)

        queue.enqueue("whatsapp", "Alex", "ok", nowMs = 1_000L, source = "notification", occurrenceId = "n-1")
        queue.enqueue("whatsapp", "Alex", "ok", nowMs = 2_000L, source = "notification", occurrenceId = "n-2")

        withTimeout(2_000) {
            while (dao.rows().size < 2) yield()
        }
        assertEquals(listOf("ok", "ok"), dao.rows().map { it.text })
        assertEquals(0, posts.size)
    }

    // ADR-0073 row S2. Mutants: match by the time the notification carries; drop arrivedAfterMs on the way.
    @Test
    fun `a late notification matches by the time the phone handled it, not by its own`() = runBlocking {
        val dao = FakePendingScanDao()
        val queue = queue(dao, CopyOnWriteArrayList())
        val now = 100 * 60_000L
        queue.enqueueDurable("whatsapp", "Alex", "ok", now, "screen", "s-1")
        assertTrue(
            queue.enqueueDurable("whatsapp", "Alex", "ok", now - 31 * 60_000L, "notification", "n-1", admittedAtMs = now + 60_000L),
        )
        assertEquals("one message, one row", 1, dao.rows().size)
        queue.enqueueDurable("whatsapp", "Alex", "hi", now, "notification", "n-2")
        queue.enqueueDurable("whatsapp", "Alex", "hi", now + 60_000L, "screen", "s-2", arrivedAfterMs = now + 50_000L)
        assertEquals("a new line in the open chat is a message of its own", 3, dao.rows().size)
    }

    // Mutant: remember the copy under the time the notification carries.
    @Test
    fun `a chat opened after a late notification matches it by the time the phone handled it`() = runBlocking {
        val dao = FakePendingScanDao()
        val queue = queue(dao, CopyOnWriteArrayList())
        val now = 100 * 60_000L
        queue.enqueueDurable("whatsapp", "Alex", "ok", now - 31 * 60_000L, "notification", "n-1", admittedAtMs = now)
        queue.enqueueDurable("whatsapp", "Alex", "ok", now + 60_000L, "screen", "s-1")
        assertEquals("one message, one row", 1, dao.rows().size)
    }

    // ADR-0073 (Ahmed on #1575). Mutant: the memory outlives a new pairing.
    @Test
    fun `a new pairing empties the memory of checked messages, also when the queue did not run in between`() = runBlocking {
        val dao = FakePendingScanDao()
        val settings = Mockito.mock(AgentSettings::class.java)
        val queue = queue(dao, CopyOnWriteArrayList(), settings = settings)
        val now = 100 * 60_000L
        queue.enqueueDurable("whatsapp", "Alex", "ok", now, "notification", "n-1")
        stubPairedSettings(settings, "child:device-2")
        queue.enqueueDurable("whatsapp", "Alex", "ok", now + 1_000L, "screen", "s-1")
        assertEquals("the new family's phone checks it", 2, dao.rows().size)
        queue.enqueueDurable("whatsapp", "Alex", "ok", now + 2_000L, "notification", "n-2")
        assertEquals("within one pairing the copy is known", 2, dao.rows().size)
    }

    // Mutant: forget by the time the notification carries.
    @Test
    fun `a notification dated in the future does not make the phone forget a copy`() = runBlocking {
        val dao = FakePendingScanDao()
        val queue = queue(dao, CopyOnWriteArrayList())
        val now = 100 * 60_000L
        queue.enqueueDurable("whatsapp", "Alex", "ok", now, "screen", "s-1")
        queue.enqueueDurable("whatsapp", "Sam", "hi", now + 40 * 60_000L, "notification", "n-1", admittedAtMs = now + 60_000L)
        queue.enqueueDurable("whatsapp", "Alex", "ok", now, "notification", "n-2", admittedAtMs = now + 120_000L)
        assertEquals("the copy of the first message adds no row", 2, dao.rows().size)
    }

    @Test
    fun `failed durable insert leaves the occurrence retryable`() = runBlocking {
        val dao = FakePendingScanDao(failInserts = 1)
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts)

        queue.enqueue("whatsapp", "Alex", "ok", nowMs = 1_000L, source = "notification", occurrenceId = "n-1")
        queue.enqueue("whatsapp", "Alex", "ok", nowMs = 1_100L, source = "notification", occurrenceId = "n-1")

        withTimeout(2_000) {
            while (dao.rows().isEmpty()) yield()
        }
        assertEquals(1, dao.rows().size)
        assertEquals(0, posts.size)
    }

    @Test
    fun `an invalidated caller is refused after waiting for the queue lock`() = runBlocking {
        // Mutant: omitting isValid inside the queue mutex lets the second caller insert after invalidation.
        val dao = FakePendingScanDao(gateInsert = true)
        val queue = queue(dao, CopyOnWriteArrayList())
        val first = launch {
            queue.enqueueDurable("whatsapp", "Alex", "first", source = "notification", occurrenceId = "n-1")
        }
        dao.insertStarted.await()
        var secondResult: Boolean? = null
        val second = launch {
            secondResult = queue.enqueueDurable("whatsapp", "Alex", "second", source = "notification", occurrenceId = "n-2", isValid = { false })
        }
        yield()
        dao.releaseInsert.complete(Unit)
        first.join()
        second.join()

        assertTrue(secondResult == false)
        assertEquals(listOf("first"), dao.rows().map { it.text })
    }

    @Test
    fun `caller cancellation leaves the row queued instead of looking empty`() = runBlocking {
        val dao = FakePendingScanDao(
            initialRows = listOf(scan()),
            suspendOldest = true,
        )
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts)

        val caller = launch { queue.flush() }
        dao.oldestEntered.await()
        caller.cancelAndJoin()

        assertTrue(caller.isCancelled)
        assertEquals(0, posts.size)
        assertEquals(1, dao.rows().size)
        assertEquals(0, dao.rows().single().attempts)
    }

    @Test
    fun `DAO originated cancellation propagates and retains the row`() = runBlocking {
        val dao = FakePendingScanDao(
            initialRows = listOf(scan()),
            cancelOldest = true,
        )
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts)

        val error = assertThrows(CancellationException::class.java) {
            runBlocking { queue.flush() }
        }

        assertEquals("DAO cancelled", error.message)
        assertEquals(0, posts.size)
        assertEquals(1, dao.rows().size)
        assertEquals(0, dao.rows().single().attempts)
    }

    @Test
    fun `worker flush cancels delayed flush without duplicate upload`() = runBlocking {
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val posted = CompletableDeferred<Unit>()
        val queue = queue(dao, posts, posted)
        queue.enqueue("whatsapp", null, "synthetic scan fixture", nowMs = System.currentTimeMillis())
        withTimeout(2_000) { dao.inserted.await() }

        queue.flush()
        assertEquals(1, posts.size)
        assertEquals(emptyList<PendingScanEntity>(), dao.rows())

        delay(SocialScanQueue.FLUSH_DELAY_MS + 500)
        assertEquals(1, posts.size)
        assertEquals(emptyList<PendingScanEntity>(), dao.rows())
    }

    @Test
    fun `uncertain contact flag survives durable queue and reaches wire`() = runBlocking {
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts)

        queue.enqueue(
            "whatsapp",
            "Best effort chat",
            "still scanned",
            nowMs = System.currentTimeMillis(),
            source = "screen",
            occurrenceId = "screen-1",
            contactUncertain = true,
        )
        withTimeout(2_000) { dao.inserted.await() }
        assertTrue(dao.rows().single().contactUncertain)

        queue.flush()

        assertTrue(posts.single().items.single().contactUncertain)
    }

    @Test
    fun `persists and forwards senderIsService boolean without adding any address field (#1575)`() = runBlocking {
        // Mutant: dropping senderIsService between PendingScanEntity and SocialScanDto makes service/private SMS indistinguishable on the server.
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val queue = queue(dao, posts, CompletableDeferred())

        val now = System.currentTimeMillis()
        queue.enqueueDurable(
            app = "sms",
            contact = "TelcoOne",
            text = "Prepaid balance reminder",
            nowMs = now,
            source = "sms",
            occurrenceId = "sms-service-1",
            senderIsService = true,
        )
        queue.enqueueDurable(
            app = "sms",
            contact = "+97455123456",
            text = "Private message text",
            nowMs = now + 10L,
            source = "sms",
            occurrenceId = "sms-person-1",
            senderIsService = false,
        )
        queue.enqueueDurable(
            app = "whatsapp",
            contact = "MOBILECO",
            text = "Chat message without address report",
            nowMs = now + 20L,
            source = "screen",
            occurrenceId = "wa-null-1",
        )

        queue.flush()

        val items = posts.single().items
        assertEquals(3, items.size)
        assertEquals(true, items[0].senderIsService)
        assertEquals(false, items[1].senderIsService)
        assertNull(items[2].senderIsService)
    }

    @Test
    fun `open-chat screen line flushes well before the legacy 3s delay even when a slower timer was armed (#1453)`() = runBlocking {
        // Mutant: keeping FLUSH_DELAY_MS (3000 ms) for SOURCE_SCREEN causes elapsed >= 3000 ms.
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val posted = CompletableDeferred<Unit>()
        val queue = queue(dao, posts, posted)

        // First enqueue a slower notification, then an open-chat screen line immediately after.
        val now = System.currentTimeMillis()
        queue.enqueue("whatsapp", "Alex", "notif line", nowMs = now, source = "notification", occurrenceId = "n-1")
        val startedAt = System.nanoTime()
        queue.enqueue("whatsapp", "Alex", "open chat line", nowMs = now + 50L, source = "screen", occurrenceId = "s-1")

        withTimeout(2_000) { posted.await() }
        val elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L
        assertTrue("Expected open-chat flush faster than 2000ms (legacy 3000ms), took ${elapsedMs}ms", elapsedMs < 2_000L)
        assertTrue(posts.single().items.any { it.text == "open chat line" })
    }

    @Test
    fun `permanent SMS refusal deletes the queued row immediately with zero second send`() = runBlocking {
        // Mutant: counting down social_monitoring_disabled / HTTP 403 via bumpAttempts leaves the SMS row queued for resends.
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") {
                    throw UnsupportedOperationException(inv.method.name)
                }
                val batch = inv.getArgument<SocialScanBatchDto>(0)
                posts += batch
                SocialScanBatchResultDto(
                    batch.items.map { SocialScanItemResultDto(ok = false, reason = "social_monitoring_disabled") },
                )
            },
        )
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(settings.childId()).thenReturn("child")
        Mockito.`when`(settings.deviceId()).thenReturn("device")
        stubPairedSettings(settings, "child:device")
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        val queue = SocialScanQueue(api, settings, rules, dao, context, Mockito.mock(com.familyshield.agent.data.ConsentState::class.java))
        val now = System.currentTimeMillis()

        assertTrue(queue.enqueueDurable("sms", "+971501234567", "redacted body", nowMs = now, source = "sms", occurrenceId = "sms:501"))
        assertEquals(1, dao.rows().size)

        queue.flush()
        assertEquals("first flush attempted once", 1, posts.size)
        assertEquals("row deleted immediately on social_monitoring_disabled", emptyList<PendingScanEntity>(), dao.rows())

        queue.flush()
        assertEquals("no second send on subsequent flush", 1, posts.size)

        // Also verify invalid_sms_source deletes immediately with zero second send.
        val invalidSourcePosts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val invalidSourceApi = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") {
                    throw UnsupportedOperationException(inv.method.name)
                }
                val batch = inv.getArgument<SocialScanBatchDto>(0)
                invalidSourcePosts += batch
                SocialScanBatchResultDto(
                    batch.items.map { SocialScanItemResultDto(ok = false, reason = "invalid_sms_source") },
                )
            },
        )
        val queueInvalidSource = SocialScanQueue(invalidSourceApi, settings, rules, dao, context, Mockito.mock(com.familyshield.agent.data.ConsentState::class.java))
        assertTrue(queueInvalidSource.enqueueDurable("sms", "+971501234567", "redacted body 2", nowMs = now + 1_000L, source = "sms", occurrenceId = "sms:502"))
        assertEquals(1, dao.rows().size)
        queueInvalidSource.flush()
        assertEquals(1, invalidSourcePosts.size)
        assertEquals("row deleted immediately on invalid_sms_source", emptyList<PendingScanEntity>(), dao.rows())
        queueInvalidSource.flush()
        assertEquals("no second send after invalid_sms_source drop", 1, invalidSourcePosts.size)

        // Ahmed osra-security#113 Finding 1: whole-request HTTP 403 (e.g. WAF/LB) must NOT immediately
        // delete queued rows (especially WhatsApp/mixed batches); it counts down via attempts instead.
        val http403Api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") {
                    throw UnsupportedOperationException(inv.method.name)
                }
                throw retrofit2.HttpException(
                    retrofit2.Response.error<SocialScanBatchResultDto>(
                        403,
                        okhttp3.ResponseBody.create(null, """{"error":"waf_blocked"}"""),
                    ),
                )
            },
        )
        val queue403 = SocialScanQueue(http403Api, settings, rules, dao, context, Mockito.mock(com.familyshield.agent.data.ConsentState::class.java))
        assertTrue(queue403.enqueueDurable("whatsapp", "Alex", "keep for retry", nowMs = now + 2_000L, source = "notification", occurrenceId = "wa:503"))
        assertEquals(1, dao.rows().size)
        queue403.flush()
        assertEquals("whole-request 403 keeps row queued with bumped attempts", 1, dao.rows().size)
        assertEquals(1, dao.rows().single().attempts)
    }

    @Test
    fun `SMS enqueueDurable is atomically idempotent across fresh queue restarts`() = runBlocking {
        // Mutant (Codex #1457): separating DB insert from marker persistence admits duplicate rows when restarted.
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val firstQueue = queue(dao, posts)
        assertTrue(firstQueue.enqueueDurable("sms", "+971501234567", "harmful text", nowMs = 20_000L, source = "sms", occurrenceId = "sms:777"))
        assertEquals(1, dao.rows().size)

        // Fresh SocialScanQueue simulates process restart with empty in-memory dedupe state.
        val restartedQueue = queue(dao, posts)
        assertTrue(restartedQueue.enqueueDurable("sms", "+971501234567", "harmful text", nowMs = 21_000L, source = "sms", occurrenceId = "sms:777"))
        assertEquals("durable occurrence key prevents duplicate queued row after restart", 1, dao.rows().size)
    }

    @Test
    fun `screen occurrence uses ordinary inserts and no permanent marker after restart`() = runBlocking {
        // Mutant: routing screen IDs to insertOnce suppresses this direct queue replay permanently.
        // SeenTracker owns actual viewport redraw suppression; this control isolates the queue boundary.
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val now = System.currentTimeMillis()
        val firstQueue = queue(dao, posts)
        assertTrue(firstQueue.enqueueDurable("whatsapp", "Alice", "synthetic chat fixture", nowMs = now, source = "screen", occurrenceId = "chat:one"))
        firstQueue.flush()
        assertEquals(0, dao.rows().size)
        assertEquals(1, posts.size)

        val restartedQueue = queue(dao, posts)
        assertTrue(restartedQueue.enqueueDurable("whatsapp", "Alice", "synthetic chat fixture", nowMs = now + 1_000L, source = "screen", occurrenceId = "chat:one"))
        restartedQueue.flush()
        assertEquals(0, dao.rows().size)
        assertEquals("screen ID never becomes a permanent queue marker", 2, posts.size)
        assertEquals(emptySet<String>(), dao.markerIds())
    }

    @Test
    fun `permanent markers require unique SMS or positive timestamp notification identity`() = runBlocking {
        // Mutant: the old nonblank-ID branch marks all five rows instead of only SMS and the timestamped notification.
        val dao = FakePendingScanDao()
        val queue = queue(dao, CopyOnWriteArrayList())
        val signature = "a".repeat(64)
        val timestamped = "0|com.whatsapp|1|null|10123:1000:0:$signature"
        val fallback = "0|com.whatsapp|1|null|10123:fallback:0:$signature"
        val zeroTimestamp = "0|com.whatsapp|1|null|10123:0:0:$signature"

        assertTrue(queue.enqueueDurable("sms", "Alex", "sms", source = "sms", occurrenceId = "sms:1"))
        assertTrue(queue.enqueueDurable("whatsapp", "Alex", "timestamped", source = "notification", occurrenceId = timestamped))
        assertTrue(queue.enqueueDurable("whatsapp", "Alex", "fallback", source = "notification", occurrenceId = fallback))
        assertTrue(queue.enqueueDurable("whatsapp", "Alex", "zero", source = "notification", occurrenceId = zeroTimestamp))
        assertTrue(queue.enqueueDurable("whatsapp", "Alex", "screen", source = "screen", occurrenceId = "chat:1"))

        assertEquals(5, dao.rows().size)
        assertEquals(setOf("sms:1", timestamped), dao.markerIds())
    }

    @Test
    fun `new chat occurrence with the same text is admitted after a restart`() = runBlocking {
        val dao = FakePendingScanDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        queue(dao, posts).enqueueDurable("whatsapp", "Alice", "repeat me", nowMs = 20_000L, source = "screen", occurrenceId = "chat:one")
        queue(dao, posts).enqueueDurable("whatsapp", "Alice", "repeat me", nowMs = 21_000L, source = "screen", occurrenceId = "chat:two")
        assertEquals("both distinct occurrences are admitted", 2, dao.rows().size)
    }

    private fun queue(
        dao: PendingScanDao,
        posts: MutableList<SocialScanBatchDto>,
        posted: CompletableDeferred<Unit> = CompletableDeferred(),
        settings: AgentSettings = Mockito.mock(AgentSettings::class.java),
    ): SocialScanQueue {
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { invocation ->
                if (invocation.method.name != "postSocialScanBatch") {
                    throw UnsupportedOperationException(invocation.method.name)
                }
                val batch = invocation.getArgument<SocialScanBatchDto>(0)
                posts += batch
                posted.complete(Unit)
                SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            },
        )
        val rules = Mockito.mock(RuleRepository::class.java)
        val context = Mockito.mock(Context::class.java)
        return runBlocking {
            Mockito.`when`(settings.childId()).thenReturn("child")
            Mockito.`when`(settings.deviceId()).thenReturn("device")
            stubPairedSettings(settings, "child:device")
            Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
            SocialScanQueue(api, settings, rules, dao, context, Mockito.mock(com.familyshield.agent.data.ConsentState::class.java))
        }
    }

    private fun stubPairedSettings(settings: AgentSettings, scope: String) {
        val pairedDecision = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value(scope),
            collectScope = scope,
        )
        runBlocking {
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
    }

    private class FakePendingScanDao(
        initialRows: List<PendingScanEntity> = emptyList(),
        private val suspendOldest: Boolean = false,
        private val cancelOldest: Boolean = false,
        private val failInserts: Int = 0,
        private val gateInsert: Boolean = false,
    ) : PendingScanDao {
        private var insertAttempts = 0
        val inserted = CompletableDeferred<Unit>()
        val deleted = CompletableDeferred<Unit>()
        val oldestEntered = CompletableDeferred<Unit>()
        val insertStarted = CompletableDeferred<Unit>()
        val releaseInsert = CompletableDeferred<Unit>()
        private val data = Collections.synchronizedList(initialRows.toMutableList())
        private val markers = Collections.synchronizedSet(HashSet<Pair<String, String>>())
        private var nextId = initialRows.maxOfOrNull { it.id }?.plus(1) ?: 1

        fun markerIds(): Set<String> = synchronized(markers) {
            markers.mapTo(mutableSetOf()) { it.second }
        }

        override suspend fun insert(scan: PendingScanEntity): Long {
            if (insertAttempts++ < failInserts) throw IllegalStateException("synthetic insert failure")
            if (gateInsert) {
                insertStarted.complete(Unit)
                releaseInsert.await()
            }
            yield()
            val id = synchronized(data) {
                val id = nextId++
                data += scan.copy(id = id)
                id
            }
            inserted.complete(Unit)
            return id
        }

        override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long =
            if (markers.add(marker.stage to marker.occurrenceId)) 1L else -1L

        override suspend fun insertOnce(
            occurrenceId: String,
            scan: PendingScanEntity,
            committedAtMs: Long,
        ): Long? {
            val marker = com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity("scan", occurrenceId, committedAtMs)
            if (insertOccurrenceMarker(marker) == -1L) return null
            return try {
                insert(scan)
            } catch (error: Throwable) {
                markers.remove(marker.stage to marker.occurrenceId)
                throw error
            }
        }

        override suspend fun scanMarksBetween(from: String, until: String): List<String> =
            synchronized(markers) { markers.filter { it.first == "scan" && it.second >= from && it.second < until }.map { it.second } }
        override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}

        override suspend fun oldest(limit: Int): List<PendingScanEntity> {
            oldestEntered.complete(Unit)
            when {
                suspendOldest -> awaitCancellation()
                cancelOldest -> throw CancellationException("DAO cancelled")
            }
            yield()
            return synchronized(data) { data.sortedBy { it.createdAt }.take(limit) }
        }

        override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
            synchronized(data) {
                data.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
            }

        override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> {
            oldestEntered.complete(Unit)
            when {
                suspendOldest -> awaitCancellation()
                cancelOldest -> throw CancellationException("DAO cancelled")
            }
            yield()
            return synchronized(data) { data.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit) }
        }

        override suspend fun delete(id: Long) {
            yield()
            synchronized(data) { data.removeAll { it.id == id } }
            deleted.complete(Unit)
        }

        override suspend fun bumpAttempts(id: Long) {
            synchronized(data) {
                val index = data.indexOfFirst { it.id == id }
                if (index >= 0) data[index] = data[index].copy(attempts = data[index].attempts + 1)
            }
        }

        override suspend fun count(): Int = synchronized(data) { data.size }

        override suspend fun setEventId(id: Long, eventId: String) = Unit
        override suspend fun countForScope(scope: String): Int = synchronized(data) { data.count { it.scanScope == scope } }

        override suspend fun deleteOtherScopes(scope: String): Int = synchronized(data) {
            val before = data.size
            data.removeAll { it.scanScope != scope }
            before - data.size
        }

        override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
        override suspend fun newestOf(app: String): Long? = null
        override suspend fun deleteForApp(app: String): Int = synchronized(data) {
            val before = data.size
            data.removeAll { it.app == app }
            before - data.size
        }

        override suspend fun deleteAll(): Int = synchronized(data) {
            val before = data.size
            data.clear()
            before
        }

        override suspend fun deleteOldestOfFullestChat(): Int = 0
        override suspend fun apps(): List<String> = emptyList()
        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int {
            yield()
            return synchronized(data) {
                val before = data.size
                data.removeAll { it.createdAt <= olderThanMs || it.attempts >= maxAttempts }
                before - data.size
            }
        }

        fun rows(): List<PendingScanEntity> = synchronized(data) { data.toList() }
    }

    private companion object {
        fun scan() = PendingScanEntity(
            id = 1,
            app = "whatsapp",
            contact = null,
            text = "synthetic scan fixture",
            source = "notification",
            createdAt = System.currentTimeMillis(),
            scanScope = "child:device",
        )
    }
}
