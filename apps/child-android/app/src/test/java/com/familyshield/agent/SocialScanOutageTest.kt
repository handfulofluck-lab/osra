package com.familyshield.agent

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.ScanScopeDecision
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.ScanRetryState
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.social.SwitchOffMarks
import java.io.IOException
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito
import retrofit2.HttpException
import retrofit2.Response

/**
 * #1900: a chat line must survive a phone that is offline for longer than eight tries.
 *
 * The outage, countdown, 48-hour, first-failure, backlog and withdrawal rows are adapted from Hydrogen's
 * `SocialScanOutageRetentionTest` (#1901).
 */
class SocialScanOutageTest {

    @Test
    fun `a line survives more than eight tries that fail on the way and arrives afterwards`() = runBlocking {
        // Mutant: bumpAttempts for the failed rows (main before #1900) deletes the line at the ninth flush.
        val modes = mapOf<String, () -> SocialScanBatchResultDto>(
            "no connection" to { throw IOException("synthetic offline") },
            "http 500" to { throw http(500) },
            "http 503" to { throw http(503) },
            "http 429" to { throw http(429) },
            "http 401, the phone's clock is wrong" to { throw http(401) },
            "http 408" to { throw http(408) },
            "other number of answers" to { SocialScanBatchResultDto(emptyList()) },
        )
        for ((label, fail) in modes) {
            val rig = Rig(rows = lines(1))
            rig.answer = { fail() }
            repeat(ScanQueuePolicy.MAX_ATTEMPTS + 4) { rig.flush() }
            assertEquals("$label: the line is still there", 1, rig.dao.rows().size)
            assertEquals("$label: no try was counted", 0, rig.dao.rows().single().attempts)
            assertEquals("$label: every failed flush asks for a retry", ScanQueuePolicy.MAX_ATTEMPTS + 4, rig.retries)

            rig.answer = ::allOk
            rig.flush()
            assertEquals("$label: delivered once the server answers", listOf("line-1"), rig.delivered)
            assertTrue("$label: and gone from the queue", rig.dao.rows().isEmpty())
        }
    }

    @Test
    fun `what the server itself refuses still counts to eight`() = runBlocking {
        val refusals = mapOf<String, (SocialScanBatchDto) -> SocialScanBatchResultDto>(
            "whole request 400" to { _ -> throw http(400) },
            "item refused" to { b -> SocialScanBatchResultDto(b.items.map { SocialScanItemResultDto(ok = false, reason = "invalid_payload") }) },
        )
        for ((label, refuse) in refusals) {
            val rig = Rig(rows = lines(1))
            rig.answer = refuse
            repeat(ScanQueuePolicy.MAX_ATTEMPTS) { rig.flush() }
            assertEquals(label, ScanQueuePolicy.MAX_ATTEMPTS, rig.dao.rows().single().attempts)
            rig.flush()
            assertTrue("$label: dropped", rig.dao.rows().isEmpty())
            assertEquals("$label: not sent a ninth time", ScanQueuePolicy.MAX_ATTEMPTS, rig.posts.size)
            assertEquals("$label: a refusal asks for no retry", 0, rig.retries)
        }
    }

    @Test
    fun `lines older than seven days are deleted unsent`() = runBlocking {
        val old = System.currentTimeMillis() - WaitingData.MAX_AGE_MS - 60_000L
        val rig = Rig(rows = listOf(row(1, "stale", old)))
        rig.flush()
        assertTrue(rig.posts.isEmpty())
        assertTrue(rig.dao.rows().isEmpty())
    }

    @Test
    fun `a flush stops at the first failure on the way`() = runBlocking {
        // Mutant: without the stop, fifty lines make nine requests into a dead connection.
        val rig = Rig(rows = lines(50))
        rig.answer = { throw IOException("synthetic offline") }
        rig.flush()
        assertEquals(1, rig.posts.size)
        assertEquals(50, rig.dao.rows().size)
        assertTrue(rig.dao.rows().all { it.attempts == 0 })
    }

    @Test
    fun `a refused request does not stop the lines behind it`() = runBlocking {
        val rig = Rig(rows = lines(12))
        rig.answer = { b -> if (b.items.any { it.text == "line-1" }) throw http(400) else allOk(b) }
        rig.flush()
        assertEquals((7..12).map { "line-$it" }, rig.delivered)
        assertEquals(List(6) { 1 }, rig.dao.rows().map { it.attempts })
    }

