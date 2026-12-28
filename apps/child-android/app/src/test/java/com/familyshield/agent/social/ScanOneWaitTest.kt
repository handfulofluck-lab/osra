package com.familyshield.agent.social

import android.app.Application
import androidx.room.Room
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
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
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.HttpException
import retrofit2.Response

/** After a try that failed on the way there is one wait for every way into the queue, also over a restart of the app. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ScanOneWaitTest {
    private val db = Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FamilyShieldDatabase::class.java)
        .allowMainThreadQueries().build()
    private val tries = AtomicInteger()
    private val queues = AtomicInteger()
    private val consentListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()

    @Volatile private var paused = false
    @Volatile private var fault: (() -> Throwable)? = null
    @Volatile private var clock: () -> Long = { START }
    @Volatile private var reconnected: () -> Unit = {}

    @After
    fun close() = db.close()

    @Test
    fun `ten calls at once make one request while the server or the connection fails`() = runBlocking {
        // Mutant: the wait only for new lines, as before, makes ten.
        for (fails in listOf({ http(503) }, { IOException("synthetic offline") })) {
            db.pendingScanDao().deleteAll()
            store(30)
            val queue = queue()
            val before = tries.get()
            fault = fails
            (1..10).map { launch(Dispatchers.IO) { queue.flush() } }.joinAll()
            assertEquals(before + 1, tries.get())
            assertEquals(30, db.pendingScanDao().count())
            clock().let { now -> clock = { now + 3_600_000L } }
        }
    }

    @Test
    fun `no call sends before the wait is over, and then the first one does`() = runBlocking {
        val queue = queue()
        store(1)
        failOnce(queue)
        at(1_999)
        queue.flush()
        assertEquals(1, tries.get())
        at(2_000)
        queue.flush()
        assertEquals(2, tries.get())
        assertEquals(0, db.pendingScanDao().count())
    }

    @Test
    fun `a call that came too early is made up for, without another one`() = runBlocking {
        val queue = queue()
        store(1)
        failOnce(queue)
        val from = System.nanoTime()
        clock = { START + 1_500 + (System.nanoTime() - from) / 1_000_000L }
        queue.flush()
        assertEquals(1, tries.get())
        withTimeout(5_000) { while (db.pendingScanDao().count() > 0) delay(10) }
        assertEquals(2, tries.get())
    }

    @Test
    fun `a restart of the app keeps the wait and how far it has grown`() = runBlocking {
        store(1)
        fault = { IOException("synthetic offline") }
        var now = 0L
        repeat(4) { // 2, 4, 8, then 16 seconds, each time by an app that has just started
            at(now)
            queue().flush()
            assertEquals(it + 1, tries.get())
            now += ScanRetryState.waitMs(it + 1)
            at(now - 1)
            queue().flush()
            assertEquals("not a millisecond early", it + 1, tries.get())
        }
        assertEquals(30_000L, now)
    }

    @Test
    fun `the server's time counts when it is longer, also after a restart and a reconnect`() = runBlocking {
        store(1)
        val queue = queue()
        failOnce(queue) { http(503, "120") }
        at(119_999)
        queue.flush()
        queue().flush()
        reconnected()
        delay(300)
        assertEquals(1, tries.get())
        at(120_000)
        queue().flush()
        assertEquals(2, tries.get())
    }

    /** Codex's finding in the review of #2413. Mutant: keep neither wait at a line set aside. */
    @Test
    fun `at a line set aside the server's time and a lost connection hold every line, its own fault doesn't`() = runBlocking {
        // What fails, how long everything waits then, and whether that also holds once the phone is online again.
        for ((fails, waits, staysOnline) in listOf<Triple<() -> Throwable, Long, Boolean>>(
            Triple({ http(429, "120") }, 120_000L, true),
            Triple({ http(503, "120") }, 120_000L, true),
            Triple({ IOException("synthetic offline") }, 16_000L, false), // the fourth failure in a row
            Triple({ http(503) }, 0L, false),
        )) {
            db.pendingScanDao().deleteAll()
            var queue = queue()
            store(1)
            fault = { http(503) }
            for (ms in listOf(0L, 2_000L, 6_000L)) { at(ms); queue.flush() }
            at(14_000)
            fault = fails
            var before = tries.get()
            // Codex's row in the real queue: ten at once, and one request. Without a wait there is only one call to make.
            (1..if (waits > 0L) 10 else 1).map { launch(Dispatchers.IO) { queue.flush() } }.joinAll()
            assertEquals("$waits", before + 1, tries.get())
            fault = null
            store(1) // a new, healthy line
            before = tries.get()
            if (waits > 0L) {
                at(14_001)
                queue.flush()
                at(14_000 + waits - 1)
                (1..10).map { launch(Dispatchers.IO) { queue.flush() } }.joinAll()
                queue = queue() // a restart
                queue.flush()
                if (staysOnline) { reconnected(); delay(300) }
                assertEquals("$waits", before, tries.get())
                assertEquals(2, db.pendingScanDao().count())
                at(14_000 + waits)
            }
            queue.flush()
            assertEquals("$waits", 0, db.pendingScanDao().count())
        }
    }

    @Test
    fun `an own wait that is longer than the server's stays, and what can't be read is no time`() {
        for ((header, waits) in mapOf(
            "1" to 2_000L, "3" to 3_000L, " 30 " to 30_000L, "0" to 2_000L, "-5" to 2_000L, "soon" to 2_000L,
            "Sat, 26 Dec 2026 14:00:00 GMT" to 2_000L, "901" to 900_000L, "9223372036854775807" to 900_000L, null to 2_000L,
        )) {
            val state = ScanRetryState()
            state.failed(listOf(1L), serverFault = true, nowMs = START, retryAfterMs = ScanRetryState.retryAfterMs(http(429, header)))
            assertEquals("$header", waits, state.restMs(START))
        }
    }

    @Test
    fun `an answer ends the wait for good, and the next failure starts at two seconds`() = runBlocking {
        store(2)
        val queue = queue()
        failOnce(queue) { http(503, "60") }
        at(60_000)
        queue.flush()
        assertEquals(0, db.pendingScanDao().count())
        store(1)
        fault = { IOException("synthetic offline") }
        queue().flush()
        assertEquals("nothing is left of the wait before", 3, tries.get())
        fault = null
        at(62_000)
        queue().flush()
        assertEquals(4, tries.get())
    }

    @Test
    fun `the end of a pause sends at once, unless the server named a time`() = runBlocking {
        for ((header, expected) in listOf(null to 0, "600" to 1)) {
            db.pendingScanDao().deleteAll()
            store(1)
            val queue = queue()
            fault = { http(503, header) }
            queue.flush()
            fault = null
            paused = true
            consentListeners.forEach { it(true) }
            paused = false
            consentListeners.last()(false)
            delay(700)
            assertEquals("$header", expected, db.pendingScanDao().count())
            consentListeners.clear()
        }
    }

    @Test
    fun `a wait does not keep a line longer than seven days`() = runBlocking {
        store(1, readAt = START - WaitingData.MAX_AGE_MS + 1_000)
        val queue = queue()
        failOnce(queue)
        at(1_000)
        queue.flush()
        assertEquals(0, db.pendingScanDao().count())
        assertEquals(1, tries.get())
    }

    @Test
    fun `a clock that went back never makes the wait longer than its limit`() {
        val state = ScanRetryState()
        state.failed(listOf(1L), serverFault = true, nowMs = START, retryAfterMs = 30_000L)
        assertEquals(ScanRetryState.MAX_SERVER_WAIT_MS, state.restMs(0L))
        state.reset()
        assertEquals("a new pairing starts fresh", 0L, state.restMs(START))
    }

    private suspend fun failOnce(queue: SocialScanQueue, with: () -> Throwable = { IOException("synthetic offline") }) {
        fault = with
        queue.flush()
        fault = null
        assertEquals(1, tries.get())
    }

    private fun at(ms: Long) {
        clock = { START + ms }
    }

    private fun http(code: Int, retryAfter: String? = null): HttpException {
        val raw = okhttp3.Response.Builder().request(Request.Builder().url("https://localhost/").build())
            .protocol(Protocol.HTTP_1_1).code(code).message("synthetic")
        retryAfter?.let { raw.header("Retry-After", it) }
        return HttpException(Response.error<Any>("".toResponseBody(null), raw.build()))
    }

    private suspend fun store(count: Int, readAt: Long = START - 300_000L) = repeat(count) {
        db.pendingScanDao().insert(
            PendingScanEntity(app = "whatsapp", contact = "Peer", text = "line $it", source = "notification", createdAt = readAt, scanScope = SCOPE),
        )
    }

    /** The app after a start. It takes the place of the one before. */
    private fun queue(): SocialScanQueue {
        val number = queues.incrementAndGet()
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                tries.incrementAndGet()
                fault?.let { throw it() }
                SocialScanBatchResultDto(inv.getArgument<SocialScanBatchDto>(0).items.map { SocialScanItemResultDto(ok = true) })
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
        val consent = Mockito.mock(
            ConsentState::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "isPaused" -> paused || number != queues.get() // an app that was ended sends nothing
                    "addListener" -> {
                        consentListeners += inv.getArgument<(Boolean) -> Unit>(0)
                        null
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        return SocialScanQueue(api, settings, rules, db.pendingScanDao(), RuntimeEnvironment.getApplication(), consent).also {
            it.retryScheduler = {}
            it.reconnectWatcher = { callback -> reconnected = callback }
            it.waitingClock = { clock() }
        }
    }

    private companion object {
        const val SCOPE = "child:device"
        const val START = 1_800_000_000_000L
    }
}
