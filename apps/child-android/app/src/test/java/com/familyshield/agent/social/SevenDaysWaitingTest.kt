package com.familyshield.agent.social

import android.app.Application
import android.content.Context
import androidx.room.Room
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** ADR-0094: a waiting message goes out for seven days after it was read and is deleted then, whatever the phone's date says. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SevenDaysWaitingTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private var db = open()
    private var delivered = CopyOnWriteArrayList<String>()
    private var online = false
    private var paused = false
    private var duringRequest: () -> Unit = {}
    private var rulesArrive: () -> Unit = {}
    private var pairingChanges: (String?, String?) -> Unit = { _, _ -> }
    private var ruleSet: RuleSetDto? = null

    /** A phone whose real time, running clock, date and start counter move the way the test says. */
    private inner class Phone {
        var elapsed = 5 * HOUR
        var date = 1_798_000_000_000L
        var boot: Int? = 7
        var clock = clock()
        var marks = marks()
        var queue = queue(this)

        fun clock() = WaitingClock(app.getSharedPreferences("test_clock", Context.MODE_PRIVATE), { elapsed }, { boot }, { date })

        fun marks() = SwitchOffMarks(app.getSharedPreferences("test_marks", Context.MODE_PRIVATE)) { clock.now() }

        /** What [RuleRepository] does with new rules: the marks first, then the rules are used, then everybody is told. */
        fun rulesCome(rules: RuleSetDto, tell: Boolean = true) {
            if (!paused) marks.rulesArrived(rules.socialMonitoring)
            ruleSet = rules
            if (tell) rulesArrive()
        }

        fun passes(ms: Long) {
            elapsed += ms
            date += ms
            clock.now() // every quarter of an hour, see ScanFlushWorker
        }

        /** What [com.familyshield.agent.data.WaitingClockReceiver] does with it. */
        fun moveDate(byMs: Long) {
            date += byMs
            clock.onDateChanged()
        }

        fun restart(offMs: Long, dateMovedBy: Long = 0) {
            date += offMs + dateMovedBy
            elapsed = 0
            boot = boot?.plus(1)
            closeDatabase()
            db = open()
            clock = clock()
            clock.now() // the app does this in its first moment, see FamilyShieldApp
            marks = marks()
            queue = queue(this)
        }
    }

    private fun open() = Room.databaseBuilder(app, FamilyShieldDatabase::class.java, "seven.db").allowMainThreadQueries().build()

    private val queues = mutableListOf<SocialScanQueue>()

    /** The app ends first: a timer of a queue that is still alive would use the closed database, and both wait for ever. */
    private fun closeDatabase() {
        runBlocking { queues.forEach { it.shutDown() } }
        queues.clear()
        db.close()
    }

    @After
    fun close() {
        closeDatabase()
        app.deleteDatabase("seven.db")
        for (name in listOf("test_clock", "test_marks")) app.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
    }

    private val ways: Map<String, Phone.(Long) -> Unit> = mapOf(
        "nothing happens" to { passes(it) },
        "a restart" to { passes(2 * DAY); restart(3 * HOUR); passes(it - 2 * DAY - 3 * HOUR) },
        "off for days" to { passes(HOUR); restart(5 * DAY); passes(it - 5 * DAY - HOUR) },
        "two restarts" to { passes(DAY); restart(DAY); passes(DAY); restart(DAY); passes(it - 4 * DAY) },
        "the date a month ahead" to { passes(DAY); moveDate(30 * DAY); passes(it - DAY) },
        "the date a month back" to { passes(DAY); moveDate(-30 * DAY); passes(it - DAY) },
        "the date a month ahead, then a restart" to { passes(DAY); moveDate(30 * DAY); restart(2 * DAY); passes(it - 3 * DAY) },
        "the date a month back, then a restart" to { passes(DAY); moveDate(-30 * DAY); restart(2 * DAY); passes(it - 3 * DAY) },
        "a restart, then the date ahead" to { passes(DAY); restart(DAY); moveDate(30 * DAY); passes(it - 2 * DAY) },
        // An empty battery can lose the date. Only the running clock is left then, and it must not go back.
        "a restart that loses the date" to { passes(DAY); restart(0, dateMovedBy = -300 * DAY); passes(it - DAY) },
        "the date ahead and back again" to { moveDate(30 * DAY); passes(DAY); moveDate(-30 * DAY); passes(it - DAY) },
    )

    @Test
    fun `a second before seven days it still goes out`() = ways.forEach { (name, way) -> check(name, way, 7 * DAY - 1_000, listOf("hello")) }

    @Test
    fun `at exactly seven days it is deleted and never sent`() = ways.forEach { (name, way) -> check(name, way, 7 * DAY, emptyList()) }

    private fun check(name: String, way: Phone.(Long) -> Unit, age: Long, expected: List<String>) = runBlocking {
        close()
        db = open()
        delivered.clear()
        online = false
        val phone = Phone()
        phone.queue.message("Peer", "hello")
        phone.way(age)
        online = true
        phone.queue.flush()
        assertEquals("$name: sent", expected, delivered.toList())
        assertEquals("$name: left on the phone", 0, db.pendingScanDao().count())
    }

    @Test
    fun `a line goes at seven days also while paused`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "hello")
        paused = true
        phone.passes(7 * DAY - 1_000)
        phone.queue.flush()
        assertEquals(1, db.pendingScanDao().count())
        phone.passes(1_000)
        phone.queue.flush()
        assertEquals(0, db.pendingScanDao().count())
        assertTrue(delivered.isEmpty())
    }

    @Test
    fun `protection that is back a second after the seven days sends nothing old`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "too old")
        paused = true
        online = true
        phone.passes(1_000)
        phone.passes(7 * DAY)
        paused = false
        phone.queue.message("Peer", "new")
        phone.queue.flush()
        assertEquals(listOf("new"), delivered.toList())
    }

    @Test
    fun `a line read after the date was set back does not go before its time`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "first")
        phone.passes(DAY)
        phone.moveDate(-30 * DAY)
        phone.queue.message("Peer", "second")
        online = true
        phone.queue.flush()
        // Also the order: by the phone's date the second line would be the older one.
        assertEquals(listOf("first", "second"), delivered.toList())
    }

    @Test
    fun `an unknown start counter neither deletes early nor counts twice`() = runBlocking {
        val phone = Phone()
        phone.boot = null
        phone.clock.now()
        val first = phone.clock.now()
        phone.passes(3 * DAY)
        repeat(5) { phone.clock.now() }
        assertEquals(3 * DAY, phone.clock.now() - first)
        phone.restart(HOUR)
        assertEquals(3 * DAY + HOUR, phone.clock.now() - first)
    }

    @Test
    fun `when 2,000 wait the fullest chat gives way, oldest first`() = runBlocking {
        val phone = Phone()
        (1..5).forEach { phone.queue.message("Stranger", "rare $it"); phone.passes(1_000) }
        (1..(WaitingData.MAX_MESSAGES - 10)).forEach { phone.queue.message("Group", "busy $it"); phone.passes(1_000) }
        (6..10).forEach { phone.queue.message("Friend", "rare $it"); phone.passes(1_000) }
        assertEquals(WaitingData.MAX_MESSAGES, db.pendingScanDao().count())
        (1..100).forEach { phone.queue.message("Group", "more $it"); phone.passes(1_000) }
        val left = db.pendingScanDao().oldest(Int.MAX_VALUE).map { it.text }
        assertEquals(WaitingData.MAX_MESSAGES, left.size)
        assertEquals("the rare ones all stay", 10, left.count { it.startsWith("rare") })
        assertEquals("the newest all stay", 100, left.count { it.startsWith("more") })
        assertEquals("busy 101", left.first { it.startsWith("busy") })
    }

    @Test
    fun `lines without a name count as one chat of their app`() = runBlocking {
        val phone = Phone()
        (1..WaitingData.MAX_MESSAGES).forEach { phone.queue.message(null, "nameless $it"); phone.passes(1_000) }
        phone.queue.message("Peer", "named")
        val left = db.pendingScanDao().oldest(Int.MAX_VALUE).map { it.text }
        assertEquals(WaitingData.MAX_MESSAGES, left.size)
        assertEquals("nameless 2", left.first())
        assertEquals("named", left.last())
    }

    @Test
    fun `a line that gets too old while the request before it runs stays off the wire`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "old 1")
        (2..6).forEach { phone.queue.message("Peer", "old $it") }
        phone.passes(1_000)
        phone.queue.message("Peer", "young")
        phone.queue.message("Peer", "young too")
        // The first request has the first six. The lines behind it are at their limit when it is answered.
        phone.passes(7 * DAY - 2_000)
        online = true
        duringRequest = { phone.passes(2_000) }
        phone.queue.flush()
        assertEquals((1..6).map { "old $it" }, delivered.toList())
        phone.queue.flush()
        assertEquals(6, delivered.size)
        assertEquals(0, db.pendingScanDao().count())
    }

    @Test
    fun `a line that could not be deleted is not sent either`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "hello")
        phone.passes(7 * DAY)
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER stuck BEFORE DELETE ON pending_scans BEGIN SELECT RAISE(ABORT, 'synthetic'); END",
        )
        online = true
        phone.queue.flush()
        assertTrue(delivered.isEmpty())
        assertEquals(1, db.pendingScanDao().count())
    }

    @Test
    fun `equal chats, the one read first gives way, then the lower id, and the new line counts`() = runBlocking {
        val phone = Phone()
        val half = WaitingData.MAX_MESSAGES / 2
        phone.queue.message("B", "b 0") // the lower id, read at the same moment as the first of A
        (0 until half).forEach { phone.queue.message("A", "a $it") }
        (1 until half).forEach { phone.queue.message("B", "b $it") }
        phone.queue.message("A", "one more")
        var left = db.pendingScanDao().oldest(Int.MAX_VALUE).map { it.text }
        // Mutant: choosing the chat before the new line is in. Then B would give way for A's burst.
        assertTrue("b 0" in left && "a 0" !in left)
        // Now both have the same number again; the oldest of all was read at the same moment, so the lower id goes.
        phone.queue.message("C", "c 0")
        left = db.pendingScanDao().oldest(Int.MAX_VALUE).map { it.text }
        assertTrue("b 0" !in left && "a 1" in left)
    }

    @Test
    fun `equal chats, the earlier read line goes, not the lower id`() = runBlocking {
        val dao = db.pendingScanDao()
        suspend fun add(contact: String, text: String, readAt: Long) =
            dao.insertAndMakeRoom(PendingScanEntity(app = "whatsapp", contact = contact, text = text, createdAt = readAt, source = "notification"), null, 0, max = 4)
        add("A", "a 1", 200)
        add("A", "a 2", 300)
        add("B", "b 1", 100)
        add("B", "b 2", 400)
        assertEquals(1, add("C", "c 1", 500).second)
        assertEquals(setOf("a 1", "a 2", "b 2", "c 1"), dao.oldest(9).map { it.text }.toSet())
    }

    @Test
    fun `a full queue that can't make room stores nothing half`() = runBlocking {
        val phone = Phone()
        (1..WaitingData.MAX_MESSAGES).forEach { phone.queue.message("Peer", "m $it") }
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER stuck BEFORE DELETE ON pending_scans BEGIN SELECT RAISE(ABORT, 'synthetic'); END",
        )
        assertFalse(phone.queue.enqueueDurable("whatsapp", "Peer", "new", occurrenceId = "new"))
        assertEquals(WaitingData.MAX_MESSAGES, db.pendingScanDao().count())
    }

    @Test
    fun `an app that a parent switches off loses its waiting lines, the others stay`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "stays")
        assertTrue(phone.queue.enqueueDurable("telegram", "Peer", "goes", occurrenceId = "goes"))
        phone.rulesCome(rulesWithout("telegram"))
        withTimeout(5_000) { while (db.pendingScanDao().count() != 1) delay(5) }
        online = true
        phone.queue.flush()
        assertEquals(listOf("stays"), delivered.toList())
    }

    @Test
    fun `a switch that went off just before the app stopped still counts after the start`() = runBlocking {
        val phone = Phone()
        assertTrue(phone.queue.enqueueDurable("telegram", "Peer", "goes", occurrenceId = "goes"))
        phone.queue.message("Peer", "stays")
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        online = true
        phone.restart(offMs = 0)
        phone.queue.flush()
        assertEquals(listOf("stays"), delivered.toList())
    }

    @Test
    fun `a pause that shows every switch as off deletes nothing, also after a restart`() = runBlocking {
        val phone = Phone()
        phone.queue.message("Peer", "one")
        assertTrue(phone.queue.enqueueDurable("telegram", "Peer", "two", occurrenceId = "two"))
        // osra#2069: while the family's plan is paused the server answers with everything off.
        ruleSet = rulesWithout("whatsapp", "telegram")
        // The new rules are there a moment before the pause is, and a flush may run in between.
        online = true
        phone.queue.flush()
        paused = true
        phone.rulesCome(ruleSet!!)
        phone.passes(DAY)
        phone.restart(offMs = HOUR)
        phone.queue.flush()
        assertTrue(delivered.isEmpty())
        assertEquals(2, db.pendingScanDao().count())
        // Protection is back, and with it the parent's own switches: only what they switched off goes.
        paused = false
        phone.rulesCome(rulesWithout("telegram"))
        withTimeout(5_000) { while (db.pendingScanDao().count() != 0) delay(5) }
        assertEquals(listOf("one"), delivered.toList())
    }

    @Test
    fun `a switch that could not be applied stops the sending until it is`() = runBlocking {
        val phone = Phone()
        assertTrue(phone.queue.enqueueDurable("telegram", "Peer", "goes", occurrenceId = "goes"))
        phone.queue.message("Peer", "stays")
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER stuck BEFORE DELETE ON pending_scans BEGIN SELECT RAISE(ABORT, 'synthetic'); END",
        )
        online = true
        phone.rulesCome(rulesWithout("telegram"))
        phone.queue.flush()
        assertTrue(delivered.isEmpty())
        db.openHelper.writableDatabase.execSQL("DROP TRIGGER stuck")
        phone.queue.flush()
        assertEquals(listOf("stays"), delivered.toList())
        assertEquals(0, db.pendingScanDao().count())
    }

    @Test
    fun `an SMS is stored once, also when its first line has gone`() = runBlocking {
        val phone = Phone()
        suspend fun sms() = phone.queue.enqueueDurable("sms", "Peer", "hello", source = ScanQueuePolicy.SOURCE_SMS, occurrenceId = "sms-1")
        assertTrue(sms())
        db.pendingScanDao().deleteAll()
        assertTrue("already done, so the reader may go on", sms())
        assertEquals(0, db.pendingScanDao().count())
    }

    private val allOn = RuleSetDto(childId = "child", socialMonitoring = mapOf("sms" to true))

    private suspend fun Phone.telegram(text: String, readAt: Long? = null) =
        assertTrue(queue.enqueueDurable("telegram", "Peer", text, occurrenceId = text, readAtMs = readAt))

    /** The time stands still: the order alone has to tell what was read before and what after. */
    @Test
    fun `off and on again before the clean-up still deletes the old lines, and only them`() = runBlocking {
        // Mutant: keeping only the newest rules forgets the "off" (Codex on osra#2348).
        val phone = Phone()
        phone.telegram("old")
        phone.queue.message("Peer", "other app")
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        phone.rulesCome(allOn, tell = false)
        phone.telegram("new")
        online = true
        phone.queue.flush()
        assertEquals(setOf("other app", "new"), delivered.toSet())
        assertEquals(0, db.pendingScanDao().count())
        assertTrue(phone.marks.toDelete().isEmpty())
    }

    @Test
    fun `off and on, then a restart before the clean-up, also with another date`() = runBlocking {
        for (moved in listOf(0L, 30 * DAY, -30 * DAY)) {
            close()
            db = open()
            delivered.clear()
            online = false
            val phone = Phone()
            phone.telegram("old")
            phone.queue.message("Peer", "other app")
            phone.rulesCome(rulesWithout("telegram"), tell = false)
            phone.rulesCome(allOn, tell = false)
            phone.telegram("new")
            phone.moveDate(moved)
            phone.restart(offMs = 0)
            phone.telegram("newer")
            online = true
            phone.queue.flush()
            assertEquals("$moved", setOf("other app", "new", "newer"), delivered.toSet())
        }
    }

    @Test
    fun `off and on while the deletion fails, the old lines go as soon as it works`() = runBlocking {
        val phone = Phone()
        phone.telegram("old")
        phone.queue.message("Peer", "other app")
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER stuck BEFORE DELETE ON pending_scans BEGIN SELECT RAISE(ABORT, 'synthetic'); END",
        )
        online = true
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        phone.queue.flush()
        phone.rulesCome(allOn, tell = false)
        phone.telegram("new")
        phone.queue.flush()
        assertTrue(delivered.isEmpty())
        phone.restart(offMs = 0)
        phone.queue.flush()
        assertTrue("also after a restart", delivered.isEmpty())
        db.openHelper.writableDatabase.execSQL("DROP TRIGGER stuck")
        phone.queue.flush()
        assertEquals(setOf("other app", "new"), delivered.toSet())
    }

    @Test
    fun `a line read before the switch and stored after it is not kept`() = runBlocking {
        val phone = Phone()
        val readAt = phone.queue.readMoment("telegram")
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        phone.queue.flush() // the mark is worked off, there was nothing to delete yet
        phone.rulesCome(allOn, tell = false)
        phone.telegram("old", readAt)
        assertEquals("not even stored", 0, db.pendingScanDao().count())
        phone.telegram("new")
        online = true
        phone.queue.flush()
        assertEquals(listOf("new"), delivered.toList())
    }

    @Test
    fun `an off during a request stops the lines of the app that are still behind it`() = runBlocking {
        val phone = Phone()
        (1..14).forEach { phone.telegram("t $it") }
        online = true
        duringRequest = {
            duringRequest = {}
            phone.rulesCome(rulesWithout("telegram"), tell = false)
            phone.rulesCome(allOn, tell = false)
        }
        phone.queue.flush()
        phone.queue.flush()
        assertEquals("only the request that was under way", 6, delivered.size)
        assertEquals(0, db.pendingScanDao().count())
    }

    @Test
    fun `several switches in a row, the last off counts`() = runBlocking {
        val phone = Phone()
        phone.telegram("first")
        repeat(3) {
            phone.rulesCome(rulesWithout("telegram"), tell = false)
            phone.rulesCome(allOn, tell = false)
            phone.telegram("round $it")
        }
        online = true
        phone.queue.flush()
        assertEquals(listOf("round 2"), delivered.toList())
    }

    @Test
    fun `an off after a restart that lost the date still counts for the lines from before it`() = runBlocking {
        // The clock can be some minutes behind a waiting line then.
        val phone = Phone()
        phone.elapsed += 5 * 60_000
        phone.date += 5 * 60_000
        phone.telegram("old")
        phone.restart(offMs = 0, dateMovedBy = -300 * DAY)
        withTimeout(5_000) { while (!phone.marks.knows("telegram")) delay(5) }
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        phone.rulesCome(allOn, tell = false)
        phone.telegram("new")
        online = true
        phone.queue.flush()
        assertEquals(listOf("new"), delivered.toList())
    }

    @Test
    fun `a new pairing takes the marks of the old family with it`() = runBlocking {
        val phone = Phone()
        phone.telegram("old family")
        phone.rulesCome(rulesWithout("telegram"), tell = false)
        pairingChanges("child", "device")
        withTimeout(5_000) { while (phone.marks.toDelete().isNotEmpty()) delay(5) } // with the lines, not at the next flush
        assertEquals(0, db.pendingScanDao().count())
        assertTrue("also on the phone", app.getSharedPreferences("test_marks", Context.MODE_PRIVATE).all.isEmpty())
        ruleSet = allOn
        phone.telegram("new family")
        online = true
        phone.queue.flush()
        assertEquals(listOf("new family"), delivered.toList())
    }

    @Test
    fun `a mark that can't be stored still holds until the deletion is done`() = runBlocking {
        val marks = SwitchOffMarks(null) { 1_000L }
        val old = marks.readMoment("telegram", 1_000L)
        marks.rulesArrived(mapOf("telegram" to false, "sms" to true))
        marks.rulesArrived(mapOf("sms" to true))
        assertTrue(marks.isBeforeOff("telegram", old))
        assertFalse(marks.isBeforeOff("telegram", marks.readMoment("telegram", 1_000L)))
        assertFalse(marks.isBeforeOff("whatsapp", old))
        assertEquals(setOf("telegram"), marks.toDelete().keys)
    }

    @Test
    fun `the same off heard again does no work, an off during the clean-up is not lost`() = runBlocking {
        var now = 1_000L
        val marks = SwitchOffMarks(null) { now }
        val off = mapOf("telegram" to false, "sms" to true)
        marks.rulesArrived(off)
        val due = marks.toDelete()
        assertEquals("also when this process has read nothing yet: lines from before a restart may wait", setOf("telegram"), due.keys)
        marks.deleted(due)
        now += HOUR
        marks.rulesArrived(off)
        assertTrue(marks.toDelete().isEmpty())
        // A line that slipped in between two readings of the rules is caught by the next one.
        marks.readMoment("telegram", now)
        marks.rulesArrived(off)
        val second = marks.toDelete()
        marks.rulesArrived(mapOf("sms" to true))
        now += HOUR
        marks.rulesArrived(off)
        marks.deleted(second)
        assertEquals(mapOf("telegram" to now), marks.toDelete())
    }

    @Test
    fun `lines read at the same moment, the first request has the newest six, then the oldest`() = runBlocking {
        val phone = Phone()
        (1..51).forEach { phone.queue.message("Peer", "$it") }
        online = true
        phone.queue.flush()
        assertEquals(((46..51) + (1..44)).map { "$it" }, delivered.toList())
    }

    private fun rulesWithout(vararg apps: String) = RuleSetDto(childId = "child", socialMonitoring = mapOf("sms" to true) + apps.associateWith { false })

    private suspend fun SocialScanQueue.message(contact: String?, text: String) =
        assertTrue(enqueueDurable("whatsapp", contact, text, occurrenceId = text))

    @Suppress("UNCHECKED_CAST")
    private fun any(): () -> Unit = Mockito.any<() -> Unit>() ?: {}

    private fun queue(phone: Phone): SocialScanQueue {
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name != "postSocialScanBatch") throw UnsupportedOperationException(inv.method.name)
                if (!online) throw IOException("synthetic offline")
                val items = inv.getArgument<SocialScanBatchDto>(0).items
                delivered += items.map { it.text }
                duringRequest()
                SocialScanBatchResultDto(items.map { SocialScanItemResultDto(ok = true) })
            },
        )
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child"
                    "deviceId" -> "device"
                    "addPairingListener" -> { pairingChanges = inv.getArgument(0); null }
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
        Mockito.`when`(rules.cachedRules()).thenAnswer { ruleSet }
        Mockito.doAnswer { rulesArrive = it.getArgument(0); null }.`when`(rules).addRulesAppliedListener(any())
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenAnswer { paused }
        return SocialScanQueue(api, settings, rules, db.pendingScanDao(), app, consent, phone.marks).also {
            queues += it
            it.retryScheduler = {}
            it.reconnectWatcher = {}
            it.elapsedClock = { phone.elapsed }
            it.waitingClock = { phone.clock.now() }
        }
    }

    private companion object {
        const val HOUR = 3_600_000L
        const val DAY = 24 * HOUR
    }
}
