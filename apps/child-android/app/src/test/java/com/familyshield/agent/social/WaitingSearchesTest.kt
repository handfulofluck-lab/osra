package com.familyshield.agent.social

import android.app.Application
import android.content.Context
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.PairedPhone
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.WaitingRowsCleaner
import com.familyshield.agent.data.db.PendingSearchDao
import com.familyshield.agent.data.db.PendingSearchEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SearchEventDto
import java.io.IOException
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.Response

/** ADR-0094 for searches, with the real database, pairing and pause. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WaitingSearchesTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val dao = phone.db.pendingSearchDao()
    private var clock = 1_000_000_000L
    private var ruleSet: RuleSetDto? = null
    private var rulesArrive: () -> Unit = {}
    private val requests = mutableListOf<SearchEventDto>()
    private var answer: suspend (SearchEventDto) -> Int = { 201 }
    private val numbers = mutableListOf<Int?>()
    private var retries = 0
    private var onReconnect: () -> Unit = {}

    private val api = object : ApiService by Mockito.mock(ApiService::class.java) {
        override suspend fun postSearchEvent(event: SearchEventDto, planVersion: Int?): Response<ResponseBody> {
            requests += event
            numbers += planVersion
            val code = answer(event)
            return if (code < 300) Response.success(code, "{}".toResponseBody()) else Response.error(code, "".toResponseBody())
        }
    }
    private val rules = Mockito.mock(RuleRepository::class.java).also { r ->
        Mockito.`when`(r.cachedRules()).thenAnswer { ruleSet }
        Mockito.`when`(r.socialMonitoringEnabled(Mockito.anyString())).thenAnswer {
            RuleRepository.socialMonitoringEnabled(ruleSet?.socialMonitoring, it.getArgument(0))
        }
        Mockito.doAnswer { rulesArrive = it.getArgument(0); null }.`when`(r).addRulesAppliedListener(Mockito.any<() -> Unit>() ?: {})
    }
    private var consent = ConsentState(phone.settings, context)
    private var marks = marks()
    private var searches = searches()

    private fun marks() = SwitchOffMarks(context.getSharedPreferences("test_search_marks", Context.MODE_PRIVATE)) { clock }

    /** As the app does it: the marks are set before the rules are used, and not during a pause. */
    private fun rulesCome(rules: RuleSetDto) {
        if (!consent.isPaused()) marks.rulesArrived(rules.socialMonitoring)
        ruleSet = rules
    }

    private fun searches(dispatcher: CoroutineDispatcher = Dispatchers.Unconfined, table: PendingSearchDao = dao) = WaitingSearches(
        table, api, phone.settings, rules, consent, WaitingGate({ clock }, { consent.isPaused() }, { consent.removalReleased() }),
        dispatcher, { retries++ }, { onReconnect = it }, marks,
    )

    private fun restart() {
        phone.restart()
        marks = marks()
        consent = ConsentState(phone.settings, context)
        searches = searches()
    }

    /** The table answers on threads of its own, so what was started has to end before the test looks. */
    private suspend fun settle() {
        while (true) (searches.scope.coroutineContext.job.children.firstOrNull() ?: return).join()
    }

    private suspend fun search(text: String, engine: String = "google") {
        searches.add(engine, text, consent.pauseEpoch())
        settle()
    }

    private fun pause() { consent.onCommand(ConsentPolicy.COMMAND_REVOKED) }
    private suspend fun resume() { consent.onCommand(ConsentPolicy.COMMAND_GRANTED); settle() }
    private fun offline() { answer = { throw IOException("offline") } }
    private fun online() { answer = { 201 } }
    private fun sent() = requests.map { it.query }

    @Test
    fun `searches made offline go out once each, also after a restart, the newest first and the rest in order`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        offline()
        listOf("one", "two", "three").forEach { search(it) }
        val firstTry = requests.single { it.query == "one" }.eventId
        assertTrue(retries > 0)
        requests.clear()
        restart()
        phone.settings.saveConsentPeriod("p2")
        online()
        searches.flush()
        assertEquals(listOf("three", "one", "two"), sent())
        assertEquals("the same ID on every try", firstTry, requests[1].eventId)
        assertEquals(3, requests.map { it.eventId }.toSet().size)
        assertEquals(setOf<String?>("p1"), requests.map { it.consentPeriod }.toSet())
        assertEquals(0, searches.pendingCount())
    }

    @Test
    fun `the phone comes back online and the searches go without a new one`() = runBlocking {
        phone.pair("A")
        offline()
        search("one")
        requests.clear()
        online()
        onReconnect()
        settle()
        assertEquals(listOf("one"), sent())
    }

    @Test
    fun `a search that is made while old ones are being sent goes next`() = runBlocking {
        phone.pair("A")
        offline()
        repeat(5) { search("old $it") }
        requests.clear()
        answer = {
            if (requests.size == 2) {
                searches.add("google", "new", consent.pauseEpoch())
                withTimeout(5_000) { while (searches.pendingCount() < 5) delay(2) }
            }
            201
        }
        searches.flush()
        settle()
        assertEquals(listOf("old 4", "old 0", "new", "old 1", "old 2", "old 3"), sent())
        assertEquals(0, searches.pendingCount())
    }

    @Test
    fun `a search waits seven days, also through a pause, and not a millisecond longer`() = runBlocking {
        phone.pair("A")
        offline()
        search("older")
        clock += 1
        search("younger")
        requests.clear()
        online()
        pause()
        clock += WaitingData.MAX_AGE_MS - 1
        searches.flush()
        assertEquals(1, searches.pendingCount())
        assertTrue(requests.isEmpty())
        resume()
        assertEquals("the end of the pause sends", listOf("younger"), sent())
        assertEquals("the parent sees when it was made", WaitingData.MAX_AGE_MS - 1, requests.single().capturedAgoMs)
    }

    @Test
    fun `a search that gets too old during the request before it is not sent`() = runBlocking {
        phone.pair("A")
        offline()
        search("one")
        search("two")
        requests.clear()
        clock += WaitingData.MAX_AGE_MS - 1
        answer = { clock += 1; 201 }
        searches.flush()
        assertEquals(listOf("two"), sent())
        searches.flush()
        assertEquals(1, requests.size)
        assertEquals(0, searches.pendingCount())
    }

    @Test
    fun `nothing is stored in a pause, and a pause stops the sending before the next request`() = runBlocking {
        phone.pair("A")
        offline()
        search("one")
        search("two")
        requests.clear()
        val before = consent.pauseEpoch()
        answer = { pause(); 201 }
        searches.flush()
        assertEquals(1, requests.size)
        search("typed in the pause")
        assertEquals(1, searches.pendingCount())
        online()
        resume()
        searches.add("google", "read before the pause, stored after it", before)
        settle()
        assertEquals(listOf("two", "one"), sent())
    }

    @Test
    fun `a final end and a new pairing delete what waits, unsent`() = runBlocking {
        phone.pair("A")
        offline()
        search("of A")
        requests.clear()
        online()
        phone.pair("B")
        searches.flush()
        assertEquals(0, searches.pendingCount())
        offline()
        search("of B")
        requests.clear()
        online()
        consent.onReadRefused(428, """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}""")
        searches.flush()
        assertEquals(0, searches.pendingCount())
        assertTrue(requests.isEmpty())
    }

    @Test
    fun `only the switch of its own kind deletes a search, and a pause that shows everything off deletes nothing`() = runBlocking {
        phone.pair("A")
        ruleSet = off("nothing")
        offline()
        search("g", "google")
        search("y", "youtube")
        search("i", "in_app")
        requests.clear()
        online()
        // The rules of a pause can be there a moment before the pause.
        ruleSet = off("web_search", "youtube", "in_app_search")
        searches.flush()
        pause()
        rulesCome(ruleSet!!)
        rulesArrive()
        settle()
        searches.flush()
        assertEquals(3, searches.pendingCount())
        assertTrue(requests.isEmpty())
        ruleSet = off("nothing")
        consent.onCommand(ConsentPolicy.COMMAND_GRANTED)
        rulesCome(off("youtube"))
        rulesArrive()
        settle()
        assertEquals(setOf("g", "i"), sent().toSet())
        assertEquals(0, searches.pendingCount())
    }

    @Test
    fun `a kind switched off and on again a moment later loses what waited, also over a restart, and keeps what comes after`() = runBlocking {
        phone.pair("A")
        ruleSet = off("nothing")
        for (restarted in listOf(false, true)) {
            offline()
            search("old y", "youtube")
            search("old g", "google")
            search("old b", "bing")
            requests.clear()
            rulesCome(off("web_search")) // nothing of the app runs between the two
            if (restarted) restart()
            rulesCome(off("nothing"))
            search("new g", "google") // within the same millisecond
            online()
            requests.clear()
            searches.flush()
            settle()
            assertEquals("restarted: $restarted", setOf("old y", "new g"), sent().toSet())
            assertEquals(0, searches.pendingCount())
        }
    }

    @Test
    fun `a search stored after its kind was switched off and on again does not come back`() = runBlocking {
        phone.pair("A")
        ruleSet = off("nothing")
        offline()
        val owner = phone.settings.ownerForNewRowSync()!!
        val readAt = marks.readMoment(SwitchOffMarks.searchesOf("web_search"), clock)
        rulesCome(off("web_search"))
        searches.flush() // deletes, and the mark is done with
        rulesCome(off("nothing"))
        dao.insert(PendingSearchEntity(engine = "google", query = "late", readAt = readAt, scanScope = owner.scope, eventId = "e"))
        online()
        searches.flush()
        assertTrue("it never goes out", requests.isEmpty())
    }

    @Test
    fun `a search that is still on its way to the storage when its kind goes off and on is not kept, also not for the next start`() = runBlocking {
        phone.pair("A")
        ruleSet = off("nothing")
        offline()
        val held = LinkedBlockingQueue<Runnable>()
        val slow = searches(object : CoroutineDispatcher() {
            override fun dispatch(context: CoroutineContext, block: Runnable) { held += block }
        })
        slow.add("google", "late", consent.pauseEpoch())
        rulesCome(off("web_search"))
        searches.flush() // deletes, and the mark is done with
        rulesCome(off("nothing"))
        val jobs = slow.scope.coroutineContext.job.children.toList()
        while (jobs.any { it.isActive }) held.poll(20, TimeUnit.MILLISECONDS)?.run()
        assertEquals(0, dao.count())
        restart()
        online()
        searches.flush()
        assertTrue(requests.isEmpty())
    }

    @Test
    fun `a mark that comes with the stored rules after a restart counts before anything is sent`() = runBlocking {
        phone.pair("A")
        ruleSet = off("nothing")
        offline()
        search("old")
        val upTo = clock
        clock += 1_000
        search("later")
        restart()
        requests.clear()
        online()
        Mockito.`when`(rules.storedRulesUnreadable()).thenReturn(true).thenAnswer {
            marks.takeBack(mapOf(SwitchOffMarks.searchesOf("web_search") to upTo))
            false
        }
        retries = 0
        searches.flush()
        assertTrue("held while they can't be read", requests.isEmpty())
        assertEquals(1, retries)
        searches.flush()
        assertEquals(listOf("later"), sent())
        assertEquals(0, dao.count())
    }

    @Test
    fun `the marks of messages and searches do not end each other`() {
        val both = SwitchOffMarks(null) { 5L }
        both.rulesArrived(mapOf("youtube" to false, "in_app_search" to true, "sms" to true))
        assertEquals(mapOf("youtube" to 5L), both.toDelete())
        assertEquals(mapOf("search:youtube" to 5L), both.searchesToDelete())
        both.deleted(both.toDelete())
        assertEquals(1, both.searchesToDelete().size)
    }

    @Test
    fun `a search goes out with the plan number it was made with`() = runBlocking {
        phone.pair("A")
        offline()
        search("none known")
        phone.settings.hearPlan("running", 4)
        search("before the pause")
        phone.settings.hearPlan("paused", 5)
        numbers.clear()
        requests.clear()
        restart()
        online()
        searches.flush()
        assertEquals(mapOf("none known" to null, "before the pause" to 4), sent().zip(numbers).toMap())
    }

    // Mutant: no look after the storing.
    @Test
    fun `a search that is stored just after its pairing was removed or replaced does not stay`() = runBlocking {
        for (next in listOf(null, "B")) {
            phone.pair("A")
            val late = object : PendingSearchDao by dao {
                override suspend fun insertAndMakeRoom(search: PendingSearchEntity, max: Int): Int {
                    phone.settings.clearPairing()
                    next?.let { phone.pair(it) }
                    WaitingRowsCleaner(phone.db, phone.settings, consent, searches.scope) {}.deleteNow()
                    return dao.insertAndMakeRoom(search, max)
                }
            }
            offline()
            searches = searches(table = late)
            search("late")
            assertEquals("$next", 0, dao.count())
        }
        searches = searches()
        search("on time")
        assertEquals(1, dao.count())
    }

    @Test
    fun `the 2,001st search costs the oldest one`() = runBlocking {
        phone.pair("A")
        val owner = phone.settings.ownerForNewRowSync()!!
        repeat(WaitingData.MAX_SEARCHES) {
            dao.insert(PendingSearchEntity(engine = "google", query = "q$it", readAt = clock, scanScope = owner.scope, eventId = "$it"))
        }
        offline()
        search("new")
        assertEquals(WaitingData.MAX_SEARCHES, searches.pendingCount())
        assertEquals("read at the same moment, so the lower ID went", "q1", dao.nextAfter(0)!!.query)
        assertEquals("new", dao.newest()!!.query)
    }

    @Test
    fun `one search the server fails on holds up no other, and is kept`() = runBlocking {
        phone.pair("A")
        offline()
        listOf("bad", "two", "three").forEach { search(it) }
        requests.clear()
        retries = 0
        answer = { if (it.query == "bad") 503 else 201 }
        searches.flush()
        assertEquals(listOf("three", "bad", "two"), sent())
        assertEquals("bad", dao.newest()!!.query)
        assertEquals(1, retries)
    }

    @Test
    fun `a server that is down or busy isn't asked for every search`() = runBlocking {
        phone.pair("A")
        offline()
        repeat(10) { search("q$it") }
        for ((code, tries) in listOf(503 to 3, 429 to 1, 401 to 1, 428 to 1)) {
            requests.clear()
            answer = { code }
            searches.flush()
            assertEquals("$code", tries, requests.size)
            assertEquals("$code", 10, searches.pendingCount())
        }
    }

    @Test
    fun `the server's last word ends the waiting`() = runBlocking {
        phone.pair("A")
        for (code in listOf(400, 403, 404, 409)) {
            answer = { code }
            search("q$code")
            assertEquals("$code", 0, searches.pendingCount())
        }
        assertEquals(4, requests.size)
        assertEquals(0, retries)
    }

    private fun off(vararg keys: String) =
        RuleSetDto(childId = "c", socialMonitoring = mapOf("in_app_search" to true) + keys.associateWith { false })
}
