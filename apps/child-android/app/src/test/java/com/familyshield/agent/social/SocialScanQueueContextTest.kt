package com.familyshield.agent.social

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialContextUploadResultDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Queue-level integration tests for #1305 item 7 / ADR-0051 (Codex #1305 7254047937):
 * - `ok` alone (without a concerning `contextReceipt`) NEVER triggers `postSocialContext`.
 * - A concerning `contextReceipt` matching `occurrenceId` uploads up to 3 before lines and
 *   subsequent lines up to 3 after lines via `POST /v1/social/context`, keeping scope keys local.
 * - `contextEnabled = false` (production default) never buffers or uploads context.
 */
class SocialScanQueueContextTest {

    private val scope = ConversationScope(
        pairingGeneration = "gen-test-1",
        appPackage = "com.whatsapp",
        verifiedChatKey = "verified-chat-1",
    )

    private fun staged(id: String, elapsed: Long, dir: Direction, text: String) = StagedChatLine(
        scope = scope,
        occurrenceId = id,
        observedAtElapsedMs = elapsed,
        direction = dir,
        redactedText = text,
    )

    // Mutant: treating ok=true as permission to upload context, omitting before/after, or uploading
    // when contextEnabled=false fails this test.
    @Test
    fun `uploads context only on concerning receipt and never on benign ok or disabled flag`() = runBlocking {
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val dao = object : PendingScanDao {
            private var nextId = 1L
            override suspend fun insert(row: PendingScanEntity): Long {
                val id = nextId++
                rows += row.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long = 1L
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> =
                rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) {
                rows.removeIf { it.id == id }
            }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
        }

        val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
        val scanBatchResults = ArrayDeque<List<SocialScanItemResultDto>>()
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto): SocialScanBatchResultDto =
                SocialScanBatchResultDto(scanBatchResults.removeFirst())

            override suspend fun postSocialContext(body: SocialContextUploadDto): SocialContextUploadResultDto {
                contextUploads += body
                return SocialContextUploadResultDto(ok = true, alertUpdated = true)
            }
        }
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(settings.deviceId()).thenReturn("dev-1")
        val rules = Mockito.mock(RuleRepository::class.java)
        val appContext = Mockito.mock(Context::class.java)

        val queue = SocialScanQueue(api, settings, rules, dao, appContext)
        queue.elapsedClock = { 5_500L }

        // 1. Default OFF: zero uploads even when staged lines arrive.
        assertEquals(false, queue.contextEnabled)
        queue.stagedContextSink.onLine(staged("occ-off", 1_000L, Direction.INBOUND, "ignored while off"))
        assertEquals(0, queue.contextBuffer.trackedScopeCount)

        // 2. Enable staging context.
        queue.contextEnabled = true
        queue.stagedContextSink.onLine(staged("occ-1", 1_000L, Direction.INBOUND, "before 1"))
        queue.stagedContextSink.onLine(staged("occ-2", 2_000L, Direction.OUTBOUND, "before 2"))
        queue.stagedContextSink.onLine(staged("occ-benign", 3_000L, Direction.INBOUND, "hello friend"))
        queue.stagedContextSink.onLine(staged("occ-flag", 4_000L, Direction.INBOUND, "flagged message"))

        // Insert the newer row first to exercise the real DAO's createdAt ordering.
        queue.enqueue("whatsapp", "Peer", "flagged message", nowMs = 4_000L, occurrenceId = "occ-flag")
        withTimeout(2_000) {
            while (rows.isEmpty()) yield()
        }
        queue.enqueue("whatsapp", "Peer", "hello friend", nowMs = 3_000L, occurrenceId = "occ-benign")
        withTimeout(2_000) {
            while (rows.size < 2 || queue.contextBuffer.trackedOccurrenceCount < 4) yield()
        }

        // Benign gets ok=true without receipt; flagged gets ok=true, flagged=true, contextReceipt.
        scanBatchResults.addLast(
            listOf(
                SocialScanItemResultDto(ok = true, flagged = false, contextReceipt = null),
                SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "v1.receipt.xyz"),
            ),
        )
        queue.flush()

        assertEquals(1, contextUploads.size)
        val first = contextUploads[0]
        assertEquals("dev-1", first.deviceId)
        assertEquals("v1.receipt.xyz", first.receipt)
        assertEquals(listOf("before 1", "before 2", "hello friend"), first.before?.map { it.text })
        assertEquals(listOf("inbound", "outbound", "inbound"), first.before?.map { it.direction })
        assertTrue(first.after == null)

        // Subsequent line triggers incremental post-context upload.
        queue.stagedContextSink.onLine(staged("occ-after-1", 6_000L, Direction.OUTBOUND, "after 1"))
        withTimeout(2_000) {
            while (contextUploads.size < 2) yield()
        }
        assertEquals(listOf("after 1"), contextUploads[1].after?.map { it.text })
        assertEquals(listOf("outbound"), contextUploads[1].after?.map { it.direction })

        // Scope invalidation wipes the pending window immediately.
        queue.stagedContextSink.onScopeInvalidated(scope)
        withTimeout(2_000) {
            while (queue.contextBuffer.pendingWindowCount > 0) yield()
        }
        assertEquals(0, queue.contextBuffer.trackedScopeCount)
    }

    @Test
    fun `identical text at one timestamp keeps each row's occurrence identity`() = runBlocking {
        // Mutant: key pending occurrences by content and the first row resolves the second line's context.
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val dao = object : PendingScanDao {
            private var nextId = 1L
            override suspend fun insert(row: PendingScanEntity): Long {
                val id = nextId++
                rows += row.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long = 1L
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> = rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) { rows.removeIf { it.id == id } }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
        }
        val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto): SocialScanBatchResultDto =
                SocialScanBatchResultDto(listOf(
                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "receipt-A"),
                    SocialScanItemResultDto(ok = true, flagged = false, contextReceipt = null),
                ))
            override suspend fun postSocialContext(body: SocialContextUploadDto): SocialContextUploadResultDto {
                contextUploads += body
                return SocialContextUploadResultDto(ok = true, alertUpdated = true)
            }
        }
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(settings.deviceId()).thenReturn("dev-1")
        val queue = SocialScanQueue(api, settings, Mockito.mock(RuleRepository::class.java), dao, Mockito.mock(Context::class.java))
        queue.contextEnabled = true
        queue.elapsedClock = { 1_500L }
        queue.stagedContextSink.onLine(staged("occ-a", 1_000L, Direction.INBOUND, "first context"))
        queue.stagedContextSink.onLine(staged("occ-b", 1_000L, Direction.INBOUND, "second context"))
        queue.enqueue("whatsapp", "Peer", "repeat", nowMs = 1_000L, occurrenceId = "occ-a")
        withTimeout(2_000) {
            while (rows.isEmpty()) yield()
        }
        queue.enqueue("whatsapp", "Peer", "repeat", nowMs = 1_000L, occurrenceId = "occ-b")
        withTimeout(2_000) {
            while (rows.size < 2 || queue.contextBuffer.trackedOccurrenceCount < 2) yield()
        }

        queue.flush()

        assertEquals(null, contextUploads.single().before)
        assertEquals(listOf("second context"), contextUploads.single().after?.map { it.text })
    }
}