    @Test
    fun `one line the server always fails on holds nobody else up`() = runBlocking {
        // Without the count, such a line would otherwise block the queue until its seven days end.
        val faults = mapOf<String, () -> SocialScanBatchResultDto>(
            "http 500" to { throw http(500) },
            "other number of answers" to { SocialScanBatchResultDto(emptyList()) },
        )
        for ((label, fail) in faults) {
            val rig = Rig(rows = lines(8))
            rig.answer = { b -> if (b.items.any { it.text == "line-2" }) fail() else allOk(b) }
            repeat(8) { rig.flush() }
            assertEquals(label, (1..8).filter { it != 2 }.map { "line-$it" }.toSet(), rig.delivered.toSet())
            assertEquals("$label: nothing arrives twice", 7, rig.delivered.size)
            assertEquals("$label: the line itself is kept for later", listOf("line-2"), rig.dao.rows().map { it.text })

            rig.answer = ::allOk
            rig.flush()
            assertTrue(label, rig.dao.rows().isEmpty())
        }
    }

    // Mutant: taking it for "the server is away" holds up the six lines behind it, and any new one.
    @Test
    fun `a line the server can't finish lets the others go on, and its request goes one by one later`() = runBlocking {
        val rig = Rig(rows = lines(12))
        rig.answer = { b -> if (b.items.any { it.text == "line-2" }) throw unfinished() else allOk(b) }
        rig.queue.flush()
        assertEquals("the lines behind it, in the same flush", (7..12).map { "line-$it" }, rig.delivered)
        assertEquals(2, rig.posts.size)
        assertEquals("the sweep is asked for", 1, rig.retries)

        assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "new", occurrenceId = "new"))
        rig.queue.flush()
        assertEquals("a new line doesn't wait either", "new", rig.delivered.last())
        assertEquals("and goes without the ones that rest", 3, rig.posts.size)
        rig.passes(28_000L)
        rig.queue.flush()
        assertEquals("they rest as long as the server said", 3, rig.posts.size)

        rig.passes(2_000L)
        rig.queue.flush()
        assertEquals("then each alone", List(6) { 1 }, rig.posts.drop(3).map { it.items.size })
        assertEquals((listOf(1) + (3..12)).map { "line-$it" }.toSet() + "new", rig.delivered.toSet())
        assertEquals("nothing arrives twice", 12, rig.delivered.size)
        assertEquals("line-2" to 0, rig.dao.rows().single().let { it.text to it.attempts })
        val sent = rig.posts.flatMap { it.items }.filter { it.text == "line-2" }.map { it.eventId }
        assertEquals("the same ID on every try", 1, sent.toSet().size)

        rig.answer = ::allOk
        rig.passes(30_000L)
        rig.queue.flush()
        assertTrue(rig.dao.rows().isEmpty())
    }

    // Mutant: without a timer the five good ones wait for the next line or the sweep.
    @Test
    fun `the lines that went with an unfinished one follow by themselves`() = runBlocking {
        for (flushBetween in listOf(false, true)) {
            val rig = Rig(rows = lines(6))
            rig.answer = { b -> if (b.items.any { it.text == "line-2" }) throw unfinished(restS = 1) else allOk(b) }
            rig.queue.flush()
            // For example at new rules: it cancels the timer and has to start it again.
            if (flushBetween) rig.queue.flush()
            withTimeout(10_000) { while (rig.queue.pendingCountForCurrentScope() > 1) delay(20) }
            assertEquals(listOf("line-2"), rig.dao.rows().map { it.text })
            delay(1_500)
            assertEquals("the line itself waits for the sweep or a new line", 7, rig.posts.size)
        }
    }

    // Mutant: counting them without a new start after an answer stops here although the server is well.
    @Test
    fun `three unfinished requests with good ones between them stop nothing`() = runBlocking {
        val rig = Rig(rows = lines(48))
        rig.answer = { b -> if (b.items.any { it.text in setOf("line-2", "line-14", "line-26") }) throw unfinished() else allOk(b) }
        rig.queue.flush()
        assertEquals(8, rig.posts.size)
        assertEquals(30, rig.delivered.size)
    }

    // Mutant: never giving up sends fifty requests per flush to a server that can't finish anything.
    @Test
    fun `when the server finishes nothing, everybody waits after three requests`() = runBlocking {
        val rig = Rig(rows = lines(50))
        rig.answer = { throw unfinished() }
        rig.queue.flush()
        assertEquals(3, rig.posts.size)
        rig.queue.flush()
        assertEquals("the wait has begun", 3, rig.posts.size)
        repeat(5) { rig.flush() }
        assertEquals("three per try, also one by one", 18, rig.posts.size)
        assertTrue(rig.dao.rows().size == 50 && rig.dao.rows().all { it.attempts == 0 })
        rig.answer = ::allOk
        repeat(3) { rig.flush() }
        assertTrue(rig.dao.rows().isEmpty())
    }

    @Test
    fun `any other 503 is about the server and stops at the first request`() = runBlocking {
        val rig = Rig(rows = lines(12))
        rig.answer = { throw http(503) }
        rig.queue.flush()
        rig.queue.flush()
        assertEquals(1, rig.posts.size)
        assertFalse(ScanQueuePolicy.isUnfinished(503, null))
        assertFalse(ScanQueuePolicy.isUnfinished(500, """{"error":"try_again"}"""))
    }

    @Test
    fun `the word for an unfinished line is the server's`() {
        val api = generateSequence(java.io.File("").absoluteFile) { it.parentFile }
            .map { java.io.File(it, "services/api/src/lib/uploadReceipt.ts") }.first { it.isFile }.readText()
        val word = Regex("""UPLOAD_UNFINISHED = "([a-z_]+)";""").find(api)!!.groupValues[1]
        assertTrue(ScanQueuePolicy.isUnfinished(503, """{"error":"$word"}"""))
    }

    @Test
    fun `more failing lines than one flush holds do not hide the lines behind them`() = runBlocking {
        // Mutant: reading only a flush's worth, without the lines set aside, never reaches the good ones.
        val rig = Rig(rows = lines(60))
        rig.answer = { b -> if (b.items.any { it.text.removePrefix("line-").toInt() <= 54 }) throw http(500) else allOk(b) }
        repeat(40) { rig.flush() }
        assertEquals((55..60).map { "line-$it" }, rig.delivered.sortedBy { it.removePrefix("line-").toInt() })
        assertEquals(54, rig.dao.rows().size)
    }

    @Test
    fun `a backlog larger than one flush keeps going by itself`() = runBlocking {
        val rig = Rig(rows = lines(55))
        rig.flush()
        assertEquals(50, rig.delivered.size)
        withTimeout(10_000) { while (rig.dao.rows().isNotEmpty()) delay(50) }
        assertEquals("the newest request first", ((50..55) + (1..49)).map { "line-$it" }, rig.delivered)
    }

    @Test
    fun `sending a backlog leaves room for the lines that arrive now`() = runBlocking {
        // Mutant: counting old lines against the per-minute pace makes the new line wait for a minute.
        val rig = Rig(rows = lines(40, createdAt = System.currentTimeMillis() - 3_600_000L))
        rig.flush()
        assertEquals(40, rig.delivered.size)
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "new line", source = "notification", occurrenceId = "n-1"))
        assertEquals(listOf("new line"), rig.dao.rows().map { it.text })
        rig.flush()
        assertEquals("new line", rig.delivered.last())
    }

    @Test
    fun `while offline a new line waits instead of trying at once`() = runBlocking {
        val rig = Rig(rows = lines(1))
        rig.answer = { throw IOException("synthetic offline") }
        repeat(3) { rig.flush() } // the next automatic try is now 8 s away
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "new line", source = "screen", occurrenceId = "s-1"))
        delay(SocialScanQueue.OPEN_CHAT_FLUSH_DELAY_MS + 700)
        assertEquals(3, rig.posts.size)
    }

    @Test
    fun `coming back online sends at once`() = runBlocking {
        val rig = Rig(rows = lines(3))
        rig.answer = { throw IOException("synthetic offline") }
        repeat(6) { rig.flush() }
        rig.answer = ::allOk
        rig.onReconnect!!.invoke()
        withTimeout(1_500) { while (rig.dao.rows().isNotEmpty()) delay(20) }
        assertEquals(listOf("line-1", "line-2", "line-3"), rig.delivered)
    }

    @Test
    fun `a delivered queue starts no reconnect watch`() = runBlocking {
        val rig = Rig(rows = lines(3))
        rig.flush()
        assertEquals(null, rig.onReconnect)
        assertEquals(0, rig.retries)
    }

    @Test
    fun `an end of protection deletes the waiting lines at once and none is sent later`() = runBlocking {
        val rig = Rig(rows = lines(20))
        rig.answer = { throw IOException("synthetic offline") }
        rig.flush()
        rig.pause()
        rig.end(ProtectionEnd.Kind.FINAL)
        withTimeout(1_500) { while (rig.dao.rows().isNotEmpty()) delay(20) }
        assertFalse("nothing is stored after the end", rig.queue.enqueueDurable("whatsapp", "Peer", "during", occurrenceId = "d"))
        assertTrue(rig.dao.rows().isEmpty())

        rig.answer = ::allOk
        rig.resume()
        rig.flush()
        assertTrue(rig.delivered.isEmpty())
    }

    @Test
    fun `offline for three days, then protection ends for good, the way back sends nothing, not even a try`() = runBlocking {
        // ADR-0094, row 11. No request ever went out for these lines, so nothing but the end itself can delete them.
        val rig = Rig(rows = lines(20, createdAt = System.currentTimeMillis() - 3 * 24 * 3_600_000L))
        rig.pause()
        rig.end(ProtectionEnd.Kind.FINAL)
        withTimeout(1_500) { while (rig.dao.rows().isNotEmpty()) delay(20) }
        rig.resume()
        rig.queue.flush()
        delay(200)
        assertEquals("no request at all", 0, rig.posts.size)
        assertTrue(rig.dao.rows().isEmpty())
    }

    @Test
    fun `any other pause keeps the waiting lines, and they go out when it ends`() = runBlocking {
        // Mutant: deleting at every pause loses what was read while everything was allowed.
        for (kind in listOf(null, ProtectionEnd.Kind.PAUSE, ProtectionEnd.Kind.UNKNOWN)) {
            val rig = Rig(rows = lines(3))
            rig.pause()
            kind?.let(rig::end)
            rig.flush()
            delay(100)
            assertEquals("$kind: kept", 3, rig.dao.rows().size)
            assertTrue("$kind: nothing sent", rig.posts.isEmpty())
            assertFalse("$kind: nothing new stored", rig.queue.enqueueDurable("whatsapp", "Peer", "during", occurrenceId = "d"))

            rig.resume()
            withTimeout(1_500) { while (rig.dao.rows().isNotEmpty()) delay(20) }
            assertEquals("$kind", listOf("line-1", "line-2", "line-3"), rig.delivered)
        }
    }

    @Test
    fun `the seven days go on during a pause`() = runBlocking {
        val now = System.currentTimeMillis()
        val rig = Rig(rows = listOf(row(1, "stale", now - WaitingData.MAX_AGE_MS - 60_000L), row(2, "young", now)))
        rig.pause()
        rig.flush()
        assertEquals(listOf("young"), rig.dao.rows().map { it.text })
        assertTrue(rig.posts.isEmpty())
    }

    @Test
    fun `paused first and ended later deletes when the word arrives`() = runBlocking {
        val rig = Rig(rows = lines(3))
        rig.pause()
        rig.flush()
        assertEquals(3, rig.dao.rows().size)
        rig.end(ProtectionEnd.Kind.FINAL)
        withTimeout(1_500) { while (rig.dao.rows().isNotEmpty()) delay(20) }
        assertTrue(rig.posts.isEmpty())
    }

    @Test
    fun `a restart during a pause keeps the lines, a restart after an end deletes them`() = runBlocking {
        val paused = Rig(rows = lines(2), pausedAtStart = true)
        paused.queue.flush()
        assertEquals(2, paused.dao.rows().size)
        assertTrue(paused.posts.isEmpty())

        // The app was ended between the server's word and the delete. Protection may be back before the first flush.
        val ended = Rig(rows = lines(2), pausedAtStart = true, endedAtStart = ProtectionEnd.Kind.FINAL)
        ended.resume()
        ended.queue.flush()
        assertTrue(ended.dao.rows().isEmpty())
        assertTrue(ended.posts.isEmpty())
    }

    @Test
    fun `an upload refused because of a pause counts against no line`() = runBlocking {
        // Mutant: a pause the server knows of before the phone would use up all eight tries within seconds.
        val refusals = ScanQueuePolicy.PAUSE_REASONS.associateWith { reason ->
            { b: SocialScanBatchDto -> SocialScanBatchResultDto(b.items.map { SocialScanItemResultDto(ok = false, reason = reason) }) }
        } + mapOf("http 428" to { _: SocialScanBatchDto -> throw http(428) })
        for ((label, refuse) in refusals) {
            val rig = Rig(rows = lines(12))
            rig.answer = refuse
            repeat(ScanQueuePolicy.MAX_ATTEMPTS + 2) { rig.flush() }
            assertEquals(label, List(12) { 0 }, rig.dao.rows().map { it.attempts })
            assertEquals("$label: one request per flush", ScanQueuePolicy.MAX_ATTEMPTS + 2, rig.posts.size)
        }
    }

    @Test
    fun `the pause reasons are the server's`() {
        val api = generateSequence(java.io.File("").absoluteFile) { it.parentFile }
            .map { java.io.File(it, "services/api/src/lib") }.first { it.isDirectory }
        val union = java.io.File(api, "consent.ts").readLines().first { it.trim().startsWith("reason?:") } +
            java.io.File(api, "marketGate.ts").readLines().first { it.startsWith("export type ChildGateReason") }
        assertEquals(Regex("\"([a-z_]+)\"").findAll(union).map { it.groupValues[1] }.toSet(), ScanQueuePolicy.PAUSE_REASONS)
    }

    @Test
    fun `the phone drops a line before the server forgets its receipt`() {
        val dayMs = 86_400_000L
        // Kept longer than the receipt, a line sent again after a lost reply would be stored twice.
        val api = generateSequence(java.io.File("").absoluteFile) { it.parentFile }
            .map { java.io.File(it, "services/api/src/lib/uploadReceipt.ts") }.first { it.isFile }.readText()
        val days = Regex("""UPLOAD_RECEIPT_RETENTION_MS = (\d+) \* 86_400_000;""").find(api)!!.groupValues[1].toLong()
        assertTrue(com.familyshield.agent.data.WaitingData.MAX_AGE_MS + dayMs <= days * dayMs)
    }

    @Test
    fun `the queue listens from the start of the app`() {
        val app = java.io.File("src/main/java/com/familyshield/agent/FamilyShieldApp.kt").readText()
        assertTrue(app.substringAfter("override fun onCreate()").contains("entry.socialScanQueue()"))
    }

    @Test
    fun `a line from a permission that ended unseen is deleted at the server's word`() = runBlocking {
        val rig = Rig(rows = lines(2))
        rig.answer = { b ->
            SocialScanBatchResultDto(b.items.map { SocialScanItemResultDto(ok = it.text == "line-2", reason = if (it.text == "line-2") null else "consent_period_ended") })
        }
        rig.flush()
        assertTrue(rig.dao.rows().isEmpty())
        assertEquals(1, rig.posts.size)
    }

    @Test
    fun `a pause, an end or a new pairing in the middle of a flush stops before the next request`() = runBlocking {
        val events = mapOf<String, Pair<(Rig) -> Unit, Int>>(
            "pause" to ({ r: Rig -> r.pause() } to 12),
            "end" to ({ r: Rig -> r.end(ProtectionEnd.Kind.FINAL) } to 0),
            "pairing" to ({ r: Rig -> r.changePairing() } to 0),
        )
        for ((label, case) in events) {
            val rig = Rig(rows = lines(18))
            rig.answer = { b -> case.first(rig); allOk(b) }
            rig.flush()
            assertEquals(label, 1, rig.posts.size)
            withTimeout(1_500) { while (rig.dao.rows().size != case.second) delay(20) }
            delay(100)
            assertEquals(label, case.second, rig.dao.rows().size)
            assertEquals(label, 1, rig.posts.size)
        }
    }

    @Test
    fun `unpairing or pairing again deletes the waiting lines at once`() = runBlocking {
        val rig = Rig(rows = lines(9))
        rig.answer = { throw IOException("synthetic offline") }
        rig.flush()
        rig.changePairing()
        // The next flush may get the lock before the delete that was started; it must delete first, not send.
        rig.answer = ::allOk
        rig.flush()
        assertTrue(rig.dao.rows().isEmpty())
        assertTrue(rig.delivered.isEmpty())
        assertTrue("lines of the new pairing are taken", rig.queue.enqueueDurable("whatsapp", "Peer", "after", occurrenceId = "a"))
        rig.flush()
        assertEquals(listOf("after"), rig.delivered)
    }

    @Test
    fun `lines of an earlier pairing are not sent when the app was killed before the delete`() = runBlocking {
        // Mutant: reading the queue without the scope sends them with the present child and device. No event reaches
        // this process: the pairing changed in the one that was killed, and only the lines themselves tell.
        val now = System.currentTimeMillis()
        val old = lines(8).map { it.copy(scanScope = "earlier-child:earlier-device") }
        val rig = Rig(rows = old + row(9, "no scope", now).copy(scanScope = null) + row(10, "new pairing", now))
        rig.flush()
        assertEquals(listOf("new pairing"), rig.delivered)
        assertTrue("and they are gone", rig.dao.rows().isEmpty())
    }

    @Test
    fun `when the delete fails nothing is sent until it works`() = runBlocking {
        val rig = Rig(rows = lines(2))
        rig.dao.failDeleteAll = true
        rig.changePairing()
        rig.flush()
        assertTrue(rig.posts.isEmpty())
        assertFalse(rig.queue.enqueueDurable("whatsapp", "Peer", "new", occurrenceId = "n"))
        rig.dao.failDeleteAll = false
        rig.flush()
        assertTrue(rig.posts.isEmpty())
        assertTrue(rig.dao.rows().isEmpty())
    }

    @Test
    fun `a line being stored when the pairing changes is not left behind`() = runBlocking {
        val rig = Rig()
        rig.dao.insertStarted = CompletableDeferred()
        rig.dao.releaseInsert = CompletableDeferred()
        val storing = async { rig.queue.enqueueDurable("whatsapp", "Peer", "old pairing", occurrenceId = "o") }
        rig.dao.insertStarted!!.await()
        rig.changePairing()
        rig.dao.releaseInsert!!.complete(Unit)
        storing.await()
        rig.flush()
        assertTrue(rig.dao.rows().isEmpty())
        assertTrue(rig.posts.isEmpty())
    }

    @Test
    fun `a line keeps its own ID and settings period over every try`() = runBlocking {
        val rig = Rig()
        rig.period = "p1"
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Sam", "first"))
        rig.period = "p2"
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Sam", "second"))
        rig.answer = { throw IOException("offline") }
        rig.flush()
        rig.flush()
        rig.answer = ::allOk
        rig.flush()
        val tries = rig.posts.flatMap { it.items }.groupBy { it.text }
        assertEquals(3, tries.getValue("first").size)
        assertEquals("the period it was collected in", setOf<String?>("p1"), tries.getValue("first").map { it.consentPeriod }.toSet())
        assertEquals(setOf<String?>("p2"), tries.getValue("second").map { it.consentPeriod }.toSet())
        val ids = tries.mapValues { (_, sent) -> sent.map { it.eventId }.toSet() }
        assertEquals("one ID per line", listOf(1, 1), ids.values.map { it.size })
        assertEquals("two lines, two IDs", 2, ids.values.flatten().filterNotNull().toSet().size)
    }

    @Test
    fun `an ID the server knows from another line is replaced, and the answer counts`() = runBlocking {
        val rig = Rig()
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Sam", "hello"))
        rig.answer = { b -> SocialScanBatchResultDto(b.items.map { SocialScanItemResultDto(ok = false, reason = "event_id_reused") }) }
        rig.queue.flush()
        assertEquals(1, rig.dao.rows().single().attempts)
        rig.answer = ::allOk
        rig.queue.flush()
        val (before, after) = rig.posts.map { it.items.single().eventId }
        assertTrue(before != null && after != null && before != after)
        assertEquals(listOf("hello"), rig.delivered)
    }

    // Mutant: asking only when a line gets its turn takes the lines that waited for it into the new pairing.
    @Test
    fun `a line that was read before an end or a new pairing is not stored after it`() = runBlocking {
        val ends = mapOf<String, (Rig) -> Unit>(
            "new pairing" to { it.changePairing() },
            "final end, then protection again" to { it.end(ProtectionEnd.Kind.FINAL); it.pause(); it.resume() },
        )
        val ways = mapOf<String, (Rig) -> Unit>(
            "read in the open chat" to { it.queue.enqueue("whatsapp", "Peer", "before", occurrenceId = "b") },
            "notification" to { it.queue.enqueueNotification(listOf(notificationLine("before"))) { false } },
            "a caller that waits" to { launch(start = CoroutineStart.UNDISPATCHED) { it.queue.enqueueDurable("sms", "Peer", "before", occurrenceId = "b") } },
        )
        for ((end, change) in ends) for ((way, read) in ways) {
            val rig = Rig()
            rig.dao.insertStarted = CompletableDeferred()
            rig.dao.releaseInsert = CompletableDeferred()
            val first = async { rig.queue.enqueueDurable("whatsapp", "Peer", "being stored", occurrenceId = "s") }
            rig.dao.insertStarted!!.await()
            read(rig)
            delay(50) // it now waits for the line that is being stored
            change(rig)
            rig.dao.releaseInsert!!.complete(Unit)
            first.await()
            delay(50)
            assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "after", occurrenceId = "a"))
            assertEquals("$way, $end: on the phone", listOf("after"), rig.dao.rows().map { it.text })
            rig.flush()
            assertEquals("$way, $end: sent", listOf("after"), rig.delivered)
        }
    }

    // Mutant: asking for the period and the number when the line gets its turn.
    @Test
    fun `a line whose turn comes after a pause keeps the period and the number it was read under`() = runBlocking {
        val ways = mapOf<String, (Rig) -> Unit>(
            "read in the open chat" to { it.queue.enqueue("whatsapp", "Peer", "before", occurrenceId = "b") },
            "notification" to { it.queue.enqueueNotification(listOf(notificationLine("before"))) { false } },
            "a caller that waits" to { launch(start = CoroutineStart.UNDISPATCHED) { it.queue.enqueueDurable("sms", "Peer", "before", occurrenceId = "b") } },
        )
        for ((way, read) in ways) {
            val rig = Rig()
            rig.answer = { throw IOException("synthetic offline") }
            rig.period = "p1"
            rig.plan = 4
            rig.dao.insertStarted = CompletableDeferred()
            rig.dao.releaseInsert = CompletableDeferred()
            val first = async { rig.queue.enqueueDurable("whatsapp", "Peer", "being stored", occurrenceId = "s") }
            rig.dao.insertStarted!!.await()
            read(rig)
            delay(50) // it now waits for the line that is being stored
            rig.pause()
            rig.plan = null // "paused", 5
            rig.period = "p2"
            rig.plan = 6 // "running", 6
            rig.resume()
            rig.dao.releaseInsert!!.complete(Unit)
            first.await()
            withTimeout(5_000) { while (rig.dao.rows().size < 2) delay(5) }
            assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "after", occurrenceId = "a"))
            assertEquals(
                way,
                mapOf("being stored" to ("p1" to 4), "before" to ("p1" to 4), "after" to ("p2" to 6)),
                rig.dao.rows().associate { it.text to (it.consentPeriod to it.planVersion) },
            )
        }
    }

    // Mutant: reading only the clock loses the first line of the new pairing when both fall on one millisecond.
    @Test
    fun `a line read right after a new pairing is taken, also at the same millisecond`() = runBlocking {
        val rig = Rig()
        rig.queue.waitingClock = { 1_000L }
        rig.changePairing()
        assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "after", occurrenceId = "a"))
        assertEquals(listOf("after"), rig.dao.rows().map { it.text })
    }

    // Mutants: an end that takes the clock alone, or the last value of one app only.
    @Test
    fun `a new pairing on the same tick as an earlier change still tells the lines apart`() = runBlocking {
        val changes = mapOf<String, (Rig) -> Unit>(
            "another new pairing" to { it.changePairing() },
            "the app off and on again" to { it.marks.rulesArrived(mapOf("whatsapp" to false)); it.marks.rulesArrived(mapOf("whatsapp" to true)) },
            "a mark ahead of the clock, after a lost date" to { it.marks.takeBack(mapOf("whatsapp" to 3_601_000L)) },
        )
        for ((label, change) in changes) for (ticks in 0L..1L) for (last in listOf("whatsapp", "instagram")) {
            val rig = Rig()
            var now = 1_000L
            rig.queue.waitingClock = { now }
            change(rig)
            val before = rig.queue.readMoment("whatsapp")
            rig.queue.readMoment(last)
            now += ticks
            rig.changePairing()
            val after = rig.queue.readMoment("whatsapp")
            assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "before", occurrenceId = "b", readAtMs = before))
            assertTrue(rig.queue.enqueueDurable("whatsapp", "Peer", "after", occurrenceId = "a", readAtMs = after))
            assertEquals("$label, $ticks, $last: on the phone", listOf("after"), rig.dao.rows().map { it.text })
            rig.queue.flush()
            assertEquals("$label, $ticks, $last: sent", listOf("after"), rig.delivered)
        }
    }

    @Test
    fun `a pause alone keeps the line that is being stored`() = runBlocking {
        val rig = Rig()
        rig.dao.insertStarted = CompletableDeferred()
        rig.dao.releaseInsert = CompletableDeferred()
        val storing = async { rig.queue.enqueueDurable("whatsapp", "Peer", "before the pause", occurrenceId = "s") }
        rig.dao.insertStarted!!.await()
        rig.pause()
        rig.dao.releaseInsert!!.complete(Unit)
        assertTrue(storing.await())
        rig.flush()
        assertTrue(rig.posts.isEmpty())
        rig.resume()
        rig.flush()
        assertEquals(listOf("before the pause"), rig.delivered)
    }

    private fun notificationLine(text: String) = SocialScanQueue.NotificationLine(
        app = "whatsapp", appPackage = "com.whatsapp", contact = "Peer", text = text, redactedText = text,
        atMs = 1_000L, occurrenceId = text, sourceIdentity = "notification:key",
    )

    private class Rig(
        rows: List<PendingScanEntity> = emptyList(),
        pausedAtStart: Boolean = false,
        endedAtStart: ProtectionEnd.Kind? = null,
    ) {
        val dao = FakeDao(rows)
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val delivered = CopyOnWriteArrayList<String>()
        @Volatile var answer: (SocialScanBatchDto) -> SocialScanBatchResultDto = ::allOk
        @Volatile private var paused = pausedAtStart
        @Volatile private var ended = endedAtStart
        @Volatile var retries = 0
        @Volatile var period: String? = null
        @Volatile var plan: Int? = null
        @Volatile private var aheadMs = 0L
        @Volatile var onReconnect: (() -> Unit)? = null
        private val endListeners = CopyOnWriteArrayList<(ProtectionEnd.Kind) -> Unit>()
        private val consentListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()
        private val pairingListeners = CopyOnWriteArrayList<(String?, String?) -> Unit>()

        fun pause() {
            paused = true
            consentListeners.forEach { it(true) }
        }

        fun resume() {
            ended = null
            paused = false
            consentListeners.forEach { it(false) }
        }

        fun end(kind: ProtectionEnd.Kind) {
            ended = kind
            endListeners.forEach { it(kind) }
        }

        fun changePairing() = pairingListeners.forEach { it("child", "device") }

        private val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                val batch = inv.getArgument<SocialScanBatchDto>(0)
                posts += batch
                val result = answer(batch)
                batch.items.zip(result.results).filter { it.second.ok }.forEach { delivered += it.first.text }
                result
            },
        )
        private val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child"
                    "deviceId" -> "device"
                    "consentPeriodSync" -> period
                    "planVersionSync" -> plan
                    "classifyPairingState" -> paired(SCOPE)
                    "addPairingListener" -> {
                        pairingListeners += inv.getArgument<(String?, String?) -> Unit>(0)
                        null
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        private val consent = Mockito.mock(
            ConsentState::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "isPaused" -> paused
                    "removalReleased" -> ended == ProtectionEnd.Kind.FINAL
                    "addEndListener" -> {
                        endListeners += inv.getArgument<(ProtectionEnd.Kind) -> Unit>(0)
                        null
                    }
                    "addListener" -> {
                        consentListeners += inv.getArgument<(Boolean) -> Unit>(0)
                        null
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        private val rules = Mockito.mock(RuleRepository::class.java).also {
            Mockito.`when`(it.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        }
        val marks = SwitchOffMarks(null) { 1_000L }
        val queue = SocialScanQueue(
            api, settings, rules, dao, Mockito.mock(Context::class.java), consent, marks,
        ).also {
            it.retryScheduler = { retries += 1 }
            it.reconnectWatcher = { callback -> onReconnect = callback }
            it.waitingClock = { System.currentTimeMillis() + aheadMs }
        }

        fun passes(ms: Long) {
            aheadMs += ms
        }

        /** The next try, once the wait after a failed one is over. */
        suspend fun flush() {
            aheadMs += ScanRetryState.MAX_WAIT_MS
            queue.flush()
        }
    }

    private class FakeDao(rows: List<PendingScanEntity>) : PendingScanDao {
        private val data = Collections.synchronizedList(rows.toMutableList())
        private var nextId = rows.size + 1L
        @Volatile var failDeleteAll = false
        var insertStarted: CompletableDeferred<Unit>? = null
        var releaseInsert: CompletableDeferred<Unit>? = null

        fun rows(): List<PendingScanEntity> = synchronized(data) { data.toList() }

        override suspend fun insert(scan: PendingScanEntity): Long {
            insertStarted?.complete(Unit)
            releaseInsert?.await()
            return synchronized(data) { nextId++.also { data += scan.copy(id = it) } }
        }

        override suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long = 1L
        override suspend fun insertOnce(occurrenceId: String, scan: PendingScanEntity, committedAtMs: Long): Long? = insert(scan)
        override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
        override suspend fun scanMarksBetween(from: String, until: String): List<String> = emptyList()
        override suspend fun oldest(limit: Int): List<PendingScanEntity> = rows().sortedBy { it.createdAt }.take(limit)
        override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
            rows().filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
        override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> =
            rows().filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)

        override suspend fun delete(id: Long) { synchronized(data) { data.removeAll { it.id == id } } }
        override suspend fun bumpAttempts(id: Long) {
            synchronized(data) { data.replaceAll { if (it.id == id) it.copy(attempts = it.attempts + 1) else it } }
        }

        override suspend fun setEventId(id: Long, eventId: String) {
            synchronized(data) { data.replaceAll { if (it.id == id) it.copy(eventId = eventId) else it } }
        }

        override suspend fun count(): Int = data.size
        override suspend fun countForScope(scope: String): Int = rows().count { it.scanScope == scope }
        override suspend fun deleteOtherScopes(scope: String): Int = deleteWhere { it.scanScope != scope }
        override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
        override suspend fun newestOf(app: String): Long? = null
        override suspend fun deleteForApp(app: String): Int = deleteWhere { it.app == app }
        private fun deleteWhere(match: (PendingScanEntity) -> Boolean): Int = synchronized(data) {
            val before = data.size
            data.removeAll(match)
            before - data.size
        }

        override suspend fun deleteAll(): Int {
            if (failDeleteAll) throw IllegalStateException("synthetic delete failure")
            return synchronized(data) { data.size.also { data.clear() } }
        }

        override suspend fun deleteOldestOfFullestChat(): Int = 0
        override suspend fun apps(): List<String> = emptyList()
        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = synchronized(data) {
            val before = data.size
            data.removeAll { it.createdAt <= olderThanMs || it.attempts >= maxAttempts }
            before - data.size
        }
    }

    private companion object {
        const val SCOPE = "child:device"

        fun paired(scope: String) = PairingDecision(
            state = PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = ScanScopeDecision.Value(scope),
            collectScope = scope,
        )

        fun http(code: Int) = HttpException(Response.error<SocialScanBatchResultDto>(code, """{"error":"synthetic"}""".toResponseBody(null)))

        fun unfinished(restS: Int = 30) = HttpException(
            Response.error<SocialScanBatchResultDto>(
                """{"error":"try_again"}""".toResponseBody(null),
                okhttp3.Response.Builder().code(503).message("synthetic").protocol(okhttp3.Protocol.HTTP_1_1)
                    .request(okhttp3.Request.Builder().url("http://localhost/").build()).header("Retry-After", "$restS").build(),
            ),
        )

        fun allOk(batch: SocialScanBatchDto) = SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })

        fun row(id: Long, text: String, createdAt: Long) =
            PendingScanEntity(
                id = id, app = "whatsapp", contact = "Peer", text = text, source = "notification", createdAt = createdAt,
                scanScope = SCOPE,
            )

        fun lines(count: Int, createdAt: Long = System.currentTimeMillis() - 300_000L) =
            (1..count).map { row(it.toLong(), "line-$it", createdAt + it) }
    }
}
