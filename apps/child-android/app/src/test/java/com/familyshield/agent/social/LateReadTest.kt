package com.familyshield.agent.social

import android.app.Application
import android.content.Context
import androidx.room.Room
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.ScanScopeDecision
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** ADR-0096: what the phone tells the server about the times of a message, after a real wait in the real database. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LateReadTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private val db = Room.inMemoryDatabaseBuilder(app, FamilyShieldDatabase::class.java).allowMainThreadQueries().build()
    private val delivered = CopyOnWriteArrayList<SocialScanDto>()
    private var online = false
    private var elapsed = 5 * HOUR
    private var date = 1_798_000_000_000L
    private val clock = WaitingClock(app.getSharedPreferences("late_clock", Context.MODE_PRIVATE), { elapsed }, { 7 }, { date })

    @After
    fun close() = db.close()

    private fun passes(ms: Long) {
        elapsed += ms
        date += ms
        clock.now()
    }

    private suspend fun SocialScanQueue.line(text: String, since: Long?, written: Long? = null) =
        assertTrue(enqueueDurable("whatsapp", "Peer", text, nowMs = date, occurrenceId = text, maybeReadSince = since, writtenAtMs = written))

    private suspend fun SocialScanQueue.sent(): Map<String, SocialScanDto> {
        online = true
        flush()
        return delivered.associateBy { it.text }
    }

    /** Mutants: 0 sent for "no mark"; the 48 hours counted from the sending; the last look counted from the reading. */
    @Test
    fun `no mark, no known limit and a limit stay three things, also after a day offline`() = runBlocking {
        val queue = queue()
        queue.line("rings", null)
        queue.line("no limit", 0L)
        queue.line("limit", date - 2 * HOUR)
        passes(DAY)
        val sent = queue.sent()
        assertEquals(mapOf("rings" to null, "no limit" to 3 * DAY, "limit" to DAY + 2 * HOUR), sent.mapValues { it.value.maybeReadWithinMs })
        assertEquals("read a day ago", setOf<Long?>(DAY), sent.values.map { it.capturedAgoMs }.toSet())
    }

    /** Mutant: the phone's date instead of the waiting clock. */
    @Test
    fun `a changed date does not change how long ago it was`() = runBlocking {
        val queue = queue()
        queue.line("limit", date - 2 * HOUR)
        passes(HOUR)
        date += 30 * DAY
        clock.now()
        passes(HOUR)
        val sent = queue.sent().getValue("limit")
        assertEquals(2 * HOUR, sent.capturedAgoMs)
        assertEquals(4 * HOUR, sent.maybeReadWithinMs)
    }

    /** The two clocks differ before the reading. Mutants: the date stored as it is; "no known limit" moved like a limit. */
    @Test
    fun `a date changed before the reading changes neither the limit nor no known limit`() = runBlocking {
        val queue = queue()
        clock.now()
        date += 30 * DAY
        queue.line("limit", date - 2 * HOUR)
        queue.line("no limit", 0L)
        passes(HOUR)
        assertEquals(mapOf("limit" to 3 * HOUR, "no limit" to HOUR + 2 * DAY), queue.sent().mapValues { it.value.maybeReadWithinMs })
    }

    /** The date was set back since the last look, so nothing is known for sure. Mutant: a limit in the future. */
    @Test
    fun `a last look that lies after the reading gives no mark`() = runBlocking {
        val queue = queue()
        queue.line("rings", date + HOUR)
        assertEquals(null, queue.sent().getValue("rings").maybeReadWithinMs)
    }

    /** Mutant: the time of the notification, or of the reading, sent as the message's own. */
    @Test
    fun `the message's own time goes along as the app gave it, and nothing goes when it gave none`() = runBlocking {
        val queue = queue()
        val written = date - 3 * HOUR
        queue.line("with", null, written)
        queue.line("without", null)
        passes(HOUR)
        assertEquals(mapOf("with" to written, "without" to null), queue.sent().mapValues { it.value.messageAt })
    }

    @Test
    fun `a notification without times of its own has no written time`() {
        fun captures(times: List<Long?>) = NotificationCapturePolicy.BurstTracker().newCaptures(
            NotificationCapturePolicy.Snapshot(
                packageId = "com.whatsapp", key = "k", title = "Peer", text = "hello", messages = listOf("hello"),
                messageTimesMs = times, postedAtMs = 5_000L,
            ),
        ).map { it.writtenAtMs }
        assertEquals(listOf(1_000L), captures(listOf(1_000L)))
        assertEquals(listOf<Long?>(null), captures(emptyList()))
    }

    /** Known limit: only WhatsApp's chat says how many lines it has. Every other app notifies as before. */
    @Test
    fun `an app that does not count its lines never gets a mark`() {
        val apps = MonitoredApps.APP_KEYS
        assertTrue(apps.size > 5)
        apps.filter { it != "whatsapp" }.forEach { key ->
            var now = 1_000L
            val chat = ConversationCapturePolicy.SeenTracker(clock = { now })
            fun read(vararg lines: String) = chat.newCaptures(
                key, ConversationCapturePolicy.Conversation(contact = "Alex", messages = lines.toList(), directions = lines.map { Direction.INBOUND }),
            ).map { it.maybeReadSince }
            val marks = read("old", "ok") + run { now = 9_000L; read("ok", "new") }
            assertTrue(key, marks.isNotEmpty())
            assertEquals(key, setOf<Long?>(null), marks.toSet())
        }
    }

    private fun queue(): SocialScanQueue {
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                if (!online) throw IOException("synthetic offline")
                val items = inv.getArgument<SocialScanBatchDto>(0).items
                delivered += items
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
                        scanScopeDecision = ScanScopeDecision.Value("child:device"),
                        collectScope = "child:device",
                    )
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        return SocialScanQueue(api, settings, rules, db.pendingScanDao(), app, consent).also {
            it.retryScheduler = {}
            it.reconnectWatcher = {}
            it.elapsedClock = { elapsed }
            it.waitingClock = { clock.now() }
        }
    }

    private companion object {
        const val HOUR = 3_600_000L
        const val DAY = 24 * HOUR
    }
}
