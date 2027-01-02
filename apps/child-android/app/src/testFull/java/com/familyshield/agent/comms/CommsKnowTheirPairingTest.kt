package com.familyshield.agent.comms

import android.Manifest
import android.app.Application
import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.provider.CallLog
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.CommsEventEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import com.familyshield.agent.network.dto.ActivityEventDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.telemetry.UsageReporter
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/** Calls and texts go only to the pairing they were collected in, with the real database and a call log. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CommsKnowTheirPairingTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val now = System.currentTimeMillis()
    private val requests = CopyOnWriteArrayList<List<ActivityEventDto>>()
    private val numbers = CopyOnWriteArrayList<Int?>()
    private var offline = false

    private val api = Mockito.mock(ApiService::class.java, Mockito.withSettings().defaultAnswer { inv ->
        if (inv.method.name != "postActivityEvents") return@defaultAnswer Mockito.RETURNS_DEFAULTS.answer(inv)
        if (offline) throw IOException("offline")
        requests += inv.getArgument<ActivityEventBatchDto>(1).events
        numbers += inv.arguments[2] as Int?
        duringRequest()
        Unit
    })

    private val rules = Mockito.mock(RuleRepository::class.java).also {
        runBlocking { Mockito.`when`(it.currentRules()).thenReturn(RuleSetDto()) }
        Mockito.`when`(it.socialMonitoringEnabled(CallTextListPolicy.KEY)).thenReturn(true)
    }

    /** The parent switched the list on long ago (#1372). */
    @Before
    fun listIsOn() = runBlocking<Unit> {
        for (key in listOf("comms_list_begun", "comms_call_list_open", "comms_sms_list_open")) phone.db.agentStateDao().set(AgentStateEntity(key, 1L))
    }

    private fun logger() = CommsLogger(
        context, phone.db, api, phone.settings, rules,
        Mockito.mock(ConsentState::class.java), { Mockito.mock(UsageReporter::class.java) }, Mockito.mock(SocialScanQueue::class.java),
    ).also { it.gate = WaitingGate({ clock }, { paused }, { ended }) }

    private var clock = 1_000_000_000L
    private var paused = false
    private var ended = false
    private var duringRequest: () -> Unit = {}

    private fun sentNumbers() = requests.flatten().map { it.payload["number"] }

    private suspend fun waiting(number: String, minAgo: Int, owned: Boolean = true) {
        val row = CommsEventEntity(type = "call", number = number, direction = "incoming", durationSec = 5, timestamp = now - minAgo * 60_000L)
        phone.db.commsEventDao().insert(if (owned) row.ownedBy(phone.settings.ownerForNewRowSync()!!, clock) else row)
    }

    @Test
    fun `calls of the pairing before are deleted and never sent`() = runBlocking {
        phone.pair("A")
        waiting("+971500000001", 50)
        phone.pair("B")
        phone.settings.saveConsentPeriod("p1")
        waiting("+971500000002", 1)
        waiting("+971500000003", 1, owned = false)
        logger().flush()
        assertEquals(listOf("+971500000002"), sentNumbers())
        assertEquals("p1", requests.single().single().consentPeriod)
        assertTrue(phone.db.commsEventDao().all().isEmpty())
    }

    @Test
    fun `a call of the pairing before that is written late is not sent either`() = runBlocking {
        phone.pair("A")
        val old = phone.settings.ownerForNewRowSync()!!
        phone.pair("B")
        val logger = logger()
        logger.flush()
        phone.db.commsEventDao().insert(
            CommsEventEntity(type = "call", number = "+971500000001", direction = "incoming", timestamp = now).ownedBy(old, clock),
        )
        logger.flush()
        assertTrue(requests.isEmpty())
        assertTrue(phone.db.commsEventDao().all().isEmpty())
    }

    // Mutant: asking between two requests only for a pause and an end.
    @Test
    fun `a switch that goes off or a new pairing between two requests ends the sending`() = runBlocking {
        for (change in listOf<() -> Unit>(
            { Mockito.`when`(rules.socialMonitoringEnabled(CallTextListPolicy.KEY)).thenReturn(false) },
            { runBlocking { phone.pair("B") } },
        )) {
            requests.clear()
            Mockito.`when`(rules.socialMonitoringEnabled(CallTextListPolicy.KEY)).thenReturn(true)
            phone.pair("A")
            phone.settings.hearPlan("running", 4)
            waiting("+971500000001", 40)
            phone.settings.hearPlan("running", 6)
            waiting("+971500000002", 1)
            duringRequest = change
            logger().flush()
            assertEquals(listOf("+971500000001"), sentNumbers())
        }
    }

    @Test
    fun `calls with different plan numbers never share a request`() = runBlocking {
        phone.pair("A")
        waiting("+971500000001", 50)
        phone.settings.hearPlan("running", 4)
        waiting("+971500000002", 40)
        waiting("+971500000003", 30)
        phone.settings.hearPlan("paused", 5)
        phone.settings.hearPlan("running", 6)
        waiting("+971500000004", 1)
        logger().flush()
        assertEquals(listOf(null, 4, 6), numbers)
        assertEquals(listOf(1, 2, 1), requests.map { it.size })
    }

    @Test
    fun `a long backlog goes in requests the server takes`() = runBlocking {
        phone.pair("A")
        val owner = phone.settings.ownerForNewRowSync()!!
        repeat(1_100) { i ->
            phone.db.commsEventDao().insert(
                CommsEventEntity(type = "call", number = "+97150$i", direction = "incoming", durationSec = 5, timestamp = now - 1_100 + i).ownedBy(owner, clock),
            )
        }
        logger().flush()
        assertEquals(listOf(500, 500, 100), requests.map { it.size })
        assertEquals(1_100, sentNumbers().toSet().size)
    }

    // ---- ADR-0094 ----

    @Test
    fun `a call waits seven days, also through a pause, and not a millisecond longer`() = runBlocking {
        phone.pair("A")
        waiting("+971500000001", 1)
        clock += 1
        waiting("+971500000002", 1)
        paused = true
        logger().flush()
        assertEquals(2, phone.db.commsEventDao().all().size)
        clock += WaitingData.MAX_AGE_MS - 1
        logger().flush()
        assertEquals("the older one went during the pause", 1, phone.db.commsEventDao().all().size)
        assertTrue(requests.isEmpty())
        paused = false
        logger().flush()
        assertEquals(listOf("+971500000002"), sentNumbers())
    }

    @Test
    fun `a final end deletes the calls, also when the phone may no longer sign in`() = runBlocking {
        phone.pair("A")
        waiting("+971500000001", 1)
        phone.settings.setUnlinkPending(true)
        ended = true
        logger().flush()
        assertTrue(phone.db.commsEventDao().all().isEmpty())
        assertTrue(requests.isEmpty())
    }

    @Test
    fun `a pause is looked at before each request`() = runBlocking {
        phone.pair("A")
        repeat(501) { waiting("+97150$it", 1) }
        duringRequest = { paused = true }
        logger().flush()
        assertEquals(listOf(500), requests.map { it.size })
        assertEquals(1, phone.db.commsEventDao().all().size)
    }

    @Test
    fun `a call that gets too old during the request before it is not sent`() = runBlocking {
        phone.pair("A")
        repeat(501) { waiting("+97150$it", 1) }
        clock += WaitingData.MAX_AGE_MS - 1
        duringRequest = { clock += 1 }
        logger().flush()
        assertEquals(listOf(500), requests.map { it.size })
        logger().flush()
        assertEquals(1, requests.size)
        assertTrue(phone.db.commsEventDao().all().isEmpty())
    }

    // ---- the call log ----

    private class CallLogProvider(private val calls: List<Triple<Long, String, Long>>) : ContentProvider() {
        override fun onCreate() = true
        override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?): Cursor {
            val byId = selection == "${CallLog.Calls._ID} > ?"
            val limit = args!!.first().toLong()
            val columns = projection!!.toList().toTypedArray()
            val rows = calls.filter { (id, _, at) -> if (byId) id > limit else at <= limit }
            return MatrixCursor(columns).apply {
                (if (byId) rows else rows.reversed()).forEach { (id, number, at) ->
                    addRow(columns.map { c ->
                        when (c) {
                            CallLog.Calls._ID -> id
                            CallLog.Calls.NUMBER -> number
                            CallLog.Calls.DATE -> at
                            CallLog.Calls.DURATION -> 5L
                            CallLog.Calls.TYPE -> CallLog.Calls.INCOMING_TYPE
                            else -> null
                        }
                    })
                }
            }
        }

        override fun getType(uri: Uri): String? = null
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = 0
    }

    private fun callLog(vararg calls: Triple<Long, String, Long>) {
        Shadows.shadowOf(context).grantPermissions(Manifest.permission.READ_CALL_LOG)
        val provider = CallLogProvider(calls.toList())
        org.robolectric.shadows.ShadowContentResolver.registerProviderInternal(CallLog.AUTHORITY, provider)
    }

    private fun min(ago: Int) = now - ago * 60_000L

    /** Reads the call log as at the start of the app, and sends when the newest call has been read. */
    private suspend fun harvest() {
        val logger = logger()
        logger.onPermissionsChanged()
        withTimeout(5_000) { while (phone.db.agentStateDao().get("comms_call_id_watermark").let { it == null || it != 3L }) delay(20) }
        logger.flush()
    }

    private suspend fun position(read: Long?, sinceMin: Int) = with(phone.db.agentStateDao()) {
        read?.let { set(AgentStateEntity("comms_call_id_watermark", it)) }
        set(AgentStateEntity("comms_call_since", min(sinceMin)))
    }

    @Test
    fun `a call made before the new pairing is not reported to it`() = runBlocking {
        callLog(Triple(1L, "+971500000001", min(90)), Triple(2L, "+971500000002", min(40)), Triple(3L, "+971500000003", min(10)))
        phone.pair("A")
        position(read = 1L, sinceMin = 120)
        phone.pair("B")
        phone.movePairedAt(min(30))
        harvest()
        assertEquals(listOf("+971500000003"), sentNumbers())
    }

    @Test
    fun `the update itself loses no call of a phone that stays paired`() = runBlocking {
        callLog(Triple(1L, "+971500000001", min(90)), Triple(2L, "+971500000002", min(40)), Triple(3L, "+971500000003", min(10)))
        phone.pair("A")
        phone.movePairedAt(null)
        position(read = 1L, sinceMin = 120)
        harvest()
        assertEquals(listOf("+971500000002", "+971500000003"), sentNumbers())
    }
}
