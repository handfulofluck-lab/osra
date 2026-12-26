package com.familyshield.agent.social

import android.app.Application
import androidx.room.Room
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.ScanScopeDecision
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Every captured line is stored, also in a busy minute. The pace applies to the sending: the rest waits and follows. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SendingPaceTest {
    private val db = Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FamilyShieldDatabase::class.java)
        .allowMainThreadQueries().build()
    private val delivered = CopyOnWriteArrayList<String>()

    @Volatile private var online = true
    @Volatile private var clock: () -> Long = { 1_000_000L }
    private val start = System.currentTimeMillis()

    @After
    fun close() = db.close()

    @Test
    fun `45 messages in one minute all arrive, in order`() = runBlocking {
        val queue = queue()
        (1..35).forEach { queue.notification(it) }
        waitFor { stored() == 35 }
        queue.flush()
        assertEquals(texts(1..35), delivered)
        // Mutant: applying the pace before the line is stored.
        (36..45).forEach { queue.notification(it) }
        waitFor { stored() == 10 }
        queue.flush()
        assertEquals("the pace holds", 35, delivered.size)
        clock = { 1_059_999L }
        queue.flush()
        assertEquals("not before the minute is over", 35, delivered.size)
        clock = { 1_060_000L }
        queue.flush()
        assertEquals(texts(1..45), delivered)
        assertEquals(0, stored())
    }

    @Test
    fun `the rest follows by itself, without another message or a retry`() = runBlocking {
        val queue = queue()
        repeat(30) { queue.screen("a$it") }
        queue.flush()
        val from = System.nanoTime() / 1_000_000L
        clock = { 1_059_700L + System.nanoTime() / 1_000_000L - from }
        // Mutant: without the timer after a flush that sent nothing, they wait for the next message.
        repeat(3) { queue.screen("b$it") }
        queue.flush()
        assertEquals(30, delivered.size)
        waitFor { delivered.size == 33 }
    }

    @Test
    fun `200 messages of an offline time all arrive once and in order, and new ones with them`() = runBlocking {
        val queue = queue()
        online = false
        (1..200).forEach { queue.notification(it) }
        waitFor { stored() == 200 }
        queue.flush()
        online = true
        queue.notification(201)
        waitFor { stored() == 201 }
        var now = 1_000_000L
        clock = { now }
        repeat(5) {
            queue.flush()
            now += 60_000L
        }
        assertEquals(texts(1..201), delivered)
        assertEquals(0, stored())
    }

    @Test
    fun `messages that wait for their turn survive a restart of the app`() = runBlocking {
        val before = queue()
        (1..45).forEach { i ->
            before.notification(i)
            if (i == 35) {
                waitFor { stored() == 35 }
                before.flush()
            }
        }
        waitFor { stored() == 10 }
        queue().flush()
        assertEquals(texts(1..45), delivered)
    }

    @Test
    fun `a message that waited longer than a minute goes in any case`() = runBlocking {
        val queue = queue()
        repeat(30) { queue.screen("new$it") }
        queue.flush()
        // Mutant: holding everything back while the minute is full.
        assertTrue(queue.enqueueDurable("whatsapp", "Peer", "old", nowMs = start - 61_000L, occurrenceId = "old"))
        queue.screen("newest")
        val from = System.nanoTime() / 1_000_000L
        clock = { 1_059_500L + System.nanoTime() / 1_000_000L - from }
        queue.flush()
        assertEquals(31, delivered.size)
        assertEquals("old", delivered.last())
        // Mutant: no timer when the flush sent something but not everything.
        waitFor { delivered.last() == "newest" }
    }

    @Test
    fun `an SMS is taken in a busy minute too, and only once`() = runBlocking {
        val queue = queue()
        repeat(30) { queue.screen("a$it") }
        queue.flush()
        repeat(2) {
            assertTrue(queue.enqueueDurable("sms", "+971500000000", "hello", source = "sms", occurrenceId = "sms:1"))
        }
        assertEquals(1, stored())
    }

    @Test
    fun `messages of the same moment keep their order`() = runBlocking {
        val queue = queue()
        // Mutant: one free coroutine per message stores them in any order.
        (1..200).forEach { queue.notification(it, at = start) }
        waitFor { stored() == 200 }
        assertEquals(texts(1..200), db.pendingScanDao().oldestForScope(SCOPE, 500).map { it.text })
    }

    private fun texts(range: IntRange) = range.map { "message $it" }

    private fun SocialScanQueue.notification(i: Int, at: Long = start + i) = enqueue(
        app = "whatsapp", contact = "Group", text = "message $i", nowMs = at,
        source = ScanQueuePolicy.SOURCE_NOTIFICATION, occurrenceId = "chat-$i:$at",
    )

    private suspend fun SocialScanQueue.screen(text: String) =
        assertTrue(enqueueDurable("whatsapp", "Peer", text, occurrenceId = text))

    private suspend fun stored() = db.pendingScanDao().count()

    private suspend fun waitFor(what: suspend () -> Boolean) = withTimeout(10_000) { while (!what()) delay(5) }

    private fun queue(): SocialScanQueue {
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                if (!online) throw IOException("synthetic offline")
                val items = inv.getArgument<SocialScanBatchDto>(0).items
                delivered += items.map { it.text }
                SocialScanBatchResultDto(items.map { SocialScanItemResultDto(ok = true) })
            },
        )
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child"
                    "deviceId" -> "device"
                    "classifyPairingState" -> PairingDecision(
                        state = PairingLifecycleState.PAIRED,
                        canSignAndUpload = true,
                        managed = ManagedDecision.MANAGED,
                        mayCollect = true,
                        scanScopeDecision = ScanScopeDecision.Value(SCOPE),
                        collectScope = SCOPE,
                    )
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        val context = RuntimeEnvironment.getApplication()
        return SocialScanQueue(api, settings, rules, db.pendingScanDao(), context, Mockito.mock(ConsentState::class.java)).also {
            it.retryScheduler = {}
            it.reconnectWatcher = {}
            it.elapsedClock = { clock() }
        }
    }

    private companion object {
        const val SCOPE = "child:device"
    }
}
