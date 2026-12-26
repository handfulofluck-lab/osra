package com.familyshield.agent.social

import android.app.Application
import androidx.room.Room
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.PendingScanEntity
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
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.HttpException
import retrofit2.Response

/** Every captured line is stored, also in a busy minute. The pace applies to the sending: the rest waits and follows. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SendingPaceTest {
    private var db = open()
    private val delivered = CopyOnWriteArrayList<String>()

    private val requests = CopyOnWriteArrayList<List<String>>()

    @Volatile private var online = true
    @Volatile private var answersAfterMs = 0L
    @Volatile private var reconnected: () -> Unit = {}
    @Volatile private var failsOn: String? = null
    @Volatile private var clock: () -> Long = { 1_000_000L }
    @Volatile private var aheadMs = 0L
    private val start = System.currentTimeMillis()

    /** A database file, so that a test can really close it and open it again. */
    private fun open() = Room.databaseBuilder(RuntimeEnvironment.getApplication(), FamilyShieldDatabase::class.java, "pace.db")
        .allowMainThreadQueries().build()

    private val queues = CopyOnWriteArrayList<SocialScanQueue>()

    /** The app ends first: a timer of a queue that is still alive would use the closed database, and both wait for ever. */
    private fun closeDatabase() {
        runBlocking { queues.forEach { it.shutDown() } }
        queues.clear()
        db.close()
    }

    @After
    fun close() {
        closeDatabase()
        RuntimeEnvironment.getApplication().deleteDatabase("pace.db")
    }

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
    fun `after an offline time a new message goes with the first request`() = aNewMessageGoesFirst(500L)

    @Test
    fun `it does with a slow server too`() = aNewMessageGoesFirst(2_000L)

    private fun aNewMessageGoesFirst(serverMs: Long) = runBlocking {
        waitingFromOffline(300)
        val queue = queue()
        online = false
        queue.notification(301)
        waitFor { stored() == 301 }
        queue.flush()
        assertEquals(301, stored())
        answersAfterMs = serverMs
        online = true
        // Only the reconnect; the test sends nothing itself.
        reconnected()
        waitFor(30_000) { stored() == 251 }
        assertEquals(texts(296..301), requests[0])
        assertEquals(texts(1..44), requests.subList(1, 9).flatten())
    }

    @Test
    fun `300 messages of an offline time and a new one all arrive once after one reconnect`() = runBlocking {
        waitingFromOffline(300)
        val queue = queue()
        online = false
        queue.notification(301)
        waitFor { stored() == 301 }
        queue.flush()
        online = true
        reconnected()
        waitFor(60_000) { stored() == 0 }
        assertEquals(301, delivered.size)
        assertEquals(texts(1..301).toSet(), delivered.toSet())
        // What isn't in the first request of a batch comes in the order of time.
        val behind = requests.chunked(9).flatMap { it.drop(1) }.flatten()
        assertEquals(behind.sortedBy { it.removePrefix("message ").toInt() }, behind)
    }

    @Test
    fun `messages that wait for their turn survive the end of the app, each one arrives once`() = runBlocking {
        val before = queue()
        (1..35).forEach { before.notification(it) }
        waitFor { stored() == 35 }
        before.flush()
        (36..45).forEach { before.notification(it) }
        waitFor { stored() == 10 }
        before.flush()
        assertEquals(35, delivered.size)
        reopen()
        assertEquals("they are in the file", 10, stored())
        queue().flush()
        assertEquals(texts(1..45), delivered)
        assertEquals(0, stored())
    }

    @Test
    fun `a new request that the server always fails on doesn't hold up the older messages`() = runBlocking {
        waitingFromOffline(100)
        val queue = queue()
        failsOn = "message 98"
        // Three server faults set the request aside. Mutant: forgetting that, because its rows aren't among the oldest.
        repeat(8) { queue.flushAfterTheWait() }
        assertEquals(99, delivered.size)
        assertEquals(texts(98..98), db.pendingScanDao().oldestForScope(SCOPE, 500).map { it.text })
    }

    @Test
    fun `new messages keep their place while a troubled request is set aside`() = runBlocking {
        waitingFromOffline(100)
        val queue = queue()
        failsOn = "message 98"
        repeat(3) { queue.flushAfterTheWait() }
        (101..103).forEach { queue.notification(it) }
        waitFor { stored() == 103 }
        requests.clear()
        queue.flushAfterTheWait()
        // Mutant: reading only six of the newest rows. Three of them are set aside, the other three are forgotten.
        assertEquals(texts(92..94) + texts(101..103), requests[0])
    }

    @Test
    fun `the first request keeps the pace too`() = runBlocking {
        val queue = queue()
        repeat(30) { queue.screen("new$it") }
        queue.flush()
        waitingFromOffline(100)
        queue.screen("newest")
        requests.clear()
        queue.flush()
        assertEquals(texts(95..100), requests[0])
        assertTrue("newest" !in delivered)
    }

    @Test
    fun `a message that waited longer than a minute goes in any case`() = runBlocking {
        val queue = queue()
        repeat(30) { queue.screen("new$it") }
        queue.flush()
        // Mutant: holding everything back while the minute is full.
        assertTrue(queue.enqueueDurable("whatsapp", "Peer", "old", occurrenceId = "old", readAtMs = start - 61_000L))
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

    /** The next try, once the wait after a failed one is over. */
    private suspend fun SocialScanQueue.flushAfterTheWait() {
        aheadMs += ScanRetryState.MAX_WAIT_MS
        flush()
    }

    private fun texts(range: IntRange) = range.map { "message $it" }

    private fun SocialScanQueue.notification(i: Int, at: Long = start + i) = enqueue(
        app = "whatsapp", contact = "Group", text = "message $i", nowMs = at,
        source = ScanQueuePolicy.SOURCE_NOTIFICATION, occurrenceId = "chat-$i:$at",
    )

    private suspend fun SocialScanQueue.screen(text: String) =
        assertTrue(enqueueDurable("whatsapp", "Peer", text, occurrenceId = text))

    /** Rows of an offline time that is long over. */
    private suspend fun waitingFromOffline(count: Int) = (1..count).forEach {
        db.pendingScanDao().insert(
            PendingScanEntity(
                app = "whatsapp", contact = "Group", text = "message $it", source = "notification",
                createdAt = start - 3_600_000L + it, scanScope = SCOPE,
            ),
        )
    }

    private fun reopen() {
        closeDatabase()
        db = open()
    }

    private suspend fun stored() = db.pendingScanDao().count()

    private suspend fun waitFor(ms: Long = 10_000, what: suspend () -> Boolean) = withTimeout(ms) { while (!what()) delay(5) }

    private fun queue(): SocialScanQueue {
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                if (!online) throw IOException("synthetic offline")
                val items = inv.getArgument<SocialScanBatchDto>(0).items
                requests += items.map { it.text }
                Thread.sleep(answersAfterMs)
                if (items.any { it.text == failsOn }) throw HttpException(Response.error<Any>(500, "".toResponseBody(null)))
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
            queues += it
            it.retryScheduler = {}
            it.reconnectWatcher = { callback -> reconnected = callback }
            it.elapsedClock = { clock() }
            it.waitingClock = { System.currentTimeMillis() + aheadMs }
        }
    }

    private companion object {
        const val SCOPE = "child:device"
    }
}
