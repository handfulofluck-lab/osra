package com.familyshield.agent.social

import android.app.Application
import android.content.SharedPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.ScanScopeDecision
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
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
import org.robolectric.annotation.Config

/**
 * ADR-0094 §5: a switch that is off stays off for what was read before, also when the phone can't store the mark of it.
 * With the real rules, the real queue and its table. A restart sees only what is really stored.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SwitchOffNotStoredTest {
    private val file = QueueDatabase("not_stored.db")
    private val delivered = CopyOnWriteArrayList<String>()
    private var online = false
    private var retries = 0
    private var now = 1_000_000L

    // What is on the phone, and whether it takes something new.
    private var storedMarks = mapOf<String, Any>()
    private var marksFail = false
    private var storedRules: String? = null
    private var rulesFail = false
    @Volatile private var readsFail = false
    private val firstReadFails = AtomicBoolean(false)

    private var fromServer = allOn()
    private lateinit var marks: SwitchOffMarks
    private lateinit var rules: RuleRepository
    private lateinit var queue: SocialScanQueue

    init {
        start()
    }

    @After
    fun close() = file.delete()

    /** As on Android: a write that fails is still seen by this process, only the phone doesn't have it. */
    private fun preferences(): SharedPreferences {
        val seen = HashMap(storedMarks)
        val editor = Mockito.mock(SharedPreferences.Editor::class.java)
        Mockito.`when`(editor.putLong(Mockito.anyString(), Mockito.anyLong())).thenAnswer { seen[it.getArgument(0)] = it.getArgument(1); editor }
        Mockito.`when`(editor.remove(Mockito.anyString())).thenAnswer { seen.remove(it.getArgument<String>(0)); editor }
        Mockito.`when`(editor.commit()).thenAnswer { if (!marksFail) storedMarks = HashMap(seen); !marksFail }
        val preferences = Mockito.mock(SharedPreferences::class.java)
        Mockito.`when`(preferences.all).thenAnswer { HashMap(seen) }
        Mockito.`when`(preferences.edit()).thenReturn(editor)
        return preferences
    }

    private fun start() {
        val settings = Mockito.mock(
            AgentSettings::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                when (inv.method.name) {
                    "childId" -> "child"
                    "deviceId" -> "device"
                    "rulesJson" -> if (readsFail || firstReadFails.getAndSet(false)) throw IOException("synthetic") else storedRules
                    "saveRulesJson" -> if (rulesFail) throw IOException("synthetic") else storedRules = inv.getArgument(0)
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
        val api = Mockito.mock(
            ApiService::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                if (inv.method.name == "getRules") return@defaultAnswer fromServer
                if (inv.method.name != "postSocialScanBatch") return@defaultAnswer Mockito.RETURNS_DEFAULTS.answer(inv)
                if (!online) throw IOException("synthetic offline")
                val items = inv.getArgument<SocialScanBatchDto>(0).items
                delivered += items.map { it.text }
                SocialScanBatchResultDto(items.map { SocialScanItemResultDto(ok = true) })
            },
        )
        val consent = Mockito.mock(ConsentState::class.java)
        marks = SwitchOffMarks(preferences()) { now }
        rules = RuleRepository(
            api, settings, Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build(), Mockito.mock(BlocklistStore::class.java), null,
            consent, Mockito.mock(PackageFacts::class.java), marks,
        )
        queue = SocialScanQueue(api, settings, rules, file.db.pendingScanDao(), Mockito.mock(Application::class.java), consent, marks).also {
            file.uses(it)
            it.retryScheduler = { retries++ }
            it.reconnectWatcher = {}
            it.waitingClock = { now }
        }
    }

    private fun allOn(vararg except: String) = RuleSetDto(
        childId = "child",
        socialMonitoring = mapOf("sms" to true, RuleRepository.IN_APP_SEARCH_KEY to true) + except.associateWith { false },
    )

    private fun restart() {
        file.reopen()
        now += 60_000
        start()
    }

    private suspend fun read(app: String, text: String) {
        now += 1_000
        assertTrue(queue.enqueueDurable(app, "Peer", text, occurrenceId = text, readAtMs = queue.readMoment(app)))
    }

    private suspend fun rulesCome(vararg off: String) {
        fromServer = allOn(*off)
        rules.refresh()
    }

    private fun deletions(work: Boolean) = file.db.openHelper.writableDatabase.execSQL(
        if (work) "DROP TRIGGER IF EXISTS stuck"
        else "CREATE TRIGGER stuck BEFORE DELETE ON pending_scans BEGIN SELECT RAISE(ABORT, 'synthetic'); END",
    )

    /** Deletions fail from the start, so that nothing is cleaned up in the background before the test looks. */
    private suspend fun offAndOnAgain() {
        rulesCome()
        read("telegram", "old")
        read("whatsapp", "other app")
        deletions(work = false)
        rulesCome("telegram")
        rulesCome()
        read("telegram", "later")
    }

    private suspend fun assertOnlyTheOldLineStays() {
        now += 20 * 60_000L // the wait after a failed try is over
        online = true
        queue.flush()
        assertEquals(setOf("other app", "later"), delivered.toSet())
        assertEquals(2, delivered.size)
        assertEquals(0, file.db.pendingScanDao().count())
    }

    @Test
    fun `without a restart the old line never goes, before and after the clean-up works`() = runBlocking {
        marksFail = true
        offAndOnAgain()
        online = true
        queue.flush()
        assertFalse("before the clean-up", "old" in delivered)
        deletions(work = true)
        assertOnlyTheOldLineStays()
    }

    @Test
    fun `after a restart before the clean-up the old line never goes, a later one and another app do`() = runBlocking {
        for (stored in listOf(true, false)) {
            marksFail = !stored
            delivered.clear()
            online = false
            offAndOnAgain()
            assertEquals("the case this test is about", stored, storedMarks.isNotEmpty())
            restart()
            marksFail = false
            deletions(work = true)
            assertOnlyTheOldLineStays()
        }
    }

    @Test
    fun `a clean-up that fails after the restart, and a mark that still can't be stored, change nothing`() = runBlocking {
        marksFail = true
        offAndOnAgain()
        repeat(2) {
            restart()
            online = true
            queue.flush()
            assertFalse("old" in delivered)
        }
        deletions(work = true)
        assertOnlyTheOldLineStays()
    }

    @Test
    fun `new rules right after the restart don't lose the mark`() = runBlocking {
        marksFail = true
        offAndOnAgain()
        restart()
        rulesCome()
        firstReadFails.set(true) // of the reading that the app starts by itself
        restart()
        withTimeout(5_000) { while (firstReadFails.get()) delay(5) }
        rulesCome()
        deletions(work = true)
        assertOnlyTheOldLineStays()
    }

    @Test
    fun `while the stored rules can't be read they are not replaced and nothing goes out, then everything goes on`() = runBlocking {
        marksFail = true
        offAndOnAgain()
        readsFail = true
        restart()
        deletions(work = true)
        online = true
        val before = storedRules
        rulesCome()
        queue.flush()
        assertEquals("not replaced", before, storedRules)
        assertTrue("held, also for the other app", delivered.isEmpty())
        assertEquals(3, file.db.pendingScanDao().count())
        assertTrue("and tried again", retries > 0)
        readsFail = false
        rulesCome()
        assertOnlyTheOldLineStays()
    }

    @Test
    fun `another app that is switched off while the stored rules can't be read, both marks hold`() = runBlocking {
        marksFail = true
        offAndOnAgain() // the old mark is telegram's
        readsFail = true
        restart()
        deletions(work = true)
        online = true
        rulesCome("whatsapp")
        queue.flush()
        assertTrue("nothing of either app in between", delivered.isEmpty())
        readsFail = false
        rulesCome()
        queue.flush()
        assertEquals("read after both", listOf("later"), delivered.toList())
        assertEquals(0, file.db.pendingScanDao().count())
    }

    @Test
    fun `a phone without stored rules starts as always`() = runBlocking {
        read("telegram", "first")
        online = true
        queue.flush()
        assertEquals(listOf("first"), delivered.toList())
        rulesCome()
        assertTrue(storedRules != null)
    }

    @Test
    fun `once the clean-up is done the rules carry no mark any more, and what the server says there counts for nothing`() = runBlocking {
        marksFail = true
        offAndOnAgain()
        assertTrue(storedRules!!.contains("switchOffMarks"))
        deletions(work = true)
        queue.flush()
        rulesCome()
        assertFalse(storedRules!!.contains("switchOffMarks"))
        fromServer = fromServer.copy(switchOffMarks = mapOf("whatsapp" to Long.MAX_VALUE))
        rules.refresh()
        assertFalse(storedRules!!.contains("switchOffMarks"))
        assertTrue(marks.toDelete().isEmpty())
    }

    @Test
    fun `the marks of searches go with the rules too`() = runBlocking {
        marksFail = true
        rulesCome("web_search")
        restart()
        rules.currentRules()
        assertEquals(setOf(SwitchOffMarks.searchesOf("web_search")), marks.searchesToDelete().keys)
    }

    @Test
    fun `an off that can't be stored in any place still holds for this process, and its rules are not used`() = runBlocking {
        rulesCome()
        read("telegram", "old")
        deletions(work = false)
        marksFail = true
        rulesFail = true
        rulesCome("telegram")
        assertTrue(rules.socialMonitoringEnabled("telegram"))
        online = true
        queue.flush()
        assertFalse("old" in delivered)
    }

    @Test
    fun `a line read after the restart is behind a mark that comes from the rules, also when the clock is not`() {
        val again = SwitchOffMarks(null) { 500L }
        again.takeBack(mapOf("telegram" to 1_000L))
        assertTrue(again.isBeforeOff("telegram", 1_000L))
        assertFalse(again.isBeforeOff("telegram", again.readMoment("telegram", 500L)))
    }
}
