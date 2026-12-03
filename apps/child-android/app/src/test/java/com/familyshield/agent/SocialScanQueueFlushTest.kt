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

    private fun queue(
        dao: PendingScanDao,
        posts: MutableList<SocialScanBatchDto>,
        posted: CompletableDeferred<Unit> = CompletableDeferred(),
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
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val context = Mockito.mock(Context::class.java)
        return runBlocking {
            Mockito.`when`(settings.childId()).thenReturn("child")
            Mockito.`when`(settings.deviceId()).thenReturn("device")
            SocialScanQueue(api, settings, rules, dao, context)
        }
    }

    private class FakePendingScanDao(
        initialRows: List<PendingScanEntity> = emptyList(),
        private val suspendOldest: Boolean = false,
        private val cancelOldest: Boolean = false,
        private val failInserts: Int = 0,
    ) : PendingScanDao {
        private var insertAttempts = 0
        val inserted = CompletableDeferred<Unit>()
        val deleted = CompletableDeferred<Unit>()
        val oldestEntered = CompletableDeferred<Unit>()
        private val data = Collections.synchronizedList(initialRows.toMutableList())
        private var nextId = initialRows.maxOfOrNull { it.id }?.plus(1) ?: 1

        override suspend fun insert(scan: PendingScanEntity): Long {
            if (insertAttempts++ < failInserts) throw IllegalStateException("synthetic insert failure")
            yield()
            val id = synchronized(data) {
                val id = nextId++
                data += scan.copy(id = id)
                id
            }
            inserted.complete(Unit)
            return id
        }

        override suspend fun oldest(limit: Int): List<PendingScanEntity> {
            oldestEntered.complete(Unit)
            when {
                suspendOldest -> awaitCancellation()
                cancelOldest -> throw CancellationException("DAO cancelled")
            }
            yield()
            return synchronized(data) { data.sortedBy { it.createdAt }.take(limit) }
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

        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int {
            yield()
            return synchronized(data) {
                val before = data.size
                data.removeAll { it.createdAt < olderThanMs || it.attempts >= maxAttempts }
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
        )
    }
}
