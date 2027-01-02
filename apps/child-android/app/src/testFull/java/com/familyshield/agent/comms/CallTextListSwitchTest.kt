package com.familyshield.agent.comms

import android.Manifest
import android.app.Application
import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Looper
import android.provider.CallLog
import android.provider.Telephony
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.CommsEventEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.ActivityEventBatchDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.social.WhatsAppCallPolicy
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/**
 * #1372: the parent's switch for the list of calls and texts, with the real [CommsLogger], a real database and a call
 * log and text store that answer the logger's own queries. The rules, the network and the queue of the check are mocks.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CallTextListSwitchTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(app)
    private val db get() = phone.db
    private lateinit var calls: PhoneStore
    private lateinit var texts: PhoneStore

    private var switches: Map<String, Boolean>? = emptyMap()
    private var rulesChange: () -> Unit = {}
    private var paused = false
    private var ended = false
    private var epoch = 0L
    private var resumedAt = 0L
    private var duringUpload: () -> Unit = {}
    private var whenASwitchIsRead: () -> Unit = {}
    private var duringCheck: () -> Unit = {}
    private val under = CopyOnWriteArrayList<SocialScanQueue.ReadUnder>()

    private fun pause() { paused = true; epoch += 1 }

    private fun resume() { paused = false; resumedAt = System.currentTimeMillis() }

    private val sent = CopyOnWriteArrayList<String>()
    private val checked = CopyOnWriteArrayList<String>()
    private val alerts = CopyOnWriteArrayList<String>()
    private lateinit var logger: CommsLogger

    /** Answers a query of the logger the way the phone's own store does, and counts the queries. */
    class PhoneStore : ContentProvider() {
        private val sql = SQLiteDatabase.create(null).apply {
            execSQL("CREATE TABLE calls (_id INTEGER PRIMARY KEY, number TEXT, duration INTEGER, type INTEGER, date INTEGER, subscription_component_name TEXT)")
            execSQL("CREATE TABLE sms (_id INTEGER PRIMARY KEY, address TEXT, body TEXT, type INTEGER, date INTEGER, thread_id INTEGER)")
        }
        val queries = CopyOnWriteArrayList<List<String>>()

        fun add(table: String, vararg values: Pair<String, Any>) {
            val row = ContentValues()
            for ((name, value) in values) if (value is String) row.put(name, value) else row.put(name, (value as Number).toLong())
            sql.insertOrThrow(table, null, row)
        }

        var onQuery: (List<String>) -> Unit = {}

        override fun query(uri: Uri, projection: Array<String>?, selection: String?, args: Array<String>?, order: String?): Cursor {
            onQuery(projection!!.toList())
            queries += projection.toList()
            return sql.query(if (uri.authority == "sms") "sms" else "calls", projection, selection, args, null, null, order)
        }

        override fun onCreate() = true
        override fun getType(uri: Uri): String? = null
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, args: Array<String>?) = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?) = 0
    }

    @Before
    fun setUp() {
        runBlocking { phone.pair("A") }
        calls = Robolectric.buildContentProvider(PhoneStore::class.java).create("call_log").get()
        texts = Robolectric.buildContentProvider(PhoneStore::class.java).create("sms").get()
        Shadows.shadowOf(app).grantPermissions(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_SMS)
        logger = logger()
    }

    @After
    fun close() = db.close()

    private inline fun <reified T> mock(crossinline answer: (String, (Int) -> Any?) -> Any?): T = Mockito.mock(
        T::class.java,
        Mockito.withSettings().defaultAnswer { inv ->
            answer(inv.method.name) { inv.arguments[it] } ?: Mockito.RETURNS_DEFAULTS.answer(inv)
        },
    )

    @Suppress("UNCHECKED_CAST")
    private fun logger() = CommsLogger(
        context = app,
        db = db,
        api = mock<ApiService> { name, arg ->
            when (name) {
                "postActivityEvents" -> { duringUpload(); sent += (arg(1) as ActivityEventBatchDto).events.map { "${it.type} ${it.payload["number"]}" }; Unit }
                "postInternalAlert" -> { alerts += arg(0).toString(); Unit }
                else -> null
            }
        },
        settings = phone.settings,
        rules = mock<RuleRepository> { name, arg ->
            when (name) {
                "currentRules" -> switches?.let { RuleSetDto(socialMonitoring = it) }
                "socialMonitoringEnabled" -> { whenASwitchIsRead(); RuleRepository.socialMonitoringEnabled(switches, arg(0) as String) }
                "contactAllowlist" -> listOf("+971500000001")
                "addRulesChangedListener" -> { rulesChange = arg(0) as () -> Unit; null }
                else -> null
            }
        },
        consent = mock<ConsentState> { name, _ -> when (name) { "isPaused" -> paused; "pauseEpoch" -> epoch; "resumedAtMs" -> resumedAt; "removalReleased" -> ended; else -> null } },
        usageReporter = { mock<com.familyshield.agent.telemetry.UsageReporter> { _, _ -> Unit } },
        scanQueue = mock<SocialScanQueue> { name, arg ->
            when (name) {
                "enqueueDurable" -> { checked += arg(2) as String; under += arg(15) as SocialScanQueue.ReadUnder; duringCheck(); true }
                "readMoment" -> 1L
                else -> null
            }
        },
    )

    private var id = 0L

    private fun call(number: String) {
        Thread.sleep(3)
        calls.add("calls", "_id" to ++id, "number" to number, "duration" to 5, "type" to 1, "date" to System.currentTimeMillis())
        Thread.sleep(3)
    }

    private fun text(body: String) {
        Thread.sleep(3)
        texts.add("sms", "_id" to ++id, "address" to "+971501234567", "body" to body, "type" to 1, "date" to System.currentTimeMillis(), "thread_id" to 1)
        Thread.sleep(3)
    }

    /** What reaches the phone, then one round of reading. */
    private suspend fun hears(list: Boolean?, check: Boolean) {
        switches = listOfNotNull(list?.let { "call_text_list" to it }, "sms" to check).toMap()
        logger.harvestNow()
    }

    private suspend fun waiting() = db.commsEventDao().all().map { it.bodyPreview ?: it.number }

    private fun PhoneStore.readContent() = queries.any { "number" in it || "body" in it }

    @Test
    fun `no answer yet, and the check is off, nothing is read at all`() = runBlocking {
        hears(list = null, check = false)
        call("+971501111111")
        text("hello there")
        logger.harvestNow()
        assertTrue(calls.queries.isEmpty())
        assertTrue(texts.queries.isEmpty())
        logger.flush()
        assertTrue(sent.isEmpty() && alerts.isEmpty() && checked.isEmpty())
    }

    @Test
    fun `a no keeps the list empty and raises no alert, the check goes on`() = runBlocking {
        hears(list = false, check = true)
        text("before")
        call("+971501111111")
        logger.harvestNow()
        assertEquals(listOf("before"), checked.toList())
        assertEquals(emptyList<String>(), waiting())
        assertTrue(alerts.isEmpty())
        assertTrue(calls.queries.isEmpty())
    }

    @Test
    fun `the list begins with the yes, nothing from before is added`() = runBlocking {
        hears(list = false, check = false)
        call("+971501111111")
        text("old text")
        hears(list = true, check = false)
        assertTrue("where it begins needs no number and no text", !calls.readContent() && !texts.readContent())
        call("+971502222222")
        text("new text")
        logger.harvestNow()
        assertEquals(listOf("+971502222222", "new text"), waiting().sorted())
        assertEquals(2, alerts.size)
        assertTrue(checked.isEmpty())
        logger.flush()
        assertEquals(2, sent.size)
    }

    @Test
    fun `a yes while the check runs takes only later texts, the check misses none`() = runBlocking {
        hears(list = false, check = true)
        text("one")
        hears(list = true, check = true)
        text("two")
        logger.harvestNow()
        assertEquals(listOf("one", "two"), checked.toList())
        assertEquals(listOf("two"), waiting())
    }

    @Test
    fun `off deletes what waited, and on again begins anew`() = runBlocking {
        hears(list = true, check = false)
        call("+971501111111")
        text("first")
        logger.harvestNow()
        assertEquals(2, waiting().size)
        hears(list = false, check = false)
        assertEquals(emptyList<String>(), waiting())
        call("+971502222222")
        text("second")
        hears(list = true, check = false)
        call("+971503333333")
        text("third")
        logger.harvestNow()
        assertEquals(listOf("+971503333333", "third"), waiting().sorted())
    }

    @Test
    fun `the check begins anew too when both were off`() = runBlocking {
        hears(list = false, check = true)
        hears(list = false, check = false)
        text("while off")
        hears(list = false, check = true)
        text("after")
        logger.harvestNow()
        assertEquals(listOf("after"), checked.toList())
    }

    @Test
    fun `a flush after the switch went off sends nothing`() = runBlocking {
        hears(list = true, check = false)
        call("+971501111111")
        logger.harvestNow()
        switches = mapOf("call_text_list" to false)
        logger.flush()
        assertTrue(sent.isEmpty())
        assertEquals(emptyList<String>(), waiting())
    }

    @Test
    fun `rules that are not loaded yet are not a no`() = runBlocking {
        hears(list = true, check = false)
        call("+971501111111")
        logger.harvestNow()
        switches = null
        call("+971502222222")
        logger = logger() // the app was started again
        logger.harvestNow()
        assertEquals(listOf("+971501111111"), waiting())
        hears(list = true, check = false)
        assertEquals(listOf("+971501111111", "+971502222222"), waiting())
    }

    @Test
    fun `a pause in which every switch looks off deletes nothing that waits, and sends nothing`() = runBlocking {
        hears(list = true, check = false)
        call("+971501111111")
        logger.harvestNow()
        paused = true
        hears(list = false, check = false)
        logger.flush()
        assertEquals(listOf("+971501111111"), waiting())
        assertTrue(sent.isEmpty())
        switches = mapOf("call_text_list" to true)
        paused = false
        logger.flush()
        assertEquals(listOf("call +971501111111"), sent.toList())
    }

    /** A new entry in the phone's call log or text store: the observer asks for a round at once. */
    private fun rings(uri: Uri) = app.contentResolver.notifyChange(uri, null)

    // Mutants: asking for the pause only before the round waits for its turn, or before the switch is read.
    @Test
    fun `a round that waits behind an upload while a pause begins deletes nothing`() = runBlocking {
        for (uri in listOf(CallLog.Calls.CONTENT_URI, Telephony.Sms.CONTENT_URI)) {
            sent.clear()
            checked.clear()
            hears(list = true, check = true)
            call("+971501111111")
            text("waits")
            logger.harvestNow()
            assertEquals(2, waiting().size)
            val uploading = CountDownLatch(1)
            val goOn = CountDownLatch(1)
            duringUpload = { uploading.countDown(); goOn.await(); throw IOException("offline") }
            val upload = launch(Dispatchers.IO) { logger.flush() }
            assertTrue(withContext(Dispatchers.IO) { uploading.await(5, TimeUnit.SECONDS) })
            rings(uri)
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            delay(200) // the round now waits for the upload
            pause()
            switches = mapOf("call_text_list" to false, "sms" to false)
            goOn.countDown()
            upload.join()
            delay(200) // its turn
            assertEquals("$uri", listOf("+971501111111", "waits"), waiting().sorted())
            assertNotEquals("$uri: the place in the texts stays", 0L, db.agentStateDao().get("comms_sms_reading"))
            assertEquals("$uri: the list stays open", 1L, db.agentStateDao().get("comms_call_list_open"))
            duringUpload = {}
            switches = mapOf("call_text_list" to true, "sms" to true)
            resume()
            logger.flush()
            assertEquals("$uri", listOf("call +971501111111", "sms +971501234567"), sent.sorted())
        }
    }

    // Mutant: asking only whether a pause runs now.
    @Test
    fun `a pause that comes and goes while the switch is read deletes nothing`() = runBlocking {
        hears(list = true, check = true)
        call("+971501111111")
        text("waits")
        logger.harvestNow()
        switches = mapOf("call_text_list" to false, "sms" to false)
        whenASwitchIsRead = { pause(); resume() }
        logger.harvestNow()
        logger.flush()
        assertEquals(listOf("+971501111111", "waits"), waiting().sorted())
        assertNotEquals(0L, db.agentStateDao().get("comms_sms_reading"))
        whenASwitchIsRead = {}
        switches = mapOf("call_text_list" to true, "sms" to true)
        logger.flush()
        assertEquals(listOf("call +971501111111", "sms +971501234567"), sent.sorted())
    }

    // Mutant: storing the round although a pause came while it read.
    @Test
    fun `a pause while the texts are read stores none of them and moves no position`() = runBlocking {
        for (over in listOf(false, true)) {
            hears(list = true, check = true)
            logger.harvestNow()
            val position = db.agentStateDao().get("comms_sms_watermark")
            text("during")
            texts.onQuery = {
                if ("body" in it) {
                    switches = mapOf("call_text_list" to false, "sms" to false)
                    pause()
                    if (over) resume()
                }
            }
            logger.harvestNow()
            assertTrue("$over", waiting().isEmpty() && checked.isEmpty())
            assertEquals("$over", position, db.agentStateDao().get("comms_sms_watermark"))
            texts.onQuery = {}
            switches = mapOf("call_text_list" to true, "sms" to true)
            resume()
            logger.harvestNow()
            text("after")
            logger.harvestNow()
            assertEquals("$over", listOf("after"), checked.toList())
            assertEquals("$over", listOf("after"), waiting())
            checked.clear()
            logger.flush()
        }
    }

    // Mutant: storing the calls of a round although a pause, an end or a new pairing came while it read.
    @Test
    fun `a change while the calls are read stores none of them and does not move on`() = runBlocking {
        val changes = mapOf<String, () -> Unit>(
            "a pause" to { pause() },
            "a pause that is over" to { pause(); resume() },
            "an end" to { ended = true },
            "a new pairing" to { runBlocking { phone.pair("B") } },
        )
        for ((n, entry) in changes.entries.withIndex()) {
            val (name, change) = entry
            hears(list = true, check = false)
            call("+971501111111")
            logger.harvestNow()
            assertEquals(name, listOf("+971501111111"), waiting())
            db.commsEventDao().clear()
            val position = db.agentStateDao().get("comms_call_id_watermark")!!
            call("+97150222222$n") // a number of its own: there is one alert an hour for each
            calls.onQuery = { if ("number" in it) { calls.onQuery = {}; change() } }
            alerts.clear()
            logger.harvestNow()
            assertEquals(name, emptyList<String>(), waiting())
            assertTrue(name, alerts.isEmpty())
            // Back to 0 is right after a pause or for a new pairing: the reading begins again at that moment.
            assertTrue(name, db.agentStateDao().get("comms_call_id_watermark")!! <= position)
            ended = false
            resume()
            logger.harvestNow()
            db.commsEventDao().clear()
        }
    }

    private fun whatsApp(name: String) = logger.recordCall(
        WhatsAppCallPolicy.Call(contact = name, direction = "missed", durationSec = null, durationApprox = false, startMs = System.currentTimeMillis(), key = name),
        System.currentTimeMillis(),
    )

    // Mutant: asking only whether a pause runs now.
    @Test
    fun `a WhatsApp call that waits behind an upload is not stored after a pause, an end or a new pairing`() = runBlocking {
        val changes = mapOf<String, () -> Unit>(
            "nothing" to {},
            "a pause that is over" to { pause(); resume() },
            "an end" to { ended = true },
            "a new pairing" to { runBlocking { phone.pair("B") } },
        )
        for ((name, change) in changes) {
            db.commsEventDao().clear()
            hears(list = true, check = false)
            call("+971501111111")
            logger.harvestNow()
            val uploading = CountDownLatch(1)
            val goOn = CountDownLatch(1)
            duringUpload = { uploading.countDown(); goOn.await() }
            val upload = launch(Dispatchers.IO) { logger.flush() }
            assertTrue(withContext(Dispatchers.IO) { uploading.await(5, TimeUnit.SECONDS) })
            whatsApp("New")
            delay(200) // the call now waits for the upload
            change()
            goOn.countDown()
            upload.join()
            delay(200) // its turn
            assertEquals(name, if (name == "nothing") listOf("New") else emptyList(), waiting())
            duringUpload = {}
            ended = false
        }
    }

    // Mutant: no look after the storing. Protection ends here at the moment the row is there.
    @Test
    fun `an end that comes while a call is stored takes it along`() = runBlocking {
        hears(list = true, check = false)
        logger.gate = WaitingGate({ WaitingClock.get(app).now() }, { paused }, { runBlocking { waiting().isNotEmpty() } })
        call("+971501111111")
        logger.harvestNow()
        assertEquals(emptyList<String>(), waiting())
        assertEquals("it was stored", 1, alerts.size)
    }

    @Test
    fun `a text names the period and the number of the round that read it`() = runBlocking {
        phone.settings.saveConsentPeriod("p1")
        phone.settings.hearPlan("running", 4)
        hears(list = false, check = true)
        text("one")
        text("two")
        duringCheck = {
            runBlocking {
                phone.settings.hearPlan("paused", 5)
                phone.settings.hearPlan("running", 6)
                phone.settings.saveConsentPeriod("p2")
            }
        }
        logger.harvestNow()
        assertEquals(listOf("one", "two"), checked.toList())
        assertEquals(List(2) { SocialScanQueue.ReadUnder("p1", 4) }, under.toList())
    }

    @Test
    fun `a switch that is still off after the pause deletes what waited`() = runBlocking {
        hears(list = true, check = false)
        call("+971501111111")
        logger.harvestNow()
        paused = true
        hears(list = false, check = false)
        paused = false
        logger.flush()
        assertEquals(emptyList<String>(), waiting())
        assertTrue(sent.isEmpty())
    }

    /** What a version from before the switch left waiting. */
    private suspend fun leftByTheOldVersion() = db.commsEventDao().insert(
        CommsEventEntity(type = "call", number = "+971509999999", direction = "incoming", durationSec = 5, timestamp = System.currentTimeMillis())
            // Of this pairing and young, so only the switch can be the reason that it goes.
            .ownedBy(phone.settings.ownerForNewRowSync()!!, WaitingClock.get(app).now()),
    )

    @Test
    fun `an updated phone never sends what the old version left, even if the yes is already there`() = runBlocking {
        leftByTheOldVersion()
        hears(list = true, check = true)
        call("+971502222222")
        logger.harvestNow()
        logger.flush()
        assertEquals(listOf("call +971502222222"), sent.toList())
    }

    @Test
    fun `an updated phone that sends before it reads, sends nothing old`() = runBlocking {
        leftByTheOldVersion()
        switches = null
        logger.flush()
        assertTrue("the rules are not known yet", sent.isEmpty())
        switches = mapOf("call_text_list" to true)
        logger.flush()
        assertTrue("the yes is known now", sent.isEmpty())
        assertEquals(emptyList<String>(), waiting())
    }

    @Test
    fun `an updated phone without the permissions keeps a new WhatsApp call and drops the old rows`() = runBlocking {
        Shadows.shadowOf(app).denyPermissions(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_SMS)
        leftByTheOldVersion()
        switches = mapOf("call_text_list" to true)
        logger.recordCall(
            WhatsAppCallPolicy.Call(contact = "New", direction = "missed", durationSec = null, durationApprox = false, startMs = System.currentTimeMillis(), key = "New"),
            System.currentTimeMillis(),
        )
        withTimeout(5_000) { while ("New" !in waiting()) delay(5) }
        logger.flush()
        assertEquals(listOf("call New"), sent.toList())
    }

    @Test
    fun `a permission given later does not delete what waits`() = runBlocking {
        Shadows.shadowOf(app).denyPermissions(Manifest.permission.READ_SMS)
        hears(list = true, check = false)
        call("+971501111111")
        logger.harvestNow()
        Shadows.shadowOf(app).grantPermissions(Manifest.permission.READ_SMS)
        logger.harvestNow()
        assertEquals(listOf("+971501111111"), waiting())
    }

    @Test
    fun `a WhatsApp call is added only with a yes`() = runBlocking {
        fun ring(name: String) = logger.recordCall(
            WhatsAppCallPolicy.Call(contact = name, direction = "missed", durationSec = null, durationApprox = false, startMs = System.currentTimeMillis(), key = name),
            System.currentTimeMillis(),
        )
        hears(list = null, check = true)
        ring("Off")
        delay(300)
        hears(list = true, check = true)
        ring("On")
        withTimeout(5_000) { while (waiting().isEmpty()) delay(5) }
        assertEquals(listOf("On"), waiting())
    }

    @Test
    fun `the phone acts when it hears the switch, not at the next round`() = runBlocking {
        hears(list = true, check = false)
        logger.start()
        delay(300)
        call("+971501111111")
        logger.harvestNow()
        assertEquals(1, waiting().size)
        switches = mapOf("call_text_list" to false)
        rulesChange()
        withTimeout(5_000) { while (waiting().isNotEmpty()) delay(5) }
    }
}
